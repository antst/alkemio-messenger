import AmsgFFI
import Foundation
import Observation

/// Weak bridge implementing `FfiEventListener` so Rust's event task never retains `MessengerStore`.
private final class EventListenerBridge: FfiEventListener, @unchecked Sendable {
    weak var store: MessengerStore?

    init(store: MessengerStore) {
        self.store = store
    }

    func onEvent(event: FfiCoreEvent) {
        Task { @MainActor [weak store] in
            store?.handleCoreEvent(event)
        }
    }
}

/// Thin `@MainActor @Observable` UI state store wrapping the Rust `amsg-ffi` engine.
///
/// Keeps all protocol, sync, outbox, SQLite caching, and token refresh logic inside Rust while
/// exposing instant reactive properties and user intents to SwiftUI views across macOS and iOS.
@MainActor
@Observable
public final class MessengerStore {
    public typealias ClientFactory = (FfiEngineConfig, FfiSecureStore) throws -> AmsgClientProtocol

    // MARK: - Public Reactive State

    public var sessionState: SessionState = .signedOut
    public var syncStatus: FfiSyncStatus = .idle
    public var connectionConfig: AppConnectionConfig
    public var featureFlags: FeatureFlags

    public var selectedNavSection: NavSection = .chats
    public var selectedFilter: ChatFilterTab = .all
    public var showArchivedRooms: Bool = false

    public var rooms: [FfiRoomSummary] = []
    public var selectedRoomId: String?
    public var timeline: [FfiTimelineItem] = []
    public var historyNextBatch: String?
    public var isLoadingHistory: Bool = false

    public var inspectorMode: InspectorMode = .none
    public var threadItems: [FfiTimelineItem] = []
    public var threadComposerText: String = ""
    public var roomMembers: [FfiRoomMember] = []

    public var hierarchyScope: FfiHierarchyScope?
    public var activeCallRoomIds: Set<String> = []

    public var composerText: String = ""
    public var composerMode: ComposerMode = .normal

    public var searchQuery: String = ""
    public var searchResults: FfiSearchResults?
    public var isSearching: Bool = false

    public var showQuickSwitcher: Bool = false
    public var showNewChatSheet: Bool = false
    public var showSettingsSheet: Bool = false

    public var userDirectoryQuery: String = ""
    public var userDirectoryResults: [FfiUserDirectoryEntry] = []

    public var errorBanner: String?
    public var cachedMediaPaths: [String: URL] = [:]

    // MARK: - Dependencies

    private let dataDir: String
    private let secureStore: FfiSecureStore
    private let oauthAuthorizer: OAuthAuthorizer
    private let clientFactory: ClientFactory

    private var client: AmsgClientProtocol?
    private var eventSubscription: FfiSubscriptionProtocol?
    private var draftSaveTask: Task<Void, Never>?
    private var typingResetTask: Task<Void, Never>?
    private var inflightMediaKeys: Set<String> = []

    public var selectedRoom: FfiRoomSummary? {
        guard let selectedRoomId else { return nil }
        return rooms.first(where: { $0.id == selectedRoomId })
    }

    public var activeThreadRootItem: FfiTimelineItem? {
        guard case .thread(let rootId) = inspectorMode else { return nil }
        return timeline.first(where: { $0.id == rootId })
            ?? threadItems.first(where: { $0.id == rootId })
    }

    public init(
        connectionConfig: AppConnectionConfig = AppConnectionConfig(),
        dataDir: String,
        secureStore: FfiSecureStore = KeychainSecureStore(),
        oauthAuthorizer: OAuthAuthorizer? = nil,
        featureFlags: FeatureFlags = .mvp,
        clientFactory: @escaping ClientFactory = { config, store in
            try AmsgClient(config: config, secureStore: store)
        }
    ) {
        self.connectionConfig = connectionConfig
        self.dataDir = dataDir
        self.secureStore = secureStore
        self.oauthAuthorizer = oauthAuthorizer ?? SystemBrowserOAuthAuthorizer()
        self.featureFlags = featureFlags
        self.clientFactory = clientFactory
    }

    // MARK: - Lifecycle & Authentication

    /// Attempts to restore an existing Keychain session on app launch and start Sliding Sync.
    public func bootstrap() async {
        sessionState = .restoring
        errorBanner = nil
        do {
            let client = try ensureClient()
            let restored = try await client.restoreSession()
            if restored {
                await attachAndStartSync(client: client)
                sessionState = .signedIn
            } else {
                sessionState = .signedOut
            }
        } catch {
            sessionState = .signedOut
            errorBanner = describeError(error)
        }
    }

    /// Runs the OAuth 2.0 PKCE sign-in flow via system browser (`ASWebAuthenticationSession`),
    /// exchanges the code, verifies identity via `/account/whoami`, and starts Sliding Sync.
    public func signIn(with config: AppConnectionConfig? = nil) async {
        if let config {
            resetClientForConfigChange(config)
        }
        sessionState = .signingIn
        errorBanner = nil

        do {
            let client = try ensureClient()
            let request = try await client.beginLogin()
            guard let authorizeURL = URL(string: request.authorizeUrl) else {
                throw OAuthAuthorizerError.malformedCallback("invalid authorize URL from core")
            }
            let callback = try await oauthAuthorizer.authorize(
                authorizeURL: authorizeURL,
                expectedState: request.state
            )
            try await client.completeLogin(code: callback.code, state: callback.state)
            await attachAndStartSync(client: client)
            sessionState = .signedIn
        } catch OAuthAuthorizerError.cancelled {
            sessionState = .signedOut
        } catch {
            sessionState = .signedOut
            errorBanner = describeError(error)
        }
    }

    /// Completes an OAuth callback received via external `onOpenURL` (`io.alkem.messenger:/callback`).
    public func handleIncomingOAuthURL(_ url: URL, expectedState: String) async {
        do {
            let payload = try parseOAuthCallbackURL(url, expectedState: expectedState)
            let client = try ensureClient()
            try await client.completeLogin(code: payload.code, state: payload.state)
            await attachAndStartSync(client: client)
            sessionState = .signedIn
        } catch {
            errorBanner = describeError(error)
        }
    }

    /// Performs clean sign-out (Matrix device revocation, push unsubscribe, local cache wipe).
    public func signOut() async {
        draftSaveTask?.cancel()
        typingResetTask?.cancel()
        errorBanner = nil

        if let client {
            do {
                try await client.logout()
            } catch {
                errorBanner = describeError(error)
            }
        }

        eventSubscription?.cancel()
        eventSubscription = nil
        syncStatus = .disconnected
        sessionState = .signedOut
        rooms = []
        selectedRoomId = nil
        timeline = []
        historyNextBatch = nil
        threadItems = []
        roomMembers = []
        inspectorMode = .none
        composerText = ""
        composerMode = .normal
        searchResults = nil
        activeCallRoomIds = []
        cachedMediaPaths = [:]
    }

    // MARK: - Core Event Handling

    public func handleCoreEvent(_ event: FfiCoreEvent) {
        switch event {
        case .sessionChanged(let authenticated):
            if !authenticated && sessionState == .signedIn {
                sessionState = .signedOut
            }
        case .syncStatusChanged(let status):
            syncStatus = status
        case .roomsUpdated:
            refreshCachedRooms()
        case .timelineUpdated(let roomId):
            refreshCachedRooms()
            if roomId == selectedRoomId {
                refreshCachedTimeline(for: roomId)
                if case .thread(let rootId) = inspectorMode {
                    refreshCachedThread(roomId: roomId, rootId: rootId)
                }
            }
        case .outboxUpdated(let roomId):
            if roomId == selectedRoomId {
                refreshCachedTimeline(for: roomId)
                if case .thread(let rootId) = inspectorMode {
                    refreshCachedThread(roomId: roomId, rootId: rootId)
                }
            }
        case .callStateChanged(let roomId, let active):
            if active {
                activeCallRoomIds.insert(roomId)
            } else {
                activeCallRoomIds.remove(roomId)
            }
        case .error(let message):
            errorBanner = message
        }
    }

    // MARK: - Navigation & Instant Local Projections

    public func selectFilter(_ filter: ChatFilterTab) {
        selectedFilter = filter
        refreshCachedRooms()
    }

    public func refreshCachedRooms() {
        guard let client else { return }
        do {
            rooms = try client.cachedConversations(
                filter: selectedFilter.ffiFilter,
                includeArchived: showArchivedRooms
            )
            if let selectedRoomId, !rooms.contains(where: { $0.id == selectedRoomId }) {
                // Keep timeline visible if filtering hid the room; do not aggressively drop it.
            }
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func selectRoom(_ roomId: String) {
        guard selectedRoomId != roomId else { return }
        flushPendingDraftNow()
        selectedRoomId = roomId
        composerMode = .normal
        historyNextBatch = nil
        roomMembers = []
        if case .thread = inspectorMode {
            inspectorMode = .none
            threadItems = []
        }

        // Restore per-room draft instantly from room summary projection.
        composerText = rooms.first(where: { $0.id == roomId })?.draftText ?? ""

        // Paint instantly from SQLite (<16ms TDLib pattern), then hydrate history & mark read.
        refreshCachedTimeline(for: roomId)
        Task {
            await hydrateRoomHistory(roomId: roomId, paginateOlder: false)
            if inspectorMode == .roomInfo {
                await loadMembers(for: roomId)
            }
            if let newest = timeline.last {
                await markLatestRead(roomId: roomId, eventId: newest.id, threadRootId: nil)
            }
        }
    }

    public func refreshCachedTimeline(for roomId: String) {
        guard let client else { return }
        do {
            timeline = try client.cachedTimeline(roomUuid: roomId, beforeTsMs: nil, limit: 100)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func hydrateRoomHistory(roomId: String, paginateOlder: Bool) async {
        guard let client, !isLoadingHistory else { return }
        let token = paginateOlder ? historyNextBatch : nil
        if paginateOlder && token == nil { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            let page = try await client.fetchRoomHistory(
                roomUuid: roomId,
                fromToken: token,
                limit: 50
            )
            historyNextBatch = page.nextBatch
            if selectedRoomId == roomId {
                refreshCachedTimeline(for: roomId)
            }
        } catch {
            errorBanner = describeError(error)
        }
    }

    // MARK: - Composer, Drafts & Messaging

    public func onComposerTextChanged(_ newText: String) {
        composerText = newText
        guard let roomId = selectedRoomId else { return }

        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.persistDraft(roomId: roomId, text: newText)
        }

        if !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            notifyTyping(roomId: roomId, typing: true)
        }
    }

    public func beginReply(to item: FfiTimelineItem) {
        composerMode = .reply(target: item)
    }

    public func beginEdit(item: FfiTimelineItem) {
        composerMode = .edit(target: item)
        composerText = item.bodyPlain
    }

    public func cancelComposerMode() {
        if case .edit = composerMode {
            composerText = ""
        }
        composerMode = .normal
    }

    public func submitComposerMessage() async {
        guard let client, let roomId = selectedRoomId else { return }
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }

        let currentMode = composerMode
        composerText = ""
        composerMode = .normal
        persistDraft(roomId: roomId, text: "")
        notifyTyping(roomId: roomId, typing: false)

        do {
            switch currentMode {
            case .normal:
                _ = try await client.sendTextMessage(
                    roomUuid: roomId,
                    plain: text,
                    html: nil,
                    replyToUuid: nil,
                    threadRootUuid: nil
                )
            case .reply(let target):
                _ = try await client.sendTextMessage(
                    roomUuid: roomId,
                    plain: text,
                    html: nil,
                    replyToUuid: target.id,
                    threadRootUuid: target.threadRootId
                )
            case .edit(let target):
                _ = try await client.editMessage(
                    roomUuid: roomId,
                    targetUuid: target.id,
                    plain: text,
                    html: nil
                )
            }
            refreshCachedTimeline(for: roomId)
        } catch {
            // Restore composer text on error so user never loses typed text.
            composerText = text
            composerMode = currentMode
            errorBanner = describeError(error)
        }
    }

    public func sendAttachment(fileURL: URL, threadRootId: String? = nil) async {
        guard let client, let roomId = selectedRoomId else { return }
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { fileURL.stopAccessingSecurityScopedResource() }
        }

        let filename = fileURL.lastPathComponent
        let mimeType = guessMimeType(for: fileURL)
        let replyTo: String? = {
            if case .reply(let target) = composerMode { return target.id }
            return nil
        }()

        do {
            _ = try await client.sendMediaFile(
                req: FfiSendMediaRequest(
                    roomUuid: roomId,
                    localPath: fileURL.path,
                    filename: filename,
                    mimeType: mimeType,
                    captionPlain: nil,
                    isVoiceNote: false,
                    replyToUuid: replyTo,
                    threadRootUuid: threadRootId
                )
            )
            composerMode = .normal
            refreshCachedTimeline(for: roomId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func toggleReaction(on item: FfiTimelineItem, emoji: String) async {
        guard let client else { return }
        do {
            if let existing = item.reactions.first(where: { $0.key == emoji && $0.reactedByMe }),
               let reactionEventId = existing.myReactionEventId
            {
                _ = try await client.redactMessage(
                    roomUuid: item.roomId,
                    targetUuid: reactionEventId,
                    reason: nil
                )
            } else {
                _ = try await client.sendReaction(
                    roomUuid: item.roomId,
                    targetUuid: item.id,
                    emojiKey: emoji
                )
            }
            refreshCachedTimeline(for: item.roomId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func redact(item: FfiTimelineItem) async {
        guard let client else { return }
        do {
            _ = try await client.redactMessage(
                roomUuid: item.roomId,
                targetUuid: item.id,
                reason: nil
            )
            refreshCachedTimeline(for: item.roomId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func retryFailedMessage(txnId: String) async {
        guard let client else { return }
        do {
            try await client.retryOutboxItem(txnUuid: txnId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func cancelFailedMessage(txnId: String) async {
        guard let client else { return }
        do {
            try await client.cancelOutboxItem(txnUuid: txnId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    // MARK: - Threads & Inspector

    public func openThread(rootMessageId: String) {
        guard let roomId = selectedRoomId else { return }
        inspectorMode = .thread(rootMessageId: rootMessageId)
        refreshCachedThread(roomId: roomId, rootId: rootMessageId)
        Task {
            await hydrateThreadReplies(roomId: roomId, rootId: rootMessageId)
        }
    }

    public func toggleInspector(_ mode: InspectorMode) {
        if inspectorMode == mode {
            inspectorMode = .none
        } else {
            inspectorMode = mode
            if mode == .roomInfo, let roomId = selectedRoomId {
                Task { await loadMembers(for: roomId) }
            }
        }
    }

    public func refreshCachedThread(roomId: String, rootId: String) {
        guard let client else { return }
        do {
            threadItems = try client.cachedThread(
                roomUuid: roomId,
                threadRootUuid: rootId,
                limit: 100
            )
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func hydrateThreadReplies(roomId: String, rootId: String) async {
        guard let client else { return }
        do {
            _ = try await client.fetchThreadReplies(
                roomUuid: roomId,
                rootUuid: rootId,
                fromToken: nil,
                limit: 50
            )
            if selectedRoomId == roomId, case .thread(let activeRoot) = inspectorMode,
               activeRoot == rootId
            {
                refreshCachedThread(roomId: roomId, rootId: rootId)
            }
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func sendThreadReply() async {
        guard let client,
              let roomId = selectedRoomId,
              case .thread(let rootId) = inspectorMode
        else { return }

        let text = threadComposerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        threadComposerText = ""

        do {
            _ = try await client.sendTextMessage(
                roomUuid: roomId,
                plain: text,
                html: nil,
                replyToUuid: nil,
                threadRootUuid: rootId
            )
            refreshCachedThread(roomId: roomId, rootId: rootId)
        } catch {
            threadComposerText = text
            errorBanner = describeError(error)
        }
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

    public func loadMembers(for roomId: String) async {
        guard let client else { return }
        do {
            let members = try await client.listMembers(roomUuid: roomId)
            if selectedRoomId == roomId {
                roomMembers = members
            }
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func leaveCurrentRoom() async {
        guard let client, let roomId = selectedRoomId else { return }
        do {
            try await client.leaveRoom(roomUuid: roomId)
            selectedRoomId = nil
            timeline = []
            inspectorMode = .none
            refreshCachedRooms()
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func searchUsers(term: String) async {
        userDirectoryQuery = term
        guard let client else { return }
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            userDirectoryResults = []
            return
        }
        do {
            userDirectoryResults = try await client.searchUsers(term: trimmed, limit: 20)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func startDirectMessage(with peerActorId: String) async {
        guard let client else { return }
        do {
            let roomId = try await client.createDirect(peerActorUuid: peerActorId)
            showNewChatSheet = false
            refreshCachedRooms()
            selectRoom(roomId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    public func createGroup(name: String, topic: String?, memberActorIds: [String]) async {
        guard let client else { return }
        do {
            let roomId = try await client.createGroup(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                topic: topic?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                inviteeUuids: memberActorIds,
                avatarMxc: nil
            )
            showNewChatSheet = false
            refreshCachedRooms()
            selectRoom(roomId)
        } catch {
            errorBanner = describeError(error)
        }
    }

    // MARK: - Search & Media Cache

    public func runMessageSearch(term: String, scopedToCurrentRoom: Bool = false) async {
        searchQuery = term
        guard let client else { return }
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = nil
            return
        }
        isSearching = true
        defer { isSearching = false }
        do {
            let roomIds = scopedToCurrentRoom ? selectedRoomId.map { [$0] } : nil
            searchResults = try await client.searchMessages(
                term: trimmed,
                roomUuids: roomIds,
                limit: 30,
                nextBatch: nil
            )
        } catch {
            errorBanner = describeError(error)
        }
    }

    /// Resolves an `mxc://` URI to a local disk cache file via Rust's authenticated Bearer media
    /// pipeline + LRU disk cache (`amsg-store`). Deduplicates concurrent fetches.
    public func resolveMediaURL(
        mxcUri: String,
        thumbWidth: UInt32? = nil,
        thumbHeight: UInt32? = nil
    ) async -> URL? {
        let cacheKey = "\(mxcUri)|\(thumbWidth ?? 0)x\(thumbHeight ?? 0)"
        if let existing = cachedMediaPaths[cacheKey] {
            return existing
        }
        guard let client, !inflightMediaKeys.contains(cacheKey) else { return nil }
        inflightMediaKeys.insert(cacheKey)
        defer { inflightMediaKeys.remove(cacheKey) }
        do {
            let path = try await client.fetchMediaPath(
                mxcUri: mxcUri,
                thumbWidth: thumbWidth,
                thumbHeight: thumbHeight
            )
            let url = URL(fileURLWithPath: path)
            cachedMediaPaths[cacheKey] = url
            return url
        } catch {
            return nil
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

    private func ensureClient() throws -> AmsgClientProtocol {
        if let existing = client {
            return existing
        }
        let created = try clientFactory(connectionConfig.ffiConfig(dataDir: dataDir), secureStore)
        self.client = created
        return created
    }

    private func resetClientForConfigChange(_ newConfig: AppConnectionConfig) {
        guard newConfig != connectionConfig else { return }
        eventSubscription?.cancel()
        eventSubscription = nil
        client = nil
        connectionConfig = newConfig
    }

    private func attachAndStartSync(client: AmsgClientProtocol) async {
        eventSubscription?.cancel()
        eventSubscription = await client.subscribeEvents(listener: EventListenerBridge(store: self))
        refreshCachedRooms()
        do {
            try await client.startSync()
        } catch {
            errorBanner = describeError(error)
        }
    }

    private func persistDraft(roomId: String, text: String) {
        guard let client else { return }
        let replyId: String?
        let editingId: String?
        switch composerMode {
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
        try? client.saveDraft(
            roomUuid: roomId,
            text: text,
            replyToUuid: replyId,
            threadRootUuid: nil,
            editingUuid: editingId
        )
    }

    private func flushPendingDraftNow() {
        draftSaveTask?.cancel()
        draftSaveTask = nil
        if let roomId = selectedRoomId {
            persistDraft(roomId: roomId, text: composerText)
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

    private func markLatestRead(roomId: String, eventId: String, threadRootId: String?) async {
        try? await client?.markRead(
            roomUuid: roomId,
            eventUuid: eventId,
            private: false,
            threadRootUuid: threadRootId
        )
    }

    private func describeError(_ error: Error) -> String {
        if let ffiErr = error as? FfiError {
            switch ffiErr {
            case .SecondFactorRequired:
                return "Two-factor authentication is required. Please verify your Alkemio account."
            case .Unauthenticated(let message):
                return "Session expired (\(message)). Please sign in again."
            case .Network(let message):
                return "Network issue: \(message)"
            case .RateLimited(let ms):
                return "Rate limited — please wait \(max(1, ms / 1000))s."
            default:
                return ffiErr.localizedDescription
            }
        }
        return error.localizedDescription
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
