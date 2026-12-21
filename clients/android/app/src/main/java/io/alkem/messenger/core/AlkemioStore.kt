package io.alkem.messenger.core

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiAppearancePreference
import uniffi.alkemio_ffi.FfiBadgeSummary
import uniffi.alkemio_ffi.FfiChatFilter
import uniffi.alkemio_ffi.FfiChatFolderKind
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiCoreEvent
import uniffi.alkemio_ffi.FfiEventListener
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiReactionGroup
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSecureStore
import uniffi.alkemio_ffi.FfiSendState
import uniffi.alkemio_ffi.FfiSyncStatus
import uniffi.alkemio_ffi.FfiTimelineItem
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

enum class SessionState {
    Restoring,
    SignedOut,
    SigningIn,
    SignedIn,
}

enum class MobileRootTab {
    Chats,
    Activity,
    Settings,
}

enum class InspectorMode {
    None,
    RoomInfo,
}

data class AlkemioUiState(
    val sessionState: SessionState = SessionState.Restoring,
    val canCancelSignIn: Boolean = false,
    val syncStatus: FfiSyncStatus = FfiSyncStatus.Idle,
    val connectionConfig: AppConnectionConfig = AppConnectionConfig(),
    val myProfile: FfiActorProfile? = null,
    val rooms: List<FfiRoomSummary> = emptyList(),
    val allNonArchivedRooms: List<FfiRoomSummary> = emptyList(),
    val chatFolders: List<FfiChatFolderSummary> = emptyList(),
    val selectedFolderId: String = "all",
    val badgeSummary: FfiBadgeSummary = FfiBadgeSummary(0u, 0u, 0u),
    val effectiveBadgeCount: UInt = 0u,
    val selectedRoomId: String? = null,
    val timeline: List<FfiTimelineItem> = emptyList(),
    val ownSendNonce: Long = 0L,
    val isLoadingHistory: Boolean = false,
    val composerText: String = "",
    val replyTarget: FfiTimelineItem? = null,
    val topReactionEmojis: List<String> = DEFAULT_QUICK_REACTIONS,
    val chatListSearchQuery: String = "",
    val alkemioNotifications: List<FfiAlkemioNotificationItem> = emptyList(),
    val alkemioNotificationsUnreadCount: UInt = 0u,
    val alkemioNotificationsEndCursor: String? = null,
    val alkemioNotificationsHasMore: Boolean = false,
    val isLoadingAlkemioNotifications: Boolean = false,
    val alkemioNotificationsError: String? = null,
    val appPreferences: FfiAppPreferences = DemoFixtureFactory.defaultPreferences(),
    val highContrastEnabled: Boolean = false,
    val mediaPathCache: Map<String, String> = emptyMap(),
    val activeCompactTab: MobileRootTab = MobileRootTab.Chats,
    val showTabletActivityFeed: Boolean = false,
    val showTabletSettingsDialog: Boolean = false,
    val showQuickSwitcher: Boolean = false,
    val inspectorMode: InspectorMode = InspectorMode.None,
    val errorBanner: String? = null,
    val isDemoMode: Boolean = false,
) {
    val selectedRoom: FfiRoomSummary?
        get() = selectedRoomId?.let { id ->
            rooms.firstOrNull { it.id == id } ?: allNonArchivedRooms.firstOrNull { it.id == id }
        }

    val visibleChatFolders: List<FfiChatFolderSummary>
        get() = chatFolders.filter { !it.folder.isHidden }.sortedBy { it.folder.position }

    val filteredRooms: List<FfiRoomSummary>
        get() {
            val q = chatListSearchQuery.trim().lowercase()
            if (q.isEmpty()) return rooms
            return rooms.filter { room ->
                room.title.lowercase().contains(q) ||
                    (room.lastMessagePreview?.lowercase()?.contains(q) == true)
            }
        }

    companion object {
        val DEFAULT_QUICK_REACTIONS = listOf("👍", "❤️", "😂", "🔥", "👀", "🚀")
    }
}

/**
 * Pure deterministic folder reorder helper moving `movingId` to the position of `targetId`
 * across all folders (built-ins + custom), preserving any hidden folders in relative order.
 */
fun reorderFolderIds(
    allFolderIds: List<String>,
    movingId: String,
    targetId: String,
): List<String>? {
    if (movingId == targetId) return null
    val fromIdx = allFolderIds.indexOf(movingId)
    val toIdx = allFolderIds.indexOf(targetId)
    if (fromIdx < 0 || toIdx < 0) return null
    val updated = allFolderIds.toMutableList()
    val moved = updated.removeAt(fromIdx)
    updated.add(toIdx, moved)
    return updated
}

/**
 * Unified reactive state store (`ViewModel` + `StateFlow`) wrapping Rust `AlkemioClient`.
 *
 * Architectural guarantees:
 * - Every FFI call executes strictly off the main thread on [ioDispatcher].
 * - Monotonic [sessionEpoch] fences stale `FfiEventListener` events from prior sessions.
 * - Loads `myProfile` immediately upon transitioning to [SessionState.SignedIn].
 * - Persists last-selected chat folder and High Contrast preference across restarts.
 * - Performs clean `logout()` and bounded `shutdown(5000ms)` on sign-out / ViewModel teardown.
 */
class AlkemioStore(
    private val dataDir: String,
    private val secureStore: FfiSecureStore,
    private val oauthAuthorizer: OAuthAuthorizer,
    private val localPrefs: LocalPreferencesStore,
    private val clientFactory: AlkemioClientFactory = RealAlkemioClientGateway.DefaultFactory,
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val appShutdownScope: CoroutineScope = CoroutineScope(SupervisorJob() + ioDispatcher),
    demoScene: String? = null,
    demoAppearance: FfiAppearancePreference? = null,
) : ViewModel() {

    private val initialConfig = localPrefs.loadConnectionConfig()
    private val initialFolderId = localPrefs.loadLastSelectedFolderId() ?: "all"
    private val initialHighContrast = localPrefs.loadHighContrast()

    private val _uiState = MutableStateFlow(
        if (demoScene != null) {
            DemoFixtureFactory.buildDemoState(demoScene, demoAppearance).copy(
                highContrastEnabled = initialHighContrast,
            )
        } else {
            AlkemioUiState(
                sessionState = SessionState.Restoring,
                connectionConfig = initialConfig,
                selectedFolderId = initialFolderId,
                highContrastEnabled = initialHighContrast,
            )
        },
    )
    val uiState: StateFlow<AlkemioUiState> = _uiState.asStateFlow()

    private val bootstrapped = AtomicBoolean(false)
    private val sessionEpoch = AtomicLong(1L)
    private val roomsRefreshGen = AtomicLong(0L)
    private val foldersRefreshGen = AtomicLong(0L)
    private val timelineRefreshGen = AtomicLong(0L)
    private val clientLock = Any()
    private var client: AlkemioClientGateway? = null
    private var subscription: EventSubscriptionHandle? = null
    private var signInJob: Job? = null
    private val inFlightMedia = mutableSetOf<String>()
    private val demoTimelines = mutableMapOf<String, MutableList<FfiTimelineItem>>()

    init {
        if (demoScene != null) {
            bootstrapped.set(true)
            for (room in DemoFixtureFactory.rooms()) {
                demoTimelines[room.id] = DemoFixtureFactory.timeline(room.id).toMutableList()
            }
        }
    }

    /**
     * Idempotent once-per-ViewModel bootstrap. Safe to call unconditionally from
     * `Activity.onCreate` so process-death recreation (non-null `savedInstanceState` + fresh
     * ViewModel) always restores the session while configuration changes do not re-bootstrap.
     */
    fun bootstrapOnce() {
        if (bootstrapped.compareAndSet(false, true)) {
            bootstrap()
        }
    }

    fun bootstrap() {
        bootstrapped.set(true)
        if (_uiState.value.isDemoMode) return
        viewModelScope.launch {
            _uiState.update { it.copy(sessionState = SessionState.Restoring, errorBanner = null) }
            val epoch = sessionEpoch.incrementAndGet()
            try {
                val gw = createAndAttachClient(_uiState.value.connectionConfig, epoch)
                val restored = withContext(ioDispatcher) { gw.restoreSession() }
                if (sessionEpoch.get() != epoch) return@launch
                if (restored) {
                    onSignedInTransition(gw, epoch)
                } else {
                    _uiState.update { it.copy(sessionState = SessionState.SignedOut) }
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (sessionEpoch.get() != epoch) return@launch
                _uiState.update {
                    it.copy(
                        sessionState = SessionState.SignedOut,
                        errorBanner = UserFacingError.message(e),
                    )
                }
            }
        }
    }

    fun signIn(config: AppConnectionConfig) {
        if (_uiState.value.sessionState == SessionState.SigningIn) return
        signInJob?.cancel()
        signInJob = viewModelScope.launch {
            localPrefs.saveConnectionConfig(config)
            _uiState.update {
                it.copy(
                    connectionConfig = config,
                    sessionState = SessionState.SigningIn,
                    canCancelSignIn = false,
                    errorBanner = null,
                    isDemoMode = false,
                )
            }

            val epoch = sessionEpoch.incrementAndGet()
            try {
                val gw = createAndAttachClient(config, epoch)
                val loginReq = withContext(ioDispatcher) { gw.beginLogin() }
                if (sessionEpoch.get() != epoch) return@launch

                _uiState.update { it.copy(canCancelSignIn = true) }
                val callback = oauthAuthorizer.authorize(
                    authorizeUrl = loginReq.authorizeUrl,
                    expectedRedirectUri = config.oauthRedirectUri,
                    expectedState = loginReq.state,
                )
                if (sessionEpoch.get() != epoch) return@launch

                _uiState.update { it.copy(canCancelSignIn = false) }
                withContext(ioDispatcher) {
                    gw.completeLogin(callback.code, callback.state)
                }
                if (sessionEpoch.get() != epoch) return@launch

                onSignedInTransition(gw, epoch)
            } catch (e: CancellationException) {
                if (sessionEpoch.get() == epoch) {
                    _uiState.update {
                        it.copy(
                            sessionState = SessionState.SignedOut,
                            canCancelSignIn = false,
                        )
                    }
                }
            } catch (e: OAuthError.Cancelled) {
                if (sessionEpoch.get() == epoch) {
                    _uiState.update {
                        it.copy(
                            sessionState = SessionState.SignedOut,
                            canCancelSignIn = false,
                            errorBanner = null,
                        )
                    }
                }
            } catch (e: Exception) {
                if (sessionEpoch.get() == epoch) {
                    _uiState.update {
                        it.copy(
                            sessionState = SessionState.SignedOut,
                            canCancelSignIn = false,
                            errorBanner = UserFacingError.message(e),
                        )
                    }
                }
            }
        }
    }

    fun cancelSignIn() {
        oauthAuthorizer.cancelActiveSession()
        signInJob?.cancel()
        signInJob = null
        _uiState.update {
            it.copy(
                sessionState = SessionState.SignedOut,
                canCancelSignIn = false,
                errorBanner = null,
            )
        }
    }

    fun enterDemoMode(scene: String = "phone-chats") {
        signInJob?.cancel()
        sessionEpoch.incrementAndGet()
        for (room in DemoFixtureFactory.rooms()) {
            demoTimelines[room.id] = DemoFixtureFactory.timeline(room.id).toMutableList()
        }
        val demoState = DemoFixtureFactory.buildDemoState(scene).copy(
            highContrastEnabled = _uiState.value.highContrastEnabled,
        )
        _uiState.value = demoState
    }

    fun signOut() {
        if (_uiState.value.isDemoMode) {
            _uiState.update {
                AlkemioUiState(
                    sessionState = SessionState.SignedOut,
                    connectionConfig = localPrefs.loadConnectionConfig(),
                    selectedFolderId = "all",
                    highContrastEnabled = it.highContrastEnabled,
                    isDemoMode = false,
                )
            }
            return
        }

        viewModelScope.launch {
            val (activeClient, activeSub) = synchronized(clientLock) {
                sessionEpoch.incrementAndGet()
                val pair = client to subscription
                client = null
                subscription = null
                pair
            }
            withContext(ioDispatcher) {
                runCatching { activeSub?.cancel() }
                runCatching { activeClient?.logout() }
                runCatching { activeClient?.shutdown(5000UL) }
                runCatching { activeClient?.close() }
            }
            localPrefs.saveLastSelectedFolderId(null)
            _uiState.value = AlkemioUiState(
                sessionState = SessionState.SignedOut,
                connectionConfig = localPrefs.loadConnectionConfig(),
                selectedFolderId = "all",
                highContrastEnabled = _uiState.value.highContrastEnabled,
            )
        }
    }

    suspend fun shutdown(timeoutMs: ULong = 5000UL) {
        val (activeClient, activeSub) = synchronized(clientLock) {
            sessionEpoch.incrementAndGet()
            val pair = client to subscription
            client = null
            subscription = null
            pair
        }
        if (activeClient == null) return
        withContext(ioDispatcher) {
            runCatching { activeSub?.cancel() }
            runCatching { activeClient.shutdown(timeoutMs) }
            runCatching { activeClient.close() }
        }
    }

    override fun onCleared() {
        super.onCleared()
        val (activeClient, activeSub) = synchronized(clientLock) {
            sessionEpoch.incrementAndGet()
            val pair = client to subscription
            client = null
            subscription = null
            pair
        }
        if (activeClient != null) {
            // Hand teardown off to application-scoped background coroutine; never block Main thread
            appShutdownScope.launch(ioDispatcher) {
                runCatching { activeSub?.cancel() }
                runCatching { activeClient.shutdown(5000UL) }
                runCatching { activeClient.close() }
            }
        }
    }

    // MARK: - Navigation & Folder Selection

    fun selectCompactTab(tab: MobileRootTab) {
        _uiState.update { it.copy(activeCompactTab = tab) }
        if (tab == MobileRootTab.Activity &&
            _uiState.value.alkemioNotifications.isEmpty() &&
            !_uiState.value.isLoadingAlkemioNotifications
        ) {
            loadAlkemioNotifications(reset = true)
        }
    }

    fun setTabletActivityFeedVisible(visible: Boolean) {
        _uiState.update { it.copy(showTabletActivityFeed = visible) }
        if (visible &&
            _uiState.value.alkemioNotifications.isEmpty() &&
            !_uiState.value.isLoadingAlkemioNotifications
        ) {
            loadAlkemioNotifications(reset = true)
        }
    }

    fun setTabletSettingsVisible(visible: Boolean) {
        _uiState.update { it.copy(showTabletSettingsDialog = visible) }
    }

    fun setQuickSwitcherVisible(visible: Boolean) {
        _uiState.update { it.copy(showQuickSwitcher = visible) }
    }

    fun setInspectorMode(mode: InspectorMode) {
        _uiState.update { it.copy(inspectorMode = mode) }
    }

    fun toggleInspector(mode: InspectorMode) {
        _uiState.update {
            it.copy(inspectorMode = if (it.inspectorMode == mode) InspectorMode.None else mode)
        }
    }

    fun updateChatListSearch(query: String) {
        _uiState.update { it.copy(chatListSearchQuery = query) }
    }

    fun selectFolder(folderId: String) {
        localPrefs.saveLastSelectedFolderId(folderId)
        _uiState.update { it.copy(selectedFolderId = folderId) }
        if (_uiState.value.isDemoMode) {
            applyDemoFolderFilter(folderId)
        } else {
            refreshRoomsFromCache()
        }
    }

    fun reorderChatFolders(movingId: String, targetId: String) {
        val currentIds = _uiState.value.chatFolders.sortedBy { it.folder.position }.map { it.folder.id }
        val updatedIds = reorderFolderIds(currentIds, movingId, targetId) ?: return
        reorderChatFoldersByIds(updatedIds)
    }

    fun reorderChatFoldersByIds(orderedIds: List<String>) {
        // Optimistically update local folder order immediately for snappy UI
        _uiState.update { state ->
            val byId = state.chatFolders.associateBy { it.folder.id }
            val reordered = orderedIds.mapIndexedNotNull { idx, id ->
                byId[id]?.let { summary ->
                    summary.copy(folder = summary.folder.copy(position = idx.toUInt()))
                }
            }
            state.copy(chatFolders = reordered)
        }

        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) { gw.reorderChatFolders(orderedIds) }
                refreshFoldersFromCache()
            } catch (e: Exception) {
                _uiState.update { it.copy(errorBanner = UserFacingError.message(e)) }
                refreshFoldersFromCache()
            }
        }
    }

    // MARK: - Room Selection & Actions

    fun selectRoom(roomId: String) {
        val currentState = _uiState.value
        val previousRoomId = currentState.selectedRoomId
        if (previousRoomId != null && previousRoomId != roomId && currentState.composerText.isNotBlank()) {
            saveDraft(previousRoomId, currentState.composerText, currentState.replyTarget?.id)
        }

        val targetRoom = currentState.rooms.firstOrNull { it.id == roomId }
            ?: currentState.allNonArchivedRooms.firstOrNull { it.id == roomId }

        _uiState.update {
            it.copy(
                selectedRoomId = roomId,
                activeCompactTab = MobileRootTab.Chats,
                showTabletActivityFeed = false,
                composerText = targetRoom?.draftText.orEmpty(),
                replyTarget = null,
                errorBanner = null,
            )
        }

        if (_uiState.value.isDemoMode) {
            val items = demoTimelines[roomId]?.toList() ?: DemoFixtureFactory.timeline(roomId)
            _uiState.update { it.copy(timeline = items) }
            markDemoRoomRead(roomId)
            return
        }

        refreshTimelineFromCache(roomId)
        viewModelScope.launch {
            val gw = currentClient() ?: return@launch
            try {
                _uiState.update { it.copy(isLoadingHistory = true) }
                withContext(ioDispatcher) {
                    gw.fetchRoomHistory(roomId, null, 50u)
                }
                refreshTimelineFromCache(roomId)
                withContext(ioDispatcher) {
                    gw.markRoomAsRead(roomId)
                }
                refreshRoomsFromCache()
            } catch (_: Exception) {
                // Keep cached timeline visible cleanly
            } finally {
                _uiState.update { it.copy(isLoadingHistory = false) }
            }
        }
    }

    fun deselectRoom() {
        val state = _uiState.value
        val currentRoom = state.selectedRoomId
        if (currentRoom != null) {
            saveDraft(currentRoom, state.composerText, state.replyTarget?.id)
        }
        _uiState.update {
            it.copy(
                selectedRoomId = null,
                timeline = emptyList(),
                replyTarget = null,
                inspectorMode = InspectorMode.None,
            )
        }
    }

    fun setPinned(roomId: String, pinned: Boolean) {
        if (_uiState.value.isDemoMode) {
            mutateDemoRoom(roomId) { it.copy(isPinned = pinned) }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.setRoomPinned(roomId, pinned) } }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
            refreshRoomsFromCache()
        }
    }

    fun setMuted(roomId: String, muted: Boolean) {
        if (_uiState.value.isDemoMode) {
            mutateDemoRoom(roomId) { it.copy(isMuted = muted) }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.setRoomMuted(roomId, muted) } }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
            refreshRoomsFromCache()
        }
    }

    fun setArchived(roomId: String, archived: Boolean) {
        if (_uiState.value.isDemoMode) {
            mutateDemoRoom(roomId) { it.copy(isArchived = archived) }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.setRoomArchived(roomId, archived) } }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
            refreshRoomsFromCache()
        }
    }

    fun setMarkedUnread(roomId: String, markedUnread: Boolean) {
        if (_uiState.value.isDemoMode) {
            mutateDemoRoom(roomId) {
                if (markedUnread) it.copy(isMarkedUnread = true)
                else it.copy(isMarkedUnread = false, unreadCount = 0u, highlightCount = 0u)
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) {
                    if (markedUnread) gw.setRoomMarkedUnread(roomId, true)
                    else gw.markRoomAsRead(roomId)
                }
            }.onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
            refreshRoomsFromCache()
        }
    }

    // MARK: - Composer & Timeline Actions

    fun updateComposerText(text: String) {
        _uiState.update { it.copy(composerText = text) }
    }

    fun setReplyTarget(item: FfiTimelineItem?) {
        _uiState.update { it.copy(replyTarget = item) }
    }

    fun sendCurrentMessage() {
        val state = _uiState.value
        val roomId = state.selectedRoomId ?: return
        val plain = state.composerText.trim()
        if (plain.isEmpty()) return
        val reply = state.replyTarget

        _uiState.update { it.copy(composerText = "", replyTarget = null, errorBanner = null) }

        if (state.isDemoMode) {
            val myId = state.myProfile?.id ?: DemoFixtureFactory.MY_ACTOR_ID
            val myName = state.myProfile?.displayName ?: "You"
            val lastItem = state.timeline.lastOrNull()
            val newItem = FfiTimelineItem(
                id = "demo-${UUID.randomUUID()}",
                matrixEventId = "\$demo-${System.currentTimeMillis()}",
                roomId = roomId,
                senderId = myId,
                senderName = myName,
                senderAvatarMxc = null,
                senderAvatarMonogram = state.myProfile?.avatarMonogram ?: "EV",
                senderAvatarColorIndex = state.myProfile?.avatarColorIndex ?: 0u,
                timestampMs = System.currentTimeMillis(),
                bodyPlain = plain,
                bodyHtml = null,
                richBlocks = listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(plain)))),
                displayRichBlocks = listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(plain)))),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = reply?.id,
                replySenderName = reply?.senderName,
                replyPreviewSnippet = reply?.bodyPlain,
                replyQuoteExcerpt = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = lastItem?.senderId == myId,
                startsNewDayUtc = false,
            )
            val list = demoTimelines.getOrPut(roomId) { mutableListOf() }
            list.add(newItem)
            mutateDemoRoom(roomId) {
                it.copy(
                    lastMessagePreview = plain,
                    lastMessageTsMs = newItem.timestampMs,
                    draftText = null,
                )
            }
            _uiState.update {
                it.copy(
                    timeline = list.toList(),
                    ownSendNonce = it.ownSendNonce + 1L,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) {
                    gw.saveDraft(roomId, "", null)
                    gw.sendTextMessage(
                        roomUuid = roomId,
                        plain = plain,
                        replyToUuid = reply?.id,
                    )
                }
                _uiState.update { it.copy(ownSendNonce = it.ownSendNonce + 1L) }
                refreshTimelineFromCache(roomId)
                refreshRoomsFromCache()
            } catch (e: Exception) {
                _uiState.update { it.copy(errorBanner = UserFacingError.message(e)) }
            }
        }
    }

    fun toggleReaction(item: FfiTimelineItem, emoji: String) {
        if (_uiState.value.isDemoMode) {
            val list = demoTimelines[item.roomId] ?: return
            val idx = list.indexOfFirst { it.id == item.id }
            if (idx < 0) return
            val existing = list[idx]
            val reactions = existing.reactions.toMutableList()
            val rIdx = reactions.indexOfFirst { it.key == emoji }
            if (rIdx >= 0) {
                val g = reactions[rIdx]
                if (g.reactedByMe) {
                    if (g.count <= 1u) reactions.removeAt(rIdx)
                    else reactions[rIdx] = g.copy(count = g.count - 1u, reactedByMe = false)
                } else {
                    reactions[rIdx] = g.copy(count = g.count + 1u, reactedByMe = true)
                }
            } else {
                reactions.add(FfiReactionGroup(emoji, 1u, true, "demo-r", listOf("Elena Vance")))
            }
            list[idx] = existing.copy(reactions = reactions)
            _uiState.update { it.copy(timeline = list.toList()) }
            return
        }

        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) { gw.toggleReaction(item.roomId, item.id, emoji) }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
            refreshTimelineFromCache(item.roomId)
        }
    }

    fun redactMessage(item: FfiTimelineItem) {
        if (_uiState.value.isDemoMode) {
            val list = demoTimelines[item.roomId] ?: return
            val idx = list.indexOfFirst { it.id == item.id }
            if (idx >= 0) {
                list[idx] = list[idx].copy(isRedacted = true, bodyPlain = "")
                _uiState.update { it.copy(timeline = list.toList()) }
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) { gw.redactMessage(item.roomId, item.id, null) }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
            refreshTimelineFromCache(item.roomId)
        }
    }

    suspend fun loadMessageReaders(roomId: String, messageId: String): List<FfiMessageReader> {
        if (_uiState.value.isDemoMode) {
            return DemoFixtureFactory.sampleReaders()
        }
        val gw = currentClient() ?: return emptyList()
        return withContext(ioDispatcher) {
            runCatching { gw.listMessageReaders(roomId, messageId) }.getOrDefault(emptyList())
        }
    }

    // MARK: - Activity Feed (Alkemio In-App Notifications)

    fun loadAlkemioNotifications(reset: Boolean = true) {
        if (_uiState.value.isDemoMode) {
            val items = DemoFixtureFactory.notifications()
            _uiState.update {
                it.copy(
                    alkemioNotifications = items,
                    alkemioNotificationsUnreadCount = items.count { n -> !n.isRead }.toUInt(),
                    alkemioNotificationsHasMore = false,
                    isLoadingAlkemioNotifications = false,
                    alkemioNotificationsError = null,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    isLoadingAlkemioNotifications = true,
                    alkemioNotificationsError = null,
                )
            }
            try {
                val cursor = if (reset) null else _uiState.value.alkemioNotificationsEndCursor
                val page = withContext(ioDispatcher) {
                    gw.listAlkemioNotifications(first = 25u, afterCursor = cursor)
                }
                _uiState.update { state ->
                    val merged = if (reset) page.items else state.alkemioNotifications + page.items
                    state.copy(
                        alkemioNotifications = merged,
                        alkemioNotificationsUnreadCount = page.unreadCount,
                        alkemioNotificationsEndCursor = page.endCursor,
                        alkemioNotificationsHasMore = page.hasNextPage,
                        isLoadingAlkemioNotifications = false,
                    )
                }
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(
                        isLoadingAlkemioNotifications = false,
                        alkemioNotificationsError = UserFacingError.message(e),
                    )
                }
            }
        }
    }

    fun markAlkemioNotificationRead(id: String) {
        _uiState.update { state ->
            var decremented = false
            val updated = state.alkemioNotifications.map { item ->
                if (item.id == id && !item.isRead) {
                    decremented = true
                    item.copy(isRead = true)
                } else {
                    item
                }
            }
            state.copy(
                alkemioNotifications = updated,
                alkemioNotificationsUnreadCount = if (decremented && state.alkemioNotificationsUnreadCount > 0u) {
                    state.alkemioNotificationsUnreadCount - 1u
                } else {
                    state.alkemioNotificationsUnreadCount
                },
            )
        }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.markAlkemioNotificationsRead(listOf(id)) } }
        }
    }

    fun markAllAlkemioNotificationsRead() {
        val unreadIds = _uiState.value.alkemioNotifications.filter { !it.isRead }.map { it.id }
        if (unreadIds.isEmpty()) return
        _uiState.update { state ->
            state.copy(
                alkemioNotifications = state.alkemioNotifications.map { it.copy(isRead = true) },
                alkemioNotificationsUnreadCount = 0u,
            )
        }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.markAlkemioNotificationsRead(unreadIds) } }
        }
    }

    // MARK: - Settings & Preferences

    fun updateAppPreferences(transform: (FfiAppPreferences) -> FfiAppPreferences) {
        val updated = transform(_uiState.value.appPreferences)
        _uiState.update { it.copy(appPreferences = updated) }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                val persisted = withContext(ioDispatcher) { gw.updateAppPreferences(updated) }
                _uiState.update { it.copy(appPreferences = persisted) }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    fun setHighContrastEnabled(enabled: Boolean) {
        localPrefs.saveHighContrast(enabled)
        _uiState.update { it.copy(highContrastEnabled = enabled) }
    }

    fun dismissErrorBanner() {
        _uiState.update { it.copy(errorBanner = null) }
    }

    fun requestAvatarMedia(mxcUri: String?) {
        if (mxcUri.isNullOrBlank() || _uiState.value.isDemoMode) return
        if (_uiState.value.mediaPathCache.containsKey(mxcUri)) return
        synchronized(inFlightMedia) {
            if (!inFlightMedia.add(mxcUri)) return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            try {
                val path = withContext(ioDispatcher) { gw.fetchMediaPath(mxcUri, 128u, 128u) }
                _uiState.update { it.copy(mediaPathCache = it.mediaPathCache + (mxcUri to path)) }
            } catch (_: Exception) {
                // Keep monogram fallback cleanly
            } finally {
                synchronized(inFlightMedia) { inFlightMedia.remove(mxcUri) }
            }
        }
    }

    // MARK: - Internal Rust Wiring

    private fun currentClient(): AlkemioClientGateway? = synchronized(clientLock) { client }

    private suspend fun createAndAttachClient(
        config: AppConnectionConfig,
        epoch: Long,
    ): AlkemioClientGateway {
        val (prevClient, prevSub) = synchronized(clientLock) {
            val pair = client to subscription
            client = null
            subscription = null
            pair
        }

        return withContext(ioDispatcher) {
            runCatching { prevSub?.cancel() }
            runCatching { prevClient?.shutdown(2000UL) }
            runCatching { prevClient?.close() }

            val gw = clientFactory(config.toFfiConfig(dataDir), secureStore)
            val listener = object : FfiEventListener {
                override fun onEvent(event: FfiCoreEvent) {
                    viewModelScope.launch {
                        handleCoreEvent(event, epoch)
                    }
                }
            }
            val sub = gw.subscribeEvents(listener)
            val published = synchronized(clientLock) {
                if (sessionEpoch.get() != epoch) {
                    false
                } else {
                    client = gw
                    subscription = sub
                    true
                }
            }
            if (!published) {
                runCatching { sub.cancel() }
                runCatching { gw.shutdown(2000UL) }
                runCatching { gw.close() }
                throw CancellationException("Session superseded")
            }
            gw
        }
    }

    private suspend fun onSignedInTransition(gw: AlkemioClientGateway, epoch: Long) {
        val prefs = withContext(ioDispatcher) {
            runCatching { gw.appPreferences() }.getOrDefault(DemoFixtureFactory.defaultPreferences())
        }
        val topEmojis = withContext(ioDispatcher) {
            runCatching { gw.topReactionEmojis(6u) }.getOrDefault(emptyList())
        }.ifEmpty { AlkemioUiState.DEFAULT_QUICK_REACTIONS }

        if (sessionEpoch.get() != epoch) return
        _uiState.update {
            it.copy(
                sessionState = SessionState.SignedIn,
                canCancelSignIn = false,
                appPreferences = prefs,
                topReactionEmojis = topEmojis,
                errorBanner = null,
            )
        }

        // Load own profile immediately on `.SignedIn` (locked-in mobile UX requirement).
        viewModelScope.launch {
            val profile = withContext(ioDispatcher) {
                runCatching { gw.getMyProfile() }.getOrNull()
            }
            if (sessionEpoch.get() == epoch && profile != null) {
                _uiState.update { it.copy(myProfile = profile) }
                requestAvatarMedia(profile.avatarMxcUri)
            }
        }

        refreshFoldersFromCache()
        refreshRoomsFromCache()

        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.startSync() } }
                .onFailure { err ->
                    if (sessionEpoch.get() == epoch) {
                        _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
                    }
                }
        }
    }

    private fun handleCoreEvent(event: FfiCoreEvent, fromEpoch: Long) {
        if (sessionEpoch.get() != fromEpoch) return
        when (event) {
            is FfiCoreEvent.SessionChanged -> {
                if (!event.authenticated) {
                    _uiState.update { it.copy(sessionState = SessionState.SignedOut) }
                }
            }
            is FfiCoreEvent.SyncStatusChanged -> {
                _uiState.update { it.copy(syncStatus = event.status) }
            }
            is FfiCoreEvent.RoomsUpdated -> {
                refreshFoldersFromCache()
                refreshRoomsFromCache()
            }
            is FfiCoreEvent.ChatFoldersChanged -> {
                refreshFoldersFromCache()
                refreshRoomsFromCache()
            }
            is FfiCoreEvent.AppPreferencesChanged -> {
                _uiState.update { it.copy(appPreferences = event.preferences) }
            }
            is FfiCoreEvent.TimelineUpdated,
            is FfiCoreEvent.OutboxUpdated,
            -> {
                val targetRoomId = when (event) {
                    is FfiCoreEvent.TimelineUpdated -> event.roomId
                    is FfiCoreEvent.OutboxUpdated -> event.roomId
                    else -> null
                }
                if (targetRoomId != null && targetRoomId == _uiState.value.selectedRoomId) {
                    refreshTimelineFromCache(targetRoomId)
                }
                refreshRoomsFromCache()
            }
            is FfiCoreEvent.Error -> {
                _uiState.update {
                    it.copy(errorBanner = UserFacingError.sanitizeBannerMessage(event.message))
                }
            }
            is FfiCoreEvent.CallStateChanged,
            is FfiCoreEvent.IncomingCall,
            is FfiCoreEvent.CallDeclined,
            is FfiCoreEvent.MediaTransferProgress,
            -> {
                // Handled in WP-M5b / WP-M5c
            }
        }
    }

    private fun activeFfiFilter(folderId: String): FfiChatFilter = when (folderId) {
        "all" -> FfiChatFilter.All
        "unread" -> FfiChatFilter.Unread
        "people" -> FfiChatFilter.Direct
        "groups" -> FfiChatFilter.Groups
        else -> FfiChatFilter.Folder(id = folderId)
    }

    private fun refreshRoomsFromCache() {
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val gen = roomsRefreshGen.incrementAndGet()
        val folderId = _uiState.value.selectedFolderId
        val includeArchived = _uiState.value.appPreferences.showArchivedChats
        viewModelScope.launch {
            val snapshot = withContext(ioDispatcher) {
                runCatching {
                    val filtered = gw.cachedConversations(activeFfiFilter(folderId), includeArchived)
                    val allRooms = gw.cachedConversations(FfiChatFilter.All, false)
                    val badge = gw.badgeSummary()
                    val effective = gw.effectiveBadgeCount()
                    RoomCacheSnapshot(filtered, allRooms, badge, effective)
                }.getOrNull()
            } ?: return@launch
            if (sessionEpoch.get() != epoch || roomsRefreshGen.get() != gen) return@launch
            _uiState.update {
                it.copy(
                    rooms = snapshot.rooms,
                    allNonArchivedRooms = snapshot.allNonArchivedRooms,
                    badgeSummary = snapshot.badgeSummary,
                    effectiveBadgeCount = snapshot.effectiveBadgeCount,
                )
            }
        }
    }

    private fun refreshFoldersFromCache() {
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val gen = foldersRefreshGen.incrementAndGet()
        viewModelScope.launch {
            val folders = withContext(ioDispatcher) {
                runCatching { gw.listChatFolders() }.getOrDefault(emptyList())
            }
            if (sessionEpoch.get() != epoch || foldersRefreshGen.get() != gen) return@launch
            if (folders.isNotEmpty()) {
                _uiState.update { state ->
                    val validSelected = if (folders.any { it.folder.id == state.selectedFolderId }) {
                        state.selectedFolderId
                    } else {
                        "all"
                    }
                    state.copy(chatFolders = folders, selectedFolderId = validSelected)
                }
            }
        }
    }

    private fun refreshTimelineFromCache(roomId: String) {
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val gen = timelineRefreshGen.incrementAndGet()
        viewModelScope.launch {
            val items = withContext(ioDispatcher) {
                runCatching { gw.cachedTimeline(roomId, null, 80u) }.getOrDefault(emptyList())
            }
            if (sessionEpoch.get() != epoch || timelineRefreshGen.get() != gen) return@launch
            if (_uiState.value.selectedRoomId == roomId) {
                _uiState.update { it.copy(timeline = items) }
            }
        }
    }

    private fun saveDraft(roomId: String, text: String, replyToId: String?) {
        if (_uiState.value.isDemoMode) {
            mutateDemoRoom(roomId) { it.copy(draftText = text.ifBlank { null }) }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching { gw.saveDraft(roomId, text, replyToId) }
            }
        }
    }

    // MARK: - Demo Mode Local Helpers

    private fun applyDemoFolderFilter(folderId: String) {
        _uiState.update { state ->
            val source = state.allNonArchivedRooms.filter { !it.isArchived || state.appPreferences.showArchivedChats }
            val filtered = when (folderId) {
                "all" -> source
                "unread" -> source.filter { it.unreadCount > 0u || it.isMarkedUnread }
                "people" -> source.filter { it.kind == FfiRoomKind.DIRECT }
                "groups" -> source.filter { it.kind == FfiRoomKind.GROUP }
                else -> source.filter { it.folderIds.contains(folderId) }
            }
            state.copy(rooms = filtered)
        }
    }

    private fun markDemoRoomRead(roomId: String) {
        mutateDemoRoom(roomId) { it.copy(unreadCount = 0u, highlightCount = 0u, isMarkedUnread = false) }
    }

    private fun mutateDemoRoom(roomId: String, transform: (FfiRoomSummary) -> FfiRoomSummary) {
        _uiState.update { state ->
            val updatedAll = state.allNonArchivedRooms.map { if (it.id == roomId) transform(it) else it }
            val unreadChats = updatedAll.count { !it.isArchived && !it.isMuted && (it.unreadCount > 0u || it.isMarkedUnread) }.toUInt()
            val unreadMessages = updatedAll.filter { !it.isArchived && !it.isMuted }.sumOf { it.unreadCount }
            val mentions = updatedAll.filter { !it.isArchived && !it.isMuted }.sumOf { it.highlightCount }
            state.copy(
                allNonArchivedRooms = updatedAll,
                badgeSummary = FfiBadgeSummary(unreadChats, unreadMessages, mentions),
                effectiveBadgeCount = unreadMessages,
            )
        }
        applyDemoFolderFilter(_uiState.value.selectedFolderId)
    }

    private data class RoomCacheSnapshot(
        val rooms: List<FfiRoomSummary>,
        val allNonArchivedRooms: List<FfiRoomSummary>,
        val badgeSummary: FfiBadgeSummary,
        val effectiveBadgeCount: UInt,
    )
}
