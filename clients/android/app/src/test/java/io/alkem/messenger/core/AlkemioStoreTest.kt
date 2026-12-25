package io.alkem.messenger.core

import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.platform.CallAudioRoute
import io.alkem.messenger.platform.CallContractHelpers
import io.alkem.messenger.platform.CallParticipantSnapshot
import io.alkem.messenger.platform.CallServiceController
import io.alkem.messenger.platform.CallTransport
import io.alkem.messenger.platform.CallTransportEvent
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthCallbackPayload
import io.alkem.messenger.platform.OAuthError
import io.alkem.messenger.platform.PickedLocalFile
import io.alkem.messenger.platform.PushDeepLinkRouter
import io.alkem.messenger.platform.PushDeepLinkTarget
import io.alkem.messenger.platform.PushTokenProvider
import io.alkem.messenger.platform.PushTokenRegistrar
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import java.io.File
import kotlin.io.path.createTempDirectory
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import io.alkem.messenger.ui.timeline.extractAutolinkUrls
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAccountPrivacySettings
import uniffi.alkemio_ffi.FfiActivityBriefingSection
import uniffi.alkemio_ffi.FfiActorPresence
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioLinkTarget
import uniffi.alkemio_ffi.FfiAlkemioNotificationsPage
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiBadgeSummary
import uniffi.alkemio_ffi.FfiCachedPdfDocument
import uniffi.alkemio_ffi.FfiCallConnectionState
import uniffi.alkemio_ffi.FfiCallLayoutMode
import uniffi.alkemio_ffi.FfiCallSurfaceMode
import uniffi.alkemio_ffi.FfiChatFilter
import uniffi.alkemio_ffi.FfiChatFolder
import uniffi.alkemio_ffi.FfiChatFolderKind
import uniffi.alkemio_ffi.FfiChatFolderSummary
import uniffi.alkemio_ffi.FfiContinueWorkingItem
import uniffi.alkemio_ffi.FfiCoreEvent
import uniffi.alkemio_ffi.FfiEventListener
import uniffi.alkemio_ffi.FfiException
import uniffi.alkemio_ffi.FfiInvitationAction
import uniffi.alkemio_ffi.FfiLinkSpan
import uniffi.alkemio_ffi.FfiLiveKitJoin
import uniffi.alkemio_ffi.FfiLoginRequest
import uniffi.alkemio_ffi.FfiMentionSpan
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiOutboxReceipt
import uniffi.alkemio_ffi.FfiPollChoiceHintKind
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiPostOrder
import uniffi.alkemio_ffi.FfiPostPage
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiPushTransport
import uniffi.alkemio_ffi.FfiQuickSwitcherItem
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiResolvedDocumentTarget
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomMember
import uniffi.alkemio_ffi.FfiRoomMessageContextPage
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSearchResults
import uniffi.alkemio_ffi.FfiSecureStore
import uniffi.alkemio_ffi.FfiSendMediaRequest
import uniffi.alkemio_ffi.FfiSharedContentCounts
import uniffi.alkemio_ffi.FfiSharedContentItem
import uniffi.alkemio_ffi.FfiSharedContentKind
import uniffi.alkemio_ffi.FfiSpaceDetail
import uniffi.alkemio_ffi.FfiSpaceLensState
import uniffi.alkemio_ffi.FfiSpaceMemberPage
import uniffi.alkemio_ffi.FfiSpaceSummary
import uniffi.alkemio_ffi.FfiSyncStatus
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiTimelinePage
import uniffi.alkemio_ffi.FfiUpdateActorProfileInput
import uniffi.alkemio_ffi.FfiUrlPreview
import uniffi.alkemio_ffi.FfiUserDirectoryEntry
import uniffi.alkemio_ffi.FfiWopiDocumentSession

@OptIn(ExperimentalCoroutinesApi::class)
class AlkemioStoreTest {

    private val testDispatcher = StandardTestDispatcher()

    @Before
    fun setUp() {
        Dispatchers.setMain(testDispatcher)
    }

    @After
    fun tearDown() {
        Dispatchers.resetMain()
    }

    private class FakeSecureStore : FfiSecureStore {
        private val map = mutableMapOf<String, String>()
        override fun get(key: String): String? = map[key]
        override fun set(key: String, value: String) { map[key] = value }
        override fun delete(key: String) { map.remove(key) }
        override fun writerScopeId(): String = "fake-test-scope"
    }

    private class FakeOAuthAuthorizer(
        var behavior: () -> OAuthCallbackPayload = { OAuthCallbackPayload("code-123", "state-123") },
    ) : OAuthAuthorizer {
        var cancelCalls = 0
        override suspend fun authorize(
            authorizeUrl: String,
            expectedRedirectUri: String,
            expectedState: String,
        ): OAuthCallbackPayload = behavior()

        override fun cancelActiveSession() { cancelCalls += 1 }
    }

    private data class MarkReadCall(
        val roomUuid: String,
        val eventUuid: String,
        val isPrivate: Boolean,
        val threadRootUuid: String?,
    )

    private class FakeGateway(
        var restoreResult: Boolean = true,
        experimentalSpacesEnabled: Boolean = false,
    ) : AlkemioClientGateway {
        var listener: FfiEventListener? = null
        var startSyncCalls = 0
        var logoutCalls = 0
        var shutdownCalls = 0
        var getMyProfileCalls = 0
        var reorderedIds: List<String>? = null
        val requestedFilters: MutableList<FfiChatFilter> = mutableListOf()
        val sentMentionActorIds: MutableList<List<String>> = mutableListOf()
        val sentTextMessages: MutableList<Pair<String, String>> = mutableListOf()
        var failNextSendText: Boolean = false
        var sendTextGate: CompletableDeferred<Unit>? = null
        var sendTextCalls: Int = 0
        var clearThreadDraftCalls: Int = 0
        var fetchRoomHistoryCalls: Int = 0
        var lastCachedTimelineLimit: UInt = 0u
        var cachedTimelineOverride: ((String, UInt) -> List<FfiTimelineItem>)? = null
        var fetchRoomHistoryOverride: ((String, String?) -> FfiTimelinePage)? = null
        var cachedThreadOverride: ((String, String) -> List<FfiTimelineItem>)? = null
        var fetchThreadRepliesOverride: ((String, String) -> FfiTimelinePage)? = null
        val markReadCalls: MutableList<MarkReadCall> = mutableListOf()
        var failNextMarkRead: Boolean = false
        var markReadGate: CompletableDeferred<Unit>? = null
        var cachedPresenceEntries: List<FfiActorPresence> = emptyList()
        val refreshPresenceResponses: MutableMap<String, FfiPresenceState> = mutableMapOf()
        val refreshPresenceCalls: MutableList<String> = mutableListOf()
        var listMembersCalls: Int = 0
        var roomsOverride: List<FfiRoomSummary>? = null
        var roomMembersOverride: List<FfiRoomMember>? = null
        var joinCallGate: CompletableDeferred<Unit>? = null
        var joinCallTokenSeq: Int = 0
        val joinCallRooms: MutableList<String> = mutableListOf()
        val joinCallIds: MutableList<Pair<String, String>> = mutableListOf()
        val sendCallNotifyCalls: MutableList<Pair<String, Boolean>> = mutableListOf()
        val declineCallEvents: MutableList<String> = mutableListOf()
        val leaveCallAttempts: MutableList<Pair<String, String>> = mutableListOf()
        var unconditionalLeaveCallCount: Int = 0
        val registeredPushTokens: MutableList<Pair<FfiPushTransport, String>> = mutableListOf()
        var resetPushBadgeCalls: Int = 0
        val markedReadNotificationIds: MutableList<String> = mutableListOf()
        val markedUnreadNotificationIds: MutableList<String> = mutableListOf()
        val serverUnreadNotificationIds: MutableSet<String> = DemoFixtureFactory.notifications()
            .filter { !it.isRead }
            .map { it.id }
            .toMutableSet()
        var nextNotificationUnreadCountOverride: UInt? = null
        var failNextMarkNotificationRead: Boolean = false
        var failNextMarkNotificationUnread: Boolean = false
        var threadDrafts: MutableMap<String, String> = mutableMapOf()
        var prefs: FfiAppPreferences = DemoFixtureFactory.defaultPreferences().copy(
            experimentalSpacesEnabled = experimentalSpacesEnabled,
        )
        var failNextUpdateAppPreferences: Boolean = false
        val folders: MutableList<FfiChatFolderSummary> = DemoFixtureFactory.folders().toMutableList()
        val rooms: List<FfiRoomSummary> = DemoFixtureFactory.rooms()

        // WP-M7-1b Spaces, Polls, RoomInterest, Comment Context & Collabora WOPI tracking
        var spacesList: MutableList<FfiSpaceSummary> = DemoFixtureFactory.spaces().toMutableList()
        var continueWorkingList: List<FfiContinueWorkingItem> = DemoFixtureFactory.continueWorkingItems()
        val pinnedCalls: MutableList<Pair<String, Boolean>> = mutableListOf()
        val savedLensStates: MutableMap<String, FfiSpaceLensState> = mutableMapOf()
        val votePollCalls: MutableList<Pair<String, List<String>>> = mutableListOf()
        val membershipRequestResponses: MutableList<Pair<String, String>> = mutableListOf()
        val acquiredRoomInterests: MutableList<Triple<ULong, String, FfiRoomKind>> = mutableListOf()
        val releasedRoomInterests: MutableList<ULong> = mutableListOf()
        val roomInterestSlotCalls: MutableList<Triple<String, String?, FfiRoomKind>> = mutableListOf()
        val activeRoomInterestSlots: MutableMap<String, Pair<String, FfiRoomKind>> = mutableMapOf()
        var clearAllRoomInterestSlotsCalls: Int = 0
        var nextLeaseId: ULong = 1uL
        var acquireRoomInterestGate: CompletableDeferred<Unit>? = null
        val contextFetchCalls: MutableList<Triple<String, String, UInt>> = mutableListOf()
        val wopiOpenCalls: MutableList<String> = mutableListOf()
        var wopiExpiresOffsetMs: Long = 3_600_000L
        var spaceDetailOverride: ((String) -> FfiSpaceDetail?)? = null
        var spaceDetailCallCount: Int = 0
        val resolvedLinkCalls: MutableList<String> = mutableListOf()
        var resolveAlkemioLinkOverride: ((String) -> FfiAlkemioLinkTarget)? = null
        val pdfFetchCalls: MutableList<String> = mutableListOf()
        val pdfReloadCalls: MutableList<String> = mutableListOf()
        var fetchDocumentPdfOverride: ((String) -> FfiCachedPdfDocument)? = null
        val evictedSpaces: MutableList<Pair<String, List<String>>> = mutableListOf()
        var notificationsOverride: List<uniffi.alkemio_ffi.FfiAlkemioNotificationItem>? = null
        var initialNotificationsUnreadCountOverride: UInt? = null
        var reloadDocumentPdfOverride: ((String) -> FfiCachedPdfDocument)? = null

        override suspend fun subscribeEvents(listener: FfiEventListener): EventSubscriptionHandle {
            this.listener = listener
            return object : EventSubscriptionHandle {
                override fun cancel() {}
            }
        }

        override suspend fun beginLogin(): FfiLoginRequest =
            FfiLoginRequest("https://alkem.io/oauth/auth", "state-123", "dev-1")

        override suspend fun completeLogin(code: String, state: String) {}
        override suspend fun restoreSession(): Boolean = restoreResult
        override suspend fun startSync() { startSyncCalls += 1 }
        override suspend fun stopSync() {}
        override suspend fun shutdown(timeoutMs: ULong?) { shutdownCalls += 1 }
        override suspend fun forceShutdown() {}
        override suspend fun logout() { logoutCalls += 1 }

        override fun cachedConversations(filter: FfiChatFilter, includeArchived: Boolean): List<FfiRoomSummary> {
            requestedFilters.add(filter)
            return roomsOverride ?: rooms
        }

        override fun badgeSummary(): FfiBadgeSummary = FfiBadgeSummary(2u, 6u, 1u)
        override fun effectiveBadgeCount(): UInt = 6u
        override fun appPreferences(): FfiAppPreferences = prefs
        override suspend fun updateAppPreferences(preferences: FfiAppPreferences): FfiAppPreferences {
            if (failNextUpdateAppPreferences) {
                failNextUpdateAppPreferences = false
                throw IllegalStateException("Preferences save failed")
            }
            prefs = preferences
            return preferences
        }

        override fun topReactionEmojis(limit: UInt): List<String> = listOf("👍", "🚀", "❤️")
        override fun listChatFolders(): List<FfiChatFolderSummary> = folders.toList()
        override suspend fun createChatFolder(title: String, iconEmoji: String?, roomUuids: List<String>): FfiChatFolder =
            FfiChatFolder("folder-new", FfiChatFolderKind.CUSTOM, title, iconEmoji, 5u, false, true)
        override suspend fun updateChatFolder(
            folderId: String,
            title: String?,
            iconEmoji: String?,
            clearIcon: Boolean,
            isHidden: Boolean?,
            showsUnreadCount: Boolean?,
        ): FfiChatFolder = FfiChatFolder(folderId, FfiChatFolderKind.CUSTOM, title, iconEmoji, 5u, isHidden ?: false, showsUnreadCount ?: true)
        override suspend fun deleteChatFolder(folderId: String) {}
        override suspend fun reorderChatFolders(orderedFolderIds: List<String>) {
            reorderedIds = orderedFolderIds
        }
        override suspend fun setChatFolderMembership(folderId: String, roomUuid: String, isMember: Boolean) {}
        override suspend fun markFolderRead(folderId: String): UInt = 0u
        override fun cachedTimeline(roomUuid: String, beforeTsMs: Long?, limit: UInt): List<FfiTimelineItem> {
            lastCachedTimelineLimit = limit
            return cachedTimelineOverride?.invoke(roomUuid, limit) ?: DemoFixtureFactory.timeline(roomUuid)
        }
        override fun cachedThread(roomUuid: String, threadRootUuid: String, limit: UInt): List<FfiTimelineItem> =
            cachedThreadOverride?.invoke(roomUuid, threadRootUuid)
                ?: DemoFixtureFactory.threadReplies(roomUuid, threadRootUuid)
        override suspend fun fetchRoomHistory(roomUuid: String, fromToken: String?, limit: UInt): FfiTimelinePage {
            fetchRoomHistoryCalls += 1
            return fetchRoomHistoryOverride?.invoke(roomUuid, fromToken)
                ?: FfiTimelinePage(DemoFixtureFactory.timeline(roomUuid), null, emptyList())
        }
        override suspend fun fetchThreadReplies(roomUuid: String, rootUuid: String, fromToken: String?, limit: UInt): FfiTimelinePage =
            fetchThreadRepliesOverride?.invoke(roomUuid, rootUuid)
                ?: FfiTimelinePage(DemoFixtureFactory.threadReplies(roomUuid, rootUuid), null, emptyList())
        override fun getThreadDraft(roomUuid: String, threadRootUuid: String): String? = threadDrafts[threadRootUuid]
        override fun saveThreadDraft(roomUuid: String, threadRootUuid: String, text: String): ULong {
            threadDrafts[threadRootUuid] = text
            return 1UL
        }
        override fun clearThreadDraft(roomUuid: String, threadRootUuid: String) {
            clearThreadDraftCalls += 1
            threadDrafts.remove(threadRootUuid)
        }

        override suspend fun sendTextMessage(
            roomUuid: String,
            plain: String,
            html: String?,
            replyToUuid: String?,
            threadRootUuid: String?,
            mentionUserIds: List<String>,
            mentionSpans: List<FfiMentionSpan>,
            mentionRoom: Boolean,
        ): FfiOutboxReceipt {
            sendTextCalls += 1
            sendTextGate?.await()
            if (failNextSendText) {
                failNextSendText = false
                throw FfiException.Network("offline")
            }
            sentMentionActorIds.add(mentionUserIds)
            sentTextMessages.add(roomUuid to plain)
            return FfiOutboxReceipt("txn-1", "ev-1")
        }
        override suspend fun sendMediaFile(req: FfiSendMediaRequest): FfiOutboxReceipt = FfiOutboxReceipt("txn-m", "ev-m")
        override suspend fun editMessage(
            roomUuid: String,
            targetUuid: String,
            plain: String,
            html: String?,
            mentionUserIds: List<String>,
            mentionSpans: List<FfiMentionSpan>,
            preservedLinks: List<FfiLinkSpan>,
            mentionRoom: Boolean,
        ): String = "ev-edit"
        override suspend fun forwardMessage(sourceRoomUuid: String, messageUuid: String, targetRoomUuid: String): FfiOutboxReceipt =
            FfiOutboxReceipt("txn-fwd", "ev-fwd")
        override suspend fun redactMessage(roomUuid: String, targetUuid: String, reason: String?): String = "red-1"
        override suspend fun toggleReaction(roomUuid: String, targetUuid: String, emojiKey: String): Boolean = true
        override suspend fun listMessageReactions(roomUuid: String, targetUuid: String): List<FfiReactionSender> =
            DemoFixtureFactory.sampleReactors()
        override fun listMessageReaders(roomUuid: String, messageUuid: String): List<FfiMessageReader> =
            DemoFixtureFactory.sampleReaders()
        override suspend fun fetchUrlPreview(url: String): FfiUrlPreview? = DemoFixtureFactory.urlPreviews()[url]
        override fun cachedActorPresence(): List<FfiActorPresence> = cachedPresenceEntries
        override suspend fun refreshActorPresence(actorUuid: String): FfiPresenceState? {
            refreshPresenceCalls.add(actorUuid)
            return refreshPresenceResponses[actorUuid]
        }

        override suspend fun markRead(
            roomUuid: String,
            eventUuid: String,
            isPrivate: Boolean,
            threadRootUuid: String?,
        ) {
            markReadGate?.await()
            if (failNextMarkRead) {
                failNextMarkRead = false
                throw FfiException.Network("transient markRead error")
            }
            markReadCalls.add(
                MarkReadCall(
                    roomUuid = roomUuid,
                    eventUuid = eventUuid,
                    isPrivate = isPrivate,
                    threadRootUuid = threadRootUuid,
                ),
            )
        }
        override suspend fun markRoomAsRead(roomUuid: String): Boolean = true
        override suspend fun setRoomPinned(roomUuid: String, pinned: Boolean) {}
        override suspend fun setRoomMuted(roomUuid: String, muted: Boolean) {}
        override suspend fun setRoomArchived(roomUuid: String, archived: Boolean) {}
        override suspend fun setRoomMarkedUnread(roomUuid: String, markedUnread: Boolean) {}
        override suspend fun leaveRoom(roomUuid: String) {}
        override fun saveDraft(
            roomUuid: String,
            text: String,
            replyToUuid: String?,
            threadRootUuid: String?,
            editingUuid: String?,
        ): ULong = 1UL
        override suspend fun searchMessages(term: String, roomUuids: List<String>?, limit: UInt, nextBatch: String?): FfiSearchResults =
            FfiSearchResults(emptyList(), 0UL, null)
        override fun quickSwitcherSearch(query: String, limit: UInt): List<FfiQuickSwitcherItem> = emptyList()
        override suspend fun searchUsers(term: String, limit: UInt): List<FfiUserDirectoryEntry> =
            DemoFixtureFactory.directoryUsers()
        override suspend fun openOrCreateDirect(peerActorUuid: String): String = "room-sofia"
        override suspend fun createGroup(name: String?, topic: String?, inviteeUuids: List<String>, avatarMxc: String?): String =
            "room-design"
        override suspend fun listMembers(roomUuid: String): List<FfiRoomMember> {
            listMembersCalls += 1
            return roomMembersOverride ?: DemoFixtureFactory.roomMembers()
        }
        override fun roomSharedContentCounts(roomUuid: String): FfiSharedContentCounts =
            DemoFixtureFactory.sharedContentCounts()
        override fun listRoomSharedContent(roomUuid: String, kind: FfiSharedContentKind, beforeTsMs: Long?, limit: UInt): List<FfiSharedContentItem> =
            DemoFixtureFactory.sharedContent(roomUuid, kind)
        override suspend fun listAlkemioNotifications(
            first: UInt,
            afterCursor: String?,
        ): FfiAlkemioNotificationsPage {
            val items = notificationsOverride ?: DemoFixtureFactory.notifications()
            return FfiAlkemioNotificationsPage(
                items = items,
                unreadCount = initialNotificationsUnreadCountOverride ?: items.count { !it.isRead }.toUInt(),
                endCursor = null,
                hasNextPage = false,
            )
        }

        override suspend fun markAlkemioNotificationsRead(notificationUuids: List<String>): UInt {
            if (failNextMarkNotificationRead) {
                failNextMarkNotificationRead = false
                throw FfiException.Network("offline")
            }
            markedReadNotificationIds.addAll(notificationUuids)
            serverUnreadNotificationIds.removeAll(notificationUuids.toSet())
            val override = nextNotificationUnreadCountOverride
            nextNotificationUnreadCountOverride = null
            return override ?: serverUnreadNotificationIds.size.toUInt()
        }

        override suspend fun markAlkemioNotificationsUnread(notificationUuids: List<String>): UInt {
            if (failNextMarkNotificationUnread) {
                failNextMarkNotificationUnread = false
                throw FfiException.Network("offline")
            }
            markedUnreadNotificationIds.addAll(notificationUuids)
            serverUnreadNotificationIds.addAll(notificationUuids)
            val override = nextNotificationUnreadCountOverride
            nextNotificationUnreadCountOverride = null
            return override ?: serverUnreadNotificationIds.size.toUInt()
        }

        override suspend fun getMyProfile(): FfiActorProfile {
            getMyProfileCalls += 1
            return DemoFixtureFactory.myProfile()
        }
        override suspend fun updateMyProfile(input: FfiUpdateActorProfileInput): FfiActorProfile =
            DemoFixtureFactory.myProfile().copy(displayName = input.displayName)
        override suspend fun uploadMyAvatar(bytes: ByteArray, mimeType: String, filename: String, aspectRatio: Double?): FfiActorProfile =
            DemoFixtureFactory.myProfile()
        override suspend fun removeMyAvatar(): FfiActorProfile = DemoFixtureFactory.myProfile()
        override suspend fun getAccountPrivacySettings(): FfiAccountPrivacySettings =
            DemoFixtureFactory.defaultAccountPrivacy()
        override suspend fun updateAccountPrivacySettings(settings: FfiAccountPrivacySettings): FfiAccountPrivacySettings = settings

        override suspend fun fetchMediaPath(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?): String =
            "/tmp/fake-avatar.png"
        override suspend fun fetchMediaPathTracked(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?, transferId: String, roomUuid: String?): String =
            "/tmp/fake-media.png"
        override suspend fun cancelMediaTransfer(transferId: String): Boolean = true

        override suspend fun joinCall(roomUuid: String, callId: String): FfiLiveKitJoin {
            joinCallRooms.add(roomUuid)
            joinCallIds.add(roomUuid to callId)
            val seq = ++joinCallTokenSeq
            joinCallGate?.await()
            return FfiLiveKitJoin(
                roomId = roomUuid,
                callId = callId,
                livekitUrl = "wss://livekit.example.org",
                jwt = "jwt-$seq",
                memberEventId = "ev-member-$seq",
                joinToken = "join-token-$seq",
            )
        }

        override suspend fun sendCallNotify(roomUuid: String, callId: String, joinToken: String, isVideo: Boolean): String {
            sendCallNotifyCalls.add(roomUuid to isVideo)
            return "ev-notify"
        }

        override suspend fun declineCall(roomUuid: String, notificationEventUuid: String, callId: String?): String {
            declineCallEvents.add(notificationEventUuid)
            return "ev-decline"
        }

        override suspend fun leaveCall(roomUuid: String) {
            unconditionalLeaveCallCount += 1
        }

        override suspend fun leaveCallAttempt(roomUuid: String, joinToken: String) {
            leaveCallAttempts.add(roomUuid to joinToken)
        }

        override suspend fun registerPushToken(
            transport: FfiPushTransport,
            deviceToken: String,
            userAgent: String?,
        ): String {
            registeredPushTokens.add(transport to deviceToken)
            return "push-sub-1"
        }

        override suspend fun resetPushBadge() {
            resetPushBadgeCalls += 1
        }

        override fun cachedSpaces(): List<FfiSpaceSummary> = spacesList.toList()
        override suspend fun listMySpaces(): List<FfiSpaceSummary> {
            listMySpacesCallCount += 1
            return spacesList.toList()
        }
        override suspend fun getSpaceDetail(spaceUuid: String): FfiSpaceDetail? {
            spaceDetailCallCount += 1
            spaceDetailOverride?.let { return it(spaceUuid) }
            val base = DemoFixtureFactory.spaceDetail(spaceUuid)
            return if (spaceUuid == "space-open-energy") {
                base.copy(
                    membership = base.membership.copy(
                        requestId = DemoFixtureFactory.DEMO_REQ_OPEN_ENERGY_1_ID,
                        requestAvailableEvents = listOf("ACCEPT", "CANCEL", "REJECT"),
                    ),
                )
            } else {
                base
            }
        }
        override suspend fun listSpacePosts(
            spaceUuid: String,
            stageUuid: String?,
            kinds: List<String>?,
            order: FfiPostOrder,
            first: UInt,
            after: String?,
        ): FfiPostPage {
            val all = DemoFixtureFactory.spacePosts(spaceUuid)
            val filtered = if (stageUuid == null) all else all.filter { it.stageId == stageUuid }
            return FfiPostPage(filtered, null, false)
        }
        override suspend fun getPostDetail(postUuid: String): FfiPostItem? =
            DemoFixtureFactory.spacePosts("space-climate-lab").firstOrNull { it.id == postUuid }
        override suspend fun listPostResponses(
            postUuid: String,
            mineOnly: Boolean,
            order: FfiPostOrder,
            first: UInt,
            after: String?,
        ): FfiPostPage = FfiPostPage(DemoFixtureFactory.postResponses(postUuid), null, false)
        override suspend fun listSpaceMembers(
            spaceUuid: String,
            terms: String?,
            first: UInt,
            after: String?,
        ): FfiSpaceMemberPage = FfiSpaceMemberPage(DemoFixtureFactory.spaceMembers(spaceUuid), null, false)
        override suspend fun listContinueWorking(limit: UInt): List<FfiContinueWorkingItem> =
            continueWorkingList.take(limit.toInt())
        override fun pinSpace(spaceUuid: String, pinned: Boolean) {
            pinnedCalls.add(spaceUuid to pinned)
            spacesList = spacesList.map { if (it.id == spaceUuid) it.copy(isPinnedLocal = pinned) else it }.toMutableList()
        }
        override fun getSpaceLensState(spaceUuid: String): FfiSpaceLensState? = savedLensStates[spaceUuid]
        override fun setSpaceLensState(state: FfiSpaceLensState) {
            savedLensStates[state.spaceId] = state
        }
        override suspend fun respondToMembershipRequest(requestUuid: String, event: String) {
            membershipRequestResponses.add(requestUuid to event)
        }
        override suspend fun votePoll(postUuid: String, optionUuids: List<String>): FfiPostItem {
            votePollCalls.add(postUuid to optionUuids)
            val post = DemoFixtureFactory.spacePosts("space-climate-lab").first { it.id == postUuid }
            val poll = post.poll!!
            return post.copy(
                poll = poll.copy(
                    myVotes = optionUuids,
                    totalVotes = (poll.totalVotes ?: 0u) + 1u,
                    options = poll.options.map { it.copy(mine = it.id in optionUuids) },
                ),
            )
        }
        override suspend fun openWopiDocument(documentUuid: String): FfiWopiDocumentSession {
            wopiOpenCalls.add(documentUuid)
            val base = DemoFixtureFactory.wopiSession(documentId = documentUuid)
            return base.copy(
                token = "tok-${wopiOpenCalls.size}",
                expiresAtMs = System.currentTimeMillis() + wopiExpiresOffsetMs,
            )
        }
        override suspend fun acquireRoomInterest(roomUuid: String, kind: FfiRoomKind): ULong {
            val lease = nextLeaseId++
            acquireRoomInterestGate?.await()
            acquiredRoomInterests.add(Triple(lease, roomUuid, kind))
            return lease
        }
        override suspend fun releaseRoomInterest(leaseId: ULong) {
            releasedRoomInterests.add(leaseId)
        }
        override suspend fun setRoomInterestSlot(slot: String, roomUuid: String?, kind: FfiRoomKind) {
            if (roomUuid != null) {
                acquireRoomInterestGate?.await()
                activeRoomInterestSlots[slot] = roomUuid to kind
            } else {
                activeRoomInterestSlots.remove(slot)
            }
            roomInterestSlotCalls.add(Triple(slot, roomUuid, kind))
        }
        override suspend fun clearAllRoomInterestSlots() {
            clearAllRoomInterestSlotsCalls += 1
            activeRoomInterestSlots.clear()
        }
        override suspend fun resolveAlkemioLink(rawUrl: String): FfiAlkemioLinkTarget {
            resolvedLinkCalls.add(rawUrl)
            resolveAlkemioLinkOverride?.let { return it(rawUrl) }
            return FfiAlkemioLinkTarget.ExternalUrl(rawUrl)
        }
        override suspend fun resolveDocumentTarget(documentUuid: String): FfiResolvedDocumentTarget =
            FfiResolvedDocumentTarget(
                id = documentUuid,
                kind = DocumentKind.PDF,
                title = "Resolved Document",
                url = "https://example.org/docs/$documentUuid",
                previewUrl = null,
                context = "Climate Lab",
                canRead = true,
                canEdit = false,
                discussionRoomId = "room-doc-discussion",
                contentFileUrl = "https://example.org/files/$documentUuid.pdf",
                contentFileMime = "application/pdf",
                contentFileSize = 428_512uL,
            )
        override suspend fun fetchDocumentPdf(documentUuid: String): FfiCachedPdfDocument {
            pdfFetchCalls.add(documentUuid)
            fetchDocumentPdfOverride?.let { return it(documentUuid) }
            return DemoFixtureFactory.cachedPdfDocument(documentId = documentUuid)
        }
        override suspend fun reloadDocumentPdf(documentUuid: String): FfiCachedPdfDocument {
            pdfReloadCalls.add(documentUuid)
            reloadDocumentPdfOverride?.let { return it(documentUuid) }
            fetchDocumentPdfOverride?.let { return it(documentUuid) }
            return DemoFixtureFactory.cachedPdfDocument(documentId = documentUuid)
        }
        override suspend fun evictSpaceLocalState(spaceUuid: String, spaceRoomUuids: List<String>) {
            evictedSpaces.add(spaceUuid to spaceRoomUuids)
        }
        override suspend fun fetchRoomMessageContext(
            roomUuid: String,
            eventUuid: String,
            limit: UInt,
        ): FfiRoomMessageContextPage {
            contextFetchCalls.add(Triple(roomUuid, eventUuid, limit))
            return FfiRoomMessageContextPage(
                items = DemoFixtureFactory.discussionTimeline(roomUuid),
                targetEventFound = true,
                startToken = "tok-start",
                endToken = "tok-end",
            )
        }

        // WP-M7-2b Spaces Phase 2 test hooks
        val savedDrafts = mutableMapOf<String, uniffi.alkemio_ffi.FfiSpacePostDraft>()
        val deletedDraftIds = mutableListOf<String>()
        val publishedDraftIds = mutableListOf<String>()
        var publishPostDraftOverride: (suspend (String) -> uniffi.alkemio_ffi.FfiCreatedPostResult)? = null
        val standaloneDocRequests = mutableListOf<uniffi.alkemio_ffi.FfiCreateStandaloneDocumentRequest>()
        val updatePostRequests = mutableListOf<uniffi.alkemio_ffi.FfiUpdatePostRequest>()
        val deletedPostIds = mutableListOf<String>()
        val postStatusCalls = mutableListOf<Triple<String, String, Boolean?>>()
        val reactToPostCalls = mutableListOf<Pair<String, String?>>()
        val searchQueries = mutableListOf<uniffi.alkemio_ffi.FfiAlkemioSearchQuery>()
        val applyCalls = mutableListOf<Pair<String, List<uniffi.alkemio_ffi.FfiSpaceApplicationAnswer>>>()
        val openedMentionCalls = mutableListOf<Pair<String, Boolean>>()
        var initialOpenedMentionIds: List<String> = emptyList()
        val watchedRooms = mutableMapOf<String, uniffi.alkemio_ffi.FfiWatchedSpaceRoom>()
        val liveContexts = mutableListOf<uniffi.alkemio_ffi.FfiSpaceLiveContext>()
        var spaceLiveListener: uniffi.alkemio_ffi.FfiSpaceLiveEventListener? = null
        var spaceLiveCancelled = false
        var platformForumOverride: uniffi.alkemio_ffi.FfiForumView? = DemoFixtureFactory.platformForum()
        var getPlatformForumCallCount = 0
        var listMySpacesCallCount = 0
        var listPostDraftsCallCount = 0
        var subscribeSpaceLiveEventsCallCount = 0
        var savePostDraftCallCount = 0
        var searchAlkemioOverride: ((uniffi.alkemio_ffi.FfiAlkemioSearchQuery) -> List<uniffi.alkemio_ffi.FfiAlkemioSearchBucket>)? = null

        override fun savePostDraft(draft: uniffi.alkemio_ffi.FfiSpacePostDraft): uniffi.alkemio_ffi.FfiSpacePostDraft {
            savePostDraftCallCount += 1
            val id = draft.id.ifBlank { "draft-${savedDrafts.size + 1}" }
            val stored = draft.copy(id = id)
            savedDrafts[id] = stored
            return stored
        }
        override fun listPostDrafts(spaceUuid: String?): List<uniffi.alkemio_ffi.FfiSpacePostDraft> {
            listPostDraftsCallCount += 1
            return savedDrafts.values.filter { spaceUuid == null || it.spaceId == spaceUuid }
        }
        override fun deletePostDraft(draftUuid: String): Boolean {
            deletedDraftIds.add(draftUuid)
            return savedDrafts.remove(draftUuid) != null
        }
        override suspend fun publishPostDraft(draftUuid: String): uniffi.alkemio_ffi.FfiCreatedPostResult {
            publishedDraftIds.add(draftUuid)
            publishPostDraftOverride?.let { return it(draftUuid) }
            val draft = savedDrafts.remove(draftUuid)
            val basePost = DemoFixtureFactory.spacePosts(draft?.spaceId ?: "space-climate-lab").first()
            return uniffi.alkemio_ffi.FfiCreatedPostResult(
                post = basePost.copy(
                    id = "post-created-$draftUuid",
                    title = draft?.title ?: "Created Post",
                    parentPostId = if (draft?.parentIsPost == true) draft.parentId else null,
                ),
                createdDocumentId = null,
                omissions = emptyList(),
            )
        }
        override suspend fun createStandaloneDocument(
            req: uniffi.alkemio_ffi.FfiCreateStandaloneDocumentRequest,
        ): uniffi.alkemio_ffi.FfiSpaceDocumentSummary {
            standaloneDocRequests.add(req)
            return uniffi.alkemio_ffi.FfiSpaceDocumentSummary(
                id = "doc-standalone-1",
                docType = req.docType,
                engine = "yjs",
                title = req.displayName,
                url = "https://example.org/docs/doc-standalone-1",
                previewUrl = null,
                canRead = true,
                canEdit = true,
                updatedAtMs = 1_766_200_000_000L,
            )
        }
        override suspend fun updatePost(req: uniffi.alkemio_ffi.FfiUpdatePostRequest): FfiPostItem {
            updatePostRequests.add(req)
            val base = DemoFixtureFactory.spacePosts("space-climate-lab").first { it.id == req.postId }
            return base.copy(
                title = req.displayName ?: base.title,
                tagline = req.tagline ?: base.tagline,
                description = req.description ?: base.description,
                commentsEnabled = req.commentsEnabled ?: base.commentsEnabled,
            )
        }
        override suspend fun deletePost(postUuid: String): String {
            deletedPostIds.add(postUuid)
            return postUuid
        }
        override suspend fun setPostStatus(postUuid: String, event: String, notify: Boolean?): FfiPostItem {
            postStatusCalls.add(Triple(postUuid, event, notify))
            val base = DemoFixtureFactory.spacePosts("space-climate-lab").first { it.id == postUuid }
            val next = if (event.equals("archive", ignoreCase = true)) {
                uniffi.alkemio_ffi.FfiPostStatus.ARCHIVED
            } else {
                uniffi.alkemio_ffi.FfiPostStatus.PUBLISHED
            }
            return base.copy(status = next)
        }
        override suspend fun reactToPost(postUuid: String, emoji: String?): uniffi.alkemio_ffi.FfiPostReactionSummary {
            reactToPostCalls.add(postUuid to emoji)
            return uniffi.alkemio_ffi.FfiPostReactionSummary(
                postId = postUuid,
                total = if (emoji == null) 8u else 10u,
                emojis = listOfNotNull("👍", emoji).distinct(),
                myReactionEmoji = emoji,
                allowed = listOf("👍", "❤️", "🎉", "💡", "👏"),
            )
        }
        override suspend fun searchAlkemio(
            query: uniffi.alkemio_ffi.FfiAlkemioSearchQuery,
        ): List<uniffi.alkemio_ffi.FfiAlkemioSearchBucket> {
            searchQueries.add(query)
            searchAlkemioOverride?.let { return it(query) }
            return DemoFixtureFactory.searchResults(
                query = query.terms.joinToString(" "),
                scopeSpaceId = query.scopeId,
                category = query.categories.firstOrNull(),
            )
        }
        override suspend fun applyToSpace(
            spaceUuid: String,
            answers: List<uniffi.alkemio_ffi.FfiSpaceApplicationAnswer>,
        ): uniffi.alkemio_ffi.FfiSpaceApplicationResult {
            applyCalls.add(spaceUuid to answers)
            return uniffi.alkemio_ffi.FfiSpaceApplicationResult(
                spaceId = spaceUuid,
                status = uniffi.alkemio_ffi.FfiSpaceMembershipStatus.APPLIED,
                requestId = "req-applied-1",
            )
        }
        override fun markActivityItemOpened(notificationUuid: String, opened: Boolean) {
            openedMentionCalls.add(notificationUuid to opened)
        }
        override fun listOpenedActivityItemIds(): List<String> = initialOpenedMentionIds
        override suspend fun subscribeSpaceLiveEvents(
            listener: uniffi.alkemio_ffi.FfiSpaceLiveEventListener,
        ): EventSubscriptionHandle {
            subscribeSpaceLiveEventsCallCount += 1
            spaceLiveListener = listener
            return object : EventSubscriptionHandle {
                override fun cancel() {
                    spaceLiveCancelled = true
                }
            }
        }
        override suspend fun getPlatformForum(): uniffi.alkemio_ffi.FfiForumView? {
            getPlatformForumCallCount += 1
            return platformForumOverride
        }
        override suspend fun setRoomWatched(
            roomUuid: String,
            spaceUuid: String,
            kind: FfiRoomKind,
            title: String,
            watched: Boolean,
        ) {
            if (watched) {
                watchedRooms[roomUuid] = uniffi.alkemio_ffi.FfiWatchedSpaceRoom(
                    roomId = roomUuid,
                    spaceId = spaceUuid,
                    kind = kind,
                    title = title,
                    watchedAtMs = 1_766_200_000_000L,
                )
            } else {
                watchedRooms.remove(roomUuid)
            }
        }
        override fun isRoomWatched(roomUuid: String): Boolean = roomUuid in watchedRooms
        override fun listWatchedSpaceRooms(spaceUuid: String?): List<uniffi.alkemio_ffi.FfiWatchedSpaceRoom> =
            watchedRooms.values.filter { spaceUuid == null || it.spaceId == spaceUuid }
        override suspend fun setLiveContext(context: uniffi.alkemio_ffi.FfiSpaceLiveContext) {
            liveContexts.add(context)
        }

        override fun close() {}
    }

    @Test
    fun bootstrapRestoresSessionAndLoadsMyProfileImmediately() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val localPrefs = InMemoryLocalPreferencesStore(lastFolderId = "groups")
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = localPrefs,
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
        )

        store.bootstrap()
        advanceUntilIdle()

        val state = store.uiState.value
        assertEquals(SessionState.SignedIn, state.sessionState)
        assertEquals(1, gateway.getMyProfileCalls)
        assertNotNull(state.myProfile)
        assertEquals("Elena Vance", state.myProfile?.displayName)
        assertEquals(1, gateway.startSyncCalls)
        assertEquals("groups", state.selectedFolderId)
        assertEquals(6, state.rooms.size)
    }

    @Test
    fun signInAndSignOutLifecycleWorksCleanly() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = false)
        val localPrefs = InMemoryLocalPreferencesStore()
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = localPrefs,
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
        )

        store.bootstrap()
        advanceUntilIdle()
        assertEquals(SessionState.SignedOut, store.uiState.value.sessionState)

        val customConfig = AppConnectionConfig(homeserverUrl = "https://dev.alkem.io")
        store.signIn(customConfig)
        advanceUntilIdle()

        assertEquals(SessionState.SignedIn, store.uiState.value.sessionState)
        assertEquals("https://dev.alkem.io", localPrefs.loadConnectionConfig().homeserverUrl)
        assertEquals(1, gateway.getMyProfileCalls)

        // Core event listener updates sync status cleanly
        gateway.listener?.onEvent(FfiCoreEvent.SyncStatusChanged(FfiSyncStatus.Syncing))
        advanceUntilIdle()
        assertEquals(FfiSyncStatus.Syncing, store.uiState.value.syncStatus)

        // Sign out invokes logout() + shutdown() and clears session state
        val shutdownBeforeLogout = gateway.shutdownCalls
        store.signOut()
        advanceUntilIdle()
        assertEquals(SessionState.SignedOut, store.uiState.value.sessionState)
        assertEquals(1, gateway.logoutCalls)
        assertEquals(shutdownBeforeLogout + 1, gateway.shutdownCalls)
        assertNull(store.uiState.value.myProfile)

        // Late event from stale listener epoch is ignored
        gateway.listener?.onEvent(FfiCoreEvent.SyncStatusChanged(FfiSyncStatus.Connecting))
        advanceUntilIdle()
        assertEquals(FfiSyncStatus.Idle, store.uiState.value.syncStatus)
    }

    @Test
    fun cancelledOAuthSignInReturnsToSignedOutWithoutErrorBanner() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = false)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(behavior = { throw OAuthError.Cancelled() }),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
        )

        store.signIn(AppConnectionConfig())
        advanceUntilIdle()

        assertEquals(SessionState.SignedOut, store.uiState.value.sessionState)
        assertNull(store.uiState.value.errorBanner)
    }

    @Test
    fun folderSelectionPersistsAndFolderReorderUpdatesOrder() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val localPrefs = InMemoryLocalPreferencesStore()
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = localPrefs,
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
        )

        store.bootstrap()
        advanceUntilIdle()

        store.selectFolder("folder-work")
        advanceUntilIdle()
        assertEquals("folder-work", localPrefs.loadLastSelectedFolderId())
        assertTrue(gateway.requestedFilters.contains(FfiChatFilter.Folder("folder-work")))

        store.reorderChatFolders("folder-work", "unread")
        advanceUntilIdle()
        assertEquals(
            listOf("all", "folder-work", "unread", "people", "groups"),
            gateway.reorderedIds,
        )
    }

    @Test
    fun bootstrapOnceIsIdempotentAndRecoversFreshViewModelAfterProcessDeath() = runTest(testDispatcher) {
        var restoreCalls = 0
        val gateway = FakeGateway(restoreResult = true)
        val localPrefs = InMemoryLocalPreferencesStore()

        // First ViewModel instance: calling bootstrapOnce() twice (e.g., rotation) only runs once
        val store1 = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = localPrefs,
            clientFactory = { _, _ ->
                restoreCalls += 1
                gateway
            },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store1.bootstrapOnce()
        store1.bootstrapOnce()
        advanceUntilIdle()
        assertEquals(SessionState.SignedIn, store1.uiState.value.sessionState)
        assertEquals(1, restoreCalls)

        // Fresh ViewModel after Android process death: bootstrapOnce() restores cleanly instead of sticking on Restoring
        val store2 = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = localPrefs,
            clientFactory = { _, _ ->
                restoreCalls += 1
                gateway
            },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        assertEquals(SessionState.Restoring, store2.uiState.value.sessionState)
        store2.bootstrapOnce()
        advanceUntilIdle()
        assertEquals(SessionState.SignedIn, store2.uiState.value.sessionState)
        assertEquals(2, restoreCalls)
    }

    @Test
    fun userFacingErrorExhaustiveAndJargonFree() {
        val errors: List<FfiException> = listOf(
            FfiException.InvalidArgument("bad matrix room"),
            FfiException.Unauthenticated("token expired"),
            FfiException.SecondFactorRequired(),
            FfiException.Forbidden("M_FORBIDDEN"),
            FfiException.NotFound("M_NOT_FOUND"),
            FfiException.Network("reqwest dns error"),
            FfiException.Unavailable("HTTP 503"),
            FfiException.Storage("sqlite busy"),
            FfiException.RateLimited(5000UL),
            FfiException.Internal("panic"),
        )
        for (err in errors) {
            val msg = UserFacingError.message(err)
            assertTrue("Message must be non-blank", msg.isNotBlank())
            assertFalse("Must not leak Matrix jargon: $msg", msg.contains("Matrix", ignoreCase = true))
            assertFalse("Must not leak OAuth jargon: $msg", msg.contains("OAuth", ignoreCase = true))
            assertFalse("Must not leak SQLite jargon: $msg", msg.contains("sqlite", ignoreCase = true))
        }

        assertEquals(
            "Something went wrong. Try again.",
            UserFacingError.sanitizeBannerMessage("HTTP 503 <!doctype html>"),
        )
        assertEquals(
            "Something went wrong. Try again.",
            UserFacingError.sanitizeBannerMessage("Failed connecting to https://internal.alkem.io/graphql"),
        )
        assertEquals(
            "Unable to send right now.",
            UserFacingError.sanitizeBannerMessage("Unable to send right now."),
        )
    }

    @Test
    fun mentionsTrackExactChosenActorIdsAndPruneWhenEditedOut() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        // Pick second duplicate "Alex" -> sends strictly actor-alex-2
        store.updateComposerText("Hi @al")
        store.insertMention(actorId = "actor-alex-2", displayName = "Alex")
        assertEquals("Hi @Alex ", store.uiState.value.composerText)
        assertEquals(listOf("actor-alex-2"), store.uiState.value.pendingMentions.map { it.actorId })

        // Pick "Ann" then edit it to "@Anna" -> Ann must be pruned (no prefix false-positive!)
        store.updateComposerText("${store.uiState.value.composerText}@an")
        store.insertMention(actorId = "actor-ann", displayName = "Ann")
        assertEquals(listOf("actor-alex-2", "actor-ann"), store.uiState.value.pendingMentions.map { it.actorId })

        store.updateComposerText("Hi @Alex and @Anna")
        assertEquals(listOf("actor-alex-2"), store.uiState.value.pendingMentions.map { it.actorId })

        store.sendCurrentMessage()
        advanceUntilIdle()

        assertEquals(listOf(listOf("actor-alex-2")), gateway.sentMentionActorIds)
        assertTrue(store.uiState.value.pendingMentions.isEmpty())
    }

    @Test
    fun roomSwitchClosesThreadResetsVoiceRecordingAndDeletesDiscardedTempFiles() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        val rootMsg = store.uiState.value.timeline.first()
        store.openThread(rootMsg)
        advanceUntilIdle()
        store.updateThreadComposerText("Unfinished thread draft")
        store.setRecordingVoiceNote(true)

        val stagedDir = File(createTempDirectory("staged-test").toFile(), "staged_uploads").apply { mkdirs() }
        val tempFile = File(stagedDir, "draft-photo.png").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        store.stagePickedFile(PickedLocalFile(tempFile, "draft-photo.png", "image/png", 3L))
        assertTrue(tempFile.exists())

        // Switch room -> closes Thread inspector, clears thread draft & recording flag, cleans temp file
        store.selectRoom("room-sofia")
        advanceUntilIdle()

        val state = store.uiState.value
        assertEquals("room-sofia", state.selectedRoomId)
        assertEquals(InspectorMode.None, state.inspectorMode)
        assertNull(state.activeThreadRoot)
        assertEquals("", state.threadComposerText)
        assertFalse(state.isRecordingVoiceNote)
        assertFalse("Discarded staged temp upload must be deleted", tempFile.exists())
    }

    @Test
    fun threadReplyPreservesDraftOnFailureAndClearsAfterSuccess() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        val root1 = store.uiState.value.timeline[0]
        val root2 = store.uiState.value.timeline[1]
        store.openThread(root1)
        advanceUntilIdle()
        store.updateThreadComposerText("Important reply")

        // Opening another thread immediately clears previous threadComposerText
        store.openThread(root2)
        assertEquals("", store.uiState.value.threadComposerText)
        advanceUntilIdle()

        // Failed send preserves threadComposerText and never clears persisted draft
        store.updateThreadComposerText("Retryable reply")
        gateway.failNextSendText = true
        store.sendThreadReply()
        advanceUntilIdle()

        assertEquals("Retryable reply", store.uiState.value.threadComposerText)
        assertEquals(0, gateway.clearThreadDraftCalls)
        assertNotNull(store.uiState.value.errorBanner)

        // Successful send clears both UI composer text and persisted draft
        store.sendThreadReply()
        advanceUntilIdle()
        assertEquals("", store.uiState.value.threadComposerText)
        assertEquals(1, gateway.clearThreadDraftCalls)
    }

    @Test
    fun jumpToMessagePaginatesBackForUnloadedHistoryAndDeletesSentTempMedia() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val baseItems = DemoFixtureFactory.timeline("room-design")
        val olderMsg = baseItems.first().copy(id = "older-history-msg", matrixEventId = "\$older")
        var allowOlderHistory = false
        var paginated = false
        gateway.cachedTimelineOverride = { _, _ ->
            if (paginated) listOf(olderMsg) + baseItems else baseItems
        }
        gateway.fetchRoomHistoryOverride = { _, _ ->
            if (allowOlderHistory) {
                paginated = true
                FfiTimelinePage(listOf(olderMsg), "batch-2", emptyList())
            } else {
                FfiTimelinePage(baseItems, "batch-1", emptyList())
            }
        }

        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        // older-history-msg is not in initially loaded timeline; jumpToMessage must paginate back
        assertFalse(store.uiState.value.timeline.any { it.id == "older-history-msg" })
        allowOlderHistory = true
        val historyCallsBefore = gateway.fetchRoomHistoryCalls
        val nonceBefore = store.uiState.value.jumpToMessageNonce
        store.jumpToMessage("older-history-msg")
        advanceUntilIdle()

        assertTrue("jumpToMessage should paginate back", gateway.fetchRoomHistoryCalls > historyCallsBefore)
        assertTrue("Target message should now be in loaded timeline", store.uiState.value.timeline.any { it.id == "older-history-msg" })
        assertTrue("jumpToMessageNonce should advance when loaded", store.uiState.value.jumpToMessageNonce > nonceBefore + 1L)

        // Verify staged media temp file is cleaned up after sendMediaFile succeeds
        val stagedDir = File(createTempDirectory("send-media-test").toFile(), "staged_uploads").apply { mkdirs() }
        val uploadFile = File(stagedDir, "upload.png").apply { writeBytes(byteArrayOf(9, 8, 7)) }
        store.stagePickedFile(PickedLocalFile(uploadFile, "upload.png", "image/png", 3L))
        store.sendCurrentMessage()
        advanceUntilIdle()
        assertFalse("Temp upload file should be deleted after successful send", uploadFile.exists())
    }

    @Test
    fun jumpToMessagePagesPastFivePagesPreservesExpandedLimitAndSurfacesNotFound() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val baseItems = DemoFixtureFactory.timeline("room-design")
        val targetMsg = baseItems.first().copy(id = "deep-history-msg", matrixEventId = "\$deep", timestampMs = 1000L)
        var pageNum = 0
        var pagingEnabled = false
        gateway.cachedTimelineOverride = { _, _ ->
            if (pageNum >= 7) listOf(targetMsg) + baseItems else baseItems
        }
        gateway.fetchRoomHistoryOverride = { _, _ ->
            if (!pagingEnabled) {
                FfiTimelinePage(baseItems, "init", emptyList())
            } else {
                pageNum += 1
                val filler = baseItems.first().copy(
                    id = "page-$pageNum",
                    matrixEventId = "\$p-$pageNum",
                    timestampMs = 10_000L - pageNum * 100L,
                )
                if (pageNum < 7) {
                    FfiTimelinePage(listOf(filler), "token-$pageNum", emptyList())
                } else {
                    FfiTimelinePage(listOf(targetMsg), null, emptyList())
                }
            }
        }

        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        pagingEnabled = true
        store.jumpToMessage("deep-history-msg")
        advanceUntilIdle()

        assertEquals(7, pageNum)
        assertFalse(store.uiState.value.isJumpingToMessage)
        assertTrue(store.uiState.value.timeline.any { it.id == "deep-history-msg" })
        val expandedLimit = gateway.lastCachedTimelineLimit
        assertTrue("Expanded limit should be > 80u, got $expandedLimit", expandedLimit > 80u)

        // Subsequent TimelineUpdated refresh must keep the expanded limit rather than shrinking back to 80
        gateway.listener?.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(expandedLimit, gateway.lastCachedTimelineLimit)

        // Jumping to a missing message after history ends clears highlight and surfaces ClarityStrings.errorNotFound
        gateway.fetchRoomHistoryOverride = { _, _ -> FfiTimelinePage(emptyList(), null, emptyList()) }
        store.jumpToMessage("non-existent-msg")
        advanceUntilIdle()
        assertNull(store.uiState.value.highlightedMessageId)
        assertNull(store.uiState.value.jumpToMessageId)
        assertFalse(store.uiState.value.isJumpingToMessage)
        assertEquals(ClarityStrings.errorNotFound, store.uiState.value.errorBanner)
    }

    @Test
    fun threadReplyDoubleTapGuardPreventsDuplicateInFlightSends() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        store.openThread(store.uiState.value.timeline.first())
        advanceUntilIdle()
        store.updateThreadComposerText("Single thread reply")

        val gate = CompletableDeferred<Unit>()
        gateway.sendTextGate = gate
        store.sendThreadReply()
        store.sendThreadReply() // Double-tap while first send is in-flight
        assertTrue(store.uiState.value.isSendingCurrentThread)

        // Switching to another thread root must NOT be blocked by Thread 1's in-flight send
        val secondRoot = store.uiState.value.timeline[1]
        store.openThread(secondRoot)
        assertFalse(store.uiState.value.isSendingCurrentThread)

        gate.complete(Unit)
        advanceUntilIdle()

        assertEquals(1, gateway.sendTextCalls)
        assertTrue(store.uiState.value.sendingThreadRootIds.isEmpty())
    }

    @Test
    fun jumpToMessageDistinguishesNetworkErrorFromNotFound() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        var failHistory = false
        gateway.fetchRoomHistoryOverride = { _, _ ->
            if (failHistory) throw FfiException.Network("socket timeout")
            FfiTimelinePage(DemoFixtureFactory.timeline("room-design"), null, emptyList())
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        failHistory = true
        store.jumpToMessage("unloaded-msg")
        advanceUntilIdle()

        assertEquals(ClarityStrings.errorOffline, store.uiState.value.errorBanner)
        assertFalse(store.uiState.value.isJumpingToMessage)
        assertNull(store.uiState.value.highlightedMessageId)
    }

    @Test
    fun callLifecycleFencesSupersededJoinsUsesLeaveCallAttemptAndBlocksAiRooms() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        var connectCalls = 0
        var disconnectCalls = 0
        var serviceStarts = 0
        var serviceStops = 0
        val fakeTransport = object : CallTransport {
            override val supportsLiveCalls = true
            private val _events = MutableSharedFlow<CallTransportEvent>(extraBufferCapacity = 16)
            override val events: SharedFlow<CallTransportEvent> = _events.asSharedFlow()
            override suspend fun connect(livekitUrl: String, jwt: String, enableMic: Boolean, enableCamera: Boolean) {
                connectCalls += 1
            }
            override suspend fun setMicEnabled(enabled: Boolean) {}
            override suspend fun setCameraEnabled(enabled: Boolean) {}
            override suspend fun flipCamera() {}
            override suspend fun startScreenShare(mediaProjectionPermissionResultData: android.content.Intent) {}
            override suspend fun stopScreenShare() {}
            override fun selectAudioRoute(route: CallAudioRoute) {}
            override fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override suspend fun disconnect() { disconnectCalls += 1 }
        }
        val fakeService = object : CallServiceController {
            override fun startCallService(roomTitle: String, includeCamera: Boolean, includeScreenShare: Boolean) {
                serviceStarts += 1
            }
            override fun stopCallService() { serviceStops += 1 }
        }

        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            callTransport = fakeTransport,
            callServiceController = fakeService,
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // AI rooms must never allow starting calls
        val aiRoom = store.uiState.value.allNonArchivedRooms.first { it.isVirtualContributor }
        assertFalse(store.canStartCall(aiRoom))
        store.startOrJoinCall(aiRoom.id, withVideo = false)
        advanceUntilIdle()
        assertNull(store.uiState.value.activeCall)

        // Fresh call in room-design -> uses prod MatrixRTC callId = "", joins, connects, fires sendCallNotify
        store.startOrJoinCall("room-design", withVideo = true)
        advanceUntilIdle()
        assertEquals(FfiCallConnectionState.CONNECTED, store.uiState.value.activeCall?.connectionState)
        assertEquals(FfiCallSurfaceMode.STAGE, store.uiState.value.callSurfaceMode)
        assertEquals(listOf("room-design" to ""), gateway.joinCallIds)
        assertEquals(1, connectCalls)
        assertEquals(1, serviceStarts)
        assertEquals(listOf("room-design" to true), gateway.sendCallNotifyCalls)

        // Minimizing switches single surface to MINIMIZED_CARD
        store.setCallStageExpanded(false)
        assertEquals(FfiCallSurfaceMode.MINIMIZED_CARD, store.uiState.value.callSurfaceMode)

        // Hangup uses leaveCallAttempt(roomId, joinToken), NEVER unconditional leaveCall
        store.leaveActiveCall()
        advanceUntilIdle()
        assertNull(store.uiState.value.activeCall)
        assertEquals(FfiCallSurfaceMode.HIDDEN, store.uiState.value.callSurfaceMode)
        assertEquals(0, gateway.unconditionalLeaveCallCount)
        assertEquals(listOf("room-design" to "join-token-1"), gateway.leaveCallAttempts)
        assertEquals(1, disconnectCalls)
        assertEquals(1, serviceStops)

        // Superseded join rolls back cleanly via leaveCallAttempt with exact joinToken
        val joinGate = CompletableDeferred<Unit>()
        gateway.joinCallGate = joinGate
        store.startOrJoinCall("room-design", withVideo = false)
        testScheduler.runCurrent()
        gateway.joinCallGate = null
        store.startOrJoinCall("room-sofia", withVideo = false)
        joinGate.complete(Unit)
        advanceUntilIdle()

        assertEquals("room-sofia", store.uiState.value.activeCall?.roomId)
        assertTrue(gateway.leaveCallAttempts.contains("room-design" to "join-token-2"))
        assertEquals(0, gateway.unconditionalLeaveCallCount)

        // Joining room-release (already has activeCallId = "call-sync") reuses it verbatim & skips duplicate notify
        val notifyCountBefore = gateway.sendCallNotifyCalls.size
        store.startOrJoinCall("room-release", withVideo = false)
        advanceUntilIdle()
        assertEquals("room-release", store.uiState.value.activeCall?.roomId)
        assertEquals("call-sync", store.uiState.value.activeCall?.callId)
        assertEquals(notifyCountBefore, gateway.sendCallNotifyCalls.size)
    }

    @Test
    fun callLayoutPreservesUserGridChoiceAcrossSpeakerUpdatesAndQueuesColdStartDeepLinks() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val eventsFlow = MutableSharedFlow<CallTransportEvent>(extraBufferCapacity = 16)
        val fakeTransport = object : CallTransport {
            override val supportsLiveCalls = true
            override val events: SharedFlow<CallTransportEvent> = eventsFlow.asSharedFlow()
            override suspend fun connect(livekitUrl: String, jwt: String, enableMic: Boolean, enableCamera: Boolean) {}
            override suspend fun setMicEnabled(enabled: Boolean) {}
            override suspend fun setCameraEnabled(enabled: Boolean) {}
            override suspend fun flipCamera() {}
            override suspend fun startScreenShare(mediaProjectionPermissionResultData: android.content.Intent) {
                throw IllegalStateException("capture denied")
            }
            override suspend fun stopScreenShare() {}
            override fun selectAudioRoute(route: CallAudioRoute) {}
            override fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override suspend fun disconnect() {}
        }

        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            callTransport = fakeTransport,
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )

        // Cold-start notification deep link before SignedIn is queued and applied once signed in
        store.handleNotificationDeepLink(roomId = "room-sofia", rawUrl = null)
        assertNull(store.uiState.value.selectedRoomId)

        store.bootstrap()
        advanceUntilIdle()
        assertEquals("room-sofia", store.uiState.value.selectedRoomId)

        // Start call and emit a remote sharer -> auto-focuses SHARE_FOCUS
        store.startOrJoinCall("room-design", withVideo = false)
        advanceUntilIdle()
        val sharerList = listOf(
            CallParticipantSnapshot("me", "You", isLocal = true),
            CallParticipantSnapshot("peer-1", "Marcus", hasScreenShare = true, isSpeaking = false),
        )
        eventsFlow.tryEmit(CallTransportEvent.ParticipantsChanged(sharerList))
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.SHARE_FOCUS, store.uiState.value.activeCall?.layoutMode)

        // User switches to GRID -> subsequent active-speaker update MUST NOT overwrite GRID
        store.setCallLayoutMode(FfiCallLayoutMode.GRID)
        eventsFlow.tryEmit(
            CallTransportEvent.ParticipantsChanged(
                sharerList.map { if (it.id == "peer-1") it.copy(isSpeaking = true) else it },
            ),
        )
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.GRID, store.uiState.value.activeCall?.layoutMode)

        // Failed local screen share cleanly reverts hasScreenShare & layoutMode
        store.startCallScreenShare(android.content.Intent())
        advanceUntilIdle()
        assertFalse(store.uiState.value.activeCall?.isScreenSharing == true)
        assertFalse(store.uiState.value.activeCall?.participants?.any { it.isLocal && it.hasScreenShare } == true)
        assertEquals(FfiCallLayoutMode.GRID, store.uiState.value.activeCall?.layoutMode)
    }

    @Test
    fun incomingCallRingAcceptDeclineAndPushRegistrationDeepLinkRouting() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val localPrefs = InMemoryLocalPreferencesStore()
        val fakeTokenProvider = object : PushTokenProvider {
            override suspend fun fetchCurrentToken(): String = "fcm-token-abc"
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = localPrefs,
            clientFactory = { _, _ -> gateway },
            pushTokenRegistrar = PushTokenRegistrar(localPrefs, fakeTokenProvider),
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        // Before sign-in, notification permission prompt must stay false
        assertFalse(store.shouldPromptNotificationsPermission())

        store.bootstrap()
        advanceUntilIdle()
        assertTrue(store.shouldPromptNotificationsPermission())
        store.markNotificationsPermissionPrompted()
        assertFalse(store.shouldPromptNotificationsPermission())

        // Token registered once on sign-in, deduplicated on resume
        assertEquals(listOf(FfiPushTransport.FCM to "fcm-token-abc"), gateway.registeredPushTokens)
        store.onAppResumed()
        advanceUntilIdle()
        assertEquals(1, gateway.registeredPushTokens.size)
        assertTrue(gateway.resetPushBadgeCalls >= 2)

        // Incoming call ring -> Decline sends declineCall and clears banner
        val now = System.currentTimeMillis()
        gateway.listener?.onEvent(
            FfiCoreEvent.IncomingCall(
                roomId = "room-sofia",
                callerId = "demo-sofia",
                callerName = "Sofia Lind",
                callId = "call-99",
                isVideo = true,
                eventId = "ev-ring-99",
                timestampMs = now,
                expiresAtMs = now + 60_000L,
                memberEventId = null,
            ),
        )
        advanceUntilIdle()
        assertEquals("call-99", store.uiState.value.incomingCall?.callId)
        store.declineIncomingCall()
        advanceUntilIdle()
        assertNull(store.uiState.value.incomingCall)
        assertEquals(listOf("ev-ring-99"), gateway.declineCallEvents)

        // Deep-link router enforces same-origin HTTPS and app scheme
        assertEquals(
            PushDeepLinkTarget.OpenChat("room-design"),
            PushDeepLinkRouter.routeUrl("https://alkem.io/chat/room-design", "https://alkem.io"),
        )
        assertEquals(
            PushDeepLinkTarget.OpenChat("room-sofia"),
            PushDeepLinkRouter.routeUrl("io.alkem.messenger://chat/room-sofia", "https://alkem.io"),
        )
        assertEquals(
            PushDeepLinkTarget.OpenExternalUrl("https://alkem.io/spaces/climate-lab"),
            PushDeepLinkRouter.routeUrl("https://alkem.io/spaces/climate-lab", "https://alkem.io"),
        )
        assertEquals(
            PushDeepLinkTarget.None,
            PushDeepLinkRouter.routeUrl("https://evil.example.org/chat/room-design", "https://alkem.io"),
        )
        assertEquals(
            PushDeepLinkTarget.None,
            PushDeepLinkRouter.routeUrl("javascript:alert(1)", "https://alkem.io"),
        )

        // Notification deep link selects exact room
        store.handleNotificationDeepLink(roomId = null, rawUrl = "https://alkem.io/chat/room-sofia")
        assertEquals("room-sofia", store.uiState.value.selectedRoomId)
        assertEquals("04:14", CallContractHelpers.formatCallElapsedDuration(254L))
    }

    @Test
    fun notificationsContainTypedDocumentTargetsAndMemoLifecycleWorks() = runTest(testDispatcher) {
        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-memo-test").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            demoScene = "phone-activity",
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        val notifications = store.uiState.value.alkemioNotifications
        assertEquals(4, notifications.size)
        val memoTarget = notifications[0].documentTarget
        assertEquals("doc-memo-policy", memoTarget?.id)
        assertEquals(uniffi.alkemio_ffi.DocumentKind.MEMO, memoTarget?.kind)
        val boardTarget = notifications[1].documentTarget
        assertEquals("doc-board-system", boardTarget?.id)
        assertEquals(uniffi.alkemio_ffi.DocumentKind.WHITEBOARD, boardTarget?.kind)
        assertNull(notifications[2].documentTarget)

        // Open native Memo document, edit, search, export Markdown, and close cleanly
        store.openMemoDocument(
            documentId = memoTarget!!.id,
            title = memoTarget.title,
            browserUrl = memoTarget.url,
            openInlineInPhoneShell = true,
        )
        assertEquals("doc-memo-policy", store.uiState.value.activePhoneMemoId)
        val opened = store.uiState.value.openMemos["doc-memo-policy"]
        assertEquals("Climate Lab Policy Sprint", opened?.title)

        store.memoReplace("doc-memo-policy", 0, null, 0, 0, "[Mobile] ")
        val md = store.memoExportMarkdown("doc-memo-policy")
        assertTrue(md.contains("[Mobile] "))

        store.memoSetFindQuery("doc-memo-policy", "Telemetry")
        assertTrue(store.memoFindNext("doc-memo-policy") >= 0)

        store.closeMemoDocument("doc-memo-policy")
        assertNull(store.uiState.value.activePhoneMemoId)
        assertTrue(store.uiState.value.openMemos.isEmpty())
    }

    @Test
    fun liveMemoSessionParksAfterEveryPullToRearmDocumentChangedLatch() = runTest(testDispatcher) {
        var docEventListener: uniffi.alkemio_ffi.FfiDocumentEventListener? = null
        var parkCalls = 0
        var phase = uniffi.alkemio_ffi.CollabPhase.CONNECTING
        val fakeMemo = object : MemoSessionGateway {
            override fun sessionId(): String = "sess-live-1"
            override fun documentId(): String = "doc-live-1"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = phase,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = null,
                users = 1u,
                editable = phase == uniffi.alkemio_ffi.CollabPhase.LIVE,
                viewOnly = false,
                hasUnsavedEdits = false,
            )
            override fun snapshot(): uniffi.alkemio_ffi.MemoSnapshot = DemoFixtureFactory.sampleMemoSnapshot()
            override fun takeChanges(): uniffi.alkemio_ffi.MemoChanges =
                uniffi.alkemio_ffi.MemoChanges(0u, emptyList(), false, false)
            override fun park() { parkCalls += 1 }
            override fun command(revision: ULong, command: uniffi.alkemio_ffi.MemoCommand) {}
            override fun setSelection(revision: ULong, selection: uniffi.alkemio_ffi.MemoSelection?) {}
            override fun retry() {}
            override fun reloadSaved() {}
            override fun closeWindow() {}
            override fun exportMarkdown(): String = "# Live"
            override suspend fun persist() {}
            override suspend fun exportPdf(): ByteArray = byteArrayOf(1, 2, 3)
        }
        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle {
                docEventListener = listener
                return object : EventSubscriptionHandle {
                    override fun cancel() {}
                }
            }
            override suspend fun openMemo(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): MemoSessionGateway = fakeMemo
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-live-memo-park").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.openMemoDocument("doc-live-1", title = "Live Brief", openInlineInPhoneShell = true)
        advanceUntilIdle()
        assertEquals(1, parkCalls)
        assertEquals(uniffi.alkemio_ffi.CollabPhase.CONNECTING, store.uiState.value.openMemos["doc-live-1"]?.status?.phase)

        // Simulate core transitioning CONNECTING -> LIVE and signaling DocumentChanged
        phase = uniffi.alkemio_ffi.CollabPhase.LIVE
        docEventListener?.onDocumentChanged("sess-live-1")
        advanceUntilIdle()
        assertEquals(2, parkCalls)
        assertEquals(uniffi.alkemio_ffi.CollabPhase.LIVE, store.uiState.value.openMemos["doc-live-1"]?.status?.phase)
    }

    @Test
    fun liveMemoStructuralEditsStaleRevisionRetryRefusalRollbackAndSignOutCleanup() = runTest(testDispatcher) {
        var revision = 1uL
        var flowText = "Hello world\nSecond line\n"
        var cellText = "Ready\n"
        var failNextWithProtocol = false
        val receivedCommands = mutableListOf<String>()
        var closedSessions = 0

        fun buildSnap(): uniffi.alkemio_ffi.MemoSnapshot {
            val emptyAttrs = uniffi.alkemio_ffi.MemoAttributes(null, null, null, null, null, null, null, null, null, null, null, emptyList())
            val lines = flowText.removeSuffix("\n").split('\n')
            var pos = 0u
            val paras = lines.mapIndexed { idx, line ->
                val start = pos
                val end = pos + line.length.toUInt()
                pos = end + 1u
                uniffi.alkemio_ffi.MemoParagraph(
                    path = listOf(idx.toUInt()),
                    kind = uniffi.alkemio_ffi.MemoNodeKind.PARAGRAPH,
                    attributes = emptyAttrs,
                    start = start,
                    end = end,
                    list = emptyList(),
                    showMarker = false,
                    quoteDepth = 0u,
                    runs = listOf(uniffi.alkemio_ffi.MemoRun(line, emptyList(), null, emptyAttrs)),
                )
            }
            val cellBody = cellText.removeSuffix("\n")
            val cell = uniffi.alkemio_ffi.MemoCell(
                path = listOf(2u, 0u, 0u),
                row = 0u,
                column = 0u,
                header = false,
                attributes = emptyAttrs.copy(colspan = 1u, rowspan = 1u),
                flow = uniffi.alkemio_ffi.MemoFlow(
                    text = cellText,
                    paragraphs = listOf(
                        uniffi.alkemio_ffi.MemoParagraph(
                            path = listOf(0u),
                            kind = uniffi.alkemio_ffi.MemoNodeKind.PARAGRAPH,
                            attributes = emptyAttrs,
                            start = 0u,
                            end = cellBody.length.toUInt(),
                            list = emptyList(),
                            showMarker = false,
                            quoteDepth = 0u,
                            runs = listOf(uniffi.alkemio_ffi.MemoRun(cellBody, emptyList(), null, emptyAttrs)),
                        ),
                    ),
                ),
            )
            return uniffi.alkemio_ffi.MemoSnapshot(
                revision = revision,
                segments = listOf(
                    uniffi.alkemio_ffi.MemoSegment.Flow(uniffi.alkemio_ffi.MemoFlow(flowText, paras)),
                    uniffi.alkemio_ffi.MemoSegment.Table(listOf(2u), listOf(cell)),
                ),
                collaborators = emptyList(),
                canUndo = true,
                canRedo = false,
            )
        }

        val strictMemo = object : MemoSessionGateway {
            override fun sessionId(): String = "sess-strict"
            override fun documentId(): String = "doc-strict"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = null,
                users = 1u,
                editable = true,
                viewOnly = false,
                hasUnsavedEdits = false,
            )
            override fun snapshot(): uniffi.alkemio_ffi.MemoSnapshot = buildSnap()
            override fun takeChanges(): uniffi.alkemio_ffi.MemoChanges =
                uniffi.alkemio_ffi.MemoChanges(revision, emptyList(), true, false)
            override fun park() {}
            override fun command(rev: ULong, command: uniffi.alkemio_ffi.MemoCommand) {
                if (rev != revision) error("stale revision: expected $revision got $rev")
                if (failNextWithProtocol) {
                    failNextWithProtocol = false
                    error("protocol refusal")
                }
                when (command) {
                    is uniffi.alkemio_ffi.MemoCommand.Replace -> {
                        // Mirrors Rust `d730287` atomic MemoCommand.Replace: handles cross-paragraph
                        // joins, `\u2028` hard breaks, multi-line paste, and minimal table-cell diffs!
                        if (command.text.contains('\uFFFC')) {
                            error("memo attachments require a structural edit")
                        }
                        val lo = minOf(command.range.anchor.offset, command.range.head.offset).toInt()
                        val hi = maxOf(command.range.anchor.offset, command.range.head.offset).toInt()
                        if (command.range.anchor.segment == 0u && command.range.anchor.cell == null) {
                            val body = flowText.removeSuffix("\n")
                            if (hi > body.length) error("flow offset out of range")
                            flowText = body.replaceRange(lo, hi, command.text) + "\n"
                        } else if (command.range.anchor.segment == 1u && command.range.anchor.cell == 0u) {
                            val body = cellText.removeSuffix("\n")
                            if (hi > body.length) error("cell offset out of range")
                            cellText = body.replaceRange(lo, hi, command.text) + "\n"
                        }
                        receivedCommands.add("Replace:$lo..$hi:${command.text}")
                    }
                    is uniffi.alkemio_ffi.MemoCommand.Split -> {
                        val body = flowText.removeSuffix("\n")
                        val off = command.point.offset.toInt()
                        flowText = body.substring(0, off) + "\n" + body.substring(off) + "\n"
                        receivedCommands.add("Split:$off")
                    }
                    is uniffi.alkemio_ffi.MemoCommand.Splice -> {
                        for (n in command.nodes) {
                            if (n.kind != uniffi.alkemio_ffi.MemoNodeKind.TEXT && n.runs.isNotEmpty()) {
                                error("only text nodes carry text runs")
                            }
                        }
                        receivedCommands.add("Splice:${command.index}:${command.delete}")
                    }
                    else -> receivedCommands.add("Other")
                }
                revision += 1uL
            }
            override fun setSelection(revision: ULong, selection: uniffi.alkemio_ffi.MemoSelection?) {}
            override fun retry() {}
            override fun reloadSaved() {}
            override fun closeWindow() { closedSessions += 1 }
            override fun exportMarkdown(): String = "# Strict"
            override suspend fun persist() {}
            override suspend fun exportPdf(): ByteArray = byteArrayOf(1, 2, 3)
        }

        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle = object : EventSubscriptionHandle {
                override fun cancel() {}
            }
            override suspend fun openMemo(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): MemoSessionGateway = strictMemo
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-strict-memo").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        ActiveAlkemioStoreHolder.current = store
        store.bootstrap()
        advanceUntilIdle()
        store.openMemoDocument("doc-strict", title = "Strict", openInlineInPhoneShell = true)
        advanceUntilIdle()

        // Collapsed Enter routes to Split (preserves list continuation)
        store.memoApplyTextEdit("doc-strict", 0, null, 5, 5, "\n", clientEditSeq = 1L)
        advanceUntilIdle()
        assertTrue(receivedCommands.any { it.startsWith("Split:") })
        assertEquals("Hello\n world\nSecond line\n", flowText)
        assertEquals(1L, store.uiState.value.openMemos["doc-strict"]?.lastCompletedEditSeq)

        // Cross-paragraph join & multi-line paste & Shift+Enter route atomically via ONE Replace
        store.memoApplyTextEdit("doc-strict", 0, null, 4, 7, "o ", clientEditSeq = 2L)
        advanceUntilIdle()
        assertTrue(receivedCommands.any { it == "Replace:4..7:o " })
        assertEquals("Hello world\nSecond line\n", flowText)

        store.memoInsertHardBreak("doc-strict", 0, null, 5)
        advanceUntilIdle()
        assertTrue(receivedCommands.any { it == "Replace:5..5:\u2028" })
        assertEquals("Hello\u2028 world\nSecond line\n", flowText)

        // A-B4: Edit carrying stale baseRevision + baseText remaps cleanly against remote prepend
        val baseRev = store.uiState.value.openMemos["doc-strict"]!!.snapshot.revision
        val baseText = flowText.removeSuffix("\n")
        flowText = "[Remote] " + flowText
        revision += 1uL
        store.memoApplyTextEdit("doc-strict", 0, null, 5, 5, "!", baseRevision = baseRev, baseText = baseText, clientEditSeq = 3L)
        advanceUntilIdle()
        assertTrue(flowText.startsWith("[Remote] Hello!\u2028 world"))
        assertEquals(3L, store.uiState.value.openMemos["doc-strict"]?.lastCompletedEditSeq)

        // A-B3 + A11: Minimal table-cell diff excludes trailing `\n` and preserves existing prefix
        store.memoApplyTextEdit("doc-strict", 1, 0, 5, 5, "!", clientEditSeq = 4L)
        advanceUntilIdle()
        assertEquals("Ready!\n", cellText)

        // A6: Refused edit surfaces statusMessage AND increments resyncNonce so EditText rolls back
        val nonceBefore = store.uiState.value.openMemos["doc-strict"]!!.resyncNonce
        failNextWithProtocol = true
        store.memoApplyTextEdit("doc-strict", 0, null, 0, 0, "X", clientEditSeq = 5L)
        advanceUntilIdle()
        val afterRefusal = store.uiState.value.openMemos["doc-strict"]!!
        assertTrue(afterRefusal.resyncNonce > nonceBefore)
        assertTrue(!afterRefusal.statusMessage.isNullOrBlank())
        assertEquals(5L, afterRefusal.lastCompletedEditSeq)

        // A12: signOut closes memo sessions cleanly
        store.signOut()
        advanceUntilIdle()
        assertEquals(1, closedSessions)
        assertTrue(store.uiState.value.openMemos.isEmpty())
    }

    @Test
    fun memoWideEditSeqIsMonotonicAndDroppedEditsStillCompleteAndResync() = runTest(testDispatcher) {
        var editableFlag = true
        val viewOnlyMemo = object : MemoSessionGateway {
            override fun sessionId(): String = "sess-b2"
            override fun documentId(): String = "doc-b2"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = if (editableFlag) null else uniffi.alkemio_ffi.CollabBanner.NO_EDIT_PERMISSION,
                users = 1u,
                editable = editableFlag,
                viewOnly = !editableFlag,
                hasUnsavedEdits = false,
            )
            override fun snapshot(): uniffi.alkemio_ffi.MemoSnapshot = DemoFixtureFactory.sampleMemoSnapshot()
            override fun takeChanges(): uniffi.alkemio_ffi.MemoChanges =
                uniffi.alkemio_ffi.MemoChanges(1uL, emptyList(), false, false)
            override fun park() {}
            override fun command(revision: ULong, command: uniffi.alkemio_ffi.MemoCommand) {}
            override fun setSelection(revision: ULong, selection: uniffi.alkemio_ffi.MemoSelection?) {}
            override fun retry() {}
            override fun reloadSaved() {}
            override fun closeWindow() {}
            override fun exportMarkdown(): String = "# B2"
            override suspend fun persist() {}
            override suspend fun exportPdf(): ByteArray = byteArrayOf(1)
        }
        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle = object : EventSubscriptionHandle {
                override fun cancel() {}
            }
            override suspend fun openMemo(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): MemoSessionGateway = viewOnlyMemo
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-b2-test").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.openMemoDocument("doc-b2", title = "B2", openInlineInPhoneShell = true)
        advanceUntilIdle()

        // B2(a): Single memo-wide monotonic counter across Flow 0, Table cell, Flow 2
        val s1 = store.nextMemoEditSeq("doc-b2")
        val s2 = store.nextMemoEditSeq("doc-b2")
        val s3 = store.nextMemoEditSeq("doc-b2")
        assertEquals(1L, s1)
        assertEquals(2L, s2)
        assertEquals(3L, s3)

        // B2(b): Transition to view-only -> dropped edit MUST still advance lastCompletedEditSeq
        // and bump resyncNonce so the UI never stays wedged ignoring remote snapshots!
        editableFlag = false
        store.memoRetry("doc-b2")
        advanceUntilIdle()
        val before = store.uiState.value.openMemos["doc-b2"]!!
        assertFalse(before.status.editable)

        val droppedSeq = store.nextMemoEditSeq("doc-b2")
        store.memoApplyTextEdit("doc-b2", 0, null, 0, 0, "blocked", clientEditSeq = droppedSeq)
        advanceUntilIdle()
        val after = store.uiState.value.openMemos["doc-b2"]!!
        assertEquals(droppedSeq, after.lastCompletedEditSeq)
        assertTrue(after.resyncNonce > before.resyncNonce)
    }

    @Test
    fun activitySectionOwnsSelectionIndependentlyFromChats() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-ux2-section").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.selectRoom("room-design")
        advanceUntilIdle()
        assertEquals("room-design", store.uiState.value.selectedRoomId)

        // Switch to Activity -> loads notifications, room selection stays preserved
        store.setTabletActivityFeedVisible(true)
        advanceUntilIdle()
        assertTrue(store.uiState.value.showTabletActivityFeed)
        assertEquals("room-design", store.uiState.value.selectedRoomId)
        assertNull(store.uiState.value.selectedNotificationId)

        // Select a notification, switch back to Chats, return to Activity -> both selections intact
        store.selectNotification(DemoFixtureFactory.DEMO_NOTIF_1_ID, startDwellTimer = false)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, store.uiState.value.selectedNotificationId)
        store.setTabletActivityFeedVisible(false)
        assertEquals("room-design", store.uiState.value.selectedRoomId)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, store.uiState.value.selectedNotificationId)
        store.setTabletActivityFeedVisible(true)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, store.uiState.value.selectedNotificationId)
    }

    @Test
    fun activityDwellTimerMarksReadAfterOneSecondAndCancelsOnSkimOrLeave() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-ux2-dwell").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.setTabletActivityFeedVisible(true)
        advanceUntilIdle()

        // 1. Selecting unread notif-1 keeps it unread before 1s, then marks read at 1s
        store.selectNotification(DemoFixtureFactory.DEMO_NOTIF_1_ID)
        advanceTimeBy(900L)
        runCurrent()
        assertFalse(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_1_ID }.isRead)
        assertTrue(gateway.markedReadNotificationIds.isEmpty())

        advanceTimeBy(150L)
        runCurrent()
        assertTrue(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_1_ID }.isRead)
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_1_ID), gateway.markedReadNotificationIds)

        // 2. Skimming notif-2 -> notif-4 before 1s cancels notif-2's timer so notif-2 stays unread
        store.selectNotification(DemoFixtureFactory.DEMO_NOTIF_2_ID)
        advanceTimeBy(500L)
        runCurrent()
        store.selectNotification(DemoFixtureFactory.DEMO_NOTIF_4_ID)
        advanceTimeBy(1_100L)
        runCurrent()
        assertFalse(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_2_ID }.isRead)
        assertTrue(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_4_ID }.isRead)

        // 3. Leaving Activity before 1s cancels pending dwell timer
        store.selectNotification(DemoFixtureFactory.DEMO_NOTIF_2_ID)
        advanceTimeBy(500L)
        runCurrent()
        store.setTabletActivityFeedVisible(false)
        advanceTimeBy(1_500L)
        runCurrent()
        assertFalse(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_2_ID }.isRead)
    }

    @Test
    fun activityToggleReadUnreadSupportsRollbackAndCancelsDwell() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-ux2-unread").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.setTabletActivityFeedVisible(true)
        advanceUntilIdle()

        val initialUnread = store.uiState.value.alkemioNotificationsUnreadCount
        assertEquals(3u, initialUnread)

        // Mark notif-1 read immediately
        store.markAlkemioNotificationRead(DemoFixtureFactory.DEMO_NOTIF_1_ID)
        advanceUntilIdle()
        assertTrue(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_1_ID }.isRead)
        assertEquals(2u, store.uiState.value.alkemioNotificationsUnreadCount)

        // Toggle back to unread via gateway — authoritative server count is applied on success
        gateway.nextNotificationUnreadCountOverride = 7u
        store.toggleNotificationRead(DemoFixtureFactory.DEMO_NOTIF_1_ID)
        advanceUntilIdle()
        assertFalse(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_1_ID }.isRead)
        assertEquals(7u, store.uiState.value.alkemioNotificationsUnreadCount)
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_1_ID), gateway.markedUnreadNotificationIds)

        // Mark read again -> server count (2u) reconciles cleanly, then fail next markUnread -> rolls back cleanly
        store.markAlkemioNotificationRead(DemoFixtureFactory.DEMO_NOTIF_1_ID)
        advanceUntilIdle()
        assertEquals(2u, store.uiState.value.alkemioNotificationsUnreadCount)

        gateway.failNextMarkNotificationUnread = true
        store.markAlkemioNotificationUnread(DemoFixtureFactory.DEMO_NOTIF_1_ID)
        advanceUntilIdle()
        assertTrue(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_1_ID }.isRead)
        assertEquals(2u, store.uiState.value.alkemioNotificationsUnreadCount)
        assertNotNull(store.uiState.value.errorBanner)

        // Marking unread cancels any pending dwell timer on the same item
        store.selectNotification(DemoFixtureFactory.DEMO_NOTIF_2_ID)
        advanceTimeBy(400L)
        runCurrent()
        store.markAlkemioNotificationRead(DemoFixtureFactory.DEMO_NOTIF_2_ID)
        advanceUntilIdle()
        store.markAlkemioNotificationUnread(DemoFixtureFactory.DEMO_NOTIF_2_ID)
        advanceTimeBy(1_200L)
        runCurrent()
        assertFalse(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_2_ID }.isRead)
    }

    @Test
    fun activityFiltersKeyboardSteppingAndOpenChatWorkCleanly() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-ux2-filter").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.setTabletActivityFeedVisible(true)
        advanceUntilIdle()

        assertEquals(4, store.uiState.value.filteredAlkemioNotifications.size)

        store.setActivityFilter(ActivityFeedFilter.Unread)
        assertEquals(3, store.uiState.value.filteredAlkemioNotifications.size)

        store.setActivityFilter(ActivityFeedFilter.Mentions)
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_1_ID), store.uiState.value.filteredAlkemioNotifications.map { it.id })

        store.setActivityFilter(ActivityFeedFilter.Invitations)
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_4_ID), store.uiState.value.filteredAlkemioNotifications.map { it.id })

        // Keyboard stepping across All
        store.setActivityFilter(ActivityFeedFilter.All)
        store.stepNotificationSelection(+1)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, store.uiState.value.selectedNotificationId)
        store.stepNotificationSelection(+1)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_2_ID, store.uiState.value.selectedNotificationId)
        store.stepNotificationSelection(-1)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, store.uiState.value.selectedNotificationId)
        store.clearNotificationSelection()
        assertNull(store.uiState.value.selectedNotificationId)

        // Opening a chat from notification marks it read immediately & switches to Chats
        store.openChatFromNotification("room-sofia", DemoFixtureFactory.DEMO_NOTIF_2_ID)
        advanceUntilIdle()
        assertFalse(store.uiState.value.showTabletActivityFeed)
        assertEquals(MobileRootTab.Chats, store.uiState.value.activeCompactTab)
        assertEquals("room-sofia", store.uiState.value.selectedRoomId)
        assertTrue(store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_2_ID }.isRead)
    }

    @Test
    fun whiteboardSessionPullsIncrementalFramesParksReArmsResolvesAssetsAndRoutesExports() = runTest(testDispatcher) {
        var docEventListener: uniffi.alkemio_ffi.FfiDocumentEventListener? = null
        var openIntent: uniffi.alkemio_ffi.DocumentIntent? = null
        var parkCalls = 0
        var closeCalls = 0
        val receivedSinceRevs = mutableListOf<ULong?>()
        val viewportUpdates = mutableListOf<uniffi.alkemio_ffi.BoardRect>()
        val followCalls = mutableListOf<ULong?>()
        val exportedPdfFrameIds = mutableListOf<String?>()
        val exportedSvgFrameIds = mutableListOf<String?>()

        val itemA = uniffi.alkemio_ffi.BoardDrawItem(
            id = "el-a",
            epoch = 1uL,
            x = 10.0,
            y = 10.0,
            width = 100.0,
            height = 60.0,
            angle = 0.0,
            bounds = uniffi.alkemio_ffi.BoardRect(10.0, 10.0, 100.0, 60.0),
            opacity = 1.0,
            clip = null,
            layer = uniffi.alkemio_ffi.BoardLayer.BASE,
            ops = io.alkem.messenger.ui.collab.AkdlEncoder.encode(emptyList()),
        )
        val itemB = itemA.copy(id = "el-b", x = 140.0)
        val sofiaCursor = uniffi.alkemio_ffi.BoardCursor(
            clientId = 42uL,
            displayName = "Sofia Lind",
            color = "#0B7285",
            x = 50.0,
            y = 40.0,
            button = uniffi.alkemio_ffi.BoardPointerButton.UP,
            tool = uniffi.alkemio_ffi.BoardPointerTool.POINTER,
            viewportBounds = uniffi.alkemio_ffi.BoardRect(0.0, 0.0, 300.0, 200.0),
            isFollowed = false,
            selectedElementIds = emptyList(),
        )

        var frameQueue = ArrayDeque(
            listOf(
                // 1. Initial full frame with 1 item, 1 collaborator, 1 asset request
                uniffi.alkemio_ffi.BoardFrame(
                    rev = 1uL,
                    full = true,
                    upserts = listOf(itemA),
                    removes = emptyList(),
                    order = listOf("el-a"),
                    backgroundColor = "#f8f9fa",
                    sceneBounds = uniffi.alkemio_ffi.BoardRect(0.0, 0.0, 300.0, 200.0),
                    frames = listOf(uniffi.alkemio_ffi.BoardFrameInfo("f-1", "Intro", 0.0, 0.0, 300.0, 200.0)),
                    overlay = uniffi.alkemio_ffi.BoardOverlay(listOf(sofiaCursor), emptyList(), null, emptyList(), null),
                    cameraRequest = null,
                    effects = emptyList(),
                    assetRequests = listOf(
                        uniffi.alkemio_ffi.BoardAssetRequest("file-1", "storage-1", uniffi.alkemio_ffi.BoardImageSize.SCREEN),
                    ),
                ),
                // 2. Follow pull returns FitRect camera request
                uniffi.alkemio_ffi.BoardFrame(
                    rev = 2uL,
                    full = false,
                    upserts = listOf(itemB),
                    removes = emptyList(),
                    order = listOf("el-b", "el-a"),
                    backgroundColor = "#f8f9fa",
                    sceneBounds = uniffi.alkemio_ffi.BoardRect(0.0, 0.0, 300.0, 200.0),
                    frames = listOf(uniffi.alkemio_ffi.BoardFrameInfo("f-1", "Intro", 0.0, 0.0, 300.0, 200.0)),
                    overlay = uniffi.alkemio_ffi.BoardOverlay(
                        listOf(sofiaCursor.copy(isFollowed = true)),
                        emptyList(),
                        null,
                        emptyList(),
                        null,
                    ),
                    cameraRequest = uniffi.alkemio_ffi.BoardCameraRequest.FitRect(
                        uniffi.alkemio_ffi.BoardRect(10.0, 20.0, 400.0, 250.0),
                    ),
                    effects = listOf(
                        uniffi.alkemio_ffi.BoardEffect.Reaction("🔥", 80.0, 90.0, "Sofia Lind", "#0B7285"),
                    ),
                    assetRequests = emptyList(),
                ),
                // 3. Delta removes el-a & Sofia leaves -> follow ends with toast
                uniffi.alkemio_ffi.BoardFrame(
                    rev = 3uL,
                    full = false,
                    upserts = emptyList(),
                    removes = listOf("el-a"),
                    order = listOf("el-b"),
                    backgroundColor = "#f8f9fa",
                    sceneBounds = uniffi.alkemio_ffi.BoardRect(140.0, 10.0, 100.0, 60.0),
                    frames = listOf(uniffi.alkemio_ffi.BoardFrameInfo("f-1", "Intro", 0.0, 0.0, 300.0, 200.0)),
                    overlay = uniffi.alkemio_ffi.BoardOverlay(emptyList(), emptyList(), null, emptyList(), null),
                    cameraRequest = null,
                    effects = emptyList(),
                    assetRequests = emptyList(),
                ),
            ),
        )

        val fakeBoard = object : BoardSessionGateway {
            override fun sessionId(): String = "board-sess-1"
            override fun documentId(): String = "doc-board-1"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = null,
                users = 2u,
                editable = false,
                viewOnly = true,
                hasUnsavedEdits = false,
            )
            override fun takeFrame(sinceRev: ULong?): uniffi.alkemio_ffi.BoardFrame {
                receivedSinceRevs.add(sinceRev)
                return frameQueue.removeFirst()
            }
            override fun setViewport(rect: uniffi.alkemio_ffi.BoardRect) {
                viewportUpdates.add(rect)
            }
            override fun setPointer(
                point: uniffi.alkemio_ffi.BoardPoint?,
                button: uniffi.alkemio_ffi.BoardPointerButton,
                tool: uniffi.alkemio_ffi.BoardPointerTool,
            ) {}
            override fun follow(clientId: ULong?) {
                followCalls.add(clientId)
            }
            override fun fitScene() {}
            override fun fitFrame(id: String) {}
            override fun exportSvg(frameId: String?): String {
                exportedSvgFrameIds.add(frameId)
                return "<svg/>"
            }
            override suspend fun exportPdf(frameId: String?): ByteArray {
                exportedPdfFrameIds.add(frameId)
                return "%PDF-1.4".toByteArray()
            }
            override suspend fun resolveAsset(
                storageId: String,
                size: uniffi.alkemio_ffi.BoardImageSize,
            ): String = "/tmp/resolved-$storageId.png"
            override fun park() {
                parkCalls += 1
            }
            override fun retry() {}
            override fun closeWindow() {
                closeCalls += 1
            }
        }

        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle {
                docEventListener = listener
                return object : EventSubscriptionHandle {
                    override fun cancel() {}
                }
            }
            override suspend fun openWhiteboard(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): BoardSessionGateway {
                openIntent = intent
                return fakeBoard
            }
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-board-test").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.openWhiteboardDocument("doc-board-1", title = "Architecture", openInlineInPhoneShell = true)
        advanceUntilIdle()

        assertEquals(uniffi.alkemio_ffi.DocumentIntent.VIEW, openIntent)
        assertEquals(listOf<ULong?>(null), receivedSinceRevs)
        assertEquals(1, parkCalls)
        val afterInit = store.uiState.value.openBoards["doc-board-1"]!!
        assertEquals(listOf("el-a"), afterInit.order)
        assertEquals("/tmp/resolved-storage-1.png", afterInit.resolvedAssetPaths["file-1"])

        // Follow Sofia -> triggers follow(42) + incremental pull (sinceRev = 1) + FitRect + reaction + park()
        store.boardFollow("doc-board-1", 42uL, "Sofia Lind")
        advanceTimeBy(100L)
        runCurrent()
        assertEquals(listOf<ULong?>(42uL), followCalls)
        assertEquals(listOf<ULong?>(null, 1uL), receivedSinceRevs)
        assertEquals(2, parkCalls)
        val afterFollow = store.uiState.value.openBoards["doc-board-1"]!!
        assertEquals(listOf("el-b", "el-a"), afterFollow.order)
        assertEquals(1L, afterFollow.cameraRequestNonce)
        assertTrue(afterFollow.pendingCameraRequest is uniffi.alkemio_ffi.BoardCameraRequest.FitRect)
        assertEquals(1, afterFollow.reactions.size)

        // DocumentChanged pulls delta 3 -> removes el-a, ends follow with toast, parks again
        docEventListener!!.onDocumentChanged("board-sess-1")
        advanceUntilIdle()
        assertEquals(3, parkCalls)
        val afterDelta = store.uiState.value.openBoards["doc-board-1"]!!
        assertEquals(listOf("el-b"), afterDelta.order)
        assertFalse(afterDelta.itemsById.containsKey("el-a"))
        assertNull(afterDelta.followedClientId)
        assertEquals(
            ClarityStrings.boardFollowEnded.replace("{name}", "Sofia Lind"),
            afterDelta.statusMessage,
        )
        // Reaction auto-pruned after 2.5s
        assertTrue(afterDelta.reactions.isEmpty())

        // Throttled setViewport coalesces burst into 1 call with latest rect
        store.boardSetViewport("doc-board-1", uniffi.alkemio_ffi.BoardRect(1.0, 1.0, 100.0, 100.0))
        store.boardSetViewport("doc-board-1", uniffi.alkemio_ffi.BoardRect(50.0, 60.0, 200.0, 200.0))
        advanceTimeBy(120L)
        runCurrent()
        assertEquals(1, viewportUpdates.size)
        assertEquals(50.0, viewportUpdates.first().x, 1e-6)

        // Export routing: default PDF -> null, frame PDF -> frameId, SVG -> null
        var gotWholePdf = false
        var gotFramePdf = false
        var gotSvg = false
        store.boardExportPdf("doc-board-1", frameId = null) { gotWholePdf = it.isNotEmpty() }
        store.boardExportPdf("doc-board-1", frameId = "f-1") { gotFramePdf = it.isNotEmpty() }
        store.boardExportSvg("doc-board-1", frameId = null) { gotSvg = it.contains("<svg") }
        advanceUntilIdle()
        assertTrue(gotWholePdf && gotFramePdf && gotSvg)
        assertEquals(listOf(null, "f-1"), exportedPdfFrameIds)
        assertEquals(listOf<String?>(null), exportedSvgFrameIds)

        // Closing whiteboard calls closeWindow() cleanly
        store.closeWhiteboardDocument("doc-board-1")
        advanceUntilIdle()
        assertEquals(1, closeCalls)
        assertTrue(store.uiState.value.openBoards.isEmpty())
        assertNull(store.uiState.value.activePhoneBoardId)
    }

    @Test
    fun closingWhiteboardDuringSuspendedOpenClosesLeakedSessionAndRetryRecoversAfterFailure() = runTest(testDispatcher) {
        val openGate = CompletableDeferred<Unit>()
        var leakedCloseCalls = 0
        var openAttempts = 0

        val returnedBoard = object : BoardSessionGateway {
            override fun sessionId(): String = "board-sess-race"
            override fun documentId(): String = "doc-race"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = null,
                users = 1u,
                editable = false,
                viewOnly = true,
                hasUnsavedEdits = false,
            )
            override fun takeFrame(sinceRev: ULong?): uniffi.alkemio_ffi.BoardFrame = uniffi.alkemio_ffi.BoardFrame(
                rev = 1uL,
                full = true,
                upserts = emptyList(),
                removes = emptyList(),
                order = emptyList(),
                backgroundColor = "#ffffff",
                sceneBounds = null,
                frames = emptyList(),
                overlay = null,
                cameraRequest = null,
                effects = emptyList(),
                assetRequests = emptyList(),
            )
            override fun setViewport(rect: uniffi.alkemio_ffi.BoardRect) {}
            override fun setPointer(
                point: uniffi.alkemio_ffi.BoardPoint?,
                button: uniffi.alkemio_ffi.BoardPointerButton,
                tool: uniffi.alkemio_ffi.BoardPointerTool,
            ) {}
            override fun follow(clientId: ULong?) {}
            override fun fitScene() {}
            override fun fitFrame(id: String) {}
            override fun exportSvg(frameId: String?): String = "<svg/>"
            override suspend fun exportPdf(frameId: String?): ByteArray = "%PDF".toByteArray()
            override suspend fun resolveAsset(storageId: String, size: uniffi.alkemio_ffi.BoardImageSize): String = ""
            override fun park() {}
            override fun retry() {}
            override fun closeWindow() {
                leakedCloseCalls += 1
            }
        }

        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle = object : EventSubscriptionHandle {
                override fun cancel() {}
            }
            override suspend fun openWhiteboard(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): BoardSessionGateway {
                openAttempts += 1
                if (id == "doc-race") {
                    openGate.await()
                    return returnedBoard
                }
                if (openAttempts == 2) {
                    throw FfiException.Network("offline")
                }
                return returnedBoard
            }
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-board-race").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Close while openWhiteboard is suspended -> returned session MUST be closed immediately
        store.openWhiteboardDocument("doc-race", title = "Race", openInlineInPhoneShell = true)
        runCurrent()
        assertTrue(store.uiState.value.openBoards.containsKey("doc-race"))
        store.closeWhiteboardDocument("doc-race")
        assertFalse(store.uiState.value.openBoards.containsKey("doc-race"))

        openGate.complete(Unit)
        advanceUntilIdle()
        assertEquals(1, leakedCloseCalls)
        assertFalse(store.uiState.value.openBoards.containsKey("doc-race"))

        // 2. Failed initial open -> boardRetry re-invokes openWhiteboard and recovers cleanly
        store.openWhiteboardDocument("doc-retry", title = "Retry Board", openInlineInPhoneShell = true)
        advanceUntilIdle()
        assertEquals(
            uniffi.alkemio_ffi.CollabBanner.UNAVAILABLE,
            store.uiState.value.openBoards["doc-retry"]?.status?.banner,
        )

        store.boardRetry("doc-retry")
        advanceUntilIdle()
        val recovered = store.uiState.value.openBoards["doc-retry"]!!
        assertEquals(uniffi.alkemio_ffi.CollabPhase.LIVE, recovered.status.phase)
        assertNull(recovered.status.banner)
        assertEquals("doc-retry", store.uiState.value.activePhoneBoardId)
    }

    @Test
    fun whiteboardEditLifecycleRoutesPointerBatchCommandsMixedStyleTextEditReactionsTimerUploadAndExcalidraw() =
        runTest(testDispatcher) {
            val capturedIntents = mutableListOf<uniffi.alkemio_ffi.DocumentIntent>()
            val capturedCommands = mutableListOf<uniffi.alkemio_ffi.BoardCommand>()
            val capturedBatches = mutableListOf<List<uniffi.alkemio_ffi.BoardPointerSample>>()
            val capturedReactions = mutableListOf<Triple<String, Double, Double>>()
            val capturedTimers = mutableListOf<UInt?>()
            val capturedUploads = mutableListOf<uniffi.alkemio_ffi.BoardImageUpload>()
            var exportExcalidrawCalls = 0
            var viewOnlyMode = false
            var activeTextEdit: uniffi.alkemio_ffi.BoardTextEditRequest? = uniffi.alkemio_ffi.BoardTextEditRequest(
                elementId = "el-txt-1",
                containerId = null,
                text = "Hello",
                bounds = uniffi.alkemio_ffi.BoardRect(10.0, 20.0, 120.0, 36.0),
                angle = 0.0,
                fontFamily = 2u,
                fontSize = 18.0,
            )

            val fakeEditBoard = object : BoardSessionGateway {
                override fun sessionId(): String = "board-edit-1"
                override fun documentId(): String = "doc-board-edit"
                override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                    phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                    save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                    banner = null,
                    users = 2u,
                    editable = !viewOnlyMode,
                    viewOnly = viewOnlyMode,
                    hasUnsavedEdits = false,
                )
                override fun takeFrame(sinceRev: ULong?): uniffi.alkemio_ffi.BoardFrame = uniffi.alkemio_ffi.BoardFrame(
                    rev = (sinceRev ?: 0uL) + 1uL,
                    full = sinceRev == null,
                    upserts = emptyList(),
                    removes = emptyList(),
                    order = emptyList(),
                    backgroundColor = "#ffffff",
                    sceneBounds = null,
                    frames = emptyList(),
                    overlay = null,
                    cameraRequest = null,
                    effects = emptyList(),
                    assetRequests = emptyList(),
                    ui = if (viewOnlyMode) {
                        null
                    } else {
                        uniffi.alkemio_ffi.BoardUiState(
                            tool = uniffi.alkemio_ffi.BoardTool.RECTANGLE,
                            toolLocked = false,
                            selectionCount = 2uL,
                            locked = false,
                            grouped = false,
                            style = uniffi.alkemio_ffi.BoardStyleSummary(
                                values = io.alkem.messenger.ui.collab.emptyStylePatch().copy(strokeColor = "#0B7285"),
                                mixed = listOf(uniffi.alkemio_ffi.BoardStyleField.BACKGROUND_COLOR),
                            ),
                            canUndo = true,
                            canRedo = false,
                            gridEnabled = true,
                            snapEnabled = true,
                            cursorKind = uniffi.alkemio_ffi.BoardCursorKind.CROSSHAIR,
                        )
                    },
                    textEdit = activeTextEdit,
                )
                override fun pointerBatch(
                    samples: List<uniffi.alkemio_ffi.BoardPointerSample>,
                    camera: uniffi.alkemio_ffi.BoardCamera,
                ) {
                    capturedBatches.add(samples)
                }
                override fun command(command: uniffi.alkemio_ffi.BoardCommand) {
                    capturedCommands.add(command)
                    if (command is uniffi.alkemio_ffi.BoardCommand.CommitTextEdit ||
                        command == uniffi.alkemio_ffi.BoardCommand.CancelTextEdit
                    ) {
                        activeTextEdit = null
                    }
                }
                override fun sendReaction(emoji: String, x: Double, y: Double) {
                    capturedReactions.add(Triple(emoji, x, y))
                }
                override fun startTimer(durationSecs: UInt) {
                    capturedTimers.add(durationSecs)
                }
                override fun cancelTimer() {
                    capturedTimers.add(null)
                }
                override suspend fun uploadBoardImage(input: uniffi.alkemio_ffi.BoardImageUpload): String {
                    capturedUploads.add(input)
                    return "el-img-1"
                }
                override suspend fun exportExcalidrawJson(): String {
                    exportExcalidrawCalls += 1
                    return """{"type":"excalidraw","version":2,"elements":[]}"""
                }
                override fun setViewport(rect: uniffi.alkemio_ffi.BoardRect) {}
                override fun setPointer(
                    point: uniffi.alkemio_ffi.BoardPoint?,
                    button: uniffi.alkemio_ffi.BoardPointerButton,
                    tool: uniffi.alkemio_ffi.BoardPointerTool,
                ) {}
                override fun follow(clientId: ULong?) {}
                override fun fitScene() {}
                override fun fitFrame(id: String) {}
                override fun exportSvg(frameId: String?): String = "<svg/>"
                override suspend fun exportPdf(frameId: String?): ByteArray = "%PDF".toByteArray()
                override suspend fun resolveAsset(
                    storageId: String,
                    size: uniffi.alkemio_ffi.BoardImageSize,
                ): String = ""
                override fun park() {}
                override fun retry() {}
                override fun closeWindow() {}
            }

            val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
                override suspend fun subscribeDocumentEvents(
                    listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
                ): EventSubscriptionHandle = object : EventSubscriptionHandle {
                    override fun cancel() {}
                }
                override suspend fun openWhiteboard(
                    id: String,
                    intent: uniffi.alkemio_ffi.DocumentIntent,
                    identity: uniffi.alkemio_ffi.CollabIdentity,
                ): BoardSessionGateway {
                    capturedIntents.add(intent)
                    return fakeEditBoard
                }
            }

            val store = AlkemioStore(
                dataDir = java.nio.file.Files.createTempDirectory("alkemio-board-edit").toFile().absolutePath,
                secureStore = FakeSecureStore(),
                oauthAuthorizer = FakeOAuthAuthorizer(),
                localPrefs = InMemoryLocalPreferencesStore(),
                clientFactory = { _, _ -> liveGateway },
                ioDispatcher = testDispatcher,
                appShutdownScope = this,
            )

            // Signed-out guard: openMemoDocument / openWhiteboardDocument must not insert loading placeholders
            store.openMemoDocument("doc-signedout-memo")
            store.openWhiteboardDocument("doc-signedout-board", intent = uniffi.alkemio_ffi.DocumentIntent.EDIT)
            assertTrue(store.uiState.value.openMemos.isEmpty())
            assertTrue(store.uiState.value.openBoards.isEmpty())

            store.bootstrap()
            advanceUntilIdle()

            // Tablet opens with EDIT intent; phone opens with VIEW intent
            store.openWhiteboardDocument(
                documentId = "doc-board-edit",
                title = "Editable Map",
                openInlineInPhoneShell = true,
                intent = uniffi.alkemio_ffi.DocumentIntent.EDIT,
            )
            advanceUntilIdle()
            assertEquals(listOf(uniffi.alkemio_ffi.DocumentIntent.EDIT), capturedIntents)
            val editableState = store.uiState.value.openBoards["doc-board-edit"]!!
            assertTrue(editableState.isEditable)
            assertEquals(
                listOf(uniffi.alkemio_ffi.BoardStyleField.BACKGROUND_COLOR),
                editableState.ui?.style?.mixed,
            )
            assertEquals("el-txt-1", editableState.textEdit?.elementId)

            // Pointer batch + CommitTextEdit + SetStyle + Reactions + Timer + Image upload + Excalidraw export
            val sample = uniffi.alkemio_ffi.BoardPointerSample(
                position = uniffi.alkemio_ffi.BoardPoint(40.0, 50.0),
                phase = uniffi.alkemio_ffi.BoardPointerPhase.DOWN,
                device = uniffi.alkemio_ffi.BoardPointerDevice.PEN,
                modifiers = uniffi.alkemio_ffi.BoardModifiers(false, false, false),
                pressure = 0.75,
                predicted = false,
                clickCount = 1u,
            )
            val cam = uniffi.alkemio_ffi.BoardCamera(uniffi.alkemio_ffi.BoardPoint(0.0, 0.0), 1.0)
            store.boardPointerBatch("doc-board-edit", listOf(sample), cam)
            store.boardCommand("doc-board-edit", uniffi.alkemio_ffi.BoardCommand.CommitTextEdit("el-txt-1", "Updated"))
            store.boardSendReaction("doc-board-edit", "🚀", 100.0, 200.0)
            store.boardStartTimer("doc-board-edit", 180u)
            store.boardCancelTimer("doc-board-edit")
            store.boardUploadImage("doc-board-edit", "diagram.png", "image/png", byteArrayOf(1, 2, 3), 10.0, 20.0, 200.0, 100.0)
            var exportedJson = ""
            store.boardExportExcalidrawJson("doc-board-edit") { exportedJson = it }
            advanceUntilIdle()

            assertEquals(1, capturedBatches.size)
            assertEquals(1, capturedCommands.size)
            assertNull(store.uiState.value.openBoards["doc-board-edit"]?.textEdit)
            assertEquals(listOf(Triple("🚀", 100.0, 200.0)), capturedReactions)
            assertEquals(listOf<UInt?>(180u, null), capturedTimers)
            assertEquals(1, capturedUploads.size)
            assertEquals(1, exportExcalidrawCalls)
            assertTrue(exportedJson.contains("\"excalidraw\""))

            // Server downgrade to view-only hides edit mode automatically
            viewOnlyMode = true
            store.boardCommand("doc-board-edit", uniffi.alkemio_ffi.BoardCommand.Undo)
            advanceUntilIdle()
            val readOnlyAfterDowngrade = store.uiState.value.openBoards["doc-board-edit"]!!
            assertFalse(readOnlyAfterDowngrade.isEditable)
            assertNull(readOnlyAfterDowngrade.ui)
        }

    @Test
    fun whiteboardSerialMutationQueuePreservesStrictFifoOrderAndCoalescesMoveBatches() = runTest(testDispatcher) {
        val executionLog = mutableListOf<String>()
        var framePulls = 0

        val serialBoard = object : BoardSessionGateway {
            override fun sessionId(): String = "board-serial-1"
            override fun documentId(): String = "doc-serial"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = null,
                users = 1u,
                editable = true,
                viewOnly = false,
                hasUnsavedEdits = false,
            )
            override fun takeFrame(sinceRev: ULong?): uniffi.alkemio_ffi.BoardFrame {
                framePulls += 1
                return uniffi.alkemio_ffi.BoardFrame(
                    rev = (sinceRev ?: 0uL) + 1uL,
                    full = sinceRev == null,
                    upserts = emptyList(),
                    removes = emptyList(),
                    order = emptyList(),
                    backgroundColor = "#ffffff",
                    sceneBounds = null,
                    frames = emptyList(),
                    overlay = null,
                    cameraRequest = null,
                    effects = emptyList(),
                    assetRequests = emptyList(),
                )
            }
            override fun pointerBatch(
                samples: List<uniffi.alkemio_ffi.BoardPointerSample>,
                camera: uniffi.alkemio_ffi.BoardCamera,
            ) {
                executionLog.add(
                    "BATCH(z=${camera.zoom.toInt()}):" + samples.joinToString(",") { "${it.phase.name}@${it.position.x.toInt()}" },
                )
            }
            override fun command(command: uniffi.alkemio_ffi.BoardCommand) {
                executionLog.add("CMD:${command::class.simpleName}")
            }
            override fun setViewport(rect: uniffi.alkemio_ffi.BoardRect) {}
            override fun setPointer(
                point: uniffi.alkemio_ffi.BoardPoint?,
                button: uniffi.alkemio_ffi.BoardPointerButton,
                tool: uniffi.alkemio_ffi.BoardPointerTool,
            ) {}
            override fun follow(clientId: ULong?) {}
            override fun fitScene() {}
            override fun fitFrame(id: String) {}
            override fun exportSvg(frameId: String?): String = "<svg/>"
            override suspend fun exportPdf(frameId: String?): ByteArray = "%PDF".toByteArray()
            override suspend fun resolveAsset(storageId: String, size: uniffi.alkemio_ffi.BoardImageSize): String = ""
            override fun park() {}
            override fun retry() {}
            override fun closeWindow() {
                executionLog.add("CLOSE_WINDOW")
            }
        }

        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle = object : EventSubscriptionHandle {
                override fun cancel() {}
            }
            override suspend fun openWhiteboard(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): BoardSessionGateway = serialBoard
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-board-serial").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.openWhiteboardDocument("doc-serial", intent = uniffi.alkemio_ffi.DocumentIntent.EDIT)
        advanceUntilIdle()
        val pullsAfterOpen = framePulls

        fun mkSample(phase: uniffi.alkemio_ffi.BoardPointerPhase, x: Double) = uniffi.alkemio_ffi.BoardPointerSample(
            position = uniffi.alkemio_ffi.BoardPoint(x, 10.0),
            phase = phase,
            device = uniffi.alkemio_ffi.BoardPointerDevice.PEN,
            modifiers = uniffi.alkemio_ffi.BoardModifiers(false, false, false),
            pressure = 0.5,
            predicted = false,
            clickCount = 1u,
        )
        val cam1 = uniffi.alkemio_ffi.BoardCamera(uniffi.alkemio_ffi.BoardPoint(0.0, 0.0), 1.0)
        val cam2 = uniffi.alkemio_ffi.BoardCamera(uniffi.alkemio_ffi.BoardPoint(0.0, 0.0), 2.0)

        // Rapid burst: DOWN -> MOVE 1 (cam1) -> MOVE 2 (cam1) -> MOVE 3 (cam2) -> UP -> CommitTextEdit
        // Camera-change boundary splits MOVE 3 from MOVE 1..2 so earlier samples are never re-projected!
        store.boardPointerBatch("doc-serial", listOf(mkSample(uniffi.alkemio_ffi.BoardPointerPhase.DOWN, 1.0)), cam1)
        store.boardPointerBatch("doc-serial", listOf(mkSample(uniffi.alkemio_ffi.BoardPointerPhase.MOVE, 2.0)), cam1)
        store.boardPointerBatch("doc-serial", listOf(mkSample(uniffi.alkemio_ffi.BoardPointerPhase.MOVE, 3.0)), cam1)
        store.boardPointerBatch("doc-serial", listOf(mkSample(uniffi.alkemio_ffi.BoardPointerPhase.MOVE, 4.0)), cam2)
        store.boardPointerBatch("doc-serial", listOf(mkSample(uniffi.alkemio_ffi.BoardPointerPhase.UP, 5.0)), cam2)
        store.boardCommand("doc-serial", uniffi.alkemio_ffi.BoardCommand.CommitTextEdit("el-1", "Done"))
        advanceUntilIdle()

        assertEquals(
            listOf(
                "BATCH(z=1):DOWN@1",
                "BATCH(z=1):MOVE@2,MOVE@3",
                "BATCH(z=2):MOVE@4",
                "BATCH(z=2):UP@5",
                "CMD:CommitTextEdit",
            ),
            executionLog,
        )
        // Consolidated single pull after burst drains
        assertEquals(pullsAfterOpen + 1, framePulls)

        // Flushing a final CommitTextEdit right before closeWhiteboardDocument executes BEFORE closeWindow()
        executionLog.clear()
        store.boardCommand("doc-serial", uniffi.alkemio_ffi.BoardCommand.CommitTextEdit("el-2", "Saved on close"))
        store.closeWhiteboardDocument("doc-serial")
        advanceUntilIdle()
        assertEquals(listOf("CMD:CommitTextEdit", "CLOSE_WINDOW"), executionLog)
    }

    @Test
    fun whiteboardMinimapLazyFetchFindTextFitElementCropElbowAndRecoveryWork() = runTest(testDispatcher) {
        var minimapCalls = 0
        val findQueries = mutableListOf<String>()
        val fitElementIds = mutableListOf<String>()
        val commands = mutableListOf<uniffi.alkemio_ffi.BoardCommand>()
        val recoveryLog = mutableListOf<String>()
        var nextUpserts = emptyList<uniffi.alkemio_ffi.BoardDrawItem>()
        // Simulates Rust elbow re-indexing on unpin: [2, 4] -> [3] -> []
        var pinnedElbowSegments: List<ULong> = listOf(2uL, 4uL)

        val advBoard = object : BoardSessionGateway {
            override fun sessionId(): String = "board-adv-1"
            override fun documentId(): String = "doc-adv"
            override fun status(): uniffi.alkemio_ffi.CollabStatus = uniffi.alkemio_ffi.CollabStatus(
                phase = uniffi.alkemio_ffi.CollabPhase.LIVE,
                save = uniffi.alkemio_ffi.CollabSaveState.SAVED,
                banner = null,
                users = 1u,
                editable = true,
                viewOnly = false,
                hasUnsavedEdits = false,
            )
            override fun takeFrame(sinceRev: ULong?): uniffi.alkemio_ffi.BoardFrame {
                val upserts = nextUpserts
                nextUpserts = emptyList()
                return uniffi.alkemio_ffi.BoardFrame(
                    rev = (sinceRev ?: 0uL) + 1uL,
                    full = sinceRev == null,
                    upserts = upserts,
                    removes = emptyList(),
                    order = null,
                    backgroundColor = "#F8F9FA",
                    sceneBounds = uniffi.alkemio_ffi.BoardRect(0.0, 0.0, 800.0, 400.0),
                    frames = emptyList(),
                    overlay = null,
                    cameraRequest = null,
                    effects = emptyList(),
                    assetRequests = emptyList(),
                    ui = uniffi.alkemio_ffi.BoardUiState(
                        tool = uniffi.alkemio_ffi.BoardTool.SELECT,
                        toolLocked = false,
                        selectionCount = 1uL,
                        locked = false,
                        grouped = false,
                        style = uniffi.alkemio_ffi.BoardStyleSummary(
                            io.alkem.messenger.ui.collab.emptyStylePatch(),
                            emptyList(),
                        ),
                        canUndo = false,
                        canRedo = false,
                        gridEnabled = false,
                        snapEnabled = false,
                        cursorKind = uniffi.alkemio_ffi.BoardCursorKind.DEFAULT,
                        selectedIds = listOf("el-elbow-1"),
                        selectedElbowId = "el-elbow-1",
                        selectedElbowInteriorSegments = listOf(2uL, 3uL, 4uL),
                        selectedElbowPinnedSegments = pinnedElbowSegments,
                    ),
                )
            }
            override fun minimap(): uniffi.alkemio_ffi.BoardMinimap {
                minimapCalls += 1
                return uniffi.alkemio_ffi.BoardMinimap(
                    sceneBounds = uniffi.alkemio_ffi.BoardRect(0.0, 0.0, 800.0, 400.0),
                    viewport = null,
                    items = listOf(
                        uniffi.alkemio_ffi.BoardMinimapItem(
                            id = "el-1",
                            bounds = uniffi.alkemio_ffi.BoardRect(10.0, 10.0, 120.0, 60.0),
                            fillColor = "#0B728522",
                            strokeColor = "#0B7285",
                            isFrame = false,
                            isSelected = true,
                        ),
                    ),
                )
            }
            override fun findText(query: String): List<uniffi.alkemio_ffi.BoardSearchHit> {
                findQueries.add(query)
                return listOf(
                    uniffi.alkemio_ffi.BoardSearchHit("el-hit-1", "Sync Gate", uniffi.alkemio_ffi.BoardRect(10.0, 10.0, 100.0, 50.0), false),
                    uniffi.alkemio_ffi.BoardSearchHit("el-hit-2", "Sync Core", uniffi.alkemio_ffi.BoardRect(200.0, 10.0, 100.0, 50.0), false),
                )
            }
            override fun fitElement(id: String) {
                fitElementIds.add(id)
            }
            override fun command(command: uniffi.alkemio_ffi.BoardCommand) {
                commands.add(command)
                if (command is uniffi.alkemio_ffi.BoardCommand.PinElbowSegment && !command.pinned) {
                    // Simulate Rust rerouting and shifting remaining pin index [2, 4] -> [3] -> []
                    pinnedElbowSegments = when {
                        pinnedElbowSegments == listOf(2uL, 4uL) && command.segmentIndex == 2uL -> listOf(3uL)
                        pinnedElbowSegments == listOf(3uL) && command.segmentIndex == 3uL -> emptyList()
                        else -> pinnedElbowSegments.filterNot { it == command.segmentIndex }
                    }
                }
            }
            override fun discardLocalEdits() {
                recoveryLog.add("DISCARD_LOCAL_EDITS")
            }
            override fun reloadSaved() {
                recoveryLog.add("RELOAD_SAVED")
            }
            override fun setViewport(rect: uniffi.alkemio_ffi.BoardRect) {}
            override fun setPointer(
                point: uniffi.alkemio_ffi.BoardPoint?,
                button: uniffi.alkemio_ffi.BoardPointerButton,
                tool: uniffi.alkemio_ffi.BoardPointerTool,
            ) {}
            override fun follow(clientId: ULong?) {}
            override fun fitScene() {}
            override fun fitFrame(id: String) {}
            override fun exportSvg(frameId: String?): String = "<svg/>"
            override suspend fun exportPdf(frameId: String?): ByteArray = "%PDF".toByteArray()
            override suspend fun resolveAsset(storageId: String, size: uniffi.alkemio_ffi.BoardImageSize): String = ""
            override fun park() {}
            override fun retry() {}
            override fun closeWindow() {
                recoveryLog.add("CLOSE_WINDOW")
            }
        }

        val liveGateway = object : AlkemioClientGateway by FakeGateway(restoreResult = true) {
            override suspend fun subscribeDocumentEvents(
                listener: uniffi.alkemio_ffi.FfiDocumentEventListener,
            ): EventSubscriptionHandle = object : EventSubscriptionHandle {
                override fun cancel() {}
            }
            override suspend fun openWhiteboard(
                id: String,
                intent: uniffi.alkemio_ffi.DocumentIntent,
                identity: uniffi.alkemio_ffi.CollabIdentity,
            ): BoardSessionGateway = advBoard
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-board-adv").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.openWhiteboardDocument("doc-adv", intent = uniffi.alkemio_ffi.DocumentIntent.EDIT)
        advanceUntilIdle()

        // 1. Minimap hidden by default -> ZERO minimap() FFI calls!
        assertEquals(0, minimapCalls)
        store.boardSetMinimapVisible("doc-adv", true)
        advanceUntilIdle()
        assertEquals(1, minimapCalls)
        assertEquals(1, store.uiState.value.openBoards["doc-adv"]?.minimap?.items?.size)

        // Frame with NO scene/selection change does NOT redundantly re-fetch minimap()
        store.boardFitScene("doc-adv")
        advanceUntilIdle()
        assertEquals(1, minimapCalls)

        // Frame WITH scene upsert refreshes minimap() cleanly
        nextUpserts = listOf(
            uniffi.alkemio_ffi.BoardDrawItem(
                id = "el-new",
                epoch = 2uL,
                x = 20.0,
                y = 20.0,
                width = 80.0,
                height = 40.0,
                angle = 0.0,
                bounds = uniffi.alkemio_ffi.BoardRect(20.0, 20.0, 80.0, 40.0),
                opacity = 1.0,
                clip = null,
                layer = uniffi.alkemio_ffi.BoardLayer.BASE,
                ops = byteArrayOf(),
            ),
        )
        store.boardFitScene("doc-adv")
        advanceUntilIdle()
        assertEquals(2, minimapCalls)

        // 2. Find on Canvas -> findText + fitElement + step next/prev + dismiss
        store.boardSetFindVisible("doc-adv", true)
        store.boardFindText("doc-adv", "Sync")
        advanceUntilIdle()
        assertEquals(listOf("Sync"), findQueries)
        assertEquals(listOf("el-hit-1"), fitElementIds)
        assertEquals(0, store.uiState.value.openBoards["doc-adv"]?.findActiveIndex)

        store.boardStepFindHit("doc-adv", +1)
        advanceUntilIdle()
        assertEquals(listOf("el-hit-1", "el-hit-2"), fitElementIds)
        assertEquals(1, store.uiState.value.openBoards["doc-adv"]?.findActiveIndex)

        store.boardSetFindVisible("doc-adv", false)
        assertTrue(store.uiState.value.openBoards["doc-adv"]?.findHits.orEmpty().isEmpty())

        // 3. SetImageCrop + re-index-safe multi-pin boardResetAllElbowPins ([2, 4] -> [3] -> [])
        val crop = uniffi.alkemio_ffi.BoardImageCrop(10.0, 10.0, 80.0, 80.0, 100.0, 100.0)
        store.boardCommand("doc-adv", uniffi.alkemio_ffi.BoardCommand.SetImageCrop("el-img-1", crop))
        store.boardCommand("doc-adv", uniffi.alkemio_ffi.BoardCommand.SetImageCrop("el-img-1", null))
        store.boardResetAllElbowPins("doc-adv", "el-elbow-1")
        advanceUntilIdle()
        assertEquals(
            listOf(
                uniffi.alkemio_ffi.BoardCommand.SetImageCrop("el-img-1", crop),
                uniffi.alkemio_ffi.BoardCommand.SetImageCrop("el-img-1", null),
                uniffi.alkemio_ffi.BoardCommand.PinElbowSegment("el-elbow-1", 2uL, false),
                uniffi.alkemio_ffi.BoardCommand.PinElbowSegment("el-elbow-1", 3uL, false),
            ),
            commands,
        )
        assertTrue(store.uiState.value.openBoards["doc-adv"]?.ui?.selectedElbowPinnedSegments.orEmpty().isEmpty())

        // 4. Real recovery: reloadSaved() + discardLocalEdits() flushed strictly before closeWindow()
        store.boardReloadSaved("doc-adv")
        advanceUntilIdle()
        store.boardDiscardLocalEdits("doc-adv")
        store.closeWhiteboardDocument("doc-adv")
        advanceUntilIdle()
        assertEquals(listOf("RELOAD_SAVED", "DISCARD_LOCAL_EDITS", "CLOSE_WINDOW"), recoveryLog)
    }

    @Test
    fun callParticipantIdentityResolvesDisplayNameFromRoomMembersAndDirectRoomTitleFallback() = runTest(testDispatcher) {
        val remoteUuid = "550e8400-e29b-41d4-a716-446655440000"
        val livekitIdentity = "@${remoteUuid.uppercase()}:alkem.io:DEV1"
        assertEquals(remoteUuid, extractActorIdFromCallIdentity(livekitIdentity))

        val membersGate = CompletableDeferred<List<uniffi.alkemio_ffi.FfiRoomMember>>()

        val transport = object : CallTransport {
            private val _events = MutableSharedFlow<CallTransportEvent>(extraBufferCapacity = 16)
            override val supportsLiveCalls: Boolean = true
            override val events = _events.asSharedFlow()
            fun emitParticipants(list: List<CallParticipantSnapshot>) {
                _events.tryEmit(CallTransportEvent.ParticipantsChanged(list))
            }
            override suspend fun connect(livekitUrl: String, jwt: String, enableMic: Boolean, enableCamera: Boolean) {
                _events.tryEmit(CallTransportEvent.Connected)
            }
            override suspend fun setMicEnabled(enabled: Boolean) {}
            override suspend fun setCameraEnabled(enabled: Boolean) {}
            override suspend fun flipCamera() {}
            override suspend fun startScreenShare(mediaProjectionPermissionResultData: android.content.Intent) {}
            override suspend fun stopScreenShare() {}
            override fun selectAudioRoute(route: CallAudioRoute) {}
            override fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override suspend fun disconnect() {}
        }

        val baseGateway = FakeGateway(restoreResult = true)
        val liveGateway = object : AlkemioClientGateway by baseGateway {
            override suspend fun listMembers(roomUuid: String): List<uniffi.alkemio_ffi.FfiRoomMember> =
                if (roomUuid == "room-design") membersGate.await() else emptyList()
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-call-names").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            callTransport = transport,
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Group call ("room-design"): blank remote.name with LiveKit @<uuid>:alkem.io:DEV1 resolves when listMembers returns
        store.startOrJoinCall("room-design", withVideo = false)
        runCurrent()
        transport.emitParticipants(
            listOf(
                CallParticipantSnapshot(id = "local", displayName = "You", isLocal = true),
                CallParticipantSnapshot(id = livekitIdentity, displayName = "", isLocal = false, hasScreenShare = true),
            ),
        )
        runCurrent()
        // Before members arrive, never shows raw UUID or "Unknown person"
        assertEquals("Participant", store.uiState.value.activeCall?.participants?.last()?.displayName)

        membersGate.complete(
            listOf(
                uniffi.alkemio_ffi.FfiRoomMember(
                    actorId = remoteUuid,
                    matrixUserId = "@$remoteUuid:alkem.io",
                    displayName = "Marcus Chen",
                    avatarMxc = "mxc://alkem.io/marcus",
                    avatarMonogram = "MC",
                    avatarColorIndex = 5u,
                    role = uniffi.alkemio_ffi.FfiMemberRole.MEMBER,
                    presence = uniffi.alkemio_ffi.FfiPresenceState.ONLINE,
                ),
            ),
        )
        advanceUntilIdle()
        val resolvedGroupPeer = store.uiState.value.activeCall!!.participants.last()
        assertEquals("Marcus Chen", resolvedGroupPeer.displayName)
        assertEquals("MC", resolvedGroupPeer.avatarMonogram)
        assertEquals("mxc://alkem.io/marcus", resolvedGroupPeer.avatarMxc)
        assertEquals(5u.toUByte(), resolvedGroupPeer.avatarColorIndex)
        assertEquals("Marcus Chen's screen", store.uiState.value.activeCall?.sharingSourceTitle)

        store.leaveActiveCall()
        advanceUntilIdle()

        // 2. Direct call ("room-sofia") with empty member list: falls back cleanly to DM room title even on "Unknown person" or raw UUID
        val dmRoom = store.uiState.value.allNonArchivedRooms.first { it.id == "room-sofia" }
        store.startOrJoinCall(dmRoom.id, withVideo = false)
        advanceUntilIdle()
        transport.emitParticipants(
            listOf(
                CallParticipantSnapshot(id = "local", displayName = "You", isLocal = true),
                CallParticipantSnapshot(id = livekitIdentity, displayName = "Unknown person", isLocal = false),
            ),
        )
        advanceUntilIdle()
        val resolvedDmPeer = store.uiState.value.activeCall!!.participants.last()
        assertEquals(dmRoom.title, resolvedDmPeer.displayName)
        assertEquals(dmRoom.avatarMonogram, resolvedDmPeer.avatarMonogram)
        assertEquals(dmRoom.avatarColorIndex, resolvedDmPeer.avatarColorIndex)
    }

    @Test
    fun shouldMirrorVideoRendererOnlyMirrorsLocalFrontCameraSelfView() {
        assertTrue(CallContractHelpers.shouldMirrorVideoRenderer(isLocal = true, isScreenShare = false, isFrontCamera = true))
        assertFalse(CallContractHelpers.shouldMirrorVideoRenderer(isLocal = true, isScreenShare = false, isFrontCamera = false))
        assertFalse(CallContractHelpers.shouldMirrorVideoRenderer(isLocal = true, isScreenShare = true, isFrontCamera = true))
        assertFalse(CallContractHelpers.shouldMirrorVideoRenderer(isLocal = false, isScreenShare = false, isFrontCamera = true))
        assertFalse(CallContractHelpers.shouldMirrorVideoRenderer(isLocal = false, isScreenShare = true, isFrontCamera = true))
    }

    @Test
    fun reconcileAudioRouteHandlesDisconnectFallbackHotplugAndPinnedSpeakerAndPermissionSettingsState() =
        runTest(testDispatcher) {
            // 1. Bluetooth disconnects mid-call -> falls back cleanly to WiredHeadset if plugged, else Speaker
            assertEquals(
                CallAudioRoute.WiredHeadset,
                CallContractHelpers.reconcileAudioRoute(
                    previousRoute = CallAudioRoute.Bluetooth,
                    availableRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.WiredHeadset),
                    userPinnedRoute = CallAudioRoute.Bluetooth,
                ),
            )
            assertEquals(
                CallAudioRoute.Speaker,
                CallContractHelpers.reconcileAudioRoute(
                    previousRoute = CallAudioRoute.Bluetooth,
                    availableRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece),
                    userPinnedRoute = null,
                ),
            )

            // 2. Bluetooth (or Wired/USB headset) hot-plugs while unpinned -> auto-routes smoothly
            assertEquals(
                CallAudioRoute.Bluetooth,
                CallContractHelpers.reconcileAudioRoute(
                    previousRoute = CallAudioRoute.Speaker,
                    availableRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.Bluetooth),
                    userPinnedRoute = null,
                ),
            )
            assertEquals(
                CallAudioRoute.WiredHeadset,
                CallContractHelpers.reconcileAudioRoute(
                    previousRoute = CallAudioRoute.Earpiece,
                    availableRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.WiredHeadset),
                    userPinnedRoute = null,
                ),
            )

            // 3. User-pinned Speaker stays pinned even when Bluetooth hot-plugs
            assertEquals(
                CallAudioRoute.Speaker,
                CallContractHelpers.reconcileAudioRoute(
                    previousRoute = CallAudioRoute.Speaker,
                    availableRoutes = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece, CallAudioRoute.Bluetooth),
                    userPinnedRoute = CallAudioRoute.Speaker,
                ),
            )

            // 4. Denied permission banner exposes Open Settings action and clears cleanly
            val store = AlkemioStore(
                dataDir = java.nio.file.Files.createTempDirectory("alkemio-perm-banner").toFile().absolutePath,
                secureStore = FakeSecureStore(),
                oauthAuthorizer = FakeOAuthAuthorizer(),
                localPrefs = InMemoryLocalPreferencesStore(),
                clientFactory = { _, _ -> FakeGateway(restoreResult = true) },
                ioDispatcher = testDispatcher,
                appShutdownScope = this,
            )
            store.setErrorBanner("Microphone permission is required to join a call.", offerOpenSettings = true)
            assertEquals("Microphone permission is required to join a call.", store.uiState.value.errorBanner)
            assertTrue(store.uiState.value.errorBannerOpenSettings)

            store.dismissErrorBanner()
            assertNull(store.uiState.value.errorBanner)
            assertFalse(store.uiState.value.errorBannerOpenSettings)
        }

    @Test
    fun liveTailReadMarkingRespectsForegroundAndBottomStateAndDeduplicates() = runTest(testDispatcher) {
        val templateItem = DemoFixtureFactory.timeline("room-design").first()
        fun makeItem(id: String, roomId: String, body: String) = templateItem.copy(
            id = id,
            matrixEventId = "\$$id",
            roomId = roomId,
            bodyPlain = body,
            sendState = uniffi.alkemio_ffi.FfiSendState.SENT,
            mediaMxcUri = null,
            isRedacted = false,
        )

        var eventListener: FfiEventListener? = null
        val markReadCalls = mutableListOf<String>()
        var unreadCount = 2u
        var fullyReadId: String? = "m-1"
        val currentTimeline = mutableListOf(
            makeItem("m-1", "room-design", "Hello"),
            makeItem("m-2", "room-design", "Second"),
        )

        val baseGateway = FakeGateway(restoreResult = true)
        val liveGateway = object : AlkemioClientGateway by baseGateway {
            override suspend fun subscribeEvents(listener: FfiEventListener): EventSubscriptionHandle {
                eventListener = listener
                return object : EventSubscriptionHandle {
                    override fun cancel() {}
                }
            }
            override fun cachedConversations(filter: FfiChatFilter, includeArchived: Boolean): List<FfiRoomSummary> =
                baseGateway.cachedConversations(filter, includeArchived).map { r ->
                    if (r.id == "room-design") {
                        r.copy(
                            unreadCount = unreadCount,
                            fullyReadEventId = fullyReadId,
                            lastMessageId = currentTimeline.lastOrNull()?.id,
                        )
                    } else {
                        r
                    }
                }
            override fun cachedTimeline(roomUuid: String, beforeTsMs: Long?, limit: UInt): List<FfiTimelineItem> =
                if (roomUuid == "room-design") currentTimeline.toList() else emptyList()
            override suspend fun markRoomAsRead(roomUuid: String): Boolean {
                markReadCalls.add("$roomUuid:${currentTimeline.lastOrNull()?.id}")
                unreadCount = 0u
                fullyReadId = currentTimeline.lastOrNull()?.id
                return true
            }
        }

        val store = AlkemioStore(
            dataDir = java.nio.file.Files.createTempDirectory("alkemio-live-read").toFile().absolutePath,
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Opening room while foreground + at-bottom marks read ONCE
        store.selectRoom("room-design")
        advanceUntilIdle()
        assertEquals(listOf("room-design:m-2"), markReadCalls)

        // 2. New message arrives while foreground + at-bottom -> automatically marks read!
        currentTimeline.add(makeItem("m-3", "room-design", "Incoming live"))
        unreadCount = 1u
        eventListener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(listOf("room-design:m-2", "room-design:m-3"), markReadCalls)

        // 3. Backgrounded -> new message does NOT send read receipt until onAppResumed()!
        store.onAppPaused()
        currentTimeline.add(makeItem("m-4", "room-design", "While backgrounded"))
        unreadCount = 1u
        eventListener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(listOf("room-design:m-2", "room-design:m-3"), markReadCalls)

        store.onAppResumed()
        advanceUntilIdle()
        assertEquals(listOf("room-design:m-2", "room-design:m-3", "room-design:m-4"), markReadCalls)

        // 4. Scrolled up -> new message does NOT send read receipt until reaching bottom!
        store.setTimelineAtBottom("room-design", false)
        currentTimeline.add(makeItem("m-5", "room-design", "While scrolled up"))
        unreadCount = 1u
        eventListener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(listOf("room-design:m-2", "room-design:m-3", "room-design:m-4"), markReadCalls)

        store.setTimelineAtBottom("room-design", true)
        advanceUntilIdle()
        assertEquals(
            listOf("room-design:m-2", "room-design:m-3", "room-design:m-4", "room-design:m-5"),
            markReadCalls,
        )

        // 5. Off-screen in Tablet Activity Feed -> does NOT mark read until returning to chat!
        store.setTabletActivityFeedVisible(true)
        currentTimeline.add(makeItem("m-6", "room-design", "While in Tablet Activity"))
        unreadCount = 1u
        eventListener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(4, markReadCalls.size)

        store.setTabletActivityFeedVisible(false)
        advanceUntilIdle()
        assertEquals("room-design:m-6", markReadCalls.last())

        // 6. Off-screen on non-Chats Phone tab -> does NOT mark read until returning to Chats!
        store.selectCompactTab(MobileRootTab.Settings)
        currentTimeline.add(makeItem("m-7", "room-design", "While in Settings tab"))
        unreadCount = 1u
        eventListener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(5, markReadCalls.size)

        store.selectCompactTab(MobileRootTab.Chats)
        advanceUntilIdle()
        assertEquals("room-design:m-7", markReadCalls.last())

        // 7. Full-screen Call Stage -> does NOT mark read until minimizing or leaving Call Stage!
        store.startOrJoinCall("room-design", withVideo = false)
        advanceUntilIdle()
        currentTimeline.add(makeItem("m-8", "room-design", "While in Call Stage"))
        unreadCount = 1u
        eventListener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(6, markReadCalls.size)

        store.setCallStageExpanded(false)
        advanceUntilIdle()
        assertEquals("room-design:m-8", markReadCalls.last())
    }

    @Test
    fun timelineEditDeleteGatingAndGapFillAutoScrollRulesWork() {
        val ownSentTextWithLocalEcho = DemoFixtureFactory.timeline("room-design").first().copy(
            id = "m-10",
            roomId = "room-design",
            bodyPlain = "Just sent",
            sendState = uniffi.alkemio_ffi.FfiSendState.SENT,
            localEchoId = "local-echo-10",
            mediaMxcUri = null,
            isRedacted = false,
        )
        assertTrue(io.alkem.messenger.ui.timeline.canEditTimelineMessage(ownSentTextWithLocalEcho, isOwn = true))
        assertTrue(io.alkem.messenger.ui.timeline.canDeleteTimelineMessage(ownSentTextWithLocalEcho, isOwn = true))

        val ownSentMediaWithLocalEcho = ownSentTextWithLocalEcho.copy(
            id = "m-11",
            mediaMxcUri = "mxc://alkem.io/photo-1",
        )
        assertFalse(io.alkem.messenger.ui.timeline.canEditTimelineMessage(ownSentMediaWithLocalEcho, isOwn = true))
        assertTrue(io.alkem.messenger.ui.timeline.canDeleteTimelineMessage(ownSentMediaWithLocalEcho, isOwn = true))

        val ownSending = ownSentTextWithLocalEcho.copy(id = "m-12", sendState = uniffi.alkemio_ffi.FfiSendState.LOCAL_ECHO)
        assertFalse(io.alkem.messenger.ui.timeline.canEditTimelineMessage(ownSending, isOwn = true))
        assertFalse(io.alkem.messenger.ui.timeline.canDeleteTimelineMessage(ownSending, isOwn = true))

        assertFalse(io.alkem.messenger.ui.timeline.canEditTimelineMessage(ownSentTextWithLocalEcho, isOwn = false))
        assertFalse(io.alkem.messenger.ui.timeline.canDeleteTimelineMessage(ownSentTextWithLocalEcho, isOwn = false))

        // Gap-fill hydration keeps viewport pinned when user was at bottom, preserves reading spot when scrolled up
        assertTrue(
            io.alkem.messenger.ui.timeline.shouldAutoScrollTimelineToBottom(
                roomChanged = false,
                ownMessageSent = false,
                wasPinnedToBottom = true,
                scrollToTopForPreview = false,
            ),
        )
        assertFalse(
            io.alkem.messenger.ui.timeline.shouldAutoScrollTimelineToBottom(
                roomChanged = false,
                ownMessageSent = false,
                wasPinnedToBottom = false,
                scrollToTopForPreview = false,
            ),
        )
        // Jumping to an older message suppresses turns.size auto-scroll even if previously pinned at bottom!
        assertFalse(
            io.alkem.messenger.ui.timeline.shouldAutoScrollTimelineToBottom(
                roomChanged = false,
                ownMessageSent = false,
                wasPinnedToBottom = true,
                scrollToTopForPreview = false,
                isJumpingToMessage = true,
                hasJumpTarget = false,
            ),
        )
        assertFalse(
            io.alkem.messenger.ui.timeline.shouldAutoScrollTimelineToBottom(
                roomChanged = false,
                ownMessageSent = false,
                wasPinnedToBottom = true,
                scrollToTopForPreview = false,
                isJumpingToMessage = false,
                hasJumpTarget = true,
            ),
        )
    }

    @Test
    fun timelineViewportResizeShiftAndUpwardScrollKeyboardDismissPlannersWork() {
        // 1. Viewport shrink (keyboard opening / composer growing) shifts upward by exact deltaPx
        assertEquals(
            320f,
            io.alkem.messenger.ui.timeline.computeTimelineViewportResizeScrollDeltaPx(
                previousHeightPx = 1000,
                currentHeightPx = 680,
                wasPinnedToBottom = true,
                isUserScrolling = false,
                isJumpingToMessage = false,
            ),
            1e-4f,
        )
        // Shrink while scrolled partway up also shifts by deltaPx so bottom-visible message stays uncovered
        assertEquals(
            240f,
            io.alkem.messenger.ui.timeline.computeTimelineViewportResizeScrollDeltaPx(
                previousHeightPx = 1000,
                currentHeightPx = 760,
                wasPinnedToBottom = false,
                isUserScrolling = false,
                isJumpingToMessage = false,
            ),
            1e-4f,
        )
        // 2. Viewport grow (keyboard closing) while scrolled up returns 0f so top reading position never jumps
        assertEquals(
            0f,
            io.alkem.messenger.ui.timeline.computeTimelineViewportResizeScrollDeltaPx(
                previousHeightPx = 680,
                currentHeightPx = 1000,
                wasPinnedToBottom = false,
                isUserScrolling = false,
                isJumpingToMessage = false,
            ),
            1e-4f,
        )
        // 3. Shrink during active user scroll or message jump returns 0f
        assertEquals(
            0f,
            io.alkem.messenger.ui.timeline.computeTimelineViewportResizeScrollDeltaPx(
                previousHeightPx = 1000,
                currentHeightPx = 680,
                wasPinnedToBottom = true,
                isUserScrolling = true,
                isJumpingToMessage = false,
            ),
            1e-4f,
        )
        assertEquals(
            0f,
            io.alkem.messenger.ui.timeline.computeTimelineViewportResizeScrollDeltaPx(
                previousHeightPx = 1000,
                currentHeightPx = 680,
                wasPinnedToBottom = true,
                isUserScrolling = false,
                isJumpingToMessage = true,
            ),
            1e-4f,
        )

        // 4. Upward scroll distance >= 64dp (128px @ 2x) dismisses once; latch blocks repeats in same gesture
        val dismiss = io.alkem.messenger.ui.timeline.TimelineUpwardScrollDismissState(
            distanceThresholdPx = 128f,
            velocityThresholdPxPerSec = 1200f,
        )
        // Small nudge (< 64dp) does NOT dismiss
        assertFalse(dismiss.onUserScrollDelta(50f))
        // Downward scroll toward newer messages (negative availableY) does NOT dismiss and resets accumulator
        assertFalse(dismiss.onUserScrollDelta(-20f))
        assertEquals(0f, dismiss.accumulatedUpwardPx, 1e-4f)
        // Upward drag crossing 64dp threshold dismisses exactly once
        assertFalse(dismiss.onUserScrollDelta(80f))
        assertTrue(dismiss.onUserScrollDelta(50f))
        assertFalse(dismiss.onUserScrollDelta(100f)) // latched for gesture!
        assertFalse(dismiss.onUserPreFling(2000f)) // still latched!

        // 5. Resetting gesture enables fast upward fling (>= 600dp/s = 1200px/s) to dismiss cleanly
        dismiss.resetGesture()
        assertFalse(dismiss.onUserPreFling(-1500f)) // fast downward fling toward newer messages must NOT dismiss
        assertFalse(dismiss.onUserPreFling(500f)) // slow fling below velocity threshold must NOT dismiss
        assertTrue(dismiss.onUserPreFling(1400f)) // fast upward fling dismisses!
        assertFalse(dismiss.onUserPreFling(1400f)) // latched!
    }

    private fun makeThreadItem(
        id: String,
        roomId: String,
        threadRootId: String?,
        sendState: uniffi.alkemio_ffi.FfiSendState = uniffi.alkemio_ffi.FfiSendState.SENT,
        body: String = "Thread reply $id",
    ): FfiTimelineItem = DemoFixtureFactory.timeline(roomId).first().copy(
        id = id,
        matrixEventId = "\$$id",
        roomId = roomId,
        bodyPlain = body,
        threadRootId = threadRootId,
        sendState = sendState,
    )

    @Test
    fun openThreadMarksLatestSentReplyReadOnceAndDeduplicatesRepeatRefresh() = runTest(testDispatcher) {
        val roomId = "room-design"
        val root = makeThreadItem(id = "root-1", roomId = roomId, threadRootId = null, body = "Root")
        val reply1 = makeThreadItem(id = "reply-1", roomId = roomId, threadRootId = root.id)
        val reply2 = makeThreadItem(id = "reply-2", roomId = roomId, threadRootId = root.id)
        val replies = mutableListOf(reply1, reply2)
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> listOf(root) }
            cachedThreadOverride = { _, _ -> replies.toList() }
            fetchThreadRepliesOverride = { _, _ -> FfiTimelinePage(replies.toList(), null, emptyList()) }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom(roomId)
        advanceUntilIdle()

        store.openThread(root)
        advanceUntilIdle()

        assertEquals(
            listOf(MarkReadCall(roomId, "reply-2", isPrivate = false, threadRootUuid = root.id)),
            gateway.markReadCalls,
        )

        // Repeat TimelineUpdated with the same latest reply must NOT duplicate markRead
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        advanceUntilIdle()
        assertEquals(1, gateway.markReadCalls.size)
    }

    @Test
    fun liveIncomingThreadReplyRefreshesOpenThreadAndMarksReadIncludingInFlightCoalescing() = runTest(testDispatcher) {
        val roomId = "room-design"
        val root = makeThreadItem(id = "root-1", roomId = roomId, threadRootId = null, body = "Root")
        val reply1 = makeThreadItem(id = "reply-1", roomId = roomId, threadRootId = root.id)
        val replies = mutableListOf(reply1)
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> listOf(root) }
            cachedThreadOverride = { _, _ -> replies.toList() }
            fetchThreadRepliesOverride = { _, _ -> FfiTimelinePage(replies.toList(), null, emptyList()) }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom(roomId)
        advanceUntilIdle()
        store.openThread(root)
        advanceUntilIdle()
        assertEquals(listOf("reply-1"), gateway.markReadCalls.map { it.eventUuid })

        // Hold reply-2 markRead in flight while reply-3 arrives -> reply-2 completes and reply-3 follows cleanly
        val gate = CompletableDeferred<Unit>()
        gateway.markReadGate = gate
        replies.add(makeThreadItem(id = "reply-2", roomId = roomId, threadRootId = root.id))
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        runCurrent()

        replies.add(makeThreadItem(id = "reply-3", roomId = roomId, threadRootId = root.id))
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        runCurrent()
        assertEquals(listOf("reply-1", "reply-2", "reply-3"), store.uiState.value.threadReplies.map { it.id })

        gateway.markReadGate = null
        gate.complete(Unit)
        advanceUntilIdle()

        assertEquals(
            listOf(
                MarkReadCall(roomId, "reply-1", isPrivate = false, threadRootUuid = root.id),
                MarkReadCall(roomId, "reply-2", isPrivate = false, threadRootUuid = root.id),
                MarkReadCall(roomId, "reply-3", isPrivate = false, threadRootUuid = root.id),
            ),
            gateway.markReadCalls,
        )
    }

    @Test
    fun threadReadSkipsRootOnlyAndPendingOrFailedRepliesUntilSent() = runTest(testDispatcher) {
        val roomId = "room-design"
        val root = makeThreadItem(id = "root-1", roomId = roomId, threadRootId = null, body = "Root")
        val replies = mutableListOf(
            root,
            makeThreadItem(
                id = "echo-1",
                roomId = roomId,
                threadRootId = root.id,
                sendState = uniffi.alkemio_ffi.FfiSendState.LOCAL_ECHO,
            ),
            makeThreadItem(
                id = "failed-1",
                roomId = roomId,
                threadRootId = root.id,
                sendState = uniffi.alkemio_ffi.FfiSendState.FAILED,
            ),
        )
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> listOf(root) }
            cachedThreadOverride = { _, _ -> replies.toList() }
            fetchThreadRepliesOverride = { _, _ -> FfiTimelinePage(replies.toList(), null, emptyList()) }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom(roomId)
        advanceUntilIdle()
        store.openThread(root)
        advanceUntilIdle()

        assertTrue("Root-only / pending / failed replies must not send thread markRead", gateway.markReadCalls.isEmpty())

        // Once a reply reaches SENT and OutboxUpdated arrives, markRead fires for it
        replies.add(makeThreadItem(id = "sent-1", roomId = roomId, threadRootId = root.id))
        gateway.listener!!.onEvent(FfiCoreEvent.OutboxUpdated(roomId))
        advanceUntilIdle()

        assertEquals(
            listOf(MarkReadCall(roomId, "sent-1", isPrivate = false, threadRootUuid = root.id)),
            gateway.markReadCalls,
        )
    }

    @Test
    fun threadReadSuppressedWhileAppPausedAndFiresOnResumeAndStopsOnClose() = runTest(testDispatcher) {
        val roomId = "room-design"
        val root = makeThreadItem(id = "root-1", roomId = roomId, threadRootId = null, body = "Root")
        val replies = mutableListOf(makeThreadItem(id = "reply-1", roomId = roomId, threadRootId = root.id))
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> listOf(root) }
            cachedThreadOverride = { _, _ -> replies.toList() }
            fetchThreadRepliesOverride = { _, _ -> FfiTimelinePage(replies.toList(), null, emptyList()) }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom(roomId)
        advanceUntilIdle()

        // Backgrounded before opening thread -> suppressed
        store.onAppPaused()
        store.openThread(root)
        advanceUntilIdle()
        assertTrue(gateway.markReadCalls.isEmpty())

        // Incoming reply while paused -> still suppressed
        replies.add(makeThreadItem(id = "reply-2", roomId = roomId, threadRootId = root.id))
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        advanceUntilIdle()
        assertTrue(gateway.markReadCalls.isEmpty())

        // Foreground resume -> marks latest reply read once
        store.onAppResumed()
        advanceUntilIdle()
        assertEquals(
            listOf(MarkReadCall(roomId, "reply-2", isPrivate = false, threadRootUuid = root.id)),
            gateway.markReadCalls,
        )

        // Closing thread via setInspectorMode(None) clears active thread and suppresses future thread markRead
        store.setInspectorMode(InspectorMode.None)
        assertNull(store.uiState.value.activeThreadRoot)
        replies.add(makeThreadItem(id = "reply-3", roomId = roomId, threadRootId = root.id))
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        advanceUntilIdle()
        assertEquals(1, gateway.markReadCalls.size)
    }

    @Test
    fun threadReadErrorClearsInFlightStateSoSubsequentRetrySucceeds() = runTest(testDispatcher) {
        val roomId = "room-design"
        val root = makeThreadItem(id = "root-1", roomId = roomId, threadRootId = null, body = "Root")
        val replies = mutableListOf(makeThreadItem(id = "reply-1", roomId = roomId, threadRootId = root.id))
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> listOf(root) }
            cachedThreadOverride = { _, _ -> replies.toList() }
            fetchThreadRepliesOverride = { _, _ -> FfiTimelinePage(replies.toList(), null, emptyList()) }
            failNextMarkRead = true
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom(roomId)
        advanceUntilIdle()

        // Note: openThread triggers cached load (fails) then fetchThreadReplies -> fresh load retries cleanly!
        // To test an isolated failure followed by a manual retry trigger, fail once on TimelineUpdated too:
        store.openThread(root)
        advanceUntilIdle()
        assertEquals(
            listOf(MarkReadCall(roomId, "reply-1", isPrivate = false, threadRootUuid = root.id)),
            gateway.markReadCalls,
        )

        // Now fail on a live incoming reply-2, verify it didn't stick in-flight, then retry on next event
        gateway.failNextMarkRead = true
        replies.add(makeThreadItem(id = "reply-2", roomId = roomId, threadRootId = root.id))
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        advanceUntilIdle()
        assertEquals(1, gateway.markReadCalls.size)

        // Retry via next TimelineUpdated succeeds cleanly
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated(roomId))
        advanceUntilIdle()
        assertEquals(
            listOf(
                MarkReadCall(roomId, "reply-1", isPrivate = false, threadRootUuid = root.id),
                MarkReadCall(roomId, "reply-2", isPrivate = false, threadRootUuid = root.id),
            ),
            gateway.markReadCalls,
        )
    }

    @Test
    fun presenceUpdatedHydratesActorsAndUpdatesRoomMembersInPlaceAndClearsOnSignOut() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedPresenceEntries = listOf(
                FfiActorPresence("demo-marcus", FfiPresenceState.ONLINE),
                FfiActorPresence("demo-priya", FfiPresenceState.OFFLINE),
            )
            roomsOverride = DemoFixtureFactory.rooms().map { room ->
                when (room.id) {
                    "room-sofia" -> room.copy(directPeerId = "demo-sofia", peerPresence = FfiPresenceState.OFFLINE)
                    "room-ai" -> room.copy(
                        directPeerId = "demo-ai",
                        isVirtualContributor = true,
                        peerPresence = null,
                    )
                    else -> room
                }
            }
            roomMembersOverride = DemoFixtureFactory.roomMembers().map { member ->
                when (member.actorId) {
                    "demo-marcus" -> member.copy(presence = FfiPresenceState.OFFLINE)
                    "demo-priya" -> member.copy(presence = FfiPresenceState.OFFLINE)
                    else -> member
                }
            }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Session ready hydrates actorPresenceById from cachedActorPresence()
        assertEquals(
            mapOf(
                "demo-marcus" to FfiPresenceState.ONLINE,
                "demo-priya" to FfiPresenceState.OFFLINE,
            ),
            store.uiState.value.actorPresenceById,
        )

        // 2. Selecting a group room loads roomMembers once and hydrates against actorPresenceById
        store.selectRoom("room-design")
        advanceUntilIdle()
        assertEquals(1, gateway.listMembersCalls)
        assertEquals(
            FfiPresenceState.ONLINE,
            store.uiState.value.roomMembers.first { it.actorId == "demo-marcus" }.presence,
        )
        assertEquals(
            FfiPresenceState.OFFLINE,
            store.uiState.value.roomMembers.first { it.actorId == "demo-priya" }.presence,
        )

        // 3. FfiCoreEvent.PresenceUpdated updates actorPresenceById AND roomMembers in place
        //    WITHOUT re-calling listMembers, and updates DM peerPresence while ignoring virtual contributors
        gateway.cachedPresenceEntries = listOf(
            FfiActorPresence("demo-marcus", FfiPresenceState.UNAVAILABLE),
            FfiActorPresence("demo-priya", FfiPresenceState.ONLINE),
            FfiActorPresence("demo-sofia", FfiPresenceState.ONLINE),
            FfiActorPresence("demo-ai", FfiPresenceState.ONLINE),
        )
        gateway.listener!!.onEvent(FfiCoreEvent.PresenceUpdated)
        advanceUntilIdle()

        assertEquals(1, gateway.listMembersCalls)
        assertEquals(FfiPresenceState.UNAVAILABLE, store.uiState.value.actorPresenceById["demo-marcus"])
        assertEquals(FfiPresenceState.ONLINE, store.uiState.value.actorPresenceById["demo-priya"])
        assertEquals(
            FfiPresenceState.UNAVAILABLE,
            store.uiState.value.roomMembers.first { it.actorId == "demo-marcus" }.presence,
        )
        assertEquals(
            FfiPresenceState.ONLINE,
            store.uiState.value.roomMembers.first { it.actorId == "demo-priya" }.presence,
        )
        assertEquals(
            FfiPresenceState.ONLINE,
            store.uiState.value.rooms.first { it.id == "room-sofia" }.peerPresence,
        )
        assertNull(store.uiState.value.rooms.first { it.id == "room-ai" }.peerPresence)

        // 4. signOut clears actorPresenceById cleanly
        store.signOut()
        advanceUntilIdle()
        assertTrue(store.uiState.value.actorPresenceById.isEmpty())
    }

    @Test
    fun openingDirectInspectorRefreshesPeerPresenceAndSkipsVirtualContributors() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true).apply {
            roomsOverride = DemoFixtureFactory.rooms().map { room ->
                when (room.id) {
                    "room-sofia" -> room.copy(directPeerId = "demo-sofia", peerPresence = FfiPresenceState.OFFLINE)
                    "room-ai" -> room.copy(
                        directPeerId = "demo-ai",
                        isVirtualContributor = true,
                        peerPresence = null,
                    )
                    else -> room
                }
            }
            refreshPresenceResponses["demo-sofia"] = FfiPresenceState.ONLINE
            refreshPresenceResponses["demo-ai"] = FfiPresenceState.ONLINE
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // Opening DM RoomInfo inspector best-effort refreshes peer presence
        store.selectRoom("room-sofia")
        advanceUntilIdle()
        store.setInspectorMode(InspectorMode.RoomInfo)
        advanceUntilIdle()

        assertEquals(listOf("demo-sofia"), gateway.refreshPresenceCalls)
        assertEquals(FfiPresenceState.ONLINE, store.uiState.value.actorPresenceById["demo-sofia"])
        assertEquals(
            FfiPresenceState.ONLINE,
            store.uiState.value.rooms.first { it.id == "room-sofia" }.peerPresence,
        )

        // Opening virtual contributor RoomInfo inspector must NOT refresh presence
        store.selectRoom("room-ai")
        advanceUntilIdle()
        store.setInspectorMode(InspectorMode.RoomInfo)
        advanceUntilIdle()

        assertEquals(listOf("demo-sofia"), gateway.refreshPresenceCalls)
        assertNull(store.uiState.value.rooms.first { it.id == "room-ai" }.peerPresence)
    }

    @Test
    fun unresolvedColdStartPeerAndVirtualContributorsKeepNullPresenceAndRoomInfoSkipsSelfAndVc() =
        runTest(testDispatcher) {
            val myId = DemoFixtureFactory.myProfile().id
            val baseDm = DemoFixtureFactory.rooms().first { it.id == "room-sofia" }
            val unresolvedDm = baseDm.copy(
                id = "room-cold-start",
                title = "New Peer",
                directPeerId = "peer-unresolved",
                peerPresence = null,
                isVirtualContributor = false,
            )
            val fallbackDmNoDirectPeer = baseDm.copy(
                id = "room-fallback-vc-and-self",
                title = "Fallback DM",
                directPeerId = null,
                peerPresence = null,
                isVirtualContributor = false,
            )
            val vcDm = baseDm.copy(
                id = "room-vc",
                title = "Alkemio AI",
                directPeerId = "actor-vc",
                peerPresence = null,
                isVirtualContributor = true,
            )
            val groupRoom = DemoFixtureFactory.rooms().first { it.id == "room-design" }
            val gateway = FakeGateway(restoreResult = true).apply {
                roomsOverride = listOf(unresolvedDm, fallbackDmNoDirectPeer, vcDm, groupRoom)
                cachedPresenceEntries = listOf(
                    FfiActorPresence("demo-marcus", FfiPresenceState.ONLINE),
                )
                roomMembersOverride = listOf(
                    FfiRoomMember(
                        actorId = myId,
                        matrixUserId = "@elena:example.org",
                        displayName = "Elena Vance",
                        avatarMxc = null,
                        avatarMonogram = "EV",
                        avatarColorIndex = 0u,
                        role = uniffi.alkemio_ffi.FfiMemberRole.ADMIN,
                        presence = FfiPresenceState.ONLINE,
                        isVirtualContributor = false,
                    ),
                    FfiRoomMember(
                        actorId = "actor-vc",
                        matrixUserId = "@ai:example.org",
                        displayName = "Alkemio AI",
                        avatarMxc = null,
                        avatarMonogram = "AI",
                        avatarColorIndex = 3u,
                        role = uniffi.alkemio_ffi.FfiMemberRole.MEMBER,
                        presence = FfiPresenceState.OFFLINE,
                        isVirtualContributor = true,
                    ),
                )
            }
            val store = AlkemioStore(
                dataDir = "/tmp/test-data",
                secureStore = FakeSecureStore(),
                oauthAuthorizer = FakeOAuthAuthorizer(),
                localPrefs = InMemoryLocalPreferencesStore(),
                clientFactory = { _, _ -> gateway },
                ioDispatcher = testDispatcher,
                appShutdownScope = this,
            )
            store.bootstrap()
            advanceUntilIdle()

            // Unresolved cold-start DM peer keeps peerPresence == null (never coerced to OFFLINE)
            assertNull(resolveDirectPeerPresence(unresolvedDm, store.uiState.value.actorPresenceById))
            assertNull(store.uiState.value.rooms.first { it.id == "room-cold-start" }.peerPresence)

            // Virtual contributor DM keeps null even if an entry somehow exists in map
            assertNull(
                resolveDirectPeerPresence(
                    vcDm,
                    store.uiState.value.actorPresenceById + ("actor-vc" to FfiPresenceState.ONLINE),
                ),
            )
            // Group room never resolves a DM peer presence dot
            assertNull(resolveDirectPeerPresence(groupRoom, store.uiState.value.actorPresenceById))

            // PresenceUpdated keeps unresolved peer as null (never coerces missing actor to OFFLINE)
            gateway.listener!!.onEvent(FfiCoreEvent.PresenceUpdated)
            advanceUntilIdle()
            assertNull(store.uiState.value.rooms.first { it.id == "room-cold-start" }.peerPresence)

            // Opening RoomInfo on a DM whose only members are self + VC must skip both self and VC
            store.selectRoom("room-fallback-vc-and-self")
            advanceUntilIdle()
            store.setInspectorMode(InspectorMode.RoomInfo)
            advanceUntilIdle()
            assertTrue(
                "RoomInfo must never call refreshActorPresence for self or virtual contributors",
                gateway.refreshPresenceCalls.isEmpty(),
            )
        }

    @Test
    fun openMediaLightboxIncludesMovVideosAndRequestMediaUpgradesThumbToFullSize() = runTest(testDispatcher) {
        val roomId = "room-design"
        val base = DemoFixtureFactory.timeline(roomId).first()
        val imageItem = base.copy(
            id = "img-1",
            roomId = roomId,
            mediaMxcUri = "mxc://alkem.io/img-1",
            mediaMimeType = "image/jpeg",
            mediaFilename = "photo.jpg",
            mediaKind = uniffi.alkemio_ffi.FfiMediaKind.IMAGE,
        )
        val movItem = base.copy(
            id = "vid-mov-1",
            roomId = roomId,
            mediaMxcUri = "mxc://alkem.io/vid-mov-1",
            mediaMimeType = "video/quicktime",
            mediaFilename = "clip.mov",
            mediaKind = null, // verify MIME-based video detection even when mediaKind is null
        )
        val thumbRequests = mutableListOf<String>()
        val fullRequests = mutableListOf<String>()
        val baseGateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> listOf(imageItem, movItem) }
            fetchRoomHistoryOverride = { _, _ -> FfiTimelinePage(listOf(imageItem, movItem), null, emptyList()) }
        }
        val liveGateway = object : AlkemioClientGateway by baseGateway {
            override suspend fun fetchMediaPath(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?): String {
                thumbRequests.add(mxcUri)
                return "/tmp/thumb-${mxcUri.substringAfterLast('/')}.jpg"
            }

            override suspend fun fetchMediaPathTracked(
                mxcUri: String,
                thumbWidth: UInt?,
                thumbHeight: UInt?,
                transferId: String,
                roomUuid: String?,
            ): String {
                fullRequests.add(mxcUri)
                return "/tmp/full-${mxcUri.substringAfterLast('/')}"
            }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom(roomId)
        advanceUntilIdle()

        // Thumbnail request caches thumb path first
        store.requestMedia(imageItem.mediaMxcUri, fullSize = false, roomId = roomId)
        advanceUntilIdle()
        assertEquals("/tmp/thumb-img-1.jpg", store.uiState.value.mediaPathCache[imageItem.mediaMxcUri])
        assertEquals(listOf("mxc://alkem.io/img-1"), thumbRequests)

        // Full-size request upgrades cached thumbnail to full-size path
        store.requestMedia(imageItem.mediaMxcUri, fullSize = true, roomId = roomId)
        advanceUntilIdle()
        assertEquals("/tmp/full-img-1", store.uiState.value.mediaPathCache[imageItem.mediaMxcUri])
        assertEquals(listOf("mxc://alkem.io/img-1"), fullRequests)

        // Opening lightbox on .mov video includes both image and .mov video and triggers full-size fetch
        store.openMediaLightbox(movItem)
        advanceUntilIdle()
        val lb = store.uiState.value.lightboxState
        assertNotNull(lb)
        assertEquals(listOf("img-1", "vid-mov-1"), lb!!.items.map { it.id })
        assertEquals(1, lb.currentIndex)
        assertEquals("/tmp/full-vid-mov-1", store.uiState.value.mediaPathCache[movItem.mediaMxcUri])
    }

    @Test
    fun lateThumbnailFetchNeverClobbersLoadedFullSizeMedia() = runTest(testDispatcher) {
        val roomId = "room-design"
        val mxc = "mxc://alkem.io/race-photo"
        val thumbGate = CompletableDeferred<Unit>()
        val baseGateway = FakeGateway(restoreResult = true)
        val liveGateway = object : AlkemioClientGateway by baseGateway {
            override suspend fun fetchMediaPath(mxcUri: String, thumbWidth: UInt?, thumbHeight: UInt?): String {
                thumbGate.await()
                return "/tmp/late-thumb.jpg"
            }

            override suspend fun fetchMediaPathTracked(
                mxcUri: String,
                thumbWidth: UInt?,
                thumbHeight: UInt?,
                transferId: String,
                roomUuid: String?,
            ): String = "/tmp/full-res.jpg"
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> liveGateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // Start slow thumbnail fetch, then complete full-size fetch before thumbnail returns
        store.requestMedia(mxc, fullSize = false, roomId = roomId)
        runCurrent()
        store.requestMedia(mxc, fullSize = true, roomId = roomId)
        runCurrent()
        assertEquals("/tmp/full-res.jpg", store.uiState.value.mediaPathCache[mxc])

        // Release late thumbnail fetch -> full-size cache entry MUST NOT be overwritten
        thumbGate.complete(Unit)
        advanceUntilIdle()
        assertEquals("/tmp/full-res.jpg", store.uiState.value.mediaPathCache[mxc])
    }

    @Test
    fun remoteScreenShareReconcilesLayoutOnStartPresenterSwitchManualOverrideAndStop() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val transportEvents = MutableSharedFlow<CallTransportEvent>(extraBufferCapacity = 32)
        val transport = object : CallTransport {
            override val supportsLiveCalls: Boolean = true
            override val events: SharedFlow<CallTransportEvent> = transportEvents.asSharedFlow()
            override suspend fun connect(livekitUrl: String, jwt: String, enableMic: Boolean, enableCamera: Boolean) {
                transportEvents.tryEmit(CallTransportEvent.Connected)
            }
            override suspend fun setMicEnabled(enabled: Boolean) {}
            override suspend fun setCameraEnabled(enabled: Boolean) {}
            override suspend fun flipCamera() {}
            override suspend fun startScreenShare(mediaProjectionPermissionResultData: android.content.Intent) {}
            override suspend fun stopScreenShare() {}
            override fun selectAudioRoute(route: CallAudioRoute) {}
            override fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
            override suspend fun disconnect() {}
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            callTransport = transport,
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.startOrJoinCall("room-design", withVideo = false)
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.GRID, store.uiState.value.activeCall?.layoutMode)

        val local = CallParticipantSnapshot("demo-elena", "Elena Vance", isLocal = true)
        val marcus = CallParticipantSnapshot("demo-marcus", "Marcus Chen", isLocal = false)
        val sofia = CallParticipantSnapshot("demo-sofia", "Sofia Lind", isLocal = false)

        // 1. Remote participant starts sharing -> auto-switches to SHARE_FOCUS
        transportEvents.emit(
            CallTransportEvent.ParticipantsChanged(
                listOf(local, marcus.copy(hasScreenShare = true), sofia),
            ),
        )
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.SHARE_FOCUS, store.uiState.value.activeCall?.layoutMode)
        assertEquals("Marcus Chen's screen", store.uiState.value.activeCall?.sharingSourceTitle)

        // 2. User manually selects GRID -> subsequent updates from the SAME presenter honor GRID
        store.setCallLayoutMode(FfiCallLayoutMode.GRID)
        transportEvents.emit(
            CallTransportEvent.ParticipantsChanged(
                listOf(local.copy(isSpeaking = true), marcus.copy(hasScreenShare = true), sofia),
            ),
        )
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.GRID, store.uiState.value.activeCall?.layoutMode)
        assertEquals("Marcus Chen's screen", store.uiState.value.activeCall?.sharingSourceTitle)

        // 3. Different remote presenter starts sharing -> auto-switches back to SHARE_FOCUS
        transportEvents.emit(
            CallTransportEvent.ParticipantsChanged(
                listOf(local, marcus, sofia.copy(hasScreenShare = true)),
            ),
        )
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.SHARE_FOCUS, store.uiState.value.activeCall?.layoutMode)
        assertEquals("Sofia Lind's screen", store.uiState.value.activeCall?.sharingSourceTitle)

        // 4. Sharing stops -> restores pre-share GRID layout and clears sharingSourceTitle
        transportEvents.emit(
            CallTransportEvent.ParticipantsChanged(listOf(local, marcus, sofia)),
        )
        advanceUntilIdle()
        assertEquals(FfiCallLayoutMode.GRID, store.uiState.value.activeCall?.layoutMode)
        assertNull(store.uiState.value.activeCall?.sharingSourceTitle)
    }

    @Test
    fun inCallChatHydratesIndependentlyTracksUnreadAndSendsToCallRoom() = runTest(testDispatcher) {
        val designTimeline = DemoFixtureFactory.timeline("room-design").toMutableList()
        val sofiaTimeline = DemoFixtureFactory.timeline("room-sofia").toMutableList()
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { roomUuid, _ ->
                if (roomUuid == "room-design") designTimeline.toList() else sofiaTimeline.toList()
            }
            fetchRoomHistoryOverride = { roomUuid, _ ->
                val list = if (roomUuid == "room-design") designTimeline.toList() else sofiaTimeline.toList()
                FfiTimelinePage(list, null, emptyList())
            }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // Join call in room-design, then browse a completely different room (room-sofia)
        store.startOrJoinCall("room-design", withVideo = false)
        advanceUntilIdle()
        store.selectRoom("room-sofia")
        advanceUntilIdle()
        assertEquals("room-sofia", store.uiState.value.selectedRoomId)
        assertFalse(store.uiState.value.isCallChatVisible)
        assertEquals(designTimeline.size, store.uiState.value.callRoomTimeline.size)
        assertEquals(0, store.uiState.value.callRoomUnreadCount)

        // Incoming message in call room while call chat is closed increments callRoomUnreadCount
        val incoming = designTimeline.first().copy(
            id = "call-live-1",
            roomId = "room-design",
            senderId = "demo-marcus",
            senderName = "Marcus Chen",
            bodyPlain = "Sharing the roadmap now",
        )
        designTimeline.add(incoming)
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(1, store.uiState.value.callRoomUnreadCount)
        assertEquals("call-live-1", store.uiState.value.callRoomTimeline.last().id)

        // Opening call chat clears unread count and fetches history for call room
        store.toggleCallChat()
        advanceUntilIdle()
        assertTrue(store.uiState.value.isCallChatVisible)
        assertEquals(0, store.uiState.value.callRoomUnreadCount)

        // Sending in call chat routes strictly to call.roomId ("room-design"), NOT selectedRoomId ("room-sofia")
        store.sendCallRoomMessage("Looks great!")
        advanceUntilIdle()
        assertEquals(listOf("room-design" to "Looks great!"), gateway.sentTextMessages)

        // Leaving call resets call chat visibility, timeline, and unread count
        store.leaveActiveCall()
        advanceUntilIdle()
        assertFalse(store.uiState.value.isCallChatVisible)
        assertTrue(store.uiState.value.callRoomTimeline.isEmpty())
        assertEquals(0, store.uiState.value.callRoomUnreadCount)
    }

    @Test
    fun pendingAttachRoomIdSurvivesViewModelScopeAndRejectsWrongRoom() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()

        // Capture on AlkemioStore (survives Activity/layout-class recreation across 600dp rotation)
        assertEquals("room-design", store.capturePendingAttachRoomId())
        val targetRoomId = store.consumePendingAttachRoomId()
        assertEquals("room-design", targetRoomId)
        assertNull(store.consumePendingAttachRoomId())

        val stagedDir = File(createTempDirectory("attach-room-test").toFile(), "staged_uploads").apply { mkdirs() }
        val goodFile = File(stagedDir, "clip.mov").apply { writeBytes(byteArrayOf(1, 2, 3)) }
        assertTrue(
            store.stagePickedFileForRoom(
                targetRoomId,
                PickedLocalFile(goodFile, "clip.mov", "video/quicktime", 3L),
            ),
        )
        assertEquals(1, store.uiState.value.stagedAttachments.size)

        // Switching rooms rejects stale targetRoomId and deletes owned temp upload file
        val staleFile = File(stagedDir, "stale.png").apply { writeBytes(byteArrayOf(4, 5, 6)) }
        store.selectRoom("room-sofia")
        advanceUntilIdle()
        assertFalse(
            store.stagePickedFileForRoom(
                "room-design",
                PickedLocalFile(staleFile, "stale.png", "image/png", 3L),
            ),
        )
        advanceUntilIdle()
        assertTrue(store.uiState.value.stagedAttachments.isEmpty())
        assertFalse("Temp upload for wrong room must be deleted", staleFile.exists())
    }

    @Test
    fun inCallChatPreservesComposerOnSendFailureCountsUnreadAcrossOutboxAndClearsOnJoinFailure() =
        runTest(testDispatcher) {
            val designTimeline = DemoFixtureFactory.timeline("room-design").toMutableList()
            var failNextJoin = false
            val baseGateway = FakeGateway(restoreResult = true).apply {
                cachedTimelineOverride = { _, _ -> designTimeline.toList() }
                fetchRoomHistoryOverride = { _, _ -> FfiTimelinePage(designTimeline.toList(), null, emptyList()) }
            }
            val liveGateway = object : AlkemioClientGateway by baseGateway {
                override suspend fun joinCall(roomUuid: String, callId: String): FfiLiveKitJoin {
                    if (failNextJoin) {
                        failNextJoin = false
                        throw FfiException.Network("join failed")
                    }
                    return baseGateway.joinCall(roomUuid, callId)
                }
            }
            val store = AlkemioStore(
                dataDir = "/tmp/test-data",
                secureStore = FakeSecureStore(),
                oauthAuthorizer = FakeOAuthAuthorizer(),
                localPrefs = InMemoryLocalPreferencesStore(),
                clientFactory = { _, _ -> liveGateway },
                ioDispatcher = testDispatcher,
                appShutdownScope = this,
            )
            store.bootstrap()
            advanceUntilIdle()
            store.startOrJoinCall("room-design", withVideo = false)
            advanceUntilIdle()

            // Opus #3: TimelineUpdated followed immediately by OutboxUpdated must NOT drop unread count
            designTimeline.add(
                designTimeline.first().copy(
                    id = "call-race-1",
                    roomId = "room-design",
                    senderId = "demo-marcus",
                    bodyPlain = "Message before outbox refresh",
                ),
            )
            baseGateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
            baseGateway.listener!!.onEvent(FfiCoreEvent.OutboxUpdated("room-design"))
            advanceUntilIdle()
            assertEquals(1, store.uiState.value.callRoomUnreadCount)

            // Opus #5: Failed sendCallRoomMessage preserves typed composer text; retry clears it
            store.toggleCallChat()
            advanceUntilIdle()
            store.updateCallChatComposerText("Do not lose this message")
            baseGateway.failNextSendText = true
            store.sendCallRoomMessage()
            advanceUntilIdle()
            assertEquals("Do not lose this message", store.uiState.value.callChatComposerText)
            assertNotNull(store.uiState.value.errorBanner)

            store.sendCallRoomMessage()
            advanceUntilIdle()
            assertEquals("", store.uiState.value.callChatComposerText)

            // Opus #4: Join failure clears activeCall, call chat visibility, timeline, unread, and composer text
            store.leaveActiveCall()
            advanceUntilIdle()
            failNextJoin = true
            store.startOrJoinCall("room-design", withVideo = false)
            // Toggle chat open while CONNECTING before joinCall fails
            store.setCallChatVisible(true)
            store.updateCallChatComposerText("Draft before failure")
            advanceUntilIdle()

            assertNull(store.uiState.value.activeCall)
            assertFalse(store.uiState.value.isCallChatVisible)
            assertTrue(store.uiState.value.callRoomTimeline.isEmpty())
            assertEquals(0, store.uiState.value.callRoomUnreadCount)
            assertEquals("", store.uiState.value.callChatComposerText)
        }

    @Test
    fun inCallChatHistoryBackfillDoesNotInflateUnreadOnlyNewTailMessagesCount() = runTest(testDispatcher) {
        val template = DemoFixtureFactory.timeline("room-design").first()
        val baselineMsg = template.copy(
            id = "msg-baseline",
            roomId = "room-design",
            senderId = "demo-marcus",
            timestampMs = 10_000L,
            sendState = uniffi.alkemio_ffi.FfiSendState.SENT,
        )
        val roomTimeline = mutableListOf(baselineMsg)
        val gateway = FakeGateway(restoreResult = true).apply {
            cachedTimelineOverride = { _, _ -> roomTimeline.toList() }
            fetchRoomHistoryOverride = { _, _ -> FfiTimelinePage(roomTimeline.toList(), null, emptyList()) }
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.startOrJoinCall("room-design", withVideo = false)
        advanceUntilIdle()
        assertEquals(1, store.uiState.value.callRoomTimeline.size)
        assertEquals(0, store.uiState.value.callRoomUnreadCount)

        // Backfill 5 older history messages BEFORE the baseline message -> unread MUST stay 0!
        val olderBackfill = (1..5).map { idx ->
            template.copy(
                id = "msg-older-$idx",
                roomId = "room-design",
                senderId = "demo-sofia",
                timestampMs = 5_000L + idx * 100L,
                sendState = uniffi.alkemio_ffi.FfiSendState.SENT,
            )
        }
        roomTimeline.addAll(0, olderBackfill)
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(6, store.uiState.value.callRoomTimeline.size)
        assertEquals(0, store.uiState.value.callRoomUnreadCount)

        // 1 new live SENT message arrives AFTER the baseline message -> unread becomes 1
        roomTimeline.add(
            template.copy(
                id = "msg-live-tail",
                roomId = "room-design",
                senderId = "demo-marcus",
                timestampMs = 11_000L,
                sendState = uniffi.alkemio_ffi.FfiSendState.SENT,
            ),
        )
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(1, store.uiState.value.callRoomUnreadCount)

        // Repeated snapshot with no newer message keeps unread strictly at 1
        gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
        advanceUntilIdle()
        assertEquals(1, store.uiState.value.callRoomUnreadCount)
    }

    @Test
    fun inCallChatSendWhileConnectingClearsSendingStateAfterJoinCompletesAndEmptyBaselineIgnoresOlderBackfill() =
        runTest(testDispatcher) {
            val template = DemoFixtureFactory.timeline("room-design").first()
            val roomTimeline = mutableListOf<FfiTimelineItem>()
            val joinGate = CompletableDeferred<Unit>()
            val sendGate = CompletableDeferred<Unit>()
            val gateway = FakeGateway(restoreResult = true).apply {
                cachedTimelineOverride = { _, _ -> roomTimeline.toList() }
                fetchRoomHistoryOverride = { _, _ -> FfiTimelinePage(roomTimeline.toList(), null, emptyList()) }
                joinCallGate = joinGate
                sendTextGate = sendGate
            }
            val store = AlkemioStore(
                dataDir = "/tmp/test-data",
                secureStore = FakeSecureStore(),
                oauthAuthorizer = FakeOAuthAuthorizer(),
                localPrefs = InMemoryLocalPreferencesStore(),
                clientFactory = { _, _ -> gateway },
                ioDispatcher = testDispatcher,
                appShutdownScope = this,
            )
            store.bootstrap()
            advanceUntilIdle()

            // Start call -> CONNECTING with empty cached baseline and joinCall held open
            store.startOrJoinCall("room-design", withVideo = false)
            runCurrent()
            assertNull(store.uiState.value.activeCall?.joinToken)

            // Backfilling older messages (timestampMs < startedAtMs) on an empty baseline must NOT inflate unread
            roomTimeline.add(
                template.copy(
                    id = "msg-pre-call-history",
                    roomId = "room-design",
                    senderId = "demo-marcus",
                    timestampMs = 1_000L,
                    sendState = uniffi.alkemio_ffi.FfiSendState.SENT,
                ),
            )
            gateway.listener!!.onEvent(FfiCoreEvent.TimelineUpdated("room-design"))
            runCurrent()
            assertEquals(0, store.uiState.value.callRoomUnreadCount)

            // Send in-call chat while still CONNECTING (joinToken == null), complete joinCall mid-send,
            // then complete sendTextMessage -> isSendingCallChatMessage MUST reset to false and clear composer!
            store.setCallChatVisible(true)
            store.updateCallChatComposerText("Hello while connecting")
            store.sendCallRoomMessage()
            runCurrent()
            assertTrue(store.uiState.value.isSendingCallChatMessage)

            joinGate.complete(Unit)
            runCurrent()
            assertNotNull(store.uiState.value.activeCall?.joinToken)

            sendGate.complete(Unit)
            advanceUntilIdle()
            assertFalse(store.uiState.value.isSendingCallChatMessage)
            assertEquals("", store.uiState.value.callChatComposerText)
        }

    // MARK: - WP-M7-1b: Spaces Lens, Polls, RoomInterest, Activity Briefing & Collabora WOPI Tests

    @Test
    fun spacesSwitcherLoadsCachedThenRemoteAndPinNeverSubscribesRooms() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        assertEquals(3, store.uiState.value.spaces.size)
        assertEquals(4, store.uiState.value.continueWorkingItems.size)
        assertTrue(store.uiState.value.continueWorkingItems.any { it.kind == uniffi.alkemio_ffi.FfiWorkObjectKind.PDF })
        assertEquals(2, store.uiState.value.pinnedSpaces.size)

        // Pinning a Space locally updates local pins and NEVER acquires a Matrix RoomInterest lease
        store.togglePinSpace("space-mobility-sub")
        advanceUntilIdle()
        assertTrue(store.uiState.value.pinnedSpaces.any { it.id == "space-mobility-sub" })
        assertEquals(listOf("space-mobility-sub" to true), gateway.pinnedCalls)
        assertTrue("Pinning a Space must never subscribe to Matrix rooms", gateway.acquiredRoomInterests.isEmpty())
    }

    @Test
    fun spaceLensWelcomeShowsOnceAndPersistsWelcomedAtMs() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        assertTrue(store.uiState.value.showSpaceWelcomeSheet)

        store.dismissSpaceWelcome()
        advanceUntilIdle()
        assertFalse(store.uiState.value.showSpaceWelcomeSheet)
        assertNotNull(gateway.savedLensStates["space-climate-lab"]?.welcomedAtMs)

        // Re-entering the same Space lens does not show the one-time Welcome sheet again
        store.clearSpaceLens()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        assertFalse(store.uiState.value.showSpaceWelcomeSheet)
    }

    @Test
    fun pollRequiresExplicitSubmitAndEnforcesMinMaxChoices() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()

        // Tapping options updates draft only — NEVER auto-votes!
        store.togglePollOptionDraft(DemoFixtureFactory.DEMO_POST_POLL_1_ID, "opt-1")
        store.togglePollOptionDraft(DemoFixtureFactory.DEMO_POST_POLL_1_ID, "opt-2")
        // Third choice exceeds maxChoices=2 and must be ignored
        store.togglePollOptionDraft(DemoFixtureFactory.DEMO_POST_POLL_1_ID, "opt-3")
        advanceUntilIdle()
        assertEquals(setOf("opt-1", "opt-2"), store.uiState.value.pollDraftSelections[DemoFixtureFactory.DEMO_POST_POLL_1_ID])
        assertTrue("Tapping poll options must never auto-vote", gateway.votePollCalls.isEmpty())

        // Explicit Submit sends exact selected option IDs once
        store.submitPollVote(DemoFixtureFactory.DEMO_POST_POLL_1_ID)
        advanceUntilIdle()
        assertEquals(1, gateway.votePollCalls.size)
        assertEquals(DemoFixtureFactory.DEMO_POST_POLL_1_ID, gateway.votePollCalls.first().first)
        assertEquals(setOf("opt-1", "opt-2"), gateway.votePollCalls.first().second.toSet())
        val updatedPoll = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_POLL_1_ID }.poll!!
        assertEquals(setOf("opt-1", "opt-2"), updatedPoll.myVotes.toSet())
    }

    @Test
    fun roomInterestSlotBalanceAcrossOpenSwitchCancelAndSignOut() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()

        // 1. Open Post Comments -> populates main slot
        store.openDiscussionRoom(
            roomId = "room-post-comments",
            kind = FfiRoomKind.COMMENTS,
            title = "Comments",
            ownerTag = "post",
        )
        advanceUntilIdle()
        assertEquals(
            "room-post-comments" to FfiRoomKind.COMMENTS,
            gateway.activeRoomInterestSlots[ROOM_INTEREST_SLOT_MAIN],
        )

        // 2. Switch to Space Updates -> replaces main slot cleanly
        store.setSpaceScope(SpaceScope.UPDATES)
        advanceUntilIdle()
        assertEquals(
            "room-space-updates" to FfiRoomKind.UPDATES,
            gateway.activeRoomInterestSlots[ROOM_INTEREST_SLOT_MAIN],
        )

        // 3. Switch back to ALL -> clears main slot
        store.setSpaceScope(SpaceScope.ALL)
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        // 4. Mid-flight cancellation while setRoomInterestSlot is suspended -> slot MUST still be cleared!
        val gate = CompletableDeferred<Unit>()
        gateway.acquireRoomInterestGate = gate
        store.openDiscussionRoom(
            roomId = "room-post-comments",
            kind = FfiRoomKind.COMMENTS,
            title = "Cancelled mid-flight",
            ownerTag = "post",
        )
        runCurrent()
        store.closeDiscussionRoom()
        gate.complete(Unit)
        advanceUntilIdle()
        assertTrue("Cancelled mid-flight slot must be cleared", gateway.activeRoomInterestSlots.isEmpty())

        // 5. Tab switch, Tablet section switch, selectRoom, openSpacePost, setReviewModeActive,
        //    openWopiDocument, reloadWopiDocument all clear active slot immediately!
        gateway.acquireRoomInterestGate = null
        store.openDiscussionRoom("room-post-comments", FfiRoomKind.COMMENTS, "Tab switch", ownerTag = "post")
        advanceUntilIdle()
        store.selectCompactTab(MobileRootTab.Activity)
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        store.openDiscussionRoom("room-post-comments", FfiRoomKind.COMMENTS, "Tablet switch", ownerTag = "post")
        advanceUntilIdle()
        store.selectTabletSection(TabletPrimarySection.Chats)
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        store.openDiscussionRoom("room-post-comments", FfiRoomKind.COMMENTS, "Room switch", ownerTag = "post")
        advanceUntilIdle()
        store.selectRoom("room-design")
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        val post = DemoFixtureFactory.spacePosts("space-climate-lab").first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        store.openDiscussionRoom("room-post-comments", FfiRoomKind.COMMENTS, "Post switch", ownerTag = "post")
        advanceUntilIdle()
        store.openSpacePost(post, enterReviewMode = false)
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        store.openDiscussionRoom("room-post-comments", FfiRoomKind.COMMENTS, "Review toggle", ownerTag = "post")
        advanceUntilIdle()
        store.setReviewModeActive(true)
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        store.openDiscussionRoom("room-post-comments", FfiRoomKind.COMMENTS, "WOPI open", ownerTag = "post")
        advanceUntilIdle()
        store.openWopiDocument(
            documentId = "doc-office-budget",
            title = "Budget.xlsx",
            docType = DocumentKind.OFFICE_SHEET,
            discussionRoomId = "room-doc-discussion",
        )
        runCurrent()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        store.toggleWopiDiscussion(isCompact = false)
        runCurrent()
        assertEquals(
            "room-doc-discussion" to FfiRoomKind.COMMENTS,
            gateway.activeRoomInterestSlots[wopiRoomInterestSlot("doc-office-budget")],
        )
        store.reloadWopiDocument()
        runCurrent()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())
        store.closeWopiDocument()
        advanceUntilIdle()

        // 6. Tab round-trip on SpaceScope.UPDATES: leaving Spaces clears slot, returning restores Updates!
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        store.setSpaceScope(SpaceScope.UPDATES)
        advanceUntilIdle()
        assertNotNull(store.uiState.value.activeDiscussion)
        assertEquals(
            "room-space-updates" to FfiRoomKind.UPDATES,
            gateway.activeRoomInterestSlots[ROOM_INTEREST_SLOT_MAIN],
        )

        store.selectCompactTab(MobileRootTab.Activity)
        advanceUntilIdle()
        assertNull(store.uiState.value.activeDiscussion)
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        store.selectCompactTab(MobileRootTab.Spaces)
        advanceUntilIdle()
        assertNotNull("Returning to Spaces with active UPDATES scope must re-open Updates room", store.uiState.value.activeDiscussion)
        assertEquals("room-space-updates", store.uiState.value.activeDiscussion?.roomId)
        assertEquals(
            "room-space-updates" to FfiRoomKind.UPDATES,
            gateway.activeRoomInterestSlots[ROOM_INTEREST_SLOT_MAIN],
        )

        // 7. Opening a WOPI doc from Continue working while on SpaceScope.UPDATES clears Updates,
        //    and closeWopiDocument re-acquires & restores Updates cleanly!
        val wopiContinueItem = DemoFixtureFactory.continueWorkingItems().first { it.kind == uniffi.alkemio_ffi.FfiWorkObjectKind.OFFICE_DOC }
        store.openContinueWorkingItem(wopiContinueItem, isTablet = true)
        runCurrent()
        assertNull(store.uiState.value.activeDiscussion)
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())
        store.closeWopiDocument()
        advanceUntilIdle()
        assertNotNull("Closing WOPI while on SpaceScope.UPDATES must re-open Updates room", store.uiState.value.activeDiscussion)
        assertEquals("room-space-updates", store.uiState.value.activeDiscussion?.roomId)

        // 8. selectRoom while WOPI discussion is open clears both activeDiscussion and activeWopiDocument.showDiscussion
        store.openWopiDocument(
            documentId = "doc-office-budget",
            title = "Budget.xlsx",
            docType = DocumentKind.OFFICE_SHEET,
            discussionRoomId = "room-doc-discussion",
        )
        runCurrent()
        store.toggleWopiDiscussion(isCompact = false)
        runCurrent()
        assertTrue(store.uiState.value.activeWopiDocument?.showDiscussion == true)
        store.selectRoom("room-design")
        runCurrent()
        assertFalse("selectRoom must keep WOPI showDiscussion in sync", store.uiState.value.activeWopiDocument?.showDiscussion == true)
        store.closeWopiDocument()
        advanceUntilIdle()

        // 9. Open a new slot and signOut() -> calls clearAllRoomInterestSlots() cleanly
        store.openDiscussionRoom(
            roomId = "room-post-comments",
            kind = FfiRoomKind.COMMENTS,
            title = "Before signOut",
            ownerTag = "post",
        )
        advanceUntilIdle()
        store.signOut()
        advanceUntilIdle()
        assertTrue("signOut must invoke clearAllRoomInterestSlots", gateway.clearAllRoomInterestSlotsCalls >= 1)
        assertTrue("All RoomInterest slots must be empty after signOut", gateway.activeRoomInterestSlots.isEmpty())
    }

    @Test
    fun invitationActionStrictlyGatesAcceptDeclineWithoutClientAllowlistsOrProbes() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        val detailCallsBefore = gateway.spaceDetailCallCount
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()
        assertEquals(
            "Loading notifications must NEVER issue N+1 getSpaceDetail invitation probes",
            detailCallsBefore,
            gateway.spaceDetailCallCount,
        )

        val spaceInvite = DemoFixtureFactory.notifications().first { it.id == DemoFixtureFactory.DEMO_NOTIF_4_ID }
        val settledInvite = spaceInvite.copy(id = "notif-settled", invitationAction = null)
        val readInvite = spaceInvite.copy(isRead = true)

        // Accept/Decline is driven strictly by Rust-populated `item.invitationAction`
        val state = AlkemioUiState(respondedRequestIds = setOf("req-already-responded"))
        val activeAction = state.activeInvitationActionFor(spaceInvite)
        assertNotNull(activeAction)
        assertEquals("ACCEPT", activeAction?.acceptEvent)
        assertEquals("REJECT", activeAction?.rejectEvent)

        assertNotNull(
            "Read but unresponded invitation with invitationAction must still show Accept/Decline",
            state.activeInvitationActionFor(readInvite),
        )
        assertNull(
            "Item with null invitationAction must NEVER show Accept/Decline",
            state.activeInvitationActionFor(settledInvite),
        )
        assertNull(
            "Responded invitation must hide Accept/Decline",
            state.activeInvitationActionFor(
                spaceInvite.copy(
                    invitationAction = FfiInvitationAction(
                        requestId = "req-already-responded",
                        spaceId = "space-open-energy",
                        acceptEvent = "ACCEPT",
                        rejectEvent = "REJECT",
                    ),
                ),
            ),
        )

        // Generated ClarityStrings singular/plural count formatting for 1 vs 2
        assertEquals("1 response", formatResponsesCount(1u))
        assertEquals("2 responses", formatResponsesCount(2u))
        assertEquals("1 vote", formatPollVotesCount(1u))
        assertEquals("2 votes", formatPollVotesCount(2u))
        assertEquals("1 member", formatMembersCount(1u))
        assertEquals("2 members", formatMembersCount(2u))

        // Responded invitation leaves Still open and moves to Earlier
        val before = classifyActivityBriefing(listOf(readInvite), respondedRequestIds = emptySet())
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_4_ID), before.stillOpen.map { it.id })
        val after = classifyActivityBriefing(listOf(readInvite), respondedRequestIds = setOf(DemoFixtureFactory.DEMO_REQ_OPEN_ENERGY_1_ID))
        assertTrue(after.stillOpen.isEmpty())
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_4_ID), after.earlier.map { it.id })
    }

    @Test
    fun unlimitedMultiSelectPollAllowsAnyCountAboveMinChoicesAndFormatsChoiceHints() {
        val basePoll = DemoFixtureFactory.spacePosts("space-climate-lab").first { it.id == DemoFixtureFactory.DEMO_POST_POLL_1_ID }.poll!!

        // Case A: minChoices = 2, maxChoices = 0 (unlimited)
        val pollMin2Unlimited = basePoll.copy(allowsMultiple = true, minChoices = 2u, maxChoices = 0u)
        var sel = togglePollDraftOption(pollMin2Unlimited, emptySet(), "opt-1")
        assertEquals(setOf("opt-1"), sel)
        assertFalse("1 choice must be invalid when minChoices=2", evaluatePoll(pollMin2Unlimited, sel).canSubmit)
        val evalAtLeast = evaluatePoll(pollMin2Unlimited, sel)
        assertEquals(FfiPollChoiceHintKind.AT_LEAST, evalAtLeast.hintKind)
        assertEquals("Choose at least 2", formatPollChoiceHint(evalAtLeast))

        sel = togglePollDraftOption(pollMin2Unlimited, sel, "opt-2")
        assertEquals(setOf("opt-1", "opt-2"), sel)
        assertTrue("2 choices valid when min=2, max=0", evaluatePoll(pollMin2Unlimited, sel).canSubmit)
        sel = togglePollDraftOption(pollMin2Unlimited, sel, "opt-3")
        assertEquals(setOf("opt-1", "opt-2", "opt-3"), sel)
        assertTrue("3 choices valid when min=2, max=0 (unlimited)", evaluatePoll(pollMin2Unlimited, sel).canSubmit)

        // Case B: range 1..2
        val evalRange = evaluatePoll(basePoll, setOf("opt-1"))
        assertEquals(FfiPollChoiceHintKind.RANGE, evalRange.hintKind)
        assertEquals("Choose 1–2", formatPollChoiceHint(evalRange))

        // Case C: minChoices = 1, maxChoices = 0 (unlimited)
        val pollMin1Unlimited = basePoll.copy(allowsMultiple = true, minChoices = 1u, maxChoices = 0u)
        assertFalse(evaluatePoll(pollMin1Unlimited, emptySet()).canSubmit)
        assertTrue(evaluatePoll(pollMin1Unlimited, setOf("opt-1")).canSubmit)
        assertTrue(evaluatePoll(pollMin1Unlimited, setOf("opt-1", "opt-2", "opt-3")).canSubmit)
    }

    @Test
    fun wopiOpenInBrowserUrlNeverExposesEditorUrlOrAccessToken() {
        val editorUrl = "https://office.example.org/browser/dist/cool.html?WOPISrc=https%3A%2F%2Fexample.org%2Fwopi%2Ffiles%2Fdoc-1&access_token=secret123"
        val canonicalWebUrl = "https://example.org/spaces/climate-lab/posts/q2-regional-impact-budget"

        assertEquals(canonicalWebUrl, resolveSafeWopiBrowserUrl(canonicalWebUrl, editorUrl))
        assertNull("Must NEVER return session.editorUrl", resolveSafeWopiBrowserUrl(editorUrl, editorUrl))
        assertNull("Must NEVER return URL carrying access_token=", resolveSafeWopiBrowserUrl("https://example.org/doc?access_token=abc", editorUrl))
        assertNull("Must NEVER return URL carrying WOPISrc=", resolveSafeWopiBrowserUrl("https://office.example.org/cool.html?WOPISrc=123", editorUrl))
        assertNull("Null browserUrl hides Open in browser", resolveSafeWopiBrowserUrl(null, editorUrl))

        val wopiNoBrowserUrl = ActiveWopiDocumentState(
            documentId = "doc-1",
            title = "Budget.xlsx",
            docType = DocumentKind.OFFICE_SHEET,
            browserUrl = null,
            session = DemoFixtureFactory.wopiSession("doc-1"),
        )
        assertNull(wopiNoBrowserUrl.safeOpenInBrowserUrl)
    }

    @Test
    fun activityBriefingQueueInviteResponseAndCommentContextDeepLink() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()

        val briefing = store.uiState.value.activityBriefing
        assertTrue(
            "Unread mention & invite belong in Needs you",
            briefing.needsYou.map { it.id }.containsAll(listOf(DemoFixtureFactory.DEMO_NOTIF_1_ID, DemoFixtureFactory.DEMO_NOTIF_4_ID)),
        )
        assertTrue("Unread post_published belongs in Moved", briefing.moved.any { it.id == DemoFixtureFactory.DEMO_NOTIF_2_ID })

        // Queue Reader steps through Needs you
        store.startActivityQueue()
        assertTrue(store.uiState.value.activityQueueActive)
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_1_ID, store.uiState.value.activeActivityQueueItem?.id)
        store.nextActivityQueueItem()
        assertEquals(DemoFixtureFactory.DEMO_NOTIF_4_ID, store.uiState.value.activeActivityQueueItem?.id)

        // Inline Accept on invitation uses exact Rust invitationAction verbs and marks notification read
        val inviteNotif = store.uiState.value.alkemioNotifications.first { it.id == DemoFixtureFactory.DEMO_NOTIF_4_ID }
        val inviteAction = requireNotNull(store.uiState.value.activeInvitationActionFor(inviteNotif))
        assertEquals("ACCEPT", inviteAction.acceptEvent)
        assertEquals("REJECT", inviteAction.rejectEvent)
        store.respondToMembershipRequest(inviteAction.requestId, inviteAction.acceptEvent, inviteNotif.id)
        advanceUntilIdle()
        assertEquals(listOf(DemoFixtureFactory.DEMO_REQ_OPEN_ENERGY_1_ID to "ACCEPT"), gateway.membershipRequestResponses)
        assertTrue(DemoFixtureFactory.DEMO_REQ_OPEN_ENERGY_1_ID in store.uiState.value.respondedRequestIds)

        // Exact comment deep-link calls fetchRoomMessageContext(roomId, msgId, 20u) and highlights msgId
        store.openNotificationCommentContext(
            roomId = "room-post-comments",
            messageId = "disc-m2",
            title = "Alkemio Release Notes",
            notificationId = DemoFixtureFactory.DEMO_NOTIF_3_ID,
        )
        advanceUntilIdle()
        assertEquals(listOf(Triple("room-post-comments", "disc-m2", 20u)), gateway.contextFetchCalls)
        assertEquals("disc-m2", store.uiState.value.activeDiscussion?.highlightedMessageId)
        assertEquals("tok-start", store.uiState.value.activeDiscussion?.contextStartToken)

        store.closeDiscussionRoom()
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())
    }

    @Test
    fun wopiSessionRefreshesBeforeExpiryAndDiscussionClearsNamedSlotOnClose() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true).apply {
            // 4 minutes remaining -> Rust computeWopiRefreshDelayMs schedules at remaining / 2 (120s)
            wopiExpiresOffsetMs = 240_000L
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.openWopiDocument(
            documentId = "doc-office-budget",
            title = "Q2 Regional Impact Budget.xlsx",
            docType = DocumentKind.OFFICE_SHEET,
            discussionRoomId = "room-doc-discussion",
            discussionTitle = "Q2 Regional Impact Budget.xlsx",
            returnTitle = "Climate Lab",
        )
        runCurrent()
        assertEquals(1, gateway.wopiOpenCalls.size)
        assertEquals("tok-1", store.uiState.value.activeWopiDocument?.session?.token)

        // Advance virtual time past Rust's computeWopiRefreshDelayMs (remaining / 2 = 120s) -> refresh fires once
        advanceTimeBy(121_000L)
        runCurrent()
        assertEquals(2, gateway.wopiOpenCalls.size)
        assertEquals("tok-2", store.uiState.value.activeWopiDocument?.session?.token)

        // Toggle Discussion -> sets named slot "wopi:doc-office-budget"; closing WOPI clears slot & cancels refresh
        store.toggleWopiDiscussion(isCompact = false)
        runCurrent()
        assertEquals(
            "room-doc-discussion" to FfiRoomKind.COMMENTS,
            gateway.activeRoomInterestSlots[wopiRoomInterestSlot("doc-office-budget")],
        )
        assertTrue(store.uiState.value.activeWopiDocument?.showDiscussion == true)

        store.closeWopiDocument()
        advanceUntilIdle()
        assertNull(store.uiState.value.activeWopiDocument)
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())
        val opensAfterClose = gateway.wopiOpenCalls.size
        advanceTimeBy(500L)
        runCurrent()
        assertEquals("WOPI refresh coroutine must stop on close", opensAfterClose, gateway.wopiOpenCalls.size)
    }

    @Test
    fun quoteInDiscussionPrefillsBlockquoteAndOpensDiscussion() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.quoteInDiscussion(
            excerpt = "Prioritise e-bus charging corridors.",
            roomId = "room-post-comments",
            title = "Municipal Mobility Proposals",
            openPhoneSheet = true,
        )
        advanceUntilIdle()
        assertEquals("Prioritise e-bus charging corridors.", store.uiState.value.activeDiscussion?.quotedExcerpt)
        assertEquals("", store.uiState.value.activeDiscussion?.composerText)
        assertTrue(store.uiState.value.showPhoneDiscussionSheet)

        store.closeDiscussionRoom()
        advanceUntilIdle()
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())
    }

    @Test
    fun openLinkRoutesAllFiveAlkemioLinkTargetsCleanly() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Chat target
        gateway.resolveAlkemioLinkOverride = { FfiAlkemioLinkTarget.Chat(roomId = "room-design") }
        store.openLink("https://example.org/chat/room-design", isTablet = false)
        advanceUntilIdle()
        assertEquals("room-design", store.uiState.value.selectedRoomId)
        assertEquals(MobileRootTab.Chats, store.uiState.value.activeCompactTab)

        // 2. Document (PDF) target -> opens native PDF overlay via fetchDocumentPdf
        gateway.resolveAlkemioLinkOverride = {
            FfiAlkemioLinkTarget.Document(
                FfiResolvedDocumentTarget(
                    id = "doc-pdf-charter",
                    kind = DocumentKind.PDF,
                    title = "Climate Lab Charter 2026.pdf",
                    url = "https://example.org/spaces/climate-lab/posts/charter-pdf",
                    previewUrl = null,
                    context = "Climate Lab",
                    canRead = true,
                    canEdit = false,
                    discussionRoomId = "room-doc-discussion",
                    contentFileUrl = "https://example.org/files/charter.pdf",
                    contentFileMime = "application/pdf",
                    contentFileSize = 428_512uL,
                ),
            )
        }
        store.openLink("https://example.org/spaces/climate-lab/pdf/charter.pdf", isTablet = true)
        advanceUntilIdle()
        assertEquals(listOf("doc-pdf-charter"), gateway.pdfFetchCalls)
        assertEquals("doc-pdf-charter", store.uiState.value.activePdfDocument?.documentId)
        assertEquals("room-doc-discussion", store.uiState.value.activePdfDocument?.discussionRoomId)
        store.closePdfDocument()
        advanceUntilIdle()

        // 3. Post target -> navigates to Space Lens and opens Post
        gateway.resolveAlkemioLinkOverride = {
            FfiAlkemioLinkTarget.Post(
                spaceId = "space-climate-lab",
                postId = DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID,
                title = "Municipal Mobility Proposals",
                url = "https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals",
            )
        }
        store.openLink("https://example.org/spaces/climate-lab/posts/municipal-mobility-proposals", isTablet = false)
        advanceUntilIdle()
        assertEquals("space-climate-lab", store.uiState.value.activeSpaceLensId)
        assertEquals(DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID, store.uiState.value.activeSpacePost?.id)

        // 4. Space target -> opens Space Lens
        gateway.resolveAlkemioLinkOverride = {
            FfiAlkemioLinkTarget.Space(
                spaceId = "space-open-energy",
                title = "Open Energy Transition",
                url = "https://example.org/spaces/open-energy",
            )
        }
        store.openLink("https://example.org/spaces/open-energy", isTablet = true)
        advanceUntilIdle()
        assertEquals("space-open-energy", store.uiState.value.activeSpaceLensId)

        // 5. ExternalUrl target -> sets pendingExternalBrowserUrl for safe Custom Tabs launch
        gateway.resolveAlkemioLinkOverride = {
            FfiAlkemioLinkTarget.ExternalUrl(url = "https://external.example.net/report")
        }
        store.openLink("https://external.example.net/report", isTablet = false)
        advanceUntilIdle()
        assertEquals("https://external.example.net/report", store.uiState.value.pendingExternalBrowserUrl)
        store.consumePendingExternalBrowserUrl()
        assertNull(store.uiState.value.pendingExternalBrowserUrl)
    }

    @Test
    fun openDocumentHandlesActivityCollaboraAndPdfWithNamedSlotBalanceAndUpdatesRestore() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // Put Space Lens on UPDATES so we also verify Updates room restoration on PDF/WOPI close
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        store.setSpaceScope(SpaceScope.UPDATES)
        advanceUntilIdle()
        assertEquals("room-space-updates", store.uiState.value.activeDiscussion?.roomId)

        // 1. Open PDF from Activity FfiNotificationDocumentTarget (with attached discussionRoomId)
        val pdfNotifTarget = DemoFixtureFactory.activityDocsNotifications()
            .first { it.id == DemoFixtureFactory.DEMO_NOTIF_DOC_PDF_1_ID }
            .documentTarget!!
        store.openDocument(
            UnifiedDocumentTarget(
                id = pdfNotifTarget.id,
                kind = pdfNotifTarget.kind,
                title = pdfNotifTarget.title,
                url = pdfNotifTarget.url,
                discussionRoomId = pdfNotifTarget.discussionRoomId,
            ),
            isTablet = true,
        )
        advanceUntilIdle()
        assertEquals("doc-pdf-charter", store.uiState.value.activePdfDocument?.documentId)
        assertNotNull(store.uiState.value.activePdfDocument?.cached)
        assertEquals("https://example.org/spaces/climate-lab/posts/charter-pdf", store.uiState.value.activePdfDocument?.safeOpenInBrowserUrl)
        assertTrue(gateway.activeRoomInterestSlots.isEmpty())

        // Toggle PDF Discussion -> sets named slot "pdf:doc-pdf-charter"
        store.togglePdfDiscussion(isCompact = false)
        advanceUntilIdle()
        assertTrue(store.uiState.value.activePdfDocument?.showDiscussion == true)
        assertEquals(
            "room-doc-discussion" to FfiRoomKind.COMMENTS,
            gateway.activeRoomInterestSlots[pdfRoomInterestSlot("doc-pdf-charter")],
        )

        // Close PDF -> clears "pdf:doc-pdf-charter" and restores SpaceScope.UPDATES!
        store.closePdfDocument()
        advanceUntilIdle()
        assertNull(store.uiState.value.activePdfDocument)
        assertNull(gateway.activeRoomInterestSlots[pdfRoomInterestSlot("doc-pdf-charter")])
        assertEquals("room-space-updates", store.uiState.value.activeDiscussion?.roomId)

        // 2. Open Collabora Office from Activity FfiNotificationDocumentTarget (with discussionRoomId)
        val officeNotifTarget = DemoFixtureFactory.activityDocsNotifications()
            .first { it.id == DemoFixtureFactory.DEMO_NOTIF_DOC_OFFICE_1_ID }
            .documentTarget!!
        store.openDocument(
            UnifiedDocumentTarget(
                id = officeNotifTarget.id,
                kind = officeNotifTarget.kind,
                title = officeNotifTarget.title,
                url = officeNotifTarget.url,
                discussionRoomId = officeNotifTarget.discussionRoomId,
            ),
            isTablet = true,
        )
        runCurrent()
        assertEquals("doc-office-budget", store.uiState.value.activeWopiDocument?.documentId)
        assertEquals("room-doc-discussion", store.uiState.value.activeWopiDocument?.discussionRoomId)
        store.toggleWopiDiscussion(isCompact = false)
        runCurrent()
        assertEquals(
            "room-doc-discussion" to FfiRoomKind.COMMENTS,
            gateway.activeRoomInterestSlots[wopiRoomInterestSlot("doc-office-budget")],
        )
        store.closeWopiDocument()
        advanceUntilIdle()
        assertNull(store.uiState.value.activeWopiDocument)
        assertNull(gateway.activeRoomInterestSlots[wopiRoomInterestSlot("doc-office-budget")])
        assertEquals("room-space-updates", store.uiState.value.activeDiscussion?.roomId)
    }

    @Test
    fun autolinkExtractorDetectsClickableUrlsWithBalancedParensAndStripsTrailingPunctuation() {
        val comment = "Please review https://example.org/spaces/climate-lab/pdf/charter.pdf, " +
            "https://alkem.io/docs_(v2) and (https://alkem.io/posts/123_(draft))!"
        val urls = extractAutolinkUrls(comment)
        assertEquals(
            listOf(
                "https://example.org/spaces/climate-lab/pdf/charter.pdf",
                "https://alkem.io/docs_(v2)",
                "https://alkem.io/posts/123_(draft)",
            ),
            urls,
        )
        assertTrue(extractAutolinkUrls("Plain comment without links.").isEmpty())
    }

    @Test
    fun concurrentSameSlotRoomInterestOpenSerializesWithoutStaleClear() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        val firstGate = CompletableDeferred<Unit>()
        gateway.acquireRoomInterestGate = firstGate
        store.openDiscussionRoom(
            roomId = "room-first",
            kind = FfiRoomKind.COMMENTS,
            title = "First",
            ownerTag = "post",
            slot = ROOM_INTEREST_SLOT_MAIN,
        )
        runCurrent()

        // While first open is suspended inside setRoomInterestSlot, replace the same slot with room-second
        store.openDiscussionRoom(
            roomId = "room-second",
            kind = FfiRoomKind.COMMENTS,
            title = "Second",
            ownerTag = "post",
            slot = ROOM_INTEREST_SLOT_MAIN,
        )
        runCurrent()
        firstGate.complete(Unit)
        advanceUntilIdle()

        // Must NEVER emit a null clear on "main" while room-second owns it, and final owner must be room-second!
        val mainCalls = gateway.roomInterestSlotCalls.filter { it.first == ROOM_INTEREST_SLOT_MAIN }
        assertFalse(
            "Same-slot replacement must not emit stale null clear: $mainCalls",
            mainCalls.any { it.second == null },
        )
        assertEquals(
            "room-second" to FfiRoomKind.COMMENTS,
            gateway.activeRoomInterestSlots[ROOM_INTEREST_SLOT_MAIN],
        )
        assertEquals("room-second", store.uiState.value.activeDiscussion?.roomId)
    }

    @Test
    fun switchingFromWopiToPdfTearsDownWopiRefreshAndClearsWopiSlot() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true).apply {
            wopiExpiresOffsetMs = 240_000L
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.openWopiDocument(
            documentId = "doc-office-budget",
            title = "Budget.xlsx",
            docType = DocumentKind.OFFICE_SHEET,
            discussionRoomId = "room-doc-discussion",
        )
        runCurrent()
        store.toggleWopiDiscussion(isCompact = false)
        runCurrent()
        assertEquals(1, gateway.wopiOpenCalls.size)
        assertNotNull(gateway.activeRoomInterestSlots[wopiRoomInterestSlot("doc-office-budget")])

        // Switch directly from WOPI to Native PDF
        store.openPdfDocument(
            documentId = "doc-pdf-charter",
            title = "Charter.pdf",
            discussionRoomId = "room-doc-discussion",
        )
        runCurrent()

        assertNull(store.uiState.value.activeWopiDocument)
        assertEquals("doc-pdf-charter", store.uiState.value.activePdfDocument?.documentId)
        assertNull(gateway.activeRoomInterestSlots[wopiRoomInterestSlot("doc-office-budget")])

        // Advance past the old WOPI refresh deadline -> cancelled WOPI refresh must NOT fire!
        advanceTimeBy(300_000L)
        runCurrent()
        assertEquals("Cancelled WOPI refresh must not fire after switch to PDF", 1, gateway.wopiOpenCalls.size)
    }

    @Test
    fun openLinkInsidePdfOrWopiDiscussionDismissesFullScreenViewerBeforeNavigating() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Open PDF + Discussion, then tap a Chat link -> closes PDF viewer & clears slot before opening Chat
        store.openPdfDocument(
            documentId = "doc-pdf-charter",
            title = "Charter.pdf",
            discussionRoomId = "room-doc-discussion",
        )
        advanceUntilIdle()
        store.togglePdfDiscussion(isCompact = false)
        advanceUntilIdle()
        assertNotNull(store.uiState.value.activePdfDocument)

        gateway.resolveAlkemioLinkOverride = { FfiAlkemioLinkTarget.Chat(roomId = "room-design") }
        store.openLink("https://example.org/chat/room-design", isTablet = true)
        advanceUntilIdle()
        assertNull("PDF overlay must close when navigating to Chat", store.uiState.value.activePdfDocument)
        assertNull(gateway.activeRoomInterestSlots[pdfRoomInterestSlot("doc-pdf-charter")])
        assertEquals("room-design", store.uiState.value.selectedRoomId)

        // 2. Open WOPI viewer, then tap a Space link -> closes WOPI viewer before navigating to Space
        store.openWopiDocument(
            documentId = "doc-office-budget",
            title = "Budget.xlsx",
            docType = DocumentKind.OFFICE_SHEET,
        )
        runCurrent()
        assertNotNull(store.uiState.value.activeWopiDocument)

        gateway.resolveAlkemioLinkOverride = {
            FfiAlkemioLinkTarget.Space(
                spaceId = "space-open-energy",
                title = "Open Energy Transition",
                url = "https://example.org/spaces/open-energy",
            )
        }
        store.openLink("https://example.org/spaces/open-energy", isTablet = true)
        advanceUntilIdle()
        assertNull("WOPI overlay must close when navigating to Space", store.uiState.value.activeWopiDocument)
        assertEquals("space-open-energy", store.uiState.value.activeSpaceLensId)
    }

    @Test
    fun rustFallbackContractHelpersMatchRustRulesExactly() {
        val now = 1_000_000L
        // computeWopiRefreshDelayMs parity
        assertNull(RustSpacesContractHelpers.computeWopiRefreshDelayMs(now + 120_000L, now))
        assertEquals(300_000uL, RustSpacesContractHelpers.computeWopiRefreshDelayMs(now + 600_000L, now))
        assertEquals(2_400_000uL, RustSpacesContractHelpers.computeWopiRefreshDelayMs(now + 3_600_000L, now))

        // safeWopiBrowserUrl & PDF safeOpenInBrowserUrl parity
        assertNull(RustSpacesContractHelpers.safeWopiBrowserUrl("https://user:pass@example.org/doc", ""))
        assertNull(RustSpacesContractHelpers.safeWopiBrowserUrl("http://example.org/doc", ""))
        assertEquals(
            "http://127.0.0.1:8080/doc",
            RustSpacesContractHelpers.safeWopiBrowserUrl("http://127.0.0.1:8080/doc", ""),
        )
        assertNull(RustSpacesContractHelpers.safeWopiBrowserUrl("https://example.org/doc?access_token=abc", ""))
        assertEquals(
            "https://example.org/doc?custom_access_token=ok",
            RustSpacesContractHelpers.safeWopiBrowserUrl("https://example.org/doc?custom_access_token=ok", ""),
        )
        val unsafePdf = ActivePdfDocumentState(
            documentId = "doc-1",
            title = "Bad.pdf",
            browserUrl = "http://example.org/plain.pdf",
        )
        assertNull("PDF Open in browser must reject non-loopback HTTP via Rust policy", unsafePdf.safeOpenInBrowserUrl)

        // evaluatePollSelection single-choice clamp parity
        val singleClamped = RustSpacesContractHelpers.evaluatePollSelection(
            minChoices = 3u,
            maxChoices = 5u,
            allowsMultiple = false,
            selectedCount = 1u,
        )
        assertEquals(1u, singleClamped.effectiveMin)
        assertEquals(1u, singleClamped.effectiveMax)
        assertTrue(singleClamped.canSubmit)
    }

    @Test
    fun groupedActivityBriefingCollapsesRepliesNeverGroupsPollsOrInvitesAndMarksGroupRead() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true).apply {
            notificationsOverride = DemoFixtureFactory.groupedActivityNotifications()
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()

        val briefing = store.uiState.value.activityBriefing
        val groupedNeedsYou = briefing.needsYouGroups.firstOrNull { it.isGrouped }
        assertNotNull("Expected 3 replies on post-callout-1 to collapse in Needs You", groupedNeedsYou)
        assertEquals("needsyou:${DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID}", groupedNeedsYou!!.groupId)
        assertEquals(3u, groupedNeedsYou.group.totalCount)
        assertEquals(listOf("Marcus Chen", "Sofia Lind", "Priya Patel"), groupedNeedsYou.group.actorNames)
        assertEquals(
            "Marcus Chen, Sofia Lind and 1 other · 3 updates on Municipal Mobility Proposals",
            formatActivityGroupSummary(groupedNeedsYou.group),
        )

        // Polls and open Invitations must NEVER be grouped
        val pollGroup = briefing.needsYouGroups.first { it.items.any { n -> n.id == DemoFixtureFactory.DEMO_NOTIF_POLL_1_ID } }
        val inviteGroup = briefing.needsYouGroups.first { it.items.any { n -> n.id == DemoFixtureFactory.DEMO_NOTIF_4_ID } }
        assertFalse("Poll notifications must remain standalone", pollGroup.isGrouped)
        assertFalse("Open invitation notifications must remain standalone", inviteGroup.isGrouped)

        // Expand / Collapse toggle
        store.toggleActivityGroupExpanded(groupedNeedsYou.groupId)
        assertTrue(groupedNeedsYou.groupId in store.uiState.value.expandedActivityGroupIds)
        store.toggleActivityGroupExpanded(groupedNeedsYou.groupId)
        assertFalse(groupedNeedsYou.groupId in store.uiState.value.expandedActivityGroupIds)

        // Single batch mark-all-read on group marks all 3 unread notifications in one call
        val expectedGroupIds = setOf(
            DemoFixtureFactory.DEMO_NOTIF_GRP_M1_ID,
            DemoFixtureFactory.DEMO_NOTIF_GRP_M2_ID,
            DemoFixtureFactory.DEMO_NOTIF_GRP_M3_ID,
        )
        store.markActivityGroupRead(groupedNeedsYou.group.itemIds)
        advanceUntilIdle()
        assertEquals(expectedGroupIds, gateway.markedReadNotificationIds.toSet())
        assertTrue(
            store.uiState.value.alkemioNotifications
                .filter { it.id in expectedGroupIds }
                .all { it.isRead },
        )
    }

    @Test
    fun markActivityGroupReadDecrementsServerCountDeltaAndRollsBackOnFailure() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true).apply {
            notificationsOverride = DemoFixtureFactory.groupedActivityNotifications()
            initialNotificationsUnreadCountOverride = 47u
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()

        assertEquals(47u, store.uiState.value.alkemioNotificationsUnreadCount)
        val groupIds = listOf(
            DemoFixtureFactory.DEMO_NOTIF_GRP_M1_ID,
            DemoFixtureFactory.DEMO_NOTIF_GRP_M2_ID,
            DemoFixtureFactory.DEMO_NOTIF_GRP_M3_ID,
        )

        // 1. Failure rolls back both isRead and server unread count (47 -> 44 -> 47)
        gateway.failNextMarkNotificationRead = true
        store.markActivityGroupRead(groupIds)
        // Optimistic delta subtracts 3 from 47 -> 44 (never truncates to loaded page size!)
        assertEquals(44u, store.uiState.value.alkemioNotificationsUnreadCount)
        advanceUntilIdle()
        assertEquals(
            "Failed batch mark-read must restore unread count back to 47",
            47u,
            store.uiState.value.alkemioNotificationsUnreadCount,
        )
        assertTrue(
            "Failed batch mark-read must revert all 3 notifications back to unread",
            store.uiState.value.alkemioNotifications.filter { it.id in groupIds }.all { !it.isRead },
        )
        assertNotNull(store.uiState.value.errorBanner)

        // 2. Success applies delta (47 -> 44) and reconciles with authoritative server unread count
        gateway.nextNotificationUnreadCountOverride = 44u
        store.markActivityGroupRead(groupIds)
        assertEquals(44u, store.uiState.value.alkemioNotificationsUnreadCount)
        advanceUntilIdle()
        assertEquals(44u, store.uiState.value.alkemioNotificationsUnreadCount)
        assertTrue(
            store.uiState.value.alkemioNotifications.filter { it.id in groupIds }.all { it.isRead },
        )
    }

    @Test
    fun memoRefCountedSurfaceHoldersAndPopOutHandoverKeepLiveSessionAlive() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        // Before bootstrap (signed out, currentClient == null), dockSpaceMemo must NOT set dockedSpaceMemoId
        store.dockSpaceMemo("doc-memo-policy", "Policy Sprint")
        assertNull(store.uiState.value.dockedSpaceMemoId)

        store.bootstrap()
        advanceUntilIdle()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()

        // 1. Open Memo in DocumentActivity AND dock the same Memo in Space Lens
        val docActivityHolder1 = "doc-activity:instance-1"
        assertTrue(
            store.openMemoDocument(
                documentId = "doc-memo-policy",
                title = "Policy Sprint",
                openInlineInPhoneShell = false,
                surfaceHolder = docActivityHolder1,
            ),
        )
        store.dockSpaceMemo(documentId = "doc-memo-policy", title = "Policy Sprint")
        advanceUntilIdle()
        assertEquals("doc-memo-policy", store.uiState.value.dockedSpaceMemoId)
        assertEquals(setOf(docActivityHolder1, MEMO_HOLDER_SPACE_DOCK), store.activeMemoSurfaceHoldersForTests("doc-memo-policy"))

        // Closing the Space dock releases ONLY `dock` — DocumentActivity's live session stays open!
        store.closeDockedSpaceMemo()
        advanceUntilIdle()
        assertNull(store.uiState.value.dockedSpaceMemoId)
        assertNotNull("DocumentActivity's openMemos entry must stay alive after closing dock", store.uiState.value.openMemos["doc-memo-policy"])
        assertEquals(setOf(docActivityHolder1), store.activeMemoSurfaceHoldersForTests("doc-memo-policy"))

        // 2. Re-dock and pop-out via seamless handover token -> never drops openMemos[id]
        store.dockSpaceMemo(documentId = "doc-memo-policy", title = "Policy Sprint")
        val handoverToken = store.popOutDockedSpaceMemo()
        assertNotNull(handoverToken)
        assertNull(store.uiState.value.dockedSpaceMemoId)
        assertNotNull("Pop-out handover must keep live memo open without closing", store.uiState.value.openMemos["doc-memo-policy"])

        // DocumentActivity adopts under holder 2 and releases handover token
        val docActivityHolder2 = "doc-activity:instance-2"
        store.openMemoDocument(
            documentId = "doc-memo-policy",
            title = "Policy Sprint",
            openInlineInPhoneShell = false,
            surfaceHolder = docActivityHolder2,
        )
        store.releaseMemoHandover("doc-memo-policy", handoverToken!!)
        assertNotNull(store.uiState.value.openMemos["doc-memo-policy"])
        assertEquals(setOf(docActivityHolder1, docActivityHolder2), store.activeMemoSurfaceHoldersForTests("doc-memo-policy"))

        // Closing holder 1 keeps holder 2 alive; closing holder 2 (last holder) finally closes the memo
        store.closeMemoDocument("doc-memo-policy", surfaceHolder = docActivityHolder1)
        assertNotNull(store.uiState.value.openMemos["doc-memo-policy"])
        store.closeMemoDocument("doc-memo-policy", surfaceHolder = docActivityHolder2)
        assertNull("Closing the last surface holder must tear down openMemos entry", store.uiState.value.openMemos["doc-memo-policy"])
        assertTrue(store.activeMemoSurfaceHoldersForTests("doc-memo-policy").isEmpty())

        // 3. Force-closing memo from another surface also clears dockedSpaceMemoId
        store.dockSpaceMemo(documentId = "doc-memo-policy", title = "Policy Sprint")
        assertEquals("doc-memo-policy", store.uiState.value.dockedSpaceMemoId)
        store.closeMemoDocument("doc-memo-policy")
        assertNull(store.uiState.value.dockedSpaceMemoId)
        assertNull(store.uiState.value.openMemos["doc-memo-policy"])
    }

    @Test
    fun failedPdfReloadPreservesValidOpenPdfWithInlineReloadError() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.openPdfDocument(documentId = "doc-pdf-charter", title = "Charter.pdf")
        advanceUntilIdle()
        val opened = requireNotNull(store.uiState.value.activePdfDocument)
        assertNotNull(opened.cached)
        assertNull(opened.errorMessage)
        assertNull(opened.reloadErrorMessage)

        // Failing reload must preserve cached PDF and set reloadErrorMessage (NOT full-screen errorMessage)
        gateway.reloadDocumentPdfOverride = { throw FfiException.Network("offline") }
        store.reloadPdfDocument()
        advanceUntilIdle()
        val afterFail = requireNotNull(store.uiState.value.activePdfDocument)
        assertEquals("Valid cached PDF must remain intact after failed reload", opened.cached, afterFail.cached)
        assertNull("Full-screen errorMessage must stay null when valid PDF is open", afterFail.errorMessage)
        assertNotNull("Calm inline reloadErrorMessage must be populated", afterFail.reloadErrorMessage)
        assertEquals(0L, afterFail.reloadGeneration)

        store.dismissPdfReloadError()
        assertNull(store.uiState.value.activePdfDocument?.reloadErrorMessage)
    }

    @Test
    fun groupActivityBriefingKotlinFallbackMatchesRustPrefixAndDedupeRules() {
        val postUuid = "20000000-0000-4000-8000-000000000099"
        val base = DemoFixtureFactory.groupedActivityNotifications().first()
        val items = listOf(
            base.copy(id = "synthetic-1", targetPostId = "  $postUuid  ", actorName = "Marcus Chen", createdAtMs = 200L),
            base.copy(id = "synthetic-2", targetPostId = postUuid, actorName = "MARCUS CHEN", createdAtMs = 100L),
            base.copy(id = "synthetic-3", targetPostId = postUuid, actorName = "Sofia Lind", createdAtMs = 300L),
        )
        val briefing = classifyActivityBriefing(items)
        assertEquals("No input items may ever be dropped", 3, briefing.needsYou.size)
        assertEquals(1, briefing.needsYouGroups.size)
        val group = briefing.needsYouGroups.first()
        assertTrue(group.isGrouped)
        assertEquals("needsyou:$postUuid", group.groupId)
        assertEquals("synthetic-3", group.group.primaryItemId)
        assertEquals(listOf("Marcus Chen", "Sofia Lind"), group.group.actorNames)
    }

    @Test
    fun pdfReloadCallsReloadDocumentPdfAndIncrementsReloadGeneration() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.openPdfDocument(documentId = "doc-pdf-charter", title = "Charter.pdf")
        advanceUntilIdle()
        assertEquals(listOf("doc-pdf-charter"), gateway.pdfFetchCalls)
        assertTrue(gateway.pdfReloadCalls.isEmpty())
        assertEquals(0L, store.uiState.value.activePdfDocument?.reloadGeneration)

        store.reloadPdfDocument()
        advanceUntilIdle()
        assertEquals("Initial fetch count must stay 1", 1, gateway.pdfFetchCalls.size)
        assertEquals(listOf("doc-pdf-charter"), gateway.pdfReloadCalls)
        assertEquals(1L, store.uiState.value.activePdfDocument?.reloadGeneration)
    }

    @Test
    fun tabletDockedMemoSplitViewTearsDownOnNavigationAndEvictsSpaceLocalState() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()

        // Dock Memo in Tablet Space workbench
        store.dockSpaceMemo(
            documentId = "doc-memo-policy",
            title = "Climate Lab Policy Sprint",
            browserUrl = "https://example.org/climate-lab/collaboration/policy-sprint",
        )
        advanceUntilIdle()
        assertEquals("doc-memo-policy", store.uiState.value.dockedSpaceMemoId)
        assertNotNull(store.uiState.value.openMemos["doc-memo-policy"])

        // Switching to another Space tears down the docked Memo cleanly
        store.selectSpaceLens("space-open-energy")
        advanceUntilIdle()
        assertNull(store.uiState.value.dockedSpaceMemoId)
        assertNull(store.uiState.value.openMemos["doc-memo-policy"])

        // Re-dock and switch Tablet section -> tears down docked Memo cleanly
        store.dockSpaceMemo(documentId = "doc-memo-policy", title = "Climate Lab Policy Sprint")
        advanceUntilIdle()
        assertEquals("doc-memo-policy", store.uiState.value.dockedSpaceMemoId)
        store.selectTabletSection(TabletPrimarySection.Chats)
        advanceUntilIdle()
        assertNull(store.uiState.value.dockedSpaceMemoId)

        // Re-dock and expand -> promotes live Memo to full-screen without dropping state
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        store.dockSpaceMemo(documentId = "doc-memo-policy", title = "Climate Lab Policy Sprint")
        advanceUntilIdle()
        store.expandDockedSpaceMemo()
        assertNull(store.uiState.value.dockedSpaceMemoId)
        assertEquals("doc-memo-policy", store.uiState.value.activePhoneMemoId)

        // Evict Space local state calls Rust gateway and clears active lens
        store.evictSpaceLocalState("space-climate-lab", listOf("room-space-updates"))
        advanceUntilIdle()
        assertEquals(listOf("space-climate-lab" to listOf("room-space-updates")), gateway.evictedSpaces)
        assertNull(store.uiState.value.activeSpaceLensId)
        assertFalse(store.uiState.value.spaces.any { it.id == "space-climate-lab" })
    }

    @Test
    fun activityBriefingSummaryBadgeDistinctSpacesAndStillOpenAutoExpand() {
        val grouped = DemoFixtureFactory.groupedActivityNotifications()
        val full = classifyActivityBriefing(grouped)
        // Needs you has 3 grouped replies + 1 poll + 1 memo mention + 1 invitation = 6 items
        assertEquals(full.needsYou.size.toUInt(), full.summary.needsYouBadgeCount)
        assertTrue("Distinct spaces above finish line must be >= 2", full.summary.distinctSpaceCount >= 2u)
        assertFalse(
            "Still open starts collapsed when Needs you or Moved has items",
            full.summary.stillOpenExpandedByDefault,
        )

        // When both Needs you & Moved are empty and Still open has items, auto-expand!
        val onlyStillOpen = grouped.filter { it.id == DemoFixtureFactory.DEMO_NOTIF_STILL_OPEN_ID }
        val calm = classifyActivityBriefing(onlyStillOpen)
        assertEquals(0u, calm.summary.needsYouBadgeCount)
        assertEquals(0u, calm.summary.movedCount)
        assertEquals(1u, calm.summary.stillOpenCount)
        assertTrue(
            "Still open must auto-expand when Needs you and Moved are both empty",
            calm.summary.stillOpenExpandedByDefault,
        )
    }

    @Test
    fun subjectFirstGroupingSelectsMentionFirstPrimaryAndPopulatesAllReasonFields() {
        val postUuid = "20000000-0000-4000-8000-000000000088"
        val base = DemoFixtureFactory.groupedActivityNotifications().first()
        val olderMention = base.copy(
            id = "10000000-0000-4000-8000-000000000081",
            kind = "mention",
            targetPostId = postUuid,
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            actorName = "Maya Chen",
            body = "Could we confirm the Rotterdam pier cap?",
            createdAtMs = 1_000L,
        )
        val newerReply = base.copy(
            id = "10000000-0000-4000-8000-000000000082",
            kind = "reply",
            targetPostId = postUuid,
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            actorName = "Noah Becker",
            body = "Aligned the second table.",
            createdAtMs = 2_000L,
        )
        val briefing = classifyActivityBriefing(listOf(newerReply, olderMention))
        val grp = briefing.needsYouGroups.single().group
        assertTrue(grp.isGrouped)
        assertEquals(
            "Mention must win primaryItemId even when another reply is newer",
            olderMention.id,
            grp.primaryItemId,
        )
        assertEquals("space-climate-lab", grp.targetSpaceId)
        assertEquals("Climate Lab", grp.targetSpaceName)
        assertEquals(uniffi.alkemio_ffi.FfiActivityGroupReasonKind.MENTION, grp.reasonKind)
        assertEquals("Maya Chen", grp.reasonActor)
        assertEquals("Could we confirm the Rotterdam pier cap?", grp.reasonExcerpt)
        assertTrue(formatActivityGroupReason(grp).contains("Maya Chen mentioned you"))

        // Response comments priority #3
        val c1 = olderMention.copy(id = "10000000-0000-4000-8000-000000000083", kind = "contribution_comment")
        val c2 = newerReply.copy(id = "10000000-0000-4000-8000-000000000084", kind = "response_comment")
        val respBriefing = classifyActivityBriefing(listOf(c1, c2))
        assertEquals(
            uniffi.alkemio_ffi.FfiActivityGroupReasonKind.COMMENTS_ON_RESPONSE,
            respBriefing.needsYouGroups.single().group.reasonKind,
        )

        // Open in Space label never outputs generic "Spaces"
        assertEquals("Open in Climate Lab", formatOpenInSpaceLabel("Climate Lab"))
        assertEquals("Open in Space", formatOpenInSpaceLabel("Spaces"))
        assertEquals("Open in Space", formatOpenInSpaceLabel(null))
    }

    @Test
    fun pollResultsVisibilityAndFourTierDockedMemoLayoutMatchRustContracts() {
        assertTrue(
            RustSpacesContractHelpers.shouldShowPollResults(
                hasVoted = false,
                resultsVisibility = uniffi.alkemio_ffi.FfiPollResultsVisibility.VISIBLE,
                hasOptionCounts = true,
            ),
        )
        assertFalse(
            "Never fabricate option counts when server omitted them",
            RustSpacesContractHelpers.shouldShowPollResults(
                hasVoted = true,
                resultsVisibility = uniffi.alkemio_ffi.FfiPollResultsVisibility.VISIBLE,
                hasOptionCounts = false,
            ),
        )
        assertFalse(
            RustSpacesContractHelpers.shouldShowPollResults(
                hasVoted = false,
                resultsVisibility = uniffi.alkemio_ffi.FfiPollResultsVisibility.TOTAL_ONLY,
                hasOptionCounts = true,
            ),
        )
        assertTrue(
            RustSpacesContractHelpers.shouldShowPollTotal(
                hasVoted = false,
                resultsVisibility = uniffi.alkemio_ffi.FfiPollResultsVisibility.TOTAL_ONLY,
                hasTotal = true,
            ),
        )
        assertFalse(
            RustSpacesContractHelpers.shouldShowPollTotal(
                hasVoted = false,
                resultsVisibility = uniffi.alkemio_ffi.FfiPollResultsVisibility.HIDDEN,
                hasTotal = true,
            ),
        )
        assertTrue(
            RustSpacesContractHelpers.shouldShowPollResults(
                hasVoted = true,
                resultsVisibility = uniffi.alkemio_ffi.FfiPollResultsVisibility.HIDDEN,
                hasOptionCounts = true,
            ),
        )

        assertEquals(
            uniffi.alkemio_ffi.FfiDockedMemoLayoutMode.FULL_WORKBENCH,
            RustSpacesContractHelpers.resolveDockedMemoLayout(1640u),
        )
        assertEquals(
            uniffi.alkemio_ffi.FfiDockedMemoLayoutMode.AUTO_HIDE_SIDEBAR,
            RustSpacesContractHelpers.resolveDockedMemoLayout(1440u),
        )
        assertEquals(
            uniffi.alkemio_ffi.FfiDockedMemoLayoutMode.REFERENCE_STRIP_SIDE_DISCUSSION,
            RustSpacesContractHelpers.resolveDockedMemoLayout(1280u),
        )
        assertEquals(
            uniffi.alkemio_ffi.FfiDockedMemoLayoutMode.REFERENCE_STRIP_OVERLAY_DRAWER,
            RustSpacesContractHelpers.resolveDockedMemoLayout(900u),
        )
    }

    @Test
    fun tabletSwitcherToggleReviewFollowsDiscussionQuoteChipAndDockedMemoPreservesDiscussion() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // Cold launch on Spaces opens Switcher
        store.selectTabletSection(TabletPrimarySection.Spaces)
        assertTrue(store.uiState.value.showTabletSpacesSwitcher)

        // Selecting Space dismisses Switcher cleanly
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        assertFalse(store.uiState.value.showTabletSpacesSwitcher)
        assertTrue(
            "Climate Lab demo Space must have >= 6 posts for compact working list above fold",
            store.uiState.value.spacePosts.size >= 6,
        )

        // Clicking Spaces rail icon again toggles sidebar-only Switcher keeping Space & Post open
        val callout = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        store.openSpacePost(callout, enterReviewMode = true)
        advanceUntilIdle()
        store.selectTabletSection(TabletPrimarySection.Spaces)
        assertTrue(store.uiState.value.showTabletSpacesSwitcher)
        assertEquals("space-climate-lab", store.uiState.value.activeSpaceLensId)
        assertEquals(callout.id, store.uiState.value.activeSpacePost?.id)

        // Switching to Chats and back to Spaces restores Space with Switcher dismissed
        store.selectTabletSection(TabletPrimarySection.Chats)
        store.selectTabletSection(TabletPrimarySection.Spaces)
        assertFalse(store.uiState.value.showTabletSpacesSwitcher)

        // Review Mode: parent reference expansion is remembered per callout
        assertFalse(callout.id in store.uiState.value.expandedReviewParentPostIds)
        store.toggleReviewParentExpanded(callout.id)
        assertTrue(callout.id in store.uiState.value.expandedReviewParentPostIds)

        // Quote in discussion attaches removable 1-line quote chip (never raw `> text` in composerText!)
        store.quoteInDiscussion(
            excerpt = "Prioritise e-bus charging corridors before winter.",
            roomId = "room-post-comments",
            kind = FfiRoomKind.COMMENTS,
            title = callout.title,
            openPhoneSheet = false,
        )
        advanceUntilIdle()
        assertEquals("Prioritise e-bus charging corridors before winter.", store.uiState.value.activeDiscussion?.quotedExcerpt)
        assertEquals("", store.uiState.value.activeDiscussion?.composerText)
        store.updateDiscussionComposerText("Looks solid for Q2.")

        // Docking a Memo MUST preserve the open Discussion & its draft/quote (§2)!
        store.dockSpaceMemo(documentId = "doc-memo-policy", title = "Climate Lab Policy Sprint")
        advanceUntilIdle()
        assertEquals("doc-memo-policy", store.uiState.value.dockedSpaceMemoId)
        assertNotNull("Docking a Memo must NEVER close open Discussion", store.uiState.value.activeDiscussion)
        assertEquals("Looks solid for Q2.", store.uiState.value.activeDiscussion?.composerText)
        assertEquals("Prioritise e-bus charging corridors before winter.", store.uiState.value.activeDiscussion?.quotedExcerpt)

        store.clearDiscussionQuote()
        assertNull(store.uiState.value.activeDiscussion?.quotedExcerpt)

        // Demo fixtures must contain realistic domain text (no build command jargon or real personal names)
        val memoText = (DemoFixtureFactory.sampleMemoSnapshot().segments.first() as uniffi.alkemio_ffi.MemoSegment.Flow).flow.text
        assertFalse(memoText.contains("./gradlew"))
        assertFalse(memoText.contains("Anton", ignoreCase = true))
    }

    @Test
    fun activityQueueAnchoringDoesNotSkipAfterResolvingAndDoneDoesNotMarkSkippedItemsRead() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()

        val initialQueue = store.uiState.value.activityBriefing.needsYouQueue
        assertTrue("Expected at least 2 Needs you items in fixture queue", initialQueue.size >= 2)
        val itemA = initialQueue[0]
        val itemB = initialQueue[1]

        // 1. Start queue -> anchored on itemA (`1 / N`)
        store.startActivityQueue()
        assertTrue(store.uiState.value.activityQueueActive)
        assertEquals(itemA.id, store.uiState.value.selectedNotificationId)
        assertEquals(1 to initialQueue.size, store.uiState.value.activeActivityQueueProgress)

        // 2. Resolving itemA (e.g., marking read) removes it from queue; stepping Next must land on itemB (NOT skip itemB!)
        store.markAlkemioNotificationRead(itemA.id)
        advanceUntilIdle()
        store.stepActivityQueue()
        assertEquals(
            "Stepping Next after resolving A must land on B without skipping it",
            itemB.id,
            store.uiState.value.selectedNotificationId,
        )

        // 3. Re-test skipping: reset notifications so we have >= 2 unread items again
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()
        val freshQueue = store.uiState.value.activityBriefing.needsYouQueue
        assertTrue(freshQueue.size >= 2)
        val firstId = freshQueue.first().id
        val lastId = freshQueue.last().id

        store.startActivityQueue()
        // Step through to the last item without resolving earlier items
        repeat(freshQueue.size - 1) {
            store.stepActivityQueue()
        }
        assertEquals(lastId, store.uiState.value.selectedNotificationId)
        assertTrue(store.uiState.value.isOnLastActivityQueueItem)

        // Tapping Done on the last item exits cleanly AND must NEVER mark the skipped first item read!
        store.stepActivityQueue()
        advanceUntilIdle()
        assertFalse(store.uiState.value.activityQueueActive)
        val firstAfterDone = store.uiState.value.alkemioNotifications.first { it.id == firstId }
        assertFalse("Skipped queue item must remain unread when finishing queue on last item", firstAfterDone.isRead)

        // 4. Resolving the LAST item while on it: stepping Done exits cleanly instead of getting stuck on null
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()
        store.startActivityQueue()
        val q2 = store.uiState.value.activityBriefing.needsYouQueue
        repeat(q2.size - 1) { store.stepActivityQueue() }
        val lastItemId = q2.last().id
        store.markAlkemioNotificationRead(lastItemId)
        advanceUntilIdle()
        store.stepActivityQueue()
        assertFalse("Done after resolving last item must exit queue cleanly", store.uiState.value.activityQueueActive)
    }

    @Test
    fun round2SpacesReviewFollowsResponseDiscussionMemoOwnerAndFixturePrivacy() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Selecting a Space then re-selecting the SAME Space dismisses Switcher without resetting post/review state (Opus #11)
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        val callout = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        store.openSpacePost(callout, enterReviewMode = true)
        advanceUntilIdle()
        // Open Discussion on response 0 (Rotterdam) -> switching to response 1 (Utrecht) MUST follow response room & title!
        val resp0 = store.uiState.value.reviewModeResponses[0]
        val resp1 = store.uiState.value.reviewModeResponses[1]
        store.openDiscussionRoom(
            roomId = resp0.room!!.id,
            kind = resp0.room!!.kind,
            title = resp0.title,
            canSend = true,
            canReact = true,
            openPhoneSheet = false,
            ownerTag = "response",
        )
        advanceUntilIdle()
        assertEquals("room-resp-rotterdam", store.uiState.value.activeDiscussion?.roomId)
        assertEquals(resp0.title, store.uiState.value.activeDiscussion?.title)

        store.selectReviewResponse(1)
        advanceUntilIdle()
        assertEquals("room-resp-utrecht", store.uiState.value.activeDiscussion?.roomId)
        assertEquals(resp1.title, store.uiState.value.activeDiscussion?.title)

        // Re-selecting the active Space keeps Review Mode & activePost intact
        store.setTabletSpacesSwitcherVisible(true)
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        assertFalse(store.uiState.value.showTabletSpacesSwitcher)
        assertTrue(store.uiState.value.reviewModeActive)
        assertEquals(callout.id, store.uiState.value.activeSpacePost?.id)

        // 2. Docked Memo tracks explicit ownerPostId and expandDockedSpaceMemo transfers cleanly
        store.dockSpaceMemo(
            documentId = "doc-memo-policy",
            title = "Climate Lab Policy Sprint",
            ownerPostId = "post-doc-memo-1",
        )
        advanceUntilIdle()
        assertEquals("post-doc-memo-1", store.uiState.value.dockedSpaceMemoOwnerId)
        store.expandDockedSpaceMemo()
        assertNull(store.uiState.value.dockedSpaceMemoId)
        assertNull(store.uiState.value.dockedSpaceMemoOwnerId)
        assertEquals("doc-memo-policy", store.uiState.value.activePhoneMemoId)

        // 3. Earlier screen resets when navigating away from Activity (Opus #2)
        store.selectCompactTab(MobileRootTab.Activity)
        store.setActivityEarlierScreenVisible(true)
        assertTrue(store.uiState.value.showActivityEarlierScreen)
        store.selectCompactTab(MobileRootTab.Chats)
        assertFalse(store.uiState.value.showActivityEarlierScreen)

        // 4. Dynamic `Since …` helper + Peek quote stripper (`ui-qa #2`) + Privacy hygiene
        val nowMs = 1_776_000_000_000L
        assertEquals(ClarityStrings.activitySinceYesterday, formatActivitySinceLabel(null, nowMs))
        assertEquals(ClarityStrings.activitySinceThisMorning, formatActivitySinceLabel(nowMs - 60_000L, nowMs))
        assertEquals(
            "Estimated 18-month grid payback once off-peak tariff kicks in.",
            io.alkem.messenger.ui.spaces.formatDiscussionPeekExcerpt(
                "> Corridor charging timeline\nEstimated 18-month grid payback once off-peak tariff kicks in.",
            ),
        )
        val memoDump = DemoFixtureFactory.sampleMemoSnapshot().toString()
        assertFalse("Demo memo snapshot must not contain personal name", memoDump.contains("Anton", ignoreCase = true))
        assertFalse("Demo memo snapshot must not contain build commands", memoDump.contains("./gradlew", ignoreCase = true))
        assertTrue(DemoFixtureFactory.groupedActivityNotifications().none { it.title.startsWith("Poll · ") || it.title.startsWith("Invitation · ") })
    }

    @Test
    fun wpM72bDraftsAutosaveLockedPublishCreatedDocumentFailedRetryAndDiscard() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()

        // 1. Open composer, edit title -> debounced autosave calls savePostDraft (NEVER auto-publishes!)
        store.openNewPostComposer(uniffi.alkemio_ffi.FfiPostDraftKind.MEMO)
        store.updatePostComposer { it.copy(title = "Ghent Depot Tariff Annex", initialMarkdown = "# Notes") }
        advanceUntilIdle()
        assertEquals(1, gateway.savedDrafts.size)
        assertTrue("Autosave must NEVER auto-publish", gateway.publishedDraftIds.isEmpty())
        val draftId = store.uiState.value.postComposer!!.draftId
        assertTrue(draftId.isNotBlank())

        // 2. Edits are ignored while publishState == PUBLISHING
        store.updatePostComposer { it.copy(publishState = uniffi.alkemio_ffi.FfiPostDraftPublishState.PUBLISHING) }
        store.updatePostComposer { it.copy(title = "Should be ignored") }
        assertEquals("Ghent Depot Tariff Annex", store.uiState.value.postComposer?.title)

        // Reset to DRAFT, simulate publish failure -> surfaces FAILED + lastError
        store.openDraftInComposer(gateway.savedDrafts[draftId]!!)
        gateway.publishPostDraftOverride = {
            gateway.savedDrafts[draftId] = gateway.savedDrafts[draftId]!!.copy(
                publishState = uniffi.alkemio_ffi.FfiPostDraftPublishState.FAILED,
                lastError = "Server temporarily unavailable",
            )
            throw IllegalStateException("Server temporarily unavailable")
        }
        store.publishCurrentDraft(isTablet = false)
        advanceUntilIdle()
        assertEquals(uniffi.alkemio_ffi.FfiPostDraftPublishState.FAILED, store.uiState.value.postComposer?.publishState)
        assertTrue(store.uiState.value.postComposer?.lastError?.contains("Server temporarily unavailable") == true)

        // 3. Retry publish returning createdDocumentId -> opens document via unified openDocument!
        gateway.publishPostDraftOverride = { id ->
            gateway.savedDrafts.remove(id)
            val base = DemoFixtureFactory.spacePosts("space-climate-lab").first { it.id == "post-doc-memo-1" }
            uniffi.alkemio_ffi.FfiCreatedPostResult(
                post = base.copy(id = "post-new-memo", title = "Ghent Depot Tariff Annex"),
                createdDocumentId = "doc-created-memo-99",
                omissions = emptyList(),
            )
        }
        store.publishCurrentDraft(isTablet = false)
        advanceUntilIdle()
        assertNull("Composer closes after confirmed publish", store.uiState.value.postComposer)
        assertEquals("doc-created-memo-99", store.uiState.value.activePhoneMemoId)

        // 4. Discard draft calls deletePostDraft
        store.openNewPostComposer(uniffi.alkemio_ffi.FfiPostDraftKind.TEXT)
        store.updatePostComposer { it.copy(title = "Throwaway note") }
        store.saveCurrentDraftNow()
        advanceUntilIdle()
        val discardId = store.uiState.value.postComposer!!.draftId
        store.discardPostDraft(discardId)
        advanceUntilIdle()
        assertTrue(discardId in gateway.deletedDraftIds)
        assertNull(store.uiState.value.postComposer)

        // 5. Standalone document creation
        store.openStandaloneDocumentComposer(uniffi.alkemio_ffi.FfiPostDraftKind.MEMO)
        store.updatePostComposer { it.copy(title = "Standalone Brief") }
        store.submitPostComposer(isTablet = false)
        advanceUntilIdle()
        assertEquals(1, gateway.standaloneDocRequests.size)
        assertEquals("Standalone Brief", gateway.standaloneDocRequests.first().displayName)
    }

    @Test
    fun wpM72bPostEditStatusDeleteReactionsWatchSearchApplyForumLiveAndOpenedMentions() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true).apply {
            initialOpenedMentionIds = listOf(DemoFixtureFactory.DEMO_NOTIF_1_ID)
        }
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // Persisted opened mentions loaded into completedActivityQueueIds on bootstrap
        assertTrue(DemoFixtureFactory.DEMO_NOTIF_1_ID in store.uiState.value.completedActivityQueueIds)
        // Live events subscription active on sign-in
        assertNotNull(gateway.spaceLiveListener)

        // Bulk Mark all read MUST NOT call markActivityItemOpened
        store.loadAlkemioNotifications(reset = true)
        advanceUntilIdle()
        store.markAllAlkemioNotificationsRead()
        advanceUntilIdle()
        assertTrue("Bulk markAllRead must NOT mark personal mentions opened", gateway.openedMentionCalls.isEmpty())

        // Explicit open of a personal mention DOES persist via markActivityItemOpened(id, true)
        store.openNotificationSpaceTarget(
            spaceId = "space-climate-lab",
            postId = DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID,
            notificationId = DemoFixtureFactory.DEMO_NOTIF_1_ID,
        )
        advanceUntilIdle()
        assertEquals(listOf(DemoFixtureFactory.DEMO_NOTIF_1_ID to true), gateway.openedMentionCalls)
        assertTrue(gateway.liveContexts.any { it.spaceId == "space-climate-lab" })

        // postNeedsUserAttention respects canVote
        assertTrue(RustSpacesContractHelpers.postNeedsUserAttention(hasOpenUnvotedPoll = true, canVote = true))
        assertFalse(RustSpacesContractHelpers.postNeedsUserAttention(hasOpenUnvotedPoll = true, canVote = false))

        // Post Edit, Status, Delete
        val callout = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        store.openEditPostComposer(callout)
        store.updatePostComposer { it.copy(title = "Municipal Mobility Proposals v2") }
        store.submitPostComposer(isTablet = false)
        advanceUntilIdle()
        assertEquals(1, gateway.updatePostRequests.size)
        assertEquals("Municipal Mobility Proposals v2", store.uiState.value.activeSpacePost?.title)

        store.setPostStatus(callout.id, "archive")
        advanceUntilIdle()
        assertEquals(uniffi.alkemio_ffi.FfiPostStatus.ARCHIVED, store.uiState.value.activeSpacePost?.status)

        // Post Reactions: react with "🎉", then tapping same emoji toggles OFF (emoji = null)
        store.reactToPost(callout.id, "🎉")
        advanceUntilIdle()
        assertEquals(callout.id to "🎉", gateway.reactToPostCalls.last())
        assertEquals("🎉", store.uiState.value.activeSpacePost?.myReactionEmoji)

        store.reactToPost(callout.id, "🎉")
        advanceUntilIdle()
        assertEquals(callout.id to null, gateway.reactToPostCalls.last())
        assertNull(store.uiState.value.activeSpacePost?.myReactionEmoji)

        // Room Watch toggle persists via setRoomWatched
        store.toggleRoomWatched("room-post-comments", "space-climate-lab", FfiRoomKind.COMMENTS, callout.title)
        advanceUntilIdle()
        assertTrue("room-post-comments" in store.uiState.value.watchedRoomIds)
        store.toggleRoomWatched("room-post-comments", "space-climate-lab", FfiRoomKind.COMMENTS, callout.title)
        advanceUntilIdle()
        assertFalse("room-post-comments" in store.uiState.value.watchedRoomIds)

        // Delete post with confirmation
        store.requestDeletePost(callout)
        assertEquals(callout.id, store.uiState.value.postDeleteConfirmTarget?.id)
        store.confirmDeletePost()
        advanceUntilIdle()
        assertTrue(callout.id in gateway.deletedPostIds)
        assertNull(store.uiState.value.activeSpacePost)

        // Scoped Search sends size = 0u and supports cursor pagination
        store.openAlkemioSearch(AlkemioSearchScope.SPACE)
        store.updateAlkemioSearchQuery("depot")
        advanceUntilIdle()
        assertEquals(0u, gateway.searchQueries.last().size)
        assertEquals("space-climate-lab", gateway.searchQueries.last().scopeId)
        store.executeAlkemioSearch(loadMore = true)
        advanceUntilIdle()
        assertTrue(gateway.searchQueries.last().cursorsJson?.contains("cursor-docs-2") == true)

        // Space Membership Application preserves VERBATIM untrimmed question key & exact sortOrder!
        val verbatimQ = "  Why would you like to join Climate Lab?  "
        val customDetail = DemoFixtureFactory.spaceDetail("space-open-energy").copy(
            applicationForm = uniffi.alkemio_ffi.FfiSpaceApplicationForm(
                messageMaxLength = 500u,
                description = "Application form",
                questions = listOf(
                    uniffi.alkemio_ffi.FfiSpaceApplicationQuestion(
                        question = verbatimQ,
                        required = true,
                        maxLength = 200u,
                        sortOrder = 1.5,
                        explanation = "Required",
                    ),
                ),
            ),
        )
        store.openSpaceApplicationDialog(customDetail)
        store.updateSpaceApplicationAnswer(verbatimQ, "Leading city depot rollout")
        store.submitSpaceApplication()
        advanceUntilIdle()
        assertEquals(1, gateway.applyCalls.size)
        val sentAnswer = gateway.applyCalls.first().second.single()
        assertEquals("Verbatim question string MUST NOT be trimmed", verbatimQ, sentAnswer.question)
        assertEquals(1.5, sentAnswer.sortOrder, 0.0)
        assertEquals("Leading city depot rollout", sentAnswer.value)

        // Platform Forum + live context + all 5 FfiSpaceLiveEvent variants + null lagged refresh
        store.openPlatformForum()
        advanceUntilIdle()
        assertTrue(store.uiState.value.showPlatformForum)
        assertTrue(gateway.liveContexts.any { it.forumId == "forum-platform-1" })

        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.NotificationsUnreadCountChanged(7u),
        )
        val forumPost = DemoFixtureFactory.platformForum().categories.first().posts.first()
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.ForumDiscussionCreated(
                forumId = "forum-platform-1",
                post = forumPost.copy(id = "forum-live-99", title = "Live Forum Topic"),
            ),
        )
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.PostChanged(
                post = forumPost.copy(id = "forum-live-99", title = "Live Forum Topic Edited"),
            ),
        )
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.ResponseCreated(
                parentPostId = DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID,
                response = DemoFixtureFactory.postResponses(DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID).first(),
            ),
        )
        gateway.spaceLiveListener!!.onSpaceLiveEvent(null) // lagged refresh
        advanceUntilIdle()
        assertEquals(7u, store.uiState.value.alkemioNotificationsUnreadCount)
        assertNotNull(store.uiState.value.liveUpdatedNoticeAtMs)

        // Sign out cancels live subscription & clears live context
        store.signOut()
        advanceUntilIdle()
        assertTrue(gateway.spaceLiveCancelled)
        assertEquals(
            uniffi.alkemio_ffi.FfiSpaceLiveContext(null, null, null),
            gateway.liveContexts.last(),
        )
    }

    @Test
    fun wpM72bRound2EditClearSingleFlightPublishForumResetStageFilterAndPolish() = runTest(testDispatcher) {
        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()

        // 1. Opus Blocker #1: Clearing previously non-empty tagline sends "" (not null); unchanged description sends null!
        val editable = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
            .copy(tagline = "Original tagline", description = "Original description")
        store.openEditPostComposer(editable)
        store.updatePostComposer { it.copy(tagline = "") } // cleared tagline; description untouched!
        store.submitPostComposer(isTablet = false)
        advanceUntilIdle()
        val editReq = gateway.updatePostRequests.last()
        assertEquals("Cleared tagline MUST send empty string \"\" to Rust GraphQL", "", editReq.tagline)
        assertNull("Unchanged description MUST send null to Rust GraphQL", editReq.description)

        // 2. Opus Blocker #2: Rapid double-tap Publish on brand-new composer (`draftId == ""`) locks synchronously
        //    and saves/publishes ONCE (zero duplicate drafts!), and keystroke after debounce never creates orphans.
        store.openNewPostComposer(uniffi.alkemio_ffi.FfiPostDraftKind.TEXT)
        store.updatePostComposer { it.copy(title = "Single Flight Post") }
        val savesBefore = gateway.savePostDraftCallCount
        val publishesBefore = gateway.publishedDraftIds.size
        store.publishCurrentDraft(isTablet = false)
        assertEquals(
            "publishCurrentDraft MUST set PUBLISHING synchronously before launching coroutine",
            uniffi.alkemio_ffi.FfiPostDraftPublishState.PUBLISHING,
            store.uiState.value.postComposer?.publishState,
        )
        // Immediate second tap before coroutine runs must be ignored!
        store.publishCurrentDraft(isTablet = false)
        advanceUntilIdle()
        assertEquals(savesBefore + 1, gateway.savePostDraftCallCount)
        assertEquals(publishesBefore + 1, gateway.publishedDraftIds.size)

        // Mid-autosave keystrokes serialize via Mutex on the same draftId (zero duplicate orphan drafts!)
        store.openNewPostComposer(uniffi.alkemio_ffi.FfiPostDraftKind.TEXT)
        store.updatePostComposer { it.copy(title = "First draft text") }
        advanceTimeBy(450L)
        runCurrent()
        val assignedId = store.uiState.value.postComposer!!.draftId
        assertTrue(assignedId.isNotBlank())
        store.updatePostComposer { it.copy(title = "Updated draft text") }
        advanceUntilIdle()
        assertEquals(assignedId, store.uiState.value.postComposer?.draftId)
        assertEquals(1, gateway.savedDrafts.size)

        // 3. Opus Blocker #3: openPlatformForum releases Space room interest & clears activeDiscussion + sheet
        val callout = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        store.openSpacePost(callout, enterReviewMode = false)
        store.openDiscussionRoom(
            roomId = callout.room!!.id,
            kind = FfiRoomKind.COMMENTS,
            title = callout.title,
            openPhoneSheet = true,
        )
        advanceUntilIdle()
        assertNotNull(store.uiState.value.activeDiscussion)
        assertTrue(store.uiState.value.showPhoneDiscussionSheet)
        assertTrue("Space discussion room interest should be active before opening Forum", gateway.activeRoomInterestSlots.isNotEmpty())

        store.openPlatformForum()
        advanceUntilIdle()
        assertNull("openPlatformForum MUST clear Space activeDiscussion", store.uiState.value.activeDiscussion)
        assertFalse("openPlatformForum MUST dismiss phone discussion sheet", store.uiState.value.showPhoneDiscussionSheet)
        assertTrue("openPlatformForum MUST release Space room interest", gateway.activeRoomInterestSlots.isEmpty())

        // ForumDiscussionCreated live event re-fetches Forum (since event carries no category ID)
        val forumFetchesBefore = gateway.getPlatformForumCallCount
        val sampleForumPost = DemoFixtureFactory.platformForum().categories.first().posts.first()
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.ForumDiscussionCreated(
                forumId = "forum-platform-1",
                post = sampleForumPost.copy(id = "forum-new-888"),
            ),
        )
        advanceUntilIdle()
        assertTrue("ForumDiscussionCreated MUST re-fetch Forum", gateway.getPlatformForumCallCount > forumFetchesBefore)

        // 4. Opus Blocker #4: PostChanged live insertion respects activeSpaceStageId filter!
        store.closePlatformForum()
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        store.selectSpaceStage("stage-2")
        advanceUntilIdle()
        val postFromOtherStage = callout.copy(id = "post-other-stage-live", stageId = "stage-1", parentPostId = null)
        gateway.spaceLiveListener!!.onSpaceLiveEvent(uniffi.alkemio_ffi.FfiSpaceLiveEvent.PostChanged(postFromOtherStage))
        advanceUntilIdle()
        assertFalse(
            "Unknown post from non-selected stage MUST NOT be inserted into stage-filtered spacePosts",
            store.uiState.value.spacePosts.any { it.id == "post-other-stage-live" },
        )
        val postFromMatchingStage = callout.copy(id = "post-matching-stage-live", stageId = "stage-2", parentPostId = null)
        gateway.spaceLiveListener!!.onSpaceLiveEvent(uniffi.alkemio_ffi.FfiSpaceLiveEvent.PostChanged(postFromMatchingStage))
        advanceUntilIdle()
        assertTrue(
            "Unknown post matching activeSpaceStageId MUST be inserted into spacePosts",
            store.uiState.value.spacePosts.any { it.id == "post-matching-stage-live" },
        )

        // 5. High-Value Polish: Delete active post clears Discussion + Review mode
        store.openSpacePost(callout, enterReviewMode = true)
        store.openDiscussionRoom(
            roomId = callout.room!!.id,
            kind = FfiRoomKind.COMMENTS,
            title = callout.title,
            openPhoneSheet = true,
        )
        advanceUntilIdle()
        store.requestDeletePost(callout)
        store.confirmDeletePost()
        advanceUntilIdle()
        assertNull(store.uiState.value.activeDiscussion)
        assertFalse(store.uiState.value.reviewModeActive)
        assertFalse(store.uiState.value.showPhoneDiscussionSheet)

        // 6. High-Value Polish: Unicode code point counter on Apply (2 astral emoji = 2 code points, UTF-16 length = 4)
        val emojiQ = "Short emoji?"
        val emojiDetail = DemoFixtureFactory.spaceDetail("space-open-energy").copy(
            applicationForm = uniffi.alkemio_ffi.FfiSpaceApplicationForm(
                messageMaxLength = 10u,
                description = null,
                questions = listOf(
                    uniffi.alkemio_ffi.FfiSpaceApplicationQuestion(
                        question = emojiQ,
                        required = true,
                        maxLength = 2u,
                        sortOrder = 1.0,
                        explanation = null,
                    ),
                ),
            ),
        )
        val applyBefore = gateway.applyCalls.size
        store.openSpaceApplicationDialog(emojiDetail)
        store.updateSpaceApplicationAnswer(emojiQ, "🚀🌍") // 2 Unicode code points, 4 UTF-16 chars!
        store.submitSpaceApplication()
        advanceUntilIdle()
        assertEquals("2-emoji answer MUST pass maxLength = 2u via Unicode codePointCount", applyBefore + 1, gateway.applyCalls.size)

        // 7. High-Value Polish: Search Load more reuses submitted snapshot & preserves hits on error
        store.openAlkemioSearch(AlkemioSearchScope.SPACE)
        store.updateAlkemioSearchQuery("depot")
        advanceUntilIdle()
        val initialHits = store.uiState.value.alkemioSearch.buckets.sumOf { it.hits.size }
        assertTrue(initialHits > 0)
        // Mutate input text without letting debounce run, then trigger Load more -> must still query "depot"!
        store.updateAlkemioSearchQuery("completely-different-unsubmitted")
        gateway.searchAlkemioOverride = { throw IllegalStateException("Pagination offline") }
        store.executeAlkemioSearch(loadMore = true)
        advanceUntilIdle()
        assertEquals(listOf("depot"), gateway.searchQueries.last().terms)
        assertEquals(
            "Existing search hits MUST be preserved when Load more fails",
            initialHits,
            store.uiState.value.alkemioSearch.buckets.sumOf { it.hits.size },
        )

        // 8. High-Value Polish: Switching away from Spaces tab clears live context + org_mention rejected
        store.selectCompactTab(MobileRootTab.Chats)
        advanceUntilIdle()
        assertEquals(
            uniffi.alkemio_ffi.FfiSpaceLiveContext(null, null, null),
            gateway.liveContexts.last(),
        )
        assertFalse(RustSpacesContractHelpers.isPersonalMentionNotification("org_mention"))
    }

    @Test
    fun multiQuoteAppendsAtBottomWithoutOverwritingDraftOrPriorQuoteInChatAndDiscussion() = runTest(testDispatcher) {
        assertEquals(
            "My note\n\n> Line 1\n> Line 2\n\n",
            appendQuotedExcerptToDraft("My note", "Line 1\nLine 2"),
        )

        val gateway = FakeGateway(restoreResult = true, experimentalSpacesEnabled = true)
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Space Discussion: first quote sets chip; second quote appends at bottom preserving chip + draft!
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        val callout = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        val discRoomId = callout.room!!.id
        store.quoteInDiscussion("First excerpt", roomId = discRoomId, kind = FfiRoomKind.COMMENTS, title = callout.title)
        advanceUntilIdle()
        assertEquals("First excerpt", store.uiState.value.activeDiscussion?.quotedExcerpt)
        assertEquals("", store.uiState.value.activeDiscussion?.composerText)

        store.updateDiscussionComposerText("My first thought")
        store.quoteInDiscussion("Second excerpt", roomId = discRoomId, kind = FfiRoomKind.COMMENTS, title = callout.title)
        assertEquals("First excerpt", store.uiState.value.activeDiscussion?.quotedExcerpt)
        assertEquals("My first thought\n\n> Second excerpt\n\n", store.uiState.value.activeDiscussion?.composerText)

        store.updateDiscussionComposerText(store.uiState.value.activeDiscussion!!.composerText + "My second thought")
        store.sendDiscussionMessage()
        advanceUntilIdle()
        assertEquals(
            "> First excerpt\n\nMy first thought\n\n> Second excerpt\n\nMy second thought",
            gateway.sentTextMessages.last().second,
        )

        // Space Discussion: quoting into existing draft with NO prior chip appends at bottom (never prepends!)
        store.updateDiscussionComposerText("Already drafting")
        store.quoteInDiscussion("Appended excerpt", roomId = discRoomId, kind = FfiRoomKind.COMMENTS, title = callout.title)
        assertNull(store.uiState.value.activeDiscussion?.quotedExcerpt)
        assertEquals("Already drafting\n\n> Appended excerpt\n\n", store.uiState.value.activeDiscussion?.composerText)
        store.updateDiscussionComposerText(store.uiState.value.activeDiscussion!!.composerText + "Closing thought")
        store.sendDiscussionMessage()
        advanceUntilIdle()
        assertEquals(
            "Already drafting\n\n> Appended excerpt\n\nClosing thought",
            gateway.sentTextMessages.last().second,
        )

        // 2. Main Chat Reply: first quote sets reply chip; second quote appends at bottom preserving chip + draft!
        store.selectRoom("room-design")
        advanceUntilIdle()
        val timeline = store.uiState.value.timeline
        val msg1 = timeline[0]
        val msg2 = timeline[1]

        store.setReplyTarget(msg1, "First chat quote")
        assertEquals(ComposerMode.Reply(msg1, "First chat quote"), store.uiState.value.composerMode)
        assertEquals("", store.uiState.value.composerText)

        store.updateComposerText("Reply part 1")
        store.setReplyTarget(msg2, "Second chat quote")
        assertEquals(ComposerMode.Reply(msg1, "First chat quote"), store.uiState.value.composerMode)
        assertEquals("Reply part 1\n\n> Second chat quote\n\n", store.uiState.value.composerText)

        store.updateComposerText(store.uiState.value.composerText + "Reply part 2")
        store.sendCurrentMessage()
        advanceUntilIdle()
        assertEquals(
            "> First chat quote\n\nReply part 1\n\n> Second chat quote\n\nReply part 2",
            gateway.sentTextMessages.last().second,
        )

        // Main Chat Reply: quoting into existing draft with NO prior quote appends at bottom (never prepends!)
        store.updateComposerText("Started typing first")
        store.setReplyTarget(msg1, "Quoted later")
        assertEquals(ComposerMode.Reply(msg1, null), store.uiState.value.composerMode)
        assertEquals("Started typing first\n\n> Quoted later\n\n", store.uiState.value.composerText)
        store.updateComposerText(store.uiState.value.composerText + "Final line")
        store.sendCurrentMessage()
        advanceUntilIdle()
        assertEquals(
            "Started typing first\n\n> Quoted later\n\nFinal line",
            gateway.sentTextMessages.last().second,
        )
    }

    @Test
    fun clarityKeyboardOptionsEnableSpellcheckOnProseAndDisableAutocorrectOnUrlSearchAndIdentifiers() {
        assertEquals(
            androidx.compose.ui.text.input.KeyboardCapitalization.Sentences,
            io.alkem.messenger.design.ClarityProseKeyboardOptions.capitalization,
        )
        assertEquals(true, io.alkem.messenger.design.ClarityProseKeyboardOptions.autoCorrectEnabled)
        assertEquals(
            androidx.compose.ui.text.input.KeyboardType.Text,
            io.alkem.messenger.design.ClarityProseKeyboardOptions.keyboardType,
        )

        val memoFlags = io.alkem.messenger.design.CLARITY_MEMO_FLOW_INPUT_TYPE
        assertTrue((memoFlags and android.view.inputmethod.EditorInfo.TYPE_CLASS_TEXT) != 0)
        assertTrue((memoFlags and android.view.inputmethod.EditorInfo.TYPE_TEXT_FLAG_MULTI_LINE) != 0)
        assertTrue((memoFlags and android.view.inputmethod.EditorInfo.TYPE_TEXT_FLAG_CAP_SENTENCES) != 0)
        assertTrue((memoFlags and android.view.inputmethod.EditorInfo.TYPE_TEXT_FLAG_AUTO_CORRECT) != 0)

        assertEquals(false, io.alkem.messenger.design.ClarityUrlKeyboardOptions.autoCorrectEnabled)
        assertEquals(
            androidx.compose.ui.text.input.KeyboardType.Uri,
            io.alkem.messenger.design.ClarityUrlKeyboardOptions.keyboardType,
        )
        assertEquals(
            androidx.compose.ui.text.input.KeyboardCapitalization.None,
            io.alkem.messenger.design.ClarityUrlKeyboardOptions.capitalization,
        )

        assertEquals(false, io.alkem.messenger.design.ClaritySearchKeyboardOptions.autoCorrectEnabled)
        assertEquals(
            androidx.compose.ui.text.input.ImeAction.Search,
            io.alkem.messenger.design.ClaritySearchKeyboardOptions.imeAction,
        )
        assertEquals(
            androidx.compose.ui.text.input.KeyboardCapitalization.None,
            io.alkem.messenger.design.ClaritySearchKeyboardOptions.capitalization,
        )

        assertEquals(false, io.alkem.messenger.design.ClarityPlainIdentifierKeyboardOptions.autoCorrectEnabled)
    }

    @Test
    fun experimentalSpacesDisabledByDefaultGatesSignInAndRoutesSpaceLinksExternallyAndTogglesCleanly() = runTest(testDispatcher) {
        assertFalse("defaultPreferences must default experimentalSpacesEnabled to false", DemoFixtureFactory.defaultPreferences().experimentalSpacesEnabled)

        val gateway = FakeGateway(restoreResult = true) // default: experimentalSpacesEnabled = false
        val store = AlkemioStore(
            dataDir = "/tmp/test-data",
            secureStore = FakeSecureStore(),
            oauthAuthorizer = FakeOAuthAuthorizer(),
            localPrefs = InMemoryLocalPreferencesStore(),
            clientFactory = { _, _ -> gateway },
            ioDispatcher = testDispatcher,
            appShutdownScope = this,
        )
        store.bootstrap()
        advanceUntilIdle()

        // 1. Sign-in with experimentalSpacesEnabled == false MUST NOT load Spaces, Forum, or drafts,
        //    BUT MUST keep the live subscription running so NotificationsUnreadCountChanged still updates Activity badge!
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertEquals(0, gateway.listMySpacesCallCount)
        assertEquals(0, gateway.getPlatformForumCallCount)
        assertEquals(0, gateway.listPostDraftsCallCount)
        assertEquals(1, gateway.subscribeSpaceLiveEventsCallCount)
        assertNotNull(gateway.spaceLiveListener)

        // Live Activity unread badge updates even while Spaces is OFF, while Space-only events are ignored!
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.NotificationsUnreadCountChanged(9u),
        )
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.PostChanged(
                DemoFixtureFactory.spacePosts("space-climate-lab").first(),
            ),
        )
        advanceUntilIdle()
        assertEquals(9u, store.uiState.value.alkemioNotificationsUnreadCount)
        assertNull("Space-only live events must be ignored while experimentalSpacesEnabled == false", store.uiState.value.liveUpdatedNoticeAtMs)

        // 2. Entry points are gated when disabled
        store.selectCompactTab(MobileRootTab.Spaces)
        assertEquals(MobileRootTab.Chats, store.uiState.value.activeCompactTab)
        store.selectTabletSection(TabletPrimarySection.Spaces)
        assertFalse(store.uiState.value.showTabletSpaces)
        store.selectSpaceLens("space-climate-lab")
        assertNull(store.uiState.value.activeSpaceLensId)
        store.openPlatformForum()
        assertFalse(store.uiState.value.showPlatformForum)

        // 3. Space/Post links and Activity "Open in <Space>" route externally, while Chat & Document links stay native!
        store.openNotificationSpaceTarget(
            spaceId = "space-climate-lab",
            postId = DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID,
            notificationId = DemoFixtureFactory.DEMO_NOTIF_1_ID,
            fallbackUrl = "https://alkem.io/spaces/climate-lab/posts/callout-1",
        )
        advanceUntilIdle()
        assertNull(store.uiState.value.activeSpaceLensId)
        assertEquals("https://alkem.io/spaces/climate-lab/posts/callout-1", store.uiState.value.pendingExternalBrowserUrl)

        gateway.resolveAlkemioLinkOverride = { url ->
            when {
                url.contains("/spaces/") -> FfiAlkemioLinkTarget.Space(
                    spaceId = "space-climate-lab",
                    title = "Climate Lab",
                    url = url,
                )
                url.contains("/docs/memo-1") -> FfiAlkemioLinkTarget.Document(
                    target = FfiResolvedDocumentTarget(
                        id = "doc-memo-1",
                        kind = DocumentKind.MEMO,
                        title = "Policy Sprint Memo",
                        url = url,
                        previewUrl = null,
                        context = "Climate Lab",
                        canRead = true,
                        canEdit = true,
                        discussionRoomId = null,
                        contentFileUrl = null,
                        contentFileMime = null,
                        contentFileSize = null,
                    ),
                )
                else -> FfiAlkemioLinkTarget.ExternalUrl(url)
            }
        }
        store.consumePendingExternalBrowserUrl()
        store.openLink("https://alkem.io/spaces/climate-lab", isTablet = false)
        advanceUntilIdle()
        assertNull(store.uiState.value.activeSpaceLensId)
        assertEquals("https://alkem.io/spaces/climate-lab", store.uiState.value.pendingExternalBrowserUrl)

        store.consumePendingExternalBrowserUrl()
        store.openLink("https://alkem.io/docs/memo-1", isTablet = false)
        advanceUntilIdle()
        assertEquals("doc-memo-1", store.uiState.value.activePhoneMemoId)
        store.closeMemoDocument("doc-memo-1")

        // 4. Toggling false -> true immediately activates Spaces, Forum, and drafts without duplicating live sub!
        store.updateAppPreferences { it.copy(experimentalSpacesEnabled = true) }
        advanceUntilIdle()
        assertTrue(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertTrue(gateway.listMySpacesCallCount > 0)
        assertTrue(gateway.getPlatformForumCallCount > 0)
        assertTrue(gateway.listPostDraftsCallCount > 0)
        assertEquals("Live subscription must NOT be duplicated on toggle", 1, gateway.subscribeSpaceLiveEventsCallCount)
        assertNotNull(gateway.spaceLiveListener)

        // Open Space Lens + Discussion while enabled
        store.selectSpaceLens("space-climate-lab")
        advanceUntilIdle()
        assertEquals("space-climate-lab", store.uiState.value.activeSpaceLensId)
        val callout = store.uiState.value.spacePosts.first { it.id == DemoFixtureFactory.DEMO_POST_CALLOUT_1_ID }
        store.openDiscussionRoom(callout.room!!.id, FfiRoomKind.COMMENTS, callout.title, openPhoneSheet = true)
        advanceUntilIdle()
        assertNotNull(store.uiState.value.activeDiscussion)

        // 5. Toggling true -> false tears down Spaces & Space Discussion, keeps live sub alive for Activity badge,
        //    clears SpaceLiveContext, and returns cleanly to Chats!
        store.updateAppPreferences { it.copy(experimentalSpacesEnabled = false) }
        advanceUntilIdle()
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertFalse("Live subscription stays alive for Activity badge until sign-out", gateway.spaceLiveCancelled)
        assertNull(store.uiState.value.activeSpaceLensId)
        assertNull(store.uiState.value.activeDiscussion)
        assertFalse(store.uiState.value.showPlatformForum)
        assertFalse(store.uiState.value.showTabletSpaces)
        assertEquals(MobileRootTab.Chats, store.uiState.value.activeCompactTab)
        assertEquals(
            uniffi.alkemio_ffi.FfiSpaceLiveContext(null, null, null),
            gateway.liveContexts.last(),
        )

        // Live Activity unread badge STILL delivers after turning Spaces OFF!
        gateway.spaceLiveListener!!.onSpaceLiveEvent(
            uniffi.alkemio_ffi.FfiSpaceLiveEvent.NotificationsUnreadCountChanged(11u),
        )
        advanceUntilIdle()
        assertEquals(11u, store.uiState.value.alkemioNotificationsUnreadCount)

        // 6. Failed updateAppPreferences RPC rolls back experimentalSpacesEnabled cleanly!
        gateway.failNextUpdateAppPreferences = true
        store.updateAppPreferences { it.copy(experimentalSpacesEnabled = true) }
        advanceUntilIdle()
        assertFalse("Failed preference save must roll back experimentalSpacesEnabled", store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertNotNull(store.uiState.value.errorBanner)

        // 7. FfiCoreEvent.AppPreferencesChanged runs shared transition helper, AND turning Spaces OFF preserves
        //    non-Space discussions (Activity notification comment / Document PDF/WOPI)!
        val spacesBeforeEvent = gateway.listMySpacesCallCount
        gateway.listener!!.onEvent(
            FfiCoreEvent.AppPreferencesChanged(
                DemoFixtureFactory.defaultPreferences().copy(experimentalSpacesEnabled = true),
            ),
        )
        advanceUntilIdle()
        assertTrue(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertTrue(gateway.listMySpacesCallCount > spacesBeforeEvent)

        // Open an Activity notification comment discussion (ownerTag = "notification")
        store.openDiscussionRoom(
            roomId = "room-notif-comment-1",
            kind = FfiRoomKind.COMMENTS,
            title = "Activity Comment",
            openPhoneSheet = true,
            ownerTag = "notification",
        )
        advanceUntilIdle()
        assertEquals("room-notif-comment-1", store.uiState.value.activeDiscussion?.roomId)

        // Disable Spaces via AppPreferencesChanged -> non-Space notification discussion & room interest stay intact!
        gateway.listener!!.onEvent(
            FfiCoreEvent.AppPreferencesChanged(
                DemoFixtureFactory.defaultPreferences().copy(experimentalSpacesEnabled = false),
            ),
        )
        advanceUntilIdle()
        assertFalse(store.uiState.value.appPreferences.experimentalSpacesEnabled)
        assertEquals(
            "Disabling Spaces must preserve non-Space Activity/Document discussions",
            "room-notif-comment-1",
            store.uiState.value.activeDiscussion?.roomId,
        )
        assertTrue(gateway.activeRoomInterestSlots.values.any { it.first == "room-notif-comment-1" })
    }

    @Test
    fun folderStripDropTargetResolutionSupportsAllBuiltinAndCustomFolders() {
        val ids = listOf("all", "unread", "people", "groups", "work")
        val bounds = mapOf(
            "all" to (0f to 60f),
            "unread" to (66f to 146f),
            "people" to (152f to 230f),
            "groups" to (236f to 316f),
            "work" to (322f to 402f),
        )
        // Staying inside own bounds returns null
        assertNull(io.alkem.messenger.ui.chats.resolveFolderDropTargetId(ids, bounds, "all", 35f))
        // Dragging built-in "all" over built-in "people"
        assertEquals("people", io.alkem.messenger.ui.chats.resolveFolderDropTargetId(ids, bounds, "all", 190f))
        // Dragging built-in "all" over custom "work"
        assertEquals("work", io.alkem.messenger.ui.chats.resolveFolderDropTargetId(ids, bounds, "all", 360f))
        // Dragging custom "work" far left past "all"
        assertEquals("all", io.alkem.messenger.ui.chats.resolveFolderDropTargetId(ids, bounds, "work", -25f))
        // Dragging built-in "groups" left over built-in "unread"
        assertEquals("unread", io.alkem.messenger.ui.chats.resolveFolderDropTargetId(ids, bounds, "groups", 110f))
    }

    @Test
    fun rustActivityFeedTapAndOpenTargetContractsMatchDomainParityAndPriority() {
        // 1. resolveActivityFeedTap: Kotlin fallback matches Rust 1-to-1 across all cases
        val tapCases = listOf(
            // Compact phone: native Document -> OPEN_DOCUMENT
            uniffi.alkemio_ffi.FfiActivityFeedTapInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = false,
                hasHttpUrl = true,
                isCompactPhone = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityFeedTapAction.OPEN_DOCUMENT,
            // Compact phone: matched Chat -> OPEN_CHAT_ROOM
            uniffi.alkemio_ffi.FfiActivityFeedTapInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = true,
                hasHttpUrl = true,
                isCompactPhone = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityFeedTapAction.OPEN_CHAT_ROOM,
            // Compact phone: Space comment/reply/mention (no doc, no chat) -> SELECT_OR_PUSH_DETAIL (NEVER browser!)
            uniffi.alkemio_ffi.FfiActivityFeedTapInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = false,
                hasHttpUrl = true,
                isCompactPhone = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityFeedTapAction.SELECT_OR_PUSH_DETAIL,
            // Tablet/Desktop: single tap ALWAYS selects in detail pane unless forceBrowser
            uniffi.alkemio_ffi.FfiActivityFeedTapInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = true,
                hasHttpUrl = true,
                isCompactPhone = false,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityFeedTapAction.SELECT_OR_PUSH_DETAIL,
            // Explicit forceBrowser opens browser ONLY when HTTP(S) URL exists, else falls back to Detail
            uniffi.alkemio_ffi.FfiActivityFeedTapInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = false,
                hasHttpUrl = true,
                isCompactPhone = false,
                forceBrowser = true,
            ) to uniffi.alkemio_ffi.FfiActivityFeedTapAction.OPEN_BROWSER,
            uniffi.alkemio_ffi.FfiActivityFeedTapInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = false,
                hasHttpUrl = false,
                isCompactPhone = false,
                forceBrowser = true,
            ) to uniffi.alkemio_ffi.FfiActivityFeedTapAction.SELECT_OR_PUSH_DETAIL,
        )
        tapCases.forEach { (input, expected) ->
            assertEquals(expected, RustSpacesContractHelpers.resolveActivityFeedTap(input))
            assertEquals(expected, RustSpacesContractHelpers.resolveActivityFeedTapKotlinFallback(input))
        }

        // 2. resolveActivityOpenTarget: Kotlin fallback matches Rust 1-to-1 across all cases
        val openCases = listOf(
            // Native Document beats comment deep-link even when Spaces is OFF
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = false,
                hasCommentDeepLink = true,
                hasSpaceTarget = true,
                hasHttpUrl = true,
                experimentalSpacesEnabled = false,
                supportsStandaloneCommentSheet = false,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_DOCUMENT,
            // Matched Chat room beats comment deep-link even when Spaces is OFF & standalone sheet supported
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = true,
                hasCommentDeepLink = true,
                hasSpaceTarget = false,
                hasHttpUrl = true,
                experimentalSpacesEnabled = false,
                supportsStandaloneCommentSheet = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_CHAT_ROOM,
            // Comment deep-link when Spaces OFF & no standalone sheet -> OPEN_BROWSER
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = false,
                hasCommentDeepLink = true,
                hasSpaceTarget = true,
                hasHttpUrl = true,
                experimentalSpacesEnabled = false,
                supportsStandaloneCommentSheet = false,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_BROWSER,
            // Comment deep-link when Spaces OFF & Android standalone sheet supported -> OPEN_COMMENT_DEEP_LINK
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = false,
                hasCommentDeepLink = true,
                hasSpaceTarget = true,
                hasHttpUrl = true,
                experimentalSpacesEnabled = false,
                supportsStandaloneCommentSheet = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_COMMENT_DEEP_LINK,
            // Space target only: OPEN_SPACE when Spaces ON, OPEN_BROWSER when Spaces OFF
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = false,
                hasCommentDeepLink = false,
                hasSpaceTarget = true,
                hasHttpUrl = true,
                experimentalSpacesEnabled = true,
                supportsStandaloneCommentSheet = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_SPACE,
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = false,
                hasMatchedChatRoom = false,
                hasCommentDeepLink = false,
                hasSpaceTarget = true,
                hasHttpUrl = true,
                experimentalSpacesEnabled = false,
                supportsStandaloneCommentSheet = true,
                forceBrowser = false,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_BROWSER,
            // forceBrowser overrides native targets when HTTP(S) URL exists, else NONE
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = true,
                hasCommentDeepLink = true,
                hasSpaceTarget = true,
                hasHttpUrl = true,
                experimentalSpacesEnabled = true,
                supportsStandaloneCommentSheet = true,
                forceBrowser = true,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_BROWSER,
            uniffi.alkemio_ffi.FfiActivityOpenTargetInput(
                hasNativeDocumentTarget = true,
                hasMatchedChatRoom = true,
                hasCommentDeepLink = true,
                hasSpaceTarget = true,
                hasHttpUrl = false,
                experimentalSpacesEnabled = true,
                supportsStandaloneCommentSheet = true,
                forceBrowser = true,
            ) to uniffi.alkemio_ffi.FfiActivityOpenTargetAction.NONE,
        )
        openCases.forEach { (input, expected) ->
            assertEquals(expected, RustSpacesContractHelpers.resolveActivityOpenTarget(input))
            assertEquals(expected, RustSpacesContractHelpers.resolveActivityOpenTargetKotlinFallback(input))
        }

        // 3. dispatchNotificationOpenTarget prioritizes OPEN_CHAT_ROOM strictly BEFORE OPEN_COMMENT_DEEP_LINK
        val dualChatAndCommentItem = uniffi.alkemio_ffi.FfiAlkemioNotificationItem(
            id = "notif-dual-chat-comment",
            category = "chat",
            kind = "mention",
            title = "Product Design",
            body = "Mentioned you in chat",
            actorName = "Alex Rivera",
            actorAvatarMxc = null,
            actorAvatarMonogram = "AR",
            actorAvatarColorIndex = 1u.toUByte(),
            isRead = false,
            createdAtMs = 1_776_000_000_000L,
            browserUrl = "https://example.org/rooms/room-design",
            documentTarget = uniffi.alkemio_ffi.FfiNotificationDocumentTarget(
                id = "doc-other",
                kind = uniffi.alkemio_ffi.DocumentKind.OTHER,
                title = "External Link",
                url = "javascript:alert(1)",
            ),
            targetRoomId = "room-comment-fallback",
            targetMessageId = "msg-123",
            targetSpaceId = "space-climate-lab",
            targetSpaceName = "Climate Lab",
            briefingSection = uniffi.alkemio_ffi.FfiActivityBriefingSection.NEEDS_YOU,
        )
        // DocumentKind.OTHER is NOT a native document target, and javascript: URL is rejected in favor of browserUrl
        assertFalse(hasNativeDocumentTarget(dualChatAndCommentItem))
        assertEquals("https://example.org/rooms/room-design", safeActivityFallbackUrl(dualChatAndCommentItem))

        val invoked = mutableListOf<String>()
        val actionWithChat = dispatchNotificationOpenTarget(
            item = dualChatAndCommentItem,
            matchedChatRoomId = "room-design",
            experimentalSpacesEnabled = false,
            forceBrowser = false,
            onOpenDocument = { invoked.add("doc:${it.id}") },
            onOpenChatRoom = { roomId, notifId -> invoked.add("chat:$roomId:$notifId") },
            onOpenCommentDeepLink = { roomId, msgId, _, _ -> invoked.add("comment:$roomId:$msgId") },
            onOpenSpace = { spaceId, _, _, _ -> invoked.add("space:$spaceId") },
            onOpenBrowser = { url, forced -> invoked.add("browser:$forced:$url") },
        )
        assertEquals(uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_CHAT_ROOM, actionWithChat)
        assertEquals(listOf("chat:room-design:notif-dual-chat-comment"), invoked)

        // Without matched chat room, Android's supportsStandaloneCommentSheet = true opens in-app Discussion
        invoked.clear()
        val actionCommentOnly = dispatchNotificationOpenTarget(
            item = dualChatAndCommentItem,
            matchedChatRoomId = null,
            experimentalSpacesEnabled = false,
            forceBrowser = false,
            onOpenDocument = { invoked.add("doc:${it.id}") },
            onOpenChatRoom = { roomId, _ -> invoked.add("chat:$roomId") },
            onOpenCommentDeepLink = { roomId, msgId, _, _ -> invoked.add("comment:$roomId:$msgId") },
            onOpenSpace = { spaceId, _, _, _ -> invoked.add("space:$spaceId") },
            onOpenBrowser = { url, forced -> invoked.add("browser:$forced:$url") },
        )
        assertEquals(uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_COMMENT_DEEP_LINK, actionCommentOnly)
        assertEquals(listOf("comment:room-comment-fallback:msg-123"), invoked)

        // Space-only target with Spaces OFF -> OPEN_BROWSER; with Spaces ON -> OPEN_SPACE
        val spaceOnlyItem = dualChatAndCommentItem.copy(
            id = "notif-space-only",
            documentTarget = null,
            targetRoomId = null,
            targetMessageId = null,
        )
        invoked.clear()
        val actionSpacesOff = dispatchNotificationOpenTarget(
            item = spaceOnlyItem,
            matchedChatRoomId = null,
            experimentalSpacesEnabled = false,
            forceBrowser = false,
            onOpenDocument = { invoked.add("doc:${it.id}") },
            onOpenChatRoom = { roomId, _ -> invoked.add("chat:$roomId") },
            onOpenCommentDeepLink = { _, _, _, _ -> invoked.add("comment") },
            onOpenSpace = { spaceId, _, _, _ -> invoked.add("space:$spaceId") },
            onOpenBrowser = { url, forced -> invoked.add("browser:$forced:$url") },
        )
        assertEquals(uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_BROWSER, actionSpacesOff)
        assertEquals(listOf("browser:false:https://example.org/rooms/room-design"), invoked)

        invoked.clear()
        val actionSpacesOn = dispatchNotificationOpenTarget(
            item = spaceOnlyItem,
            matchedChatRoomId = null,
            experimentalSpacesEnabled = true,
            forceBrowser = false,
            onOpenDocument = { invoked.add("doc:${it.id}") },
            onOpenChatRoom = { roomId, _ -> invoked.add("chat:$roomId") },
            onOpenCommentDeepLink = { _, _, _, _ -> invoked.add("comment") },
            onOpenSpace = { spaceId, _, _, _ -> invoked.add("space:$spaceId") },
            onOpenBrowser = { url, forced -> invoked.add("browser:$forced:$url") },
        )
        assertEquals(uniffi.alkemio_ffi.FfiActivityOpenTargetAction.OPEN_SPACE, actionSpacesOn)
        assertEquals(listOf("space:space-climate-lab"), invoked)
    }
}
