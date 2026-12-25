package io.alkem.messenger.core

import android.content.Intent
import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import io.alkem.messenger.design.ClarityStrings
import io.alkem.messenger.platform.CallAudioRoute
import io.alkem.messenger.platform.CallContractHelpers
import io.alkem.messenger.platform.CallParticipantSnapshot
import io.alkem.messenger.platform.CallServiceController
import io.alkem.messenger.platform.CallTransport
import io.alkem.messenger.platform.CallTransportEvent
import io.alkem.messenger.platform.MediaFileHelper
import io.alkem.messenger.platform.NoopCallServiceController
import io.alkem.messenger.platform.NoopCallTransport
import io.alkem.messenger.platform.OAuthAuthorizer
import io.alkem.messenger.platform.OAuthError
import io.alkem.messenger.platform.PickedLocalFile
import io.alkem.messenger.platform.PushDeepLinkRouter
import io.alkem.messenger.platform.PushDeepLinkTarget
import io.alkem.messenger.platform.PushTokenRegistrar
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import uniffi.alkemio_ffi.BoardCamera
import uniffi.alkemio_ffi.BoardCameraRequest
import uniffi.alkemio_ffi.BoardCommand
import uniffi.alkemio_ffi.BoardDrawItem
import uniffi.alkemio_ffi.BoardEffect
import uniffi.alkemio_ffi.BoardFrame
import uniffi.alkemio_ffi.BoardFrameInfo
import uniffi.alkemio_ffi.BoardImageUpload
import uniffi.alkemio_ffi.BoardMinimap
import uniffi.alkemio_ffi.BoardMinimapItem
import uniffi.alkemio_ffi.BoardOverlay
import uniffi.alkemio_ffi.BoardPointerPhase
import uniffi.alkemio_ffi.BoardPointerSample
import uniffi.alkemio_ffi.BoardRect
import uniffi.alkemio_ffi.BoardSearchHit
import uniffi.alkemio_ffi.BoardTextEditRequest
import uniffi.alkemio_ffi.BoardTimer
import uniffi.alkemio_ffi.BoardUiState
import uniffi.alkemio_ffi.CollabBanner
import uniffi.alkemio_ffi.CollabIdentity
import uniffi.alkemio_ffi.CollabPhase
import uniffi.alkemio_ffi.CollabSaveState
import uniffi.alkemio_ffi.CollabStatus
import uniffi.alkemio_ffi.DocumentIntent
import uniffi.alkemio_ffi.DocumentKind
import uniffi.alkemio_ffi.FfiAccountPrivacySettings
import uniffi.alkemio_ffi.FfiActorProfile
import uniffi.alkemio_ffi.FfiAlkemioLinkTarget
import uniffi.alkemio_ffi.FfiAlkemioNotificationItem
import uniffi.alkemio_ffi.FfiAlkemioSearchBucket
import uniffi.alkemio_ffi.FfiAlkemioSearchHit
import uniffi.alkemio_ffi.FfiAlkemioSearchQuery
import uniffi.alkemio_ffi.FfiAppPreferences
import uniffi.alkemio_ffi.FfiAppearancePreference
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
import uniffi.alkemio_ffi.FfiCreateStandaloneDocumentRequest
import uniffi.alkemio_ffi.FfiDocumentEventListener
import uniffi.alkemio_ffi.FfiEventListener
import uniffi.alkemio_ffi.FfiForumCategoryView
import uniffi.alkemio_ffi.FfiForumView
import uniffi.alkemio_ffi.FfiInlineSpan
import uniffi.alkemio_ffi.FfiInvitationAction
import uniffi.alkemio_ffi.FfiMediaKind
import uniffi.alkemio_ffi.FfiMessageReader
import uniffi.alkemio_ffi.FfiNotificationDocumentTarget
import uniffi.alkemio_ffi.FfiPollStatus
import uniffi.alkemio_ffi.FfiPostCan
import uniffi.alkemio_ffi.FfiPostContentKind
import uniffi.alkemio_ffi.FfiPostDraftKind
import uniffi.alkemio_ffi.FfiPostDraftPublishState
import uniffi.alkemio_ffi.FfiPostItem
import uniffi.alkemio_ffi.FfiPostOrder
import uniffi.alkemio_ffi.FfiPostStatus
import uniffi.alkemio_ffi.FfiPresenceState
import uniffi.alkemio_ffi.FfiQuickSwitcherItem
import uniffi.alkemio_ffi.FfiReactionGroup
import uniffi.alkemio_ffi.FfiReactionSender
import uniffi.alkemio_ffi.FfiRichBlock
import uniffi.alkemio_ffi.FfiRoomKind
import uniffi.alkemio_ffi.FfiRoomMember
import uniffi.alkemio_ffi.FfiRoomSummary
import uniffi.alkemio_ffi.FfiSearchHit
import uniffi.alkemio_ffi.FfiSpaceApplicationAnswer
import uniffi.alkemio_ffi.FfiSpaceDetail
import uniffi.alkemio_ffi.FfiSpaceDocumentSummary
import uniffi.alkemio_ffi.FfiSpaceLensState
import uniffi.alkemio_ffi.FfiSpaceLiveContext
import uniffi.alkemio_ffi.FfiSpaceLiveEvent
import uniffi.alkemio_ffi.FfiSpaceLiveEventListener
import uniffi.alkemio_ffi.FfiSpaceMemberItem
import uniffi.alkemio_ffi.FfiSpaceMembershipStatus
import uniffi.alkemio_ffi.FfiSpacePostDraft
import uniffi.alkemio_ffi.FfiSpaceSummary
import uniffi.alkemio_ffi.FfiUpdatePostRequest
import uniffi.alkemio_ffi.FfiWorkObjectKind
import uniffi.alkemio_ffi.FfiWopiDocumentSession
import uniffi.alkemio_ffi.MemoAttributes
import uniffi.alkemio_ffi.MemoCommand
import uniffi.alkemio_ffi.MemoMark
import uniffi.alkemio_ffi.MemoMarkKind
import uniffi.alkemio_ffi.MemoNode
import uniffi.alkemio_ffi.MemoNodeKind
import uniffi.alkemio_ffi.MemoParagraph
import uniffi.alkemio_ffi.MemoPoint
import uniffi.alkemio_ffi.MemoRun
import uniffi.alkemio_ffi.MemoSegment
import uniffi.alkemio_ffi.MemoSelection
import uniffi.alkemio_ffi.MemoSnapshot
import uniffi.alkemio_ffi.FfiSecureStore
import uniffi.alkemio_ffi.FfiSendMediaRequest
import uniffi.alkemio_ffi.FfiSendState
import uniffi.alkemio_ffi.FfiSharedContentCounts
import uniffi.alkemio_ffi.FfiSharedContentItem
import uniffi.alkemio_ffi.FfiSharedContentKind
import uniffi.alkemio_ffi.FfiSyncStatus
import uniffi.alkemio_ffi.FfiTimelineItem
import uniffi.alkemio_ffi.FfiUpdateActorProfileInput
import uniffi.alkemio_ffi.FfiUrlPreview
import uniffi.alkemio_ffi.FfiUserDirectoryEntry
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
    Spaces,
    Activity,
    Settings,
}

enum class ActivityFeedFilter {
    All,
    Unread,
    Mentions,
    Invitations,
}

fun filterAlkemioNotifications(
    items: List<FfiAlkemioNotificationItem>,
    filter: ActivityFeedFilter,
): List<FfiAlkemioNotificationItem> = when (filter) {
    ActivityFeedFilter.All -> items
    ActivityFeedFilter.Unread -> items.filter { !it.isRead }
    ActivityFeedFilter.Mentions -> items.filter {
        it.kind.contains("mention", ignoreCase = true) ||
            it.category.contains("mention", ignoreCase = true)
    }
    ActivityFeedFilter.Invitations -> items.filter {
        it.kind.contains("invit", ignoreCase = true) ||
            it.category.contains("invit", ignoreCase = true)
    }
}

sealed class InspectorMode {
    data object None : InspectorMode()
    data object RoomInfo : InspectorMode()
    data class Thread(val rootMessageId: String) : InspectorMode()
    data object Search : InspectorMode()
}

sealed class ComposerMode {
    data object Normal : ComposerMode()
    data class Reply(val target: FfiTimelineItem, val quoteExcerpt: String? = null) : ComposerMode()
    data class Edit(val target: FfiTimelineItem) : ComposerMode()
}

data class MediaTransferState(
    val transferId: String,
    val roomId: String?,
    val mxcUri: String?,
    val isUpload: Boolean,
    val bytesTransferred: ULong,
    val totalBytes: ULong?,
) {
    val fraction: Float?
        get() = totalBytes?.takeIf { it > 0UL }?.let { total ->
            (bytesTransferred.toDouble() / total.toDouble()).toFloat().coerceIn(0f, 1f)
        }
}

data class StagedAttachment(
    val id: String = UUID.randomUUID().toString(),
    val localPath: String,
    val filename: String,
    val mimeType: String,
    val sizeBytes: Long,
    val isVoiceNote: Boolean = false,
)

data class PendingMention(
    val actorId: String,
    val displayName: String,
    val token: String = "@$displayName",
)

data class MediaLightboxState(
    val items: List<FfiTimelineItem>,
    val currentIndex: Int,
) {
    val currentItem: FfiTimelineItem?
        get() = items.getOrNull(currentIndex)
}

sealed class FolderEditorTarget {
    data object Create : FolderEditorTarget()
    data class Edit(val summary: FfiChatFolderSummary) : FolderEditorTarget()
}

data class ActiveCallState(
    val roomId: String,
    val roomTitle: String,
    val callId: String,
    val joinToken: String? = null,
    val connectionState: FfiCallConnectionState = FfiCallConnectionState.CONNECTING,
    val errorMessage: String? = null,
    val stageExpanded: Boolean = true,
    val layoutMode: FfiCallLayoutMode = FfiCallLayoutMode.GRID,
    val startedAtMs: Long = System.currentTimeMillis(),
    val demoElapsedSecsOverride: Long? = null,
    val isMicEnabled: Boolean = true,
    val isCameraEnabled: Boolean = false,
    val isScreenSharing: Boolean = false,
    val sharingSourceTitle: String? = null,
    val participants: List<CallParticipantSnapshot> = emptyList(),
    val availableAudioRoutes: List<CallAudioRoute> = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece),
    val activeAudioRoute: CallAudioRoute = CallAudioRoute.Speaker,
) {
    val surfaceMode: FfiCallSurfaceMode
        get() = CallContractHelpers.resolveCallSurface(hasActiveCall = true, stageExpanded = stageExpanded)
}

data class IncomingCallRing(
    val roomId: String,
    val roomTitle: String,
    val callerId: String,
    val callerName: String,
    val callerAvatarColorIndex: UByte = 0u,
    val callId: String,
    val isVideo: Boolean,
    val notificationEventId: String,
    val timestampMs: Long,
    val expiresAtMs: Long,
)

data class ActiveMemoState(
    val documentId: String,
    val sessionId: String = "",
    val title: String = "Memo",
    val contextLine: String = "Memo",
    val browserUrl: String? = null,
    val canRename: Boolean = false,
    val canDelete: Boolean = false,
    val status: CollabStatus = CollabStatus(
        phase = CollabPhase.CONNECTING,
        save = CollabSaveState.UNCONFIRMED,
        banner = null,
        editable = false,
        viewOnly = false,
        hasUnsavedEdits = false,
        users = 1u,
    ),
    val snapshot: MemoSnapshot = MemoSnapshot(
        revision = 0u,
        segments = emptyList(),
        collaborators = emptyList(),
        canUndo = false,
        canRedo = false,
    ),
    val isLoading: Boolean = true,
    val findQuery: String = "",
    val findMatchOffsets: List<Int> = emptyList(),
    val findCurrentIndex: Int = -1,
    val statusMessage: String? = null,
    val resyncNonce: Long = 0L,
    val lastCompletedEditSeq: Long = 0L,
) {
    val closingBlocked: Boolean
        get() = when (status.banner) {
            CollabBanner.EDITS_NOT_SAVED,
            CollabBanner.SIZE_LIMIT,
            CollabBanner.CONTENT_REFUSED,
            CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS,
            -> true
            else -> false
        }
}

data class BoardFloatingReaction(
    val id: Long,
    val emoji: String,
    val x: Double,
    val y: Double,
    val senderName: String,
    val color: String,
    val createdAtMs: Long,
    val durationMs: Long = 2_400L,
)

data class ActiveBoardState(
    val documentId: String,
    val sessionId: String? = null,
    val title: String = "Whiteboard",
    val contextLine: String = "Whiteboard",
    val browserUrl: String? = null,
    val intent: DocumentIntent = DocumentIntent.VIEW,
    val status: CollabStatus = CollabStatus(
        phase = CollabPhase.CONNECTING,
        save = CollabSaveState.SAVED,
        banner = null,
        editable = false,
        viewOnly = true,
        hasUnsavedEdits = false,
        users = 1u,
    ),
    val isLoading: Boolean = true,
    val rev: ULong? = null,
    val backgroundColor: String = "#ffffff",
    val itemsById: Map<String, BoardDrawItem> = emptyMap(),
    val order: List<String> = emptyList(),
    val sceneBounds: BoardRect? = null,
    val frames: List<BoardFrameInfo> = emptyList(),
    val overlay: BoardOverlay? = null,
    val ui: BoardUiState? = null,
    val textEdit: BoardTextEditRequest? = null,
    val fingerDrawEnabled: Boolean = true,
    val pendingCameraRequest: BoardCameraRequest? = null,
    val cameraRequestNonce: Long = 0L,
    val followedClientId: ULong? = null,
    val followedName: String? = null,
    val resolvedAssetPaths: Map<String, String> = emptyMap(),
    val failedAssetFileIds: Set<String> = emptySet(),
    val reactions: List<BoardFloatingReaction> = emptyList(),
    val statusMessage: String? = null,
    val exporting: Boolean = false,
    val minimapVisible: Boolean = false,
    val minimap: BoardMinimap? = null,
    val findVisible: Boolean = false,
    val findQuery: String = "",
    val findHits: List<BoardSearchHit> = emptyList(),
    val findActiveIndex: Int = -1,
) {
    /** True only when opened with Tablet EDIT intent AND server admitted edit access. */
    val isEditable: Boolean
        get() = intent == DocumentIntent.EDIT && status.editable && !status.viewOnly

    /** Confirm before closing ONLY on unsaveable error banners (matches MemoEditorScreen). */
    val closingBlocked: Boolean
        get() = when (status.banner) {
            CollabBanner.EDITS_NOT_SAVED,
            CollabBanner.SIZE_LIMIT,
            CollabBanner.CONTENT_REFUSED,
            CollabBanner.ACCESS_CHANGED_WITH_LOCAL_EDITS,
            -> true
            else -> false
        }
}

/**
 * Pure deterministic reducer applying a Rust [BoardFrame] (full or incremental delta)
 * onto an [ActiveBoardState].
 */
internal fun applyBoardFrame(
    current: ActiveBoardState,
    status: CollabStatus,
    frame: BoardFrame,
    sessionId: String?,
    nowMs: Long,
    nextReactionId: () -> Long,
): ActiveBoardState {
    val items = if (frame.full) {
        LinkedHashMap<String, BoardDrawItem>(frame.upserts.size)
    } else {
        LinkedHashMap(current.itemsById).apply {
            for (removedId in frame.removes) {
                remove(removedId)
            }
        }
    }
    for (item in frame.upserts) {
        items[item.id] = item
    }

    val nextOrder = when {
        frame.order != null -> frame.order!!
        frame.full -> frame.upserts.map { it.id }
        else -> {
            val kept = current.order.filterTo(ArrayList(items.size)) { items.containsKey(it) }
            val existing = kept.toHashSet()
            for (item in frame.upserts) {
                if (existing.add(item.id)) {
                    kept.add(item.id)
                }
            }
            kept
        }
    }

    val nextOverlay = frame.overlay ?: current.overlay
    var nextFollowedId = current.followedClientId
    var nextFollowedName = current.followedName
    var nextStatusMessage = current.statusMessage

    if (nextFollowedId != null && nextOverlay != null) {
        val stillPresent = nextOverlay.cursors.any { it.clientId == nextFollowedId }
        if (!stillPresent) {
            val departedName = nextFollowedName?.takeIf { it.isNotBlank() } ?: "Collaborator"
            nextStatusMessage = ClarityStrings.boardFollowEnded.replace("{name}", departedName)
            nextFollowedId = null
            nextFollowedName = null
        }
    }

    val addedReactions = frame.effects.mapNotNull { effect ->
        when (effect) {
            is BoardEffect.Reaction -> BoardFloatingReaction(
                id = nextReactionId(),
                emoji = effect.emoji,
                x = effect.x,
                y = effect.y,
                senderName = effect.senderName,
                color = effect.color,
                createdAtMs = nowMs,
            )
            BoardEffect.TimerChanged -> null
        }
    }
    val nextReactions = (current.reactions + addedReactions).takeLast(16)

    val nextCameraRequest = frame.cameraRequest ?: current.pendingCameraRequest
    val nextCameraNonce = if (frame.cameraRequest != null) {
        current.cameraRequestNonce + 1L
    } else {
        current.cameraRequestNonce
    }

    return current.copy(
        sessionId = sessionId ?: current.sessionId,
        status = status,
        isLoading = false,
        rev = frame.rev,
        backgroundColor = frame.backgroundColor.ifBlank { current.backgroundColor },
        itemsById = items,
        order = nextOrder,
        sceneBounds = frame.sceneBounds,
        frames = frame.frames,
        overlay = nextOverlay,
        ui = frame.ui,
        textEdit = frame.textEdit,
        pendingCameraRequest = nextCameraRequest,
        cameraRequestNonce = nextCameraNonce,
        followedClientId = nextFollowedId,
        followedName = nextFollowedName,
        reactions = nextReactions,
        statusMessage = nextStatusMessage,
    )
}

/**
 * Shared reference to the active process-level [AlkemioStore] so tablet [DocumentActivity]
 * windows (one Android Recents entry per document) attach directly to the live Rust engine.
 */
object ActiveAlkemioStoreHolder {
    @Volatile
    var current: AlkemioStore? = null

    fun clearIfSame(store: AlkemioStore) {
        if (current === store) {
            current = null
        }
    }
}

/**
 * Resolves the authoritative presence dot for a direct room peer.
 * Returns `null` for groups, virtual contributors, and unresolved cold-start peers
 * (never synthesizes an `OFFLINE` dot when Rust has not confirmed a human actor).
 */
fun resolveDirectPeerPresence(
    room: FfiRoomSummary,
    actorPresenceById: Map<String, FfiPresenceState>,
): FfiPresenceState? {
    if (room.kind != FfiRoomKind.DIRECT || room.isVirtualContributor) return null
    val peerId = room.directPeerId
    return (if (peerId != null) actorPresenceById[peerId] else null) ?: room.peerPresence
}

data class AlkemioUiState(
    val sessionState: SessionState = SessionState.Restoring,
    val canCancelSignIn: Boolean = false,
    val syncStatus: FfiSyncStatus = FfiSyncStatus.Idle,
    val connectionConfig: AppConnectionConfig = AppConnectionConfig(),
    val myProfile: FfiActorProfile? = null,
    val accountPrivacySettings: FfiAccountPrivacySettings? = null,
    val isLoadingAccountPrivacy: Boolean = false,
    val isUploadingAvatar: Boolean = false,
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
    val pendingMentions: List<PendingMention> = emptyList(),
    val composerMode: ComposerMode = ComposerMode.Normal,
    val stagedAttachments: List<StagedAttachment> = emptyList(),
    val isRecordingVoiceNote: Boolean = false,
    val topReactionEmojis: List<String> = DEFAULT_QUICK_REACTIONS,
    val chatListSearchQuery: String = "",
    val roomMembers: List<FfiRoomMember> = emptyList(),
    val actorPresenceById: Map<String, FfiPresenceState> = emptyMap(),
    val sharedContentCounts: FfiSharedContentCounts = FfiSharedContentCounts(0u, 0u, 0u),
    val sharedMediaItems: List<FfiSharedContentItem> = emptyList(),
    val sharedFileItems: List<FfiSharedContentItem> = emptyList(),
    val sharedLinkItems: List<FfiSharedContentItem> = emptyList(),
    val activeThreadRoot: FfiTimelineItem? = null,
    val threadReplies: List<FfiTimelineItem> = emptyList(),
    val threadComposerText: String = "",
    val isLoadingThread: Boolean = false,
    val sendingThreadRootIds: Set<String> = emptySet(),
    val roomSearchQuery: String = "",
    val roomSearchHits: List<FfiSearchHit> = emptyList(),
    val isSearchingRoom: Boolean = false,
    val highlightedMessageId: String? = null,
    val jumpToMessageId: String? = null,
    val isJumpingToMessage: Boolean = false,
    val jumpToMessageNonce: Long = 0L,
    val quickSwitcherResults: List<FfiQuickSwitcherItem> = emptyList(),
    val directorySearchResults: List<FfiUserDirectoryEntry> = emptyList(),
    val isSearchingDirectory: Boolean = false,
    val urlPreviews: Map<String, FfiUrlPreview> = emptyMap(),
    val mediaTransfers: Map<String, MediaTransferState> = emptyMap(),
    val lightboxState: MediaLightboxState? = null,
    val initialLongPressItemId: String? = null,
    val scrollToTopForPreview: Boolean = false,
    val forwardingMessage: FfiTimelineItem? = null,
    val showNewChatSheet: Boolean = false,
    val showProfileEditorSheet: Boolean = false,
    val folderEditorTarget: FolderEditorTarget? = null,
    val alkemioNotifications: List<FfiAlkemioNotificationItem> = emptyList(),
    val alkemioNotificationsUnreadCount: UInt = 0u,
    val alkemioNotificationsEndCursor: String? = null,
    val alkemioNotificationsHasMore: Boolean = false,
    val isLoadingAlkemioNotifications: Boolean = false,
    val alkemioNotificationsError: String? = null,
    val activityFilter: ActivityFeedFilter = ActivityFeedFilter.All,
    val selectedNotificationId: String? = null,
    val openMemos: Map<String, ActiveMemoState> = emptyMap(),
    val activePhoneMemoId: String? = null,
    val openBoards: Map<String, ActiveBoardState> = emptyMap(),
    val activePhoneBoardId: String? = null,
    val appPreferences: FfiAppPreferences = DemoFixtureFactory.defaultPreferences(),
    val highContrastEnabled: Boolean = false,
    val mediaPathCache: Map<String, String> = emptyMap(),
    val activeCompactTab: MobileRootTab = MobileRootTab.Chats,
    val showTabletActivityFeed: Boolean = false,
    val showTabletSpaces: Boolean = false,
    val showTabletSettingsDialog: Boolean = false,
    val showQuickSwitcher: Boolean = false,
    val inspectorMode: InspectorMode = InspectorMode.None,
    // Spaces Lens, Outline, Posts, Polls, Review Mode & Return Strip (WP-M7-1b)
    val spaces: List<FfiSpaceSummary> = emptyList(),
    val continueWorkingItems: List<FfiContinueWorkingItem> = emptyList(),
    val isLoadingSpaces: Boolean = false,
    val spacesError: String? = null,
    val activeSpaceLensId: String? = null,
    val activeSpaceDetail: FfiSpaceDetail? = null,
    val activeSpaceMembers: List<FfiSpaceMemberItem> = emptyList(),
    val activeSpaceScope: SpaceScope = SpaceScope.ALL,
    val activeSpaceStageId: String? = null,
    val spacePosts: List<FfiPostItem> = emptyList(),
    val spacePostsEndCursor: String? = null,
    val spacePostsHasMore: Boolean = false,
    val isLoadingSpaceLens: Boolean = false,
    val spaceLensError: String? = null,
    val showSpaceOutlineSheet: Boolean = false,
    val showSpaceWelcomeSheet: Boolean = false,
    val isJoiningSpace: Boolean = false,
    val activeSpacePost: FfiPostItem? = null,
    val reviewModeActive: Boolean = false,
    val reviewModeResponses: List<FfiPostItem> = emptyList(),
    val isLoadingResponses: Boolean = false,
    val activeResponseIndex: Int = 0,
    val pollDraftSelections: Map<String, Set<String>> = emptyMap(),
    val submittingPollPostIds: Set<String> = emptySet(),
    val spaceReturnTarget: SpaceReturnTarget? = null,
    // On-demand RoomInterest Discussion (Post Comments, Space Updates, Document Discussion)
    val activeDiscussion: ActiveDiscussionState? = null,
    val showPhoneDiscussionSheet: Boolean = false,
    val phoneDiscussionDetentIndex: Int = 1,
    // Actionable Activity Briefing & Queue Reader
    val activityQueueActive: Boolean = false,
    val activityQueueIndex: Int = 0,
    val respondedRequestIds: Set<String> = emptySet(),
    val respondingRequestIds: Set<String> = emptySet(),
    val activityPollsByPostId: Map<String, FfiPostItem> = emptyMap(),
    val completedActivityQueueIds: Set<String> = emptySet(),
    val expandedActivityGroupIds: Set<String> = emptySet(),
    // Calm Activity Briefing UX alignment (WP-M7-1e)
    val activitySearchQuery: String = "",
    val activityStillOpenExpandedOverride: Boolean? = null,
    val showActivityEarlierScreen: Boolean = false,
    val lastBriefingCaughtUpMs: Long? = null,
    // Tablet sidebar-only Switcher toggle & Space Working List / Review Mode UX state (WP-M7-1e)
    val showTabletSpacesSwitcher: Boolean = false,
    val spacesNeedsYouExpanded: Boolean = false,
    val expandedReviewParentPostIds: Set<String> = emptySet(),
    // Optional Tablet Docked Memo split view inside Space Workbench (WP-M7-1d / WP-M7-1e)
    val dockedSpaceMemoId: String? = null,
    val dockedSpaceMemoOwnerId: String? = null,
    // Spaces Phase 2: Drafts, Composer, Lifecycle, Reactions, Watch, Search, Apply, Forum & Live Updates (WP-M7-2b)
    val spacePostDrafts: List<FfiSpacePostDraft> = emptyList(),
    val postComposer: PostComposerState? = null,
    val postDeleteConfirmTarget: FfiPostItem? = null,
    val isMutatingPost: Boolean = false,
    val watchedRoomIds: Set<String> = emptySet(),
    val togglingWatchRoomIds: Set<String> = emptySet(),
    val alkemioSearch: AlkemioSearchState = AlkemioSearchState(),
    val spaceApplicationDialog: SpaceApplicationDialogState? = null,
    val platformForum: FfiForumView? = null,
    val isLoadingForum: Boolean = false,
    val showPlatformForum: Boolean = false,
    val activeForumCategoryId: String? = null,
    val liveUpdatedNoticeAtMs: Long? = null,
    // Isolated Collabora Office (WOPI) WebView & Native PDF Viewer overlays
    val activeWopiDocument: ActiveWopiDocumentState? = null,
    val activePdfDocument: ActivePdfDocumentState? = null,
    val activeCall: ActiveCallState? = null,
    val isCallChatVisible: Boolean = false,
    val callRoomTimeline: List<FfiTimelineItem> = emptyList(),
    val callRoomUnreadCount: Int = 0,
    val callChatComposerText: String = "",
    val isSendingCallChatMessage: Boolean = false,
    val incomingCall: IncomingCallRing? = null,
    val pendingExternalBrowserUrl: String? = null,
    val errorBanner: String? = null,
    val errorBannerOpenSettings: Boolean = false,
    val isDemoMode: Boolean = false,
) {
    val selectedRoom: FfiRoomSummary?
        get() = selectedRoomId?.let { id ->
            rooms.firstOrNull { it.id == id } ?: allNonArchivedRooms.firstOrNull { it.id == id }
        }

    val filteredAlkemioNotifications: List<FfiAlkemioNotificationItem>
        get() {
            val base = filterAlkemioNotifications(alkemioNotifications, activityFilter)
            val q = activitySearchQuery.trim()
            if (q.isEmpty()) return base
            return base.filter { n ->
                n.title.contains(q, ignoreCase = true) ||
                    n.body.contains(q, ignoreCase = true) ||
                    (n.actorName?.contains(q, ignoreCase = true) == true) ||
                    (n.targetSpaceName?.contains(q, ignoreCase = true) == true)
            }
        }

    // Cached per-snapshot briefing computation (avoids redundant FFI calls during recomposition, Opus #15)
    private val cachedUnfilteredBriefing: ActivityBriefingSections by lazy(LazyThreadSafetyMode.NONE) {
        classifyActivityBriefing(
            items = alkemioNotifications,
            respondedRequestIds = respondedRequestIds,
            completedQueueIds = completedActivityQueueIds,
            votedPollPostIds = activityPollsByPostId
                .filterValues { it.poll?.myVotes?.isNotEmpty() == true }
                .keys,
        )
    }

    private val cachedFilteredBriefing: ActivityBriefingSections by lazy(LazyThreadSafetyMode.NONE) {
        if (activityFilter == ActivityFeedFilter.All && activitySearchQuery.isBlank()) {
            cachedUnfilteredBriefing
        } else {
            classifyActivityBriefing(
                items = filteredAlkemioNotifications,
                respondedRequestIds = respondedRequestIds,
                completedQueueIds = completedActivityQueueIds,
                votedPollPostIds = activityPollsByPostId
                    .filterValues { it.poll?.myVotes?.isNotEmpty() == true }
                    .keys,
            )
        }
    }

    /**
     * Authoritative Activity badge count (§3.4): counts every `Needs you` item once across the
     * full unfiltered notification set (including items inside collapsed groups).
     */
    val activityBadgeCount: UInt
        get() = cachedUnfilteredBriefing.summary.needsYouBadgeCount

    val isActivityStillOpenExpanded: Boolean
        get() = activityStillOpenExpandedOverride ?: activityBriefing.summary.stillOpenExpandedByDefault

    val selectedNotification: FfiAlkemioNotificationItem?
        get() = selectedNotificationId?.let { id ->
            alkemioNotifications.firstOrNull { it.id == id }
        }

    val isSendingCurrentThread: Boolean
        get() = activeThreadRoot?.id?.let { it in sendingThreadRootIds } == true

    val callSurfaceMode: FfiCallSurfaceMode
        get() = CallContractHelpers.resolveCallSurface(
            hasActiveCall = activeCall != null,
            stageExpanded = activeCall?.stageExpanded == true,
        )

    val replyTarget: FfiTimelineItem?
        get() = (composerMode as? ComposerMode.Reply)?.target

    val visibleChatFolders: List<FfiChatFolderSummary>
        get() = chatFolders.filter { !it.folder.isHidden }.sortedBy { it.folder.position }

    val activeSpaceDrafts: List<FfiSpacePostDraft>
        get() {
            val sid = activeSpaceLensId ?: return emptyList()
            return spacePostDrafts.filter { it.spaceId == sid }
        }

    val activeForumCategory: FfiForumCategoryView?
        get() {
            val cats = platformForum?.categories?.filterNot { it.archived }.orEmpty()
            return activeForumCategoryId?.let { id -> cats.firstOrNull { it.id == id } } ?: cats.firstOrNull()
        }

    val activeForumPosts: List<FfiPostItem>
        get() = activeForumCategory?.posts.orEmpty()

    val pinnedSpaces: List<FfiSpaceSummary>
        get() = spaces.filter { it.isPinnedLocal }

    val activeSpaceSummary: FfiSpaceSummary?
        get() = activeSpaceLensId?.let { id ->
            activeSpaceDetail?.summary?.takeIf { it.id == id }
                ?: spaces.firstOrNull { it.id == id }
        }

    val filteredSpacePosts: List<FfiPostItem>
        get() = filterSpacePosts(spacePosts, activeSpaceScope, activeSpaceStageId)

    val activityBriefing: ActivityBriefingSections
        get() = cachedFilteredBriefing

    /**
     * Authoritative Rust invitation action (`acceptEvent` / `rejectEvent`), hiding Accept/Decline
     * only after the user has responded in this session. Zero client-side kind allowlists.
     */
    fun activeInvitationActionFor(item: FfiAlkemioNotificationItem): FfiInvitationAction? =
        item.invitationAction?.takeIf { it.requestId !in respondedRequestIds }

    /**
     * Queue Reader item anchored on `selectedNotificationId` (Opus B5): if the selected item is
     * still in `needsYouQueue`, returns it directly; if it just left `needsYouQueue` (voted/accepted),
     * returns `null` so `Next`/`Done` reconciles cleanly without skipping or double-acting.
     */
    val activeActivityQueueItem: FfiAlkemioNotificationItem?
        get() {
            if (!activityQueueActive) return null
            val queue = activityBriefing.needsYouQueue
            if (queue.isEmpty()) return null
            val selId = selectedNotificationId
            if (selId != null) {
                queue.firstOrNull { it.id == selId }?.let { return it }
            }
            return queue.getOrNull(activityQueueIndex)
        }

    /**
     * Current 1-based `(position, total)` for the Queue Reader header (`Needs you · k / n`).
     */
    val activeActivityQueueProgress: Pair<Int, Int>?
        get() {
            if (!activityQueueActive) return null
            val queue = activityBriefing.needsYouQueue
            if (queue.isEmpty()) return null
            val idx = selectedNotificationId?.let { id -> queue.indexOfFirst { it.id == id } } ?: -1
            val effectiveIdx = if (idx >= 0) idx else activityQueueIndex.coerceIn(0, queue.lastIndex)
            return (effectiveIdx + 1) to queue.size
        }

    /**
     * Returns `true` when tapping the single Queue Reader button should label `Done` and exit
     * (either on the last remaining item, or after resolving the last item so no subsequent item exists).
     */
    val isOnLastActivityQueueItem: Boolean
        get() {
            if (!activityQueueActive) return false
            val queue = activityBriefing.needsYouQueue
            if (queue.isEmpty()) return true
            val idx = selectedNotificationId?.let { id -> queue.indexOfFirst { it.id == id } } ?: -1
            return if (idx >= 0) {
                idx >= queue.lastIndex
            } else {
                activityQueueIndex >= queue.size
            }
        }

    val tabletSection: TabletPrimarySection
        get() = when {
            showTabletActivityFeed -> TabletPrimarySection.Activity
            showTabletSpaces -> TabletPrimarySection.Spaces
            else -> TabletPrimarySection.Chats
        }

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
 * Extracts the canonical lowercase Alkemio actor UUID / localpart from a LiveKit call identity
 * such as `@550e8400-e29b-41d4-a716-446655440000:alkem.io:DEV1` or `550e8400-...`.
 */
fun extractActorIdFromCallIdentity(identity: String): String =
    identity.trim().removePrefix("@").substringBefore(":").lowercase()

internal fun needsCallDisplayNameResolution(
    displayName: String,
    participantId: String,
    actorId: String,
): Boolean {
    val trimmed = displayName.trim()
    if (trimmed.isEmpty()) return true
    if (trimmed.equals("Unknown person", ignoreCase = true) ||
        trimmed.equals("Participant", ignoreCase = true)
    ) {
        return true
    }
    if (trimmed.startsWith("@")) return true
    if (trimmed.equals(participantId.trim(), ignoreCase = true)) return true
    if (actorId.isNotEmpty() && trimmed.equals(actorId, ignoreCase = true)) return true
    return false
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
 * Checks whether [token] (e.g. `"@Ann"` or `"@everyone"`) appears in [text] at clean mention
 * boundaries so `"@Ann"` never matches `"@Anna"` or `"mail@ann.example"`.
 */
fun containsMentionToken(text: String, token: String): Boolean {
    if (token.isEmpty()) return false
    var fromIndex = 0
    while (fromIndex <= text.length - token.length) {
        val idx = text.indexOf(token, startIndex = fromIndex, ignoreCase = true)
        if (idx < 0) return false
        val beforeOk = idx == 0 || text[idx - 1].isWhitespace()
        val endIdx = idx + token.length
        val afterOk = endIdx == text.length || (!text[endIdx].isLetterOrDigit() && text[endIdx] != '_')
        if (beforeOk && afterOk) return true
        fromIndex = idx + 1
    }
    return false
}

/**
 * Extracts plain display text from `displayRichBlocks` (which strips redundant leading quote
 * lines when `replyQuoteExcerpt` is shown), falling back to `bodyPlain`.
 */
fun FfiTimelineItem.displayBodyPlain(): String {
    if (isRedacted) return "Message deleted"
    val blocks = displayRichBlocks
    if (blocks.isEmpty()) return bodyPlain
    val rendered = blocks.mapNotNull { block ->
        when (block) {
            is FfiRichBlock.Paragraph -> plainTextFromSpans(block.spans)
            is FfiRichBlock.Quote -> plainTextFromSpans(block.spans)
            is FfiRichBlock.CodeBlock -> block.code
            is FfiRichBlock.BulletList -> block.items.joinToString("\n") { "• ${plainTextFromSpans(it)}" }
            is FfiRichBlock.OrderedList -> block.items.mapIndexed { idx, spans ->
                "${block.start.toInt() + idx}. ${plainTextFromSpans(spans)}"
            }.joinToString("\n")
        }.takeIf { it.isNotEmpty() }
    }.joinToString("\n")
    return rendered.ifBlank { bodyPlain }
}

private fun plainTextFromSpans(spans: List<FfiInlineSpan>): String = buildString {
    for (span in spans) {
        when (span) {
            is FfiInlineSpan.Text -> append(span.text)
            is FfiInlineSpan.Bold -> append(span.text)
            is FfiInlineSpan.Italic -> append(span.text)
            is FfiInlineSpan.Underline -> append(span.text)
            is FfiInlineSpan.Strikethrough -> append(span.text)
            is FfiInlineSpan.Code -> append(span.code)
            is FfiInlineSpan.Spoiler -> append(span.text)
            is FfiInlineSpan.Link -> append(span.label)
            is FfiInlineSpan.StyledLink -> append(span.label)
        }
    }
}

/**
 * Extracts a trailing `@mention` query from composer text (e.g. `"Hey @sof"` -> `"sof"`),
 * or `null` if the cursor is not in a mention token.
 */
fun extractTrailingMentionQuery(text: String): Pair<Int, String>? {
    val atIdx = text.lastIndexOf('@')
    if (atIdx < 0) return null
    if (atIdx > 0 && !text[atIdx - 1].isWhitespace()) return null
    val tail = text.substring(atIdx + 1)
    if (tail.contains('\n') || tail.length > 32) return null
    return atIdx to tail
}

/**
 * Unified reactive state store (`ViewModel` + `StateFlow`) wrapping Rust `AlkemioClient`.
 */
class AlkemioStore(
    private val dataDir: String,
    private val secureStore: FfiSecureStore,
    private val oauthAuthorizer: OAuthAuthorizer,
    private val localPrefs: LocalPreferencesStore,
    private val clientFactory: AlkemioClientFactory = RealAlkemioClientGateway.DefaultFactory,
    private val callTransport: CallTransport = NoopCallTransport(),
    private val callServiceController: CallServiceController = NoopCallServiceController,
    private val pushTokenRegistrar: PushTokenRegistrar = PushTokenRegistrar(localPrefs),
    private val ioDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val appShutdownScope: CoroutineScope = CoroutineScope(SupervisorJob() + ioDispatcher),
    demoScene: String? = null,
    demoAppearance: FfiAppearancePreference? = null,
    demoImagePath: String? = null,
    demoPdfPath: String? = null,
) : ViewModel() {

    private val initialConfig = localPrefs.loadConnectionConfig()
    private val initialFolderId = localPrefs.loadLastSelectedFolderId() ?: "all"
    private val initialHighContrast = localPrefs.loadHighContrast()

    private val _uiState = MutableStateFlow(
        if (demoScene != null) {
            DemoFixtureFactory.buildDemoState(demoScene, demoAppearance, demoImagePath, demoPdfPath).copy(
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

    // Single-flight coalesced refresh guards (prevent starvation under busy Sliding Sync bursts)
    private val refreshLock = Any()
    private var roomsRefreshInFlight = false
    private var roomsRefreshDirty = false
    private var foldersRefreshInFlight = false
    private var foldersRefreshDirty = false
    private var timelineRefreshInFlight = false
    private var timelineRefreshDirtyRoomId: String? = null

    private val clientLock = Any()
    private var client: AlkemioClientGateway? = null
    private var subscription: EventSubscriptionHandle? = null
    private var signInJob: Job? = null
    private var roomSearchJob: Job? = null
    private var quickSwitcherJob: Job? = null
    private var directorySearchJob: Job? = null
    private var jumpLoadJob: Job? = null
    private var callJoinJob: Job? = null
    private var notificationDwellJob: Job? = null
    internal var notificationDwellDelayMs: Long = DEFAULT_NOTIFICATION_DWELL_MS
    private val callAttemptSeq = AtomicLong(0L)
    private var activeScreenSharePresenterId: String? = null
    private var preShareCallLayoutMode: FfiCallLayoutMode? = null
    private var callRoomTimelineRefreshJob: Job? = null
    private val seenCallRoomMessageIds = mutableSetOf<String>()
    private var hasCallRoomTimelineBaseline: Boolean = false
    private var maxSeenCallTimestampMs: Long = Long.MIN_VALUE
    private var pendingAttachRoomId: String? = null
    private var pendingDeepLinkRoomId: String? = null
    private var pendingDeepLinkUrl: String? = null
    @Volatile
    private var activeTimelineLimit: UInt = DEFAULT_TIMELINE_LIMIT
    private val roomSearchSeq = AtomicLong(0L)
    private val quickSwitcherSeq = AtomicLong(0L)
    private val directorySearchSeq = AtomicLong(0L)
    private val inFlightMedia = mutableSetOf<String>()
    private val fullSizeMediaLoaded = mutableSetOf<String>()
    private val inFlightUrlPreviews = mutableSetOf<String>()
    private var isAppForeground: Boolean = true
    private var isTimelineAtBottom: Boolean = true
    private var readMarkerJob: Job? = null
    private var inFlightReadMarkerKey: Pair<String, String>? = null
    private var lastSentReadMarkerKey: Pair<String, String>? = null
    private var suppressedAutoReadKey: Pair<String, String>? = null
    private var threadRefreshJob: Job? = null
    private var presenceRefreshJob: Job? = null
    private val lastMarkedThreadReadByKey = mutableMapOf<String, String>()
    private val inFlightThreadReadKeys = mutableSetOf<String>()
    private val threadReadMarkerJobs = mutableMapOf<String, Job>()

    private val callRoomMembersByRoomId = java.util.concurrent.ConcurrentHashMap<String, List<FfiRoomMember>>()
    private val callMemberFetchInFlight = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val demoTimelines = mutableMapOf<String, MutableList<FfiTimelineItem>>()
    private val demoThreads = mutableMapOf<String, MutableList<FfiTimelineItem>>()

    // Spaces Lens, Named RoomInterest Slots, PDF & Collabora WOPI lifecycle guards (WP-M7-1c)
    private data class DesiredRoomInterestSlot(
        val gateway: AlkemioClientGateway,
        val roomId: String,
        val kind: FfiRoomKind,
        val epoch: Long,
        val seq: Long,
    )

    private val roomInterestLock = Any()
    private val roomInterestMutex = Mutex()
    private val desiredRoomInterestSlots = mutableMapOf<String, DesiredRoomInterestSlot>()
    private val appliedRoomInterestSlots = mutableMapOf<String, DesiredRoomInterestSlot>()
    private val roomInterestSeq = AtomicLong(0L)
    private var roomInterestJob: Job? = null
    private var spaceLoadJob: Job? = null
    private var spacePostsJob: Job? = null
    private var postResponsesJob: Job? = null
    private var spaceMembersJob: Job? = null
    private val wopiSeq = AtomicLong(0L)
    private var wopiRefreshJob: Job? = null
    internal var wopiRefreshDelayOverrideMs: Long? = null
    internal var wopiRetryDelayOverrideMs: Long? = null
    private val pdfSeq = AtomicLong(0L)
    private var pdfLoadJob: Job? = null
    private val memoHoldersLock = Any()
    private val memoSurfaceHolders = mutableMapOf<String, MutableSet<String>>()

    init {
        if (demoScene != null) {
            bootstrapped.set(true)
            for (room in DemoFixtureFactory.rooms()) {
                demoTimelines[room.id] = DemoFixtureFactory.timeline(room.id).toMutableList()
            }
            demoThreads["demo-m2"] = DemoFixtureFactory.threadReplies("room-design", "demo-m2").toMutableList()
        }
        viewModelScope.launch {
            callTransport.events.collect { event ->
                handleCallTransportEvent(event)
            }
        }
    }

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
                withContext(ioDispatcher) { gw.completeLogin(callback.code, callback.state) }
                if (sessionEpoch.get() != epoch) return@launch

                onSignedInTransition(gw, epoch)
            } catch (e: CancellationException) {
                if (sessionEpoch.get() == epoch) {
                    _uiState.update { it.copy(sessionState = SessionState.SignedOut, canCancelSignIn = false) }
                }
            } catch (e: OAuthError.Cancelled) {
                if (sessionEpoch.get() == epoch) {
                    _uiState.update {
                        it.copy(sessionState = SessionState.SignedOut, canCancelSignIn = false, errorBanner = null)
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
            it.copy(sessionState = SessionState.SignedOut, canCancelSignIn = false, errorBanner = null)
        }
    }

    fun enterDemoMode(scene: String = "phone-chats") {
        signInJob?.cancel()
        sessionEpoch.incrementAndGet()
        for (room in DemoFixtureFactory.rooms()) {
            demoTimelines[room.id] = DemoFixtureFactory.timeline(room.id).toMutableList()
        }
        demoThreads["demo-m2"] = DemoFixtureFactory.threadReplies("room-design", "demo-m2").toMutableList()
        val demoState = DemoFixtureFactory.buildDemoState(scene).copy(
            highContrastEnabled = _uiState.value.highContrastEnabled,
        )
        _uiState.value = demoState
    }

    fun signOut() {
        callAttemptSeq.incrementAndGet()
        callJoinJob?.cancel()
        callJoinJob = null
        readMarkerJob?.cancel()
        readMarkerJob = null
        inFlightReadMarkerKey = null
        lastSentReadMarkerKey = null
        suppressedAutoReadKey = null
        threadRefreshJob?.cancel()
        threadRefreshJob = null
        presenceRefreshJob?.cancel()
        presenceRefreshJob = null
        cancelInFlightThreadReadMarkers(clearLastMarked = true)
        synchronized(inFlightMedia) {
            inFlightMedia.clear()
            fullSizeMediaLoaded.clear()
        }
        isTimelineAtBottom = true
        notificationDwellJob?.cancel()
        notificationDwellJob = null
        clearCallInternalTracking()
        pendingAttachRoomId = null
        pendingDeepLinkRoomId = null
        pendingDeepLinkUrl = null
        val activeCallSnapshot = _uiState.value.activeCall
        callServiceController.stopCallService()
        pushTokenRegistrar.clearCachedRegistration()
        cancelSpacesAndWopiJobs()
        clearEphemeralWopiBrowserStorage()
        clearTrackedRoomInterestSlots()

        if (_uiState.value.isDemoMode) {
            _uiState.value = AlkemioUiState(
                sessionState = SessionState.SignedOut,
                connectionConfig = localPrefs.loadConnectionConfig(),
                selectedFolderId = "all",
                highContrastEnabled = _uiState.value.highContrastEnabled,
            )
            return
        }

        viewModelScope.launch {
            runCatching { callTransport.disconnect() }
            val (activeClient, activeSub) = synchronized(clientLock) {
                sessionEpoch.incrementAndGet()
                val pair = client to subscription
                client = null
                subscription = null
                pair
            }
            val activeDocSub = documentEventsSub
            documentEventsSub = null
            val activeSpaceLiveSub = spaceLiveEventsSub
            spaceLiveEventsSub = null
            val activeMemos = openMemoSessions.values.toList()
            openMemoSessions.clear()
            memoOpenTokens.clear()
            memoCommandMutexes.clear()
            memoEditSeqCounters.clear()
            synchronized(memoHoldersLock) { memoSurfaceHolders.clear() }
            val activeBoards = openBoardSessions.values.toList()
            openBoardSessions.clear()
            boardOpenTokens.clear()
            boardPullMutexes.clear()
            boardMutationQueues.values.forEach { it.close() }
            boardMutationQueues.clear()
            boardMutationWorkers.values.forEach { it.cancel() }
            boardMutationWorkers.clear()
            boardViewportJobs.values.forEach { it.cancel() }
            boardViewportJobs.clear()
            boardInFlightAssets.clear()
            callRoomMembersByRoomId.clear()
            callMemberFetchInFlight.clear()
            withContext(ioDispatcher) {
                roomInterestMutex.withLock {
                    synchronized(roomInterestLock) { desiredRoomInterestSlots.clear() }
                    appliedRoomInterestSlots.clear()
                    runCatching { activeClient?.clearAllRoomInterestSlots() }
                }
                if (activeCallSnapshot?.joinToken != null) {
                    runCatching {
                        activeClient?.leaveCallAttempt(activeCallSnapshot.roomId, activeCallSnapshot.joinToken)
                    }
                }
                activeMemos.forEach { memo ->
                    runCatching { memo.persist() }
                    runCatching { memo.closeWindow() }
                }
                activeBoards.forEach { board ->
                    runCatching { board.closeWindow() }
                }
                runCatching { activeDocSub?.cancel() }
                runCatching { activeSpaceLiveSub?.cancel() }
                runCatching { activeClient?.setLiveContext(FfiSpaceLiveContext(null, null, null)) }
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
        callAttemptSeq.incrementAndGet()
        callJoinJob?.cancel()
        callServiceController.stopCallService()
        runCatching { callTransport.disconnect() }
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
        storeCleared.set(true)
        ActiveAlkemioStoreHolder.clearIfSame(this)
        callAttemptSeq.incrementAndGet()
        callJoinJob?.cancel()
        readMarkerJob?.cancel()
        readMarkerJob = null
        inFlightReadMarkerKey = null
        lastSentReadMarkerKey = null
        suppressedAutoReadKey = null
        threadRefreshJob?.cancel()
        threadRefreshJob = null
        presenceRefreshJob?.cancel()
        presenceRefreshJob = null
        cancelInFlightThreadReadMarkers(clearLastMarked = true)
        synchronized(inFlightMedia) {
            inFlightMedia.clear()
            fullSizeMediaLoaded.clear()
        }
        isTimelineAtBottom = true
        clearCallInternalTracking()
        pendingAttachRoomId = null
        notificationDwellJob?.cancel()
        cancelSpacesAndWopiJobs()
        clearTrackedRoomInterestSlots()
        callServiceController.stopCallService()
        val (activeClient, activeSub) = synchronized(clientLock) {
            sessionEpoch.incrementAndGet()
            val pair = client to subscription
            client = null
            subscription = null
            pair
        }
        val activeDocSub = documentEventsSub
        documentEventsSub = null
        val activeSpaceLiveSub = spaceLiveEventsSub
        spaceLiveEventsSub = null
        val activeMemos = openMemoSessions.values.toList()
        openMemoSessions.clear()
        memoOpenTokens.clear()
        memoCommandMutexes.clear()
        synchronized(memoHoldersLock) { memoSurfaceHolders.clear() }
        val activeBoards = openBoardSessions.values.toList()
        openBoardSessions.clear()
        boardOpenTokens.clear()
        boardPullMutexes.clear()
        boardMutationQueues.values.forEach { it.close() }
        boardMutationQueues.clear()
        boardMutationWorkers.values.forEach { it.cancel() }
        boardMutationWorkers.clear()
        boardViewportJobs.values.forEach { it.cancel() }
        boardViewportJobs.clear()
        boardInFlightAssets.clear()
        appShutdownScope.launch(ioDispatcher) {
            runCatching { callTransport.disconnect() }
            roomInterestMutex.withLock {
                synchronized(roomInterestLock) { desiredRoomInterestSlots.clear() }
                appliedRoomInterestSlots.clear()
                runCatching { activeClient?.clearAllRoomInterestSlots() }
            }
            activeMemos.forEach { memo ->
                runCatching { memo.persist() }
                runCatching { memo.closeWindow() }
            }
            activeBoards.forEach { board ->
                runCatching { board.closeWindow() }
            }
            runCatching { activeDocSub?.cancel() }
            runCatching { activeSpaceLiveSub?.cancel() }
            if (activeClient != null) {
                runCatching { activeClient.setLiveContext(FfiSpaceLiveContext(null, null, null)) }
                runCatching { activeSub?.cancel() }
                runCatching { activeClient.shutdown(5000UL) }
                runCatching { activeClient.close() }
            }
        }
    }

    // MARK: - Navigation & Sheets

    private val isExperimentalSpacesEnabled: Boolean
        get() = _uiState.value.appPreferences.experimentalSpacesEnabled

    fun selectCompactTab(tab: MobileRootTab) {
        if (tab == MobileRootTab.Spaces && !isExperimentalSpacesEnabled) return
        val prevTab = _uiState.value.activeCompactTab
        if (tab != MobileRootTab.Activity) {
            notificationDwellJob?.cancel()
            notificationDwellJob = null
        }
        if (tab != MobileRootTab.Spaces && _uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        // Phone Spaces tab keeps its back stack; reselecting active Spaces tab reveals the Switcher (§3.1 #3).
        if (prevTab == MobileRootTab.Spaces && tab == MobileRootTab.Spaces && _uiState.value.activeSpaceLensId != null) {
            clearSpaceLens()
            return
        }
        if (prevTab != tab && _uiState.value.activeDiscussion != null) {
            releaseActiveRoomInterestAsync()
            _uiState.update {
                it.copy(
                    activeCompactTab = tab,
                    showActivityEarlierScreen = if (tab != MobileRootTab.Activity) false else it.showActivityEarlierScreen,
                    activityQueueActive = if (tab != MobileRootTab.Activity) false else it.activityQueueActive,
                    activeDiscussion = null,
                    showPhoneDiscussionSheet = false,
                )
            }
        } else {
            _uiState.update {
                it.copy(
                    activeCompactTab = tab,
                    showActivityEarlierScreen = if (tab != MobileRootTab.Activity) false else it.showActivityEarlierScreen,
                    activityQueueActive = if (tab != MobileRootTab.Activity) false else it.activityQueueActive,
                )
            }
        }
        if (tab == MobileRootTab.Chats) {
            maybeMarkSelectedRoomRead()
            maybeMarkOpenThreadRead()
            syncLiveContext(clearOutsideSpaces = true)
        } else if (tab == MobileRootTab.Spaces) {
            if (_uiState.value.spaces.isEmpty() && !_uiState.value.isLoadingSpaces) {
                loadSpaces(refreshRemote = true)
            }
            maybeReopenSpaceUpdatesScope()
            syncLiveContext()
        } else if (tab == MobileRootTab.Activity) {
            if (_uiState.value.alkemioNotifications.isEmpty() && !_uiState.value.isLoadingAlkemioNotifications) {
                loadAlkemioNotifications(reset = true)
            }
            syncLiveContext(clearOutsideSpaces = true)
        } else if (tab == MobileRootTab.Settings) {
            if (_uiState.value.accountPrivacySettings == null) {
                loadAccountPrivacySettings()
            }
            syncLiveContext(clearOutsideSpaces = true)
        }
    }

    fun selectTabletSection(section: TabletPrimarySection) {
        if (section == TabletPrimarySection.Spaces && !isExperimentalSpacesEnabled) return
        val prevSection = _uiState.value.tabletSection
        if (section != TabletPrimarySection.Activity) {
            notificationDwellJob?.cancel()
            notificationDwellJob = null
        }
        if (section != TabletPrimarySection.Spaces && _uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        // Tablet Spaces rail (§3.2):
        // - Cold launch (no active Space): opens Switcher.
        // - From Chats/Activity with active Space: restores that Space (Switcher hidden).
        // - Already on Spaces with active Space: toggles sidebar-only Switcher keeping current item open!
        val nextShowTabletSwitcher = when {
            section != TabletPrimarySection.Spaces -> false
            _uiState.value.activeSpaceLensId == null -> true
            prevSection == TabletPrimarySection.Spaces -> !_uiState.value.showTabletSpacesSwitcher
            else -> false
        }
        if (prevSection != section && _uiState.value.activeDiscussion != null) {
            releaseActiveRoomInterestAsync()
            _uiState.update {
                it.copy(
                    showTabletActivityFeed = section == TabletPrimarySection.Activity,
                    showTabletSpaces = section == TabletPrimarySection.Spaces,
                    showTabletSpacesSwitcher = nextShowTabletSwitcher,
                    showActivityEarlierScreen = if (section != TabletPrimarySection.Activity) false else it.showActivityEarlierScreen,
                    activityQueueActive = if (section != TabletPrimarySection.Activity) false else it.activityQueueActive,
                    activeDiscussion = null,
                    showPhoneDiscussionSheet = false,
                )
            }
        } else {
            _uiState.update {
                it.copy(
                    showTabletActivityFeed = section == TabletPrimarySection.Activity,
                    showTabletSpaces = section == TabletPrimarySection.Spaces,
                    showTabletSpacesSwitcher = nextShowTabletSwitcher,
                    showActivityEarlierScreen = if (section != TabletPrimarySection.Activity) false else it.showActivityEarlierScreen,
                    activityQueueActive = if (section != TabletPrimarySection.Activity) false else it.activityQueueActive,
                )
            }
        }
        when (section) {
            TabletPrimarySection.Chats -> {
                maybeMarkSelectedRoomRead()
                maybeMarkOpenThreadRead()
                syncLiveContext(clearOutsideSpaces = true)
            }
            TabletPrimarySection.Spaces -> {
                if (_uiState.value.spaces.isEmpty() && !_uiState.value.isLoadingSpaces) {
                    loadSpaces(refreshRemote = true)
                }
                maybeReopenSpaceUpdatesScope()
                syncLiveContext()
            }
            TabletPrimarySection.Activity -> {
                if (_uiState.value.alkemioNotifications.isEmpty() &&
                    !_uiState.value.isLoadingAlkemioNotifications
                ) {
                    loadAlkemioNotifications(reset = true)
                }
                syncLiveContext(clearOutsideSpaces = true)
            }
        }
    }

    fun setTabletActivityFeedVisible(visible: Boolean) {
        if (visible) {
            selectTabletSection(TabletPrimarySection.Activity)
        } else {
            selectTabletSection(TabletPrimarySection.Chats)
        }
    }

    fun setTabletSpacesVisible(visible: Boolean) {
        if (visible) {
            selectTabletSection(TabletPrimarySection.Spaces)
        } else {
            selectTabletSection(TabletPrimarySection.Chats)
        }
    }

    fun setTabletSettingsVisible(visible: Boolean) {
        _uiState.update { it.copy(showTabletSettingsDialog = visible) }
        if (visible && _uiState.value.accountPrivacySettings == null) {
            loadAccountPrivacySettings()
        }
    }

    fun setQuickSwitcherVisible(visible: Boolean) {
        _uiState.update { it.copy(showQuickSwitcher = visible) }
        if (visible) {
            searchQuickSwitcher("")
        }
    }

    fun setNewChatSheetVisible(visible: Boolean) {
        _uiState.update { it.copy(showNewChatSheet = visible) }
        if (visible) {
            searchDirectoryUsers("")
        }
    }

    fun setProfileEditorVisible(visible: Boolean) {
        _uiState.update { it.copy(showProfileEditorSheet = visible) }
    }

    fun setFolderEditorTarget(target: FolderEditorTarget?) {
        _uiState.update { it.copy(folderEditorTarget = target) }
    }

    fun setForwardingMessage(item: FfiTimelineItem?) {
        _uiState.update { it.copy(forwardingMessage = item) }
    }

    fun setInspectorMode(mode: InspectorMode) {
        val prevState = _uiState.value
        val leavingThread = prevState.inspectorMode is InspectorMode.Thread && mode !is InspectorMode.Thread
        if (leavingThread) {
            threadRefreshJob?.cancel()
            threadRefreshJob = null
            prevState.activeThreadRoot?.let { root ->
                clearThreadReadTrackingFor(root.roomId, root.id)
            }
        }
        _uiState.update {
            if (leavingThread) {
                it.copy(
                    inspectorMode = mode,
                    activeThreadRoot = null,
                    threadReplies = emptyList(),
                    threadComposerText = "",
                    isLoadingThread = false,
                )
            } else {
                it.copy(inspectorMode = mode)
            }
        }
        val roomId = _uiState.value.selectedRoomId ?: return
        if (mode is InspectorMode.RoomInfo) {
            loadRoomInspectorData(roomId)
            val room = _uiState.value.selectedRoom
            val peerId = room?.directPeerId
            val myId = _uiState.value.myProfile?.id
            if (room != null &&
                room.kind == FfiRoomKind.DIRECT &&
                !room.isVirtualContributor &&
                !peerId.isNullOrBlank() &&
                peerId != myId
            ) {
                refreshActorPresence(peerId)
            }
        }
    }

    fun toggleInspector(mode: InspectorMode) {
        val next = if (_uiState.value.inspectorMode == mode) InspectorMode.None else mode
        setInspectorMode(next)
    }

    fun updateChatListSearch(query: String) {
        _uiState.update { it.copy(chatListSearchQuery = query) }
    }

    // MARK: - Folders (Select, Reorder, Create, Edit, Delete)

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

    fun createChatFolder(title: String, iconEmoji: String?, roomIds: List<String>) {
        val cleanTitle = title.trim()
        if (cleanTitle.isEmpty()) return
        if (_uiState.value.isDemoMode) {
            val newId = "folder-${UUID.randomUUID().toString().take(6)}"
            val nextPos = _uiState.value.chatFolders.size.toUInt()
            val newSummary = FfiChatFolderSummary(
                folder = FfiChatFolder(newId, FfiChatFolderKind.CUSTOM, cleanTitle, iconEmoji?.takeIf { it.isNotBlank() }, nextPos, false, true),
                chatCount = roomIds.size.toUInt(),
                unreadChatCount = 0u,
                mutedUnreadChatCount = 0u,
                mentionCount = 0u,
            )
            _uiState.update { state ->
                val updatedRooms = state.allNonArchivedRooms.map { r ->
                    if (roomIds.contains(r.id)) r.copy(folderIds = (r.folderIds + newId).distinct()) else r
                }
                state.copy(
                    chatFolders = state.chatFolders + newSummary,
                    allNonArchivedRooms = updatedRooms,
                    folderEditorTarget = null,
                )
            }
            applyDemoFolderFilter(_uiState.value.selectedFolderId)
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) {
                    gw.createChatFolder(cleanTitle, iconEmoji?.takeIf { it.isNotBlank() }, roomIds)
                }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
            _uiState.update { it.copy(folderEditorTarget = null) }
            refreshFoldersFromCache()
            refreshRoomsFromCache()
        }
    }

    fun updateChatFolder(
        folderId: String,
        title: String,
        iconEmoji: String?,
        isHidden: Boolean,
        showsUnreadCount: Boolean,
        includedRoomIds: Set<String>,
    ) {
        val cleanTitle = title.trim()
        if (_uiState.value.isDemoMode) {
            _uiState.update { state ->
                val updatedFolders = state.chatFolders.map { s ->
                    if (s.folder.id == folderId) {
                        s.copy(
                            folder = s.folder.copy(
                                title = cleanTitle.ifEmpty { s.folder.title },
                                iconEmoji = iconEmoji?.takeIf { it.isNotBlank() },
                                isHidden = isHidden,
                                showsUnreadCount = showsUnreadCount,
                            ),
                            chatCount = includedRoomIds.size.toUInt(),
                        )
                    } else {
                        s
                    }
                }
                val updatedRooms = state.allNonArchivedRooms.map { r ->
                    val hasFolder = includedRoomIds.contains(r.id)
                    val nextIds = if (hasFolder) (r.folderIds + folderId).distinct() else r.folderIds.filter { it != folderId }
                    r.copy(folderIds = nextIds)
                }
                state.copy(
                    chatFolders = updatedFolders,
                    allNonArchivedRooms = updatedRooms,
                    folderEditorTarget = null,
                )
            }
            applyDemoFolderFilter(_uiState.value.selectedFolderId)
            return
        }
        val gw = currentClient() ?: return
        val prevRooms = _uiState.value.allNonArchivedRooms
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) {
                    val emojiClean = iconEmoji?.trim()?.takeIf { it.isNotEmpty() }
                    gw.updateChatFolder(
                        folderId = folderId,
                        title = cleanTitle.takeIf { it.isNotEmpty() },
                        iconEmoji = emojiClean,
                        clearIcon = emojiClean == null,
                        isHidden = isHidden,
                        showsUnreadCount = showsUnreadCount,
                    )
                    for (room in prevRooms) {
                        val wasIn = room.folderIds.contains(folderId)
                        val shouldBeIn = includedRoomIds.contains(room.id)
                        if (wasIn != shouldBeIn) {
                            gw.setChatFolderMembership(folderId, room.id, shouldBeIn)
                        }
                    }
                }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
            _uiState.update { it.copy(folderEditorTarget = null) }
            refreshFoldersFromCache()
            refreshRoomsFromCache()
        }
    }

    fun deleteChatFolder(folderId: String) {
        if (_uiState.value.isDemoMode) {
            _uiState.update { state ->
                state.copy(
                    chatFolders = state.chatFolders.filter { it.folder.id != folderId },
                    selectedFolderId = if (state.selectedFolderId == folderId) "all" else state.selectedFolderId,
                    folderEditorTarget = null,
                )
            }
            applyDemoFolderFilter(_uiState.value.selectedFolderId)
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.deleteChatFolder(folderId) } }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
            _uiState.update { state ->
                state.copy(
                    selectedFolderId = if (state.selectedFolderId == folderId) "all" else state.selectedFolderId,
                    folderEditorTarget = null,
                )
            }
            refreshFoldersFromCache()
            refreshRoomsFromCache()
        }
    }

    // MARK: - Room Selection, Inspector & Actions

    fun selectRoom(roomId: String) {
        notificationDwellJob?.cancel()
        notificationDwellJob = null
        val currentState = _uiState.value
        val previousRoomId = currentState.selectedRoomId
        if (previousRoomId != null && previousRoomId != roomId && currentState.composerText.isNotBlank()) {
            saveDraft(previousRoomId, currentState.composerText, currentState.replyTarget?.id)
        }
        val discardedAttachments = if (previousRoomId != roomId && !currentState.isDemoMode) {
            currentState.stagedAttachments
        } else {
            emptyList()
        }
        if (previousRoomId != roomId) {
            roomSearchJob?.cancel()
            jumpLoadJob?.cancel()
            readMarkerJob?.cancel()
            readMarkerJob = null
            inFlightReadMarkerKey = null
            lastSentReadMarkerKey = null
            suppressedAutoReadKey = null
            threadRefreshJob?.cancel()
            threadRefreshJob = null
            cancelInFlightThreadReadMarkers(clearLastMarked = true)
            isTimelineAtBottom = true
            activeTimelineLimit = DEFAULT_TIMELINE_LIMIT
            roomSearchSeq.incrementAndGet()
        } else {
            // Re-selecting the same room clears any prior manual "Mark Unread" suppression
            lastSentReadMarkerKey = null
            suppressedAutoReadKey = null
            currentState.activeThreadRoot?.let { prevRoot ->
                threadRefreshJob?.cancel()
                threadRefreshJob = null
                clearThreadReadTrackingFor(prevRoot.roomId, prevRoot.id)
            }
        }

        if (currentState.activeDiscussion != null) {
            releaseActiveRoomInterestAsync()
        }
        val targetRoom = currentState.rooms.firstOrNull { it.id == roomId }
            ?: currentState.allNonArchivedRooms.firstOrNull { it.id == roomId }

        _uiState.update {
            val nextInspector = when (it.inspectorMode) {
                is InspectorMode.Thread, InspectorMode.Search -> InspectorMode.None
                else -> it.inspectorMode
            }
            it.copy(
                selectedRoomId = roomId,
                activeCompactTab = MobileRootTab.Chats,
                showTabletActivityFeed = false,
                showTabletSpaces = false,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                activeWopiDocument = it.activeWopiDocument?.copy(showDiscussion = false),
                activePdfDocument = it.activePdfDocument?.copy(showDiscussion = false),
                composerText = targetRoom?.draftText.orEmpty(),
                pendingMentions = emptyList(),
                composerMode = ComposerMode.Normal,
                stagedAttachments = emptyList(),
                isRecordingVoiceNote = false,
                inspectorMode = nextInspector,
                activeThreadRoot = null,
                threadReplies = emptyList(),
                threadComposerText = "",
                isLoadingThread = false,
                roomSearchQuery = "",
                roomSearchHits = emptyList(),
                isSearchingRoom = false,
                highlightedMessageId = null,
                jumpToMessageId = null,
                isJumpingToMessage = false,
                errorBanner = null,
            )
        }
        if (discardedAttachments.isNotEmpty()) {
            viewModelScope.launch(ioDispatcher) {
                discardedAttachments.forEach { MediaFileHelper.deleteTempUploadFileIfOwned(it.localPath) }
            }
        }

        if (_uiState.value.isDemoMode) {
            val items = demoTimelines[roomId]?.toList() ?: DemoFixtureFactory.timeline(roomId)
            _uiState.update {
                it.copy(
                    timeline = items,
                    roomMembers = DemoFixtureFactory.roomMembers(),
                    sharedContentCounts = DemoFixtureFactory.sharedContentCounts(),
                    sharedMediaItems = DemoFixtureFactory.sharedContent(roomId, FfiSharedContentKind.MEDIA),
                    sharedFileItems = DemoFixtureFactory.sharedContent(roomId, FfiSharedContentKind.FILES),
                    sharedLinkItems = DemoFixtureFactory.sharedContent(roomId, FfiSharedContentKind.LINKS),
                )
            }
            markDemoRoomRead(roomId)
            return
        }

        refreshTimelineFromCache(roomId)
        loadRoomInspectorData(roomId)
        viewModelScope.launch {
            val gw = currentClient() ?: return@launch
            val epoch = sessionEpoch.get()
            try {
                _uiState.update { it.copy(isLoadingHistory = true) }
                withContext(ioDispatcher) { gw.fetchRoomHistory(roomId, null, 50u) }
                if (sessionEpoch.get() == epoch && _uiState.value.selectedRoomId == roomId) {
                    val items = withContext(ioDispatcher) {
                        runCatching { gw.cachedTimeline(roomId, null, activeTimelineLimit) }.getOrDefault(emptyList())
                    }
                    if (sessionEpoch.get() == epoch && _uiState.value.selectedRoomId == roomId) {
                        _uiState.update { it.copy(timeline = items) }
                        maybeMarkSelectedRoomRead()
                    }
                }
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
        val discardedAttachments = if (!state.isDemoMode) state.stagedAttachments else emptyList()
        roomSearchJob?.cancel()
        jumpLoadJob?.cancel()
        readMarkerJob?.cancel()
        readMarkerJob = null
        inFlightReadMarkerKey = null
        lastSentReadMarkerKey = null
        suppressedAutoReadKey = null
        threadRefreshJob?.cancel()
        threadRefreshJob = null
        cancelInFlightThreadReadMarkers(clearLastMarked = true)
        isTimelineAtBottom = true
        activeTimelineLimit = DEFAULT_TIMELINE_LIMIT
        roomSearchSeq.incrementAndGet()
        _uiState.update {
            it.copy(
                selectedRoomId = null,
                timeline = emptyList(),
                pendingMentions = emptyList(),
                composerMode = ComposerMode.Normal,
                stagedAttachments = emptyList(),
                isRecordingVoiceNote = false,
                activeThreadRoot = null,
                threadReplies = emptyList(),
                threadComposerText = "",
                isLoadingThread = false,
                roomSearchQuery = "",
                roomSearchHits = emptyList(),
                isSearchingRoom = false,
                highlightedMessageId = null,
                jumpToMessageId = null,
                isJumpingToMessage = false,
                inspectorMode = InspectorMode.None,
            )
        }
        if (discardedAttachments.isNotEmpty()) {
            viewModelScope.launch(ioDispatcher) {
                discardedAttachments.forEach { MediaFileHelper.deleteTempUploadFileIfOwned(it.localPath) }
            }
        }
    }

    private fun loadRoomInspectorData(roomId: String) {
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = withContext(ioDispatcher) {
                runCatching {
                    val members = gw.listMembers(roomId)
                    val counts = gw.roomSharedContentCounts(roomId)
                    val media = gw.listRoomSharedContent(roomId, FfiSharedContentKind.MEDIA, null, 30u)
                    val files = gw.listRoomSharedContent(roomId, FfiSharedContentKind.FILES, null, 30u)
                    val links = gw.listRoomSharedContent(roomId, FfiSharedContentKind.LINKS, null, 30u)
                    InspectorSnapshot(members, counts, media, files, links)
                }.getOrNull()
            } ?: return@launch
            if (sessionEpoch.get() != epoch || _uiState.value.selectedRoomId != roomId) return@launch
            val currentPresence = _uiState.value.actorPresenceById
            val hydratedMembers = result.members.map { member ->
                if (member.isVirtualContributor) {
                    member
                } else {
                    val cached = currentPresence[member.actorId]
                    if (cached != null && cached != member.presence) member.copy(presence = cached) else member
                }
            }
            callRoomMembersByRoomId[roomId] = hydratedMembers
            _uiState.update { st ->
                val updatedCall = st.activeCall?.takeIf { it.roomId == roomId }?.let { call ->
                    val resolved = resolveCallParticipants(
                        participants = call.participants,
                        roomId = call.roomId,
                        state = st.copy(roomMembers = hydratedMembers),
                    )
                    val sharer = resolved.firstOrNull { it.hasScreenShare }
                    call.copy(
                        participants = resolved,
                        sharingSourceTitle = sharer?.let { formatScreenShareTitle(it) },
                    )
                }
                st.copy(
                    roomMembers = hydratedMembers,
                    sharedContentCounts = result.counts,
                    sharedMediaItems = result.media,
                    sharedFileItems = result.files,
                    sharedLinkItems = result.links,
                    activeCall = updatedCall ?: st.activeCall,
                )
            }
            val currentRoom = _uiState.value.selectedRoom
            if (currentRoom != null &&
                currentRoom.id == roomId &&
                currentRoom.kind == FfiRoomKind.DIRECT &&
                !currentRoom.isVirtualContributor &&
                currentRoom.directPeerId.isNullOrBlank() &&
                _uiState.value.inspectorMode is InspectorMode.RoomInfo
            ) {
                val myId = _uiState.value.myProfile?.id
                if (!myId.isNullOrBlank()) {
                    val peerId = hydratedMembers
                        .firstOrNull { !it.isVirtualContributor && it.actorId != myId }
                        ?.actorId
                    if (!peerId.isNullOrBlank()) {
                        refreshActorPresence(peerId)
                    }
                }
            }
        }
    }

    fun refreshActorPresence(actorId: String) {
        if (_uiState.value.isDemoMode || actorId.isBlank()) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val presence = withContext(ioDispatcher) {
                runCatching { gw.refreshActorPresence(actorId) }.getOrNull()
            } ?: return@launch
            if (sessionEpoch.get() != epoch) return@launch
            applyPresenceUpdates(mapOf(actorId to presence), replaceAll = false)
        }
    }

    private fun refreshActorPresenceFromCache() {
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        presenceRefreshJob?.cancel()
        presenceRefreshJob = viewModelScope.launch {
            val entries = withContext(ioDispatcher) {
                runCatching { gw.cachedActorPresence() }.getOrNull()
            } ?: return@launch
            if (sessionEpoch.get() != epoch) return@launch
            val presenceMap = entries.associate { it.actorId to it.presence }
            applyPresenceUpdates(presenceMap, replaceAll = true)
        }
    }

    private fun applyPresenceUpdates(
        updates: Map<String, FfiPresenceState>,
        replaceAll: Boolean,
    ) {
        callRoomMembersByRoomId.replaceAll { _, members ->
            members.map { member ->
                if (member.isVirtualContributor) {
                    member
                } else {
                    val next = updates[member.actorId]
                    if (next != null && next != member.presence) member.copy(presence = next) else member
                }
            }
        }
        _uiState.update { st ->
            val nextPresenceById = if (replaceAll) updates else st.actorPresenceById + updates
            val updatedMembers = st.roomMembers.map { member ->
                if (member.isVirtualContributor) {
                    member
                } else {
                    val next = nextPresenceById[member.actorId]
                    if (next != null && next != member.presence) member.copy(presence = next) else member
                }
            }
            fun updateRoomList(list: List<FfiRoomSummary>): List<FfiRoomSummary> = list.map { room ->
                if (room.kind == FfiRoomKind.DIRECT && !room.isVirtualContributor) {
                    val peerId = room.directPeerId
                    val next = if (peerId != null) nextPresenceById[peerId] else null
                    if (replaceAll) {
                        if (next != room.peerPresence) room.copy(peerPresence = next) else room
                    } else if (next != null && next != room.peerPresence) {
                        room.copy(peerPresence = next)
                    } else {
                        room
                    }
                } else {
                    room
                }
            }
            st.copy(
                actorPresenceById = nextPresenceById,
                roomMembers = updatedMembers,
                rooms = updateRoomList(st.rooms),
                allNonArchivedRooms = updateRoomList(st.allNonArchivedRooms),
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
        if (markedUnread) {
            val st = _uiState.value
            val latestId = if (st.selectedRoomId == roomId) {
                st.timeline.lastOrNull { it.sendState == FfiSendState.SENT }?.id
                    ?: st.selectedRoom?.lastMessageId
            } else {
                st.allNonArchivedRooms.firstOrNull { it.id == roomId }?.lastMessageId
            }
            if (latestId != null) {
                suppressedAutoReadKey = roomId to latestId
            }
            if (lastSentReadMarkerKey?.first == roomId) {
                lastSentReadMarkerKey = null
            }
        } else {
            if (suppressedAutoReadKey?.first == roomId) {
                suppressedAutoReadKey = null
            }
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

    fun leaveRoom(roomId: String) {
        if (_uiState.value.isDemoMode) {
            _uiState.update { state ->
                state.copy(
                    allNonArchivedRooms = state.allNonArchivedRooms.filter { it.id != roomId },
                    rooms = state.rooms.filter { it.id != roomId },
                    selectedRoomId = if (state.selectedRoomId == roomId) null else state.selectedRoomId,
                    inspectorMode = InspectorMode.None,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.leaveRoom(roomId) } }
                .onSuccess {
                    if (_uiState.value.selectedRoomId == roomId) {
                        deselectRoom()
                    }
                    refreshRoomsFromCache()
                }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
        }
    }

    // MARK: - Composer, Attachments, Mentions, Edits, Replies, Forward, Voice Notes

    fun updateComposerText(text: String) {
        _uiState.update { state ->
            state.copy(
                composerText = text,
                pendingMentions = state.pendingMentions.filter { containsMentionToken(text, it.token) },
            )
        }
    }

    fun setReplyTarget(item: FfiTimelineItem?, quoteExcerpt: String? = null) {
        _uiState.update { state ->
            if (item == null) {
                return@update state.copy(composerMode = ComposerMode.Normal)
            }
            val trimmedQuote = quoteExcerpt?.trim()?.takeIf { it.isNotEmpty() }
            if (trimmedQuote == null) {
                return@update state.copy(composerMode = ComposerMode.Reply(item, null))
            }
            val existingReply = state.composerMode as? ComposerMode.Reply
            val hasExistingQuote = !existingReply?.quoteExcerpt.isNullOrBlank()
            val hasExistingDraft = state.composerText.isNotBlank()
            if (hasExistingQuote || hasExistingDraft) {
                // Multi-quote or quoting into an existing draft: NEVER overwrite the first quote
                // and NEVER prepend above existing draft text — append cleanly at the bottom!
                val preservedMode = if (hasExistingQuote) {
                    existingReply!!
                } else {
                    ComposerMode.Reply(item, quoteExcerpt = null)
                }
                state.copy(
                    composerMode = preservedMode,
                    composerText = appendQuotedExcerptToDraft(state.composerText, trimmedQuote),
                )
            } else {
                state.copy(composerMode = ComposerMode.Reply(item, trimmedQuote))
            }
        }
    }

    fun startEditingMessage(item: FfiTimelineItem) {
        _uiState.update {
            it.copy(
                composerMode = ComposerMode.Edit(item),
                composerText = item.bodyPlain,
            )
        }
    }

    fun clearComposerMode() {
        val wasEdit = _uiState.value.composerMode is ComposerMode.Edit
        _uiState.update {
            it.copy(
                composerMode = ComposerMode.Normal,
                composerText = if (wasEdit) "" else it.composerText,
                pendingMentions = if (wasEdit) emptyList() else it.pendingMentions,
            )
        }
    }

    fun capturePendingAttachRoomId(): String? {
        val roomId = _uiState.value.selectedRoomId
        pendingAttachRoomId = roomId
        return roomId
    }

    fun consumePendingAttachRoomId(): String? {
        val roomId = pendingAttachRoomId
        pendingAttachRoomId = null
        return roomId
    }

    fun stagePickedFileForRoom(
        targetRoomId: String?,
        picked: PickedLocalFile,
        isVoiceNote: Boolean = false,
    ): Boolean {
        if (targetRoomId == null || _uiState.value.selectedRoomId != targetRoomId) {
            viewModelScope.launch(ioDispatcher) {
                MediaFileHelper.deleteTempUploadFileIfOwned(picked.file.absolutePath)
            }
            return false
        }
        stagePickedFile(picked, isVoiceNote = isVoiceNote)
        return true
    }

    fun stagePickedFile(picked: PickedLocalFile, isVoiceNote: Boolean = false) {
        val attachment = StagedAttachment(
            localPath = picked.file.absolutePath,
            filename = picked.filename,
            mimeType = picked.mimeType,
            sizeBytes = picked.sizeBytes,
            isVoiceNote = isVoiceNote,
        )
        _uiState.update { it.copy(stagedAttachments = it.stagedAttachments + attachment) }
    }

    fun removeStagedAttachment(id: String) {
        val state = _uiState.value
        val removed = state.stagedAttachments.firstOrNull { it.id == id }
        val remaining = state.stagedAttachments.filter { a -> a.id != id }
        _uiState.update { it.copy(stagedAttachments = remaining) }
        if (removed != null && !state.isDemoMode && remaining.none { it.localPath == removed.localPath }) {
            viewModelScope.launch(ioDispatcher) {
                MediaFileHelper.deleteTempUploadFileIfOwned(removed.localPath)
            }
        }
    }

    fun setRecordingVoiceNote(recording: Boolean) {
        _uiState.update { it.copy(isRecordingVoiceNote = recording) }
    }

    fun sendVoiceNote(localPath: String, mimeType: String, sizeBytes: Long) {
        val attachment = StagedAttachment(
            localPath = localPath,
            filename = "voice-message.m4a",
            mimeType = mimeType,
            sizeBytes = sizeBytes,
            isVoiceNote = true,
        )
        _uiState.update { it.copy(isRecordingVoiceNote = false, stagedAttachments = it.stagedAttachments + attachment) }
        sendCurrentMessage()
    }

    fun insertMention(actorId: String?, displayName: String) {
        val current = _uiState.value.composerText
        val query = extractTrailingMentionQuery(current) ?: return
        val prefix = current.substring(0, query.first)
        val nextText = "$prefix@$displayName "
        _uiState.update { state ->
            val kept = state.pendingMentions.filter { containsMentionToken(nextText, it.token) }
            val updated = if (actorId != null && kept.none { it.actorId == actorId }) {
                kept + PendingMention(actorId = actorId, displayName = displayName)
            } else {
                kept
            }
            state.copy(composerText = nextText, pendingMentions = updated)
        }
    }

    fun sendCurrentMessage() {
        val state = _uiState.value
        val roomId = state.selectedRoomId ?: return
        val rawPlain = state.composerText.trim()
        val attachments = state.stagedAttachments
        val mode = state.composerMode

        if (rawPlain.isEmpty() && attachments.isEmpty()) return

        // Handle Edit mode
        if (mode is ComposerMode.Edit) {
            if (rawPlain.isEmpty()) return
            _uiState.update { it.copy(composerText = "", composerMode = ComposerMode.Normal, errorBanner = null) }
            if (state.isDemoMode) {
                val list = demoTimelines[roomId] ?: return
                val idx = list.indexOfFirst { it.id == mode.target.id }
                if (idx >= 0) {
                    list[idx] = list[idx].copy(
                        bodyPlain = rawPlain,
                        richBlocks = listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(rawPlain)))),
                        displayRichBlocks = listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(rawPlain)))),
                        isEdited = true,
                    )
                    _uiState.update { it.copy(timeline = list.toList()) }
                }
                return
            }
            val gw = currentClient() ?: return
            viewModelScope.launch {
                runCatching {
                    withContext(ioDispatcher) {
                        gw.editMessage(roomUuid = roomId, targetUuid = mode.target.id, plain = rawPlain)
                    }
                }.onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
                refreshTimelineFromCache(roomId)
            }
            return
        }

        val reply = mode as? ComposerMode.Reply
        val finalPlain = if (!reply?.quoteExcerpt.isNullOrBlank() && rawPlain.isNotEmpty()) {
            val quotedLines = reply!!.quoteExcerpt!!.lines().joinToString("\n") { "> $it" }
            "$quotedLines\n\n$rawPlain"
        } else {
            rawPlain
        }

        // Resolve strictly recorded @mentions still present in the final text at token boundaries
        val mentionRoom = containsMentionToken(finalPlain, "@everyone")
        val mentionedUserIds = state.pendingMentions
            .filter { containsMentionToken(finalPlain, it.token) }
            .map { it.actorId }
            .distinct()

        _uiState.update {
            it.copy(
                composerText = "",
                pendingMentions = emptyList(),
                composerMode = ComposerMode.Normal,
                stagedAttachments = emptyList(),
                errorBanner = null,
            )
        }

        if (state.isDemoMode) {
            val myId = state.myProfile?.id ?: DemoFixtureFactory.MY_ACTOR_ID
            val myName = state.myProfile?.displayName ?: "You"
            val list = demoTimelines.getOrPut(roomId) { mutableListOf() }
            if (attachments.isNotEmpty()) {
                attachments.forEachIndexed { idx, att ->
                    val caption = if (idx == 0) finalPlain else ""
                    val kind = when {
                        att.isVoiceNote -> FfiMediaKind.VOICE_NOTE
                        att.mimeType.startsWith("image/") -> FfiMediaKind.IMAGE
                        att.mimeType.startsWith("video/") -> FfiMediaKind.VIDEO
                        att.mimeType.startsWith("audio/") -> FfiMediaKind.AUDIO
                        else -> FfiMediaKind.FILE
                    }
                    val item = FfiTimelineItem(
                        id = "demo-${UUID.randomUUID()}",
                        matrixEventId = "\$demo-${System.currentTimeMillis()}-$idx",
                        roomId = roomId,
                        senderId = myId,
                        senderName = myName,
                        senderAvatarMxc = null,
                        senderAvatarMonogram = state.myProfile?.avatarMonogram ?: "EV",
                        senderAvatarColorIndex = state.myProfile?.avatarColorIndex ?: 0u,
                        timestampMs = System.currentTimeMillis(),
                        bodyPlain = caption.ifBlank { att.filename },
                        bodyHtml = null,
                        richBlocks = if (caption.isNotBlank()) listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(caption)))) else emptyList(),
                        displayRichBlocks = if (caption.isNotBlank()) listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(caption)))) else emptyList(),
                        mentionedUserIds = mentionedUserIds,
                        mentionsRoom = mentionRoom,
                        mediaMxcUri = "mxc://demo/${att.id}",
                        mediaMimeType = att.mimeType,
                        mediaFilename = att.filename,
                        mediaKind = kind,
                        mediaSizeBytes = att.sizeBytes.toULong(),
                        isVoiceNote = att.isVoiceNote,
                        isRedacted = false,
                        isEdited = false,
                        replyToId = if (idx == 0) reply?.target?.id else null,
                        replySenderName = if (idx == 0) reply?.target?.senderName else null,
                        replyPreviewSnippet = if (idx == 0) reply?.target?.bodyPlain else null,
                        replyQuoteExcerpt = if (idx == 0) reply?.quoteExcerpt else null,
                        threadRootId = null,
                        threadReplyCount = 0u,
                        reactions = emptyList(),
                        sendState = FfiSendState.SENT,
                        localEchoId = null,
                        serverTsObserved = true,
                        isGroupedWithPrevious = list.lastOrNull()?.senderId == myId,
                        startsNewDayUtc = false,
                    )
                    list.add(item)
                    _uiState.update { st -> st.copy(mediaPathCache = st.mediaPathCache + ("mxc://demo/${att.id}" to att.localPath)) }
                }
            } else {
                val lastItem = list.lastOrNull()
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
                    bodyPlain = finalPlain,
                    bodyHtml = null,
                    richBlocks = listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(rawPlain)))),
                    displayRichBlocks = listOf(FfiRichBlock.Paragraph(listOf(FfiInlineSpan.Text(rawPlain)))),
                    mentionedUserIds = mentionedUserIds,
                    mentionsRoom = mentionRoom,
                    mediaMxcUri = null,
                    mediaMimeType = null,
                    mediaFilename = null,
                    isVoiceNote = false,
                    isRedacted = false,
                    isEdited = false,
                    replyToId = reply?.target?.id,
                    replySenderName = reply?.target?.senderName,
                    replyPreviewSnippet = reply?.target?.bodyPlain,
                    replyQuoteExcerpt = reply?.quoteExcerpt,
                    threadRootId = null,
                    threadReplyCount = 0u,
                    reactions = emptyList(),
                    sendState = FfiSendState.SENT,
                    localEchoId = null,
                    serverTsObserved = true,
                    isGroupedWithPrevious = lastItem?.senderId == myId,
                    startsNewDayUtc = false,
                )
                list.add(newItem)
            }
            mutateDemoRoom(roomId) {
                it.copy(
                    lastMessagePreview = rawPlain.ifBlank { attachments.firstOrNull()?.filename ?: "Attachment" },
                    lastMessageTsMs = System.currentTimeMillis(),
                    draftText = null,
                )
            }
            _uiState.update { it.copy(timeline = list.toList(), ownSendNonce = it.ownSendNonce + 1L) }
            return
        }

        val gw = currentClient() ?: return
        viewModelScope.launch {
            try {
                withContext(ioDispatcher) {
                    gw.saveDraft(roomId, "", null)
                    if (attachments.isNotEmpty()) {
                        attachments.forEachIndexed { idx, att ->
                            gw.sendMediaFile(
                                FfiSendMediaRequest(
                                    roomUuid = roomId,
                                    localPath = att.localPath,
                                    filename = att.filename,
                                    mimeType = att.mimeType,
                                    captionPlain = if (idx == 0) finalPlain.takeIf { it.isNotBlank() } else null,
                                    isVoiceNote = att.isVoiceNote,
                                    replyToUuid = if (idx == 0) reply?.target?.id else null,
                                    threadRootUuid = null,
                                    mentionUserIds = if (idx == 0) mentionedUserIds else emptyList(),
                                    mentionRoom = idx == 0 && mentionRoom,
                                    clearDraftRev = null,
                                    expectedMembershipGen = null,
                                ),
                            )
                            MediaFileHelper.deleteTempUploadFileIfOwned(att.localPath)
                        }
                    } else {
                        gw.sendTextMessage(
                            roomUuid = roomId,
                            plain = finalPlain,
                            replyToUuid = reply?.target?.id,
                            mentionUserIds = mentionedUserIds,
                            mentionRoom = mentionRoom,
                        )
                    }
                }
                _uiState.update { it.copy(ownSendNonce = it.ownSendNonce + 1L) }
                refreshTimelineFromCache(roomId)
                refreshRoomsFromCache()
            } catch (e: Exception) {
                _uiState.update { it.copy(errorBanner = UserFacingError.message(e)) }
            }
        }
    }

    fun forwardMessage(item: FfiTimelineItem, targetRoomId: String) {
        _uiState.update { it.copy(forwardingMessage = null) }
        if (_uiState.value.isDemoMode) {
            val list = demoTimelines.getOrPut(targetRoomId) { mutableListOf() }
            list.add(item.copy(id = "demo-fwd-${UUID.randomUUID()}", roomId = targetRoomId, timestampMs = System.currentTimeMillis()))
            selectRoom(targetRoomId)
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) { gw.forwardMessage(item.roomId, item.id, targetRoomId) }
            }.onSuccess {
                selectRoom(targetRoomId)
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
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

    suspend fun loadMessageReactions(roomId: String, messageId: String): List<FfiReactionSender> {
        if (_uiState.value.isDemoMode) return DemoFixtureFactory.sampleReactors()
        val gw = currentClient() ?: return emptyList()
        return withContext(ioDispatcher) {
            runCatching { gw.listMessageReactions(roomId, messageId) }.getOrDefault(emptyList())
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
        if (_uiState.value.isDemoMode) return DemoFixtureFactory.sampleReaders()
        val gw = currentClient() ?: return emptyList()
        return withContext(ioDispatcher) {
            runCatching { gw.listMessageReaders(roomId, messageId) }.getOrDefault(emptyList())
        }
    }

    // MARK: - Threads

    fun openThread(rootItem: FfiTimelineItem) {
        val previousRoot = _uiState.value.activeThreadRoot
        if (previousRoot != null && (previousRoot.roomId != rootItem.roomId || previousRoot.id != rootItem.id)) {
            threadRefreshJob?.cancel()
            threadRefreshJob = null
            clearThreadReadTrackingFor(previousRoot.roomId, previousRoot.id)
        }
        _uiState.update {
            it.copy(
                activeThreadRoot = rootItem,
                threadReplies = emptyList(),
                threadComposerText = "",
                inspectorMode = InspectorMode.Thread(rootItem.id),
                isLoadingThread = !it.isDemoMode,
            )
        }
        if (_uiState.value.isDemoMode) {
            val replies = demoThreads[rootItem.id]?.toList()
                ?: DemoFixtureFactory.threadReplies(rootItem.roomId, rootItem.id)
            _uiState.update { it.copy(threadReplies = replies, isLoadingThread = false) }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val targetRoomId = rootItem.roomId
        val targetRootId = rootItem.id
        viewModelScope.launch {
            val cached = withContext(ioDispatcher) {
                val draft = runCatching { gw.getThreadDraft(targetRoomId, targetRootId) }.getOrNull().orEmpty()
                val items = runCatching { gw.cachedThread(targetRoomId, targetRootId, 60u) }.getOrDefault(emptyList())
                draft to items
            }
            if (sessionEpoch.get() != epoch ||
                _uiState.value.selectedRoomId != targetRoomId ||
                _uiState.value.inspectorMode !is InspectorMode.Thread ||
                _uiState.value.activeThreadRoot?.id != targetRootId
            ) {
                return@launch
            }
            _uiState.update { state ->
                state.copy(
                    threadComposerText = state.threadComposerText.ifEmpty { cached.first },
                    threadReplies = cached.second,
                )
            }
            maybeMarkOpenThreadRead()
            runCatching {
                withContext(ioDispatcher) { gw.fetchThreadReplies(targetRoomId, targetRootId, null, 60u) }
            }
            val fresh = withContext(ioDispatcher) {
                runCatching { gw.cachedThread(targetRoomId, targetRootId, 60u) }.getOrDefault(cached.second)
            }
            if (sessionEpoch.get() != epoch ||
                _uiState.value.selectedRoomId != targetRoomId ||
                _uiState.value.inspectorMode !is InspectorMode.Thread ||
                _uiState.value.activeThreadRoot?.id != targetRootId
            ) {
                return@launch
            }
            _uiState.update { it.copy(threadReplies = fresh, isLoadingThread = false) }
            maybeMarkOpenThreadRead()
        }
    }

    fun updateThreadComposerText(text: String) {
        _uiState.update { it.copy(threadComposerText = text) }
        val root = _uiState.value.activeThreadRoot ?: return
        if (!_uiState.value.isDemoMode) {
            val gw = currentClient() ?: return
            viewModelScope.launch {
                withContext(ioDispatcher) { runCatching { gw.saveThreadDraft(root.roomId, root.id, text) } }
            }
        }
    }

    fun sendThreadReply() {
        val state = _uiState.value
        val root = state.activeThreadRoot ?: return
        if (root.id in state.sendingThreadRootIds) return
        val sentText = state.threadComposerText
        val plain = sentText.trim()
        if (plain.isEmpty()) return

        if (state.isDemoMode) {
            _uiState.update { it.copy(threadComposerText = "") }
            val myId = state.myProfile?.id ?: DemoFixtureFactory.MY_ACTOR_ID
            val reply = FfiTimelineItem(
                id = "demo-tr-${UUID.randomUUID()}",
                matrixEventId = "\$demo-tr-${System.currentTimeMillis()}",
                roomId = root.roomId,
                senderId = myId,
                senderName = state.myProfile?.displayName ?: "Elena Vance",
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
                replyToId = null,
                threadRootId = root.id,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = false,
                startsNewDayUtc = false,
            )
            val list = demoThreads.getOrPut(root.id) { mutableListOf() }
            list.add(reply)
            _uiState.update { it.copy(threadReplies = list.toList()) }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val targetRoomId = root.roomId
        val targetRootId = root.id
        _uiState.update { it.copy(sendingThreadRootIds = it.sendingThreadRootIds + targetRootId) }
        viewModelScope.launch {
            try {
                val sendResult = runCatching {
                    withContext(ioDispatcher) {
                        gw.sendTextMessage(roomUuid = targetRoomId, plain = plain, threadRootUuid = targetRootId)
                    }
                }
                if (sendResult.isFailure) {
                    if (sessionEpoch.get() == epoch) {
                        _uiState.update {
                            it.copy(errorBanner = UserFacingError.message(sendResult.exceptionOrNull()!!))
                        }
                    }
                    return@launch
                }
                withContext(ioDispatcher) { runCatching { gw.clearThreadDraft(targetRoomId, targetRootId) } }
                val fresh = withContext(ioDispatcher) {
                    runCatching { gw.cachedThread(targetRoomId, targetRootId, 60u) }.getOrDefault(emptyList())
                }
                if (sessionEpoch.get() == epoch &&
                    _uiState.value.selectedRoomId == targetRoomId &&
                    _uiState.value.activeThreadRoot?.id == targetRootId
                ) {
                    _uiState.update { cur ->
                        cur.copy(
                            threadComposerText = if (cur.threadComposerText == sentText) "" else cur.threadComposerText,
                            threadReplies = fresh,
                        )
                    }
                    maybeMarkOpenThreadRead()
                }
                refreshTimelineFromCache(targetRoomId)
            } finally {
                if (sessionEpoch.get() == epoch) {
                    _uiState.update { it.copy(sendingThreadRootIds = it.sendingThreadRootIds - targetRootId) }
                }
            }
        }
    }

    // MARK: - Search, Quick Switcher & New Chat / New Group

    fun searchInRoom(query: String) {
        val roomId = _uiState.value.selectedRoomId ?: return
        _uiState.update { it.copy(roomSearchQuery = query) }
        val trimmed = query.trim()
        val seq = roomSearchSeq.incrementAndGet()
        roomSearchJob?.cancel()
        if (trimmed.isEmpty()) {
            _uiState.update { it.copy(roomSearchHits = emptyList(), isSearchingRoom = false) }
            return
        }
        if (_uiState.value.isDemoMode) {
            val hits = _uiState.value.timeline
                .filter { it.displayBodyPlain().contains(trimmed, ignoreCase = true) }
                .map { FfiSearchHit(roomId, it, 1f, emptyList(), emptyList()) }
            _uiState.update { it.copy(roomSearchHits = hits, isSearchingRoom = false) }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        roomSearchJob = viewModelScope.launch {
            _uiState.update { it.copy(isSearchingRoom = true) }
            val results = withContext(ioDispatcher) {
                runCatching { gw.searchMessages(trimmed, listOf(roomId), 30u, null) }.getOrNull()
            }
            if (sessionEpoch.get() != epoch ||
                roomSearchSeq.get() != seq ||
                _uiState.value.selectedRoomId != roomId
            ) {
                return@launch
            }
            _uiState.update {
                it.copy(
                    roomSearchHits = results?.hits.orEmpty(),
                    isSearchingRoom = false,
                )
            }
        }
    }

    fun jumpToMessage(messageId: String) {
        jumpLoadJob?.cancel()
        val state = _uiState.value
        val roomId = state.selectedRoomId ?: return
        val alreadyLoaded = state.timeline.any { it.id == messageId }
        if (alreadyLoaded) {
            _uiState.update {
                it.copy(
                    highlightedMessageId = messageId,
                    jumpToMessageId = messageId,
                    isJumpingToMessage = false,
                    jumpToMessageNonce = it.jumpToMessageNonce + 1L,
                )
            }
            return
        }
        if (state.isDemoMode) {
            _uiState.update {
                it.copy(
                    highlightedMessageId = null,
                    jumpToMessageId = null,
                    isJumpingToMessage = false,
                    errorBanner = ClarityStrings.errorNotFound,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        _uiState.update {
            it.copy(
                highlightedMessageId = messageId,
                jumpToMessageId = messageId,
                isJumpingToMessage = true,
                jumpToMessageNonce = it.jumpToMessageNonce + 1L,
            )
        }

        jumpLoadJob = viewModelScope.launch {
            var nextToken: String? = null
            val seenTokens = mutableSetOf<String>()
            var limit = maxOf(activeTimelineLimit, DEFAULT_TIMELINE_LIMIT) + TIMELINE_PAGE_STEP
            var prevCount = state.timeline.size
            var prevOldestTs = state.timeline.firstOrNull()?.timestampMs
            while (true) {
                if (sessionEpoch.get() != epoch || _uiState.value.selectedRoomId != roomId) return@launch
                val pageResult = withContext(ioDispatcher) {
                    runCatching { gw.fetchRoomHistory(roomId, nextToken, TIMELINE_PAGE_STEP) }
                }
                if (pageResult.isFailure) {
                    if (sessionEpoch.get() == epoch && _uiState.value.selectedRoomId == roomId) {
                        _uiState.update { cur ->
                            cur.copy(
                                highlightedMessageId = null,
                                jumpToMessageId = null,
                                isJumpingToMessage = false,
                                errorBanner = UserFacingError.message(pageResult.exceptionOrNull()!!),
                            )
                        }
                    }
                    return@launch
                }
                val page = pageResult.getOrThrow()
                val loaded = withContext(ioDispatcher) {
                    runCatching { gw.cachedTimeline(roomId, null, limit) }.getOrDefault(emptyList())
                }
                if (sessionEpoch.get() != epoch || _uiState.value.selectedRoomId != roomId) return@launch
                if (loaded.size > activeTimelineLimit.toInt()) {
                    activeTimelineLimit = limit
                }
                val found = loaded.any { it.id == messageId }
                if (loaded.isNotEmpty()) {
                    _uiState.update { cur ->
                        cur.copy(
                            timeline = loaded,
                            isJumpingToMessage = !found,
                            jumpToMessageNonce = if (found) cur.jumpToMessageNonce + 1L else cur.jumpToMessageNonce,
                        )
                    }
                }
                if (found) {
                    activeTimelineLimit = maxOf(activeTimelineLimit, limit)
                    return@launch
                }
                val nextBatch = page.nextBatch
                val oldestTs = loaded.firstOrNull()?.timestampMs
                val advanced = loaded.size > prevCount || (oldestTs != null && oldestTs != prevOldestTs)
                if (nextBatch.isNullOrBlank() ||
                    !seenTokens.add(nextBatch) ||
                    (page.items.isEmpty() && !advanced)
                ) {
                    _uiState.update { cur ->
                        cur.copy(
                            highlightedMessageId = null,
                            jumpToMessageId = null,
                            isJumpingToMessage = false,
                            errorBanner = ClarityStrings.errorNotFound,
                        )
                    }
                    return@launch
                }
                nextToken = nextBatch
                prevCount = loaded.size
                prevOldestTs = oldestTs
                limit += TIMELINE_PAGE_STEP
            }
        }
    }

    fun clearHighlightedMessage() {
        _uiState.update { it.copy(highlightedMessageId = null, jumpToMessageId = null, isJumpingToMessage = false) }
    }

    fun searchQuickSwitcher(query: String) {
        val seq = quickSwitcherSeq.incrementAndGet()
        quickSwitcherJob?.cancel()
        if (_uiState.value.isDemoMode) {
            val q = query.trim().lowercase()
            val roomHits = _uiState.value.allNonArchivedRooms
                .filter { q.isEmpty() || it.title.lowercase().contains(q) }
                .map { r ->
                    FfiQuickSwitcherItem(
                        kind = uniffi.alkemio_ffi.FfiQuickSwitcherKind.CHAT,
                        id = r.id,
                        title = r.title,
                        subtitle = r.lastMessagePreview,
                        avatarMxc = r.avatarMxc,
                        avatarMonogram = r.avatarMonogram,
                        avatarColorIndex = r.avatarColorIndex,
                        iconEmoji = null,
                        unreadCount = r.unreadCount,
                        isMuted = r.isMuted,
                        matchScore = 100u,
                    )
                }
            _uiState.update { it.copy(quickSwitcherResults = roomHits) }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        quickSwitcherJob = viewModelScope.launch {
            val hits = withContext(ioDispatcher) {
                runCatching { gw.quickSwitcherSearch(query, 20u) }.getOrDefault(emptyList())
            }
            if (sessionEpoch.get() != epoch || quickSwitcherSeq.get() != seq) return@launch
            _uiState.update { it.copy(quickSwitcherResults = hits) }
        }
    }

    fun searchDirectoryUsers(query: String) {
        val seq = directorySearchSeq.incrementAndGet()
        directorySearchJob?.cancel()
        if (_uiState.value.isDemoMode) {
            val q = query.trim().lowercase()
            val hits = DemoFixtureFactory.directoryUsers().filter {
                q.isEmpty() || (it.displayName?.lowercase()?.contains(q) == true) || it.matrixUserId.lowercase().contains(q)
            }
            _uiState.update { it.copy(directorySearchResults = hits, isSearchingDirectory = false) }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        directorySearchJob = viewModelScope.launch {
            _uiState.update { it.copy(isSearchingDirectory = true) }
            val users = withContext(ioDispatcher) {
                runCatching { gw.searchUsers(query, 25u) }.getOrDefault(emptyList())
            }
            if (sessionEpoch.get() != epoch || directorySearchSeq.get() != seq) return@launch
            _uiState.update { it.copy(directorySearchResults = users, isSearchingDirectory = false) }
        }
    }

    fun openOrCreateDirectChat(actorId: String) {
        _uiState.update { it.copy(showNewChatSheet = false) }
        if (_uiState.value.isDemoMode) {
            val existing = _uiState.value.allNonArchivedRooms.firstOrNull { it.directPeerId == actorId }
            if (existing != null) {
                selectRoom(existing.id)
            } else {
                val user = DemoFixtureFactory.directoryUsers().firstOrNull { it.actorId == actorId }
                val newRoomId = "room-${UUID.randomUUID().toString().take(6)}"
                val newRoom = DemoFixtureFactory.rooms().first { it.kind == FfiRoomKind.DIRECT }.copy(
                    id = newRoomId,
                    title = user?.displayName ?: "New Chat",
                    avatarMonogram = user?.avatarMonogram ?: "NC",
                    avatarColorIndex = user?.avatarColorIndex ?: 3u,
                    directPeerId = actorId,
                    unreadCount = 0u,
                    lastMessagePreview = null,
                    draftText = null,
                )
                demoTimelines[newRoomId] = mutableListOf()
                _uiState.update { it.copy(allNonArchivedRooms = listOf(newRoom) + it.allNonArchivedRooms) }
                applyDemoFolderFilter(_uiState.value.selectedFolderId)
                selectRoom(newRoomId)
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.openOrCreateDirect(actorId) } }
                .onSuccess { roomId ->
                    refreshRoomsFromCache()
                    selectRoom(roomId)
                }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
        }
    }

    fun createGroupChat(name: String, topic: String?, inviteeActorIds: List<String>) {
        val cleanName = name.trim()
        if (cleanName.isEmpty()) return
        _uiState.update { it.copy(showNewChatSheet = false) }
        if (_uiState.value.isDemoMode) {
            val newRoomId = "room-grp-${UUID.randomUUID().toString().take(6)}"
            val newRoom = DemoFixtureFactory.rooms().first { it.kind == FfiRoomKind.GROUP }.copy(
                id = newRoomId,
                title = cleanName,
                topic = topic?.takeIf { it.isNotBlank() },
                avatarMonogram = UserFacingError.participantInitials(cleanName),
                unreadCount = 0u,
                highlightCount = 0u,
                isPinned = false,
                lastMessagePreview = null,
            )
            demoTimelines[newRoomId] = mutableListOf()
            _uiState.update { it.copy(allNonArchivedRooms = listOf(newRoom) + it.allNonArchivedRooms) }
            applyDemoFolderFilter(_uiState.value.selectedFolderId)
            selectRoom(newRoomId)
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) {
                    gw.createGroup(cleanName, topic?.takeIf { it.isNotBlank() }, inviteeActorIds, null)
                }
            }.onSuccess { roomId ->
                refreshRoomsFromCache()
                selectRoom(roomId)
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    // MARK: - Media, Lightbox & URL Previews

    fun openMediaLightbox(clickedItem: FfiTimelineItem) {
        val mediaItems = _uiState.value.timeline.filter {
            it.mediaKind == FfiMediaKind.IMAGE ||
                it.mediaKind == FfiMediaKind.VIDEO ||
                it.mediaMimeType?.startsWith("image/", ignoreCase = true) == true ||
                it.mediaMimeType?.startsWith("video/", ignoreCase = true) == true
        }.ifEmpty { listOf(clickedItem) }
        val index = mediaItems.indexOfFirst { it.id == clickedItem.id }.coerceAtLeast(0)
        _uiState.update { it.copy(lightboxState = MediaLightboxState(mediaItems, index)) }
        clickedItem.mediaMxcUri?.let { requestMedia(it, fullSize = true, roomId = clickedItem.roomId) }
    }

    fun setLightboxIndex(index: Int) {
        _uiState.update { state ->
            val lb = state.lightboxState ?: return@update state
            val clamped = index.coerceIn(0, (lb.items.size - 1).coerceAtLeast(0))
            state.copy(lightboxState = lb.copy(currentIndex = clamped))
        }
    }

    fun closeMediaLightbox() {
        _uiState.update { it.copy(lightboxState = null) }
    }

    fun requestAvatarMedia(mxcUri: String?) = requestMedia(mxcUri, fullSize = false, roomId = null)

    fun requestMedia(mxcUri: String?, fullSize: Boolean, roomId: String?) {
        if (mxcUri.isNullOrBlank() || _uiState.value.isDemoMode) return
        val inFlightKey = if (fullSize) "full:$mxcUri" else "thumb:$mxcUri"
        val hasCached = _uiState.value.mediaPathCache.containsKey(mxcUri)
        synchronized(inFlightMedia) {
            if (hasCached && (!fullSize || fullSizeMediaLoaded.contains(mxcUri))) return
            if (!inFlightMedia.add(inFlightKey)) return
        }
        val gw = currentClient() ?: run {
            synchronized(inFlightMedia) { inFlightMedia.remove(inFlightKey) }
            return
        }
        val epoch = sessionEpoch.get()
        val transferId = "dl-${UUID.randomUUID()}"
        viewModelScope.launch {
            try {
                val path = withContext(ioDispatcher) {
                    if (fullSize) {
                        gw.fetchMediaPathTracked(mxcUri, null, null, transferId, roomId)
                    } else {
                        gw.fetchMediaPath(mxcUri, 256u, 256u)
                    }
                }
                if (sessionEpoch.get() == epoch) {
                    val shouldUpdateCache = synchronized(inFlightMedia) {
                        if (fullSize) {
                            fullSizeMediaLoaded.add(mxcUri)
                            true
                        } else {
                            !fullSizeMediaLoaded.contains(mxcUri)
                        }
                    }
                    if (shouldUpdateCache) {
                        _uiState.update { it.copy(mediaPathCache = it.mediaPathCache + (mxcUri to path)) }
                    }
                }
            } catch (_: Exception) {
                // Keep placeholder cleanly
            } finally {
                synchronized(inFlightMedia) { inFlightMedia.remove(inFlightKey) }
            }
        }
    }

    fun cancelMediaTransfer(transferId: String) {
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.cancelMediaTransfer(transferId) } }
            _uiState.update { it.copy(mediaTransfers = it.mediaTransfers - transferId) }
        }
    }

    fun requestUrlPreview(url: String) {
        if (!_uiState.value.appPreferences.showLinkPreviews || _uiState.value.isDemoMode) return
        if (_uiState.value.urlPreviews.containsKey(url)) return
        synchronized(inFlightUrlPreviews) {
            if (!inFlightUrlPreviews.add(url)) return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            try {
                val preview = withContext(ioDispatcher) { gw.fetchUrlPreview(url) }
                if (preview != null) {
                    _uiState.update { it.copy(urlPreviews = it.urlPreviews + (url to preview)) }
                }
            } catch (_: Exception) {
                // Silently omit preview on failure
            } finally {
                synchronized(inFlightUrlPreviews) { inFlightUrlPreviews.remove(url) }
            }
        }
    }

    // MARK: - Profile & Account Privacy

    fun updateMyProfile(displayName: String, tagline: String?, description: String?) {
        val cleanName = displayName.trim()
        if (cleanName.isEmpty()) return
        if (_uiState.value.isDemoMode) {
            _uiState.update { state ->
                state.copy(
                    myProfile = state.myProfile?.copy(
                        displayName = cleanName,
                        tagline = tagline?.takeIf { it.isNotBlank() },
                        description = description?.takeIf { it.isNotBlank() },
                        avatarMonogram = UserFacingError.participantInitials(cleanName),
                    ),
                    showProfileEditorSheet = false,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) {
                    gw.updateMyProfile(
                        FfiUpdateActorProfileInput(
                            displayName = cleanName,
                            tagline = tagline?.trim(),
                            description = description?.trim(),
                            handle = null,
                            firstName = null,
                            lastName = null,
                            phone = null,
                        ),
                    )
                }
            }.onSuccess { updated ->
                _uiState.update { it.copy(myProfile = updated, showProfileEditorSheet = false) }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    fun uploadMyAvatar(bytes: ByteArray, mimeType: String, filename: String) {
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            _uiState.update { it.copy(isUploadingAvatar = true) }
            runCatching {
                withContext(ioDispatcher) { gw.uploadMyAvatar(bytes, mimeType, filename, 1.0) }
            }.onSuccess { updated ->
                _uiState.update { it.copy(myProfile = updated, isUploadingAvatar = false) }
                requestAvatarMedia(updated.avatarMxcUri)
            }.onFailure { err ->
                _uiState.update {
                    it.copy(isUploadingAvatar = false, errorBanner = UserFacingError.message(err))
                }
            }
        }
    }

    fun removeMyAvatar() {
        if (_uiState.value.isDemoMode) {
            _uiState.update { it.copy(myProfile = it.myProfile?.copy(avatarMxcUri = null)) }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.removeMyAvatar() } }
                .onSuccess { updated -> _uiState.update { it.copy(myProfile = updated) } }
                .onFailure { err -> _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) } }
        }
    }

    fun loadAccountPrivacySettings() {
        if (_uiState.value.isDemoMode) {
            _uiState.update {
                it.copy(
                    accountPrivacySettings = it.accountPrivacySettings ?: DemoFixtureFactory.defaultAccountPrivacy(),
                    isLoadingAccountPrivacy = false,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingAccountPrivacy = true) }
            val loaded = withContext(ioDispatcher) {
                runCatching { gw.getAccountPrivacySettings() }.getOrNull()
            }
            _uiState.update { it.copy(accountPrivacySettings = loaded, isLoadingAccountPrivacy = false) }
        }
    }

    fun updateAccountPrivacySettings(transform: (FfiAccountPrivacySettings) -> FfiAccountPrivacySettings) {
        val current = _uiState.value.accountPrivacySettings ?: DemoFixtureFactory.defaultAccountPrivacy()
        val updated = transform(current)
        _uiState.update { it.copy(accountPrivacySettings = updated) }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            runCatching {
                val persisted = withContext(ioDispatcher) { gw.updateAccountPrivacySettings(updated) }
                _uiState.update { it.copy(accountPrivacySettings = persisted) }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    // MARK: - Activity Feed (Alkemio In-App Notifications)

    fun loadAlkemioNotifications(reset: Boolean = true) {
        if (_uiState.value.isDemoMode) {
            val items = _uiState.value.alkemioNotifications.ifEmpty { DemoFixtureFactory.notifications() }
            _uiState.update {
                it.copy(
                    alkemioNotifications = items,
                    alkemioNotificationsUnreadCount = items.count { n -> !n.isRead }.toUInt(),
                    alkemioNotificationsHasMore = false,
                    isLoadingAlkemioNotifications = false,
                    alkemioNotificationsError = null,
                    activityStillOpenExpandedOverride = if (reset) null else it.activityStillOpenExpandedOverride,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            _uiState.update { it.copy(isLoadingAlkemioNotifications = true, alkemioNotificationsError = null) }
            try {
                val cursor = if (reset) null else _uiState.value.alkemioNotificationsEndCursor
                val page = withContext(ioDispatcher) { gw.listAlkemioNotifications(first = 25u, afterCursor = cursor) }
                _uiState.update { state ->
                    val merged = if (reset) page.items else state.alkemioNotifications + page.items
                    state.copy(
                        alkemioNotifications = merged,
                        alkemioNotificationsUnreadCount = page.unreadCount,
                        alkemioNotificationsEndCursor = page.endCursor,
                        alkemioNotificationsHasMore = page.hasNextPage,
                        isLoadingAlkemioNotifications = false,
                        activityStillOpenExpandedOverride = if (reset) null else state.activityStillOpenExpandedOverride,
                    )
                }
                hydrateActivityBriefingTargets(page.items)
            } catch (e: Exception) {
                _uiState.update {
                    it.copy(isLoadingAlkemioNotifications = false, alkemioNotificationsError = UserFacingError.message(e))
                }
            }
        }
    }

    fun setActivityFilter(filter: ActivityFeedFilter) {
        _uiState.update { it.copy(activityFilter = filter) }
    }

    /**
     * Selects a notification in Activity (ADR-0016). When [startDwellTimer] is true and the item
     * is unread, schedules a cancellable 1000 ms dwell timer before marking it read so fast
     * skimming with `↓`/`↑`/`J`/`K` or switching sections never causes accidental reads.
     */
    fun selectNotification(id: String?, startDwellTimer: Boolean = true) {
        notificationDwellJob?.cancel()
        notificationDwellJob = null
        _uiState.update { current ->
            if (id == null) {
                current.copy(
                    selectedNotificationId = null,
                    activityQueueActive = false,
                )
            } else {
                val queue = current.activityBriefing.needsYouQueue
                val queueIdx = queue.indexOfFirst { it.id == id }
                if (queueIdx >= 0) {
                    current.copy(
                        selectedNotificationId = id,
                        activityQueueActive = true,
                        activityQueueIndex = queueIdx,
                    )
                } else {
                    current.copy(
                        selectedNotificationId = id,
                        activityQueueActive = false,
                    )
                }
            }
        }
        if (id == null || !startDwellTimer) return

        val item = _uiState.value.alkemioNotifications.firstOrNull { it.id == id } ?: return
        if (item.isRead) return

        val epoch = sessionEpoch.get()
        notificationDwellJob = viewModelScope.launch {
            delay(notificationDwellDelayMs)
            val current = _uiState.value
            val stillInActivity = current.showTabletActivityFeed || current.activeCompactTab == MobileRootTab.Activity
            val stillUnread = current.alkemioNotifications.firstOrNull { it.id == id }?.isRead == false
            if (sessionEpoch.get() == epoch &&
                stillInActivity &&
                current.selectedNotificationId == id &&
                stillUnread
            ) {
                markAlkemioNotificationRead(id)
            }
        }
    }

    fun clearNotificationSelection() {
        notificationDwellJob?.cancel()
        notificationDwellJob = null
        _uiState.update { it.copy(selectedNotificationId = null) }
    }

    fun stepNotificationSelection(delta: Int) {
        val items = _uiState.value.filteredAlkemioNotifications
        if (items.isEmpty()) return
        val currentIdx = _uiState.value.selectedNotificationId?.let { id ->
            items.indexOfFirst { it.id == id }
        } ?: -1
        val nextIdx = when {
            currentIdx < 0 && delta >= 0 -> 0
            currentIdx < 0 -> items.lastIndex
            else -> (currentIdx + delta).coerceIn(0, items.lastIndex)
        }
        selectNotification(items[nextIdx].id, startDwellTimer = true)
    }

    fun resolveNotificationChatRoomId(item: FfiAlkemioNotificationItem): String? {
        val target = PushDeepLinkRouter.routeUrl(
            rawUrl = item.browserUrl,
            homeserverUrl = _uiState.value.connectionConfig.homeserverUrl,
        )
        val candidateRoomId = (target as? PushDeepLinkTarget.OpenChat)?.roomId ?: return null
        val state = _uiState.value
        val exists = state.allNonArchivedRooms.any { it.id == candidateRoomId } ||
            state.rooms.any { it.id == candidateRoomId }
        return if (exists) candidateRoomId else null
    }

    fun openChatFromNotification(roomId: String, notificationId: String) {
        markPersonalMentionOpened(notificationId)
        markAlkemioNotificationRead(notificationId)
        selectRoom(roomId)
    }

    /**
     * Persists explicit user opening of a personal mention notification via Rust `markActivityItemOpened`
     * so it stays completed across restarts. MUST NOT be called from bulk `Mark all as read`!
     */
    fun markPersonalMentionOpened(notificationId: String) {
        val item = _uiState.value.alkemioNotifications.firstOrNull { it.id == notificationId } ?: return
        if (!RustSpacesContractHelpers.isPersonalMentionNotification(item.kind)) return
        _uiState.update { st ->
            st.copy(completedActivityQueueIds = st.completedActivityQueueIds + notificationId)
        }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch(ioDispatcher) {
            runCatching { gw.markActivityItemOpened(notificationId, true) }
        }
    }

    fun markAlkemioNotificationRead(id: String) {
        notificationDwellJob?.cancel()
        notificationDwellJob = null
        var changed = false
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
            changed = decremented
            state.copy(
                alkemioNotifications = updated,
                alkemioNotificationsUnreadCount = if (decremented && state.alkemioNotificationsUnreadCount > 0u) {
                    state.alkemioNotificationsUnreadCount - 1u
                } else {
                    state.alkemioNotificationsUnreadCount
                },
            )
        }
        if (!changed || _uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = runCatching { withContext(ioDispatcher) { gw.markAlkemioNotificationsRead(listOf(id)) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { serverUnreadCount ->
                _uiState.update { it.copy(alkemioNotificationsUnreadCount = serverUnreadCount) }
            }.onFailure { err ->
                _uiState.update { state ->
                    state.copy(
                        alkemioNotifications = state.alkemioNotifications.map {
                            if (it.id == id) it.copy(isRead = false) else it
                        },
                        alkemioNotificationsUnreadCount = state.alkemioNotificationsUnreadCount + 1u,
                        errorBanner = UserFacingError.message(err),
                    )
                }
            }
        }
    }

    fun markAlkemioNotificationUnread(id: String) {
        // Cancel any pending dwell timer so explicitly marking unread is never undone.
        notificationDwellJob?.cancel()
        notificationDwellJob = null
        var changed = false
        _uiState.update { state ->
            var incremented = false
            val updated = state.alkemioNotifications.map { item ->
                if (item.id == id && item.isRead) {
                    incremented = true
                    item.copy(isRead = false)
                } else {
                    item
                }
            }
            changed = incremented
            state.copy(
                alkemioNotifications = updated,
                alkemioNotificationsUnreadCount = if (incremented) {
                    state.alkemioNotificationsUnreadCount + 1u
                } else {
                    state.alkemioNotificationsUnreadCount
                },
            )
        }
        if (!changed || _uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = runCatching { withContext(ioDispatcher) { gw.markAlkemioNotificationsUnread(listOf(id)) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { serverUnreadCount ->
                _uiState.update { it.copy(alkemioNotificationsUnreadCount = serverUnreadCount) }
            }.onFailure { err ->
                _uiState.update { state ->
                    state.copy(
                        alkemioNotifications = state.alkemioNotifications.map {
                            if (it.id == id) it.copy(isRead = true) else it
                        },
                        alkemioNotificationsUnreadCount = if (state.alkemioNotificationsUnreadCount > 0u) {
                            state.alkemioNotificationsUnreadCount - 1u
                        } else {
                            0u
                        },
                        errorBanner = UserFacingError.message(err),
                    )
                }
            }
        }
    }

    fun toggleNotificationRead(id: String) {
        val item = _uiState.value.alkemioNotifications.firstOrNull { it.id == id } ?: return
        if (item.isRead) markAlkemioNotificationUnread(id) else markAlkemioNotificationRead(id)
    }

    fun toggleSelectedNotificationRead() {
        val id = _uiState.value.selectedNotificationId ?: return
        toggleNotificationRead(id)
    }

    fun markAllAlkemioNotificationsRead() {
        notificationDwellJob?.cancel()
        notificationDwellJob = null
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
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = runCatching { withContext(ioDispatcher) { gw.markAlkemioNotificationsRead(unreadIds) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { serverUnreadCount ->
                _uiState.update { it.copy(alkemioNotificationsUnreadCount = serverUnreadCount) }
            }
        }
    }

    // MARK: - Preferences

    private fun applyAppPreferencesTransition(next: FfiAppPreferences) {
        val wasSpacesEnabled = _uiState.value.appPreferences.experimentalSpacesEnabled
        _uiState.update { it.copy(appPreferences = next) }
        val nowSpacesEnabled = next.experimentalSpacesEnabled
        if (!wasSpacesEnabled && nowSpacesEnabled) {
            activateExperimentalSpaces()
        } else if (wasSpacesEnabled && !nowSpacesEnabled) {
            deactivateExperimentalSpaces()
        }
    }

    fun updateAppPreferences(transform: (FfiAppPreferences) -> FfiAppPreferences) {
        val previous = _uiState.value.appPreferences
        val updated = transform(previous)
        val seq = appPrefsMutationSeq.incrementAndGet()
        applyAppPreferencesTransition(updated)

        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            runCatching {
                withContext(ioDispatcher) { gw.updateAppPreferences(updated) }
            }.onSuccess { persisted ->
                if (sessionEpoch.get() != epoch || appPrefsMutationSeq.get() != seq) return@launch
                applyAppPreferencesTransition(persisted)
            }.onFailure { err ->
                if (sessionEpoch.get() != epoch || appPrefsMutationSeq.get() != seq) return@launch
                applyAppPreferencesTransition(previous)
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    private fun activateExperimentalSpaces() {
        if (_uiState.value.isDemoMode) {
            _uiState.update {
                it.copy(
                    spaces = DemoFixtureFactory.spaces(),
                    continueWorkingItems = DemoFixtureFactory.continueWorkingItems(),
                    platformForum = DemoFixtureFactory.platformForum(),
                    activeForumCategoryId = it.activeForumCategoryId
                        ?: DemoFixtureFactory.platformForum().categories.firstOrNull()?.id,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        loadSpaces(refreshRemote = true)
        loadPlatformForum()
        viewModelScope.launch {
            val drafts = withContext(ioDispatcher) { runCatching { gw.listPostDrafts(null) }.getOrDefault(emptyList()) }
            val watched = withContext(ioDispatcher) { runCatching { gw.listWatchedSpaceRooms(null) }.getOrDefault(emptyList()) }
                .map { it.roomId }.toSet()
            if (sessionEpoch.get() != epoch || !isExperimentalSpacesEnabled) return@launch
            _uiState.update {
                it.copy(
                    spacePostDrafts = drafts,
                    watchedRoomIds = watched,
                )
            }
            ensureSpaceLiveEventsSubscription(gw, epoch)
            syncLiveContext()
        }
    }

    private fun deactivateExperimentalSpaces() {
        if (_uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        // Only tear down Space-owned discussions (`post` / `updates`); preserve open Document (PDF/WOPI/Memo)
        // and Activity notification comment discussions!
        val activeDisc = _uiState.value.activeDiscussion
        val isSpaceDiscussion = activeDisc != null &&
            (activeDisc.ownerTag == "post" || activeDisc.ownerTag == "updates")
        if (isSpaceDiscussion) {
            releaseActiveRoomInterestAsync(slotToClear = activeDisc!!.slot)
        }
        spaceLoadJob?.cancel()
        spaceLoadJob = null
        spacePostsJob?.cancel()
        spacePostsJob = null
        postResponsesJob?.cancel()
        postResponsesJob = null
        spaceMembersJob?.cancel()
        spaceMembersJob = null
        forumLoadJob?.cancel()
        forumLoadJob = null
        draftAutosaveJob?.cancel()
        draftAutosaveJob = null
        alkemioSearchJob?.cancel()
        alkemioSearchJob = null

        // Keep `spaceLiveEventsSub` alive so `NotificationsUnreadCountChanged` keeps updating the Activity badge;
        // clearing `setLiveContext(null, null, null)` tears down all Space/Post/Forum live streams in Rust.
        val gw = currentClient()
        if (gw != null && !_uiState.value.isDemoMode) {
            viewModelScope.launch(ioDispatcher) {
                runCatching { gw.setLiveContext(FfiSpaceLiveContext(null, null, null)) }
            }
        }

        _uiState.update { st ->
            st.copy(
                activeCompactTab = if (st.activeCompactTab == MobileRootTab.Spaces) MobileRootTab.Chats else st.activeCompactTab,
                showTabletSpaces = false,
                showTabletSpacesSwitcher = false,
                activeSpaceLensId = null,
                dockedSpaceMemoId = null,
                activeSpaceDetail = null,
                activeSpaceMembers = emptyList(),
                activeSpaceScope = SpaceScope.ALL,
                activeSpaceStageId = null,
                spacePosts = emptyList(),
                spacePostsEndCursor = null,
                spacePostsHasMore = false,
                isLoadingSpaceLens = false,
                spaceLensError = null,
                showSpaceOutlineSheet = false,
                showSpaceWelcomeSheet = false,
                activeSpacePost = null,
                reviewModeActive = false,
                reviewModeResponses = emptyList(),
                activeResponseIndex = 0,
                spaceReturnTarget = null,
                activeDiscussion = if (isSpaceDiscussion) null else st.activeDiscussion,
                showPhoneDiscussionSheet = if (isSpaceDiscussion) false else st.showPhoneDiscussionSheet,
                showPlatformForum = false,
                platformForum = null,
                activeForumCategoryId = null,
                isLoadingForum = false,
                postComposer = null,
                postDeleteConfirmTarget = null,
                spaceApplicationDialog = null,
                alkemioSearch = AlkemioSearchState(),
            )
        }
    }

    fun setHighContrastEnabled(enabled: Boolean) {
        localPrefs.saveHighContrast(enabled)
        _uiState.update { it.copy(highContrastEnabled = enabled) }
    }

    fun setErrorBanner(message: String?, offerOpenSettings: Boolean = false) {
        _uiState.update {
            it.copy(
                errorBanner = message,
                errorBannerOpenSettings = offerOpenSettings && !message.isNullOrBlank(),
            )
        }
    }

    fun dismissErrorBanner() {
        _uiState.update { it.copy(errorBanner = null, errorBannerOpenSettings = false) }
    }

    // MARK: - LiveKit MatrixRTC Calls

    fun canStartCall(room: FfiRoomSummary?): Boolean {
        if (room == null) return false
        return callTransport.supportsLiveCalls &&
            CallContractHelpers.canStartCallInRoom(room.kind, room.isVirtualContributor)
    }

    fun startOrJoinCall(roomId: String, withVideo: Boolean) {
        val state = _uiState.value
        val room = state.rooms.firstOrNull { it.id == roomId }
            ?: state.allNonArchivedRooms.firstOrNull { it.id == roomId }
            ?: return
        if (!canStartCall(room)) return

        val existingCall = state.activeCall
        if (existingCall != null && existingCall.roomId == roomId) {
            _uiState.update { it.copy(activeCall = existingCall.copy(stageExpanded = true)) }
            return
        }

        // Prod MatrixRTC contract (matching Element Call, Rust 8001888, Apple 80face5, Qt 06005a7):
        // New calls default to callId = "" and joining an active room call reuses room.activeCallId
        // verbatim even when it is "" so Android lands in the exact same LiveKit room.
        val hasExistingRoomCall = room.activeCallMemberships.isNotEmpty() ||
            room.activeCallParticipants.isNotEmpty() ||
            room.activeCallId != null
        val callId = if (hasExistingRoomCall) (room.activeCallId ?: "") else ""
        launchCallJoin(
            roomId = room.id,
            roomTitle = room.title,
            callId = callId,
            withVideo = withVideo,
            shouldSendNotify = !hasExistingRoomCall,
            fromIncomingRingId = null,
        )
    }

    fun acceptIncomingCall(withVideo: Boolean) {
        val ring = _uiState.value.incomingCall ?: return
        val room = _uiState.value.rooms.firstOrNull { it.id == ring.roomId }
            ?: _uiState.value.allNonArchivedRooms.firstOrNull { it.id == ring.roomId }
        if (room != null && !canStartCall(room)) {
            _uiState.update { it.copy(incomingCall = null) }
            return
        }
        launchCallJoin(
            roomId = ring.roomId,
            roomTitle = ring.roomTitle,
            callId = ring.callId,
            withVideo = withVideo,
            shouldSendNotify = false,
            fromIncomingRingId = ring.notificationEventId,
        )
    }

    fun declineIncomingCall() {
        val ring = _uiState.value.incomingCall ?: return
        _uiState.update { it.copy(incomingCall = null) }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching { gw.declineCall(ring.roomId, ring.notificationEventId, ring.callId) }
            }
        }
    }

    private fun launchCallJoin(
        roomId: String,
        roomTitle: String,
        callId: String,
        withVideo: Boolean,
        shouldSendNotify: Boolean,
        fromIncomingRingId: String?,
    ) {
        val attemptId = callAttemptSeq.incrementAndGet()
        // Do NOT cancel the previous callJoinJob abruptly here: let any in-flight joinCall
        // return its joinToken so its superseded-attempt fence rolls it back strictly via
        // leaveCallAttempt(roomId, joinToken) without leaking server-side RTC membership.

        val previousCall = _uiState.value.activeCall
        val myName = _uiState.value.myProfile?.displayName?.takeIf { it.isNotBlank() } ?: ClarityStrings.callsLocalYou
        val myMonogram = _uiState.value.myProfile?.avatarMonogram ?: "ME"
        val myColor = _uiState.value.myProfile?.avatarColorIndex ?: 0u
        val localParticipant = CallParticipantSnapshot(
            id = _uiState.value.myProfile?.id ?: "local",
            displayName = myName,
            avatarMxc = _uiState.value.myProfile?.avatarMxcUri,
            avatarMonogram = myMonogram,
            avatarColorIndex = myColor,
            isLocal = true,
            isSpeaking = false,
            isMuted = false,
            hasCamera = withVideo,
            hasScreenShare = false,
        )

        if (_uiState.value.isDemoMode) {
            clearCallInternalTracking()
            val demoPeers = DemoFixtureFactory.callParticipants(includeScreenShare = false)
            val demoCallTimeline = demoTimelines[roomId]?.toList() ?: DemoFixtureFactory.timeline(roomId)
            seenCallRoomMessageIds.addAll(demoCallTimeline.map { it.id })
            maxSeenCallTimestampMs = demoCallTimeline.maxOfOrNull { it.timestampMs } ?: Long.MIN_VALUE
            hasCallRoomTimelineBaseline = true
            _uiState.update {
                it.copy(
                    incomingCall = null,
                    isCallChatVisible = false,
                    callRoomTimeline = demoCallTimeline,
                    callRoomUnreadCount = 0,
                    callChatComposerText = "",
                    isSendingCallChatMessage = false,
                    activeCall = ActiveCallState(
                        roomId = roomId,
                        roomTitle = roomTitle,
                        callId = callId,
                        joinToken = "demo-join-token",
                        connectionState = FfiCallConnectionState.CONNECTED,
                        stageExpanded = true,
                        layoutMode = FfiCallLayoutMode.GRID,
                        isMicEnabled = true,
                        isCameraEnabled = withVideo,
                        participants = demoPeers,
                    ),
                )
            }
            return
        }

        // Guard null client BEFORE mutating activeCall so a call can never stick in CONNECTING
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        clearCallInternalTracking()

        // Initialize desired mic/camera UI state BEFORE joinCall so user toggles while connecting are preserved
        _uiState.update {
            it.copy(
                incomingCall = if (fromIncomingRingId != null) null else it.incomingCall,
                isCallChatVisible = false,
                callRoomTimeline = emptyList(),
                callRoomUnreadCount = 0,
                callChatComposerText = "",
                isSendingCallChatMessage = false,
                activeCall = ActiveCallState(
                    roomId = roomId,
                    roomTitle = roomTitle,
                    callId = callId,
                    joinToken = null,
                    connectionState = FfiCallConnectionState.CONNECTING,
                    stageExpanded = true,
                    layoutMode = FfiCallLayoutMode.GRID,
                    isMicEnabled = true,
                    isCameraEnabled = withVideo,
                    participants = listOf(localParticipant),
                ),
            )
        }
        fetchCallRoomMembersIfNeeded(roomId)
        hydrateCallRoomTimeline(roomId = roomId, fetchRemoteHistory = false)

        callJoinJob = viewModelScope.launch {
            // Tear down any previous call strictly via leaveCallAttempt(roomId, joinToken)
            if (previousCall != null) {
                callServiceController.stopCallService()
                runCatching { callTransport.disconnect() }
                previousCall.joinToken?.let { prevToken ->
                    withContext(ioDispatcher) {
                        runCatching { gw.leaveCallAttempt(previousCall.roomId, prevToken) }
                    }
                }
            }

            if (sessionEpoch.get() != epoch || callAttemptSeq.get() != attemptId) return@launch

            // Re-check incoming ring validity if this join came from an incoming ring (expired/cancelled during teardown)
            if (fromIncomingRingId != null && _uiState.value.activeCall?.callId != callId) {
                return@launch
            }

            val join = try {
                withContext(ioDispatcher) { gw.joinCall(roomId, callId) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (sessionEpoch.get() == epoch && callAttemptSeq.get() == attemptId) {
                    clearCallStateOnTeardown(errorBanner = UserFacingError.message(e))
                }
                return@launch
            }

            // If superseded while joinCall was in flight, roll back strictly with this attempt's joinToken
            if (sessionEpoch.get() != epoch || callAttemptSeq.get() != attemptId) {
                withContext(NonCancellable + ioDispatcher) {
                    runCatching { gw.leaveCallAttempt(roomId, join.joinToken) }
                }
                return@launch
            }

            val desiredMic = _uiState.value.activeCall?.isMicEnabled ?: true
            val desiredCamera = _uiState.value.activeCall?.isCameraEnabled ?: withVideo
            _uiState.update { state ->
                state.copy(activeCall = state.activeCall?.copy(joinToken = join.joinToken))
            }

            callServiceController.startCallService(
                roomTitle = roomTitle,
                includeCamera = desiredCamera,
                includeScreenShare = false,
            )

            try {
                callTransport.connect(
                    livekitUrl = join.livekitUrl,
                    jwt = join.jwt,
                    enableMic = desiredMic,
                    enableCamera = desiredCamera,
                )
            } catch (e: CancellationException) {
                callServiceController.stopCallService()
                withContext(NonCancellable + ioDispatcher) {
                    runCatching { gw.leaveCallAttempt(roomId, join.joinToken) }
                }
                throw e
            } catch (e: Exception) {
                callServiceController.stopCallService()
                withContext(NonCancellable + ioDispatcher) {
                    runCatching { gw.leaveCallAttempt(roomId, join.joinToken) }
                }
                if (sessionEpoch.get() == epoch && callAttemptSeq.get() == attemptId) {
                    clearCallStateOnTeardown(errorBanner = UserFacingError.message(e))
                }
                return@launch
            }

            if (sessionEpoch.get() != epoch || callAttemptSeq.get() != attemptId) {
                callServiceController.stopCallService()
                runCatching { callTransport.disconnect() }
                withContext(NonCancellable + ioDispatcher) {
                    runCatching { gw.leaveCallAttempt(roomId, join.joinToken) }
                }
                return@launch
            }

            // Re-apply latest desired mic/camera toggles made while LiveKit was connecting
            val postMic = _uiState.value.activeCall?.isMicEnabled ?: desiredMic
            val postCamera = _uiState.value.activeCall?.isCameraEnabled ?: desiredCamera
            if (postMic != desiredMic) runCatching { callTransport.setMicEnabled(postMic) }
            if (postCamera != desiredCamera) runCatching { callTransport.setCameraEnabled(postCamera) }

            _uiState.update { state ->
                state.copy(
                    activeCall = state.activeCall?.copy(
                        connectionState = FfiCallConnectionState.CONNECTED,
                    ),
                )
            }

            if (shouldSendNotify) {
                withContext(ioDispatcher) {
                    runCatching { gw.sendCallNotify(roomId, callId, join.joinToken, withVideo) }
                }
            }
        }
    }

    fun leaveActiveCall() {
        val current = _uiState.value.activeCall ?: return
        callAttemptSeq.incrementAndGet()
        callJoinJob?.cancel()
        callJoinJob = null
        callServiceController.stopCallService()
        clearCallStateOnTeardown()
        maybeMarkSelectedRoomRead()
        maybeMarkOpenThreadRead()

        if (_uiState.value.isDemoMode) return
        val gw = currentClient()
        viewModelScope.launch {
            runCatching { callTransport.disconnect() }
            if (gw != null && current.joinToken != null) {
                withContext(ioDispatcher) {
                    runCatching { gw.leaveCallAttempt(current.roomId, current.joinToken) }
                }
            }
        }
    }

    fun setCallStageExpanded(expanded: Boolean) {
        _uiState.update { state ->
            state.copy(activeCall = state.activeCall?.copy(stageExpanded = expanded))
        }
        if (!expanded) {
            maybeMarkSelectedRoomRead()
            maybeMarkOpenThreadRead()
        }
    }

    fun toggleCallMic() {
        val call = _uiState.value.activeCall ?: return
        val next = !call.isMicEnabled
        _uiState.update { state ->
            state.copy(
                activeCall = state.activeCall?.copy(
                    isMicEnabled = next,
                    participants = state.activeCall.participants.map {
                        if (it.isLocal) it.copy(isMuted = !next) else it
                    },
                ),
            )
        }
        if (!_uiState.value.isDemoMode) {
            viewModelScope.launch {
                runCatching { callTransport.setMicEnabled(next) }
            }
        }
    }

    fun toggleCallCamera() {
        val call = _uiState.value.activeCall ?: return
        val next = !call.isCameraEnabled
        _uiState.update { state ->
            state.copy(
                activeCall = state.activeCall?.copy(
                    isCameraEnabled = next,
                    participants = state.activeCall.participants.map {
                        if (it.isLocal) it.copy(hasCamera = next) else it
                    },
                ),
            )
        }
        if (!_uiState.value.isDemoMode) {
            callServiceController.startCallService(
                roomTitle = call.roomTitle,
                includeCamera = next,
                includeScreenShare = call.isScreenSharing,
            )
            viewModelScope.launch {
                runCatching { callTransport.setCameraEnabled(next) }
            }
        }
    }

    fun flipCallCamera() {
        if (_uiState.value.activeCall?.isCameraEnabled != true || _uiState.value.isDemoMode) return
        viewModelScope.launch {
            runCatching { callTransport.flipCamera() }
        }
    }

    fun startCallScreenShare(permissionResultData: Intent) {
        val call = _uiState.value.activeCall ?: return
        val prevLayoutMode = call.layoutMode
        val prevPreShareLayout = preShareCallLayoutMode
        _uiState.update { state ->
            val current = state.activeCall ?: return@update state
            val updatedParticipants = current.participants.map {
                if (it.isLocal) it.copy(hasScreenShare = true) else it
            }
            val reconciled = reconcileActiveCallScreenShareLayout(
                current = current.copy(isScreenSharing = true),
                participants = updatedParticipants,
            )
            state.copy(activeCall = reconciled)
        }
        if (!_uiState.value.isDemoMode) {
            callServiceController.startCallService(
                roomTitle = call.roomTitle,
                includeCamera = call.isCameraEnabled,
                includeScreenShare = true,
            )
            viewModelScope.launch {
                runCatching { callTransport.startScreenShare(permissionResultData) }
                    .onFailure { err ->
                        val liveCall = _uiState.value.activeCall
                        if (liveCall != null &&
                            liveCall.roomId == call.roomId &&
                            liveCall.joinToken == call.joinToken
                        ) {
                            callServiceController.startCallService(
                                roomTitle = liveCall.roomTitle,
                                includeCamera = liveCall.isCameraEnabled,
                                includeScreenShare = false,
                            )
                        }
                        _uiState.update { st ->
                            val cur = st.activeCall
                            st.copy(
                                activeCall = if (cur != null &&
                                    cur.roomId == call.roomId &&
                                    cur.joinToken == call.joinToken
                                ) {
                                    val rolledBack = cur.participants.map {
                                        if (it.isLocal) it.copy(hasScreenShare = false) else it
                                    }
                                    val remainingSharer = rolledBack.firstOrNull { it.hasScreenShare }
                                    activeScreenSharePresenterId = remainingSharer?.id
                                    preShareCallLayoutMode = if (remainingSharer != null) prevPreShareLayout else null
                                    cur.copy(
                                        isScreenSharing = false,
                                        sharingSourceTitle = remainingSharer?.let { formatScreenShareTitle(it) },
                                        layoutMode = if (remainingSharer != null) {
                                            prevLayoutMode
                                        } else {
                                            prevPreShareLayout ?: FfiCallLayoutMode.GRID
                                        },
                                        participants = rolledBack,
                                    )
                                } else {
                                    cur
                                },
                                errorBanner = UserFacingError.message(err),
                            )
                        }
                    }
            }
        }
    }

    fun stopCallScreenShare() {
        val call = _uiState.value.activeCall ?: return
        _uiState.update { state ->
            val current = state.activeCall ?: return@update state
            val updatedParticipants = current.participants.map {
                if (it.isLocal) it.copy(hasScreenShare = false) else it
            }
            val reconciled = reconcileActiveCallScreenShareLayout(
                current = current.copy(isScreenSharing = false),
                participants = updatedParticipants,
            )
            state.copy(activeCall = reconciled)
        }
        if (!_uiState.value.isDemoMode) {
            callServiceController.startCallService(
                roomTitle = call.roomTitle,
                includeCamera = call.isCameraEnabled,
                includeScreenShare = false,
            )
            viewModelScope.launch {
                runCatching { callTransport.stopScreenShare() }
            }
        }
    }

    fun selectCallAudioRoute(route: CallAudioRoute) {
        _uiState.update { state ->
            state.copy(activeCall = state.activeCall?.copy(activeAudioRoute = route))
        }
        callTransport.selectAudioRoute(route)
    }

    fun setCallLayoutMode(mode: FfiCallLayoutMode) {
        _uiState.update { state ->
            state.copy(activeCall = state.activeCall?.copy(layoutMode = mode))
        }
    }

    private fun clearCallInternalTracking() {
        activeScreenSharePresenterId = null
        preShareCallLayoutMode = null
        callRoomTimelineRefreshJob?.cancel()
        callRoomTimelineRefreshJob = null
        seenCallRoomMessageIds.clear()
        hasCallRoomTimelineBaseline = false
        maxSeenCallTimestampMs = Long.MIN_VALUE
    }

    private fun clearCallStateOnTeardown(errorBanner: String? = null) {
        clearCallInternalTracking()
        _uiState.update {
            it.copy(
                activeCall = null,
                isCallChatVisible = false,
                callRoomTimeline = emptyList(),
                callRoomUnreadCount = 0,
                callChatComposerText = "",
                isSendingCallChatMessage = false,
                errorBanner = errorBanner ?: it.errorBanner,
            )
        }
    }

    fun toggleCallChat() {
        setCallChatVisible(!_uiState.value.isCallChatVisible)
    }

    fun setCallChatVisible(visible: Boolean) {
        val call = _uiState.value.activeCall
        if (visible && call == null) return
        if (visible) {
            seenCallRoomMessageIds.addAll(_uiState.value.callRoomTimeline.map { it.id })
            _uiState.value.callRoomTimeline.maxOfOrNull { it.timestampMs }?.let { maxTs ->
                if (maxTs > maxSeenCallTimestampMs) maxSeenCallTimestampMs = maxTs
            }
        }
        _uiState.update { st ->
            st.copy(
                isCallChatVisible = visible,
                callRoomUnreadCount = if (visible) 0 else st.callRoomUnreadCount,
            )
        }
        if (visible && call != null) {
            hydrateCallRoomTimeline(roomId = call.roomId, fetchRemoteHistory = true)
        }
    }

    fun updateCallChatComposerText(text: String) {
        _uiState.update { it.copy(callChatComposerText = text) }
    }

    fun sendCallRoomMessage(text: String = _uiState.value.callChatComposerText) {
        val state = _uiState.value
        val call = state.activeCall ?: return
        if (state.isSendingCallChatMessage) return
        val plain = text.trim()
        if (plain.isEmpty()) return

        if (state.isDemoMode) {
            val myId = state.myProfile?.id ?: DemoFixtureFactory.MY_ACTOR_ID
            val myName = state.myProfile?.displayName ?: "You"
            val list = demoTimelines.getOrPut(call.roomId) { DemoFixtureFactory.timeline(call.roomId).toMutableList() }
            val lastItem = list.lastOrNull()
            val newItem = FfiTimelineItem(
                id = "demo-call-msg-${UUID.randomUUID()}",
                matrixEventId = "\$demo-call-${System.currentTimeMillis()}",
                roomId = call.roomId,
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
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
                isGroupedWithPrevious = lastItem?.senderId == myId,
                startsNewDayUtc = false,
            )
            list.add(newItem)
            seenCallRoomMessageIds.add(newItem.id)
            _uiState.update { st ->
                st.copy(
                    callChatComposerText = if (st.callChatComposerText == text) "" else st.callChatComposerText,
                    callRoomTimeline = list.toList(),
                    timeline = if (st.selectedRoomId == call.roomId) list.toList() else st.timeline,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val roomId = call.roomId
        val attemptId = callAttemptSeq.get()
        fun isSameCall(): Boolean {
            val cur = _uiState.value.activeCall
            return sessionEpoch.get() == epoch &&
                callAttemptSeq.get() == attemptId &&
                cur != null &&
                cur.roomId == roomId
        }
        _uiState.update { it.copy(isSendingCallChatMessage = true) }
        viewModelScope.launch {
            try {
                val result = runCatching {
                    withContext(ioDispatcher) {
                        gw.sendTextMessage(roomUuid = roomId, plain = plain)
                    }
                }
                if (result.isFailure) {
                    if (isSameCall()) {
                        // Preserve callChatComposerText cleanly so user can retry without re-typing
                        _uiState.update {
                            it.copy(errorBanner = UserFacingError.message(result.exceptionOrNull()!!))
                        }
                    }
                    return@launch
                }
                if (isSameCall()) {
                    _uiState.update { st ->
                        st.copy(
                            callChatComposerText = if (st.callChatComposerText == text) "" else st.callChatComposerText,
                        )
                    }
                    hydrateCallRoomTimeline(roomId = roomId, fetchRemoteHistory = false)
                }
                if (sessionEpoch.get() == epoch && _uiState.value.selectedRoomId == roomId) {
                    refreshTimelineFromCache(roomId)
                }
                if (sessionEpoch.get() == epoch) {
                    refreshRoomsFromCache()
                }
            } finally {
                if (isSameCall()) {
                    _uiState.update { it.copy(isSendingCallChatMessage = false) }
                }
            }
        }
    }

    private fun hydrateCallRoomTimeline(
        roomId: String,
        fetchRemoteHistory: Boolean,
    ) {
        if (_uiState.value.isDemoMode) {
            val items = demoTimelines[roomId]?.toList() ?: DemoFixtureFactory.timeline(roomId)
            applyCallRoomTimelineSnapshot(roomId = roomId, items = items)
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        callRoomTimelineRefreshJob?.cancel()
        callRoomTimelineRefreshJob = viewModelScope.launch {
            val cached = withContext(ioDispatcher) {
                runCatching { gw.cachedTimeline(roomId, null, DEFAULT_TIMELINE_LIMIT) }.getOrNull()
            }
            if (cached != null && sessionEpoch.get() == epoch && _uiState.value.activeCall?.roomId == roomId) {
                applyCallRoomTimelineSnapshot(roomId = roomId, items = cached)
            }
            if (!fetchRemoteHistory) return@launch
            runCatching {
                withContext(ioDispatcher) { gw.fetchRoomHistory(roomId, null, 50u) }
            }
            if (sessionEpoch.get() != epoch || _uiState.value.activeCall?.roomId != roomId) return@launch
            val fresh = withContext(ioDispatcher) {
                runCatching { gw.cachedTimeline(roomId, null, DEFAULT_TIMELINE_LIMIT) }.getOrNull()
            } ?: return@launch
            if (sessionEpoch.get() == epoch && _uiState.value.activeCall?.roomId == roomId) {
                applyCallRoomTimelineSnapshot(roomId = roomId, items = fresh)
            }
        }
    }

    private fun applyCallRoomTimelineSnapshot(
        roomId: String,
        items: List<FfiTimelineItem>,
    ) {
        val currentState = _uiState.value
        val activeCall = currentState.activeCall
        if (activeCall?.roomId != roomId) return
        val unreadDelta = if (!hasCallRoomTimelineBaseline) {
            hasCallRoomTimelineBaseline = true
            if (items.isEmpty() && maxSeenCallTimestampMs == Long.MIN_VALUE) {
                maxSeenCallTimestampMs = activeCall.startedAtMs
            }
            0
        } else if (currentState.isCallChatVisible) {
            0
        } else {
            val myId = currentState.myProfile?.id
            // Count ONLY unseen non-own SENT messages strictly AFTER the newest already-seen
            // message so older history backfills never inflate the in-call chat unread badge.
            val lastSeenIdx = items.indexOfLast { it.id in seenCallRoomMessageIds }
            val tailCandidates = if (lastSeenIdx >= 0) {
                items.drop(lastSeenIdx + 1)
            } else {
                items.filter { it.timestampMs > maxSeenCallTimestampMs }
            }
            tailCandidates.count {
                it.id !in seenCallRoomMessageIds &&
                    it.senderId != myId &&
                    it.sendState == FfiSendState.SENT
            }
        }
        seenCallRoomMessageIds.addAll(items.map { it.id })
        items.maxOfOrNull { it.timestampMs }?.let { maxTs ->
            if (maxTs > maxSeenCallTimestampMs) {
                maxSeenCallTimestampMs = maxTs
            }
        }
        _uiState.update { st ->
            if (st.activeCall?.roomId != roomId) return@update st
            st.copy(
                callRoomTimeline = items,
                callRoomUnreadCount = if (st.isCallChatVisible) 0 else st.callRoomUnreadCount + unreadDelta,
            )
        }
    }

    private fun formatScreenShareTitle(sharer: CallParticipantSnapshot): String =
        if (sharer.isLocal) {
            "Your screen"
        } else {
            ClarityStrings.callsScreenShareTile.replace("{name}", sharer.displayName)
        }

    private fun reconcileActiveCallScreenShareLayout(
        current: ActiveCallState,
        participants: List<CallParticipantSnapshot>,
    ): ActiveCallState {
        val sharer = participants.firstOrNull { it.hasScreenShare }
        val hadActiveShare = activeScreenSharePresenterId != null
        val hasActiveShare = sharer != null
        val presenterChanged = sharer != null &&
            activeScreenSharePresenterId != null &&
            sharer.id != activeScreenSharePresenterId
        val transition = CallContractHelpers.reconcileCallLayoutForScreenShare(
            currentLayout = current.layoutMode,
            preShareLayout = preShareCallLayoutMode,
            hadActiveShare = hadActiveShare,
            hasActiveShare = hasActiveShare,
            presenterChanged = presenterChanged,
        )
        activeScreenSharePresenterId = sharer?.id
        preShareCallLayoutMode = transition.preShareLayout
        return current.copy(
            participants = participants,
            layoutMode = transition.layoutMode,
            sharingSourceTitle = sharer?.let { formatScreenShareTitle(it) },
        )
    }

    fun attachCallVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {
        callTransport.attachVideoRenderer(participantId, isScreenShare, renderer)
    }

    fun detachCallVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {
        callTransport.detachVideoRenderer(participantId, isScreenShare, renderer)
    }

    fun detachAndReleaseCallVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {
        callTransport.detachAndReleaseVideoRenderer(participantId, isScreenShare, renderer)
    }

    private fun handleCallTransportEvent(event: CallTransportEvent) {
        when (event) {
            CallTransportEvent.Connected, CallTransportEvent.Reconnected -> {
                _uiState.update { st ->
                    st.copy(activeCall = st.activeCall?.copy(connectionState = FfiCallConnectionState.CONNECTED))
                }
            }
            CallTransportEvent.Reconnecting -> {
                _uiState.update { st ->
                    st.copy(activeCall = st.activeCall?.copy(connectionState = FfiCallConnectionState.RECONNECTING))
                }
            }
            is CallTransportEvent.Disconnected -> {
                val active = _uiState.value.activeCall ?: return
                callServiceController.stopCallService()
                clearCallStateOnTeardown()
                maybeMarkSelectedRoomRead()
                maybeMarkOpenThreadRead()
                val gw = currentClient()
                if (gw != null && active.joinToken != null) {
                    viewModelScope.launch {
                        withContext(ioDispatcher) {
                            runCatching { gw.leaveCallAttempt(active.roomId, active.joinToken) }
                        }
                    }
                }
            }
            is CallTransportEvent.ParticipantsChanged -> {
                var needsMemberFetchRoomId: String? = null
                _uiState.update { st ->
                    val current = st.activeCall ?: return@update st
                    val resolvedParticipants = resolveCallParticipants(
                        participants = event.participants,
                        roomId = current.roomId,
                        state = st,
                    )
                    if (!callRoomMembersByRoomId.containsKey(current.roomId) &&
                        event.participants.any { p ->
                            !p.isLocal && needsCallDisplayNameResolution(
                                p.displayName,
                                p.id,
                                extractActorIdFromCallIdentity(p.id),
                            )
                        }
                    ) {
                        needsMemberFetchRoomId = current.roomId
                    }
                    val reconciled = reconcileActiveCallScreenShareLayout(
                        current = current,
                        participants = resolvedParticipants,
                    )
                    st.copy(activeCall = reconciled)
                }
                needsMemberFetchRoomId?.let { fetchCallRoomMembersIfNeeded(it) }
            }
            is CallTransportEvent.AudioRoutesChanged -> {
                _uiState.update { st ->
                    st.copy(
                        activeCall = st.activeCall?.copy(
                            availableAudioRoutes = event.available,
                            activeAudioRoute = event.active,
                        ),
                    )
                }
            }
            is CallTransportEvent.Error -> {
                _uiState.update { st ->
                    st.copy(
                        activeCall = st.activeCall?.copy(
                            connectionState = FfiCallConnectionState.FAILED,
                            errorMessage = event.message,
                        ),
                        errorBanner = event.message,
                    )
                }
            }
        }
    }

    private fun fetchCallRoomMembersIfNeeded(roomId: String) {
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        if (!callMemberFetchInFlight.add(roomId)) return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            try {
                val members = withContext(ioDispatcher) {
                    runCatching { gw.listMembers(roomId) }.getOrNull()
                } ?: return@launch
                if (sessionEpoch.get() != epoch) return@launch
                callRoomMembersByRoomId[roomId] = members
                _uiState.update { st ->
                    val call = st.activeCall?.takeIf { it.roomId == roomId } ?: return@update st
                    val resolved = resolveCallParticipants(call.participants, roomId, st)
                    val sharer = resolved.firstOrNull { it.hasScreenShare }
                    st.copy(
                        activeCall = call.copy(
                            participants = resolved,
                            sharingSourceTitle = sharer?.let {
                                if (it.isLocal) "Your screen" else "${it.displayName}'s screen"
                            },
                        ),
                    )
                }
            } finally {
                callMemberFetchInFlight.remove(roomId)
            }
        }
    }

    private fun resolveCallParticipants(
        participants: List<CallParticipantSnapshot>,
        roomId: String,
        state: AlkemioUiState,
    ): List<CallParticipantSnapshot> {
        val members = buildList {
            callRoomMembersByRoomId[roomId]?.let { addAll(it) }
            if (state.selectedRoomId == roomId) addAll(state.roomMembers)
        }
        val callRoom = state.rooms.firstOrNull { it.id == roomId }
        val isDirectRoom = callRoom?.kind == FfiRoomKind.DIRECT

        return participants.map { participant ->
            if (participant.isLocal) {
                val profile = state.myProfile
                val localActorId = extractActorIdFromCallIdentity(participant.id)
                val needsLocalName = needsCallDisplayNameResolution(participant.displayName, participant.id, localActorId) ||
                    participant.displayName.equals("You", ignoreCase = true)
                val resolvedName = if (needsLocalName) {
                    profile?.displayName?.takeIf { it.isNotBlank() } ?: ClarityStrings.callsLocalYou
                } else {
                    participant.displayName
                }
                return@map participant.copy(
                    displayName = resolvedName,
                    avatarMxc = participant.avatarMxc ?: profile?.avatarMxcUri,
                    avatarMonogram = profile?.avatarMonogram?.takeIf { it.isNotBlank() }
                        ?: UserFacingError.participantInitials(resolvedName),
                    avatarColorIndex = profile?.avatarColorIndex ?: participant.avatarColorIndex,
                )
            }

            val actorId = extractActorIdFromCallIdentity(participant.id)
            val needsName = needsCallDisplayNameResolution(participant.displayName, participant.id, actorId)
            val matchedMember = members.firstOrNull { m ->
                extractActorIdFromCallIdentity(m.actorId) == actorId ||
                    extractActorIdFromCallIdentity(m.matrixUserId) == actorId
            }
            val matchedDir = if (matchedMember == null) {
                state.directorySearchResults.firstOrNull { u ->
                    extractActorIdFromCallIdentity(u.actorId) == actorId ||
                        extractActorIdFromCallIdentity(u.matrixUserId) == actorId
                }
            } else {
                null
            }
            val matchedSender = if (matchedMember == null && matchedDir == null) {
                state.timeline.firstOrNull { item ->
                    extractActorIdFromCallIdentity(item.senderId) == actorId &&
                        !item.senderName.isNullOrBlank()
                }
            } else {
                null
            }

            val candidateName = matchedMember?.displayName?.takeIf { it.isNotBlank() }
                ?: matchedDir?.displayName?.takeIf { it.isNotBlank() }
                ?: matchedSender?.senderName?.takeIf { it.isNotBlank() }
                ?: callRoom?.takeIf { isDirectRoom }?.title?.takeIf {
                    it.isNotBlank() && !needsCallDisplayNameResolution(it, participant.id, actorId)
                }

            val finalName = when {
                !needsName -> participant.displayName
                candidateName != null -> candidateName
                else -> "Participant"
            }
            val finalAvatarMxc = participant.avatarMxc
                ?: matchedMember?.avatarMxc
                ?: matchedDir?.avatarMxc
                ?: matchedSender?.senderAvatarMxc
                ?: callRoom?.takeIf { isDirectRoom }?.avatarMxc
            val finalMonogram = matchedMember?.avatarMonogram?.takeIf { it.isNotBlank() }
                ?: matchedDir?.avatarMonogram?.takeIf { it.isNotBlank() }
                ?: matchedSender?.senderAvatarMonogram?.takeIf { it.isNotBlank() }
                ?: callRoom?.takeIf { isDirectRoom }?.avatarMonogram?.takeIf { it.isNotBlank() }
                ?: UserFacingError.participantInitials(finalName)
            val finalColor = matchedMember?.avatarColorIndex
                ?: matchedDir?.avatarColorIndex
                ?: matchedSender?.senderAvatarColorIndex
                ?: callRoom?.takeIf { isDirectRoom }?.avatarColorIndex
                ?: participant.avatarColorIndex

            participant.copy(
                displayName = finalName,
                avatarMxc = finalAvatarMxc,
                avatarMonogram = finalMonogram,
                avatarColorIndex = finalColor,
            )
        }
    }

    // MARK: - Notifications, Push Registration & Deep-Link Routing

    fun shouldPromptNotificationsPermission(): Boolean {
        val state = _uiState.value
        return state.sessionState == SessionState.SignedIn &&
            !state.isDemoMode &&
            !localPrefs.loadNotificationsPermissionPrompted()
    }

    fun markNotificationsPermissionPrompted() {
        localPrefs.saveNotificationsPermissionPrompted(true)
    }

    fun onPushTokenRefreshed(token: String) {
        val gw = currentClient() ?: return
        if (_uiState.value.sessionState != SessionState.SignedIn || _uiState.value.isDemoMode) return
        viewModelScope.launch {
            withContext(ioDispatcher) {
                pushTokenRegistrar.registerToken(gw, token)
            }
        }
    }

    fun onAppResumed() {
        isAppForeground = true
        val gw = currentClient() ?: return
        if (_uiState.value.sessionState != SessionState.SignedIn || _uiState.value.isDemoMode) return
        maybeMarkSelectedRoomRead()
        maybeMarkOpenThreadRead()
        viewModelScope.launch {
            withContext(ioDispatcher) {
                pushTokenRegistrar.syncCurrentToken(gw)
                pushTokenRegistrar.resetBadge(gw)
            }
        }
    }

    fun onAppPaused() {
        isAppForeground = false
        readMarkerJob?.cancel()
        readMarkerJob = null
        inFlightReadMarkerKey = null
        cancelInFlightThreadReadMarkers(clearLastMarked = false)
    }

    fun setTimelineAtBottom(roomId: String, atBottom: Boolean) {
        if (_uiState.value.selectedRoomId != roomId) return
        val wasAtBottom = isTimelineAtBottom
        isTimelineAtBottom = atBottom
        if (atBottom) {
            if (!wasAtBottom && suppressedAutoReadKey?.first == roomId) {
                suppressedAutoReadKey = null
            }
            maybeMarkSelectedRoomRead()
        }
    }

    /**
     * Foreground- and bottom-gated live-tail read marker sender:
     * - Marks the selected room read only when the app is in foreground AND the timeline is at bottom.
     * - Deduplicates per `(roomId, latestSentId)` so redundant cache refreshes never spam read markers.
     */
    private fun maybeMarkSelectedRoomRead() {
        val state = _uiState.value
        if (state.isDemoMode || state.sessionState != SessionState.SignedIn) return
        if (!isAppForeground || !isTimelineAtBottom) return
        if (state.showTabletActivityFeed ||
            state.activeCompactTab != MobileRootTab.Chats ||
            state.callSurfaceMode == FfiCallSurfaceMode.STAGE ||
            state.activePhoneMemoId != null ||
            state.activePhoneBoardId != null
        ) {
            return
        }
        val roomId = state.selectedRoomId ?: return
        val gw = currentClient() ?: return
        val room = state.rooms.firstOrNull { it.id == roomId }
            ?: state.allNonArchivedRooms.firstOrNull { it.id == roomId }
        val latestSent = state.timeline.lastOrNull { it.sendState == FfiSendState.SENT }
        val latestSentId = latestSent?.id ?: room?.lastMessageId ?: return
        val key = roomId to latestSentId
        if (suppressedAutoReadKey == key) return
        val needsRead = when {
            room == null -> true
            room.unreadCount > 0u -> true
            room.isMarkedUnread -> true
            room.fullyReadEventId != latestSentId &&
                (latestSent == null || room.fullyReadEventId != latestSent.matrixEventId) -> true
            else -> false
        }
        if (!needsRead) return
        if (inFlightReadMarkerKey == key || lastSentReadMarkerKey == key) return
        val epoch = sessionEpoch.get()
        readMarkerJob?.cancel()
        inFlightReadMarkerKey = key
        readMarkerJob = viewModelScope.launch {
            try {
                val marked = withContext(ioDispatcher) {
                    runCatching { gw.markRoomAsRead(roomId) }.getOrDefault(false)
                }
                if (sessionEpoch.get() == epoch && _uiState.value.selectedRoomId == roomId) {
                    if (marked) {
                        lastSentReadMarkerKey = key
                        refreshRoomsFromCache()
                    }
                }
            } finally {
                if (inFlightReadMarkerKey == key) {
                    inFlightReadMarkerKey = null
                }
            }
        }
    }

    private fun cancelInFlightThreadReadMarkers(clearLastMarked: Boolean) {
        threadReadMarkerJobs.values.forEach { it.cancel() }
        threadReadMarkerJobs.clear()
        inFlightThreadReadKeys.clear()
        if (clearLastMarked) {
            lastMarkedThreadReadByKey.clear()
        }
    }

    private fun clearThreadReadTrackingFor(roomId: String, rootId: String) {
        val key = "$roomId|$rootId"
        threadReadMarkerJobs.remove(key)?.cancel()
        inFlightThreadReadKeys.remove(key)
        lastMarkedThreadReadByKey.remove(key)
    }

    private fun refreshOpenThreadFromCache(roomId: String, rootId: String) {
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        threadRefreshJob?.cancel()
        threadRefreshJob = viewModelScope.launch {
            val items = withContext(ioDispatcher) {
                runCatching { gw.cachedThread(roomId, rootId, 60u) }.getOrNull()
            } ?: return@launch
            val state = _uiState.value
            if (sessionEpoch.get() == epoch &&
                state.selectedRoomId == roomId &&
                state.inspectorMode is InspectorMode.Thread &&
                state.activeThreadRoot?.id == rootId
            ) {
                _uiState.update { it.copy(threadReplies = items) }
                maybeMarkOpenThreadRead()
            }
        }
    }

    /**
     * Foreground- and active-thread-gated thread-scoped read receipt sender (R1):
     * - Sends `markRead(roomId, latestReply.id, isPrivate = false, threadRootUuid = root.id)`
     *   when the app is in foreground, the thread pane is actively visible, and the thread has
     *   at least one `.SENT` reply (`id != root.id`).
     * - Deduplicates per `"$roomId|$rootId"` against both last-marked event ID and in-flight requests.
     */
    private fun maybeMarkOpenThreadRead() {
        val state = _uiState.value
        if (state.isDemoMode || state.sessionState != SessionState.SignedIn) return
        if (!isAppForeground) return
        if (state.showTabletActivityFeed ||
            state.activeCompactTab != MobileRootTab.Chats ||
            state.callSurfaceMode == FfiCallSurfaceMode.STAGE ||
            state.activePhoneMemoId != null ||
            state.activePhoneBoardId != null
        ) {
            return
        }
        val threadMode = state.inspectorMode as? InspectorMode.Thread ?: return
        val root = state.activeThreadRoot ?: return
        val roomId = state.selectedRoomId ?: return
        if (root.roomId != roomId || threadMode.rootMessageId != root.id) return
        val latestReply = state.threadReplies.lastOrNull {
            it.sendState == FfiSendState.SENT && it.id != root.id
        } ?: return
        val gw = currentClient() ?: return
        val key = "$roomId|${root.id}"
        if (lastMarkedThreadReadByKey[key] == latestReply.id || key in inFlightThreadReadKeys) return
        val epoch = sessionEpoch.get()
        inFlightThreadReadKeys.add(key)
        var currentJob: Job? = null
        currentJob = viewModelScope.launch {
            var succeeded = false
            try {
                withContext(ioDispatcher) {
                    gw.markRead(
                        roomUuid = roomId,
                        eventUuid = latestReply.id,
                        isPrivate = false,
                        threadRootUuid = root.id,
                    )
                }
                succeeded = true
                if (sessionEpoch.get() == epoch &&
                    _uiState.value.selectedRoomId == roomId &&
                    _uiState.value.activeThreadRoot?.id == root.id
                ) {
                    lastMarkedThreadReadByKey[key] = latestReply.id
                    refreshRoomsFromCache()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // Leave lastMarkedThreadReadByKey unchanged so subsequent triggers retry cleanly.
            } finally {
                inFlightThreadReadKeys.remove(key)
                if (threadReadMarkerJobs[key] === currentJob) {
                    threadReadMarkerJobs.remove(key)
                }
            }
            if (succeeded &&
                sessionEpoch.get() == epoch &&
                _uiState.value.selectedRoomId == roomId &&
                _uiState.value.inspectorMode is InspectorMode.Thread &&
                _uiState.value.activeThreadRoot?.id == root.id
            ) {
                val newestSent = _uiState.value.threadReplies.lastOrNull {
                    it.sendState == FfiSendState.SENT && it.id != root.id
                }
                if (newestSent != null && newestSent.id != lastMarkedThreadReadByKey[key]) {
                    maybeMarkOpenThreadRead()
                }
            }
        }
        if (currentJob.isActive) {
            threadReadMarkerJobs[key] = currentJob
        }
    }

    fun handleNotificationDeepLink(roomId: String?, rawUrl: String?) {
        if (_uiState.value.sessionState != SessionState.SignedIn) {
            pendingDeepLinkRoomId = roomId?.takeIf { it.isNotBlank() }
            pendingDeepLinkUrl = rawUrl?.takeIf { it.isNotBlank() }
            return
        }
        applyNotificationDeepLink(roomId, rawUrl)
    }

    private fun applyNotificationDeepLink(roomId: String?, rawUrl: String?) {
        if (!roomId.isNullOrBlank()) {
            selectRoom(roomId)
            return
        }
        val trimmed = rawUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return
        val homeserver = _uiState.value.connectionConfig.homeserverUrl
        when (val target = PushDeepLinkRouter.routeUrl(trimmed, homeserver)) {
            is PushDeepLinkTarget.OpenChat -> selectRoom(target.roomId)
            is PushDeepLinkTarget.OpenExternalUrl -> openLink(target.url)
            PushDeepLinkTarget.None -> {}
        }
    }

    fun consumePendingExternalBrowserUrl() {
        _uiState.update { it.copy(pendingExternalBrowserUrl = null) }
    }

    // MARK: - Internal Rust Wiring & Single-Flight Coalesced Cache Refresh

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
                    viewModelScope.launch { handleCoreEvent(event, epoch) }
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
        val initialPresence = withContext(ioDispatcher) {
            runCatching { gw.cachedActorPresence() }.getOrDefault(emptyList())
        }.associate { it.actorId to it.presence }
        val initialOpenedMentionIds = withContext(ioDispatcher) {
            runCatching { gw.listOpenedActivityItemIds() }.getOrDefault(emptyList())
        }.toSet()
        val initialDrafts = if (prefs.experimentalSpacesEnabled) {
            withContext(ioDispatcher) {
                runCatching { gw.listPostDrafts(null) }.getOrDefault(emptyList())
            }
        } else {
            emptyList()
        }
        val initialWatchedRooms = if (prefs.experimentalSpacesEnabled) {
            withContext(ioDispatcher) {
                runCatching { gw.listWatchedSpaceRooms(null) }.getOrDefault(emptyList())
            }.map { it.roomId }.toSet()
        } else {
            emptySet()
        }

        if (sessionEpoch.get() != epoch) return
        _uiState.update {
            it.copy(
                sessionState = SessionState.SignedIn,
                canCancelSignIn = false,
                appPreferences = prefs,
                topReactionEmojis = topEmojis,
                actorPresenceById = initialPresence,
                completedActivityQueueIds = it.completedActivityQueueIds + initialOpenedMentionIds,
                spacePostDrafts = initialDrafts,
                watchedRoomIds = initialWatchedRooms,
                errorBanner = null,
            )
        }

        viewModelScope.launch {
            val profile = withContext(ioDispatcher) { runCatching { gw.getMyProfile() }.getOrNull() }
            if (sessionEpoch.get() == epoch && profile != null) {
                _uiState.update { it.copy(myProfile = profile) }
                requestAvatarMedia(profile.avatarMxcUri)
            }
        }

        refreshFoldersFromCache()
        refreshRoomsFromCache()
        // Keep live events subscription running unconditionally so `NotificationsUnreadCountChanged`
        // keeps updating the Activity badge even when Experimental Spaces is OFF (Rust core enforces
        // empty SpaceLiveContext when Spaces is disabled).
        viewModelScope.launch {
            ensureSpaceLiveEventsSubscription(gw, epoch)
        }
        if (prefs.experimentalSpacesEnabled) {
            loadSpaces(refreshRemote = true)
            loadPlatformForum()
        }

        val queuedRoom = pendingDeepLinkRoomId
        val queuedUrl = pendingDeepLinkUrl
        if (queuedRoom != null || queuedUrl != null) {
            pendingDeepLinkRoomId = null
            pendingDeepLinkUrl = null
            applyNotificationDeepLink(queuedRoom, queuedUrl)
        }

        viewModelScope.launch {
            runCatching { withContext(ioDispatcher) { gw.startSync() } }
                .onFailure { err ->
                    if (sessionEpoch.get() == epoch) {
                        _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
                    }
                }
        }

        viewModelScope.launch {
            withContext(ioDispatcher) {
                pushTokenRegistrar.syncCurrentToken(gw)
                pushTokenRegistrar.resetBadge(gw)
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
            is FfiCoreEvent.PresenceUpdated -> {
                refreshActorPresenceFromCache()
            }
            is FfiCoreEvent.AppPreferencesChanged -> {
                appPrefsMutationSeq.incrementAndGet()
                applyAppPreferencesTransition(event.preferences)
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
                    val activeRoot = _uiState.value.activeThreadRoot
                    if (_uiState.value.inspectorMode is InspectorMode.Thread &&
                        activeRoot != null &&
                        activeRoot.roomId == targetRoomId
                    ) {
                        refreshOpenThreadFromCache(targetRoomId, activeRoot.id)
                    }
                }
                if (targetRoomId != null && targetRoomId == _uiState.value.activeCall?.roomId) {
                    hydrateCallRoomTimeline(
                        roomId = targetRoomId,
                        fetchRemoteHistory = false,
                    )
                }
                if (targetRoomId != null && targetRoomId == _uiState.value.activeDiscussion?.roomId) {
                    refreshActiveDiscussionTimelineFromCache(targetRoomId)
                }
                refreshRoomsFromCache()
            }
            is FfiCoreEvent.MediaTransferProgress -> {
                _uiState.update { state ->
                    val next = if (event.done) {
                        state.mediaTransfers - event.transferId
                    } else {
                        state.mediaTransfers + (
                            event.transferId to MediaTransferState(
                                transferId = event.transferId,
                                roomId = event.roomId,
                                mxcUri = event.mxcUri,
                                isUpload = event.isUpload,
                                bytesTransferred = event.bytesTransferred,
                                totalBytes = event.totalBytes,
                            )
                            )
                    }
                    state.copy(mediaTransfers = next)
                }
            }
            is FfiCoreEvent.Error -> {
                _uiState.update {
                    it.copy(errorBanner = UserFacingError.sanitizeBannerMessage(event.message))
                }
            }
            is FfiCoreEvent.CallStateChanged -> {
                if (!event.active) {
                    _uiState.update { state ->
                        val nextIncoming = if (state.incomingCall?.roomId == event.roomId) null else state.incomingCall
                        state.copy(incomingCall = nextIncoming)
                    }
                }
                refreshRoomsFromCache()
            }
            is FfiCoreEvent.IncomingCall -> {
                val nowMs = System.currentTimeMillis()
                if (event.expiresAtMs <= nowMs) return
                val state = _uiState.value
                // Ignore incoming ring for a room we are already in a call with
                if (state.activeCall?.roomId == event.roomId) return
                val room = state.rooms.firstOrNull { it.id == event.roomId }
                    ?: state.allNonArchivedRooms.firstOrNull { it.id == event.roomId }
                val callerName = event.callerName?.takeIf { it.isNotBlank() }
                    ?: room?.title
                    ?: ClarityStrings.headerUnknownPerson
                val roomTitle = room?.title ?: callerName
                _uiState.update {
                    it.copy(
                        incomingCall = IncomingCallRing(
                            roomId = event.roomId,
                            roomTitle = roomTitle,
                            callerId = event.callerId,
                            callerName = callerName,
                            callerAvatarColorIndex = room?.avatarColorIndex ?: 0u,
                            callId = event.callId,
                            isVideo = event.isVideo,
                            notificationEventId = event.eventId,
                            timestampMs = event.timestampMs,
                            expiresAtMs = event.expiresAtMs,
                        ),
                    )
                }
            }
            is FfiCoreEvent.CallDeclined -> {
                _uiState.update { state ->
                    val ring = state.incomingCall
                    val matches = ring != null &&
                        ring.roomId == event.roomId &&
                        (ring.callId == event.callId || ring.notificationEventId == event.notificationEventId)
                    if (matches) state.copy(incomingCall = null) else state
                }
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

    /** Single-flight coalesced rooms cache refresh: never starves under rapid Sliding Sync bursts. */
    private fun refreshRoomsFromCache() {
        val shouldStart = synchronized(refreshLock) {
            if (roomsRefreshInFlight) {
                roomsRefreshDirty = true
                false
            } else {
                roomsRefreshInFlight = true
                roomsRefreshDirty = false
                true
            }
        }
        if (!shouldStart) return

        viewModelScope.launch {
            try {
                while (true) {
                    val gw = currentClient() ?: break
                    val epoch = sessionEpoch.get()
                    val folderId = _uiState.value.selectedFolderId
                    val includeArchived = _uiState.value.appPreferences.showArchivedChats
                    val snapshot = withContext(ioDispatcher) {
                        runCatching {
                            val filtered = gw.cachedConversations(activeFfiFilter(folderId), includeArchived)
                            val allRooms = gw.cachedConversations(FfiChatFilter.All, false)
                            val badge = gw.badgeSummary()
                            val effective = gw.effectiveBadgeCount()
                            RoomCacheSnapshot(filtered, allRooms, badge, effective)
                        }.getOrNull()
                    }
                    if (snapshot != null && sessionEpoch.get() == epoch) {
                        _uiState.update {
                            it.copy(
                                rooms = snapshot.rooms,
                                allNonArchivedRooms = snapshot.allNonArchivedRooms,
                                badgeSummary = snapshot.badgeSummary,
                                effectiveBadgeCount = snapshot.effectiveBadgeCount,
                            )
                        }
                        maybeMarkSelectedRoomRead()
                    }
                    val runAgain = synchronized(refreshLock) {
                        if (roomsRefreshDirty) {
                            roomsRefreshDirty = false
                            true
                        } else {
                            roomsRefreshInFlight = false
                            false
                        }
                    }
                    if (!runAgain) break
                }
            } finally {
                synchronized(refreshLock) {
                    roomsRefreshInFlight = false
                    roomsRefreshDirty = false
                }
            }
        }
    }

    /** Single-flight coalesced folders cache refresh. */
    private fun refreshFoldersFromCache() {
        val shouldStart = synchronized(refreshLock) {
            if (foldersRefreshInFlight) {
                foldersRefreshDirty = true
                false
            } else {
                foldersRefreshInFlight = true
                foldersRefreshDirty = false
                true
            }
        }
        if (!shouldStart) return

        viewModelScope.launch {
            try {
                while (true) {
                    val gw = currentClient() ?: break
                    val epoch = sessionEpoch.get()
                    val folders = withContext(ioDispatcher) {
                        runCatching { gw.listChatFolders() }.getOrDefault(emptyList())
                    }
                    if (folders.isNotEmpty() && sessionEpoch.get() == epoch) {
                        _uiState.update { state ->
                            val validSelected = if (folders.any { it.folder.id == state.selectedFolderId }) {
                                state.selectedFolderId
                            } else {
                                "all"
                            }
                            state.copy(chatFolders = folders, selectedFolderId = validSelected)
                        }
                    }
                    val runAgain = synchronized(refreshLock) {
                        if (foldersRefreshDirty) {
                            foldersRefreshDirty = false
                            true
                        } else {
                            foldersRefreshInFlight = false
                            false
                        }
                    }
                    if (!runAgain) break
                }
            } finally {
                synchronized(refreshLock) {
                    foldersRefreshInFlight = false
                    foldersRefreshDirty = false
                }
            }
        }
    }

    /** Single-flight coalesced timeline cache refresh. */
    private fun refreshTimelineFromCache(roomId: String) {
        val shouldStart = synchronized(refreshLock) {
            if (timelineRefreshInFlight) {
                timelineRefreshDirtyRoomId = roomId
                false
            } else {
                timelineRefreshInFlight = true
                timelineRefreshDirtyRoomId = null
                true
            }
        }
        if (!shouldStart) return

        viewModelScope.launch {
            var nextRoomId: String? = roomId
            try {
                while (nextRoomId != null) {
                    val target = nextRoomId
                    val gw = currentClient() ?: break
                    val epoch = sessionEpoch.get()
                    val items = withContext(ioDispatcher) {
                        runCatching { gw.cachedTimeline(target, null, activeTimelineLimit) }.getOrDefault(emptyList())
                    }
                    if (sessionEpoch.get() == epoch && _uiState.value.selectedRoomId == target) {
                        _uiState.update { it.copy(timeline = items) }
                        maybeMarkSelectedRoomRead()
                    }
                    nextRoomId = synchronized(refreshLock) {
                        val dirty = timelineRefreshDirtyRoomId
                        timelineRefreshDirtyRoomId = null
                        if (dirty == null) {
                            timelineRefreshInFlight = false
                        }
                        dirty
                    }
                }
            } finally {
                synchronized(refreshLock) {
                    timelineRefreshInFlight = false
                    timelineRefreshDirtyRoomId = null
                }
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
            withContext(ioDispatcher) { runCatching { gw.saveDraft(roomId, text, replyToId) } }
        }
    }

    private val storeCleared = java.util.concurrent.atomic.AtomicBoolean(false)
    val isStoreActive: Boolean
        get() = !storeCleared.get()

    private val openMemoSessions = java.util.concurrent.ConcurrentHashMap<String, MemoSessionGateway>()
    private val memoOpenTokens = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val memoCommandMutexes = java.util.concurrent.ConcurrentHashMap<String, Mutex>()
    private val memoEditSeqCounters = java.util.concurrent.ConcurrentHashMap<String, AtomicLong>()
    private sealed interface BoardMutation {
        data class PointerBatch(
            val samples: List<BoardPointerSample>,
            val camera: BoardCamera,
        ) : BoardMutation

        data class Command(val command: BoardCommand) : BoardMutation
        data class SendReaction(val emoji: String, val x: Double, val y: Double) : BoardMutation
        data class StartTimer(val durationSecs: UInt) : BoardMutation
        data object CancelTimer : BoardMutation
        data class ResetAllElbowPins(val elementId: String) : BoardMutation
        data object DiscardLocalEdits : BoardMutation
        data object ReloadSaved : BoardMutation
    }

    private val openBoardSessions = java.util.concurrent.ConcurrentHashMap<String, BoardSessionGateway>()
    private val boardOpenTokens = java.util.concurrent.ConcurrentHashMap<String, Long>()
    private val boardPullMutexes = java.util.concurrent.ConcurrentHashMap<String, Mutex>()
    private val boardMutationQueues = java.util.concurrent.ConcurrentHashMap<String, Channel<BoardMutation>>()
    private val boardMutationWorkers = java.util.concurrent.ConcurrentHashMap<String, Job>()
    private val boardViewportJobs = java.util.concurrent.ConcurrentHashMap<String, Job>()
    private val boardPendingViewports = java.util.concurrent.ConcurrentHashMap<String, BoardRect>()
    private val boardInFlightAssets = java.util.Collections.synchronizedSet(mutableSetOf<String>())
    private val boardReactionSeq = AtomicLong(0L)
    private val docOpenSeq = AtomicLong(0L)
    private val pendingDocRefreshBeforeAttach = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile
    private var documentEventsSub: EventSubscriptionHandle? = null

    private fun memoMutexFor(documentId: String): Mutex =
        memoCommandMutexes.computeIfAbsent(documentId) { Mutex() }

    private fun boardMutexFor(documentId: String): Mutex =
        boardPullMutexes.computeIfAbsent(documentId) { Mutex() }

    /**
     * B2(a): Single memo-wide monotonic sequence counter shared across ALL Flow & Table cell
     * editors of [documentId] so completions in one segment never advance past another editor's
     * pending edit guard.
     */
    fun nextMemoEditSeq(documentId: String): Long =
        memoEditSeqCounters.computeIfAbsent(documentId) { AtomicLong(0L) }.incrementAndGet()

    private fun completeDroppedMemoEdit(documentId: String, clientEditSeq: Long) {
        if (clientEditSeq <= 0L) return
        updateMemoState(documentId) { st ->
            st.copy(
                lastCompletedEditSeq = maxOf(st.lastCompletedEditSeq, clientEditSeq),
                resyncNonce = st.resyncNonce + 1L,
            )
        }
    }

    fun openMemoDocument(
        documentId: String,
        title: String? = null,
        browserUrl: String? = null,
        openInlineInPhoneShell: Boolean = true,
        surfaceHolder: String? = if (openInlineInPhoneShell) MEMO_HOLDER_PHONE_OVERLAY else null,
    ): Boolean {
        val cleanId = documentId.trim()
        if (cleanId.isEmpty()) return false
        val existing = _uiState.value.openMemos[cleanId]
        if (existing != null) {
            if (!surfaceHolder.isNullOrBlank()) {
                synchronized(memoHoldersLock) {
                    memoSurfaceHolders.getOrPut(cleanId) { linkedSetOf() }.add(surfaceHolder)
                }
            }
            if (openInlineInPhoneShell) {
                _uiState.update { it.copy(activePhoneMemoId = cleanId) }
            }
            return true
        }

        if (_uiState.value.isDemoMode) {
            if (!surfaceHolder.isNullOrBlank()) {
                synchronized(memoHoldersLock) {
                    memoSurfaceHolders.getOrPut(cleanId) { linkedSetOf() }.add(surfaceHolder)
                }
            }
            val demoMemo = DemoFixtureFactory.sampleMemoState(
                documentId = cleanId,
                title = title?.takeIf { it.isNotBlank() } ?: "Climate Lab Policy Sprint",
                browserUrl = browserUrl,
            )
            _uiState.update { st ->
                st.copy(
                    openMemos = st.openMemos + (cleanId to demoMemo),
                    activePhoneMemoId = if (openInlineInPhoneShell) cleanId else st.activePhoneMemoId,
                )
            }
            return true
        }

        val gw = currentClient() ?: return false
        if (!surfaceHolder.isNullOrBlank()) {
            synchronized(memoHoldersLock) {
                memoSurfaceHolders.getOrPut(cleanId) { linkedSetOf() }.add(surfaceHolder)
            }
        }
        val initialState = ActiveMemoState(
            documentId = cleanId,
            title = title?.takeIf { it.isNotBlank() } ?: ClarityStrings.docKindMemo,
            contextLine = ClarityStrings.docKindMemo,
            browserUrl = browserUrl,
            isLoading = true,
        )
        _uiState.update { st ->
            st.copy(
                openMemos = st.openMemos + (cleanId to initialState),
                activePhoneMemoId = if (openInlineInPhoneShell) cleanId else st.activePhoneMemoId,
            )
        }

        val epoch = sessionEpoch.get()
        val openToken = docOpenSeq.incrementAndGet()
        memoOpenTokens[cleanId] = openToken
        viewModelScope.launch {
            ensureDocumentEventsSubscription(gw)
            val info = withContext(ioDispatcher) { runCatching { gw.documentInfo(cleanId) }.getOrNull() }
            if (sessionEpoch.get() != epoch ||
                memoOpenTokens[cleanId] != openToken ||
                !_uiState.value.openMemos.containsKey(cleanId)
            ) {
                return@launch
            }
            if (info != null) {
                updateMemoState(cleanId) { st ->
                    st.copy(
                        title = info.card.title.takeIf { it.isNotBlank() } ?: st.title,
                        contextLine = info.card.context?.takeIf { it.isNotBlank() }
                            ?.let { "${ClarityStrings.docKindMemo} · $it" } ?: st.contextLine,
                        browserUrl = info.card.url ?: st.browserUrl,
                        canRename = info.can.rename,
                        canDelete = info.can.delete,
                    )
                }
            }
            val profileName = _uiState.value.myProfile?.displayName?.takeIf { it.isNotBlank() } ?: "You"
            val identity = CollabIdentity(name = profileName, color = "#0B7285")
            val opened = withContext(ioDispatcher) {
                runCatching { gw.openMemo(cleanId, DocumentIntent.EDIT, identity) }
            }
            val stillOpen = sessionEpoch.get() == epoch &&
                memoOpenTokens[cleanId] == openToken &&
                _uiState.value.openMemos.containsKey(cleanId)
            if (!stillOpen) {
                opened.getOrNull()?.let { leaked ->
                    withContext(NonCancellable + ioDispatcher) { runCatching { leaked.closeWindow() } }
                }
                return@launch
            }
            opened.onSuccess { session ->
                if (session == null) {
                    updateMemoState(cleanId) {
                        it.copy(
                            isLoading = false,
                            status = it.status.copy(
                                phase = CollabPhase.ENDED,
                                editable = false,
                                banner = CollabBanner.UNAVAILABLE,
                            ),
                        )
                    }
                    return@onSuccess
                }
                openMemoSessions[cleanId] = session
                pendingDocRefreshBeforeAttach.set(false)
                refreshMemoFromSession(cleanId)
            }.onFailure { err ->
                updateMemoState(cleanId) {
                    it.copy(
                        isLoading = false,
                        status = it.status.copy(
                            phase = CollabPhase.ENDED,
                            editable = false,
                            banner = CollabBanner.UNAVAILABLE,
                        ),
                        statusMessage = err.message ?: ClarityStrings.docUnavailableToast,
                    )
                }
            }
        }
        return true
    }

    private suspend fun ensureDocumentEventsSubscription(gw: AlkemioClientGateway) {
        if (documentEventsSub != null) return
        val sub = withContext(ioDispatcher) {
            runCatching {
                gw.subscribeDocumentEvents(
                    object : FfiDocumentEventListener {
                        override fun onDocumentChanged(sessionId: String?) {
                            viewModelScope.launch {
                                if (sessionId == null) {
                                    if (openMemoSessions.isEmpty() && openBoardSessions.isEmpty()) {
                                        pendingDocRefreshBeforeAttach.set(true)
                                    } else {
                                        openMemoSessions.keys.forEach { refreshMemoFromSession(it) }
                                        openBoardSessions.keys.forEach { pullBoardFrame(it) }
                                    }
                                } else {
                                    val memoMatch = openMemoSessions.entries
                                        .firstOrNull { (_, s) -> runCatching { s.sessionId() }.getOrNull() == sessionId }
                                    val boardMatch = if (memoMatch == null) {
                                        openBoardSessions.entries
                                            .firstOrNull { (_, s) -> runCatching { s.sessionId() }.getOrNull() == sessionId }
                                    } else {
                                        null
                                    }
                                    when {
                                        memoMatch != null -> refreshMemoFromSession(memoMatch.key)
                                        boardMatch != null -> pullBoardFrame(boardMatch.key)
                                        else -> {
                                            // A1 open race: event arrived before openMemo/openWhiteboard registered.
                                            pendingDocRefreshBeforeAttach.set(true)
                                        }
                                    }
                                }
                            }
                        }
                    },
                )
            }.getOrNull()
        }
        if (sub != null) {
            documentEventsSub = sub
        }
    }

    private suspend fun refreshMemoFromSession(
        documentId: String,
        bumpResync: Boolean = false,
        completedEditSeq: Long = 0L,
    ) {
        val session = openMemoSessions[documentId] ?: return
        val fetched = withContext(ioDispatcher) {
            runCatching {
                try {
                    val sid = session.sessionId()
                    val status = session.status()
                    val snapshot = session.snapshot()
                    Triple(sid, status, snapshot)
                } finally {
                    // A1: Always re-arm the edge-triggered `signal_pending` latch in `alkemio-core`
                    // after every pull attempt so live sessions never stay stuck on `Connecting…`.
                    runCatching { session.park() }
                }
            }
        }.getOrNull()
        if (fetched == null) {
            if (completedEditSeq > 0L) {
                completeDroppedMemoEdit(documentId, completedEditSeq)
            }
            return
        }
        val (sid, status, snapshot) = fetched
        updateMemoState(documentId) { st ->
            val updated = st.copy(
                sessionId = sid,
                status = status,
                snapshot = snapshot,
                isLoading = false,
                resyncNonce = if (bumpResync) st.resyncNonce + 1L else st.resyncNonce,
                lastCompletedEditSeq = maxOf(st.lastCompletedEditSeq, completedEditSeq),
            )
            recomputeMemoFindMatches(updated)
        }
    }

    private fun stripTrailingNewline(text: String): String =
        if (text.endsWith('\n')) text.dropLast(1) else text

    private fun displayTextFor(snapshot: MemoSnapshot, segment: Int, cell: Int?): String {
        val seg = snapshot.segments.getOrNull(segment) ?: return ""
        return when {
            seg is MemoSegment.Flow && cell == null -> stripTrailingNewline(seg.flow.text)
            seg is MemoSegment.Table && cell != null ->
                stripTrailingNewline(seg.cells.getOrNull(cell)?.flow?.text.orEmpty())
            else -> ""
        }
    }

    private fun paragraphsFor(snapshot: MemoSnapshot, segment: Int, cell: Int?): List<MemoParagraph> {
        val seg = snapshot.segments.getOrNull(segment) ?: return emptyList()
        return when {
            seg is MemoSegment.Flow && cell == null -> seg.flow.paragraphs
            seg is MemoSegment.Table && cell != null -> seg.cells.getOrNull(cell)?.flow?.paragraphs.orEmpty()
            else -> emptyList()
        }
    }

    private fun emptyMemoAttrs(): MemoAttributes =
        MemoAttributes(null, null, null, null, null, null, null, null, null, null, null, emptyList())

    /**
     * Builds schema-valid inline child nodes (`TEXT`, `HARD_BREAK`, `IMAGE`) at [childDepth]
     * per `crates/alkemio-collab/src/memo/schema.rs`: ONLY `TEXT` nodes carry non-empty `runs`,
     * and adjacent `TEXT` nodes are coalesced.
     */
    private fun appendInlineChildNodes(
        out: MutableList<MemoNode>,
        childDepth: UInt,
        runs: List<MemoRun>,
        isCodeBlock: Boolean,
    ) {
        val pending = mutableListOf<MemoRun>()
        fun flush() {
            if (pending.isEmpty()) return
            out.add(MemoNode(childDepth, MemoNodeKind.TEXT, emptyMemoAttrs(), pending.toList()))
            pending.clear()
        }
        for (r in runs) {
            if (r.attachment != null) {
                if (isCodeBlock) continue
                if (r.attachment == MemoNodeKind.HARD_BREAK || r.attachment == MemoNodeKind.IMAGE) {
                    flush()
                    out.add(MemoNode(childDepth, r.attachment!!, r.attributes, emptyList()))
                }
                continue
            }
            if (r.text.isEmpty()) continue
            if (isCodeBlock) {
                val cleaned = r.text.replace('\u2028', '\n').replace("\uFFFC", "")
                if (cleaned.isNotEmpty()) {
                    pending.add(MemoRun(cleaned, emptyList(), null, emptyMemoAttrs()))
                }
                continue
            }
            val cleaned = r.text.replace("\r", "").replace("\uFFFC", "")
            val parts = cleaned.split('\u2028')
            parts.forEachIndexed { idx, part ->
                if (idx > 0) {
                    flush()
                    out.add(MemoNode(childDepth, MemoNodeKind.HARD_BREAK, emptyMemoAttrs(), emptyList()))
                }
                val noNl = part.replace("\n", "")
                if (noNl.isNotEmpty()) {
                    pending.add(MemoRun(noNl, r.marks, null, emptyMemoAttrs()))
                }
            }
        }
        flush()
    }

    private fun remapUtf16Offset(oldText: String, newText: String, oldPos: Int): Int {
        var prefix = 0
        val minLen = minOf(oldText.length, newText.length)
        while (prefix < minLen && oldText[prefix] == newText[prefix]) prefix++
        var oldEnd = oldText.length
        var newEnd = newText.length
        while (oldEnd > prefix && newEnd > prefix && oldText[oldEnd - 1] == newText[newEnd - 1]) {
            oldEnd--
            newEnd--
        }
        return when {
            oldPos <= prefix -> oldPos
            oldPos >= oldEnd -> (oldPos + (newEnd - oldEnd)).coerceIn(0, newText.length)
            else -> newEnd.coerceIn(0, newText.length)
        }
    }

    private fun isLikelyStaleRevisionError(err: Throwable): Boolean {
        val msg = err.message.orEmpty()
        return msg.contains("revision", ignoreCase = true) ||
            msg.contains("stale", ignoreCase = true) ||
            msg.contains("unavailable", ignoreCase = true)
    }

    private suspend fun executeSingleReplaceWithRetry(
        documentId: String,
        session: MemoSessionGateway,
        segment: Int,
        cell: Int?,
        lo: Int,
        hi: Int,
        text: String,
    ): Result<Unit> {
        val snapBefore = _uiState.value.openMemos[documentId]?.snapshot ?: session.snapshot()
        val oldRev = snapBefore.revision
        val oldText = displayTextFor(snapBefore, segment, cell)
        val sel = MemoSelection(
            anchor = MemoPoint(segment.toUInt(), cell?.toUInt(), lo.coerceAtLeast(0).toUInt()),
            head = MemoPoint(segment.toUInt(), cell?.toUInt(), hi.coerceAtLeast(lo).toUInt()),
        )
        var res = runCatching { session.command(oldRev, MemoCommand.Replace(sel, text)) }
        if (res.isFailure && isLikelyStaleRevisionError(res.exceptionOrNull()!!)) {
            refreshMemoFromSession(documentId)
            val freshSnap = _uiState.value.openMemos[documentId]?.snapshot ?: session.snapshot()
            if (freshSnap.revision != oldRev) {
                val newText = displayTextFor(freshSnap, segment, cell)
                val mappedLo = remapUtf16Offset(oldText, newText, lo)
                val mappedHi = maxOf(mappedLo, remapUtf16Offset(oldText, newText, hi))
                val remappedSel = MemoSelection(
                    anchor = MemoPoint(segment.toUInt(), cell?.toUInt(), mappedLo.toUInt()),
                    head = MemoPoint(segment.toUInt(), cell?.toUInt(), mappedHi.toUInt()),
                )
                res = runCatching { session.command(freshSnap.revision, MemoCommand.Replace(remappedSel, text)) }
            }
        }
        return res
    }

    private suspend fun executeSplitWithRetry(
        documentId: String,
        session: MemoSessionGateway,
        segment: Int,
        cell: Int?,
        offset: Int,
    ): Result<Unit> {
        val snapBefore = _uiState.value.openMemos[documentId]?.snapshot ?: session.snapshot()
        val oldRev = snapBefore.revision
        val oldText = displayTextFor(snapBefore, segment, cell)
        val pt = MemoPoint(segment.toUInt(), cell?.toUInt(), offset.coerceAtLeast(0).toUInt())
        var res = runCatching { session.command(oldRev, MemoCommand.Split(pt)) }
        if (res.isFailure && isLikelyStaleRevisionError(res.exceptionOrNull()!!)) {
            refreshMemoFromSession(documentId)
            val freshSnap = _uiState.value.openMemos[documentId]?.snapshot ?: session.snapshot()
            if (freshSnap.revision != oldRev) {
                val newText = displayTextFor(freshSnap, segment, cell)
                val mapped = remapUtf16Offset(oldText, newText, offset)
                res = runCatching {
                    session.command(
                        freshSnap.revision,
                        MemoCommand.Split(MemoPoint(segment.toUInt(), cell?.toUInt(), mapped.toUInt())),
                    )
                }
            }
        }
        return res
    }

    /**
     * Full serialized Flow Mirror edit router (A4, A5, A6, A7, A10, A11):
     * - Serializes commands per document via [Mutex] so rapid typing never races on `Dispatchers.IO`.
     * - Translates Enter / Enter-with-selection / multi-line paste into `Replace` + `Split`.
     * - Translates cross-paragraph Backspace / Delete / multi-paragraph selection into schema-valid `Splice`.
     * - Retries once with remapped UTF-16 offsets on stale revision, and bumps `resyncNonce` on refusal so UI rolls back.
     */
    fun memoApplyTextEdit(
        documentId: String,
        segment: Int,
        cell: Int?,
        anchorOffset: Int,
        headOffset: Int,
        text: String,
        baseRevision: ULong? = null,
        baseText: String? = null,
        clientEditSeq: Long = 0L,
    ) {
        val initial = _uiState.value.openMemos[documentId] ?: return
        if (!initial.status.editable) {
            // B2(b): Always record completion + force resync when an edit is dropped on view-only/locked state.
            completeDroppedMemoEdit(documentId, clientEditSeq)
            return
        }
        val rawLo = minOf(anchorOffset, headOffset).coerceAtLeast(0)
        val rawHi = maxOf(anchorOffset, headOffset).coerceAtLeast(rawLo)
        val normalized = text.replace("\r\n", "\n").replace("\r", "\n").replace("\uFFFC", "")

        val session = openMemoSessions[documentId]
        if (session == null) {
            // Demo mode local flow/table edit (consistent with live path for `\n` in cells — Android #7)
            val nextSegs = initial.snapshot.segments.toMutableList()
            val seg = nextSegs.getOrNull(segment)
            if (seg is MemoSegment.Flow && cell == null) {
                val base = stripTrailingNewline(seg.flow.text)
                val cLo = rawLo.coerceIn(0, base.length)
                val cHi = rawHi.coerceIn(cLo, base.length)
                val nextBody = base.replaceRange(cLo, cHi, normalized)
                nextSegs[segment] = MemoSegment.Flow(seg.flow.copy(text = "$nextBody\n"))
            } else if (seg is MemoSegment.Table && cell != null && cell in seg.cells.indices) {
                val cells = seg.cells.toMutableList()
                val base = stripTrailingNewline(cells[cell].flow.text)
                val cLo = rawLo.coerceIn(0, base.length)
                val cHi = rawHi.coerceIn(cLo, base.length)
                val nextBody = base.replaceRange(cLo, cHi, normalized)
                cells[cell] = cells[cell].copy(flow = cells[cell].flow.copy(text = "$nextBody\n"))
                nextSegs[segment] = seg.copy(cells = cells)
            } else {
                completeDroppedMemoEdit(documentId, clientEditSeq)
                return
            }
            updateMemoState(documentId) {
                recomputeMemoFindMatches(
                    it.copy(
                        snapshot = it.snapshot.copy(
                            revision = it.snapshot.revision + 1u,
                            segments = nextSegs,
                            canUndo = true,
                        ),
                        lastCompletedEditSeq = maxOf(it.lastCompletedEditSeq, clientEditSeq),
                    ),
                )
            }
            return
        }

        viewModelScope.launch {
            memoMutexFor(documentId).withLock {
                val currentState = _uiState.value.openMemos[documentId] ?: return@withLock
                if (!currentState.status.editable) {
                    completeDroppedMemoEdit(documentId, clientEditSeq)
                    return@withLock
                }
                val snap = currentState.snapshot
                // A-B4: If a remote snapshot advanced revision while this edit was queued or composed,
                // remap UTF-16 offsets against the UI's baseText before sending to Rust.
                val liveText = displayTextFor(snap, segment, cell)
                val lo = if (baseRevision != null && baseRevision != snap.revision && baseText != null) {
                    remapUtf16Offset(baseText, liveText, rawLo)
                } else {
                    rawLo
                }
                val hi = if (baseRevision != null && baseRevision != snap.revision && baseText != null) {
                    maxOf(lo, remapUtf16Offset(baseText, liveText, rawHi))
                } else {
                    rawHi
                }

                val result = withContext(ioDispatcher) {
                    // Collapsed Enter uses MemoCommand.Split so Enter inside a list creates a new item.
                    if (lo == hi && normalized == "\n") {
                        return@withContext executeSplitWithRetry(documentId, session, segment, cell, lo)
                    }
                    // Rust `alkemio-collab` (`d730287`) handles single-paragraph edits, cross-paragraph
                    // Backspace/Delete joins, `\u2028` hard breaks, multi-line paste, empty Memos, and
                    // formatted table-cell minimal diffs atomically in ONE `MemoCommand.Replace`.
                    executeSingleReplaceWithRetry(documentId, session, segment, cell, lo, hi, normalized)
                }

                if (result.isFailure) {
                    val err = result.exceptionOrNull()
                    updateMemoState(documentId) {
                        it.copy(
                            statusMessage = err?.message ?: ClarityStrings.docBannerChangeRefused,
                            lastCompletedEditSeq = maxOf(it.lastCompletedEditSeq, clientEditSeq),
                        )
                    }
                    // A6: Resync authoritative Rust snapshot + bump resyncNonce so EditText rolls back cleanly.
                    refreshMemoFromSession(documentId, bumpResync = true, completedEditSeq = clientEditSeq)
                } else {
                    refreshMemoFromSession(documentId, completedEditSeq = clientEditSeq)
                }
            }
        }
    }

    fun memoReplace(
        documentId: String,
        segment: Int,
        cell: Int?,
        anchorOffset: Int,
        headOffset: Int,
        text: String,
    ) = memoApplyTextEdit(documentId, segment, cell, anchorOffset, headOffset, text)

    fun memoInsertHardBreak(documentId: String, segment: Int, cell: Int?, offset: Int) {
        memoApplyTextEdit(documentId, segment, cell, offset, offset, "\u2028")
    }

    private fun selectionHasMark(
        snapshot: MemoSnapshot,
        segment: Int,
        cell: Int?,
        offset: Int,
        markKind: MemoMarkKind,
    ): Boolean {
        for (p in paragraphsFor(snapshot, segment, cell)) {
            var pos = p.start.toInt()
            for (r in p.runs) {
                val len = r.text.length
                if (offset in pos until (pos + len)) {
                    return r.marks.any { it.kind == markKind }
                }
                pos += len
            }
        }
        return false
    }

    fun memoToggleMark(
        documentId: String,
        segment: Int,
        cell: Int?,
        anchorOffset: Int,
        headOffset: Int,
        markKind: MemoMarkKind,
        href: String? = null,
    ) {
        val st = _uiState.value.openMemos[documentId] ?: return
        if (!st.status.editable) return
        val session = openMemoSessions[documentId] ?: return
        val lo = minOf(anchorOffset, headOffset).coerceAtLeast(0)
        val hi = maxOf(anchorOffset, headOffset).coerceAtLeast(lo)
        if (hi <= lo) return
        val mark = MemoMark(kind = markKind, href = href?.takeIf { it.isNotBlank() })
        viewModelScope.launch {
            memoMutexFor(documentId).withLock {
                val cur = _uiState.value.openMemos[documentId] ?: return@withLock
                val alreadyHas = selectionHasMark(cur.snapshot, segment, cell, lo, markKind)
                val enabled = if (markKind == MemoMarkKind.LINK) !href.isNullOrBlank() else !alreadyHas
                val sel = MemoSelection(
                    anchor = MemoPoint(segment.toUInt(), cell?.toUInt(), lo.toUInt()),
                    head = MemoPoint(segment.toUInt(), cell?.toUInt(), hi.toUInt()),
                )
                val res = withContext(ioDispatcher) {
                    runCatching { session.command(cur.snapshot.revision, MemoCommand.Format(sel, mark, enabled)) }
                }
                if (res.isFailure) {
                    updateMemoState(documentId) { it.copy(statusMessage = res.exceptionOrNull()?.message) }
                    refreshMemoFromSession(documentId, bumpResync = true)
                } else {
                    refreshMemoFromSession(documentId)
                }
            }
        }
    }

    fun memoApplyBlockStyle(
        documentId: String,
        segment: Int,
        offset: Int,
        kind: MemoNodeKind,
        headingLevel: UInt? = null,
    ) {
        val st = _uiState.value.openMemos[documentId] ?: return
        if (!st.status.editable) return
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            memoMutexFor(documentId).withLock {
                val cur = _uiState.value.openMemos[documentId] ?: return@withLock
                val paras = paragraphsFor(cur.snapshot, segment, null)
                val target = paras.firstOrNull { offset.toUInt() in it.start..it.end }
                    ?: paras.firstOrNull()
                    ?: return@withLock
                val path = target.path
                if (path.isEmpty()) return@withLock
                val parent = path.dropLast(1)
                val idx = path.last()
                val attrs = emptyMemoAttrs().copy(
                    level = headingLevel,
                    start = if (kind == MemoNodeKind.ORDERED_LIST) 1 else null,
                )
                val nodes = mutableListOf<MemoNode>()
                when (kind) {
                    MemoNodeKind.BULLET_LIST, MemoNodeKind.ORDERED_LIST -> {
                        nodes.add(MemoNode(0u, kind, attrs, emptyList()))
                        nodes.add(MemoNode(1u, MemoNodeKind.LIST_ITEM, emptyMemoAttrs(), emptyList()))
                        nodes.add(MemoNode(2u, MemoNodeKind.PARAGRAPH, emptyMemoAttrs(), emptyList()))
                        appendInlineChildNodes(nodes, 3u, target.runs, false)
                    }
                    MemoNodeKind.BLOCKQUOTE -> {
                        nodes.add(MemoNode(0u, MemoNodeKind.BLOCKQUOTE, emptyMemoAttrs(), emptyList()))
                        nodes.add(MemoNode(1u, MemoNodeKind.PARAGRAPH, emptyMemoAttrs(), emptyList()))
                        appendInlineChildNodes(nodes, 2u, target.runs, false)
                    }
                    else -> {
                        nodes.add(MemoNode(0u, kind, attrs, emptyList()))
                        appendInlineChildNodes(nodes, 1u, target.runs, kind == MemoNodeKind.CODE_BLOCK)
                    }
                }
                val res = withContext(ioDispatcher) {
                    runCatching { session.command(cur.snapshot.revision, MemoCommand.Splice(parent, idx, 1u, nodes)) }
                }
                if (res.isFailure) {
                    updateMemoState(documentId) { it.copy(statusMessage = res.exceptionOrNull()?.message) }
                    refreshMemoFromSession(documentId, bumpResync = true)
                } else {
                    refreshMemoFromSession(documentId)
                }
            }
        }
    }

    fun memoInsertTable(documentId: String, rows: Int = 3, cols: Int = 3, afterOffset: Int = 0) {
        val st = _uiState.value.openMemos[documentId] ?: return
        if (!st.status.editable) return
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            memoMutexFor(documentId).withLock {
                val cur = _uiState.value.openMemos[documentId] ?: return@withLock
                val paras = paragraphsFor(cur.snapshot, 0, null)
                val insertIdx = paras.firstOrNull { afterOffset.toUInt() in it.start..it.end }
                    ?.path?.firstOrNull()?.plus(1u)
                    ?: paras.lastOrNull()?.path?.firstOrNull()?.plus(1u)
                    ?: 0u
                val cellAttrs = emptyMemoAttrs().copy(colspan = 1u, rowspan = 1u)
                val nodes = buildList {
                    add(MemoNode(0u, MemoNodeKind.TABLE, emptyMemoAttrs(), emptyList()))
                    repeat(rows.coerceIn(1, 8)) { r ->
                        add(MemoNode(1u, MemoNodeKind.TABLE_ROW, emptyMemoAttrs(), emptyList()))
                        repeat(cols.coerceIn(1, 8)) {
                            add(
                                MemoNode(
                                    2u,
                                    if (r == 0) MemoNodeKind.TABLE_HEADER else MemoNodeKind.TABLE_CELL,
                                    cellAttrs,
                                    emptyList(),
                                ),
                            )
                            add(MemoNode(3u, MemoNodeKind.PARAGRAPH, emptyMemoAttrs(), emptyList()))
                        }
                    }
                }
                withContext(ioDispatcher) {
                    runCatching { session.command(cur.snapshot.revision, MemoCommand.Splice(emptyList(), insertIdx, 0u, nodes)) }
                }
                refreshMemoFromSession(documentId)
            }
        }
    }

    fun memoUndo(documentId: String) {
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            memoMutexFor(documentId).withLock {
                val cur = _uiState.value.openMemos[documentId] ?: return@withLock
                withContext(ioDispatcher) { runCatching { session.command(cur.snapshot.revision, MemoCommand.Undo) } }
                refreshMemoFromSession(documentId, bumpResync = true)
            }
        }
    }

    fun memoRedo(documentId: String) {
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            memoMutexFor(documentId).withLock {
                val cur = _uiState.value.openMemos[documentId] ?: return@withLock
                withContext(ioDispatcher) { runCatching { session.command(cur.snapshot.revision, MemoCommand.Redo) } }
                refreshMemoFromSession(documentId, bumpResync = true)
            }
        }
    }

    fun memoSetSelection(documentId: String, selection: MemoSelection?) {
        val st = _uiState.value.openMemos[documentId] ?: return
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.setSelection(st.snapshot.revision, selection) } }
        }
    }

    fun memoRename(documentId: String, newTitle: String) {
        val clean = newTitle.trim()
        val st = _uiState.value.openMemos[documentId] ?: return
        if (clean.isEmpty() || clean == st.title || !st.canRename) return
        val prev = st.title
        updateMemoState(documentId) { it.copy(title = clean) }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { gw.renameDocument(documentId, clean) } }
                .onFailure { err ->
                    updateMemoState(documentId) { it.copy(title = prev, statusMessage = err.message) }
                }
        }
    }

    fun memoRetry(documentId: String) {
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.retry() } }
            refreshMemoFromSession(documentId)
        }
    }

    fun memoReloadSaved(documentId: String) {
        val session = openMemoSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.reloadSaved() } }
            refreshMemoFromSession(documentId, bumpResync = true)
        }
    }

    fun memoExportMarkdown(documentId: String): String {
        val session = openMemoSessions[documentId]
        if (session != null) {
            return runCatching { session.exportMarkdown() }.getOrDefault("")
        }
        val st = _uiState.value.openMemos[documentId] ?: return ""
        val body = st.snapshot.segments.filterIsInstance<MemoSegment.Flow>()
            .joinToString("\n\n") { stripTrailingNewline(it.flow.text) }
        return "# ${st.title}\n\n$body\n"
    }

    fun memoExportMarkdownAsync(documentId: String, onResult: (String) -> Unit) {
        viewModelScope.launch {
            val md = withContext(ioDispatcher) { memoExportMarkdown(documentId) }
            onResult(md)
        }
    }

    fun memoExportPdf(documentId: String, onResult: (Result<ByteArray>) -> Unit) {
        val session = openMemoSessions[documentId]
        if (session == null) {
            onResult(Result.success("%PDF-1.4\n% Alkemio Memo Demo Export\n%%EOF\n".toByteArray()))
            return
        }
        viewModelScope.launch {
            val res = withContext(ioDispatcher) { runCatching { session.exportPdf() } }
            onResult(res)
        }
    }

    fun memoSetFindQuery(documentId: String, query: String) {
        updateMemoState(documentId) { recomputeMemoFindMatches(it.copy(findQuery = query)) }
    }

    fun memoFindNext(documentId: String): Int {
        val st = _uiState.value.openMemos[documentId] ?: return -1
        if (st.findMatchOffsets.isEmpty()) return -1
        val next = (st.findCurrentIndex + 1) % st.findMatchOffsets.size
        updateMemoState(documentId) { it.copy(findCurrentIndex = next) }
        return st.findMatchOffsets[next]
    }

    fun memoFindPrev(documentId: String): Int {
        val st = _uiState.value.openMemos[documentId] ?: return -1
        if (st.findMatchOffsets.isEmpty()) return -1
        val prev = (st.findCurrentIndex - 1 + st.findMatchOffsets.size) % st.findMatchOffsets.size
        updateMemoState(documentId) { it.copy(findCurrentIndex = prev) }
        return st.findMatchOffsets[prev]
    }

    fun memoClearStatusMessage(documentId: String) {
        updateMemoState(documentId) { it.copy(statusMessage = null) }
    }

    fun closeMemoDocument(
        documentId: String,
        surfaceHolder: String? = null,
    ) {
        val cleanId = documentId.trim()
        if (cleanId.isEmpty()) return
        val shouldTearDown = synchronized(memoHoldersLock) {
            if (surfaceHolder.isNullOrBlank()) {
                memoSurfaceHolders.remove(cleanId)
                true
            } else {
                val holders = memoSurfaceHolders[cleanId]
                holders?.remove(surfaceHolder)
                val empty = holders == null || holders.isEmpty()
                if (empty) {
                    memoSurfaceHolders.remove(cleanId)
                }
                empty
            }
        }
        if (!shouldTearDown) {
            _uiState.update { st ->
                val clearingDock = surfaceHolder == MEMO_HOLDER_SPACE_DOCK && st.dockedSpaceMemoId == cleanId
                st.copy(
                    dockedSpaceMemoId = if (clearingDock) null else st.dockedSpaceMemoId,
                    dockedSpaceMemoOwnerId = if (clearingDock) null else st.dockedSpaceMemoOwnerId,
                    activePhoneMemoId = if (surfaceHolder == MEMO_HOLDER_PHONE_OVERLAY && st.activePhoneMemoId == cleanId) {
                        null
                    } else {
                        st.activePhoneMemoId
                    },
                )
            }
            return
        }

        memoOpenTokens.remove(cleanId)
        val session = openMemoSessions.remove(cleanId)
        memoCommandMutexes.remove(cleanId)
        _uiState.update { st ->
            val clearingDock = st.dockedSpaceMemoId == cleanId
            st.copy(
                openMemos = st.openMemos - cleanId,
                activePhoneMemoId = if (st.activePhoneMemoId == cleanId) null else st.activePhoneMemoId,
                dockedSpaceMemoId = if (clearingDock) null else st.dockedSpaceMemoId,
                dockedSpaceMemoOwnerId = if (clearingDock) null else st.dockedSpaceMemoOwnerId,
            )
        }
        maybeMarkSelectedRoomRead()
        maybeMarkOpenThreadRead()
        if (session != null) {
            appShutdownScope.launch {
                runCatching { session.persist() }
                runCatching { session.closeWindow() }
            }
        }
    }

    internal fun activeMemoSurfaceHoldersForTests(documentId: String): Set<String> =
        synchronized(memoHoldersLock) { memoSurfaceHolders[documentId]?.toSet().orEmpty() }

    /** Flushes local journals for all open memos on Android `onStop()` backgrounding (spec §1.7). */
    fun flushOpenMemoJournals() {
        val sessions = openMemoSessions.values.toList()
        if (sessions.isEmpty()) return
        appShutdownScope.launch {
            sessions.forEach { session ->
                runCatching { session.park() }
                runCatching { session.persist() }
            }
        }
    }

    private fun updateMemoState(documentId: String, transform: (ActiveMemoState) -> ActiveMemoState) {
        _uiState.update { st ->
            val current = st.openMemos[documentId] ?: return@update st
            st.copy(openMemos = st.openMemos + (documentId to transform(current)))
        }
    }

    // MARK: - Collaborative Whiteboards (WP-COLLAB-2b / WP-COLLAB-3b)

    fun openWhiteboardDocument(
        documentId: String,
        title: String? = null,
        browserUrl: String? = null,
        openInlineInPhoneShell: Boolean = true,
        intent: DocumentIntent = DocumentIntent.VIEW,
    ) {
        val cleanId = documentId.trim()
        if (cleanId.isEmpty()) return
        val existing = _uiState.value.openBoards[cleanId]
        if (existing != null) {
            if (openInlineInPhoneShell) {
                _uiState.update { it.copy(activePhoneBoardId = cleanId) }
            }
            return
        }

        if (_uiState.value.isDemoMode) {
            val demoBoard = DemoFixtureFactory.sampleBoardState(
                documentId = cleanId,
                title = title?.takeIf { it.isNotBlank() } ?: "Clarity Mobile System Map",
                browserUrl = browserUrl,
                editable = intent == DocumentIntent.EDIT,
            )
            _uiState.update { st ->
                st.copy(
                    openBoards = st.openBoards + (cleanId to demoBoard),
                    activePhoneBoardId = if (openInlineInPhoneShell) cleanId else st.activePhoneBoardId,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val initialState = ActiveBoardState(
            documentId = cleanId,
            title = title?.takeIf { it.isNotBlank() } ?: ClarityStrings.docKindWhiteboard,
            contextLine = ClarityStrings.docKindWhiteboard,
            browserUrl = browserUrl,
            intent = intent,
            isLoading = true,
        )
        _uiState.update { st ->
            st.copy(
                openBoards = st.openBoards + (cleanId to initialState),
                activePhoneBoardId = if (openInlineInPhoneShell) cleanId else st.activePhoneBoardId,
            )
        }

        val epoch = sessionEpoch.get()
        val openToken = docOpenSeq.incrementAndGet()
        boardOpenTokens[cleanId] = openToken
        viewModelScope.launch {
            ensureDocumentEventsSubscription(gw)
            val info = withContext(ioDispatcher) { runCatching { gw.documentInfo(cleanId) }.getOrNull() }
            if (sessionEpoch.get() != epoch ||
                boardOpenTokens[cleanId] != openToken ||
                !_uiState.value.openBoards.containsKey(cleanId)
            ) {
                return@launch
            }
            if (info != null) {
                updateBoardState(cleanId) { st ->
                    st.copy(
                        title = info.card.title.takeIf { it.isNotBlank() } ?: st.title,
                        contextLine = info.card.context?.takeIf { it.isNotBlank() }
                            ?.let { "${ClarityStrings.docKindWhiteboard} · $it" } ?: st.contextLine,
                        browserUrl = info.card.url ?: st.browserUrl,
                    )
                }
            }
            val profileName = _uiState.value.myProfile?.displayName?.takeIf { it.isNotBlank() } ?: "You"
            val identity = CollabIdentity(name = profileName, color = "#0B7285")
            val opened = withContext(ioDispatcher) {
                runCatching { gw.openWhiteboard(cleanId, intent, identity) }
            }
            val stillOpen = sessionEpoch.get() == epoch &&
                boardOpenTokens[cleanId] == openToken &&
                _uiState.value.openBoards.containsKey(cleanId)
            if (!stillOpen) {
                opened.getOrNull()?.let { leaked ->
                    withContext(NonCancellable + ioDispatcher) { runCatching { leaked.closeWindow() } }
                }
                return@launch
            }
            opened.onSuccess { session ->
                if (session == null) {
                    updateBoardState(cleanId) {
                        it.copy(
                            isLoading = false,
                            status = it.status.copy(
                                phase = CollabPhase.ENDED,
                                viewOnly = true,
                                editable = false,
                                banner = CollabBanner.UNAVAILABLE,
                            ),
                        )
                    }
                    return@onSuccess
                }
                openBoardSessions[cleanId] = session
                pendingDocRefreshBeforeAttach.set(false)
                pullBoardFrame(cleanId)
            }.onFailure {
                updateBoardState(cleanId) {
                    it.copy(
                        isLoading = false,
                        status = it.status.copy(
                            phase = CollabPhase.ENDED,
                            viewOnly = true,
                            editable = false,
                            banner = CollabBanner.UNAVAILABLE,
                        ),
                        statusMessage = ClarityStrings.docUnavailableToast,
                    )
                }
            }
        }
    }

    private suspend fun pullBoardFrame(documentId: String) {
        val session = openBoardSessions[documentId] ?: return
        boardMutexFor(documentId).withLock {
            val currentState = _uiState.value.openBoards[documentId] ?: return@withLock
            val sinceRev = currentState.rev
            val prevSelectedIds = currentState.ui?.selectedIds
            val prevSelectionCount = currentState.ui?.selectionCount
            val pulled = withContext(ioDispatcher) {
                runCatching {
                    try {
                        val sid = session.sessionId()
                        val status = session.status()
                        val frame = session.takeFrame(sinceRev)
                        val sceneOrSelectionChanged = frame.full ||
                            frame.upserts.isNotEmpty() ||
                            frame.removes.isNotEmpty() ||
                            frame.order != null ||
                            frame.ui?.selectedIds != prevSelectedIds ||
                            frame.ui?.selectionCount != prevSelectionCount
                        val minimapSnap = if (currentState.minimapVisible &&
                            (currentState.minimap == null || sceneOrSelectionChanged)
                        ) {
                            runCatching { session.minimap() }.getOrNull()
                        } else {
                            null
                        }
                        Triple(sid, status, frame) to minimapSnap
                    } finally {
                        // Always re-arm edge-triggered DocumentChanged signal after pull burst
                        runCatching { session.park() }
                    }
                }
            }.getOrNull() ?: return@withLock

            val (coreTriple, minimapSnap) = pulled
            val (sid, status, frame) = coreTriple
            val nowMs = System.currentTimeMillis()
            val addedReactionIds = mutableListOf<Long>()
            updateBoardState(documentId) { st ->
                val updated = applyBoardFrame(
                    current = st,
                    status = status,
                    frame = frame,
                    sessionId = sid,
                    nowMs = nowMs,
                    nextReactionId = {
                        boardReactionSeq.incrementAndGet().also { addedReactionIds.add(it) }
                    },
                )
                if (minimapSnap != null) updated.copy(minimap = minimapSnap) else updated
            }

            if (addedReactionIds.isNotEmpty()) {
                val idsToPrune = addedReactionIds.toSet()
                viewModelScope.launch {
                    delay(2_500L)
                    updateBoardState(documentId) { st ->
                        st.copy(reactions = st.reactions.filterNot { it.id in idsToPrune })
                    }
                }
            }

            if (frame.assetRequests.isNotEmpty()) {
                val latest = _uiState.value.openBoards[documentId]
                val resolved = latest?.resolvedAssetPaths.orEmpty()
                val failed = latest?.failedAssetFileIds.orEmpty()
                for (req in frame.assetRequests) {
                    val assetKey = "$documentId:${req.fileId}"
                    if (req.fileId in resolved || req.fileId in failed) continue
                    if (!boardInFlightAssets.add(assetKey)) continue
                    viewModelScope.launch {
                        try {
                            val res = withContext(ioDispatcher) {
                                runCatching { session.resolveAsset(req.storageId, req.size) }
                            }
                            res.onSuccess { localPath ->
                                updateBoardState(documentId) { st ->
                                    st.copy(resolvedAssetPaths = st.resolvedAssetPaths + (req.fileId to localPath))
                                }
                            }.onFailure {
                                updateBoardState(documentId) { st ->
                                    st.copy(failedAssetFileIds = st.failedAssetFileIds + req.fileId)
                                }
                            }
                        } finally {
                            boardInFlightAssets.remove(assetKey)
                        }
                    }
                }
            }
        }
    }

    fun boardSetViewport(documentId: String, rect: BoardRect) {
        if (_uiState.value.isDemoMode) return
        if (!openBoardSessions.containsKey(documentId)) return
        boardPendingViewports[documentId] = rect
        if (boardViewportJobs[documentId]?.isActive == true) return
        boardViewportJobs[documentId] = viewModelScope.launch {
            while (true) {
                delay(BOARD_VIEWPORT_THROTTLE_MS)
                val latestRect = boardPendingViewports.remove(documentId) ?: break
                val session = openBoardSessions[documentId] ?: break
                withContext(ioDispatcher) {
                    runCatching { session.setViewport(latestRect) }
                }
                if (!boardPendingViewports.containsKey(documentId)) break
            }
        }
    }

    fun boardFollow(documentId: String, clientId: ULong?, displayName: String?) {
        val current = _uiState.value.openBoards[documentId] ?: return
        val demoCursor = if (clientId != null) {
            current.overlay?.cursors?.firstOrNull { it.clientId == clientId }
        } else {
            null
        }
        updateBoardState(documentId) { st ->
            val updatedOverlay = st.overlay?.let { ov ->
                ov.copy(
                    cursors = ov.cursors.map { c -> c.copy(isFollowed = clientId != null && c.clientId == clientId) },
                )
            }
            val demoFit = if (st.isLoading.not() && _uiState.value.isDemoMode && demoCursor?.viewportBounds != null) {
                BoardCameraRequest.FitRect(demoCursor.viewportBounds!!)
            } else {
                null
            }
            st.copy(
                followedClientId = clientId,
                followedName = if (clientId != null) displayName ?: demoCursor?.displayName else null,
                overlay = updatedOverlay,
                pendingCameraRequest = demoFit ?: st.pendingCameraRequest,
                cameraRequestNonce = if (demoFit != null) st.cameraRequestNonce + 1L else st.cameraRequestNonce,
                statusMessage = null,
            )
        }
        if (_uiState.value.isDemoMode) return
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching { session.follow(clientId) }
            }
            pullBoardFrame(documentId)
        }
    }

    fun boardFitScene(documentId: String) {
        val current = _uiState.value.openBoards[documentId] ?: return
        if (_uiState.value.isDemoMode) {
            val bounds = current.sceneBounds ?: return
            updateBoardState(documentId) { st ->
                st.copy(
                    pendingCameraRequest = BoardCameraRequest.FitRect(bounds),
                    cameraRequestNonce = st.cameraRequestNonce + 1L,
                )
            }
            return
        }
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.fitScene() } }
            pullBoardFrame(documentId)
        }
    }

    fun boardFitFrame(documentId: String, frameId: String) {
        val current = _uiState.value.openBoards[documentId] ?: return
        if (_uiState.value.isDemoMode) {
            val frame = current.frames.firstOrNull { it.id == frameId } ?: return
            updateBoardState(documentId) { st ->
                st.copy(
                    pendingCameraRequest = BoardCameraRequest.FitRect(
                        BoardRect(frame.x, frame.y, frame.width, frame.height),
                    ),
                    cameraRequestNonce = st.cameraRequestNonce + 1L,
                )
            }
            return
        }
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.fitFrame(frameId) } }
            pullBoardFrame(documentId)
        }
    }

    fun boardExportPdf(
        documentId: String,
        frameId: String? = null,
        onReady: (ByteArray) -> Unit,
    ) {
        val current = _uiState.value.openBoards[documentId] ?: return
        if (_uiState.value.isDemoMode) {
            val tag = frameId ?: "board"
            onReady("%PDF-1.4\n% Alkemio Whiteboard Demo ($tag)\n%%EOF\n".toByteArray())
            return
        }
        val session = openBoardSessions[documentId] ?: return
        updateBoardState(documentId) { it.copy(exporting = true, statusMessage = null) }
        viewModelScope.launch {
            val res = withContext(ioDispatcher) { runCatching { session.exportPdf(frameId) } }
            updateBoardState(documentId) { it.copy(exporting = false) }
            res.onSuccess { bytes -> onReady(bytes) }
                .onFailure {
                    updateBoardState(documentId) {
                        it.copy(statusMessage = ClarityStrings.docExportFailed)
                    }
                }
        }
    }

    fun boardExportSvg(
        documentId: String,
        frameId: String? = null,
        onReady: (String) -> Unit,
    ) {
        val current = _uiState.value.openBoards[documentId] ?: return
        if (_uiState.value.isDemoMode) {
            val title = current.title
            onReady("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 800 500\"><title>$title</title></svg>")
            return
        }
        val session = openBoardSessions[documentId] ?: return
        updateBoardState(documentId) { it.copy(exporting = true, statusMessage = null) }
        viewModelScope.launch {
            val res = withContext(ioDispatcher) { runCatching { session.exportSvg(frameId) } }
            updateBoardState(documentId) { it.copy(exporting = false) }
            res.onSuccess { svg -> onReady(svg) }
                .onFailure {
                    updateBoardState(documentId) {
                        it.copy(statusMessage = ClarityStrings.docExportFailed)
                    }
                }
        }
    }

    fun boardRetry(documentId: String) {
        val session = openBoardSessions[documentId]
        if (session == null) {
            // Re-attempt opening after an initial openWhiteboard failure, preserving device-class intent
            val current = _uiState.value.openBoards[documentId] ?: return
            val wasInline = _uiState.value.activePhoneBoardId == documentId
            boardOpenTokens.remove(documentId)
            _uiState.update { st -> st.copy(openBoards = st.openBoards - documentId) }
            openWhiteboardDocument(
                documentId = documentId,
                title = current.title,
                browserUrl = current.browserUrl,
                openInlineInPhoneShell = wasInline,
                intent = current.intent,
            )
            return
        }
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.retry() } }
            pullBoardFrame(documentId)
        }
    }

    /**
     * Enqueues a Whiteboard mutation into the board's strict FIFO serial channel so DOWN/MOVE/UP/CANCEL
     * and commands (`CommitTextEdit`, `SetStyle`, `SetTool`) can never overtake each other.
     * Consecutive pure-MOVE batches are coalesced in order without reordering non-MOVE events.
     */
    private fun enqueueBoardMutation(documentId: String, mutation: BoardMutation) {
        val initialSession = openBoardSessions[documentId] ?: return
        val queue = boardMutationQueues.computeIfAbsent(documentId) { Channel(Channel.UNLIMITED) }
        queue.trySend(mutation)
        if (boardMutationWorkers[documentId]?.isActive == true) return
        boardMutationWorkers[documentId] = viewModelScope.launch {
            var carryOver: BoardMutation? = null
            while (true) {
                val first = carryOver ?: queue.receiveCatching().getOrNull() ?: break
                carryOver = null

                val activeSession = openBoardSessions[documentId]
                val isClosing = activeSession !== initialSession
                val session = initialSession
                var executedAny = false

                // Drain a coalesced unit while preserving strict FIFO ordering and camera-change boundaries
                if (first is BoardMutation.PointerBatch && first.samples.all { it.phase == BoardPointerPhase.MOVE }) {
                    val mergedSamples = ArrayList<BoardPointerSample>(first.samples)
                    while (true) {
                        val next = queue.tryReceive().getOrNull() ?: break
                        if (next is BoardMutation.PointerBatch &&
                            next.camera == first.camera &&
                            next.samples.all { it.phase == BoardPointerPhase.MOVE }
                        ) {
                            mergedSamples.addAll(next.samples)
                        } else {
                            carryOver = next
                            break
                        }
                    }
                    if (!isClosing) {
                        withContext(ioDispatcher) {
                            runCatching { session.pointerBatch(mergedSamples, first.camera) }
                        }
                        executedAny = true
                    }
                } else {
                    when (first) {
                        is BoardMutation.PointerBatch -> {
                            if (!isClosing) {
                                withContext(ioDispatcher) {
                                    runCatching { session.pointerBatch(first.samples, first.camera) }
                                }
                                executedAny = true
                            }
                        }
                        is BoardMutation.Command -> {
                            val res = withContext(ioDispatcher) {
                                runCatching { session.command(first.command) }
                            }
                            if (!isClosing) {
                                res.onFailure {
                                    updateBoardState(documentId) {
                                        it.copy(statusMessage = ClarityStrings.docBannerChangeRefused)
                                    }
                                }
                                executedAny = true
                            }
                        }
                        is BoardMutation.SendReaction -> {
                            if (!isClosing) {
                                withContext(ioDispatcher) {
                                    runCatching { session.sendReaction(first.emoji, first.x, first.y) }
                                }
                                executedAny = true
                            }
                        }
                        is BoardMutation.StartTimer -> {
                            if (!isClosing) {
                                withContext(ioDispatcher) {
                                    runCatching { session.startTimer(first.durationSecs) }
                                }
                                executedAny = true
                            }
                        }
                        BoardMutation.CancelTimer -> {
                            if (!isClosing) {
                                withContext(ioDispatcher) {
                                    runCatching { session.cancelTimer() }
                                }
                                executedAny = true
                            }
                        }
                        is BoardMutation.ResetAllElbowPins -> {
                            if (!isClosing) {
                                val startPins = _uiState.value.openBoards[documentId]
                                    ?.ui
                                    ?.selectedElbowPinnedSegments
                                    .orEmpty()
                                val maxPasses = startPins.size.coerceAtLeast(1)
                                var curPins = startPins
                                var failed = false
                                for (pass in 0 until maxPasses) {
                                    val nextIdx = curPins.firstOrNull() ?: break
                                    val res = withContext(ioDispatcher) {
                                        runCatching {
                                            session.command(
                                                BoardCommand.PinElbowSegment(
                                                    elementId = first.elementId,
                                                    segmentIndex = nextIdx,
                                                    pinned = false,
                                                ),
                                            )
                                        }
                                    }
                                    if (res.isFailure) {
                                        failed = true
                                        break
                                    }
                                    // Pull fresh Rust frame after each unpin because Rust reroutes and
                                    // re-indexes remaining pinned segments on every unpin.
                                    pullBoardFrame(documentId)
                                    val latestUi = _uiState.value.openBoards[documentId]?.ui
                                    if (latestUi?.selectedElbowId != first.elementId) break
                                    curPins = latestUi.selectedElbowPinnedSegments
                                }
                                if (failed) {
                                    updateBoardState(documentId) {
                                        it.copy(statusMessage = ClarityStrings.docBannerChangeRefused)
                                    }
                                }
                                executedAny = true
                            }
                        }
                        BoardMutation.DiscardLocalEdits -> {
                            val res = withContext(ioDispatcher) {
                                runCatching { session.discardLocalEdits() }
                            }
                            if (!isClosing) {
                                res.onSuccess {
                                    updateBoardState(documentId) { it.copy(statusMessage = null) }
                                }.onFailure {
                                    updateBoardState(documentId) {
                                        it.copy(statusMessage = ClarityStrings.docBannerChangeRefused)
                                    }
                                }
                                executedAny = true
                            }
                        }
                        BoardMutation.ReloadSaved -> {
                            if (!isClosing) {
                                val res = withContext(ioDispatcher) {
                                    runCatching { session.reloadSaved() }
                                }
                                res.onSuccess {
                                    updateBoardState(documentId) { it.copy(statusMessage = null) }
                                }.onFailure {
                                    updateBoardState(documentId) {
                                        it.copy(statusMessage = ClarityStrings.docBannerUnavailable)
                                    }
                                }
                                executedAny = true
                            }
                        }
                    }
                }

                // Pull one consolidated frame whenever no immediately-queued follow-up mutation is waiting,
                // skipping frame pulls if the board is closing.
                if (executedAny && !isClosing && carryOver == null) {
                    val peeked = queue.tryReceive().getOrNull()
                    if (peeked != null) {
                        carryOver = peeked
                    } else {
                        pullBoardFrame(documentId)
                    }
                }
            }
        }
    }

    fun boardPointerBatch(
        documentId: String,
        samples: List<BoardPointerSample>,
        camera: BoardCamera,
    ) {
        if (samples.isEmpty() || _uiState.value.isDemoMode) return
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.PointerBatch(samples, camera))
    }

    fun boardCommand(documentId: String, command: BoardCommand) {
        if (_uiState.value.isDemoMode) {
            updateBoardState(documentId) { st ->
                val ui = st.ui ?: return@updateBoardState st
                when (command) {
                    is BoardCommand.SetTool -> st.copy(ui = ui.copy(tool = command.tool))
                    is BoardCommand.SetToolLocked -> st.copy(ui = ui.copy(toolLocked = command.locked))
                    BoardCommand.ToggleGrid -> st.copy(ui = ui.copy(gridEnabled = !ui.gridEnabled))
                    BoardCommand.ToggleSnap -> st.copy(ui = ui.copy(snapEnabled = !ui.snapEnabled))
                    BoardCommand.ClearSelection -> st.copy(
                        ui = ui.copy(selectionCount = 0uL),
                        overlay = st.overlay?.copy(selectionBox = null, snapGuides = emptyList()),
                    )
                    BoardCommand.CancelTextEdit,
                    is BoardCommand.CommitTextEdit,
                    -> st.copy(textEdit = null)
                    is BoardCommand.SetStyle -> {
                        val p = command.patch
                        val cur = ui.style.values
                        val merged = cur.copy(
                            strokeColor = p.strokeColor ?: cur.strokeColor,
                            backgroundColor = p.backgroundColor ?: cur.backgroundColor,
                            strokeWidth = p.strokeWidth ?: cur.strokeWidth,
                            strokeStyle = p.strokeStyle ?: cur.strokeStyle,
                            fillStyle = p.fillStyle ?: cur.fillStyle,
                            roughness = p.roughness ?: cur.roughness,
                            rounded = p.rounded ?: cur.rounded,
                            opacity = p.opacity ?: cur.opacity,
                            fontFamily = p.fontFamily ?: cur.fontFamily,
                            fontSize = p.fontSize ?: cur.fontSize,
                            textAlign = p.textAlign ?: cur.textAlign,
                            startArrowhead = p.startArrowhead ?: cur.startArrowhead,
                            endArrowhead = p.endArrowhead ?: cur.endArrowhead,
                            arrowType = p.arrowType ?: cur.arrowType,
                        )
                        st.copy(ui = ui.copy(style = ui.style.copy(values = merged)))
                    }
                    else -> st
                }
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.Command(command))
    }

    fun boardSendReaction(documentId: String, emoji: String, x: Double, y: Double) {
        if (_uiState.value.isDemoMode) {
            val reactionId = boardReactionSeq.incrementAndGet()
            val name = _uiState.value.myProfile?.displayName ?: "You"
            updateBoardState(documentId) { st ->
                st.copy(
                    reactions = (
                        st.reactions + BoardFloatingReaction(
                            id = reactionId,
                            emoji = emoji,
                            x = x,
                            y = y,
                            senderName = name,
                            color = "#0B7285",
                            createdAtMs = System.currentTimeMillis(),
                        )
                        ).takeLast(16),
                )
            }
            viewModelScope.launch {
                delay(2_500L)
                updateBoardState(documentId) { st ->
                    st.copy(reactions = st.reactions.filterNot { it.id == reactionId })
                }
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.SendReaction(emoji, x, y))
    }

    fun boardStartTimer(documentId: String, durationSecs: UInt) {
        if (_uiState.value.isDemoMode) {
            val name = _uiState.value.myProfile?.displayName ?: "You"
            updateBoardState(documentId) { st ->
                val ov = st.overlay ?: BoardOverlay(emptyList(), emptyList(), null, st.frames, null)
                st.copy(overlay = ov.copy(timer = BoardTimer(startedBy = name, remainingSeconds = durationSecs)))
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.StartTimer(durationSecs))
    }

    fun boardCancelTimer(documentId: String) {
        if (_uiState.value.isDemoMode) {
            updateBoardState(documentId) { st ->
                st.copy(overlay = st.overlay?.copy(timer = null))
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.CancelTimer)
    }

    fun boardUploadImage(
        documentId: String,
        filename: String,
        mimeType: String,
        bytes: ByteArray,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
    ) {
        if (_uiState.value.isDemoMode) return
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            val res = withContext(ioDispatcher) {
                runCatching {
                    session.uploadBoardImage(
                        BoardImageUpload(
                            filename = filename,
                            mimeType = mimeType,
                            bytes = bytes,
                            x = x,
                            y = y,
                            width = width,
                            height = height,
                        ),
                    )
                }
            }
            res.onFailure {
                updateBoardState(documentId) {
                    it.copy(statusMessage = ClarityStrings.boardImageFailed)
                }
            }
            pullBoardFrame(documentId)
        }
    }

    fun boardExportExcalidrawJson(
        documentId: String,
        onReady: (String) -> Unit,
    ) {
        val current = _uiState.value.openBoards[documentId] ?: return
        if (_uiState.value.isDemoMode) {
            onReady("""{"type":"excalidraw","version":2,"source":"alkemio-android","elements":[],"appState":{"viewBackgroundColor":"${current.backgroundColor}"}}""")
            return
        }
        val session = openBoardSessions[documentId] ?: return
        updateBoardState(documentId) { it.copy(exporting = true, statusMessage = null) }
        viewModelScope.launch {
            val res = withContext(ioDispatcher) { runCatching { session.exportExcalidrawJson() } }
            updateBoardState(documentId) { it.copy(exporting = false) }
            res.onSuccess { json -> onReady(json) }
                .onFailure {
                    updateBoardState(documentId) {
                        it.copy(statusMessage = ClarityStrings.docExportFailed)
                    }
                }
        }
    }

    fun boardSetFingerDrawEnabled(documentId: String, enabled: Boolean) {
        updateBoardState(documentId) { it.copy(fingerDrawEnabled = enabled) }
    }

    fun boardSetMinimapVisible(documentId: String, visible: Boolean) {
        val current = _uiState.value.openBoards[documentId] ?: return
        updateBoardState(documentId) { it.copy(minimapVisible = visible) }
        if (!visible) return
        if (_uiState.value.isDemoMode) {
            if (current.minimap == null) {
                val frameIds = current.frames.map { it.id }.toSet()
                val selectedIds = current.ui?.selectedIds.orEmpty().toSet()
                val items = current.itemsById.values.map { item ->
                    val isFrame = item.id in frameIds || item.id.startsWith("el-frame-")
                    BoardMinimapItem(
                        id = item.id,
                        bounds = item.bounds,
                        fillColor = if (isFrame) "#FFFFFF" else "#0B728522",
                        strokeColor = if (isFrame) "#475569" else "#0B7285",
                        isFrame = isFrame,
                        isSelected = item.id in selectedIds,
                    )
                }
                updateBoardState(documentId) {
                    it.copy(minimap = BoardMinimap(current.sceneBounds, null, items))
                }
            }
            return
        }
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            val snap = withContext(ioDispatcher) { runCatching { session.minimap() }.getOrNull() }
            if (snap != null) {
                updateBoardState(documentId) { st ->
                    if (st.minimapVisible) st.copy(minimap = snap) else st
                }
            }
        }
    }

    fun boardSetFindVisible(documentId: String, visible: Boolean) {
        updateBoardState(documentId) { st ->
            if (visible) {
                st.copy(findVisible = true)
            } else {
                st.copy(
                    findVisible = false,
                    findQuery = "",
                    findHits = emptyList(),
                    findActiveIndex = -1,
                )
            }
        }
    }

    fun boardFindText(documentId: String, query: String) {
        val current = _uiState.value.openBoards[documentId] ?: return
        val trimmed = query.trim()
        if (trimmed.isEmpty()) {
            updateBoardState(documentId) {
                it.copy(findQuery = query, findHits = emptyList(), findActiveIndex = -1)
            }
            return
        }
        updateBoardState(documentId) { it.copy(findQuery = query) }
        if (_uiState.value.isDemoMode) {
            val needle = trimmed.lowercase()
            val hits = mutableListOf<BoardSearchHit>()
            for (frame in current.frames) {
                if (frame.name.lowercase().contains(needle)) {
                    hits.add(
                        BoardSearchHit(
                            elementId = frame.id,
                            snippet = frame.name,
                            bounds = BoardRect(frame.x, frame.y, frame.width, frame.height),
                            isFrame = true,
                        ),
                    )
                }
            }
            for (item in current.itemsById.values) {
                val ops = runCatching { io.alkem.messenger.ui.collab.AkdlDecoder.decode(item.ops) }.getOrNull().orEmpty()
                val matchLine = ops.filterIsInstance<io.alkem.messenger.ui.collab.AkdlOp.TextLine>()
                    .firstOrNull { it.text.lowercase().contains(needle) }
                if (matchLine != null) {
                    hits.add(
                        BoardSearchHit(
                            elementId = item.id,
                            snippet = matchLine.text,
                            bounds = item.bounds,
                            isFrame = false,
                        ),
                    )
                }
            }
            val nextIdx = if (hits.isNotEmpty()) 0 else -1
            updateBoardState(documentId) {
                it.copy(findHits = hits, findActiveIndex = nextIdx)
            }
            if (nextIdx >= 0) {
                boardFitElement(documentId, hits[nextIdx].elementId)
            }
            return
        }
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            val hits = withContext(ioDispatcher) {
                runCatching { session.findText(trimmed) }.getOrDefault(emptyList())
            }
            // Drop stale async search results if query changed while running
            val latestQuery = _uiState.value.openBoards[documentId]?.findQuery?.trim()
            if (latestQuery != trimmed) return@launch
            val nextIdx = if (hits.isNotEmpty()) 0 else -1
            updateBoardState(documentId) {
                it.copy(findHits = hits, findActiveIndex = nextIdx)
            }
            if (nextIdx >= 0) {
                boardFitElement(documentId, hits[nextIdx].elementId)
            }
        }
    }

    fun boardStepFindHit(documentId: String, delta: Int) {
        val current = _uiState.value.openBoards[documentId] ?: return
        val hits = current.findHits
        if (hits.isEmpty()) return
        val baseIdx = if (current.findActiveIndex in hits.indices) current.findActiveIndex else 0
        val nextIdx = ((baseIdx + delta) % hits.size + hits.size) % hits.size
        updateBoardState(documentId) { it.copy(findActiveIndex = nextIdx) }
        boardFitElement(documentId, hits[nextIdx].elementId)
    }

    fun boardFitElement(documentId: String, elementId: String) {
        val current = _uiState.value.openBoards[documentId] ?: return
        if (_uiState.value.isDemoMode) {
            val rect = current.findHits.firstOrNull { it.elementId == elementId }?.bounds
                ?: current.itemsById[elementId]?.bounds
                ?: current.frames.firstOrNull { it.id == elementId }?.let {
                    BoardRect(it.x, it.y, it.width, it.height)
                }
                ?: return
            updateBoardState(documentId) { st ->
                st.copy(
                    pendingCameraRequest = BoardCameraRequest.FitRect(rect),
                    cameraRequestNonce = st.cameraRequestNonce + 1L,
                )
            }
            return
        }
        val session = openBoardSessions[documentId] ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { session.fitElement(elementId) } }
            pullBoardFrame(documentId)
        }
    }

    fun boardFitSelection(documentId: String) {
        val current = _uiState.value.openBoards[documentId] ?: return
        val selIds = current.ui?.selectedIds.orEmpty()
        if (selIds.size == 1 && !_uiState.value.isDemoMode) {
            boardFitElement(documentId, selIds.first())
            return
        }
        val rect = current.overlay?.selectionBox?.bounds
            ?: selIds.mapNotNull { current.itemsById[it]?.bounds }.takeIf { it.isNotEmpty() }?.let { rects ->
                val minX = rects.minOf { it.x }
                val minY = rects.minOf { it.y }
                val maxX = rects.maxOf { it.x + it.width }
                val maxY = rects.maxOf { it.y + it.height }
                BoardRect(minX, minY, (maxX - minX).coerceAtLeast(1.0), (maxY - minY).coerceAtLeast(1.0))
            }
            ?: return
        updateBoardState(documentId) { st ->
            st.copy(
                pendingCameraRequest = BoardCameraRequest.FitRect(rect),
                cameraRequestNonce = st.cameraRequestNonce + 1L,
            )
        }
    }

    fun boardResetAllElbowPins(documentId: String, elementId: String) {
        if (_uiState.value.isDemoMode) {
            updateBoardState(documentId) { st ->
                val ui = st.ui ?: return@updateBoardState st
                if (ui.selectedElbowId != elementId) return@updateBoardState st
                st.copy(ui = ui.copy(selectedElbowPinnedSegments = emptyList()))
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.ResetAllElbowPins(elementId))
    }

    fun boardDiscardLocalEdits(documentId: String) {
        if (_uiState.value.isDemoMode) {
            updateBoardState(documentId) { st ->
                st.copy(
                    status = st.status.copy(banner = null, hasUnsavedEdits = false, save = CollabSaveState.SAVED),
                    statusMessage = null,
                )
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.DiscardLocalEdits)
    }

    fun boardReloadSaved(documentId: String) {
        if (_uiState.value.isDemoMode) {
            updateBoardState(documentId) { st ->
                st.copy(
                    status = st.status.copy(
                        phase = CollabPhase.LIVE,
                        banner = null,
                        hasUnsavedEdits = false,
                        save = CollabSaveState.SAVED,
                    ),
                    statusMessage = null,
                )
            }
            return
        }
        if (!openBoardSessions.containsKey(documentId)) return
        enqueueBoardMutation(documentId, BoardMutation.ReloadSaved)
    }

    fun boardSetStatusMessage(documentId: String, message: String) {
        updateBoardState(documentId) { it.copy(statusMessage = message) }
    }

    fun boardClearStatusMessage(documentId: String) {
        updateBoardState(documentId) { it.copy(statusMessage = null) }
    }

    fun closeWhiteboardDocument(documentId: String) {
        boardOpenTokens.remove(documentId)
        val session = openBoardSessions.remove(documentId)
        boardPullMutexes.remove(documentId)
        // Close the queue without cancelling the worker so any already-received/queued final
        // BoardMutation.Command (e.g. CommitTextEdit flushed on Close) drains cleanly before closeWindow().
        boardMutationQueues.remove(documentId)?.close()
        val worker = boardMutationWorkers.remove(documentId)
        boardViewportJobs.remove(documentId)?.cancel()
        boardPendingViewports.remove(documentId)
        _uiState.update { st ->
            st.copy(
                openBoards = st.openBoards - documentId,
                activePhoneBoardId = if (st.activePhoneBoardId == documentId) null else st.activePhoneBoardId,
            )
        }
        maybeMarkSelectedRoomRead()
        maybeMarkOpenThreadRead()
        if (session != null) {
            appShutdownScope.launch(ioDispatcher) {
                if (worker != null) {
                    runCatching { worker.join() }
                }
                runCatching { session.closeWindow() }
            }
        }
    }

    private fun updateBoardState(documentId: String, transform: (ActiveBoardState) -> ActiveBoardState) {
        _uiState.update { st ->
            val current = st.openBoards[documentId] ?: return@update st
            st.copy(openBoards = st.openBoards + (documentId to transform(current)))
        }
    }

    private fun recomputeMemoFindMatches(state: ActiveMemoState): ActiveMemoState {
        val q = state.findQuery
        if (q.isEmpty()) return state.copy(findMatchOffsets = emptyList(), findCurrentIndex = -1)
        val text = (state.snapshot.segments.firstOrNull() as? MemoSegment.Flow)?.flow?.text.orEmpty()
        val matches = buildList {
            var idx = text.indexOf(q, startIndex = 0, ignoreCase = true)
            while (idx >= 0) {
                add(idx)
                idx = text.indexOf(q, startIndex = idx + q.length.coerceAtLeast(1), ignoreCase = true)
            }
        }
        return state.copy(
            findMatchOffsets = matches,
            findCurrentIndex = if (matches.isEmpty()) -1 else 0,
        )
    }

    // MARK: - Spaces Lens, RoomInterest, Activity Briefing & Collabora WOPI (WP-M7-1b)

    @Volatile
    private var spaceLiveEventsSub: EventSubscriptionHandle? = null
    private val spaceLiveSubMutex = Mutex()
    private val appPrefsMutationSeq = AtomicLong(0L)
    private val draftSaveMutex = Mutex()
    private var draftAutosaveJob: Job? = null
    private var alkemioSearchJob: Job? = null
    private var forumLoadJob: Job? = null

    private fun cancelSpacesAndWopiJobs() {
        roomInterestSeq.incrementAndGet()
        roomInterestJob?.cancel()
        roomInterestJob = null
        spaceLoadJob?.cancel()
        spaceLoadJob = null
        spacePostsJob?.cancel()
        spacePostsJob = null
        postResponsesJob?.cancel()
        postResponsesJob = null
        spaceMembersJob?.cancel()
        spaceMembersJob = null
        draftAutosaveJob?.cancel()
        draftAutosaveJob = null
        alkemioSearchJob?.cancel()
        alkemioSearchJob = null
        forumLoadJob?.cancel()
        forumLoadJob = null
        wopiSeq.incrementAndGet()
        wopiRefreshJob?.cancel()
        wopiRefreshJob = null
        pdfSeq.incrementAndGet()
        pdfLoadJob?.cancel()
        pdfLoadJob = null
    }

    private fun clearTrackedRoomInterestSlots() {
        synchronized(roomInterestLock) {
            desiredRoomInterestSlots.clear()
        }
    }

    /**
     * Single serialized reconciler (`roomInterestMutex`) converging Rust's named RoomInterest
     * slots to the latest [desiredRoomInterestSlots]. Guarantees:
     * - Strictly serialized calls to `setRoomInterestSlot` / `clearAllRoomInterestSlots`.
     * - Same-slot replacements call `setRoomInterestSlot(slot, newRoomId, kind)` atomically
     *   in one step (NEVER firing an unordered `null` before the new room).
     * - Stale/cancelled requests NEVER clear a slot that a newer request already owns.
     * - Mid-flight cancellations with no replacement immediately clear the slot before returning.
     */
    private suspend fun reconcileRoomInterestSlotsLocked(
        expectedSlot: String? = null,
        expectedSeq: Long? = null,
    ): Throwable? {
        var expectedFailure: Throwable? = null
        while (true) {
            val desiredSnapshot = synchronized(roomInterestLock) {
                desiredRoomInterestSlots.toMap()
            }

            // 1. Clear any applied slots that are no longer desired
            val toRemove = appliedRoomInterestSlots.keys.filter { it !in desiredSnapshot }
            for (slot in toRemove) {
                val applied = appliedRoomInterestSlots.remove(slot) ?: continue
                runCatching { applied.gateway.setRoomInterestSlot(slot, null, applied.kind) }
            }

            // 2. Apply any desired slot whose (gateway, roomId, kind) differs from applied
            var mutated = false
            for ((slot, target) in desiredSnapshot) {
                val applied = appliedRoomInterestSlots[slot]
                if (applied != null &&
                    applied.gateway === target.gateway &&
                    applied.roomId == target.roomId &&
                    applied.kind == target.kind
                ) {
                    appliedRoomInterestSlots[slot] = target
                    continue
                }
                val res = runCatching { target.gateway.setRoomInterestSlot(slot, target.roomId, target.kind) }
                if (res.isFailure) {
                    if (slot == expectedSlot && target.seq == expectedSeq) {
                        expectedFailure = res.exceptionOrNull()
                    }
                    synchronized(roomInterestLock) {
                        if (desiredRoomInterestSlots[slot]?.seq == target.seq) {
                            desiredRoomInterestSlots.remove(slot)
                        }
                    }
                    mutated = true
                    break
                }
                // Record applied state; if `desiredRoomInterestSlots` shifted while suspended,
                // the next loop iteration under this same Mutex immediately clears or replaces it!
                appliedRoomInterestSlots[slot] = target
                mutated = true
                break
            }

            if (!mutated) {
                val postCheck = synchronized(roomInterestLock) { desiredRoomInterestSlots.toMap() }
                val converged = postCheck.keys == appliedRoomInterestSlots.keys &&
                    postCheck.all { (s, d) ->
                        val a = appliedRoomInterestSlots[s]
                        a != null && a.gateway === d.gateway && a.roomId == d.roomId && a.kind == d.kind
                    }
                if (converged) break
            }
        }
        return expectedFailure
    }

    private fun releaseActiveRoomInterestAsync(slotToClear: String? = null) {
        roomInterestSeq.incrementAndGet()
        roomInterestJob?.cancel()
        roomInterestJob = null
        synchronized(roomInterestLock) {
            if (slotToClear != null) {
                desiredRoomInterestSlots.remove(slotToClear)
            } else {
                desiredRoomInterestSlots.clear()
            }
        }
        appShutdownScope.launch(ioDispatcher) {
            withContext(NonCancellable) {
                roomInterestMutex.withLock {
                    reconcileRoomInterestSlotsLocked()
                }
            }
        }
    }

    fun loadSpaces(refreshRemote: Boolean = true) {
        if (!isExperimentalSpacesEnabled) return
        if (_uiState.value.isDemoMode) {
            _uiState.update {
                it.copy(
                    spaces = DemoFixtureFactory.spaces(),
                    continueWorkingItems = DemoFixtureFactory.continueWorkingItems(),
                    isLoadingSpaces = false,
                    spacesError = null,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            // Instant paint from local cache first (zero blocking network wait)
            val cached = withContext(ioDispatcher) { runCatching { gw.cachedSpaces() }.getOrDefault(emptyList()) }
            if (sessionEpoch.get() != epoch) return@launch
            if (cached.isNotEmpty()) {
                _uiState.update { it.copy(spaces = cached, spacesError = null) }
            }
            if (!refreshRemote) return@launch

            _uiState.update { it.copy(isLoadingSpaces = true, spacesError = null) }
            val spacesResult = withContext(ioDispatcher) { runCatching { gw.listMySpaces() } }
            val continueResult = withContext(ioDispatcher) {
                runCatching { gw.listContinueWorking(12u) }.getOrDefault(emptyList())
            }
            if (sessionEpoch.get() != epoch) return@launch
            spacesResult.onSuccess { remoteSpaces ->
                _uiState.update {
                    it.copy(
                        spaces = remoteSpaces,
                        continueWorkingItems = continueResult,
                        isLoadingSpaces = false,
                        spacesError = null,
                    )
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        continueWorkingItems = continueResult.ifEmpty { it.continueWorkingItems },
                        isLoadingSpaces = false,
                        spacesError = if (it.spaces.isEmpty()) UserFacingError.message(err) else null,
                    )
                }
            }
        }
    }

    /**
     * Locally pins/unpins a Space as a fast lens chip. Never subscribes to any Matrix room.
     */
    fun togglePinSpace(spaceId: String) {
        val current = _uiState.value.spaces.firstOrNull { it.id == spaceId }
            ?: _uiState.value.activeSpaceDetail?.summary?.takeIf { it.id == spaceId }
            ?: return
        val nextPinned = !current.isPinnedLocal
        _uiState.update { st ->
            st.copy(
                spaces = st.spaces.map { if (it.id == spaceId) it.copy(isPinnedLocal = nextPinned) else it },
                activeSpaceDetail = st.activeSpaceDetail?.let { detail ->
                    if (detail.summary.id == spaceId) {
                        detail.copy(summary = detail.summary.copy(isPinnedLocal = nextPinned))
                    } else {
                        detail
                    }
                },
            )
        }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch(ioDispatcher) {
            runCatching { gw.pinSpace(spaceId, nextPinned) }
        }
    }

    fun selectSpaceLens(
        spaceId: String,
        returnTitle: String? = null,
        openSpacesSection: Boolean = true,
    ) {
        if (!isExperimentalSpacesEnabled) return
        // Re-selecting the already active Space simply dismisses the Switcher without wiping post/review/scroll state (Opus #11)
        if (spaceId == _uiState.value.activeSpaceLensId && _uiState.value.activeSpaceDetail != null) {
            _uiState.update {
                it.copy(
                    activeCompactTab = if (openSpacesSection) MobileRootTab.Spaces else it.activeCompactTab,
                    showTabletSpaces = if (openSpacesSection) true else it.showTabletSpaces,
                    showTabletSpacesSwitcher = false,
                    showTabletActivityFeed = if (openSpacesSection) false else it.showTabletActivityFeed,
                    showActivityEarlierScreen = if (openSpacesSection) false else it.showActivityEarlierScreen,
                    activityQueueActive = if (openSpacesSection) false else it.activityQueueActive,
                    showPlatformForum = if (openSpacesSection) false else it.showPlatformForum,
                )
            }
            syncLiveContext()
            return
        }
        if (_uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        releaseActiveRoomInterestAsync()
        spaceLoadJob?.cancel()
        spacePostsJob?.cancel()
        postResponsesJob?.cancel()
        spaceMembersJob?.cancel()

        val prevReturn = returnTitle?.let { SpaceReturnTarget(title = it, spaceId = _uiState.value.activeSpaceLensId) }
            ?: _uiState.value.activeSpaceSummary?.takeIf { it.id != spaceId }?.let {
                SpaceReturnTarget(title = it.displayName, spaceId = it.id)
            }

        _uiState.update {
            it.copy(
                activeCompactTab = if (openSpacesSection) MobileRootTab.Spaces else it.activeCompactTab,
                showTabletSpaces = if (openSpacesSection) true else it.showTabletSpaces,
                showTabletSpacesSwitcher = false,
                showTabletActivityFeed = if (openSpacesSection) false else it.showTabletActivityFeed,
                showActivityEarlierScreen = if (openSpacesSection) false else it.showActivityEarlierScreen,
                activityQueueActive = if (openSpacesSection) false else it.activityQueueActive,
                showPlatformForum = if (openSpacesSection) false else it.showPlatformForum,
                activeSpaceLensId = spaceId,
                activeSpaceScope = SpaceScope.ALL,
                activeSpaceStageId = null,
                spacesNeedsYouExpanded = false,
                activeSpacePost = null,
                reviewModeActive = false,
                reviewModeResponses = emptyList(),
                activeResponseIndex = 0,
                showSpaceOutlineSheet = false,
                showSpaceWelcomeSheet = false,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                spaceReturnTarget = prevReturn,
                isLoadingSpaceLens = true,
                spaceLensError = null,
            )
        }

        if (_uiState.value.isDemoMode) {
            val detail = DemoFixtureFactory.spaceDetail(spaceId)
            val posts = DemoFixtureFactory.spacePosts(spaceId)
            val members = DemoFixtureFactory.spaceMembers(spaceId)
            _uiState.update {
                it.copy(
                    activeSpaceDetail = detail,
                    spacePosts = posts,
                    spacePostsHasMore = false,
                    activeSpaceMembers = members,
                    isLoadingSpaceLens = false,
                    spaceLensError = null,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        syncLiveContext()
        val epoch = sessionEpoch.get()
        spaceLoadJob = viewModelScope.launch {
            val savedLens = withContext(ioDispatcher) { runCatching { gw.getSpaceLensState(spaceId) }.getOrNull() }
            val detailResult = withContext(ioDispatcher) { runCatching { gw.getSpaceDetail(spaceId) } }
            val spaceDrafts = withContext(ioDispatcher) { runCatching { gw.listPostDrafts(null) }.getOrDefault(emptyList()) }
            val watchedRooms = withContext(ioDispatcher) { runCatching { gw.listWatchedSpaceRooms(null) }.getOrDefault(emptyList()) }
            val stageId = savedLens?.activeStageId
            val postsResult = withContext(ioDispatcher) {
                runCatching {
                    gw.listSpacePosts(
                        spaceUuid = spaceId,
                        stageUuid = stageId,
                        kinds = null,
                        order = FfiPostOrder.NEWEST,
                        first = 40u,
                        after = null,
                    )
                }
            }
            if (sessionEpoch.get() != epoch || _uiState.value.activeSpaceLensId != spaceId) return@launch

            val detail = detailResult.getOrNull()
            val postsPage = postsResult.getOrNull()
            val showWelcome = savedLens?.welcomedAtMs == null && detail != null

            _uiState.update { st ->
                st.copy(
                    activeSpaceDetail = detail ?: st.activeSpaceDetail,
                    activeSpaceStageId = stageId,
                    spacePosts = postsPage?.items ?: emptyList(),
                    spacePostsEndCursor = postsPage?.endCursor,
                    spacePostsHasMore = postsPage?.hasNextPage == true,
                    spacePostDrafts = spaceDrafts,
                    watchedRoomIds = watchedRooms.map { it.roomId }.toSet(),
                    showSpaceWelcomeSheet = showWelcome,
                    isLoadingSpaceLens = false,
                    spaceLensError = detailResult.exceptionOrNull()?.let { UserFacingError.message(it) }
                        ?: postsResult.exceptionOrNull()?.let { UserFacingError.message(it) },
                )
            }

            if (detail != null) {
                withContext(ioDispatcher) {
                    runCatching {
                        gw.recordRecentWorkItem(
                            FfiContinueWorkingItem(
                                objectId = detail.summary.id,
                                kind = FfiWorkObjectKind.SPACE,
                                title = detail.summary.displayName,
                                spaceId = detail.summary.id,
                                spaceTitle = detail.summary.displayName,
                                isLocalDraft = false,
                                touchedAtMs = System.currentTimeMillis(),
                            ),
                        )
                    }
                }
            }

            spaceMembersJob = viewModelScope.launch {
                val membersPage = withContext(ioDispatcher) {
                    runCatching { gw.listSpaceMembers(spaceId, null, 30u, null) }.getOrNull()
                }
                if (sessionEpoch.get() == epoch &&
                    _uiState.value.activeSpaceLensId == spaceId &&
                    membersPage != null
                ) {
                    _uiState.update { it.copy(activeSpaceMembers = membersPage.items) }
                }
            }
        }
    }

    fun clearSpaceLens() {
        if (_uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        releaseActiveRoomInterestAsync()
        spaceLoadJob?.cancel()
        spacePostsJob?.cancel()
        postResponsesJob?.cancel()
        if (_uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        spaceMembersJob?.cancel()
        _uiState.update {
            it.copy(
                activeSpaceLensId = null,
                dockedSpaceMemoId = null,
                activeSpaceDetail = null,
                activeSpaceMembers = emptyList(),
                activeSpaceScope = SpaceScope.ALL,
                activeSpaceStageId = null,
                spacePosts = emptyList(),
                spacePostsEndCursor = null,
                spacePostsHasMore = false,
                isLoadingSpaceLens = false,
                spaceLensError = null,
                showSpaceOutlineSheet = false,
                showSpaceWelcomeSheet = false,
                activeSpacePost = null,
                reviewModeActive = false,
                reviewModeResponses = emptyList(),
                activeResponseIndex = 0,
                spaceReturnTarget = null,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
            )
        }
        syncLiveContext()
    }

    fun setSpaceScope(scope: SpaceScope) {
        val prevScope = _uiState.value.activeSpaceScope
        _uiState.update { it.copy(activeSpaceScope = scope) }
        if (scope == SpaceScope.UPDATES) {
            val detail = _uiState.value.activeSpaceDetail
            val updatesRoomId = detail?.updatesRoomId
            if (!updatesRoomId.isNullOrBlank()) {
                openDiscussionRoom(
                    roomId = updatesRoomId,
                    kind = FfiRoomKind.UPDATES,
                    title = "${detail.summary.displayName} · ${ClarityStrings.spacesScopeUpdates}",
                    highlightMessageId = null,
                    canSend = detail.can.createPost,
                    canReact = true,
                    openPhoneSheet = false,
                    ownerTag = "updates",
                )
            }
        } else if (prevScope == SpaceScope.UPDATES && _uiState.value.activeDiscussion?.ownerTag == "updates") {
            closeDiscussionRoom()
        }
    }

    fun selectSpaceStage(stageId: String?) {
        val spaceId = _uiState.value.activeSpaceLensId ?: return
        _uiState.update { it.copy(activeSpaceStageId = stageId) }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        spacePostsJob?.cancel()
        spacePostsJob = viewModelScope.launch {
            withContext(ioDispatcher) {
                val existing = runCatching { gw.getSpaceLensState(spaceId) }.getOrNull()
                runCatching {
                    gw.setSpaceLensState(
                        FfiSpaceLensState(
                            spaceId = spaceId,
                            activeStageId = stageId,
                            activePostId = existing?.activePostId,
                            activeResponseId = existing?.activeResponseId,
                            welcomedAtMs = existing?.welcomedAtMs,
                            updatedAtMs = System.currentTimeMillis(),
                        ),
                    )
                }
            }
            val result = withContext(ioDispatcher) {
                runCatching {
                    gw.listSpacePosts(
                        spaceUuid = spaceId,
                        stageUuid = stageId,
                        kinds = null,
                        order = FfiPostOrder.NEWEST,
                        first = 40u,
                        after = null,
                    )
                }
            }
            if (sessionEpoch.get() != epoch || _uiState.value.activeSpaceLensId != spaceId) return@launch
            result.onSuccess { page ->
                _uiState.update {
                    it.copy(
                        spacePosts = page.items,
                        spacePostsEndCursor = page.endCursor,
                        spacePostsHasMore = page.hasNextPage,
                    )
                }
            }
        }
    }

    fun setSpaceOutlineSheetVisible(visible: Boolean) {
        _uiState.update { it.copy(showSpaceOutlineSheet = visible) }
    }

    fun dismissSpaceWelcome() {
        val spaceId = _uiState.value.activeSpaceLensId
        _uiState.update { it.copy(showSpaceWelcomeSheet = false) }
        if (spaceId == null || _uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val nowMs = System.currentTimeMillis()
        val stageId = _uiState.value.activeSpaceStageId
        viewModelScope.launch(ioDispatcher) {
            val existing = runCatching { gw.getSpaceLensState(spaceId) }.getOrNull()
            runCatching {
                gw.setSpaceLensState(
                    FfiSpaceLensState(
                        spaceId = spaceId,
                        activeStageId = stageId ?: existing?.activeStageId,
                        activePostId = existing?.activePostId,
                        activeResponseId = existing?.activeResponseId,
                        welcomedAtMs = existing?.welcomedAtMs ?: nowMs,
                        updatedAtMs = nowMs,
                    ),
                )
            }
        }
    }

    fun joinActiveSpace() {
        val spaceId = _uiState.value.activeSpaceLensId ?: return
        if (_uiState.value.isJoiningSpace) return
        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                st.copy(
                    activeSpaceDetail = st.activeSpaceDetail?.let { d ->
                        d.copy(
                            membership = d.membership.copy(
                                status = uniffi.alkemio_ffi.FfiSpaceMembershipStatus.MEMBER,
                                wouldJoin = emptyList(),
                            ),
                        )
                    },
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(isJoiningSpace = true) }
            val result = withContext(ioDispatcher) { runCatching { gw.joinSpace(spaceId) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess {
                val refreshed = withContext(ioDispatcher) { runCatching { gw.getSpaceDetail(spaceId) }.getOrNull() }
                if (sessionEpoch.get() == epoch) {
                    _uiState.update { st ->
                        st.copy(
                            activeSpaceDetail = refreshed ?: st.activeSpaceDetail,
                            isJoiningSpace = false,
                        )
                    }
                    loadSpaces(refreshRemote = true)
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(isJoiningSpace = false, errorBanner = UserFacingError.message(err))
                }
            }
        }
    }

    fun openSpacePost(
        post: FfiPostItem,
        enterReviewMode: Boolean = false,
    ) {
        val currentSpaceTitle = _uiState.value.activeSpaceSummary?.displayName ?: post.spaceTitle
        val prevDiscussion = _uiState.value.activeDiscussion
        if (prevDiscussion != null) {
            releaseActiveRoomInterestAsync()
        }
        _uiState.update {
            it.copy(
                activeSpacePost = post,
                reviewModeActive = enterReviewMode,
                reviewModeResponses = if (enterReviewMode) emptyList() else it.reviewModeResponses,
                activeResponseIndex = 0,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                spaceReturnTarget = currentSpaceTitle?.let { t ->
                    SpaceReturnTarget(title = t, spaceId = post.spaceId ?: it.activeSpaceLensId)
                } ?: it.spaceReturnTarget,
            )
        }

        if (_uiState.value.isDemoMode) {
            val responses = DemoFixtureFactory.postResponses(post.id)
            _uiState.update {
                it.copy(
                    reviewModeResponses = responses,
                    isLoadingResponses = false,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        syncLiveContext()
        val epoch = sessionEpoch.get()
        postResponsesJob?.cancel()
        postResponsesJob = viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching {
                    gw.recordRecentWorkItem(
                        FfiContinueWorkingItem(
                            objectId = post.id,
                            kind = FfiWorkObjectKind.POST,
                            title = post.title,
                            spaceId = post.spaceId ?: _uiState.value.activeSpaceLensId,
                            spaceTitle = currentSpaceTitle,
                            isLocalDraft = false,
                            touchedAtMs = System.currentTimeMillis(),
                        ),
                    )
                }
            }

            if (enterReviewMode || post.responseCount > 0u) {
                _uiState.update { it.copy(isLoadingResponses = true) }
                val page = withContext(ioDispatcher) {
                    runCatching {
                        gw.listPostResponses(
                            postUuid = post.id,
                            mineOnly = false,
                            order = FfiPostOrder.NEWEST,
                            first = 40u,
                            after = null,
                        )
                    }.getOrNull()
                }
                if (sessionEpoch.get() == epoch && _uiState.value.activeSpacePost?.id == post.id) {
                    _uiState.update {
                        it.copy(
                            reviewModeResponses = page?.items ?: emptyList(),
                            isLoadingResponses = false,
                        )
                    }
                }
            }

            val fresh = withContext(ioDispatcher) { runCatching { gw.getPostDetail(post.id) }.getOrNull() }
            if (sessionEpoch.get() == epoch && fresh != null && _uiState.value.activeSpacePost?.id == post.id) {
                _uiState.update { st ->
                    st.copy(
                        activeSpacePost = fresh,
                        spacePosts = st.spacePosts.map { if (it.id == fresh.id) fresh else it },
                    )
                }
            }
        }
    }

    fun closeSpacePost() {
        postResponsesJob?.cancel()
        if (_uiState.value.activeDiscussion?.ownerTag != "updates") {
            releaseActiveRoomInterestAsync()
        }
        _uiState.update {
            it.copy(
                activeSpacePost = null,
                reviewModeActive = false,
                reviewModeResponses = emptyList(),
                activeResponseIndex = 0,
                activeDiscussion = if (it.activeDiscussion?.ownerTag == "updates") it.activeDiscussion else null,
                showPhoneDiscussionSheet = false,
            )
        }
        syncLiveContext()
    }

    fun setReviewModeActive(active: Boolean) {
        val post = _uiState.value.activeSpacePost ?: return
        if (_uiState.value.reviewModeActive != active && _uiState.value.activeDiscussion != null) {
            releaseActiveRoomInterestAsync()
            _uiState.update { it.copy(activeDiscussion = null, showPhoneDiscussionSheet = false) }
        }
        if (active && _uiState.value.reviewModeResponses.isEmpty()) {
            openSpacePost(post, enterReviewMode = true)
        } else {
            _uiState.update { it.copy(reviewModeActive = active, activeResponseIndex = 0) }
        }
    }

    fun setTabletSpacesSwitcherVisible(visible: Boolean) {
        _uiState.update { it.copy(showTabletSpacesSwitcher = visible) }
    }

    fun setSpacesNeedsYouExpanded(expanded: Boolean) {
        _uiState.update { it.copy(spacesNeedsYouExpanded = expanded) }
    }

    fun toggleReviewParentExpanded(postId: String) {
        _uiState.update { st ->
            val next = if (postId in st.expandedReviewParentPostIds) {
                st.expandedReviewParentPostIds - postId
            } else {
                st.expandedReviewParentPostIds + postId
            }
            st.copy(expandedReviewParentPostIds = next)
        }
    }

    fun updateActivitySearchQuery(query: String) {
        _uiState.update { it.copy(activitySearchQuery = query) }
    }

    fun toggleActivityStillOpenExpanded() {
        _uiState.update { st ->
            val current = st.isActivityStillOpenExpanded
            st.copy(activityStillOpenExpandedOverride = !current)
        }
    }

    fun setActivityEarlierScreenVisible(visible: Boolean) {
        _uiState.update { it.copy(showActivityEarlierScreen = visible) }
    }

    fun selectReviewResponse(index: Int) {
        val responses = _uiState.value.reviewModeResponses
        if (index !in responses.indices) return
        val wasDiscussionOpen = _uiState.value.activeDiscussion != null &&
            _uiState.value.activeDiscussion?.ownerTag != "updates"
        val prevOpenPhoneSheet = _uiState.value.showPhoneDiscussionSheet
        val targetResp = responses[index]
        val nextRoom = targetResp.room ?: _uiState.value.activeSpacePost?.room
        if (_uiState.value.activeDiscussion?.ownerTag == "response") {
            releaseActiveRoomInterestAsync()
        }
        _uiState.update {
            it.copy(
                activeResponseIndex = index,
                activeDiscussion = if (it.activeDiscussion?.ownerTag == "response") null else it.activeDiscussion,
            )
        }
        // In Review Mode, Discussion follows each selected response cleanly (§3.2).
        if (wasDiscussionOpen && nextRoom != null) {
            openDiscussionRoom(
                roomId = nextRoom.id,
                kind = nextRoom.kind,
                title = targetResp.title,
                canSend = nextRoom.canCreateMessage,
                canReact = nextRoom.canReact,
                openPhoneSheet = prevOpenPhoneSheet,
                ownerTag = "response",
            )
        }
    }

    /**
     * Toggles a local poll option draft selection. NEVER auto-votes on tap;
     * the user must tap the explicit `Submit` button calling [submitPollVote].
     */
    fun togglePollOptionDraft(postId: String, optionId: String) {
        val post = _uiState.value.activeSpacePost?.takeIf { it.id == postId }
            ?: _uiState.value.spacePosts.firstOrNull { it.id == postId }
            ?: _uiState.value.activityPollsByPostId[postId]
            ?: return
        val poll = post.poll ?: return
        val existing = _uiState.value.pollDraftSelections[postId] ?: poll.myVotes.toSet()
        val updated = togglePollDraftOption(poll, existing, optionId)
        _uiState.update { st ->
            st.copy(pollDraftSelections = st.pollDraftSelections + (postId to updated))
        }
    }

    /**
     * Explicit poll vote submission enforcing `minChoices` and `maxChoices`.
     */
    fun submitPollVote(postId: String) {
        val state = _uiState.value
        val post = state.activeSpacePost?.takeIf { it.id == postId }
            ?: state.spacePosts.firstOrNull { it.id == postId }
            ?: state.activityPollsByPostId[postId]
            ?: return
        val poll = post.poll ?: return
        if (postId in state.submittingPollPostIds) return
        val selected = state.pollDraftSelections[postId] ?: poll.myVotes.toSet()
        if (!isPollSelectionValid(poll, selected)) return

        if (state.isDemoMode) {
            val totalBefore = (poll.totalVotes ?: 0u).toInt()
            val addedVote = if (poll.myVotes.isEmpty()) 1 else 0
            val newTotal = (totalBefore + addedVote).coerceAtLeast(1)
            val updatedOptions = poll.options.map { opt ->
                val wasMine = opt.mine
                val nowMine = opt.id in selected
                val baseVotes = (opt.votes ?: 0u).toInt()
                val nextVotes = (baseVotes + (if (nowMine && !wasMine) 1 else 0) - (if (!nowMine && wasMine) 1 else 0)).coerceAtLeast(0)
                val pct = ((nextVotes * 100) / newTotal).coerceIn(0, 100).toUInt()
                opt.copy(votes = nextVotes.toUInt(), percentage = pct, mine = nowMine)
            }
            val updatedPost = post.copy(
                poll = poll.copy(
                    options = updatedOptions,
                    totalVotes = newTotal.toUInt(),
                    myVotes = selected.toList(),
                ),
            )
            _uiState.update { st ->
                st.copy(
                    spacePosts = st.spacePosts.map { if (it.id == postId) updatedPost else it },
                    activeSpacePost = if (st.activeSpacePost?.id == postId) updatedPost else st.activeSpacePost,
                    activityPollsByPostId = if (postId in st.activityPollsByPostId) {
                        st.activityPollsByPostId + (postId to updatedPost)
                    } else {
                        st.activityPollsByPostId
                    },
                    pollDraftSelections = st.pollDraftSelections - postId,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(submittingPollPostIds = it.submittingPollPostIds + postId) }
            val result = withContext(ioDispatcher) {
                runCatching { gw.votePoll(postId, selected.toList()) }
            }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { updatedPost ->
                _uiState.update { st ->
                    st.copy(
                        spacePosts = st.spacePosts.map { if (it.id == postId) updatedPost else it },
                        activeSpacePost = if (st.activeSpacePost?.id == postId) updatedPost else st.activeSpacePost,
                        activityPollsByPostId = if (postId in st.activityPollsByPostId) {
                            st.activityPollsByPostId + (postId to updatedPost)
                        } else {
                            st.activityPollsByPostId
                        },
                        pollDraftSelections = st.pollDraftSelections - postId,
                        submittingPollPostIds = st.submittingPollPostIds - postId,
                    )
                }
            }.onFailure { err ->
                _uiState.update { st ->
                    st.copy(
                        submittingPollPostIds = st.submittingPollPostIds - postId,
                        errorBanner = UserFacingError.message(err),
                    )
                }
            }
        }
    }

    /**
     * Acquires an on-demand `RoomInterest` lease for Post Comments, Space Updates,
     * Document Discussion, or Notification Comment Context. Always releases any prior
     * lease and guarantees zero lease leaks even under coroutine cancellation.
     */
    fun openDiscussionRoom(
        roomId: String,
        kind: FfiRoomKind,
        title: String,
        highlightMessageId: String? = null,
        canSend: Boolean = true,
        canReact: Boolean = true,
        openPhoneSheet: Boolean = true,
        ownerTag: String = "post",
        slot: String = ROOM_INTEREST_SLOT_MAIN,
    ) {
        val seq = roomInterestSeq.incrementAndGet()
        roomInterestJob?.cancel()
        roomInterestJob = null
        val existingDraft = _uiState.value.activeDiscussion
            ?.takeIf { it.roomId == roomId }
            ?.composerText
            .orEmpty()

        _uiState.update {
            it.copy(
                activeDiscussion = ActiveDiscussionState(
                    slot = slot,
                    roomId = roomId,
                    kind = kind,
                    title = title,
                    isConnecting = true,
                    highlightedMessageId = highlightMessageId,
                    composerText = existingDraft,
                    canSend = canSend,
                    canReact = canReact,
                    ownerTag = ownerTag,
                ),
                showPhoneDiscussionSheet = openPhoneSheet,
            )
        }

        if (_uiState.value.isDemoMode) {
            val demoItems = DemoFixtureFactory.discussionTimeline(roomId)
            _uiState.update { st ->
                val cur = st.activeDiscussion ?: return@update st
                if (cur.roomId != roomId) return@update st
                st.copy(
                    activeDiscussion = cur.copy(
                        isConnecting = false,
                        timeline = demoItems,
                    ),
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        // Synchronously record the desired slot (atomically replacing any prior room on the same slot
        // and marking any other active slot for cleanup inside the single serialized Mutex!)
        synchronized(roomInterestLock) {
            desiredRoomInterestSlots.clear()
            if (!storeCleared.get() && sessionEpoch.get() == epoch) {
                desiredRoomInterestSlots[slot] = DesiredRoomInterestSlot(
                    gateway = gw,
                    roomId = roomId,
                    kind = kind,
                    epoch = epoch,
                    seq = seq,
                )
            }
        }
        roomInterestJob = viewModelScope.launch {
            val failure: Throwable? = withContext(NonCancellable + ioDispatcher) {
                roomInterestMutex.withLock {
                    reconcileRoomInterestSlotsLocked(expectedSlot = slot, expectedSeq = seq)
                }
            }
            val stillCurrent = !storeCleared.get() &&
                sessionEpoch.get() == epoch &&
                roomInterestSeq.get() == seq
            if (!stillCurrent) return@launch
            if (failure != null) {
                _uiState.update { st ->
                    val cur = st.activeDiscussion ?: return@update st
                    st.copy(
                        activeDiscussion = cur.copy(
                            isConnecting = false,
                            errorMessage = UserFacingError.message(failure),
                        ),
                    )
                }
                return@launch
            }

            val timelineResult = withContext(ioDispatcher) {
                runCatching {
                    if (!highlightMessageId.isNullOrBlank()) {
                        val ctx = gw.fetchRoomMessageContext(roomId, highlightMessageId, 20u)
                        Triple(ctx.items, ctx.startToken, ctx.endToken)
                    } else {
                        val cached = gw.cachedTimeline(roomId, null, DEFAULT_TIMELINE_LIMIT)
                        if (cached.isNotEmpty()) {
                            Triple(cached, null, null)
                        } else {
                            val page = gw.fetchRoomHistory(roomId, null, DEFAULT_TIMELINE_LIMIT)
                            val afterFetch = gw.cachedTimeline(roomId, null, DEFAULT_TIMELINE_LIMIT)
                            Triple(afterFetch.ifEmpty { page.items }, page.nextBatch, null)
                        }
                    }
                }
            }

            if (sessionEpoch.get() != epoch || roomInterestSeq.get() != seq) return@launch
            timelineResult.onSuccess { (items, startTok, endTok) ->
                _uiState.update { st ->
                    val cur = st.activeDiscussion ?: return@update st
                    if (cur.roomId != roomId) return@update st
                    st.copy(
                        activeDiscussion = cur.copy(
                            isConnecting = false,
                            timeline = items,
                            contextStartToken = startTok,
                            contextEndToken = endTok,
                            errorMessage = null,
                        ),
                    )
                }
            }.onFailure { err ->
                _uiState.update { st ->
                    val cur = st.activeDiscussion ?: return@update st
                    if (cur.roomId != roomId) return@update st
                    st.copy(
                        activeDiscussion = cur.copy(
                            isConnecting = false,
                            errorMessage = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    fun closeDiscussionRoom() {
        releaseActiveRoomInterestAsync()
        _uiState.update {
            it.copy(
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                activeWopiDocument = it.activeWopiDocument?.copy(showDiscussion = false),
                activePdfDocument = it.activePdfDocument?.copy(showDiscussion = false),
            )
        }
    }

    fun setPhoneDiscussionSheetVisible(visible: Boolean) {
        if (!visible) {
            if (_uiState.value.activeDiscussion?.ownerTag != "updates") {
                closeDiscussionRoom()
            } else {
                _uiState.update { it.copy(showPhoneDiscussionSheet = false) }
            }
        } else {
            _uiState.update { it.copy(showPhoneDiscussionSheet = true) }
        }
    }

    fun updateDiscussionComposerText(text: String) {
        _uiState.update { st ->
            val cur = st.activeDiscussion ?: return@update st
            st.copy(activeDiscussion = cur.copy(composerText = text))
        }
    }

    fun clearDiscussionQuote() {
        _uiState.update { st ->
            val cur = st.activeDiscussion ?: return@update st
            st.copy(activeDiscussion = cur.copy(quotedExcerpt = null))
        }
    }

    /**
     * Attaches a removable 1-line quote chip to the Discussion composer (never raw `> text`
     * dumped into the input field, §3.1 #9) and ensures the Discussion panel/sheet is open.
     */
    fun quoteInDiscussion(
        excerpt: String,
        roomId: String? = null,
        kind: FfiRoomKind = FfiRoomKind.COMMENTS,
        title: String = ClarityStrings.spacesDiscussion,
        openPhoneSheet: Boolean = true,
    ) {
        val trimmed = excerpt.trim().replace(Regex("\\s+"), " ").take(280)
        if (trimmed.isEmpty()) return
        val current = _uiState.value.activeDiscussion
        if (current != null && (roomId == null || current.roomId == roomId)) {
            val nextDiscussion = applyDiscussionQuote(current, trimmed)
            _uiState.update {
                it.copy(
                    activeDiscussion = nextDiscussion,
                    showPhoneDiscussionSheet = if (openPhoneSheet) true else it.showPhoneDiscussionSheet,
                    phoneDiscussionDetentIndex = if (openPhoneSheet && it.phoneDiscussionDetentIndex == 0) 1 else it.phoneDiscussionDetentIndex,
                )
            }
        } else if (!roomId.isNullOrBlank()) {
            openDiscussionRoom(
                roomId = roomId,
                kind = kind,
                title = title,
                openPhoneSheet = openPhoneSheet,
                ownerTag = "post",
            )
            _uiState.update { st ->
                val cur = st.activeDiscussion ?: return@update st
                st.copy(
                    activeDiscussion = applyDiscussionQuote(cur, trimmed),
                    phoneDiscussionDetentIndex = if (openPhoneSheet) 1 else st.phoneDiscussionDetentIndex,
                )
            }
        }
    }

    private fun applyDiscussionQuote(
        discussion: ActiveDiscussionState,
        trimmedQuote: String,
    ): ActiveDiscussionState {
        val hasExistingQuote = !discussion.quotedExcerpt.isNullOrBlank()
        val hasExistingDraft = discussion.composerText.isNotBlank()
        return if (hasExistingQuote || hasExistingDraft) {
            // Preserve any existing quote chip and existing draft text; append new quote at the bottom!
            discussion.copy(
                composerText = appendQuotedExcerptToDraft(discussion.composerText, trimmedQuote),
            )
        } else {
            discussion.copy(quotedExcerpt = trimmedQuote)
        }
    }

    fun sendDiscussionMessage() {
        val disc = _uiState.value.activeDiscussion ?: return
        val rawBody = disc.composerText.trim()
        val quote = disc.quotedExcerpt?.trim()?.takeIf { it.isNotEmpty() }
        if (rawBody.isEmpty() || disc.isSending) return
        val body = if (quote != null) "> $quote\n\n$rawBody" else rawBody

        if (_uiState.value.isDemoMode) {
            val syntheticId = "disc-local-${System.currentTimeMillis()}"
            val synthetic = FfiTimelineItem(
                id = syntheticId,
                matrixEventId = "\$$syntheticId",
                roomId = disc.roomId,
                senderId = _uiState.value.myProfile?.id ?: "demo-me",
                senderName = _uiState.value.myProfile?.displayName ?: "You",
                senderAvatarMxc = null,
                senderAvatarMonogram = _uiState.value.myProfile?.avatarMonogram ?: "YO",
                senderAvatarColorIndex = _uiState.value.myProfile?.avatarColorIndex ?: 0u,
                timestampMs = System.currentTimeMillis(),
                bodyPlain = body,
                bodyHtml = null,
                richBlocks = emptyList(),
                mentionedUserIds = emptyList(),
                mentionsRoom = false,
                mediaMxcUri = null,
                mediaMimeType = null,
                mediaFilename = null,
                isVoiceNote = false,
                isRedacted = false,
                isEdited = false,
                replyToId = null,
                threadRootId = null,
                threadReplyCount = 0u,
                reactions = emptyList(),
                sendState = FfiSendState.SENT,
                localEchoId = null,
                serverTsObserved = true,
            )
            _uiState.update { st ->
                val cur = st.activeDiscussion ?: return@update st
                st.copy(
                    activeDiscussion = cur.copy(
                        composerText = "",
                        quotedExcerpt = null,
                        timeline = cur.timeline + synthetic,
                    ),
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { st ->
                val cur = st.activeDiscussion ?: return@update st
                st.copy(activeDiscussion = cur.copy(isSending = true, composerText = "", quotedExcerpt = null))
            }
            val result = withContext(ioDispatcher) {
                runCatching { gw.sendTextMessage(roomUuid = disc.roomId, plain = body) }
            }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess {
                refreshActiveDiscussionTimelineFromCache(disc.roomId)
                _uiState.update { st ->
                    val cur = st.activeDiscussion ?: return@update st
                    if (cur.roomId != disc.roomId) return@update st
                    st.copy(activeDiscussion = cur.copy(isSending = false))
                }
            }.onFailure { err ->
                _uiState.update { st ->
                    val cur = st.activeDiscussion ?: return@update st
                    if (cur.roomId != disc.roomId) return@update st
                    st.copy(
                        activeDiscussion = cur.copy(
                            isSending = false,
                            composerText = if (cur.composerText.isBlank()) rawBody else cur.composerText,
                            quotedExcerpt = cur.quotedExcerpt ?: quote,
                            errorMessage = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    fun toggleDiscussionReaction(item: FfiTimelineItem, emoji: String) {
        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                val cur = st.activeDiscussion ?: return@update st
                val updatedTimeline = cur.timeline.map { msg ->
                    if (msg.id != item.id) return@map msg
                    val existing = msg.reactions.firstOrNull { it.key == emoji }
                    val nextReactions = if (existing == null) {
                        msg.reactions + FfiReactionGroup(key = emoji, count = 1u, reactedByMe = true, myReactionEventId = null)
                    } else if (existing.reactedByMe) {
                        if (existing.count <= 1u) {
                            msg.reactions.filterNot { it.key == emoji }
                        } else {
                            msg.reactions.map {
                                if (it.key == emoji) it.copy(count = it.count - 1u, reactedByMe = false, myReactionEventId = null) else it
                            }
                        }
                    } else {
                        msg.reactions.map {
                            if (it.key == emoji) it.copy(count = it.count + 1u, reactedByMe = true) else it
                        }
                    }
                    msg.copy(reactions = nextReactions)
                }
                st.copy(activeDiscussion = cur.copy(timeline = updatedTimeline))
            }
            return
        }
        val gw = currentClient() ?: return
        viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching { gw.toggleReaction(item.roomId, item.id, emoji) }
            }
            refreshActiveDiscussionTimelineFromCache(item.roomId)
        }
    }

    private fun refreshActiveDiscussionTimelineFromCache(roomId: String) {
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val items = withContext(ioDispatcher) {
                runCatching { gw.cachedTimeline(roomId, null, DEFAULT_TIMELINE_LIMIT) }.getOrNull()
            } ?: return@launch
            if (sessionEpoch.get() != epoch) return@launch
            _uiState.update { st ->
                val cur = st.activeDiscussion ?: return@update st
                if (cur.roomId != roomId) return@update st
                st.copy(activeDiscussion = cur.copy(timeline = items))
            }
        }
    }

    // MARK: - Actionable Activity Briefing, Queue Reader & Comment Context

    private fun hydrateActivityBriefingTargets(items: List<FfiAlkemioNotificationItem>) {
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()

        // Rust already populates `item.invitationAction` with exact verbs — zero N+1 Space probes!
        // Only hydrate open poll cards so Activity `Needs you` can render inline Poll voting.
        val pollPostIds = items
            .filter { it.kind.contains("poll", ignoreCase = true) && !it.targetPostId.isNullOrBlank() }
            .mapNotNull { it.targetPostId }
            .distinct()
        if (pollPostIds.isEmpty()) return

        viewModelScope.launch {
            for (postId in pollPostIds) {
                val post = withContext(ioDispatcher) { runCatching { gw.getPostDetail(postId) }.getOrNull() }
                if (sessionEpoch.get() != epoch) return@launch
                if (post?.poll != null) {
                    _uiState.update { st ->
                        st.copy(activityPollsByPostId = st.activityPollsByPostId + (postId to post))
                    }
                }
            }
        }
    }

    fun respondToMembershipRequest(
        requestId: String,
        event: String,
        notificationId: String? = null,
    ) {
        if (requestId in _uiState.value.respondingRequestIds) return
        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                st.copy(
                    respondedRequestIds = st.respondedRequestIds + requestId,
                )
            }
            if (notificationId != null) {
                markAlkemioNotificationRead(notificationId)
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(respondingRequestIds = it.respondingRequestIds + requestId) }
            val result = withContext(ioDispatcher) {
                runCatching { gw.respondToMembershipRequest(requestId, event) }
            }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess {
                _uiState.update { st ->
                    st.copy(
                        respondingRequestIds = st.respondingRequestIds - requestId,
                        respondedRequestIds = st.respondedRequestIds + requestId,
                    )
                }
                if (notificationId != null) {
                    markAlkemioNotificationRead(notificationId)
                }
                loadSpaces(refreshRemote = true)
            }.onFailure { err ->
                _uiState.update { st ->
                    st.copy(
                        respondingRequestIds = st.respondingRequestIds - requestId,
                        errorBanner = UserFacingError.message(err),
                    )
                }
            }
        }
    }

    /**
     * Exact Comment Deep-Link: calls `fetchRoomMessageContext(roomId, messageId, 20u)` inside
     * an on-demand `RoomInterest` lease and opens Discussion scrolled & highlighted to `messageId`.
     */
    fun openNotificationCommentContext(
        roomId: String,
        messageId: String,
        title: String,
        notificationId: String? = null,
    ) {
        if (notificationId != null) {
            markPersonalMentionOpened(notificationId)
            markAlkemioNotificationRead(notificationId)
        }
        openDiscussionRoom(
            roomId = roomId,
            kind = FfiRoomKind.COMMENTS,
            title = title,
            highlightMessageId = messageId,
            canSend = true,
            canReact = true,
            openPhoneSheet = true,
            ownerTag = "notification",
        )
    }

    fun openNotificationSpaceTarget(
        spaceId: String,
        postId: String? = null,
        notificationId: String? = null,
        fallbackUrl: String? = null,
    ) {
        if (notificationId != null) {
            markPersonalMentionOpened(notificationId)
            markAlkemioNotificationRead(notificationId)
        }
        if (!isExperimentalSpacesEnabled) {
            val externalUrl = fallbackUrl?.trim()?.takeIf { it.isNotEmpty() }
                ?: notificationId?.let { id ->
                    _uiState.value.alkemioNotifications.firstOrNull { it.id == id }?.browserUrl
                }?.trim()?.takeIf { it.isNotEmpty() }
                ?: buildSpaceFallbackBrowserUrl(spaceId, postId)
            _uiState.update { it.copy(pendingExternalBrowserUrl = externalUrl) }
            return
        }
        selectSpaceLens(
            spaceId = spaceId,
            returnTitle = ClarityStrings.navActivity,
            openSpacesSection = true,
        )
        if (!postId.isNullOrBlank()) {
            val gw = currentClient()
            val epoch = sessionEpoch.get()
            if (_uiState.value.isDemoMode) {
                val post = DemoFixtureFactory.spacePosts(spaceId).firstOrNull { it.id == postId }
                if (post != null) openSpacePost(post)
            } else if (gw != null) {
                viewModelScope.launch {
                    val post = withContext(ioDispatcher) { runCatching { gw.getPostDetail(postId) }.getOrNull() }
                    if (sessionEpoch.get() == epoch && post != null) {
                        openSpacePost(post)
                    }
                }
            }
        }
    }

    fun markBriefingReachedFinishLine(nowMs: Long = System.currentTimeMillis()) {
        _uiState.update { it.copy(lastBriefingCaughtUpMs = nowMs) }
    }

    fun startActivityQueue() {
        val queue = _uiState.value.activityBriefing.needsYouQueue
        if (queue.isEmpty()) return
        val first = queue.first()
        _uiState.update {
            it.copy(
                activityQueueActive = true,
                activityQueueIndex = 0,
                selectedNotificationId = first.id,
            )
        }
    }

    /**
     * Advances the Queue Reader anchored on `selectedNotificationId` (Opus B5):
     * - If the currently viewed item is still in `needsYouQueue`, advances to `idx + 1` (or exits on last item
     *   without touching skipped items).
     * - If the currently viewed item just left `needsYouQueue` (e.g. user voted or accepted an invitation),
     *   lands on the item that shifted into `activityQueueIndex` so the next item is NEVER skipped,
     *   or exits cleanly if no subsequent item remains.
     */
    fun nextActivityQueueItem() {
        val st = _uiState.value
        val queue = st.activityBriefing.needsYouQueue
        if (queue.isEmpty()) {
            exitActivityQueue()
            return
        }
        val selectedIdx = st.selectedNotificationId?.let { id -> queue.indexOfFirst { it.id == id } } ?: -1
        val nextIdx = if (selectedIdx >= 0) selectedIdx + 1 else st.activityQueueIndex
        if (nextIdx !in queue.indices) {
            exitActivityQueue()
        } else {
            _uiState.update {
                it.copy(
                    activityQueueActive = true,
                    activityQueueIndex = nextIdx,
                    selectedNotificationId = queue[nextIdx].id,
                )
            }
        }
    }

    /**
     * Single Queue Reader button handler (`Next` -> `Done` on last item, §3.4 & Opus B5):
     * Never marks skipped items read on the server; exits cleanly on `Done` even after resolving
     * the final item.
     */
    fun stepActivityQueue() {
        if (_uiState.value.isOnLastActivityQueueItem) {
            exitActivityQueue()
        } else {
            nextActivityQueueItem()
        }
    }

    fun completeCurrentActivityQueueItem() {
        val st = _uiState.value
        val queue = st.activityBriefing.needsYouQueue
        // Anchor strictly to `selectedNotificationId` so resolving an item never marks a skipped item read!
        val current = st.selectedNotificationId?.let { id -> queue.firstOrNull { it.id == id } }
        if (current == null) {
            nextActivityQueueItem()
            return
        }
        val currentIdx = queue.indexOfFirst { it.id == current.id }.coerceAtLeast(0)
        markAlkemioNotificationRead(current.id)
        _uiState.update { cur ->
            val nextCompleted = cur.completedActivityQueueIds + current.id
            val remaining = classifyActivityBriefing(
                items = cur.filteredAlkemioNotifications,
                respondedRequestIds = cur.respondedRequestIds,
                completedQueueIds = nextCompleted,
                votedPollPostIds = cur.activityPollsByPostId
                    .filterValues { it.poll?.myVotes?.isNotEmpty() == true }
                    .keys,
            ).needsYouQueue
            if (remaining.isEmpty() || currentIdx >= remaining.size) {
                cur.copy(
                    completedActivityQueueIds = nextCompleted,
                    activityQueueActive = false,
                    activityQueueIndex = 0,
                )
            } else {
                cur.copy(
                    completedActivityQueueIds = nextCompleted,
                    activityQueueActive = true,
                    activityQueueIndex = currentIdx,
                    selectedNotificationId = remaining[currentIdx].id,
                )
            }
        }
    }

    fun exitActivityQueue() {
        _uiState.update { it.copy(activityQueueActive = false, activityQueueIndex = 0) }
    }

    fun toggleActivityGroupExpanded(groupId: String) {
        _uiState.update { st ->
            val next = if (groupId in st.expandedActivityGroupIds) {
                st.expandedActivityGroupIds - groupId
            } else {
                st.expandedActivityGroupIds + groupId
            }
            st.copy(expandedActivityGroupIds = next)
        }
    }

    /**
     * Marks every unread notification in a grouped Activity card read in one batch call.
     * Decrements the server unread count by the exact batch delta (never truncating server counts
     * beyond the loaded page) and rolls back both `isRead` and `alkemioNotificationsUnreadCount`
     * on RPC failure.
     */
    fun markActivityGroupRead(itemIds: List<String>) {
        if (itemIds.isEmpty()) return
        val targetSet = itemIds.toSet()
        var unreadIds: List<String> = emptyList()
        _uiState.update { st ->
            val toMark = st.alkemioNotifications
                .filter { it.id in targetSet && !it.isRead }
                .map { it.id }
            unreadIds = toMark
            if (toMark.isEmpty()) return@update st
            val markSet = toMark.toSet()
            val updated = st.alkemioNotifications.map { n ->
                if (n.id in markSet) n.copy(isRead = true) else n
            }
            val delta = toMark.size.toUInt()
            val nextUnread = if (st.alkemioNotificationsUnreadCount >= delta) {
                st.alkemioNotificationsUnreadCount - delta
            } else {
                0u
            }
            st.copy(
                alkemioNotifications = updated,
                alkemioNotificationsUnreadCount = nextUnread,
            )
        }
        if (unreadIds.isEmpty() || _uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        val rollbackSet = unreadIds.toSet()
        val rollbackDelta = unreadIds.size.toUInt()
        viewModelScope.launch {
            val result = withContext(ioDispatcher) { runCatching { gw.markAlkemioNotificationsRead(unreadIds) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { serverUnread ->
                _uiState.update { it.copy(alkemioNotificationsUnreadCount = serverUnread) }
            }.onFailure { err ->
                _uiState.update { st ->
                    var restored = 0u
                    val reverted = st.alkemioNotifications.map { n ->
                        if (n.id in rollbackSet && n.isRead) {
                            restored += 1u
                            n.copy(isRead = false)
                        } else {
                            n
                        }
                    }
                    st.copy(
                        alkemioNotifications = reverted,
                        alkemioNotificationsUnreadCount = st.alkemioNotificationsUnreadCount + restored.coerceAtMost(rollbackDelta),
                        errorBanner = UserFacingError.message(err),
                    )
                }
            }
        }
    }

    /**
     * Opens a Memo inside the Tablet Space Workbench split pane (`WP-M7-1d` / `WP-M7-1e`),
     * sharing the native Yjs Memo session via ref-counted surface holders.
     * Per `docs/SPACES-UX-CONCEPT.md` §2: docking a Memo NEVER closes an open Discussion;
     * active thread, open/closed state, and draft are preserved across docking and resize!
     */
    fun dockSpaceMemo(
        documentId: String,
        title: String,
        browserUrl: String? = null,
        ownerPostId: String? = null,
    ) {
        val cleanId = documentId.trim()
        if (cleanId.isEmpty()) return
        val prevDocked = _uiState.value.dockedSpaceMemoId
        if (prevDocked != null && prevDocked != cleanId) {
            closeMemoDocument(prevDocked, surfaceHolder = MEMO_HOLDER_SPACE_DOCK)
        }
        val opened = openMemoDocument(
            documentId = cleanId,
            title = title,
            browserUrl = browserUrl,
            openInlineInPhoneShell = false,
            surfaceHolder = MEMO_HOLDER_SPACE_DOCK,
        )
        if (opened && _uiState.value.openMemos.containsKey(cleanId)) {
            val resolvedOwner = ownerPostId
                ?: _uiState.value.activeSpacePost?.id
                ?: _uiState.value.spacePosts.firstOrNull { it.document?.id == cleanId }?.id
            _uiState.update {
                it.copy(
                    dockedSpaceMemoId = cleanId,
                    dockedSpaceMemoOwnerId = resolvedOwner,
                )
            }
        }
    }

    /**
     * Toggles docking for a Memo attachment card (`Open beside` / `Showing beside ✓`, §2).
     */
    fun toggleDockSpaceMemo(
        documentId: String,
        title: String,
        browserUrl: String? = null,
        ownerPostId: String? = null,
    ) {
        if (_uiState.value.dockedSpaceMemoId == documentId.trim()) {
            closeDockedSpaceMemo()
        } else {
            dockSpaceMemo(
                documentId = documentId,
                title = title,
                browserUrl = browserUrl,
                ownerPostId = ownerPostId,
            )
        }
    }

    fun closeDockedSpaceMemo() {
        val dockedId = _uiState.value.dockedSpaceMemoId ?: return
        closeMemoDocument(dockedId, surfaceHolder = MEMO_HOLDER_SPACE_DOCK)
    }

    /**
     * Hands the currently docked Memo over to a `DocumentActivity` window without closing the
     * shared Yjs session: registers a transient handover holder before releasing the `dock`
     * holder so the ref-count never drops to zero during Activity launch.
     */
    fun popOutDockedSpaceMemo(): String? {
        val dockedId = _uiState.value.dockedSpaceMemoId ?: return null
        if (!_uiState.value.openMemos.containsKey(dockedId)) {
            _uiState.update { it.copy(dockedSpaceMemoId = null) }
            return null
        }
        val handoverToken = "handover:${java.util.UUID.randomUUID()}"
        synchronized(memoHoldersLock) {
            val holders = memoSurfaceHolders.getOrPut(dockedId) { linkedSetOf() }
            holders.add(handoverToken)
            holders.remove(MEMO_HOLDER_SPACE_DOCK)
        }
        _uiState.update { it.copy(dockedSpaceMemoId = null, dockedSpaceMemoOwnerId = null) }
        return handoverToken
    }

    /**
     * Releases a transient handover token after `DocumentActivity` has adopted the memo under its
     * own surface holder (or if launch was aborted).
     */
    fun releaseMemoHandover(documentId: String, handoverToken: String) {
        closeMemoDocument(documentId, surfaceHolder = handoverToken)
    }

    /**
     * Fallback if launching `DocumentActivity` failed after [popOutDockedSpaceMemo]: seamlessly
     * promotes the handover holder into the in-app full-screen overlay without closing the session.
     */
    fun promoteMemoHandoverToOverlay(documentId: String, handoverToken: String) {
        val cleanId = documentId.trim()
        if (cleanId.isEmpty() || !_uiState.value.openMemos.containsKey(cleanId)) return
        synchronized(memoHoldersLock) {
            val holders = memoSurfaceHolders.getOrPut(cleanId) { linkedSetOf() }
            holders.add(MEMO_HOLDER_PHONE_OVERLAY)
            holders.remove(handoverToken)
        }
        _uiState.update { it.copy(activePhoneMemoId = cleanId) }
    }

    /**
     * Promotes the currently docked Memo into the full-screen overlay without dropping its live Yjs session.
     */
    fun expandDockedSpaceMemo() {
        val dockedId = _uiState.value.dockedSpaceMemoId ?: return
        if (!_uiState.value.openMemos.containsKey(dockedId)) {
            _uiState.update { it.copy(dockedSpaceMemoId = null) }
            return
        }
        synchronized(memoHoldersLock) {
            val holders = memoSurfaceHolders.getOrPut(dockedId) { linkedSetOf() }
            holders.add(MEMO_HOLDER_PHONE_OVERLAY)
            holders.remove(MEMO_HOLDER_SPACE_DOCK)
        }
        _uiState.update {
            it.copy(
                dockedSpaceMemoId = null,
                dockedSpaceMemoOwnerId = null,
                activePhoneMemoId = dockedId,
            )
        }
    }

    /**
     * Evicts local SQLite state for a Space (and its rooms) via Rust `evictSpaceLocalState`
     * and clears active UI state if that Space is currently open.
     */
    fun evictSpaceLocalState(
        spaceId: String,
        spaceRoomIds: List<String> = emptyList(),
    ) {
        if (_uiState.value.activeSpaceLensId == spaceId) {
            clearSpaceLens()
        }
        _uiState.update { st ->
            st.copy(
                spaces = st.spaces.filterNot { it.id == spaceId },
                continueWorkingItems = st.continueWorkingItems.filterNot { it.spaceId == spaceId },
            )
        }
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        viewModelScope.launch(ioDispatcher) {
            runCatching { gw.evictSpaceLocalState(spaceId, spaceRoomIds) }
        }
    }

    // MARK: - Unified Link & Document Router, Native PDF Viewer & Collabora WOPI (WP-M7-1c)

    private fun dismissActiveDocumentViewers() {
        if (_uiState.value.dockedSpaceMemoId != null) {
            closeDockedSpaceMemo()
        }
        if (_uiState.value.activeWopiDocument != null) {
            closeWopiDocumentInternal(reopenUpdates = false)
        }
        if (_uiState.value.activePdfDocument != null) {
            closePdfDocumentInternal(reopenUpdates = false)
        }
        _uiState.value.activePhoneMemoId?.let { closeMemoDocument(it, surfaceHolder = MEMO_HOLDER_PHONE_OVERLAY) }
        _uiState.value.activePhoneBoardId?.let { closeWhiteboardDocument(it) }
    }

    /**
     * Single unified Document opener handling Memo, Whiteboard, Collabora Office, and Native PDF
     * identically from Activity, Spaces, Continue Working, Chats, Threads, Comments, Links, and Push.
     */
    fun openDocument(
        target: UnifiedDocumentTarget,
        isTablet: Boolean = false,
    ) {
        when (target.kind) {
            DocumentKind.MEMO -> {
                if (_uiState.value.activeWopiDocument != null) closeWopiDocumentInternal(reopenUpdates = false)
                if (_uiState.value.activePdfDocument != null) closePdfDocumentInternal(reopenUpdates = false)
                openMemoDocument(
                    documentId = target.id,
                    title = target.title,
                    browserUrl = target.url,
                    openInlineInPhoneShell = true,
                )
            }
            DocumentKind.WHITEBOARD -> {
                if (_uiState.value.activeWopiDocument != null) closeWopiDocumentInternal(reopenUpdates = false)
                if (_uiState.value.activePdfDocument != null) closePdfDocumentInternal(reopenUpdates = false)
                openWhiteboardDocument(
                    documentId = target.id,
                    title = target.title,
                    browserUrl = target.url,
                    openInlineInPhoneShell = true,
                    intent = if (isTablet) DocumentIntent.EDIT else DocumentIntent.VIEW,
                )
            }
            DocumentKind.OFFICE_TEXT,
            DocumentKind.OFFICE_SHEET,
            DocumentKind.OFFICE_SLIDES,
            DocumentKind.OFFICE_DRAWING,
            -> openWopiDocument(
                documentId = target.id,
                title = target.title,
                docType = target.kind,
                browserUrl = resolveSafeWopiBrowserUrl(target.url, null),
                discussionRoomId = target.discussionRoomId,
                discussionTitle = target.title,
                returnTitle = target.returnTitle,
            )
            DocumentKind.PDF -> openPdfDocument(
                documentId = target.id,
                title = target.title,
                browserUrl = target.url,
                discussionRoomId = target.discussionRoomId,
                discussionTitle = target.title,
                returnTitle = target.returnTitle,
            )
            DocumentKind.OTHER -> {
                val safeUrl = target.url?.trim()?.takeIf { it.isNotEmpty() }
                if (safeUrl != null) {
                    _uiState.update { it.copy(pendingExternalBrowserUrl = safeUrl) }
                }
            }
        }
    }

    /**
     * Single unified Link router calling Rust `resolveAlkemioLink(url)` so EVERY clicked link
     * across Chats, Threads, Post Comments, Space Updates, Post bodies, DB `Link` records,
     * Activity, and Push opens natively inside Alkemio when targeting an Alkemio entity,
     * and hands off cleanly to the external browser otherwise.
     */
    fun openLink(
        rawUrl: String,
        isTablet: Boolean = false,
    ) {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return

        if (_uiState.value.isDemoMode) {
            when {
                trimmed.contains("/pdf/") || trimmed.endsWith(".pdf", ignoreCase = true) -> openDocument(
                    UnifiedDocumentTarget(
                        id = "doc-pdf-charter",
                        kind = DocumentKind.PDF,
                        title = "2026 Municipal Climate Charter.pdf",
                        url = trimmed,
                        discussionRoomId = "room-doc-discussion",
                        returnTitle = _uiState.value.activeSpaceSummary?.displayName ?: ClarityStrings.spacesTitle,
                    ),
                    isTablet = isTablet,
                )
                trimmed.contains("/spaces/climate-lab") -> {
                    if (isExperimentalSpacesEnabled) {
                        dismissActiveDocumentViewers()
                        selectSpaceLens("space-climate-lab")
                    } else {
                        _uiState.update { it.copy(pendingExternalBrowserUrl = trimmed) }
                    }
                }
                trimmed.contains("/spaces/open-energy") -> {
                    if (isExperimentalSpacesEnabled) {
                        dismissActiveDocumentViewers()
                        selectSpaceLens("space-open-energy")
                    } else {
                        _uiState.update { it.copy(pendingExternalBrowserUrl = trimmed) }
                    }
                }
                else -> _uiState.update { it.copy(pendingExternalBrowserUrl = trimmed) }
            }
            return
        }

        val gw = currentClient()
        if (gw == null) {
            _uiState.update { it.copy(pendingExternalBrowserUrl = trimmed) }
            return
        }
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val resolved = withContext(ioDispatcher) {
                runCatching { gw.resolveAlkemioLink(trimmed) }.getOrElse { FfiAlkemioLinkTarget.ExternalUrl(trimmed) }
            }
            if (sessionEpoch.get() != epoch) return@launch
            when (resolved) {
                is FfiAlkemioLinkTarget.Chat -> {
                    dismissActiveDocumentViewers()
                    selectRoom(resolved.roomId)
                }
                is FfiAlkemioLinkTarget.Document -> openDocument(
                    UnifiedDocumentTarget(
                        id = resolved.target.id,
                        kind = resolved.target.kind,
                        title = resolved.target.title,
                        url = resolved.target.url,
                        discussionRoomId = resolved.target.discussionRoomId,
                        returnTitle = resolved.target.context ?: _uiState.value.activeSpaceSummary?.displayName,
                    ),
                    isTablet = isTablet,
                )
                is FfiAlkemioLinkTarget.Post -> {
                    if (!isExperimentalSpacesEnabled) {
                        val external = resolved.url?.takeIf { it.isNotBlank() } ?: trimmed
                        _uiState.update { it.copy(pendingExternalBrowserUrl = external) }
                    } else {
                        dismissActiveDocumentViewers()
                        val targetSpaceId = resolved.spaceId
                        if (!targetSpaceId.isNullOrBlank()) {
                            openNotificationSpaceTarget(
                                spaceId = targetSpaceId,
                                postId = resolved.postId,
                                notificationId = null,
                            )
                        } else {
                            val post = withContext(ioDispatcher) { runCatching { gw.getPostDetail(resolved.postId) }.getOrNull() }
                            if (sessionEpoch.get() != epoch) return@launch
                            if (post != null) {
                                post.spaceId?.let { sid ->
                                    selectSpaceLens(sid, returnTitle = _uiState.value.activeSpaceSummary?.displayName)
                                }
                                openSpacePost(post)
                            } else {
                                resolved.url?.let { fallback ->
                                    _uiState.update { it.copy(pendingExternalBrowserUrl = fallback) }
                                }
                            }
                        }
                    }
                }
                is FfiAlkemioLinkTarget.Space -> {
                    if (!isExperimentalSpacesEnabled) {
                        val external = resolved.url?.takeIf { it.isNotBlank() } ?: trimmed
                        _uiState.update { it.copy(pendingExternalBrowserUrl = external) }
                    } else {
                        dismissActiveDocumentViewers()
                        selectSpaceLens(
                            spaceId = resolved.spaceId,
                            returnTitle = _uiState.value.activeSpaceSummary?.displayName,
                        )
                    }
                }
                is FfiAlkemioLinkTarget.ExternalUrl -> {
                    _uiState.update { it.copy(pendingExternalBrowserUrl = resolved.url) }
                }
            }
        }
    }

    private fun buildSpaceFallbackBrowserUrl(spaceId: String, postId: String?): String {
        val base = _uiState.value.connectionConfig.homeserverUrl.trimEnd('/')
        return if (!postId.isNullOrBlank()) "$base/spaces/$spaceId/posts/$postId" else "$base/spaces/$spaceId"
    }

    fun openContinueWorkingItem(
        item: FfiContinueWorkingItem,
        isTablet: Boolean,
    ) {
        if (item.isLocalDraft) {
            if (!isExperimentalSpacesEnabled) return
            openDraftById(item.objectId)
            return
        }
        when (item.kind) {
            FfiWorkObjectKind.SPACE -> if (isExperimentalSpacesEnabled) selectSpaceLens(item.objectId)
            FfiWorkObjectKind.POST,
            FfiWorkObjectKind.RESPONSE,
            -> {
                if (!isExperimentalSpacesEnabled) return
                val targetSpaceId = item.spaceId
                if (!targetSpaceId.isNullOrBlank()) {
                    openNotificationSpaceTarget(spaceId = targetSpaceId, postId = item.objectId)
                }
            }
            FfiWorkObjectKind.MEMO -> openDocument(
                UnifiedDocumentTarget(
                    id = item.objectId,
                    kind = DocumentKind.MEMO,
                    title = item.title,
                    returnTitle = item.spaceTitle,
                ),
                isTablet = isTablet,
            )
            FfiWorkObjectKind.WHITEBOARD -> openDocument(
                UnifiedDocumentTarget(
                    id = item.objectId,
                    kind = DocumentKind.WHITEBOARD,
                    title = item.title,
                    returnTitle = item.spaceTitle,
                ),
                isTablet = isTablet,
            )
            FfiWorkObjectKind.OFFICE_DOC -> openDocument(
                UnifiedDocumentTarget(
                    id = item.objectId,
                    kind = DocumentKind.OFFICE_TEXT,
                    title = item.title,
                    returnTitle = item.spaceTitle,
                ),
                isTablet = isTablet,
            )
            FfiWorkObjectKind.PDF -> openDocument(
                UnifiedDocumentTarget(
                    id = item.objectId,
                    kind = DocumentKind.PDF,
                    title = item.title,
                    returnTitle = item.spaceTitle,
                ),
                isTablet = isTablet,
            )
        }
    }

    fun openSpaceDocument(
        doc: FfiSpaceDocumentSummary,
        discussionRoomId: String? = null,
        discussionTitle: String? = null,
        returnTitle: String? = null,
        postBrowserUrl: String? = null,
        isTablet: Boolean = false,
    ) {
        openDocument(
            UnifiedDocumentTarget(
                id = doc.id,
                kind = doc.docType,
                title = doc.title.ifBlank { discussionTitle ?: ClarityStrings.officeTypeText },
                url = resolveSafeWopiBrowserUrl(postBrowserUrl, null)
                    ?: resolveSafeWopiBrowserUrl(doc.url, null)
                    ?: doc.url,
                discussionRoomId = discussionRoomId,
                returnTitle = returnTitle,
            ),
            isTablet = isTablet,
        )
    }

    fun openWopiDocument(
        documentId: String,
        title: String,
        docType: DocumentKind = DocumentKind.OFFICE_TEXT,
        browserUrl: String? = null,
        discussionRoomId: String? = null,
        discussionTitle: String? = null,
        returnTitle: String? = null,
    ) {
        // Properly tear down any open PDF viewer (cancels in-flight PDF job & clears its slot)
        if (_uiState.value.activePdfDocument != null) {
            closePdfDocumentInternal(reopenUpdates = false)
        }
        val seq = wopiSeq.incrementAndGet()
        wopiRefreshJob?.cancel()
        wopiRefreshJob = null
        // Release any active Discussion / Updates RoomInterest since WOPI opens with Discussion hidden
        if (_uiState.value.activeDiscussion != null) {
            releaseActiveRoomInterestAsync()
        }

        _uiState.update {
            it.copy(
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                activePdfDocument = null,
                activeWopiDocument = ActiveWopiDocumentState(
                    documentId = documentId,
                    title = title,
                    docType = docType,
                    browserUrl = resolveSafeWopiBrowserUrl(browserUrl, null),
                    session = null,
                    isLoading = true,
                    errorMessage = null,
                    discussionRoomId = discussionRoomId,
                    discussionTitle = discussionTitle ?: title,
                    showDiscussion = false,
                    returnTitle = returnTitle ?: it.activeSpaceSummary?.displayName,
                ),
            )
        }

        if (_uiState.value.isDemoMode) {
            val demoSession = DemoFixtureFactory.wopiSession(documentId, title, docType)
            _uiState.update { st ->
                val cur = st.activeWopiDocument ?: return@update st
                st.copy(
                    activeWopiDocument = cur.copy(
                        session = demoSession,
                        isLoading = false,
                        errorMessage = null,
                    ),
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching {
                    gw.recordRecentWorkItem(
                        FfiContinueWorkingItem(
                            objectId = documentId,
                            kind = FfiWorkObjectKind.OFFICE_DOC,
                            title = title,
                            spaceId = _uiState.value.activeSpaceLensId,
                            spaceTitle = returnTitle ?: _uiState.value.activeSpaceSummary?.displayName,
                            isLocalDraft = false,
                            touchedAtMs = System.currentTimeMillis(),
                        ),
                    )
                }
            }

            val result = withContext(ioDispatcher) { runCatching { gw.openWopiDocument(documentId) } }
            if (sessionEpoch.get() != epoch || wopiSeq.get() != seq) return@launch
            result.onSuccess { session ->
                _uiState.update { st ->
                    val cur = st.activeWopiDocument ?: return@update st
                    if (cur.documentId != documentId) return@update st
                    st.copy(
                        activeWopiDocument = cur.copy(
                            title = session.title.ifBlank { cur.title },
                            docType = session.docType,
                            session = session,
                            isLoading = false,
                            errorMessage = null,
                        ),
                    )
                }
                scheduleWopiRefresh(documentId = documentId, expiresAtMs = session.expiresAtMs, seq = seq, epoch = epoch)
            }.onFailure { err ->
                _uiState.update { st ->
                    val cur = st.activeWopiDocument ?: return@update st
                    if (cur.documentId != documentId) return@update st
                    st.copy(
                        activeWopiDocument = cur.copy(
                            isLoading = false,
                            errorMessage = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    private fun scheduleWopiRefresh(
        documentId: String,
        expiresAtMs: Long,
        seq: Long,
        epoch: Long,
        isRetry: Boolean = false,
    ) {
        wopiRefreshJob?.cancel()
        val nowMs = System.currentTimeMillis()
        val delayMs = if (isRetry) {
            wopiRetryDelayOverrideMs ?: RustSpacesContractHelpers.computeWopiRetryDelayMs(expiresAtMs, nowMs)?.toLong()
        } else {
            wopiRefreshDelayOverrideMs ?: RustSpacesContractHelpers.computeWopiRefreshDelayMs(expiresAtMs, nowMs)?.toLong()
        } ?: return
        wopiRefreshJob = viewModelScope.launch {
            delay(delayMs)
            if (sessionEpoch.get() != epoch || wopiSeq.get() != seq) return@launch
            val gw = currentClient() ?: return@launch
            val refreshResult = withContext(ioDispatcher) { runCatching { gw.openWopiDocument(documentId) } }
            if (sessionEpoch.get() != epoch || wopiSeq.get() != seq) return@launch
            val refreshed = refreshResult.getOrNull()
            if (refreshed == null) {
                // Keep the live WebView open and retry cleanly using Rust's retry backoff
                scheduleWopiRefresh(
                    documentId = documentId,
                    expiresAtMs = expiresAtMs,
                    seq = seq,
                    epoch = epoch,
                    isRetry = true,
                )
                return@launch
            }
            _uiState.update { st ->
                val cur = st.activeWopiDocument ?: return@update st
                if (cur.documentId != documentId) return@update st
                st.copy(
                    activeWopiDocument = cur.copy(
                        session = refreshed,
                        reloadNonce = cur.reloadNonce + 1L,
                    ),
                )
            }
            scheduleWopiRefresh(documentId = documentId, expiresAtMs = refreshed.expiresAtMs, seq = seq, epoch = epoch)
        }
    }

    fun reloadWopiDocument() {
        val current = _uiState.value.activeWopiDocument ?: return
        openWopiDocument(
            documentId = current.documentId,
            title = current.title,
            docType = current.docType,
            browserUrl = current.browserUrl,
            discussionRoomId = current.discussionRoomId,
            discussionTitle = current.discussionTitle,
            returnTitle = current.returnTitle,
        )
    }

    fun toggleWopiDiscussion(isCompact: Boolean = false) {
        val current = _uiState.value.activeWopiDocument ?: return
        val nextShow = !current.showDiscussion
        _uiState.update { st ->
            st.copy(activeWopiDocument = st.activeWopiDocument?.copy(showDiscussion = nextShow))
        }
        val roomId = current.discussionRoomId
        val slot = wopiRoomInterestSlot(current.documentId)
        if (nextShow && !roomId.isNullOrBlank()) {
            openDiscussionRoom(
                roomId = roomId,
                kind = FfiRoomKind.COMMENTS,
                title = current.discussionTitle ?: current.title,
                openPhoneSheet = isCompact,
                ownerTag = "wopi",
                slot = slot,
            )
        } else if (!nextShow && _uiState.value.activeDiscussion?.ownerTag == "wopi") {
            closeDiscussionRoom()
        }
    }

    fun closeWopiDocument() {
        closeWopiDocumentInternal(reopenUpdates = true)
    }

    private fun closeWopiDocumentInternal(reopenUpdates: Boolean) {
        val docId = _uiState.value.activeWopiDocument?.documentId
        wopiSeq.incrementAndGet()
        wopiRefreshJob?.cancel()
        wopiRefreshJob = null
        clearEphemeralWopiBrowserStorage()
        if (_uiState.value.activeDiscussion?.ownerTag == "wopi" || docId != null) {
            releaseActiveRoomInterestAsync(docId?.let { wopiRoomInterestSlot(it) })
        }
        _uiState.update {
            it.copy(
                activeWopiDocument = null,
                activeDiscussion = if (it.activeDiscussion?.ownerTag == "wopi") null else it.activeDiscussion,
                showPhoneDiscussionSheet = if (it.activeDiscussion?.ownerTag == "wopi") false else it.showPhoneDiscussionSheet,
            )
        }
        if (reopenUpdates) {
            maybeReopenSpaceUpdatesScope()
        }
    }

    // MARK: - Native In-App PDF Viewer (WP-M7-1c)

    fun openPdfDocument(
        documentId: String,
        title: String,
        browserUrl: String? = null,
        discussionRoomId: String? = null,
        discussionTitle: String? = null,
        returnTitle: String? = null,
    ) {
        // Properly tear down any open WOPI session (bumps wopiSeq, cancels refresh, clears slot & cookies/WebStorage!)
        if (_uiState.value.activeWopiDocument != null) {
            closeWopiDocumentInternal(reopenUpdates = false)
        }
        val seq = pdfSeq.incrementAndGet()
        pdfLoadJob?.cancel()
        pdfLoadJob = null
        if (_uiState.value.activeDiscussion != null) {
            releaseActiveRoomInterestAsync()
        }

        _uiState.update {
            it.copy(
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                activeWopiDocument = null,
                activePdfDocument = ActivePdfDocumentState(
                    documentId = documentId,
                    title = title,
                    browserUrl = browserUrl,
                    cached = null,
                    isLoading = true,
                    errorMessage = null,
                    discussionRoomId = discussionRoomId,
                    discussionTitle = discussionTitle ?: title,
                    showDiscussion = false,
                    returnTitle = returnTitle ?: it.activeSpaceSummary?.displayName,
                ),
            )
        }

        if (_uiState.value.isDemoMode) {
            val demoPdf = DemoFixtureFactory.cachedPdfDocument(documentId, title)
            _uiState.update { st ->
                val cur = st.activePdfDocument ?: return@update st
                st.copy(
                    activePdfDocument = cur.copy(
                        title = demoPdf.title.ifBlank { cur.title },
                        cached = demoPdf,
                        discussionRoomId = demoPdf.discussionRoomId ?: cur.discussionRoomId,
                        isLoading = false,
                        errorMessage = null,
                    ),
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        pdfLoadJob = viewModelScope.launch {
            withContext(ioDispatcher) {
                runCatching {
                    gw.recordRecentWorkItem(
                        FfiContinueWorkingItem(
                            objectId = documentId,
                            kind = FfiWorkObjectKind.PDF,
                            title = title,
                            spaceId = _uiState.value.activeSpaceLensId,
                            spaceTitle = returnTitle ?: _uiState.value.activeSpaceSummary?.displayName,
                            isLocalDraft = false,
                            touchedAtMs = System.currentTimeMillis(),
                        ),
                    )
                }
            }
            val result = withContext(ioDispatcher) { runCatching { gw.fetchDocumentPdf(documentId) } }
            if (sessionEpoch.get() != epoch || pdfSeq.get() != seq) return@launch
            result.onSuccess { cached ->
                _uiState.update { st ->
                    val cur = st.activePdfDocument ?: return@update st
                    if (cur.documentId != documentId) return@update st
                    st.copy(
                        activePdfDocument = cur.copy(
                            title = cached.title.ifBlank { cur.title },
                            browserUrl = cached.url ?: cur.browserUrl,
                            cached = cached,
                            discussionRoomId = cached.discussionRoomId ?: cur.discussionRoomId,
                            isLoading = false,
                            errorMessage = null,
                        ),
                    )
                }
            }.onFailure { err ->
                _uiState.update { st ->
                    val cur = st.activePdfDocument ?: return@update st
                    if (cur.documentId != documentId) return@update st
                    st.copy(
                        activePdfDocument = cur.copy(
                            isLoading = false,
                            errorMessage = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    fun reloadPdfDocument() {
        val current = _uiState.value.activePdfDocument ?: return
        val documentId = current.documentId
        val seq = pdfSeq.incrementAndGet()
        pdfLoadJob?.cancel()
        pdfLoadJob = null

        _uiState.update { st ->
            val cur = st.activePdfDocument ?: return@update st
            if (cur.documentId != documentId) return@update st
            st.copy(
                activePdfDocument = cur.copy(
                    isLoading = true,
                    errorMessage = if (cur.cached == null) null else cur.errorMessage,
                    reloadErrorMessage = null,
                ),
            )
        }

        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                val cur = st.activePdfDocument ?: return@update st
                if (cur.documentId != documentId) return@update st
                st.copy(
                    activePdfDocument = cur.copy(
                        isLoading = false,
                        errorMessage = null,
                        reloadErrorMessage = null,
                        reloadGeneration = cur.reloadGeneration + 1L,
                    ),
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        pdfLoadJob = viewModelScope.launch {
            val result = withContext(ioDispatcher) { runCatching { gw.reloadDocumentPdf(documentId) } }
            if (sessionEpoch.get() != epoch || pdfSeq.get() != seq) return@launch
            result.onSuccess { cached ->
                _uiState.update { st ->
                    val cur = st.activePdfDocument ?: return@update st
                    if (cur.documentId != documentId) return@update st
                    st.copy(
                        activePdfDocument = cur.copy(
                            title = cached.title.ifBlank { cur.title },
                            browserUrl = cached.url ?: cur.browserUrl,
                            cached = cached,
                            discussionRoomId = cached.discussionRoomId ?: cur.discussionRoomId,
                            isLoading = false,
                            errorMessage = null,
                            reloadErrorMessage = null,
                            reloadGeneration = cur.reloadGeneration + 1L,
                        ),
                    )
                }
            }.onFailure { err ->
                val msg = UserFacingError.message(err)
                _uiState.update { st ->
                    val cur = st.activePdfDocument ?: return@update st
                    if (cur.documentId != documentId) return@update st
                    val hasValidOpenPdf = !cur.cached?.localPath.isNullOrBlank()
                    st.copy(
                        activePdfDocument = if (hasValidOpenPdf) {
                            // Keep the valid open PDF rendered and show a calm non-blocking reload error banner
                            cur.copy(
                                isLoading = false,
                                errorMessage = null,
                                reloadErrorMessage = msg,
                            )
                        } else {
                            cur.copy(
                                isLoading = false,
                                errorMessage = msg,
                                reloadErrorMessage = null,
                            )
                        },
                    )
                }
            }
        }
    }

    fun dismissPdfReloadError() {
        _uiState.update { st ->
            val cur = st.activePdfDocument ?: return@update st
            if (cur.reloadErrorMessage == null) return@update st
            st.copy(activePdfDocument = cur.copy(reloadErrorMessage = null))
        }
    }

    fun togglePdfDiscussion(isCompact: Boolean = false) {
        val current = _uiState.value.activePdfDocument ?: return
        val nextShow = !current.showDiscussion
        _uiState.update { st ->
            st.copy(activePdfDocument = st.activePdfDocument?.copy(showDiscussion = nextShow))
        }
        val roomId = current.discussionRoomId
        val slot = pdfRoomInterestSlot(current.documentId)
        if (nextShow && !roomId.isNullOrBlank()) {
            openDiscussionRoom(
                roomId = roomId,
                kind = FfiRoomKind.COMMENTS,
                title = current.discussionTitle ?: current.title,
                openPhoneSheet = isCompact,
                ownerTag = "pdf",
                slot = slot,
            )
        } else if (!nextShow && _uiState.value.activeDiscussion?.ownerTag == "pdf") {
            closeDiscussionRoom()
        }
    }

    fun closePdfDocument() {
        closePdfDocumentInternal(reopenUpdates = true)
    }

    private fun closePdfDocumentInternal(reopenUpdates: Boolean) {
        val docId = _uiState.value.activePdfDocument?.documentId
        pdfSeq.incrementAndGet()
        pdfLoadJob?.cancel()
        pdfLoadJob = null
        if (_uiState.value.activeDiscussion?.ownerTag == "pdf" || docId != null) {
            releaseActiveRoomInterestAsync(docId?.let { pdfRoomInterestSlot(it) })
        }
        _uiState.update {
            it.copy(
                activePdfDocument = null,
                activeDiscussion = if (it.activeDiscussion?.ownerTag == "pdf") null else it.activeDiscussion,
                showPhoneDiscussionSheet = if (it.activeDiscussion?.ownerTag == "pdf") false else it.showPhoneDiscussionSheet,
            )
        }
        if (reopenUpdates) {
            maybeReopenSpaceUpdatesScope()
        }
    }

    private fun maybeReopenSpaceUpdatesScope() {
        val state = _uiState.value
        val inSpaces = state.showTabletSpaces || state.activeCompactTab == MobileRootTab.Spaces
        if (inSpaces &&
            state.activeSpaceLensId != null &&
            state.activeSpaceScope == SpaceScope.UPDATES &&
            state.activeDiscussion == null &&
            state.activeWopiDocument == null &&
            state.activePdfDocument == null
        ) {
            setSpaceScope(SpaceScope.UPDATES)
        }
    }

    private fun clearEphemeralWopiBrowserStorage() {
        runCatching { android.webkit.WebStorage.getInstance().deleteAllData() }
        runCatching {
            val cm = android.webkit.CookieManager.getInstance()
            cm.removeAllCookies(null)
            cm.flush()
        }
    }

    // MARK: - Spaces Phase 2: Drafts, Contribute, React, Watch, Search, Apply, Forum & Live Updates (WP-M7-2b)

    fun openNewPostComposer(kind: FfiPostDraftKind = FfiPostDraftKind.TEXT) {
        val state = _uiState.value
        val spaceId = state.activeSpaceLensId ?: return
        val stageId = state.activeSpaceStageId ?: state.activeSpaceDetail?.currentStageId
        _uiState.update {
            it.copy(
                postComposer = PostComposerState(
                    mode = PostComposerMode.CREATE_POST,
                    draftId = "",
                    spaceId = spaceId,
                    parentId = spaceId,
                    parentIsPost = false,
                    parentTitle = state.activeSpaceSummary?.displayName,
                    stageId = stageId,
                    kind = kind,
                ),
            )
        }
    }

    fun openAddResponseComposer(
        calloutPost: FfiPostItem,
        kind: FfiPostDraftKind = FfiPostDraftKind.TEXT,
    ) {
        val spaceId = calloutPost.spaceId ?: _uiState.value.activeSpaceLensId ?: return
        _uiState.update {
            it.copy(
                postComposer = PostComposerState(
                    mode = PostComposerMode.ADD_RESPONSE,
                    draftId = "",
                    spaceId = spaceId,
                    parentId = calloutPost.id,
                    parentIsPost = true,
                    parentTitle = calloutPost.title,
                    stageId = calloutPost.stageId,
                    kind = kind,
                ),
            )
        }
    }

    fun openForumDiscussionComposer(category: FfiForumCategoryView) {
        val forumId = _uiState.value.platformForum?.id ?: category.id
        _uiState.update {
            it.copy(
                postComposer = PostComposerState(
                    mode = PostComposerMode.CREATE_FORUM_DISCUSSION,
                    draftId = "",
                    spaceId = forumId,
                    parentId = category.id,
                    parentIsPost = false,
                    parentTitle = category.title,
                    stageId = null,
                    kind = FfiPostDraftKind.TEXT,
                ),
            )
        }
    }

    fun openStandaloneDocumentComposer(kind: FfiPostDraftKind = FfiPostDraftKind.MEMO) {
        val state = _uiState.value
        val parentId = state.activeSpacePost?.id ?: state.activeSpaceLensId ?: return
        val spaceId = state.activeSpaceLensId ?: parentId
        _uiState.update {
            it.copy(
                postComposer = PostComposerState(
                    mode = PostComposerMode.CREATE_STANDALONE_DOC,
                    draftId = "",
                    spaceId = spaceId,
                    parentId = parentId,
                    parentIsPost = state.activeSpacePost != null,
                    parentTitle = state.activeSpacePost?.title ?: state.activeSpaceSummary?.displayName,
                    kind = kind,
                ),
            )
        }
    }

    fun openEditPostComposer(post: FfiPostItem) {
        val spaceId = post.spaceId ?: _uiState.value.activeSpaceLensId ?: ""
        val initialTagline = post.tagline.orEmpty()
        val initialDescription = post.description.orEmpty()
        _uiState.update {
            it.copy(
                postComposer = PostComposerState(
                    mode = PostComposerMode.EDIT_POST,
                    spaceId = spaceId,
                    parentId = post.parentPostId ?: spaceId,
                    parentIsPost = post.parentPostId != null,
                    parentTitle = post.spaceTitle,
                    stageId = post.stageId,
                    kind = FfiPostDraftKind.TEXT,
                    title = post.title,
                    tagline = initialTagline,
                    description = initialDescription,
                    tags = post.tags,
                    commentsEnabled = post.commentsEnabled,
                    editingPostId = post.id,
                    originalTagline = initialTagline,
                    originalDescription = initialDescription,
                ),
            )
        }
    }

    fun openDraftInComposer(draft: FfiSpacePostDraft) {
        val mode = when {
            draft.parentIsPost -> PostComposerMode.ADD_RESPONSE
            _uiState.value.platformForum?.id == draft.spaceId -> PostComposerMode.CREATE_FORUM_DISCUSSION
            else -> PostComposerMode.CREATE_POST
        }
        _uiState.update {
            it.copy(
                postComposer = PostComposerState(
                    mode = mode,
                    draftId = draft.id,
                    spaceId = draft.spaceId,
                    parentId = draft.parentId,
                    parentIsPost = draft.parentIsPost,
                    stageId = draft.stageId,
                    kind = draft.kind,
                    title = draft.title,
                    tagline = draft.tagline.orEmpty(),
                    description = draft.description.orEmpty(),
                    linkUrl = draft.linkUrl.orEmpty(),
                    initialMarkdown = draft.initialMarkdown.orEmpty(),
                    tags = draft.tags,
                    commentsEnabled = draft.commentsEnabled,
                    publishImmediately = draft.publishImmediately,
                    notifyMembers = draft.notifyMembers,
                    publishState = draft.publishState,
                    lastError = draft.lastError,
                ),
            )
        }
    }

    fun openDraftById(draftId: String) {
        val existing = _uiState.value.spacePostDrafts.firstOrNull { it.id == draftId }
        if (existing != null) {
            openDraftInComposer(existing)
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val all = withContext(ioDispatcher) { runCatching { gw.listPostDrafts(null) }.getOrDefault(emptyList()) }
            if (sessionEpoch.get() != epoch) return@launch
            _uiState.update { it.copy(spacePostDrafts = all) }
            all.firstOrNull { it.id == draftId }?.let { openDraftInComposer(it) }
        }
    }

    fun dismissPostComposer() {
        val current = _uiState.value.postComposer ?: return
        if (current.isPublishing) return
        draftAutosaveJob?.cancel()
        if (current.supportsDraftAutosave &&
            (current.title.isNotBlank() || current.description.isNotBlank() || current.linkUrl.isNotBlank())
        ) {
            saveCurrentDraftNow(closeAfter = true)
        } else {
            _uiState.update { it.copy(postComposer = null) }
        }
    }

    fun updatePostComposer(transform: (PostComposerState) -> PostComposerState) {
        val before = _uiState.value.postComposer ?: return
        // Rust core owns publishState and rejects mutations while PUBLISHING; lock edits in UI too.
        if (before.isPublishing) return
        val updated = transform(before).copy(draftSavedNotice = false)
        _uiState.update { it.copy(postComposer = updated) }
        if (!updated.supportsDraftAutosave) return
        if (updated.title.isBlank() && updated.description.isBlank() && updated.linkUrl.isBlank()) return

        // Cancel ONLY the pending 400ms debounce delay; in-flight saves finish cleanly under `draftSaveMutex`.
        draftAutosaveJob?.cancel()
        draftAutosaveJob = viewModelScope.launch {
            delay(400L)
            viewModelScope.launch {
                persistComposerDraftSnapshot()
            }
        }
    }

    fun saveCurrentDraftNow(closeAfter: Boolean = false) {
        val current = _uiState.value.postComposer ?: return
        if (current.isPublishing || !current.supportsDraftAutosave) {
            if (closeAfter && !current.isPublishing) _uiState.update { it.copy(postComposer = null) }
            return
        }
        draftAutosaveJob?.cancel()
        viewModelScope.launch {
            persistComposerDraftSnapshot()
            if (closeAfter) {
                _uiState.update { it.copy(postComposer = null) }
            }
        }
    }

    private suspend fun persistComposerDraftSnapshot(
        allowWhilePublishing: Boolean = false,
    ): FfiSpacePostDraft? = draftSaveMutex.withLock {
        val composer = _uiState.value.postComposer ?: return@withLock null
        if ((!allowWhilePublishing && composer.isPublishing) || !composer.supportsDraftAutosave) {
            return@withLock null
        }
        val nowMs = System.currentTimeMillis()
        val draftInput = FfiSpacePostDraft(
            id = composer.draftId,
            spaceId = composer.spaceId,
            parentId = composer.parentId,
            parentIsPost = composer.parentIsPost,
            stageId = composer.stageId,
            kind = composer.kind,
            title = composer.title.trim().ifEmpty { ClarityStrings.spacesDraftBadge },
            tagline = composer.tagline.trim().takeIf { it.isNotEmpty() },
            description = composer.description.trim().takeIf { it.isNotEmpty() },
            linkUrl = composer.linkUrl.trim().takeIf { it.isNotEmpty() },
            initialMarkdown = composer.initialMarkdown.trim().takeIf { it.isNotEmpty() },
            tags = composer.tags,
            commentsEnabled = composer.commentsEnabled,
            publishImmediately = composer.publishImmediately,
            notifyMembers = composer.notifyMembers,
            publishState = FfiPostDraftPublishState.DRAFT,
            lastError = composer.lastError,
            createdAtMs = nowMs,
            updatedAtMs = nowMs,
        )
        if (_uiState.value.isDemoMode) {
            val savedId = composer.draftId.ifBlank { java.util.UUID.randomUUID().toString() }
            val saved = draftInput.copy(id = savedId)
            _uiState.update { st ->
                val nextDrafts = listOf(saved) + st.spacePostDrafts.filterNot { it.id == saved.id }
                st.copy(
                    spacePostDrafts = nextDrafts,
                    postComposer = st.postComposer?.copy(
                        draftId = saved.id,
                        publishState = if (allowWhilePublishing) st.postComposer.publishState else saved.publishState,
                        draftSavedNotice = !allowWhilePublishing,
                    ),
                )
            }
            return@withLock saved
        }
        val gw = currentClient() ?: return@withLock null
        val epoch = sessionEpoch.get()
        val savedResult = withContext(ioDispatcher) { runCatching { gw.savePostDraft(draftInput) } }
        if (sessionEpoch.get() != epoch) return@withLock null
        val saved = savedResult.getOrElse { err ->
            val errMsg = UserFacingError.message(err)
            _uiState.update { st ->
                st.copy(
                    errorBanner = if (allowWhilePublishing) st.errorBanner else errMsg,
                    postComposer = if (allowWhilePublishing) {
                        st.postComposer?.copy(
                            publishState = FfiPostDraftPublishState.FAILED,
                            lastError = errMsg,
                        )
                    } else {
                        st.postComposer
                    },
                )
            }
            return@withLock null
        }
        val allDrafts = withContext(ioDispatcher) { runCatching { gw.listPostDrafts(null) }.getOrNull() }
        val cw = withContext(ioDispatcher) { runCatching { gw.listContinueWorking(12u) }.getOrNull() }
        if (sessionEpoch.get() != epoch) return@withLock saved
        _uiState.update { st ->
            st.copy(
                spacePostDrafts = allDrafts ?: (listOf(saved) + st.spacePostDrafts.filterNot { it.id == saved.id }),
                continueWorkingItems = cw ?: st.continueWorkingItems,
                postComposer = st.postComposer?.copy(
                    draftId = saved.id,
                    publishState = if (allowWhilePublishing) st.postComposer.publishState else saved.publishState,
                    lastError = if (allowWhilePublishing) null else saved.lastError,
                    draftSavedNotice = !allowWhilePublishing,
                ),
            )
        }
        return@withLock saved
    }

    fun discardPostDraft(draftId: String) {
        if (draftId.isBlank()) {
            _uiState.update { it.copy(postComposer = null) }
            return
        }
        draftAutosaveJob?.cancel()
        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                st.copy(
                    spacePostDrafts = st.spacePostDrafts.filterNot { it.id == draftId },
                    continueWorkingItems = st.continueWorkingItems.filterNot { it.isLocalDraft && it.objectId == draftId },
                    postComposer = if (st.postComposer?.draftId == draftId) null else st.postComposer,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            withContext(ioDispatcher) { runCatching { gw.deletePostDraft(draftId) } }
            val allDrafts = withContext(ioDispatcher) { runCatching { gw.listPostDrafts(null) }.getOrDefault(emptyList()) }
            val cw = withContext(ioDispatcher) { runCatching { gw.listContinueWorking(12u) }.getOrNull() }
            if (sessionEpoch.get() != epoch) return@launch
            _uiState.update { st ->
                st.copy(
                    spacePostDrafts = allDrafts,
                    continueWorkingItems = cw ?: st.continueWorkingItems,
                    postComposer = if (st.postComposer?.draftId == draftId) null else st.postComposer,
                )
            }
        }
    }

    fun submitPostComposer(isTablet: Boolean) {
        val composer = _uiState.value.postComposer ?: return
        if (composer.isPublishing) return
        when (composer.mode) {
            PostComposerMode.EDIT_POST -> submitEditPostFromComposer()
            PostComposerMode.CREATE_STANDALONE_DOC -> createStandaloneDocumentFromComposer(isTablet)
            PostComposerMode.CREATE_POST,
            PostComposerMode.ADD_RESPONSE,
            PostComposerMode.CREATE_FORUM_DISCUSSION,
            -> publishCurrentDraft(isTablet)
        }
    }

    fun publishCurrentDraft(isTablet: Boolean) {
        val composer = _uiState.value.postComposer ?: return
        if (composer.isPublishing || !composer.supportsDraftAutosave) return
        if (composer.title.trim().isEmpty()) {
            _uiState.update {
                it.copy(postComposer = it.postComposer?.copy(lastError = "Title is required."))
            }
            return
        }
        if (composer.kind == FfiPostDraftKind.LINK && composer.linkUrl.trim().isEmpty()) {
            _uiState.update {
                it.copy(postComposer = it.postComposer?.copy(lastError = "Link URL is required."))
            }
            return
        }
        draftAutosaveJob?.cancel()
        // Lock synchronously BEFORE launching so rapid double-taps on a brand-new composer (`draftId == ""`)
        // can never save & publish two drafts!
        _uiState.update { st ->
            val current = st.postComposer ?: return@update st
            st.copy(
                postComposer = current.copy(
                    publishState = FfiPostDraftPublishState.PUBLISHING,
                    lastError = null,
                    draftSavedNotice = false,
                ),
                spacePostDrafts = if (current.draftId.isNotBlank()) {
                    st.spacePostDrafts.map {
                        if (it.id == current.draftId) it.copy(publishState = FfiPostDraftPublishState.PUBLISHING, lastError = null) else it
                    }
                } else {
                    st.spacePostDrafts
                },
            )
        }
        viewModelScope.launch {
            val saved = persistComposerDraftSnapshot(allowWhilePublishing = true)
            if (saved == null) {
                _uiState.update { st ->
                    if (st.postComposer?.isPublishing == true) {
                        st.copy(
                            postComposer = st.postComposer.copy(
                                publishState = FfiPostDraftPublishState.FAILED,
                                lastError = st.postComposer.lastError ?: ClarityStrings.spacesDraftPublishFailed,
                            ),
                        )
                    } else {
                        st
                    }
                }
                return@launch
            }
            publishDraftById(saved.id, isTablet = isTablet, alreadyMarkedPublishing = true)
        }
    }

    fun publishDraftById(
        draftId: String,
        isTablet: Boolean,
        alreadyMarkedPublishing: Boolean = false,
    ) {
        val draft = _uiState.value.spacePostDrafts.firstOrNull { it.id == draftId }
        if (!alreadyMarkedPublishing && draft?.publishState == FfiPostDraftPublishState.PUBLISHING) return

        _uiState.update { st ->
            st.copy(
                spacePostDrafts = st.spacePostDrafts.map {
                    if (it.id == draftId) it.copy(publishState = FfiPostDraftPublishState.PUBLISHING, lastError = null) else it
                },
                postComposer = if (st.postComposer?.draftId == draftId) {
                    st.postComposer.copy(publishState = FfiPostDraftPublishState.PUBLISHING, lastError = null)
                } else {
                    st.postComposer
                },
            )
        }

        if (_uiState.value.isDemoMode) {
            val createdPost = FfiPostItem(
                id = java.util.UUID.randomUUID().toString(),
                spaceId = draft?.spaceId ?: _uiState.value.activeSpaceLensId,
                spaceTitle = _uiState.value.activeSpaceSummary?.displayName,
                parentPostId = if (draft?.parentIsPost == true) draft.parentId else null,
                stageId = draft?.stageId,
                stageName = null,
                handle = "draft-published",
                url = null,
                title = draft?.title ?: "New Post",
                tagline = draft?.tagline,
                description = draft?.description,
                tags = draft?.tags.orEmpty(),
                sortOrder = 0,
                status = FfiPostStatus.PUBLISHED,
                contentKind = if (draft?.parentIsPost == true) FfiPostContentKind.FORM_RESPONSE else FfiPostContentKind.TEXT,
                responseKind = null,
                responseCount = 0u,
                commentsEnabled = draft?.commentsEnabled ?: true,
                author = null,
                createdAtMs = System.currentTimeMillis(),
                updatedAtMs = System.currentTimeMillis(),
                reactionTotal = 0u,
                myReactionEmoji = null,
                room = null,
                can = FfiPostCan(true, true, true, false, false, true, true, false, true),
                document = null,
                poll = null,
                event = null,
                link = null,
                gallery = emptyList(),
                curatedContributors = emptyList(),
                curatedSpaces = emptyList(),
            )
            _uiState.update { st ->
                st.copy(
                    spacePostDrafts = st.spacePostDrafts.filterNot { it.id == draftId },
                    spacePosts = if (draft?.parentIsPost == true) st.spacePosts else listOf(createdPost) + st.spacePosts,
                    reviewModeResponses = if (draft?.parentIsPost == true) listOf(createdPost) + st.reviewModeResponses else st.reviewModeResponses,
                    postComposer = if (st.postComposer?.draftId == draftId) null else st.postComposer,
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = withContext(ioDispatcher) { runCatching { gw.publishPostDraft(draftId) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { created ->
                val remainingDrafts = withContext(ioDispatcher) {
                    runCatching { gw.listPostDrafts(null) }.getOrDefault(emptyList())
                }
                val cw = withContext(ioDispatcher) {
                    runCatching { gw.listContinueWorking(12u) }.getOrNull()
                }
                if (sessionEpoch.get() != epoch) return@launch
                val createdPost = created.post
                val isResponse = !createdPost.parentPostId.isNullOrBlank()
                _uiState.update { st ->
                    val nextPosts = if (!isResponse && createdPost.spaceId == st.activeSpaceLensId) {
                        listOf(createdPost) + st.spacePosts.filterNot { it.id == createdPost.id }
                    } else if (isResponse) {
                        st.spacePosts.map { p ->
                            if (p.id == createdPost.parentPostId) p.copy(responseCount = p.responseCount + 1u) else p
                        }
                    } else {
                        st.spacePosts
                    }
                    val nextResponses = if (isResponse && st.activeSpacePost?.id == createdPost.parentPostId) {
                        listOf(createdPost) + st.reviewModeResponses.filterNot { it.id == createdPost.id }
                    } else {
                        st.reviewModeResponses
                    }
                    val nextForum = st.platformForum?.let { forum ->
                        if (st.showPlatformForum && st.activeForumCategoryId != null) {
                            forum.copy(
                                categories = forum.categories.map { cat ->
                                    if (cat.id == st.activeForumCategoryId) {
                                        cat.copy(posts = listOf(createdPost) + cat.posts.filterNot { it.id == createdPost.id })
                                    } else {
                                        cat
                                    }
                                },
                            )
                        } else {
                            forum
                        }
                    }
                    st.copy(
                        spacePostDrafts = remainingDrafts,
                        continueWorkingItems = cw ?: st.continueWorkingItems,
                        spacePosts = nextPosts,
                        reviewModeResponses = nextResponses,
                        platformForum = nextForum,
                        postComposer = if (st.postComposer?.draftId == draftId) null else st.postComposer,
                    )
                }

                // Route confirmed creation: open created document directly via unified openDocument(...),
                // or navigate straight to the new post/response!
                val docId = created.createdDocumentId
                if (!docId.isNullOrBlank()) {
                    val docKind = createdPost.document?.docType ?: draftKindToDocumentKind(draft?.kind) ?: DocumentKind.MEMO
                    openDocument(
                        target = UnifiedDocumentTarget(
                            id = docId,
                            kind = docKind,
                            title = createdPost.document?.title ?: createdPost.title,
                            url = createdPost.document?.url ?: createdPost.url,
                            discussionRoomId = createdPost.room?.id,
                            returnTitle = _uiState.value.activeSpaceSummary?.displayName,
                        ),
                        isTablet = isTablet,
                    )
                } else if (isResponse && _uiState.value.activeSpacePost?.id == createdPost.parentPostId) {
                    _uiState.update { it.copy(reviewModeActive = true, activeResponseIndex = 0) }
                } else if (!isResponse) {
                    openSpacePost(createdPost, enterReviewMode = false)
                }
            }.onFailure { err ->
                val refreshedDrafts = withContext(ioDispatcher) {
                    runCatching { gw.listPostDrafts(null) }.getOrNull()
                }
                if (sessionEpoch.get() != epoch) return@launch
                val errMsg = UserFacingError.message(err)
                val failedDraft = refreshedDrafts?.firstOrNull { it.id == draftId }
                _uiState.update { st ->
                    st.copy(
                        spacePostDrafts = refreshedDrafts ?: st.spacePostDrafts.map {
                            if (it.id == draftId) {
                                it.copy(publishState = FfiPostDraftPublishState.FAILED, lastError = errMsg)
                            } else {
                                it
                            }
                        },
                        postComposer = if (st.postComposer?.draftId == draftId) {
                            st.postComposer.copy(
                                publishState = failedDraft?.publishState ?: FfiPostDraftPublishState.FAILED,
                                lastError = failedDraft?.lastError ?: errMsg,
                            )
                        } else {
                            st.postComposer
                        },
                    )
                }
            }
        }
    }

    private fun draftKindToDocumentKind(kind: FfiPostDraftKind?): DocumentKind? = when (kind) {
        FfiPostDraftKind.MEMO -> DocumentKind.MEMO
        FfiPostDraftKind.WHITEBOARD -> DocumentKind.WHITEBOARD
        FfiPostDraftKind.OFFICE_TEXT -> DocumentKind.OFFICE_TEXT
        FfiPostDraftKind.OFFICE_SHEET -> DocumentKind.OFFICE_SHEET
        FfiPostDraftKind.OFFICE_SLIDES -> DocumentKind.OFFICE_SLIDES
        FfiPostDraftKind.OFFICE_DRAWING -> DocumentKind.OFFICE_DRAWING
        else -> null
    }

    fun createStandaloneDocumentFromComposer(isTablet: Boolean) {
        val composer = _uiState.value.postComposer ?: return
        if (composer.isPublishing) return
        val title = composer.title.trim()
        if (title.isEmpty()) {
            _uiState.update { it.copy(postComposer = it.postComposer?.copy(lastError = "Title is required.")) }
            return
        }
        val docKind = draftKindToDocumentKind(composer.kind) ?: DocumentKind.MEMO
        _uiState.update {
            it.copy(postComposer = it.postComposer?.copy(publishState = FfiPostDraftPublishState.PUBLISHING, lastError = null))
        }
        val gw = currentClient()
        if (_uiState.value.isDemoMode || gw == null) {
            _uiState.update { it.copy(postComposer = null) }
            return
        }
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = withContext(ioDispatcher) {
                runCatching {
                    gw.createStandaloneDocument(
                        FfiCreateStandaloneDocumentRequest(
                            parentId = composer.parentId,
                            displayName = title,
                            docType = docKind,
                            initialMarkdown = composer.initialMarkdown.trim().takeIf { it.isNotEmpty() },
                        ),
                    )
                }
            }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { doc ->
                _uiState.update { it.copy(postComposer = null) }
                openDocument(
                    target = UnifiedDocumentTarget(
                        id = doc.id,
                        kind = doc.docType,
                        title = doc.title,
                        url = doc.url,
                        returnTitle = _uiState.value.activeSpaceSummary?.displayName,
                    ),
                    isTablet = isTablet,
                )
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        postComposer = it.postComposer?.copy(
                            publishState = FfiPostDraftPublishState.FAILED,
                            lastError = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    fun submitEditPostFromComposer() {
        val composer = _uiState.value.postComposer ?: return
        val postId = composer.editingPostId ?: return
        if (composer.isPublishing) return
        val title = composer.title.trim()
        if (title.isEmpty()) {
            _uiState.update { it.copy(postComposer = it.postComposer?.copy(lastError = "Title is required.")) }
            return
        }
        // Send "" when a previously non-empty field was cleared, and null ONLY for unchanged fields
        // so Rust GraphQL does not treat cleared fields as "leave unchanged"!
        val trimmedTagline = composer.tagline.trim()
        val taglinePayload = if (trimmedTagline == composer.originalTagline.trim()) null else trimmedTagline
        val trimmedDescription = composer.description.trim()
        val descriptionPayload = if (trimmedDescription == composer.originalDescription.trim()) null else trimmedDescription

        _uiState.update {
            it.copy(postComposer = it.postComposer?.copy(publishState = FfiPostDraftPublishState.PUBLISHING, lastError = null))
        }
        if (_uiState.value.isDemoMode) {
            patchPostInState(postId) { p ->
                p.copy(
                    title = title,
                    tagline = trimmedTagline.takeIf { it.isNotEmpty() },
                    description = trimmedDescription.takeIf { it.isNotEmpty() },
                    commentsEnabled = composer.commentsEnabled,
                )
            }
            _uiState.update { it.copy(postComposer = null) }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = withContext(ioDispatcher) {
                runCatching {
                    gw.updatePost(
                        FfiUpdatePostRequest(
                            postId = postId,
                            displayName = title,
                            tagline = taglinePayload,
                            description = descriptionPayload,
                            tags = composer.tags,
                            commentsEnabled = composer.commentsEnabled,
                        ),
                    )
                }
            }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { updated ->
                patchPostInState(updated.id) { updated }
                _uiState.update { it.copy(postComposer = null) }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        postComposer = it.postComposer?.copy(
                            publishState = FfiPostDraftPublishState.FAILED,
                            lastError = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    fun setPostStatus(postId: String, event: String, notify: Boolean? = null) {
        if (_uiState.value.isDemoMode) {
            val nextStatus = when (event.lowercase(java.util.Locale.ROOT)) {
                "publish" -> FfiPostStatus.PUBLISHED
                "archive" -> FfiPostStatus.ARCHIVED
                else -> FfiPostStatus.DRAFT
            }
            patchPostInState(postId) { it.copy(status = nextStatus) }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(isMutatingPost = true) }
            val result = withContext(ioDispatcher) { runCatching { gw.setPostStatus(postId, event, notify) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { updated ->
                patchPostInState(updated.id) { updated }
                _uiState.update { it.copy(isMutatingPost = false) }
            }.onFailure { err ->
                _uiState.update { it.copy(isMutatingPost = false, errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    fun requestDeletePost(post: FfiPostItem) {
        _uiState.update { it.copy(postDeleteConfirmTarget = post) }
    }

    fun cancelDeletePost() {
        _uiState.update { it.copy(postDeleteConfirmTarget = null) }
    }

    fun confirmDeletePost() {
        val target = _uiState.value.postDeleteConfirmTarget ?: return
        _uiState.update { it.copy(postDeleteConfirmTarget = null) }
        if (_uiState.value.isDemoMode) {
            removePostFromState(target.id)
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(isMutatingPost = true) }
            val result = withContext(ioDispatcher) { runCatching { gw.deletePost(target.id) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess {
                removePostFromState(target.id)
                _uiState.update { it.copy(isMutatingPost = false) }
            }.onFailure { err ->
                _uiState.update { it.copy(isMutatingPost = false, errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    fun reactToPost(postId: String, emoji: String) {
        val existing = findPostInState(postId)
        val effectiveEmoji = if (existing?.myReactionEmoji == emoji) null else emoji
        if (_uiState.value.isDemoMode) {
            patchPostInState(postId) { p ->
                val prev = p.myReactionEmoji
                val nextTotal = when {
                    effectiveEmoji == null && prev != null -> if (p.reactionTotal > 0u) p.reactionTotal - 1u else 0u
                    effectiveEmoji != null && prev == null -> p.reactionTotal + 1u
                    else -> p.reactionTotal
                }
                val nextEmojis = buildList {
                    addAll(p.reactionEmojis)
                    if (effectiveEmoji != null && effectiveEmoji !in this) add(effectiveEmoji)
                }
                p.copy(
                    reactionTotal = nextTotal,
                    myReactionEmoji = effectiveEmoji,
                    reactionEmojis = nextEmojis,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            val result = withContext(ioDispatcher) { runCatching { gw.reactToPost(postId, effectiveEmoji) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { summary ->
                patchPostInState(summary.postId) { p ->
                    p.copy(
                        reactionTotal = summary.total,
                        myReactionEmoji = summary.myReactionEmoji,
                        reactionEmojis = summary.emojis,
                        allowedReactionEmojis = summary.allowed.ifEmpty { p.allowedReactionEmojis },
                    )
                }
            }.onFailure { err ->
                _uiState.update { it.copy(errorBanner = UserFacingError.message(err)) }
            }
        }
    }

    fun toggleRoomWatched(
        roomId: String,
        spaceId: String,
        kind: FfiRoomKind,
        title: String,
    ) {
        val currentlyWatched = roomId in _uiState.value.watchedRoomIds
        val nextWatched = !currentlyWatched
        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                st.copy(
                    watchedRoomIds = if (nextWatched) st.watchedRoomIds + roomId else st.watchedRoomIds - roomId,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(togglingWatchRoomIds = it.togglingWatchRoomIds + roomId) }
            val result = withContext(ioDispatcher) {
                runCatching { gw.setRoomWatched(roomId, spaceId, kind, title, nextWatched) }
            }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess {
                val watchedNow = withContext(ioDispatcher) {
                    runCatching { gw.isRoomWatched(roomId) }.getOrDefault(nextWatched)
                }
                if (sessionEpoch.get() == epoch) {
                    _uiState.update { st ->
                        st.copy(
                            watchedRoomIds = if (watchedNow) st.watchedRoomIds + roomId else st.watchedRoomIds - roomId,
                            togglingWatchRoomIds = st.togglingWatchRoomIds - roomId,
                        )
                    }
                }
            }.onFailure { err ->
                _uiState.update {
                    it.copy(
                        togglingWatchRoomIds = it.togglingWatchRoomIds - roomId,
                        errorBanner = UserFacingError.message(err),
                    )
                }
            }
        }
    }

    // MARK: - Scoped Server Search (`searchAlkemio`)

    fun openAlkemioSearch(defaultScope: AlkemioSearchScope? = null) {
        val state = _uiState.value
        val scope = defaultScope ?: if (state.activeSpaceLensId != null) {
            AlkemioSearchScope.SPACE
        } else {
            AlkemioSearchScope.ALL
        }
        _uiState.update {
            it.copy(
                alkemioSearch = it.alkemioSearch.copy(
                    visible = true,
                    scope = scope,
                    errorMessage = null,
                ),
            )
        }
    }

    fun closeAlkemioSearch() {
        alkemioSearchJob?.cancel()
        _uiState.update {
            it.copy(alkemioSearch = it.alkemioSearch.copy(visible = false, isLoading = false, isLoadingMore = false))
        }
    }

    fun updateAlkemioSearchQuery(text: String) {
        _uiState.update {
            it.copy(alkemioSearch = it.alkemioSearch.copy(queryText = text, errorMessage = null))
        }
        alkemioSearchJob?.cancel()
        if (text.trim().isEmpty()) {
            _uiState.update {
                it.copy(alkemioSearch = it.alkemioSearch.copy(buckets = emptyList(), isLoading = false, hasSearched = false))
            }
            return
        }
        alkemioSearchJob = viewModelScope.launch {
            delay(250L)
            executeAlkemioSearch(loadMore = false)
        }
    }

    fun setAlkemioSearchScope(scope: AlkemioSearchScope) {
        _uiState.update { it.copy(alkemioSearch = it.alkemioSearch.copy(scope = scope)) }
        if (_uiState.value.alkemioSearch.queryText.trim().isNotEmpty()) {
            executeAlkemioSearch(loadMore = false)
        }
    }

    fun setAlkemioSearchCategory(category: String?) {
        _uiState.update { it.copy(alkemioSearch = it.alkemioSearch.copy(selectedCategory = category)) }
        if (_uiState.value.alkemioSearch.queryText.trim().isNotEmpty()) {
            executeAlkemioSearch(loadMore = false)
        }
    }

    fun executeAlkemioSearch(loadMore: Boolean = false) {
        val state = _uiState.value
        val search = state.alkemioSearch
        val terms = if (loadMore && search.submittedTerms.isNotEmpty()) {
            search.submittedTerms
        } else {
            search.queryText.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        }
        if (terms.isEmpty()) return

        val scopeId = if (loadMore && search.submittedTerms.isNotEmpty()) {
            search.submittedScopeId
        } else {
            when (search.scope) {
                AlkemioSearchScope.SPACE,
                AlkemioSearchScope.STAGE,
                -> state.activeSpaceLensId
                AlkemioSearchScope.ALL -> null
            }
        }
        val stageId = if (loadMore && search.submittedTerms.isNotEmpty()) {
            search.submittedStageId
        } else if (search.scope == AlkemioSearchScope.STAGE) {
            state.activeSpaceStageId ?: state.activeSpaceDetail?.currentStageId
        } else {
            null
        }
        val categories = if (loadMore && search.submittedTerms.isNotEmpty()) {
            search.submittedCategories
        } else {
            search.selectedCategory?.let { listOf(it) } ?: emptyList()
        }
        val cursorsJson = if (loadMore) {
            val map = search.buckets.mapNotNull { b ->
                val cur = b.cursor?.takeIf { it.isNotBlank() } ?: return@mapNotNull null
                val escapedKey = b.category.replace("\\", "\\\\").replace("\"", "\\\"")
                val escapedVal = cur.replace("\\", "\\\\").replace("\"", "\\\"")
                "\"$escapedKey\":\"$escapedVal\""
            }
            if (map.isEmpty()) return else "{${map.joinToString(",")}}"
        } else {
            null
        }

        if (state.isDemoMode) {
            val demoBuckets = DemoFixtureFactory.searchResults(
                query = terms.joinToString(" "),
                scopeSpaceId = scopeId,
                category = categories.firstOrNull(),
            )
            _uiState.update {
                it.copy(
                    alkemioSearch = it.alkemioSearch.copy(
                        submittedTerms = terms,
                        submittedScopeId = scopeId,
                        submittedStageId = stageId,
                        submittedCategories = categories,
                        buckets = demoBuckets,
                        isLoading = false,
                        isLoadingMore = false,
                        hasSearched = true,
                        errorMessage = null,
                    ),
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        alkemioSearchJob?.cancel()
        alkemioSearchJob = viewModelScope.launch {
            _uiState.update {
                it.copy(
                    alkemioSearch = it.alkemioSearch.copy(
                        submittedTerms = terms,
                        submittedScopeId = scopeId,
                        submittedStageId = stageId,
                        submittedCategories = categories,
                        isLoading = !loadMore,
                        isLoadingMore = loadMore,
                        errorMessage = null,
                    ),
                )
            }
            val query = FfiAlkemioSearchQuery(
                terms = terms,
                scopeId = scopeId,
                stageId = stageId,
                types = emptyList(),
                size = 0u, // Server canonical default within `40 / categories` budget
                cursorsJson = cursorsJson,
                categories = categories,
            )
            val result = withContext(ioDispatcher) { runCatching { gw.searchAlkemio(query) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { freshBuckets ->
                _uiState.update { st ->
                    val merged = if (loadMore) {
                        val existingByCat = st.alkemioSearch.buckets.associateBy { it.category }.toMutableMap()
                        freshBuckets.forEach { fb ->
                            val prev = existingByCat[fb.category]
                            if (prev == null) {
                                existingByCat[fb.category] = fb
                            } else {
                                val seen = prev.hits.map { it.id }.toHashSet()
                                existingByCat[fb.category] = prev.copy(
                                    total = fb.total ?: prev.total,
                                    cursor = fb.cursor,
                                    hits = prev.hits + fb.hits.filter { it.id !in seen },
                                )
                            }
                        }
                        existingByCat.values.toList()
                    } else {
                        freshBuckets
                    }
                    st.copy(
                        alkemioSearch = st.alkemioSearch.copy(
                            buckets = merged,
                            isLoading = false,
                            isLoadingMore = false,
                            hasSearched = true,
                            errorMessage = null,
                        ),
                    )
                }
            }.onFailure { err ->
                _uiState.update { st ->
                    st.copy(
                        alkemioSearch = st.alkemioSearch.copy(
                            isLoading = false,
                            isLoadingMore = false,
                            hasSearched = true,
                            errorMessage = UserFacingError.message(err),
                        ),
                    )
                }
            }
        }
    }

    fun openAlkemioSearchHit(hit: FfiAlkemioSearchHit, isTablet: Boolean) {
        closeAlkemioSearch()
        val docKind = hit.documentKind
        when {
            docKind != null -> openDocument(
                target = UnifiedDocumentTarget(
                    id = hit.id,
                    kind = docKind,
                    title = hit.title,
                    url = hit.url,
                    discussionRoomId = hit.roomId,
                    returnTitle = hit.spaceTitle ?: _uiState.value.activeSpaceSummary?.displayName,
                ),
                isTablet = isTablet,
            )
            hit.entityType.equals("SPACE", ignoreCase = true) ||
                hit.entityType.equals("SUBSPACE", ignoreCase = true) -> {
                selectSpaceLens(hit.spaceId ?: hit.id)
            }
            !hit.spaceId.isNullOrBlank() && (
                hit.entityType.equals("POST", ignoreCase = true) ||
                    hit.entityType.equals("CALLOUT", ignoreCase = true) ||
                    hit.entityType.equals("CONTRIBUTION", ignoreCase = true) ||
                    hit.entityType.equals("FRAMING", ignoreCase = true)
                ) -> {
                openNotificationSpaceTarget(spaceId = hit.spaceId!!, postId = hit.id)
            }
            !hit.roomId.isNullOrBlank() -> selectRoom(hit.roomId!!)
            !hit.url.isNullOrBlank() -> openLink(hit.url!!, isTablet = isTablet)
        }
    }

    // MARK: - Space Membership Application (`applyToSpace`)

    fun openSpaceApplicationDialog(detail: FfiSpaceDetail? = _uiState.value.activeSpaceDetail) {
        val target = detail ?: return
        val form = target.applicationForm ?: uniffi.alkemio_ffi.FfiSpaceApplicationForm(
            messageMaxLength = 1000u,
            questions = emptyList(),
            description = null,
        )
        _uiState.update {
            it.copy(
                spaceApplicationDialog = SpaceApplicationDialogState(
                    spaceId = target.summary.id,
                    spaceTitle = target.summary.displayName,
                    form = form,
                    answersByQuestion = form.questions.associate { q -> q.question to "" },
                ),
            )
        }
    }

    fun dismissSpaceApplicationDialog() {
        if (_uiState.value.spaceApplicationDialog?.isSubmitting == true) return
        _uiState.update { it.copy(spaceApplicationDialog = null) }
    }

    fun updateSpaceApplicationAnswer(verbatimQuestion: String, value: String) {
        _uiState.update { st ->
            val dlg = st.spaceApplicationDialog ?: return@update st
            st.copy(
                spaceApplicationDialog = dlg.copy(
                    answersByQuestion = dlg.answersByQuestion + (verbatimQuestion to value),
                    errorMessage = null,
                ),
            )
        }
    }

    fun submitSpaceApplication() {
        val dlg = _uiState.value.spaceApplicationDialog ?: return
        if (dlg.isSubmitting) return
        val orderedQuestions = dlg.form.questions.sortedBy { it.sortOrder }
        val missingRequired = orderedQuestions.firstOrNull { q ->
            q.required && dlg.answersByQuestion[q.question].orEmpty().trim().isEmpty()
        }
        if (missingRequired != null) {
            _uiState.update {
                it.copy(spaceApplicationDialog = dlg.copy(errorMessage = "Please answer all required questions."))
            }
            return
        }
        val overLimit = orderedQuestions.firstOrNull { q ->
            val maxLen = q.maxLength.toInt()
            val ans = dlg.answersByQuestion[q.question].orEmpty()
            maxLen > 0 && ans.codePointCount(0, ans.length) > maxLen
        }
        if (overLimit != null) {
            _uiState.update {
                it.copy(spaceApplicationDialog = dlg.copy(errorMessage = "One or more answers exceed the maximum length."))
            }
            return
        }
        if (orderedQuestions.isEmpty()) {
            val msgMax = dlg.form.messageMaxLength.toInt()
            val msg = dlg.answersByQuestion[""].orEmpty()
            if (msgMax > 0 && msg.codePointCount(0, msg.length) > msgMax) {
                _uiState.update {
                    it.copy(spaceApplicationDialog = dlg.copy(errorMessage = "Message exceeds the maximum length."))
                }
                return
            }
        }

        // CRITICAL: preserve verbatim `q.question` string (NEVER trim!) and exact `q.sortOrder: Double`.
        val answers = if (orderedQuestions.isNotEmpty()) {
            orderedQuestions.map { q ->
                FfiSpaceApplicationAnswer(
                    question = q.question,
                    value = dlg.answersByQuestion[q.question].orEmpty(),
                    sortOrder = q.sortOrder,
                )
            }
        } else {
            val msg = dlg.answersByQuestion[""].orEmpty()
            if (msg.isNotEmpty()) {
                listOf(FfiSpaceApplicationAnswer(question = "", value = msg, sortOrder = 0.0))
            } else {
                emptyList()
            }
        }

        if (_uiState.value.isDemoMode) {
            _uiState.update { st ->
                st.copy(
                    spaceApplicationDialog = null,
                    activeSpaceDetail = st.activeSpaceDetail?.let { d ->
                        if (d.summary.id == dlg.spaceId) {
                            d.copy(membership = d.membership.copy(status = FfiSpaceMembershipStatus.APPLIED))
                        } else {
                            d
                        }
                    },
                )
            }
            return
        }

        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        viewModelScope.launch {
            _uiState.update { it.copy(spaceApplicationDialog = dlg.copy(isSubmitting = true, errorMessage = null)) }
            val result = withContext(ioDispatcher) { runCatching { gw.applyToSpace(dlg.spaceId, answers) } }
            if (sessionEpoch.get() != epoch) return@launch
            result.onSuccess { appResult ->
                val refreshed = withContext(ioDispatcher) { runCatching { gw.getSpaceDetail(dlg.spaceId) }.getOrNull() }
                if (sessionEpoch.get() != epoch) return@launch
                _uiState.update { st ->
                    val stillSameSpace = st.activeSpaceDetail?.summary?.id == dlg.spaceId
                    st.copy(
                        spaceApplicationDialog = null,
                        activeSpaceDetail = if (stillSameSpace) {
                            refreshed ?: st.activeSpaceDetail?.copy(
                                membership = st.activeSpaceDetail.membership.copy(status = appResult.status),
                            )
                        } else {
                            st.activeSpaceDetail
                        },
                    )
                }
            }.onFailure { err ->
                val msg = UserFacingError.message(err)
                val isAlreadyApplied = msg.contains("already applied", ignoreCase = true) ||
                    msg.contains("already a member", ignoreCase = true) ||
                    (err.message?.contains("already", ignoreCase = true) == true)
                val refreshed = if (isAlreadyApplied) {
                    withContext(ioDispatcher) { runCatching { gw.getSpaceDetail(dlg.spaceId) }.getOrNull() }
                } else {
                    null
                }
                if (sessionEpoch.get() != epoch) return@launch
                _uiState.update { st ->
                    val stillSameSpace = st.activeSpaceDetail?.summary?.id == dlg.spaceId
                    st.copy(
                        activeSpaceDetail = if (stillSameSpace && refreshed != null) refreshed else st.activeSpaceDetail,
                        spaceApplicationDialog = st.spaceApplicationDialog?.copy(
                            isSubmitting = false,
                            errorMessage = msg,
                        ),
                    )
                }
            }
        }
    }

    // MARK: - Platform Forum (`getPlatformForum`)

    fun loadPlatformForum() {
        if (!isExperimentalSpacesEnabled) return
        if (_uiState.value.isDemoMode) {
            val forum = DemoFixtureFactory.platformForum()
            _uiState.update {
                it.copy(
                    platformForum = forum,
                    activeForumCategoryId = it.activeForumCategoryId ?: forum.categories.firstOrNull()?.id,
                    isLoadingForum = false,
                )
            }
            return
        }
        val gw = currentClient() ?: return
        val epoch = sessionEpoch.get()
        forumLoadJob?.cancel()
        forumLoadJob = viewModelScope.launch {
            _uiState.update { it.copy(isLoadingForum = true) }
            val forum = withContext(ioDispatcher) { runCatching { gw.getPlatformForum() }.getOrNull() }
            if (sessionEpoch.get() != epoch) return@launch
            _uiState.update { st ->
                val visibleForum = forum?.takeIf { it.canRead }
                st.copy(
                    platformForum = visibleForum,
                    activeForumCategoryId = st.activeForumCategoryId?.takeIf { id ->
                        visibleForum?.categories?.any { it.id == id } == true
                    } ?: visibleForum?.categories?.firstOrNull { !it.archived }?.id,
                    isLoadingForum = false,
                )
            }
        }
    }

    fun openPlatformForum() {
        if (!isExperimentalSpacesEnabled) return
        releaseActiveRoomInterestAsync()
        _uiState.update { st ->
            st.copy(
                activeCompactTab = MobileRootTab.Spaces,
                showTabletSpaces = true,
                showTabletSpacesSwitcher = false,
                showTabletActivityFeed = false,
                showActivityEarlierScreen = false,
                activityQueueActive = false,
                showPlatformForum = true,
                activeSpacePost = null,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
                reviewModeActive = false,
                activeForumCategoryId = st.activeForumCategoryId
                    ?: st.platformForum?.categories?.firstOrNull { !it.archived }?.id,
            )
        }
        if (_uiState.value.platformForum == null) {
            loadPlatformForum()
        }
        syncLiveContext()
    }

    fun closePlatformForum() {
        releaseActiveRoomInterestAsync()
        _uiState.update {
            it.copy(
                showPlatformForum = false,
                activeSpacePost = null,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
            )
        }
        syncLiveContext()
    }

    fun selectForumCategory(categoryId: String) {
        _uiState.update {
            it.copy(
                activeForumCategoryId = categoryId,
                activeSpacePost = null,
                activeDiscussion = null,
                showPhoneDiscussionSheet = false,
            )
        }
        syncLiveContext()
    }

    // MARK: - Live Subscriptions (`setLiveContext` & `subscribeSpaceLiveEvents`)

    private suspend fun ensureSpaceLiveEventsSubscription(gw: AlkemioClientGateway, epoch: Long) {
        spaceLiveSubMutex.withLock {
            if (spaceLiveEventsSub != null || sessionEpoch.get() != epoch || storeCleared.get()) return
            val sub = withContext(ioDispatcher) {
                runCatching {
                    gw.subscribeSpaceLiveEvents(
                        object : FfiSpaceLiveEventListener {
                            override fun onSpaceLiveEvent(event: FfiSpaceLiveEvent?) {
                                viewModelScope.launch {
                                    if (sessionEpoch.get() != epoch) return@launch
                                    handleSpaceLiveEvent(event)
                                }
                            }
                        },
                    )
                }.getOrNull()
            }
            if (sub != null) {
                if (sessionEpoch.get() == epoch && !storeCleared.get() && spaceLiveEventsSub == null) {
                    spaceLiveEventsSub = sub
                } else {
                    withContext(ioDispatcher) { runCatching { sub.cancel() } }
                }
            }
        }
    }

    fun syncLiveContext(clearOutsideSpaces: Boolean = false) {
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val state = _uiState.value
        val context = if (clearOutsideSpaces || !state.appPreferences.experimentalSpacesEnabled) {
            FfiSpaceLiveContext(spaceId = null, postId = null, forumId = null)
        } else {
            FfiSpaceLiveContext(
                spaceId = if (!state.showPlatformForum) state.activeSpaceLensId else null,
                postId = state.activeSpacePost?.id,
                forumId = if (state.showPlatformForum) state.platformForum?.id else null,
            )
        }
        viewModelScope.launch(ioDispatcher) {
            runCatching { gw.setLiveContext(context) }
        }
    }

    internal fun handleSpaceLiveEvent(event: FfiSpaceLiveEvent?) {
        val nowMs = System.currentTimeMillis()
        when (event) {
            null -> {
                // Lagged delivery: ALWAYS refresh Activity notifications; only refresh Space/Forum when enabled.
                val state = _uiState.value
                if (state.showTabletActivityFeed || state.activeCompactTab == MobileRootTab.Activity) {
                    loadAlkemioNotifications(reset = true)
                }
                if (state.appPreferences.experimentalSpacesEnabled) {
                    if (state.showPlatformForum) {
                        loadPlatformForum()
                    } else if (state.activeSpaceLensId != null) {
                        refreshActiveSpacePosts()
                    }
                }
            }
            is FfiSpaceLiveEvent.NotificationsUnreadCountChanged -> {
                _uiState.update { it.copy(alkemioNotificationsUnreadCount = event.count) }
                if (_uiState.value.showTabletActivityFeed || _uiState.value.activeCompactTab == MobileRootTab.Activity) {
                    loadAlkemioNotifications(reset = true)
                }
            }
            is FfiSpaceLiveEvent.SpaceActivityCreated -> {
                if (!isExperimentalSpacesEnabled) return
                if (_uiState.value.activeSpaceLensId == event.spaceId) {
                    _uiState.update { it.copy(liveUpdatedNoticeAtMs = nowMs) }
                    refreshActiveSpacePosts()
                }
            }
            is FfiSpaceLiveEvent.PostChanged -> {
                if (!isExperimentalSpacesEnabled) return
                val updated = event.post
                _uiState.update { st ->
                    val inSpace = st.activeSpaceLensId != null && updated.spaceId == st.activeSpaceLensId
                    val exists = st.spacePosts.any { it.id == updated.id }
                    val matchesStageFilter = st.activeSpaceStageId == null || updated.stageId == st.activeSpaceStageId
                    val nextSpacePosts = when {
                        exists -> st.spacePosts.map { if (it.id == updated.id) updated else it }
                        inSpace && updated.parentPostId == null && matchesStageFilter -> listOf(updated) + st.spacePosts
                        else -> st.spacePosts
                    }
                    val nextActive = if (st.activeSpacePost?.id == updated.id) updated else st.activeSpacePost
                    val nextResponses = st.reviewModeResponses.map { if (it.id == updated.id) updated else it }
                    val nextPolls = if (updated.poll != null && updated.id in st.activityPollsByPostId) {
                        st.activityPollsByPostId + (updated.id to updated)
                    } else {
                        st.activityPollsByPostId
                    }
                    val nextForum = st.platformForum?.let { forum ->
                        forum.copy(
                            categories = forum.categories.map { cat ->
                                cat.copy(posts = cat.posts.map { if (it.id == updated.id) updated else it })
                            },
                        )
                    }
                    st.copy(
                        spacePosts = nextSpacePosts,
                        activeSpacePost = nextActive,
                        reviewModeResponses = nextResponses,
                        activityPollsByPostId = nextPolls,
                        platformForum = nextForum,
                        liveUpdatedNoticeAtMs = nowMs,
                    )
                }
            }
            is FfiSpaceLiveEvent.ResponseCreated -> {
                if (!isExperimentalSpacesEnabled) return
                _uiState.update { st ->
                    val nextResponses = if (st.activeSpacePost?.id == event.parentPostId) {
                        val exists = st.reviewModeResponses.any { it.id == event.response.id }
                        if (exists) {
                            st.reviewModeResponses.map { if (it.id == event.response.id) event.response else it }
                        } else {
                            listOf(event.response) + st.reviewModeResponses
                        }
                    } else {
                        st.reviewModeResponses
                    }
                    val nextPosts = st.spacePosts.map { p ->
                        if (p.id == event.parentPostId) p.copy(responseCount = p.responseCount + 1u) else p
                    }
                    val nextActive = st.activeSpacePost?.let { p ->
                        if (p.id == event.parentPostId) p.copy(responseCount = p.responseCount + 1u) else p
                    }
                    st.copy(
                        spacePosts = nextPosts,
                        activeSpacePost = nextActive,
                        reviewModeResponses = nextResponses,
                        liveUpdatedNoticeAtMs = nowMs,
                    )
                }
            }
            is FfiSpaceLiveEvent.ForumDiscussionCreated -> {
                if (!isExperimentalSpacesEnabled) return
                val forum = _uiState.value.platformForum
                _uiState.update { it.copy(liveUpdatedNoticeAtMs = nowMs) }
                if (forum != null && forum.id == event.forumId) {
                    // Event carries no category ID: re-fetch Forum so the discussion lands in its exact category.
                    loadPlatformForum()
                }
            }
        }
    }

    private fun refreshActiveSpacePosts() {
        val spaceId = _uiState.value.activeSpaceLensId ?: return
        if (_uiState.value.isDemoMode) return
        val gw = currentClient() ?: return
        val stageId = _uiState.value.activeSpaceStageId
        val epoch = sessionEpoch.get()
        spacePostsJob?.cancel()
        spacePostsJob = viewModelScope.launch {
            val result = withContext(ioDispatcher) {
                runCatching {
                    gw.listSpacePosts(
                        spaceUuid = spaceId,
                        stageUuid = stageId,
                        kinds = null,
                        order = FfiPostOrder.NEWEST,
                        first = 40u,
                        after = null,
                    )
                }
            }
            if (sessionEpoch.get() != epoch || _uiState.value.activeSpaceLensId != spaceId) return@launch
            result.onSuccess { page ->
                _uiState.update {
                    it.copy(
                        spacePosts = page.items,
                        spacePostsEndCursor = page.endCursor,
                        spacePostsHasMore = page.hasNextPage,
                    )
                }
            }
        }
    }

    private fun findPostInState(postId: String): FfiPostItem? {
        val st = _uiState.value
        if (st.activeSpacePost?.id == postId) return st.activeSpacePost
        st.spacePosts.firstOrNull { it.id == postId }?.let { return it }
        st.reviewModeResponses.firstOrNull { it.id == postId }?.let { return it }
        st.platformForum?.categories?.forEach { cat ->
            cat.posts.firstOrNull { it.id == postId }?.let { return it }
        }
        return null
    }

    private fun patchPostInState(postId: String, transform: (FfiPostItem) -> FfiPostItem) {
        _uiState.update { st ->
            st.copy(
                spacePosts = st.spacePosts.map { if (it.id == postId) transform(it) else it },
                activeSpacePost = st.activeSpacePost?.let { if (it.id == postId) transform(it) else it },
                reviewModeResponses = st.reviewModeResponses.map { if (it.id == postId) transform(it) else it },
                platformForum = st.platformForum?.let { forum ->
                    forum.copy(
                        categories = forum.categories.map { cat ->
                            cat.copy(posts = cat.posts.map { if (it.id == postId) transform(it) else it })
                        },
                    )
                },
            )
        }
    }

    private fun removePostFromState(postId: String) {
        val wasActivePost = _uiState.value.activeSpacePost?.id == postId
        if (wasActivePost) {
            releaseActiveRoomInterestAsync()
        }
        _uiState.update { st ->
            st.copy(
                spacePosts = st.spacePosts.filterNot { it.id == postId },
                activeSpacePost = if (wasActivePost) null else st.activeSpacePost,
                activeDiscussion = if (wasActivePost) null else st.activeDiscussion,
                showPhoneDiscussionSheet = if (wasActivePost) false else st.showPhoneDiscussionSheet,
                reviewModeActive = if (wasActivePost) false else st.reviewModeActive,
                reviewModeResponses = if (wasActivePost) emptyList() else st.reviewModeResponses.filterNot { it.id == postId },
                activeResponseIndex = if (wasActivePost) 0 else st.activeResponseIndex,
                platformForum = st.platformForum?.let { forum ->
                    forum.copy(
                        categories = forum.categories.map { cat ->
                            cat.copy(posts = cat.posts.filterNot { it.id == postId })
                        },
                    )
                },
            )
        }
        if (wasActivePost) {
            syncLiveContext()
        }
    }

    // MARK: - Demo Mode Helpers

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

    private data class InspectorSnapshot(
        val members: List<FfiRoomMember>,
        val counts: FfiSharedContentCounts,
        val media: List<FfiSharedContentItem>,
        val files: List<FfiSharedContentItem>,
        val links: List<FfiSharedContentItem>,
    )

    private companion object {
        const val DEFAULT_TIMELINE_LIMIT: UInt = 80u
        const val TIMELINE_PAGE_STEP: UInt = 80u
        const val DEFAULT_NOTIFICATION_DWELL_MS: Long = 1_000L
        const val BOARD_VIEWPORT_THROTTLE_MS: Long = 100L
    }
}

/**
 * Appends a quoted excerpt as a markdown blockquote at the bottom of an existing draft,
 * never prepending above text the user already wrote and preserving multi-line excerpts.
 */
internal fun appendQuotedExcerptToDraft(existingDraft: String, excerpt: String): String {
    val trimmed = excerpt.trim()
    if (trimmed.isEmpty()) return existingDraft
    val quotedBlock = trimmed.lines().joinToString("\n") { line ->
        val clean = line.trimEnd()
        if (clean.isEmpty()) ">" else "> $clean"
    }
    val base = existingDraft.trimEnd()
    return if (base.isEmpty()) {
        "$quotedBlock\n\n"
    } else {
        "$base\n\n$quotedBlock\n\n"
    }
}
