import AVFoundation
import AlkemioFFI
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// Weak bridge implementing `FfiEventListener` so Rust's event task never retains `MessengerStore`.
/// Tagged with the owning subscription epoch so late events from a cancelled subscription can
/// never mutate or tear down a newer session.
private final class EventListenerBridge: FfiEventListener, @unchecked Sendable {
    weak var store: MessengerStore?
    private let subscriptionEpoch: UInt64

    init(store: MessengerStore, subscriptionEpoch: UInt64) {
        self.store = store
        self.subscriptionEpoch = subscriptionEpoch
    }

    func onEvent(event: FfiCoreEvent) {
        let epoch = subscriptionEpoch
        Task { @MainActor [weak store] in
            store?.handleCoreEvent(event, fromSubscriptionEpoch: epoch)
        }
    }
}

/// Weak bridge implementing `FfiDocumentEventListener` so Rust's collab event stream never
/// retains `MessengerStore`.
private final class DocumentEventListenerBridge: FfiDocumentEventListener, @unchecked Sendable {
    weak var store: MessengerStore?
    private let subscriptionEpoch: UInt64

    init(store: MessengerStore, subscriptionEpoch: UInt64) {
        self.store = store
        self.subscriptionEpoch = subscriptionEpoch
    }

    func onDocumentChanged(sessionId: String?) {
        let epoch = subscriptionEpoch
        Task { @MainActor [weak store] in
            store?.handleDocumentChanged(sessionId: sessionId, fromSubscriptionEpoch: epoch)
        }
    }
}

/// Pending local attachment staged above the composer (from clipboard paste, drop, or file picker)
/// so the user can review a thumbnail and optionally type a caption before sending.
public struct StagedAttachment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let fileURL: URL
    public let filename: String
    public let mimeType: String
    public let isTemporaryClipboardFile: Bool
    /// Original caption carried forward when an attachment+caption send fails after the user
    /// already typed a newer draft in the composer, so retrying sends the original caption
    /// without consuming or clobbering the newer draft.
    public let preservedCaption: String?
    /// Original reply target carried forward when a failed reply-with-attachment is requeued.
    public let preservedReplyToId: String?
    /// Original thread root carried forward when a failed reply-with-attachment is requeued.
    public let preservedThreadRootId: String?
    /// Resolved `m.mentions` user IDs carried forward with `preservedCaption` on retry.
    public let preservedMentionUserIds: [String]
    /// Resolved `m.mentions` room flag carried forward with `preservedCaption` on retry.
    public let preservedMentionRoom: Bool
    /// Marks items belonging to a previously failed send batch so retrying that batch never
    /// sweeps up newer files staged for the current composer draft.
    public let isFailedRetry: Bool
    /// Original Rust SQLite room `membership_gen` captured when this failed batch was first
    /// submitted. Pinned across retries so a transient lookup error can never allow an old
    /// failed batch to send into a reset/rejoined conversation.
    public let preservedMembershipGen: Int64?
    /// In-memory composer/thread draft revision at which THIS specific attachment restored its
    /// caption into the editor. Bound per-attachment so an unrelated overlapping failed send
    /// prepended ahead of it can never consume or discard this attachment's restored draft.
    public let preservedRestoredDraftRev: UInt64?
    /// Durable SQLite `draft_rev` owned by THIS specific attachment's restored caption.
    public let preservedRestoredPersistedDraftRev: UInt64?
    /// `true` once an earlier retry attempt already cleared THIS attachment's restored caption
    /// from the editor (e.g. failed a 2nd time while newer files were staged), so a subsequent
    /// retry still passes `preservedRestoredPersistedDraftRev` without risking deleting a draft
    /// the user kept in the editor and transitioned into reply/edit mode.
    public let preservedRestoredClearedEditor: Bool

    public var isImage: Bool {
        mimeType.hasPrefix("image/")
    }

    public var hasPreservedSendContext: Bool {
        isFailedRetry || preservedCaption != nil || preservedReplyToId != nil || preservedThreadRootId != nil
    }

    public init(
        id: UUID = UUID(),
        fileURL: URL,
        filename: String,
        mimeType: String,
        isTemporaryClipboardFile: Bool = false,
        preservedCaption: String? = nil,
        preservedReplyToId: String? = nil,
        preservedThreadRootId: String? = nil,
        preservedMentionUserIds: [String] = [],
        preservedMentionRoom: Bool = false,
        isFailedRetry: Bool = false,
        preservedMembershipGen: Int64? = nil,
        preservedRestoredDraftRev: UInt64? = nil,
        preservedRestoredPersistedDraftRev: UInt64? = nil,
        preservedRestoredClearedEditor: Bool = false
    ) {
        self.id = id
        self.fileURL = fileURL
        self.filename = filename
        self.mimeType = mimeType
        self.isTemporaryClipboardFile = isTemporaryClipboardFile
        self.preservedCaption = preservedCaption
        self.preservedReplyToId = preservedReplyToId
        self.preservedThreadRootId = preservedThreadRootId
        self.preservedMentionUserIds = preservedMentionUserIds
        self.preservedMentionRoom = preservedMentionRoom
        self.isFailedRetry = isFailedRetry
        self.preservedMembershipGen = preservedMembershipGen
        self.preservedRestoredDraftRev = preservedRestoredDraftRev
        self.preservedRestoredPersistedDraftRev = preservedRestoredPersistedDraftRev
        self.preservedRestoredClearedEditor = preservedRestoredClearedEditor
    }

    public func withPreservedContext(
        caption: String?,
        replyToId: String? = nil,
        threadRootId: String? = nil,
        mentionUserIds: [String] = [],
        mentionRoom: Bool = false,
        isFailedRetry: Bool = true,
        membershipGen: Int64? = nil,
        restoredDraftRev: UInt64? = nil,
        restoredPersistedDraftRev: UInt64? = nil,
        restoredClearedEditor: Bool = false
    ) -> StagedAttachment {
        StagedAttachment(
            id: id,
            fileURL: fileURL,
            filename: filename,
            mimeType: mimeType,
            isTemporaryClipboardFile: isTemporaryClipboardFile,
            preservedCaption: caption,
            preservedReplyToId: replyToId,
            preservedThreadRootId: threadRootId,
            preservedMentionUserIds: mentionUserIds,
            preservedMentionRoom: mentionRoom,
            isFailedRetry: isFailedRetry,
            preservedMembershipGen: membershipGen ?? preservedMembershipGen,
            preservedRestoredDraftRev: restoredDraftRev,
            preservedRestoredPersistedDraftRev: restoredPersistedDraftRev,
            preservedRestoredClearedEditor: restoredClearedEditor
        )
    }
}

/// Active media upload/download progress snapshot emitted by Rust `FfiCoreEvent.mediaTransferProgress`.
public struct MediaTransferProgress: Equatable, Sendable {
    public let transferId: String
    public let roomId: String?
    public let mxcUri: String?
    public let isUpload: Bool
    public let bytesTransferred: UInt64
    public let totalBytes: UInt64?

    public var fractionCompleted: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(max(Double(bytesTransferred) / Double(totalBytes), 0.0), 1.0)
    }

    public init(
        transferId: String,
        roomId: String?,
        mxcUri: String?,
        isUpload: Bool,
        bytesTransferred: UInt64,
        totalBytes: UInt64?
    ) {
        self.transferId = transferId
        self.roomId = roomId
        self.mxcUri = mxcUri
        self.isUpload = isUpload
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
    }
}

/// Notification payload emitted when a new unread message arrives in an unmuted room.
public extension FfiAppPreferences {
    /// Default app-local preferences matching Rust `AppPreferences::default()`.
    static var defaultPreferences: FfiAppPreferences {
        FfiAppPreferences(
            sendKey: .enter,
            showLinkPreviews: true,
            showArchivedChats: false,
            appearance: .system,
            closeToTray: true,
            launchAtLogin: false,
            sendReadReceipts: true,
            sendTypingIndicators: true,
            notificationsEnabled: true,
            notificationScope: .allMessages,
            showMessagePreview: true,
            playSound: true,
            sound: .default,
            playSoundInOpenChat: false,
            muteSoundsInCall: true,
            badgeMode: .unreadMessages,
            experimentalSpacesEnabled: false
        )
    }
}

public extension FfiAccountPrivacySettings {
    static var defaultSettings: FfiAccountPrivacySettings {
        FfiAccountPrivacySettings(
            chatContact: .anyRegistered,
            allowEmailContact: false,
            profileVisibility: .registered,
            showContributionRolesPublicly: true
        )
    }
}

public struct IncomingMessageNotification: Equatable, Sendable {
    public let accountId: String
    public let roomId: String
    public let roomTitle: String
    public let body: String
    public let timestampMs: Int64?
    public let showBanner: Bool
    public let playSound: Bool
    public let sound: FfiNotificationSound

    public init(
        accountId: String,
        roomId: String,
        roomTitle: String,
        body: String,
        timestampMs: Int64?,
        showBanner: Bool = true,
        playSound: Bool = true,
        sound: FfiNotificationSound = .default
    ) {
        self.accountId = accountId
        self.roomId = roomId
        self.roomTitle = roomTitle
        self.body = body
        self.timestampMs = timestampMs
        self.showBanner = showBanner
        self.playSound = playSound
        self.sound = sound
    }
}

/// Thin `@MainActor @Observable` UI state store wrapping the Rust `alkemio-ffi` engine.
///
/// Keeps all protocol, sync, outbox, SQLite caching, and token refresh logic inside Rust while
/// Target for presenting the Custom Chat Folder Editor sheet (`create` or `edit`).
public enum FolderEditorTarget: Identifiable, Equatable, Sendable {
    case create
    case edit(FfiChatFolderSummary)

    public var id: String {
        switch self {
        case .create: return "create"
        case .edit(let summary): return "edit:\(summary.folder.id)"
        }
    }
}

/// Main `@Observable` state store for the Alkemio Apple client,
/// exposing instant reactive properties and user intents to SwiftUI views across macOS and iOS.
@MainActor
@Observable
public final class MessengerStore {
    public typealias ClientFactory = (FfiEngineConfig, FfiSecureStore) throws -> AlkemioClientProtocol

    // MARK: - Public Reactive State

    public var sessionState: SessionState = .signedOut
    /// True only while waiting for the system browser OAuth session to return, so the UI
    /// allows cancelling the browser wait without racing `completeLogin` finalization.
    public private(set) var canCancelSignIn: Bool = false
    private var signInCancelledByUser: Bool = false
    public var syncStatus: FfiSyncStatus = .idle
    public var connectionConfig: AppConnectionConfig
    public var featureFlags: FeatureFlags

    public var selectedNavSection: NavSection = .chats
    public var selectedFilter: ChatFilterTab = .all
    public var selectedFolderId: String? = nil
    public var showArchivedRooms: Bool = false

    public var chatFolders: [FfiChatFolderSummary] = []
    public var badgeSummary: FfiBadgeSummary = FfiBadgeSummary(unreadChats: 0, unreadMessages: 0, mentions: 0)
    public var folderEditorTarget: FolderEditorTarget? = nil

    /// Authoritative `FfiChatFilter` combining built-in tabs and user-defined custom folders.
    public var activeFfiFilter: FfiChatFilter {
        if let folderId = selectedFolderId {
            return .folder(id: folderId)
        }
        return selectedFilter.ffiFilter
    }

    public var rooms: [FfiRoomSummary] = []
    public var selectedRoomId: String?
    /// Whether the app/window is currently foreground-active (updated from `scenePhase`).
    /// Used to suppress thread-scoped read receipts while backgrounded.
    public var isForegroundActive: Bool = true
    private var lastMarkedThreadReadByKey: [String: String] = [:]
    private var inFlightThreadReadKeys: Set<String> = []
    public var timeline: [FfiTimelineItem] = []
    public var historyNextBatch: String?
    public var isLoadingHistory: Bool = false
    /// Monotonic generation incremented whenever older rows are prepended ahead of a surviving
    /// row in `commitTimelineUpdate`; used to tag `RowFrameMetrics` and track which generation
    /// published each item ID. Scroll restores are driven strictly by `paginationRestoreGeneration`.
    public private(set) var paginationPrependGeneration: UInt64 = 0
    /// Monotonic one-shot generation incremented STRICTLY by `hydrateRoomHistory(paginateOlder: true)`
    /// when THIS request's `persistedMainItemIds` actually prepended into the timeline (never
    /// incremented by `refreshCachedTimeline`, sync-first confirmations, or unrelated live updates).
    public private(set) var paginationRestoreGeneration: UInt64 = 0
    /// Maps each prepended main-timeline item ID to the `paginationPrependGeneration` that
    /// published it in the current room selection.
    private var prependGenerationByItemId: [String: UInt64] = [:]
    public var scrollToMessageId: String?
    public private(set) var scrollToMessageNonce: UInt64 = 0
    /// Event ID before which the Telegram-style `"Unread Messages"` divider is rendered when
    /// opening a room with unread messages. Cleared once the user reaches the bottom / marks read.
    public private(set) var unreadDividerBeforeEventId: String?

    public var inspectorMode: InspectorMode = .none
    public var threadItems: [FfiTimelineItem] = []
    public var threadComposerText: String = ""
    public var roomMembers: [FfiRoomMember] = []
    private var roomMembersByActorId: [String: FfiRoomMember] = [:]
    var cachedMembersByRoom: [String: [FfiRoomMember]] = [:]
    /// Live MSC4559 presence keyed by lowercase canonical actor UUID (`alkem-io/server-go#362`).
    public var actorPresenceById: [String: FfiPresenceState] = [:]
    private var inFlightActorPresenceRefreshIds: Set<String> = []
    private var pendingMentionsByScope: [String: [SelectedMention]] = [:]

    public var hierarchyScope: FfiHierarchyScope?
    public var activeCallRoomIds: Set<String> = []
    public var activeCall: ActiveCallSession? {
        didSet {
            if callSurfaceMode != .stage,
               let roomId = selectedRoomId,
               case .thread(let rootId) = inspectorMode
            {
                maybeMarkOpenThreadRead(roomId: roomId, rootId: rootId)
            }
        }
    }
    public var incomingCall: IncomingCallRing?
    public var showCallStage: Bool = false {
        didSet {
            if callSurfaceMode != .stage,
               let roomId = selectedRoomId,
               case .thread(let rootId) = inspectorMode
            {
                maybeMarkOpenThreadRead(roomId: roomId, rootId: rootId)
            }
        }
    }
    public var callLayoutMode: FfiCallLayoutMode = .grid
    public var activeScreenSharePresenterId: String?
    public var preShareCallLayoutMode: FfiCallLayoutMode?
    public var showScreenSharePicker: Bool = false
    public var isCallUndocked: Bool = false
    public var isCallChatVisible: Bool = false
    public var callRoomTimelineItems: [FfiTimelineItem] = []
    public var callRoomDraftText: String = ""
    public var callRoomUnreadCount: UInt32 = 0
    private var hasCallRoomTimelineBaseline: Bool = false
    private var callRoomLatestSeenTsMs: Int64 = 0
    @ObservationIgnored public var onOpenCallWindow: (() -> Void)?
    @ObservationIgnored public var onCloseCallWindow: (() -> Void)?
    @ObservationIgnored public var onFocusCallWindow: (() -> Void)?

    /// True only when the dedicated In-Call Chat pane is actually visible on screen (docked
    /// stage expanded, or undocked macOS call window open).
    public var isCallChatActuallyOnScreen: Bool {
        isCallChatVisible && activeCall != nil && (isCallUndocked || showCallStage)
    }

    /// Authoritative single call surface resolved via shared Rust `resolveCallSurface`.
    /// When the call is undocked into a separate macOS window, the main window always shows
    /// `.minimizedCard` so Chats/Activity/Docs remain 100% usable.
    public var callSurfaceMode: FfiCallSurfaceMode {
        let stageExpandedInMain = showCallStage && !isCallUndocked
        return resolveCallSurface(hasActiveCall: activeCall != nil, stageExpanded: stageExpandedInMain)
    }

    /// Authoritative AI-chat call eligibility via shared Rust `canStartCallInRoom`.
    public static func canStartCall(in room: FfiRoomSummary) -> Bool {
        canStartCallInRoom(roomKind: room.kind, peerIsAi: room.isVirtualContributor)
    }
    public var callConnectionState: CallConnectionState = .disconnected
    public var callParticipants: [CallParticipantState] = []
    public var isCallMicEnabled: Bool = false
    public var isCallCameraEnabled: Bool = false
    public var activeScreenShareSource: ScreenShareSourceDescriptor?
    public var lastScreenShareOptions: ScreenShareOptions = ScreenShareOptions()
    public var callAudioInputDevices: [CallAudioDevice] = []
    public var callAudioOutputDevices: [CallAudioDevice] = []
    public var selectedCallAudioInputId: String?
    public var selectedCallAudioOutputId: String?
    public var callVideoInputDevices: [CallVideoDevice] = []
    public var selectedCallVideoInputId: String?
    public var callMicPermissionStatus: CallMediaPermissionStatus = .authorized
    public var callCameraPermissionStatus: CallMediaPermissionStatus = .authorized

    public var bannedMembers: [FfiUserDirectoryEntry] = []
    public var isLoadingBannedMembers: Bool = false
    public var isMutatingRoomInfo: Bool = false

    public var composerText: String = ""
    public var composerMode: ComposerMode = .normal
    public var stagedAttachmentsByRoom: [String: [StagedAttachment]] = [:]
    public var lightboxMedia: LightboxMediaItem?
    public var forwardMessageTarget: FfiTimelineItem?
    public var activeMediaTransfers: [String: MediaTransferProgress] = [:]

    public var searchQuery: String = ""
    public var searchResults: FfiSearchResults?
    public var isSearching: Bool = false

    public var showQuickSwitcher: Bool = false
    public var showNewChatSheet: Bool = false {
        didSet {
            if !showNewChatSheet {
                newChatActionEpoch &+= 1
                clearUserDirectorySearch()
            }
        }
    }
    public var showSettingsSheet: Bool = false
    public var showActorProfileSheet: Bool = false
    public var showAlkemioNotificationsFeed: Bool = false

    /// App-local preferences persisted in SQLite (`app_preferences`, distinct from Alkemio web settings).
    public var appPreferences: FfiAppPreferences = .defaultPreferences
    private var lastCommittedAppPreferences: FfiAppPreferences = .defaultPreferences
    private var isWritingAppPreferences: Bool = false
    private var pendingAppPreferencesWrite: FfiAppPreferences?
    private var appPreferencesWriteEpoch: UInt64 = 0
    /// Optional test override for serialized `updateAppPreferences` writes.
    var appPreferencesWriterOverride: ((FfiAppPreferences) async throws -> FfiAppPreferences)?
    /// Callback provided by the host app reporting whether `roomId` is actively visible & focused
    /// in the frontmost window so `evaluateDesktopNotification` honors `playSoundInOpenChat`.
    public var isRoomActivelyFocused: ((String) -> Bool)?

    /// Personal most-used reaction emojis tracked in Rust SQLite (`top_reaction_emojis`),
    /// backfilled with defaults without duplicates.
    public var topReactionEmojis: [String] = ["👍", "❤️", "😂", "🎉", "👀", "🔥"]

    /// Non-chat Alkemio notifications feed (already deduplicated against synced Matrix rooms in Rust).
    public var alkemioNotifications: [FfiAlkemioNotificationItem] = [] {
        didSet { recomputeActivityNeedsYouBadgeCount() }
    }
    public var alkemioNotificationsUnreadCount: UInt32 = 0
    public var alkemioNotificationsEndCursor: String?
    public var alkemioNotificationsHasMore: Bool = false
    public var isLoadingAlkemioNotifications: Bool = false
    /// Section-owned selection for `Activity` Column 3 (`ADR-0016`). Preserved independently of
    /// `selectedRoomId` (owned by `Chats`).
    public var selectedNotificationId: String? = nil
    public var activityFilter: AlkemioFeedFilter = .all
    /// Configurable dwell duration before marking a previewed unread notification read (default 1000 ms).
    public var notificationDwellDelayNs: UInt64 = 1_000_000_000
    @ObservationIgnored private var notificationDwellTask: Task<Void, Never>?
    @ObservationIgnored private var notificationMutationEpochById: [String: UInt64] = [:]
    /// Optional test override for `markAlkemioNotificationsUnread`.
    public var alkemioNotificationsMarkUnreadOverride: (([String]) async throws -> UInt32)?

    /// True whenever the `Activity` section owns Column 2 & Column 3 (`ADR-0016`).
    public var isActivitySectionActive: Bool {
        showAlkemioNotificationsFeed || selectedNavSection == .activity
    }

    /// True whenever the `Spaces` lens workbench owns Column 2 & Column 3 (`ADR-0018`).
    public var isSpacesSectionActive: Bool {
        !showAlkemioNotificationsFeed && selectedNavSection == .spaces
    }

    // MARK: - WP-M7-1b Spaces Lens, On-Demand RoomInterest & Collabora WOPI State

    public var spaces: [FfiSpaceSummary] = []
    public var continueWorkingItems: [FfiContinueWorkingItem] = []
    public var activeSpaceLensId: String?
    public var activeSpaceDetail: FfiSpaceDetail?
    public var activeSpaceScope: SpaceWorkingScope = .all
    public var activeSpaceStageId: String?
    public var activeSpacePosts: [FfiPostItem] = []
    public var activeSpaceMembers: [FfiSpaceMemberItem] = []
    public var selectedSpacePostId: String?
    public var reviewModePostId: String?
    public var reviewResponses: [FfiPostItem] = []
    public var selectedReviewResponseId: String?
    public var showSpaceOutlineSheet: Bool = false
    public var showSpaceWelcomeSheet: Bool = false
    public var spaceDiscussion: SpaceDiscussionContext?
    public var spaceReturnTarget: SpaceReturnTarget?
    public var isLoadingSpaces: Bool = false
    public var isLoadingSpaceDetail: Bool = false
    public var isLoadingSpacePosts: Bool = false
    public var spacesError: String?
    public var activeSpacePostsEndCursor: String?
    public var activeSpacePostsHasMore: Bool = false
    public var isLoadingMoreSpacePosts: Bool = false
    public var reviewResponsesEndCursor: String?
    public var reviewResponsesHasMore: Bool = false
    public var isLoadingMoreReviewResponses: Bool = false
    public var activeSpaceMembersEndCursor: String?
    public var activeSpaceMembersHasMore: Bool = false
    public var isLoadingMoreSpaceMembers: Bool = false
    public var respondedRequestIds: Set<String> = [] {
        didSet { recomputeActivityNeedsYouBadgeCount() }
    }
    public var votedPollPostIds: Set<String> = [] {
        didSet { recomputeActivityNeedsYouBadgeCount() }
    }

    /// Collabora Office (`WOPI`) document sessions keyed by document UUID.
    public var wopiSessionsByDocId: [String: FfiWopiDocumentSession] = [:]
    public var wopiErrorByDocId: [String: String] = [:]
    public var wopiRefreshWarningByDocId: [String: String] = [:]
    public var wopiWebUrlByDocId: [String: String] = [:]
    public var wopiLoadingDocIds: Set<String> = []
    public var openWopiWindowIds: Set<String> = []
    public var wopiDiscussionVisibleByDocId: [String: Bool] = [:]
    public var wopiDiscussionMetaByDocId: [String: (roomId: String, title: String)] = [:]
    public var wopiDiscussionsByDocId: [String: SpaceDiscussionContext] = [:]
    public var presentedIOSWopiDocId: String?
    @ObservationIgnored public var onOpenWopiWindow: ((String) -> Void)?
    @ObservationIgnored public var onCloseWopiWindow: ((String) -> Void)?

    /// Native `PDFKit` document viewer sessions keyed by document UUID (`WP-M7-1c`).
    public var pdfDocumentsByDocId: [String: FfiCachedPdfDocument] = [:]
    public var pdfErrorByDocId: [String: String] = [:]
    public var pdfWebUrlByDocId: [String: String] = [:]
    public var pdfReloadGenerationByDocId: [String: Int] = [:]
    public var pdfLoadingDocIds: Set<String> = []
    public var openPdfWindowIds: Set<String> = []
    public var pdfDiscussionVisibleByDocId: [String: Bool] = [:]
    public var pdfDiscussionMetaByDocId: [String: (roomId: String, title: String)] = [:]
    public var pdfDiscussionsByDocId: [String: SpaceDiscussionContext] = [:]
    public var presentedIOSPdfDocId: String?
    /// Optional docked Memo split-view document ID inside the Space Workbench (`WP-M7-1d`, `⌘\`).
    public var dockedSpaceMemoId: String?
    /// Desktop/iPad sidebar-only Switcher toggle (`WP-M7-1e`, §3.2): when `true` while a Space
    /// lens is active, Column 2 shows `SpacesSwitcherView` while Column 3 keeps the active work open.
    public var showSpaceSwitcherSidebar: Bool = false
    /// Remembers expanded/collapsed state of the Review Mode 1-line parent reference strip per callout.
    public var reviewParentExpandedByCalloutId: [String: Bool] = [:]
    /// When `true` on Desktop/iPad, Activity Column 2 shows the separate `Earlier` list with Back (`§3.4`).
    public var showActivityEarlierList: Bool = false
    /// Notification IDs whose attention requirement has been explicitly cleared (acted on, dismissed,
    /// or opened mention) so `summarizeActivityBriefing` drops them from `Needs you` (`§3.4`).
    public var completedActivityQueueItemIds: Set<String> = [] {
        didSet { recomputeActivityNeedsYouBadgeCount() }
    }
    /// Anchored `Needs you` queue snapshot captured when opening an item from the Activity briefing
    /// so the 1-second dwell mark-read never hides the `Next` / `Done` queue controls (`§3.4`).
    public var activityQueueSnapshotIds: [String] = []

    // MARK: - Spaces Phase 2 State (`WP-M7-2b`: Drafts, Edit/Delete, Watch, Search, Apply, Forum, Live)

    public var spacePostDrafts: [FfiSpacePostDraft] = []
    public var activePostComposerDraft: FfiSpacePostDraft?
    public var showPostComposerSheet: Bool = false
    public var editingPostTarget: FfiPostItem?
    public var showStandaloneDocSheet: Bool = false
    public var isSubmittingPostAction: Bool = false

    public var watchedSpaceRoomIds: Set<String> = []
    public var watchingRoomIdsInFlight: Set<String> = []

    public var showSpaceSearchSheet: Bool = false
    public var spaceSearchQuery: String = ""
    public var spaceSearchScope: SpaceSearchScope = .currentSpace
    public var spaceSearchCategory: String? = nil
    public var spaceSearchBuckets: [FfiAlkemioSearchBucket] = []
    public var isSearchingSpaces: Bool = false
    public var spaceSearchError: String? = nil

    public var showSpaceApplicationSheet: Bool = false
    public var appliedSpaceIds: Set<String> = []
    public var isSubmittingSpaceApplication: Bool = false
    public var spaceApplicationError: String? = nil

    public var platformForum: FfiForumView?
    public var isPlatformForumActive: Bool = false
    public var selectedForumCategoryId: String?
    public var selectedForumPostId: String?
    public var spaceLiveToastMessage: String?
    public var persistedOpenedActivityItemIds: Set<String> = []

    @ObservationIgnored var spaceLiveSubscription: FfiSubscription?
    @ObservationIgnored var experimentalSpacesBootstrapTask: Task<Void, Never>?
    @ObservationIgnored var spaceSearchEpoch: UInt64 = 0
    @ObservationIgnored var publishingDraftIds: Set<String> = []
    @ObservationIgnored var lastSubmittedSpaceSearch: (
        query: String,
        scope: SpaceSearchScope,
        scopeId: String?,
        stageId: String?,
        category: String?
    )?
    /// Active pop-out / full-screen Memo document IDs so docked and pop-out surfaces stay mutually
    /// exclusive and closing one surface never tears down an active session owned by the other.
    public var openPopoutMemoIds: Set<String> = []
    /// Queued replacement iOS `.fullScreenCover` target flushed deterministically from `onDismiss`.
    public var pendingMobileCover: PendingMobileDocumentCover?

    /// Timestamp of the last successful remote `loadSpaces(refreshRemote: true)` refresh.
    public var lastSpacesRefreshAt: Date? = nil
    /// Minimum interval before `selectNavSection(.spaces)` fires another background remote refresh.
    public var spacesRefreshStalenessInterval: TimeInterval = 60

    /// Cached calm Activity rail/tab badge counting each `Needs you` item once (even inside
    /// collapsed groups, `§3.4`). Recomputed only when `alkemioNotifications`, `respondedRequestIds`,
    /// `votedPollPostIds`, or `completedActivityQueueItemIds` mutate (zero FFI calls in SwiftUI `body`).
    public private(set) var activityNeedsYouBadgeCount: UInt32 = 0

    func recomputeActivityNeedsYouBadgeCount() {
        let next: UInt32
        if alkemioNotifications.isEmpty {
            next = 0
        } else {
            next = summarizeActivityBriefing(
                items: alkemioNotifications,
                answeredRequestIds: Array(respondedRequestIds),
                votedPollPostIds: Array(votedPollPostIds),
                completedQueueItemIds: Array(completedActivityQueueItemIds)
            ).needsYouBadgeCount
        }
        if activityNeedsYouBadgeCount != next {
            activityNeedsYouBadgeCount = next
        }
    }
    @ObservationIgnored public var onOpenPdfWindow: ((String) -> Void)?
    @ObservationIgnored public var onClosePdfWindow: ((String) -> Void)?
    /// Brings the main Alkemio macOS window forward when an in-app link is clicked inside a pop-out window.
    @ObservationIgnored public var onFocusMainWindow: (() -> Void)?

    var spaceLoadEpoch: UInt64 = 0
    var spacePostsEpoch: UInt64 = 0
    var spaceDiscussionEpoch: UInt64 = 0
    var wopiDiscussionEpochsByDocId: [String: UInt64] = [:]
    var wopiInstanceTokensByDocId: [String: UUID] = [:]
    var pdfDiscussionEpochsByDocId: [String: UInt64] = [:]
    var pdfOpenEpochsByDocId: [String: UInt64] = [:]
    var pdfInstanceTokensByDocId: [String: UUID] = [:]
    @ObservationIgnored var wopiRefreshTasksByDocId: [String: Task<Void, Never>] = [:]
    public var alkemioNotificationsError: String?
    private var alkemioNotificationsRequestEpoch: UInt64 = 0
    var alkemioNotificationsLoaderOverride: ((UInt32, String?) async throws -> FfiAlkemioNotificationsPage)?
    var alkemioNotificationsMarkReadOverride: (([String]) async throws -> UInt32)?

    public var myProfile: FfiActorProfile?
    public var inspectedProfile: FfiActorProfile?
    public var inspectorDirectPeerProfile: FfiActorProfile?
    public var inspectorDirectPeerProfileRoomId: String?
    public var isLoadingInspectorDirectPeerProfile: Bool = false
    public var isLoadingProfile: Bool = false
    public var isSavingProfile: Bool = false
    public var isUploadingMyAvatar: Bool = false
    public var profileError: String?
    var uploadMyAvatarOverride: ((Data, String, String, Double?) async throws -> FfiActorProfile)?
    var removeMyAvatarOverride: (() async throws -> FfiActorProfile)?

    /// Alkemio account-level privacy & contactability settings (`WP-UI5`, synced across web & apps).
    public var accountPrivacySettings: FfiAccountPrivacySettings?
    public var isLoadingAccountPrivacySettings: Bool = false
    public var isSavingAccountPrivacySettings: Bool = false
    public var accountPrivacyError: String?
    private var lastCommittedAccountPrivacy: FfiAccountPrivacySettings?
    private var isWritingAccountPrivacy: Bool = false
    private var pendingAccountPrivacyWrite: FfiAccountPrivacySettings?
    private var accountPrivacyWriteEpoch: UInt64 = 0
    var accountPrivacyLoaderOverride: (() async throws -> FfiAccountPrivacySettings)?
    var accountPrivacyWriterOverride: ((FfiAccountPrivacySettings) async throws -> FfiAccountPrivacySettings)?

    /// Full paged shared content index (`Media | Files | Links`) for the active room (`WP-UI5`).
    public var sharedContentTab: FfiSharedContentKind = .media
    public var sharedContentCounts: FfiSharedContentCounts = FfiSharedContentCounts(mediaCount: 0, filesCount: 0, linksCount: 0)
    public var sharedContentItems: [FfiSharedContentItem] = []
    public var sharedContentHasMore: Bool = false
    public var isLoadingSharedContent: Bool = false
    private var sharedContentCountsEpoch: UInt64 = 0
    private var sharedContentListEpoch: UInt64 = 0
    var sharedContentCountsOverride: ((String) throws -> FfiSharedContentCounts)?
    var sharedContentListOverride: ((String, FfiSharedContentKind, Int64?, UInt32) throws -> [FfiSharedContentItem])?
    private var inspectorDirectPeerProfileCache: [String: FfiActorProfile] = [:]
    private var inspectorDirectPeerProfileRequestEpoch: UInt64 = 0
    private var inspectorDirectPeerProfileTask: Task<Void, Never>?
    private var inFlightInspectorDirectPeerTarget: (roomId: String, peerId: String)?
    /// Optional test override for loading direct-peer inspector profiles without a live FFI client.
    var inspectorDirectPeerProfileLoaderOverride: ((String) async throws -> FfiActorProfile)?

    public var userDirectoryQuery: String = ""
    public var userDirectoryResults: [FfiUserDirectoryEntry] = []

    public var errorBanner: String?
    public var cachedMediaPaths: [String: URL] = [:]

    /// Optional callback invoked ONLY after a connection configuration is successfully
    /// authenticated, so failed/unauthenticated server edits never overwrite saved config.
    public var onConfigCommitted: ((AppConnectionConfig) -> Void)?
    /// User-configurable send shortcut (`Enter` vs `⌘/Ctrl+Enter`); persisted by the host app.
    public var sendKeyBehavior: SendKeyBehavior
    /// Called whenever `setSendKeyBehavior(_:)` updates the preference so the host app persists it.
    public var onSendKeyBehaviorChanged: ((SendKeyBehavior) -> Void)?
    /// User-configurable toggle for automatic URL link preview cards (default `true`).
    public var linkPreviewsEnabled: Bool
    /// Called whenever `setLinkPreviewsEnabled(_:)` updates the preference so the host app persists it.
    public var onLinkPreviewsEnabledChanged: ((Bool) -> Void)?
    /// Called whenever the total unmuted unread badge label changes (`nil` when 0 or signed out).
    public var onUnreadBadgeChanged: ((String?) -> Void)?
    /// Called when a new unread message arrives in an unmuted room (after initial cold sync).
    public var onIncomingUnreadNotification: ((IncomingMessageNotification) -> Void)?
    /// Called when a room is marked read so delivered notifications for that room can be cleared.
    public var onRoomMarkedRead: ((String) -> Void)?
    /// Called on sign-out / account switch / session teardown to clear all pending & delivered notifications.
    public var onClearAllNotifications: (() -> Void)?

    // MARK: - Dependencies & Internal Isolation State

    private let dataDir: String
    private let secureStore: FfiSecureStore
    private let oauthAuthorizer: OAuthAuthorizer
    private let clientFactory: ClientFactory
    private let callTransport: any CallTransport
    private var callSessionEpoch: UInt64 = 0
    private var micToggleEpoch: UInt64 = 0
    private var cameraToggleEpoch: UInt64 = 0
    private var screenShareAttemptEpoch: UInt64 = 0
    private var incomingCallExpiryTask: Task<Void, Never>?

    internal var client: AlkemioClientProtocol?
    private var eventSubscription: FfiSubscriptionProtocol?

    internal func injectClientForTesting(_ testClient: AlkemioClientProtocol) {
        self.client = testClient
    }
    private var documentEventSubscription: FfiSubscriptionProtocol?

    /// Active native Memo document sessions keyed by `documentId` (`WP-COLLAB-1b`).
    /// Marked `@ObservationIgnored` so closing a Memo window never triggers a spurious `WindowGroup`
    /// re-evaluation that recreates a session for the closing document.
    @ObservationIgnored public internal(set) var openMemoSessions: [String: MemoDocumentSession] = [:]
    /// Active native Whiteboard viewer sessions keyed by `documentId` (`WP-COLLAB-2b`).
    @ObservationIgnored public private(set) var openWhiteboardSessions: [String: WhiteboardDocumentSession] = [:]
    /// Active full-screen Memo document ID presented on iOS/iPadOS (`AdaptiveMessengerShellView`).
    public var activeMobileDocumentId: String? = nil
    /// Active full-screen Whiteboard document ID presented on iOS/iPadOS (`AdaptiveMessengerShellView`).
    public var activeMobileWhiteboardId: String? = nil
    /// macOS app hook bound by `AlkemioMacApp` to open or focus `WindowGroup(id: "document", for: String.self)`.
    @ObservationIgnored public var onOpenDocumentWindow: ((String) -> Void)?
    /// macOS app hook bound by `AlkemioMacApp` to open or focus `WindowGroup(id: "whiteboard", for: String.self)`.
    @ObservationIgnored public var onOpenWhiteboardWindow: ((String) -> Void)?
    private var activeSignOutTask: Task<Error?, Never>?
    private var signOutTaskEpoch: UInt64 = 0
    private var signOutCompletionWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    /// Tracks all in-flight profile/avatar async calls holding a reference to `client` so
    /// `retireCurrentClient()` waits for them to unwind and release the engine after shutdown
    /// cancels them in Rust, preventing `EngineDirLock` / `StoreWriterLease` contention.
    private var activeProfileOperations: Set<UUID> = []
    private var profileCompletionWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private let retireTimeoutMs: UInt64
    private var draftSaveTask: Task<Void, Never>?
    private var threadDraftSaveTasks: [String: Task<Void, Never>] = [:]
    private var pendingThreadDraftSaves: [String: (roomId: String, rootId: String, text: String)] = [:]
    private var downloadTransferIdByCacheKey: [String: String] = [:]
    private var typingResetTask: Task<Void, Never>?
    private struct InFlightMarkReadKey: Hashable {
        let roomId: String
        let eventId: String
        let manualUnreadEpoch: UInt64
        let roomLifetimeEpoch: UInt64
    }

    private var highlightClearTask: Task<Void, Never>?
    private var markedUnreadTaskByRoom: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var roomLifetimeEpochByRoom: [String: UInt64] = [:]
    private var roomLifecycleInFlightCountByRoom: [String: Int] = [:]
    private var localMarkUnreadInFlightCountByRoom: [String: Int] = [:]
    private var inFlightMarkReadTokens: [InFlightMarkReadKey: Set<UUID>] = [:]
    private var inflightMediaTasks: [String: Task<URL?, Never>] = [:]
    private var urlPreviewCache: [String: FfiUrlPreview] = [:]
    private var inflightUrlPreviewTasks: [String: Task<FfiUrlPreview?, Never>] = [:]
    /// Snapshot of unread state captured on `selectRoom` so cold history hydration can still place
    /// the `"Unread Messages"` divider accurately and defer `markRead` until the user reaches bottom.
    private var pendingUnreadOpenState: (
        unreadCount: UInt32,
        fullyReadEventId: String?,
        fullyReadUpToTsMs: Int64?
    )?
    /// Set when the active room was opened before its summary was cached, deferring
    /// `TimelineView` mount, `markRead`, and unread-divider reconciliation until the first
    /// authoritative `RoomSummary` arrives from sync.
    public private(set) var pendingUnreadOpenAwaitingRealSummary: Bool = false
    /// Set only when `startDirectMessage` or `createGroup` opened a room whose summary has
    /// not yet arrived from Sliding Sync, so `TimelineView` renders `"Opening chat…"` with a
    /// Cancel escape hatch instead of spinning on unrelated departed rooms.
    public private(set) var pendingOpeningRoomId: String?
    /// Monotonic epoch incremented on each `startDirectMessage`, `createGroup`, manual
    /// `selectRoom`, and session teardown so a slower chat-creation RPC can never hijack a
    /// newer action or manual room switch.
    private var newChatActionEpoch: UInt64 = 0
    /// Monotonic epoch for `searchUsers(term:)` so stale results from a previous query are
    /// never displayed while a new query is in flight or after an error/sheet dismissal.
    private var userSearchEpoch: UInt64 = 0
    public private(set) var isSearchingUsers: Bool = false
    public private(set) var userSearchError: String? = nil
    /// Unfiltered non-archived rooms snapshot used for Dock badge count & notification diffing
    /// so switching sidebar filter pills (e.g. `Groups` or `Unread`) never skews badge totals.
    public var allNonArchivedRooms: [FfiRoomSummary] = []

    /// All non-archived rooms available for Custom Folder membership selection regardless of
    /// whichever sidebar filter (`Unread`, `People`, custom folder) is currently active.
    public var folderCandidateRooms: [FfiRoomSummary] {
        allNonArchivedRooms.isEmpty ? rooms : allNonArchivedRooms
    }
    /// Unfiltered joined-room cache (all filters, including archived) used for authoritative
    /// incoming-call ring validation independent of the active sidebar filter.
    private var allJoinedRoomsById: [String: FfiRoomSummary] = [:]
    private var hasPrimedNotificationSnapshot: Bool = false
    private var lastRoomNotificationSnapshot: [String: (unreadCount: UInt32, lastMessageTsMs: Int64?, highlightCount: UInt32)] = [:]
    private var lastPublishedDockBadge: String?
    private var lastPublishedBadgeCount: UInt32 = 0
    private var notificationSessionToken: String = UUID().uuidString
    /// Per-(room, threadRoot) in-memory reply drafts so switching threads or rooms can never
    /// leak or accidentally submit a draft into a different thread.
    private var threadDrafts: [String: String] = [:]
    /// Per-(room, threadRoot) revision counter incremented on every draft write/clear so a
    /// failed in-flight thread send never overwrites a newer draft typed afterward.
    private var threadDraftRevisions: [String: UInt64] = [:]
    /// Per-(room, roomLifetimeGen, threadRoot) count of in-flight media sends so overlapping sends
    /// never clear the suppression early and a stale send from before leave/rejoin can never
    /// decrement a newer send's count.
    private var inFlightThreadAttachmentCounts: [String: Int] = [:]
    /// Per-(room, roomLifetimeGen) count of in-flight main-composer captioned media sends whose
    /// durable SQLite draft is intentionally retained until Rust's `clearDraftRev` consumes it.
    private var inFlightMainAttachmentCounts: [String: Int] = [:]
    /// Persisted SQLite `draft_rev` owned by the in-flight main-composer captioned send.
    /// Suppression remains active until a newer persisted `saveDraft` produces a strictly higher
    /// SQLite `draft_rev` (never lifted by in-memory UI mode changes like `beginReply`), or until
    /// all in-flight captioned sends for this room lifetime complete.
    private var inFlightMainSuppressedDraftRevByKey: [String: UInt64] = [:]
    /// Latest persisted SQLite `draft_rev` returned by `client.saveDraft` for each room.
    private var latestPersistedMainDraftRevByRoomId: [String: UInt64] = [:]
    /// Monotonic per-room lifetime counter (incremented on leave/depart/reset, NEVER removed)
    /// so stale failed sends from a prior membership can never overwrite drafts after rejoin/reset.
    private var roomLifetimeGenByRoomId: [String: UInt64] = [:]
    /// Per-room revision counter incremented on every main draft write/clear so a failed
    /// in-flight attachment/text send can restore its caption even across a room switch
    /// without ever clobbering newer typing in that room.
    private var roomDraftRevisions: [String: UInt64] = [:]

    /// Monotonically increasing session generation counter used to discard stale async
    /// completions from an earlier session or a previously selected room.
    public private(set) var sessionEpoch: UInt64 = 0
    /// Monotonically increasing auth-transition counter serializing `bootstrap()`, `signIn()`,
    /// and `handleIncomingOAuthURL()` so overlapping windows or triggers never clobber each other.
    private var authTransitionEpoch: UInt64 = 0
    private var isAuthenticating: Bool = false
    private var hasBootstrapped: Bool = false
    /// Monotonically increasing event-subscription generation counter; incremented whenever a
    /// subscription is created or torn down so delayed callbacks from an earlier subscription
    /// (e.g. a queued `SessionChanged(false)`) are ignored after a newer sign-in.
    private var activeSubscriptionEpoch: UInt64 = 0
    /// Monotonically increasing room-selection counter (incremented on every `selectRoom` call,
    /// including A -> B -> A, and on VC conversation reset) so older history/member fetches and
    /// view-local pagination anchors are invalidated immediately.
    public private(set) var roomSelectionEpoch: UInt64 = 0
    public private(set) var manualUnreadEpochByRoom: [String: UInt64] = [:]

    public func manualUnreadEpoch(for roomId: String) -> UInt64 {
        manualUnreadEpochByRoom[roomId] ?? 0
    }

    private func bumpManualUnreadEpoch(for roomId: String) {
        manualUnreadEpochByRoom[roomId] = (manualUnreadEpochByRoom[roomId] ?? 0) &+ 1
    }
    /// Monotonically increasing search request counter so room-scoped or rapid searches never
    /// publish stale results across rooms or queries.
    private var searchRequestEpoch: UInt64 = 0
    /// Monotonically increasing profile request counter so overlapping profile lookups never
    /// overwrite a newly opened actor profile or leak across sessions.
    private var profileRequestEpoch: UInt64 = 0
    /// Monotonically increasing own-profile generation counter so late avatar hydrations
    /// from an older self-profile fetch never overwrite a newer avatar after a change.
    private var myProfileEpoch: UInt64 = 0
    /// Monotonically increasing profile save counter so saves stay serialized across sheet
    /// reopenings and late completions never clear a newer save's loading state.
    private var profileSaveEpoch: UInt64 = 0
    /// Monotonically increasing counter incremented whenever an own-profile save commits,
    /// allowing any read that started before the commit to detect it crossed the save.
    private var profileSaveCompletedEpoch: UInt64 = 0
    /// Search hit pinned into `timeline` so background refreshes do not erase an older jumped-to hit.
    private var pinnedSearchMessage: FfiTimelineItem?
    public var pinnedSearchMessageId: String? { pinnedSearchMessage?.id }
    /// Current cached timeline window size for `selectedRoomId`; grows as the user paginates
    /// older history so older fetched pages actually display in the timeline.
    private var timelineWindowLimit: UInt32 = 100
    private static let initialTimelineWindow: UInt32 = 40
    private static let maxCachedTimelineRooms: Int = 24
    private var timelineMemoryCache: [String: [FfiTimelineItem]] = [:]
    private var timelineMemoryCacheOrder: [String] = []
    private static let historyPageSize: UInt32 = 50

    public var selectedRoom: FfiRoomSummary? {
        guard let selectedRoomId else { return nil }
        return rooms.first(where: { $0.id == selectedRoomId })
            ?? allNonArchivedRooms.first(where: { $0.id == selectedRoomId })
            ?? allJoinedRoomsById[selectedRoomId]
    }

    /// Unfiltered list of joined non-archived conversations for destination pickers (e.g. Forward),
    /// independent of the sidebar's active `selectedFilter` pill.
    public var allForwardableRooms: [FfiRoomSummary] {
        if !allNonArchivedRooms.isEmpty {
            return allNonArchivedRooms
        }
        return rooms
    }

    public var myActorId: String? {
        myProfile?.id
    }

    /// Stable session-scoped account identifier for tagging OS notifications so taps from a
    /// signed-out or switched account are ignored.
    public var activeNotificationAccountId: String? {
        guard sessionState == .signedIn else { return nil }
        return "\(connectionConfig.homeserverURL)#\(notificationSessionToken)"
    }

    /// Routes an OS notification tap ONLY when its `accountId` matches the active signed-in session.
    @discardableResult
    public func handleNotificationTap(roomId: String, accountId: String?) -> Bool {
        guard let activeId = activeNotificationAccountId,
              let accountId,
              accountId == activeId
        else {
            return false
        }
        selectRoom(roomId)
        return true
    }

    public var totalUnmutedUnreadCount: UInt32 {
        Self.computeUnmutedUnreadCount(
            rooms: allNonArchivedRooms,
            isSignedIn: sessionState == .signedIn
        )
    }

    public var effectiveBadgeCount: UInt32 {
        let effectiveMessages = badgeSummary.unreadMessages > 0
            ? badgeSummary.unreadMessages
            : totalUnmutedUnreadCount
        let effectiveChats: UInt32 = badgeSummary.unreadChats > 0
            ? badgeSummary.unreadChats
            : UInt32(
                (allNonArchivedRooms.isEmpty ? rooms : allNonArchivedRooms)
                    .filter { !$0.isMuted && ($0.unreadCount > 0 || $0.isMarkedUnread) }
                    .count
            )
        let summary = FfiBadgeSummary(
            unreadChats: effectiveChats,
            unreadMessages: effectiveMessages,
            mentions: badgeSummary.mentions
        )
        return computeBadgeCountForMode(summary: summary, mode: appPreferences.badgeMode)
    }

    public var dockBadgeLabel: String? {
        Self.formatDockBadgeLabel(unreadCount: effectiveBadgeCount)
    }

    public var activeThreadRootItem: FfiTimelineItem? {
        guard case .thread(let rootId) = inspectorMode else { return nil }
        return timeline.first(where: { $0.id == rootId })
            ?? threadItems.first(where: { $0.id == rootId })
    }

    private static func makeStagingScopeId() -> String {
        "pid\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)"
    }

    /// Unique per-session scope identifier for temporary staged attachment copies (PID-prefixed
    /// and rotated on local session teardown so a delayed sweep never touches the next session).
    public private(set) var stagingScopeId: String = MessengerStore.makeStagingScopeId()
    /// Most recent detached teardown staging cleanup task (exposed so tests can await sign-out's
    /// exact teardown sweep deterministically).
    public private(set) var lastTeardownStagingCleanupTask: Task<Void, Never>?
    /// Invoked whenever the user toggles "Show archived chats" so the host app can persist it.
    public var onShowArchivedRoomsChanged: ((Bool) -> Void)?
    /// Invoked whenever the user selects a conversation (or signs out, passing `nil`), keyed by
    /// `connectionConfig.homeserverURL`, so the host app can reopen the last selected chat on launch.
    public var onSelectedRoomChanged: ((String?, String) -> Void)?
    private var pendingInitialRoomRestore: (roomId: String, homeserverURL: String)?

    public init(
        connectionConfig: AppConnectionConfig = AppConnectionConfig(),
        dataDir: String,
        secureStore: FfiSecureStore = KeychainSecureStore(),
        oauthAuthorizer: OAuthAuthorizer? = nil,
        featureFlags: FeatureFlags = .mvp,
        sendKeyBehavior: SendKeyBehavior = .enter,
        linkPreviewsEnabled: Bool = true,
        showArchivedRooms: Bool = false,
        initialSelectedRoomId: String? = nil,
        retireTimeoutMs: UInt64 = 5_000,
        callTransport: (any CallTransport)? = nil,
        clientFactory: @escaping ClientFactory = { config, store in
            try AlkemioClient(config: config, secureStore: store)
        }
    ) {
        self.connectionConfig = connectionConfig
        self.dataDir = dataDir
        self.secureStore = secureStore
        self.oauthAuthorizer = oauthAuthorizer ?? SystemBrowserOAuthAuthorizer()
        self.featureFlags = featureFlags
        self.sendKeyBehavior = sendKeyBehavior
        self.linkPreviewsEnabled = linkPreviewsEnabled
        self.showArchivedRooms = showArchivedRooms
        self.pendingInitialRoomRestore = initialSelectedRoomId.map {
            (roomId: $0, homeserverURL: connectionConfig.homeserverURL)
        }
        self.retireTimeoutMs = retireTimeoutMs
        self.callTransport = callTransport ?? LiveKitCallTransport()
        self.clientFactory = clientFactory
        self.callTransport.onSnapshotChanged = { [weak self] snapshot in
            self?.applyCallTransportSnapshot(snapshot)
        }
    }

    public func setSendKeyBehavior(_ behavior: SendKeyBehavior) {
        guard sendKeyBehavior != behavior else { return }
        sendKeyBehavior = behavior
        onSendKeyBehaviorChanged?(behavior)
    }

    public func setLinkPreviewsEnabled(_ enabled: Bool) {
        guard linkPreviewsEnabled != enabled else { return }
        linkPreviewsEnabled = enabled
        onLinkPreviewsEnabledChanged?(enabled)
    }

    public func setShowArchivedRooms(_ enabled: Bool) {
        guard showArchivedRooms != enabled else { return }
        showArchivedRooms = enabled
        onShowArchivedRoomsChanged?(enabled)
        refreshCachedRooms()
    }

    // MARK: - Pure WP-M2e Helpers (Unit-Testable)

    /// Computes the event ID directly before which the `"Unread Messages"` divider should appear.
    ///
    /// - Returns `nil` when `unreadCount == 0` or `timeline` is empty.
    /// - If `fullyReadEventId` is found in `timeline`: returns `timeline[idx + 1].id` if a newer
    ///   item exists, else `nil`.
    /// - Otherwise, if `fullyReadUpToTsMs` is known (e.g. a redacted or unwindowed marker):
    ///   returns the first item in `timeline` with `timestampMs > fullyReadUpToTsMs` (or `nil`
    ///   if the marker is ahead of the cached timeline tail).
    /// - Otherwise falls back to before the last `min(Int(unreadCount), timeline.count)` items.
    public static func computeUnreadDividerEventId(
        unreadCount: UInt32,
        fullyReadEventId: String?,
        fullyReadUpToTsMs: Int64? = nil,
        timeline: [FfiTimelineItem]
    ) -> String? {
        guard unreadCount > 0 else { return nil }
        let sentTimeline = timeline.filter { $0.sendState == .sent }
        guard !sentTimeline.isEmpty else { return nil }
        if let fullyReadEventId,
           let idx = sentTimeline.firstIndex(where: { $0.id == fullyReadEventId })
        {
            return idx + 1 < sentTimeline.count ? sentTimeline[idx + 1].id : nil
        }
        if let fullyReadUpToTsMs {
            return sentTimeline.first(where: { $0.timestampMs > fullyReadUpToTsMs })?.id
        }
        let count = min(Int(unreadCount), sentTimeline.count)
        let firstUnreadIndex = sentTimeline.count - count
        return sentTimeline[firstUnreadIndex].id
    }

    /// Returns `true` when an outgoing sent message has been read by at least one peer in `room`.
    public static func isOutgoingMessageRead(
        item: FfiTimelineItem,
        room: FfiRoomSummary,
        myActorId: String?
    ) -> Bool {
        guard item.sendState == .sent,
              let myActorId,
              item.senderId == myActorId
        else { return false }
        if let peerReadId = room.peerReadEventId, item.id == peerReadId {
            return true
        }
        if let peerTs = room.peerReadUpToTsMs, item.timestampMs <= peerTs {
            return true
        }
        return false
    }

    /// Computes total unread count across unmuted conversations (0 when signed out).
    public static func computeUnmutedUnreadCount(
        rooms: [FfiRoomSummary],
        isSignedIn: Bool
    ) -> UInt32 {
        guard isSignedIn else { return 0 }
        return rooms.reduce(into: UInt32(0)) { total, room in
            guard !room.isMuted else { return }
            let effectiveUnread: UInt32 = room.unreadCount > 0 ? room.unreadCount : (room.isMarkedUnread ? 1 : 0)
            total = total.addingReportingOverflow(effectiveUnread).partialValue
        }
    }

    /// Formats a macOS Dock badge label (`nil` when 0, `"99+"` when > 99).
    public static func formatDockBadgeLabel(unreadCount: UInt32) -> String? {
        guard unreadCount > 0 else { return nil }
        return unreadCount > 99 ? "99+" : "\(unreadCount)"
    }

    // MARK: - Lifecycle & Authentication

    /// Attempts to restore an existing Keychain session once on app launch and start Sliding Sync.
    /// No-op if already bootstrapped, already signed in, or another auth transition is in progress.
    private static var didSweepOrphanedStagingDirsOnLaunch = false

    public func bootstrap() async {
        if !Self.didSweepOrphanedStagingDirsOnLaunch {
            Self.didSweepOrphanedStagingDirsOnLaunch = true
            Task.detached(priority: .utility) {
                AttachmentFileActions.cleanupOrphanedDeadProcessStagingDirs()
            }
        }
        guard !hasBootstrapped, sessionState == .signedOut, !isAuthenticating else { return }
        hasBootstrapped = true
        authTransitionEpoch &+= 1
        let transitionEpoch = authTransitionEpoch
        let startSessionEpoch = sessionEpoch
        var expectedEpoch = startSessionEpoch
        isAuthenticating = true
        sessionState = .restoring
        errorBanner = nil
        defer {
            if authTransitionEpoch == transitionEpoch {
                isAuthenticating = false
            }
        }

        do {
            if client == nil && !activeProfileOperations.isEmpty {
                try await retireCurrentClient()
                guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                    return
                }
            }
            let client = try ensureClient()
            // Admit the event subscription BEFORE activating the Rust runtime (`restoreSession`)
            // so a subscription admission failure never leaves an authenticated session / outbox
            // running while the UI shows `.signedOut`.
            guard let admitted = try await admitEventSubscription(
                client: client,
                expectedTransitionEpoch: transitionEpoch,
                expectedSessionEpoch: startSessionEpoch
            ) else {
                return
            }
            let restored: Bool
            do {
                restored = try await client.restoreSession()
            } catch {
                admitted.subscription.cancel()
                throw error
            }
            guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                admitted.subscription.cancel()
                if (client as AnyObject) !== (self.client as AnyObject?) {
                    try? await client.shutdown(timeoutMs: retireTimeoutMs)
                }
                return
            }
            if restored {
                sessionEpoch &+= 1
                let restoredEpoch = sessionEpoch
                expectedEpoch = restoredEpoch
                await activateAdmittedSession(
                    client: client,
                    admitted: admitted,
                    expectedTransitionEpoch: transitionEpoch,
                    expectedSessionEpoch: restoredEpoch
                )
            } else {
                admitted.subscription.cancel()
                sessionState = .signedOut
            }
        } catch {
            if authTransitionEpoch == transitionEpoch, sessionEpoch == expectedEpoch {
                sessionState = .signedOut
                errorBanner = describeError(error)
            }
        }
    }

    /// Runs the OAuth 2.0 PKCE sign-in flow via system browser (`ASWebAuthenticationSession`),
    /// exchanges the code, verifies identity via `/account/whoami`, and starts Sliding Sync.
    /// Serialized against `bootstrap()` and concurrent `signIn()` calls via `isAuthenticating`.
    public func signIn(with candidateConfig: AppConnectionConfig? = nil) async {
        guard sessionState == .signedOut, !isAuthenticating else { return }
        authTransitionEpoch &+= 1
        let transitionEpoch = authTransitionEpoch
        let startSessionEpoch = sessionEpoch
        isAuthenticating = true
        signInCancelledByUser = false
        canCancelSignIn = false
        defer {
            if authTransitionEpoch == transitionEpoch {
                canCancelSignIn = false
                isAuthenticating = false
            }
        }

        let activeConfig = candidateConfig ?? connectionConfig
        let previousConfig = connectionConfig
        let switchedServer = activeConfig != connectionConfig
        var switchedToCandidateConfig = false

        sessionState = .signingIn
        errorBanner = nil

        do {
            guard let expectedRedirectURI = URL(string: activeConfig.oauthRedirectURI) else {
                throw OAuthAuthorizerError.malformedCallback("invalid configured redirect URI")
            }
            if switchedServer || (client == nil && !activeProfileOperations.isEmpty) {
                // Wait for any in-flight remote `signOut()` and cleanly retire the previous
                // engine through `shutdown()` BEFORE releasing its single-writer leases or
                // switching `connectionConfig`. Also drains any still-unwinding profile/media
                // tasks left behind after a prior timed-out retirement attempt.
                try await retireCurrentClient()
                guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                    return
                }
                if switchedServer {
                    connectionConfig = activeConfig
                    switchedToCandidateConfig = true
                }
            }
            let client = try ensureClient()
            let request = try await client.beginLogin()
            guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                return
            }
            guard let authorizeURL = URL(string: request.authorizeUrl) else {
                throw OAuthAuthorizerError.malformedCallback("invalid authorize URL from core")
            }
            canCancelSignIn = true
            let callback: OAuthCallbackPayload
            do {
                callback = try await oauthAuthorizer.authorize(
                    authorizeURL: authorizeURL,
                    expectedRedirectURI: expectedRedirectURI,
                    expectedState: request.state
                )
            } catch {
                canCancelSignIn = false
                throw error
            }
            canCancelSignIn = false
            if signInCancelledByUser {
                throw OAuthAuthorizerError.cancelled
            }
            guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                return
            }
            // Admit the event subscription BEFORE `completeLogin` activates the Rust runtime/outbox.
            guard let admitted = try await admitEventSubscription(
                client: client,
                expectedTransitionEpoch: transitionEpoch,
                expectedSessionEpoch: startSessionEpoch
            ) else {
                return
            }
            do {
                try await client.completeLogin(code: callback.code, state: callback.state)
            } catch {
                admitted.subscription.cancel()
                throw error
            }
            guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                admitted.subscription.cancel()
                if (client as AnyObject) !== (self.client as AnyObject?) {
                    try? await client.shutdown(timeoutMs: retireTimeoutMs)
                }
                return
            }
            sessionEpoch &+= 1
            let loginEpoch = sessionEpoch
            if pendingInitialRoomRestore?.homeserverURL != activeConfig.homeserverURL {
                pendingInitialRoomRestore = nil
            }
            onConfigCommitted?(activeConfig)
            await activateAdmittedSession(
                client: client,
                admitted: admitted,
                expectedTransitionEpoch: transitionEpoch,
                expectedSessionEpoch: loginEpoch
            )
        } catch OAuthAuthorizerError.cancelled {
            if authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch {
                if switchedToCandidateConfig {
                    do {
                        try await retireCurrentClient()
                        connectionConfig = previousConfig
                    } catch {
                        // Candidate engine still holds pending login revocations or a sticky
                        // ambiguous warning: keep it active so retries and app quit still run them.
                        errorBanner = describeError(error)
                    }
                }
                sessionState = .signedOut
            }
        } catch {
            if authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch {
                var displayError = describeError(error)
                if switchedToCandidateConfig {
                    do {
                        try await retireCurrentClient()
                        connectionConfig = previousConfig
                    } catch let retireError {
                        // Candidate engine still holds pending login revocations or a sticky
                        // ambiguous warning: keep it active so retries and app quit still run them.
                        displayError = "\(displayError) (\(describeError(retireError)))"
                    }
                }
                sessionState = .signedOut
                errorBanner = displayError
            }
        }
    }

    /// Cancels an active browser OAuth sign-in while waiting for the user to finish in the
    /// system browser. Terminates the active `ASWebAuthenticationSession` so `signIn(with:)`
    /// cleanly runs its cancellation rollback (retiring any switched candidate engine and
    /// restoring the previous server config) before returning to `.signedOut`.
    /// No-op once the browser callback has returned and `completeLogin` is finalizing.
    public func cancelSignIn() {
        guard canCancelSignIn else { return }
        signInCancelledByUser = true
        canCancelSignIn = false
        oauthAuthorizer.cancelActiveSession()
    }

    /// Completes an OAuth callback received via external `onOpenURL` (`io.alkem.messenger:/callback`).
    public func handleIncomingOAuthURL(_ url: URL, expectedState: String) async {
        guard sessionState == .signedOut, !isAuthenticating else { return }
        authTransitionEpoch &+= 1
        let transitionEpoch = authTransitionEpoch
        let startSessionEpoch = sessionEpoch
        isAuthenticating = true
        signInCancelledByUser = false
        canCancelSignIn = false
        defer {
            if authTransitionEpoch == transitionEpoch {
                canCancelSignIn = false
                isAuthenticating = false
            }
        }

        do {
            guard let expectedRedirectURI = URL(string: connectionConfig.oauthRedirectURI) else {
                throw OAuthAuthorizerError.malformedCallback("invalid configured redirect URI")
            }
            let payload = try parseOAuthCallbackURL(
                url,
                expectedRedirectURI: expectedRedirectURI,
                expectedState: expectedState
            )
            if client == nil && !activeProfileOperations.isEmpty {
                try await retireCurrentClient()
                guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                    return
                }
            }
            let client = try ensureClient()
            guard let admitted = try await admitEventSubscription(
                client: client,
                expectedTransitionEpoch: transitionEpoch,
                expectedSessionEpoch: startSessionEpoch
            ) else {
                return
            }
            do {
                try await client.completeLogin(code: payload.code, state: payload.state)
            } catch {
                admitted.subscription.cancel()
                throw error
            }
            guard authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch else {
                admitted.subscription.cancel()
                if (client as AnyObject) !== (self.client as AnyObject?) {
                    try? await client.shutdown(timeoutMs: retireTimeoutMs)
                }
                return
            }
            sessionEpoch &+= 1
            let loginEpoch = sessionEpoch
            onConfigCommitted?(connectionConfig)
            await activateAdmittedSession(
                client: client,
                admitted: admitted,
                expectedTransitionEpoch: transitionEpoch,
                expectedSessionEpoch: loginEpoch
            )
        } catch {
            if authTransitionEpoch == transitionEpoch, sessionEpoch == startSessionEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    /// Performs clean sign-out (Matrix device revocation, push unsubscribe, local Keychain wipe).
    ///
    /// Local UI teardown runs immediately when Rust emits `SessionChanged(false)` (as soon as
    /// local credentials and cache are wiped, before slow remote revocation completes). Once
    /// `client.logout()` finishes, any remaining teardown or remote-revocation warning is strictly
    /// scoped to `logoutEpoch` so a newer `signIn()` started in the meantime is never clobbered.
    /// If local Keychain deletion itself fails (`FfiError.Storage`), stays `.signedIn` and surfaces
    /// the storage error so the user cannot switch servers while old credentials remain stored.
    public func signOut() async {
        let logoutEpoch = sessionEpoch
        draftSaveTask?.cancel()
        typingResetTask?.cancel()
        errorBanner = nil
        // Clear call UI state synchronously and run `callTransport.disconnect()` concurrently so
        // local credential teardown (`client.logout()`) is NEVER blocked on slow/stalled LiveKit
        // media unpublishing or remote `leaveCallAttempt` HTTP requests. Rust
        // `MessengerEngine::logout()` drains `active_calls` and queues remote `leave_call` cleanup
        // asynchronously after wiping local credentials.
        dismissIncomingCall()
        if let current = activeCall {
            callSessionEpoch &+= 1
            activeCall = nil
            showCallStage = false
            resetCallAuxiliaryState()
            activeCallRoomIds.remove(current.roomId)
            callConnectionState = .disconnected
            activeScreenShareSource = nil
            let transport = callTransport
            Task { @MainActor in
                await transport.disconnect()
            }
        } else if callConnectionState != .disconnected {
            callSessionEpoch &+= 1
            showCallStage = false
            showScreenSharePicker = false
            callConnectionState = .disconnected
            activeScreenShareSource = nil
            let transport = callTransport
            Task { @MainActor in
                await transport.disconnect()
            }
        }

        await releaseAllRoomInterestLeases()
        resetSpacesAndWopiState()

        var remoteRevocationWarning: String?
        if let logoutTask = startLogoutTask() {
            signOutTaskEpoch &+= 1
            let myTaskEpoch = signOutTaskEpoch
            activeSignOutTask = logoutTask
            let logoutErr = await logoutTask.value
            if signOutTaskEpoch == myTaskEpoch {
                activeSignOutTask = nil
                let waiters = Array(signOutCompletionWaiters.values)
                signOutCompletionWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume(returning: true)
                }
            }
            if let ffiErr = logoutErr as? FfiError {
                if case .Storage = ffiErr {
                    // Rust `logout()` deletes Keychain credentials FIRST; a storage failure means
                    // local credentials and runtime are still intact. Do NOT pretend sign-out worked.
                    if sessionEpoch == logoutEpoch {
                        errorBanner = "Could not clear local credentials: \(describeError(ffiErr))"
                    }
                    return
                }
                remoteRevocationWarning =
                    "Signed out locally, but remote revocation failed: \(describeError(ffiErr))"
            } else if let logoutErr {
                remoteRevocationWarning =
                    "Signed out locally, but remote revocation failed: \(describeError(logoutErr))"
            }
        }

        // If `SessionChanged(false)` already performed local teardown, `sessionEpoch` advanced to
        // `logoutEpoch &+ 1` and `sessionState == .signedOut`; if a newer `signIn()` ran,
        // `sessionEpoch` advanced further (`>= logoutEpoch &+ 2`) and MUST NOT be touched!
        if sessionEpoch == logoutEpoch {
            performLocalSessionTeardown()
        }
        if let remoteRevocationWarning, sessionState == .signedOut {
            errorBanner = remoteRevocationWarning
        }
    }

    /// Launches `client.logout()` inside a task that explicitly drops its captured client
    /// reference in `defer` BEFORE `await task.value` resumes any waiter (`signOut()` or
    /// `retireCurrentClient()`), so server switching never races a lingering `signOut()` ref.
    private func startLogoutTask() -> Task<Error?, Never>? {
        guard let target = client else { return nil }
        return Task {
            var captured: AlkemioClientProtocol? = target
            defer { captured = nil }
            do {
                try await captured?.logout()
                return nil
            } catch {
                return error
            }
        }
    }

    /// Waits (bounded by `retireTimeoutMs`, without cancelling any in-flight `signOut()`) for
    /// remote sign-out cleanup to finish and then gracefully shuts down the current engine
    /// within the remaining timeout budget before releasing it, so:
    /// 1. A stalled `/logout` never leaves `.signingIn` hung indefinitely,
    /// 2. `signOut()` has dropped its strong reference before ARC frees single-writer leases, and
    /// 3. Any pending sign-out Matrix/push revocations, aborted-login revocations, or sticky
    ///    ambiguous quit warnings are drained (or keep the engine retained on failure).
    private func retireCurrentClient() async throws {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let budgetMs = retireTimeoutMs
        if activeSignOutTask != nil {
            let waiterId = UUID()
            let finished = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                signOutCompletionWaiters[waiterId] = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: budgetMs &* 1_000_000)
                    if let pending = self?.signOutCompletionWaiters.removeValue(forKey: waiterId) {
                        pending.resume(returning: false)
                    }
                }
            }
            if !finished {
                throw FfiError.Network(
                    message: "Timed out waiting for previous sign-out cleanup to finish; try again in a moment"
                )
            }
        }
        if client != nil {
            do {
                if let target = client {
                    let elapsedMs = (DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000
                    let remainingMs = budgetMs > elapsedMs ? (budgetMs - elapsedMs) : 1
                    try await target.shutdown(timeoutMs: remainingMs)
                }
            }
            activeSubscriptionEpoch &+= 1
            eventSubscription?.cancel()
            eventSubscription = nil
            documentEventSubscription?.cancel()
            documentEventSubscription = nil
            for session in openMemoSessions.values {
                session.closeWindowNow()
            }
            openMemoSessions.removeAll()
            activeMobileDocumentId = nil
            for board in openWhiteboardSessions.values {
                board.closeWindowNow()
            }
            openWhiteboardSessions.removeAll()
            activeMobileWhiteboardId = nil
            inflightMediaTasks.removeAll()
            inflightMediaCallerCountByCacheKey.removeAll()
            reactionSendersCacheByEventId.removeAll()
        messageReadersCacheByKey.removeAll()
            for task in inflightUrlPreviewTasks.values {
                task.cancel()
            }
            inflightUrlPreviewTasks.removeAll()
            urlPreviewCache.removeAll()
            client = nil
        }
        // `existing.shutdown(...)` has already signalled Rust cancellation on all in-flight
        // profile reads/saves and avatar hydrations. Wait within the remaining retirement budget
        // (even on a retry where `client` was already cleared by a prior timed-out attempt) for
        // those Swift tasks to unwind and drop their strong `AlkemioClient` references so
        // `EngineDirLock` and `StoreWriterLease` are guaranteed released before opening a new client.
        if !activeProfileOperations.isEmpty {
            let postShutdownElapsedMs = (DispatchTime.now().uptimeNanoseconds &- startNs) / 1_000_000
            let profileRemainingMs =
                budgetMs > postShutdownElapsedMs ? (budgetMs - postShutdownElapsedMs) : 1
            let waiterId = UUID()
            let drained = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                if activeProfileOperations.isEmpty {
                    cont.resume(returning: true)
                    return
                }
                profileCompletionWaiters[waiterId] = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: profileRemainingMs &* 1_000_000)
                    if let pending = self?.profileCompletionWaiters.removeValue(forKey: waiterId) {
                        pending.resume(returning: false)
                    }
                }
            }
            if !drained {
                throw FfiError.Network(
                    message: "Timed out waiting for active profile requests to release previous engine; try again in a moment"
                )
            }
        }
    }

    private func beginProfileOperation() -> UUID {
        let id = UUID()
        activeProfileOperations.insert(id)
        return id
    }

    private func endProfileOperation(_ id: UUID) {
        activeProfileOperations.remove(id)
        if activeProfileOperations.isEmpty && !profileCompletionWaiters.isEmpty {
            let waiters = profileCompletionWaiters.values
            profileCompletionWaiters.removeAll()
            for cont in waiters {
                cont.resume(returning: true)
            }
        }
    }

    /// User choice when graceful termination encounters a Keychain persistence failure.
    public enum TerminationDecision: Sendable, Equatable {
        case retry
        case cancel
        case quitAnyway
    }

    /// Reversible admission-fenced shutdown: flushes pending drafts and drains/persists
    /// rotated OAuth credentials and in-flight login exchanges before stopping Rust workers.
    /// Passes an explicit `timeoutMs` (default 5s) so a stalled OAuth request surfaces a
    /// user prompt (`Retry` / `Cancel` / `Quit Anyway`) rather than hanging macOS quit.
    public func shutdown(timeoutMs: UInt64? = 5_000) async throws {
        flushPendingDraftNow()
        flushAllPendingThreadDraftsNow()
        try await client?.shutdown(timeoutMs: timeoutMs)
        await AttachmentFileActions.cleanupStagedOpenFilesAsync(scopeId: stagingScopeId)
    }

    /// Explicit forced terminal shutdown ("Quit Anyway"): never waits on stalled network
    /// OAuth calls or workers, allowing credential persistence loss.
    public func forceShutdown() async {
        flushPendingDraftNow()
        flushAllPendingThreadDraftsNow()
        await client?.forceShutdown()
        await AttachmentFileActions.cleanupStagedOpenFilesAsync(scopeId: stagingScopeId)
    }

    /// Coordinates macOS deferred termination (`NSApplication.TerminateReply.terminateLater`).
    /// Returns `true` when the app should terminate, or `false` if the user cancelled quit
    /// (leaving the active session, subscription, and workers running intact).
    public func handleTerminationRequest(
        timeoutMs: UInt64? = 5_000,
        promptOnFailure: @MainActor (Error) -> TerminationDecision
    ) async -> Bool {
        while true {
            do {
                try await shutdown(timeoutMs: timeoutMs)
                return true
            } catch {
                errorBanner = describeError(error)
                switch promptOnFailure(error) {
                case .retry:
                    continue
                case .cancel:
                    return false
                case .quitAnyway:
                    await forceShutdown()
                    return true
                }
            }
        }
    }

    private func performLocalSessionTeardown() {
        sessionEpoch &+= 1
        authTransitionEpoch &+= 1
        isAuthenticating = false
        activeSubscriptionEpoch &+= 1
        roomSelectionEpoch &+= 1
        searchRequestEpoch &+= 1
        eventSubscription?.cancel()
        eventSubscription = nil
        documentEventSubscription?.cancel()
        documentEventSubscription = nil
        for session in openMemoSessions.values {
            session.closeWindowNow()
        }
        openMemoSessions.removeAll()
        activeMobileDocumentId = nil
        let openWopiIds = Array(openWopiWindowIds.union(wopiSessionsByDocId.keys))
        for docId in openWopiIds {
            onCloseWopiWindow?(docId)
        }
        let openPdfIds = Array(openPdfWindowIds.union(pdfDocumentsByDocId.keys))
        for docId in openPdfIds {
            onClosePdfWindow?(docId)
        }
        if let capturedClient = self.client {
            Task {
                try? await capturedClient.clearAllRoomInterestSlots()
            }
        }
        resetSpacesAndWopiState()
        for task in inflightMediaTasks.values {
            task.cancel()
        }
        inflightMediaTasks.removeAll()
        inflightMediaCallerCountByCacheKey.removeAll()
        reactionSendersCacheByEventId.removeAll()
        messageReadersCacheByKey.removeAll()
        chatFolders = []
        selectedFolderId = nil
        hasRestoredInitialFolderForSession = false
        badgeSummary = FfiBadgeSummary(unreadChats: 0, unreadMessages: 0, mentions: 0)
        folderEditorTarget = nil
        for task in inflightUrlPreviewTasks.values {
            task.cancel()
        }
        inflightUrlPreviewTasks.removeAll()
        urlPreviewCache.removeAll()
        highlightClearTask?.cancel()
        highlightClearTask = nil
        markedUnreadTaskByRoom.removeAll()
        roomLifetimeEpochByRoom.removeAll()
        roomLifecycleInFlightCountByRoom.removeAll()
        localMarkUnreadInFlightCountByRoom.removeAll()
        inFlightMarkReadTokens.removeAll()
        manualUnreadEpochByRoom.removeAll()
        syncStatus = .disconnected
        sessionState = .signedOut
        rooms = []
        allNonArchivedRooms = []
        allJoinedRoomsById.removeAll()
        hasPrimedNotificationSnapshot = false
        lastRoomNotificationSnapshot.removeAll()
        notificationSessionToken = UUID().uuidString
        publishDockBadgeIfChanged()
        onClearAllNotifications?()
        errorBanner = nil
        let previousScopeId = stagingScopeId
        stagingScopeId = Self.makeStagingScopeId()
        lastTeardownStagingCleanupTask = Task.detached(priority: .utility) {
            await AttachmentFileActions.cleanupStagedOpenFilesAsync(scopeId: previousScopeId)
            AttachmentFileActions.cleanupOrphanedDeadProcessStagingDirs()
        }
        onSelectedRoomChanged?(nil, connectionConfig.homeserverURL)
        pendingInitialRoomRestore = nil
        selectedRoomId = nil
        timeline = []
        timelineWindowLimit = Self.initialTimelineWindow
        historyNextBatch = nil
        isLoadingHistory = false
        prependGenerationByItemId.removeAll()
        scrollToMessageId = nil
        unreadDividerBeforeEventId = nil
        pendingUnreadOpenState = nil
        pendingUnreadOpenAwaitingRealSummary = false
        pendingOpeningRoomId = nil
        newChatActionEpoch &+= 1
        clearUserDirectorySearch()
        pinnedSearchMessage = nil
        threadItems = []
        threadComposerText = ""
        for task in threadDraftSaveTasks.values {
            task.cancel()
        }
        threadDraftSaveTasks.removeAll()
        pendingThreadDraftSaves.removeAll()
        threadDrafts.removeAll()
        threadDraftRevisions.removeAll()
        inFlightThreadAttachmentCounts.removeAll()
        inFlightMainAttachmentCounts.removeAll()
        inFlightMainSuppressedDraftRevByKey.removeAll()
        latestPersistedMainDraftRevByRoomId.removeAll()
        roomLifetimeGenByRoomId.removeAll()
        roomDraftRevisions.removeAll()
        roomMembers = []
        roomMembersByActorId = [:]
        cachedMembersByRoom.removeAll()
        actorPresenceById.removeAll()
        inFlightActorPresenceRefreshIds.removeAll()
        pendingMentionsByScope.removeAll()
        inspectorMode = .none
        lastMarkedThreadReadByKey.removeAll()
        inFlightThreadReadKeys.removeAll()
        composerText = ""
        composerMode = .normal
        clearAllStagedAttachments()
        lightboxMedia = nil
        forwardMessageTarget = nil
        activeMediaTransfers.removeAll()
        downloadTransferIdByCacheKey.removeAll()
        searchResults = nil
        isSearching = false
        activeCallRoomIds = []
        if activeCall != nil || callConnectionState != .disconnected {
            callSessionEpoch &+= 1
            activeCall = nil
            showCallStage = false
            resetCallAuxiliaryState()
            showScreenSharePicker = false
            callConnectionState = .disconnected
            callParticipants = []
            isCallMicEnabled = false
            isCallCameraEnabled = false
            activeScreenShareSource = nil
            let transport = callTransport
            Task { @MainActor in
                await transport.disconnect()
            }
        }
        incomingCallExpiryTask?.cancel()
        incomingCallExpiryTask = nil
        incomingCall = nil
        bannedMembers = []
        isLoadingBannedMembers = false
        isMutatingRoomInfo = false
        cachedMediaPaths = [:]
        timelineMemoryCache.removeAll()
        timelineMemoryCacheOrder.removeAll()
        myProfile = nil
        inspectedProfile = nil
        inspectorDirectPeerProfileTask?.cancel()
        inspectorDirectPeerProfileTask = nil
        inFlightInspectorDirectPeerTarget = nil
        inspectorDirectPeerProfile = nil
        inspectorDirectPeerProfileRoomId = nil
        isLoadingInspectorDirectPeerProfile = false
        inspectorDirectPeerProfileCache = [:]
        inspectorDirectPeerProfileRequestEpoch &+= 1
        showAlkemioNotificationsFeed = false
        selectedNotificationId = nil
        activityFilter = .all
        cancelNotificationDwellTimer()
        alkemioNotifications = []
        alkemioNotificationsUnreadCount = 0
        alkemioNotificationsEndCursor = nil
        alkemioNotificationsHasMore = false
        isLoadingAlkemioNotifications = false
        alkemioNotificationsError = nil
        alkemioNotificationsRequestEpoch &+= 1
        topReactionEmojis = ["👍", "❤️", "😂", "🎉", "👀", "🔥"]
        isWritingAppPreferences = false
        pendingAppPreferencesWrite = nil
        appPreferencesWriteEpoch &+= 1
        isUploadingMyAvatar = false
        accountPrivacySettings = nil
        lastCommittedAccountPrivacy = nil
        isLoadingAccountPrivacySettings = false
        isSavingAccountPrivacySettings = false
        accountPrivacyError = nil
        isWritingAccountPrivacy = false
        pendingAccountPrivacyWrite = nil
        accountPrivacyWriteEpoch &+= 1
        sharedContentTab = .media
        sharedContentCounts = FfiSharedContentCounts(mediaCount: 0, filesCount: 0, linksCount: 0)
        sharedContentItems = []
        sharedContentHasMore = false
        isLoadingSharedContent = false
        isLoadingProfile = false
        isSavingProfile = false
        profileError = nil
        showActorProfileSheet = false
        profileRequestEpoch &+= 1
        myProfileEpoch &+= 1
        profileSaveEpoch &+= 1
        profileSaveCompletedEpoch &+= 1
    }

    // MARK: - Core Event Handling

    public func handleCoreEvent(_ event: FfiCoreEvent, fromSubscriptionEpoch: UInt64? = nil) {
        if let fromSubscriptionEpoch, fromSubscriptionEpoch != activeSubscriptionEpoch {
            return
        }
        switch event {
        case .sessionChanged(let authenticated):
            // Hide cached conversations and tear down local UI immediately as soon as Rust
            // clears local session state (even if remote revocation is still running).
            if !authenticated && sessionState == .signedIn {
                performLocalSessionTeardown()
            }
        case .syncStatusChanged(let status):
            syncStatus = status
        case .roomsUpdated:
            messageReadersCacheByKey.removeAll()
            refreshCachedRooms()
        case .presenceUpdated:
            refreshCachedActorPresence()
            refreshCachedRooms(reconcileActiveRoomReadState: false)
        case .chatFoldersChanged:
            refreshChatFolders()
            refreshCachedRooms()
        case .appPreferencesChanged(let preferences):
            applyLoadedAppPreferences(preferences, fromRemoteEvent: true)
        case .timelineUpdated(let roomId):
            messageReadersCacheByKey = messageReadersCacheByKey.filter { !$0.key.hasPrefix("\(roomId)#") }
            invalidateReactionSendersCache(forRoom: roomId)
            if roomId == selectedRoomId {
                refreshCachedTimeline(for: roomId)
                if case .thread(let rootId) = inspectorMode {
                    refreshCachedThread(roomId: roomId, rootId: rootId)
                } else if inspectorMode == .roomInfo {
                    refreshSharedContentCounts(for: roomId)
                } else if inspectorMode == .sharedMedia {
                    refreshSharedContentCounts(for: roomId)
                    mergeNewestSharedContentPage(for: roomId, kind: sharedContentTab)
                }
            } else {
                invalidateTimelineMemoryCache(forRoomId: roomId)
            }
            if activeCall?.roomId == roomId {
                refreshCallRoomTimeline(for: roomId, countUnreadDelta: !isCallChatActuallyOnScreen)
            }
            if spaceDiscussion?.roomId == roomId
                || wopiDiscussionsByDocId.values.contains(where: { $0.roomId == roomId })
                || pdfDiscussionsByDocId.values.contains(where: { $0.roomId == roomId })
            {
                refreshSpaceDiscussionTimeline(for: roomId)
            }
            refreshCachedRooms()
        case .outboxUpdated(let roomId):
            if roomId == selectedRoomId {
                refreshCachedTimeline(for: roomId)
                if case .thread(let rootId) = inspectorMode {
                    refreshCachedThread(roomId: roomId, rootId: rootId)
                } else if inspectorMode == .roomInfo {
                    refreshSharedContentCounts(for: roomId)
                } else if inspectorMode == .sharedMedia {
                    refreshSharedContentCounts(for: roomId)
                    mergeNewestSharedContentPage(for: roomId, kind: sharedContentTab)
                }
            } else {
                invalidateTimelineMemoryCache(forRoomId: roomId)
            }
            if activeCall?.roomId == roomId {
                refreshCallRoomTimeline(for: roomId, countUnreadDelta: false)
            }
            if spaceDiscussion?.roomId == roomId
                || wopiDiscussionsByDocId.values.contains(where: { $0.roomId == roomId })
                || pdfDiscussionsByDocId.values.contains(where: { $0.roomId == roomId })
            {
                refreshSpaceDiscussionTimeline(for: roomId)
            }
        case .callStateChanged(let roomId, let active):
            if active {
                activeCallRoomIds.insert(roomId)
            } else {
                activeCallRoomIds.remove(roomId)
                if incomingCall?.roomId == roomId {
                    incomingCall = nil
                }
            }
        case .incomingCall(
            let roomId,
            let callerId,
            let callerName,
            let callId,
            let isVideo,
            let eventId,
            let timestampMs,
            let expiresAtMs,
            let memberEventId
        ):
            // Ignore self-originated rings, already-expired rings, or rings for a call we are already in.
            guard callerId != myActorId else { return }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
            guard nowMs < expiresAtMs else { return }
            if activeCall?.roomId == roomId && activeCall?.callId == callId {
                return
            }
            if allJoinedRoomsById[roomId] == nil, let client {
                refreshUnfilteredJoinedRooms(client: client)
            }
            let knownRoom = allJoinedRoomsById[roomId]
                ?? allNonArchivedRooms.first(where: { $0.id == roomId })
                ?? rooms.first(where: { $0.id == roomId })
            guard let knownRoom else { return }
            let roomTitle = knownRoom.title
            let resolvedCaller = (callerName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty)
                ?? displayName(for: callerId)
            let ring = IncomingCallRing(
                roomId: roomId,
                roomTitle: roomTitle,
                callerId: callerId,
                callerName: resolvedCaller,
                callId: callId,
                eventId: eventId,
                memberEventId: memberEventId,
                isVideo: isVideo,
                timestampMs: timestampMs,
                expiresAtMs: expiresAtMs
            )
            // Drop stale rings if the ring's membership/call is no longer active in that room.
            guard Self.isIncomingCallActive(ring, in: knownRoom) else {
                return
            }
            incomingCall = ring
            scheduleIncomingCallExpiry(for: ring)
        case .callDeclined(let roomId, let declinerId, let notificationEventId, let callId):
            if let ring = incomingCall, ring.roomId == roomId {
                let matchesTarget: Bool
                if let notificationEventId {
                    matchesTarget = (ring.eventId == notificationEventId)
                } else {
                    matchesTarget = (ring.callId == callId)
                }
                let room = rooms.first(where: { $0.id == roomId })
                    ?? allNonArchivedRooms.first(where: { $0.id == roomId })
                // Dismiss my incoming ring ONLY if:
                // 1) I declined on another device (`declinerId == myActorId`), OR
                // 2) the caller cancelled (`declinerId == ring.callerId`), OR
                // 3) it's a 1:1 Direct chat (`room?.kind == .direct`).
                // In a Group chat, another invitee's decline MUST NOT dismiss my ring.
                let shouldDismissForDecliner =
                    (myActorId != nil && declinerId == myActorId)
                    || declinerId == ring.callerId
                    || room?.kind == .direct
                if matchesTarget && shouldDismissForDecliner {
                    dismissIncomingCall()
                }
            }
        case .mediaTransferProgress(
            let transferId,
            let roomId,
            let mxcUri,
            let isUpload,
            let bytesTransferred,
            let totalBytes,
            let done
        ):
            if done {
                activeMediaTransfers.removeValue(forKey: transferId)
            } else {
                activeMediaTransfers[transferId] = MediaTransferProgress(
                    transferId: transferId,
                    roomId: roomId,
                    mxcUri: mxcUri,
                    isUpload: isUpload,
                    bytesTransferred: bytesTransferred,
                    totalBytes: totalBytes
                )
            }
        case .error(let message):
            errorBanner = UserFacingError.sanitizeBannerMessage(message)
        }
    }

    // MARK: - Navigation & Instant Local Projections

    public func selectFilter(_ filter: ChatFilterTab) {
        selectedFolderId = nil
        selectedFilter = filter
        refreshCachedRooms()
    }

    private static let lastSelectedFolderIdKeyPrefix = "alkemio.clarity.lastSelectedFolderId."
    private var hasRestoredInitialFolderForSession: Bool = false

    private func lastSelectedFolderDefaultsKey() -> String {
        let host = connectionConfig.homeserverURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return Self.lastSelectedFolderIdKeyPrefix + (host.isEmpty ? "default" : host)
    }

    public func persistLastSelectedFolderId(
        _ folderId: String,
        to defaults: UserDefaults = .standard
    ) {
        defaults.set(folderId, forKey: lastSelectedFolderDefaultsKey())
    }

    @discardableResult
    public func restoreLastSelectedFolderIfNeeded(
        from defaults: UserDefaults = .standard
    ) -> Bool {
        guard !hasRestoredInitialFolderForSession, !chatFolders.isEmpty else { return false }
        hasRestoredInitialFolderForSession = true
        guard let savedId = defaults.string(forKey: lastSelectedFolderDefaultsKey()),
              !savedId.isEmpty,
              let matched = chatFolders.first(where: { $0.folder.id == savedId && !$0.folder.isHidden })
        else {
            selectedFolderId = nil
            selectedFilter = .all
            return false
        }
        applyFolderSelection(matched, persist: false)
        return true
    }

    private func applyFolderSelection(_ summary: FfiChatFolderSummary, persist: Bool) {
        switch summary.folder.kind {
        case .all:
            selectedFolderId = nil
            selectedFilter = .all
        case .unread:
            selectedFolderId = nil
            selectedFilter = .unread
        case .people:
            selectedFolderId = nil
            selectedFilter = .direct
        case .groups:
            selectedFolderId = nil
            selectedFilter = .groups
        case .custom:
            selectedFolderId = summary.folder.id
        }
        if persist {
            hasRestoredInitialFolderForSession = true
            persistLastSelectedFolderId(summary.folder.id)
        }
        refreshCachedRooms()
    }

    public func selectFolder(_ summary: FfiChatFolderSummary) {
        applyFolderSelection(summary, persist: true)
    }

    /// Returns true if `summary` is the currently active folder chip in the sidebar `FolderStrip`.
    public func isFolderSelected(_ summary: FfiChatFolderSummary) -> Bool {
        switch summary.folder.kind {
        case .all: return selectedFolderId == nil && selectedFilter == .all
        case .unread: return selectedFolderId == nil && selectedFilter == .unread
        case .people: return selectedFolderId == nil && selectedFilter == .direct
        case .groups: return selectedFolderId == nil && selectedFilter == .groups
        case .custom: return selectedFolderId == summary.folder.id
        }
    }

    public var visibleChatFolders: [FfiChatFolderSummary] {
        let builtInTieBreaker: [FfiChatFolderKind: Int] = [
            .all: 0,
            .unread: 1,
            .people: 2,
            .groups: 3,
            .custom: 4,
        ]
        return chatFolders
            .filter { !$0.folder.isHidden }
            .sorted { lhs, rhs in
                if lhs.folder.position != rhs.folder.position {
                    return lhs.folder.position < rhs.folder.position
                }
                let lo = builtInTieBreaker[lhs.folder.kind] ?? 4
                let ro = builtInTieBreaker[rhs.folder.kind] ?? 4
                if lo != ro { return lo < ro }
                return lhs.folder.id < rhs.folder.id
            }
    }

    public var activeFolderChipId: String {
        if let customId = selectedFolderId {
            return customId
        }
        if let matched = visibleChatFolders.first(where: { isFolderSelected($0) }) {
            return matched.folder.id
        }
        return selectedFilter.rawValue
    }

    /// Selects the 0-based visible folder chip (used for `⌘1`–`⌘9` keyboard shortcuts).
    public func selectVisibleFolder(at index: Int) {
        let visible = visibleChatFolders
        guard visible.indices.contains(index) else { return }
        selectFolder(visible[index])
    }

    /// Cycles to the next/previous visible folder (`⌃Tab` / `⌃⇧Tab`).
    public func cycleVisibleFolder(forward: Bool = true) {
        let visible = visibleChatFolders
        guard !visible.isEmpty else { return }
        let currentIndex = visible.firstIndex(where: { isFolderSelected($0) }) ?? 0
        let nextIndex = forward
            ? (currentIndex + 1) % visible.count
            : (currentIndex - 1 + visible.count) % visible.count
        selectFolder(visible[nextIndex])
    }

    public func refreshChatFolders() {
        guard let client else { return }
        if let folders = try? client.listChatFolders() {
            chatFolders = folders
            _ = restoreLastSelectedFolderIfNeeded()
            if let activeCustom = selectedFolderId,
               !folders.contains(where: { $0.folder.id == activeCustom && !$0.folder.isHidden })
            {
                selectedFolderId = nil
                selectedFilter = .all
            }
        }
        if let summary = try? client.badgeSummary() {
            badgeSummary = summary
            publishDockBadgeIfChanged()
        }
    }

    @discardableResult
    public func createChatFolder(
        title: String,
        iconEmoji: String?,
        roomUuids: [String]
    ) async -> FfiChatFolder? {
        guard let client else { return nil }
        let capturedEpoch = sessionEpoch
        do {
            let created = try await client.createChatFolder(
                title: title,
                iconEmoji: iconEmoji,
                roomUuids: roomUuids
            )
            guard sessionEpoch == capturedEpoch else { return nil }
            refreshChatFolders()
            refreshCachedRooms()
            return created
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
            return nil
        }
    }

    @discardableResult
    public func updateChatFolder(
        folderId: String,
        title: String?,
        iconEmoji: String?,
        clearIcon: Bool = false,
        isHidden: Bool? = nil,
        showsUnreadCount: Bool? = nil
    ) async -> FfiChatFolder? {
        guard let client else { return nil }
        let capturedEpoch = sessionEpoch
        do {
            let updated = try await client.updateChatFolder(
                folderId: folderId,
                title: title,
                iconEmoji: iconEmoji,
                clearIcon: clearIcon,
                isHidden: isHidden,
                showsUnreadCount: showsUnreadCount
            )
            guard sessionEpoch == capturedEpoch else { return nil }
            refreshChatFolders()
            refreshCachedRooms()
            return updated
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
            return nil
        }
    }

    public func deleteChatFolder(folderId: String) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            try await client.deleteChatFolder(folderId: folderId)
            guard sessionEpoch == capturedEpoch else { return }
            if selectedFolderId == folderId {
                selectedFolderId = nil
                selectedFilter = .all
            }
            refreshChatFolders()
            refreshCachedRooms()
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    public func reorderChatFolders(orderedFolderIds: [String]) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            try await client.reorderChatFolders(orderedFolderIds: orderedFolderIds)
            guard sessionEpoch == capturedEpoch else { return }
            refreshChatFolders()
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    public func setChatFolderMembership(folderId: String, roomUuid: String, isMember: Bool) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            try await client.setChatFolderMembership(
                folderId: folderId,
                roomUuid: roomUuid,
                isMember: isMember
            )
            guard sessionEpoch == capturedEpoch else { return }
            refreshChatFolders()
            refreshCachedRooms()
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    public func markFolderRead(folderId: String) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            _ = try await client.markFolderRead(folderId: folderId)
            guard sessionEpoch == capturedEpoch else { return }
            refreshChatFolders()
            refreshCachedRooms()
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    public func syncChatFoldersFromServer() async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        if (try? await client.syncChatFoldersFromServer()) == true, sessionEpoch == capturedEpoch {
            refreshChatFolders()
            refreshCachedRooms()
        }
    }

    /// Queries the Rust Quick Switcher (`⌘K`) ranking BOTH matching chats and folders.
    public func quickSwitcherSearch(query: String, limit: UInt32 = 20) -> [FfiQuickSwitcherItem] {
        if let client, let items = try? client.quickSwitcherSearch(query: query, limit: limit) {
            return items
        }
        // Fallback for unit-test / preview stores without a live client
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let roomItems: [FfiQuickSwitcherItem] = rooms
            .filter { q.isEmpty || $0.title.lowercased().contains(q) }
            .prefix(Int(limit))
            .map { room in
                FfiQuickSwitcherItem(
                    kind: .chat,
                    id: room.id,
                    title: room.title,
                    subtitle: room.lastMessagePreview,
                    avatarMxc: roomAvatarMxc(for: room),
                    avatarMonogram: room.avatarMonogram,
                    avatarColorIndex: room.avatarColorIndex,
                    iconEmoji: nil,
                    unreadCount: room.unreadCount,
                    isMuted: room.isMuted,
                    matchScore: 100
                )
            }
        let folderItems: [FfiQuickSwitcherItem] = chatFolders
            .filter { summary in
                let label = summary.folder.title ?? ""
                return q.isEmpty || label.lowercased().contains(q)
            }
            .prefix(6)
            .map { summary in
                FfiQuickSwitcherItem(
                    kind: .folder,
                    id: summary.folder.id,
                    title: summary.folder.title ?? "",
                    subtitle: "\(summary.chatCount) chats",
                    avatarMxc: nil,
                    avatarMonogram: "",
                    avatarColorIndex: 0,
                    iconEmoji: summary.folder.iconEmoji,
                    unreadCount: summary.unreadChatCount,
                    isMuted: false,
                    matchScore: 80
                )
            }
        return roomItems + folderItems
    }

    public func setPresence(_ presence: FfiPresenceState, statusMsg: String? = nil) async {
        guard let client else { return }
        _ = try? await client.setPresence(presence: presence, statusMsg: statusMsg)
    }

    /// Returns the latest known MSC4559 presence for `actorId`, if cached.
    public func presence(for actorId: String?) -> FfiPresenceState? {
        guard let actorId, !actorId.isEmpty else { return nil }
        return actorPresenceById[actorId.lowercased()] ?? actorPresenceById[actorId]
    }

    /// Resolves peer presence for a human 1:1 DM room (`nil` for groups, AI virtual contributors,
    /// and unresolved cold-start peers — never falls back to `.offline`).
    public func resolvedPeerPresence(for room: FfiRoomSummary) -> FfiPresenceState? {
        guard room.kind == .direct, !room.isVirtualContributor else { return nil }
        if let cached = presence(for: room.directPeerId) {
            return cached
        }
        return room.peerPresence
    }

    /// Resolves presence for a group timeline message sender (`nil` for virtual contributors
    /// or actors not present in Rust's authoritative `cachedActorPresence` map).
    public func resolvedGroupSenderPresence(for item: FfiTimelineItem) -> FfiPresenceState? {
        guard !item.senderIsVirtualContributor else { return nil }
        return presence(for: item.senderId)
    }

    /// Resolves presence for a group member row (`nil` for virtual contributors or actors
    /// not present in Rust's authoritative `cachedActorPresence` map).
    public func resolvedGroupMemberPresence(for member: FfiRoomMember) -> FfiPresenceState? {
        guard !member.isVirtualContributor else { return nil }
        return presence(for: member.actorId)
    }

    /// Hydrates `actorPresenceById` from Rust's cached MSC4559 presence table and immediately
    /// updates open `roomMembers` / `cachedMembersByRoom` in place without re-calling `listMembers`.
    /// Only updates members that have a known entry in `actorPresenceById` so an already-`.online`
    /// member from `listMembers` is never clobbered to `.offline`.
    public func refreshCachedActorPresence() {
        guard let client else { return }
        guard let entries = try? client.cachedActorPresence() else { return }
        var updated: [String: FfiPresenceState] = [:]
        updated.reserveCapacity(entries.count)
        for entry in entries {
            updated[entry.actorId.lowercased()] = entry.presence
        }
        actorPresenceById = updated
        applyActorPresenceToLoadedMembers(updated)
    }

    /// Best-effort single-actor presence fetch via `GET /_matrix/client/v3/presence/{userId}/status`,
    /// coalesced per actor ID so concurrent inspector/profile opens never fire duplicate requests.
    public func refreshActorPresence(actorId: String) async {
        guard let client, !actorId.isEmpty else { return }
        let key = actorId.lowercased()
        guard !inFlightActorPresenceRefreshIds.contains(key) else { return }
        inFlightActorPresenceRefreshIds.insert(key)
        let capturedEpoch = sessionEpoch
        defer {
            if sessionEpoch == capturedEpoch {
                inFlightActorPresenceRefreshIds.remove(key)
            }
        }
        guard let fetched = try? await client.refreshActorPresence(actorUuid: actorId),
              sessionEpoch == capturedEpoch
        else { return }
        actorPresenceById[key] = fetched
        applyActorPresenceToLoadedMembers([key: fetched])
    }

    private func applyActorPresenceToLoadedMembers(_ presenceMap: [String: FfiPresenceState]) {
        guard !presenceMap.isEmpty else { return }
        if !roomMembers.isEmpty {
            var changed = false
            let nextMembers = roomMembers.map { member -> FfiRoomMember in
                guard !member.isVirtualContributor,
                      let nextPresence = presenceMap[member.actorId.lowercased()],
                      nextPresence != member.presence
                else { return member }
                changed = true
                return FfiRoomMember(
                    actorId: member.actorId,
                    matrixUserId: member.matrixUserId,
                    displayName: member.displayName,
                    avatarMxc: member.avatarMxc,
                    avatarMonogram: member.avatarMonogram,
                    avatarColorIndex: member.avatarColorIndex,
                    role: member.role,
                    presence: nextPresence,
                    isVirtualContributor: member.isVirtualContributor
                )
            }
            if changed {
                roomMembers = nextMembers
                roomMembersByActorId = Dictionary(
                    nextMembers.map { ($0.actorId, $0) },
                    uniquingKeysWith: { _, latest in latest }
                )
            }
        }
        if !cachedMembersByRoom.isEmpty {
            for (roomId, members) in cachedMembersByRoom {
                var changed = false
                let nextMembers = members.map { member -> FfiRoomMember in
                    guard !member.isVirtualContributor,
                          let nextPresence = presenceMap[member.actorId.lowercased()],
                          nextPresence != member.presence
                    else { return member }
                    changed = true
                    return FfiRoomMember(
                        actorId: member.actorId,
                        matrixUserId: member.matrixUserId,
                        displayName: member.displayName,
                        avatarMxc: member.avatarMxc,
                        avatarMonogram: member.avatarMonogram,
                        avatarColorIndex: member.avatarColorIndex,
                        role: member.role,
                        presence: nextPresence,
                        isVirtualContributor: member.isVirtualContributor
                    )
                }
                if changed {
                    cachedMembersByRoom[roomId] = nextMembers
                }
            }
        }
    }

    public func refreshCachedRooms() {
        refreshCachedRooms(reconcileActiveRoomReadState: true)
    }

    private func restorePendingInitialSelectedRoomIfAvailable() {
        guard sessionState == .signedIn,
              selectedRoomId == nil,
              let pending = pendingInitialRoomRestore
        else {
            return
        }
        guard pending.homeserverURL == connectionConfig.homeserverURL else {
            pendingInitialRoomRestore = nil
            return
        }
        guard allJoinedRoomsById[pending.roomId] != nil else {
            return
        }
        pendingInitialRoomRestore = nil
        selectRoom(pending.roomId, switchToChats: false)
    }

    private func refreshCachedRooms(reconcileActiveRoomReadState: Bool) {
        guard let client else { return }
        do {
            let loaded = try client.cachedConversations(
                filter: activeFfiFilter,
                includeArchived: showArchivedRooms
            ).map(sanitizingInFlightMainDraft)
            rooms = loaded
            if let summary = try? client.badgeSummary() {
                badgeSummary = summary
            }
            if let folders = try? client.listChatFolders() {
                chatFolders = folders
            }
            let joinedAll = try? client.cachedConversations(
                filter: .all,
                includeArchived: true
            ).map(sanitizingInFlightMainDraft)

            let didLoadAllNonArchived: Bool
            if activeFfiFilter == .all && !showArchivedRooms {
                allNonArchivedRooms = loaded
                didLoadAllNonArchived = true
            } else if let unfilteredNonArchived = try? client.cachedConversations(
                filter: .all,
                includeArchived: false
            ).map(sanitizingInFlightMainDraft) {
                allNonArchivedRooms = unfilteredNonArchived
                didLoadAllNonArchived = true
            } else if let joinedAll {
                // `includeArchived: false` failed, but `includeArchived: true` succeeded:
                // derive the authoritative non-archived list directly from `joinedAll` so
                // newly archived or departed rooms never leave stale summaries behind.
                allNonArchivedRooms = joinedAll.filter { !$0.isArchived }
                didLoadAllNonArchived = true
            } else {
                // Both unfiltered cache reads failed under a narrowed filter or archive view:
                // preserve previously known non-archived rooms, evict any room explicitly
                // confirmed archived in `loaded`, and update matching non-archived entries
                // from `loaded` in-place so the Dock badge never undercounts or retains
                // newly archived rooms.
                let confirmedArchivedIds = Set(loaded.filter(\.isArchived).map(\.id))
                var mergedById = Dictionary(uniqueKeysWithValues: allNonArchivedRooms.map { ($0.id, $0) })
                for archivedId in confirmedArchivedIds {
                    mergedById.removeValue(forKey: archivedId)
                }
                for room in loaded where !room.isArchived {
                    mergedById[room.id] = room
                }
                var mergedOrder: [FfiRoomSummary] = []
                var seen: Set<String> = []
                for room in allNonArchivedRooms {
                    if let updated = mergedById[room.id], seen.insert(room.id).inserted {
                        mergedOrder.append(updated)
                    }
                }
                for room in loaded where !room.isArchived && seen.insert(room.id).inserted {
                    mergedOrder.append(room)
                }
                allNonArchivedRooms = mergedOrder
                didLoadAllNonArchived = false
            }

            if let joinedAll {
                let nextJoinedById = Dictionary(uniqueKeysWithValues: joinedAll.map { ($0.id, $0) })
                reconcileJoinedRoomsSnapshot(nextJoinedById, authoritative: true)
            } else {
                // Archive-inclusive cache read failed: merge newly fetched summaries into
                // existing `allJoinedRoomsById` without removing any existing entry and skip
                // departure reconciliation completely (covering freshly archived rooms as well
                // as cases where both unfiltered reads fail).
                var mergedJoinedById = allJoinedRoomsById
                for room in allNonArchivedRooms {
                    mergedJoinedById[room.id] = room
                }
                for room in loaded {
                    mergedJoinedById[room.id] = room
                }
                reconcileJoinedRoomsSnapshot(mergedJoinedById, authoritative: false)
            }
            restorePendingInitialSelectedRoomIfAvailable()
            processRoomNotificationsAndBadge(
                for: allNonArchivedRooms,
                authoritative: didLoadAllNonArchived
            )
            if reconcileActiveRoomReadState || pendingUnreadOpenAwaitingRealSummary {
                reconcileActiveRoomReadStateFromRoomsSnapshot()
            }
            if let ring = incomingCall {
                if let ringRoom = allJoinedRoomsById[ring.roomId] {
                    if !Self.isIncomingCallActive(ring, in: ringRoom) {
                        dismissIncomingCall()
                    }
                } else {
                    // Room was departed or removed from joined rooms — dismiss ring immediately.
                    dismissIncomingCall()
                }
            }
        } catch {
            errorBanner = describeError(error)
        }
    }

    private func reconcileJoinedRoomsSnapshot(
        _ nextJoinedById: [String: FfiRoomSummary],
        authoritative: Bool
    ) {
        let previousJoinedById = allJoinedRoomsById
        allJoinedRoomsById = nextJoinedById
        for room in nextJoinedById.values where room.isMarkedUnread && previousJoinedById[room.id]?.isMarkedUnread != true {
            if (localMarkUnreadInFlightCountByRoom[room.id] ?? 0) == 0 {
                bumpManualUnreadEpoch(for: room.id)
            }
        }
        guard authoritative else { return }
        for departedId in previousJoinedById.keys where nextJoinedById[departedId] == nil {
            bumpRoomLifetimeEpoch(for: departedId)
            evictThreadDrafts(forRoomId: departedId)
            if selectedRoomId == departedId && pendingOpeningRoomId != departedId {
                clearSelectedRoomState()
            }
        }
    }

    /// Optional test / Visual QA override for `messageReaders(for:)`.
    public var messageReadersOverride: [String: [FfiMessageReader]] = [:]
    private var messageReadersCacheByKey: [String: [FfiMessageReader]] = [:]

    /// Synchronously reads local SQLite read receipts (`< 0.2ms`, zero network calls) for an
    /// outgoing sent message, cached in memory per `(roomId, messageId)` and invalidated on
    /// `RoomsUpdated`, `TimelineUpdated`, and session teardown.
    public func messageReaders(for item: FfiTimelineItem) -> [FfiMessageReader] {
        guard !item.isRedacted,
              item.sendState == .sent,
              let me = myActorId,
              item.senderId == me
        else {
            return []
        }
        if let override = messageReadersOverride[item.id] {
            return override
        }
        let cacheKey = "\(item.roomId)#\(item.id)"
        if let cached = messageReadersCacheByKey[cacheKey] {
            return cached
        }
        guard sessionState == .signedIn, let client else { return [] }
        let loaded = (try? client.listMessageReaders(roomUuid: item.roomId, messageUuid: item.id)) ?? []
        messageReadersCacheByKey[cacheKey] = loaded
        return loaded
    }

    /// Deselects the active room (e.g. popping back to the chat list on compact iPhone),
    /// flushing any pending main + thread drafts and resetting room-scoped state and epochs cleanly.
    public func deselectRoom() {
        flushPendingDraftNow()
        flushPendingThreadDraftNow()
        searchRequestEpoch &+= 1
        clearSelectedRoomState()
    }

    /// Clears the active room selection along with all room-scoped inspector, thread,
    /// composer, and member state so no stale panel lingers beside `"Select a chat"`.
    private func clearSelectedRoomState() {
        selectedRoomId = nil
        pendingOpeningRoomId = nil
        pendingUnreadOpenAwaitingRealSummary = false
        roomSelectionEpoch &+= 1
        timeline = []
        unreadDividerBeforeEventId = nil
        pendingUnreadOpenState = nil
        inspectorMode = .none
        lastMarkedThreadReadByKey.removeAll()
        inFlightThreadReadKeys.removeAll()
        threadItems = []
        threadComposerText = ""
        composerText = ""
        composerMode = .normal
        roomMembers = []
        roomMembersByActorId = [:]
        bannedMembers = []
        pinnedSearchMessage = nil
    }

    private func refreshUnfilteredJoinedRooms(client: AlkemioClientProtocol) {
        if let joinedAll = try? client.cachedConversations(
            filter: .all,
            includeArchived: true
        ).map(sanitizingInFlightMainDraft) {
            let nextById = Dictionary(uniqueKeysWithValues: joinedAll.map { ($0.id, $0) })
            reconcileJoinedRoomsSnapshot(nextById, authoritative: true)
            reconcileActiveRoomReadStateFromRoomsSnapshot()
        }
    }

    /// Clears the active room's unread divider and delivered notifications when background
    /// sync or deferred pending-receipt reconciliation brings `unreadCount` to 0 without
    /// requiring a second `markRead` call.
    /// When the active room was opened before its summary arrived from Sliding Sync, this also
    /// completes initial unread-divider hydration and launches room history/member hydration.
    private func reconcileActiveRoomReadStateFromRoomsSnapshot() {
        guard let roomId = selectedRoomId,
              let room = selectedRoom
        else { return }
        if pendingOpeningRoomId == roomId {
            pendingOpeningRoomId = nil
        }
        let realSummaryArrived = pendingUnreadOpenAwaitingRealSummary
        guard realSummaryArrived
                || unreadDividerBeforeEventId != nil
                || (pendingUnreadOpenState?.unreadCount ?? 0) > 0
        else { return }
        if realSummaryArrived {
            pendingUnreadOpenAwaitingRealSummary = false
            if sessionState == .signedIn {
                onSelectedRoomChanged?(roomId, connectionConfig.homeserverURL)
            }
            pendingUnreadOpenState = (
                unreadCount: room.unreadCount,
                fullyReadEventId: room.fullyReadEventId,
                fullyReadUpToTsMs: room.fullyReadUpToTsMs
            )
            composerText = shouldSuppressMainDraft(forRoomId: roomId) ? "" : (room.draftText ?? "")
            refreshCachedTimeline(for: roomId)
            reconcileActiveRoomReadState(
                roomId: roomId,
                room: room,
                fallbackFullyReadId: nil
            )
            launchRoomHydrationTasks(
                roomId: roomId,
                room: room,
                capturedEpoch: sessionEpoch,
                capturedSelection: roomSelectionEpoch
            )
            return
        }
        reconcileActiveRoomReadState(
            roomId: roomId,
            room: room,
            fallbackFullyReadId: nil
        )
    }

    private func reconcileActiveRoomReadState(
        roomId: String,
        room: FfiRoomSummary?,
        fallbackFullyReadId: String?
    ) {
        let latestUnreadCount = room?.unreadCount ?? 0
        if latestUnreadCount == 0 {
            unreadDividerBeforeEventId = nil
            pendingUnreadOpenState = nil
            if !(room?.isMarkedUnread ?? false) {
                onRoomMarkedRead?(roomId)
            }
            return
        }

        let prevMarker = pendingUnreadOpenState?.fullyReadEventId
        let prevTsMs = pendingUnreadOpenState?.fullyReadUpToTsMs
        let roomMarker = room?.fullyReadEventId
        let effectiveTsMs = room?.fullyReadUpToTsMs ?? prevTsMs

        // When `fullyReadUpToTsMs` is not yet known (e.g. an unhydrated marker from another device),
        // avoid falling back to placing the divider before an already-read cached item.
        if effectiveTsMs == nil,
           let roomMarker,
           !timeline.contains(where: { $0.id == roomMarker }),
           let anchor = [prevMarker, fallbackFullyReadId]
               .compactMap({ $0 })
               .first(where: { candidate in
                   candidate != roomMarker && timeline.contains(where: { $0.id == candidate })
               })
        {
            unreadDividerBeforeEventId = nil
            pendingUnreadOpenState = (
                unreadCount: latestUnreadCount,
                fullyReadEventId: anchor,
                fullyReadUpToTsMs: nil
            )
            return
        }

        let effectiveFullyReadId = roomMarker ?? prevMarker ?? fallbackFullyReadId
        unreadDividerBeforeEventId = Self.computeUnreadDividerEventId(
            unreadCount: latestUnreadCount,
            fullyReadEventId: effectiveFullyReadId,
            fullyReadUpToTsMs: effectiveTsMs,
            timeline: timeline
        )
        pendingUnreadOpenState = (
            unreadCount: latestUnreadCount,
            fullyReadEventId: effectiveFullyReadId,
            fullyReadUpToTsMs: effectiveTsMs
        )
    }

    private func processRoomNotificationsAndBadge(
        for latestRooms: [FfiRoomSummary],
        authoritative: Bool
    ) {
        publishDockBadgeIfChanged()

        if !hasPrimedNotificationSnapshot {
            guard authoritative else { return }
            hasPrimedNotificationSnapshot = true
            lastRoomNotificationSnapshot = Dictionary(
                uniqueKeysWithValues: latestRooms.map {
                    ($0.id, (unreadCount: $0.unreadCount, lastMessageTsMs: $0.lastMessageTsMs, highlightCount: $0.highlightCount))
                }
            )
            return
        }

        var nextSnapshot: [String: (unreadCount: UInt32, lastMessageTsMs: Int64?, highlightCount: UInt32)] = authoritative
            ? [:]
            : lastRoomNotificationSnapshot
        nextSnapshot.reserveCapacity(latestRooms.count)
        for room in latestRooms {
            let prev = lastRoomNotificationSnapshot[room.id]
            nextSnapshot[room.id] = (unreadCount: room.unreadCount, lastMessageTsMs: room.lastMessageTsMs, highlightCount: room.highlightCount)

            guard !room.isMuted, room.unreadCount > 0 else { continue }
            let unreadIncreased: Bool
            if let prev {
                unreadIncreased = room.unreadCount > prev.unreadCount
                    || (room.lastMessageTsMs != nil && room.lastMessageTsMs != prev.lastMessageTsMs && room.unreadCount >= prev.unreadCount)
            } else {
                unreadIncreased = true
            }
            if unreadIncreased, let accountId = activeNotificationAccountId {
                let rawBody = room.lastMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines)
                let preview = (rawBody?.isEmpty == false ? rawBody! : "New message")
                let highlightIncreased = room.highlightCount > (prev?.highlightCount ?? 0)
                let isFocused = isRoomActivelyFocused?(room.id) ?? false
                let decision = evaluateDesktopNotification(
                    prefs: appPreferences,
                    roomKind: room.kind,
                    roomTitle: room.title,
                    roomIsMuted: room.isMuted,
                    roomIsArchived: room.isArchived,
                    senderName: room.kind == .direct ? room.title : "",
                    messagePreview: preview,
                    mentionsMe: highlightIncreased,
                    isSelf: false,
                    isOpenFocusedRoom: isFocused,
                    isInActiveCall: activeCall != nil
                )
                guard decision.showBanner || decision.playSound else { continue }
                let notification = IncomingMessageNotification(
                    accountId: accountId,
                    roomId: room.id,
                    roomTitle: decision.bannerTitle.isEmpty ? room.title : decision.bannerTitle,
                    body: decision.bannerBody.isEmpty ? preview : decision.bannerBody,
                    timestampMs: room.lastMessageTsMs,
                    showBanner: decision.showBanner,
                    playSound: decision.playSound,
                    sound: decision.sound
                )
                onIncomingUnreadNotification?(notification)
            }
        }
        lastRoomNotificationSnapshot = nextSnapshot
    }

    private func publishDockBadgeIfChanged() {
        let count = effectiveBadgeCount
        let label = Self.formatDockBadgeLabel(unreadCount: count)
        if count != lastPublishedBadgeCount || label != lastPublishedDockBadge {
            lastPublishedBadgeCount = count
            lastPublishedDockBadge = label
            onUnreadBadgeChanged?(label)
        }
    }

    public func selectRoom(_ roomId: String, switchToChats: Bool = true) {
        if switchToChats && (isActivitySectionActive || isSpacesSectionActive) {
            selectNavSection(.chats)
        }
        if spaceDiscussion != nil {
            Task { @MainActor [weak self] in
                await self?.closeSpaceDiscussion()
            }
        }
        // Clicking a different chat in Column 1 while a call is docked minimizes the call stage
        // into `MinimizedCallSidebarCard` and reveals the chosen chat in Column 2.
        if callSurfaceMode == .stage, let callRoomId = activeCall?.roomId, roomId != callRoomId {
            showCallStage = false
        }
        guard selectedRoomId != roomId else { return }
        flushPendingDraftNow()
        if let prevRoomId = selectedRoomId, case .thread(let prevRoot) = inspectorMode {
            saveThreadDraft(roomId: prevRoomId, rootId: prevRoot, text: threadComposerText, immediate: true)
        }
        flushPendingThreadDraftNow()
        newChatActionEpoch &+= 1
        roomSelectionEpoch &+= 1
        searchRequestEpoch &+= 1
        highlightClearTask?.cancel()
        highlightClearTask = nil
        isSearching = false
        pendingInitialRoomRestore = nil
        selectedRoomId = roomId
        composerMode = .normal
        timelineWindowLimit = Self.initialTimelineWindow
        historyNextBatch = nil
        prependGenerationByItemId.removeAll()
        scrollToMessageId = nil
        pinnedSearchMessage = nil
        isLoadingHistory = false
        let cachedMembers = cachedMembersByRoom[roomId] ?? []
        roomMembers = cachedMembers
        roomMembersByActorId = Dictionary(
            cachedMembers.map { ($0.actorId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        if case .thread = inspectorMode {
            inspectorMode = .none
            threadItems = []
            threadComposerText = ""
        }
        lastMarkedThreadReadByKey.removeAll()
        inFlightThreadReadKeys.removeAll()

        let initialRoom = rooms.first(where: { $0.id == roomId })
            ?? allNonArchivedRooms.first(where: { $0.id == roomId })
            ?? allJoinedRoomsById[roomId]
        if initialRoom != nil || pendingOpeningRoomId != roomId {
            pendingOpeningRoomId = nil
        }
        let initialUnreadCount = initialRoom?.unreadCount ?? 0
        let initialFullyReadEventId = initialRoom?.fullyReadEventId
        let initialFullyReadUpToTsMs = initialRoom?.fullyReadUpToTsMs
        pendingUnreadOpenAwaitingRealSummary = (initialRoom == nil)
        pendingUnreadOpenState = (
            unreadCount: initialUnreadCount,
            fullyReadEventId: initialFullyReadEventId,
            fullyReadUpToTsMs: initialFullyReadUpToTsMs
        )

        // Restore per-room draft instantly from room summary projection unless an in-flight
        // captioned media send for this room's current lifetime still owns the durable SQLite draft.
        composerText = shouldSuppressMainDraft(forRoomId: roomId) ? "" : (initialRoom?.draftText ?? "")

        // Paint instantly from SQLite (<1ms with WAL reader + 40-message window), or from the
        // in-memory LRU snapshot when no client is attached (e.g. offline/synthetic fixtures).
        if client != nil {
            refreshCachedTimeline(for: roomId)
        } else if let warmTimeline = cachedTimelineSnapshot(forRoomId: roomId) {
            timeline = warmTimeline
        } else {
            refreshCachedTimeline(for: roomId)
        }
        unreadDividerBeforeEventId = Self.computeUnreadDividerEventId(
            unreadCount: initialUnreadCount,
            fullyReadEventId: initialFullyReadEventId,
            fullyReadUpToTsMs: initialFullyReadUpToTsMs,
            timeline: timeline
        )

        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        bannedMembers = []
        isLoadingBannedMembers = false
        // Only launch history/member hydration once the authoritative `RoomSummary` is cached
        // in SQLite (with its `membership_gen`), so early `/messages` responses are never
        // dropped while advancing `historyNextBatch`.
        if let initialRoom {
            if sessionState == .signedIn {
                onSelectedRoomChanged?(roomId, connectionConfig.homeserverURL)
            }
            launchRoomHydrationTasks(
                roomId: roomId,
                room: initialRoom,
                capturedEpoch: capturedEpoch,
                capturedSelection: capturedSelection
            )
        }
    }

    private func launchRoomHydrationTasks(
        roomId: String,
        room: FfiRoomSummary,
        capturedEpoch: UInt64,
        capturedSelection: UInt64
    ) {
        if room.kind == .direct {
            Task { [weak self] in
                guard let self, let client = self.client, self.sessionEpoch == capturedEpoch else { return }
                _ = try? await client.refreshDirectPeerKind(roomUuid: roomId)
            }
        }
        if cachedMembersByRoom[roomId] == nil || inspectorMode == .roomInfo {
            Task { [weak self] in
                guard let self,
                      self.sessionEpoch == capturedEpoch,
                      self.roomSelectionEpoch == capturedSelection,
                      self.selectedRoomId == roomId
                else { return }
                await self.loadMembers(for: roomId, silent: self.inspectorMode != .roomInfo)
            }
        }
        invalidateInspectorDirectPeerProfileForRoomSwitch(to: roomId)
        sharedContentCountsEpoch &+= 1
        sharedContentListEpoch &+= 1
        sharedContentCounts = FfiSharedContentCounts(mediaCount: 0, filesCount: 0, linksCount: 0)
        sharedContentItems = []
        sharedContentHasMore = false
        isLoadingSharedContent = false
        if inspectorMode == .roomInfo {
            scheduleInspectorDirectPeerProfileLoad(for: roomId)
            refreshSharedContentCounts(for: roomId)
        } else if inspectorMode == .sharedMedia {
            refreshSharedContentCounts(for: roomId)
            loadSharedContent(for: roomId, kind: sharedContentTab, reset: true)
        }
        Task {
            await hydrateRoomHistory(roomId: roomId, paginateOlder: false)
            guard self.sessionEpoch == capturedEpoch,
                  self.roomSelectionEpoch == capturedSelection,
                  self.selectedRoomId == roomId
            else { return }

            // Recompute unread divider if initial cache was empty before history hydration.
            if self.unreadDividerBeforeEventId == nil,
               let pending = self.pendingUnreadOpenState,
               pending.unreadCount > 0
            {
                self.unreadDividerBeforeEventId = Self.computeUnreadDividerEventId(
                    unreadCount: pending.unreadCount,
                    fullyReadEventId: pending.fullyReadEventId,
                    fullyReadUpToTsMs: pending.fullyReadUpToTsMs,
                    timeline: self.timeline
                )
            }

            // Viewport-verified automatic read receipts are owned exclusively by
            // `NativeTimelineListView` (`onReachedBottom` -> `markCurrentRoomReadIfNeeded`) so
            // finishing `hydrateRoomHistory` can never mark an unseen message read if the user
            // scrolled up while history loaded.
        }
    }

    /// Cancels an `"Opening chat…"` wait for a newly created/uncached room and returns to the
    /// normal empty chat canvas.
    public func cancelPendingRoomOpen() {
        guard let pendingId = pendingOpeningRoomId else { return }
        if selectedRoomId == pendingId {
            clearSelectedRoomState()
        } else {
            pendingOpeningRoomId = nil
        }
    }

    /// Marks the currently open room read up to the latest sent timeline item when the user
    /// reaches the bottom of the timeline, receives a new sent message while at the bottom,
    /// or taps the floating scroll-to-bottom button.
    ///
    /// Preserves the unread divider and delivered notifications if `client.markRead(...)` fails
    /// OR if a newer unread message arrives while `markRead` for an older tail is in flight,
    /// while ensuring a late ack for an older event never resurrects an already-cleared divider.
    public enum ReadReceiptTarget: Equatable, Sendable {
        case latestSent
        case pinned(
            eventId: String?,
            allowEmptyUnreadClear: Bool = false,
            expectedManualUnreadEpoch: UInt64? = nil
        )
    }

    public func markCurrentRoomReadIfNeeded(force: Bool = false, target: ReadReceiptTarget = .latestSent) async {
        guard let roomId = selectedRoomId,
              !pendingUnreadOpenAwaitingRealSummary,
              selectedRoom != nil,
              (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0
        else { return }
        let expectedManualEpoch: UInt64?
        if case .pinned(_, _, let epoch) = target {
            expectedManualEpoch = epoch
        } else {
            expectedManualEpoch = nil
        }
        if let expectedManualEpoch, self.manualUnreadEpoch(for: roomId) != expectedManualEpoch {
            return
        }
        let isMarkedUnread = selectedRoom?.isMarkedUnread ?? false
        let newest: FfiTimelineItem?
        let allowEmptyRoomUnreadClear: Bool
        switch target {
        case .latestSent:
            newest = timeline.last(where: { $0.roomId == roomId && $0.sendState == .sent })
            allowEmptyRoomUnreadClear = true
        case .pinned(let eventId, let allowEmptyClear, let epoch):
            if let eventId {
                newest = timeline.first(where: { $0.roomId == roomId && $0.id == eventId && $0.sendState == .sent })
                allowEmptyRoomUnreadClear = false
            } else {
                newest = nil
                allowEmptyRoomUnreadClear = allowEmptyClear
                    && epoch != nil
                    && self.manualUnreadEpoch(for: roomId) == epoch
            }
        }
        guard let newest else {
            if allowEmptyRoomUnreadClear, isMarkedUnread, (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0 {
                let capturedEpoch = sessionEpoch
                let capturedSelection = roomSelectionEpoch
                let capturedRoomLifetime = roomLifetimeEpochByRoom[roomId] ?? 0
                await enqueueMarkedUnreadMutation(roomId: roomId) { [weak self] in
                    guard let self,
                          let client = self.client,
                          self.sessionEpoch == capturedEpoch,
                          self.roomSelectionEpoch == capturedSelection,
                          self.selectedRoomId == roomId,
                          (self.roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime,
                          (self.roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0
                    else { return }
                    if let expectedManualEpoch, self.manualUnreadEpoch(for: roomId) != expectedManualEpoch {
                        return
                    }
                    guard self.selectedRoom?.isMarkedUnread == true else { return }
                    try? await client.setRoomMarkedUnread(roomUuid: roomId, markedUnread: false)
                    guard self.sessionEpoch == capturedEpoch,
                          (self.roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime
                    else { return }
                    self.refreshCachedRooms(reconcileActiveRoomReadState: false)
                }
            }
            return
        }

        let currentUnread = selectedRoom?.unreadCount ?? 0
        let hasUnreadDivider = unreadDividerBeforeEventId != nil
        let hasPendingUnread = (pendingUnreadOpenState?.unreadCount ?? 0) > 0
        let behindFullyRead = selectedRoom?.fullyReadEventId != newest.id
        guard force || currentUnread > 0 || isMarkedUnread || hasUnreadDivider || hasPendingUnread || behindFullyRead else {
            return
        }

        let capturedTailId = newest.id
        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        let capturedRoomLifetime = roomLifetimeEpochByRoom[roomId] ?? 0
        let initialDedupeKey = InFlightMarkReadKey(
            roomId: roomId,
            eventId: capturedTailId,
            manualUnreadEpoch: expectedManualEpoch ?? self.manualUnreadEpoch(for: roomId),
            roomLifetimeEpoch: capturedRoomLifetime
        )
        if !force, !(inFlightMarkReadTokens[initialDedupeKey]?.isEmpty ?? true) {
            return
        }

        await markedUnreadTaskByRoom[roomId]?.task.value
        guard sessionEpoch == capturedEpoch,
              roomSelectionEpoch == capturedSelection,
              selectedRoomId == roomId,
              (roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime,
              (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0,
              (expectedManualEpoch == nil || self.manualUnreadEpoch(for: roomId) == expectedManualEpoch)
        else { return }
        let activeDedupeKey = InFlightMarkReadKey(
            roomId: roomId,
            eventId: capturedTailId,
            manualUnreadEpoch: expectedManualEpoch ?? self.manualUnreadEpoch(for: roomId),
            roomLifetimeEpoch: capturedRoomLifetime
        )
        if !force, !(inFlightMarkReadTokens[activeDedupeKey]?.isEmpty ?? true) {
            return
        }

        let markReadToken = UUID()
        inFlightMarkReadTokens[activeDedupeKey, default: []].insert(markReadToken)
        defer {
            if self.sessionEpoch == capturedEpoch {
                self.inFlightMarkReadTokens[activeDedupeKey]?.remove(markReadToken)
                if self.inFlightMarkReadTokens[activeDedupeKey]?.isEmpty == true {
                    self.inFlightMarkReadTokens.removeValue(forKey: activeDedupeKey)
                }
            }
        }

        let marked = await markLatestRead(roomId: roomId, eventId: capturedTailId, threadRootId: nil)
        guard marked,
              sessionEpoch == capturedEpoch,
              roomSelectionEpoch == capturedSelection,
              selectedRoomId == roomId,
              (roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime,
              (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0,
              (expectedManualEpoch == nil || self.manualUnreadEpoch(for: roomId) == expectedManualEpoch)
        else { return }

        reconcileReadStateAfterMarkRead(roomId: roomId, ackedEventId: capturedTailId)
    }

    private func reconcileReadStateAfterMarkRead(roomId: String, ackedEventId: String) {
        refreshCachedRooms(reconcileActiveRoomReadState: false)
        reconcileActiveRoomReadState(
            roomId: roomId,
            room: selectedRoom,
            fallbackFullyReadId: ackedEventId
        )
    }

    /// Duration to keep a non-pinned message jump highlight active once the target message is visible.
    public var highlightClearDelay: Duration = .milliseconds(1800)

    private func scheduleHighlightClear(for id: String, nonce: UInt64) {
        highlightClearTask?.cancel()
        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        let delay = highlightClearDelay
        highlightClearTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled,
                  let self,
                  self.sessionEpoch == capturedEpoch,
                  self.roomSelectionEpoch == capturedSelection,
                  self.scrollToMessageNonce == nonce,
                  self.scrollToMessageId == id
            else { return }
            self.scrollToMessageId = nil
            self.highlightClearTask = nil
        }
    }

    /// Called by `NativeTimelineListView` once the native list has actually scrolled to the
    /// requested message. Starting the temporary highlight fade timer only after execution
    /// guarantees an unexecuted or gesture-deferred jump is never erased by its own timer.
    public func didExecuteScrollToMessage(
        roomId: String,
        roomSelectionEpoch: UInt64,
        sessionEpoch: UInt64,
        messageId: String,
        nonce: UInt64
    ) {
        guard selectedRoomId == roomId,
              self.roomSelectionEpoch == roomSelectionEpoch,
              self.sessionEpoch == sessionEpoch,
              scrollToMessageId == messageId,
              scrollToMessageNonce == nonce,
              pinnedSearchMessage?.id != messageId
        else { return }
        scheduleHighlightClear(for: messageId, nonce: nonce)
    }

    /// Called by `NativeTimelineListView` when a pending or in-flight message jump is canceled
    /// (manual user scroll, Jump-to-Bottom, animation interruption, or target removal before settle)
    /// so `scrollToMessageId` never stays permanently highlighted or suppresses tail animations.
    public func cancelPendingScrollToMessage(
        roomId: String,
        roomSelectionEpoch: UInt64,
        sessionEpoch: UInt64,
        nonce: UInt64
    ) {
        guard selectedRoomId == roomId,
              self.roomSelectionEpoch == roomSelectionEpoch,
              self.sessionEpoch == sessionEpoch,
              scrollToMessageNonce == nonce
        else { return }
        highlightClearTask?.cancel()
        highlightClearTask = nil
        scrollToMessageId = nil
    }

    private func reconcilePendingJumpAfterHydration(
        capturedJumpNonce: UInt64,
        capturedJumpId: String?
    ) {
        guard let pendingId = scrollToMessageId,
              pinnedSearchMessage?.id != pendingId
        else { return }
        if !timeline.contains(where: { $0.id == pendingId }),
           historyNextBatch == nil,
           scrollToMessageNonce == capturedJumpNonce,
           capturedJumpId == pendingId
        {
            scrollToMessageId = nil
        }
    }

    /// Scrolls to and briefly highlights a message in the current timeline (e.g. clicking a reply quote).
    public func jumpToMessage(id: String) {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        scrollToMessageNonce &+= 1
        scrollToMessageId = id
    }

    /// Jumps to a search result hit — selects its room if needed, pins the matched event so
    /// background refreshes do not erase it, and triggers scroll+highlight.
    public func selectSearchHit(_ hit: FfiSearchHit) {
        if selectedRoomId != hit.roomId {
            selectRoom(hit.roomId)
        }
        highlightClearTask?.cancel()
        highlightClearTask = nil
        pinnedSearchMessage = hit.message
        refreshCachedTimeline(for: hit.roomId)
        scrollToMessageNonce &+= 1
        scrollToMessageId = hit.message.id
    }

    public func clearHighlightedSearchHit() {
        highlightClearTask?.cancel()
        highlightClearTask = nil
        scrollToMessageId = nil
        pinnedSearchMessage = nil
    }

    func cacheTimelineSnapshot(_ items: [FfiTimelineItem], forRoomId roomId: String) {
        let cap = Int(Self.initialTimelineWindow)
        let bounded = items.count > cap ? Array(items.suffix(cap)) : items
        timelineMemoryCache[roomId] = bounded
        timelineMemoryCacheOrder.removeAll(where: { $0 == roomId })
        timelineMemoryCacheOrder.append(roomId)
        while timelineMemoryCacheOrder.count > Self.maxCachedTimelineRooms {
            let evicted = timelineMemoryCacheOrder.removeFirst()
            timelineMemoryCache.removeValue(forKey: evicted)
        }
    }

    func cachedTimelineSnapshot(forRoomId roomId: String) -> [FfiTimelineItem]? {
        guard let cached = timelineMemoryCache[roomId] else { return nil }
        timelineMemoryCacheOrder.removeAll(where: { $0 == roomId })
        timelineMemoryCacheOrder.append(roomId)
        return cached
    }

    func invalidateTimelineMemoryCache(forRoomId roomId: String) {
        timelineMemoryCache.removeValue(forKey: roomId)
        timelineMemoryCacheOrder.removeAll(where: { $0 == roomId })
    }

    public func refreshCachedTimeline(for roomId: String) {
        invalidateReactionSendersCache(forRoom: roomId)
        guard let client, selectedRoomId == roomId else { return }
        do {
            let loaded = try client.cachedTimeline(
                roomUuid: roomId,
                beforeTsMs: nil,
                limit: timelineWindowLimit
            )
            cacheTimelineSnapshot(loaded, forRoomId: roomId)
            let updated = applyPinnedSearchMessage(client: client, roomId: roomId, window: loaded)
            commitTimelineUpdate(updated)
        } catch {
            errorBanner = describeError(error)
        }
    }

    /// Returns whether the user can edit `item` (own, non-redacted, confirmed `.sent`, text-only).
    /// Confirmed `.sent` messages retain `localEchoId` from SQLite outbox reconciliation, so
    /// eligibility keys off `sendState == .sent` rather than `localEchoId == nil`.
    public static func canEditMessage(_ item: FfiTimelineItem, myActorId: String?) -> Bool {
        guard let myActorId, !myActorId.isEmpty else { return false }
        return item.senderId.lowercased() == myActorId.lowercased()
            && !item.isRedacted
            && item.sendState == .sent
            && item.mediaMxcUri == nil
    }

    /// Returns whether the user can delete/redact `item` (own, non-redacted, confirmed `.sent`,
    /// both text and media).
    public static func canDeleteMessage(_ item: FfiTimelineItem, myActorId: String?) -> Bool {
        guard let myActorId, !myActorId.isEmpty else { return false }
        return item.senderId.lowercased() == myActorId.lowercased()
            && !item.isRedacted
            && item.sendState == .sent
    }

    /// Computes the set of brand-new item IDs prepended/inserted ahead of any surviving row from
    /// `oldTimeline` (ignoring `pinnedId` if set), using exact `localEchoId` identity matching
    /// from Rust/SQLite so local-echo confirmations (`[A, echo, B] -> [A, confirmed, B, C]`) are
    /// recognized as surviving rows with zero heuristics.
    public static func prependedPrefixIds(
        from oldTimeline: [FfiTimelineItem],
        to updated: [FfiTimelineItem],
        pinnedId: String? = nil
    ) -> Set<String> {
        let oldBase = pinnedId == nil ? oldTimeline : oldTimeline.filter { $0.id != pinnedId }
        let newBase = pinnedId == nil ? updated : updated.filter { $0.id != pinnedId }
        guard !oldBase.isEmpty, !newBase.isEmpty else { return [] }
        let oldIds = Set(oldBase.map(\.id))
        let isSurviving: (FfiTimelineItem) -> Bool = { item in
            oldIds.contains(item.id) || (item.localEchoId.map { oldIds.contains($0) } ?? false)
        }
        var prepended: Set<String> = []
        var pendingBrandNew: [String] = []
        var sawSurviving = false
        for item in newBase {
            if isSurviving(item) {
                sawSurviving = true
                if !pendingBrandNew.isEmpty {
                    prepended.formUnion(pendingBrandNew)
                    pendingBrandNew.removeAll(keepingCapacity: true)
                }
            } else {
                pendingBrandNew.append(item.id)
            }
        }
        return sawSurviving ? prepended : []
    }

    /// Commits a timeline snapshot and advances `paginationPrependGeneration` iff
    /// `prependedPrefixIds(from:to:pinnedId:)` is non-empty.
    private func commitTimelineUpdate(_ updated: [FfiTimelineItem]) {
        let oldTimeline = timeline
        timeline = updated
        let prependedIds = Self.prependedPrefixIds(
            from: oldTimeline,
            to: updated,
            pinnedId: pinnedSearchMessage?.id
        )
        if !prependedIds.isEmpty {
            paginationPrependGeneration &+= 1
            for id in prependedIds {
                prependGenerationByItemId[id] = paginationPrependGeneration
            }
        }
    }

    /// Reconciles `pinnedSearchMessage` against the exact cached SQLite row by `(roomId, eventId)`
    /// so redactions/edits are never masked by a stale search snapshot regardless of timeline window
    /// size, timestamp ties, or thread depth.
    private func applyPinnedSearchMessage(
        client: AlkemioClientProtocol,
        roomId: String,
        window: [FfiTimelineItem]
    ) -> [FfiTimelineItem] {
        guard let pinned = pinnedSearchMessage, pinned.roomId == roomId else {
            return window
        }
        if let fresher = window.first(where: { $0.id == pinned.id }) {
            pinnedSearchMessage = fresher
            return window
        }
        if let fresher = try? client.cachedMessage(roomUuid: roomId, eventUuid: pinned.id) {
            pinnedSearchMessage = fresher
            return mergeTimelineItems(existing: [fresher], incoming: window)
        }
        return mergeTimelineItems(existing: [pinned], incoming: window)
    }

    /// Returned by `hydrateRoomHistory(paginateOlder: true)` when this request's persisted rows
    /// prepended and survived in the committed timeline snapshot, carrying both the one-shot
    /// `paginationRestoreGeneration` and the qualifying row IDs so the view can revalidate
    /// survival right before `scrollTo` and during pre-settlement height refinement.
    public struct PaginationRestoreToken: Equatable, Sendable {
        public let generation: UInt64
        public let qualifyingRowIds: Set<String>

        public init(generation: UInt64, qualifyingRowIds: Set<String>) {
            self.generation = generation
            self.qualifyingRowIds = qualifyingRowIds
        }
    }

    @discardableResult
    public func hydrateRoomHistory(roomId: String, paginateOlder: Bool) async -> PaginationRestoreToken? {
        guard let client, !isLoadingHistory else { return nil }
        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        guard selectedRoomId == roomId else { return nil }

        let token = paginateOlder ? historyNextBatch : nil
        if paginateOlder && token == nil { return nil }
        isLoadingHistory = true
        defer {
            if self.sessionEpoch == capturedEpoch
                && self.roomSelectionEpoch == capturedSelection
                && self.selectedRoomId == roomId
            {
                self.isLoadingHistory = false
            }
        }

        let preFetchGen = paginationPrependGeneration
        let capturedJumpNonce = scrollToMessageNonce
        let capturedJumpId = scrollToMessageId

        do {
            let page = try await client.fetchRoomHistory(
                roomUuid: roomId,
                fromToken: token,
                limit: Self.historyPageSize
            )
            guard self.sessionEpoch == capturedEpoch,
                  self.roomSelectionEpoch == capturedSelection,
                  self.selectedRoomId == roomId
            else { return nil }
            let mainPageItems = page.items.filter { $0.threadRootId == nil }
            let persistedMainIds = Set(page.persistedMainItemIds)
            let nextLimit: UInt32 = (paginateOlder && !persistedMainIds.isEmpty)
                ? (timelineWindowLimit &+ max(Self.historyPageSize, UInt32(persistedMainIds.count)))
                : timelineWindowLimit
            let cached = try client.cachedTimeline(
                roomUuid: roomId,
                beforeTsMs: nil,
                limit: nextLimit
            )
            // Commit cursor, window limit, and timeline ONLY after `cachedTimeline` succeeds so a
            // cache-read error never advances `historyNextBatch`.
            historyNextBatch = page.nextBatch
            timelineWindowLimit = nextLimit
            let merged = mergeTimelineItems(existing: mainPageItems, incoming: cached)
            let updated = applyPinnedSearchMessage(client: client, roomId: roomId, window: merged)
            commitTimelineUpdate(updated)
            reconcilePendingJumpAfterHydration(
                capturedJumpNonce: capturedJumpNonce,
                capturedJumpId: capturedJumpId
            )
            guard paginateOlder, !persistedMainIds.isEmpty else { return nil }
            let updatedIds = Set(updated.map(\.id))
            let qualifyingIds = Set(persistedMainIds.filter { id in
                updatedIds.contains(id) && (prependGenerationByItemId[id] ?? 0) > preFetchGen
            })
            guard !qualifyingIds.isEmpty else { return nil }
            paginationRestoreGeneration &+= 1
            return PaginationRestoreToken(
                generation: paginationRestoreGeneration,
                qualifyingRowIds: qualifyingIds
            )
        } catch {
            guard self.sessionEpoch == capturedEpoch,
                  self.roomSelectionEpoch == capturedSelection,
                  self.selectedRoomId == roomId
            else { return nil }
            errorBanner = describeError(error)
            return nil
        }
    }

    // MARK: - Composer, Drafts & Messaging

    /// Monotonic draft revision for a room's main or thread composer, incremented on every text
    /// change, send, edit, or mode transition so deferred UI insertions can detect stale drafts.
    public func currentDraftRevision(roomId: String, threadRootId: String? = nil) -> UInt64 {
        if let threadRootId {
            return threadDraftRevisions[threadDraftKey(roomId: roomId, rootId: threadRootId)] ?? 0
        }
        return roomDraftRevisions[roomId] ?? 0
    }

    public func onComposerTextChanged(_ newText: String, edit: TextEditRange? = nil) {
        let oldText = composerText
        composerText = newText
        guard let roomId = selectedRoomId else { return }
        let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: nil)
        if let existing = pendingMentionsByScope[scopeKey], !existing.isEmpty {
            let reconciled = MentionParser.reconcileSelections(
                existing,
                from: oldText,
                to: newText,
                edit: edit
            )
            if reconciled.isEmpty {
                pendingMentionsByScope.removeValue(forKey: scopeKey)
            } else {
                pendingMentionsByScope[scopeKey] = reconciled
            }
        }
        roomDraftRevisions[roomId, default: 0] &+= 1
        let capturedMode = composerMode

        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.persistDraft(roomId: roomId, text: newText, mode: capturedMode)
        }

        if !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notifyTyping(roomId: roomId, typing: true)
        }
    }

    public func beginReply(to item: FfiTimelineItem) {
        composerMode = .reply(target: item)
        if let roomId = selectedRoomId {
            roomDraftRevisions[roomId, default: 0] &+= 1
            if !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draftSaveTask?.cancel()
                draftSaveTask = nil
                _ = persistDraft(roomId: roomId, text: composerText, mode: composerMode)
            }
        }
    }

    /// Starts a Matrix `m.in_reply_to` reply pre-filled with a Markdown blockquote of a selected
    /// snippet from `item` (Telegram-style partial quote reply).
    public func beginQuotedReply(to item: FfiTimelineItem, quote: String) {
        beginReply(to: item)
        let trimmed = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let quotedBlock = trimmed
            .components(separatedBy: .newlines)
            .map { line in line.isEmpty ? ">" : "> \(line)" }
            .joined(separator: "\n")
        let existing = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.isEmpty {
            let block = "\(quotedBlock)\n\n"
            let oldLen = composerText.count
            onComposerTextChanged(
                block,
                edit: TextEditRange(replacedRange: 0..<oldLen, replacementLength: block.count)
            )
        } else {
            let sep: String
            if composerText.hasSuffix("\n\n") {
                sep = ""
            } else if composerText.hasSuffix("\n") {
                sep = "\n"
            } else {
                sep = "\n\n"
            }
            let suffix = "\(sep)\(quotedBlock)\n\n"
            let oldLen = composerText.count
            onComposerTextChanged(
                "\(composerText)\(suffix)",
                edit: TextEditRange(replacedRange: oldLen..<oldLen, replacementLength: suffix.count)
            )
        }
    }

    public func beginEdit(item: FfiTimelineItem) {
        composerMode = .edit(target: item)
        composerText = item.bodyPlain
        if let roomId = selectedRoomId {
            let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: nil)
            let reconstructed = MentionParser.reconstructSelections(from: item)
            if reconstructed.isEmpty {
                pendingMentionsByScope.removeValue(forKey: scopeKey)
            } else {
                pendingMentionsByScope[scopeKey] = reconstructed
            }
            roomDraftRevisions[roomId, default: 0] &+= 1
        }
    }

    public func cancelComposerMode() {
        let clearedEdit = {
            if case .edit = composerMode { return true }
            return false
        }()
        if clearedEdit {
            composerText = ""
        }
        composerMode = .normal
        if let roomId = selectedRoomId {
            let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: nil)
            if clearedEdit {
                pendingMentionsByScope.removeValue(forKey: scopeKey)
            }
            roomDraftRevisions[roomId, default: 0] &+= 1
        }
    }

    /// Telegram speed shortcut: pressing `↑` in an empty main composer begins editing the user's
    /// most recent non-redacted sent text message in the current room.
    @discardableResult
    public func beginEditLastOwnMessage() -> Bool {
        guard composerMode == .normal,
              composerText.isEmpty,
              currentStagedAttachments.isEmpty,
              let myId = myActorId
        else { return false }

        guard let target = timeline.last(where: {
            $0.senderId == myId
                && !$0.isRedacted
                && $0.sendState == .sent
                && $0.mediaMxcUri == nil
                && !$0.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else {
            return false
        }
        beginEdit(item: target)
        return true
    }

    /// Telegram speed shortcut: pressing `Esc` cancels active reply or edit composer mode.
    @discardableResult
    public func handleEscapeKey() -> Bool {
        guard composerMode != .normal else { return false }
        cancelComposerMode()
        return true
    }

    /// Human-readable live typing indicator for a room, excluding the signed-in user.
    public func typingIndicatorText(for room: FfiRoomSummary) -> String? {
        let others = room.typingActorIds.filter { $0 != myActorId }
        guard !others.isEmpty else { return nil }
        if room.kind == .direct {
            return "typing…"
        }
        if room.id == selectedRoomId && !roomMembers.isEmpty {
            let names: [String] = others.compactMap { actorId in
                roomMembers.first(where: { $0.actorId == actorId })?.displayName
            }
            if names.count == 1 {
                return "\(names[0]) is typing…"
            } else if names.count == 2 {
                return "\(names[0]), \(names[1]) are typing…"
            } else if names.count > 2 {
                return "\(names[0]) and \(names.count - 1) others are typing…"
            }
        }
        return others.count == 1 ? "typing…" : "\(others.count) people are typing…"
    }

    private func stagingScopeKey(roomId: String, threadRootId: String? = nil) -> String {
        if let threadRootId {
            return threadDraftKey(roomId: roomId, rootId: threadRootId)
        }
        return roomId
    }

    public func stagedAttachments(roomId: String, threadRootId: String? = nil) -> [StagedAttachment] {
        stagedAttachmentsByRoom[stagingScopeKey(roomId: roomId, threadRootId: threadRootId)] ?? []
    }

    public var currentStagedAttachments: [StagedAttachment] {
        guard let roomId = selectedRoomId else { return [] }
        return stagedAttachments(roomId: roomId, threadRootId: nil)
    }

    public func currentThreadStagedAttachments(rootId: String) -> [StagedAttachment] {
        guard let roomId = selectedRoomId else { return [] }
        return stagedAttachments(roomId: roomId, threadRootId: rootId)
    }

    public var canSubmitComposer: Bool {
        !composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentStagedAttachments.isEmpty
    }

    public func canSubmitThreadComposer(rootId: String) -> Bool {
        !threadComposerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentThreadStagedAttachments(rootId: rootId).isEmpty
    }

    /// Stages clipboard-pasted attachments using explicit per-item temporary-file ownership
    /// (`PastedAttachment.isTemporary`), never inspecting path substrings.
    public func stagePastedAttachments(
        _ pasted: [PastedAttachment],
        targetRoomId: String? = nil,
        threadRootId: String? = nil
    ) {
        guard let roomId = targetRoomId ?? selectedRoomId, !pasted.isEmpty else { return }
        let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: threadRootId)
        var existing = stagedAttachmentsByRoom[scopeKey] ?? []
        for item in pasted {
            let mime = guessMimeType(for: item.url)
            existing.append(
                StagedAttachment(
                    fileURL: item.url,
                    filename: item.url.lastPathComponent,
                    mimeType: mime,
                    isTemporaryClipboardFile: item.isTemporary
                )
            )
        }
        stagedAttachmentsByRoom[scopeKey] = existing
    }

    public func stageAttachments(
        urls: [URL],
        targetRoomId: String? = nil,
        threadRootId: String? = nil,
        isClipboardTemp: Bool = false
    ) {
        let pasted = urls.map { PastedAttachment(url: $0, isTemporary: isClipboardTemp) }
        stagePastedAttachments(pasted, targetRoomId: targetRoomId, threadRootId: threadRootId)
    }

    /// Stages a file chosen via `.fileImporter` by copying it into a dedicated temp staging
    /// file while holding security-scoped access, so the user can review the thumbnail & type
    /// a caption and send cleanly even after the security-scoped grant expires.
    public func stagePickedFile(
        url: URL,
        targetRoomId: String? = nil,
        expectedSessionEpoch: UInt64? = nil,
        threadRootId: String? = nil
    ) {
        if let expectedSessionEpoch, expectedSessionEpoch != sessionEpoch {
            return
        }
        guard let roomId = targetRoomId ?? selectedRoomId else { return }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }

        let originalName = url.lastPathComponent
        let mime = guessMimeType(for: url)
        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-staged", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let stagedURL = stagingDir.appendingPathComponent("\(UUID().uuidString)-\(originalName)")
            try FileManager.default.copyItem(at: url, to: stagedURL)
            let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: threadRootId)
            var existing = stagedAttachmentsByRoom[scopeKey] ?? []
            existing.append(
                StagedAttachment(
                    fileURL: stagedURL,
                    filename: originalName,
                    mimeType: mime,
                    isTemporaryClipboardFile: true
                )
            )
            stagedAttachmentsByRoom[scopeKey] = existing
        } catch {
            errorBanner = "Couldn't attach file. \(UserFacingError.message(for: error))"
        }
    }

    /// Stages a temporary file that was already copied on disk (e.g., from iOS `PhotosPicker`'s
    /// `FileRepresentation`), transferring temporary-file ownership to `MessengerStore`. If the
    /// session epoch changed or no target room exists, removes the temporary file immediately so
    /// nothing leaks in `tmp/alkemio-staged`.
    public func stageAlreadyCopiedFile(
        stagedURL: URL,
        filename: String,
        mimeType: String,
        targetRoomId: String? = nil,
        expectedSessionEpoch: UInt64? = nil,
        threadRootId: String? = nil
    ) {
        if let expectedSessionEpoch, expectedSessionEpoch != sessionEpoch {
            try? FileManager.default.removeItem(at: stagedURL)
            return
        }
        guard let roomId = targetRoomId ?? selectedRoomId else {
            try? FileManager.default.removeItem(at: stagedURL)
            return
        }
        let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: threadRootId)
        var existing = stagedAttachmentsByRoom[scopeKey] ?? []
        existing.append(
            StagedAttachment(
                fileURL: stagedURL,
                filename: filename,
                mimeType: mimeType,
                isTemporaryClipboardFile: true
            )
        )
        stagedAttachmentsByRoom[scopeKey] = existing
    }

    public func removeStagedAttachment(
        id: UUID,
        targetRoomId: String? = nil,
        threadRootId: String? = nil
    ) {
        guard let roomId = targetRoomId ?? selectedRoomId else { return }
        let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: threadRootId)
        guard var list = stagedAttachmentsByRoom[scopeKey] else { return }
        if let idx = list.firstIndex(where: { $0.id == id }) {
            let removed = list.remove(at: idx)
            cleanupTempAttachmentIfNeeded(removed)
        }
        if list.isEmpty {
            stagedAttachmentsByRoom.removeValue(forKey: scopeKey)
        } else {
            stagedAttachmentsByRoom[scopeKey] = list
        }
    }

    private func clearAllStagedAttachments() {
        for list in stagedAttachmentsByRoom.values {
            for att in list {
                cleanupTempAttachmentIfNeeded(att)
            }
        }
        stagedAttachmentsByRoom.removeAll()
    }

    private func cleanupTempAttachmentIfNeeded(_ attachment: StagedAttachment) {
        guard attachment.isTemporaryClipboardFile else { return }
        try? FileManager.default.removeItem(at: attachment.fileURL)
    }

    private func cleanupTempAttachments(_ attachments: [StagedAttachment]) {
        for att in attachments {
            cleanupTempAttachmentIfNeeded(att)
        }
    }

    private func isRoomMembershipStillValid(
        client: AlkemioClientProtocol,
        roomId: String,
        expectedGen: Int64
    ) -> Bool {
        do {
            return try client.roomMembershipGen(roomUuid: roomId) == expectedGen
        } catch {
            // Do not collapse a transient storage lookup error into a departed/reset room;
            // keep failed attachments re-staged so temp files and captions are preserved.
            return true
        }
    }

    public func submitComposerMessage() async {
        guard let client, let roomId = selectedRoomId else { return }
        let capturedEpoch = sessionEpoch
        let rawComposerText = composerText
        let text = rawComposerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: nil)
        let peekedStaged = stagedAttachmentsByRoom[scopeKey] ?? []
        guard !text.isEmpty || !peekedStaged.isEmpty else { return }

        // Validate room membership BEFORE removing staged attachments or clearing any composer
        // text / durable draft so a transient storage error preserves the entire batch intact.
        // For preserved-context retries, validate EACH failed attachment individually against its
        // own `preservedMembershipGen` so mixed-generation batches discard ONLY stale items (and
        // clear any untouched restored caption owned by a discarded stale batch) while retrying
        // current-generation items cleanly.
        var precheckedBatchMembershipGen: Int64?
        if !peekedStaged.isEmpty {
            let currentDraftRev = roomDraftRevisions[roomId] ?? 0
            do {
                guard let currentGen = try client.roomMembershipGen(roomUuid: roomId) else {
                    if peekedStaged.contains(where: { $0.preservedRestoredDraftRev == currentDraftRev }) {
                        // Clear durable SQLite draft BEFORE discarding files so a storage error
                        // never leaves an unowned stale caption on disk.
                        _ = try client.saveDraft(
                            roomUuid: roomId,
                            text: "",
                            replyToUuid: nil,
                            threadRootUuid: nil,
                            editingUuid: nil
                        )
                        draftSaveTask?.cancel()
                        draftSaveTask = nil
                        composerText = ""
                        composerMode = .normal
                        if let idx = rooms.firstIndex(where: { $0.id == roomId }) {
                            rooms[idx].draftText = nil
                        }
                        pendingMentionsByScope.removeValue(forKey: scopeKey)
                        roomDraftRevisions[roomId, default: 0] &+= 1
                    }
                    let discarded = stagedAttachmentsByRoom.removeValue(forKey: scopeKey) ?? []
                    cleanupTempAttachments(discarded)
                    return
                }
                if peekedStaged.contains(where: \.hasPreservedSendContext) {
                    let failedAll = peekedStaged.filter(\.hasPreservedSendContext)
                    let staleFailed = failedAll.filter {
                        $0.preservedMembershipGen != nil && $0.preservedMembershipGen != currentGen
                    }
                    let validFailed = failedAll.filter {
                        $0.preservedMembershipGen == nil || $0.preservedMembershipGen == currentGen
                    }
                    if !staleFailed.isEmpty {
                        if staleFailed.contains(where: { $0.preservedRestoredDraftRev == currentDraftRev }) {
                            _ = try client.saveDraft(
                                roomUuid: roomId,
                                text: "",
                                replyToUuid: nil,
                                threadRootUuid: nil,
                                editingUuid: nil
                            )
                            draftSaveTask?.cancel()
                            draftSaveTask = nil
                            composerText = ""
                            composerMode = .normal
                            if let idx = rooms.firstIndex(where: { $0.id == roomId }) {
                                rooms[idx].draftText = nil
                            }
                            pendingMentionsByScope.removeValue(forKey: scopeKey)
                            roomDraftRevisions[roomId, default: 0] &+= 1
                        }
                        let draftAttachments = peekedStaged.filter { !$0.hasPreservedSendContext }
                        let surviving = validFailed + draftAttachments
                        if surviving.isEmpty {
                            stagedAttachmentsByRoom.removeValue(forKey: scopeKey)
                        } else {
                            stagedAttachmentsByRoom[scopeKey] = surviving
                        }
                        cleanupTempAttachments(staleFailed)
                        if validFailed.isEmpty {
                            return
                        }
                    }
                }
                precheckedBatchMembershipGen = currentGen
            } catch {
                errorBanner = describeError(error)
                return
            }
        }
        let staged = stagedAttachmentsByRoom.removeValue(forKey: scopeKey) ?? []

        let currentMode = composerMode
        let hasPreservedContext = staged.contains(where: { $0.hasPreservedSendContext })
        if !staged.isEmpty && hasPreservedContext {
            // Retry ONLY the previously failed batch carrying preserved send context; leave any
            // newer files staged for the current composer draft untouched in `stagedAttachmentsByRoom`.
            let failedBatch = staged.filter(\.hasPreservedSendContext)
            let draftAttachments = staged.filter { !$0.hasPreservedSendContext }
            if !draftAttachments.isEmpty {
                stagedAttachmentsByRoom[scopeKey] = draftAttachments
            }
            let currentRev = roomDraftRevisions[roomId] ?? 0
            // Identify the EXACT attachment owning the currently restored composer caption (if any),
            // independently of whether fresh `draftAttachments` were staged in the meantime, so B
            // still consumes its own restored caption instead of leaving it behind for C.
            let draftOwnerId: UUID? = failedBatch.first(where: { $0.preservedRestoredDraftRev == currentRev })?.id
            let consumeRestoredDraft = draftOwnerId != nil
            var postClearRetryRev: UInt64?
            var retryOwnerClearDraftRev: UInt64 = 0
            var consumedRetrySelections: [SelectedMention] = []
            if consumeRestoredDraft,
               let ownerAtt = failedBatch.first(where: { $0.id == draftOwnerId })
            {
                consumedRetrySelections = pendingMentionsByScope.removeValue(forKey: scopeKey) ?? []
                draftSaveTask?.cancel()
                draftSaveTask = nil
                if let existingRev = ownerAtt.preservedRestoredPersistedDraftRev, existingRev > 0 {
                    retryOwnerClearDraftRev = existingRev
                } else if let cap = ownerAtt.preservedCaption, !cap.isEmpty {
                    retryOwnerClearDraftRev = persistDraft(roomId: roomId, text: cap, mode: currentMode)
                }
                // Clear optimistic editor state only; let Rust's `clearDraftRev` clear the durable
                // SQLite draft atomically when the owning attachment commits to the outbox.
                composerText = ""
                composerMode = .normal
                if let idx = rooms.firstIndex(where: { $0.id == roomId }) {
                    rooms[idx].draftText = nil
                }
                roomDraftRevisions[roomId, default: 0] &+= 1
                postClearRetryRev = roomDraftRevisions[roomId] ?? 0
                notifyTyping(roomId: roomId, typing: false)
            }
            let capturedRetryRoomGen = roomLifetimeGenByRoomId[roomId] ?? 0
            guard let batchMembershipGen = precheckedBatchMembershipGen else {
                cleanupTempAttachments(failedBatch)
                return
            }
            let retryInFlightKey = self.mainInFlightKey(roomId: roomId, roomGen: capturedRetryRoomGen)
            let maxOwnedRetryPersistedRev = max(
                retryOwnerClearDraftRev,
                failedBatch
                    .filter(\.preservedRestoredClearedEditor)
                    .compactMap(\.preservedRestoredPersistedDraftRev)
                    .max() ?? 0
            )
            let suppressRetryDraft = maxOwnedRetryPersistedRev > 0
            if suppressRetryDraft {
                inFlightMainAttachmentCounts[retryInFlightKey, default: 0] += 1
                let previousSuppressed = inFlightMainSuppressedDraftRevByKey[retryInFlightKey] ?? 0
                inFlightMainSuppressedDraftRevByKey[retryInFlightKey] = max(previousSuppressed, maxOwnedRetryPersistedRev)
            }
            defer {
                if suppressRetryDraft,
                   self.sessionEpoch == capturedEpoch,
                   (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRetryRoomGen,
                   let current = inFlightMainAttachmentCounts[retryInFlightKey]
                {
                    if current <= 1 {
                        inFlightMainAttachmentCounts.removeValue(forKey: retryInFlightKey)
                        inFlightMainSuppressedDraftRevByKey.removeValue(forKey: retryInFlightKey)
                    } else {
                        inFlightMainAttachmentCounts[retryInFlightKey] = current - 1
                    }
                }
            }
            var remaining = failedBatch
            for att in failedBatch {
                guard self.sessionEpoch == capturedEpoch,
                      (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRetryRoomGen
                else {
                    cleanupTempAttachments(remaining)
                    break
                }
                let attClearDraftRev: UInt64? = {
                    if att.id == draftOwnerId && retryOwnerClearDraftRev > 0 {
                        return retryOwnerClearDraftRev
                    }
                    if att.preservedRestoredClearedEditor,
                       let ownedPersistedRev = att.preservedRestoredPersistedDraftRev,
                       ownedPersistedRev > 0
                    {
                        return ownedPersistedRev
                    }
                    return nil
                }()
                let ok = await sendAttachment(
                    fileURL: att.fileURL,
                    targetRoomId: roomId,
                    expectedSessionEpoch: capturedEpoch,
                    threadRootId: att.preservedThreadRootId,
                    replyToOverride: att.preservedReplyToId,
                    captionPlain: att.preservedCaption,
                    filenameOverride: att.filename,
                    inheritMainComposerMode: false,
                    mentionOverrides: (
                        userIds: att.preservedMentionUserIds,
                        mentionRoom: att.preservedMentionRoom
                    ),
                    clearDraftRev: attClearDraftRev,
                    expectedMembershipGen: batchMembershipGen
                )
                if ok {
                    remaining.removeFirst()
                    cleanupTempAttachmentIfNeeded(att)
                } else {
                    if self.sessionEpoch == capturedEpoch,
                       (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRetryRoomGen,
                       isRoomMembershipStillValid(client: client, roomId: roomId, expectedGen: batchMembershipGen)
                    {
                        let hasNewerStaged = !(stagedAttachmentsByRoom[scopeKey]?.isEmpty ?? true)
                        if consumeRestoredDraft,
                           let ownerIdx = remaining.firstIndex(where: { $0.id == draftOwnerId })
                        {
                            let owner = remaining[ownerIdx]
                            let draftUnchanged = postClearRetryRev.map {
                                (roomDraftRevisions[roomId] ?? 0) == $0
                            } ?? false
                            if draftUnchanged,
                               !hasNewerStaged,
                               let restoredText = owner.preservedCaption,
                               !restoredText.isEmpty
                            {
                                let restoredPersistedRev = persistDraft(roomId: roomId, text: restoredText, mode: currentMode)
                                if self.selectedRoomId == roomId && composerText.isEmpty {
                                    composerText = restoredText
                                    composerMode = currentMode
                                }
                                if !consumedRetrySelections.isEmpty {
                                    pendingMentionsByScope[scopeKey] = consumedRetrySelections
                                }
                                remaining[ownerIdx] = owner.withPreservedContext(
                                    caption: owner.preservedCaption,
                                    replyToId: owner.preservedReplyToId,
                                    threadRootId: owner.preservedThreadRootId,
                                    mentionUserIds: owner.preservedMentionUserIds,
                                    mentionRoom: owner.preservedMentionRoom,
                                    isFailedRetry: true,
                                    membershipGen: owner.preservedMembershipGen ?? batchMembershipGen,
                                    restoredDraftRev: roomDraftRevisions[roomId] ?? 0,
                                    restoredPersistedDraftRev: restoredPersistedRev,
                                    restoredClearedEditor: false
                                )
                            } else if retryOwnerClearDraftRev > 0 {
                                // Editor was optimistically cleared on this attempt and is not being
                                // restored (either newer files were staged, or the user changed
                                // composer mode/text—e.g. tapped Reply in the empty editor—while
                                // this retry was in flight). Keep `restoredClearedEditor = true`
                                // with `retryOwnerClearDraftRev` so the next retry still passes
                                // `clearDraftRev` (SQLite's `IfRev` deletes the orphaned caption
                                // if untouched, or safely no-ops if a newer draft was saved).
                                remaining[ownerIdx] = owner.withPreservedContext(
                                    caption: owner.preservedCaption,
                                    replyToId: owner.preservedReplyToId,
                                    threadRootId: owner.preservedThreadRootId,
                                    mentionUserIds: owner.preservedMentionUserIds,
                                    mentionRoom: owner.preservedMentionRoom,
                                    isFailedRetry: true,
                                    membershipGen: owner.preservedMembershipGen ?? batchMembershipGen,
                                    restoredDraftRev: nil,
                                    restoredPersistedDraftRev: retryOwnerClearDraftRev,
                                    restoredClearedEditor: true
                                )
                            }
                        }
                        var merged = remaining
                        if let newer = stagedAttachmentsByRoom[scopeKey] {
                            merged.append(contentsOf: newer)
                        }
                        stagedAttachmentsByRoom[scopeKey] = merged
                    } else {
                        cleanupTempAttachments(remaining)
                    }
                    break
                }
            }
            return
        }

        // Consume occurrence-bound mention selections atomically with the submitted draft so a
        // later send acknowledgment can never erase mentions selected for a newer draft.
        let rawSubmittedSelections = pendingMentionsByScope.removeValue(forKey: scopeKey) ?? []
        let (_, submittedSelections) = MentionParser.translateSelectionsForTrim(
            rawSubmittedSelections,
            in: rawComposerText
        )
        let mentions = resolveMentions(in: text, roomId: roomId, selections: submittedSelections)

        draftSaveTask?.cancel()
        draftSaveTask = nil
        var submittedMainDraftRev: UInt64 = 0
        if !staged.isEmpty && !rawComposerText.isEmpty {
            submittedMainDraftRev = persistDraft(roomId: roomId, text: rawComposerText, mode: currentMode)
        }
        composerText = ""
        composerMode = .normal
        if staged.isEmpty {
            _ = persistDraft(roomId: roomId, text: "", mode: .normal)
        } else if let idx = rooms.firstIndex(where: { $0.id == roomId }) {
            rooms[idx].draftText = nil
        }
        roomDraftRevisions[roomId, default: 0] &+= 1
        let postClearRevision = roomDraftRevisions[roomId] ?? 0
        let capturedRoomGen = roomLifetimeGenByRoomId[roomId] ?? 0
        notifyTyping(roomId: roomId, typing: false)

        if !staged.isEmpty {
            guard let batchMembershipGen = precheckedBatchMembershipGen else {
                cleanupTempAttachments(staged)
                return
            }
            let mainInFlightKey = self.mainInFlightKey(roomId: roomId, roomGen: capturedRoomGen)
            let suppressInFlightDraft = submittedMainDraftRev > 0
            if suppressInFlightDraft {
                inFlightMainAttachmentCounts[mainInFlightKey, default: 0] += 1
                let previousSuppressed = inFlightMainSuppressedDraftRevByKey[mainInFlightKey] ?? 0
                inFlightMainSuppressedDraftRevByKey[mainInFlightKey] = max(previousSuppressed, submittedMainDraftRev)
            }
            defer {
                if suppressInFlightDraft,
                   self.sessionEpoch == capturedEpoch,
                   (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRoomGen,
                   let current = inFlightMainAttachmentCounts[mainInFlightKey]
                {
                    if current <= 1 {
                        inFlightMainAttachmentCounts.removeValue(forKey: mainInFlightKey)
                        inFlightMainSuppressedDraftRevByKey.removeValue(forKey: mainInFlightKey)
                    } else {
                        inFlightMainAttachmentCounts[mainInFlightKey] = current - 1
                    }
                }
            }
            let replyTo: String? = {
                if case .reply(let target) = currentMode { return target.id }
                return nil
            }()
            let threadRoot: String? = {
                if case .reply(let target) = currentMode { return target.threadRootId }
                return nil
            }()
            var remaining = staged
            for (index, att) in staged.enumerated() {
                guard self.sessionEpoch == capturedEpoch,
                      (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRoomGen
                else {
                    cleanupTempAttachments(remaining)
                    break
                }
                let caption = (index == 0 && !text.isEmpty) ? text : nil
                let ok = await sendAttachment(
                    fileURL: att.fileURL,
                    targetRoomId: roomId,
                    expectedSessionEpoch: capturedEpoch,
                    threadRootId: threadRoot,
                    replyToOverride: index == 0 ? replyTo : nil,
                    captionPlain: caption,
                    filenameOverride: att.filename,
                    mentionOverrides: (index == 0 && !text.isEmpty) ? (userIds: mentions.userIds, mentionRoom: mentions.mentionRoom) : (userIds: [], mentionRoom: false),
                    clearDraftRev: (index == 0 && submittedMainDraftRev > 0) ? submittedMainDraftRev : nil,
                    expectedMembershipGen: batchMembershipGen
                )
                if ok {
                    remaining.removeFirst()
                    cleanupTempAttachmentIfNeeded(att)
                } else {
                    if self.sessionEpoch == capturedEpoch,
                       (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRoomGen,
                       isRoomMembershipStillValid(client: client, roomId: roomId, expectedGen: batchMembershipGen)
                    {
                        let draftUnchanged = (roomDraftRevisions[roomId] ?? 0) == postClearRevision
                        let hasNewerStaged = !(stagedAttachmentsByRoom[scopeKey]?.isEmpty ?? true)
                        let restoreCaptionToComposer =
                            index == 0 && !text.isEmpty && draftUnchanged && !hasNewerStaged
                        var restoredDraftRevForAtt: UInt64?
                        var restoredPersistedRevForAtt: UInt64?
                        if restoreCaptionToComposer {
                            let restoredPersistedRev = persistDraft(roomId: roomId, text: text, mode: currentMode)
                            if self.selectedRoomId == roomId && composerText.isEmpty {
                                composerText = text
                                composerMode = currentMode
                            }
                            if !submittedSelections.isEmpty {
                                pendingMentionsByScope[scopeKey] = submittedSelections
                            }
                            restoredDraftRevForAtt = roomDraftRevisions[roomId] ?? 0
                            restoredPersistedRevForAtt = restoredPersistedRev
                        }
                        if !remaining.isEmpty {
                            // Always preserve failed-batch identity (`isFailedRetry: true`) and
                            // original send context even when restoring the caption to the composer,
                            // so files staged later for a new draft never join this failed retry.
                            let preservedCap = (index == 0 && !text.isEmpty) ? text : nil
                            let preservedReply = index == 0 ? replyTo : nil
                            let preservedMentionUsers = (index == 0 && !text.isEmpty) ? mentions.userIds : []
                            let preservedMentionRm = (index == 0 && !text.isEmpty) ? mentions.mentionRoom : false
                            remaining[0] = remaining[0].withPreservedContext(
                                caption: preservedCap,
                                replyToId: preservedReply,
                                threadRootId: threadRoot,
                                mentionUserIds: preservedMentionUsers,
                                mentionRoom: preservedMentionRm,
                                isFailedRetry: true,
                                membershipGen: batchMembershipGen,
                                restoredDraftRev: restoredDraftRevForAtt,
                                restoredPersistedDraftRev: restoredPersistedRevForAtt ?? (index == 0 && submittedMainDraftRev > 0 ? submittedMainDraftRev : nil),
                                restoredClearedEditor: !restoreCaptionToComposer && index == 0 && submittedMainDraftRev > 0
                            )
                            if remaining.count > 1 {
                                for j in 1..<remaining.count {
                                    remaining[j] = remaining[j].withPreservedContext(
                                        caption: remaining[j].preservedCaption,
                                        replyToId: remaining[j].preservedReplyToId,
                                        threadRootId: threadRoot,
                                        mentionUserIds: remaining[j].preservedMentionUserIds,
                                        mentionRoom: remaining[j].preservedMentionRoom,
                                        isFailedRetry: true,
                                        membershipGen: batchMembershipGen
                                    )
                                }
                            }
                        }
                        var merged = remaining
                        if let newer = stagedAttachmentsByRoom[scopeKey] {
                            merged.append(contentsOf: newer)
                        }
                        stagedAttachmentsByRoom[scopeKey] = merged
                    } else {
                        cleanupTempAttachments(remaining)
                    }
                    break
                }
            }
            return
        }

        do {
            switch currentMode {
            case .normal:
                _ = try await client.sendTextMessage(
                    roomUuid: roomId,
                    plain: text,
                    html: nil,
                    replyToUuid: nil,
                    threadRootUuid: nil,
                    mentionUserIds: mentions.userIds,
                    mentionSpans: mentions.mentionSpans,
                    mentionRoom: mentions.mentionRoom
                )
            case .reply(let target):
                _ = try await client.sendTextMessage(
                    roomUuid: roomId,
                    plain: text,
                    html: nil,
                    replyToUuid: target.id,
                    threadRootUuid: target.threadRootId,
                    mentionUserIds: mentions.userIds,
                    mentionSpans: mentions.mentionSpans,
                    mentionRoom: mentions.mentionRoom
                )
            case .edit(let target):
                _ = try await client.editMessage(
                    roomUuid: roomId,
                    targetUuid: target.id,
                    plain: text,
                    html: nil,
                    mentionUserIds: mentions.userIds,
                    mentionSpans: mentions.mentionSpans,
                    preservedLinks: mentions.preservedLinks,
                    mentionRoom: mentions.mentionRoom
                )
            }
            guard self.sessionEpoch == capturedEpoch, self.selectedRoomId == roomId else { return }
            refreshCachedTimeline(for: roomId)
        } catch {
            if self.sessionEpoch == capturedEpoch,
               (roomDraftRevisions[roomId] ?? 0) == postClearRevision
            {
                persistDraft(roomId: roomId, text: text, mode: currentMode)
                if self.selectedRoomId == roomId {
                    composerText = text
                    composerMode = currentMode
                }
                if !submittedSelections.isEmpty {
                    pendingMentionsByScope[scopeKey] = submittedSelections
                }
            }
            errorBanner = describeError(error)
        }
    }

    /// Sends a local file attachment into `targetRoomId` (defaults to `selectedRoomId`).
    ///
    /// Holds security-scoped access across `client.sendMediaFile(...)`, during which Rust
    /// synchronously copies the bytes into the account-scoped `<account_dir>/outbox-media/<txn_id>`
    /// directory and reclaims that copy automatically on delivery, cancellation, or restart.
    /// When `expectedSessionEpoch` is supplied (e.g. from an async drag-and-drop callback),
    /// aborts if the session changed while the drop item resolved.
    @discardableResult
    public func sendAttachment(
        fileURL: URL,
        targetRoomId: String? = nil,
        expectedSessionEpoch: UInt64? = nil,
        threadRootId: String? = nil,
        replyToOverride: String? = nil,
        captionPlain: String? = nil,
        filenameOverride: String? = nil,
        inheritMainComposerMode: Bool = true,
        mentionOverrides: (userIds: [String], mentionRoom: Bool)? = nil,
        clearDraftRev: UInt64? = nil,
        expectedMembershipGen: Int64? = nil
    ) async -> Bool {
        if let expectedSessionEpoch, expectedSessionEpoch != sessionEpoch {
            return false
        }
        guard let client, let roomId = targetRoomId ?? selectedRoomId else { return false }
        let capturedEpoch = sessionEpoch
        let replyTo: String? = replyToOverride ?? {
            guard threadRootId == nil && inheritMainComposerMode else { return nil }
            if roomId == selectedRoomId, case .reply(let target) = composerMode { return target.id }
            return nil
        }()

        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { fileURL.stopAccessingSecurityScopedResource() }
        }

        let filename = filenameOverride ?? fileURL.lastPathComponent
        let mimeType = guessMimeType(for: fileURL)

        let captionMentions = mentionOverrides ?? captionPlain.map {
            let resolved = resolveMentions(in: $0, roomId: roomId, selections: [])
            return (userIds: resolved.userIds, mentionRoom: resolved.mentionRoom)
        } ?? (userIds: [], mentionRoom: false)

        do {
            _ = try await client.sendMediaFile(
                req: FfiSendMediaRequest(
                    roomUuid: roomId,
                    localPath: fileURL.path,
                    filename: filename,
                    mimeType: mimeType,
                    captionPlain: captionPlain,
                    isVoiceNote: false,
                    replyToUuid: replyTo,
                    threadRootUuid: threadRootId,
                    mentionUserIds: captionMentions.userIds,
                    mentionRoom: captionMentions.mentionRoom,
                    clearDraftRev: clearDraftRev,
                    expectedMembershipGen: expectedMembershipGen
                )
            )
            guard self.sessionEpoch == capturedEpoch, self.selectedRoomId == roomId else {
                return true
            }
            if threadRootId == nil && inheritMainComposerMode {
                composerMode = .normal
            }
            refreshCachedTimeline(for: roomId)
            if let threadRootId, case .thread(let openRoot) = inspectorMode, openRoot == threadRootId {
                refreshCachedThread(roomId: roomId, rootId: threadRootId)
            }
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    public func toggleReaction(on item: FfiTimelineItem, emoji: String) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            _ = try await client.toggleReaction(
                roomUuid: item.roomId,
                targetUuid: item.id,
                emojiKey: emoji
            )
            guard self.sessionEpoch == capturedEpoch, self.selectedRoomId == item.roomId else {
                return
            }
            reactionSendersCacheByEventId.removeValue(forKey: item.id)
            refreshTopReactionEmojis()
            refreshCachedTimeline(for: item.roomId)
            if case .thread(let rootId) = inspectorMode {
                refreshCachedThread(roomId: item.roomId, rootId: rootId)
            }
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func redact(
        item: FfiTimelineItem,
        expectedSessionEpoch: UInt64? = nil,
        expectedSelectedRoomId: String? = nil
    ) async {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
            return
        }
        if let expectedSelectedRoomId, selectedRoomId != expectedSelectedRoomId {
            return
        }
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            _ = try await client.redactMessage(
                roomUuid: item.roomId,
                targetUuid: item.id,
                reason: nil
            )
            guard self.sessionEpoch == capturedEpoch, self.selectedRoomId == item.roomId else {
                return
            }
            reactionSendersCacheByEventId.removeValue(forKey: item.id)
            refreshTopReactionEmojis()
            refreshCachedTimeline(for: item.roomId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    /// Retries a failed message (Rust `LocalStore` resolves by either `txn_id` or `local_echo_id`).
    public func retryFailedMessage(itemId: String) async {
        guard let client else { return }
        do {
            try await client.retryOutboxItem(txnUuid: itemId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    /// Cancels a failed message (Rust `LocalStore` resolves by either `txn_id` or `local_echo_id`).
    public func cancelFailedMessage(itemId: String) async {
        guard let client else { return }
        do {
            try await client.cancelOutboxItem(txnUuid: itemId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    // MARK: - Threads & Inspector

    private func threadDraftKey(roomId: String, rootId: String) -> String {
        "\(roomId)|\(rootId)"
    }

    private func saveThreadDraft(roomId: String, rootId: String, text: String, immediate: Bool = false) {
        let key = threadDraftKey(roomId: roomId, rootId: rootId)
        let current = threadDrafts[key] ?? ""
        guard current != text else { return }
        if text.isEmpty {
            threadDrafts.removeValue(forKey: key)
        } else {
            threadDrafts[key] = text
        }
        threadDraftRevisions[key, default: 0] &+= 1
        persistThreadDraft(roomId: roomId, rootId: rootId, text: text, immediate: immediate)
    }

    private func persistThreadDraft(roomId: String, rootId: String, text: String, immediate: Bool) {
        let key = threadDraftKey(roomId: roomId, rootId: rootId)
        threadDraftSaveTasks.removeValue(forKey: key)?.cancel()
        if immediate {
            pendingThreadDraftSaves.removeValue(forKey: key)
            writeThreadDraftToStore(roomId: roomId, rootId: rootId, text: text)
            return
        }
        pendingThreadDraftSaves[key] = (roomId: roomId, rootId: rootId, text: text)
        let capturedEpoch = sessionEpoch
        threadDraftSaveTasks[key] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, self.sessionEpoch == capturedEpoch else { return }
            self.flushPendingThreadDraft(forKey: key)
        }
    }

    private func cancelPendingThreadDraft(roomId: String, rootId: String) {
        let key = threadDraftKey(roomId: roomId, rootId: rootId)
        threadDraftSaveTasks.removeValue(forKey: key)?.cancel()
        pendingThreadDraftSaves.removeValue(forKey: key)
    }

    private func threadInFlightKey(roomId: String, roomGen: UInt64, rootId: String) -> String {
        "\(roomId)|\(roomGen)|\(rootId)"
    }

    private func mainInFlightKey(roomId: String, roomGen: UInt64) -> String {
        "\(roomId)|\(roomGen)"
    }

    private func shouldSuppressMainDraft(forRoomId roomId: String) -> Bool {
        let currentGen = roomLifetimeGenByRoomId[roomId] ?? 0
        let key = mainInFlightKey(roomId: roomId, roomGen: currentGen)
        guard (inFlightMainAttachmentCounts[key] ?? 0) > 0,
              let suppressedDraftRev = inFlightMainSuppressedDraftRevByKey[key]
        else { return false }
        return (latestPersistedMainDraftRevByRoomId[roomId] ?? suppressedDraftRev) <= suppressedDraftRev
    }

    private func sanitizingInFlightMainDraft(_ room: FfiRoomSummary) -> FfiRoomSummary {
        guard room.draftText != nil, shouldSuppressMainDraft(forRoomId: room.id) else {
            return room
        }
        var copy = room
        copy.draftText = nil
        return copy
    }

    private func evictThreadDrafts(forRoomId roomId: String) {
        roomLifetimeGenByRoomId[roomId, default: 0] &+= 1
        latestPersistedMainDraftRevByRoomId.removeValue(forKey: roomId)
        let prefix = "\(roomId)|"
        for key in Array(threadDraftSaveTasks.keys) where key.hasPrefix(prefix) {
            threadDraftSaveTasks.removeValue(forKey: key)?.cancel()
        }
        for key in Array(pendingThreadDraftSaves.keys) where key.hasPrefix(prefix) {
            pendingThreadDraftSaves.removeValue(forKey: key)
        }
        for key in Array(threadDrafts.keys) where key.hasPrefix(prefix) {
            threadDrafts.removeValue(forKey: key)
        }
        for key in Array(inFlightThreadAttachmentCounts.keys) where key.hasPrefix(prefix) {
            inFlightThreadAttachmentCounts.removeValue(forKey: key)
        }
        for key in Array(inFlightMainAttachmentCounts.keys) where key.hasPrefix(prefix) {
            inFlightMainAttachmentCounts.removeValue(forKey: key)
        }
        for key in Array(inFlightMainSuppressedDraftRevByKey.keys) where key.hasPrefix(prefix) {
            inFlightMainSuppressedDraftRevByKey.removeValue(forKey: key)
        }
        if selectedRoomId == roomId, case .thread = inspectorMode {
            threadComposerText = ""
        }
    }

    private func flushPendingThreadDraft(forKey key: String) {
        threadDraftSaveTasks.removeValue(forKey: key)?.cancel()
        guard let pending = pendingThreadDraftSaves.removeValue(forKey: key) else { return }
        writeThreadDraftToStore(roomId: pending.roomId, rootId: pending.rootId, text: pending.text)
    }

    private func flushPendingThreadDraftNow() {
        flushAllPendingThreadDraftsNow()
    }

    private func flushAllPendingThreadDraftsNow() {
        for task in threadDraftSaveTasks.values {
            task.cancel()
        }
        threadDraftSaveTasks.removeAll()
        let pendingAll = pendingThreadDraftSaves
        pendingThreadDraftSaves.removeAll()
        for pending in pendingAll.values {
            writeThreadDraftToStore(roomId: pending.roomId, rootId: pending.rootId, text: pending.text)
        }
    }

    @discardableResult
    private func writeThreadDraftToStore(roomId: String, rootId: String, text: String) -> UInt64 {
        guard let client else { return 0 }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? client.clearThreadDraft(roomUuid: roomId, threadRootUuid: rootId)
            return 0
        } else {
            return (try? client.saveThreadDraft(roomUuid: roomId, threadRootUuid: rootId, text: text)) ?? 0
        }
    }

    private func loadThreadDraft(roomId: String, rootId: String) -> String {
        let key = threadDraftKey(roomId: roomId, rootId: rootId)
        if let cached = threadDrafts[key] {
            return cached
        }
        let currentGen = roomLifetimeGenByRoomId[roomId] ?? 0
        let inFlightKey = threadInFlightKey(roomId: roomId, roomGen: currentGen, rootId: rootId)
        if (inFlightThreadAttachmentCounts[inFlightKey] ?? 0) > 0 {
            return ""
        }
        if let stored = try? client?.getThreadDraft(roomUuid: roomId, threadRootUuid: rootId),
           !stored.isEmpty
        {
            threadDrafts[key] = stored
            return stored
        }
        return ""
    }

    public func onThreadComposerTextChanged(_ text: String, edit: TextEditRange? = nil) {
        let oldText = threadComposerText
        threadComposerText = text
        if let roomId = selectedRoomId, case .thread(let rootId) = inspectorMode {
            let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: rootId)
            if let existing = pendingMentionsByScope[scopeKey], !existing.isEmpty {
                let reconciled = MentionParser.reconcileSelections(
                    existing,
                    from: oldText,
                    to: text,
                    edit: edit
                )
                if reconciled.isEmpty {
                    pendingMentionsByScope.removeValue(forKey: scopeKey)
                } else {
                    pendingMentionsByScope[scopeKey] = reconciled
                }
            }
            saveThreadDraft(roomId: roomId, rootId: rootId, text: text)
        }
    }

    private func threadReadKey(roomId: String, rootId: String) -> String {
        "\(roomId)|\(rootId)"
    }

    public func setForegroundActive(_ active: Bool) {
        isForegroundActive = active
        if active,
           let roomId = selectedRoomId,
           case .thread(let rootId) = inspectorMode
        {
            maybeMarkOpenThreadRead(roomId: roomId, rootId: rootId)
        }
    }

    public func closeThread() {
        if let roomId = selectedRoomId, case .thread(let prevRoot) = inspectorMode {
            saveThreadDraft(roomId: roomId, rootId: prevRoot, text: threadComposerText, immediate: true)
            let key = threadReadKey(roomId: roomId, rootId: prevRoot)
            lastMarkedThreadReadByKey.removeValue(forKey: key)
            inFlightThreadReadKeys.remove(key)
        }
        flushPendingThreadDraftNow()
        if case .thread = inspectorMode {
            inspectorMode = .none
        }
        threadItems = []
        threadComposerText = ""
    }

    /// Posts a thread-scoped read receipt (`m.read` with `thread_id`) for the newest `.sent` reply
    /// in the currently open thread when the app is foreground-active, in Chats (not Activity),
    /// and not covered by the full-screen Call Stage.
    public func maybeMarkOpenThreadRead(roomId: String, rootId: String) {
        guard isForegroundActive,
              !isActivitySectionActive,
              !isSpacesSectionActive,
              callSurfaceMode != .stage,
              let client,
              selectedRoomId == roomId,
              case .thread(let activeRoot) = inspectorMode,
              activeRoot == rootId,
              (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0
        else { return }

        guard let latestReply = threadItems.last(where: {
            $0.roomId == roomId && $0.sendState == .sent && $0.id != rootId
        }) else { return }

        let key = threadReadKey(roomId: roomId, rootId: rootId)
        guard lastMarkedThreadReadByKey[key] != latestReply.id,
              !inFlightThreadReadKeys.contains(key)
        else { return }

        inFlightThreadReadKeys.insert(key)
        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        var targetEventId = latestReply.id

        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.sessionEpoch == capturedEpoch {
                    self.inFlightThreadReadKeys.remove(key)
                }
            }
            while true {
                do {
                    try await client.markRead(
                        roomUuid: roomId,
                        eventUuid: targetEventId,
                        private: false,
                        threadRootUuid: rootId
                    )
                    guard self.sessionEpoch == capturedEpoch else { return }
                    self.lastMarkedThreadReadByKey[key] = targetEventId
                    guard self.isForegroundActive,
                          !self.isActivitySectionActive,
                          self.callSurfaceMode != .stage,
                          self.roomSelectionEpoch == capturedSelection,
                          self.selectedRoomId == roomId,
                          case .thread(let currentRoot) = self.inspectorMode,
                          currentRoot == rootId,
                          let newerReply = self.threadItems.last(where: {
                              $0.roomId == roomId && $0.sendState == .sent && $0.id != rootId
                          }),
                          newerReply.id != targetEventId,
                          self.lastMarkedThreadReadByKey[key] != newerReply.id
                    else { return }
                    targetEventId = newerReply.id
                } catch {
                    // Non-fatal: `defer` clears `inFlightThreadReadKeys` so the next update/foreground retries.
                    return
                }
            }
        }
    }

    public func openThread(rootMessageId: String) {
        guard let roomId = selectedRoomId else { return }
        if case .thread(let prevRoot) = inspectorMode, prevRoot != rootMessageId {
            saveThreadDraft(roomId: roomId, rootId: prevRoot, text: threadComposerText, immediate: true)
            let prevKey = threadReadKey(roomId: roomId, rootId: prevRoot)
            lastMarkedThreadReadByKey.removeValue(forKey: prevKey)
            inFlightThreadReadKeys.remove(prevKey)
        }
        flushPendingThreadDraftNow()
        inspectorMode = .thread(rootMessageId: rootMessageId)
        threadComposerText = loadThreadDraft(roomId: roomId, rootId: rootMessageId)
        refreshCachedThread(roomId: roomId, rootId: rootMessageId)
        Task {
            await hydrateThreadReplies(roomId: roomId, rootId: rootMessageId)
        }
    }

    public func toggleInspector(_ mode: InspectorMode) {
        if let roomId = selectedRoomId, case .thread(let prevRoot) = inspectorMode {
            saveThreadDraft(roomId: roomId, rootId: prevRoot, text: threadComposerText, immediate: true)
            if inspectorMode == mode || mode != .thread(rootMessageId: prevRoot) {
                let key = threadReadKey(roomId: roomId, rootId: prevRoot)
                lastMarkedThreadReadByKey.removeValue(forKey: key)
                inFlightThreadReadKeys.remove(key)
            }
        }
        flushPendingThreadDraftNow()
        if inspectorMode == mode {
            inspectorMode = .none
            threadComposerText = ""
        } else {
            inspectorMode = mode
            if case .thread(let rootId) = mode, let roomId = selectedRoomId {
                threadComposerText = loadThreadDraft(roomId: roomId, rootId: rootId)
            } else {
                threadComposerText = ""
            }
            if mode == .roomInfo, let roomId = selectedRoomId {
                Task { await loadMembers(for: roomId) }
                scheduleInspectorDirectPeerProfileLoad(for: roomId)
                refreshSharedContentCounts(for: roomId)
            } else if mode == .sharedMedia, let roomId = selectedRoomId {
                refreshSharedContentCounts(for: roomId)
                loadSharedContent(for: roomId, kind: sharedContentTab, reset: true)
            } else {
                inspectorDirectPeerProfileTask?.cancel()
                inspectorDirectPeerProfileTask = nil
                inspectorDirectPeerProfileRequestEpoch &+= 1
                isLoadingInspectorDirectPeerProfile = false
            }
        }
    }

    public func refreshCachedThread(roomId: String, rootId: String) {
        guard let client, selectedRoomId == roomId else { return }
        do {
            threadItems = try client.cachedThread(
                roomUuid: roomId,
                threadRootUuid: rootId,
                limit: 200
            )
            maybeMarkOpenThreadRead(roomId: roomId, rootId: rootId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func hydrateThreadReplies(roomId: String, rootId: String) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        do {
            _ = try await client.fetchThreadReplies(
                roomUuid: roomId,
                rootUuid: rootId,
                fromToken: nil,
                limit: 50
            )
            guard self.sessionEpoch == capturedEpoch,
                  self.selectedRoomId == roomId,
                  case .thread(let activeRoot) = inspectorMode,
                  activeRoot == rootId
            else { return }
            refreshCachedThread(roomId: roomId, rootId: rootId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func sendThreadReply() async {
        guard let client,
              let roomId = selectedRoomId,
              case .thread(let rootId) = inspectorMode
        else { return }
        let capturedEpoch = sessionEpoch

        let rawThreadText = threadComposerText
        let text = rawThreadText.trimmingCharacters(in: .whitespacesAndNewlines)
        let draftKey = threadDraftKey(roomId: roomId, rootId: rootId)
        let scopeKey = stagingScopeKey(roomId: roomId, threadRootId: rootId)
        let peekedStaged = stagedAttachmentsByRoom[scopeKey] ?? []
        guard !text.isEmpty || !peekedStaged.isEmpty else { return }

        var precheckedBatchMembershipGen: Int64?
        if !peekedStaged.isEmpty {
            let currentThreadDraftRev = threadDraftRevisions[draftKey] ?? 0
            do {
                guard let currentGen = try client.roomMembershipGen(roomUuid: roomId) else {
                    if peekedStaged.contains(where: { $0.preservedRestoredDraftRev == currentThreadDraftRev }) {
                        try client.clearThreadDraft(roomUuid: roomId, threadRootUuid: rootId)
                        cancelPendingThreadDraft(roomId: roomId, rootId: rootId)
                        threadDrafts.removeValue(forKey: draftKey)
                        threadComposerText = ""
                        pendingMentionsByScope.removeValue(forKey: scopeKey)
                        threadDraftRevisions[draftKey, default: 0] &+= 1
                    }
                    let discarded = stagedAttachmentsByRoom.removeValue(forKey: scopeKey) ?? []
                    cleanupTempAttachments(discarded)
                    return
                }
                if peekedStaged.contains(where: \.hasPreservedSendContext) {
                    let failedAll = peekedStaged.filter(\.hasPreservedSendContext)
                    let staleFailed = failedAll.filter {
                        $0.preservedMembershipGen != nil && $0.preservedMembershipGen != currentGen
                    }
                    let validFailed = failedAll.filter {
                        $0.preservedMembershipGen == nil || $0.preservedMembershipGen == currentGen
                    }
                    if !staleFailed.isEmpty {
                        if staleFailed.contains(where: { $0.preservedRestoredDraftRev == currentThreadDraftRev }) {
                            try client.clearThreadDraft(roomUuid: roomId, threadRootUuid: rootId)
                            cancelPendingThreadDraft(roomId: roomId, rootId: rootId)
                            threadDrafts.removeValue(forKey: draftKey)
                            threadComposerText = ""
                            pendingMentionsByScope.removeValue(forKey: scopeKey)
                            threadDraftRevisions[draftKey, default: 0] &+= 1
                        }
                        let draftAttachments = peekedStaged.filter { !$0.hasPreservedSendContext }
                        let surviving = validFailed + draftAttachments
                        if surviving.isEmpty {
                            stagedAttachmentsByRoom.removeValue(forKey: scopeKey)
                        } else {
                            stagedAttachmentsByRoom[scopeKey] = surviving
                        }
                        cleanupTempAttachments(staleFailed)
                        if validFailed.isEmpty {
                            return
                        }
                    }
                }
                precheckedBatchMembershipGen = currentGen
            } catch {
                errorBanner = describeError(error)
                return
            }
        }
        let staged = stagedAttachmentsByRoom.removeValue(forKey: scopeKey) ?? []

        let hasPreservedContext = staged.contains(where: { $0.hasPreservedSendContext })
        if !staged.isEmpty && hasPreservedContext {
            let failedBatch = staged.filter(\.hasPreservedSendContext)
            let draftAttachments = staged.filter { !$0.hasPreservedSendContext }
            if !draftAttachments.isEmpty {
                stagedAttachmentsByRoom[scopeKey] = draftAttachments
            }
            let currentRev = threadDraftRevisions[draftKey] ?? 0
            let draftOwnerId: UUID? = failedBatch.first(where: { $0.preservedRestoredDraftRev == currentRev })?.id
            let consumeRestoredDraft = draftOwnerId != nil
            var postClearRetryRev: UInt64?
            var retryOwnerClearDraftRev: UInt64 = 0
            var consumedRetrySelections: [SelectedMention] = []
            if consumeRestoredDraft,
               let ownerAtt = failedBatch.first(where: { $0.id == draftOwnerId })
            {
                consumedRetrySelections = pendingMentionsByScope.removeValue(forKey: scopeKey) ?? []
                cancelPendingThreadDraft(roomId: roomId, rootId: rootId)
                if let existingRev = ownerAtt.preservedRestoredPersistedDraftRev, existingRev > 0 {
                    retryOwnerClearDraftRev = existingRev
                } else if let cap = ownerAtt.preservedCaption, !cap.isEmpty {
                    retryOwnerClearDraftRev = writeThreadDraftToStore(roomId: roomId, rootId: rootId, text: cap)
                }
                // Clear optimistic editor state only; let Rust's `clearDraftRev` clear the durable
                // SQLite thread draft atomically when the owning attachment commits to the outbox.
                threadComposerText = ""
                threadDrafts.removeValue(forKey: draftKey)
                threadDraftRevisions[draftKey, default: 0] &+= 1
                postClearRetryRev = threadDraftRevisions[draftKey] ?? 0
            }
            let capturedRetryRoomGen = roomLifetimeGenByRoomId[roomId] ?? 0
            guard let batchMembershipGen = precheckedBatchMembershipGen else {
                cleanupTempAttachments(failedBatch)
                return
            }
            let retryInFlightKey = threadInFlightKey(roomId: roomId, roomGen: capturedRetryRoomGen, rootId: rootId)
            inFlightThreadAttachmentCounts[retryInFlightKey, default: 0] += 1
            defer {
                if self.sessionEpoch == capturedEpoch,
                   (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRetryRoomGen,
                   let current = inFlightThreadAttachmentCounts[retryInFlightKey]
                {
                    if current <= 1 {
                        inFlightThreadAttachmentCounts.removeValue(forKey: retryInFlightKey)
                    } else {
                        inFlightThreadAttachmentCounts[retryInFlightKey] = current - 1
                    }
                }
            }
            var remaining = failedBatch
            for att in failedBatch {
                guard self.sessionEpoch == capturedEpoch,
                      (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRetryRoomGen
                else {
                    cleanupTempAttachments(remaining)
                    break
                }
                let attClearDraftRev: UInt64? = {
                    if att.id == draftOwnerId && retryOwnerClearDraftRev > 0 {
                        return retryOwnerClearDraftRev
                    }
                    if att.preservedRestoredClearedEditor,
                       let ownedPersistedRev = att.preservedRestoredPersistedDraftRev,
                       ownedPersistedRev > 0
                    {
                        return ownedPersistedRev
                    }
                    return nil
                }()
                let ok = await sendAttachment(
                    fileURL: att.fileURL,
                    targetRoomId: roomId,
                    expectedSessionEpoch: capturedEpoch,
                    threadRootId: rootId,
                    replyToOverride: nil,
                    captionPlain: att.preservedCaption,
                    filenameOverride: att.filename,
                    inheritMainComposerMode: false,
                    mentionOverrides: (
                        userIds: att.preservedMentionUserIds,
                        mentionRoom: att.preservedMentionRoom
                    ),
                    clearDraftRev: attClearDraftRev,
                    expectedMembershipGen: batchMembershipGen
                )
                if ok {
                    remaining.removeFirst()
                    cleanupTempAttachmentIfNeeded(att)
                } else {
                    if self.sessionEpoch == capturedEpoch,
                       (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRetryRoomGen,
                       isRoomMembershipStillValid(client: client, roomId: roomId, expectedGen: batchMembershipGen)
                    {
                        let hasNewerStaged = !(stagedAttachmentsByRoom[scopeKey]?.isEmpty ?? true)
                        if consumeRestoredDraft,
                           let ownerIdx = remaining.firstIndex(where: { $0.id == draftOwnerId })
                        {
                            let owner = remaining[ownerIdx]
                            let draftUnchanged = postClearRetryRev.map {
                                (threadDraftRevisions[draftKey] ?? 0) == $0
                            } ?? false
                            if draftUnchanged,
                               !hasNewerStaged,
                               let restoredText = owner.preservedCaption,
                               !restoredText.isEmpty
                            {
                                cancelPendingThreadDraft(roomId: roomId, rootId: rootId)
                                let restoredPersistedRev = writeThreadDraftToStore(
                                    roomId: roomId,
                                    rootId: rootId,
                                    text: restoredText
                                )
                                threadDrafts[draftKey] = restoredText
                                threadDraftRevisions[draftKey, default: 0] &+= 1
                                if self.selectedRoomId == roomId,
                                   case .thread(let activeRoot) = inspectorMode,
                                   activeRoot == rootId
                                {
                                    threadComposerText = restoredText
                                }
                                if !consumedRetrySelections.isEmpty {
                                    pendingMentionsByScope[scopeKey] = consumedRetrySelections
                                }
                                remaining[ownerIdx] = owner.withPreservedContext(
                                    caption: owner.preservedCaption,
                                    mentionUserIds: owner.preservedMentionUserIds,
                                    mentionRoom: owner.preservedMentionRoom,
                                    isFailedRetry: true,
                                    membershipGen: owner.preservedMembershipGen ?? batchMembershipGen,
                                    restoredDraftRev: threadDraftRevisions[draftKey] ?? 0,
                                    restoredPersistedDraftRev: restoredPersistedRev,
                                    restoredClearedEditor: false
                                )
                            } else if retryOwnerClearDraftRev > 0 {
                                remaining[ownerIdx] = owner.withPreservedContext(
                                    caption: owner.preservedCaption,
                                    mentionUserIds: owner.preservedMentionUserIds,
                                    mentionRoom: owner.preservedMentionRoom,
                                    isFailedRetry: true,
                                    membershipGen: owner.preservedMembershipGen ?? batchMembershipGen,
                                    restoredDraftRev: nil,
                                    restoredPersistedDraftRev: retryOwnerClearDraftRev,
                                    restoredClearedEditor: true
                                )
                            }
                        }
                        var merged = remaining
                        if let newer = stagedAttachmentsByRoom[scopeKey] {
                            merged.append(contentsOf: newer)
                        }
                        stagedAttachmentsByRoom[scopeKey] = merged
                    } else {
                        cleanupTempAttachments(remaining)
                    }
                    break
                }
            }
            return
        }

        let rawSubmittedSelections = pendingMentionsByScope.removeValue(forKey: scopeKey) ?? []
        let (_, submittedSelections) = MentionParser.translateSelectionsForTrim(
            rawSubmittedSelections,
            in: rawThreadText
        )
        let threadMentions = resolveMentions(in: text, roomId: roomId, selections: submittedSelections)

        threadComposerText = ""
        cancelPendingThreadDraft(roomId: roomId, rootId: rootId)
        var submittedThreadDraftRev: UInt64 = 0
        if staged.isEmpty {
            saveThreadDraft(roomId: roomId, rootId: rootId, text: "", immediate: true)
        } else {
            if !rawThreadText.isEmpty {
                submittedThreadDraftRev = writeThreadDraftToStore(
                    roomId: roomId,
                    rootId: rootId,
                    text: rawThreadText
                )
            }
            // Clear optimistic in-memory draft only; let Rust's `clearDraftRev` consume the
            // durable SQLite thread draft atomically inside the outbox commit transaction so a
            // failed/aborted media send never loses the durable draft.
            threadDrafts.removeValue(forKey: draftKey)
            threadDraftRevisions[draftKey, default: 0] &+= 1
        }
        let postClearRevision = threadDraftRevisions[draftKey] ?? 0
        let capturedRoomGen = roomLifetimeGenByRoomId[roomId] ?? 0

        if !staged.isEmpty {
            guard let batchMembershipGen = precheckedBatchMembershipGen else {
                cleanupTempAttachments(staged)
                return
            }
            let inFlightKey = threadInFlightKey(roomId: roomId, roomGen: capturedRoomGen, rootId: rootId)
            inFlightThreadAttachmentCounts[inFlightKey, default: 0] += 1
            defer {
                if self.sessionEpoch == capturedEpoch,
                   (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRoomGen,
                   let current = inFlightThreadAttachmentCounts[inFlightKey]
                {
                    if current <= 1 {
                        inFlightThreadAttachmentCounts.removeValue(forKey: inFlightKey)
                    } else {
                        inFlightThreadAttachmentCounts[inFlightKey] = current - 1
                    }
                }
            }
            var remaining = staged
            for (index, att) in staged.enumerated() {
                guard self.sessionEpoch == capturedEpoch,
                      (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRoomGen
                else {
                    cleanupTempAttachments(remaining)
                    break
                }
                let caption = (index == 0 && !text.isEmpty) ? text : nil
                let ok = await sendAttachment(
                    fileURL: att.fileURL,
                    targetRoomId: roomId,
                    expectedSessionEpoch: capturedEpoch,
                    threadRootId: rootId,
                    replyToOverride: nil,
                    captionPlain: caption,
                    filenameOverride: att.filename,
                    mentionOverrides: (index == 0 && !text.isEmpty) ? (userIds: threadMentions.userIds, mentionRoom: threadMentions.mentionRoom) : (userIds: [], mentionRoom: false),
                    clearDraftRev: (index == 0 && submittedThreadDraftRev > 0) ? submittedThreadDraftRev : nil,
                    expectedMembershipGen: batchMembershipGen
                )
                if ok {
                    remaining.removeFirst()
                    cleanupTempAttachmentIfNeeded(att)
                } else {
                    if self.sessionEpoch == capturedEpoch,
                       (self.roomLifetimeGenByRoomId[roomId] ?? 0) == capturedRoomGen,
                       isRoomMembershipStillValid(client: client, roomId: roomId, expectedGen: batchMembershipGen)
                    {
                        let draftUnchanged = (threadDraftRevisions[draftKey] ?? 0) == postClearRevision
                        let hasNewerStaged = !(stagedAttachmentsByRoom[scopeKey]?.isEmpty ?? true)
                        let restoreCaptionToComposer =
                            index == 0 && !text.isEmpty && draftUnchanged && !hasNewerStaged
                        var restoredDraftRevForAtt: UInt64?
                        var restoredPersistedRevForAtt: UInt64?
                        if restoreCaptionToComposer {
                            cancelPendingThreadDraft(roomId: roomId, rootId: rootId)
                            let restoredPersistedRev = writeThreadDraftToStore(
                                roomId: roomId,
                                rootId: rootId,
                                text: text
                            )
                            threadDrafts[draftKey] = text
                            threadDraftRevisions[draftKey, default: 0] &+= 1
                            if self.selectedRoomId == roomId,
                               case .thread(let activeRoot) = inspectorMode,
                               activeRoot == rootId
                            {
                                threadComposerText = text
                            }
                            if !submittedSelections.isEmpty {
                                pendingMentionsByScope[scopeKey] = submittedSelections
                            }
                            restoredDraftRevForAtt = threadDraftRevisions[draftKey] ?? 0
                            restoredPersistedRevForAtt = restoredPersistedRev
                        }
                        if !remaining.isEmpty {
                            let preservedCap = (index == 0 && !text.isEmpty) ? text : nil
                            let preservedMentionUsers = (index == 0 && !text.isEmpty) ? threadMentions.userIds : []
                            let preservedMentionRm = (index == 0 && !text.isEmpty) ? threadMentions.mentionRoom : false
                            remaining[0] = remaining[0].withPreservedContext(
                                caption: preservedCap,
                                mentionUserIds: preservedMentionUsers,
                                mentionRoom: preservedMentionRm,
                                isFailedRetry: true,
                                membershipGen: batchMembershipGen,
                                restoredDraftRev: restoredDraftRevForAtt,
                                restoredPersistedDraftRev: restoredPersistedRevForAtt ?? (index == 0 && submittedThreadDraftRev > 0 ? submittedThreadDraftRev : nil),
                                restoredClearedEditor: !restoreCaptionToComposer && index == 0 && submittedThreadDraftRev > 0
                            )
                            if remaining.count > 1 {
                                for j in 1..<remaining.count {
                                    remaining[j] = remaining[j].withPreservedContext(
                                        caption: remaining[j].preservedCaption,
                                        mentionUserIds: remaining[j].preservedMentionUserIds,
                                        mentionRoom: remaining[j].preservedMentionRoom,
                                        isFailedRetry: true,
                                        membershipGen: batchMembershipGen
                                    )
                                }
                            }
                        }
                        var merged = remaining
                        if let newer = stagedAttachmentsByRoom[scopeKey] {
                            merged.append(contentsOf: newer)
                        }
                        stagedAttachmentsByRoom[scopeKey] = merged
                    } else {
                        cleanupTempAttachments(remaining)
                    }
                    break
                }
            }
            return
        }

        do {
            _ = try await client.sendTextMessage(
                roomUuid: roomId,
                plain: text,
                html: nil,
                replyToUuid: nil,
                threadRootUuid: rootId,
                mentionUserIds: threadMentions.userIds,
                mentionSpans: threadMentions.mentionSpans,
                mentionRoom: threadMentions.mentionRoom
            )
            guard self.sessionEpoch == capturedEpoch,
                  self.selectedRoomId == roomId,
                  case .thread(let activeRoot) = inspectorMode,
                  activeRoot == rootId
            else { return }
            refreshCachedThread(roomId: roomId, rootId: rootId)
        } catch {
            if self.sessionEpoch == capturedEpoch,
               (threadDraftRevisions[draftKey] ?? 0) == postClearRevision
            {
                saveThreadDraft(roomId: roomId, rootId: rootId, text: text)
                if self.selectedRoomId == roomId,
                   case .thread(let activeRoot) = inspectorMode,
                   activeRoot == rootId
                {
                    threadComposerText = text
                }
                if !submittedSelections.isEmpty {
                    pendingMentionsByScope[scopeKey] = submittedSelections
                }
            }
            errorBanner = describeError(error)
        }
    }

    /// Returns the active trailing `@query` for the main or thread composer, suppressing
    /// autocomplete when the trailing `@...` token is already an accepted `SelectedMention`.
    public func activeMentionQuery(
        in text: String,
        threadRootId: String? = nil
    ) -> MentionQuery? {
        let selections: [SelectedMention]
        if let roomId = selectedRoomId {
            let scope = stagingScopeKey(roomId: roomId, threadRootId: threadRootId)
            selections = pendingMentionsByScope[scope] ?? []
        } else {
            selections = []
        }
        return MentionParser.activeMentionQuery(in: text, selections: selections)
    }

    /// Applies an autocomplete mention selection into the main composer, binding the selection
    /// to its exact character occurrence in `composerText`.
    public func applyMention(_ candidate: MentionCandidate, query: MentionQuery) {
        guard let roomId = selectedRoomId else { return }
        let tokenOffset = composerText.distance(from: composerText.startIndex, to: query.range.lowerBound)
        let queryEndOffset = composerText.distance(from: composerText.startIndex, to: query.range.upperBound)
        let replacement = MentionParser.replacementText(for: candidate, in: composerText, query: query)
        let updated = MentionParser.applyingMention(candidate, to: composerText, query: query)
        onComposerTextChanged(
            updated,
            edit: TextEditRange(
                replacedRange: tokenOffset..<queryEndOffset,
                replacementLength: replacement.count
            )
        )
        let target: SelectedMention.Target
        switch candidate {
        case .room:
            target = .room
        case .member(let member):
            target = .actor(member.actorId)
        }
        let selection = SelectedMention(
            target: target,
            token: "@\(candidate.insertLabel)",
            location: tokenOffset
        )
        let scope = stagingScopeKey(roomId: roomId, threadRootId: nil)
        pendingMentionsByScope[scope, default: []].append(selection)
    }

    /// Applies an autocomplete mention selection into the thread composer, binding the selection
    /// to its exact character occurrence in `threadComposerText`.
    public func applyThreadMention(_ candidate: MentionCandidate, query: MentionQuery, rootId: String) {
        guard let roomId = selectedRoomId else { return }
        let tokenOffset = threadComposerText.distance(from: threadComposerText.startIndex, to: query.range.lowerBound)
        let queryEndOffset = threadComposerText.distance(from: threadComposerText.startIndex, to: query.range.upperBound)
        let replacement = MentionParser.replacementText(for: candidate, in: threadComposerText, query: query)
        let updated = MentionParser.applyingMention(candidate, to: threadComposerText, query: query)
        onThreadComposerTextChanged(
            updated,
            edit: TextEditRange(
                replacedRange: tokenOffset..<queryEndOffset,
                replacementLength: replacement.count
            )
        )
        let target: SelectedMention.Target
        switch candidate {
        case .room:
            target = .room
        case .member(let member):
            target = .actor(member.actorId)
        }
        let selection = SelectedMention(
            target: target,
            token: "@\(candidate.insertLabel)",
            location: tokenOffset
        )
        let scope = stagingScopeKey(roomId: roomId, threadRootId: rootId)
        pendingMentionsByScope[scope, default: []].append(selection)
    }

    /// Extracts canonical `m.mentions` (`user_ids` + `room`) and exact UTF-8 mention spans for
    /// an outgoing message or edit.
    public func resolveMentions(
        in text: String,
        roomId: String,
        selections: [SelectedMention]
    ) -> (
        userIds: [String],
        mentionSpans: [FfiMentionSpan],
        preservedLinks: [FfiLinkSpan],
        mentionRoom: Bool
    ) {
        let members = cachedMembersByRoom[roomId] ?? (selectedRoomId == roomId ? roomMembers : [])
        let room = rooms.first(where: { $0.id == roomId })
            ?? allNonArchivedRooms.first(where: { $0.id == roomId })
        let allowRoomMention = (room?.kind != .direct)
        return MentionParser.extractMentions(
            in: text,
            members: members,
            selections: selections,
            allowRoomMention: allowRoomMention
        )
    }

    /// Loads per-reaction sender attribution (who reacted to a message) on demand from Rust core.
    /// Participates in `activeProfileOperations` retirement tracking (clearing `ClientBox` before
    /// signalling `endProfileOperation`) and checks `sessionEpoch` so a stalled lookup cannot hold
    /// the old engine open across sign-out or server switch.
    private struct CachedReactionSendersEntry {
        let roomId: String
        let sessionEpoch: UInt64
        let reactionsSignature: String
        let senders: [FfiReactionSender]
    }

    private var reactionSendersCacheByEventId: [String: CachedReactionSendersEntry] = [:]

    public static func reactionsSignature(for reactions: [FfiReactionGroup]) -> String {
        reactions.map { group in
            let previews = group.previewSenders.joined(separator: ",")
            return "\(group.key)|\(group.count)|\(group.reactedByMe ? 1 : 0)|\(group.myReactionEventId ?? "")|\(previews)"
        }.joined(separator: ";")
    }

    public func invalidateReactionSendersCache(forRoom roomId: String? = nil) {
        guard let roomId else {
            reactionSendersCacheByEventId.removeAll()
        messageReadersCacheByKey.removeAll()
            return
        }
        reactionSendersCacheByEventId = reactionSendersCacheByEventId.filter { $0.value.roomId != roomId }
    }

    private func currentReactionsSignature(roomId: String, targetEventId: String) -> String? {
        if let item = timeline.first(where: { $0.roomId == roomId && $0.id == targetEventId })
            ?? threadItems.first(where: { $0.roomId == roomId && $0.id == targetEventId })
        {
            return Self.reactionsSignature(for: item.reactions)
        }
        return nil
    }

    public func cachedReactionSenders(
        for eventId: String,
        roomId: String? = nil,
        reactionsSignature: String? = nil
    ) -> [FfiReactionSender]? {
        guard let entry = reactionSendersCacheByEventId[eventId], entry.sessionEpoch == sessionEpoch else {
            return nil
        }
        if let roomId, entry.roomId != roomId {
            return nil
        }
        if let reactionsSignature, entry.reactionsSignature != reactionsSignature {
            return nil
        }
        return entry.senders
    }

    public func fetchMessageReactions(
        roomId: String,
        targetEventId: String,
        expectedReactionsSignature: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> [FfiReactionSender] {
        let resolvedSignature = expectedReactionsSignature ?? currentReactionsSignature(roomId: roomId, targetEventId: targetEventId)
        if !forceRefresh,
           let sig = resolvedSignature,
           let cached = cachedReactionSenders(for: targetEventId, roomId: roomId, reactionsSignature: sig)
        {
            return cached
        }
        guard sessionState == .signedIn, client != nil else { return [] }
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        let capturedSession = sessionEpoch
        guard let senders = try await clientBox.client?.listMessageReactions(
            roomUuid: roomId,
            targetUuid: targetEventId
        ) else {
            return []
        }
        guard sessionEpoch == capturedSession else {
            return []
        }
        if let sig = currentReactionsSignature(roomId: roomId, targetEventId: targetEventId) ?? resolvedSignature {
            reactionSendersCacheByEventId[targetEventId] = CachedReactionSendersEntry(
                roomId: roomId,
                sessionEpoch: capturedSession,
                reactionsSignature: sig,
                senders: senders
            )
        }
        return senders
    }

    public func loadMessageReactions(roomId: String, targetEventId: String) async -> [FfiReactionSender] {
        (try? await fetchMessageReactions(roomId: roomId, targetEventId: targetEventId, forceRefresh: true)) ?? []
    }

    // MARK: - Room Management & Directory

    public func setPinned(roomId: String, pinned: Bool) async {
        guard let client else { return }
        do {
            try await client.setRoomPinned(roomUuid: roomId, pinned: pinned)
            refreshCachedRooms()
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func setArchived(roomId: String, archived: Bool) async {
        guard let client else { return }
        do {
            try await client.setRoomArchived(roomUuid: roomId, archived: archived)
            refreshCachedRooms()
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func setMuted(roomId: String, muted: Bool) async {
        guard let client else { return }
        do {
            try await client.setRoomMuted(roomUuid: roomId, muted: muted)
            refreshCachedRooms()
        } catch {
            errorBanner = describeError(error)
        }
    }

    private func bumpRoomLifetimeEpoch(for roomId: String) {
        roomLifetimeEpochByRoom[roomId] = (roomLifetimeEpochByRoom[roomId] ?? 0) &+ 1
    }

    private func decrementRoomLifecycleInFlight(for roomId: String) {
        let next = (roomLifecycleInFlightCountByRoom[roomId] ?? 1) - 1
        if next <= 0 {
            roomLifecycleInFlightCountByRoom.removeValue(forKey: roomId)
        } else {
            roomLifecycleInFlightCountByRoom[roomId] = next
        }
    }

    private func decrementLocalMarkUnreadInFlight(for roomId: String) {
        let next = (localMarkUnreadInFlightCountByRoom[roomId] ?? 1) - 1
        if next <= 0 {
            localMarkUnreadInFlightCountByRoom.removeValue(forKey: roomId)
        } else {
            localMarkUnreadInFlightCountByRoom[roomId] = next
        }
    }

    private func enqueueMarkedUnreadMutation(
        roomId: String,
        onComplete: (@MainActor () -> Void)? = nil,
        operation: @escaping @MainActor () async -> Void
    ) async {
        guard (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0 else {
            onComplete?()
            return
        }
        let token = UUID()
        let previous = markedUnreadTaskByRoom[roomId]?.task
        let task = Task { @MainActor [weak self] in
            await previous?.value
            if let self, (self.roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0 {
                await operation()
            }
            onComplete?()
            if let self, self.markedUnreadTaskByRoom[roomId]?.token == token {
                self.markedUnreadTaskByRoom.removeValue(forKey: roomId)
            }
        }
        markedUnreadTaskByRoom[roomId] = (token, task)
        await task.value
    }

    /// Explicitly marks or clears a chat's local unread flag (`6.5`), keeping it persisted in
    /// Rust SQLite across restarts and reflected in the Unread filter and Dock badge.
    public func setMarkedUnread(roomId: String, markedUnread: Bool) async {
        guard client != nil, (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0 else { return }
        let capturedEpoch = sessionEpoch
        let capturedRoomLifetime = roomLifetimeEpochByRoom[roomId] ?? 0
        if markedUnread {
            bumpManualUnreadEpoch(for: roomId)
            localMarkUnreadInFlightCountByRoom[roomId, default: 0] += 1
            await enqueueMarkedUnreadMutation(
                roomId: roomId,
                onComplete: { [weak self] in
                    guard let self, self.sessionEpoch == capturedEpoch else { return }
                    self.decrementLocalMarkUnreadInFlight(for: roomId)
                }
            ) { [weak self] in
                guard let self,
                      let client = self.client,
                      self.sessionEpoch == capturedEpoch,
                      (self.roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime,
                      (self.roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0
                else { return }
                do {
                    try await client.setRoomMarkedUnread(roomUuid: roomId, markedUnread: true)
                    guard self.sessionEpoch == capturedEpoch,
                          (self.roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime
                    else { return }
                    self.refreshCachedRooms(reconcileActiveRoomReadState: false)
                } catch {
                    if self.sessionEpoch == capturedEpoch {
                        self.errorBanner = self.describeError(error)
                    }
                }
            }
            return
        }

        // Wait for any in-flight local SQLite unread mutation without placing this network
        // `markRoomAsRead` into `markedUnreadTaskByRoom`, so a stalled network call never blocks
        // a subsequent local `Mark as Unread`.
        let capturedManualUnreadEpoch = manualUnreadEpoch(for: roomId)
        await markedUnreadTaskByRoom[roomId]?.task.value
        guard sessionEpoch == capturedEpoch,
              (roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime,
              (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0,
              self.manualUnreadEpoch(for: roomId) == capturedManualUnreadEpoch,
              let client = self.client
        else { return }
        do {
            let confirmedRead = try await client.markRoomAsRead(roomUuid: roomId)
            guard sessionEpoch == capturedEpoch,
                  (roomLifetimeEpochByRoom[roomId] ?? 0) == capturedRoomLifetime,
                  (roomLifecycleInFlightCountByRoom[roomId] ?? 0) == 0,
                  self.manualUnreadEpoch(for: roomId) == capturedManualUnreadEpoch
            else { return }
            refreshCachedRooms(reconcileActiveRoomReadState: false)
            let refreshedRoom = allJoinedRoomsById[roomId]
                ?? allNonArchivedRooms.first(where: { $0.id == roomId })
                ?? rooms.first(where: { $0.id == roomId })
            if confirmedRead,
               let refreshedRoom,
               refreshedRoom.unreadCount == 0,
               !refreshedRoom.isMarkedUnread
            {
                if roomId == selectedRoomId {
                    unreadDividerBeforeEventId = nil
                    pendingUnreadOpenState = nil
                }
                onRoomMarkedRead?(roomId)
            }
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    /// Forwards a sent, non-redacted message (text or media) to `targetRoomId` via Rust outbox.
    @discardableResult
    public func forwardMessage(_ item: FfiTimelineItem, to targetRoomId: String) async -> Bool {
        guard let client, !item.isRedacted, item.sendState == .sent else { return false }
        let capturedEpoch = sessionEpoch
        do {
            _ = try await client.forwardMessage(
                sourceRoomUuid: item.roomId,
                messageUuid: item.id,
                targetRoomUuid: targetRoomId
            )
            guard sessionEpoch == capturedEpoch else { return false }
            refreshCachedRooms(reconcileActiveRoomReadState: false)
            if targetRoomId == selectedRoomId {
                refreshCachedTimeline(for: targetRoomId)
            }
            return true
        } catch {
            if sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
            return false
        }
    }

    /// Cancels an active media upload or download transfer by `transferId`.
    @discardableResult
    public func cancelMediaTransfer(transferId: String) async -> Bool {
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        do {
            let cancelled = try await client.cancelMediaTransfer(transferId: transferId)
            if sessionEpoch == capturedEpoch, cancelled {
                activeMediaTransfers.removeValue(forKey: transferId)
            }
            return cancelled
        } catch {
            return false
        }
    }

    /// Returns active download progress (if any) for `(mxcUri, thumbWidth, thumbHeight)`.
    public func activeDownloadProgress(
        mxcUri: String,
        thumbWidth: UInt32? = nil,
        thumbHeight: UInt32? = nil
    ) -> MediaTransferProgress? {
        let cacheKey = "\(mxcUri)|\(thumbWidth ?? 0)x\(thumbHeight ?? 0)"
        guard let transferId = downloadTransferIdByCacheKey[cacheKey] else { return nil }
        return activeMediaTransfers[transferId]
    }

    /// Cancels an active media download for `(mxcUri, thumbWidth, thumbHeight)` if one is in flight.
    @discardableResult
    public func cancelMediaDownload(
        mxcUri: String,
        thumbWidth: UInt32? = nil,
        thumbHeight: UInt32? = nil
    ) async -> Bool {
        let cacheKey = "\(mxcUri)|\(thumbWidth ?? 0)x\(thumbHeight ?? 0)"
        guard let transferId = downloadTransferIdByCacheKey[cacheKey] else { return false }
        return await cancelMediaTransfer(transferId: transferId)
    }

    /// Resolves a human-readable sender display name for an actor ID using the message's own
    /// `senderName`, cached `roomMembers`, `myProfile`, or the DM room title before falling back
    /// to an abbreviated UUID prefix.
    public func displayName(for actorId: String, fallback: String? = nil) -> String {
        if let fallback {
            let trimmed = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let memberName = roomMembersByActorId[actorId]?.displayName {
            let trimmed = memberName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if actorId == myProfile?.id, let selfName = myProfile?.displayName {
            let trimmed = selfName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let room = selectedRoom, room.kind == .direct, actorId != myProfile?.id {
            let trimmed = room.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "Unknown person"
    }

    /// Resolves an actor's `mxc://` avatar URI from `roomMembers`, `myProfile`, or DM room summary.
    public func avatarMxc(for actorId: String) -> String? {
        if let memberAvatar = roomMembersByActorId[actorId]?.avatarMxc,
           !memberAvatar.isEmpty
        {
            return memberAvatar
        }
        if actorId == myProfile?.id,
           let selfAvatar = myProfile?.avatarMxcUri,
           !selfAvatar.isEmpty
        {
            return selfAvatar
        }
        if let room = selectedRoom,
           room.kind == .direct,
           actorId != myProfile?.id,
           let roomAvatar = room.avatarMxc,
           !roomAvatar.isEmpty
        {
            return roomAvatar
        }
        return nil
    }

    /// Resolves a room's `mxc://` avatar URI. For Direct Messages without an explicit room avatar,
    /// falls back to the other participant's avatar from cached room members.
    public func roomAvatarMxc(for room: FfiRoomSummary) -> String? {
        if let direct = room.avatarMxc, !direct.isEmpty {
            return direct
        }
        guard room.kind == .direct else { return nil }
        let members = cachedMembersByRoom[room.id]
            ?? (selectedRoomId == room.id ? roomMembers : nil)
        guard let members else { return nil }
        let selfId = myActorId ?? myProfile?.id
        if let peer = members.first(where: { $0.actorId != selfId }),
           let avatar = peer.avatarMxc,
           !avatar.isEmpty
        {
            return avatar
        }
        return nil
    }

    public func loadMembers(for roomId: String, silent: Bool = false) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        do {
            let members = try await client.listMembers(roomUuid: roomId)
            guard self.sessionEpoch == capturedEpoch else { return }
            cachedMembersByRoom[roomId] = members
            if activeCall?.roomId == roomId && !callParticipants.isEmpty {
                callParticipants = enrichCallParticipants(callParticipants, roomId: roomId)
            }
            guard self.roomSelectionEpoch == capturedSelection,
                  self.selectedRoomId == roomId
            else { return }
            roomMembers = members
            roomMembersByActorId = Dictionary(
                members.map { ($0.actorId, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
        } catch {
            if !silent && self.sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    public func leaveCurrentRoom() async {
        guard let roomId = selectedRoomId else { return }
        await leaveRoom(roomId: roomId, expectedSessionEpoch: sessionEpoch)
    }

    public func leaveRoom(roomId: String, expectedSessionEpoch: UInt64? = nil) async {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
            return
        }
        guard client != nil else { return }
        let capturedEpoch = sessionEpoch
        roomLifecycleInFlightCountByRoom[roomId, default: 0] += 1
        defer {
            if self.sessionEpoch == capturedEpoch {
                self.decrementRoomLifecycleInFlight(for: roomId)
            }
        }
        bumpRoomLifetimeEpoch(for: roomId)
        if activeCall?.roomId == roomId {
            await leaveActiveCall()
            guard self.sessionEpoch == capturedEpoch else { return }
        }
        while let pending = markedUnreadTaskByRoom[roomId] {
            await pending.task.value
            if markedUnreadTaskByRoom[roomId]?.token == pending.token {
                break
            }
        }
        guard self.sessionEpoch == capturedEpoch, let client = self.client else { return }
        do {
            try await client.leaveRoom(roomUuid: roomId)
            guard self.sessionEpoch == capturedEpoch else { return }
            allJoinedRoomsById.removeValue(forKey: roomId)
            evictThreadDrafts(forRoomId: roomId)
            if incomingCall?.roomId == roomId {
                dismissIncomingCall()
            }
            if selectedRoomId == roomId {
                clearSelectedRoomState()
            }
            refreshCachedRooms()
        } catch {
            if self.sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    // MARK: - LiveKit Audio/Video Calls & Teams-Style Screen Sharing (WP-M3)

    private func dismissIncomingCall() {
        incomingCallExpiryTask?.cancel()
        incomingCallExpiryTask = nil
        incomingCall = nil
    }

    private func scheduleIncomingCallExpiry(for ring: IncomingCallRing) {
        incomingCallExpiryTask?.cancel()
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let remainingMs = max(0, ring.expiresAtMs - nowMs)
        let targetEventId = ring.eventId
        let targetRoomId = ring.roomId
        incomingCallExpiryTask = Task { @MainActor [weak self] in
            if remainingMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remainingMs) &* 1_000_000)
            }
            guard !Task.isCancelled, let self else { return }
            if let current = self.incomingCall,
               current.roomId == targetRoomId && current.eventId == targetEventId
            {
                self.incomingCall = nil
                self.incomingCallExpiryTask = nil
            }
        }
    }

    /// Extracts the canonical lowercase actor UUID from a MatrixRTC / LiveKit participant identity
    /// such as `@<actor_uuid>:alkem.io:<device>`, `@<actor_uuid>:alkem.io`, or `<actor_uuid>`.
    public static func extractActorId(fromCallIdentity identity: String) -> String? {
        let trimmed = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withoutAt = trimmed.hasPrefix("@") ? String(trimmed.dropFirst()) : trimmed
        let localpart = withoutAt.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first
            .map(String.init) ?? withoutAt
        let normalized = localpart.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return normalized.isEmpty ? nil : normalized
    }

    func enrichCallParticipants(
        _ participants: [CallParticipantState],
        roomId: String? = nil
    ) -> [CallParticipantState] {
        let targetRoomId = roomId ?? activeCall?.roomId ?? selectedRoomId
        let room: FfiRoomSummary? = targetRoomId.flatMap { id in
            allJoinedRoomsById[id] ?? rooms.first(where: { $0.id == id }) ?? allNonArchivedRooms.first(where: { $0.id == id })
        }
        let cachedMembers: [FfiRoomMember] = targetRoomId.flatMap { cachedMembersByRoom[$0] } ?? []
        let membersByActor: [String: FfiRoomMember] = Dictionary(
            cachedMembers.map { ($0.actorId.lowercased(), $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        return participants.map { p in
            if p.isLocal {
                return CallParticipantState(
                    id: p.id,
                    name: p.name,
                    isLocal: true,
                    isSpeaking: p.isSpeaking,
                    isMuted: p.isMuted,
                    hasCamera: p.hasCamera,
                    hasScreenShare: p.hasScreenShare,
                    cameraVideoTrack: p.cameraVideoTrack,
                    screenShareVideoTrack: p.screenShareVideoTrack,
                    avatarMxc: p.avatarMxc ?? myProfile?.avatarMxcUri,
                    avatarMonogram: p.avatarMonogram ?? myProfile?.avatarMonogram,
                    avatarColorIndex: p.avatarColorIndex ?? myProfile?.avatarColorIndex
                )
            }

            let actorId = Self.extractActorId(fromCallIdentity: p.id)
            let member = actorId.flatMap { membersByActor[$0] ?? roomMembersByActorId[$0] }
            let trimmedName = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedName = normalizeCallParticipantName(rawName: trimmedName, isLocal: false)
            let needsResolution =
                trimmedName.isEmpty
                || trimmedName == p.id
                || trimmedName.hasPrefix("@")
                || trimmedName.lowercased() == actorId
                || normalizedName == "Unknown person"

            var resolvedName = trimmedName
            var resolvedMxc = p.avatarMxc ?? member?.avatarMxc
            if let memberName = member?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !memberName.isEmpty,
               needsResolution
            {
                resolvedName = memberName
            } else if needsResolution, let room, room.kind == .direct {
                let dmTitle = room.title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !dmTitle.isEmpty {
                    resolvedName = dmTitle
                    if resolvedMxc == nil {
                        resolvedMxc = room.avatarMxc
                    }
                }
            }

            let resolvedMonogram = p.avatarMonogram ?? UserFacingError.participantInitials(for: resolvedName)
            let resolvedColorIndex = p.avatarColorIndex ?? ClarityAvatarPalette.colorIndex(for: actorId ?? p.id)
            return CallParticipantState(
                id: p.id,
                name: resolvedName,
                isLocal: false,
                isSpeaking: p.isSpeaking,
                isMuted: p.isMuted,
                hasCamera: p.hasCamera,
                hasScreenShare: p.hasScreenShare,
                cameraVideoTrack: p.cameraVideoTrack,
                screenShareVideoTrack: p.screenShareVideoTrack,
                avatarMxc: resolvedMxc,
                avatarMonogram: resolvedMonogram,
                avatarColorIndex: resolvedColorIndex
            )
        }
    }

    private func applyCallTransportSnapshot(_ snapshot: CallTransportSnapshot) {
        callConnectionState = snapshot.connectionState
        callParticipants = enrichCallParticipants(snapshot.participants)
        // While joining/connecting an active call, preserve each source's independent pre-join
        // `isCallMicEnabled` / `isCallCameraEnabled` toggles instead of letting an idle/connecting
        // transport snapshot overwrite them.
        if activeCall == nil || snapshot.connectionState == .connected {
            isCallMicEnabled = snapshot.isMicEnabled
            isCallCameraEnabled = snapshot.isCameraEnabled
        }
        activeScreenShareSource = snapshot.activeScreenShareSource
        callAudioInputDevices = snapshot.audioInputDevices
        callAudioOutputDevices = snapshot.audioOutputDevices
        selectedCallAudioInputId = snapshot.selectedAudioInputId
        selectedCallAudioOutputId = snapshot.selectedAudioOutputId
        callVideoInputDevices = snapshot.videoInputDevices
        selectedCallVideoInputId = snapshot.selectedVideoInputId
        callMicPermissionStatus = snapshot.micPermissionStatus
        callCameraPermissionStatus = snapshot.cameraPermissionStatus
        reconcileScreenShareLayout()
    }

    /// Reconciles `callLayoutMode` against active remote/local screen-share presenters using the
    /// shared Rust `reconcileCallLayoutForScreenShare` state machine: auto-switches to `.shareFocus`
    /// on a new share or presenter change, preserves manual `.grid`/`.speaker` for the same
    /// presenter, and restores `preShareCallLayoutMode` once sharing ends.
    public func reconcileScreenShareLayout() {
        let localId = callParticipants.first(where: { $0.isLocal })?.id
        let nextPresenterId: String?
        if let remote = callParticipants.first(where: { !$0.isLocal && $0.screenShareVideoTrack != nil }) {
            nextPresenterId = remote.id
        } else if let local = callParticipants.first(where: { $0.screenShareVideoTrack != nil }) {
            nextPresenterId = local.id
        } else if activeScreenShareSource != nil {
            nextPresenterId = localId ?? "__local__"
        } else {
            nextPresenterId = nil
        }

        let hadActiveShare = activeScreenSharePresenterId != nil
        let hasActiveShare = nextPresenterId != nil
        let sameLocalAlias = (activeScreenSharePresenterId == "__local__" && nextPresenterId == localId)
            || (nextPresenterId == "__local__" && activeScreenSharePresenterId == localId)
        let presenterChanged = hadActiveShare
            && hasActiveShare
            && !sameLocalAlias
            && (activeScreenSharePresenterId != nextPresenterId)

        let transition = reconcileCallLayoutForScreenShare(
            currentLayout: callLayoutMode,
            preShareLayout: preShareCallLayoutMode,
            hadActiveShare: hadActiveShare,
            hasActiveShare: hasActiveShare,
            presenterChanged: presenterChanged
        )
        callLayoutMode = transition.layoutMode
        preShareCallLayoutMode = transition.preShareLayout
        activeScreenSharePresenterId = nextPresenterId
    }

    /// Undocks the active call into a dedicated macOS pop-out window (zero LiveKit reconnect),
    /// freeing the main window for Chats/Activity/Docs.
    public func undockCallWindow() {
        guard activeCall != nil else { return }
        isCallUndocked = true
        showCallStage = false
        onOpenCallWindow?()
    }

    /// Docks the active call back into the main window WITHOUT hanging up.
    /// Pass `fromWindowClose: true` when invoked from `NSWindow.willCloseNotification` to avoid
    /// re-entrantly calling `window.close()`.
    public func dockCallWindow(fromWindowClose: Bool = false) {
        let wasUndocked = isCallUndocked
        isCallUndocked = false
        if activeCall != nil {
            showCallStage = true
        }
        if wasUndocked && !fromWindowClose {
            onCloseCallWindow?()
        }
    }

    /// Brings the undocked macOS call window to the front.
    public func focusCallWindow() {
        guard activeCall != nil, isCallUndocked else { return }
        if let onFocusCallWindow {
            onFocusCallWindow()
        } else {
            onOpenCallWindow?()
        }
    }

    /// Toggles the dedicated In-Call Chat pane (bound to `activeCall?.roomId`, independent of
    /// `selectedRoomId`).
    public func toggleCallChat() {
        isCallChatVisible.toggle()
        if isCallChatVisible, let callRoomId = activeCall?.roomId {
            callRoomUnreadCount = 0
            refreshCallRoomTimeline(for: callRoomId, countUnreadDelta: false)
            if let client {
                let capturedSession = sessionEpoch
                Task { @MainActor [weak self] in
                    _ = try? await client.fetchRoomHistory(roomUuid: callRoomId, fromToken: nil, limit: 50)
                    guard let self, self.sessionEpoch == capturedSession, self.activeCall?.roomId == callRoomId else { return }
                    self.refreshCallRoomTimeline(for: callRoomId, countUnreadDelta: false)
                }
            }
        }
    }

    /// Refreshes `callRoomTimelineItems` from Rust's cached timeline for `roomId` without touching
    /// `selectedRoomId` or main timeline state.
    public func refreshCallRoomTimeline(for roomId: String, countUnreadDelta: Bool = false) {
        guard activeCall?.roomId == roomId else { return }
        guard let client, let cached = try? client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100) else { return }
        let existingIds = Set(callRoomTimelineItems.map(\.id))
        let floorTsMs = callRoomLatestSeenTsMs > 0
            ? callRoomLatestSeenTsMs
            : Int64((activeCall?.startedAt.timeIntervalSince1970 ?? 0) * 1000.0)
        if countUnreadDelta && !isCallChatActuallyOnScreen && hasCallRoomTimelineBaseline {
            let newIncoming = cached.filter {
                $0.senderId != myActorId
                    && !existingIds.contains($0.id)
                    && $0.timestampMs > floorTsMs
            }.count
            if newIncoming > 0 {
                callRoomUnreadCount &+= UInt32(newIncoming)
            }
        }
        if let maxTs = cached.map(\.timestampMs).max(), maxTs > callRoomLatestSeenTsMs {
            callRoomLatestSeenTsMs = maxTs
        } else if callRoomLatestSeenTsMs == 0, let startedAt = activeCall?.startedAt {
            callRoomLatestSeenTsMs = Int64(startedAt.timeIntervalSince1970 * 1000.0)
        }
        hasCallRoomTimelineBaseline = true
        callRoomTimelineItems = cached
    }

    /// Sends a message directly to the active call's room (`activeCall?.roomId`), independent of
    /// `selectedRoomId`.
    public func sendCallRoomMessage(_ explicitText: String? = nil) async {
        guard let client, let callRoomId = activeCall?.roomId else { return }
        let raw = explicitText ?? callRoomDraftText
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if explicitText == nil {
            callRoomDraftText = ""
        }
        do {
            _ = try await client.sendTextMessage(
                roomUuid: callRoomId,
                plain: trimmed,
                html: nil,
                replyToUuid: nil,
                threadRootUuid: nil,
                mentionUserIds: [],
                mentionSpans: [],
                mentionRoom: false
            )
            refreshCallRoomTimeline(for: callRoomId, countUnreadDelta: false)
        } catch {
            if explicitText == nil && callRoomDraftText.isEmpty {
                callRoomDraftText = raw
            }
            errorBanner = "Couldn't send message: \(describeError(error))"
        }
    }

    /// Starts a new LiveKit call or joins an existing active call in `roomId`.
    /// Reuses `room.activeCallId` if a call is already active; otherwise defaults to `""`
    /// (standard MatrixRTC `MSC4143` room-scoped call) and sends a best-effort `m.call.notify`
    /// ring (`sendCallNotify`) to room peers.
    ///
    /// Stale/superseded join attempts roll back strictly via `leaveCallAttempt(roomUuid:joinToken:)`
    /// and NEVER disconnect a newer join attempt's `callTransport`.
    public func startOrJoinCall(
        roomId: String,
        isVideo: Bool,
        explicitCallId: String? = nil,
        acceptedRing: IncomingCallRing? = nil,
        acceptedMembership: FfiActiveCallMembership? = nil
    ) async {
        guard let client else { return }
        let capturedSession = sessionEpoch
        let room = allJoinedRoomsById[roomId]
            ?? rooms.first(where: { $0.id == roomId })
            ?? allNonArchivedRooms.first(where: { $0.id == roomId })
        guard room?.isVirtualContributor != true else { return }

        // Hydrate room members in the background if not already cached so remote LiveKit
        // participant identities (`@<uuid>:server:<device>`) resolve to real display names & avatars.
        if cachedMembersByRoom[roomId]?.isEmpty ?? true {
            Task { @MainActor [weak self] in
                await self?.loadMembers(for: roomId, silent: true)
            }
        }

        // Claim the next call-session epoch immediately so any in-flight older join knows it was
        // superseded and will NOT disconnect our transport or clobber our membership.
        callSessionEpoch &+= 1
        let capturedCallEpoch = callSessionEpoch

        // If already in another call (or replacing a same-room call), tear down ONLY that
        // specific attempt's `joinToken` so we never clobber a replacement's membership/heartbeat.
        if let existing = activeCall {
            activeCall = nil
            resetCallAuxiliaryState()
            activeCallRoomIds.remove(existing.roomId)
            await callTransport.disconnect()
            if let token = existing.joinToken {
                try? await client.leaveCallAttempt(roomUuid: existing.roomId, joinToken: token)
            }
            guard self.sessionEpoch == capturedSession,
                  self.callSessionEpoch == capturedCallEpoch
            else { return }
        }

        // Revalidate an accepted incoming ring AFTER previous-call teardown and IMMEDIATELY BEFORE
        // dispatching `joinCall` so a ring that expired or whose call ended during teardown never
        // joins a stale call. Scope any ring dismissal strictly to `acceptedRing.eventId` so a
        // newer incoming ring delivered during teardown is never wiped out.
        if let acceptedRing {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
            guard nowMs < acceptedRing.expiresAtMs else {
                if incomingCall?.eventId == acceptedRing.eventId {
                    dismissIncomingCall()
                }
                showCallStage = false
                resetCallAuxiliaryState()
                errorBanner = "This call has ended."
                return
            }
            refreshUnfilteredJoinedRooms(client: client)
            let currentRoom = allJoinedRoomsById[acceptedRing.roomId]
            let stillMatchesRing = currentRoom.flatMap {
                Self.matchingActiveCallMembershipForAccept(for: acceptedRing, in: $0)
            } != nil
            let stillMatchesAcceptedCall = acceptedMembership == nil || (currentRoom?.activeCallMemberships.contains(where: {
                $0.actorId == acceptedMembership!.actorId && $0.callId == acceptedMembership!.callId
            }) ?? false)
            guard stillMatchesRing && stillMatchesAcceptedCall else {
                if incomingCall?.eventId == acceptedRing.eventId {
                    dismissIncomingCall()
                }
                showCallStage = false
                resetCallAuxiliaryState()
                errorBanner = "This call has ended."
                return
            }
        }

        let hadExistingParticipants = !(room?.activeCallParticipants.isEmpty ?? true)
        let callId = explicitCallId ?? room?.activeCallId ?? ""
        let roomTitle = room?.title ?? "Conversation"

        activeCall = ActiveCallSession(
            roomId: roomId,
            roomTitle: roomTitle,
            callId: callId,
            joinToken: nil,
            isVideoInitial: isVideo
        )
        // Hydrate baseline call-room timeline so incoming messages delta-count cleanly.
        refreshCallRoomTimeline(for: roomId, countUnreadDelta: false)
        // Initialize desired mic/camera UI state BEFORE `joinCall(...)` so user toggles made while
        // joining are captured live and passed to `callTransport.connect(...)`.
        isCallMicEnabled = true
        isCallCameraEnabled = isVideo
        showCallStage = true
        if let currentRing = incomingCall {
            let matchesAcceptedEvent = acceptedRing != nil && currentRing.eventId == acceptedRing?.eventId
            let effectiveRingCallId: String
            if !currentRing.callId.isEmpty {
                effectiveRingCallId = currentRing.callId
            } else if currentRing.roomId == roomId,
                      let ringRoom = allJoinedRoomsById[roomId] ?? room,
                      let matched = Self.matchingActiveCallMembershipForAccept(for: currentRing, in: ringRoom)
            {
                effectiveRingCallId = matched.callId
            } else {
                effectiveRingCallId = ""
            }
            let matchesSameRoomCall: Bool
            if currentRing.roomId != roomId {
                matchesSameRoomCall = false
            } else if !callId.isEmpty {
                matchesSameRoomCall = effectiveRingCallId == callId
            } else {
                matchesSameRoomCall = effectiveRingCallId.isEmpty
            }
            if matchesAcceptedEvent || matchesSameRoomCall {
                dismissIncomingCall()
            }
        }

        var acquiredJoinToken: String?
        do {
            let join = try await client.joinCall(roomUuid: roomId, callId: callId)
            acquiredJoinToken = join.joinToken
            guard self.sessionEpoch == capturedSession,
                  self.callSessionEpoch == capturedCallEpoch
            else {
                // Superseded before connecting LiveKit: roll back ONLY this join attempt's token
                // and NEVER touch `callTransport` (owned by the newer attempt!).
                try? await client.leaveCallAttempt(roomUuid: roomId, joinToken: join.joinToken)
                return
            }

            // Persist `joinToken` on `activeCall` immediately so any subsequent hangup or
            // replacement teardown rolls back strictly this attempt's token.
            activeCall = ActiveCallSession(
                roomId: roomId,
                roomTitle: roomTitle,
                callId: callId,
                joinToken: join.joinToken,
                isVideoInitial: isVideo,
                startedAt: activeCall?.startedAt ?? Date()
            )

            try await callTransport.connect(
                url: join.livekitUrl,
                token: join.jwt,
                enableMic: isCallMicEnabled,
                enableVideo: isCallCameraEnabled
            )
            guard self.sessionEpoch == capturedSession,
                  self.callSessionEpoch == capturedCallEpoch
            else {
                // Only roll back this specific join attempt's membership; do NOT call
                // `callTransport.disconnect()` if a newer join attempt now owns `callTransport`.
                try? await client.leaveCallAttempt(roomUuid: roomId, joinToken: join.joinToken)
                if activeCall == nil {
                    await callTransport.disconnect()
                }
                return
            }

            activeCallRoomIds.insert(roomId)
            if !hadExistingParticipants && explicitCallId == nil {
                // Best-effort ring notification to peers when starting a fresh call,
                // bound to this exact join attempt's `joinToken`.
                _ = try? await client.sendCallNotify(
                    roomUuid: roomId,
                    callId: callId,
                    joinToken: join.joinToken,
                    isVideo: isVideo
                )
            }
        } catch {
            NSLog(
                "[Alkemio Calls] startOrJoinCall failed (room=%@, callId='%@'): %@",
                roomId,
                callId,
                String(describing: error)
            )
            if let token = acquiredJoinToken {
                try? await client.leaveCallAttempt(roomUuid: roomId, joinToken: token)
            }
            guard self.sessionEpoch == capturedSession,
                  self.callSessionEpoch == capturedCallEpoch
            else { return }
            await callTransport.disconnect()
            activeCall = nil
            showCallStage = false
            resetCallAuxiliaryState()
            let detail = describeError(error)
            if !detail.isEmpty
                && detail != ClarityStrings.callsJoinFailed
                && detail != "Something went wrong. Try again."
            {
                errorBanner = "\(ClarityStrings.callsJoinFailed) \(detail)"
            } else {
                errorBanner = ClarityStrings.callsJoinFailed
            }
        }
    }

    /// Matches Rust `alkemio-core`'s single-record active-ring validation rules:
    /// finds a single `FfiActiveCallMembership` in `room.activeCallMemberships` where:
    /// 1) `m.actorId == ring.callerId`, AND
    /// 2) if `ring.memberEventId` is non-empty, `m.eventId == ring.memberEventId`, AND
    /// 3) if `ring.callId` is non-empty, `m.callId == ring.callId`.
    public static func matchingActiveCallMembership(
        for ring: IncomingCallRing,
        in room: FfiRoomSummary
    ) -> FfiActiveCallMembership? {
        room.activeCallMemberships.first { m in
            guard m.actorId == ring.callerId else { return false }
            if let ev = ring.memberEventId, !ev.isEmpty, m.eventId != ev { return false }
            if !ring.callId.isEmpty, m.callId != ring.callId { return false }
            return true
        }
    }

    /// Resilient active-membership lookup used when the user explicitly clicks Accept on a live
    /// incoming ring. Prefers an exact `matchingActiveCallMembership` match, and if the caller's
    /// `org.matrix.msc3401.call.member` event rotated its `event_id` while ringing (e.g. `expires`
    /// refresh), falls back to an active membership from the same caller on the same `callId`
    /// (never matching a cross-actor `memberEventId` or a different non-empty `callId`).
    public static func matchingActiveCallMembershipForAccept(
        for ring: IncomingCallRing,
        in room: FfiRoomSummary
    ) -> FfiActiveCallMembership? {
        if let exact = matchingActiveCallMembership(for: ring, in: room) {
            return exact
        }
        if let ev = ring.memberEventId, !ev.isEmpty,
           room.activeCallMemberships.contains(where: { $0.eventId == ev && $0.actorId != ring.callerId })
        {
            return nil
        }
        return room.activeCallMemberships.first { m in
            guard m.actorId == ring.callerId else { return false }
            return m.callId == ring.callId
        }
    }

    public static func isIncomingCallActive(_ ring: IncomingCallRing, in room: FfiRoomSummary) -> Bool {
        matchingActiveCallMembership(for: ring, in: room) != nil
    }

    public func acceptIncomingCall(asVideo: Bool) async {
        guard let ring = incomingCall else { return }
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        dismissIncomingCall()
        guard nowMs < ring.expiresAtMs else {
            errorBanner = "This call has ended."
            return
        }
        if let client {
            refreshUnfilteredJoinedRooms(client: client)
        }
        guard let room = allJoinedRoomsById[ring.roomId],
              let matched = Self.matchingActiveCallMembershipForAccept(for: ring, in: room)
        else {
            errorBanner = "This call has ended."
            return
        }
        let resolvedCallId: String =
            !ring.callId.isEmpty
            ? ring.callId
            : (!matched.callId.isEmpty ? matched.callId : (room.activeCallId ?? ""))
        selectRoom(ring.roomId)
        await startOrJoinCall(
            roomId: ring.roomId,
            isVideo: asVideo,
            explicitCallId: resolvedCallId,
            acceptedRing: ring,
            acceptedMembership: matched
        )
    }

    public func declineIncomingCall() async {
        guard let ring = incomingCall else { return }
        dismissIncomingCall()
        guard let client else { return }
        _ = try? await client.declineCall(
            roomUuid: ring.roomId,
            notificationEventUuid: ring.eventId,
            callId: ring.callId
        )
    }

    private func resetCallAuxiliaryState() {
        let wasUndocked = isCallUndocked
        isCallUndocked = false
        isCallChatVisible = false
        callRoomTimelineItems = []
        callRoomDraftText = ""
        callRoomUnreadCount = 0
        hasCallRoomTimelineBaseline = false
        callRoomLatestSeenTsMs = 0
        activeScreenSharePresenterId = nil
        preShareCallLayoutMode = nil
        callLayoutMode = .grid
        showScreenSharePicker = false
        if wasUndocked {
            onCloseCallWindow?()
        }
    }

    public func leaveActiveCall() async {
        guard let current = activeCall else {
            await callTransport.disconnect()
            return
        }
        callSessionEpoch &+= 1
        activeCall = nil
        showCallStage = false
        resetCallAuxiliaryState()
        activeCallRoomIds.remove(current.roomId)

        await callTransport.disconnect()
        // Only roll back membership directly when `joinToken` was already acquired. If `joinCall`
        // is still in flight (`joinToken == nil`), bumping `callSessionEpoch` above ensures its
        // stale-rollback branch calls `leaveCallAttempt(roomUuid:joinToken:)` once the token
        // arrives — never issuing an unconditional `leaveCall(roomUuid:)` that could clobber a
        // replacement attempt.
        if let client, let token = current.joinToken {
            try? await client.leaveCallAttempt(roomUuid: current.roomId, joinToken: token)
        }
    }

    public func toggleCallMic() async {
        guard activeCall != nil else { return }
        let targetEnabled = !isCallMicEnabled
        let previousEnabled = isCallMicEnabled
        micToggleEpoch &+= 1
        let capturedToggleEpoch = micToggleEpoch
        let capturedCallEpoch = callSessionEpoch
        // Reflect desired state optimistically BEFORE awaiting transport so tapping again while a
        // publish stalls immediately invokes `setMicrophone(enabled: false)` to cancel & stop capture.
        isCallMicEnabled = targetEnabled
        do {
            try await callTransport.setMicrophone(enabled: targetEnabled)
        } catch {
            if self.micToggleEpoch == capturedToggleEpoch,
               self.callSessionEpoch == capturedCallEpoch,
               self.activeCall != nil
            {
                isCallMicEnabled = previousEnabled
                errorBanner = "Microphone error: \(describeError(error))"
            }
        }
    }

    public func toggleCallCamera() async {
        guard activeCall != nil else { return }
        let targetEnabled = !isCallCameraEnabled
        let previousEnabled = isCallCameraEnabled
        cameraToggleEpoch &+= 1
        let capturedToggleEpoch = cameraToggleEpoch
        let capturedCallEpoch = callSessionEpoch
        // Reflect desired state optimistically BEFORE awaiting transport so tapping again while a
        // publish stalls immediately invokes `setCamera(enabled: false)` to cancel & stop capture.
        isCallCameraEnabled = targetEnabled
        do {
            try await callTransport.setCamera(enabled: targetEnabled)
        } catch {
            if self.cameraToggleEpoch == capturedToggleEpoch,
               self.callSessionEpoch == capturedCallEpoch,
               self.activeCall != nil
            {
                isCallCameraEnabled = previousEnabled
                errorBanner = "Camera error: \(describeError(error))"
            }
        }
    }

    public func switchCallCameraPosition() async {
        guard activeCall != nil, isCallCameraEnabled else { return }
        do {
            try await callTransport.switchCameraPosition()
        } catch {
            errorBanner = "Camera error: \(describeError(error))"
        }
    }

    public func startScreenShare(
        source: ScreenShareSourceDescriptor?,
        options: ScreenShareOptions
    ) async {
        guard activeCall != nil else { return }
        let capturedCallEpoch = callSessionEpoch
        screenShareAttemptEpoch &+= 1
        let capturedShareEpoch = screenShareAttemptEpoch
        lastScreenShareOptions = options
        showScreenSharePicker = false
        do {
            try await callTransport.startScreenShare(source: source, options: options)
        } catch {
            // Suppress expected cancellation and errors from superseded share attempts or ended calls.
            guard !(error is CancellationError),
                  self.callSessionEpoch == capturedCallEpoch,
                  self.screenShareAttemptEpoch == capturedShareEpoch,
                  self.activeCall != nil
            else { return }
            errorBanner = "Screen share error: \(describeError(error))"
        }
    }

    public func stopScreenShare() async {
        let capturedCallEpoch = callSessionEpoch
        screenShareAttemptEpoch &+= 1
        let capturedShareEpoch = screenShareAttemptEpoch
        do {
            try await callTransport.stopScreenShare()
        } catch {
            guard !(error is CancellationError),
                  self.callSessionEpoch == capturedCallEpoch,
                  self.screenShareAttemptEpoch == capturedShareEpoch,
                  self.activeCall != nil
            else { return }
            errorBanner = "Failed to stop screen share: \(describeError(error))"
        }
    }

    public func selectCallAudioInput(_ deviceId: String) async {
        await callTransport.selectAudioInput(deviceId: deviceId)
    }

    public func selectCallAudioOutput(_ deviceId: String) async {
        await callTransport.selectAudioOutput(deviceId: deviceId)
    }

    public func selectCallVideoInput(_ deviceId: String) async {
        do {
            try await callTransport.selectVideoInput(deviceId: deviceId)
            selectedCallVideoInputId = deviceId
        } catch {
            errorBanner = "Failed to switch camera: \(describeError(error))"
        }
    }

    public func requestCallMediaPermission(for mediaType: AVMediaType) async {
        do {
            try await callTransport.requestMediaPermission(for: mediaType)
        } catch {
            errorBanner = describeError(error)
        }
    }

    // MARK: - Room Management, Moderation & Virtual Contributor Reset (WP-M3)

    /// Validates group name length (`3...128` trimmed Unicode characters) matching `alkem-io/server-go`.
    public static func isValidGroupRename(_ name: String) -> Bool {
        let count = name.trimmingCharacters(in: .whitespacesAndNewlines).count
        return (3...128).contains(count)
    }

    @discardableResult
    public func renameRoom(roomId: String, name: String) async -> Bool {
        guard let client else { return false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidGroupRename(trimmed) else {
            errorBanner = "Group name must be between 3 and 128 characters."
            return false
        }
        let capturedEpoch = sessionEpoch
        isMutatingRoomInfo = true
        defer { isMutatingRoomInfo = false }
        do {
            try await client.setRoomName(roomUuid: roomId, name: trimmed)
            guard self.sessionEpoch == capturedEpoch else { return false }
            refreshCachedRooms()
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func setRoomAvatarFromFile(
        roomId: String,
        fileURL: URL,
        expectedSessionEpoch: UInt64? = nil
    ) async -> Bool {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
            return false
        }
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        isMutatingRoomInfo = true
        defer { isMutatingRoomInfo = false }

        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { fileURL.stopAccessingSecurityScopedResource() }
        }
        let filename = fileURL.lastPathComponent
        let mimeType = guessMimeType(for: fileURL)
        guard mimeType.hasPrefix("image/") else {
            errorBanner = "Group avatar must be an image file."
            return false
        }
        do {
            _ = try await client.setRoomAvatarFromFile(
                roomUuid: roomId,
                localPath: fileURL.path,
                filename: filename,
                mimeType: mimeType
            )
            guard self.sessionEpoch == capturedEpoch else { return false }
            refreshCachedRooms()
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func clearRoomAvatar(roomId: String) async -> Bool {
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        isMutatingRoomInfo = true
        defer { isMutatingRoomInfo = false }
        do {
            try await client.setRoomAvatar(roomUuid: roomId, mxcUri: nil)
            guard self.sessionEpoch == capturedEpoch else { return false }
            refreshCachedRooms()
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func inviteMembers(roomId: String, actorIds: [String]) async -> Bool {
        guard let client, !actorIds.isEmpty else { return false }
        let capturedEpoch = sessionEpoch
        isMutatingRoomInfo = true
        defer { isMutatingRoomInfo = false }
        do {
            for actorId in actorIds {
                try await client.inviteMember(roomUuid: roomId, actorUuid: actorId)
            }
            guard self.sessionEpoch == capturedEpoch else { return false }
            await loadMembers(for: roomId, silent: true)
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func setMemberRole(roomId: String, actorId: String, role: FfiMemberRole) async -> Bool {
        guard let client else { return false }
        // `alkem-io/server-go` group roles are strictly Admin (100) and Member (0).
        guard role == .admin || role == .member else { return false }
        let capturedEpoch = sessionEpoch
        do {
            try await client.setMemberRole(roomUuid: roomId, actorUuid: actorId, role: role)
            guard self.sessionEpoch == capturedEpoch else { return false }
            await loadMembers(for: roomId, silent: true)
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func kickMember(
        roomId: String,
        actorId: String,
        reason: String? = nil,
        expectedSessionEpoch: UInt64? = nil
    ) async -> Bool {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
            return false
        }
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        do {
            try await client.kickMember(
                roomUuid: roomId,
                actorUuid: actorId,
                reason: reason?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
            guard self.sessionEpoch == capturedEpoch else { return false }
            await loadMembers(for: roomId, silent: true)
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func banMember(
        roomId: String,
        actorId: String,
        reason: String? = nil,
        expectedSessionEpoch: UInt64? = nil
    ) async -> Bool {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
            return false
        }
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        do {
            try await client.banMember(
                roomUuid: roomId,
                actorUuid: actorId,
                reason: reason?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            )
            guard self.sessionEpoch == capturedEpoch else { return false }
            await loadMembers(for: roomId, silent: true)
            await loadBannedMembers(roomId: roomId)
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    public func loadBannedMembers(roomId: String) async {
        guard let client else { return }
        let capturedEpoch = sessionEpoch
        let capturedSelection = roomSelectionEpoch
        isLoadingBannedMembers = true
        defer { isLoadingBannedMembers = false }
        do {
            let list = try await client.listBannedMembers(roomUuid: roomId)
            guard self.sessionEpoch == capturedEpoch,
                  self.roomSelectionEpoch == capturedSelection,
                  self.selectedRoomId == roomId
            else { return }
            bannedMembers = list
        } catch {
            if self.sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
        }
    }

    @discardableResult
    public func unbanMember(roomId: String, actorId: String) async -> Bool {
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        do {
            try await client.unbanMember(roomUuid: roomId, actorUuid: actorId)
            guard self.sessionEpoch == capturedEpoch else { return false }
            bannedMembers.removeAll { $0.actorId == actorId }
            return true
        } catch {
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func resetVirtualContributorConversation(
        roomId: String,
        expectedSessionEpoch: UInt64? = nil
    ) async -> Bool {
        if let expectedSessionEpoch, sessionEpoch != expectedSessionEpoch {
            return false
        }
        guard client != nil else { return false }
        let capturedEpoch = sessionEpoch
        roomLifecycleInFlightCountByRoom[roomId, default: 0] += 1
        defer {
            if self.sessionEpoch == capturedEpoch {
                self.decrementRoomLifecycleInFlight(for: roomId)
            }
        }
        bumpRoomLifetimeEpoch(for: roomId)
        isMutatingRoomInfo = true
        defer { isMutatingRoomInfo = false }
        while let pending = markedUnreadTaskByRoom[roomId] {
            await pending.task.value
            if markedUnreadTaskByRoom[roomId]?.token == pending.token {
                break
            }
        }
        guard self.sessionEpoch == capturedEpoch, let client = self.client else { return false }
        do {
            try await client.resetVirtualContributorConversation(roomUuid: roomId)
            guard self.sessionEpoch == capturedEpoch else { return false }
            evictThreadDrafts(forRoomId: roomId)
            if selectedRoomId == roomId, case .thread = inspectorMode {
                inspectorMode = .none
            }
            // Bump `searchRequestEpoch` and clear search/pinned state unconditionally so an
            // in-flight pre-reset `runMessageSearch` cannot repopulate `searchResults` with
            // pre-reset hits or let a stale hit be selected back into `timeline`.
            searchRequestEpoch &+= 1
            isSearching = false
            searchResults = nil
            if pinnedSearchMessage?.roomId == roomId {
                pinnedSearchMessage = nil
            }
            if selectedRoomId == roomId {
                roomSelectionEpoch &+= 1
                isLoadingHistory = false
                scrollToMessageId = nil
                timeline = []
                historyNextBatch = nil
                prependGenerationByItemId.removeAll()
                unreadDividerBeforeEventId = nil
                pendingUnreadOpenState = nil
                refreshCachedTimeline(for: roomId)
            }
            refreshCachedRooms()
            return true
        } catch {
            if self.sessionEpoch == capturedEpoch {
                errorBanner = describeError(error)
            }
            return false
        }
    }

    /// Invalidates any in-flight `searchUsers` lookup and resets directory search state
    /// (used when dismissing New Chat, Add Members, or tearing down a session).
    public func clearUserDirectorySearch() {
        userSearchEpoch &+= 1
        isSearchingUsers = false
        userDirectoryQuery = ""
        userDirectoryResults = []
        userSearchError = nil
    }

    public func searchUsers(term: String) async {
        userDirectoryQuery = term
        userSearchEpoch &+= 1
        let capturedSearchEpoch = userSearchEpoch
        userDirectoryResults = []
        userSearchError = nil
        guard let client else {
            isSearchingUsers = false
            return
        }
        let capturedEpoch = sessionEpoch
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearchingUsers = false
            return
        }
        isSearchingUsers = true
        do {
            let results = try await client.searchUsers(term: trimmed, limit: 20)
            guard self.sessionEpoch == capturedEpoch,
                  self.userSearchEpoch == capturedSearchEpoch,
                  self.userDirectoryQuery == term
            else { return }
            isSearchingUsers = false
            userSearchError = nil
            userDirectoryResults = results
        } catch {
            guard self.sessionEpoch == capturedEpoch,
                  self.userSearchEpoch == capturedSearchEpoch,
                  self.userDirectoryQuery == term
            else { return }
            isSearchingUsers = false
            userDirectoryResults = []
            userSearchError = describeError(error)
        }
    }

    /// Cancels any in-flight New Chat (`startDirectMessage` / `createGroup` / `searchUsers`)
    /// request so a slow response arriving after dismissing the sheet cannot hijack navigation
    /// or repopulate stale directory entries.
    public func cancelNewChatActions() {
        newChatActionEpoch &+= 1
        clearUserDirectorySearch()
    }

    @discardableResult
    public func startDirectMessage(with peerActorId: String) async -> Bool {
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        newChatActionEpoch &+= 1
        let capturedActionEpoch = newChatActionEpoch
        do {
            let roomId = try await client.openOrCreateDirect(peerActorUuid: peerActorId)
            guard sessionEpoch == capturedEpoch, newChatActionEpoch == capturedActionEpoch else { return false }
            refreshCachedRooms()
            let isCached = rooms.contains(where: { $0.id == roomId })
                || allNonArchivedRooms.contains(where: { $0.id == roomId })
                || allJoinedRoomsById[roomId] != nil
            pendingOpeningRoomId = isCached ? nil : roomId
            selectRoom(roomId)
            showNewChatSheet = false
            return true
        } catch {
            guard sessionEpoch == capturedEpoch, newChatActionEpoch == capturedActionEpoch else { return false }
            errorBanner = describeError(error)
            return false
        }
    }

    @discardableResult
    public func createGroup(name: String, topic: String?, memberActorIds: [String]) async -> Bool {
        guard let client else { return false }
        let capturedEpoch = sessionEpoch
        newChatActionEpoch &+= 1
        let capturedActionEpoch = newChatActionEpoch
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let trimmedTopic = topic?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        do {
            let roomId = try await client.createGroup(
                name: trimmedName,
                topic: trimmedTopic,
                inviteeUuids: memberActorIds,
                avatarMxc: nil
            )
            guard sessionEpoch == capturedEpoch, newChatActionEpoch == capturedActionEpoch else { return false }
            refreshCachedRooms()
            let isCached = rooms.contains(where: { $0.id == roomId })
                || allNonArchivedRooms.contains(where: { $0.id == roomId })
                || allJoinedRoomsById[roomId] != nil
            pendingOpeningRoomId = isCached ? nil : roomId
            selectRoom(roomId)
            showNewChatSheet = false
            return true
        } catch {
            guard sessionEpoch == capturedEpoch, newChatActionEpoch == capturedActionEpoch else { return false }
            errorBanner = describeError(error)
            return false
        }
    }

    // MARK: - Search & Media Cache

    public func runMessageSearch(term: String, scopedToCurrentRoom: Bool = false) async {
        searchQuery = term
        searchRequestEpoch &+= 1
        let capturedSearch = searchRequestEpoch
        let capturedEpoch = sessionEpoch
        guard let client else {
            isSearching = false
            return
        }
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isSearching = false
            searchResults = nil
            return
        }
        isSearching = true
        defer {
            if self.sessionEpoch == capturedEpoch && self.searchRequestEpoch == capturedSearch {
                self.isSearching = false
            }
        }
        do {
            let roomIds = scopedToCurrentRoom ? selectedRoomId.map { [$0] } : nil
            let results = try await client.searchMessages(
                term: trimmed,
                roomUuids: roomIds,
                limit: 30,
                nextBatch: nil
            )
            guard self.sessionEpoch == capturedEpoch,
                  self.searchRequestEpoch == capturedSearch,
                  self.searchQuery == term
            else { return }
            searchResults = results
        } catch {
            guard self.sessionEpoch == capturedEpoch,
                  self.searchRequestEpoch == capturedSearch,
                  self.searchQuery == term
            else { return }
            errorBanner = describeError(error)
        }
    }

    /// Fetches and caches an SSRF-safe URL link preview via Rust (`alkemio-core`).
    ///
    /// Returns `nil` immediately when `linkPreviewsEnabled == false`. Coalesces concurrent fetches
    /// for the same URL and caches results in memory for the current session (cleared on sign-out
    /// or server switch).
    public func urlPreview(for url: String) async -> FfiUrlPreview? {
        guard linkPreviewsEnabled else { return nil }
        if let cached = urlPreviewCache[url] {
            return cached
        }
        if let inflight = inflightUrlPreviewTasks[url] {
            return await inflight.value
        }
        let capturedEpoch = sessionEpoch
        guard let task = startUrlPreviewTask(url: url) else {
            return nil
        }
        inflightUrlPreviewTasks[url] = task
        let resolved = await task.value
        if self.sessionEpoch == capturedEpoch {
            inflightUrlPreviewTasks.removeValue(forKey: url)
            if let resolved {
                urlPreviewCache[url] = resolved
            }
        }
        return resolved
    }

    private func startUrlPreviewTask(url: String) -> Task<FfiUrlPreview?, Never>? {
        guard let fetchedClient = client else { return nil }
        let box = ClientBox(fetchedClient)
        let opId = beginProfileOperation()
        return Task<FfiUrlPreview?, Never> { @MainActor [weak self] in
            let resolved: FfiUrlPreview?
            do {
                resolved = try await box.client?.fetchUrlPreview(url: url)
            } catch {
                resolved = nil
            }
            box.client = nil
            self?.endProfileOperation(opId)
            return resolved
        }
    }

    /// Fast in-memory lookup for an already-resolved media URL (zero disk I/O or FFI).
    public func cachedMediaURL(
        mxcUri: String,
        thumbWidth: UInt32? = nil,
        thumbHeight: UInt32? = nil
    ) -> URL? {
        let cacheKey = "\(mxcUri)|\(thumbWidth ?? 0)x\(thumbHeight ?? 0)"
        return cachedMediaPaths[cacheKey]
    }

    /// Resolves an `mxc://` URI to a local disk cache file via Rust's authenticated Bearer media
    /// pipeline + LRU disk cache (`alkemio-store`).
    ///
    /// - Revalidates file existence on disk so Rust LRU evictions transparently re-download.
    /// - Coalesces concurrent requests for the same `(mxcUri, size)` so every waiting view
    ///   receives the resolved `URL` rather than getting stuck on a spinner.
    private struct MediaCallerKey: Hashable {
        let sessionEpoch: UInt64
        let cacheKey: String
    }

    private var inflightMediaCallerCountByCacheKey: [MediaCallerKey: Int] = [:]

    public func resolveMediaURL(
        mxcUri: String,
        thumbWidth: UInt32? = nil,
        thumbHeight: UInt32? = nil,
        cancelOnTaskCancellation: Bool = false
    ) async -> URL? {
        let cacheKey = "\(mxcUri)|\(thumbWidth ?? 0)x\(thumbHeight ?? 0)"
        if let existing = cachedMediaPaths[cacheKey] {
            if FileManager.default.fileExists(atPath: existing.path) {
                return existing
            }
            cachedMediaPaths.removeValue(forKey: cacheKey)
        }

        let capturedEpoch = sessionEpoch
        let callerKey = MediaCallerKey(sessionEpoch: capturedEpoch, cacheKey: cacheKey)
        let fetchTask: Task<URL?, Never>
        let startedTransferId: String?
        let isOwner: Bool

        if let inflight = inflightMediaTasks[cacheKey] {
            fetchTask = inflight
            startedTransferId = nil
            isOwner = false
        } else {
            let transferId = (thumbWidth == nil && thumbHeight == nil)
                ? "dl-\(UUID().uuidString)"
                : nil
            guard let task = startMediaFetchTask(
                mxcUri: mxcUri,
                thumbWidth: thumbWidth,
                thumbHeight: thumbHeight,
                transferId: transferId,
                roomUuid: selectedRoomId
            ) else {
                return nil
            }
            inflightMediaTasks[cacheKey] = task
            if let transferId {
                downloadTransferIdByCacheKey[cacheKey] = transferId
            }
            fetchTask = task
            startedTransferId = transferId
            isOwner = true
        }

        inflightMediaCallerCountByCacheKey[callerKey, default: 0] += 1
        var releasedCaller = false
        let releaseCaller: @MainActor (Bool) -> Void = { [weak self] didCancel in
            guard let self, !releasedCaller else { return }
            releasedCaller = true
            guard self.sessionEpoch == capturedEpoch else { return }
            let remaining = max(0, (self.inflightMediaCallerCountByCacheKey[callerKey] ?? 1) - 1)
            if remaining == 0 {
                self.inflightMediaCallerCountByCacheKey.removeValue(forKey: callerKey)
                if didCancel && cancelOnTaskCancellation {
                    self.inflightMediaTasks[cacheKey]?.cancel()
                    Task { @MainActor [weak self] in
                        _ = await self?.cancelMediaDownload(
                            mxcUri: mxcUri,
                            thumbWidth: thumbWidth,
                            thumbHeight: thumbHeight
                        )
                    }
                }
            } else {
                self.inflightMediaCallerCountByCacheKey[callerKey] = remaining
            }
        }

        let resolved: URL? = await withTaskCancellationHandler {
            let value = await fetchTask.value
            releaseCaller(Task.isCancelled)
            return value
        } onCancel: {
            Task { @MainActor in
                releaseCaller(true)
            }
        }

        if isOwner && self.sessionEpoch == capturedEpoch {
            if inflightMediaTasks[cacheKey] == fetchTask {
                inflightMediaTasks.removeValue(forKey: cacheKey)
            }
            if let transferId = startedTransferId {
                if downloadTransferIdByCacheKey[cacheKey] == transferId {
                    downloadTransferIdByCacheKey.removeValue(forKey: cacheKey)
                }
                activeMediaTransfers.removeValue(forKey: transferId)
            }
            if let resolved {
                cachedMediaPaths[cacheKey] = resolved
            }
        }
        return resolved
    }

    /// Mutable holder allowing async `Task` closures to release their strong
    /// `AlkemioClientProtocol` reference BEFORE signalling completion (whereas capturing a
    /// `let client` directly would retain it in the closure context until the `Task` deallocates).
    private final class ClientBox: @unchecked Sendable {
        var client: AlkemioClientProtocol?
        init(_ client: AlkemioClientProtocol?) {
            self.client = client
        }
    }

    /// Starts a tracked media download task whose strong `AlkemioClientProtocol` reference is
    /// explicitly cleared via `ClientBox` BEFORE signalling `endProfileOperation`, so neither
    /// `resolveMediaURL` nor the `Task` closure context can retain the old engine during retirement.
    private func startMediaFetchTask(
        mxcUri: String,
        thumbWidth: UInt32?,
        thumbHeight: UInt32?,
        transferId: String?,
        roomUuid: String?
    ) -> Task<URL?, Never>? {
        guard let fetchedClient = client else { return nil }
        let box = ClientBox(fetchedClient)
        let opId = beginProfileOperation()
        return Task<URL?, Never> { @MainActor [weak self] in
            let resolved: URL?
            do {
                let path: String
                if let transferId {
                    path = try await box.client!.fetchMediaPathTracked(
                        mxcUri: mxcUri,
                        thumbWidth: thumbWidth,
                        thumbHeight: thumbHeight,
                        transferId: transferId,
                        roomUuid: roomUuid
                    )
                } else {
                    path = try await box.client!.fetchMediaPath(
                        mxcUri: mxcUri,
                        thumbWidth: thumbWidth,
                        thumbHeight: thumbHeight
                    )
                }
                resolved = URL(fileURLWithPath: path)
            } catch {
                resolved = nil
            }
            box.client = nil
            self?.endProfileOperation(opId)
            return resolved
        }
    }

    // MARK: - Rich Actor Profiles (ADR-0007)

    private func reusableAvatarMxc(
        for target: FfiActorProfile,
        from snapshots: [FfiActorProfile?]
    ) -> String? {
        for snapshot in snapshots {
            if let s = snapshot,
               s.id == target.id,
               s.avatarFileId == target.avatarFileId,
               let mxc = s.avatarMxcUri
            {
                return mxc
            }
        }
        return nil
    }

    public func loadMyProfile(silent: Bool = false) async {
        guard sessionState == .signedIn, client != nil else {
            return
        }
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        let capturedSession = sessionEpoch
        let capturedSave = profileSaveEpoch
        let capturedSaveCompleted = profileSaveCompletedEpoch
        do {
            guard var profile = try await clientBox.client?.getMyProfile() else {
                return
            }
            guard sessionEpoch == capturedSession,
                  profileSaveEpoch == capturedSave,
                  profileSaveCompletedEpoch == capturedSaveCompleted
            else {
                return
            }
            if profile.avatarMxcUri == nil {
                profile.avatarMxcUri = reusableAvatarMxc(for: profile, from: [myProfile])
            }
            myProfileEpoch &+= 1
            let capturedSelfEpoch = myProfileEpoch
            myProfile = profile
            if let hydrationClient = clientBox.client {
                hydrateProfileAvatar(
                    actorId: profile.id,
                    expectedAvatarFileId: profile.avatarFileId,
                    sessionEpoch: capturedSession,
                    profileEpoch: nil,
                    selfProfileEpoch: capturedSelfEpoch,
                    client: hydrationClient
                )
            }
        } catch {
            if !silent && sessionEpoch == capturedSession {
                errorBanner = describeError(error)
            }
        }
    }

    /// Parsed in-app Matrix link target (`matrix.to` or `matrix:` URI) for Alkemio mentions and
    /// room/event permalinks so clicking them stays inside Alkemio instead of launching Element.
    public enum MatrixLinkTarget: Equatable, Sendable {
        case user(actorId: String)
        case room(roomId: String, eventId: String?)
    }

    /// Parses `https://matrix.to/#/...` and `matrix:` URIs targeting Alkemio canonical UUID
    /// actors (`@<uuid>:<server>`) or rooms (`!<uuid>:<server>`, optionally with `/$<event_uuid>`).
    public nonisolated static func parseMatrixLink(_ url: URL) -> MatrixLinkTarget? {
        let scheme = url.scheme?.lowercased()
        if scheme == "https" || scheme == "http" {
            guard url.host?.lowercased() == "matrix.to" else { return nil }
            guard let rawFragment = url.fragment, !rawFragment.isEmpty else { return nil }
            let decoded = rawFragment.removingPercentEncoding ?? rawFragment
            let pathPart = decoded.split(separator: "?", maxSplits: 1).first.map(String.init) ?? decoded
            let trimmed = pathPart.hasPrefix("/") ? String(pathPart.dropFirst()) : pathPart
            let parts = trimmed.split(separator: "/").map(String.init)
            guard let first = parts.first else { return nil }
            if first.hasPrefix("@"), let uuid = extractCanonicalMatrixUUID(from: first, sigil: "@") {
                return .user(actorId: uuid)
            }
            if first.hasPrefix("!"), let roomUuid = extractCanonicalMatrixUUID(from: first, sigil: "!") {
                let eventUuid = parts.dropFirst().first.flatMap {
                    extractCanonicalMatrixUUID(from: $0, sigil: "$")
                }
                return .room(roomId: roomUuid, eventId: eventUuid)
            }
            return nil
        }

        if scheme == "matrix" {
            let rawPath = url.absoluteString.dropFirst("matrix:".count)
            let decoded = String(rawPath).removingPercentEncoding ?? String(rawPath)
            let pathPart = decoded.split(separator: "?", maxSplits: 1).first.map(String.init) ?? decoded
            let parts = pathPart.split(separator: "/").map(String.init)
            guard parts.count >= 2 else { return nil }
            switch parts[0].lowercased() {
            case "u":
                if let uuid = extractCanonicalMatrixUUID(from: "@" + parts[1], sigil: "@") {
                    return .user(actorId: uuid)
                }
            case "roomid":
                if let roomUuid = extractCanonicalMatrixUUID(from: "!" + parts[1], sigil: "!") {
                    var eventUuid: String?
                    if parts.count >= 4, parts[2].lowercased() == "e" {
                        eventUuid = extractCanonicalMatrixUUID(from: "$" + parts[3], sigil: "$")
                    }
                    return .room(roomId: roomUuid, eventId: eventUuid)
                }
            default:
                break
            }
        }
        return nil
    }

    private nonisolated static func extractCanonicalMatrixUUID(from raw: String, sigil: Character) -> String? {
        guard raw.first == sigil else { return nil }
        let body = raw.dropFirst()
        let localpart: Substring
        if sigil == "$" {
            localpart = body
        } else {
            guard let colon = body.firstIndex(of: ":") else { return nil }
            localpart = body[..<colon]
        }
        let candidate = String(localpart).lowercased()
        guard UUID(uuidString: candidate) != nil else { return nil }
        return candidate
    }

    /// Handles in-app Matrix mention/room links AND Alkemio web URLs without invoking external
    /// Matrix clients or bouncing Alkemio objects out to a browser.
    /// Returns `true` if handled in-app, `false` to fall back to the OS default handler.
    @discardableResult
    public func handleInAppURL(_ url: URL) -> Bool {
        if let target = Self.parseMatrixLink(url) {
            switch target {
            case .user(let actorId):
                Task { await self.openActorProfile(actorId: actorId) }
                return true
            case .room(let roomId, let eventId):
                let knownRoom = rooms.contains(where: { $0.id == roomId })
                    || allNonArchivedRooms.contains(where: { $0.id == roomId })
                guard knownRoom else { return false }
                selectRoom(roomId)
                if let eventId {
                    jumpToMessage(id: eventId)
                }
                return true
            }
        }
        if client != nil, Self.isAlkemioWebURL(url, homeserverURL: connectionConfig.homeserverURL) {
            Task { await self.openLink(url.absoluteString) }
            return true
        }
        return false
    }

    public static func isAlkemioWebURL(_ url: URL, homeserverURL: String) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty
        else { return false }
        if host == "alkem.io" || host.hasSuffix(".alkem.io") {
            return true
        }
        if let hsHost = URL(string: homeserverURL)?.host?.lowercased(), !hsHost.isEmpty {
            if host == hsHost {
                return true
            }
            // Match sibling subdomains sharing the same base domain (e.g. matrix.staging.alkem.io -> staging.alkem.io).
            let strippedHs = hsHost.hasPrefix("matrix.") ? String(hsHost.dropFirst("matrix.".count)) : hsHost
            if host == strippedHs || host.hasSuffix(".\(strippedHs)") {
                return true
            }
        }
        return false
    }

    private func invalidateInspectorDirectPeerProfileForRoomSwitch(to roomId: String) {
        inspectorDirectPeerProfileTask?.cancel()
        inspectorDirectPeerProfileTask = nil
        inFlightInspectorDirectPeerTarget = nil
        inspectorDirectPeerProfileRequestEpoch &+= 1
        isLoadingInspectorDirectPeerProfile = false
        if inspectorDirectPeerProfileRoomId != roomId {
            inspectorDirectPeerProfile = nil
            inspectorDirectPeerProfileRoomId = nil
        }
    }

    private func scheduleInspectorDirectPeerProfileLoad(for roomId: String) {
        inspectorDirectPeerProfileTask?.cancel()
        inspectorDirectPeerProfileTask = Task { [weak self] in
            guard let self else { return }
            await self.loadInspectorDirectPeerProfile(for: roomId)
        }
    }

    /// Loads the 1-on-1 direct peer's Alkemio profile for the Contact Info inspector,
    /// fenced by `(roomId, sessionEpoch, requestEpoch)` and registered with
    /// `beginProfileOperation()`/`endProfileOperation(_:)` so client retirement drains it cleanly.
    public func loadInspectorDirectPeerProfile(for roomId: String, forceRefresh: Bool = false) async {
        let room = allJoinedRoomsById[roomId]
            ?? allNonArchivedRooms.first(where: { $0.id == roomId })
            ?? rooms.first(where: { $0.id == roomId })

        guard let room, room.kind == .direct, let peerId = room.directPeerId, !peerId.isEmpty else {
            inspectorDirectPeerProfileRequestEpoch &+= 1
            inFlightInspectorDirectPeerTarget = nil
            inspectorDirectPeerProfile = nil
            inspectorDirectPeerProfileRoomId = nil
            isLoadingInspectorDirectPeerProfile = false
            return
        }

        if !forceRefresh, let cached = inspectorDirectPeerProfileCache[peerId] {
            inspectorDirectPeerProfile = cached
            inspectorDirectPeerProfileRoomId = roomId
            isLoadingInspectorDirectPeerProfile = false
            if !room.isVirtualContributor {
                Task { [weak self] in
                    await self?.refreshActorPresence(actorId: peerId)
                }
            }
            return
        }

        // Coalesce duplicate in-flight loads (e.g. `selectRoom` + InspectorView `.task`).
        if !forceRefresh,
           let inFlight = inFlightInspectorDirectPeerTarget,
           inFlight.roomId == roomId && inFlight.peerId == peerId
        {
            return
        }

        if !room.isVirtualContributor {
            Task { [weak self] in
                await self?.refreshActorPresence(actorId: peerId)
            }
        }

        inspectorDirectPeerProfileRequestEpoch &+= 1
        let capturedRequest = inspectorDirectPeerProfileRequestEpoch
        let capturedSession = sessionEpoch

        if inspectorDirectPeerProfileRoomId != roomId {
            inspectorDirectPeerProfile = nil
            inspectorDirectPeerProfileRoomId = roomId
        }

        guard inspectorDirectPeerProfileLoaderOverride != nil
            || (sessionState == .signedIn && client != nil)
        else {
            isLoadingInspectorDirectPeerProfile = false
            return
        }

        isLoadingInspectorDirectPeerProfile = (inspectorDirectPeerProfile == nil)
        inFlightInspectorDirectPeerTarget = (roomId: roomId, peerId: peerId)
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
            if inFlightInspectorDirectPeerTarget?.roomId == roomId
                && inFlightInspectorDirectPeerTarget?.peerId == peerId
            {
                inFlightInspectorDirectPeerTarget = nil
            }
        }

        do {
            let fetched: FfiActorProfile?
            if let override = inspectorDirectPeerProfileLoaderOverride {
                fetched = try await override(peerId)
            } else {
                fetched = try await clientBox.client?.getActorProfile(actorUuid: peerId)
            }
            guard !Task.isCancelled,
                  sessionEpoch == capturedSession,
                  inspectorDirectPeerProfileRequestEpoch == capturedRequest,
                  selectedRoomId == roomId
            else { return }
            if var profile = fetched {
                if profile.avatarMxcUri == nil {
                    profile.avatarMxcUri = room.avatarMxc
                        ?? reusableAvatarMxc(for: profile, from: [inspectorDirectPeerProfile, inspectedProfile, myProfile])
                }
                inspectorDirectPeerProfileCache[peerId] = profile
                inspectorDirectPeerProfile = profile
                inspectorDirectPeerProfileRoomId = roomId
            }
            isLoadingInspectorDirectPeerProfile = false
        } catch {
            guard sessionEpoch == capturedSession,
                  inspectorDirectPeerProfileRequestEpoch == capturedRequest,
                  selectedRoomId == roomId
            else { return }
            isLoadingInspectorDirectPeerProfile = false
        }
    }

    // MARK: - Slice 4: App-Local Preferences & Alkemio Notifications Feed

    public var experimentalSpacesEnabled: Bool {
        appPreferences.experimentalSpacesEnabled
    }

    private func applyLoadedAppPreferences(
        _ prefs: FfiAppPreferences,
        fromRemoteEvent: Bool = false,
        commitAsAuthoritative: Bool = true
    ) {
        if fromRemoteEvent && (isWritingAppPreferences || pendingAppPreferencesWrite != nil) {
            return
        }
        let wasExperimentalSpacesEnabled = appPreferences.experimentalSpacesEnabled
        appPreferences = prefs
        if commitAsAuthoritative {
            lastCommittedAppPreferences = prefs
        }
        if prefs.experimentalSpacesEnabled != wasExperimentalSpacesEnabled {
            if prefs.experimentalSpacesEnabled {
                if sessionState == .signedIn || client != nil {
                    bootstrapExperimentalSpaces()
                }
            } else {
                teardownExperimentalSpaces()
            }
        }
        let mappedSendKey: SendKeyBehavior = prefs.sendKey == .enter ? .enter : .commandOrControlEnter
        if sendKeyBehavior != mappedSendKey {
            sendKeyBehavior = mappedSendKey
            onSendKeyBehaviorChanged?(mappedSendKey)
        }
        if linkPreviewsEnabled != prefs.showLinkPreviews {
            linkPreviewsEnabled = prefs.showLinkPreviews
            onLinkPreviewsEnabledChanged?(prefs.showLinkPreviews)
        }
        if showArchivedRooms != prefs.showArchivedChats {
            showArchivedRooms = prefs.showArchivedChats
            onShowArchivedRoomsChanged?(prefs.showArchivedChats)
            refreshCachedRooms()
        }
        publishDockBadgeIfChanged()
    }

    public func refreshAppPreferences() {
        guard !isWritingAppPreferences, pendingAppPreferencesWrite == nil else { return }
        guard let client else { return }
        if let prefs = try? client.appPreferences() {
            applyLoadedAppPreferences(prefs, fromRemoteEvent: false, commitAsAuthoritative: true)
        }
    }

    public func refreshTopReactionEmojis() {
        guard let client else { return }
        if let emojis = try? client.topReactionEmojis(limit: 6), !emojis.isEmpty {
            topReactionEmojis = emojis
        }
    }

    /// Single-flight coalesced preference writer: rapid toggles apply optimistically in order,
    /// serialize writes to Rust/SQLite without out-of-order overwrites, ignore stale remote
    /// `.appPreferencesChanged` echoes while writing, and roll back to `lastCommittedAppPreferences`
    /// if the final write fails.
    public func updateAppPreferences(_ updated: FfiAppPreferences) async {
        applyLoadedAppPreferences(updated, fromRemoteEvent: false, commitAsAuthoritative: false)
        guard appPreferencesWriterOverride != nil || client != nil else {
            lastCommittedAppPreferences = updated
            return
        }
        pendingAppPreferencesWrite = updated
        guard !isWritingAppPreferences else { return }

        isWritingAppPreferences = true
        let capturedSession = sessionEpoch
        let capturedWriteEpoch = appPreferencesWriteEpoch
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
            if sessionEpoch == capturedSession && appPreferencesWriteEpoch == capturedWriteEpoch {
                isWritingAppPreferences = false
            }
        }

        while let next = pendingAppPreferencesWrite {
            pendingAppPreferencesWrite = nil
            do {
                let saved: FfiAppPreferences?
                if let override = appPreferencesWriterOverride {
                    saved = try await override(next)
                } else {
                    saved = try await clientBox.client?.updateAppPreferences(preferences: next)
                }
                guard sessionEpoch == capturedSession,
                      appPreferencesWriteEpoch == capturedWriteEpoch
                else { return }
                if let saved {
                    lastCommittedAppPreferences = saved
                    if pendingAppPreferencesWrite == nil {
                        applyLoadedAppPreferences(saved, fromRemoteEvent: false, commitAsAuthoritative: true)
                    }
                }
            } catch {
                guard sessionEpoch == capturedSession,
                      appPreferencesWriteEpoch == capturedWriteEpoch
                else { return }
                if pendingAppPreferencesWrite == nil {
                    applyLoadedAppPreferences(
                        lastCommittedAppPreferences,
                        fromRemoteEvent: false,
                        commitAsAuthoritative: true
                    )
                    errorBanner = describeError(error)
                }
            }
        }
    }

    public func loadAlkemioNotifications(reset: Bool = true) async {
        guard alkemioNotificationsLoaderOverride != nil || (sessionState == .signedIn && client != nil) else {
            return
        }
        alkemioNotificationsRequestEpoch &+= 1
        let capturedRequest = alkemioNotificationsRequestEpoch
        let capturedSession = sessionEpoch
        let cursor = reset ? nil : alkemioNotificationsEndCursor
        isLoadingAlkemioNotifications = true
        alkemioNotificationsError = nil

        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }

        do {
            let page: FfiAlkemioNotificationsPage?
            if let override = alkemioNotificationsLoaderOverride {
                page = try await override(30, cursor)
            } else {
                page = try await clientBox.client?.listAlkemioNotifications(first: 30, after: cursor)
            }
            guard !Task.isCancelled,
                  sessionEpoch == capturedSession,
                  alkemioNotificationsRequestEpoch == capturedRequest
            else { return }
            if let page {
                if reset {
                    alkemioNotifications = page.items
                } else {
                    var seen = Set(alkemioNotifications.map(\.id))
                    for item in page.items where seen.insert(item.id).inserted {
                        alkemioNotifications.append(item)
                    }
                }
                alkemioNotificationsUnreadCount = page.unreadCount
                alkemioNotificationsEndCursor = page.endCursor
                alkemioNotificationsHasMore = page.hasNextPage
            }
            isLoadingAlkemioNotifications = false
        } catch {
            guard sessionEpoch == capturedSession,
                  alkemioNotificationsRequestEpoch == capturedRequest
            else { return }
            alkemioNotificationsError = describeError(error)
            isLoadingAlkemioNotifications = false
        }
    }

    @discardableResult
    public func markAlkemioNotificationRead(id: String, fromDwellTimer: Bool = false) async -> Bool {
        if !fromDwellTimer && selectedNotificationId == id {
            cancelNotificationDwellTimer()
        }
        guard let idx = alkemioNotifications.firstIndex(where: { $0.id == id }),
              !alkemioNotifications[idx].isRead
        else { return true }
        let previousUnread = alkemioNotificationsUnreadCount
        alkemioNotifications[idx].isRead = true
        if alkemioNotificationsUnreadCount > 0 {
            alkemioNotificationsUnreadCount -= 1
        }
        let nextEpoch = (notificationMutationEpochById[id] ?? 0) &+ 1
        notificationMutationEpochById[id] = nextEpoch
        let capturedSession = sessionEpoch
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        do {
            let serverUnread: UInt32?
            if let override = alkemioNotificationsMarkReadOverride {
                serverUnread = try await override([id])
            } else {
                serverUnread = try await clientBox.client?.markAlkemioNotificationsRead(notificationUuids: [id])
            }
            if sessionEpoch == capturedSession,
               notificationMutationEpochById[id] == nextEpoch,
               let serverUnread
            {
                alkemioNotificationsUnreadCount = serverUnread
            }
            return true
        } catch {
            if sessionEpoch == capturedSession {
                if notificationMutationEpochById[id] == nextEpoch {
                    if let rollbackIdx = alkemioNotifications.firstIndex(where: { $0.id == id }) {
                        alkemioNotifications[rollbackIdx].isRead = false
                    }
                    alkemioNotificationsUnreadCount = previousUnread
                    if !persistedOpenedActivityItemIds.contains(id) {
                        completedActivityQueueItemIds.remove(id)
                    }
                }
                errorBanner = describeError(error)
            }
            return false
        }
    }

    public func markAlkemioNotificationUnread(id: String) async {
        if selectedNotificationId == id {
            cancelNotificationDwellTimer()
        }
        guard let idx = alkemioNotifications.firstIndex(where: { $0.id == id }),
              alkemioNotifications[idx].isRead
        else { return }
        let previousUnread = alkemioNotificationsUnreadCount
        alkemioNotifications[idx].isRead = false
        alkemioNotificationsUnreadCount += 1
        let nextEpoch = (notificationMutationEpochById[id] ?? 0) &+ 1
        notificationMutationEpochById[id] = nextEpoch
        let capturedSession = sessionEpoch
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        do {
            let serverUnread: UInt32?
            if let override = alkemioNotificationsMarkUnreadOverride {
                serverUnread = try await override([id])
            } else {
                serverUnread = try await clientBox.client?.markAlkemioNotificationsUnread(notificationUuids: [id])
            }
            if sessionEpoch == capturedSession,
               notificationMutationEpochById[id] == nextEpoch,
               let serverUnread
            {
                alkemioNotificationsUnreadCount = serverUnread
            }
        } catch {
            if sessionEpoch == capturedSession {
                if notificationMutationEpochById[id] == nextEpoch {
                    if let rollbackIdx = alkemioNotifications.firstIndex(where: { $0.id == id }) {
                        alkemioNotifications[rollbackIdx].isRead = true
                    }
                    alkemioNotificationsUnreadCount = previousUnread
                }
                errorBanner = describeError(error)
            }
        }
    }

    public func toggleAlkemioNotificationRead(id: String) async {
        guard let item = alkemioNotifications.first(where: { $0.id == id }) else { return }
        if item.isRead {
            await markAlkemioNotificationUnread(id: id)
        } else {
            await markAlkemioNotificationRead(id: id)
        }
    }

    /// Switches the active top-level navigation section while preserving each section's own
    /// Column 3 selection (`Chats` owns `selectedRoomId`; `Activity` owns `selectedNotificationId`).
    public func selectNavSection(_ section: NavSection) {
        if section == .spaces && !experimentalSpacesEnabled {
            return
        }
        if section != .activity {
            cancelNotificationDwellTimer()
            showActivityEarlierList = false
            activityQueueSnapshotIds = []
        }
        if section != .spaces {
            closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: true)
            if spaceDiscussion != nil {
                Task { @MainActor [weak self] in
                    await self?.closeSpaceDiscussion()
                }
            }
        }
        selectedNavSection = section
        showAlkemioNotificationsFeed = (section == .activity)
        syncSpaceLiveContext()
        if section == .spaces {
            if spaces.isEmpty, let cached = try? client?.cachedSpaces(), !cached.isEmpty {
                spaces = cached
            }
            let isSpacesStale: Bool = {
                if spaces.isEmpty { return true }
                guard let last = lastSpacesRefreshAt else { return true }
                return Date().timeIntervalSince(last) >= spacesRefreshStalenessInterval
            }()
            if isSpacesStale && !isLoadingSpaces {
                Task { await loadSpaces(refreshRemote: true) }
            }
        } else if section == .activity {
            if alkemioNotifications.isEmpty && !isLoadingAlkemioNotifications {
                Task { await loadAlkemioNotifications(reset: true) }
            }
            // Restart dwell if returning to Activity with an unread notification already selected.
            if let currentId = selectedNotificationId {
                selectNotification(currentId, startDwellTimer: true)
            }
        } else if section == .chats,
                  let roomId = selectedRoomId,
                  case .thread(let rootId) = inspectorMode
        {
            maybeMarkOpenThreadRead(roomId: roomId, rootId: rootId)
        }
    }

    /// Selects a notification in Activity Column 3 and starts a cancellable 1-second dwell timer
    /// to mark it read (prevents accidental skim-reads when arrowing rapidly through the feed).
    public func selectNotification(_ id: String?, startDwellTimer: Bool = true) {
        cancelNotificationDwellTimer()
        selectedNotificationId = id
        guard startDwellTimer,
              let id,
              let item = alkemioNotifications.first(where: { $0.id == id }),
              !item.isRead
        else { return }

        let delayNs = notificationDwellDelayNs
        let capturedEpoch = sessionEpoch
        notificationDwellTask = Task { @MainActor [weak self] in
            if delayNs > 0 {
                try? await Task.sleep(nanoseconds: delayNs)
            }
            guard !Task.isCancelled,
                  let self,
                  self.sessionEpoch == capturedEpoch,
                  self.selectedNotificationId == id,
                  self.isActivitySectionActive
            else { return }
            self.notificationDwellTask = nil
            await self.markAlkemioNotificationRead(id: id, fromDwellTimer: true)
        }
    }

    public func cancelNotificationDwellTimer() {
        notificationDwellTask?.cancel()
        notificationDwellTask = nil
    }

    /// Returns a synced Matrix room ID if `item` points directly to a known chat room.
    public func matchedChatRoomId(for item: FfiAlkemioNotificationItem) -> String? {
        guard item.documentTarget == nil, let raw = item.browserUrl else { return nil }
        if case .openChat(let roomUuid) = routeAlkemioPushUrl(
            rawUrl: raw,
            homeserverUrl: connectionConfig.homeserverURL
        ) {
            if rooms.contains(where: { $0.id == roomUuid }) {
                return roomUuid
            }
        }
        return nil
    }

    /// Returns a validated `http`/`https` browser URL for an Activity notification, preferring
    /// any document target URL over the generic `browserUrl`.
    public static func resolvedActivityHttpUrl(for item: FfiAlkemioNotificationItem) -> URL? {
        guard let raw = item.documentTarget?.url ?? item.browserUrl,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }

    /// Resolves the canonical Activity feed tap action via Rust (`resolveActivityFeedTap`).
    public func activityFeedTapAction(
        for item: FfiAlkemioNotificationItem,
        isCompactPhone: Bool,
        forceBrowser: Bool
    ) -> FfiActivityFeedTapAction {
        resolveActivityFeedTap(
            input: FfiActivityFeedTapInput(
                hasNativeDocumentTarget: item.documentTarget.map { $0.kind != .other } ?? false,
                hasMatchedChatRoom: matchedChatRoomId(for: item) != nil,
                hasHttpUrl: Self.resolvedActivityHttpUrl(for: item) != nil,
                isCompactPhone: isCompactPhone,
                forceBrowser: forceBrowser
            )
        )
    }

    /// Resolves the canonical Activity open-target action via Rust (`resolveActivityOpenTarget`).
    public func activityOpenTargetAction(
        for item: FfiAlkemioNotificationItem,
        forceBrowser: Bool = false
    ) -> FfiActivityOpenTargetAction {
        let hasCommentDeepLink =
            (item.targetRoomId.map { !$0.isEmpty } ?? false)
            && (item.targetMessageId.map { !$0.isEmpty } ?? false)
        return resolveActivityOpenTarget(
            input: FfiActivityOpenTargetInput(
                hasNativeDocumentTarget: item.documentTarget.map { $0.kind != .other } ?? false,
                hasMatchedChatRoom: matchedChatRoomId(for: item) != nil,
                hasCommentDeepLink: hasCommentDeepLink,
                hasSpaceTarget: item.targetSpaceId.map { !$0.isEmpty } ?? false,
                hasHttpUrl: Self.resolvedActivityHttpUrl(for: item) != nil,
                experimentalSpacesEnabled: experimentalSpacesEnabled,
                supportsStandaloneCommentSheet: false,
                forceBrowser: forceBrowser
            )
        )
    }

    /// Opens a notification's target (marking it read immediately and cancelling any dwell timer),
    /// delegating routing precedence to Rust (`resolveActivityOpenTarget`).
    public func openNotificationTarget(
        _ item: FfiAlkemioNotificationItem,
        openInBrowser: (URL) -> Void,
        forceBrowser: Bool = false
    ) {
        cancelNotificationDwellTimer()
        Task { await markAlkemioNotificationRead(id: item.id) }
        switch activityOpenTargetAction(for: item, forceBrowser: forceBrowser) {
        case .openDocument:
            handleNotificationDocumentTap(item, openInBrowser: openInBrowser, forceBrowser: false)
        case .openChatRoom:
            if let roomId = matchedChatRoomId(for: item) {
                selectNavSection(.chats)
                selectRoom(roomId)
            }
        case .openCommentDeepLink:
            Task { await self.openNotificationCommentDeepLink(item) }
        case .openSpace:
            if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
                spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                Task { await self.selectSpaceLens(spaceId, initialPostId: item.targetPostId) }
            }
        case .openBrowser:
            if let url = Self.resolvedActivityHttpUrl(for: item) {
                openInBrowser(url)
            }
        case .none:
            break
        }
    }

    // MARK: - Activity Keyboard Triage (`scope: "activity"`)

    public var filteredActivityNotifications: [FfiAlkemioNotificationItem] {
        AlkemioNotificationsFeedView.filteredItems(alkemioNotifications, filter: activityFilter)
    }

    public func selectNextNotification() {
        let items = filteredActivityNotifications
        guard !items.isEmpty else { return }
        guard let currentId = selectedNotificationId,
              let idx = items.firstIndex(where: { $0.id == currentId })
        else {
            selectNotification(items.first?.id, startDwellTimer: true)
            return
        }
        let nextIdx = min(idx + 1, items.count - 1)
        if items[nextIdx].id != currentId {
            selectNotification(items[nextIdx].id, startDwellTimer: true)
        }
    }

    public func selectPreviousNotification() {
        let items = filteredActivityNotifications
        guard !items.isEmpty else { return }
        guard let currentId = selectedNotificationId,
              let idx = items.firstIndex(where: { $0.id == currentId })
        else {
            selectNotification(items.last?.id, startDwellTimer: true)
            return
        }
        let prevIdx = max(idx - 1, 0)
        if items[prevIdx].id != currentId {
            selectNotification(items[prevIdx].id, startDwellTimer: true)
        }
    }

    public func openSelectedNotification(openInBrowser: (URL) -> Void, forceBrowser: Bool = false) {
        guard let id = selectedNotificationId,
              let item = alkemioNotifications.first(where: { $0.id == id })
        else { return }
        openNotificationTarget(item, openInBrowser: openInBrowser, forceBrowser: forceBrowser)
    }

    public func toggleSelectedNotificationRead() {
        guard let id = selectedNotificationId else { return }
        Task { await toggleAlkemioNotificationRead(id: id) }
    }

    public func clearSelectedNotification() {
        selectNotification(nil, startDwellTimer: false)
    }

    public func markAlkemioNotificationsRead(ids: [String]) async {
        cancelNotificationDwellTimer()
        let unreadIds = ids.filter { id in
            alkemioNotifications.first(where: { $0.id == id })?.isRead == false
        }
        guard !unreadIds.isEmpty else { return }
        let previousUnread = alkemioNotificationsUnreadCount
        let unreadIdSet = Set(unreadIds)
        var updated = alkemioNotifications
        for idx in updated.indices where unreadIdSet.contains(updated[idx].id) {
            updated[idx].isRead = true
        }
        alkemioNotifications = updated
        alkemioNotificationsUnreadCount = previousUnread > UInt32(unreadIds.count)
            ? previousUnread - UInt32(unreadIds.count)
            : 0
        let capturedSession = sessionEpoch
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        do {
            let serverUnread: UInt32?
            if let override = alkemioNotificationsMarkReadOverride {
                serverUnread = try await override(unreadIds)
            } else {
                serverUnread = try await clientBox.client?.markAlkemioNotificationsRead(notificationUuids: unreadIds)
            }
            if sessionEpoch == capturedSession, let serverUnread {
                alkemioNotificationsUnreadCount = serverUnread
            }
        } catch {
            if sessionEpoch == capturedSession {
                var rolledBack = alkemioNotifications
                for idx in rolledBack.indices where unreadIdSet.contains(rolledBack[idx].id) {
                    rolledBack[idx].isRead = false
                }
                alkemioNotifications = rolledBack
                alkemioNotificationsUnreadCount = previousUnread
                errorBanner = describeError(error)
            }
        }
    }

    public func markAllAlkemioNotificationsRead() async {
        cancelNotificationDwellTimer()
        let unreadIds = alkemioNotifications.filter { !$0.isRead }.map(\.id)
        guard !unreadIds.isEmpty else { return }
        let previousUnread = alkemioNotificationsUnreadCount
        let unreadIdSet = Set(unreadIds)
        var updated = alkemioNotifications
        for idx in updated.indices {
            updated[idx].isRead = true
        }
        alkemioNotifications = updated
        alkemioNotificationsUnreadCount = 0
        let capturedSession = sessionEpoch
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        do {
            let serverUnread: UInt32?
            if let override = alkemioNotificationsMarkReadOverride {
                serverUnread = try await override(unreadIds)
            } else {
                serverUnread = try await clientBox.client?.markAlkemioNotificationsRead(notificationUuids: unreadIds)
            }
            if sessionEpoch == capturedSession, let serverUnread {
                alkemioNotificationsUnreadCount = serverUnread
            }
        } catch {
            if sessionEpoch == capturedSession {
                var rolledBack = alkemioNotifications
                for idx in rolledBack.indices where unreadIdSet.contains(rolledBack[idx].id) {
                    rolledBack[idx].isRead = false
                }
                alkemioNotifications = rolledBack
                alkemioNotificationsUnreadCount = previousUnread
                errorBanner = describeError(error)
            }
        }
    }

    /// Routes an incoming push / deep-link URL using Rust's shared `routeAlkemioPushUrl` policy,
    /// falling through to unified `openLink` for Alkemio Spaces, Posts, and Documents.
    @discardableResult
    public func handlePushDeepLink(rawUrl: String) -> FfiPushRouteTarget {
        let target = routeAlkemioPushUrl(
            rawUrl: rawUrl,
            homeserverUrl: connectionConfig.homeserverURL
        )
        switch target {
        case .openChat(let roomUuid):
            selectNavSection(.chats)
            selectRoom(roomUuid)
        case .openExternalUrl(let url):
            if client != nil {
                Task { await self.openLink(url) }
            }
        case .none:
            break
        }
        return target
    }

    // MARK: - Own Profile Avatar, Alkemio Account Privacy & Shared Content (WP-UI5)

    public static let maxAvatarUploadBytes: Int = 20 * 1024 * 1024

    @discardableResult
    public func uploadMyAvatar(fromFileURL url: URL) async -> Bool {
        let mimeType = inferMimeTypeFromFilename(filename: url.lastPathComponent)
        guard ["image/png", "image/jpeg", "image/webp"].contains(mimeType) else {
            profileError = ClarityStrings.profileAvatarTypeError
            return false
        }
        let maxBytes = Self.maxAvatarUploadBytes
        enum AvatarReadError: Error {
            case empty
            case tooLarge
        }
        do {
            let (bytes, aspectRatio): (Data, Double?) = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer {
                    if scoped {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                if let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey]),
                   let size = resourceValues.fileSize,
                   size > maxBytes
                {
                    throw AvatarReadError.tooLarge
                }
                let data = try Data(contentsOf: url, options: [.mappedIfSafe])
                guard !data.isEmpty else {
                    throw AvatarReadError.empty
                }
                guard data.count <= maxBytes else {
                    throw AvatarReadError.tooLarge
                }
                let ratio = Self.extractImageAspectRatio(from: data)
                return (data, ratio)
            }.value
            let filename = url.lastPathComponent.isEmpty ? "avatar.png" : url.lastPathComponent
            return await uploadMyAvatar(
                bytes: bytes,
                mimeType: mimeType,
                filename: filename,
                aspectRatio: aspectRatio
            )
        } catch AvatarReadError.empty {
            profileError = ClarityStrings.profileAvatarEmptyError
            return false
        } catch AvatarReadError.tooLarge {
            profileError = ClarityStrings.profileAvatarTooLarge
            return false
        } catch {
            profileError = ClarityStrings.profileAvatarReadError
            return false
        }
    }

    @discardableResult
    public func uploadMyAvatar(
        bytes: Data,
        mimeType: String,
        filename: String,
        aspectRatio: Double? = nil
    ) async -> Bool {
        guard sessionState == .signedIn, client != nil || uploadMyAvatarOverride != nil else {
            return false
        }
        guard !isUploadingMyAvatar else { return false }

        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }

        let capturedSession = sessionEpoch
        profileRequestEpoch &+= 1
        let capturedProfile = profileRequestEpoch
        isUploadingMyAvatar = true
        profileError = nil

        do {
            let updated: FfiActorProfile?
            if let override = uploadMyAvatarOverride {
                updated = try await override(bytes, mimeType, filename, aspectRatio)
            } else {
                updated = try await clientBox.client?.uploadMyAvatar(
                    bytes: bytes,
                    mimeType: mimeType,
                    filename: filename,
                    aspectRatio: aspectRatio
                )
            }
            guard sessionEpoch == capturedSession else {
                return false
            }
            isUploadingMyAvatar = false
            guard let updated else {
                return false
            }
            profileSaveCompletedEpoch &+= 1
            myProfileEpoch &+= 1
            let capturedSelfEpoch = myProfileEpoch
            myProfile = updated
            if inspectedProfile?.id == updated.id || inspectedProfile?.isSelf == true {
                inspectedProfile = updated
            }
            if updated.avatarMxcUri == nil, let hydrationClient = clientBox.client {
                hydrateProfileAvatar(
                    actorId: updated.id,
                    expectedAvatarFileId: updated.avatarFileId,
                    sessionEpoch: capturedSession,
                    profileEpoch: capturedProfile,
                    selfProfileEpoch: capturedSelfEpoch,
                    client: hydrationClient
                )
            }
            return true
        } catch {
            if sessionEpoch == capturedSession {
                isUploadingMyAvatar = false
                profileError = describeError(error)
            }
            return false
        }
    }

    @discardableResult
    public func removeMyAvatar() async -> Bool {
        guard sessionState == .signedIn, client != nil || removeMyAvatarOverride != nil else {
            return false
        }
        guard !isUploadingMyAvatar else { return false }

        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }

        let capturedSession = sessionEpoch
        profileRequestEpoch &+= 1
        isUploadingMyAvatar = true
        profileError = nil

        do {
            let updated: FfiActorProfile?
            if let override = removeMyAvatarOverride {
                updated = try await override()
            } else {
                updated = try await clientBox.client?.removeMyAvatar()
            }
            guard sessionEpoch == capturedSession else {
                return false
            }
            isUploadingMyAvatar = false
            guard let updated else {
                return false
            }
            profileSaveCompletedEpoch &+= 1
            myProfileEpoch &+= 1
            myProfile = updated
            if inspectedProfile?.id == updated.id || inspectedProfile?.isSelf == true {
                inspectedProfile = updated
            }
            return true
        } catch {
            if sessionEpoch == capturedSession {
                isUploadingMyAvatar = false
                profileError = describeError(error)
            }
            return false
        }
    }

    private static func detectAvatarMimeType(for url: URL) -> String {
        if let type = UTType(filenameExtension: url.pathExtension),
           let mime = type.preferredMIMEType?.lowercased()
        {
            return mime
        }
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        default: return "application/octet-stream"
        }
    }

    nonisolated private static func extractImageAspectRatio(from data: Data) -> Double? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = props[kCGImagePropertyPixelHeight] as? NSNumber,
              height.doubleValue > 0,
              width.doubleValue > 0
        else {
            return nil
        }
        return width.doubleValue / height.doubleValue
    }

    public func loadAccountPrivacySettings() async {
        guard sessionState == .signedIn, client != nil || accountPrivacyLoaderOverride != nil else {
            return
        }
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }

        let capturedSession = sessionEpoch
        let capturedWriteEpoch = accountPrivacyWriteEpoch
        isLoadingAccountPrivacySettings = true
        accountPrivacyError = nil

        do {
            let loaded: FfiAccountPrivacySettings?
            if let override = accountPrivacyLoaderOverride {
                loaded = try await override()
            } else {
                loaded = try await clientBox.client?.getAccountPrivacySettings()
            }
            guard sessionEpoch == capturedSession else { return }
            isLoadingAccountPrivacySettings = false
            guard let loaded else { return }
            if accountPrivacyWriteEpoch == capturedWriteEpoch
                && !isWritingAccountPrivacy
                && pendingAccountPrivacyWrite == nil
            {
                accountPrivacySettings = loaded
                lastCommittedAccountPrivacy = loaded
            }
        } catch {
            if sessionEpoch == capturedSession {
                isLoadingAccountPrivacySettings = false
                accountPrivacyError = describeError(error)
            }
        }
    }

    public func updateAccountPrivacySettings(_ next: FfiAccountPrivacySettings) async {
        guard sessionState == .signedIn, client != nil || accountPrivacyWriterOverride != nil else {
            return
        }
        if lastCommittedAccountPrivacy == nil {
            lastCommittedAccountPrivacy = accountPrivacySettings
        }
        accountPrivacySettings = next
        accountPrivacyError = nil
        accountPrivacyWriteEpoch &+= 1

        if isWritingAccountPrivacy {
            pendingAccountPrivacyWrite = next
            return
        }

        let capturedSession = sessionEpoch
        isWritingAccountPrivacy = true
        isSavingAccountPrivacySettings = true
        var target: FfiAccountPrivacySettings? = next

        defer {
            if sessionEpoch == capturedSession {
                isWritingAccountPrivacy = false
                isSavingAccountPrivacySettings = false
            }
        }

        while let current = target {
            pendingAccountPrivacyWrite = nil
            let clientBox = ClientBox(client)
            let opId = beginProfileOperation()
            do {
                let committed: FfiAccountPrivacySettings?
                if let override = accountPrivacyWriterOverride {
                    committed = try await override(current)
                } else {
                    committed = try await clientBox.client?.updateAccountPrivacySettings(settings: current)
                }
                clientBox.client = nil
                endProfileOperation(opId)
                guard sessionEpoch == capturedSession else { return }
                if let committed {
                    lastCommittedAccountPrivacy = committed
                    if pendingAccountPrivacyWrite == nil {
                        accountPrivacySettings = committed
                    }
                }
            } catch {
                clientBox.client = nil
                endProfileOperation(opId)
                guard sessionEpoch == capturedSession else { return }
                accountPrivacyError = describeError(error)
                if pendingAccountPrivacyWrite == nil {
                    // Refresh authoritative server state so partial GraphQL commits never drift.
                    let refreshBox = ClientBox(client)
                    let refreshOpId = beginProfileOperation()
                    let refreshed: FfiAccountPrivacySettings?
                    do {
                        if let loader = accountPrivacyLoaderOverride {
                            refreshed = try await loader()
                        } else {
                            refreshed = try await refreshBox.client?.getAccountPrivacySettings()
                        }
                    } catch {
                        refreshed = nil
                    }
                    refreshBox.client = nil
                    endProfileOperation(refreshOpId)
                    guard sessionEpoch == capturedSession else { return }
                    if pendingAccountPrivacyWrite == nil {
                        if let refreshed {
                            lastCommittedAccountPrivacy = refreshed
                            accountPrivacySettings = refreshed
                        } else if let fallback = lastCommittedAccountPrivacy {
                            accountPrivacySettings = fallback
                        }
                    }
                }
            }
            target = pendingAccountPrivacyWrite
        }
    }

    public func refreshSharedContentCounts(for roomId: String) {
        guard selectedRoomId == roomId else { return }
        sharedContentCountsEpoch &+= 1
        let capturedCountsEpoch = sharedContentCountsEpoch
        let capturedSession = sessionEpoch

        if let override = sharedContentCountsOverride {
            do {
                sharedContentCounts = try override(roomId)
            } catch {
                // Non-fatal: keep existing counts if local index query fails.
            }
            return
        }
        guard let currentClient = client else { return }
        let clientBox = ClientBox(currentClient)
        let opId = beginProfileOperation()
        Task { [weak self] in
            defer {
                clientBox.client = nil
                self?.endProfileOperation(opId)
            }
            let fetched: FfiSharedContentCounts? = await Task.detached(priority: .userInitiated) {
                try? clientBox.client?.roomSharedContentCounts(roomUuid: roomId)
            }.value
            guard let self,
                  self.sessionEpoch == capturedSession,
                  self.selectedRoomId == roomId,
                  self.sharedContentCountsEpoch == capturedCountsEpoch,
                  let fetched
            else {
                return
            }
            self.sharedContentCounts = fetched
        }
    }

    public func loadSharedContent(
        for roomId: String,
        kind: FfiSharedContentKind,
        reset: Bool = true
    ) {
        guard selectedRoomId == roomId else { return }
        let pageLimit: UInt32 = 30
        let beforeTsMs: Int64? = reset ? nil : sharedContentItems.last?.timestampMs
        sharedContentListEpoch &+= 1
        let capturedListEpoch = sharedContentListEpoch
        let capturedSession = sessionEpoch
        if reset {
            sharedContentTab = kind
        }

        if let override = sharedContentListOverride {
            isLoadingSharedContent = true
            defer { isLoadingSharedContent = false }
            do {
                let page = try override(roomId, kind, beforeTsMs, pageLimit)
                applyLoadedSharedContentPage(page, for: roomId, kind: kind, reset: reset, pageLimit: pageLimit)
            } catch {
                errorBanner = describeError(error)
            }
            return
        }

        guard let currentClient = client else {
            if reset {
                sharedContentItems = []
                sharedContentHasMore = false
            }
            return
        }
        isLoadingSharedContent = true
        let clientBox = ClientBox(currentClient)
        let opId = beginProfileOperation()
        Task { [weak self] in
            defer {
                clientBox.client = nil
                self?.endProfileOperation(opId)
            }
            let result: Result<[FfiSharedContentItem], Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let items = try clientBox.client?.listRoomSharedContent(
                        roomUuid: roomId,
                        kind: kind,
                        beforeTsMs: beforeTsMs,
                        limit: pageLimit
                    ) ?? []
                    return .success(items)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self,
                  self.sessionEpoch == capturedSession,
                  self.selectedRoomId == roomId,
                  self.sharedContentListEpoch == capturedListEpoch
            else {
                return
            }
            self.isLoadingSharedContent = false
            switch result {
            case .success(let page):
                self.applyLoadedSharedContentPage(page, for: roomId, kind: kind, reset: reset, pageLimit: pageLimit)
            case .failure(let error):
                self.errorBanner = self.describeError(error)
            }
        }
    }

    /// Merges newly arrived items from the top page on `timelineUpdated` / `outboxUpdated`
    /// without wiping already-loaded older pagination pages or resetting scroll position.
    private func mergeNewestSharedContentPage(for roomId: String, kind: FfiSharedContentKind) {
        guard selectedRoomId == roomId, sharedContentTab == kind else { return }
        let pageLimit: UInt32 = 30
        let capturedSession = sessionEpoch
        let capturedListEpoch = sharedContentListEpoch

        if let override = sharedContentListOverride {
            if let page = try? override(roomId, kind, nil, pageLimit) {
                prependNewSharedContentItems(page, for: roomId, kind: kind)
            }
            return
        }
        guard let currentClient = client else { return }
        let clientBox = ClientBox(currentClient)
        let opId = beginProfileOperation()
        Task { [weak self] in
            defer {
                clientBox.client = nil
                self?.endProfileOperation(opId)
            }
            let page: [FfiSharedContentItem]? = await Task.detached(priority: .utility) {
                try? clientBox.client?.listRoomSharedContent(
                    roomUuid: roomId,
                    kind: kind,
                    beforeTsMs: nil,
                    limit: pageLimit
                )
            }.value
            guard let self,
                  self.sessionEpoch == capturedSession,
                  self.selectedRoomId == roomId,
                  self.sharedContentTab == kind,
                  self.sharedContentListEpoch == capturedListEpoch,
                  let page
            else {
                return
            }
            self.prependNewSharedContentItems(page, for: roomId, kind: kind)
        }
    }

    private func applyLoadedSharedContentPage(
        _ page: [FfiSharedContentItem],
        for roomId: String,
        kind: FfiSharedContentKind,
        reset: Bool,
        pageLimit: UInt32
    ) {
        guard selectedRoomId == roomId else { return }
        if reset {
            sharedContentTab = kind
            sharedContentItems = page
        } else if sharedContentTab == kind {
            var existingKeys = Set(sharedContentItems.map { sharedContentItemKey($0) })
            for item in page {
                let key = sharedContentItemKey(item)
                if existingKeys.insert(key).inserted {
                    sharedContentItems.append(item)
                }
            }
        }
        sharedContentHasMore = page.count >= Int(pageLimit)
    }

    private func prependNewSharedContentItems(
        _ newestPage: [FfiSharedContentItem],
        for roomId: String,
        kind: FfiSharedContentKind
    ) {
        guard selectedRoomId == roomId, sharedContentTab == kind else { return }
        if sharedContentItems.isEmpty {
            sharedContentItems = newestPage
            return
        }
        let existingKeys = Set(sharedContentItems.map { sharedContentItemKey($0) })
        let additions = newestPage.filter { !existingKeys.contains(sharedContentItemKey($0)) }
        if additions.isEmpty { return }
        if additions.count == newestPage.count && newestPage.count >= 30 {
            // More than a full page of new items arrived since the last fetch; reset cleanly to
            // the newest page so no gap is left in the middle of the list.
            sharedContentItems = newestPage
            sharedContentHasMore = true
        } else {
            sharedContentItems.insert(contentsOf: additions, at: 0)
        }
    }

    public func openSharedContent(tab: FfiSharedContentKind) {
        sharedContentTab = tab
        inspectorMode = .sharedMedia
        if let roomId = selectedRoomId {
            refreshSharedContentCounts(for: roomId)
            loadSharedContent(for: roomId, kind: tab, reset: true)
        }
    }

    private func sharedContentItemKey(_ item: FfiSharedContentItem) -> String {
        "\(item.messageId)|\(item.mxcUri ?? "")|\(item.url ?? "")"
    }

    public func openActorProfile(actorId: String) async {
        guard sessionState == .signedIn, client != nil else {
            return
        }
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        let capturedSession = sessionEpoch
        let capturedSaveCompleted = profileSaveCompletedEpoch
        profileRequestEpoch &+= 1
        let capturedProfile = profileRequestEpoch
        inspectedProfile = myProfile?.id == actorId ? myProfile : nil
        profileError = nil
        isLoadingProfile = true
        // Note: intentionally do NOT clear `isSavingProfile` when opening/reopening the sheet
        // so an in-flight own-profile save stays serialized until it actually finishes.
        showActorProfileSheet = true
        let isKnownVirtualContributor = roomMembersByActorId[actorId]?.isVirtualContributor == true
            || allJoinedRoomsById.values.contains(where: { $0.directPeerId == actorId && $0.isVirtualContributor })
        if myProfile?.id != actorId && !isKnownVirtualContributor {
            Task { [weak self] in
                await self?.refreshActorPresence(actorId: actorId)
            }
        }
        do {
            guard var profile = try await clientBox.client?.getActorProfile(actorUuid: actorId) else {
                return
            }
            guard sessionEpoch == capturedSession, profileRequestEpoch == capturedProfile else {
                return
            }
            // If an own-profile save committed while this read was in flight, do not let the
            // older read overwrite `myProfile` or regress a reopened self-profile sheet!
            if profile.isSelf && profileSaveCompletedEpoch != capturedSaveCompleted {
                if let latestSelf = myProfile, latestSelf.id == profile.id {
                    inspectedProfile = latestSelf
                }
                isLoadingProfile = false
                return
            }
            if profile.avatarMxcUri == nil {
                profile.avatarMxcUri = reusableAvatarMxc(
                    for: profile,
                    from: [inspectedProfile, myProfile]
                )
            }
            inspectedProfile = profile
            var capturedSelfEpoch: UInt64? = nil
            if profile.isSelf || myProfile?.id == profile.id {
                myProfileEpoch &+= 1
                capturedSelfEpoch = myProfileEpoch
                myProfile = profile
            }
            isLoadingProfile = false
            if let hydrationClient = clientBox.client {
                hydrateProfileAvatar(
                    actorId: profile.id,
                    expectedAvatarFileId: profile.avatarFileId,
                    sessionEpoch: capturedSession,
                    profileEpoch: capturedProfile,
                    selfProfileEpoch: capturedSelfEpoch,
                    client: hydrationClient
                )
            }
        } catch {
            guard sessionEpoch == capturedSession, profileRequestEpoch == capturedProfile else {
                return
            }
            profileError = describeError(error)
            isLoadingProfile = false
        }
    }

    public func openMyProfile() async {
        guard sessionState == .signedIn, client != nil else {
            return
        }
        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }
        let capturedSession = sessionEpoch
        let capturedSaveCompleted = profileSaveCompletedEpoch
        profileRequestEpoch &+= 1
        let capturedProfile = profileRequestEpoch
        inspectedProfile = myProfile
        profileError = nil
        isLoadingProfile = true
        // Keep `isSavingProfile` untouched across sheet reopen so concurrent saves cannot race.
        showActorProfileSheet = true
        do {
            guard var profile = try await clientBox.client?.getMyProfile() else {
                return
            }
            guard sessionEpoch == capturedSession, profileRequestEpoch == capturedProfile else {
                return
            }
            // If an own-profile save committed while this read was in flight, reject the stale
            // read so it can never overwrite `myProfile` or regress the reopened sheet.
            if profileSaveCompletedEpoch != capturedSaveCompleted {
                if let latestSelf = myProfile {
                    inspectedProfile = latestSelf
                }
                isLoadingProfile = false
                return
            }
            if profile.avatarMxcUri == nil {
                profile.avatarMxcUri = reusableAvatarMxc(for: profile, from: [myProfile])
            }
            myProfileEpoch &+= 1
            let capturedSelfEpoch = myProfileEpoch
            myProfile = profile
            inspectedProfile = profile
            isLoadingProfile = false
            if let hydrationClient = clientBox.client {
                hydrateProfileAvatar(
                    actorId: profile.id,
                    expectedAvatarFileId: profile.avatarFileId,
                    sessionEpoch: capturedSession,
                    profileEpoch: capturedProfile,
                    selfProfileEpoch: capturedSelfEpoch,
                    client: hydrationClient
                )
            }
        } catch {
            guard sessionEpoch == capturedSession, profileRequestEpoch == capturedProfile else {
                return
            }
            profileError = describeError(error)
            isLoadingProfile = false
        }
    }

    @discardableResult
    public func updateMyProfile(
        _ input: FfiUpdateActorProfileInput,
        expectedActorId: String? = nil
    ) async -> Bool {
        guard sessionState == .signedIn, client != nil else {
            return false
        }
        // Serialize own-profile saves even across sheet close/reopen so two mutations can never
        // race out of order on `server-go`.
        guard !isSavingProfile else { return false }
        // Require BOTH ownership (`isSelf`) and `can.update` before saving so a managed
        // Organization or Agent with `can.update == true` can never accidentally overwrite
        // the signed-in user's own profile.
        if let expectedActorId {
            guard let target = inspectedProfile,
                  target.id == expectedActorId,
                  target.isSelf,
                  target.can.update
            else {
                return false
            }
        } else if let currentSelf = myProfile, !currentSelf.can.update {
            return false
        }

        let clientBox = ClientBox(client)
        let opId = beginProfileOperation()
        defer {
            clientBox.client = nil
            endProfileOperation(opId)
        }

        let preSaveSelfSnapshot = myProfile
        let preSaveInspectedSnapshot = inspectedProfile

        let capturedSession = sessionEpoch
        // Advance `profileRequestEpoch` BEFORE saving so any older `openMyProfile()` /
        // `openActorProfile()` read that started before this save can never overwrite the
        // saved profile when it completes later.
        profileRequestEpoch &+= 1
        let capturedProfile = profileRequestEpoch
        profileSaveEpoch &+= 1
        let capturedSave = profileSaveEpoch
        isLoadingProfile = false
        isSavingProfile = true
        profileError = nil
        do {
            guard var updated = try await clientBox.client?.updateMyProfile(input: input) else {
                return false
            }
            guard sessionEpoch == capturedSession else { return false }
            // Reuse a hydrated avatar URL ONLY from a single profile snapshot whose BOTH
            // `id` AND `avatarFileId` match `updated` (never borrowing another actor's URL!).
            if updated.avatarMxcUri == nil {
                updated.avatarMxcUri = reusableAvatarMxc(
                    for: updated,
                    from: [myProfile, inspectedProfile, preSaveSelfSnapshot, preSaveInspectedSnapshot]
                )
            }
            var committedSelfEpoch: UInt64? = nil
            if profileSaveEpoch == capturedSave {
                profileSaveCompletedEpoch &+= 1
                myProfileEpoch &+= 1
                committedSelfEpoch = myProfileEpoch
                myProfile = updated
                isSavingProfile = false
                // Reconcile even a reopened self-profile sheet (whose `profileRequestEpoch`
                // advanced during the save) whenever the sheet is currently inspecting self!
                if inspectedProfile?.id == updated.id {
                    inspectedProfile = updated
                }
            }
            if updated.avatarMxcUri == nil,
               updated.avatarFileId != nil,
               let committedSelfEpoch,
               let hydrationClient = clientBox.client
            {
                let sheetEpoch = inspectedProfile?.id == updated.id ? profileRequestEpoch : nil
                hydrateProfileAvatar(
                    actorId: updated.id,
                    expectedAvatarFileId: updated.avatarFileId,
                    sessionEpoch: capturedSession,
                    profileEpoch: sheetEpoch,
                    selfProfileEpoch: committedSelfEpoch,
                    client: hydrationClient
                )
            }
            return profileRequestEpoch == capturedProfile && inspectedProfile?.id == updated.id
        } catch {
            guard sessionEpoch == capturedSession else { return false }
            if profileSaveEpoch == capturedSave {
                isSavingProfile = false
            }
            if profileRequestEpoch == capturedProfile {
                profileError = describeError(error)
            }
            return false
        }
    }

    /// Hydrates the server-issued Matrix `avatar_url` locator ID asynchronously without
    /// blocking initial GraphQL profile display or profile saves. Validates both request
    /// generation and `avatarFileId` so stale lookups never restore an outdated avatar,
    /// and clears its strong `AlkemioClientProtocol` reference BEFORE signalling completion.
    private func hydrateProfileAvatar(
        actorId: String,
        expectedAvatarFileId: String?,
        sessionEpoch capturedSession: UInt64,
        profileEpoch capturedProfile: UInt64?,
        selfProfileEpoch capturedSelfEpoch: UInt64?,
        client: AlkemioClientProtocol
    ) {
        let box = ClientBox(client)
        let opId = beginProfileOperation()
        Task { @MainActor [weak self] in
            let avatarMxc = try? await box.client?.getActorAvatarMxc(actorUuid: actorId)
            box.client = nil
            defer { self?.endProfileOperation(opId) }
            guard let avatarMxc,
                  let self,
                  self.sessionEpoch == capturedSession
            else {
                return
            }
            if let capturedSelfEpoch,
               self.myProfileEpoch == capturedSelfEpoch,
               self.myProfile?.id == actorId,
               self.myProfile?.avatarFileId == expectedAvatarFileId
            {
                self.myProfile?.avatarMxcUri = avatarMxc
            }
            if let capturedProfile,
               self.profileRequestEpoch == capturedProfile,
               self.inspectedProfile?.id == actorId,
               self.inspectedProfile?.avatarFileId == expectedAvatarFileId
            {
                self.inspectedProfile?.avatarMxcUri = avatarMxc
            }
        }
    }

    // MARK: - Spaces Hierarchy Readiness (Post-MVP UI, Day-1 Core Hook)

    public func loadHierarchyScope(scopeId: String? = nil) {
        guard let client else { return }
        do {
            hierarchyScope = try client.loadHierarchyScope(scopeUuid: scopeId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    // MARK: - Helpers

    private func ensureClient() throws -> AlkemioClientProtocol {
        if let existing = client {
            return existing
        }
        let created = try clientFactory(connectionConfig.ffiConfig(dataDir: dataDir), secureStore)
        self.client = created
        return created
    }

    private func admitEventSubscription(
        client: AlkemioClientProtocol,
        expectedTransitionEpoch: UInt64,
        expectedSessionEpoch: UInt64
    ) async throws -> (subscription: FfiSubscription, subscriptionEpoch: UInt64)? {
        guard authTransitionEpoch == expectedTransitionEpoch,
              sessionEpoch == expectedSessionEpoch
        else { return nil }
        activeSubscriptionEpoch &+= 1
        let subscriptionEpoch = activeSubscriptionEpoch
        eventSubscription?.cancel()
        eventSubscription = nil
        documentEventSubscription?.cancel()
        documentEventSubscription = nil
        for session in openMemoSessions.values {
            session.closeWindowNow()
        }
        openMemoSessions.removeAll()
        activeMobileDocumentId = nil
        let openWopiIds = Array(openWopiWindowIds.union(wopiSessionsByDocId.keys))
        for docId in openWopiIds {
            onCloseWopiWindow?(docId)
        }
        let openPdfIds = Array(openPdfWindowIds.union(pdfDocumentsByDocId.keys))
        for docId in openPdfIds {
            onClosePdfWindow?(docId)
        }
        if let capturedClient = self.client {
            Task {
                try? await capturedClient.clearAllRoomInterestSlots()
            }
        }
        resetSpacesAndWopiState()
        let subscription = try await client.subscribeEvents(
            listener: EventListenerBridge(store: self, subscriptionEpoch: subscriptionEpoch)
        )
        guard authTransitionEpoch == expectedTransitionEpoch,
              sessionEpoch == expectedSessionEpoch,
              activeSubscriptionEpoch == subscriptionEpoch
        else {
            subscription.cancel()
            return nil
        }
        return (subscription, subscriptionEpoch)
    }

    private func activateAdmittedSession(
        client: AlkemioClientProtocol,
        admitted: (subscription: FfiSubscription, subscriptionEpoch: UInt64),
        expectedTransitionEpoch: UInt64,
        expectedSessionEpoch: UInt64
    ) async {
        guard authTransitionEpoch == expectedTransitionEpoch,
              sessionEpoch == expectedSessionEpoch,
              activeSubscriptionEpoch == admitted.subscriptionEpoch
        else {
            admitted.subscription.cancel()
            return
        }
        eventSubscription = admitted.subscription
        documentEventSubscription?.cancel()
        documentEventSubscription = nil
        let docSubEpoch = admitted.subscriptionEpoch
        if let docSub = try? await client.subscribeDocumentEvents(
            listener: DocumentEventListenerBridge(store: self, subscriptionEpoch: docSubEpoch)
        ) {
            if activeSubscriptionEpoch == docSubEpoch {
                documentEventSubscription = docSub
            } else {
                docSub.cancel()
            }
        }
        refreshCachedRooms()
        do {
            try await client.startSync()
        } catch let syncError {
            guard authTransitionEpoch == expectedTransitionEpoch,
                  sessionEpoch == expectedSessionEpoch
            else { return }
            // Never show `.signedOut` while Rust still holds an active authenticated runtime or
            // running outbox: retire the client cleanly first. If `retireCurrentClient()` throws
            // while `self.client != nil`, Rust's reversible `shutdown()` aborted before terminal
            // teardown so the authenticated session, outbox, and `eventSubscription` remain live.
            do {
                try await retireCurrentClient()
            } catch let retireError {
                guard authTransitionEpoch == expectedTransitionEpoch else { return }
                let isUnauthenticatedSyncError: Bool = {
                    if case FfiError.Unauthenticated = syncError { return true }
                    return false
                }()
                if sessionEpoch == expectedSessionEpoch,
                   activeSignOutTask == nil,
                   !isUnauthenticatedSyncError,
                   self.client != nil
                {
                    let msg = describeError(syncError)
                    syncStatus = .disconnected
                    sessionState = .signedIn
                    errorBanner = "\(msg) (\(describeError(retireError)))"
                    publishDockBadgeIfChanged()
                    return
                }
            }
            guard authTransitionEpoch == expectedTransitionEpoch else { return }
            sessionState = .signedOut
            errorBanner = describeError(syncError)
            return
        }
        if authTransitionEpoch == expectedTransitionEpoch, sessionEpoch == expectedSessionEpoch {
            sessionState = .signedIn
            refreshCachedActorPresence()
            publishDockBadgeIfChanged()
            restorePendingInitialSelectedRoomIfAvailable()
        }
    }

    private func mergeTimelineItems(
        existing: [FfiTimelineItem],
        incoming: [FfiTimelineItem]
    ) -> [FfiTimelineItem] {
        var byId: [String: FfiTimelineItem] = [:]
        for item in existing {
            byId[item.id] = item
        }
        for item in incoming {
            byId[item.id] = item
        }
        return byId.values.sorted { lhs, rhs in
            if lhs.timestampMs == rhs.timestampMs {
                return lhs.id < rhs.id
            }
            return lhs.timestampMs < rhs.timestampMs
        }
    }

    @discardableResult
    private func persistDraft(roomId: String, text: String, mode: ComposerMode? = nil) -> UInt64 {
        if let idx = rooms.firstIndex(where: { $0.id == roomId }) {
            rooms[idx].draftText = text.isEmpty ? nil : text
        }
        guard let client else { return 0 }
        let effectiveMode = mode ?? composerMode
        let replyId: String?
        let editingId: String?
        switch effectiveMode {
        case .normal:
            replyId = nil
            editingId = nil
        case .reply(let target):
            replyId = target.id
            editingId = nil
        case .edit(let target):
            replyId = nil
            editingId = target.id
        }
        let rev = (try? client.saveDraft(
            roomUuid: roomId,
            text: text,
            replyToUuid: replyId,
            threadRootUuid: nil,
            editingUuid: editingId
        )) ?? 0
        if rev > 0 {
            latestPersistedMainDraftRevByRoomId[roomId] = max(
                latestPersistedMainDraftRevByRoomId[roomId] ?? 0,
                rev
            )
        }
        return rev
    }

    private func flushPendingDraftNow() {
        let hadPendingDraft = draftSaveTask != nil
        draftSaveTask?.cancel()
        draftSaveTask = nil
        if hadPendingDraft, let roomId = selectedRoomId {
            persistDraft(roomId: roomId, text: composerText, mode: composerMode)
        }
    }

    private func notifyTyping(roomId: String, typing: Bool) {
        typingResetTask?.cancel()
        Task {
            try? await client?.setTyping(roomUuid: roomId, typing: typing)
        }
        if typing {
            typingResetTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                try? await self?.client?.setTyping(roomUuid: roomId, typing: false)
            }
        }
    }

    @discardableResult
    private func markLatestRead(roomId: String, eventId: String, threadRootId: String?) async -> Bool {
        guard let client else { return false }
        do {
            try await client.markRead(
                roomUuid: roomId,
                eventUuid: eventId,
                private: false,
                threadRootUuid: threadRootId
            )
            return true
        } catch {
            return false
        }
    }

    // MARK: - Native Collab Documents (`WP-COLLAB-1b`)

    public func currentCollabIdentity() -> CollabIdentity {
        let name = myProfile?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (name?.isEmpty == false ? name! : nil) ?? "Alkemio Member"
        let palette = ["#0B7285", "#2B8A3E", "#C92A2A", "#862E9C", "#D9480F", "#1864AB"]
        let idx = Int(myProfile?.avatarColorIndex ?? 0) % palette.count
        return CollabIdentity(name: resolvedName, color: palette[idx])
    }

    /// Returns an existing open `MemoDocumentSession` for `documentId` or creates one bound to
    /// the current authenticated Rust client.
    public func memoSession(
        for documentId: String,
        fallbackTitle: String? = nil,
        fallbackUrl: String? = nil
    ) -> MemoDocumentSession {
        if let existing = openMemoSessions[documentId], !existing.isClosed {
            if let fallbackTitle, !fallbackTitle.isEmpty {
                existing.fallbackTitle = fallbackTitle
            }
            if let fallbackUrl, !fallbackUrl.isEmpty {
                existing.fallbackUrl = fallbackUrl
            }
            return existing
        }

        let clientBox = ClientBox(client)
        let session = MemoDocumentSession(
            documentId: documentId,
            fallbackTitle: fallbackTitle ?? ClarityStrings.docKindMemo,
            fallbackUrl: fallbackUrl,
            openHandler: { id, intent, identity in
                guard let c = clientBox.client else {
                    throw FfiError.Unauthenticated(message: "Sign in to open documents.")
                }
                return try await c.openMemo(id: id, intent: intent, identity: identity)
            },
            infoHandler: { id in
                guard let c = clientBox.client else { return nil }
                return try await c.documentInfo(id: id)
            },
            renameHandler: { id, title in
                guard let c = clientBox.client else {
                    throw FfiError.Unauthenticated(message: "Sign in to rename documents.")
                }
                try await c.renameDocument(id: id, title: title)
            },
            deleteHandler: { id in
                guard let c = clientBox.client else {
                    throw FfiError.Unauthenticated(message: "Sign in to delete documents.")
                }
                try await c.deleteDocument(id: id)
            },
            identityProvider: { [weak self] in
                self?.currentCollabIdentity() ?? CollabIdentity(name: "Alkemio Member", color: "#0B7285")
            }
        )
        openMemoSessions[documentId] = session
        return session
    }

    public func closeMemoSession(documentId: String) {
        openPopoutMemoIds.remove(documentId)
        if let session = openMemoSessions.removeValue(forKey: documentId) {
            session.closeWindowNow()
        }
        if activeMobileDocumentId == documentId {
            activeMobileDocumentId = nil
        }
    }

    /// Closes a pop-out / full-screen Memo window, preserving the underlying Yjs session if the
    /// same Memo is currently docked in the Space Workbench.
    public func closePopoutMemo(documentId: String) {
        openPopoutMemoIds.remove(documentId)
        if activeMobileDocumentId == documentId {
            activeMobileDocumentId = nil
        }
        if dockedSpaceMemoId != documentId {
            closeMemoSession(documentId: documentId)
        }
    }

    /// Returns an existing open `WhiteboardDocumentSession` for `documentId` or creates one bound
    /// to the current authenticated Rust client (`WP-COLLAB-2b`).
    public func whiteboardSession(
        for documentId: String,
        fallbackTitle: String? = nil,
        fallbackUrl: String? = nil
    ) -> WhiteboardDocumentSession {
        if let existing = openWhiteboardSessions[documentId], !existing.isClosed {
            if let fallbackTitle, !fallbackTitle.isEmpty {
                existing.fallbackTitle = fallbackTitle
            }
            if let fallbackUrl, !fallbackUrl.isEmpty {
                existing.fallbackUrl = fallbackUrl
            }
            return existing
        }

        let clientBox = ClientBox(client)
        let session = WhiteboardDocumentSession(
            documentId: documentId,
            fallbackTitle: fallbackTitle ?? ClarityStrings.docKindWhiteboard,
            fallbackUrl: fallbackUrl,
            openHandler: { id, intent, identity in
                guard let c = clientBox.client else {
                    throw FfiError.Unauthenticated(message: "Sign in to open documents.")
                }
                return try await c.openWhiteboardWithIdentity(id: id, intent: intent, identity: identity)
            },
            infoHandler: { id in
                guard let c = clientBox.client else { return nil }
                return try await c.documentInfo(id: id)
            },
            identityProvider: { [weak self] in
                self?.currentCollabIdentity() ?? CollabIdentity(name: "Alkemio Member", color: "#0B7285")
            }
        )
        openWhiteboardSessions[documentId] = session
        return session
    }

    public func closeWhiteboardSession(documentId: String) {
        if let session = openWhiteboardSessions.removeValue(forKey: documentId) {
            session.closeWindowNow()
        }
        if activeMobileWhiteboardId == documentId {
            activeMobileWhiteboardId = nil
        }
    }

    /// Unified entrypoint (`WP-M7-1c`) opening ANY Alkemio document natively:
    /// - `.memo` -> native Memo window / full-screen editor
    /// - `.whiteboard` -> native Whiteboard window / full-screen viewer/editor
    /// - `.officeText`, `.officeSheet`, `.officeSlides`, `.officeDrawing` -> native isolated Collabora WOPI window / sheet
    /// - `.pdf` -> native in-app `PDFKit` window / full-screen viewer
    /// - `.other` -> canonical web URL in OS browser
    public func openDocument(
        id: String,
        kind: DocumentKind,
        title: String? = nil,
        fallbackUrl: String? = nil,
        discussionRoomId: String? = nil,
        openInBrowser: @MainActor (URL) -> Void = { MessengerStore.openExternalURLInOS($0) }
    ) {
        switch kind {
        case .memo:
            let dismissed = dismissActiveMobileDocumentCovers(keepingMemoId: id)
            // Hand over cleanly from docked split-view without closing the live Yjs session.
            if dockedSpaceMemoId == id {
                dockedSpaceMemoId = nil
            }
            _ = memoSession(for: id, fallbackTitle: title, fallbackUrl: fallbackUrl)
            openPopoutMemoIds.insert(id)
            if let onOpenDocumentWindow {
                onOpenDocumentWindow(id)
            } else {
                presentMobileCoverAfterDismiss(didDismissPrevious: dismissed, cover: .memo(id))
            }
        case .whiteboard:
            let dismissed = dismissActiveMobileDocumentCovers(keepingBoardId: id)
            _ = whiteboardSession(for: id, fallbackTitle: title, fallbackUrl: fallbackUrl)
            if let onOpenWhiteboardWindow {
                onOpenWhiteboardWindow(id)
            } else {
                presentMobileCoverAfterDismiss(didDismissPrevious: dismissed, cover: .whiteboard(id))
            }
        case .officeText, .officeSheet, .officeSlides, .officeDrawing:
            Task { @MainActor [weak self] in
                await self?.openWopiDocument(
                    documentId: id,
                    webUrl: fallbackUrl,
                    discussionRoomId: discussionRoomId,
                    discussionTitle: title
                )
            }
        case .pdf:
            Task { @MainActor [weak self] in
                await self?.openPdfDocument(
                    documentId: id,
                    webUrl: fallbackUrl,
                    discussionRoomId: discussionRoomId,
                    discussionTitle: title
                )
            }
        case .other:
            if let raw = fallbackUrl,
               let url = URL(string: raw),
               let scheme = url.scheme?.lowercased(),
               scheme == "https" || scheme == "http"
            {
                openInBrowser(url)
            }
        }
    }

    /// Routes an Alkemio notification tap through unified `openDocument(...)` (with `discussionRoomId`
    /// attached for Collabora Office & PDF documents) or falls back to `browserUrl`.
    public func handleNotificationDocumentTap(
        _ item: FfiAlkemioNotificationItem,
        openInBrowser: (URL) -> Void,
        forceBrowser: Bool = false
    ) {
        if !forceBrowser, let target = item.documentTarget {
            openDocument(
                id: target.id,
                kind: target.kind,
                title: target.title,
                fallbackUrl: target.url ?? item.browserUrl,
                discussionRoomId: target.discussionRoomId,
                openInBrowser: openInBrowser
            )
            return
        }
        let raw = item.documentTarget?.url ?? item.browserUrl
        if let raw, let url = URL(string: raw),
           let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        {
            openInBrowser(url)
        }
    }

    func handleDocumentChanged(sessionId: String?, fromSubscriptionEpoch epoch: UInt64) {
        guard epoch == activeSubscriptionEpoch else { return }
        if let sessionId {
            if let matching = openMemoSessions.values.first(where: { $0.sessionId == sessionId }) {
                matching.refreshFromSession()
            } else if let matchingBoard = openWhiteboardSessions.values.first(where: { $0.sessionId == sessionId }) {
                matchingBoard.refreshFromSession()
            }
        } else {
            // Lagged delivery: refresh every open document & whiteboard window with a full snapshot.
            for session in openMemoSessions.values {
                session.refreshFromSession(fullSnapshot: true)
            }
            for board in openWhiteboardSessions.values {
                board.refreshFromSession(full: true)
            }
        }
    }

    private func describeError(_ error: Error) -> String {
        UserFacingError.message(for: error)
    }

    private func guessMimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic": return "image/heic"
        case "pdf": return "application/pdf"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "m4a": return "audio/mp4"
        case "mp3": return "audio/mpeg"
        case "ogg", "oga": return "audio/ogg"
        case "txt": return "text/plain"
        default: return "application/octet-stream"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
