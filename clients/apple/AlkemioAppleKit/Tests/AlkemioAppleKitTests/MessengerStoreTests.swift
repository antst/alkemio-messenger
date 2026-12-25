import AlkemioAppleKit
import AlkemioFFI
import CryptoKit
import Foundation
import XCTest

/// Safe `FfiSubscription` subclass for Swift unit tests that overrides `cancel()` so
/// tests never invoke the Rust FFI destructor/cancel on a synthetic `noHandle` object.
final class FakeSubscription: FfiSubscription, @unchecked Sendable {
    var cancelled = false

    init() {
        super.init(noHandle: .init())
    }

    required init(unsafeFromHandle handle: UInt64) {
        super.init(noHandle: .init())
    }

    override func cancel() {
        cancelled = true
    }
}

@MainActor
private final class MockOAuthAuthorizer: OAuthAuthorizer {
    var result: Result<OAuthCallbackPayload, Error> = .success(
        OAuthCallbackPayload(code: "test-code", state: "state-12345678")
    )

    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        switch result {
        case .success(let payload): return payload
        case .failure(let error): throw error
        }
    }
}

/// Actor-isolated async gate for synchronizing mock nonisolated callbacks with `@MainActor` tests.
actor AsyncGate {
    private var entered = false
    private var released = false
    private var enterWaiters: [CheckedContinuation<Void, Never>] = []
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() async {
        entered = true
        let waiters = enterWaiters
        enterWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
        if released { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            gateWaiters.append(cont)
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            enterWaiters.append(cont)
        }
    }

    func waitUntilReleased() async {
        if released { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            gateWaiters.append(cont)
        }
    }

    func isReleased() -> Bool {
        released
    }

    func release() {
        released = true
        let waiters = gateWaiters
        gateWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}

class MockAlkemioClient: AlkemioClientProtocol, @unchecked Sendable {
    private let stateLock = NSLock()
    var restoreResult: Bool = false
    var loginRequest = FfiLoginRequest(
        authorizeUrl: "https://alkem.io/oauth2/auth?state=state-12345678",
        state: "state-12345678",
        deviceId: "device-1"
    )
    var rooms: [FfiRoomSummary] = []
    var timelines: [String: [FfiTimelineItem]] = [:]
    var historyPages: [String: [String?: FfiTimelinePage]] = [:]
    var threads: [String: [FfiTimelineItem]] = [:]
    var members: [FfiRoomMember] = []
    var searchResults = FfiSearchResults(hits: [], approximateCount: 0, nextBatch: nil)

    var startedSync = false
    var didShutdown = false
    var didForceShutdown = false
    var shutdownErrors: [Error] = []
    var loggedOut = false
    var completeLoginDelayNs: UInt64 = 0
    var completeLoginCancelledByLogout = false
    var completeLoginError: Error?
    var logoutError: Error?
    var logoutDelayNs: UInt64 = 0
    var emitSessionClearedMidLogout = false
    var logoutGate: AsyncGate?
    var sendDelayNs: UInt64 = 0
    var sendGate: AsyncGate?
    var sendError: Error?
    var sendMediaGate: AsyncGate?
    var sendMediaGateQueue: [AsyncGate] = []
    var fetchHistoryGate: AsyncGate?
    var fetchHistoryError: Error?
    var sendMediaError: Error?
    var fetchMediaCount = 0
    var fetchMediaDelayNs: UInt64 = 0
    var mediaFetchGate: AsyncGate?
    var releaseMediaGateOnShutdown: Bool = true
    var mediaFilePathToReturn: String = "/tmp/cached-media.png"

    var sentMessages: [(roomId: String, plain: String, replyTo: String?, threadRoot: String?)] = []
    var markedReadCalls: [(roomId: String, eventId: String, threadRootId: String?)] = []
    var markReadError: Error?
    var markReadGate: AsyncGate?
    var markReadGatesByEventId: [String: AsyncGate] = [:]
    var preserveUnreadOnMarkReadForOlderTail: Bool = false
    var mutedCalls: [(roomId: String, muted: Bool)] = []
    var markRoomAsReadCalls: [String] = []
    var markRoomAsReadResult: Bool?
    var membershipGenByRoomId: [String: Int64] = [:]
    var roomMembershipGenError: Error?
    var saveDraftError: Error?
    var clearThreadDraftError: Error?
    var urlPreviewsByUrl: [String: FfiUrlPreview] = [:]
    var fetchUrlPreviewError: Error?
    var fetchedPreviewUrls: [String] = []
    var sentMediaRequests: [FfiSendMediaRequest] = []
    var editedMessages: [(roomId: String, targetId: String, plain: String)] = []
    var sentReactions: [(roomId: String, targetId: String, emoji: String)] = []
    var toggledReactions: [(roomId: String, targetId: String, emoji: String)] = []
    var toggleReactionResult: Bool = true
    var redactedEvents: [(roomId: String, targetId: String)] = []
    var savedDrafts: [String: String] = [:]
    var listener: FfiEventListener?
    var subscribeDelaysNs: [UInt64] = []
    var issuedSubscriptions: [FakeSubscription] = []
    var latestSubscription: FakeSubscription? { issuedSubscriptions.last }

    var renamedRooms: [(roomId: String, name: String)] = []
    var roomAvatarCalls: [(roomId: String, mxcUri: String?)] = []
    var roomAvatarFileCalls: [(roomId: String, filename: String, mimeType: String)] = []
    var invitedCalls: [(roomId: String, actorId: String)] = []
    var roleChanges: [(roomId: String, actorId: String, role: FfiMemberRole)] = []
    var kickedCalls: [(roomId: String, actorId: String, reason: String?)] = []
    var bannedCalls: [(roomId: String, actorId: String, reason: String?)] = []
    var unbannedCalls: [(roomId: String, actorId: String)] = []
    var bannedMembersResult: [FfiUserDirectoryEntry] = []
    var refreshedDirectPeerRooms: [String] = []
    var joinedCalls: [(roomId: String, callId: String)] = []
    var joinCallError: Error?
    var joinCallGate: AsyncGate?
    var leftCalls: [String] = []
    var leftCallAttempts: [(roomId: String, joinToken: String)] = []
    var callNotifies: [(roomId: String, callId: String, joinToken: String, isVideo: Bool)] = []
    var searchMessagesGate: AsyncGate?
    var declinedCalls: [(roomId: String, notificationEventUuid: String, callId: String?)] = []
    var leftRooms: [String] = []
    var resetVCRooms: [String] = []

    func banMember(roomUuid: String, actorUuid: String, reason: String?) async throws {
        bannedCalls.append((roomUuid, actorUuid, reason))
    }
    func beginLogin() async throws -> FfiLoginRequest { loginRequest }
    var cachedConversationsIncludeArchivedError: Error?
    var cachedConversationsUnfilteredNonArchivedError: Error?
    func cachedConversations(filter: FfiChatFilter, includeArchived: Bool) throws -> [FfiRoomSummary] {
        if includeArchived, filter == .all, let err = cachedConversationsIncludeArchivedError {
            throw err
        }
        if !includeArchived, filter == .all, let err = cachedConversationsUnfilteredNonArchivedError {
            throw err
        }
        return stateLock.withLock {
            rooms.filter { room in
                if !includeArchived && room.isArchived { return false }
                switch filter {
                case .all: return true
                case .unread: return room.unreadCount > 0 || room.isMarkedUnread
                case .direct: return room.kind == .direct
                case .groups: return room.kind == .group
                case .folder(let folderId): return room.folderIds.contains(folderId)
                }
            }
        }
    }
    var customFolders: [FfiChatFolderSummary] = []
    func badgeSummary() throws -> FfiBadgeSummary {
        stateLock.withLock {
            let unmuted = rooms.filter { !$0.isArchived && !$0.isMuted }
            let unreadChats = UInt32(unmuted.filter { $0.unreadCount > 0 || $0.isMarkedUnread }.count)
            let unreadMessages = unmuted.reduce(0) { $0 + $1.unreadCount }
            let mentions = unmuted.reduce(0) { $0 + $1.highlightCount }
            return FfiBadgeSummary(unreadChats: unreadChats, unreadMessages: unreadMessages, mentions: mentions)
        }
    }
    func listChatFolders() throws -> [FfiChatFolderSummary] {
        customFolders
    }
    func createChatFolder(title: String, iconEmoji: String?, roomUuids: [String]) async throws -> FfiChatFolder {
        let folder = FfiChatFolder(
            id: "folder-\(UUID().uuidString)",
            kind: .custom,
            title: title,
            iconEmoji: iconEmoji,
            position: UInt32(customFolders.count),
            isHidden: false,
            showsUnreadCount: true
        )
        customFolders.append(
            FfiChatFolderSummary(folder: folder, chatCount: UInt32(roomUuids.count), unreadChatCount: 0, mutedUnreadChatCount: 0, mentionCount: 0)
        )
        return folder
    }
    func updateChatFolder(folderId: String, title: String?, iconEmoji: String?, clearIcon: Bool, isHidden: Bool?, showsUnreadCount: Bool?) async throws -> FfiChatFolder {
        if let idx = customFolders.firstIndex(where: { $0.folder.id == folderId }) {
            if let title { customFolders[idx].folder.title = title }
            if clearIcon { customFolders[idx].folder.iconEmoji = nil } else if let iconEmoji { customFolders[idx].folder.iconEmoji = iconEmoji }
            if let isHidden { customFolders[idx].folder.isHidden = isHidden }
            if let showsUnreadCount { customFolders[idx].folder.showsUnreadCount = showsUnreadCount }
            return customFolders[idx].folder
        }
        return FfiChatFolder(id: folderId, kind: .custom, title: title, iconEmoji: iconEmoji, position: 0, isHidden: isHidden ?? false, showsUnreadCount: showsUnreadCount ?? true)
    }
    func deleteChatFolder(folderId: String) async throws {
        customFolders.removeAll { $0.folder.id == folderId }
    }
    func reorderChatFolders(orderedFolderIds: [String]) async throws {}
    func setChatFolderMembership(folderId: String, roomUuid: String, isMember: Bool) async throws {
        stateLock.withLock {
            if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
                if isMember {
                    if !rooms[idx].folderIds.contains(folderId) {
                        rooms[idx].folderIds.append(folderId)
                    }
                } else {
                    rooms[idx].folderIds.removeAll { $0 == folderId }
                }
            }
        }
    }
    func markFolderRead(folderId: String) async throws -> UInt32 { 0 }
    func syncChatFoldersFromServer() async throws -> Bool { false }
    var storedAppPreferences: FfiAppPreferences = .defaultPreferences
    func appPreferences() throws -> FfiAppPreferences { storedAppPreferences }
    func updateAppPreferences(preferences: FfiAppPreferences) async throws -> FfiAppPreferences {
        storedAppPreferences = preferences
        return preferences
    }
    func effectiveBadgeCount() throws -> UInt32 { 0 }
    func listAlkemioNotifications(first: UInt32, after: String?) async throws -> FfiAlkemioNotificationsPage {
        FfiAlkemioNotificationsPage(items: [], unreadCount: 0, endCursor: nil, hasNextPage: false)
    }
    func markAlkemioNotificationsRead(notificationUuids: [String]) async throws -> UInt32 {
        UInt32(notificationUuids.count)
    }

    func markAlkemioNotificationsUnread(notificationUuids: [String]) async throws -> UInt32 {
        UInt32(notificationUuids.count)
    }
    func topReactionEmojis(limit: UInt32) throws -> [String] {
        Array(["👍", "❤️", "😂", "🎉", "👀", "🔥"].prefix(Int(limit)))
    }
    func deleteDocument(id: String) async throws {}
    func documentInfo(id: String) async throws -> FfiDocumentInfo? { nil }
    func openMemo(id: String, intent: DocumentIntent, identity: CollabIdentity) async throws -> FfiMemoSession {
        FfiMemoSession(noHandle: .init())
    }
    func openWhiteboard(id: String, intent: DocumentIntent) async throws -> FfiBoardSession {
        FfiBoardSession(noHandle: .init())
    }
    func openWhiteboardWithIdentity(id: String, intent: DocumentIntent, identity: CollabIdentity) async throws -> FfiBoardSession {
        FfiBoardSession(noHandle: .init())
    }
    func renameDocument(id: String, title: String) async throws {}
    func resolveDocumentLink(url: String) async throws -> FfiDocumentInfo? { nil }
    func subscribeDocumentEvents(listener: FfiDocumentEventListener) async throws -> FfiSubscription {
        FakeSubscription()
    }
    func uploadMyAvatar(bytes: Data, mimeType: String, filename: String, aspectRatio: Double?) async throws -> FfiActorProfile {
        FfiActorProfile(
            id: "self", isSelf: true, actorType: "USER", kind: .user,
            handle: "me", displayName: "Me", tagline: nil, description: nil,
            avatarFileId: "file-avatar", avatarMxcUri: "mxc://alkem.io/avatar",
            avatarMonogram: "ME", avatarColorIndex: 0, locationCity: nil,
            locationCountry: nil, locationDisplay: nil, firstName: nil, lastName: nil,
            email: nil, phone: nil, skills: [], keywords: [], agentKind: nil,
            knowledgeDescription: nil, legalName: nil, domain: nil, website: nil,
            contactEmail: nil, links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: false, invite: false)
        )
    }
    func removeMyAvatar() async throws -> FfiActorProfile {
        FfiActorProfile(
            id: "self", isSelf: true, actorType: "USER", kind: .user,
            handle: "me", displayName: "Me", tagline: nil, description: nil,
            avatarFileId: nil, avatarMxcUri: nil,
            avatarMonogram: "ME", avatarColorIndex: 0, locationCity: nil,
            locationCountry: nil, locationDisplay: nil, firstName: nil, lastName: nil,
            email: nil, phone: nil, skills: [], keywords: [], agentKind: nil,
            knowledgeDescription: nil, legalName: nil, domain: nil, website: nil,
            contactEmail: nil, links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: false, invite: false)
        )
    }
    var storedAccountPrivacy: FfiAccountPrivacySettings = .defaultSettings
    func getAccountPrivacySettings() async throws -> FfiAccountPrivacySettings { storedAccountPrivacy }
    func updateAccountPrivacySettings(settings: FfiAccountPrivacySettings) async throws -> FfiAccountPrivacySettings {
        storedAccountPrivacy = settings
        return settings
    }
    func roomSharedContentCounts(roomUuid: String) throws -> FfiSharedContentCounts {
        FfiSharedContentCounts(mediaCount: 0, filesCount: 0, linksCount: 0)
    }
    func acquireRoomInterest(roomUuid: String, kind: FfiRoomKind) async throws -> UInt64 { 1 }
    func releaseRoomInterest(leaseId: UInt64) async throws {}
    func setRoomInterestSlot(slot: String, roomUuid: String?, kind: FfiRoomKind) async throws {}
    func clearAllRoomInterestSlots() async throws {}
    func fetchRoomMessageContext(roomUuid: String, eventUuid: String, limit: UInt32) async throws -> FfiRoomMessageContextPage {
        FfiRoomMessageContextPage(items: [], targetEventFound: false, startToken: nil, endToken: nil)
    }
    func resolveAlkemioLink(url: String) async throws -> FfiAlkemioLinkTarget {
        .externalUrl(url: url)
    }
    func resolveDocumentTarget(documentUuid: String) async throws -> FfiResolvedDocumentTarget? { nil }
    func fetchDocumentPdf(documentUuid: String) async throws -> FfiCachedPdfDocument {
        throw FfiError.InvalidArgument(message: "pdf not mocked")
    }
    func reloadDocumentPdf(documentUuid: String) async throws -> FfiCachedPdfDocument {
        throw FfiError.InvalidArgument(message: "pdf reload not mocked")
    }
    func evictSpaceLocalState(spaceUuid: String, spaceRoomUuids: [String]) async throws {}
    var mockedSpaces: [FfiSpaceSummary] = []
    var listMySpacesCallCount: Int = 0
    func listMySpaces() async throws -> [FfiSpaceSummary] {
        listMySpacesCallCount += 1
        return mockedSpaces
    }
    func cachedSpaces() throws -> [FfiSpaceSummary] { mockedSpaces }
    func getSpaceDetail(spaceUuid: String) async throws -> FfiSpaceDetail? { nil }
    func listSpacePosts(spaceUuid: String, stageUuid: String?, kinds: [String]?, order: FfiPostOrder, first: UInt32, after: String?) async throws -> FfiPostPage {
        FfiPostPage(items: [], endCursor: nil, hasNextPage: false)
    }
    func listPostResponses(postUuid: String, mineOnly: Bool, order: FfiPostOrder, first: UInt32, after: String?) async throws -> FfiPostPage {
        FfiPostPage(items: [], endCursor: nil, hasNextPage: false)
    }
    func votePoll(postUuid: String, optionUuids: [String]) async throws -> FfiPostItem {
        throw FfiError.InvalidArgument(message: "poll not mocked")
    }
    func listSpaceMembers(spaceUuid: String, terms: String?, first: UInt32, after: String?) async throws -> FfiSpaceMemberPage {
        FfiSpaceMemberPage(items: [], endCursor: nil, hasNextPage: false)
    }
    func joinSpace(spaceUuid: String) async throws {}
    func respondToMembershipRequest(requestUuid: String, event: String) async throws {}
    func pinSpace(spaceUuid: String, pinned: Bool) throws {}
    func listContinueWorking(limit: UInt32) async throws -> [FfiContinueWorkingItem] { [] }
    func getSpaceLensState(spaceUuid: String) throws -> FfiSpaceLensState? { nil }
    func setSpaceLensState(state: FfiSpaceLensState) throws {}
    func openWopiDocument(documentUuid: String) async throws -> FfiWopiDocumentSession {
        throw FfiError.InvalidArgument(message: "wopi not mocked")
    }
    func getPostDetail(postUuid: String) async throws -> FfiPostItem? { nil }
    func listSpaceActivity(spaceUuid: String?, mineOnly: Bool, first: UInt32, after: String?) async throws -> FfiSpaceActivityPage {
        FfiSpaceActivityPage(items: [], endCursor: nil, hasNextPage: false)
    }
    func recordRecentWorkItem(item: FfiContinueWorkingItem) throws {}
    func listRoomSharedContent(roomUuid: String, kind: FfiSharedContentKind, beforeTsMs: Int64?, limit: UInt32) throws -> [FfiSharedContentItem] {
        []
    }
    func quickSwitcherSearch(query: String, limit: UInt32) throws -> [FfiQuickSwitcherItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchedRooms = rooms.filter { !$0.isArchived && (q.isEmpty || $0.title.lowercased().contains(q)) }.prefix(Int(limit)).map { room in
            FfiQuickSwitcherItem(
                kind: .chat,
                id: room.id,
                title: room.title,
                subtitle: room.lastMessagePreview,
                avatarMxc: room.avatarMxc,
                avatarMonogram: room.avatarMonogram,
                avatarColorIndex: room.avatarColorIndex,
                iconEmoji: nil,
                unreadCount: room.unreadCount,
                isMuted: room.isMuted,
                matchScore: 100
            )
        }
        let matchedFolders = customFolders.filter { q.isEmpty || ($0.folder.title ?? "").lowercased().contains(q) }.map { summary in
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
        return Array(matchedRooms) + matchedFolders
    }
    func cachedMessage(roomUuid: String, eventUuid: String) throws -> FfiTimelineItem? {
        if let found = (timelines[roomUuid] ?? []).first(where: { $0.id == eventUuid }) {
            return found
        }
        for rows in threads.values {
            if let found = rows.first(where: { $0.roomId == roomUuid && $0.id == eventUuid }) {
                return found
            }
        }
        return nil
    }
    func cachedThread(roomUuid: String, threadRootUuid: String, limit: UInt32) throws -> [FfiTimelineItem] {
        threads[threadRootUuid] ?? []
    }
    var cachedTimelineError: Error?
    func cachedTimeline(roomUuid: String, beforeTsMs: Int64?, limit: UInt32) throws -> [FfiTimelineItem] {
        if let cachedTimelineError {
            throw cachedTimelineError
        }
        let all = (timelines[roomUuid] ?? [])
            .filter { item in
                item.threadRootId == nil && (beforeTsMs == nil || item.timestampMs < beforeTsMs!)
            }
            .sorted { lhs, rhs in
                if lhs.timestampMs == rhs.timestampMs {
                    return lhs.id < rhs.id
                }
                return lhs.timestampMs < rhs.timestampMs
            }
        return Array(all.suffix(Int(limit)))
    }
    func cancelOutboxItem(txnUuid: String) async throws {}
    var completeLoginCalls = 0
    func completeLogin(code: String, state: String) async throws {
        completeLoginCalls += 1
        if completeLoginDelayNs > 0 {
            try? await Task.sleep(nanoseconds: completeLoginDelayNs)
        }
        if completeLoginCancelledByLogout {
            throw FfiError.Unauthenticated(message: "login cancelled by concurrent logout")
        }
        if let completeLoginError {
            throw completeLoginError
        }
    }
    var createdGroups: [(name: String?, topic: String?, inviteeUuids: [String])] = []
    var openedOrCreatedDirects: [String] = []
    var openOrCreateDirectError: Error?
    var openOrCreateDirectHook: ((String) async throws -> String)?
    func createDirect(peerActorUuid: String) async throws -> String { "dm-\(peerActorUuid)" }
    func openOrCreateDirect(peerActorUuid: String) async throws -> String {
        openedOrCreatedDirects.append(peerActorUuid)
        if let openOrCreateDirectHook {
            return try await openOrCreateDirectHook(peerActorUuid)
        }
        if let openOrCreateDirectError {
            throw openOrCreateDirectError
        }
        return "dm-\(peerActorUuid)"
    }
    func createGroup(name: String?, topic: String?, inviteeUuids: [String], avatarMxc: String?) async throws -> String {
        createdGroups.append((name: name, topic: topic, inviteeUuids: inviteeUuids))
        return "group-\(name ?? "unnamed")"
    }
    var sentMentions: [(userIds: [String], mentionRoom: Bool)] = []
    var sentMentionSpans: [[FfiMentionSpan]] = []
    var sentPreservedLinks: [[FfiLinkSpan]] = []
    var reactionSenders: [FfiReactionSender] = []
    func editMessage(
        roomUuid: String,
        targetUuid: String,
        plain: String,
        html: String?,
        mentionUserIds: [String],
        mentionSpans: [FfiMentionSpan],
        preservedLinks: [FfiLinkSpan],
        mentionRoom: Bool
    ) async throws -> String {
        editedMessages.append((roomUuid, targetUuid, plain))
        sentMentions.append((mentionUserIds, mentionRoom))
        sentMentionSpans.append(mentionSpans)
        sentPreservedLinks.append(preservedLinks)
        return "edit-evt-1"
    }
    var storedThreadDrafts: [String: String] = [:]
    var markedUnreadCalls: [(String, Bool)] = []
    var forwardedMessages: [(sourceRoom: String, messageId: String, targetRoom: String)] = []
    var cancelledTransferIds: [String] = []
    var trackedFetchTransferIds: [String] = []
    var fetchMediaError: Error?
    func fetchMediaPath(mxcUri: String, thumbWidth: UInt32?, thumbHeight: UInt32?) async throws -> String {
        stateLock.withLock { fetchMediaCount += 1 }
        if let mediaFetchGate {
            await mediaFetchGate.enterAndWait()
        }
        if fetchMediaDelayNs > 0 {
            try? await Task.sleep(nanoseconds: fetchMediaDelayNs)
        }
        if let fetchMediaError {
            throw fetchMediaError
        }
        return mediaFilePathToReturn
    }
    func fetchMediaPathTracked(
        mxcUri: String,
        thumbWidth: UInt32?,
        thumbHeight: UInt32?,
        transferId: String,
        roomUuid: String?
    ) async throws -> String {
        trackedFetchTransferIds.append(transferId)
        return try await fetchMediaPath(mxcUri: mxcUri, thumbWidth: thumbWidth, thumbHeight: thumbHeight)
    }
    func cancelMediaTransfer(transferId: String) async throws -> Bool {
        cancelledTransferIds.append(transferId)
        return true
    }
    func getThreadDraft(roomUuid: String, threadRootUuid: String) throws -> String? {
        storedThreadDrafts["\(roomUuid)|\(threadRootUuid)"]
    }
    var draftRevSeq: UInt64 = 0
    var savedDraftRevs: [String: UInt64] = [:]
    var storedThreadDraftRevs: [String: UInt64] = [:]
    func saveThreadDraft(roomUuid: String, threadRootUuid: String, text: String) throws -> UInt64 {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = "\(roomUuid)|\(threadRootUuid)"
        if trimmed.isEmpty {
            storedThreadDrafts.removeValue(forKey: key)
            storedThreadDraftRevs.removeValue(forKey: key)
            return 0
        }
        if storedThreadDrafts[key] == text, let existing = storedThreadDraftRevs[key] {
            return existing
        }
        draftRevSeq &+= 1
        storedThreadDrafts[key] = text
        storedThreadDraftRevs[key] = draftRevSeq
        return draftRevSeq
    }
    func clearThreadDraft(roomUuid: String, threadRootUuid: String) throws {
        if let clearThreadDraftError {
            throw clearThreadDraftError
        }
        storedThreadDrafts.removeValue(forKey: "\(roomUuid)|\(threadRootUuid)")
    }
    func forwardMessage(sourceRoomUuid: String, messageUuid: String, targetRoomUuid: String) async throws -> FfiOutboxReceipt {
        forwardedMessages.append((sourceRoomUuid, messageUuid, targetRoomUuid))
        return FfiOutboxReceipt(txnId: "fwd-txn-\(forwardedMessages.count)", localEchoId: "fwd-echo-\(forwardedMessages.count)")
    }
    var fetchHistoryCalls: [String] = []
    var fetchHistoryStartedWaiter: CheckedContinuation<Bool, Never>?
    func fetchRoomHistory(roomUuid: String, fromToken: String?, limit: UInt32) async throws -> FfiTimelinePage {
        fetchHistoryCalls.append(roomUuid)
        fetchHistoryStartedWaiter?.resume(returning: true)
        fetchHistoryStartedWaiter = nil
        if let fetchHistoryGate {
            await fetchHistoryGate.enterAndWait()
        }
        if let fetchHistoryError {
            throw fetchHistoryError
        }
        if let roomPages = historyPages[roomUuid], let page = roomPages[fromToken] {
            return page
        }
        return FfiTimelinePage(items: timelines[roomUuid] ?? [], nextBatch: nil)
    }
    func fetchThreadReplies(roomUuid: String, rootUuid: String, fromToken: String?, limit: UInt32) async throws -> FfiTimelinePage {
        FfiTimelinePage(items: threads[rootUuid] ?? [], nextBatch: nil)
    }
    var profilesById: [String: FfiActorProfile] = [:]
    var myProfileResult: FfiActorProfile?
    var avatarMxcByActorId: [String: String] = [:]
    var updatedProfileInputs: [FfiUpdateActorProfileInput] = []
    var profileFetchDelayNs: UInt64 = 0
    var profileFetchGate: AsyncGate?
    var profileUpdateGate: AsyncGate?
    var avatarMxcGate: AsyncGate?

    func getActorAvatarMxc(actorUuid: String) async throws -> String? {
        if let avatarMxcGate {
            await avatarMxcGate.enterAndWait()
        }
        return avatarMxcByActorId[actorUuid]
    }

    func getActorProfile(actorUuid: String) async throws -> FfiActorProfile {
        let snapshot = profilesById[actorUuid]
        if let profileFetchGate {
            await profileFetchGate.enterAndWait()
        }
        if profileFetchDelayNs > 0 {
            try? await Task.sleep(nanoseconds: profileFetchDelayNs)
        }
        if let found = snapshot ?? profilesById[actorUuid] {
            return found
        }
        throw FfiError.NotFound(message: "actor \(actorUuid)")
    }
    func getMyProfile() async throws -> FfiActorProfile {
        let snapshot = myProfileResult
        if let profileFetchGate {
            await profileFetchGate.enterAndWait()
        }
        if profileFetchDelayNs > 0 {
            try? await Task.sleep(nanoseconds: profileFetchDelayNs)
        }
        if let found = snapshot ?? myProfileResult {
            return found
        }
        throw FfiError.NotFound(message: "viewer profile")
    }
    func updateMyProfile(input: FfiUpdateActorProfileInput) async throws -> FfiActorProfile {
        updatedProfileInputs.append(input)
        if let profileUpdateGate {
            await profileUpdateGate.enterAndWait()
        }
        var current = myProfileResult ?? FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "user",
            kind: .user,
            handle: "me",
            displayName: "Me",
            tagline: nil,
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: nil,
            lastName: nil,
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: false)
        )
        if let displayName = input.displayName { current.displayName = displayName }
        if let tagline = input.tagline { current.tagline = tagline }
        if let description = input.description { current.description = description }
        if let firstName = input.firstName { current.firstName = firstName }
        if let lastName = input.lastName { current.lastName = lastName }
        if let phone = input.phone { current.phone = phone }
        myProfileResult = current
        profilesById[current.id] = current
        return current
    }
    func inviteMember(roomUuid: String, actorUuid: String) async throws {
        invitedCalls.append((roomUuid, actorUuid))
    }
    func joinCall(roomUuid: String, callId: String) async throws -> FfiLiveKitJoin {
        joinedCalls.append((roomUuid, callId))
        if let joinCallError {
            throw joinCallError
        }
        let token = "join-token-\(joinedCalls.count)"
        if let joinCallGate {
            await joinCallGate.enterAndWait()
        }
        return FfiLiveKitJoin(
            roomId: roomUuid,
            callId: callId,
            livekitUrl: "wss://lk.test",
            jwt: "jwt-\(callId)",
            memberEventId: "member-evt-\(joinedCalls.count)",
            joinToken: token
        )
    }
    func kickMember(roomUuid: String, actorUuid: String, reason: String?) async throws {
        kickedCalls.append((roomUuid, actorUuid, reason))
    }
    func leaveCall(roomUuid: String) async throws {
        leftCalls.append(roomUuid)
    }
    func leaveCallAttempt(roomUuid: String, joinToken: String) async throws {
        leftCallAttempts.append((roomUuid, joinToken))
    }
    func leaveRoom(roomUuid: String) async throws {
        leftRooms.append(roomUuid)
    }
    func listBannedMembers(roomUuid: String) async throws -> [FfiUserDirectoryEntry] {
        bannedMembersResult
    }
    func listMembers(roomUuid: String) async throws -> [FfiRoomMember] { members }
    var reactionsGate: AsyncGate?
    func listMessageReaders(roomUuid: String, messageUuid: String) throws -> [FfiMessageReader] {
        []
    }

    func listMessageReactions(roomUuid: String, targetUuid: String) async throws -> [FfiReactionSender] {
        if let reactionsGate {
            await reactionsGate.enterAndWait()
        }
        return reactionSenders
    }
    var cachedPresenceEntries: [FfiActorPresence] = []
    var refreshedPresenceByActorId: [String: FfiPresenceState] = [:]
    var refreshPresenceCalls: [String] = []

    func cachedActorPresence() throws -> [FfiActorPresence] {
        stateLock.withLock { cachedPresenceEntries }
    }

    func refreshActorPresence(actorUuid: String) async throws -> FfiPresenceState? {
        stateLock.withLock {
            refreshPresenceCalls.append(actorUuid)
            return refreshedPresenceByActorId[actorUuid]
        }
    }

    func loadHierarchyScope(scopeUuid: String?) throws -> FfiHierarchyScope {
        FfiHierarchyScope(current: nil, breadcrumb: [], directRooms: [], childSubspaces: [], childForums: [])
    }
    func logout() async throws {
        if let logoutError {
            throw logoutError
        }
        if emitSessionClearedMidLogout {
            listener?.onEvent(event: .sessionChanged(authenticated: false))
        }
        if completeLoginDelayNs > 0 {
            completeLoginCancelledByLogout = true
        }
        if logoutDelayNs > 0 {
            try? await Task.sleep(nanoseconds: logoutDelayNs)
        }
        if let logoutGate {
            await logoutGate.enterAndWait()
        }
        loggedOut = true
    }
    func markRead(roomUuid: String, eventUuid: String, `private`: Bool, threadRootUuid: String?) async throws {
        let eventGate = stateLock.withLock { markReadGatesByEventId.removeValue(forKey: eventUuid) }
        if let eventGate {
            await eventGate.enterAndWait()
        } else if let markReadGate {
            await markReadGate.enterAndWait()
        }
        if let markReadError {
            throw markReadError
        }
        stateLock.withLock {
            markedReadCalls.append((roomUuid, eventUuid, threadRootUuid))
            if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
                let latestSentId = timelines[roomUuid]?.last(where: { $0.sendState == .sent })?.id
                let roomMarkerIsAheadOfCache = rooms[idx].fullyReadEventId.map { marker in
                    !(timelines[roomUuid]?.contains(where: { $0.id == marker }) ?? false)
                } ?? false
                // Monotonic fullyReadEventId & unreadCount: never regress once read state has
                // advanced past the cached timeline or already covers latestSentId.
                if !roomMarkerIsAheadOfCache {
                    if rooms[idx].fullyReadEventId != latestSentId {
                        rooms[idx].fullyReadEventId = eventUuid
                    }
                    if !preserveUnreadOnMarkReadForOlderTail || latestSentId == nil || latestSentId == eventUuid {
                        rooms[idx].unreadCount = 0
                        rooms[idx].isMarkedUnread = false
                    }
                }
            }
        }
    }
    func redactMessage(roomUuid: String, targetUuid: String, reason: String?) async throws -> String {
        redactedEvents.append((roomUuid, targetUuid))
        return "redact-1"
    }
    func registerPushToken(transport: FfiPushTransport, deviceToken: String, userAgent: String?) async throws -> String {
        "sub-1"
    }
    func resetPushBadge() async throws {}
    func refreshDirectPeerKind(roomUuid: String) async throws -> Bool {
        stateLock.withLock {
            refreshedDirectPeerRooms.append(roomUuid)
            return rooms.first(where: { $0.id == roomUuid })?.isVirtualContributor ?? false
        }
    }
    func roomMembershipGen(roomUuid: String) throws -> Int64? {
        if let roomMembershipGenError {
            throw roomMembershipGenError
        }
        guard rooms.contains(where: { $0.id == roomUuid }) else { return nil }
        return membershipGenByRoomId[roomUuid] ?? 1
    }
    var markRoomAsReadGate: AsyncGate?
    func markRoomAsRead(roomUuid: String) async throws -> Bool {
        if let gate = markRoomAsReadGate {
            await gate.enterAndWait()
        }
        stateLock.withLock { markRoomAsReadCalls.append(roomUuid) }
        if let markReadError {
            throw markReadError
        }
        if let override = markRoomAsReadResult {
            return override
        }
        if preserveUnreadOnMarkReadForOlderTail {
            return false
        }
        return stateLock.withLock {
            if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
                rooms[idx].unreadCount = 0
                rooms[idx].isMarkedUnread = false
                return true
            }
            return false
        }
    }
    func resetVirtualContributorConversation(roomUuid: String) async throws {
        resetVCRooms.append(roomUuid)
        membershipGenByRoomId[roomUuid] = (membershipGenByRoomId[roomUuid] ?? 1) + 1
        timelines[roomUuid] = []
        let prefix = "\(roomUuid)|"
        for key in Array(storedThreadDrafts.keys) where key.hasPrefix(prefix) {
            storedThreadDrafts.removeValue(forKey: key)
            storedThreadDraftRevs.removeValue(forKey: key)
        }
    }
    func sendCallNotify(roomUuid: String, callId: String, joinToken: String, isVideo: Bool) async throws -> String {
        callNotifies.append((roomUuid, callId, joinToken, isVideo))
        return "notify-evt-1"
    }
    func declineCall(roomUuid: String, notificationEventUuid: String, callId: String?) async throws -> String {
        declinedCalls.append((roomUuid, notificationEventUuid, callId))
        return "decline-evt-1"
    }
    var restoreSessionCalls = 0
    func restoreSession() async throws -> Bool {
        restoreSessionCalls += 1
        return restoreResult
    }
    func retryOutboxItem(txnUuid: String) async throws {}
    func saveDraft(roomUuid: String, text: String, replyToUuid: String?, threadRootUuid: String?, editingUuid: String?) throws -> UInt64 {
        if let saveDraftError {
            throw saveDraftError
        }
        savedDrafts[roomUuid] = text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            savedDraftRevs.removeValue(forKey: roomUuid)
            return 0
        }
        draftRevSeq &+= 1
        savedDraftRevs[roomUuid] = draftRevSeq
        return draftRevSeq
    }
    func searchMessages(term: String, roomUuids: [String]?, limit: UInt32, nextBatch: String?) async throws -> FfiSearchResults {
        if let searchMessagesGate {
            await searchMessagesGate.enterAndWait()
        }
        return searchResults
    }
    var searchUsersHook: ((String) async throws -> [FfiUserDirectoryEntry])?
    func searchUsers(term: String, limit: UInt32) async throws -> [FfiUserDirectoryEntry] {
        if let searchUsersHook {
            return try await searchUsersHook(term)
        }
        return []
    }
    func sendMediaFile(req: FfiSendMediaRequest) async throws -> FfiOutboxReceipt {
        if !sendMediaGateQueue.isEmpty {
            let gate = sendMediaGateQueue.removeFirst()
            await gate.enterAndWait()
        } else if let sendMediaGate {
            await sendMediaGate.enterAndWait()
        }
        if let expectedGen = req.expectedMembershipGen {
            let currentGen = try roomMembershipGen(roomUuid: req.roomUuid)
            if currentGen != expectedGen {
                throw FfiError.Storage(message: "stale room membership generation")
            }
        }
        if let sendMediaError {
            throw sendMediaError
        }
        if let clearRev = req.clearDraftRev, savedDraftRevs[req.roomUuid] == clearRev {
            savedDrafts.removeValue(forKey: req.roomUuid)
        }
        sentMediaRequests.append(req)
        return FfiOutboxReceipt(txnId: "txn-media", localEchoId: "echo-media")
    }
    func sendReaction(roomUuid: String, targetUuid: String, emojiKey: String) async throws -> String {
        sentReactions.append((roomUuid, targetUuid, emojiKey))
        return "react-evt-1"
    }
    func toggleReaction(roomUuid: String, targetUuid: String, emojiKey: String) async throws -> Bool {
        toggledReactions.append((roomUuid, targetUuid, emojiKey))
        return toggleReactionResult
    }
    func sendTextMessage(
        roomUuid: String,
        plain: String,
        html: String?,
        replyToUuid: String?,
        threadRootUuid: String?,
        mentionUserIds: [String],
        mentionSpans: [FfiMentionSpan],
        mentionRoom: Bool
    ) async throws -> FfiOutboxReceipt {
        if let sendGate {
            await sendGate.enterAndWait()
        }
        if sendDelayNs > 0 {
            try? await Task.sleep(nanoseconds: sendDelayNs)
        }
        if let sendError {
            throw sendError
        }
        sentMessages.append((roomUuid, plain, replyToUuid, threadRootUuid))
        sentMentions.append((mentionUserIds, mentionRoom))
        sentMentionSpans.append(mentionSpans)
        return FfiOutboxReceipt(txnId: "txn-1", localEchoId: "echo-1")
    }
    func setMemberRole(roomUuid: String, actorUuid: String, role: FfiMemberRole) async throws {
        roleChanges.append((roomUuid, actorUuid, role))
    }
    func setPresence(presence: FfiPresenceState, statusMsg: String?) async throws {}
    func setRoomArchived(roomUuid: String, archived: Bool) async throws {}
    func setRoomAvatar(roomUuid: String, mxcUri: String?) async throws {
        roomAvatarCalls.append((roomUuid, mxcUri))
        if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
            rooms[idx].avatarMxc = mxcUri
        }
    }
    func setRoomAvatarFromFile(roomUuid: String, localPath: String, filename: String, mimeType: String) async throws -> String {
        roomAvatarFileCalls.append((roomUuid, filename, mimeType))
        let mxc = "mxc://alkem.io/avatar-\(filename)"
        if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
            rooms[idx].avatarMxc = mxc
        }
        return mxc
    }
    func setRoomMuted(roomUuid: String, muted: Bool) async throws {
        mutedCalls.append((roomUuid, muted))
        if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
            rooms[idx].isMuted = muted
        }
    }
    var setRoomMarkedUnreadFalseGate: AsyncGate?
    var setRoomMarkedUnreadTrueGate: AsyncGate?
    func setRoomMarkedUnread(roomUuid: String, markedUnread: Bool) async throws {
        if !markedUnread, let gate = setRoomMarkedUnreadFalseGate {
            await gate.enterAndWait()
        } else if markedUnread, let gate = setRoomMarkedUnreadTrueGate {
            await gate.enterAndWait()
        }
        markedUnreadCalls.append((roomUuid, markedUnread))
        if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
            rooms[idx].isMarkedUnread = markedUnread
        }
    }
    func setRoomName(roomUuid: String, name: String) async throws {
        renamedRooms.append((roomUuid, name))
        if let idx = rooms.firstIndex(where: { $0.id == roomUuid }) {
            rooms[idx].title = name
        }
    }
    func setRoomPinned(roomUuid: String, pinned: Bool) async throws {}
    func unbanMember(roomUuid: String, actorUuid: String) async throws {
        unbannedCalls.append((roomUuid, actorUuid))
        bannedMembersResult.removeAll { $0.actorId == actorUuid }
    }
    func fetchUrlPreview(url: String) async throws -> FfiUrlPreview? {
        fetchedPreviewUrls.append(url)
        if let fetchUrlPreviewError {
            throw fetchUrlPreviewError
        }
        return urlPreviewsByUrl[url]
    }
    func setTyping(roomUuid: String, typing: Bool) async throws {}
    var startSyncError: Error?
    func startSync() async throws {
        if let startSyncError {
            throw startSyncError
        }
        startedSync = true
    }
    func stopSync() async { startedSync = false }
    var lastShutdownTimeoutMs: UInt64?
    func shutdown(timeoutMs: UInt64?) async throws {
        lastShutdownTimeoutMs = timeoutMs
        if !shutdownErrors.isEmpty {
            throw shutdownErrors.removeFirst()
        }
        if let avatarMxcGate {
            await avatarMxcGate.release()
        }
        if let reactionsGate {
            await reactionsGate.release()
        }
        if releaseMediaGateOnShutdown, let mediaFetchGate {
            await mediaFetchGate.release()
        }
        startedSync = false
        didShutdown = true
    }
    func forceShutdown() async {
        startedSync = false
        didForceShutdown = true
    }
    var subscribeEventsError: Error?
    func subscribeEvents(listener: FfiEventListener) async throws -> FfiSubscription {
        if !subscribeDelaysNs.isEmpty {
            let delay = subscribeDelaysNs.removeFirst()
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
        }
        if let subscribeEventsError {
            throw subscribeEventsError
        }
        let sub = FakeSubscription()
        issuedSubscriptions.append(sub)
        self.listener = listener
        return sub
    }

    // MARK: - WP-M7-2a Spaces Phase 2 Mock Support

    var mockedPostDrafts: [FfiSpacePostDraft] = []
    var mockedWatchedRooms: [FfiWatchedSpaceRoom] = []
    var mockedSearchBuckets: [FfiAlkemioSearchBucket] = []
    var mockedPlatformForum: FfiForumView?
    var mockedOpenedActivityItemIds: Set<String> = []
    var lastLiveContext: FfiSpaceLiveContext?
    var spaceLiveEventListener: FfiSpaceLiveEventListener?
    var recordedApplicationAnswers: [(spaceUuid: String, answers: [FfiSpaceApplicationAnswer])] = []
    var recordedPostReactions: [(postUuid: String, emoji: String?)] = []

    func savePostDraft(draft: FfiSpacePostDraft) throws -> FfiSpacePostDraft {
        mockedPostDrafts.removeAll { $0.id == draft.id }
        mockedPostDrafts.insert(draft, at: 0)
        return draft
    }

    func listPostDrafts(spaceUuid: String?) throws -> [FfiSpacePostDraft] {
        guard let spaceUuid else { return mockedPostDrafts }
        return mockedPostDrafts.filter { $0.spaceId == spaceUuid }
    }

    func deletePostDraft(draftUuid: String) throws -> Bool {
        let before = mockedPostDrafts.count
        mockedPostDrafts.removeAll { $0.id == draftUuid }
        return mockedPostDrafts.count < before
    }

    var mockedPublishPostResult: FfiCreatedPostResult?
    var publishPostDraftHandler: ((String) async throws -> FfiCreatedPostResult)?
    func publishPostDraft(draftUuid: String) async throws -> FfiCreatedPostResult {
        if let handler = publishPostDraftHandler {
            return try await handler(draftUuid)
        }
        mockedPostDrafts.removeAll { $0.id == draftUuid }
        if let result = mockedPublishPostResult {
            return result
        }
        throw FfiError.InvalidArgument(message: "publishPostDraft not stubbed in MockAlkemioClient")
    }

    func updatePost(req: FfiUpdatePostRequest) async throws -> FfiPostItem {
        throw FfiError.InvalidArgument(message: "updatePost not stubbed in MockAlkemioClient")
    }

    func setPostStatus(postUuid: String, event: String, notify: Bool?) async throws -> FfiPostItem {
        throw FfiError.InvalidArgument(message: "setPostStatus not stubbed in MockAlkemioClient")
    }

    func deletePost(postUuid: String) async throws -> String {
        postUuid
    }

    func createStandaloneDocument(req: FfiCreateStandaloneDocumentRequest) async throws -> FfiSpaceDocumentSummary {
        FfiSpaceDocumentSummary(
            id: "doc-new",
            docType: .memo,
            engine: "YJS_BLOCKNOTE",
            title: "Document",
            url: nil,
            previewUrl: nil,
            canRead: true,
            canEdit: true,
            updatedAtMs: 0
        )
    }

    var reactToPostHandler: ((String, String?) async throws -> FfiPostReactionSummary)?
    func reactToPost(postUuid: String, emoji: String?) async throws -> FfiPostReactionSummary {
        recordedPostReactions.append((postUuid: postUuid, emoji: emoji))
        if let handler = reactToPostHandler {
            return try await handler(postUuid, emoji)
        }
        return FfiPostReactionSummary(
            postId: postUuid,
            total: emoji == nil ? 0 : 1,
            emojis: emoji.map { [$0] } ?? [],
            myReactionEmoji: emoji,
            allowed: ["👍", "❤️", "🎉"]
        )
    }

    func setRoomWatched(
        roomUuid: String,
        spaceUuid: String,
        kind: FfiRoomKind,
        title: String,
        watched: Bool
    ) async throws {
        mockedWatchedRooms.removeAll { $0.roomId == roomUuid }
        if watched {
            mockedWatchedRooms.append(
                FfiWatchedSpaceRoom(
                    roomId: roomUuid,
                    spaceId: spaceUuid,
                    kind: kind,
                    title: title,
                    watchedAtMs: 0
                )
            )
        }
    }

    func isRoomWatched(roomUuid: String) throws -> Bool {
        mockedWatchedRooms.contains { $0.roomId == roomUuid }
    }

    func listWatchedSpaceRooms(spaceUuid: String?) throws -> [FfiWatchedSpaceRoom] {
        guard let spaceUuid else { return mockedWatchedRooms }
        return mockedWatchedRooms.filter { $0.spaceId == spaceUuid }
    }

    var searchAlkemioHandler: ((FfiAlkemioSearchQuery) async throws -> [FfiAlkemioSearchBucket])?
    func searchAlkemio(query: FfiAlkemioSearchQuery) async throws -> [FfiAlkemioSearchBucket] {
        if let handler = searchAlkemioHandler {
            return try await handler(query)
        }
        return mockedSearchBuckets
    }

    var applyToSpaceHandler: ((String, [FfiSpaceApplicationAnswer]) async throws -> FfiSpaceApplicationResult)?
    func applyToSpace(
        spaceUuid: String,
        answers: [FfiSpaceApplicationAnswer]
    ) async throws -> FfiSpaceApplicationResult {
        recordedApplicationAnswers.append((spaceUuid: spaceUuid, answers: answers))
        if let handler = applyToSpaceHandler {
            return try await handler(spaceUuid, answers)
        }
        return FfiSpaceApplicationResult(spaceId: spaceUuid, status: .applied, requestId: "req-\(spaceUuid)")
    }

    func getPlatformForum() async throws -> FfiForumView? {
        mockedPlatformForum
    }

    func setLiveContext(context: FfiSpaceLiveContext) async throws {
        lastLiveContext = context
    }

    func subscribeSpaceLiveEvents(listener: any FfiSpaceLiveEventListener) async throws -> FfiSubscription {
        let sub = FakeSubscription()
        issuedSubscriptions.append(sub)
        self.spaceLiveEventListener = listener
        return sub
    }

    func markActivityItemOpened(notificationUuid: String, opened: Bool) throws {
        if opened {
            mockedOpenedActivityItemIds.insert(notificationUuid)
        } else {
            mockedOpenedActivityItemIds.remove(notificationUuid)
        }
    }

    func listOpenedActivityItemIds() throws -> [String] {
        Array(mockedOpenedActivityItemIds)
    }
}

@MainActor
final class MessengerStoreTests: XCTestCase {
    private let expectedRedirect = URL(string: "io.alkem.messenger:/callback")!

    private func makeMessage(
        id: String,
        roomId: String,
        ts: Int64,
        body: String,
        richBlocks: [FfiRichBlock] = []
    ) -> FfiTimelineItem {
        FfiTimelineItem(
            id: id,
            matrixEventId: "$\(id)",
            roomId: roomId,
            senderId: "actor-alex",
            senderName: "Alex",
            timestampMs: ts,
            bodyPlain: body,
            bodyHtml: nil,
            richBlocks: richBlocks,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
    }

    func testOAuthCallbackParsingRejectsDuplicatesWrongEndpointAndUnverifiedStateFirst() throws {
        let validURL = URL(string: "io.alkem.messenger:/callback?code=abc123&state=state-12345678")!
        let parsed = try parseOAuthCallbackURL(
            validURL,
            expectedRedirectURI: expectedRedirect,
            expectedState: "state-12345678"
        )
        XCTAssertEqual(parsed, OAuthCallbackPayload(code: "abc123", state: "state-12345678"))

        // Duplicate parameter names (including a bare `?code&code=b`) must throw cleanly.
        let dupURL = URL(
            string: "io.alkem.messenger:/callback?code=a&code=b&state=state-12345678"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(
                dupURL,
                expectedRedirectURI: expectedRedirect,
                expectedState: "state-12345678"
            )
        )

        let bareDupURL = URL(
            string: "io.alkem.messenger:/callback?code&code=b&state=state-12345678"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(
                bareDupURL,
                expectedRedirectURI: expectedRedirect,
                expectedState: "state-12345678"
            )
        )

        // Loopback port mismatch must be rejected.
        let loopbackExpected = URL(string: "http://127.0.0.1:41234/callback")!
        let wrongPortURL = URL(
            string: "http://127.0.0.1:49999/callback?code=abc&state=state-12345678"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(
                wrongPortURL,
                expectedRedirectURI: loopbackExpected,
                expectedState: "state-12345678"
            )
        )

        // Wrong callback path is rejected.
        let wrongPath = URL(
            string: "io.alkem.messenger:/other?code=abc&state=state-12345678"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(
                wrongPath,
                expectedRedirectURI: expectedRedirect,
                expectedState: "state-12345678"
            )
        )

        // Error with wrong state must fail as stateMismatch (state validated BEFORE error).
        let forgedDenied = URL(
            string: "io.alkem.messenger:/callback?error=access_denied&state=wrong"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(
                forgedDenied,
                expectedRedirectURI: expectedRedirect,
                expectedState: "state-12345678"
            )
        ) { error in
            XCTAssertEqual(error as? OAuthAuthorizerError, .stateMismatch)
        }

        // Error with matching state surfaces accessDenied cleanly.
        let deniedURL = URL(
            string: "io.alkem.messenger:/callback?error=access_denied&error_description=cancelled&state=state-12345678"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(
                deniedURL,
                expectedRedirectURI: expectedRedirect,
                expectedState: "state-12345678"
            )
        ) { error in
            XCTAssertEqual(error as? OAuthAuthorizerError, .accessDenied(description: "cancelled"))
        }
    }

    func testSignInMessagingThreadsReactionsAndLogout() async throws {
        let mockClient = MockAlkemioClient()
        let dmRoom = FfiRoomSummary(
            id: "room-dm-1",
            matrixRoomId: "!room-dm-1:alkem.io",
            kind: .direct,
            title: "Alex Mercer",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 2,
            highlightCount: 0,
            lastMessagePreview: "See you soon",
            lastMessageTsMs: 1_700_000_000_000,
            isPinned: true,
            isMuted: false,
            isArchived: false,
            draftText: "Draft hello"
        )
        var msg = makeMessage(id: "msg-1", roomId: "room-dm-1", ts: 1_700_000_000_000, body: "See you soon")
        msg.threadReplyCount = 1
        msg.reactions = [
            FfiReactionGroup(
                key: "👍",
                count: 1,
                reactedByMe: true,
                myReactionEventId: "react-existing",
                previewSenders: ["Alice"]
            )
        ]
        mockClient.rooms = [dmRoom]
        mockClient.timelines["room-dm-1"] = [msg]
        mockClient.threads["msg-1"] = [msg]

        let mockOAuth = MockOAuthAuthorizer()
        var committedConfigs: [AppConnectionConfig] = []
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(homeserverURL: "https://alkem.io"),
            dataDir: NSTemporaryDirectory() + "alkemio-test-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: mockOAuth,
            featureFlags: .mvp,
            clientFactory: { _, _ in mockClient }
        )
        store.onConfigCommitted = { committedConfigs.append($0) }

        XCTAssertEqual(store.featureFlags.visibleSections, [.chats])

        await store.signIn()
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertTrue(mockClient.startedSync)
        XCTAssertEqual(committedConfigs.count, 1)

        store.selectRoom("room-dm-1")
        XCTAssertEqual(store.composerText, "Draft hello")
        XCTAssertEqual(store.timeline.count, 1)

        store.beginReply(to: msg)
        store.composerText = "On my way!"
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMessages.count, 1)
        XCTAssertEqual(mockClient.sentMessages[0].replyTo, "msg-1")
        XCTAssertEqual(store.composerText, "")

        await store.toggleReaction(on: msg, emoji: "👍")
        XCTAssertEqual(mockClient.toggledReactions.last?.targetId, "msg-1")
        XCTAssertEqual(mockClient.toggledReactions.last?.emoji, "👍")
        await store.toggleReaction(on: msg, emoji: "🔥")
        XCTAssertEqual(mockClient.toggledReactions.last?.targetId, "msg-1")
        XCTAssertEqual(mockClient.toggledReactions.last?.emoji, "🔥")

        store.openThread(rootMessageId: "msg-1")
        XCTAssertEqual(store.inspectorMode, .thread(rootMessageId: "msg-1"))
        store.threadComposerText = "Thread follow-up"
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMessages.last?.threadRoot, "msg-1")

        // Graceful termination: failure prompts user (Cancel keeps app live; Retry succeeds; Quit Anyway forces close)
        mockClient.shutdownErrors = [FfiError.Storage(message: "Keychain locked")]
        let cancelledQuit = await store.handleTerminationRequest { _ in .cancel }
        XCTAssertFalse(cancelledQuit)
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertFalse(mockClient.didShutdown)
        XCTAssertFalse(mockClient.didForceShutdown)

        mockClient.shutdownErrors = [FfiError.Storage(message: "Keychain still locked")]
        var retryPrompts = 0
        let retriedQuit = await store.handleTerminationRequest { _ in
            retryPrompts += 1
            return .retry
        }
        XCTAssertTrue(retriedQuit)
        XCTAssertEqual(retryPrompts, 1)
        XCTAssertTrue(mockClient.didShutdown)
        XCTAssertFalse(mockClient.didForceShutdown)

        mockClient.didShutdown = false
        mockClient.shutdownErrors = [
            FfiError.Network(message: "timed out waiting for active sign-in or credential save")
        ]
        let forcedQuit = await store.handleTerminationRequest(timeoutMs: 2_000) { _ in .quitAnyway }
        XCTAssertTrue(forcedQuit)
        XCTAssertEqual(mockClient.lastShutdownTimeoutMs, 2_000)
        XCTAssertTrue(mockClient.didForceShutdown)
        mockClient.didForceShutdown = false

        // Local Keychain delete failure during signOut must keep session signedIn
        mockClient.logoutError = FfiError.Storage(message: "Keychain locked")
        await store.signOut()
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(mockClient.latestSubscription?.cancelled, false)

        // Successful logout clears UI state and cancels the active subscription cleanly
        mockClient.logoutError = nil
        await store.signOut()
        XCTAssertTrue(mockClient.loggedOut)
        XCTAssertEqual(mockClient.latestSubscription?.cancelled, true)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertTrue(store.rooms.isEmpty)
        XCTAssertNil(store.selectedRoomId)
    }

    func testRoomSwitchGuardsPaginationStagingAndMediaCoalescing() async throws {
        let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("alkemio-store-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let mockClient = MockAlkemioClient()
        let roomA = FfiRoomSummary(
            id: "room-a", matrixRoomId: "!a:alkem.io", kind: .direct, title: "Room A",
            topic: nil, avatarMxc: nil, unreadCount: 0, highlightCount: 0,
            lastMessagePreview: nil, lastMessageTsMs: 100, isPinned: false,
            isMuted: false, isArchived: false, draftText: nil
        )
        let roomB = FfiRoomSummary(
            id: "room-b", matrixRoomId: "!b:alkem.io", kind: .direct, title: "Room B",
            topic: nil, avatarMxc: nil, unreadCount: 0, highlightCount: 0,
            lastMessagePreview: nil, lastMessageTsMs: 200, isPinned: false,
            isMuted: false, isArchived: false, draftText: "Room B draft"
        )
        mockClient.rooms = [roomA, roomB]

        // 120 messages in room A so pagination grows beyond the initial 100-item window
        let allA = (1...120).map { idx in
            makeMessage(id: "m-\(idx)", roomId: "room-a", ts: Int64(idx * 1000), body: "msg \(idx)")
        }
        mockClient.timelines["room-a"] = allA
        mockClient.historyPages["room-a"] = [
            nil: FfiTimelinePage(items: Array(allA.suffix(50)), nextBatch: "tok-older"),
            "tok-older": FfiTimelinePage(items: Array(allA.prefix(20)), nextBatch: nil),
        ]

        let store = MessengerStore(
            dataDir: tmpDir.path,
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn()

        // 1. Pagination expands the displayed window so older messages become visible
        store.selectRoom("room-a")
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: false)
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertTrue(store.timeline.contains(where: { $0.id == "m-1" }))

        // 2. Late send error in room A after switching to room B does NOT clobber room B composer
        mockClient.sendDelayNs = 80_000_000
        mockClient.sendError = FfiError.Network(message: "offline")
        store.composerText = "failing message for A"
        let sendTask = Task { await store.submitComposerMessage() }
        try? await Task.sleep(nanoseconds: 10_000_000)
        store.selectRoom("room-b")
        XCTAssertEqual(store.composerText, "Room B draft")
        await sendTask.value
        XCTAssertEqual(store.selectedRoomId, "room-b")
        XCTAssertEqual(store.composerText, "Room B draft")

        // 3. Dropped attachment pinned to targetRoomId + sessionEpoch never goes to wrong room
        let sourceFile = tmpDir.appendingPathComponent("original.txt")
        try "hello attachment".write(to: sourceFile, atomically: true, encoding: .utf8)
        let epochBeforeDrop = store.sessionEpoch
        await store.sendAttachment(
            fileURL: sourceFile,
            targetRoomId: "room-a",
            expectedSessionEpoch: epochBeforeDrop
        )
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].roomUuid, "room-a")
        XCTAssertEqual(mockClient.sentMediaRequests[0].localPath, sourceFile.path)

        // Stale session epoch on drop is safely discarded
        await store.sendAttachment(
            fileURL: sourceFile,
            targetRoomId: "room-a",
            expectedSessionEpoch: epochBeforeDrop &+ 99
        )
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)

        // 4. Concurrent media fetches coalesce onto one download and re-fetch if evicted
        let mediaFile = tmpDir.appendingPathComponent("avatar.png")
        try Data([0x89, 0x50]).write(to: mediaFile)
        mockClient.mediaFilePathToReturn = mediaFile.path
        mockClient.fetchMediaDelayNs = 50_000_000
        async let u1 = store.resolveMediaURL(mxcUri: "mxc://alkem.io/1", thumbWidth: 64, thumbHeight: 64)
        async let u2 = store.resolveMediaURL(mxcUri: "mxc://alkem.io/1", thumbWidth: 64, thumbHeight: 64)
        let (r1, r2) = await (u1, u2)
        XCTAssertEqual(r1, mediaFile)
        XCTAssertEqual(r2, mediaFile)
        XCTAssertEqual(mockClient.fetchMediaCount, 1)

        // Simulate Rust LRU eviction -> next resolveMediaURL re-fetches transparently
        try FileManager.default.removeItem(at: mediaFile)
        _ = await store.resolveMediaURL(mxcUri: "mxc://alkem.io/1", thumbWidth: 64, thumbHeight: 64)
        XCTAssertEqual(mockClient.fetchMediaCount, 2)

        // 5. Pinned search hit prefers fresher redacted/edited event on refreshCachedTimeline
        //    even when the pinned message is OLDER than the newest 100-item timeline window!
        let staleHitMsg = makeMessage(id: "m-old", roomId: "room-a", ts: 1000, body: "original secret")
        var redactedOlder = staleHitMsg
        redactedOlder.isRedacted = true
        redactedOlder.bodyPlain = ""
        var roomATimeline = [redactedOlder]
        for idx in 1...120 {
            roomATimeline.append(
                makeMessage(
                    id: "m-new-\(idx)",
                    roomId: "room-a",
                    ts: Int64(2000 + idx),
                    body: "newer \(idx)"
                )
            )
        }
        mockClient.timelines["room-a"] = roomATimeline
        store.selectSearchHit(
            FfiSearchHit(
                roomId: "room-a",
                message: staleHitMsg,
                rank: 1.0,
                eventsBefore: [],
                eventsAfter: []
            )
        )
        store.refreshCachedTimeline(for: "room-a")
        let resolvedPinned = store.timeline.first(where: { $0.id == "m-old" })
        XCTAssertEqual(resolvedPinned?.isRedacted, true)
        XCTAssertEqual(resolvedPinned?.bodyPlain, "")

        // 6. Slow remote revocation after SessionChanged(false) hides UI immediately (including
        //    clearing threadComposerText), NEVER clobbers a new signIn() completed before slow
        //    logout() returns, and ignores late events delivered on the superseded subscription.
        store.threadComposerText = "unsent thread reply from old account"
        let oldListener = mockClient.listener
        mockClient.emitSessionClearedMidLogout = true
        mockClient.logoutDelayNs = 80_000_000
        let slowSignOut = Task { await store.signOut() }
        try? await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertTrue(store.rooms.isEmpty)
        XCTAssertEqual(store.threadComposerText, "")

        // Sign in again while the old remote revocation is still in flight
        await store.signIn()
        XCTAssertEqual(store.sessionState, .signedIn)
        // Late SessionChanged(false) from the superseded subscription MUST be ignored!
        oldListener?.onEvent(event: .sessionChanged(authenticated: false))
        try? await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertEqual(store.sessionState, .signedIn)
        await slowSignOut.value
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(store.rooms.count, 2)

        // 7. Serialized auth transitions + late subscription cancellation:
        //    - bootstrap() while already signedIn or during signIn() is a no-op (never overwrites).
        //    - A late subscribeEvents returning after SessionChanged(false) teardown is cancelled.
        let prevSubCount = mockClient.issuedSubscriptions.count
        await store.bootstrap() // already signed in -> no-op
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(mockClient.issuedSubscriptions.count, prevSubCount)

        // Fresh store: signOut mid-completeLogin (before activation) AND mid-subscribeEvents
        let preActivateClient = MockAlkemioClient()
        preActivateClient.completeLoginDelayNs = 250_000_000
        let preActivateStore = MessengerStore(
            dataDir: tmpDir.path,
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in preActivateClient }
        )
        let pendingPreActivate = Task { await preActivateStore.signIn() }
        let preActivateDeadline = Date().addingTimeInterval(2.0)
        while preActivateStore.sessionState != .signingIn && Date() < preActivateDeadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(preActivateStore.sessionState, .signingIn)
        await preActivateStore.signOut()
        await pendingPreActivate.value
        XCTAssertEqual(preActivateStore.sessionState, .signedOut)
        XCTAssertEqual(preActivateClient.issuedSubscriptions.first?.cancelled, true)

        let freshClient = MockAlkemioClient()
        freshClient.rooms = [roomA]
        freshClient.subscribeDelaysNs = [250_000_000]
        let freshStore = MessengerStore(
            dataDir: tmpDir.path,
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in freshClient }
        )
        let pendingSignIn = Task { await freshStore.signIn() }
        let freshDeadline = Date().addingTimeInterval(2.0)
        while freshStore.sessionState != .signingIn && Date() < freshDeadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        // Overlapping bootstrap() during signIn() MUST be ignored (cannot overwrite .signingIn)
        await freshStore.bootstrap()
        XCTAssertEqual(freshStore.sessionState, .signingIn)
        // Teardown mid-subscribe MUST cause the late subscription handle to be cancelled on arrival
        await freshStore.signOut()
        await pendingSignIn.value
        XCTAssertEqual(freshStore.sessionState, .signedOut)
        XCTAssertEqual(freshClient.issuedSubscriptions.first?.cancelled, true)
    }

    /// Round 22 Finding 1: switching servers in `signIn(with:)` after `bootstrap()` MUST
    /// release the previous signed-out client BEFORE `clientFactory` constructs the replacement
    /// (so single-writer `EngineDirLock` and `StoreWriterLease` are already freed).
    func testSignInWithChangedServerReleasesPreviousClientBeforeFactory() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-switch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        weak var firstClientRef: MockAlkemioClient?
        var factoryCalls = 0
        var previousDeallocatedBeforeSecondFactory = false

        let store = MessengerStore(
            dataDir: tmpDir.path,
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in
                factoryCalls += 1
                if factoryCalls == 2 {
                    previousDeallocatedBeforeSecondFactory = (firstClientRef == nil)
                }
                let created = MockAlkemioClient()
                if factoryCalls == 1 {
                    firstClientRef = created
                }
                return created
            }
        )

        // Bootstrap constructs client #1 (no saved session -> signedOut).
        await store.bootstrap()
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertNotNil(firstClientRef)

        // Switching to a new server config MUST release client #1 before calling factory #2!
        let altConfig = AppConnectionConfig(
            homeserverURL: "https://alt.alkem.io",
            graphqlURL: "https://alt.alkem.io/graphql",
            serverName: "alt.alkem.io",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        await store.signIn(with: altConfig)
        XCTAssertTrue(
            previousDeallocatedBeforeSecondFactory,
            "previous signed-out client must be deallocated before creating replacement engine"
        )
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(store.connectionConfig, altConfig)
    }

    /// Round 23 Findings 1 & 2:
    /// 1. Switching servers immediately after `SessionChanged(false)` while remote `signOut()`
    ///    is still running MUST await `signOut()` and retire+deallocate the old client BEFORE
    ///    constructing the replacement engine.
    /// 2. When a candidate server's `completeLogin()` fails and `shutdown()` fails (pending
    ///    revocation / sticky ambiguous warning), the candidate client MUST be retained so
    ///    subsequent `store.shutdown()` / app quit still surfaces those obligations!
    func testServerSwitchAwaitsSignOutAndRetainsFailedCandidateWithPendingObligations() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-retire-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        weak var firstClientRef: MockAlkemioClient?
        var secondClient: MockAlkemioClient?
        var factoryCalls = 0
        var firstDeallocatedBeforeSecondFactory = false

        let store = MessengerStore(
            dataDir: tmpDir.path,
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in
                factoryCalls += 1
                if factoryCalls == 2 {
                    firstDeallocatedBeforeSecondFactory = (firstClientRef == nil)
                }
                let created = MockAlkemioClient()
                if factoryCalls == 1 {
                    created.emitSessionClearedMidLogout = true
                    created.logoutDelayNs = 80_000_000
                    firstClientRef = created
                } else {
                    // Candidate fails completeLogin AND still holds pending revocation/sticky warning!
                    created.completeLoginError = FfiError.Network(message: "whoami failed")
                    created.shutdownErrors = [
                        FfiError.Network(message: "pending login revocation or sticky quit warning"),
                        FfiError.Network(message: "still unconfirmed"),
                    ]
                    secondClient = created
                }
                return created
            }
        )

        // 1. Sign in on initial server, then trigger slow remote signOut that emits
        //    `SessionChanged(false)` immediately so UI enters `.signedOut` before logout returns.
        await store.signIn()
        XCTAssertEqual(store.sessionState, .signedIn)
        let signOutTask = Task { await store.signOut() }
        try? await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertEqual(store.sessionState, .signedOut)

        // Switch server WHILE `signOut()` is still suspended in remote logout!
        let altConfig = AppConnectionConfig(
            homeserverURL: "https://alt2.alkem.io",
            graphqlURL: "https://alt2.alkem.io/graphql",
            serverName: "alt2.alkem.io",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        await store.signIn(with: altConfig)
        await signOutTask.value

        XCTAssertTrue(
            firstDeallocatedBeforeSecondFactory,
            "server switch during in-flight signOut must wait for signOut and deallocate old client before factory"
        )
        XCTAssertEqual(store.sessionState, .signedOut)
        // Candidate's shutdown failed during error cleanup -> candidate MUST stay retained
        // so app quit (`store.shutdown()`) still surfaces the pending revocation / sticky warning!
        XCTAssertNotNil(secondClient)
        XCTAssertEqual(store.connectionConfig, altConfig)
        do {
            try await store.shutdown(timeoutMs: 1_000)
            XCTFail("expected retained candidate client to surface pending shutdown obligation")
        } catch {
            // Expected!
        }
    }

    /// Round 24 Finding 1 & Round 25 Suggestion 4: switching servers while remote `signOut()`
    /// is explicitly blocked on `logoutGate` MUST time out within `retireTimeoutMs` BEFORE
    /// `logoutGate` is released, returning to `.signedOut` while keeping `client1` & `signOut()`
    /// intact!
    func testServerSwitchBoundsWaitOnStalledSignOut() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-stall-so-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let gate = AsyncGate()
        let client1 = MockAlkemioClient()
        client1.emitSessionClearedMidLogout = true
        client1.logoutGate = gate
        var factoryCalls = 0

        let store = MessengerStore(
            dataDir: tmpDir.path,
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            retireTimeoutMs: 60,
            clientFactory: { _, _ in
                factoryCalls += 1
                return factoryCalls == 1 ? client1 : MockAlkemioClient()
            }
        )

        await store.signIn()
        let signOutTask = Task { await store.signOut() }
        // Wait with a bounded expectation until BOTH `logout()` entered `gate` AND the main-actor
        // `SessionChanged(false)` callback transitioned `store.sessionState` to `.signedOut`.
        let readyForSwitch = expectation(description: "logout gated and UI transitioned to signedOut")
        Task { @MainActor in
            await gate.waitUntilEntered()
            while store.sessionState != .signedOut {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            readyForSwitch.fulfill()
        }
        await fulfillment(of: [readyForSwitch], timeout: 1.0)
        XCTAssertEqual(store.sessionState, .signedOut)

        let altConfig = AppConnectionConfig(
            homeserverURL: "https://alt3.alkem.io",
            graphqlURL: "https://alt3.alkem.io/graphql",
            serverName: "alt3.alkem.io",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        let switchFinished = expectation(description: "server switch times out while logout is gated")
        Task { @MainActor in
            await store.signIn(with: altConfig)
            switchFinished.fulfill()
        }
        await fulfillment(of: [switchFinished], timeout: 1.0)

        // MUST have timed out WHILE `gate` is STILL unreleased (client1 still not loggedOut)!
        let gateReleased = await gate.isReleased()
        XCTAssertFalse(gateReleased)
        XCTAssertFalse(client1.loggedOut)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertNotNil(store.errorBanner)

        // Now release `gate`: signOut completes cleanly, and retrying server switch succeeds!
        await gate.release()
        await signOutTask.value
        XCTAssertTrue(client1.loggedOut)
        await store.signIn(with: altConfig)
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(factoryCalls, 2)
    }

    func testActorProfileViewingEditingAndRichCodeBlocks() async throws {
        let mockClient = MockAlkemioClient()
        let myProfile = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "user",
            kind: .user,
            handle: "ada",
            displayName: "Ada Lovelace",
            tagline: "Analytical Engine",
            description: "Building Alkemio",
            avatarFileId: "00000000-0000-0000-0000-000000000001",
            avatarMxcUri: "mxc://alkem.io/00000000-0000-0000-0000-000000000099",
            locationCity: "London",
            locationCountry: "UK",
            locationDisplay: "London, UK",
            firstName: "Ada",
            lastName: "Lovelace",
            email: "ada@alkem.io",
            phone: nil,
            skills: ["Rust", "Swift"],
            keywords: ["Messaging"],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: false)
        )
        let managedAgentProfile = FfiActorProfile(
            id: "actor-vc",
            isSelf: false,
            actorType: "agent",
            kind: .agent,
            handle: "helper-vc",
            displayName: "Helper VC",
            tagline: "Virtual Contributor",
            description: "Helps in spaces",
            avatarFileId: nil,
            avatarMxcUri: nil,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: nil,
            lastName: nil,
            email: nil,
            phone: nil,
            skills: [],
            keywords: ["AI"],
            agentKind: .vc,
            knowledgeDescription: "Space handbook",
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            // Managed actor has `can.update == true`, yet `isSelf == false` MUST prevent saving to self!
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: false)
        )
        mockClient.myProfileResult = myProfile
        mockClient.profilesById[myProfile.id] = myProfile
        mockClient.profilesById[managedAgentProfile.id] = managedAgentProfile

        let codeItem = makeMessage(
            id: "msg-code",
            roomId: "room-1",
            ts: 100,
            body: "Run `make ci`:\n```rust\nfn main() {}\n```",
            richBlocks: [
                .paragraph(spans: [.text(text: "Run "), .code(code: "make ci"), .text(text: ":")]),
                .codeBlock(language: "rust", code: "fn main() {}"),
            ]
        )
        mockClient.timelines["room-1"] = [codeItem]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-profile-test-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )

        await store.signIn(with: AppConnectionConfig())
        XCTAssertEqual(store.sessionState, .signedIn)

        // Open managed peer Agent profile (`can.update == true`, `isSelf == false`):
        // attempting to save via `updateMyProfile(expectedActorId: "actor-vc")` MUST be refused!
        await store.openActorProfile(actorId: "actor-vc")
        XCTAssertTrue(store.showActorProfileSheet)
        let inspectedAgent = try XCTUnwrap(store.inspectedProfile)
        XCTAssertEqual(inspectedAgent.id, "actor-vc")
        XCTAssertEqual(inspectedAgent.agentKind, .vc)
        XCTAssertFalse(inspectedAgent.isSelf)
        XCTAssertTrue(inspectedAgent.can.update)

        let refusedManagedSave = await store.updateMyProfile(
            FfiUpdateActorProfileInput(
                displayName: "Wrong Target",
                tagline: nil,
                description: nil,
                handle: nil,
                firstName: nil,
                lastName: nil,
                phone: nil
            ),
            expectedActorId: "actor-vc"
        )
        XCTAssertFalse(refusedManagedSave)
        XCTAssertEqual(mockClient.updatedProfileInputs.count, 0)

        // Open own profile and update displayName + tagline via GraphQL
        await store.openMyProfile()
        let loadedSelf = try XCTUnwrap(store.myProfile)
        XCTAssertEqual(loadedSelf.id, "actor-me")
        XCTAssertTrue(loadedSelf.isSelf)
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).displayName, "Ada Lovelace")

        let saved = await store.updateMyProfile(
            FfiUpdateActorProfileInput(
                displayName: "Ada L.",
                tagline: "Shipping Alkemio",
                description: nil,
                handle: nil,
                firstName: nil,
                lastName: nil,
                phone: nil
            ),
            expectedActorId: "actor-me"
        )
        XCTAssertTrue(saved)
        XCTAssertEqual(try XCTUnwrap(store.myProfile).displayName, "Ada L.")
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).tagline, "Shipping Alkemio")
        XCTAssertEqual(mockClient.updatedProfileInputs.count, 1)

        // Late save completion after switching sheet to another actor MUST NOT overwrite the
        // newly opened actor profile in the sheet!
        let saveGate = AsyncGate()
        mockClient.profileUpdateGate = saveGate
        let lateSaveTask = Task { @MainActor in
            await store.updateMyProfile(
                FfiUpdateActorProfileInput(
                    displayName: "Ada Late",
                    tagline: nil,
                    description: nil,
                    handle: nil,
                    firstName: nil,
                    lastName: nil,
                    phone: nil
                ),
                expectedActorId: "actor-me"
            )
        }
        let enteredSave = expectation(description: "late save entered gate")
        Task { @MainActor in
            await saveGate.waitUntilEntered()
            enteredSave.fulfill()
        }
        await fulfillment(of: [enteredSave], timeout: 1.0)

        // Switch sheet to another actor while own-profile save is still in flight;
        // `isSavingProfile` MUST remain true across reopening my profile, refusing any concurrent
        // second save (bounded with a 1.0s expectation so a regression can never hang!).
        mockClient.avatarMxcByActorId["actor-vc"] = "mxc://alkem.io/other-actor-avatar"
        await store.openActorProfile(actorId: "actor-vc")
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).id, "actor-vc")
        let peerAvatarReady = expectation(description: "peer avatar hydrated while self save in flight")
        Task { @MainActor in
            while store.inspectedProfile?.avatarMxcUri != "mxc://alkem.io/other-actor-avatar" {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            peerAvatarReady.fulfill()
        }
        await fulfillment(of: [peerAvatarReady], timeout: 1.0)
        XCTAssertTrue(store.isSavingProfile)
        await store.openMyProfile()
        XCTAssertTrue(store.isSavingProfile)
        let concurrentRefusedExp = expectation(description: "concurrent save refused immediately")
        var concurrentSaveRefused = true
        Task { @MainActor in
            concurrentSaveRefused = await store.updateMyProfile(
                FfiUpdateActorProfileInput(
                    displayName: "Concurrent Clobber",
                    tagline: nil,
                    description: nil,
                    handle: nil,
                    firstName: nil,
                    lastName: nil,
                    phone: nil
                ),
                expectedActorId: "actor-me"
            )
            concurrentRefusedExp.fulfill()
        }
        let waitResult = await XCTWaiter.fulfillment(of: [concurrentRefusedExp], timeout: 1.0)
        if waitResult != .completed {
            await saveGate.release()
            XCTFail("concurrent updateMyProfile hung instead of returning false immediately")
        }
        XCTAssertFalse(concurrentSaveRefused)

        // While still inspecting our REOPENED self profile (whose `profileRequestEpoch` advanced
        // during the in-flight save!), completing the save MUST reconcile the reopened sheet to
        // show the saved displayName instead of leaving the pre-save value!
        await saveGate.release()
        let lateResult = await lateSaveTask.value
        XCTAssertFalse(lateResult)
        XCTAssertFalse(store.isSavingProfile)
        XCTAssertEqual(try XCTUnwrap(store.myProfile).displayName, "Ada Late")
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).displayName, "Ada Late")
        XCTAssertNotEqual(store.myProfile?.avatarMxcUri, "mxc://alkem.io/other-actor-avatar")
        mockClient.profileUpdateGate = nil

        // Exercise the exact cross-actor avatar-borrowing race: start with self's avatar URL
        // unresolved (`nil`) and the same `avatarFileId` (`nil`) as `actor-vc`, leave the peer
        // (`actor-vc`, whose avatar IS hydrated) inspected when the self-profile save commits,
        // and verify self NEVER borrows the peer's MXC URL and the peer remains inspected.
        if var unresolvedSelf = mockClient.myProfileResult {
            unresolvedSelf.avatarFileId = nil
            unresolvedSelf.avatarMxcUri = nil
            mockClient.myProfileResult = unresolvedSelf
            mockClient.profilesById[unresolvedSelf.id] = unresolvedSelf
        }
        mockClient.avatarMxcByActorId["actor-me"] = nil
        await store.openMyProfile()
        XCTAssertNil(store.myProfile?.avatarMxcUri)
        let peerRaceSaveGate = AsyncGate()
        mockClient.profileUpdateGate = peerRaceSaveGate
        let peerRaceSaveTask = Task { @MainActor in
            await store.updateMyProfile(
                FfiUpdateActorProfileInput(
                    displayName: "Ada Peer Inspected",
                    tagline: nil,
                    description: nil,
                    handle: nil,
                    firstName: nil,
                    lastName: nil,
                    phone: nil
                ),
                expectedActorId: "actor-me"
            )
        }
        let enteredPeerRaceSave = expectation(description: "peer-race save entered gate")
        Task { @MainActor in
            await peerRaceSaveGate.waitUntilEntered()
            enteredPeerRaceSave.fulfill()
        }
        await fulfillment(of: [enteredPeerRaceSave], timeout: 1.0)
        // Open peer and LEAVE peer inspected (do NOT reopen self) while self save commits!
        await store.openActorProfile(actorId: "actor-vc")
        let peerAvatarHydratedForRace = expectation(description: "peer avatar hydrated before self commit")
        Task { @MainActor in
            while store.inspectedProfile?.avatarMxcUri != "mxc://alkem.io/other-actor-avatar" {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            peerAvatarHydratedForRace.fulfill()
        }
        await fulfillment(of: [peerAvatarHydratedForRace], timeout: 1.0)
        await peerRaceSaveGate.release()
        let peerRaceResult = await peerRaceSaveTask.value
        XCTAssertFalse(peerRaceResult)
        XCTAssertEqual(try XCTUnwrap(store.myProfile).displayName, "Ada Peer Inspected")
        XCTAssertNil(store.myProfile?.avatarMxcUri)
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).id, "actor-vc")
        XCTAssertEqual(store.inspectedProfile?.avatarMxcUri, "mxc://alkem.io/other-actor-avatar")
        mockClient.profileUpdateGate = nil
        await store.openMyProfile()

        // Also verify that if a read started during an in-flight save finishes AFTER the save
        // commits, the crossed read is rejected and NEVER overwrites `myProfile` or the sheet!
        let crossReadGate = AsyncGate()
        let crossSaveGate = AsyncGate()
        mockClient.profileUpdateGate = crossSaveGate
        let crossSaveTask = Task { @MainActor in
            await store.updateMyProfile(
                FfiUpdateActorProfileInput(
                    displayName: "Ada Crossed Save",
                    tagline: nil,
                    description: nil,
                    handle: nil,
                    firstName: nil,
                    lastName: nil,
                    phone: nil
                ),
                expectedActorId: "actor-me"
            )
        }
        let enteredCrossSave = expectation(description: "cross save entered gate")
        Task { @MainActor in
            await crossSaveGate.waitUntilEntered()
            enteredCrossSave.fulfill()
        }
        await fulfillment(of: [enteredCrossSave], timeout: 1.0)
        mockClient.profileFetchGate = crossReadGate
        let crossReadTask = Task { @MainActor in
            await store.openMyProfile()
        }
        let enteredCrossRead = expectation(description: "cross read entered gate")
        Task { @MainActor in
            await crossReadGate.waitUntilEntered()
            enteredCrossRead.fulfill()
        }
        await fulfillment(of: [enteredCrossRead], timeout: 1.0)
        // Save finishes FIRST, then the read (holding pre-save snapshot) returns AFTER save!
        await crossSaveGate.release()
        _ = await crossSaveTask.value
        await crossReadGate.release()
        await crossReadTask.value
        mockClient.profileUpdateGate = nil
        mockClient.profileFetchGate = nil
        XCTAssertEqual(try XCTUnwrap(store.myProfile).displayName, "Ada Crossed Save")
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).displayName, "Ada Crossed Save")

        // Stalled avatar lookup MUST NOT block opening profile or saving, and hydrates asynchronously!
        let avatarGate = AsyncGate()
        mockClient.avatarMxcGate = avatarGate
        mockClient.avatarMxcByActorId["actor-me"] = "mxc://alkem.io/00000000-0000-0000-0000-000000000077"
        await store.openMyProfile()
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).id, "actor-me")
        let enteredAvatar = expectation(description: "avatar hydration started asynchronously")
        Task { @MainActor in
            await avatarGate.waitUntilEntered()
            enteredAvatar.fulfill()
        }
        await fulfillment(of: [enteredAvatar], timeout: 1.0)
        await avatarGate.release()
        let avatarHydrated = expectation(description: "avatar hydrated onto inspectedProfile")
        Task { @MainActor in
            while store.inspectedProfile?.avatarMxcUri != "mxc://alkem.io/00000000-0000-0000-0000-000000000077" {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            avatarHydrated.fulfill()
        }
        await fulfillment(of: [avatarHydrated], timeout: 1.0)
        mockClient.avatarMxcGate = nil

        // An older `openMyProfile()` refresh that finishes AFTER `updateMyProfile()` MUST NOT
        // overwrite the saved profile in `myProfile` or `inspectedProfile`!
        let staleReadGate = AsyncGate()
        mockClient.profileFetchGate = staleReadGate
        let staleReadTask = Task { @MainActor in
            await store.openMyProfile()
        }
        let enteredStaleRead = expectation(description: "stale read entered gate")
        Task { @MainActor in
            await staleReadGate.waitUntilEntered()
            enteredStaleRead.fulfill()
        }
        await fulfillment(of: [enteredStaleRead], timeout: 1.0)
        // Save completes while the older read is still paused
        let savedOverStale = await store.updateMyProfile(
            FfiUpdateActorProfileInput(
                displayName: "Ada Newer Save",
                tagline: nil,
                description: nil,
                handle: nil,
                firstName: nil,
                lastName: nil,
                phone: nil
            ),
            expectedActorId: "actor-me"
        )
        XCTAssertTrue(savedOverStale)
        // Now release the older read (still carrying pre-save data or racing back):
        // its stale `profileRequestEpoch` MUST be ignored!
        await staleReadGate.release()
        await staleReadTask.value
        mockClient.profileFetchGate = nil
        XCTAssertEqual(try XCTUnwrap(store.myProfile).displayName, "Ada Newer Save")
        XCTAssertEqual(try XCTUnwrap(store.inspectedProfile).displayName, "Ada Newer Save")

        // Verify richBlocks survive timeline selection
        store.selectRoom("room-1")
        XCTAssertEqual(store.timeline.first?.richBlocks.count, 2)

        // Sign out clears all profile state cleanly
        await store.signOut()
        XCTAssertNil(store.myProfile)
        XCTAssertNil(store.inspectedProfile)
        XCTAssertFalse(store.showActorProfileSheet)
    }

    func testServerSwitchWaitsForAvatarHydrationToReleaseOldClientBeforeFactory() async throws {
        var factoryCalls = 0
        weak var firstClientRef: MockAlkemioClient?
        let mediaGate = AsyncGate()
        let myProfile = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "user",
            kind: .user,
            handle: "ada",
            displayName: "Ada",
            tagline: nil,
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: nil,
            lastName: nil,
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: false)
        )
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-avatar-retire-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in
                factoryCalls += 1
                if factoryCalls == 1 {
                    let c = MockAlkemioClient()
                    c.myProfileResult = myProfile
                    c.profilesById[myProfile.id] = myProfile
                    c.avatarMxcByActorId[myProfile.id] = "mxc://alkem.io/loc-1"
                    c.mediaFetchGate = mediaGate
                    firstClientRef = c
                    return c
                }
                // Old client MUST have been released by `store.client`, avatar hydration, AND
                // the stalled thumbnail download BEFORE the replacement client factory runs!
                XCTAssertNil(firstClientRef)
                return MockAlkemioClient()
            }
        )

        await store.signIn(with: AppConnectionConfig())
        await store.openMyProfile()
        let avatarHydrated = expectation(description: "avatar URL resolved before thumbnail fetch")
        Task { @MainActor in
            while store.inspectedProfile?.avatarMxcUri != "mxc://alkem.io/loc-1" {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            avatarHydrated.fulfill()
        }
        await fulfillment(of: [avatarHydrated], timeout: 1.0)

        // Start thumbnail download after avatar URL resolves, stalling it on `mediaGate`.
        let thumbTask = Task { @MainActor in
            await store.resolveMediaURL(mxcUri: "mxc://alkem.io/loc-1", thumbWidth: 64, thumbHeight: 64)
        }
        let mediaEntered = expectation(description: "thumbnail download entered gate")
        Task { @MainActor in
            await mediaGate.waitUntilEntered()
            mediaEntered.fulfill()
        }
        await fulfillment(of: [mediaEntered], timeout: 1.0)

        // Sign out and switch server while thumbnail download was gated: `shutdown()` cancels
        // the download and `retireCurrentClient()` waits for `thumbTask` to drop `firstClientRef`!
        await store.signOut()
        let altConfig = AppConnectionConfig(
            homeserverURL: "https://alt-profile.alkem.io",
            graphqlURL: "https://alt-profile.alkem.io/graphql",
            serverName: "alt-profile.alkem.io",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        await store.signIn(with: altConfig)
        _ = await thumbTask.value
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(factoryCalls, 2)
    }

    func testServerSwitchRetryStillDrainsOperationsAfterTimeout() async throws {
        var factoryCalls = 0
        weak var firstClientRef: MockAlkemioClient?
        let mediaGate = AsyncGate()
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-retire-retry-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            retireTimeoutMs: 50,
            clientFactory: { _, _ in
                factoryCalls += 1
                if factoryCalls == 1 {
                    let c = MockAlkemioClient()
                    c.mediaFetchGate = mediaGate
                    c.releaseMediaGateOnShutdown = false
                    firstClientRef = c
                    return c
                }
                XCTAssertNil(firstClientRef)
                return MockAlkemioClient()
            }
        )

        let initialConfig = AppConnectionConfig()
        await store.signIn(with: initialConfig)
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(factoryCalls, 1)

        // Start a media fetch that does not unwind when `shutdown()` runs.
        let thumbTask = Task { @MainActor in
            await store.resolveMediaURL(mxcUri: "mxc://alkem.io/stuck", thumbWidth: 64, thumbHeight: 64)
        }
        let mediaEntered = expectation(description: "stuck media fetch entered gate")
        Task { @MainActor in
            await mediaGate.waitUntilEntered()
            mediaEntered.fulfill()
        }
        await fulfillment(of: [mediaEntered], timeout: 1.0)

        await store.signOut()
        let altConfig = AppConnectionConfig(
            homeserverURL: "https://alt-retry.alkem.io",
            graphqlURL: "https://alt-retry.alkem.io/graphql",
            serverName: "alt-retry.alkem.io",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )

        // First server-switch attempt shuts down and clears `client`, then times out waiting for
        // `activeProfileOperations` to drain — replacement factory MUST NOT run!
        await store.signIn(with: altConfig)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertNotNil(firstClientRef)

        // Second server-switch attempt (now with `client == nil`) MUST STILL block on the drain
        // and refuse to invoke `clientFactory` while the stuck operation still holds `firstClientRef`!
        await store.signIn(with: altConfig)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertNotNil(firstClientRef)

        // Same-server retry (where `switchedServer == false`, `client == nil`) MUST ALSO drain!
        await store.signIn(with: initialConfig)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertEqual(factoryCalls, 1)
        XCTAssertNotNil(firstClientRef)

        // Once the stuck task unwinds and releases `firstClientRef`, the retry succeeds cleanly.
        await mediaGate.release()
        _ = await thumbTask.value
        await store.signIn(with: altConfig)
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertEqual(factoryCalls, 2)
    }

    func testComposerKeyActionMatrixAndSendKeyBehaviorPersistence() throws {
        // Return & Numpad Enter detection
        XCTAssertTrue(ComposerKeyAction.isReturnOrEnterKey(keyCode: 36, charactersIgnoringModifiers: "\r"))
        XCTAssertTrue(ComposerKeyAction.isReturnOrEnterKey(keyCode: 76, charactersIgnoringModifiers: "\u{0003}"))
        XCTAssertTrue(ComposerKeyAction.isReturnOrEnterKey(keyCode: 0, charactersIgnoringModifiers: "\n"))
        XCTAssertFalse(ComposerKeyAction.isReturnOrEnterKey(keyCode: 0, charactersIgnoringModifiers: "a"))

        // Mode 1: Send with Enter (Shift+Enter inserts newline, never sends)
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [], hasMarkedText: false, behavior: .enter),
            .send
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.shift], hasMarkedText: false, behavior: .enter),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.option], hasMarkedText: false, behavior: .enter),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.control], hasMarkedText: false, behavior: .enter),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.command], hasMarkedText: false, behavior: .enter),
            .passThrough
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.shift, .command], hasMarkedText: false, behavior: .enter),
            .insertNewline
        )

        // Mode 2: Send with Cmd+Enter on macOS (plain Enter & Shift+Enter insert newline)
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.command], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: true),
            .send
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: true),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.shift], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: true),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.shift, .command], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: true),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.option], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: true),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.control], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: true),
            .insertNewline
        )

        // Mode 2 on non-Apple platforms (Ctrl+Enter sends; plain Enter & Shift+Enter insert newline)
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.control], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: false),
            .send
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: false),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.shift], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: false),
            .insertNewline
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.command], hasMarkedText: false, behavior: .commandOrControlEnter, useCommandModifier: false),
            .passThrough
        )

        // Active IME composition (`hasMarkedText == true`) and non-Return keys NEVER intercept
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [], hasMarkedText: true, behavior: .enter),
            .passThrough
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: [.command], hasMarkedText: true, behavior: .commandOrControlEnter),
            .passThrough
        )
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: false, modifiers: [], hasMarkedText: false, behavior: .enter),
            .passThrough
        )

        #if os(macOS)
        // Non-semantic flags (Caps Lock, Numeric Pad, Function) must not break Enter / Cmd+Enter
        let capsAndNumpad = ComposerKeyModifiers(nsEventFlags: [.capsLock, .numericPad, .function])
        XCTAssertTrue(capsAndNumpad.isEmpty)
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: capsAndNumpad, hasMarkedText: false, behavior: .enter),
            .send
        )
        let cmdCapsNumpad = ComposerKeyModifiers(nsEventFlags: [.command, .capsLock, .numericPad])
        XCTAssertEqual(cmdCapsNumpad, [.command])
        XCTAssertEqual(
            ComposerKeyAction.resolve(isReturnOrEnterKey: true, modifiers: cmdCapsNumpad, hasMarkedText: false, behavior: .commandOrControlEnter),
            .send
        )
        #endif

        // Store preference persistence hook + Codable round-trip
        var persisted: [SendKeyBehavior] = []
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-sendkey-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            sendKeyBehavior: .enter,
            clientFactory: { _, _ in MockAlkemioClient() }
        )
        store.onSendKeyBehaviorChanged = { persisted.append($0) }
        XCTAssertEqual(store.sendKeyBehavior, .enter)
        store.setSendKeyBehavior(.enter) // idempotent no-op
        XCTAssertTrue(persisted.isEmpty)
        store.setSendKeyBehavior(.commandOrControlEnter)
        XCTAssertEqual(store.sendKeyBehavior, .commandOrControlEnter)
        XCTAssertEqual(persisted, [.commandOrControlEnter])
        let encoded = try JSONEncoder().encode(store.sendKeyBehavior)
        let decoded = try JSONDecoder().decode(SendKeyBehavior.self, from: encoded)
        XCTAssertEqual(decoded, .commandOrControlEnter)
    }

    func testOfficialAlkemioBrandAssetsLoadFromBundle() {
        for name in [
            AlkemioBrand.appIconResourceName,
            AlkemioBrand.lightWordmarkResourceName,
            AlkemioBrand.darkWordmarkResourceName,
        ] {
            XCTAssertNotNil(
                AlkemioBrand.pngResourceURL(named: name),
                "Missing bundled Alkemio brand PNG resource: \(name)"
            )
            XCTAssertNotNil(
                AlkemioBrand.loadImage(named: name),
                "Failed to decode Alkemio brand PNG image: \(name)"
            )
        }
    }

    func testThreadDraftsAreScopedToRoomAndThreadRoot() async {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!room-b:alkem.io",
                kind: .group,
                title: "Room B",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-thread-drafts-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // Type draft in thread A
        store.openThread(rootMessageId: "root-a")
        store.onThreadComposerTextChanged("Draft for thread A")
        XCTAssertEqual(store.threadComposerText, "Draft for thread A")

        // Switch to thread B: composer MUST clear so pressing send never leaks thread A's draft!
        store.openThread(rootMessageId: "root-b")
        XCTAssertEqual(store.threadComposerText, "")
        await store.sendThreadReply()
        XCTAssertTrue(mockClient.sentMessages.isEmpty)

        // Type draft in thread B and send it to thread B
        store.onThreadComposerTextChanged("Reply for thread B")
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMessages.count, 1)
        XCTAssertEqual(mockClient.sentMessages[0].roomId, "room-a")
        XCTAssertEqual(mockClient.sentMessages[0].threadRoot, "root-b")
        XCTAssertEqual(mockClient.sentMessages[0].plain, "Reply for thread B")
        XCTAssertEqual(store.threadComposerText, "")

        // Switch back to thread A: draft A is preserved intact!
        store.openThread(rootMessageId: "root-a")
        XCTAssertEqual(store.threadComposerText, "Draft for thread A")

        // Switch to room B and open a thread with the same root id: isolated per room!
        store.selectRoom("room-b")
        XCTAssertEqual(store.threadComposerText, "")
        store.openThread(rootMessageId: "root-a")
        XCTAssertEqual(store.threadComposerText, "")

        // Switch back to room A + thread A: draft A is still intact until sign-out!
        store.selectRoom("room-a")
        store.openThread(rootMessageId: "root-a")
        XCTAssertEqual(store.threadComposerText, "Draft for thread A")

        // Failed send MUST NOT overwrite a newer draft typed while the send was in flight,
        // even if the user switched away from the thread before the send failed!
        let sendGate = AsyncGate()
        mockClient.sendGate = sendGate
        mockClient.sendError = FfiError.Network(message: "offline")
        let failedSend = Task { @MainActor in
            await store.sendThreadReply()
        }
        let enteredSend = expectation(description: "thread send entered gate")
        Task { @MainActor in
            await sendGate.waitUntilEntered()
            enteredSend.fulfill()
        }
        await fulfillment(of: [enteredSend], timeout: 1.0)
        store.onThreadComposerTextChanged("Newer draft B")
        store.openThread(rootMessageId: "root-b")
        await sendGate.release()
        await failedSend.value
        mockClient.sendGate = nil
        mockClient.sendError = nil
        store.openThread(rootMessageId: "root-a")
        XCTAssertEqual(store.threadComposerText, "Newer draft B")

        await store.signOut()
        XCTAssertEqual(store.threadComposerText, "")
    }

    func testHydrateRoomHistoryFiltersThreadRepliesFromMainTimeline() async {
        let mockClient = MockAlkemioClient()
        let room = FfiRoomSummary(
            id: "room-hist",
            matrixRoomId: "!room-hist:alkem.io",
            kind: .group,
            title: "History Room",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        mockClient.rooms = [room]
        let rootItem = FfiTimelineItem(
            id: "root-1",
            matrixEventId: "$root-1",
            roomId: "room-hist",
            senderId: "actor-1",
            senderName: "Alice",
            timestampMs: 1000,
            bodyPlain: "Root message",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 1,
            reactions: [],
            sendState: .sent
        )
        let threadReplyItem = FfiTimelineItem(
            id: "reply-1",
            matrixEventId: "$reply-1",
            roomId: "room-hist",
            senderId: "actor-1",
            senderName: "Alice",
            timestampMs: 2000,
            bodyPlain: "",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: true,
            isEdited: false,
            replyToId: nil,
            threadRootId: "root-1",
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-hist"] = [rootItem]
        mockClient.historyPages["room-hist"] = [
            nil: FfiTimelinePage(
                items: [rootItem, threadReplyItem],
                nextBatch: nil
            )
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-hist-filter-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-hist")
        await store.hydrateRoomHistory(roomId: "room-hist", paginateOlder: false)

        XCTAssertEqual(store.timeline.map(\.id), ["root-1"])
        await store.signOut()
    }

    func testEmojiCatalogLoadsFullUnicodeSetAndShortcodeAutocomplete() {
        let catalog = EmojiCatalog.shared
        XCTAssertGreaterThan(catalog.all.count, 1_800, "full Unicode CLDR catalog must load")
        for category in EmojiCategory.catalogCategories {
            XCTAssertFalse(
                (catalog.byCategory[category] ?? []).isEmpty,
                "category \(category.rawValue) must not be empty"
            )
        }

        let fireResults = catalog.search(query: "fire")
        XCTAssertTrue(fireResults.contains(where: { $0.emoji == "🔥" }))
        let thumbsResults = catalog.search(query: "thumbsup")
        XCTAssertEqual(thumbsResults.first?.emoji, "👍")

        // Shortcode detection ignores URLs (`https://`) and 1-char prefixes, matches `:fir`.
        XCTAssertNil(EmojiCatalog.trailingShortcodeQuery(in: "Visit https://alkem.io"))
        XCTAssertNil(EmojiCatalog.trailingShortcodeQuery(in: "Hi :a"))
        let match = EmojiCatalog.trailingShortcodeQuery(in: "Ship it :roc")
        XCTAssertEqual(match?.query, "roc")
        if let match {
            let replaced = EmojiCatalog.applyingShortcode("🚀", to: "Ship it :roc", query: match)
            XCTAssertEqual(replaced, "Ship it 🚀 ")
        }
    }

    func testTelegramComposerTransformationsAndShortcuts() {
        // Wrap & toggle-unwrap for all Telegram inline styles
        let bold = ComposerFormatting.transform(selectedText: "hello", transform: .bold)
        XCTAssertEqual(bold.replacement, "**hello**")
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: bold.replacement, transform: .bold).replacement,
            "hello"
        )

        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: "ital", transform: .italic).replacement,
            "*ital*"
        )
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: "under", transform: .underline).replacement,
            "<u>under</u>"
        )
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: "gone", transform: .strikethrough).replacement,
            "~~gone~~"
        )
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: "cmd", transform: .monospace).replacement,
            "`cmd`"
        )
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: "secret", transform: .spoiler).replacement,
            "||secret||"
        )
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: "let x = 1", transform: .codeBlock).replacement,
            "```\nlet x = 1\n```"
        )

        // Multi-line quote and toggle-unquote
        let quoted = ComposerFormatting.transform(selectedText: "line 1\nline 2", transform: .quote)
        XCTAssertEqual(quoted.replacement, "> line 1\n> line 2")
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: quoted.replacement, transform: .quote).replacement,
            "line 1\nline 2"
        )

        // Link creation & Clear Formatting
        XCTAssertEqual(
            ComposerFormatting.transform(
                selectedText: "Alkemio",
                transform: .link(url: "https://alkem.io")
            ).replacement,
            "[Alkemio](https://alkem.io)"
        )
        let mixed = "> **Bold** *ital* <u>under</u> ~~old~~ ||secret|| `code` [docs](https://alkem.io)"
        XCTAssertEqual(
            ComposerFormatting.transform(selectedText: mixed, transform: .clearFormatting).replacement,
            "Bold ital under old secret code docs"
        )

        // Shortcuts match Telegram set without colliding with ⌘K Quick Switcher
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "b", modifiers: .command),
            .bold
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "i", modifiers: .command),
            .italic
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "u", modifiers: .command),
            .underline
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "x", modifiers: [.command, .shift]),
            .strikethrough
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "m", modifiers: [.command, .shift]),
            .monospace
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "c", modifiers: [.command, .option]),
            .codeBlock
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "q", modifiers: [.command, .shift]),
            .quote
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "p", modifiers: [.command, .shift]),
            .spoiler
        )
        XCTAssertEqual(
            ComposerFormatting.shortcutTransform(charactersIgnoringModifiers: "\\", modifiers: .command),
            .clearFormatting
        )
        XCTAssertTrue(
            ComposerFormatting.isAddLinkShortcut(charactersIgnoringModifiers: "k", modifiers: [.command, .shift])
        )
        XCTAssertFalse(
            ComposerFormatting.isAddLinkShortcut(charactersIgnoringModifiers: "k", modifiers: .command),
            "⌘K must stay reserved for Quick Switcher"
        )
    }

    func testStagedClipboardAttachmentCaptionSendAndCleanup() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .direct,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!room-b:alkem.io",
                kind: .group,
                title: "Room B",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-staged-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let clipImg = tempDir.appendingPathComponent("clip.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: clipImg)
        let userFile = tempDir.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: userFile)

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-staged-store-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // Stage a non-temp file and remove it -> original user file MUST remain on disk!
        store.stageAttachments(urls: [userFile], isClipboardTemp: false)
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertTrue(store.canSubmitComposer)
        store.removeStagedAttachment(id: store.currentStagedAttachments[0].id)
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: userFile.path))

        // Stage a pasted clipboard image in room A, verify room B isolation, then send with caption!
        store.stageAttachments(urls: [clipImg], isClipboardTemp: true)
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertTrue(store.currentStagedAttachments[0].isImage)

        store.selectRoom("room-b")
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)

        store.selectRoom("room-a")
        store.onComposerTextChanged("Screenshot caption")
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].roomUuid, "room-a")
        XCTAssertEqual(mockClient.sentMediaRequests[0].filename, "clip.png")
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "Screenshot caption")
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)
        XCTAssertEqual(store.composerText, "")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: clipImg.path),
            "temporary clipboard PNG must be cleaned up after Rust stages it"
        )
        await store.signOut()
    }

    func testExplicitPastedOwnershipAtomicSaveAsThreadStagingSpoilerPreviewReactionToggleAndCrossRoomCaptionPreservation() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!room-b:alkem.io",
                kind: .group,
                title: "Room B",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-review-fixes-\(UUID().uuidString)", isDirectory: true)
        // Deliberately name a user folder `alkemio-clipboard` to prove Finding #1 no longer uses path heuristics!
        let userDirNamedClipboard = tempRoot.appendingPathComponent("alkemio-clipboard", isDirectory: true)
        try FileManager.default.createDirectory(at: userDirNamedClipboard, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let userOwnedFile = userDirNamedClipboard.appendingPathComponent("precious.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x01]).write(to: userOwnedFile)

        let pickedFile = tempRoot.appendingPathComponent("report.pdf")
        try Data("%PDF-1.7".utf8).write(to: pickedFile)

        let threadClipFile = tempRoot.appendingPathComponent("thread-shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x02]).write(to: threadClipFile)

        // Finding #2: Atomic Save As preserves existing destination if source is missing, and atomically replaces when source exists.
        let existingDest = tempRoot.appendingPathComponent("existing.png")
        try Data("ORIGINAL-CONTENT".utf8).write(to: existingDest)
        let missingSource = tempRoot.appendingPathComponent("evicted-from-lru.png")
        XCTAssertThrowsError(try MediaLightboxView.saveImageAtomically(from: missingSource, to: existingDest))
        XCTAssertEqual(
            try Data(contentsOf: existingDest),
            Data("ORIGINAL-CONTENT".utf8),
            "failed Save As must NEVER delete an existing destination file"
        )
        try MediaLightboxView.saveImageAtomically(from: userOwnedFile, to: existingDest)
        XCTAssertEqual(try Data(contentsOf: existingDest), Data([0x89, 0x50, 0x4E, 0x47, 0x01]))

        // Finding #4: Swift reply/search preview helper masks `.spoiler` spans.
        let spoilerItem = FfiTimelineItem(
            id: "msg-spoiler",
            matrixEventId: "$msg-spoiler:alkem.io",
            roomId: "room-a",
            senderId: "actor-1",
            senderName: "Alice",
            timestampMs: 1000,
            bodyPlain: "Heads up: secret ending!",
            bodyHtml: "<p>Heads up: <span data-mx-spoiler>secret ending</span>!</p>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Heads up: "),
                    .spoiler(text: "secret ending"),
                    .text(text: "!"),
                ])
            ],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [
                FfiReactionGroup(key: "👍", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: [])
            ],
            sendState: .sent
        )
        XCTAssertEqual(spoilerItem.maskedPreviewText, "Heads up: ████!")

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-review-store-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // Finding #1: Finder file inside `/alkemio-clipboard/` staged with `isTemporary: false` is NEVER deleted!
        store.stagePastedAttachments([PastedAttachment(url: userOwnedFile, isTemporary: false)])
        await store.submitComposerMessage()
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: userOwnedFile.path),
            "user Finder file inside a folder named alkemio-clipboard must NEVER be deleted"
        )

        // Finding #3: File picker stages a clean copy with original filename and sends with caption!
        store.stagePickedFile(url: pickedFile, targetRoomId: "room-a", expectedSessionEpoch: store.sessionEpoch)
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertEqual(store.currentStagedAttachments[0].filename, "report.pdf")
        store.onComposerTextChanged("Quarterly report attached")
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.last?.filename, "report.pdf")
        XCTAssertEqual(mockClient.sentMediaRequests.last?.captionPlain, "Quarterly report attached")
        XCTAssertTrue(FileManager.default.fileExists(atPath: pickedFile.path))

        // Finding #3: Thread composer stages pasted attachments and sends with caption + threadRootUuid!
        store.openThread(rootMessageId: "root-1")
        store.stagePastedAttachments(
            [PastedAttachment(url: threadClipFile, isTemporary: true)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1").count, 1)
        XCTAssertTrue(store.canSubmitThreadComposer(rootId: "root-1"))
        store.onThreadComposerTextChanged("Thread screenshot caption")
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMediaRequests.last?.threadRootUuid, "root-1")
        XCTAssertEqual(mockClient.sentMediaRequests.last?.captionPlain, "Thread screenshot caption")
        XCTAssertTrue(store.currentThreadStagedAttachments(rootId: "root-1").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: threadClipFile.path))

        // Finding #6: `toggleReaction` delegates authoritatively to `client.toggleReaction` even when
        // `reactedByMe == false` and `myReactionEventId == nil` (server-go aggregate shape).
        await store.toggleReaction(on: spoilerItem, emoji: "👍")
        XCTAssertEqual(mockClient.toggledReactions.count, 1)
        XCTAssertEqual(mockClient.toggledReactions[0].roomId, "room-a")
        XCTAssertEqual(mockClient.toggledReactions[0].targetId, "msg-spoiler")
        XCTAssertEqual(mockClient.toggledReactions[0].emoji, "👍")

        // Finding #7: Failed first attachment send preserves caption across room switch!
        let gate = AsyncGate()
        mockClient.sendMediaGate = gate
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.stagePastedAttachments([PastedAttachment(url: userOwnedFile, isTemporary: false)])
        store.onComposerTextChanged("Do not lose this caption!")
        let sendTask = Task { await store.submitComposerMessage() }
        await gate.waitUntilEntered()
        // Switch away to room-b while the attachment send is still in flight!
        store.selectRoom("room-b")
        XCTAssertEqual(store.composerText, "")
        await gate.release()
        await sendTask.value

        // Room B stays untouched, while Room A durably preserved BOTH staged attachment AND caption!
        XCTAssertEqual(store.composerText, "")
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "Do not lose this caption!")
        store.selectRoom("room-a")
        XCTAssertEqual(store.composerText, "Do not lose this caption!")
        XCTAssertEqual(store.currentStagedAttachments.count, 1)

        await store.signOut()
    }

    func testThreadAttachmentDoesNotInheritOrClearMainComposerReplyMode() async throws {
        let mockClient = MockAlkemioClient()
        let room = FfiRoomSummary(
            id: "room-a",
            matrixRoomId: "!room-a:alkem.io",
            kind: .group,
            title: "Room A",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        let replyTarget = FfiTimelineItem(
            id: "msg-main-reply",
            matrixEventId: "$evt-main-reply",
            roomId: "room-a",
            senderId: "actor-2",
            senderName: "Bob",
            timestampMs: 1_700_000_000_000,
            bodyPlain: "Main timeline message",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Main timeline message")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.rooms = [room]
        mockClient.timelines["room-a"] = [replyTarget]

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("thread-att-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-thread-reply-iso-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // Put the MAIN composer into `.reply(target: replyTarget)`
        store.beginReply(to: replyTarget)
        XCTAssertEqual(store.composerMode, .reply(target: replyTarget))

        // Now send a staged attachment inside a thread in the inspector
        store.openThread(rootMessageId: "root-1")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempFile, isTemporary: false)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )
        store.onThreadComposerTextChanged("Thread file caption")
        await store.sendThreadReply()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].threadRootUuid, "root-1")
        XCTAssertNil(
            mockClient.sentMediaRequests[0].replyToUuid,
            "thread attachment must never inherit main composer reply target"
        )
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "Thread file caption")
        XCTAssertEqual(
            store.composerMode,
            .reply(target: replyTarget),
            "sending a thread attachment must not clear main composer reply mode"
        )

        await store.signOut()
    }

    func testFailedAttachmentSendWithNewerDraftPreservesOriginalCaptionOnRetry() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let tempFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("retry-cap-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: tempFile)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-retry-cap-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // 1. Start sending a REPLY with attachment + original caption while gated & configured to fail
        let replyTarget = FfiTimelineItem(
            id: "msg-1",
            matrixEventId: "$evt-1",
            roomId: "room-a",
            senderId: "actor-2",
            senderName: "Bob",
            timestampMs: 1_700_000_000_000,
            bodyPlain: "Original message",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Original message")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: "thread-root-9",
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let gate = AsyncGate()
        mockClient.sendMediaGate = gate
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.beginReply(to: replyTarget)
        store.stagePastedAttachments([PastedAttachment(url: tempFile, isTemporary: false)])
        store.onComposerTextChanged("Original photo caption")
        let failedSend = Task { await store.submitComposerMessage() }
        await gate.waitUntilEntered()

        // 2. User types a brand-new draft while the attachment send is still in flight
        store.onComposerTextChanged("Brand new message draft")
        await gate.release()
        await failedSend.value

        // Newer draft must remain intact, and the requeued attachment must carry original caption + reply/thread context
        XCTAssertEqual(store.composerText, "Brand new message draft")
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertEqual(store.currentStagedAttachments[0].preservedCaption, "Original photo caption")
        XCTAssertEqual(store.currentStagedAttachments[0].preservedReplyToId, "msg-1")
        XCTAssertEqual(store.currentStagedAttachments[0].preservedThreadRootId, "thread-root-9")

        // 3. Retry send: must send attachment with original caption + replyToUuid + threadRootUuid
        //    WITHOUT consuming/clobbering newer draft or cancelling its pending SQLite draft save!
        mockClient.sendMediaGate = nil
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "Original photo caption")
        XCTAssertEqual(mockClient.sentMediaRequests[0].replyToUuid, "msg-1")
        XCTAssertEqual(mockClient.sentMediaRequests[0].threadRootUuid, "thread-root-9")
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)
        XCTAssertEqual(
            store.composerText,
            "Brand new message draft",
            "retrying preserved-caption attachment must leave the user's newer draft untouched"
        )
        // Wait for the debounced draft save (250ms) to confirm retry did NOT cancel it!
        let draftSaved = expectation(description: "newer draft persisted to SQLite")
        Task { @MainActor in
            while mockClient.savedDrafts["room-a"] != "Brand new message draft" {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            draftSaved.fulfill()
        }
        await fulfillment(of: [draftSaved], timeout: 1.0)
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "Brand new message draft")

        // 4. Same check for thread composer!
        let threadGate = AsyncGate()
        mockClient.sendMediaGate = threadGate
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.openThread(rootMessageId: "root-1")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempFile, isTemporary: false)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )
        store.onThreadComposerTextChanged("Original thread caption")
        let failedThreadSend = Task { await store.sendThreadReply() }
        await threadGate.waitUntilEntered()
        store.onThreadComposerTextChanged("Newer thread draft")
        await threadGate.release()
        await failedThreadSend.value

        XCTAssertEqual(store.threadComposerText, "Newer thread draft")
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1").count, 1)
        XCTAssertEqual(
            store.currentThreadStagedAttachments(rootId: "root-1")[0].preservedCaption,
            "Original thread caption"
        )

        mockClient.sendMediaGate = nil
        mockClient.sendMediaError = nil
        await store.sendThreadReply()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 2)
        XCTAssertEqual(mockClient.sentMediaRequests[1].threadRootUuid, "root-1")
        XCTAssertEqual(mockClient.sentMediaRequests[1].captionPlain, "Original thread caption")
        XCTAssertTrue(store.currentThreadStagedAttachments(rootId: "root-1").isEmpty)
        XCTAssertEqual(store.threadComposerText, "Newer thread draft")

        await store.signOut()
    }

    func testRetryingFailedAttachmentDoesNotSweepNewlyStagedDraftAttachment() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let oldFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("old-retry-\(UUID().uuidString).png")
        let newFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("new-draft-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x01]).write(to: oldFile)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x02]).write(to: newFile)
        defer {
            try? FileManager.default.removeItem(at: oldFile)
            try? FileManager.default.removeItem(at: newFile)
        }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-batch-sep-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        let replyTarget = FfiTimelineItem(
            id: "msg-orig",
            matrixEventId: "$evt-orig",
            roomId: "room-a",
            senderId: "actor-2",
            senderName: "Bob",
            timestampMs: 1_700_000_000_000,
            bodyPlain: "Original message",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Original message")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )

        // 1. Send reply + oldFile + caption while gated & failing
        let gate = AsyncGate()
        mockClient.sendMediaGate = gate
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.beginReply(to: replyTarget)
        store.stagePastedAttachments([PastedAttachment(url: oldFile, isTemporary: false)])
        store.onComposerTextChanged("Old caption")
        let failedTask = Task { await store.submitComposerMessage() }
        await gate.waitUntilEntered()

        // 2. While send is in flight, user types a new draft AND stages a new file for the new draft!
        store.onComposerTextChanged("New draft caption")
        store.stagePastedAttachments([PastedAttachment(url: newFile, isTemporary: false)])
        await gate.release()
        await failedTask.value

        XCTAssertEqual(store.currentStagedAttachments.count, 2)
        XCTAssertEqual(store.currentStagedAttachments[0].fileURL, oldFile)
        XCTAssertTrue(store.currentStagedAttachments[0].hasPreservedSendContext)
        XCTAssertEqual(store.currentStagedAttachments[1].fileURL, newFile)
        XCTAssertFalse(store.currentStagedAttachments[1].hasPreservedSendContext)

        // 3. First submit retries ONLY oldFile (with Old caption + msg-orig), leaving newFile & New draft intact!
        mockClient.sendMediaGate = nil
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].localPath, oldFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "Old caption")
        XCTAssertEqual(mockClient.sentMediaRequests[0].replyToUuid, "msg-orig")
        XCTAssertEqual(store.composerText, "New draft caption")
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertEqual(store.currentStagedAttachments[0].fileURL, newFile)

        // 4. Second submit sends newFile with "New draft caption" (no reply target)!
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 2)
        XCTAssertEqual(mockClient.sentMediaRequests[1].localPath, newFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[1].captionPlain, "New draft caption")
        XCTAssertNil(mockClient.sentMediaRequests[1].replyToUuid)
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)
        XCTAssertEqual(store.composerText, "")

        await store.signOut()
    }

    func testPlainAttachmentFailureMarksRetryIndependentlyOfTextRevisions() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let firstFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("plain-first-\(UUID().uuidString).png")
        let secondFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("plain-second-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x11]).write(to: firstFile)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x22]).write(to: secondFile)
        defer {
            try? FileManager.default.removeItem(at: firstFile)
            try? FileManager.default.removeItem(at: secondFile)
        }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-plain-retry-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // 1. Main composer: plain attachment (no text) fails while user stages a second file without typing
        let mainGate = AsyncGate()
        mockClient.sendMediaGate = mainGate
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.stagePastedAttachments([PastedAttachment(url: firstFile, isTemporary: false)])
        let mainTask = Task { await store.submitComposerMessage() }
        await mainGate.waitUntilEntered()
        store.stagePastedAttachments([PastedAttachment(url: secondFile, isTemporary: false)])
        await mainGate.release()
        await mainTask.value

        XCTAssertEqual(store.currentStagedAttachments.count, 2)
        XCTAssertTrue(store.currentStagedAttachments[0].isFailedRetry)
        XCTAssertFalse(store.currentStagedAttachments[1].isFailedRetry)

        mockClient.sendMediaGate = nil
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].localPath, firstFile.path)
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertEqual(store.currentStagedAttachments[0].fileURL, secondFile)

        // 2. Thread composer: same plain-attachment failure without text edits
        let threadGate = AsyncGate()
        mockClient.sendMediaGate = threadGate
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.openThread(rootMessageId: "root-1")
        store.stagePastedAttachments(
            [PastedAttachment(url: firstFile, isTemporary: false)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )
        let threadTask = Task { await store.sendThreadReply() }
        await threadGate.waitUntilEntered()
        store.stagePastedAttachments(
            [PastedAttachment(url: secondFile, isTemporary: false)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )
        await threadGate.release()
        await threadTask.value

        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1").count, 2)
        XCTAssertTrue(store.currentThreadStagedAttachments(rootId: "root-1")[0].isFailedRetry)
        XCTAssertFalse(store.currentThreadStagedAttachments(rootId: "root-1")[1].isFailedRetry)

        mockClient.sendMediaGate = nil
        mockClient.sendMediaError = nil
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 2)
        XCTAssertEqual(mockClient.sentMediaRequests[1].localPath, firstFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[1].threadRootUuid, "root-1")
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1").count, 1)
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1")[0].fileURL, secondFile)

        await store.signOut()
    }

    func testRestoredCaptionFailureStaysIsolatedFromSubsequentNewDraftAndStagedFile() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let firstFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("restored-first-\(UUID().uuidString).png")
        let secondFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("restored-second-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x31]).write(to: firstFile)
        try Data([0x89, 0x50, 0x4E, 0x47, 0x32]).write(to: secondFile)
        defer {
            try? FileManager.default.removeItem(at: firstFile)
            try? FileManager.default.removeItem(at: secondFile)
        }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-restored-iso-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // 1. Main composer: captioned send fails while composer is untouched -> caption restored,
        //    AND failed attachment STILL carries `isFailedRetry: true` + `preservedCaption`.
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.stagePastedAttachments([PastedAttachment(url: firstFile, isTemporary: false)])
        store.onComposerTextChanged("First caption")
        await store.submitComposerMessage()

        XCTAssertEqual(store.composerText, "First caption")
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertTrue(store.currentStagedAttachments[0].isFailedRetry)
        XCTAssertEqual(store.currentStagedAttachments[0].preservedCaption, "First caption")

        // User now starts a new draft AND stages a second file AFTER the failure
        store.onComposerTextChanged("Second draft")
        store.stagePastedAttachments([PastedAttachment(url: secondFile, isTemporary: false)])
        XCTAssertEqual(store.currentStagedAttachments.count, 2)
        XCTAssertTrue(store.currentStagedAttachments[0].isFailedRetry)
        XCTAssertFalse(store.currentStagedAttachments[1].isFailedRetry)

        // Retry sends ONLY firstFile with "First caption", leaving "Second draft" & secondFile intact!
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].localPath, firstFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "First caption")
        XCTAssertEqual(store.composerText, "Second draft")
        XCTAssertEqual(store.currentStagedAttachments.count, 1)
        XCTAssertEqual(store.currentStagedAttachments[0].fileURL, secondFile)

        // Next submit sends secondFile with "Second draft"
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 2)
        XCTAssertEqual(mockClient.sentMediaRequests[1].localPath, secondFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[1].captionPlain, "Second draft")
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)

        // 2. Thread composer: same sequence (captioned send fails untouched -> new draft + second file -> isolated retry)
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.openThread(rootMessageId: "root-1")
        store.stagePastedAttachments(
            [PastedAttachment(url: firstFile, isTemporary: false)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )
        store.onThreadComposerTextChanged("Thread first caption")
        await store.sendThreadReply()

        XCTAssertEqual(store.threadComposerText, "Thread first caption")
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1").count, 1)
        XCTAssertTrue(store.currentThreadStagedAttachments(rootId: "root-1")[0].isFailedRetry)

        store.onThreadComposerTextChanged("Thread second draft")
        store.stagePastedAttachments(
            [PastedAttachment(url: secondFile, isTemporary: false)],
            targetRoomId: "room-a",
            threadRootId: "root-1"
        )

        mockClient.sendMediaError = nil
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 3)
        XCTAssertEqual(mockClient.sentMediaRequests[2].localPath, firstFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[2].captionPlain, "Thread first caption")
        XCTAssertEqual(store.threadComposerText, "Thread second draft")
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1").count, 1)
        XCTAssertEqual(store.currentThreadStagedAttachments(rootId: "root-1")[0].fileURL, secondFile)

        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 4)
        XCTAssertEqual(mockClient.sentMediaRequests[3].localPath, secondFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[3].captionPlain, "Thread second draft")
        XCTAssertTrue(store.currentThreadStagedAttachments(rootId: "root-1").isEmpty)

        await store.signOut()
    }

    func testRetryingFailedAttachmentDoesNotEraseNewlyOpenedEdit() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let existingMsg = FfiTimelineItem(
            id: "msg-edit-1",
            matrixEventId: "$evt-edit-1",
            roomId: "room-a",
            senderId: "actor-1",
            senderName: "Alice",
            timestampMs: 1_700_000_000_000,
            bodyPlain: "Existing message to edit",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Existing message to edit")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-a"] = [existingMsg]

        let failedFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("edit-iso-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x44]).write(to: failedFile)
        defer { try? FileManager.default.removeItem(at: failedFile) }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-edit-iso-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-a")

        // 1. Captioned attachment send fails while composer is untouched (caption restored)
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        store.stagePastedAttachments([PastedAttachment(url: failedFile, isTemporary: false)])
        store.onComposerTextChanged("Original attachment caption")
        await store.submitComposerMessage()
        XCTAssertEqual(store.composerText, "Original attachment caption")
        XCTAssertEqual(store.currentStagedAttachments.count, 1)

        // 2. User opens an edit on an existing message
        store.beginEdit(item: existingMsg)
        XCTAssertEqual(store.composerMode, .edit(target: existingMsg))
        XCTAssertEqual(store.composerText, "Existing message to edit")

        // 3. Submit retries ONLY the failed attachment with its original preserved caption,
        //    leaving the active edit mode & text completely intact!
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].localPath, failedFile.path)
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "Original attachment caption")
        XCTAssertTrue(store.currentStagedAttachments.isEmpty)
        XCTAssertEqual(store.composerMode, .edit(target: existingMsg))
        XCTAssertEqual(store.composerText, "Existing message to edit")

        await store.signOut()
    }

    func testWPM2eUnreadDividerNonEagerMarkReadAndReadReceipts() async {
        let mockClient = MockAlkemioClient()
        let roomUnread = FfiRoomSummary(
            id: "room-unread",
            matrixRoomId: "!unread:alkem.io",
            kind: .direct,
            title: "Alice",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 2,
            highlightCount: 0,
            lastMessagePreview: "Third message",
            lastMessageTsMs: 3_000,
            typingActorIds: ["actor-alice", "actor-me"],
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil,
            fullyReadEventId: "evt-1",
            fullyReadUpToTsMs: 1_000,
            peerReadEventId: "evt-2",
            peerReadUpToTsMs: 2_000
        )
        let msg1 = FfiTimelineItem(
            id: "evt-1", matrixEventId: "$1", roomId: "room-unread",
            senderId: "actor-me", senderName: "Me", timestampMs: 1_000,
            bodyPlain: "First", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "First")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msg2 = FfiTimelineItem(
            id: "evt-2", matrixEventId: "$2", roomId: "room-unread",
            senderId: "actor-me", senderName: "Me", timestampMs: 2_000,
            bodyPlain: "Second", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Second")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msg3 = FfiTimelineItem(
            id: "evt-3", matrixEventId: "$3", roomId: "room-unread",
            senderId: "actor-me", senderName: "Me", timestampMs: 3_000,
            bodyPlain: "Third", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Third")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let peerMsg = FfiTimelineItem(
            id: "evt-4", matrixEventId: "$4", roomId: "room-unread",
            senderId: "actor-alice", senderName: "Alice", timestampMs: 1_500,
            bodyPlain: "Hi", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Hi")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        mockClient.rooms = [roomUnread]
        mockClient.timelines["room-unread"] = [msg1, msg2, msg3]

        // Pure divider placement tests
        XCTAssertEqual(
            MessengerStore.computeUnreadDividerEventId(
                unreadCount: 2, fullyReadEventId: "evt-1", timeline: [msg1, msg2, msg3]
            ),
            "evt-2"
        )
        // Fallback when fullyReadEventId is missing from timeline
        XCTAssertEqual(
            MessengerStore.computeUnreadDividerEventId(
                unreadCount: 2, fullyReadEventId: "evt-missing", timeline: [msg1, msg2, msg3]
            ),
            "evt-2"
        )
        // Zero unread => no divider
        XCTAssertNil(
            MessengerStore.computeUnreadDividerEventId(
                unreadCount: 0, fullyReadEventId: "evt-1", timeline: [msg1, msg2, msg3]
            )
        )

        // Read checkmark tests
        XCTAssertTrue(MessengerStore.isOutgoingMessageRead(item: msg1, room: roomUnread, myActorId: "actor-me"))
        XCTAssertTrue(MessengerStore.isOutgoingMessageRead(item: msg2, room: roomUnread, myActorId: "actor-me"))
        XCTAssertFalse(MessengerStore.isOutgoingMessageRead(item: msg3, room: roomUnread, myActorId: "actor-me"))
        XCTAssertFalse(MessengerStore.isOutgoingMessageRead(item: peerMsg, room: roomUnread, myActorId: "actor-me"))

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-m2e-unread-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())

        // Opening room with unread messages places divider and does NOT eagerly call markRead
        store.selectRoom("room-unread")
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-2")
        XCTAssertTrue(mockClient.markedReadCalls.isEmpty)

        // Reaching bottom / tapping scroll-to-bottom marks read & clears divider
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertEqual(mockClient.markedReadCalls.count, 1)
        XCTAssertEqual(mockClient.markedReadCalls.first?.eventId, "evt-3")

        // Typing indicator excludes self
        XCTAssertEqual(store.typingIndicatorText(for: roomUnread), "typing…")

        await store.signOut()
    }

    func testWPM2eMuteDockBadgeUrlPreviewSpoilerExclusionAndShortcuts() async {
        let mockClient = MockAlkemioClient()
        let unmutedRoom = FfiRoomSummary(
            id: "r1", matrixRoomId: "!r1:alkem.io", kind: .direct, title: "Alice",
            topic: nil, avatarMxc: nil, unreadCount: 3, highlightCount: 0,
            lastMessagePreview: "Hello", lastMessageTsMs: 1_000,
            isPinned: false, isMuted: false, isArchived: false, draftText: nil
        )
        let mutedRoom = FfiRoomSummary(
            id: "r2", matrixRoomId: "!r2:alkem.io", kind: .group, title: "Loud Group",
            topic: nil, avatarMxc: nil, unreadCount: 15, highlightCount: 0,
            lastMessagePreview: "Spam", lastMessageTsMs: 2_000,
            isPinned: false, isMuted: true, isArchived: false, draftText: nil
        )
        mockClient.rooms = [unmutedRoom, mutedRoom]
        mockClient.urlPreviewsByUrl["https://alkem.io"] = FfiUrlPreview(
            url: "https://alkem.io",
            canonicalUrl: "https://alkem.io/",
            siteName: "Alkemio",
            title: "Alkemio Platform",
            description: "Collaborative workspace",
            imageLocalPath: nil
        )

        var publishedBadges: [String?] = []
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-m2e-mute-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            linkPreviewsEnabled: true,
            clientFactory: { _, _ in mockClient }
        )
        store.onUnreadBadgeChanged = { publishedBadges.append($0) }
        await store.signIn(with: AppConnectionConfig())

        // Dock badge excludes muted rooms
        XCTAssertEqual(store.totalUnmutedUnreadCount, 3)
        XCTAssertEqual(store.dockBadgeLabel, "3")
        XCTAssertEqual(publishedBadges.last ?? nil, "3")

        // Muting r1 drops Dock badge to nil
        await store.setMuted(roomId: "r1", muted: true)
        XCTAssertEqual(mockClient.mutedCalls.count, 1)
        XCTAssertEqual(mockClient.mutedCalls[0].roomId, "r1")
        XCTAssertEqual(mockClient.mutedCalls[0].muted, true)
        XCTAssertEqual(store.totalUnmutedUnreadCount, 0)
        XCTAssertNil(store.dockBadgeLabel)
        XCTAssertEqual(MessengerStore.formatDockBadgeLabel(unreadCount: 120), "99+")

        // Spoiler URL extraction MUST NOT unfurl URLs inside .spoiler, .code, or redacted items
        let spoilerItem = FfiTimelineItem(
            id: "m-spoiler", matrixEventId: "$s", roomId: "r1",
            senderId: "actor-1", senderName: "Alice", timestampMs: 100,
            bodyPlain: "||https://secret.example||", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.spoiler(text: "https://secret.example")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        XCTAssertNil(spoilerItem.firstPreviewableURL)

        let normalLinkItem = FfiTimelineItem(
            id: "m-link", matrixEventId: "$l", roomId: "r1",
            senderId: "actor-1", senderName: "Alice", timestampMs: 200,
            bodyPlain: "Check https://alkem.io", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [
                .spoiler(text: "https://secret.example"),
                .text(text: " Check "),
                .link(label: "Alkemio", url: "https://alkem.io")
            ])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        XCTAssertEqual(normalLinkItem.firstPreviewableURL, "https://alkem.io")

        // Link preview toggle respected
        store.setLinkPreviewsEnabled(false)
        let disabledPreview = await store.urlPreview(for: "https://alkem.io")
        XCTAssertNil(disabledPreview)
        XCTAssertTrue(mockClient.fetchedPreviewUrls.isEmpty)

        store.setLinkPreviewsEnabled(true)
        let enabledPreview = await store.urlPreview(for: "https://alkem.io")
        XCTAssertEqual(enabledPreview?.title, "Alkemio Platform")
        XCTAssertEqual(mockClient.fetchedPreviewUrls, ["https://alkem.io"])

        // Up-arrow edit last own message & Esc cancel shortcuts
        XCTAssertEqual(
            ComposerShortcutAction.resolve(keyCode: 126, modifiers: [], hasMarkedText: false, isTextEmpty: true),
            .editLastMessage
        )
        XCTAssertEqual(
            ComposerShortcutAction.resolve(keyCode: 126, modifiers: [], hasMarkedText: false, isTextEmpty: false),
            .none
        )
        XCTAssertEqual(
            ComposerShortcutAction.resolve(keyCode: 53, modifiers: [], hasMarkedText: false, isTextEmpty: false),
            .cancelMode
        )

        mockClient.myProfileResult = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "user",
            kind: .user,
            handle: "me",
            displayName: "Me",
            tagline: nil,
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: nil,
            lastName: nil,
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: false)
        )
        await store.loadMyProfile()
        XCTAssertEqual(store.myActorId, "actor-me")
        let ownSent = FfiTimelineItem(
            id: "m-own", matrixEventId: "$o", roomId: "r1",
            senderId: "actor-me", senderName: "Me", timestampMs: 300,
            bodyPlain: "My last message", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "My last message")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let ownRedacted = FfiTimelineItem(
            id: "m-redacted", matrixEventId: "$r", roomId: "r1",
            senderId: "actor-me", senderName: "Me", timestampMs: 400,
            bodyPlain: "", bodyHtml: nil, richBlocks: [],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: true, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        mockClient.timelines["r1"] = [ownSent, ownRedacted]
        store.selectRoom("r1")

        XCTAssertTrue(store.beginEditLastOwnMessage())
        XCTAssertEqual(store.composerMode, .edit(target: ownSent))
        XCTAssertEqual(store.composerText, "My last message")

        XCTAssertTrue(store.handleEscapeKey())
        XCTAssertEqual(store.composerMode, .normal)
        XCTAssertEqual(store.composerText, "")
        XCTAssertFalse(store.handleEscapeKey())

        await store.signOut()
        XCTAssertEqual(store.totalUnmutedUnreadCount, 0)
        XCTAssertNil(store.dockBadgeLabel)
    }

    func testWPM2eReviewFixesMarkReadFailureNotificationIsolationAndPreviewRetry() async {
        let mockClient = MockAlkemioClient()
        let room = FfiRoomSummary(
            id: "room-fix",
            matrixRoomId: "!fix:alkem.io",
            kind: .direct,
            title: "Bob",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 1,
            highlightCount: 0,
            lastMessagePreview: "Unread msg",
            lastMessageTsMs: 2_000,
            typingActorIds: [],
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil,
            fullyReadEventId: "evt-1",
            fullyReadUpToTsMs: 1_000,
            peerReadEventId: nil,
            peerReadUpToTsMs: nil
        )
        let msg1 = FfiTimelineItem(
            id: "evt-1", matrixEventId: "$1", roomId: "room-fix",
            senderId: "actor-bob", senderName: "Bob", timestampMs: 1_000,
            bodyPlain: "Read", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Read")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msg2 = FfiTimelineItem(
            id: "evt-2", matrixEventId: "$2", roomId: "room-fix",
            senderId: "actor-bob", senderName: "Bob", timestampMs: 2_000,
            bodyPlain: "Unread", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Unread")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msg3 = FfiTimelineItem(
            id: "evt-3", matrixEventId: "$3", roomId: "room-fix",
            senderId: "actor-bob", senderName: "Bob", timestampMs: 3_000,
            bodyPlain: "Live tail", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Live tail")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        mockClient.rooms = [room]
        mockClient.timelines["room-fix"] = [msg1, msg2]

        var markedReadRoomCallbacks: [String] = []
        var clearAllNotificationsCount = 0
        var incomingNotifications: [IncomingMessageNotification] = []

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-m2e-fixes-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        store.onRoomMarkedRead = { markedReadRoomCallbacks.append($0) }
        store.onClearAllNotifications = { clearAllNotificationsCount += 1 }
        store.onIncomingUnreadNotification = { incomingNotifications.append($0) }

        await store.signIn(with: AppConnectionConfig())
        let firstAccountId = store.activeNotificationAccountId
        XCTAssertNotNil(firstAccountId)

        // Finding #3: Failed markRead preserves unread divider & does NOT clear notifications
        store.selectRoom("room-fix")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-2")
        mockClient.markReadError = FfiError.Network(message: "offline")
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-2")
        XCTAssertTrue(markedReadRoomCallbacks.isEmpty)

        // Once markRead succeeds, unread divider & delivered notifications clear
        mockClient.markReadError = nil
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertEqual(markedReadRoomCallbacks, ["room-fix"])
        XCTAssertEqual(mockClient.markedReadCalls.last?.eventId, "evt-2")

        // Finding #4: New sent message arriving at tail while already at bottom advances markRead
        mockClient.timelines["room-fix"] = [msg1, msg2, msg3]
        store.refreshCachedTimeline(for: "room-fix")
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertEqual(mockClient.markedReadCalls.last?.eventId, "evt-3")

        // Finding #5: Preview card always opens message's own validated http/https URL
        XCTAssertEqual(
            UrlPreviewCardView.openTargetURL(messageURL: "https://alkem.io/docs")?.absoluteString,
            "https://alkem.io/docs"
        )
        XCTAssertNil(UrlPreviewCardView.openTargetURL(messageURL: "javascript:alert(1)"))
        XCTAssertNil(UrlPreviewCardView.openTargetURL(messageURL: "file:///etc/passwd"))

        // Finding #7: Transient nil/error URL preview is NOT cached in Swift; subsequent retry succeeds
        mockClient.fetchUrlPreviewError = FfiError.Network(message: "transient")
        let failedPreview = await store.urlPreview(for: "https://retry.example")
        XCTAssertNil(failedPreview)
        XCTAssertEqual(mockClient.fetchedPreviewUrls, ["https://retry.example"])

        mockClient.fetchUrlPreviewError = nil
        mockClient.urlPreviewsByUrl["https://retry.example"] = FfiUrlPreview(
            url: "https://retry.example",
            canonicalUrl: "https://other.example",
            siteName: "Retry",
            title: "Recovered",
            description: nil,
            imageLocalPath: nil
        )
        let retriedPreview = await store.urlPreview(for: "https://retry.example")
        XCTAssertEqual(retriedPreview?.title, "Recovered")
        XCTAssertEqual(mockClient.fetchedPreviewUrls.count, 2)
        // Successful preview IS cached in memory
        _ = await store.urlPreview(for: "https://retry.example")
        XCTAssertEqual(mockClient.fetchedPreviewUrls.count, 2)

        // Finding #6: Notifications carry accountId, clear on signOut, and stale taps are rejected
        mockClient.rooms[0].unreadCount = 2
        mockClient.rooms[0].lastMessageTsMs = 4_000
        store.refreshCachedRooms()
        XCTAssertEqual(incomingNotifications.last?.accountId, firstAccountId)

        await store.signOut()
        XCTAssertEqual(clearAllNotificationsCount, 1)
        XCTAssertNil(store.activeNotificationAccountId)
        XCTAssertFalse(store.handleNotificationTap(roomId: "room-fix", accountId: firstAccountId))
        XCTAssertNil(store.selectedRoomId)

        // Re-sign-in gets a fresh notification accountId; stale tap from prior session is rejected
        await store.signIn(with: AppConnectionConfig())
        let secondAccountId = store.activeNotificationAccountId
        XCTAssertNotNil(secondAccountId)
        XCTAssertNotEqual(firstAccountId, secondAccountId)
        XCTAssertFalse(store.handleNotificationTap(roomId: "room-fix", accountId: firstAccountId))
        XCTAssertNil(store.selectedRoomId)
        XCTAssertTrue(store.handleNotificationTap(roomId: "room-fix", accountId: secondAccountId))
        XCTAssertEqual(store.selectedRoomId, "room-fix")

        await store.signOut()
    }

    func testInFlightMarkReadOfOlderTailPreservesNewerUnreadDividerAndNotification() async {
        let mockClient = MockAlkemioClient()
        mockClient.preserveUnreadOnMarkReadForOlderTail = true
        let gate = AsyncGate()
        mockClient.markReadGate = gate

        let room = FfiRoomSummary(
            id: "room-race",
            matrixRoomId: "!race:alkem.io",
            kind: .direct,
            title: "Carol",
            topic: nil,
            avatarMxc: nil,
            avatarMonogram: "C",
            avatarColorIndex: 0,
            unreadCount: 1,
            highlightCount: 0,
            lastMessageId: nil,
            lastMessagePreview: "Message 1",
            lastMessageTsMs: 1_000,
            typingActorIds: [],
            isPinned: false,
            isMuted: false,
            isArchived: false,
            isMarkedUnread: false,
            draftText: nil,
            fullyReadEventId: nil,
            fullyReadUpToTsMs: nil,
            peerReadEventId: nil,
            peerReadUpToTsMs: nil,
            directPeerId: nil,
            isVirtualContributor: false,
            canEditInfo: false,
            canInvite: false,
            canKickBan: false,
            canManageRoles: false,
            canResetConversation: false,
            activeCallId: nil,
            activeCallParticipants: [],
            activeCallMemberships: []
        )
        let msg1 = FfiTimelineItem(
            id: "evt-1", matrixEventId: "$1", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 1_000,
            bodyPlain: "Message 1", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Message 1")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msg2 = FfiTimelineItem(
            id: "evt-2", matrixEventId: "$2", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 2_000,
            bodyPlain: "Message 2", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Message 2")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        mockClient.rooms = [room]
        mockClient.timelines["room-race"] = [msg1]

        var clearedNotificationsForRooms: [String] = []
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-m2e-race-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        store.onRoomMarkedRead = { clearedNotificationsForRooms.append($0) }

        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-race")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-1")

        // 1. Start markRead for msg1 (suspended at gate)
        let markReadTask = Task { @MainActor in
            await store.markCurrentRoomReadIfNeeded()
        }
        await gate.waitUntilEntered()

        // 2. While markRead(evt-1) is in flight, msg2 arrives with unreadCount = 1
        mockClient.timelines["room-race"] = [msg1, msg2]
        mockClient.rooms[0].unreadCount = 1
        mockClient.rooms[0].lastMessagePreview = "Message 2"
        mockClient.rooms[0].lastMessageTsMs = 2_000
        store.refreshCachedTimeline(for: "room-race")
        store.refreshCachedRooms()

        // 3. Release markRead(evt-1): divider MUST advance to evt-2 (NOT clear) and
        //    delivered notifications for msg2 MUST NOT be dismissed!
        await gate.release()
        await markReadTask.value

        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-2")
        XCTAssertTrue(clearedNotificationsForRooms.isEmpty)

        // 4. Subsequent markRead covering evt-2 clears divider & notifications
        mockClient.markReadGate = nil
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertEqual(clearedNotificationsForRooms, ["room-race"])

        // 5. Out-of-order late ack: markRead(evt-2) finishes first, then late markRead(evt-1)
        //    finishes -> unreadDividerBeforeEventId MUST stay nil (never resurrected!)
        let msg3 = FfiTimelineItem(
            id: "evt-3", matrixEventId: "$3", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 3_000,
            bodyPlain: "Message 3", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Message 3")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msg4 = FfiTimelineItem(
            id: "evt-4", matrixEventId: "$4", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 4_000,
            bodyPlain: "Message 4", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Message 4")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let lateGate = AsyncGate()
        mockClient.markReadGatesByEventId["evt-3"] = lateGate
        mockClient.timelines["room-race"] = [msg1, msg2, msg3]
        mockClient.rooms[0].unreadCount = 1
        store.refreshCachedTimeline(for: "room-race")
        store.refreshCachedRooms()

        let olderAckTask = Task { @MainActor in
            await store.markCurrentRoomReadIfNeeded()
        }
        await lateGate.waitUntilEntered()

        // Newer msg4 arrives and its markRead(evt-4) completes FIRST
        mockClient.timelines["room-race"] = [msg1, msg2, msg3, msg4]
        mockClient.rooms[0].unreadCount = 1
        store.refreshCachedTimeline(for: "room-race")
        store.refreshCachedRooms()
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertEqual(store.selectedRoom?.unreadCount, 0)
        XCTAssertEqual(store.selectedRoom?.fullyReadEventId, "evt-4")

        // Now late markRead(evt-3) finishes: divider MUST stay nil!
        await lateGate.release()
        await olderAckTask.value
        XCTAssertNil(store.unreadDividerBeforeEventId)

        // 6. Round 5 Finding 3: timeline ends at evt-4 with fullyReadEventId == evt-4, while
        //    Sliding Sync reports unreadCount == 1 for an uncached newer event C -> late older
        //    markRead ack completes -> divider stays nil AND C's notification is NOT dismissed!
        XCTAssertNil(
            MessengerStore.computeUnreadDividerEventId(
                unreadCount: 1,
                fullyReadEventId: "evt-4",
                timeline: [msg1, msg2, msg3, msg4]
            )
        )
        let staleSyncGate = AsyncGate()
        mockClient.markReadGatesByEventId["evt-3"] = staleSyncGate
        mockClient.timelines["room-race"] = [msg1, msg2, msg3]
        mockClient.rooms[0].unreadCount = 1
        mockClient.rooms[0].fullyReadEventId = "evt-2"
        store.refreshCachedTimeline(for: "room-race")
        store.refreshCachedRooms()

        let staleAckTask = Task { @MainActor in
            await store.markCurrentRoomReadIfNeeded()
        }
        await staleSyncGate.waitUntilEntered()

        // Room is read through evt-4, and Sliding Sync publishes unreadCount == 1 for uncached C
        // while cached timeline still ends at evt-4.
        clearedNotificationsForRooms.removeAll()
        mockClient.timelines["room-race"] = [msg1, msg2, msg3, msg4]
        mockClient.rooms[0].fullyReadEventId = "evt-4"
        mockClient.rooms[0].unreadCount = 1
        store.refreshCachedTimeline(for: "room-race")
        store.refreshCachedRooms()

        await staleSyncGate.release()
        await staleAckTask.value
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertTrue(clearedNotificationsForRooms.isEmpty)

        // Round 8 Final Finding: while timeline ends at [msg1..msg4] (`fullyReadEventId == evt-4`),
        // another device reads through uncached `evt-future-c` leaving `evt-future-d` unread ->
        // `.roomsUpdated` arrives BEFORE C/D hydrate into `timeline`: divider MUST stay `nil`
        // (never placed before already-read `evt-4`!). Then `.timelineUpdated` loads C and D ->
        // divider MUST land directly before `evt-future-d`! Finally `.roomsUpdated(unreadCount: 0)`
        // clears divider and delivered notifications without a second `markRead`!
        let msgFutureC = FfiTimelineItem(
            id: "evt-future-c", matrixEventId: "$c", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 5_000,
            bodyPlain: "Future C", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Future C")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        let msgFutureD = FfiTimelineItem(
            id: "evt-future-d", matrixEventId: "$d", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 6_000,
            bodyPlain: "Future D", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Future D")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        // Start a gated markRead(evt-4) BEFORE another device advances fullyRead to uncached C.
        let lateBetweenGate = AsyncGate()
        mockClient.markReadGatesByEventId["evt-4"] = lateBetweenGate
        let lateBetweenAckTask = Task { @MainActor in
            await store.markCurrentRoomReadIfNeeded(force: true)
        }
        await lateBetweenGate.waitUntilEntered()

        mockClient.rooms[0].fullyReadEventId = "evt-future-c"
        mockClient.rooms[0].unreadCount = 1
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertTrue(clearedNotificationsForRooms.isEmpty)

        // Release late markRead(evt-4) right between `.roomsUpdated(fullyRead: C, unread: 1)` and
        // `.timelineUpdated([A..D])`: divider MUST stay `nil` (never placed before already-read evt-4!).
        await lateBetweenGate.release()
        await lateBetweenAckTask.value
        mockClient.markReadGatesByEventId.removeValue(forKey: "evt-4")
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertTrue(clearedNotificationsForRooms.isEmpty)

        // Repeated `.roomsUpdated` before timeline hydrates still keeps divider `nil`.
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        XCTAssertNil(store.unreadDividerBeforeEventId)

        // Now `.timelineUpdated` loads `evt-future-c` and `evt-future-d`: divider lands before `evt-future-d`!
        mockClient.timelines["room-race"] = [msg1, msg2, msg3, msg4, msgFutureC, msgFutureD]
        store.handleCoreEvent(.timelineUpdated(roomId: "room-race"))
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-future-d")
        XCTAssertTrue(clearedNotificationsForRooms.isEmpty)

        // Subsequent zero-count `.roomsUpdated` clears both the divider and delivered notifications
        // without a second `markRead`!
        let markReadCountBeforeRemoteClear = mockClient.markedReadCalls.count
        mockClient.rooms[0].unreadCount = 0
        mockClient.rooms[0].fullyReadEventId = "evt-future-d"
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertEqual(clearedNotificationsForRooms, ["room-race"])
        XCTAssertEqual(mockClient.markedReadCalls.count, markReadCountBeforeRemoteClear)

        // 7. Round 5 Finding 4: deferred background reconciliation brings unreadCount to 0 with
        //    fullyReadEventId ahead of the visible timeline ([msg1, msg2]) -> .timelineUpdated /
        //    .roomsUpdated clears active divider & notifications WITHOUT a second markRead!
        mockClient.markReadGatesByEventId.removeAll()
        mockClient.rooms[0].unreadCount = 1
        mockClient.rooms[0].fullyReadEventId = "evt-1"
        store.refreshCachedRooms()
        store.selectRoom("room-other-tmp")
        mockClient.timelines["room-race"] = [msg1, msg2]
        store.selectRoom("room-race")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-2")

        let markReadCountBefore = mockClient.markedReadCalls.count
        clearedNotificationsForRooms.removeAll()
        mockClient.rooms[0].unreadCount = 0
        mockClient.rooms[0].fullyReadEventId = "evt-future-c"
        store.handleCoreEvent(.timelineUpdated(roomId: "room-race"))

        XCTAssertNil(store.unreadDividerBeforeEventId)
        XCTAssertEqual(clearedNotificationsForRooms, ["room-race"])
        XCTAssertEqual(mockClient.markedReadCalls.count, markReadCountBefore)

        // 8. Redacted marker boundary via `fullyReadUpToTsMs`: timeline starts at [msg1(1000), msg2(2000)],
        //    another device reads through redacted `evt-redacted-c` (`fullyReadUpToTsMs = 3000`) while
        //    `evt-after-redacted-d` (4000) is unread -> before D hydrates divider is nil; once D hydrates
        //    while redacted C stays absent (`[msg1, msg2, msgAfterRedactedD]`), divider lands on D!
        mockClient.rooms[0].unreadCount = 1
        mockClient.rooms[0].fullyReadEventId = "evt-1"
        mockClient.rooms[0].fullyReadUpToTsMs = 1_000
        store.refreshCachedRooms()
        store.selectRoom("room-other-tmp-2")
        mockClient.timelines["room-race"] = [msg1, msg2]
        store.selectRoom("room-race")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-2")

        let pendingLocalEcho = FfiTimelineItem(
            id: "echo-pending-3500", matrixEventId: "", roomId: "room-race",
            senderId: "actor-me", senderName: "Me", timestampMs: 3_500,
            bodyPlain: "Sending…", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Sending…")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .localEcho
        )
        mockClient.timelines["room-race"] = [msg1, msg2, pendingLocalEcho]
        mockClient.rooms[0].fullyReadEventId = "evt-redacted-c"
        mockClient.rooms[0].fullyReadUpToTsMs = 3_000
        mockClient.rooms[0].unreadCount = 1
        store.handleCoreEvent(.timelineUpdated(roomId: "room-race"))
        // Must NEVER snap the unread divider to an unsent local echo!
        XCTAssertNil(store.unreadDividerBeforeEventId)

        let msgAfterRedactedD = FfiTimelineItem(
            id: "evt-after-redacted-d", matrixEventId: "$dr", roomId: "room-race",
            senderId: "actor-carol", senderName: "Carol", timestampMs: 4_000,
            bodyPlain: "After redacted C", bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "After redacted C")])],
            mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
            isVoiceNote: false, isRedacted: false, isEdited: false,
            replyToId: nil, threadRootId: nil, threadReplyCount: 0,
            reactions: [], sendState: .sent
        )
        mockClient.timelines["room-race"] = [msg1, msg2, pendingLocalEcho, msgAfterRedactedD]
        store.handleCoreEvent(.timelineUpdated(roomId: "room-race"))
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-after-redacted-d")

        await store.signOut()
    }

    func testSenderDisplayNameAndAvatarResolveFromAutoLoadedMembersProfileAndDMFallback() async {
        let mockClient = MockAlkemioClient()
        let dmRoom = FfiRoomSummary(
            id: "room-dm",
            matrixRoomId: "!dm:alkem.io",
            kind: .direct,
            title: "Polina Boneva",
            topic: nil,
            avatarMxc: "mxc://alkem.io/polina-room-avatar",
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: "good )",
            lastMessageTsMs: 2_000,
            isPinned: true,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        mockClient.rooms = [dmRoom]
        mockClient.members = [
            FfiRoomMember(
                actorId: "512a4d1b-0000-0000-0000-000000000001",
                matrixUserId: "@512a4d1b:alkem.io",
                displayName: "Polina Boneva",
                avatarMxc: "mxc://alkem.io/polina-member-avatar",
                role: .member,
                presence: .online
            ),
            FfiRoomMember(
                actorId: "56ea0d19-0000-0000-0000-000000000002",
                matrixUserId: "@56ea0d19:alkem.io",
                displayName: "Anton Starikov",
                avatarMxc: "mxc://alkem.io/anton-avatar",
                role: .admin,
                presence: .online
            ),
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-sender-resolve-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        XCTAssertEqual(store.inspectorMode, .none)

        store.selectRoom("room-dm")
        // Instant DM peer fallback even before listMembers finishes
        XCTAssertEqual(
            store.displayName(for: "512a4d1b-0000-0000-0000-000000000001", fallback: nil),
            "Polina Boneva"
        )
        XCTAssertEqual(
            store.avatarMxc(for: "512a4d1b-0000-0000-0000-000000000001"),
            "mxc://alkem.io/polina-room-avatar"
        )

        // Auto-loaded roomMembers populate both sender display names and member avatars
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(store.roomMembers.count, 2)
        XCTAssertEqual(
            store.displayName(for: "56ea0d19-0000-0000-0000-000000000002", fallback: nil),
            "Anton Starikov"
        )
        XCTAssertEqual(
            store.avatarMxc(for: "56ea0d19-0000-0000-0000-000000000002"),
            "mxc://alkem.io/anton-avatar"
        )
        XCTAssertEqual(
            store.avatarMxc(for: "512a4d1b-0000-0000-0000-000000000001"),
            "mxc://alkem.io/polina-member-avatar"
        )

        // DM room without an explicit m.room.avatar resolves to the peer's avatar (not self)
        let dmWithoutRoomAvatar = FfiRoomSummary(
            id: "room-dm",
            matrixRoomId: "!dm:alkem.io",
            kind: .direct,
            title: "Polina Boneva",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        XCTAssertEqual(
            store.roomAvatarMxc(for: dmWithoutRoomAvatar),
            "mxc://alkem.io/polina-member-avatar"
        )

        await store.signOut()
    }

    func testCreateGroupAllowsUnnamedDynamicGroupAndTrimsMetadata() async {
        let mockClient = MockAlkemioClient()
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-group-unnamed-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())

        let unnamedOk = await store.createGroup(
            name: "   ",
            topic: "  ",
            memberActorIds: ["actor-1", "actor-2"]
        )
        XCTAssertTrue(unnamedOk)
        XCTAssertEqual(mockClient.createdGroups.count, 1)
        XCTAssertNil(mockClient.createdGroups[0].name)
        XCTAssertNil(mockClient.createdGroups[0].topic)
        XCTAssertEqual(mockClient.createdGroups[0].inviteeUuids, ["actor-1", "actor-2"])
        XCTAssertEqual(store.selectedRoomId, "group-unnamed")

        let namedOk = await store.createGroup(
            name: "  Design Sync  ",
            topic: "  Weekly  ",
            memberActorIds: ["actor-1"]
        )
        XCTAssertTrue(namedOk)
        XCTAssertEqual(mockClient.createdGroups.count, 2)
        XCTAssertEqual(mockClient.createdGroups[1].name, "Design Sync")
        XCTAssertEqual(mockClient.createdGroups[1].topic, "Weekly")
        XCTAssertEqual(store.selectedRoomId, "group-Design Sync")

        await store.signOut()
    }

    func testMatrixMentionAndRoomLinksOpenInAppInsteadOfExternalClient() async throws {
        let actorUuid = "512a4d1b-0000-4000-8000-000000000001"
        let roomUuid = "8006ca67-0000-4000-8000-000000000002"
        let eventUuid = "9117db78-0000-4000-8000-000000000003"

        // Pure parser checks for matrix.to (raw + percent-encoded) and matrix: URIs
        XCTAssertEqual(
            MessengerStore.parseMatrixLink(
                try XCTUnwrap(URL(string: "https://matrix.to/#/@\(actorUuid):alkem.io"))
            ),
            .user(actorId: actorUuid)
        )
        XCTAssertEqual(
            MessengerStore.parseMatrixLink(
                try XCTUnwrap(URL(string: "https://matrix.to/#/%40\(actorUuid)%3Aalkem.io"))
            ),
            .user(actorId: actorUuid)
        )
        XCTAssertEqual(
            MessengerStore.parseMatrixLink(
                try XCTUnwrap(URL(string: "matrix:u/\(actorUuid):alkem.io"))
            ),
            .user(actorId: actorUuid)
        )
        XCTAssertEqual(
            MessengerStore.parseMatrixLink(
                try XCTUnwrap(URL(string: "https://matrix.to/#/!\(roomUuid):alkem.io/$\(eventUuid)"))
            ),
            .room(roomId: roomUuid, eventId: eventUuid)
        )
        XCTAssertNil(
            MessengerStore.parseMatrixLink(
                try XCTUnwrap(URL(string: "https://github.com/alkem-io/server-go/pull/295"))
            )
        )

        // End-to-end store handling: user mention opens profile sheet in-app, room link selects room
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: roomUuid,
                matrixRoomId: "!\(roomUuid):alkem.io",
                kind: .group,
                title: "Phoenix",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-matrix-links-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())

        let mentionHandled = store.handleInAppURL(
            try XCTUnwrap(URL(string: "https://matrix.to/#/@\(actorUuid):alkem.io"))
        )
        XCTAssertTrue(mentionHandled)
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(store.showActorProfileSheet)

        let roomHandled = store.handleInAppURL(
            try XCTUnwrap(URL(string: "https://matrix.to/#/!\(roomUuid):alkem.io/$\(eventUuid)"))
        )
        XCTAssertTrue(roomHandled)
        XCTAssertEqual(store.selectedRoomId, roomUuid)
        XCTAssertEqual(store.scrollToMessageId, eventUuid)

        let externalHandled = store.handleInAppURL(
            try XCTUnwrap(URL(string: "https://github.com/alkem-io/server-go/pull/295"))
        )
        XCTAssertFalse(externalHandled)

        await store.signOut()
    }

    func testMentionAutocompleteExtractionAndReactionSendersAttribution() async throws {
        // Pure MentionParser checks
        XCTAssertNil(MentionParser.trailingMentionQuery(in: "email me at test@alkem.io"))
        let q = MentionParser.trailingMentionQuery(in: "Hey @pol")
        XCTAssertEqual(q?.query, "pol")

        let polina = FfiRoomMember(
            actorId: "512a4d1b-0000-4000-8000-000000000001",
            matrixUserId: "@512a4d1b-0000-4000-8000-000000000001:alkem.io",
            displayName: "Polina Boneva",
            avatarMxc: nil,
            avatarMonogram: "PB",
            avatarColorIndex: 2,
            role: .member,
            presence: .online
        )
        let selfMember = FfiRoomMember(
            actorId: "56ea0d19-0000-4000-8000-000000000002",
            matrixUserId: "@56ea0d19-0000-4000-8000-000000000002:alkem.io",
            displayName: "Anton Starikov",
            avatarMxc: nil,
            avatarMonogram: "AS",
            avatarColorIndex: 1,
            role: .admin,
            presence: .online
        )

        let candidates = MentionParser.candidates(
            for: "pol",
            members: [polina, selfMember],
            myActorId: selfMember.actorId,
            allowRoomMention: true
        )
        XCTAssertEqual(candidates, [.member(polina)])

        let applied = MentionParser.applyingMention(.member(polina), to: "Hey @pol", query: q!)
        XCTAssertEqual(applied, "Hey @Polina Boneva ")

        // End-to-end store send with @mention + @room + reaction sender loading
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-group-1",
                matrixRoomId: "!group1:alkem.io",
                kind: .group,
                title: "Phoenix",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]
        mockClient.members = [polina, selfMember]
        mockClient.reactionSenders = [
            FfiReactionSender(
                emojiKey: "👍",
                actorId: polina.actorId,
                displayName: "Polina Boneva",
                avatarMxc: nil,
                avatarMonogram: "PB",
                avatarColorIndex: 2,
                eventId: "rxn-1",
                timestampMs: 5_000
            )
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-mentions-rxn-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-group-1")
        try? await Task.sleep(for: .milliseconds(50))

        // Interactive autocomplete selection for `@Polina Boneva` + `@room` (including leading whitespace).
        store.onComposerTextChanged("  Hey @Pol")
        let polinaQuery = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.member(polina), query: polinaQuery)
        let polinaEnd = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "and @ro",
            edit: TextEditRange(replacedRange: polinaEnd..<polinaEnd, replacementLength: 7)
        )
        let roomQuery = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: roomQuery)
        let roomEnd = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "please check!",
            edit: TextEditRange(replacedRange: roomEnd..<roomEnd, replacementLength: 13)
        )
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMentions.count, 1)
        XCTAssertEqual(mockClient.sentMentions[0].userIds, [polina.actorId])
        XCTAssertTrue(mockClient.sentMentions[0].mentionRoom)

        // Finding #1 regressions (Round 2 & Round 3):
        let anna = FfiRoomMember(
            actorId: "actor-anna",
            matrixUserId: "@actor-anna:alkem.io",
            displayName: "Anna",
            avatarMxc: nil,
            role: .member,
            presence: .offline
        )
        let annaSmith = FfiRoomMember(
            actorId: "actor-anna-smith",
            matrixUserId: "@actor-anna-smith:alkem.io",
            displayName: "Anna Smith",
            avatarMxc: nil,
            role: .member,
            presence: .offline
        )
        let roomService = FfiRoomMember(
            actorId: "actor-room-service",
            matrixUserId: "@actor-room-service:alkem.io",
            displayName: "Room Service",
            avatarMxc: nil,
            role: .member,
            presence: .offline
        )
        let overlappingMembers = [anna, annaSmith, roomService]
        mockClient.members = overlappingMembers

        // 1) Selecting `@Anna Smith` must NOT also match `@Anna`.
        let annaSmithOnly = MentionParser.extractMentions(
            in: "Hi @Anna Smith, please review",
            members: overlappingMembers,
            selections: [SelectedMention(target: .actor(annaSmith.actorId), token: "@Anna Smith", location: 3)],
            allowRoomMention: true
        )
        XCTAssertEqual(annaSmithOnly.userIds, [annaSmith.actorId])
        XCTAssertFalse(annaSmithOnly.mentionRoom)

        // 2) Picking `@Anna` once must ONLY claim that occurrence and NOT suppress a separate
        //    hand-typed `@Anna Smith` later in the same message!
        let annaThenAnnaSmith = MentionParser.extractMentions(
            in: "Hi @Anna and @Anna Smith",
            members: overlappingMembers,
            selections: [SelectedMention(target: .actor(anna.actorId), token: "@Anna", location: 3)],
            allowRoomMention: true
        )
        XCTAssertEqual(annaThenAnnaSmith.userIds, [anna.actorId, annaSmith.actorId])
        XCTAssertFalse(annaThenAnnaSmith.mentionRoom)

        // 3) Selecting `@Room Service` must NOT trigger `mentionRoom = true`.
        let roomServiceOnly = MentionParser.extractMentions(
            in: "Paging @Room Service right now",
            members: overlappingMembers,
            selections: [SelectedMention(target: .actor(roomService.actorId), token: "@Room Service", location: 7)],
            allowRoomMention: true
        )
        XCTAssertEqual(roomServiceOnly.userIds, [roomService.actorId])
        XCTAssertFalse(roomServiceOnly.mentionRoom)

        // 4) Picking `@room`, deleting it, and later typing literal `@room` MUST NOT broadcast.
        store.onComposerTextChanged("Ping @ro")
        let pickedRoomQuery = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: pickedRoomQuery)
        XCTAssertEqual(store.composerText, "Ping @room ")
        // Delete `@room` and type a new literal `@room`
        store.onComposerTextChanged("Ping ")
        store.onComposerTextChanged("Ping @room 42")
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 2)
        XCTAssertFalse(mockClient.sentMentions[1].mentionRoom)

        // 5) Unpicked literal `@room` must NOT trigger `mentionRoom`.
        let implicitRoomText = MentionParser.extractMentions(
            in: "Meet in @room 42",
            members: overlappingMembers,
            selections: [],
            allowRoomMention: true
        )
        XCTAssertTrue(implicitRoomText.userIds.isEmpty)
        XCTAssertFalse(implicitRoomText.mentionRoom)

        let senders = await store.loadMessageReactions(roomId: "room-group-1", targetEventId: "evt-1")
        XCTAssertEqual(senders.count, 1)
        XCTAssertEqual(senders[0].emojiKey, "👍")
        XCTAssertEqual(senders[0].avatarMonogram, "PB")

        await store.signOut()
    }

    func testInFlightSendAckDoesNotEraseNewerDraftMentionsAndFailureRestoresOnlyMatchingDraft() async throws {
        let mockClient = MockAlkemioClient()
        let polina = FfiRoomMember(
            actorId: "actor-polina",
            matrixUserId: "@actor-polina:alkem.io",
            displayName: "Polina Boneva",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-group-1",
                matrixRoomId: "!room-group-1:alkem.io",
                kind: .group,
                title: "Dev Chat",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]
        mockClient.members = [polina]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-mention-inflight-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-group-1")
        try? await Task.sleep(for: .milliseconds(30))

        // Gate first send so it stays in flight while user drafts a second message with `@room`.
        let gate = AsyncGate()
        mockClient.sendGate = gate
        store.onComposerTextChanged("First @Pol")
        let q1 = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.member(polina), query: q1)
        let firstSendTask = Task { @MainActor in
            await store.submitComposerMessage()
        }
        await gate.waitUntilEntered()

        // While first send is in flight, start a new draft and pick `@room`.
        store.onComposerTextChanged("Second @ro")
        let q2 = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: q2)
        let q2End = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "heads up",
            edit: TextEditRange(replacedRange: q2End..<q2End, replacementLength: 8)
        )

        // Release first send: its acknowledgment MUST NOT wipe the newer draft's `@room` mention!
        mockClient.sendGate = nil
        await gate.release()
        await firstSendTask.value

        XCTAssertEqual(mockClient.sentMentions.count, 1)
        XCTAssertEqual(mockClient.sentMentions[0].userIds, [polina.actorId])
        XCTAssertFalse(mockClient.sentMentions[0].mentionRoom)

        // Now submit the second draft — `@room` must still be intact!
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 2)
        XCTAssertTrue(mockClient.sentMentions[1].mentionRoom)

        // Failure case: when a send fails and the matching draft is restored, its `@room`
        // selection is restored too so retrying still broadcasts `@room`.
        store.onComposerTextChanged("Third @ro")
        let q3 = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: q3)
        mockClient.sendError = FfiError.Network(message: "temporary 503")
        await store.submitComposerMessage()
        XCTAssertEqual(store.composerText, "Third @room")

        mockClient.sendError = nil
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 3)
        XCTAssertTrue(mockClient.sentMentions[2].mentionRoom)

        // Round 4 Finding #1: In `@room @room`, select only the first occurrence via autocomplete,
        // then delete it and the following space (`0..<6`) in one edit — the surviving literal
        // `@room` MUST NOT inherit the broadcast flag!
        store.onComposerTextChanged("@ro")
        let dupQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: dupQ)
        XCTAssertEqual(store.composerText, "@room ")
        store.onComposerTextChanged(
            "@room @room",
            edit: TextEditRange(replacedRange: 6..<6, replacementLength: 5)
        )
        store.onComposerTextChanged(
            "@room",
            edit: TextEditRange(replacedRange: 0..<6, replacementLength: 0)
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 4)
        XCTAssertFalse(mockClient.sentMentions[3].mentionRoom)

        // Round 4 Finding #2: Trimming BOTH leading and trailing whitespace (`"  @room "`)
        // MUST translate selection offsets using the retained trim range and keep `@room`!
        store.onComposerTextChanged("  @ro")
        let trimQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: trimQ)
        XCTAssertEqual(store.composerText, "  @room ")
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 5)
        XCTAssertTrue(mockClient.sentMentions[4].mentionRoom)

        // Round 4 Finding #3: Failed attachment batches must preserve resolved mention recipients
        // (`mentionRoom` + `mentionUserIds`) across retry even when user types a newer draft.
        let tmpFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("round4-mention-\(UUID().uuidString).txt")
        try Data("hello".utf8).write(to: tmpFile)
        defer { try? FileManager.default.removeItem(at: tmpFile) }

        store.stagePastedAttachments([
            PastedAttachment(url: tmpFile, isTemporary: false)
        ])
        store.onComposerTextChanged("@ro")
        let attRoomQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: attRoomQ)
        let attEnd = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "see attached",
            edit: TextEditRange(replacedRange: attEnd..<attEnd, replacementLength: 12)
        )

        mockClient.sendMediaError = FfiError.Network(message: "503 transient")
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 0)

        // User types a completely new draft before retrying the failed attachment.
        store.onComposerTextChanged("New unrelated draft")
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()

        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].captionPlain, "@room see attached")
        XCTAssertTrue(mockClient.sentMediaRequests[0].mentionRoom)
        XCTAssertEqual(store.composerText, "New unrelated draft")

        // Round 5 Finding #1: iOS fallback (`edit == nil`) deleting the first `@room ` in
        // `@room @room` must conservatively invalidate the ambiguous selection instead of
        // transferring the broadcast to the surviving literal `@room`.
        store.onComposerTextChanged("@ro")
        let iosQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: iosQ)
        store.onComposerTextChanged("@room @room")
        store.onComposerTextChanged("@room")
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 6)
        XCTAssertFalse(mockClient.sentMentions[5].mentionRoom)

        // Round 5 Finding #2: Quote Reply prepending `> @room\n\n` onto a draft of `> @room `
        // must shift the selection onto the draft (never onto the quote), so deleting the draft
        // and sending only the quote does NOT broadcast `@room`.
        store.onComposerTextChanged("> @ro")
        let quoteDraftQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: quoteDraftQ)
        XCTAssertEqual(store.composerText, "> @room ")
        let quoteTarget = FfiTimelineItem(
            id: "evt-quote-room",
            matrixEventId: "$evt-quote-room",
            roomId: "room-group-1",
            senderId: polina.actorId,
            senderName: "Polina Boneva",
            timestampMs: 1_000,
            bodyPlain: "@room",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "@room")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.beginQuotedReply(to: quoteTarget, quote: "@room")
        XCTAssertEqual(store.composerText, "> @room \n\n> @room\n\n")
        // Delete the original draft text `> @room ` (`0..<8`), leaving only the appended quote `\n\n> @room\n\n`.
        store.onComposerTextChanged(
            "\n\n> @room\n\n",
            edit: TextEditRange(replacedRange: 0..<8, replacementLength: 0)
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 7)
        XCTAssertFalse(mockClient.sentMentions[6].mentionRoom)

        // Round 6 Finding #1: Select All -> Paste `@room replacement` over `@room original`
        // (both with exact full-range edit from UITextView/NSTextView and with `edit: nil`)
        // MUST invalidate the original `@room` selection so it never broadcasts.
        store.onComposerTextChanged("@ro")
        let pasteQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: pasteQ)
        let pasteEnd = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "original",
            edit: TextEditRange(replacedRange: pasteEnd..<pasteEnd, replacementLength: 8)
        )
        XCTAssertEqual(store.composerText, "@room original")
        store.onComposerTextChanged(
            "@room replacement",
            edit: TextEditRange(replacedRange: 0..<14, replacementLength: 17)
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 8)
        XCTAssertFalse(mockClient.sentMentions[7].mentionRoom)

        // Also verify `edit == nil` conservatively invalidates selections on any text mutation.
        store.onComposerTextChanged("@ro")
        let nilEditQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: nilEditQ)
        store.onComposerTextChanged("@room replacement", edit: nil)
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 9)
        XCTAssertFalse(mockClient.sentMentions[8].mentionRoom)

        // Multi-quote append: quote 1 -> reply 1 with @room mention -> quote 2 appends at the bottom
        // with clean spacing AND preserves the earlier mention span untouched!
        store.beginQuotedReply(to: quoteTarget, quote: "First quoted snippet")
        XCTAssertEqual(store.composerText, "> First quoted snippet\n\n")
        let replyStart = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "Reply 1 ",
            edit: TextEditRange(replacedRange: replyStart..<replyStart, replacementLength: 8)
        )
        let mentionStart = store.composerText.count
        store.onComposerTextChanged(
            store.composerText + "@ro",
            edit: TextEditRange(replacedRange: mentionStart..<mentionStart, replacementLength: 3)
        )
        let mq = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.room, query: mq)
        XCTAssertEqual(store.composerText, "> First quoted snippet\n\nReply 1 @room ")
        store.beginQuotedReply(to: quoteTarget, quote: "Second quoted snippet")
        XCTAssertEqual(
            store.composerText,
            "> First quoted snippet\n\nReply 1 @room \n\n> Second quoted snippet\n\n"
        )
        // A consecutive quote right after `\n\n` avoids triple blank lines
        store.beginQuotedReply(to: quoteTarget, quote: "Third quoted snippet")
        XCTAssertEqual(
            store.composerText,
            "> First quoted snippet\n\nReply 1 @room \n\n> Second quoted snippet\n\n> Third quoted snippet\n\n"
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.count, 10)
        XCTAssertTrue(mockClient.sentMentions[9].mentionRoom)

        await store.signOut()
    }

    func testServerSwitchWaitsForReactionLookupToReleaseOldClientBeforeFactory() async {
        weak var weakFirstClient: MockAlkemioClient?
        let reactionsGate = AsyncGate()

        var factorySawFirstClientDeallocated = false
        var createCount = 0

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-reactions-retire-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in
                createCount += 1
                if createCount == 1 {
                    let c = MockAlkemioClient()
                    c.reactionsGate = reactionsGate
                    c.reactionSenders = [
                        FfiReactionSender(
                            emojiKey: "🔥",
                            actorId: "actor-polina",
                            displayName: "Polina",
                            avatarMxc: nil,
                            avatarMonogram: "P",
                            avatarColorIndex: 2,
                            eventId: "react-evt-1",
                            timestampMs: 2_000
                        )
                    ]
                    weakFirstClient = c
                    return c
                }
                factorySawFirstClientDeallocated = (weakFirstClient == nil)
                return MockAlkemioClient()
            }
        )

        await store.signIn(with: AppConnectionConfig())

        let lookupTask = Task { @MainActor in
            await store.loadMessageReactions(roomId: "room-1", targetEventId: "evt-1")
        }
        await reactionsGate.waitUntilEntered()

        // Sign out and switch servers while `loadMessageReactions` is stalled inside FFI.
        // Retirement must shut down `firstClient`, wait for `loadMessageReactions` to unwind
        // and release `ClientBox`, and only then invoke `clientFactory` for the new server.
        await store.signOut()
        let altConfig = AppConnectionConfig(
            homeserverURL: "https://alt-reactions.alkem.io",
            graphqlURL: "https://alt-reactions.alkem.io/graphql",
            serverName: "alt-reactions.alkem.io",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        await store.signIn(with: altConfig)

        let staleResult = await lookupTask.value
        XCTAssertEqual(createCount, 2)
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertTrue(
            factorySawFirstClientDeallocated,
            "Old client must be fully released before opening replacement engine on server switch"
        )
        XCTAssertTrue(
            staleResult.isEmpty,
            "Stale reaction lookup from retired session must not return outdated results"
        )

        await store.signOut()
    }

    func testBeginQuotedReplyFormatsBlockquoteAndSetsReplyMode() async {
        let mockClient = MockAlkemioClient()
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-quote-reply-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())

        let target = FfiTimelineItem(
            id: "evt-quote-1",
            matrixEventId: "$evt-quote-1",
            roomId: "room-1",
            senderId: "actor-peer",
            senderName: "Polina",
            timestampMs: 1_000,
            bodyPlain: "Line one\nLine two\nLine three",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Line one\nLine two\nLine three")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )

        store.beginQuotedReply(to: target, quote: "Line one\nLine two")
        if case .reply(let replyTarget) = store.composerMode {
            XCTAssertEqual(replyTarget.id, "evt-quote-1")
        } else {
            XCTFail("Expected composerMode to be .reply")
        }
        XCTAssertEqual(store.composerText, "> Line one\n> Line two\n\n")

        await store.signOut()
    }

    func testWPM3CallLifecycleRingAcceptDeclineScreenShareSwitchingAndLogoutTeardown() async {
        let mockClient = MockAlkemioClient()
        let mockTransport = MockCallTransport()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-call-1",
                matrixRoomId: "!room-call-1:alkem.io",
                kind: .group,
                title: "Engineering",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-wpm3-calls-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            callTransport: mockTransport,
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())

        let futureExpiryMs = Int64(Date().timeIntervalSince1970 * 1000.0) + 60_000

        // Round 6 Finding #3: A ring when the caller is NOT in `room.activeCallParticipants`
        // is dropped immediately.
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-call-1",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-ring-stale",
                isVideo: true,
                eventId: "evt-ring-stale",
                timestampMs: 500,
                expiresAtMs: futureExpiryMs,
                memberEventId: "$mem-stale"
            )
        )
        XCTAssertNil(store.incomingCall)

        // Populate `activeCallParticipants` + `activeCallMemberships` so `"actor-peer"` is an active caller in the room.
        mockClient.rooms[0].activeCallId = "call-ring-1"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-ring-1", callId: "call-ring-1")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))

        // 1. Incoming call ring -> Decline sends `declineCall(notificationEventUuid:)` and clears banner.
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-call-1",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-ring-1",
                isVideo: true,
                eventId: "evt-ring-1",
                timestampMs: 1_000,
                expiresAtMs: futureExpiryMs,
                memberEventId: "$mem-ring-1"
            )
        )
        XCTAssertEqual(store.incomingCall?.callId, "call-ring-1")
        XCTAssertEqual(store.incomingCall?.eventId, "evt-ring-1")
        XCTAssertEqual(store.incomingCall?.memberEventId, "$mem-ring-1")
        XCTAssertEqual(store.incomingCall?.callerName, "Polina")
        await store.declineIncomingCall()
        XCTAssertNil(store.incomingCall)
        XCTAssertEqual(mockClient.declinedCalls.count, 1)
        XCTAssertEqual(mockClient.declinedCalls[0].notificationEventUuid, "evt-ring-1")
        XCTAssertEqual(mockClient.declinedCalls[0].callId, "call-ring-1")

        // 2. Group chat `.callDeclined` rules (Finding #7):
        //    - Another invitee declining in a Group chat MUST NOT dismiss my incoming ring.
        //    - Caller cancelling (`declinerId == callerId`) DOES dismiss my incoming ring.
        mockClient.rooms[0].activeCallId = "call-ring-2"
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-ring-2", callId: "call-ring-2")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-call-1",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-ring-2",
                isVideo: false,
                eventId: "evt-ring-2",
                timestampMs: 2_000,
                expiresAtMs: futureExpiryMs,
                memberEventId: "$mem-ring-2"
            )
        )
        XCTAssertNotNil(store.incomingCall)
        // Another invitee declining in a Group chat must NOT dismiss my ring!
        store.handleCoreEvent(
            .callDeclined(
                roomId: "room-call-1",
                declinerId: "actor-other-invitee",
                notificationEventId: "evt-ring-2",
                callId: "call-ring-2"
            )
        )
        XCTAssertNotNil(store.incomingCall)
        // Mismatched `notificationEventId` from caller must NOT dismiss the ring.
        store.handleCoreEvent(
            .callDeclined(
                roomId: "room-call-1",
                declinerId: "actor-peer",
                notificationEventId: "evt-wrong",
                callId: "call-ring-2"
            )
        )
        XCTAssertNotNil(store.incomingCall)
        // Matching `notificationEventId` from caller dismisses the ring.
        store.handleCoreEvent(
            .callDeclined(
                roomId: "room-call-1",
                declinerId: "actor-peer",
                notificationEventId: "evt-ring-2",
                callId: "call-ring-2"
            )
        )
        XCTAssertNil(store.incomingCall)

        // Clear existing call participants so step 3 starts a fresh call (firing `sendCallNotify`).
        mockClient.rooms[0].activeCallId = nil
        mockClient.rooms[0].activeCallParticipants = []
        mockClient.rooms[0].activeCallMemberships = []
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))

        // 3. Starting a fresh call connects LiveKit, fires `sendCallNotify`, and opens Call Stage.
        await store.startOrJoinCall(roomId: "room-call-1", isVideo: true)
        XCTAssertEqual(store.activeCall?.roomId, "room-call-1")
        XCTAssertTrue(store.showCallStage)
        XCTAssertEqual(store.callConnectionState, .connected)
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertTrue(store.isCallCameraEnabled)
        XCTAssertEqual(mockClient.callNotifies.count, 1)
        XCTAssertTrue(mockClient.callNotifies[0].isVideo)
        XCTAssertFalse(mockClient.callNotifies[0].joinToken.isEmpty)

        // 4. Mic/Camera toggles + Teams-style screen-share source start, switch, and stop.
        await store.toggleCallMic()
        XCTAssertFalse(store.isCallMicEnabled)
        await store.toggleCallCamera()
        XCTAssertFalse(store.isCallCameraEnabled)

        let display1 = ScreenShareSourceDescriptor(id: "display-1", kind: .display, title: "Primary Display")
        let window1 = ScreenShareSourceDescriptor(id: "window-42", kind: .window, title: "Xcode — Alkemio")
        let sharpOpts = ScreenShareOptions(includeSystemAudio: true, showCursor: true, optimization: .sharpText)
        await store.startScreenShare(source: display1, options: sharpOpts)
        XCTAssertEqual(store.activeScreenShareSource?.id, "display-1")
        XCTAssertEqual(mockTransport.lastScreenShareOptions, sharpOpts)

        let smoothOpts = ScreenShareOptions(includeSystemAudio: false, showCursor: false, optimization: .smoothVideo)
        await store.startScreenShare(source: window1, options: smoothOpts)
        XCTAssertEqual(store.activeScreenShareSource?.id, "window-42")
        XCTAssertEqual(mockTransport.lastScreenShareOptions, smoothOpts)

        await store.stopScreenShare()
        XCTAssertNil(store.activeScreenShareSource)

        // 5. Logout clears call UI and completes `client.logout()` promptly even if LiveKit's
        // `callTransport.disconnect()` is stalled on media teardown (Round 7 Finding #1).
        let leaveAttemptsBeforeSignOut = mockClient.leftCallAttempts.count
        let disconnectGate = AsyncGate()
        mockTransport.disconnectGate = disconnectGate
        await store.signOut()
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertNil(store.activeCall)
        XCTAssertFalse(store.showCallStage)
        XCTAssertEqual(store.callConnectionState, .disconnected)
        XCTAssertEqual(mockClient.leftCallAttempts.count, leaveAttemptsBeforeSignOut)
        await disconnectGate.waitUntilEntered()
        mockTransport.disconnectGate = nil
        await disconnectGate.release()
        for _ in 0..<25 where mockTransport.disconnectCount == 0 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertGreaterThanOrEqual(mockTransport.disconnectCount, 1)
    }

    func testWPM3RoomManagementModerationAndBannedMembers() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-group-mod",
                matrixRoomId: "!room-group-mod:alkem.io",
                kind: .group,
                title: "Core Team",
                topic: nil,
                avatarMxc: nil,
                avatarMonogram: "CT",
                avatarColorIndex: 1,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                typingActorIds: [],
                isPinned: false,
                isMuted: false,
                isArchived: false,
                isMarkedUnread: false,
                draftText: nil,
                fullyReadEventId: nil,
                fullyReadUpToTsMs: nil,
                peerReadEventId: nil,
                peerReadUpToTsMs: nil,
                directPeerId: nil,
                isVirtualContributor: false,
                canEditInfo: true,
                canInvite: true,
                canKickBan: true,
                canManageRoles: true,
                canResetConversation: false,
                activeCallId: nil,
                activeCallParticipants: [],
            activeCallMemberships: []
            )
        ]
        mockClient.bannedMembersResult = [
            FfiUserDirectoryEntry(
                actorId: "actor-banned-1",
                matrixUserId: "@actor-banned-1:alkem.io",
                displayName: "Spam Bot",
                avatarMxc: nil,
                avatarMonogram: "SB",
                avatarColorIndex: 3
            )
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-wpm3-mod-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            callTransport: MockCallTransport(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-group-mod")

        // Rename validation: <3 chars rejected locally; valid rename hits `setRoomName`.
        XCTAssertFalse(MessengerStore.isValidGroupRename("ab"))
        let badRename = await store.renameRoom(roomId: "room-group-mod", name: "ab")
        XCTAssertFalse(badRename)
        XCTAssertTrue(mockClient.renamedRooms.isEmpty)

        let okRename = await store.renameRoom(roomId: "room-group-mod", name: "Alkemio Core")
        XCTAssertTrue(okRename)
        XCTAssertEqual(mockClient.renamedRooms.first?.name, "Alkemio Core")

        // Avatar upload & removal.
        let tmpImg = FileManager.default.temporaryDirectory
            .appendingPathComponent("group-avatar-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: tmpImg)
        defer { try? FileManager.default.removeItem(at: tmpImg) }

        let uploaded = await store.setRoomAvatarFromFile(roomId: "room-group-mod", fileURL: tmpImg)
        XCTAssertTrue(uploaded)
        XCTAssertEqual(mockClient.roomAvatarFileCalls.count, 1)

        let cleared = await store.clearRoomAvatar(roomId: "room-group-mod")
        XCTAssertTrue(cleared)
        XCTAssertEqual(mockClient.roomAvatarCalls.count, 1)
        XCTAssertNil(mockClient.roomAvatarCalls[0].mxcUri)

        // Invite, Promote/Demote (rejecting `.moderator` per `server-go`), Kick, Ban, Unban.
        let invited = await store.inviteMembers(roomId: "room-group-mod", actorIds: ["actor-new-1"])
        XCTAssertTrue(invited)
        XCTAssertEqual(mockClient.invitedCalls.count, 1)

        let rejectedMod = await store.setMemberRole(roomId: "room-group-mod", actorId: "actor-new-1", role: .moderator)
        XCTAssertFalse(rejectedMod)
        XCTAssertTrue(mockClient.roleChanges.isEmpty)

        let promoted = await store.setMemberRole(roomId: "room-group-mod", actorId: "actor-new-1", role: .admin)
        XCTAssertTrue(promoted)
        XCTAssertEqual(mockClient.roleChanges.first?.role, .admin)

        let kicked = await store.kickMember(roomId: "room-group-mod", actorId: "actor-new-1", reason: "cleanup")
        XCTAssertTrue(kicked)
        XCTAssertEqual(mockClient.kickedCalls.count, 1)

        let banned = await store.banMember(roomId: "room-group-mod", actorId: "actor-new-1", reason: "spam")
        XCTAssertTrue(banned)
        XCTAssertEqual(mockClient.bannedCalls.count, 1)
        XCTAssertEqual(store.bannedMembers.count, 1)

        let unbanned = await store.unbanMember(roomId: "room-group-mod", actorId: "actor-banned-1")
        XCTAssertTrue(unbanned)
        XCTAssertTrue(store.bannedMembers.isEmpty)
        XCTAssertEqual(mockClient.unbannedCalls.count, 1)

        await store.signOut()
    }

    func testWPM3VirtualContributorPeerRefreshBadgeAndConversationReset() async {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-vc-1",
                matrixRoomId: "!room-vc-1:alkem.io",
                kind: .direct,
                title: "Alkemio Assistant",
                topic: nil,
                avatarMxc: nil,
                avatarMonogram: "AA",
                avatarColorIndex: 4,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: "How can I help?",
                lastMessageTsMs: 1_000,
                typingActorIds: [],
                isPinned: false,
                isMuted: false,
                isArchived: false,
                isMarkedUnread: false,
                draftText: nil,
                fullyReadEventId: nil,
                fullyReadUpToTsMs: nil,
                peerReadEventId: nil,
                peerReadUpToTsMs: nil,
                directPeerId: "actor-vc-1",
                isVirtualContributor: true,
                canEditInfo: false,
                canInvite: false,
                canKickBan: false,
                canManageRoles: false,
                canResetConversation: true,
                activeCallId: nil,
                activeCallParticipants: [],
            activeCallMemberships: []
            )
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-wpm3-vc-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            callTransport: MockCallTransport(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-vc-1")
        try? await Task.sleep(for: .milliseconds(30))

        XCTAssertTrue(mockClient.refreshedDirectPeerRooms.contains("room-vc-1"))
        XCTAssertEqual(store.selectedRoom?.isVirtualContributor, true)
        XCTAssertEqual(store.selectedRoom?.canResetConversation, true)

        // Calls must be blocked on Virtual Contributor DMs.
        await store.startOrJoinCall(roomId: "room-vc-1", isVideo: false)
        XCTAssertNil(store.activeCall)
        XCTAssertTrue(mockClient.joinedCalls.isEmpty)

        // Reset clears timeline, invokes `resetVirtualContributorConversation`, and increments
        // `roomSelectionEpoch` (keeping `selectedRoomId` & `sessionEpoch` unchanged) so view-local
        // pagination state resets cleanly.
        let selectionEpochBeforeReset = store.roomSelectionEpoch
        let sessionEpochBeforeReset = store.sessionEpoch
        let resetOk = await store.resetVirtualContributorConversation(roomId: "room-vc-1")
        XCTAssertTrue(resetOk)
        XCTAssertEqual(mockClient.resetVCRooms, ["room-vc-1"])
        XCTAssertTrue(store.timeline.isEmpty)
        XCTAssertEqual(store.selectedRoomId, "room-vc-1")
        XCTAssertEqual(store.sessionEpoch, sessionEpochBeforeReset)
        XCTAssertEqual(store.roomSelectionEpoch, selectionEpochBeforeReset + 1)

        await store.signOut()
    }

    func testWPM3Round2FixesStaleJoinRollbackRingExpiryScreenShareTabAndSessionScopedRoomActions() async throws {
        let mockClient = MockAlkemioClient()
        let mockTransport = MockCallTransport()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!room-a:alkem.io",
                kind: .group,
                title: "Room A",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!room-b:alkem.io",
                kind: .group,
                title: "Room B",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-wpm3-r2-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            callTransport: mockTransport,
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())

        // Finding #1: Superseded join attempt rolls back via `leaveCallAttempt(roomUuid:joinToken:)`
        // and NEVER disconnects the newer join attempt's `callTransport`.
        let joinGate = AsyncGate()
        mockClient.joinCallGate = joinGate
        let staleJoinTask = Task { @MainActor in
            await store.startOrJoinCall(roomId: "room-a", isVideo: false)
        }
        await joinGate.waitUntilEntered()
        mockClient.joinCallGate = nil

        // Start replacement call in room-b while room-a's joinCall is still in flight.
        await store.startOrJoinCall(roomId: "room-b", isVideo: true)
        XCTAssertEqual(store.activeCall?.roomId, "room-b")
        XCTAssertEqual(store.callConnectionState, .connected)
        let disconnectsBeforeStaleFinish = mockTransport.disconnectCount

        // Release stale joinCall for room-a: must call `leaveCallAttempt` with token 1 and MUST NOT
        // disconnect `mockTransport` (owned by room-b).
        await joinGate.release()
        await staleJoinTask.value
        XCTAssertEqual(mockClient.leftCallAttempts.count, 1)
        XCTAssertEqual(mockClient.leftCallAttempts[0].roomId, "room-a")
        XCTAssertEqual(mockClient.leftCallAttempts[0].joinToken, "join-token-1")
        XCTAssertEqual(mockTransport.disconnectCount, disconnectsBeforeStaleFinish)
        XCTAssertEqual(store.activeCall?.roomId, "room-b")

        // Finding #3: Failed `stopScreenShare` keeps active source tracked and surfaces error.
        let disp = ScreenShareSourceDescriptor(id: "disp-1", kind: .display, title: "Main")
        await store.startScreenShare(source: disp, options: ScreenShareOptions())
        XCTAssertEqual(store.activeScreenShareSource?.id, "disp-1")
        mockTransport.stopScreenShareError = FfiError.Network(message: "unpublish failed")
        await store.stopScreenShare()
        XCTAssertEqual(store.activeScreenShareSource?.id, "disp-1")
        XCTAssertNotNil(store.errorBanner)
        mockTransport.stopScreenShareError = nil
        await store.stopScreenShare()
        XCTAssertNil(store.activeScreenShareSource)

        // Finding #4: ScreenSharePickerSheet resolves selection strictly within the active tab.
        let win = ScreenShareSourceDescriptor(id: "win-1", kind: .window, title: "Xcode")
        XCTAssertEqual(ScreenSharePickerSheet.resolveSelectedSource(id: "disp-1", in: [disp])?.id, "disp-1")
        XCTAssertNil(ScreenSharePickerSheet.resolveSelectedSource(id: "disp-1", in: [win]))
        XCTAssertNil(ScreenSharePickerSheet.resolveSelectedSource(id: "disp-1", in: []))

        // Finding #6: Expired rings are dropped on arrival and short-lived rings auto-expire;
        // accepting an expired ring dismisses without joining.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-expired",
                isVideo: false,
                eventId: "evt-expired",
                timestampMs: nowMs - 60_000,
                expiresAtMs: nowMs - 1_000,
                memberEventId: "$mem-expired"
            )
        )
        XCTAssertNil(store.incomingCall)

        // Short-lived ring auto-dismisses after expiry.
        mockClient.rooms[0].activeCallId = "call-short"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-short", callId: "call-short")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-short",
                isVideo: false,
                eventId: "evt-short",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 40,
                memberEventId: "$mem-short"
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-short")
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(store.incomingCall)

        // Round 6 Finding #3 & Round 7 Finding #2:
        // - `.roomsUpdated` removing `callerId` from `activeCallParticipants` dismisses the ring.
        // - When caller hangs up `$mem-1` (`call-1`) and immediately rejoins `$mem-2` (`call-2`),
        //   an existing or late ring for `$mem-1` is dismissed/rejected and NOT accepted with `call-1`.
        mockClient.rooms[0].activeCallId = "call-1"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-1", callId: "call-1")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-1",
                isVideo: false,
                eventId: "evt-call-1",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-1"
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-call-1")
        // Caller hangs up `$mem-1` and immediately rejoins `$mem-2` (`call-2`):
        mockClient.rooms[0].activeCallId = "call-2"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer", "actor-other"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-2", callId: "call-2"),
            FfiActiveCallMembership(actorId: "actor-other", eventId: "$mem-other", callId: "call-2"),
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        XCTAssertNil(store.incomingCall)
        // A late `.incomingCall` for the superseded `$mem-1` is also rejected immediately:
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-1",
                isVideo: false,
                eventId: "evt-call-1-late",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-1"
            )
        )
        XCTAssertNil(store.incomingCall)
        // Round 8 Finding #2a: Cross-actor membership reference (`$mem-other` belongs to `actor-other`, not `actor-peer`) is rejected:
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-2",
                isVideo: false,
                eventId: "evt-cross-actor",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-other"
            )
        )
        XCTAssertNil(store.incomingCall)
        // Round 8 Finding #2b: Valid caller + `$mem-2` with mismatched `callId == "call-1"` is rejected:
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-1",
                isVideo: false,
                eventId: "evt-mismatched-callid",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-2"
            )
        )
        XCTAssertNil(store.incomingCall)
        // Even if a ring was captured before the room updated, `acceptIncomingCall` refuses to join `call-1`:
        mockClient.rooms[0].activeCallId = "call-1"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-1", callId: "call-1")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-1",
                isVideo: false,
                eventId: "evt-call-1-accept",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-1"
            )
        )
        XCTAssertNotNil(store.incomingCall)
        let joinedBefore = mockClient.joinedCalls.count
        mockClient.rooms[0].activeCallId = "call-2"
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-2", callId: "call-2")
        ]
        await store.acceptIncomingCall(asVideo: false)
        XCTAssertNil(store.incomingCall)
        XCTAssertEqual(mockClient.joinedCalls.count, joinedBefore)

        mockClient.rooms[0].activeCallId = nil
        mockClient.rooms[0].activeCallParticipants = []
        mockClient.rooms[0].activeCallMemberships = []
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))

        // Finding #8: Room actions with stale `expectedSessionEpoch` are rejected without touching the room.
        let staleEpoch = store.sessionEpoch &+ 99
        let kickedStale = await store.kickMember(
            roomId: "room-a",
            actorId: "actor-x",
            expectedSessionEpoch: staleEpoch
        )
        XCTAssertFalse(kickedStale)
        XCTAssertTrue(mockClient.kickedCalls.isEmpty)

        let bannedStale = await store.banMember(
            roomId: "room-a",
            actorId: "actor-x",
            expectedSessionEpoch: staleEpoch
        )
        XCTAssertFalse(bannedStale)
        XCTAssertTrue(mockClient.bannedCalls.isEmpty)

        await store.leaveRoom(roomId: "room-a", expectedSessionEpoch: staleEpoch)
        XCTAssertTrue(mockClient.leftRooms.isEmpty)

        let resetStale = await store.resetVirtualContributorConversation(
            roomId: "room-a",
            expectedSessionEpoch: staleEpoch
        )
        XCTAssertFalse(resetStale)
        XCTAssertTrue(mockClient.resetVCRooms.isEmpty)

        // Round 3 Finding #1: Ordinary hangup (`leaveActiveCall`) uses `leaveCallAttempt` with
        // the active call's exact `joinToken` (never unconditional `leaveCall`).
        XCTAssertEqual(store.activeCall?.roomId, "room-b")
        let activeToken = store.activeCall?.joinToken
        XCTAssertNotNil(activeToken)
        let leftCallsBeforeHangup = mockClient.leftCalls.count
        await store.leaveActiveCall()
        XCTAssertEqual(mockClient.leftCalls.count, leftCallsBeforeHangup)
        XCTAssertTrue(
            mockClient.leftCallAttempts.contains(where: { $0.roomId == "room-b" && $0.joinToken == activeToken })
        )

        // Round 8 Finding #4:
        // (a) A DM room hidden by `selectedFilter = .groups` still validates & accepts cleanly
        //     against the unfiltered joined-room cache.
        // (b) Removing the ringing room from `.roomsUpdated` (or `leaveRoom`) immediately dismisses
        //     the ring, and `acceptIncomingCall` for an absent room never selects or joins it.
        var dmRoom = FfiRoomSummary(
            id: "room-dm-ring",
            matrixRoomId: "!room-dm-ring:alkem.io",
            kind: .direct,
            title: "Polina DM",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        dmRoom.activeCallId = "call-dm-1"
        dmRoom.activeCallParticipants = ["actor-peer"]
        dmRoom.activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-dm-1", callId: "call-dm-1")
        ]
        mockClient.rooms.append(dmRoom)
        store.selectFilter(.groups)
        XCTAssertFalse(store.rooms.contains(where: { $0.id == "room-dm-ring" }))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-dm-ring",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "",
                isVideo: false,
                eventId: "evt-dm-ring",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-dm-1"
            )
        )
        XCTAssertEqual(store.incomingCall?.roomId, "room-dm-ring")
        await store.acceptIncomingCall(asVideo: false)
        XCTAssertEqual(store.activeCall?.roomId, "room-dm-ring")
        XCTAssertEqual(store.activeCall?.callId, "call-dm-1")
        await store.leaveActiveCall()

        // Re-trigger ring on `room-dm-ring`, then omit `room-dm-ring` from `.roomsUpdated` -> ring auto-dismissed.
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-dm-ring",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-dm-1",
                isVideo: false,
                eventId: "evt-dm-depart",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-dm-1"
            )
        )
        XCTAssertEqual(store.incomingCall?.roomId, "room-dm-ring")
        mockClient.rooms.removeAll { $0.id == "room-dm-ring" }
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        XCTAssertNil(store.incomingCall)
        store.selectFilter(.all)

        // Round 9 Finding #2: Revalidate accepted ring AFTER previous-call teardown and BEFORE
        // `joinCall`. User is in Call A (`room-a`); accepts Ring B (`room-b`); while Call A's
        // `disconnect()` is suspended, Caller B hangs up -> release teardown -> `joinCall` for
        // `room-b` MUST NOT be dispatched!
        await store.startOrJoinCall(roomId: "room-a", isVideo: false)
        XCTAssertEqual(store.activeCall?.roomId, "room-a")
        mockClient.rooms[1].activeCallId = "call-b-r9"
        mockClient.rooms[1].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[1].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-b-r9", callId: "call-b-r9")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-b",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-b-r9",
                isVideo: false,
                eventId: "evt-b-r9",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-b-r9"
            )
        )
        XCTAssertEqual(store.incomingCall?.callId, "call-b-r9")
        let joinedCountBeforeR9 = mockClient.joinedCalls.count
        let teardownGate = AsyncGate()
        mockTransport.disconnectGate = teardownGate
        let acceptTask = Task {
            await store.acceptIncomingCall(asVideo: false)
        }
        await teardownGate.waitUntilEntered()
        // Caller B hangs up while Call A teardown is still in flight:
        mockClient.rooms[1].activeCallId = nil
        mockClient.rooms[1].activeCallParticipants = []
        mockClient.rooms[1].activeCallMemberships = []
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        mockTransport.disconnectGate = nil
        await teardownGate.release()
        await acceptTask.value
        XCTAssertEqual(mockClient.joinedCalls.count, joinedCountBeforeR9)
        XCTAssertNil(store.activeCall)
        XCTAssertFalse(store.showCallStage)

        // Round 10 Findings #2 & #3:
        // - Legacy ring (`memberEventId: nil, callId: ""`) initially matches `$mem-1`/`call-1`.
        // - While Call A teardown is suspended:
        //   (1) Caller B replaces membership with `$mem-2`/`call-2` (old membership gone!).
        //   (2) A newer ring (`evt-ring-c`) arrives for `room-a`.
        // - Releasing teardown MUST NOT call `joinCall` with stale `call-1`, AND MUST leave the
        //   newer `evt-ring-c` intact!
        await store.startOrJoinCall(roomId: "room-a", isVideo: false)
        XCTAssertEqual(store.activeCall?.roomId, "room-a")
        mockClient.rooms[1].activeCallId = "call-1"
        mockClient.rooms[1].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[1].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-1", callId: "call-1")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-b",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "",
                isVideo: false,
                eventId: "evt-legacy-b",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: nil
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-legacy-b")
        let joinedCountBeforeR10 = mockClient.joinedCalls.count
        let r10TeardownGate = AsyncGate()
        mockTransport.disconnectGate = r10TeardownGate
        let acceptLegacyTask = Task {
            await store.acceptIncomingCall(asVideo: false)
        }
        await r10TeardownGate.waitUntilEntered()
        // Caller B replaces membership with `$mem-2`/`call-2`, and a newer ring `evt-ring-c` arrives:
        mockClient.rooms[1].activeCallId = "call-2"
        mockClient.rooms[1].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-2", callId: "call-2")
        ]
        mockClient.rooms[0].activeCallId = "call-c"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-c", callId: "call-c")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-c",
                isVideo: false,
                eventId: "evt-ring-c",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-c"
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-ring-c")
        mockTransport.disconnectGate = nil
        await r10TeardownGate.release()
        await acceptLegacyTask.value
        XCTAssertEqual(mockClient.joinedCalls.count, joinedCountBeforeR10)
        XCTAssertNil(store.activeCall)
        XCTAssertEqual(store.incomingCall?.eventId, "evt-ring-c")
        // Round 11 Finding #4: A newer ring for a DIFFERENT `callId` in the same room survives a
        // successful `startOrJoinCall` for another call in that room.
        await store.startOrJoinCall(roomId: "room-a", isVideo: false, explicitCallId: "call-other-same-room")
        XCTAssertEqual(store.activeCall?.roomId, "room-a")
        XCTAssertEqual(store.activeCall?.callId, "call-other-same-room")
        XCTAssertEqual(store.incomingCall?.eventId, "evt-ring-c")
        await store.leaveActiveCall()

        // Round 12 Finding #3: Manual join for `"call-1"` preserves a same-room ring with
        // `callId: ""` whose `memberEventId` resolves to `"call-2"`.
        mockClient.rooms[0].activeCallId = "call-2"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-r12-call2", callId: "call-2")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "",
                isVideo: false,
                eventId: "evt-r12-empty-callid",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-r12-call2"
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-r12-empty-callid")
        await store.startOrJoinCall(roomId: "room-a", isVideo: false, explicitCallId: "call-1")
        XCTAssertEqual(store.activeCall?.callId, "call-1")
        XCTAssertEqual(store.incomingCall?.eventId, "evt-r12-empty-callid")
        await store.leaveActiveCall()
        // Clean up `room-a`/`room-b` call state for remaining assertions.
        mockClient.rooms[0].activeCallId = nil
        mockClient.rooms[0].activeCallParticipants = []
        mockClient.rooms[0].activeCallMemberships = []
        mockClient.rooms[1].activeCallId = nil
        mockClient.rooms[1].activeCallParticipants = []
        mockClient.rooms[1].activeCallMemberships = []
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))

        // Round 3 Finding #4: VC reset clears `pinnedSearchMessage`, `searchResults`, and
        // `isLoadingHistory` so a deleted search hit is never reinserted on `refreshCachedTimeline`.
        store.selectRoom("room-a")
        let hitMsg = FfiTimelineItem(
            id: "evt-hit-old",
            matrixEventId: "$evt-hit-old",
            roomId: "room-a",
            senderId: "actor-vc",
            senderName: "Assistant",
            timestampMs: 500,
            bodyPlain: "old secret",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "old secret")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.selectSearchHit(FfiSearchHit(
            roomId: "room-a",
            message: hitMsg,
            rank: 1.0,
            eventsBefore: [],
            eventsAfter: []
        ))
        XCTAssertTrue(store.timeline.contains(where: { $0.id == "evt-hit-old" }))
        store.isLoadingHistory = true
        let resetOk = await store.resetVirtualContributorConversation(roomId: "room-a")
        XCTAssertTrue(resetOk)
        XCTAssertFalse(store.isLoadingHistory)
        XCTAssertNil(store.searchResults)
        XCTAssertFalse(store.timeline.contains(where: { $0.id == "evt-hit-old" }))

        // Round 3 Finding #7: Own cross-device decline (`declinerId == myActorId`) dismisses
        // my incoming Group ring.
        mockClient.myProfileResult = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "user",
            kind: .user,
            handle: "me",
            displayName: "Me",
            tagline: nil,
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: nil,
            lastName: nil,
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: false)
        )
        await store.loadMyProfile(silent: true)
        let myId = try XCTUnwrap(store.myActorId)
        mockClient.rooms[0].activeCallId = "call-own-decline"
        mockClient.rooms[0].activeCallParticipants = ["actor-peer"]
        mockClient.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-peer", eventId: "$mem-own-decline", callId: "call-own-decline")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mockClient.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-a",
                callerId: "actor-peer",
                callerName: "Polina",
                callId: "call-own-decline",
                isVideo: true,
                eventId: "evt-own-decline",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-own-decline"
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-own-decline")
        store.handleCoreEvent(
            .callDeclined(
                roomId: "room-a",
                declinerId: myId,
                notificationEventId: "evt-own-decline",
                callId: "call-own-decline"
            )
        )
        XCTAssertNil(store.incomingCall)

        // Round 4 Finding #1: `leaveActiveCall()` while `joinCall` is still in flight
        // (`joinToken == nil`) MUST NOT call unconditional `leaveCall(roomUuid:)`; once `joinCall`
        // resolves, its stale-rollback branch calls `leaveCallAttempt(roomUuid:joinToken:)`.
        mockClient.leftCalls.removeAll()
        mockClient.leftCallAttempts.removeAll()
        let pendingJoinGate = AsyncGate()
        mockClient.joinCallGate = pendingJoinGate
        let pendingJoinTask = Task {
            await store.startOrJoinCall(roomId: "room-a", isVideo: false)
        }
        await pendingJoinGate.waitUntilEntered()
        XCTAssertEqual(store.activeCall?.roomId, "room-a")
        XCTAssertNil(store.activeCall?.joinToken)
        await store.leaveActiveCall()
        XCTAssertTrue(mockClient.leftCalls.isEmpty)
        XCTAssertNil(store.activeCall)
        mockClient.joinCallGate = nil
        await pendingJoinGate.release()
        await pendingJoinTask.value
        XCTAssertTrue(mockClient.leftCalls.isEmpty)
        XCTAssertEqual(mockClient.leftCallAttempts.count, 1)
        XCTAssertEqual(mockClient.leftCallAttempts[0].roomId, "room-a")

        // Round 4 Finding #7: An in-flight pre-reset `runMessageSearch` that completes after
        // `resetVirtualContributorConversation` MUST NOT repopulate `searchResults`.
        let preResetHit = FfiTimelineItem(
            id: "evt-pre-reset-search",
            matrixEventId: "$evt-pre-reset-search",
            roomId: "room-a",
            senderId: "actor-vc",
            senderName: "VC",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "VC",
            senderAvatarColorIndex: 1,
            timestampMs: nowMs - 5_000,
            bodyPlain: "pre-reset secret",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.searchResults = FfiSearchResults(
            hits: [
                FfiSearchHit(
                    roomId: "room-a",
                    message: preResetHit,
                    rank: 1.0,
                    eventsBefore: [],
                    eventsAfter: []
                )
            ],
            approximateCount: 1,
            nextBatch: nil
        )
        let searchGate = AsyncGate()
        mockClient.searchMessagesGate = searchGate
        let searchTask = Task {
            await store.runMessageSearch(term: "pre-reset", scopedToCurrentRoom: false)
        }
        await searchGate.waitUntilEntered()
        XCTAssertTrue(store.isSearching)
        let resetOk2 = await store.resetVirtualContributorConversation(roomId: "room-a")
        XCTAssertTrue(resetOk2)
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.searchResults)
        mockClient.searchMessagesGate = nil
        await searchGate.release()
        await searchTask.value
        XCTAssertFalse(store.isSearching)
        XCTAssertNil(store.searchResults)

        // Round 14 Finding #2: Optimistic mic toggle + non-blocking disable while enable is
        // stalled on `setMicrophone(enabled: true)`.
        await store.startOrJoinCall(roomId: "room-a", isVideo: false)
        XCTAssertTrue(store.isCallMicEnabled)
        await store.toggleCallMic()
        XCTAssertFalse(store.isCallMicEnabled)
        mockTransport.setMicrophoneCalls.removeAll()
        let micEnableGate = AsyncGate()
        mockTransport.setMicrophoneEnableGate = micEnableGate
        let enableMicTask = Task {
            await store.toggleCallMic()
        }
        await micEnableGate.waitUntilEntered()
        // UI flips to ON immediately before publish completes:
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertEqual(mockTransport.setMicrophoneCalls, [true])
        // Tapping toggle again immediately invokes `setMicrophone(enabled: false)` without
        // waiting for the stalled enable:
        await store.toggleCallMic()
        XCTAssertFalse(store.isCallMicEnabled)
        XCTAssertEqual(mockTransport.setMicrophoneCalls, [true, false])
        // Releasing the stalled enable MUST NOT flip `isCallMicEnabled` back to `true`:
        mockTransport.setMicrophoneEnableGate = nil
        await micEnableGate.release()
        await enableMicTask.value
        XCTAssertFalse(store.isCallMicEnabled)

        // Round 15 Finding #1: 3-toggle `ON -> OFF -> ON` sequence — first ON held open, then OFF,
        // then second ON completes, then first ON unwinds -> final state MUST stay ON!
        mockTransport.setMicrophoneCalls.removeAll()
        let firstOnGate = AsyncGate()
        mockTransport.setMicrophoneEnableGate = firstOnGate
        let firstOnTask = Task {
            await store.toggleCallMic() // ON #1 (held open)
        }
        await firstOnGate.waitUntilEntered()
        XCTAssertTrue(store.isCallMicEnabled)
        await store.toggleCallMic() // OFF
        XCTAssertFalse(store.isCallMicEnabled)
        mockTransport.setMicrophoneEnableGate = nil
        await store.toggleCallMic() // ON #2 (completes immediately)
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertTrue(mockTransport.isMicEnabled)
        // Now unwind stale ON #1 -> MUST NOT mute or turn OFF the active ON #2!
        await firstOnGate.release()
        await firstOnTask.value
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertTrue(mockTransport.isMicEnabled)
        XCTAssertEqual(mockTransport.setMicrophoneCalls, [true, false, true])
        await store.leaveActiveCall()

        // Round 16 & 17 Finding #1: Single-runner `CallTrackMuteSerializer` reconciles
        // `ON -> OFF (held) -> ON -> OFF (while compensating unmute is held)` with ZERO overlap,
        // ending cleanly with `isMuted == true`!
        let muteSerializer = CallTrackMuteSerializer()
        let mockPub = MockMutablePublication()
        let muteGate = AsyncGate()
        let unmuteGate = AsyncGate()
        mockPub.muteGate = muteGate
        mockPub.unmuteGate = unmuteGate
        let muteTask1 = Task {
            try? await muteSerializer.reconcile(targets: [mockPub], desiredMuted: true)
        }
        await muteGate.waitUntilEntered()
        // While `mute()` #1 is awaiting track stop (`isMuted` is still `false`), user toggles ON:
        let unmuteTask1 = Task {
            try? await muteSerializer.reconcile(targets: [mockPub], desiredMuted: false)
        }
        mockPub.muteGate = nil
        await muteGate.release()
        // Single-runner loop now runs compensating `unmute()` — hold it at `unmuteGate`:
        await unmuteGate.waitUntilEntered()
        // While compensating `unmute()` is suspended, user toggles OFF again:
        let muteTask2 = Task {
            try? await muteSerializer.reconcile(targets: [mockPub], desiredMuted: true)
        }
        mockPub.unmuteGate = nil
        await unmuteGate.release()
        await muteTask1.value
        await unmuteTask1.value
        await muteTask2.value
        XCTAssertTrue(mockPub.isMuted)

        // Round 18 Finding #1: `reset()` while an old runner is suspended MUST NOT allow the old
        // runner's `defer` to clear a replacement runner's handle.
        let oldPub = MockMutablePublication()
        let oldResetGate = AsyncGate()
        oldPub.muteGate = oldResetGate
        let oldRunnerTask = Task {
            try? await muteSerializer.reconcile(targets: [oldPub], desiredMuted: true)
        }
        await oldResetGate.waitUntilEntered()
        muteSerializer.reset()
        let newPub = MockMutablePublication()
        let newResetGate = AsyncGate()
        newPub.muteGate = newResetGate
        let newRunnerTask = Task {
            try? await muteSerializer.reconcile(targets: [newPub], desiredMuted: true)
        }
        await newResetGate.waitUntilEntered()
        // Release old runner first; its `defer` must NOT clear `newRunnerTask`'s handle!
        oldPub.muteGate = nil
        await oldResetGate.release()
        await oldRunnerTask.value
        // Queue ON on `newPub` while `newRunnerTask` is still held — must reconcile cleanly!
        let newUnmuteTask = Task {
            try? await muteSerializer.reconcile(targets: [newPub], desiredMuted: false)
        }
        newPub.muteGate = nil
        await newResetGate.release()
        await newRunnerTask.value
        await newUnmuteTask.value
        XCTAssertFalse(newPub.isMuted)

        // Round 19 Finding #2: A retired runner throwing after `reset()` MUST NOT pollute
        // `lastStepError` or fail a replacement room's mute call!
        let throwingOldPub = MockMutablePublication()
        let throwingOldGate = AsyncGate()
        throwingOldPub.muteGate = throwingOldGate
        throwingOldPub.muteErrorAfterGate = FfiError.Network(message: "old room mute failed")
        let throwingOldTask = Task {
            try? await muteSerializer.reconcile(targets: [throwingOldPub], desiredMuted: true)
        }
        await throwingOldGate.waitUntilEntered()
        muteSerializer.reset()
        let replacementPub = MockMutablePublication()
        let replacementGate = AsyncGate()
        replacementPub.muteGate = replacementGate
        var replacementThrew = false
        let replacementTask = Task {
            do {
                try await muteSerializer.reconcile(targets: [replacementPub], desiredMuted: true)
            } catch {
                replacementThrew = true
            }
        }
        await replacementGate.waitUntilEntered()
        // Release old throwing runner while replacement is in flight:
        throwingOldPub.muteGate = nil
        await throwingOldGate.release()
        await throwingOldTask.value
        // Now release replacement runner -> MUST succeed without throwing!
        replacementPub.muteGate = nil
        await replacementGate.release()
        await replacementTask.value
        XCTAssertFalse(replacementThrew)
        XCTAssertTrue(replacementPub.isMuted)

        // Round 24 Finding #1: Per-target serial loops ensure that when `pubA.mute()` is stalled
        // on an `AsyncGate`, `reconcile(targets: [pubA, pubB], desiredMuted: true)` still mutes
        // live `pubB` immediately without waiting behind `pubA` — and `isEligible` skips retired targets!
        let pubA = MockMutablePublication()
        let pubB = MockMutablePublication()
        let pubAGate = AsyncGate()
        pubA.muteGate = pubAGate
        var retiredIds = Set<ObjectIdentifier>()
        let multiTask = Task {
            try? await muteSerializer.reconcile(
                targets: [pubA, pubB],
                desiredMuted: true,
                isEligible: { !retiredIds.contains(ObjectIdentifier($0)) }
            )
        }
        await pubAGate.waitUntilEntered()
        // Yield briefly so `pubB`'s independent per-target loop runs while `pubA` is still gated.
        for _ in 0..<20 where !pubB.isMuted {
            await Task.yield()
        }
        XCTAssertTrue(pubB.isMuted, "Live sibling pubB must mute immediately without waiting for stalled pubA")
        XCTAssertFalse(pubA.isMuted, "pubA is still stalled at pubAGate")
        // Mark `pubA` retired before releasing `pubAGate` and queueing an unmute on both:
        retiredIds.insert(ObjectIdentifier(pubA))
        pubA.muteGate = nil
        await pubAGate.release()
        await multiTask.value
        try? await muteSerializer.reconcile(
            targets: [pubA, pubB],
            desiredMuted: false,
            isEligible: { !retiredIds.contains(ObjectIdentifier($0)) }
        )
        XCTAssertTrue(pubA.isMuted, "Retired pubA must be skipped by isEligible and stay muted")
        XCTAssertFalse(pubB.isMuted, "Eligible pubB must unmute cleanly")

        // Round 25 Finding #1: If `retiringFailPub.mute()` fails while `liveSiblingPub.mute()` is
        // still held on an `AsyncGate`, and `retiringFailPub` becomes ineligible before `liveSiblingPub`
        // completes cleanly, `reconcile(...)` MUST NOT throw the stale retired target's error!
        let retiringFailPub = MockMutablePublication()
        let liveSiblingPub = MockMutablePublication()
        let retiringFailGate = AsyncGate()
        let liveSiblingGate = AsyncGate()
        retiringFailPub.muteGate = retiringFailGate
        retiringFailPub.muteErrorAfterGate = FfiError.Network(message: "retiring duplicate mute failed")
        liveSiblingPub.muteGate = liveSiblingGate
        var retiredErrorIds = Set<ObjectIdentifier>()
        var multiReconcileThrew = false
        let errorFilterTask = Task {
            do {
                try await muteSerializer.reconcile(
                    targets: [retiringFailPub, liveSiblingPub],
                    desiredMuted: true,
                    isEligible: { !retiredErrorIds.contains(ObjectIdentifier($0)) }
                )
            } catch {
                multiReconcileThrew = true
            }
        }
        await retiringFailGate.waitUntilEntered()
        await liveSiblingGate.waitUntilEntered()
        // Release `retiringFailPub` so it fails while `liveSiblingPub` is still held:
        retiringFailPub.muteGate = nil
        await retiringFailGate.release()
        for _ in 0..<20 {
            await Task.yield()
        }
        // Retire `retiringFailPub` BEFORE releasing `liveSiblingPub` (which succeeds):
        retiredErrorIds.insert(ObjectIdentifier(retiringFailPub))
        liveSiblingPub.muteGate = nil
        await liveSiblingGate.release()
        await errorFilterTask.value
        XCTAssertFalse(multiReconcileThrew, "Retired target's failure must not fail reconcile when live sibling succeeds")
        XCTAssertTrue(liveSiblingPub.isMuted)

        // Round 26 & 27 Finding #1/#2: Deterministic gated retry regression tests:
        // (a) `retryPubA.mute()` fails once while `retryPubB.mute()` is held on `retryGateB` ->
        //     concurrent retry succeeds (`retryPubA.isMuted == true`) -> release `retryGateB` ->
        //     original batch returns WITHOUT throwing and both are muted!
        let retryPubA = MockMutablePublication()
        let retryPubB = MockMutablePublication()
        let retryGateA = AsyncGate()
        let retryGateAFinished = AsyncGate()
        let retryGateB = AsyncGate()
        defer {
            Task {
                await retryGateA.release()
                await retryGateB.release()
            }
        }
        retryPubA.muteGate = retryGateA
        retryPubA.muteFinishedGate = retryGateAFinished
        retryPubA.muteErrorAfterGate = FfiError.Network(message: "transient first mute error")
        retryPubB.muteGate = retryGateB
        var batchThrewAfterRetry = false
        let batchTask = Task {
            do {
                try await muteSerializer.reconcile(targets: [retryPubA, retryPubB], desiredMuted: true)
            } catch {
                batchThrewAfterRetry = true
            }
        }
        await retryGateA.waitUntilEntered()
        await retryGateB.waitUntilEntered()
        retryPubA.muteGate = nil
        await retryGateA.release()
        await retryGateAFinished.waitUntilReleased()
        retryPubA.muteFinishedGate = nil
        retryPubA.muteErrorAfterGate = nil
        try await muteSerializer.reconcile(targets: [retryPubA], desiredMuted: true)
        XCTAssertTrue(retryPubA.isMuted)
        retryPubB.muteGate = nil
        await retryGateB.release()
        await batchTask.value
        XCTAssertFalse(batchThrewAfterRetry, "Superseded transient error must not fail batch after retry succeeded")
        XCTAssertTrue(retryPubA.isMuted)
        XCTAssertTrue(retryPubB.isMuted)

        // (b) `failRetryPubA.mute()` fails once while `failRetryPubB.mute()` is held on `failRetryGateB` ->
        //     concurrent retry ALSO fails (`failRetryPubA.isMuted == false`) -> release `failRetryGateB` ->
        //     original batch MUST throw the latest retry error!
        let failRetryPubA = MockMutablePublication()
        let failRetryPubB = MockMutablePublication()
        let failRetryGateA = AsyncGate()
        let failRetryGateAFinished = AsyncGate()
        let failRetryGateB = AsyncGate()
        defer {
            Task {
                await failRetryGateA.release()
                await failRetryGateB.release()
            }
        }
        failRetryPubA.muteGate = failRetryGateA
        failRetryPubA.muteFinishedGate = failRetryGateAFinished
        failRetryPubA.muteErrorAfterGate = FfiError.Network(message: "first mute error")
        failRetryPubB.muteGate = failRetryGateB
        var failedRetryBatchError: String?
        let failBatchTask = Task {
            do {
                try await muteSerializer.reconcile(targets: [failRetryPubA, failRetryPubB], desiredMuted: true)
            } catch {
                failedRetryBatchError = "\(error)"
            }
        }
        await failRetryGateA.waitUntilEntered()
        await failRetryGateB.waitUntilEntered()
        failRetryPubA.muteGate = nil
        await failRetryGateA.release()
        await failRetryGateAFinished.waitUntilReleased()
        failRetryPubA.muteFinishedGate = nil
        failRetryPubA.muteErrorAfterGate = nil
        failRetryPubA.nextMuteError = FfiError.Network(message: "second retry mute error")
        _ = try? await muteSerializer.reconcile(targets: [failRetryPubA], desiredMuted: true)
        XCTAssertFalse(failRetryPubA.isMuted)
        failRetryPubB.muteGate = nil
        await failRetryGateB.release()
        await failBatchTask.value
        XCTAssertEqual(failedRetryBatchError, "\(FfiError.Network(message: "second retry mute error"))")
        XCTAssertTrue(failRetryPubB.isMuted)

        // Round 28 & 29: Deterministic `onBeforeWait`-synchronized tests (zero `Task.yield()` spins!):
        // (1) Late-retry test: after `fpGateB` is released, wait until `onBeforeWait` fires AFTER
        //     `fpPubB.isMuted == true`, proving the batch processed B's completion and re-entered
        //     `waitForStateChange()` specifically for A's held retry; then release `fpRetryGateA`
        //     (failing) and assert the batch throws!
        let fpPubA = MockMutablePublication()
        let fpPubB = MockMutablePublication()
        let fpGateA1 = AsyncGate()
        let fpGateA1Finished = AsyncGate()
        let fpRetryGateA = AsyncGate()
        let fpGateB = AsyncGate()
        let fpDecisionGate = AsyncGate()
        defer {
            Task {
                await fpGateA1.release()
                await fpRetryGateA.release()
                await fpGateB.release()
                await fpDecisionGate.release()
            }
        }
        fpPubA.muteGate = fpGateA1
        fpPubA.muteFinishedGate = fpGateA1Finished
        fpPubA.muteErrorAfterGate = FfiError.Network(message: "fixpoint first error")
        fpPubB.muteGate = fpGateB
        var fpBatchCompleted = false
        var fpBatchError: String?
        let fpBatchTask = Task {
            defer {
                fpBatchCompleted = true
                Task { await fpDecisionGate.release() }
            }
            do {
                try await muteSerializer.reconcile(
                    targets: [fpPubA, fpPubB],
                    desiredMuted: true,
                    onBeforeWait: {
                        if fpPubB.isMuted {
                            Task { await fpDecisionGate.release() }
                        }
                    }
                )
            } catch {
                fpBatchError = "\(error)"
            }
        }
        await fpGateA1.waitUntilEntered()
        await fpGateB.waitUntilEntered()
        fpPubA.muteGate = nil
        await fpGateA1.release()
        await fpGateA1Finished.waitUntilReleased()
        fpPubA.muteFinishedGate = nil
        // Start retry on `fpPubA` held on `fpRetryGateA` while `fpPubB` is still held:
        fpPubA.muteGate = fpRetryGateA
        fpPubA.muteErrorAfterGate = FfiError.Network(message: "fixpoint retry error")
        let fpRetryTask = Task {
            _ = try? await muteSerializer.reconcile(targets: [fpPubA], desiredMuted: true)
        }
        await fpRetryGateA.waitUntilEntered()
        // Release `fpPubB` and wait until `fpBatchTask` either re-enters `onBeforeWait` after
        // `fpPubB.isMuted == true` OR exits early (in which case `fpBatchCompleted == true` fails
        // the assertion immediately instead of hanging):
        fpPubB.muteGate = nil
        await fpGateB.release()
        await fpDecisionGate.waitUntilReleased()
        XCTAssertTrue(fpPubB.isMuted)
        XCTAssertFalse(fpBatchCompleted, "Original batch must wait for in-flight retry on fpPubA before returning")
        // Now release `fpRetryGateA` (failing): original batch finishes and throws the retry error!
        fpPubA.muteGate = nil
        await fpRetryGateA.release()
        await fpRetryTask.value
        await fpBatchTask.value
        XCTAssertTrue(fpBatchCompleted)
        XCTAssertEqual(fpBatchError, "\(FfiError.Network(message: "fixpoint retry error"))")

        // (2) Stalled-retiring-A + failing-B test: `stalledA.mute()` is held on `stalledGateA`
        //     (NEVER released during the assertion!), `failingB.mute()` fails -> retire `stalledA`
        //     (`isEligible = false`) + `notifyStateChanged()` -> assert `reconcile(...)` IMMEDIATELY
        //     throws `failingB`'s error even while `stalledGateA` is STILL closed!
        let stalledA = MockMutablePublication()
        let failingB = MockMutablePublication()
        let stalledGateA = AsyncGate()
        let failingGateB = AsyncGate()
        let failingBFinished = AsyncGate()
        defer {
            Task {
                await stalledGateA.release()
                await failingGateB.release()
            }
        }
        stalledA.muteGate = stalledGateA
        failingB.muteGate = failingGateB
        failingB.muteFinishedGate = failingBFinished
        failingB.muteErrorAfterGate = FfiError.Network(message: "live sibling B mute failed")
        var retiredStalledIds = Set<ObjectIdentifier>()
        var stalledBatchError: String?
        let stalledBatchTask = Task {
            do {
                try await muteSerializer.reconcile(
                    targets: [stalledA, failingB],
                    desiredMuted: true,
                    isEligible: { !retiredStalledIds.contains(ObjectIdentifier($0)) }
                )
            } catch {
                stalledBatchError = "\(error)"
            }
        }
        await stalledGateA.waitUntilEntered()
        await failingGateB.waitUntilEntered()
        // Let `failingB` fail while `stalledA` remains stalled at `stalledGateA`:
        failingB.muteGate = nil
        await failingGateB.release()
        await failingBFinished.waitUntilReleased()
        failingB.muteFinishedGate = nil
        // Retire `stalledA` and notify serializer while `stalledGateA` is STILL closed:
        retiredStalledIds.insert(ObjectIdentifier(stalledA))
        muteSerializer.notifyStateChanged()
        // `stalledBatchTask` MUST wake immediately and surface `failingB`'s error without waiting for `stalledGateA`!
        await stalledBatchTask.value
        XCTAssertEqual(stalledBatchError, "\(FfiError.Network(message: "live sibling B mute failed"))")
        XCTAssertFalse(stalledA.isMuted, "stalledGateA was still closed when failingB's error surfaced")

        // Round 16 & 17 Finding #2: Toggling camera OFF while `client.joinCall(...)` is still in
        // flight preserves `enableMic == true` AND passes `enableVideo == false` to `connect(...)`!
        let joinCameraGate = AsyncGate()
        mockClient.joinCallGate = joinCameraGate
        let joinVideoTask = Task {
            await store.startOrJoinCall(roomId: "room-a", isVideo: true)
        }
        await joinCameraGate.waitUntilEntered()
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertTrue(store.isCallCameraEnabled)
        await store.toggleCallCamera()
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertFalse(store.isCallCameraEnabled)
        mockClient.joinCallGate = nil
        await joinCameraGate.release()
        await joinVideoTask.value
        XCTAssertEqual(mockTransport.lastConnectEnableMic, true)
        XCTAssertEqual(mockTransport.lastConnectEnableVideo, false)
        XCTAssertTrue(store.isCallMicEnabled)
        XCTAssertFalse(store.isCallCameraEnabled)

        // Round 16 Finding #3: A failed/cancelled superseded screen-share attempt after switching
        // to source B NEVER sets `errorBanner` on the replacement share!
        store.errorBanner = nil
        let shareAGate = AsyncGate()
        mockTransport.startScreenShareGate = shareAGate
        mockTransport.startScreenShareErrorAfterGate = FfiError.Network(message: "stalled source A")
        let sourceA = ScreenShareSourceDescriptor(id: "src-a", kind: .display, title: "Source A")
        let sourceB = ScreenShareSourceDescriptor(id: "src-b", kind: .window, title: "Source B")
        let shareOpts = ScreenShareOptions(includeSystemAudio: false, showCursor: true, optimization: .sharpText)
        let shareATask = Task {
            await store.startScreenShare(source: sourceA, options: shareOpts)
        }
        await shareAGate.waitUntilEntered()
        // Switch to Source B (succeeds cleanly):
        mockTransport.startScreenShareGate = nil
        mockTransport.startScreenShareErrorAfterGate = nil
        await store.startScreenShare(source: sourceB, options: shareOpts)
        XCTAssertEqual(store.activeScreenShareSource?.id, "src-b")
        // Now release Source A's stalled failure -> MUST NOT overwrite `errorBanner`!
        await shareAGate.release()
        await shareATask.value
        XCTAssertNil(store.errorBanner)
        XCTAssertEqual(store.activeScreenShareSource?.id, "src-b")
        await store.leaveActiveCall()

        await store.signOut()
    }

    func testWPM3bThreadDraftsMarkUnreadForwardMediaProgressAndUrlLinks() async {
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-a",
                matrixRoomId: "!a:alkem.io",
                kind: .direct,
                title: "Alice",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessagePreview: "Hello",
                lastMessageTsMs: 1_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!b:alkem.io",
                kind: .group,
                title: "Engineering",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessagePreview: "Standup",
                lastMessageTsMs: 2_000,
                isPinned: false,
                isMuted: true,
                isArchived: false,
                draftText: nil
            ),
        ]
        let sentMsg = FfiTimelineItem(
            id: "evt-1",
            matrixEventId: "$evt1",
            roomId: "room-a",
            senderId: "actor-alice",
            senderName: "Alice",
            timestampMs: 1_000,
            bodyPlain: "Check https://alkem.io and https://docs.alkem.io",
            bodyHtml: nil,
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Check "),
                    .link(label: "Alkemio", url: "https://alkem.io"),
                    .text(text: " and "),
                    .link(label: "Docs", url: "https://docs.alkem.io"),
                    .spoiler(text: "https://secret.example.com"),
                    .code(code: "https://code.example.com"),
                ]),
                .codeBlock(language: "bash", code: "curl https://block.example.com"),
            ],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let redactedMsg = FfiTimelineItem(
            id: "evt-redacted",
            matrixEventId: "$evtR",
            roomId: "room-a",
            senderId: "actor-alice",
            senderName: "Alice",
            timestampMs: 1_100,
            bodyPlain: "https://redacted.example.com",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: true,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-a"] = [sentMsg, redactedMsg]

        mockClient.restoreResult = true
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            clientFactory: { _, _ in mockClient }
        )
        await store.bootstrap()
        store.selectRoom("room-a")

        // 1. URL extraction (3.3): extracts both public links and excludes spoiler/code/redacted links.
        XCTAssertEqual(sentMsg.extractedHttpURLs, ["https://alkem.io", "https://docs.alkem.io"])
        XCTAssertTrue(redactedMsg.extractedHttpURLs.isEmpty)

        // 2. Persistent per-thread drafts (1.4): saved to Rust SQLite and reloaded on fresh store.
        store.openThread(rootMessageId: "evt-1")
        store.onThreadComposerTextChanged("Persisted thread thought")
        store.toggleInspector(.none) // flushes immediately to Rust SQLite
        XCTAssertEqual(mockClient.storedThreadDrafts["room-a|evt-1"], "Persisted thread thought")

        let restartedStore = MessengerStore(
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            clientFactory: { _, _ in mockClient }
        )
        await restartedStore.bootstrap()
        restartedStore.selectRoom("room-a")
        restartedStore.openThread(rootMessageId: "evt-1")
        XCTAssertEqual(restartedStore.threadComposerText, "Persisted thread thought")
        await restartedStore.signOut()
        mockClient.restoreResult = true

        // 3. Mark chat as unread (6.5) + Finding #10 (Forward destination list stays unfiltered):
        XCTAssertEqual(store.totalUnmutedUnreadCount, 0)
        await store.setMarkedUnread(roomId: "room-a", markedUnread: true)
        await store.setMarkedUnread(roomId: "room-b", markedUnread: true) // muted
        XCTAssertEqual(store.totalUnmutedUnreadCount, 1)
        XCTAssertEqual(store.dockBadgeLabel, "1")
        store.selectFilter(.unread)
        XCTAssertEqual(Set(store.rooms.map(\.id)), Set(["room-a", "room-b"]))
        await store.setMarkedUnread(roomId: "room-a", markedUnread: false)
        XCTAssertEqual(store.totalUnmutedUnreadCount, 0)
        XCTAssertNil(store.dockBadgeLabel)
        // While filtered to `.unread`, `store.rooms` only has `room-b`, but `allForwardableRooms`
        // MUST still include BOTH `room-a` and `room-b` (Finding #10):
        XCTAssertEqual(store.rooms.map(\.id), ["room-b"])
        XCTAssertEqual(Set(store.allForwardableRooms.map(\.id)), Set(["room-a", "room-b"]))
        store.selectFilter(.all)

        // Finding #8: Sidebar "Mark as Read" on an INACTIVE room with `unreadCount > 0` and empty
        // local cache resolves `room.lastMessageId`, checks `markRead` success, and invokes
        // `onRoomMarkedRead` ONLY after refreshed state confirms `unreadCount == 0 && !isMarkedUnread`.
        var clearedNotifRooms: [String] = []
        store.onRoomMarkedRead = { clearedNotifRooms.append($0) }
        mockClient.rooms[1].unreadCount = 3
        mockClient.rooms[1].isMarkedUnread = false
        mockClient.rooms[1].lastMessageId = "evt-b-latest"
        mockClient.timelines["room-b"] = [] // empty local cache
        store.refreshCachedRooms()
        // Failure path: `markRead` fails -> `onRoomMarkedRead` MUST NOT fire and `setRoomMarkedUnread(false)`
        // MUST NOT be called when a receipt target exists (Finding #3)!
        let markedUnreadCallsBefore = mockClient.markedUnreadCalls.count
        mockClient.markReadError = FfiError.Network(message: "offline")
        await store.setMarkedUnread(roomId: "room-b", markedUnread: false)
        XCTAssertTrue(clearedNotifRooms.isEmpty, "Failed markRead must not clear delivered notifications")
        XCTAssertEqual(mockClient.markedUnreadCalls.count, markedUnreadCallsBefore, "Must not bypass fenced markRead with setRoomMarkedUnread(false)")
        // Success path: `markRoomAsRead` succeeds and clears unread -> `onRoomMarkedRead` fires without extra setRoomMarkedUnread!
        mockClient.markReadError = nil
        mockClient.rooms[1].unreadCount = 0
        mockClient.rooms[1].isMarkedUnread = false
        await store.setMarkedUnread(roomId: "room-b", markedUnread: false)
        XCTAssertTrue(mockClient.markRoomAsReadCalls.contains("room-b"))
        XCTAssertEqual(mockClient.markedUnreadCalls.count, markedUnreadCallsBefore, "Authoritative markRoomAsRead owns clearing isMarkedUnread")
        XCTAssertEqual(clearedNotifRooms, ["room-b"])

        // Finding #5: Pending debounced thread draft flushes to SQLite on `shutdown()`, AND
        // `resetVirtualContributorConversation` evicts in-memory + pending debounced thread drafts!
        store.openThread(rootMessageId: "evt-1")
        store.onThreadComposerTextChanged("Unsaved debounced thread draft")
        try? await store.shutdown()
        XCTAssertEqual(mockClient.storedThreadDrafts["room-a|evt-1"], "Unsaved debounced thread draft")
        store.onThreadComposerTextChanged("Pending pre-reset thread draft")
        mockClient.storedThreadDrafts.removeValue(forKey: "room-a|evt-1")
        _ = await store.resetVirtualContributorConversation(roomId: "room-a")
        try? await store.shutdown()
        XCTAssertNil(mockClient.storedThreadDrafts["room-a|evt-1"], "Pending thread draft must be evicted on room reset")

        // Finding #1, #2, #3: Media submit captures monotonic `clearDraftRev`, reopening a thread
        // while attachment send is in flight does NOT resurrect the submitted caption from SQLite,
        // and a stale failed send from before room reset NEVER overwrites a post-reset draft!
        let tempMedia = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-test-\(UUID().uuidString).txt")
        try? Data("hello".utf8).write(to: tempMedia)
        defer { try? FileManager.default.removeItem(at: tempMedia) }
        store.toggleInspector(.none)
        store.selectRoom("room-a")
        store.stageAttachments(urls: [tempMedia], targetRoomId: "room-a")
        store.onComposerTextChanged("Caption to clear atomically")
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.last?.clearDraftRev, mockClient.savedDraftRevs["room-a"])
        XCTAssertNotNil(mockClient.sentMediaRequests.last?.clearDraftRev)

        mockClient.storedThreadDrafts["room-a|evt-1"] = "Durable thread caption"
        store.openThread(rootMessageId: "evt-1")
        store.stageAttachments(urls: [tempMedia], targetRoomId: "room-a", threadRootId: "evt-1")
        let mediaSendGate = AsyncGate()
        mockClient.sendMediaGate = mediaSendGate
        defer { Task { await mediaSendGate.release() } }
        let threadMediaTask = Task {
            await store.sendThreadReply()
        }
        await mediaSendGate.waitUntilEntered()
        // While `sendMediaFile` is in flight:
        // (a) Durable SQLite thread draft stays intact until Rust commits outbox.
        XCTAssertEqual(mockClient.storedThreadDrafts["room-a|evt-1"], "Durable thread caption")
        // (b) Closing & reopening the thread MUST NOT resurrect the in-flight caption from SQLite (#2)!
        store.toggleInspector(.none)
        store.openThread(rootMessageId: "evt-1")
        XCTAssertEqual(store.threadComposerText, "", "Reopening thread mid-send must not resurrect submitted caption")
        mockClient.sendMediaGate = nil
        await mediaSendGate.release()
        await threadMediaTask.value
        XCTAssertEqual(mockClient.sentMediaRequests.last?.clearDraftRev, mockClient.storedThreadDraftRevs["room-a|evt-1"])

        // Finding #3: Stale failed thread media send from before room reset must NOT restore draft!
        mockClient.storedThreadDrafts["room-a|evt-1"] = "Pre-reset failed caption"
        store.toggleInspector(.none)
        store.openThread(rootMessageId: "evt-1")
        store.stageAttachments(urls: [tempMedia], targetRoomId: "room-a", threadRootId: "evt-1")
        let preResetGate = AsyncGate()
        mockClient.sendMediaGate = preResetGate
        mockClient.sendMediaError = FfiError.Network(message: "pre-reset failure")
        defer { Task { await preResetGate.release() } }
        let preResetSendTask = Task {
            await store.sendThreadReply()
        }
        await preResetGate.waitUntilEntered()
        _ = await store.resetVirtualContributorConversation(roomId: "room-a")
        store.openThread(rootMessageId: "evt-1")
        mockClient.sendMediaGate = nil
        await preResetGate.release()
        await preResetSendTask.value
        mockClient.sendMediaError = nil
        XCTAssertEqual(store.threadComposerText, "", "Stale pre-reset failure must not restore draft into reset room")

        // Sidebar Mark as Read delegates authoritatively to Rust `client.markRoomAsRead(roomUuid:)`,
        // dismissing notifications and unread divider ONLY when Rust confirms `true`.
        mockClient.markRoomAsReadCalls.removeAll()
        clearedNotifRooms.removeAll()
        mockClient.rooms[0].unreadCount = 2
        mockClient.rooms[0].lastMessageId = "evt-a-server-latest"
        mockClient.timelines["room-a"] = [sentMsg]
        store.selectRoom("room-a")
        store.refreshCachedRooms()
        await store.setMarkedUnread(roomId: "room-a", markedUnread: false)
        XCTAssertEqual(mockClient.markRoomAsReadCalls, ["room-a"])
        XCTAssertEqual(clearedNotifRooms, ["room-a"])

        // When Rust `markRoomAsRead` returns `false` (e.g. preserved newer manual unread mark),
        // Swift MUST NOT invoke `onRoomMarkedRead`!
        clearedNotifRooms.removeAll()
        mockClient.rooms[0].unreadCount = 0
        mockClient.rooms[0].isMarkedUnread = true
        mockClient.preserveUnreadOnMarkReadForOlderTail = true
        mockClient.rooms[0].lastMessageId = "evt-a-preserved"
        store.refreshCachedRooms()
        await store.setMarkedUnread(roomId: "room-a", markedUnread: false)
        XCTAssertTrue(clearedNotifRooms.isEmpty, "Preserved manual isMarkedUnread must not dismiss notifications")
        mockClient.preserveUnreadOnMarkReadForOlderTail = false

        // 4. Forward message (5.7): forwards sent messages and rejects redacted/unsent.
        let fwdOk = await store.forwardMessage(sentMsg, to: "room-b")
        XCTAssertTrue(fwdOk)
        XCTAssertEqual(mockClient.forwardedMessages.count, 1)
        XCTAssertEqual(mockClient.forwardedMessages.first?.sourceRoom, "room-a")
        XCTAssertEqual(mockClient.forwardedMessages.first?.messageId, "evt-1")
        XCTAssertEqual(mockClient.forwardedMessages.first?.targetRoom, "room-b")
        let fwdRedacted = await store.forwardMessage(redactedMsg, to: "room-b")
        XCTAssertFalse(fwdRedacted)
        XCTAssertEqual(mockClient.forwardedMessages.count, 1)

        // 5. Media transfer progress & cancellation (2.5): upload progress + tracked download cancel.
        store.handleCoreEvent(
            .mediaTransferProgress(
                transferId: "echo-up-1",
                roomId: "room-a",
                mxcUri: nil,
                isUpload: true,
                bytesTransferred: 500,
                totalBytes: 1_000,
                done: false
            )
        )
        XCTAssertEqual(store.activeMediaTransfers["echo-up-1"]?.fractionCompleted, 0.5)
        let cancelUp = await store.cancelMediaTransfer(transferId: "echo-up-1")
        XCTAssertTrue(cancelUp)
        XCTAssertNil(store.activeMediaTransfers["echo-up-1"])
        XCTAssertEqual(mockClient.cancelledTransferIds, ["echo-up-1"])

        let dlGate = AsyncGate()
        mockClient.mediaFetchGate = dlGate
        defer { Task { await dlGate.release() } }
        let dlTask = Task {
            await store.resolveMediaURL(mxcUri: "mxc://alkem.io/video1", thumbWidth: nil, thumbHeight: nil)
        }
        await dlGate.waitUntilEntered()
        XCTAssertEqual(mockClient.trackedFetchTransferIds.count, 1)
        let dlTransferId = mockClient.trackedFetchTransferIds[0]
        store.handleCoreEvent(
            .mediaTransferProgress(
                transferId: dlTransferId,
                roomId: "room-a",
                mxcUri: "mxc://alkem.io/video1",
                isUpload: false,
                bytesTransferred: 250,
                totalBytes: 1_000,
                done: false
            )
        )
        XCTAssertEqual(
            store.activeDownloadProgress(mxcUri: "mxc://alkem.io/video1", thumbWidth: nil, thumbHeight: nil)?.fractionCompleted,
            0.25
        )
        let cancelDl = await store.cancelMediaDownload(mxcUri: "mxc://alkem.io/video1", thumbWidth: nil, thumbHeight: nil)
        XCTAssertTrue(cancelDl)
        XCTAssertTrue(mockClient.cancelledTransferIds.contains(dlTransferId))
        mockClient.mediaFetchGate = nil
        await dlGate.release()
        _ = await dlTask.value
        XCTAssertNil(store.activeDownloadProgress(mxcUri: "mxc://alkem.io/video1", thumbWidth: nil, thumbHeight: nil))

        await store.signOut()
    }

    func testWPM3bRound6FencedInFlightDraftsMultiFileResetRecencyAndUnreadToggleRace() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.restoreResult = true
        let roomA = FfiRoomSummary(
            id: "room-a",
            matrixRoomId: "!room-a:alkem.io",
            kind: .direct,
            title: "Alice",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessageId: "evt-stale-summary",
            lastMessagePreview: "Old",
            lastMessageTsMs: 1_000,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        let roomB = FfiRoomSummary(
            id: "room-b",
            matrixRoomId: "!room-b:alkem.io",
            kind: .group,
            title: "Beta",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        let roomEmpty = FfiRoomSummary(
            id: "room-empty",
            matrixRoomId: "!room-empty:alkem.io",
            kind: .direct,
            title: "Empty",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        mockClient.rooms = [roomA, roomB, roomEmpty]
        mockClient.rooms[2].isMarkedUnread = true

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-wpm3b-r6-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.bootstrap()
        store.selectRoom("room-a")

        let file1 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r6-1-\(UUID().uuidString).txt")
        let file2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r6-2-\(UUID().uuidString).txt")
        try Data("one".utf8).write(to: file1)
        try Data("two".utf8).write(to: file2)
        defer {
            try? FileManager.default.removeItem(at: file1)
            try? FileManager.default.removeItem(at: file2)
        }

        // Finding #1: Stale pre-reset thread media send finishing AFTER a post-reset send begins
        // MUST NOT decrement the post-reset send's in-flight suppression count.
        let gateGen0 = AsyncGate()
        let gateGen1 = AsyncGate()
        mockClient.sendMediaGateQueue = [gateGen0, gateGen1]
        defer {
            Task {
                await gateGen0.release()
                await gateGen1.release()
            }
        }
        store.openThread(rootMessageId: "evt-root")
        store.onThreadComposerTextChanged("Gen 0 caption")
        store.stageAttachments(urls: [file1], targetRoomId: "room-a", threadRootId: "evt-root")
        let gen0Task = Task { await store.sendThreadReply() }
        await gateGen0.waitUntilEntered()

        _ = await store.resetVirtualContributorConversation(roomId: "room-a")
        store.openThread(rootMessageId: "evt-root")
        store.onThreadComposerTextChanged("Gen 1 caption")
        store.stageAttachments(urls: [file2], targetRoomId: "room-a", threadRootId: "evt-root")
        let gen1Task = Task { await store.sendThreadReply() }
        await gateGen1.waitUntilEntered()

        // Finish stale gen 0 send while gen 1 is still in flight.
        await gateGen0.release()
        await gen0Task.value

        // Reopen thread while gen 1 is still in flight: gen 1's SQLite draft MUST stay suppressed!
        store.toggleInspector(.none)
        store.openThread(rootMessageId: "evt-root")
        XCTAssertEqual(
            store.threadComposerText,
            "",
            "Stale pre-reset send completion must not decrement post-reset thread draft suppression"
        )
        await gateGen1.release()
        await gen1Task.value

        // Finding #1 & #2: Multi-file batch passes `expectedMembershipGen`, aborts before sending
        // file #2 if the room resets mid-batch, AND cleans up remaining temporary clipboard files.
        mockClient.sentMediaRequests.removeAll()
        let tempClip1 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r7-clip1-\(UUID().uuidString).txt")
        let tempClip2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r7-clip2-\(UUID().uuidString).txt")
        try Data("clip1".utf8).write(to: tempClip1)
        try Data("clip2".utf8).write(to: tempClip2)
        defer {
            try? FileManager.default.removeItem(at: tempClip1)
            try? FileManager.default.removeItem(at: tempClip2)
        }
        let expectedBatchGen = try XCTUnwrap(mockClient.roomMembershipGen(roomUuid: "room-a"))
        let batchGate = AsyncGate()
        mockClient.sendMediaGate = batchGate
        defer { Task { await batchGate.release() } }
        store.toggleInspector(.none)
        store.stagePastedAttachments(
            [
                PastedAttachment(url: tempClip1, isTemporary: true),
                PastedAttachment(url: tempClip2, isTemporary: true)
            ],
            targetRoomId: "room-a",
            threadRootId: nil
        )
        let batchTask = Task { await store.submitComposerMessage() }
        await batchGate.waitUntilEntered()
        _ = await store.resetVirtualContributorConversation(roomId: "room-a")
        mockClient.sendMediaGate = nil
        await batchGate.release()
        await batchTask.value
        XCTAssertEqual(
            mockClient.sentMediaRequests.count,
            0,
            "Room reset mid-send must reject stale membershipGen and abort subsequent files"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: tempClip1.path),
            "Early batch abort must delete failed file #1 temporary clipboard file"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: tempClip2.path),
            "Early batch abort must delete remaining un-sent temporary clipboard files"
        )

        // Verify a normal send passes the exact current `expectedMembershipGen`.
        let currentGenBeforeNormal = try XCTUnwrap(mockClient.roomMembershipGen(roomUuid: "room-a"))
        XCTAssertGreaterThan(currentGenBeforeNormal, expectedBatchGen)
        store.stageAttachments(urls: [file1], targetRoomId: "room-a", threadRootId: nil)
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].expectedMembershipGen, currentGenBeforeNormal)

        // Finding #1 (Rust-side race): If Rust advances `membershipGen` BEFORE Swift learns of
        // the reset, file #2 fails with stale membership gen and cleans up temp files without re-staging.
        mockClient.sentMediaRequests.removeAll()
        let tempClip3 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r7-clip3-\(UUID().uuidString).txt")
        let tempClip4 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r7-clip4-\(UUID().uuidString).txt")
        try Data("clip3".utf8).write(to: tempClip3)
        try Data("clip4".utf8).write(to: tempClip4)
        defer {
            try? FileManager.default.removeItem(at: tempClip3)
            try? FileManager.default.removeItem(at: tempClip4)
        }
        let rustRaceGate = AsyncGate()
        mockClient.sendMediaGateQueue = [rustRaceGate]
        defer { Task { await rustRaceGate.release() } }
        store.stagePastedAttachments(
            [
                PastedAttachment(url: tempClip3, isTemporary: true),
                PastedAttachment(url: tempClip4, isTemporary: true)
            ],
            targetRoomId: "room-a",
            threadRootId: nil
        )
        let rustRaceTask = Task { await store.submitComposerMessage() }
        await rustRaceGate.waitUntilEntered()
        // Advance Rust membership gen directly without notifying Swift's `roomLifetimeGenByRoomId`.
        mockClient.membershipGenByRoomId["room-a"] = (mockClient.membershipGenByRoomId["room-a"] ?? 1) + 1
        await rustRaceGate.release()
        await rustRaceTask.value
        XCTAssertEqual(mockClient.sentMediaRequests.count, 0, "Stale Rust membershipGen must reject send")
        XCTAssertTrue(
            store.stagedAttachments(roomId: "room-a").isEmpty,
            "Stale membershipGen rejection must not re-stage batch"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempClip3.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempClip4.path))

        // Finding #3 & #4: In-flight captioned main-composer send must suppress projecting the
        // retained SQLite draft back into `rooms` and `composerText` across refresh, room switches,
        // AND in-memory UI mode changes like `beginReply` (only lifting when a NEWER persisted
        // SQLite `saveDraft` produces a higher `draft_rev`).
        let mainGate = AsyncGate()
        mockClient.sendMediaGate = mainGate
        defer { Task { await mainGate.release() } }
        store.selectRoom("room-a")
        store.onComposerTextChanged("Submitted main caption")
        store.stageAttachments(urls: [file1], targetRoomId: "room-a", threadRootId: nil)
        let mainTask = Task { await store.submitComposerMessage() }
        await mainGate.waitUntilEntered()

        let replyTargetItem = FfiTimelineItem(
            id: "evt-reply-target",
            matrixEventId: "$evt-reply-target",
            roomId: "room-a",
            senderId: "actor-alice",
            senderName: "Alice",
            timestampMs: 5_000,
            bodyPlain: "Reply target",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Reply target")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        // Clicking Reply bumps in-memory `roomDraftRevisions` without persisting a new SQLite draft;
        // suppression MUST remain active!
        store.beginReply(to: replyTargetItem)
        store.refreshCachedRooms()
        XCTAssertNil(
            store.rooms.first(where: { $0.id == "room-a" })?.draftText,
            "beginReply must not lift in-flight SQLite main draft suppression"
        )
        store.selectRoom("room-b")
        store.selectRoom("room-a")
        XCTAssertEqual(
            store.composerText,
            "",
            "Switching away and back mid-send after beginReply must not resurrect submitted main caption"
        )

        // Typing a brand-new draft mid-flight persists a higher SQLite `draft_rev` and lifts suppression.
        store.onComposerTextChanged("Newer mid-flight draft")
        store.selectRoom("room-b")
        store.selectRoom("room-a")
        XCTAssertEqual(store.composerText, "Newer mid-flight draft")
        mockClient.sendMediaGate = nil
        await mainGate.release()
        await mainTask.value

        // Finding #4 & #5 (Swift): `setMarkedUnread(false)` delegates to Rust `markRoomAsRead`,
        // clearing unread divider and calling `onRoomMarkedRead` ONLY when Rust confirms `true`.
        var dismissedNotifRooms: [String] = []
        store.onRoomMarkedRead = { dismissedNotifRooms.append($0) }
        mockClient.markRoomAsReadCalls.removeAll()
        mockClient.markRoomAsReadResult = false
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: false)
        XCTAssertEqual(mockClient.markRoomAsReadCalls, ["room-empty"])
        XCTAssertTrue(dismissedNotifRooms.isEmpty, "markRoomAsRead returning false must not dismiss notifications")

        mockClient.markRoomAsReadResult = nil
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: false)
        XCTAssertEqual(mockClient.markRoomAsReadCalls, ["room-empty", "room-empty"])
        XCTAssertEqual(dismissedNotifRooms, ["room-empty"])

        await store.signOut()
    }

    func testWPM3bRound8StaleReadSnapshotMembershipLookupErrorAndDeferredScrollGuard() async throws {
        let mockClient = MockAlkemioClient()
        mockClient.restoreResult = true
        let msg1 = FfiTimelineItem(
            id: "evt-1",
            matrixEventId: "$evt-1",
            roomId: "room-a",
            senderId: "actor-alice",
            senderName: "Alice",
            timestampMs: 1_000,
            bodyPlain: "Unread message",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Unread message")])],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let roomA = FfiRoomSummary(
            id: "room-a",
            matrixRoomId: "!room-a:alkem.io",
            kind: .direct,
            title: "Alice",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 1,
            highlightCount: 0,
            lastMessageId: "evt-1",
            lastMessagePreview: "Unread message",
            lastMessageTsMs: 1_000,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        mockClient.rooms = [roomA]
        mockClient.timelines["room-a"] = [msg1]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-wpm3b-r8-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.bootstrap()
        store.selectRoom("room-a")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-1")

        // Finding #5: `markRoomAsRead` returns `true` but refreshed snapshot ALREADY has
        // `unreadCount > 0` (or `isMarkedUnread == true`) -> MUST NOT clear divider or notify!
        var dismissedRooms: [String] = []
        store.onRoomMarkedRead = { dismissedRooms.append($0) }
        mockClient.markRoomAsReadResult = true // returns true without clearing rooms[0].unreadCount (still 1)
        await store.setMarkedUnread(roomId: "room-a", markedUnread: false)
        XCTAssertTrue(dismissedRooms.isEmpty, "Refreshed unreadCount > 0 must block notification dismissal")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-1", "Refreshed unreadCount > 0 must preserve unread divider")

        mockClient.rooms[0].unreadCount = 0
        mockClient.rooms[0].isMarkedUnread = true
        await store.setMarkedUnread(roomId: "room-a", markedUnread: false)
        XCTAssertTrue(dismissedRooms.isEmpty, "Refreshed isMarkedUnread == true must block notification dismissal")
        XCTAssertEqual(store.unreadDividerBeforeEventId, "evt-1", "Refreshed isMarkedUnread == true must preserve unread divider")
        mockClient.markRoomAsReadResult = nil

        // Finding #6: Transient storage error from `roomMembershipGen` MUST NOT delete temp files,
        // discard staged attachments, or clear composer/durable draft (both normal & preserved retry).
        let tempNormal = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r8-normal-\(UUID().uuidString).txt")
        try Data("normal".utf8).write(to: tempNormal)
        defer { try? FileManager.default.removeItem(at: tempNormal) }

        store.onComposerTextChanged("Important caption")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempNormal, isTemporary: true)],
            targetRoomId: "room-a",
            threadRootId: nil
        )
        mockClient.roomMembershipGenError = FfiError.Storage(message: "sqlite busy")
        await store.submitComposerMessage()
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempNormal.path), "Storage error must not delete temp file")
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 1, "Storage error must preserve staged attachment")
        XCTAssertEqual(store.composerText, "Important caption", "Storage error must preserve composer text")
        XCTAssertNotNil(store.errorBanner)

        // Preserved-context retry path: first fail send so attachment carries preserved context,
        // then throw storage error on `roomMembershipGen` during retry -> must preserve everything!
        mockClient.roomMembershipGenError = nil
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        await store.submitComposerMessage()
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 1)
        XCTAssertTrue(store.stagedAttachments(roomId: "room-a")[0].hasPreservedSendContext)
        mockClient.sendMediaError = nil
        mockClient.roomMembershipGenError = FfiError.Storage(message: "sqlite busy retry")
        await store.submitComposerMessage()
        XCTAssertTrue(FileManager.default.fileExists(atPath: tempNormal.path), "Storage error on retry must not delete temp file")
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 1, "Storage error on retry must keep failed batch")
        XCTAssertEqual(store.composerText, "Important caption", "Storage error on retry must keep restored caption")
        mockClient.roomMembershipGenError = nil

        // Round 9 Finding #5: Failed attachment batch captured at gen=1 where follow-up lookup
        // throws must pin `preservedMembershipGen = 1`, so after room resets to gen=2, retry
        // discards the stale gen=1 batch (and cleans up its temp file) instead of sending into gen=2!
        mockClient.sentMediaRequests.removeAll()
        let tempStaleGen1 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r9-stale-gen1-\(UUID().uuidString).txt")
        try Data("stale-gen-1".utf8).write(to: tempStaleGen1)
        defer { try? FileManager.default.removeItem(at: tempStaleGen1) }

        for att in store.stagedAttachments(roomId: "room-a") {
            store.removeStagedAttachment(id: att.id)
        }
        store.onComposerTextChanged("Gen 1 caption")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempStaleGen1, isTemporary: true)],
            targetRoomId: "room-a",
            threadRootId: nil
        )
        let gen1FailGate = AsyncGate()
        mockClient.sendMediaGate = gen1FailGate
        mockClient.sendMediaError = FfiError.Network(message: "post-reset reject")
        defer { Task { await gen1FailGate.release() } }
        let gen1FailTask = Task { await store.submitComposerMessage() }
        await gen1FailGate.waitUntilEntered()
        // Simulate transient storage error on the follow-up `isRoomMembershipStillValid` lookup!
        mockClient.roomMembershipGenError = FfiError.Storage(message: "transient busy")
        mockClient.sendMediaGate = nil
        await gen1FailGate.release()
        await gen1FailTask.value
        mockClient.sendMediaError = nil
        mockClient.roomMembershipGenError = nil

        let restagedAfterBusy = store.stagedAttachments(roomId: "room-a")
        XCTAssertEqual(restagedAfterBusy.count, 1)
        XCTAssertEqual(restagedAfterBusy[0].preservedMembershipGen, 1)

        // Room now resets to gen=2; retrying MUST discard stale gen=1 batch, delete its temp file,
        // AND clear the untouched restored caption from both `composerText` and SQLite (Finding #4a)!
        mockClient.membershipGenByRoomId["room-a"] = 2
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 0, "Stale gen=1 batch must never send into gen=2 room")
        XCTAssertTrue(store.stagedAttachments(roomId: "room-a").isEmpty, "Stale gen=1 batch must be discarded on retry")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempStaleGen1.path), "Stale gen=1 temp file must be deleted")
        XCTAssertEqual(store.composerText, "", "Discarding stale retry must clear untouched restored caption from composer")
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "", "Discarding stale retry must clear untouched restored caption from SQLite")

        // Round 10 Finding #4b: If user edited a NEWER draft before retrying stale batch,
        // discarding stale batch MUST preserve the user's newer draft!
        let tempStaleGen2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r10-stale-gen2-\(UUID().uuidString).txt")
        try Data("stale-gen-2".utf8).write(to: tempStaleGen2)
        defer { try? FileManager.default.removeItem(at: tempStaleGen2) }
        store.onComposerTextChanged("Gen 2 restored caption")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempStaleGen2, isTemporary: true)],
            targetRoomId: "room-a",
            threadRootId: nil
        )
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        await store.submitComposerMessage()
        mockClient.sendMediaError = nil
        XCTAssertEqual(store.composerText, "Gen 2 restored caption")
        // User edits a newer draft, then room resets to gen=3:
        store.onComposerTextChanged("Fresh gen 3 draft")
        mockClient.membershipGenByRoomId["room-a"] = 3
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 0)
        XCTAssertTrue(store.stagedAttachments(roomId: "room-a").isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempStaleGen2.path))
        XCTAssertEqual(store.composerText, "Fresh gen 3 draft", "User's newer draft must survive stale batch discard")

        // Round 10 Finding #3: Mixed-generation failed attachments in the same scope (both orders:
        // [currentGen, staleGen] and [staleGen, currentGen]) discard ONLY stale-gen items and
        // send current-gen items cleanly!
        for orderName in ["currentFirst", "staleFirst"] {
            mockClient.sentMediaRequests.removeAll()
            let curFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("wpm3b-r10-\(orderName)-cur-\(UUID().uuidString).txt")
            let staleFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("wpm3b-r10-\(orderName)-stale-\(UUID().uuidString).txt")
            try Data("cur".utf8).write(to: curFile)
            try Data("stale".utf8).write(to: staleFile)
            defer {
                try? FileManager.default.removeItem(at: curFile)
                try? FileManager.default.removeItem(at: staleFile)
            }
            // Trigger two separate failed sends at gen=3 and gen=4 so both merge into staged scope.
            mockClient.sendMediaError = FfiError.Network(message: "offline")
            if orderName == "staleFirst" {
                mockClient.membershipGenByRoomId["room-a"] = 3
                store.onComposerTextChanged("")
                store.stagePastedAttachments([PastedAttachment(url: staleFile, isTemporary: true)], targetRoomId: "room-a")
                await store.submitComposerMessage()
                mockClient.membershipGenByRoomId["room-a"] = 4
                store.stagePastedAttachments([PastedAttachment(url: curFile, isTemporary: true)], targetRoomId: "room-a")
                // First submit retries stale (gen=3) and discards it, leaving curFile (draft) ->
                // stage curFile as failed at gen=4 by simulating overlapping send:
                // Actually let's test the exact overlapping-merge scenario:
                // Send A (gen=3) starts, Send B (gen=4) fails first -> [gen4], then Send A (gen=3) fails with busy lookup -> [gen3, gen4] or [gen4, gen3]!
            }
            mockClient.sendMediaError = nil
            // Clean scope for deterministic overlapping-send test:
            for att in store.stagedAttachments(roomId: "room-a") {
                store.removeStagedAttachment(id: att.id)
            }
            // Start Send 1 (gen=3) gated, then start Send 2 (gen=4) gated, then fail in chosen order!
            let gateA = AsyncGate()
            let gateB = AsyncGate()
            mockClient.sendMediaGateQueue = [gateA, gateB]
            mockClient.sendMediaError = FfiError.Network(message: "fail both")
            defer {
                Task {
                    await gateA.release()
                    await gateB.release()
                }
            }
            mockClient.membershipGenByRoomId["room-a"] = 3
            store.stagePastedAttachments([PastedAttachment(url: staleFile, isTemporary: true)], targetRoomId: "room-a")
            let taskStale = Task { await store.submitComposerMessage() }
            await gateA.waitUntilEntered()

            mockClient.membershipGenByRoomId["room-a"] = 4
            store.stagePastedAttachments([PastedAttachment(url: curFile, isTemporary: true)], targetRoomId: "room-a")
            let taskCur = Task { await store.submitComposerMessage() }
            await gateB.waitUntilEntered()

            // Force `isRoomMembershipStillValid` to throw transient error so stale (gen=3) also re-stages.
            mockClient.roomMembershipGenError = FfiError.Storage(message: "busy")
            if orderName == "currentFirst" {
                // Fail stale first -> [stale], then fail cur -> [cur, stale]
                await gateA.release()
                await taskStale.value
                await gateB.release()
                await taskCur.value
            } else {
                // Fail cur first -> [cur], then fail stale -> [stale, cur]
                await gateB.release()
                await taskCur.value
                await gateA.release()
                await taskStale.value
            }
            mockClient.sendMediaError = nil
            mockClient.roomMembershipGenError = nil
            XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 2, "Both failed items merged (\(orderName))")

            // Retry at gen=4: MUST discard ONLY staleFile (gen=3) and send curFile (gen=4)!
            await store.submitComposerMessage()
            XCTAssertEqual(mockClient.sentMediaRequests.count, 1, "Only current-gen attachment must send (\(orderName))")
            XCTAssertEqual(mockClient.sentMediaRequests[0].filename, curFile.lastPathComponent)
            XCTAssertEqual(mockClient.sentMediaRequests[0].expectedMembershipGen, 4)
            XCTAssertFalse(FileManager.default.fileExists(atPath: staleFile.path), "Stale temp file must be deleted (\(orderName))")
            XCTAssertTrue(store.stagedAttachments(roomId: "room-a").isEmpty)
        }

        // Native timeline viewport & anchor math (`TimelineViewportPlanner`):
        // 1. Prepend restore preserves exact 0.0pt top-edge offset for normal rows and clipped tall
        // rows (e.g. `-64pt` row whose upload footer shrinks `620 -> 590pt` on confirmation!).
        XCTAssertEqual(
            TimelineViewportPlanner.prependRestoreOffsetY(
                newRowMinY: 1420,
                savedOffsetFromViewportTop: 120,
                minOffsetY: -12,
                maxOffsetY: 3000
            ),
            1300,
            accuracy: 0.0001
        )
        // Clipped tall row at `-64pt` (`rowRect.minY - visibleRect.minY == -64`): after prepending
        // 900pt above it AND shrinking the row's height from 620 -> 590pt, its top edge is at 900,
        // so `newRowMinY - (-64) == 964` places its top edge back at exact `-64.0pt`!
        let restoredClippedOffset = TimelineViewportPlanner.prependRestoreOffsetY(
            newRowMinY: 900,
            savedOffsetFromViewportTop: -64,
            minOffsetY: -12,
            maxOffsetY: 3000
        )
        XCTAssertEqual(restoredClippedOffset, 964, accuracy: 0.0001)
        XCTAssertEqual(900 - restoredClippedOffset, -64, accuracy: 0.0001)

        // Clamping when prepended content is shorter than the saved negative offset
        XCTAssertEqual(
            TimelineViewportPlanner.prependRestoreOffsetY(
                newRowMinY: 10,
                savedOffsetFromViewportTop: 200,
                minOffsetY: -12,
                maxOffsetY: 3000
            ),
            -12,
            accuracy: 0.0001
        )

        // 2. Unread divider snaps to Telegram upper-third (`0.25 * viewportHeight`) clamped to bounds
        XCTAssertEqual(
            TimelineViewportPlanner.unreadDividerOffsetY(
                dividerRowMinY: 800,
                viewportHeight: 600,
                minOffsetY: -12,
                maxOffsetY: 2000
            ),
            650,
            accuracy: 0.0001
        )
        // 3. Jump to message centers target vertically (`0.5 * viewportHeight`)
        XCTAssertEqual(
            TimelineViewportPlanner.centeredMessageOffsetY(
                targetRowMidY: 1000,
                viewportHeight: 600,
                minOffsetY: -12,
                maxOffsetY: 2000
            ),
            700,
            accuracy: 0.0001
        )
        // 4. Bottom pinning & threshold detection
        XCTAssertEqual(
            TimelineViewportPlanner.bottomOffsetY(minOffsetY: -12, maxOffsetY: 1800),
            1800,
            accuracy: 0.0001
        )
        XCTAssertTrue(
            TimelineViewportPlanner.isAtBottom(
                currentOffsetY: 400,
                viewportHeight: 600,
                contentHeight: 500
            ),
            "Short room fitting inside viewport is always at bottom"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.isAtBottom(
                currentOffsetY: 1380,
                viewportHeight: 600,
                contentHeight: 2000
            ),
            "Within 24pt of maxOffsetY counts as at bottom"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.isAtBottom(
                currentOffsetY: 1200,
                viewportHeight: 600,
                contentHeight: 2000
            )
        )
        // Non-zero bottom inset (e.g. iOS keyboard open): short room with `contentHeight <= viewportHeight`
        // but `contentHeight + bottomInset > viewportHeight` MUST NOT falsely report `isAtBottom == true` at top!
        XCTAssertFalse(
            TimelineViewportPlanner.isAtBottom(
                currentOffsetY: 0,
                viewportHeight: 600,
                contentHeight: 500,
                topInset: 0,
                bottomInset: 300
            ),
            "Room with contentHeight <= viewportHeight but keyboard bottomInset=300 at offset 0 is NOT at bottom"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.isAtBottom(
                currentOffsetY: 185,
                viewportHeight: 600,
                contentHeight: 500,
                topInset: 0,
                bottomInset: 300
            ),
            "Scrolled within 24pt of maxOffsetY=200 with keyboard inset IS at bottom"
        )
        // Cold room hydration & unread divider deferral:
        XCTAssertFalse(
            TimelineViewportPlanner.canCompleteInitialPositioning(
                rowCount: 0,
                unreadDividerBeforeEventId: nil,
                hasUnreadDividerRow: false
            ),
            "Empty unhydrated room must not complete initial positioning"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.canCompleteInitialPositioning(
                rowCount: 10,
                unreadDividerBeforeEventId: "evt-unread",
                hasUnreadDividerRow: false
            ),
            "Room expecting an unread divider row that has not hydrated yet must defer initial positioning"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.canCompleteInitialPositioning(
                rowCount: 10,
                unreadDividerBeforeEventId: "evt-unread",
                hasUnreadDividerRow: true
            )
        )
        XCTAssertTrue(
            TimelineViewportPlanner.canCompleteInitialPositioning(
                rowCount: 10,
                unreadDividerBeforeEventId: "evt-unread",
                hasUnreadDividerRow: false,
                hasExplicitJumpTarget: true
            ),
            "Explicit cached message jump must complete initial positioning without waiting for an uncached unread divider"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldAnimateTailAppend(
                hasCompletedInitialPositioning: true,
                hadPreviousTail: false,
                isNewTail: true,
                scrollToMessageId: nil,
                unreadDividerBeforeEventId: nil
            ),
            "Cold hydration ([] -> [m1..m50]) must snap without animation"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldAnimateTailAppend(
                hasCompletedInitialPositioning: true,
                hadPreviousTail: true,
                isNewTail: true,
                scrollToMessageId: nil,
                unreadDividerBeforeEventId: nil
            )
        )
        // 5. Auto-pagination near top edge (only after initial positioning completes)
        XCTAssertFalse(
            TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                hasCompletedInitialPositioning: false,
                hasMoreHistory: true,
                isLoadingHistory: false,
                currentOffsetY: 0
            )
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                hasCompletedInitialPositioning: true,
                hasMoreHistory: true,
                isLoadingHistory: false,
                currentOffsetY: 80,
                topInset: 12
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                hasCompletedInitialPositioning: true,
                hasMoreHistory: true,
                isLoadingHistory: false,
                currentOffsetY: 250,
                topInset: 12
            )
        )
        // Round 61 Finding #5: `hasRequestedForCurrentEntries` prevents duplicate dispatch and
        // infinite retry loops when a failed/empty load leaves `entries` unchanged, while resetting
        // to `false` on a new prepended batch allows continuing pagination when still near top.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                hasCompletedInitialPositioning: true,
                hasMoreHistory: true,
                isLoadingHistory: false,
                hasRequestedForCurrentEntries: true,
                currentOffsetY: 0,
                topInset: 12
            ),
            "Must not infinite-retry auto-pagination when entries are unchanged after a failed/empty load"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                hasCompletedInitialPositioning: true,
                hasMoreHistory: true,
                isLoadingHistory: false,
                hasRequestedForCurrentEntries: false,
                currentOffsetY: 0,
                topInset: 12
            ),
            "After initial positioning or a new prepended batch still within 120pt of top, auto-pagination triggers"
        )
        // Round 61 Finding #3: Queued async height-update entry IDs resolve to shifted row indices
        // after an older page prepends and silently drop IDs that were removed.
        let resolvedAfterPrepend = TimelineViewportPlanner.resolveRowIndices(
            forEntryIds: ["msg-a", "msg-deleted"],
            inCurrentIds: ["__alkemio_load_earlier_header__", "older-1", "older-2", "msg-a", "msg-b"]
        )
        XCTAssertEqual(
            resolvedAfterPrepend,
            IndexSet(integer: 3),
            "Entry ID queued before prepend must resolve to its shifted index (3) and drop deleted IDs"
        )
        // Round 62 Finding #2: Auto-pagination latch resets when either structure OR cursor
        // (`historyNextBatch`) changes (edits-only page advances cursor), and does NOT reset
        // when both are unchanged (failed/empty fetch).
        XCTAssertTrue(
            TimelineViewportPlanner.shouldResetAutoPaginateLatch(
                structureChanged: false,
                cursorChanged: true
            ),
            "Edits-only history page advancing cursor must reset auto-pagination latch"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldResetAutoPaginateLatch(
                structureChanged: true,
                cursorChanged: false
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldResetAutoPaginateLatch(
                structureChanged: false,
                cursorChanged: false
            ),
            "Failed fetch with unchanged entries and unchanged cursor must keep auto-pagination latch set"
        )
        // Round 62 Finding #4: Animation completion epoch fencing ignores stale room completions.
        XCTAssertTrue(
            TimelineViewportPlanner.isAnimationCompletionValid(capturedEpoch: 4, currentEpoch: 4)
        )
        XCTAssertFalse(
            TimelineViewportPlanner.isAnimationCompletionValid(capturedEpoch: 4, currentEpoch: 5),
            "Old room's animation completion must not decrement new room's programmaticAnimationCount"
        )
        // Round 63 Finding #1: Re-resolving target message ID index after a mid-animation prepend
        // returns the shifted post-prepend index (and nil if removed) instead of a stale IndexPath.
        XCTAssertEqual(
            TimelineViewportPlanner.resolveRowIndex(
                forEntryId: "search-hit",
                inCurrentIds: ["older-1", "older-2", "search-hit", "tail"]
            ),
            2
        )
        XCTAssertNil(
            TimelineViewportPlanner.resolveRowIndex(
                forEntryId: "removed-hit",
                inCurrentIds: ["older-1", "older-2", "tail"]
            )
        )

        // Round 11 Finding #3: If clearing durable SQLite draft throws during stale-batch discard,
        // ownership & stale batch MUST be retained (never leaving an orphaned caption on disk),
        // and a subsequent retry clears SQLite + composer cleanly once storage recovers!
        let tempStaleErr = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r11-stale-err-\(UUID().uuidString).txt")
        try Data("stale-err".utf8).write(to: tempStaleErr)
        defer { try? FileManager.default.removeItem(at: tempStaleErr) }
        mockClient.membershipGenByRoomId["room-a"] = 4
        store.onComposerTextChanged("Gen 4 caption to clear")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempStaleErr, isTemporary: true)],
            targetRoomId: "room-a"
        )
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        await store.submitComposerMessage()
        mockClient.sendMediaError = nil
        XCTAssertEqual(store.composerText, "Gen 4 caption to clear")
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "Gen 4 caption to clear")

        // Advance to gen=5 and fail SQLite clear on first stale-discard attempt:
        mockClient.membershipGenByRoomId["room-a"] = 5
        mockClient.saveDraftError = FfiError.Storage(message: "disk busy")
        await store.submitComposerMessage()
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 1, "Failed SQLite clear must retain stale batch & ownership")
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "Gen 4 caption to clear")
        XCTAssertNotNil(store.errorBanner)

        // Storage recovers -> retry clears durable draft, composer text, and stale batch cleanly!
        mockClient.saveDraftError = nil
        await store.submitComposerMessage()
        XCTAssertTrue(store.stagedAttachments(roomId: "room-a").isEmpty)
        XCTAssertEqual(store.composerText, "")
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: tempStaleErr.path))

        // Round 11 Finding #4: Valid retry MUST NOT eagerly clear durable SQLite draft before
        // enqueue commits; instead it passes `clearDraftRev` on `FfiSendMediaRequest` so Rust
        // clears the draft atomically inside the outbox transaction!
        mockClient.sentMediaRequests.removeAll()
        let tempValidRetry = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r11-valid-retry-\(UUID().uuidString).txt")
        try Data("valid-retry".utf8).write(to: tempValidRetry)
        defer { try? FileManager.default.removeItem(at: tempValidRetry) }
        store.onComposerTextChanged("Atomic retry caption")
        store.stagePastedAttachments(
            [PastedAttachment(url: tempValidRetry, isTemporary: true)],
            targetRoomId: "room-a"
        )
        mockClient.sendMediaError = FfiError.Network(message: "transient")
        await store.submitComposerMessage()
        mockClient.sendMediaError = nil
        let expectedRetryDraftRev = try XCTUnwrap(mockClient.savedDraftRevs["room-a"])

        let retryGate = AsyncGate()
        mockClient.sendMediaGate = retryGate
        defer { Task { await retryGate.release() } }
        let validRetryTask = Task { await store.submitComposerMessage() }
        await retryGate.waitUntilEntered()
        // Mid-enqueue: durable SQLite draft MUST still exist on disk until Rust commits outbox!
        XCTAssertEqual(
            mockClient.savedDrafts["room-a"],
            "Atomic retry caption",
            "Valid retry must not eagerly delete durable SQLite draft before enqueue commits"
        )
        XCTAssertEqual(store.composerText, "", "Composer clears optimistically during valid retry")
        mockClient.sendMediaGate = nil
        await retryGate.release()
        await validRetryTask.value
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(
            mockClient.sentMediaRequests[0].clearDraftRev,
            expectedRetryDraftRev,
            "Valid retry must pass clearDraftRev for atomic SQLite draft consumption"
        )

        // Round 12 Finding #3: Send B fails and restores its caption, then earlier Send A fails
        // and is prepended ahead of B -> retrying MUST pass `clearDraftRev == nil` on A and pass
        // B's `clearDraftRev` ONLY on B!
        mockClient.sentMediaRequests.removeAll()
        let fileA = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r12-A-\(UUID().uuidString).txt")
        let fileB = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r12-B-\(UUID().uuidString).txt")
        try Data("A".utf8).write(to: fileA)
        try Data("B".utf8).write(to: fileB)
        defer {
            try? FileManager.default.removeItem(at: fileA)
            try? FileManager.default.removeItem(at: fileB)
        }
        let gateA = AsyncGate()
        let gateB = AsyncGate()
        mockClient.sendMediaGateQueue = [gateA, gateB]
        mockClient.sendMediaError = FfiError.Network(message: "fail both")
        defer {
            Task {
                await gateA.release()
                await gateB.release()
            }
        }
        store.onComposerTextChanged("")
        store.stagePastedAttachments([PastedAttachment(url: fileA, isTemporary: true)], targetRoomId: "room-a")
        let taskA = Task { await store.submitComposerMessage() }
        await gateA.waitUntilEntered()

        store.onComposerTextChanged("Caption owned by B")
        store.stagePastedAttachments([PastedAttachment(url: fileB, isTemporary: true)], targetRoomId: "room-a")
        let taskB = Task { await store.submitComposerMessage() }
        await gateB.waitUntilEntered()

        // Fail B first (restoring B's caption to composer & SQLite), then fail A (prepended ahead of B):
        await gateB.release()
        await taskB.value
        let expectedBDraftRev = try XCTUnwrap(mockClient.savedDraftRevs["room-a"])
        await gateA.release()
        await taskA.value
        mockClient.sendMediaError = nil

        let mergedAB = store.stagedAttachments(roomId: "room-a")
        XCTAssertEqual(mergedAB.count, 2)
        XCTAssertEqual(mergedAB[0].filename, fileA.lastPathComponent)
        XCTAssertEqual(mergedAB[1].filename, fileB.lastPathComponent)
        XCTAssertNil(mergedAB[0].preservedRestoredPersistedDraftRev)
        XCTAssertEqual(mergedAB[1].preservedRestoredPersistedDraftRev, expectedBDraftRev)

        // Retry both: A MUST pass `clearDraftRev == nil`, B MUST pass `expectedBDraftRev`!
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 2)
        XCTAssertEqual(mockClient.sentMediaRequests[0].filename, fileA.lastPathComponent)
        XCTAssertNil(mockClient.sentMediaRequests[0].clearDraftRev, "Prepended unrelated attachment A must not consume B's restored draft")
        XCTAssertEqual(mockClient.sentMediaRequests[1].filename, fileB.lastPathComponent)
        XCTAssertEqual(mockClient.sentMediaRequests[1].clearDraftRev, expectedBDraftRev, "Only owning attachment B may consume its restored draft")

        // Round 14 Finding #3: B fails & restores caption -> user stages C -> retry B fails a
        // 2nd time -> retry B a 3rd time succeeds and STILL passes B's `clearDraftRev` (while
        // leaving C staged with an empty composer)!
        mockClient.sentMediaRequests.removeAll()
        let fileB2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r14-B-\(UUID().uuidString).txt")
        let fileC = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r14-C-\(UUID().uuidString).txt")
        try Data("B2".utf8).write(to: fileB2)
        try Data("C".utf8).write(to: fileC)
        defer {
            try? FileManager.default.removeItem(at: fileB2)
            try? FileManager.default.removeItem(at: fileC)
        }
        store.onComposerTextChanged("Caption for B only")
        store.stagePastedAttachments([PastedAttachment(url: fileB2, isTemporary: true)], targetRoomId: "room-a")
        mockClient.sendMediaError = FfiError.Network(message: "offline 1")
        await store.submitComposerMessage()
        let expectedB2DraftRev = try XCTUnwrap(mockClient.savedDraftRevs["room-a"])
        XCTAssertEqual(store.composerText, "Caption for B only")

        // Stage file C without editing the restored caption, then fail B's retry a 2nd time:
        store.stagePastedAttachments([PastedAttachment(url: fileC, isTemporary: true)], targetRoomId: "room-a")
        mockClient.sendMediaError = FfiError.Network(message: "offline 2")
        await store.submitComposerMessage()
        XCTAssertEqual(store.composerText, "", "Editor stays cleared after 2nd failure with C staged")
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 2)
        XCTAssertEqual(
            store.stagedAttachments(roomId: "room-a")[0].preservedRestoredPersistedDraftRev,
            expectedB2DraftRev,
            "2nd failure with C staged must preserve B's owned SQLite draft_rev"
        )

        // 3rd attempt succeeds: MUST send ONLY B with B's `clearDraftRev`, leaving C staged!
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(mockClient.sentMediaRequests[0].filename, fileB2.lastPathComponent)
        XCTAssertEqual(mockClient.sentMediaRequests[0].clearDraftRev, expectedB2DraftRev, "3rd attempt must still pass B's clearDraftRev")
        XCTAssertEqual(store.composerText, "")
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 1)
        XCTAssertEqual(store.stagedAttachments(roomId: "room-a")[0].filename, fileC.lastPathComponent)

        // Round 15 Finding #4: Failure restores caption -> user puts composer into Reply mode
        // (`beginReply(to:)`) -> retrying the failed attachment MUST pass `clearDraftRev == nil`,
        // persist a fresh SQLite draft_rev for the reply draft, and keep the draft intact!
        for att in store.stagedAttachments(roomId: "room-a") {
            store.removeStagedAttachment(id: att.id)
        }
        mockClient.sentMediaRequests.removeAll()
        let fileReplyDraft = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r15-reply-\(UUID().uuidString).txt")
        try Data("reply-draft".utf8).write(to: fileReplyDraft)
        defer { try? FileManager.default.removeItem(at: fileReplyDraft) }

        store.onComposerTextChanged("Draft turned into reply")
        store.stagePastedAttachments([PastedAttachment(url: fileReplyDraft, isTemporary: true)], targetRoomId: "room-a")
        mockClient.sendMediaError = FfiError.Network(message: "offline")
        await store.submitComposerMessage()
        mockClient.sendMediaError = nil
        let preReplyDraftRev = try XCTUnwrap(mockClient.savedDraftRevs["room-a"])
        XCTAssertEqual(store.composerText, "Draft turned into reply")

        // User puts the restored draft into Reply mode:
        store.beginReply(to: msg1)
        let postReplyDraftRev = try XCTUnwrap(mockClient.savedDraftRevs["room-a"])
        XCTAssertGreaterThan(postReplyDraftRev, preReplyDraftRev, "beginReply must persist a fresh SQLite draft_rev")

        // Retry old failed attachment: MUST NOT clear the user's reply-mode draft!
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertNil(mockClient.sentMediaRequests[0].clearDraftRev, "Retry after beginReply must not pass stale clearDraftRev")
        XCTAssertEqual(store.composerText, "Draft turned into reply")
        XCTAssertEqual(mockClient.savedDrafts["room-a"], "Draft turned into reply")

        // Round 16 Finding #5: B fails & restores caption -> start retry (editor optimistically
        // clears) -> user taps Reply in the empty editor while B is in flight -> B fails again ->
        // next retry succeeds and MUST still pass B's `clearDraftRev` so B's old caption is not
        // orphaned in SQLite!
        store.cancelComposerMode()
        store.onComposerTextChanged("")
        mockClient.sentMediaRequests.removeAll()
        let fileOrphanCaption = FileManager.default.temporaryDirectory
            .appendingPathComponent("wpm3b-r16-orphan-\(UUID().uuidString).txt")
        try Data("orphan-caption".utf8).write(to: fileOrphanCaption)
        defer { try? FileManager.default.removeItem(at: fileOrphanCaption) }

        store.onComposerTextChanged("Orphanable caption")
        store.stagePastedAttachments([PastedAttachment(url: fileOrphanCaption, isTemporary: true)], targetRoomId: "room-a")
        mockClient.sendMediaError = FfiError.Network(message: "offline 1")
        await store.submitComposerMessage()
        let expectedOrphanRev = try XCTUnwrap(mockClient.savedDraftRevs["room-a"])
        XCTAssertEqual(store.composerText, "Orphanable caption")

        let orphanRetryGate = AsyncGate()
        mockClient.sendMediaGate = orphanRetryGate
        defer { Task { await orphanRetryGate.release() } }
        mockClient.sendMediaError = FfiError.Network(message: "offline 2")
        let inFlightOrphanRetry = Task { await store.submitComposerMessage() }
        await orphanRetryGate.waitUntilEntered()
        XCTAssertEqual(store.composerText, "", "Retry optimistically clears editor while in flight")
        // User taps Reply in the empty editor while B's retry is in flight:
        store.beginReply(to: msg1)
        await orphanRetryGate.release()
        await inFlightOrphanRetry.value
        mockClient.sendMediaGate = nil

        XCTAssertEqual(store.stagedAttachments(roomId: "room-a").count, 1)
        XCTAssertTrue(
            store.stagedAttachments(roomId: "room-a")[0].preservedRestoredClearedEditor,
            "Failed retry whose empty editor entered Reply mode must retain restoredClearedEditor"
        )
        XCTAssertEqual(
            store.stagedAttachments(roomId: "room-a")[0].preservedRestoredPersistedDraftRev,
            expectedOrphanRev
        )

        // Next retry succeeds: MUST pass B's original `clearDraftRev` to clean up SQLite!
        mockClient.sendMediaError = nil
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMediaRequests.count, 1)
        XCTAssertEqual(
            mockClient.sentMediaRequests[0].clearDraftRev,
            expectedOrphanRev,
            "Next retry after mid-flight empty-editor Reply must still pass clearDraftRev"
        )
        XCTAssertNil(mockClient.savedDrafts["room-a"], "Orphaned caption must be cleared from SQLite")

        // Round 19 Finding #5: Live timeline refreshes shifting `timeline.first?.id` forward MUST
        // NOT advance `paginationPrependGeneration`, while `hydrateRoomHistory(paginateOlder: true)`
        // prepending older messages DOES advance it; `hasMeasuredPostPrependFrame` matches only
        // the exact post-prepend generation.
        let genBeforeRefresh = store.paginationPrependGeneration
        mockClient.timelines["room-a"] = [
            FfiTimelineItem(
                id: "msg-2-shifted",
                matrixEventId: "$msg-2-shifted",
                roomId: "room-a",
                senderId: "@bob:alkem.io",
                senderName: "Bob",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "B",
                senderAvatarColorIndex: 1,
                timestampMs: 2_000,
                bodyPlain: "Newer live message",
                bodyHtml: nil,
                richBlocks: [],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        ]
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(store.timeline.first?.id, "msg-2-shifted")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforeRefresh,
            "Live refresh shifting timeline.first must not advance paginationPrependGeneration"
        )

        store.historyNextBatch = "tok-older-r19"
        mockClient.historyPages["room-a"] = [
            "tok-older-r19": FfiTimelinePage(
                items: [
                    FfiTimelineItem(
                        id: "msg-0-older",
                        matrixEventId: "$msg-0-older",
                        roomId: "room-a",
                        senderId: "@alice:alkem.io",
                        senderName: "Alice",
                        senderAvatarMxc: nil,
                        senderAvatarMonogram: "A",
                        senderAvatarColorIndex: 0,
                        timestampMs: 500,
                        bodyPlain: "Older prepended message",
                        bodyHtml: nil,
                        richBlocks: [],
                        mentionedUserIds: [],
                        mentionsRoom: false,
                        mediaMxcUri: nil,
                        mediaMimeType: nil,
                        mediaFilename: nil,
                        isVoiceNote: false,
                        isRedacted: false,
                        isEdited: false,
                        replyToId: nil,
                        threadRootId: nil,
                        threadReplyCount: 0,
                        reactions: [],
                        sendState: .sent
                    )
                ],
                nextBatch: nil
            )
        ]
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertEqual(store.timeline.first?.id, "msg-0-older")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforeRefresh + 1,
            "Older-history prepend must advance paginationPrependGeneration"
        )

        // Round 21 Finding #3: If Rust's `TimelineUpdated` event triggers `refreshCachedTimeline`
        // BEFORE `fetchRoomHistory` returns (e.g. a partial slice fitting in the pre-expansion
        // window), `refreshCachedTimeline` MUST defer so it neither mutates `timeline` partially
        // nor consumes the scroll anchor early; when `fetchRoomHistory` returns, the full expanded
        // page commits ONCE and advances `paginationPrependGeneration` exactly once!
        let genBeforeEventFirst = store.paginationPrependGeneration
        let olderItem2 = FfiTimelineItem(
            id: "msg-00-oldest",
            matrixEventId: "$msg-00-oldest",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 100,
            bodyPlain: "Even older message delivered via TimelineUpdated first",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.historyNextBatch = "tok-older-r20"
        mockClient.historyPages["room-a"] = [
            "tok-older-r20": FfiTimelinePage(items: [olderItem2], nextBatch: nil)
        ]
        let histGate = AsyncGate()
        mockClient.fetchHistoryGate = histGate
        defer { Task { await histGate.release() } }
        let histTask = Task { await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true) }
        await histGate.waitUntilEntered()
        // Simulate Rust persisting `olderItem2` ahead of the floor AND a concurrent live message
        // arriving while `/messages` is in flight:
        let concurrentLiveMsg = FfiTimelineItem(
            id: "msg-3-live-during-pagination",
            matrixEventId: "$msg-3-live-during-pagination",
            roomId: "room-a",
            senderId: "@bob:alkem.io",
            senderName: "Bob",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "B",
            senderAvatarColorIndex: 1,
            timestampMs: 3_000,
            bodyPlain: "Live message while /messages is stalled",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        // Round 24 Findings #1 & #2: Replacing a leading local echo (`50 ms`) with a confirmed
        // server event while older rows (including same-ms `50 ms` rows) appear in SQLite MUST:
        // (a) keep the confirmed sent message visible (never hidden by floor slicing), AND
        // (b) advance `paginationPrependGeneration` via surviving-item index delta!
        mockClient.timelines["room-a"] = [olderItem2] + store.timeline + [concurrentLiveMsg]
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(store.timeline.first?.id, "msg-00-oldest")
        XCTAssertEqual(
            store.timeline.last?.id,
            "msg-3-live-during-pagination",
            "Live sync updates/redactions must render immediately even while /messages is stalled"
        )
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforeEventFirst + 1,
            "Event-first prepend ahead of surviving rows must immediately advance paginationPrependGeneration"
        )
        let restoreBeforeEventFirst = store.paginationRestoreGeneration
        await histGate.release()
        let histRestoreToken = await histTask.value
        XCTAssertEqual(
            histRestoreToken?.generation,
            restoreBeforeEventFirst + 1,
            "Event-first successful hydrateRoomHistory must increment and return paginationRestoreGeneration"
        )
        XCTAssertEqual(histRestoreToken?.qualifyingRowIds, ["msg-00-oldest"])
        XCTAssertEqual(store.paginationRestoreGeneration, restoreBeforeEventFirst + 1)
        mockClient.fetchHistoryGate = nil
        XCTAssertEqual(store.timeline.first?.id, "msg-00-oldest")
        XCTAssertEqual(store.timeline.last?.id, "msg-3-live-during-pagination")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforeEventFirst + 1,
            "Returning from fetchRoomHistory with no additional older rows must not double-increment"
        )

        // Confirming a leading local echo (`50 ms`) while an older same-ms (`50 ms`) row is in
        // SQLite keeps the confirmed sent message visible AND advances `paginationPrependGeneration`:
        let echoFloorItem = FfiTimelineItem(
            id: "local-echo-floor",
            matrixEventId: "local-echo-floor",
            roomId: "room-a",
            senderId: "@me:alkem.io",
            senderName: "Me",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "M",
            senderAvatarColorIndex: 2,
            timestampMs: 50,
            bodyPlain: "Leading local echo",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .localEcho
        )
        let confirmedFloorItem = FfiTimelineItem(
            id: "server-confirmed-floor",
            matrixEventId: "$server-confirmed-floor",
            roomId: "room-a",
            senderId: "@me:alkem.io",
            senderName: "Me",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "M",
            senderAvatarColorIndex: 2,
            timestampMs: 50,
            bodyPlain: "Leading local echo",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let olderSameMsRow = FfiTimelineItem(
            id: "msg-000-same-ms",
            matrixEventId: "$msg-000-same-ms",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 50,
            bodyPlain: "Older row sharing exact floor millisecond",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-a"] = [echoFloorItem] + store.timeline
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(store.timeline.first?.id, "local-echo-floor")
        let genBeforeEchoSwap = store.paginationPrependGeneration

        store.historyNextBatch = "tok-older-r24-echo"
        mockClient.historyPages["room-a"] = [
            "tok-older-r24-echo": FfiTimelinePage(items: [olderSameMsRow], nextBatch: "tok-after-r24-echo")
        ]
        let echoHistGate = AsyncGate()
        mockClient.fetchHistoryGate = echoHistGate
        defer { Task { await echoHistGate.release() } }
        let echoHistTask = Task { await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true) }
        await echoHistGate.waitUntilEntered()
        // Outbox confirmation swaps `local-echo-floor` -> `server-confirmed-floor` (50 ms) while
        // `olderSameMsRow` (50 ms) is persisted in SQLite:
        mockClient.timelines["room-a"] = [olderSameMsRow, confirmedFloorItem] + store.timeline.dropFirst()
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertTrue(
            store.timeline.contains(where: { $0.id == "server-confirmed-floor" }),
            "Confirmed sent message must remain visible (never hidden by floor slicing)"
        )
        XCTAssertTrue(
            store.timeline.contains(where: { $0.id == "msg-000-same-ms" }),
            "Same-ms older row persisted in SQLite is exposed cleanly"
        )
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforeEchoSwap + 1,
            "Prepending older row alongside local-echo confirmation must advance paginationPrependGeneration"
        )
        // Simulate `cachedTimeline()` throwing on `hydrateRoomHistory`: `historyNextBatch` is preserved
        // and `hydrateRoomHistory` returns `false` even though the intervening live refresh bumped
        // `paginationPrependGeneration`!
        mockClient.cachedTimelineError = FfiError.Storage(message: "sqlite busy")
        await echoHistGate.release()
        let failedPrependResult = await echoHistTask.value
        mockClient.fetchHistoryGate = nil
        mockClient.cachedTimelineError = nil
        XCTAssertNil(
            failedPrependResult,
            "Failed hydrateRoomHistory must return nil even when an intervening refresh prepended"
        )
        XCTAssertEqual(
            store.historyNextBatch,
            "tok-older-r24-echo",
            "cachedTimeline failure must not advance historyNextBatch"
        )
        // Retry succeeds (returns `nil` because `olderSameMsRow` was already in `timeline`
        // before this retry started, so this retry produced no new prepend):
        let retryCommitResult = await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertNil(retryCommitResult)
        XCTAssertEqual(store.historyNextBatch, "tok-after-r24-echo")
        // Brand-new older page that commits and prepends returns its exact publishing generation:
        let brandNewOlderRow = FfiTimelineItem(
            id: "msg-0000-r43-older",
            matrixEventId: "$msg-0000-r43-older",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 10,
            bodyPlain: "Brand new older row for R43",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.historyPages["room-a", default: [:]]["tok-after-r24-echo"] = FfiTimelinePage(
            items: [brandNewOlderRow],
            nextBatch: "tok-after-r43-older"
        )
        let restoreBeforeBrandNew = store.paginationRestoreGeneration
        let brandNewRestoreToken = await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertEqual(brandNewRestoreToken?.generation, restoreBeforeBrandNew + 1, "Committed older page must increment and return paginationRestoreGeneration")
        XCTAssertEqual(brandNewRestoreToken?.qualifyingRowIds, ["msg-0000-r43-older"])
        XCTAssertEqual(store.paginationRestoreGeneration, restoreBeforeBrandNew + 1)
        // Empty older page (`page.items = []`) returns `nil` and NEVER increments `paginationRestoreGeneration`,
        // even if an unrelated prepend (or sync-first confirmation) occurred while awaiting:
        let restoreBeforeEmpty = store.paginationRestoreGeneration
        let emptyGate = AsyncGate()
        mockClient.fetchHistoryGate = emptyGate
        mockClient.historyPages["room-a", default: [:]]["tok-after-r43-older"] = FfiTimelinePage(
            items: [],
            nextBatch: nil
        )
        let emptyPageTask = Task {
            await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        }
        await emptyGate.waitUntilEntered()
        let unrelatedOlder = FfiTimelineItem(
            id: "msg-0000-r45-unrelated",
            matrixEventId: "$msg-0000-r45-unrelated",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 5,
            bodyPlain: "Unrelated live prepend",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-a"] = [unrelatedOlder] + store.timeline
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(
            store.paginationRestoreGeneration,
            restoreBeforeEmpty,
            "Unrelated refreshCachedTimeline prepend must NEVER increment paginationRestoreGeneration"
        )
        await emptyGate.release()
        let emptyCommitResult = await emptyPageTask.value
        mockClient.fetchHistoryGate = nil
        XCTAssertNil(
            emptyCommitResult,
            "Empty older page must return nil even when an unrelated prepend occurred mid-flight"
        )
        XCTAssertEqual(store.paginationRestoreGeneration, restoreBeforeEmpty)
        let noMorePagesResult = await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertNil(noMorePagesResult)

        // Round 45/46 Finding #2: `prependedPrefixIds` uses exact `localEchoId` identity matching
        // from Rust/SQLite so mid-timeline confirmations (`[A, echo, B] -> [A, confirmed, B, C]`)
        // and leading echo confirmations (`[echo, A, B] -> [confirmed, A, B]`) return `[]`, while
        // `[echo, A, B] -> [older, A, B]` returns `["older"]`, `[echo] -> [older, confirmed]`
        // returns `["older"]`, and `[pinned, A, B] -> [pinned, older, A, B]` returns `["older"]`.
        func makeRow(
            _ id: String,
            _ ts: Int64,
            _ state: FfiSendState,
            _ echoId: String?,
            serverTsObserved: Bool? = nil
        ) -> FfiTimelineItem {
            FfiTimelineItem(
                id: id,
                matrixEventId: "$\(id)",
                roomId: "room-a",
                senderId: "@me:alkem.io",
                senderName: "Me",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "M",
                senderAvatarColorIndex: 0,
                timestampMs: ts,
                bodyPlain: id,
                bodyHtml: nil,
                richBlocks: [],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: state,
                localEchoId: echoId,
                serverTsObserved: serverTsObserved ?? (state == .sent)
            )
        }
        let rowA = makeRow("A", 100, .sent, nil)
        let rowB = makeRow("B", 300, .sent, nil)
        let rowC = makeRow("C", 400, .sent, nil)
        let rowLocalEcho = makeRow("localEcho", 200, .localEcho, nil)
        let rowConfirmedEcho = makeRow("confirmedEcho", 200, .sent, "localEcho")
        let rowOlder = makeRow("older", 50, .sent, nil)
        let rowPinned = makeRow("pinned", 10, .sent, nil)
        XCTAssertTrue(
            MessengerStore.prependedPrefixIds(
                from: [rowA, rowLocalEcho, rowB],
                to: [rowA, rowConfirmedEcho, rowB, rowC]
            ).isEmpty,
            "Mid-timeline local-echo confirmation with tail append must NOT count as a prepend"
        )
        XCTAssertTrue(
            MessengerStore.prependedPrefixIds(
                from: [rowLocalEcho, rowA, rowB],
                to: [rowConfirmedEcho, rowA, rowB]
            ).isEmpty,
            "Leading local-echo confirmation swap must NOT count as a prepend"
        )
        XCTAssertEqual(
            MessengerStore.prependedPrefixIds(
                from: [rowLocalEcho, rowA, rowB],
                to: [rowOlder, rowA, rowB]
            ),
            ["older"],
            "Replacing leading echo with an unrelated older row MUST count as a prepend"
        )
        XCTAssertEqual(
            MessengerStore.prependedPrefixIds(
                from: [rowPinned, rowA, rowB],
                to: [rowPinned, rowOlder, rowA, rowB],
                pinnedId: "pinned"
            ),
            ["older"]
        )
        XCTAssertEqual(
            MessengerStore.prependedPrefixIds(
                from: [rowLocalEcho, rowA, rowB],
                to: [rowOlder, rowA, rowB, rowConfirmedEcho]
            ),
            ["older"]
        )
        XCTAssertEqual(
            MessengerStore.prependedPrefixIds(
                from: [rowLocalEcho],
                to: [rowOlder, rowConfirmedEcho]
            ),
            ["older"]
        )

        // Native timeline synchronous anchor survival resolution (`TimelineViewportPlanner.resolveSurvivingAnchor`):
        // - Follows confirmed local echoes via `localEchoId` (normal and sync-first confirmation)
        // - Falls back to next visible candidate when primary candidate was canceled/deleted
        // - Returns `nil` (no fabricated jump) when all captured visible rows disappeared
        let confirmedMatch = TimelineViewportPlanner.resolveSurvivingAnchor(
            candidates: [
                VisibleTimelineAnchor(messageId: "canceled-upload", offsetFromViewportTop: -64),
                VisibleTimelineAnchor(messageId: "localEcho", offsetFromViewportTop: 556),
            ],
            in: [rowOlder, rowA, rowConfirmedEcho, rowB]
        )
        XCTAssertEqual(confirmedMatch?.candidate.messageId, "localEcho")
        XCTAssertEqual(confirmedMatch?.candidate.offsetFromViewportTop ?? 0, 556, accuracy: 0.0001)
        XCTAssertEqual(confirmedMatch?.newIndex, 2)

        let directMatch = TimelineViewportPlanner.resolveSurvivingAnchor(
            candidates: [
                VisibleTimelineAnchor(messageId: "A", offsetFromViewportTop: 24),
                VisibleTimelineAnchor(messageId: "B", offsetFromViewportTop: 120),
            ],
            in: [rowOlder, rowA, rowB]
        )
        XCTAssertEqual(directMatch?.candidate.messageId, "A")
        XCTAssertEqual(directMatch?.newIndex, 1)

        let noneSurviving = TimelineViewportPlanner.resolveSurvivingAnchor(
            candidates: [VisibleTimelineAnchor(messageId: "deleted-only-row", offsetFromViewportTop: -64)],
            in: [rowOlder, rowA]
        )
        XCTAssertNil(noneSurviving, "When all captured visible rows disappeared, return nil without fabricating a jump")

        // Round 46/47/48: Edits-only page (`items: []`, `persistedMainItemIds: [extraOlderId]`)
        // where `TimelineUpdated` publishes `extraOlderId` at gen N, and then a later unrelated
        // refresh advances `paginationPrependGeneration` to N+1 before `hydrateRoomHistory` completes,
        // MUST increment `paginationRestoreGeneration` ONCE (never twice for N and N+1!).
        mockClient.historyPages["room-a", default: [:]][nil] = FfiTimelinePage(
            items: [],
            nextBatch: "tok-r46-edits-only",
            persistedMainItemIds: []
        )
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: false)
        let editsOnlyGate = AsyncGate()
        mockClient.fetchHistoryGate = editsOnlyGate
        mockClient.historyPages["room-a", default: [:]]["tok-r46-edits-only"] = FfiTimelinePage(
            items: [],
            nextBatch: "tok-r46-empty-cached",
            persistedMainItemIds: ["extra-older-r46"]
        )
        let genBeforeEditsOnly = store.paginationPrependGeneration
        let restoreBeforeEditsOnly = store.paginationRestoreGeneration
        let editsOnlyTask = Task {
            await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        }
        await editsOnlyGate.waitUntilEntered()
        let extraOlderRow = makeRow("extra-older-r46", 2, .sent, nil)
        mockClient.timelines["room-a"] = [extraOlderRow] + (mockClient.timelines["room-a"] ?? [])
        store.refreshCachedTimeline(for: "room-a")
        let genAfterEditsPublish = store.paginationPrependGeneration
        XCTAssertEqual(genAfterEditsPublish, genBeforeEditsOnly + 1)
        XCTAssertEqual(store.paginationRestoreGeneration, restoreBeforeEditsOnly)
        // Now an unrelated refresh advances generation again to genAfterEditsPublish + 1:
        let unrelatedAfterEdits = makeRow("unrelated-after-r47", 1, .sent, nil)
        mockClient.timelines["room-a"] = [unrelatedAfterEdits] + (mockClient.timelines["room-a"] ?? [])
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(store.paginationPrependGeneration, genAfterEditsPublish + 1)
        XCTAssertEqual(store.paginationRestoreGeneration, restoreBeforeEditsOnly)
        await editsOnlyGate.release()
        let editsOnlyRestoreToken = await editsOnlyTask.value
        mockClient.fetchHistoryGate = nil
        XCTAssertEqual(
            editsOnlyRestoreToken?.generation,
            restoreBeforeEditsOnly + 1,
            "hydrateRoomHistory must increment paginationRestoreGeneration ONCE when THIS request's rows prepended"
        )
        XCTAssertEqual(editsOnlyRestoreToken?.qualifyingRowIds, ["extra-older-r46"])
        XCTAssertEqual(store.paginationRestoreGeneration, restoreBeforeEditsOnly + 1)

        // Round 46/47 Finding #2: Page with displayable `page.items` but empty `persistedMainItemIds: []`
        // (e.g. stale/no-membership display fallback) when SQLite already holds older cached rows
        // beyond `timelineWindowLimit` MUST NOT expand `timelineWindowLimit` and MUST return `nil`.
        let manyCachedRows = (0..<260).map { idx in
            makeRow("r46-cached-\(String(format: "%03d", idx))", Int64(1000 + idx), .sent, nil)
        }
        mockClient.timelines["room-a"] = manyCachedRows
        store.selectRoom("room-b")
        store.selectRoom("room-a")
        let countBeforeEmptyBeyondLimit = store.timeline.count
        XCTAssertLessThan(countBeforeEmptyBeyondLimit, manyCachedRows.count)
        mockClient.historyPages["room-a", default: [:]][nil] = FfiTimelinePage(
            items: [],
            nextBatch: "tok-r46-empty-page",
            persistedMainItemIds: []
        )
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: false)
        let staleFallbackDisplayRow = makeRow("r47-stale-fallback-display", 500, .sent, nil)
        mockClient.historyPages["room-a", default: [:]]["tok-r46-empty-page"] = FfiTimelinePage(
            items: [staleFallbackDisplayRow],
            nextBatch: nil,
            persistedMainItemIds: []
        )
        let genBeforeEmptyBeyondLimit = store.paginationPrependGeneration
        let emptyBeyondLimitResult = await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertNil(
            emptyBeyondLimitResult,
            "Non-persisted fallback page (persistedMainItemIds == []) must return nil even when page.items is non-empty"
        )
        XCTAssertEqual(
            store.timeline.count,
            countBeforeEmptyBeyondLimit + 1,
            "Non-persisted fallback page must NOT expand timelineWindowLimit to expose unrelated cached rows"
        )
        // Restore clean `manyCachedRows` state check with truly empty `items: []` too:
        mockClient.historyPages["room-a", default: [:]][nil] = FfiTimelinePage(
            items: [],
            nextBatch: "tok-r47-truly-empty",
            persistedMainItemIds: []
        )
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: false)
        mockClient.historyPages["room-a", default: [:]]["tok-r47-truly-empty"] = FfiTimelinePage(
            items: [],
            nextBatch: nil,
            persistedMainItemIds: []
        )
        let trulyEmptyResult = await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        XCTAssertNil(trulyEmptyResult)
        XCTAssertEqual(store.timeline.count, countBeforeEmptyBeyondLimit)
        XCTAssertGreaterThanOrEqual(store.paginationPrependGeneration, genBeforeEmptyBeyondLimit)

        // Round 49/50 Finding #2: Reset to a small 5-row timeline so the event-first refresh
        // ACTUALLY displays `r49-briefly-visible` (asserting both visibility and generation bump!),
        // then flood with 320 newer rows so `r49-briefly-visible` is pushed out of even the
        // expanded window before `hydrateRoomHistory` commits -> must return `nil` without
        // incrementing `paginationRestoreGeneration`.
        let smallBaseRows = (0..<5).map { idx in
            makeRow("r50-base-\(idx)", Int64(2000 + idx), .sent, nil)
        }
        mockClient.timelines["room-a"] = smallBaseRows
        store.selectRoom("room-b")
        store.selectRoom("room-a")
        XCTAssertEqual(store.timeline.count, 5)
        mockClient.historyPages["room-a", default: [:]][nil] = FfiTimelinePage(
            items: [],
            nextBatch: "tok-r49-trimmed",
            persistedMainItemIds: []
        )
        await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: false)
        let r49Gate = AsyncGate()
        mockClient.fetchHistoryGate = r49Gate
        mockClient.historyPages["room-a", default: [:]]["tok-r49-trimmed"] = FfiTimelinePage(
            items: [],
            nextBatch: nil,
            persistedMainItemIds: ["r49-briefly-visible"]
        )
        let preGenR50 = store.paginationPrependGeneration
        let restoreBeforeR49Trim = store.paginationRestoreGeneration
        let r49Task = Task {
            await store.hydrateRoomHistory(roomId: "room-a", paginateOlder: true)
        }
        await r49Gate.waitUntilEntered()
        // Event-first refresh ACTUALLY displays `r49-briefly-visible`, recording it in `prependGenerationByItemId`:
        let r49BriefRow = makeRow("r49-briefly-visible", 1, .sent, nil)
        mockClient.timelines["room-a"] = [r49BriefRow] + smallBaseRows
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertTrue(
            store.timeline.contains(where: { $0.id == "r49-briefly-visible" }),
            "Regression precondition: event-first refresh must actually publish r49-briefly-visible"
        )
        XCTAssertEqual(
            store.paginationPrependGeneration,
            preGenR50 + 1,
            "Regression precondition: event-first refresh must record prependGenerationByItemId"
        )
        // Newer messages then push `r49-briefly-visible` out of even the expanded window before commit:
        let newerFlood = (0..<320).map { idx in
            makeRow("r49-flood-\(String(format: "%03d", idx))", Int64(5000 + idx), .sent, nil)
        }
        mockClient.timelines["room-a"] = [r49BriefRow] + newerFlood
        await r49Gate.release()
        let r49Result = await r49Task.value
        mockClient.fetchHistoryGate = nil
        XCTAssertFalse(store.timeline.contains(where: { $0.id == "r49-briefly-visible" }))
        XCTAssertNil(
            r49Result,
            "Round 49/50 Finding #2: persisted row trimmed out of final `updated` must return nil"
        )
        XCTAssertEqual(
            store.paginationRestoreGeneration,
            restoreBeforeR49Trim,
            "Trimmed persisted row must NOT increment paginationRestoreGeneration"
        )

        // Round 25 Finding #3: `[echo, A, B] -> [older, A, B, confirmed]` keeps `A` at index 1
        // (`newIdx == oldIdx`), yet the prefix ahead of `A` changed (`[echo] -> [older]`), so
        // `paginationPrependGeneration` MUST still advance!
        let tailConfirmedItem = FfiTimelineItem(
            id: "server-confirmed-tail",
            matrixEventId: "$server-confirmed-tail",
            roomId: "room-a",
            senderId: "@me:alkem.io",
            senderName: "Me",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "M",
            senderAvatarColorIndex: 2,
            timestampMs: 9_000,
            bodyPlain: "Confirmed echo with later server timestamp",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let olderReplacementPrefix = FfiTimelineItem(
            id: "msg-0000-prefix-swap",
            matrixEventId: "$msg-0000-prefix-swap",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 5,
            bodyPlain: "Older row taking index 0",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let baseRows = Array(store.timeline.prefix(2))
        mockClient.timelines["room-a"] = [echoFloorItem] + baseRows
        store.refreshCachedTimeline(for: "room-a")
        let genBeforePrefixSwap = store.paginationPrependGeneration
        mockClient.timelines["room-a"] = [olderReplacementPrefix] + baseRows + [tailConfirmedItem]
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforePrefixSwap + 1,
            "Prefix swap [echo, A, B] -> [older, A, B, confirmed] must advance paginationPrependGeneration"
        )

        // Round 26 Finding #1: `[pinned, A, B] -> [pinned, older, A, B]` keeps `pinned` at index 0
        // (`0 -> 0`) while `A` shifts `1 -> 2`; MUST advance `paginationPrependGeneration`!
        // Meanwhile `[pinned, A, B] -> [pinned, A, B, C]` (tail append) MUST NOT advance it.
        let pinnedOldItem = FfiTimelineItem(
            id: "pinned-0",
            matrixEventId: "$pinned-0",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 1,
            bodyPlain: "Pinned search hit at index 0",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let midOlderItem = FfiTimelineItem(
            id: "mid-older-1",
            matrixEventId: "$mid-older-1",
            roomId: "room-a",
            senderId: "@alice:alkem.io",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 3,
            bodyPlain: "Older row inserted between pinned and A",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-a"] = [pinnedOldItem] + baseRows
        store.refreshCachedTimeline(for: "room-a")
        let genBeforePinnedAppend = store.paginationPrependGeneration
        mockClient.timelines["room-a"] = [pinnedOldItem] + baseRows + [tailConfirmedItem]
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforePinnedAppend,
            "Tail append [pinned, A, B] -> [pinned, A, B, C] must NOT advance paginationPrependGeneration"
        )
        mockClient.timelines["room-a"] = [pinnedOldItem, midOlderItem] + baseRows + [tailConfirmedItem]
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforePinnedAppend + 1,
            "Insert behind pinned [pinned, A, B] -> [pinned, older, A, B] must advance paginationPrependGeneration"
        )

        // Round 27 Finding #1: `[echo1, echo2, A, B] -> [older, A, B, confirmed1, confirmed2]`
        // shifts `A` from index 2 to index 1 (`newIdx < oldIdx`), yet `older` is a brand-new item
        // ahead of surviving row `A`; single-pass O(N) detector MUST advance generation!
        let echoFloorItem2 = FfiTimelineItem(
            id: "local-echo-floor-2",
            matrixEventId: "local-echo-floor-2",
            roomId: "room-a",
            senderId: "@me:alkem.io",
            senderName: "Me",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "M",
            senderAvatarColorIndex: 2,
            timestampMs: 51,
            bodyPlain: "Second leading local echo",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .localEcho
        )
        let tailConfirmedItem2 = FfiTimelineItem(
            id: "server-confirmed-tail-2",
            matrixEventId: "$server-confirmed-tail-2",
            roomId: "room-a",
            senderId: "@me:alkem.io",
            senderName: "Me",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "M",
            senderAvatarColorIndex: 2,
            timestampMs: 9_001,
            bodyPlain: "Second confirmed echo with later server timestamp",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mockClient.timelines["room-a"] = [echoFloorItem, echoFloorItem2] + baseRows
        store.refreshCachedTimeline(for: "room-a")
        let genBeforeTwoEchoShift = store.paginationPrependGeneration
        mockClient.timelines["room-a"] = [olderReplacementPrefix] + baseRows + [tailConfirmedItem, tailConfirmedItem2]
        store.refreshCachedTimeline(for: "room-a")
        XCTAssertEqual(
            store.paginationPrependGeneration,
            genBeforeTwoEchoShift + 1,
            "[echo1, echo2, A, B] -> [older, A, B, confirmed1, confirmed2] must advance paginationPrependGeneration"
        )

        // Round 23 Finding #1:
        // (a) `subscribeEvents` throwing in `bootstrap()` must NOT call `restoreSession()` or `startSync()`.
        let subFailClient = MockAlkemioClient()
        subFailClient.restoreResult = true
        subFailClient.subscribeEventsError = FfiError.Internal(message: "wake thread spawn failed")
        let subFailStore = MessengerStore(
            dataDir: "/tmp/alkemio-subfail-test",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in subFailClient }
        )
        await subFailStore.bootstrap()
        XCTAssertEqual(subFailStore.sessionState, .signedOut, "Failed subscribeEvents must not enter .signedIn")
        XCTAssertEqual(subFailClient.restoreSessionCalls, 0, "Failed subscribeEvents must not activate Rust via restoreSession")
        XCTAssertFalse(subFailClient.startedSync, "Failed subscribeEvents must not call startSync()")
        XCTAssertNotNil(subFailStore.errorBanner, "Failed subscribeEvents must surface error")

        // (b) `subscribeEvents` throwing in `signIn()` must NOT call `completeLogin()` or `startSync()`.
        let signInSubFailClient = MockAlkemioClient()
        signInSubFailClient.subscribeEventsError = FfiError.Internal(message: "wake thread spawn failed")
        let signInSubFailStore = MessengerStore(
            dataDir: "/tmp/alkemio-signin-subfail-test",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in signInSubFailClient }
        )
        await signInSubFailStore.signIn()
        XCTAssertEqual(signInSubFailStore.sessionState, .signedOut)
        XCTAssertEqual(signInSubFailClient.completeLoginCalls, 0, "Failed subscribeEvents must not call completeLogin()")
        XCTAssertFalse(signInSubFailClient.startedSync)
        XCTAssertNotNil(signInSubFailStore.errorBanner)

        // (c) `startSync()` throwing after `restoreSession()` must retire the runtime before `.signedOut`.
        let syncFailClient = MockAlkemioClient()
        syncFailClient.restoreResult = true
        syncFailClient.startSyncError = FfiError.Internal(message: "sync bootstrap failed")
        let syncFailStore = MessengerStore(
            dataDir: "/tmp/alkemio-syncfail-test",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in syncFailClient }
        )
        await syncFailStore.bootstrap()
        XCTAssertEqual(syncFailStore.sessionState, .signedOut)
        XCTAssertTrue(
            syncFailClient.didShutdown || syncFailClient.didForceShutdown,
            "Failed startSync after restoreSession must retire Rust runtime before showing .signedOut"
        )
        XCTAssertNotNil(syncFailStore.errorBanner)

        // (d) Round 24 Finding #3: If BOTH `startSync()` AND `shutdown()` throw (reversible shutdown
        // leaves the authenticated Rust runtime + outbox + subscription live), store MUST stay
        // `.signedIn` with `.error(...)` syncStatus rather than showing `.signedOut`!
        let stickySyncFailClient = MockAlkemioClient()
        stickySyncFailClient.restoreResult = true
        stickySyncFailClient.startSyncError = FfiError.Internal(message: "sync bootstrap failed")
        stickySyncFailClient.shutdownErrors = [FfiError.Internal(message: "pending login revocations")]
        let stickySyncFailStore = MessengerStore(
            dataDir: "/tmp/alkemio-sticky-syncfail-test",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in stickySyncFailClient }
        )
        await stickySyncFailStore.bootstrap()
        XCTAssertEqual(
            stickySyncFailStore.sessionState,
            .signedIn,
            "Must never show .signedOut when reversible shutdown leaves Rust authenticated"
        )
        XCTAssertEqual(stickySyncFailClient.issuedSubscriptions.first?.cancelled, false)
        XCTAssertEqual(stickySyncFailStore.syncStatus, .disconnected)
        XCTAssertNotNil(stickySyncFailStore.errorBanner)

        // (e) Round 25 Finding #4: If `startSync()` fails with `FfiError.Unauthenticated` AND
        // `shutdown()` throws (e.g. retirement timeout), store MUST stay `.signedOut` (never `.signedIn`).
        let unauthSyncFailClient = MockAlkemioClient()
        unauthSyncFailClient.restoreResult = true
        unauthSyncFailClient.startSyncError = FfiError.Unauthenticated(message: "logged out")
        unauthSyncFailClient.shutdownErrors = [FfiError.Internal(message: "retirement timed out")]
        let unauthSyncFailStore = MessengerStore(
            dataDir: "/tmp/alkemio-unauth-syncfail-test",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in unauthSyncFailClient }
        )
        await unauthSyncFailStore.bootstrap()
        XCTAssertEqual(
            unauthSyncFailStore.sessionState,
            .signedOut,
            "FfiError.Unauthenticated from startSync must stay .signedOut even when shutdown throws"
        )
        XCTAssertNotNil(unauthSyncFailStore.errorBanner)

        await store.signOut()
    }

    func testWPM3bRound64PinnedBottomReadReceiptAndSameRoomAnimationEpochInvalidation() async {
        // Finding #1: Queued bottom receipt pinned to `evt-1` MUST NOT advance to a newly
        // arrived unseen `evt-2` before the user has actually scrolled to `evt-2`.
        let mockClient = MockAlkemioClient()
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-pin",
                matrixRoomId: "!room-pin:alkem.io",
                kind: .group,
                title: "Pinned Read Room",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 2,
                highlightCount: 0,
                lastMessageId: "evt-2",
                lastMessagePreview: "New unseen message",
                lastMessageTsMs: 2_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]
        mockClient.timelines["room-pin"] = [
            FfiTimelineItem(
                id: "evt-1",
                matrixEventId: "$evt-1",
                roomId: "room-pin",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 1_000,
                bodyPlain: "Seen message",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            ),
            FfiTimelineItem(
                id: "evt-2",
                matrixEventId: "$evt-2",
                roomId: "room-pin",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 2_000,
                bodyPlain: "Unseen message arrived while queued",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        ]

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-r64-pin-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom("room-pin")
        await Task.yield()

        await store.markCurrentRoomReadIfNeeded(target: .pinned(eventId: "evt-1"))
        XCTAssertEqual(mockClient.markedReadCalls.count, 1)
        XCTAssertEqual(
            mockClient.markedReadCalls.last?.eventId,
            "evt-1",
            "Pinned bottom receipt must mark evt-1 read and never advance past it to unseen evt-2"
        )

        // Round 65 Finding #1: `.pinned(eventId: nil)` (bottom observed when only local/pending
        // messages existed) MUST NEVER fall back to `timeline.last` and mark newly arrived `evt-2` read.
        await store.markCurrentRoomReadIfNeeded(target: .pinned(eventId: nil))
        XCTAssertEqual(
            mockClient.markedReadCalls.count,
            1,
            ".pinned(eventId: nil) must never mark a newly arrived sent message read"
        )

        // Unknown / redacted pinned ID must be a no-op (never silently fall back to evt-2).
        await store.markCurrentRoomReadIfNeeded(target: .pinned(eventId: "evt-missing"))
        XCTAssertEqual(mockClient.markedReadCalls.count, 1)

        // Explicit unpinned force-read (e.g. scroll-to-bottom button) advances to latest evt-2.
        await store.markCurrentRoomReadIfNeeded(force: true)
        XCTAssertEqual(mockClient.markedReadCalls.count, 2)
        XCTAssertEqual(mockClient.markedReadCalls.last?.eventId, "evt-2")

        // Round 65 Finding #2: Anchor preservation skips while an animated jump is in flight or
        // when layout did not mutate (routine unread/typing refresh), preventing jump cancellation.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 1,
                didPrepend: false,
                wasAtBottom: false,
                layoutMutated: true
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 1,
                didPrepend: true,
                wasAtBottom: false,
                layoutMutated: true
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 0,
                didPrepend: false,
                wasAtBottom: false,
                layoutMutated: false
            )
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 0,
                didPrepend: true,
                wasAtBottom: true,
                layoutMutated: true
            )
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 0,
                didPrepend: false,
                wasAtBottom: false,
                layoutMutated: true
            )
        )

        // Round 65 Finding #3: Legacy scrollbar narrowing width (600 -> 585pt) triggers remeasurement.
        XCTAssertTrue(
            TimelineViewportPlanner.needsWidthRemeasurement(
                measuredWidth: 600,
                currentWidth: 585,
                entryCount: 12
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.needsWidthRemeasurement(
                measuredWidth: 600,
                currentWidth: 599.7,
                entryCount: 12
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.needsWidthRemeasurement(
                measuredWidth: 600,
                currentWidth: 585,
                entryCount: 0
            )
        )

        // Finding #4: Same-room newer viewport command invalidates earlier in-flight jump completion.
        let earlierJumpEpoch: UInt64 = 1
        let newerSameRoomJumpEpoch: UInt64 = earlierJumpEpoch &+ 1
        XCTAssertFalse(
            TimelineViewportPlanner.isAnimationCompletionValid(
                capturedEpoch: earlierJumpEpoch,
                currentEpoch: newerSameRoomJumpEpoch
            ),
            "Newer jump in the same room must invalidate older in-flight jump completion"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.isAnimationCompletionValid(
                capturedEpoch: newerSameRoomJumpEpoch,
                currentEpoch: newerSameRoomJumpEpoch
            )
        )

        // Round 66 Finding #1: Tail-follow retargets when message B arrives during message A's
        // bottom-follow animation, while an in-flight search jump is never disturbed.
        XCTAssertTrue(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: false,
                wasAtBottom: false,
                programmaticAnimationCount: 1,
                isAnimatingTailFollow: true
            ),
            "Message B arriving mid-tail-follow must retarget tail-follow animation"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: false,
                wasAtBottom: true,
                programmaticAnimationCount: 1,
                isAnimatingTailFollow: false
            ),
            "In-flight search jump must not be clobbered by tail-follow"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: true,
                wasAtBottom: false,
                programmaticAnimationCount: 1,
                isAnimatingTailFollow: true
            ),
            "Round 67 Finding #2: Prepend during active tail-follow animation must retarget tail-follow"
        )

        // Round 66 Finding #2: Single-row measurement width (585pt) must not mask full-table
        // lastTableLayoutWidth (600pt) when a legacy scrollbar narrows the clip view.
        let lastTableLayoutWidth: CGFloat = 600
        let postLayoutWidth: CGFloat = 585
        XCTAssertTrue(
            TimelineViewportPlanner.needsWidthRemeasurement(
                measuredWidth: lastTableLayoutWidth,
                currentWidth: postLayoutWidth,
                entryCount: 12
            )
        )

        // Round 66 Finding #3: Delayed `.pinned(eventId: nil)` MUST NOT erase a newer manual
        // `Mark as Unread` on an empty/local-only room.
        mockClient.rooms = [
            FfiRoomSummary(
                id: "room-empty",
                matrixRoomId: "!room-empty:alkem.io",
                kind: .group,
                title: "Empty Room",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]
        mockClient.timelines["room-empty"] = []
        store.refreshCachedRooms()
        store.selectRoom("room-empty")
        await Task.yield()

        let epochBeforeManualUnread = store.manualUnreadEpoch(for: "room-empty")
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        let epochAfterManualUnread = store.manualUnreadEpoch(for: "room-empty")
        XCTAssertGreaterThan(epochAfterManualUnread, epochBeforeManualUnread)
        XCTAssertTrue(store.selectedRoom?.isMarkedUnread == true)

        // (a) Delayed observation captured before Mark as Unread (wasMarkedUnread == false) -> no-op
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(
                eventId: nil,
                allowEmptyUnreadClear: false,
                expectedManualUnreadEpoch: epochBeforeManualUnread
            )
        )
        XCTAssertTrue(
            store.selectedRoom?.isMarkedUnread == true,
            "Delayed empty-room bottom observation from before Mark as Unread must not clear it"
        )

        // (b) Delayed observation with stale manualUnreadEpoch -> no-op
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(
                eventId: nil,
                allowEmptyUnreadClear: true,
                expectedManualUnreadEpoch: epochBeforeManualUnread
            )
        )
        XCTAssertTrue(
            store.selectedRoom?.isMarkedUnread == true,
            "Delayed empty-room bottom observation with stale manualUnreadEpoch must not clear newer Mark as Unread"
        )

        // (c) Current observation matching manualUnreadEpoch clears manual unread cleanly
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(
                eventId: nil,
                allowEmptyUnreadClear: true,
                expectedManualUnreadEpoch: epochAfterManualUnread
            )
        )
        XCTAssertFalse(
            store.selectedRoom?.isMarkedUnread == true,
            "Fresh empty-room bottom observation with matching manualUnreadEpoch should clear manual unread"
        )

        // Round 67 Finding #1: Even if an empty-room `setRoomMarkedUnread(false)` is ALREADY
        // suspended mid-`await` when the user clicks `Mark as Unread`, `setMarkedUnread(true)`
        // serializes behind it and executes strictly LAST so SQLite ends up `isMarkedUnread == true`.
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        let raceEpoch = store.manualUnreadEpoch(for: "room-empty")
        let falseGate = AsyncGate()
        mockClient.setRoomMarkedUnreadFalseGate = falseGate
        mockClient.markedUnreadCalls.removeAll()

        let emptyClearTask = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(
                    eventId: nil,
                    allowEmptyUnreadClear: true,
                    expectedManualUnreadEpoch: raceEpoch
                )
            )
        }
        await falseGate.waitUntilEntered()

        let manualUnreadTask = Task {
            await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        }
        await Task.yield()

        mockClient.setRoomMarkedUnreadFalseGate = nil
        await falseGate.release()
        await emptyClearTask.value
        await manualUnreadTask.value

        XCTAssertEqual(
            mockClient.markedUnreadCalls.map(\.1),
            [false, true],
            "setMarkedUnread(true) must serialize after in-flight setRoomMarkedUnread(false)"
        )
        XCTAssertTrue(
            store.selectedRoom?.isMarkedUnread == true,
            "Final persisted state must remain isMarkedUnread == true after serialized race"
        )

        // Round 68 Finding #1: Prepend finishing an active tail-follow animation preserves its
        // carried pending read receipt so the bottom receipt is not dropped.
        XCTAssertTrue(
            TimelineViewportPlanner.shouldMarkReadAfterTailFollow(
                carriedTailReadReceipt: true,
                didAppendAtTail: false,
                hasCompletedInitialPositioning: true,
                tailIsSent: true
            ),
            "Carried tail-follow read receipt must be preserved when prepend snaps to bottom"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldMarkReadAfterTailFollow(
                carriedTailReadReceipt: false,
                didAppendAtTail: false,
                hasCompletedInitialPositioning: true,
                tailIsSent: true
            )
        )
        // Round 70 Finding #3: Live unread arriving ahead of a `.localEcho` tail during
        // tail-follow snap still marks read when no unread divider is active.
        XCTAssertTrue(
            TimelineViewportPlanner.shouldMarkReadAfterTailFollow(
                carriedTailReadReceipt: false,
                didAppendAtTail: false,
                hasCompletedInitialPositioning: true,
                tailIsSent: false,
                hasLiveUnreadAtBottom: true
            ),
            "Live unread arriving ahead of a .localEcho tail must mark read on bottom snap"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldMarkReadAfterTailFollow(
                carriedTailReadReceipt: false,
                didAppendAtTail: false,
                hasCompletedInitialPositioning: true,
                tailIsSent: false,
                hasLiveUnreadAtBottom: false
            ),
            "Without live unread (e.g. unreadCount == 0 or unread divider active), .localEcho bottom snap must not mark read"
        )

        // Round 68 Finding #2: Stalled network `markRoomAsRead` (`setMarkedUnread(..., false)`)
        // MUST NOT block a subsequent local `Mark as Unread` (`setMarkedUnread(..., true)`).
        let readGate = AsyncGate()
        mockClient.markRoomAsReadGate = readGate
        mockClient.markedUnreadCalls.removeAll()

        let stalledReadTask = Task {
            await store.setMarkedUnread(roomId: "room-empty", markedUnread: false)
        }
        await readGate.waitUntilEntered()

        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        XCTAssertEqual(
            mockClient.markedUnreadCalls.map(\.1),
            [true],
            "Local Mark as Unread must complete immediately even while markRoomAsRead network call is stalled"
        )
        mockClient.markRoomAsReadGate = nil
        await readGate.release()
        await stalledReadTask.value

        // Round 69 Finding #2: An older `setMarkedUnread(..., false)` waiting behind an in-flight
        // local write is aborted if a newer `setMarkedUnread(..., true)` bumps `manualUnreadEpoch`.
        let olderReadGate = AsyncGate()
        mockClient.setRoomMarkedUnreadFalseGate = olderReadGate
        mockClient.markRoomAsReadCalls.removeAll()
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        let olderReadEpoch = store.manualUnreadEpoch(for: "room-empty")
        mockClient.markedUnreadCalls.removeAll()

        let blockerClear = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(
                    eventId: nil,
                    allowEmptyUnreadClear: true,
                    expectedManualUnreadEpoch: olderReadEpoch
                )
            )
        }
        await olderReadGate.waitUntilEntered()

        let olderMarkRead = Task {
            await store.setMarkedUnread(roomId: "room-empty", markedUnread: false)
        }
        await Task.yield()

        let newerMarkUnread = Task {
            await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        }
        await Task.yield()

        mockClient.setRoomMarkedUnreadFalseGate = nil
        await olderReadGate.release()
        await blockerClear.value
        await olderMarkRead.value
        await newerMarkUnread.value

        XCTAssertTrue(
            mockClient.markRoomAsReadCalls.isEmpty,
            "Older Mark as Read waiting behind local queue must abort once a newer Mark as Unread bumps manualUnreadEpoch"
        )
        XCTAssertTrue(
            store.selectedRoom?.isMarkedUnread == true,
            "Newer Mark as Unread must win over older queued Mark as Read"
        )

        // Round 68/69 Finding #3: VC conversation reset bumps roomLifetimeEpoch, drains any
        // already-dispatched pre-reset local write BEFORE calling client.resetVirtualContributorConversation,
        // and cancels any queued `setMarkedUnread` mutation so it cannot mark the replacement room unread.
        let resetGate = AsyncGate()
        mockClient.setRoomMarkedUnreadFalseGate = resetGate
        mockClient.resetVCRooms.removeAll()
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        let preResetEpoch = store.manualUnreadEpoch(for: "room-empty")
        mockClient.markedUnreadCalls.removeAll()

        let preResetClear = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(
                    eventId: nil,
                    allowEmptyUnreadClear: true,
                    expectedManualUnreadEpoch: preResetEpoch
                )
            )
        }
        await resetGate.waitUntilEntered()

        // Queue a `setMarkedUnread(true)` behind the suspended local clear, then start VC reset!
        let queuedManualUnread = Task {
            await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)
        }
        await Task.yield()
        let resetTask = Task {
            await store.resetVirtualContributorConversation(roomId: "room-empty")
        }
        while !store.isMutatingRoomInfo {
            await Task.yield()
        }
        XCTAssertTrue(
            mockClient.resetVCRooms.isEmpty,
            "VC reset must wait for already-dispatched pre-reset local write to drain before resetting"
        )

        // Round 70 Finding #1: A NEW `setMarkedUnread(true)` invoked AFTER the drain started
        // (capturing the already-bumped roomLifetimeEpoch) must be rejected while reset is in flight!
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)

        mockClient.setRoomMarkedUnreadFalseGate = nil
        await resetGate.release()
        await preResetClear.value
        await queuedManualUnread.value
        let resetSucceeded = await resetTask.value
        XCTAssertTrue(resetSucceeded)
        XCTAssertEqual(mockClient.resetVCRooms, ["room-empty"])

        XCTAssertEqual(
            mockClient.markedUnreadCalls.map(\.1),
            [false],
            "Both pre-reset queued and during-drain setMarkedUnread(true) calls must never write to the replacement conversation"
        )
        XCTAssertFalse(
            store.selectedRoom?.isMarkedUnread == true,
            "Replacement conversation after VC reset must remain read"
        )

        // Round 70 Finding #2: Marking room B unread while room A's `setMarkedUnread(roomA, false)`
        // is awaiting `markRoomAsRead` MUST NOT abort room A or skip `onRoomMarkedRead(roomA)`.
        mockClient.rooms.append(
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!room-b:alkem.io",
                kind: .group,
                title: "Room B",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        )
        store.refreshCachedRooms()
        await store.setMarkedUnread(roomId: "room-empty", markedUnread: true)

        var markedReadCallbackRooms: [String] = []
        store.onRoomMarkedRead = { markedReadCallbackRooms.append($0) }
        mockClient.markRoomAsReadCalls.removeAll()

        let crossRoomReadGate = AsyncGate()
        mockClient.markRoomAsReadGate = crossRoomReadGate
        let roomAMarkRead = Task {
            await store.setMarkedUnread(roomId: "room-empty", markedUnread: false)
        }
        await crossRoomReadGate.waitUntilEntered()

        // Mark room B unread while room A is awaiting markRoomAsRead:
        await store.setMarkedUnread(roomId: "room-b", markedUnread: true)

        mockClient.markRoomAsReadGate = nil
        await crossRoomReadGate.release()
        await roomAMarkRead.value

        XCTAssertEqual(mockClient.markRoomAsReadCalls, ["room-empty"])
        XCTAssertEqual(
            markedReadCallbackRooms,
            ["room-empty"],
            "Marking room B unread must not cancel room A's Mark as Read or skip onRoomMarkedRead(roomA)"
        )
        XCTAssertFalse(store.rooms.first(where: { $0.id == "room-empty" })?.isMarkedUnread == true)
        XCTAssertTrue(store.rooms.first(where: { $0.id == "room-b" })?.isMarkedUnread == true)

        // Round 71 Finding #1: Completing an older `setMarkedUnread(roomB, true)` MUST NOT
        // double-bump `manualUnreadEpoch(for: roomB)` and cancel a newer `setMarkedUnread(roomB, false)`.
        await store.setMarkedUnread(roomId: "room-b", markedUnread: false)
        XCTAssertFalse(store.rooms.first(where: { $0.id == "room-b" })?.isMarkedUnread == true)

        let trueGate = AsyncGate()
        mockClient.setRoomMarkedUnreadTrueGate = trueGate
        mockClient.markRoomAsReadCalls.removeAll()
        markedReadCallbackRooms.removeAll()

        let olderMarkUnreadTask = Task {
            await store.setMarkedUnread(roomId: "room-b", markedUnread: true)
        }
        await trueGate.waitUntilEntered()

        let newerMarkReadTask = Task {
            await store.setMarkedUnread(roomId: "room-b", markedUnread: false)
        }
        await Task.yield()

        mockClient.setRoomMarkedUnreadTrueGate = nil
        await trueGate.release()
        await olderMarkUnreadTask.value
        await newerMarkReadTask.value

        XCTAssertEqual(
            mockClient.markRoomAsReadCalls,
            ["room-b"],
            "Newer Mark as Read waiting behind older Mark as Unread must not be cancelled by refreshCachedRooms double-bump"
        )
        XCTAssertEqual(markedReadCallbackRooms, ["room-b"])
        XCTAssertFalse(store.rooms.first(where: { $0.id == "room-b" })?.isMarkedUnread == true)

        // Round 71 Finding #2a & #2b & #3: Sent-message pinned receipts respect manualUnreadEpoch,
        // roomLifecycleInFlightCountByRoom, and deduplicate overlapping non-forced markRead calls.
        mockClient.timelines["room-b"] = [
            FfiTimelineItem(
                id: "evt-b-1",
                matrixEventId: "$evt-b-1",
                roomId: "room-b",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 3_000,
                bodyPlain: "Sent message in room B",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        ]
        if let idx = mockClient.rooms.firstIndex(where: { $0.id == "room-b" }) {
            mockClient.rooms[idx].unreadCount = 1
        }
        store.refreshCachedRooms()
        store.selectRoom("room-b")
        await Task.yield()

        // (2a) Stale manualUnreadEpoch after newer Mark as Unread aborts sent-message pinned markRead
        let staleEpochForRoomB = store.manualUnreadEpoch(for: "room-b")
        await store.setMarkedUnread(roomId: "room-b", markedUnread: true)
        mockClient.markedReadCalls.removeAll()
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(
                eventId: "evt-b-1",
                allowEmptyUnreadClear: false,
                expectedManualUnreadEpoch: staleEpochForRoomB
            )
        )
        XCTAssertTrue(
            mockClient.markedReadCalls.isEmpty,
            "Stale pinned sent-message receipt after newer Mark as Unread must not call markRead"
        )

        // (2b) Sent-message pinned markRead during in-flight VC reset is rejected immediately
        let lifecycleGate = AsyncGate()
        mockClient.setRoomMarkedUnreadTrueGate = lifecycleGate
        let drainBlocker = Task {
            await store.setMarkedUnread(roomId: "room-b", markedUnread: true)
        }
        await lifecycleGate.waitUntilEntered()
        let vcResetInFlight = Task {
            await store.resetVirtualContributorConversation(roomId: "room-b")
        }
        while !store.isMutatingRoomInfo {
            await Task.yield()
        }
        let currentEpochDuringReset = store.manualUnreadEpoch(for: "room-b")
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(
                eventId: "evt-b-1",
                allowEmptyUnreadClear: false,
                expectedManualUnreadEpoch: currentEpochDuringReset
            )
        )
        XCTAssertTrue(
            mockClient.markedReadCalls.isEmpty,
            "Sent-message markRead during in-flight VC reset must be rejected"
        )
        mockClient.setRoomMarkedUnreadTrueGate = nil
        await lifecycleGate.release()
        await drainBlocker.value
        _ = await vcResetInFlight.value

        // (3) Overlapping non-forced markCurrentRoomReadIfNeeded for the same (roomId, eventId)
        // deduplicates to a single client.markRead call while the first is in flight.
        mockClient.timelines["room-b"] = [
            FfiTimelineItem(
                id: "evt-b-2",
                matrixEventId: "$evt-b-2",
                roomId: "room-b",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 4_000,
                bodyPlain: "Post-reset message",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        ]
        if let idx = mockClient.rooms.firstIndex(where: { $0.id == "room-b" }) {
            mockClient.rooms[idx].unreadCount = 1
        }
        store.refreshCachedRooms()
        store.selectRoom("room-empty")
        store.selectRoom("room-b")
        await Task.yield()

        mockClient.markedReadCalls.removeAll()
        let dedupeGate = AsyncGate()
        mockClient.markReadGate = dedupeGate
        let freshEpochB = store.manualUnreadEpoch(for: "room-b")

        let firstMarkRead = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(
                    eventId: "evt-b-2",
                    allowEmptyUnreadClear: false,
                    expectedManualUnreadEpoch: freshEpochB
                )
            )
        }
        await dedupeGate.waitUntilEntered()

        let duplicateMarkRead = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(
                    eventId: "evt-b-2",
                    allowEmptyUnreadClear: false,
                    expectedManualUnreadEpoch: freshEpochB
                )
            )
        }
        await duplicateMarkRead.value

        mockClient.markReadGate = nil
        await dedupeGate.release()
        await firstMarkRead.value

        XCTAssertEqual(
            mockClient.markedReadCalls.count,
            1,
            "Overlapping non-forced markRead calls for the same (roomId, eventId) must deduplicate to 1 dispatch"
        )

        // Round 72 Finding #2: Per-(roomId, eventId, manualUnreadEpoch) token sets:
        // (a) Starting a receipt for evt-b-3 while evt-b-2 is in flight MUST NOT evict evt-b-2;
        //     a second non-forced receipt for evt-b-2 still deduplicates.
        // (b) After Mark as Unread bumps manualUnreadEpoch, a fresh bottom read for evt-b-2 at
        //     the new epoch dispatches even while the older epoch's receipt for evt-b-2 is still in flight.
        mockClient.timelines["room-b"] = [
            FfiTimelineItem(
                id: "evt-b-2",
                matrixEventId: "$evt-b-2",
                roomId: "room-b",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 4_000,
                bodyPlain: "Post-reset message 2",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            ),
            FfiTimelineItem(
                id: "evt-b-3",
                matrixEventId: "$evt-b-3",
                roomId: "room-b",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 5_000,
                bodyPlain: "Post-reset message 3",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        ]
        if let idx = mockClient.rooms.firstIndex(where: { $0.id == "room-b" }) {
            mockClient.rooms[idx].unreadCount = 2
        }
        store.refreshCachedRooms()
        store.selectRoom("room-empty")
        store.selectRoom("room-b")
        await Task.yield()

        mockClient.markedReadCalls.removeAll()
        let gateA = AsyncGate()
        let gateB = AsyncGate()
        mockClient.markReadGatesByEventId["evt-b-2"] = gateA
        mockClient.markReadGatesByEventId["evt-b-3"] = gateB
        let epoch0 = store.manualUnreadEpoch(for: "room-b")

        let readATask = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(eventId: "evt-b-2", allowEmptyUnreadClear: false, expectedManualUnreadEpoch: epoch0)
            )
        }
        await gateA.waitUntilEntered()

        let readBTask = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(eventId: "evt-b-3", allowEmptyUnreadClear: false, expectedManualUnreadEpoch: epoch0)
            )
        }
        await gateB.waitUntilEntered()

        // Duplicate A at epoch0 must still be deduplicated even though B started!
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(eventId: "evt-b-2", allowEmptyUnreadClear: false, expectedManualUnreadEpoch: epoch0)
        )

        // Now user marks room unread -> bumps epoch0 to epoch1 -> fresh bottom read for A at epoch1
        // MUST dispatch (not be dropped by epoch0's in-flight A)!
        await store.setMarkedUnread(roomId: "room-b", markedUnread: true)
        let epoch1 = store.manualUnreadEpoch(for: "room-b")
        XCTAssertGreaterThan(epoch1, epoch0)

        mockClient.markReadGatesByEventId.removeValue(forKey: "evt-b-2")
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(eventId: "evt-b-2", allowEmptyUnreadClear: false, expectedManualUnreadEpoch: epoch1)
        )

        mockClient.markReadGatesByEventId.removeAll()
        await gateA.release()
        await gateB.release()
        await readATask.value
        await readBTask.value

        let evt2Dispatches = mockClient.markedReadCalls.filter { $0.eventId == "evt-b-2" }.count
        let evt3Dispatches = mockClient.markedReadCalls.filter { $0.eventId == "evt-b-3" }.count
        XCTAssertEqual(evt2Dispatches, 2, "evt-b-2 must dedupe duplicate at epoch0 and still dispatch fresh receipt at epoch1")
        XCTAssertEqual(evt3Dispatches, 1, "evt-b-3 must dispatch once")

        // Round 73 Finding #3: Pre-leave in-flight receipt for evt-b-2 MUST NOT suppress a fresh
        // post-rejoin receipt for evt-b-2 (distinct roomLifetimeEpoch in InFlightMarkReadKey).
        if let idx = mockClient.rooms.firstIndex(where: { $0.id == "room-b" }) {
            mockClient.rooms[idx].unreadCount = 1
        }
        store.refreshCachedRooms()
        mockClient.markedReadCalls.removeAll()
        let preLeaveGate = AsyncGate()
        mockClient.markReadGatesByEventId["evt-b-2"] = preLeaveGate
        let preLeaveEpoch = store.manualUnreadEpoch(for: "room-b")
        let preLeaveReadTask = Task {
            await store.markCurrentRoomReadIfNeeded(
                target: .pinned(eventId: "evt-b-2", allowEmptyUnreadClear: false, expectedManualUnreadEpoch: preLeaveEpoch)
            )
        }
        await preLeaveGate.waitUntilEntered()

        // Leave room-b (bumps roomLifetimeEpoch), then rejoin room-b while pre-leave receipt is still suspended:
        await store.leaveRoom(roomId: "room-b")
        mockClient.rooms.removeAll { $0.id == "room-b" }
        mockClient.rooms.append(
            FfiRoomSummary(
                id: "room-b",
                matrixRoomId: "!room-b:alkem.io",
                kind: .group,
                title: "Room B",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 1,
                highlightCount: 0,
                lastMessageId: "evt-b-2",
                lastMessagePreview: "Post-reset message 2",
                lastMessageTsMs: 4_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        )
        store.refreshCachedRooms()
        store.selectRoom("room-b")
        await Task.yield()

        let postRejoinEpoch = store.manualUnreadEpoch(for: "room-b")
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(eventId: "evt-b-2", allowEmptyUnreadClear: false, expectedManualUnreadEpoch: postRejoinEpoch)
        )
        XCTAssertEqual(
            mockClient.markedReadCalls.filter { $0.eventId == "evt-b-2" }.count,
            1,
            "Post-rejoin receipt for evt-b-2 must dispatch immediately while pre-leave receipt is still suspended"
        )

        await preLeaveGate.release()
        await preLeaveReadTask.value
        XCTAssertEqual(
            mockClient.markedReadCalls.filter { $0.eventId == "evt-b-2" }.count,
            2,
            "Both post-rejoin and released pre-leave mock calls should now be recorded"
        )

        // Round 76 Finding #1 & #3: Opening a room (`selectRoom`) and completing `hydrateRoomHistory`
        // (even with trailing `fullyReadEventId` and a new message arriving during hydration) MUST send
        // ZERO automatic `markRead` calls until a viewport bottom observation arrives!
        mockClient.rooms.removeAll { $0.id == "room-open-no-eager-read" }
        mockClient.rooms.append(
            FfiRoomSummary(
                id: "room-open-no-eager-read",
                matrixRoomId: "!room-open-no-eager-read:alkem.io",
                kind: .group,
                title: "Open No Eager Read Room",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: "evt-open-tail",
                lastMessagePreview: "Tail message",
                lastMessageTsMs: 6_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        )
        mockClient.timelines["room-open-no-eager-read"] = [
            FfiTimelineItem(
                id: "evt-open-tail",
                matrixEventId: "$evt-open-tail",
                roomId: "room-open-no-eager-read",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 6_000,
                bodyPlain: "Tail message",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        ]
        store.refreshCachedRooms()
        mockClient.markedReadCalls.removeAll()
        let openHydrateGate = AsyncGate()
        mockClient.fetchHistoryGate = openHydrateGate

        store.selectRoom("room-open-no-eager-read")
        await openHydrateGate.waitUntilEntered()

        // Simulate a newly arriving message while hydration is pending (user may have scrolled up):
        mockClient.timelines["room-open-no-eager-read"]?.append(
            FfiTimelineItem(
                id: "evt-open-new",
                matrixEventId: "$evt-open-new",
                roomId: "room-open-no-eager-read",
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: 7_000,
                bodyPlain: "New message during hydration",
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        )

        mockClient.fetchHistoryGate = nil
        await openHydrateGate.release()
        while store.isLoadingHistory {
            await Task.yield()
        }
        await Task.yield()

        XCTAssertTrue(
            mockClient.markedReadCalls.isEmpty,
            "selectRoom hydration must send ZERO automatic markRead calls without a viewport bottom observation"
        )

        // Once the viewport explicitly observes bottom at evt-open-new, markRead dispatches cleanly once:
        let openEpoch = store.manualUnreadEpoch(for: "room-open-no-eager-read")
        await store.markCurrentRoomReadIfNeeded(
            target: .pinned(
                eventId: "evt-open-new",
                allowEmptyUnreadClear: false,
                expectedManualUnreadEpoch: openEpoch
            )
        )
        XCTAssertEqual(mockClient.markedReadCalls.map(\.eventId), ["evt-open-new"])

        // Round 77 Finding #2: `AVPlayableFileResolver` must treat Rust `{key}.{uuid}` cache files
        // as non-playable extensions and produce an extension-bearing symlink (`.mp4` / `.m4a`),
        // while returning a real `.mp4` path directly.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r77-av-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let uuidCachedVideo = tempDir.appendingPathComponent("abc123.\(UUID().uuidString)")
        try? Data("fake-mp4".utf8).write(to: uuidCachedVideo)
        let resolvedVideo = AVPlayableFileResolver.playableURL(
            for: uuidCachedVideo,
            filename: "demo.mp4",
            mimeType: "video/mp4"
        )
        XCTAssertEqual(resolvedVideo.pathExtension, "mp4")
        XCTAssertNotEqual(resolvedVideo.path, uuidCachedVideo.path)
        let resolvedVideoAttrs = try? FileManager.default.attributesOfItem(atPath: resolvedVideo.path)
        let sourceVideoAttrs = try? FileManager.default.attributesOfItem(atPath: uuidCachedVideo.path)
        XCTAssertEqual(resolvedVideoAttrs?[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(
            resolvedVideoAttrs?[.systemFileNumber] as? NSNumber,
            sourceVideoAttrs?[.systemFileNumber] as? NSNumber
        )

        let uuidCachedAudio = tempDir.appendingPathComponent("def456.\(UUID().uuidString)")
        try? Data("fake-m4a".utf8).write(to: uuidCachedAudio)
        let resolvedAudio = AVPlayableFileResolver.playableURL(
            for: uuidCachedAudio,
            filename: nil,
            mimeType: "audio/mp4"
        )
        XCTAssertEqual(resolvedAudio.pathExtension, "m4a")
        XCTAssertNotEqual(resolvedAudio.path, uuidCachedAudio.path)

        let directMp4 = tempDir.appendingPathComponent("already-playable.mp4")
        try? Data("fake-mp4".utf8).write(to: directMp4)
        let resolvedDirect = AVPlayableFileResolver.playableURL(
            for: directMp4,
            filename: "already-playable.mp4",
            mimeType: "video/mp4"
        )
        XCTAssertEqual(resolvedDirect.standardizedFileURL.path, directMp4.standardizedFileURL.path)

        // Round 77 Finding #3: Viewport read receipts require BOTH active app and visible window.
        XCTAssertTrue(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: true,
                isWindowVisible: true
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: false,
                isWindowVisible: true
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: true,
                isWindowVisible: false
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: false,
                isWindowVisible: false
            )
        )

        // Round 78 Finding #1: Active user drag cancels tail-follow even if `isAnimatingTailFollow` or `wasAtBottom`.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: false,
                wasAtBottom: true,
                programmaticAnimationCount: 1,
                isAnimatingTailFollow: true,
                isUserDragging: true
            ),
            "Active user drag must suppress tail-follow even while tail-follow animation was active"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: false,
                wasAtBottom: true,
                programmaticAnimationCount: 0,
                isAnimatingTailFollow: false,
                isUserDragging: true
            )
        )

        // Round 78 Finding #3: Unrecognized attachment suffix (`recording.bin`) must fall through
        // to the recognized MIME type (`audio/mp4` -> `.m4a`).
        let binCachedAudio = tempDir.appendingPathComponent("ghi789.\(UUID().uuidString)")
        try? Data("fake-m4a-bin".utf8).write(to: binCachedAudio)
        let resolvedBinAudio = AVPlayableFileResolver.playableURL(
            for: binCachedAudio,
            filename: "recording.bin",
            mimeType: "audio/mp4"
        )
        XCTAssertEqual(
            resolvedBinAudio.pathExtension,
            "m4a",
            "Generic .bin filename suffix must fall through to audio/mp4 -> .m4a"
        )
        XCTAssertNotEqual(resolvedBinAudio.path, binCachedAudio.path)

        let binCachedAac = tempDir.appendingPathComponent("jkl012.\(UUID().uuidString)")
        try? Data("fake-aac-bin".utf8).write(to: binCachedAac)
        let resolvedBinAac = AVPlayableFileResolver.playableURL(
            for: binCachedAac,
            filename: "recording.bin",
            mimeType: "audio/aac"
        )
        XCTAssertEqual(
            resolvedBinAac.pathExtension,
            "aac",
            "ADTS audio/aac must resolve to .aac rather than .m4a"
        )
        XCTAssertNotEqual(resolvedBinAac.path, binCachedAac.path)

        await store.signOut()
    }

    func testWPM3bRound85SlowHydrationPreservesPendingJumpAndClearsMissingTarget() async throws {
        let mockClient = MockAlkemioClient()
        let roomA = "8006ca67-0000-4000-8000-0000000000a1"
        let roomB = "8006ca67-0000-4000-8000-0000000000b2"
        let targetEventId = "9117db78-0000-4000-8000-0000000000e1"
        let missingEventId = "9117db78-0000-4000-8000-0000000000e9"
        let otherEventId = "9117db78-0000-4000-8000-0000000000e2"

        func makeTestRoom(id: String, title: String) -> FfiRoomSummary {
            FfiRoomSummary(
                id: id,
                matrixRoomId: "!\(id):alkem.io",
                kind: .group,
                title: title,
                topic: nil,
                avatarMxc: nil,
                unreadCount: 1,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: 1_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        }
        func makeTestItem(id: String, roomId: String, body: String, ts: Int64) -> FfiTimelineItem {
            FfiTimelineItem(
                id: id,
                matrixEventId: "$\(id)",
                roomId: roomId,
                senderId: "peer-1",
                senderName: "Peer",
                timestampMs: ts,
                bodyPlain: body,
                bodyHtml: nil,
                richBlocks: [],
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        }

        mockClient.rooms = [
            makeTestRoom(id: roomA, title: "Room A"),
            makeTestRoom(id: roomB, title: "Room B"),
        ]
        // Initially uncached timelines so opening via matrix.to must wait for fetchRoomHistory.
        mockClient.timelines[roomA] = []
        mockClient.timelines[roomB] = []

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-r85-jump-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        store.highlightClearDelay = .milliseconds(50)
        await store.signIn(with: AppConnectionConfig())

        // Part 1: Slow fetchRoomHistory exceeds highlightClearDelay; scrollToMessageId must stay
        // armed until the target message hydrates, and only clear AFTER the highlight timer fires.
        let gateA = AsyncGate()
        mockClient.fetchHistoryGate = gateA
        let linkA = try XCTUnwrap(URL(string: "https://matrix.to/#/!\(roomA):alkem.io/$\(targetEventId)"))
        XCTAssertTrue(store.handleInAppURL(linkA))
        XCTAssertEqual(store.selectedRoomId, roomA)
        XCTAssertEqual(store.scrollToMessageId, targetEventId)

        await gateA.waitUntilEntered()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(
            store.scrollToMessageId,
            targetEventId,
            "Slow history hydration must not let the highlight timer clear scrollToMessageId before the target row arrives"
        )

        // Round 88 Finding #1: User scrolling cancels a pending jump ONLY when the target is
        // already in the timeline, NOT while scrolling up to paginate an older unloaded page.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                scrollToMessageId: targetEventId,
                targetExistsInTimeline: false
            ),
            "Scrolling up to paginate an older page must not cancel a pending jump whose target is not yet loaded"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                scrollToMessageId: targetEventId,
                targetExistsInTimeline: true
            ),
            "Manual scrolling must cancel a pending jump whose target is already in the timeline"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                scrollToMessageId: targetEventId,
                targetExistsInTimeline: true,
                isOngoingPreservedGesture: true
            ),
            "Ongoing live-scroll gesture that began while target was unloaded must not cancel the jump mid-gesture when page 2 arrives"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                scrollToMessageId: targetEventId,
                isPendingJump: false,
                targetExistsInTimeline: true
            ),
            "Scrolling after a jump has already settled must not spuriously re-cancel its highlight"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldAnimatePendingJump(isPaginationAssisted: true),
            "Pagination-assisted jump must snap synchronously so subsequent discrete wheel ticks cannot cancel it"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldAnimatePendingJump(isPaginationAssisted: false),
            "Direct in-room jump should animate smoothly"
        )
        XCTAssertFalse(
            TimelineViewportPlanner.canShortCircuitOffsetChange(
                currentOffsetY: 420,
                targetOffsetY: 420,
                programmaticAnimationCount: 1,
                tolerance: 0.5
            ),
            "Model-layer equality while an animation is in flight must not short-circuit completion before the presentation layer settles"
        )
        XCTAssertTrue(
            TimelineViewportPlanner.canShortCircuitOffsetChange(
                currentOffsetY: 420,
                targetOffsetY: 420.2,
                programmaticAnimationCount: 0,
                tolerance: 0.5
            ),
            "Settled viewport within tolerance and no active animation may short-circuit cleanly"
        )

        mockClient.timelines[roomA] = [
            makeTestItem(id: targetEventId, roomId: roomA, body: "Linked target", ts: 1000)
        ]
        await gateA.release()
        for _ in 0..<40 where !store.timeline.contains(where: { $0.id == targetEventId }) {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(store.timeline.contains(where: { $0.id == targetEventId }))

        // Round 88 Finding #3: Highlight timer must NOT fire while the native list has not yet
        // executed the jump (e.g. deferred during an active user drag/scroll).
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(
            store.scrollToMessageId,
            targetEventId,
            "Unexecuted/gesture-deferred jump must not be cleared by its own highlight timer before execution"
        )

        // Once the native list confirms it executed the jump, the highlight timer starts and clears it.
        store.didExecuteScrollToMessage(
            roomId: roomA,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            messageId: targetEventId,
            nonce: store.scrollToMessageNonce
        )
        for _ in 0..<40 where store.scrollToMessageId != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(
            store.scrollToMessageId,
            "Highlight timer must clear scrollToMessageId after the native list executes the jump"
        )

        // Part 2: Nonexistent / out-of-window target must remain armed while older history pages
        // remain (`historyNextBatch != nil`), then clear once pagination exhausts history (`nil`),
        // UNLESS a newer jump request was issued after the exhausting fetch started (Round 88 #2).
        let gateB = AsyncGate()
        mockClient.fetchHistoryGate = gateB
        let otherItemB = makeTestItem(id: otherEventId, roomId: roomB, body: "Different message", ts: 2000)
        mockClient.historyPages[roomB] = [
            nil: FfiTimelinePage(items: [otherItemB], nextBatch: "page-2"),
            "page-2": FfiTimelinePage(items: [], nextBatch: nil),
        ]
        let linkB = try XCTUnwrap(URL(string: "https://matrix.to/#/!\(roomB):alkem.io/$\(missingEventId)"))
        XCTAssertTrue(store.handleInAppURL(linkB))
        XCTAssertEqual(store.selectedRoomId, roomB)
        XCTAssertEqual(store.scrollToMessageId, missingEventId)

        await gateB.waitUntilEntered()
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.scrollToMessageId, missingEventId)

        mockClient.timelines[roomB] = [otherItemB]
        await gateB.release()
        for _ in 0..<40 where store.isLoadingHistory {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.historyNextBatch, "page-2")
        XCTAssertEqual(
            store.scrollToMessageId,
            missingEventId,
            "Unresolved linked message must stay preserved while older history pages remain"
        )

        // Round 88 Finding #2: Issuing a newer jump while an older-history fetch is in flight
        // must NOT be cleared when that older-history fetch completes with nextBatch == nil.
        let gateB2 = AsyncGate()
        mockClient.fetchHistoryGate = gateB2
        let newerLiveEventId = "9117db78-0000-4000-8000-0000000000ea"
        let paginateTask = Task {
            await store.hydrateRoomHistory(roomId: roomB, paginateOlder: true)
        }
        await gateB2.waitUntilEntered()
        store.jumpToMessage(id: newerLiveEventId)
        await gateB2.release()
        _ = await paginateTask.value
        XCTAssertNil(store.historyNextBatch)
        XCTAssertEqual(
            store.scrollToMessageId,
            newerLiveEventId,
            "An exhausting history fetch that started before a newer jump must not clear the newer jump"
        )

        // When a history fetch starts WITH the same jump nonce and completes with nextBatch == nil
        // without finding the target, it DOES clear scrollToMessageId.
        mockClient.fetchHistoryGate = nil
        mockClient.historyPages[roomB] = [
            nil: FfiTimelinePage(items: [otherItemB], nextBatch: nil),
        ]
        await store.hydrateRoomHistory(roomId: roomB, paginateOlder: false)
        XCTAssertNil(
            store.scrollToMessageId,
            "Exhausting history without the linked message for the same jump nonce must clear scrollToMessageId"
        )

        // Part 3: Failed fetchRoomHistory preserves scrollToMessageId so a later sync/refresh
        // publishing the linked message still allows the native list to execute the jump.
        let roomC = "8006ca67-0000-4000-8000-0000000000c3"
        let retryEventId = "9117db78-0000-4000-8000-0000000000e3"
        mockClient.rooms.append(makeTestRoom(id: roomC, title: "Room C"))
        mockClient.timelines[roomC] = []
        store.refreshCachedRooms()
        let gateC = AsyncGate()
        mockClient.fetchHistoryGate = gateC
        mockClient.fetchHistoryError = FfiError.Internal(message: "transient 503")
        let linkC = try XCTUnwrap(URL(string: "https://matrix.to/#/!\(roomC):alkem.io/$\(retryEventId)"))
        XCTAssertTrue(store.handleInAppURL(linkC))
        await gateC.waitUntilEntered()
        await gateC.release()
        for _ in 0..<40 where store.isLoadingHistory {
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(
            store.scrollToMessageId,
            retryEventId,
            "Failed fetchRoomHistory must preserve scrollToMessageId until a later sync delivers the message"
        )
        mockClient.fetchHistoryGate = nil
        mockClient.fetchHistoryError = nil
        mockClient.timelines[roomC] = [
            makeTestItem(id: retryEventId, roomId: roomC, body: "Arrived via sync", ts: 3000)
        ]
        store.refreshCachedTimeline(for: roomC)
        XCTAssertEqual(store.scrollToMessageId, retryEventId)
        store.didExecuteScrollToMessage(
            roomId: roomC,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            messageId: retryEventId,
            nonce: store.scrollToMessageNonce
        )
        for _ in 0..<40 where store.scrollToMessageId != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(
            store.scrollToMessageId,
            "Executing the jump after sync delivers the linked message must start and complete the highlight timer"
        )

        // Part 4: Repeated jumpToMessage to the same ID bumps scrollToMessageNonce so a
        // previously canceled jump re-arms cleanly, and selectSearchHit cancels/fences an
        // earlier jumpToMessage highlight timer for the same message.
        let nonceBefore = store.scrollToMessageNonce
        store.jumpToMessage(id: retryEventId)
        let nonceFirst = store.scrollToMessageNonce
        XCTAssertEqual(nonceFirst, nonceBefore + 1)
        store.didExecuteScrollToMessage(
            roomId: roomC,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            messageId: retryEventId,
            nonce: nonceFirst
        )
        store.jumpToMessage(id: retryEventId)
        XCTAssertEqual(
            store.scrollToMessageNonce,
            nonceFirst + 1,
            "Re-jumping to the same message ID must increment scrollToMessageNonce"
        )
        XCTAssertEqual(store.scrollToMessageId, retryEventId)

        let hitItem = makeTestItem(id: retryEventId, roomId: roomC, body: "Arrived via sync", ts: 3000)
        let searchHit = FfiSearchHit(
            roomId: roomC,
            message: hitItem,
            rank: 1.0,
            eventsBefore: [],
            eventsAfter: []
        )
        store.selectSearchHit(searchHit)
        store.didExecuteScrollToMessage(
            roomId: roomC,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            messageId: retryEventId,
            nonce: store.scrollToMessageNonce
        )
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(
            store.scrollToMessageId,
            retryEventId,
            "selectSearchHit must remain pinned and cancel/fence an earlier jumpToMessage highlight timer"
        )

        // Round 89 Finding #3: Canceling a jump before execution or mid-animation clears
        // scrollToMessageId immediately for matching nonce, while ignoring stale nonces.
        store.jumpToMessage(id: retryEventId)
        let activeNonce = store.scrollToMessageNonce
        store.cancelPendingScrollToMessage(
            roomId: roomC,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            nonce: activeNonce - 1
        )
        XCTAssertEqual(
            store.scrollToMessageId,
            retryEventId,
            "Stale cancel nonce must not clear a newer jump request"
        )
        store.cancelPendingScrollToMessage(
            roomId: roomC,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            nonce: activeNonce
        )
        XCTAssertNil(
            store.scrollToMessageId,
            "Matching cancel nonce must clear scrollToMessageId so row does not stay highlighted"
        )

        store.clearHighlightedSearchHit()
        XCTAssertNil(store.scrollToMessageId)

        await store.signOut()
    }

    func testProdPolishFileAttachmentStagingMentionKeyboardNavigationAndThreadMentions() async throws {
        // 1. Attachment filename sanitization & openable temp-file staging (.pptx / .pdf)
        XCTAssertEqual(
            AttachmentFileActions.sanitizedFilename("server-and-client-show-and-tell.pptx"),
            "server-and-client-show-and-tell.pptx"
        )
        XCTAssertEqual(
            AttachmentFileActions.sanitizedFilename("../../evil:name.pdf"),
            ".._.._evil_name.pdf"
        )
        XCTAssertEqual(
            AttachmentFileActions.sanitizedFilename(
                "   ",
                fallbackMimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
            ),
            "attachment.pptx"
        )
        XCTAssertEqual(
            AttachmentFileActions.sanitizedFilename("...", fallbackMimeType: "application/pdf"),
            "attachment.pdf"
        )

        let tempCacheFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("opaque-cache-\(UUID().uuidString)")
        try Data("pptx-payload".utf8).write(to: tempCacheFile)
        defer { try? FileManager.default.removeItem(at: tempCacheFile) }
        let stagedOpenURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: tempCacheFile,
            filename: "how-server-go-works.pdf",
            mimeType: "application/pdf"
        )
        defer {
            _ = Darwin.chmod(stagedOpenURL.deletingLastPathComponent().path, 0o700)
            _ = Darwin.chmod(stagedOpenURL.path, 0o644)
            try? FileManager.default.removeItem(at: stagedOpenURL.deletingLastPathComponent())
        }
        XCTAssertEqual(stagedOpenURL.lastPathComponent, "how-server-go-works.pdf")
        XCTAssertEqual(try Data(contentsOf: stagedOpenURL), Data("pptx-payload".utf8))
        // Round 1 Finding #1: Mutating the staged copy (even after unlocking read-only perms)
        // must NEVER mutate the cached original.
        _ = Darwin.chmod(stagedOpenURL.deletingLastPathComponent().path, 0o700)
        _ = Darwin.chmod(stagedOpenURL.path, 0o644)
        try Data("edited-in-external-app".utf8).write(to: stagedOpenURL)
        XCTAssertEqual(
            try Data(contentsOf: tempCacheFile),
            Data("pptx-payload".utf8),
            "External edits to a staged openable attachment must not mutate Messenger's cached original"
        )

        // 2. Composer `@mention` keyboard navigation resolution
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 126, charactersIgnoringModifiers: nil, modifiers: [], hasMarkedText: false),
            .moveUp
        )
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 125, charactersIgnoringModifiers: nil, modifiers: [], hasMarkedText: false),
            .moveDown
        )
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 48, charactersIgnoringModifiers: "\t", modifiers: [], hasMarkedText: false),
            .accept
        )
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 36, charactersIgnoringModifiers: "\r", modifiers: [], hasMarkedText: false),
            .accept
        )
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 53, charactersIgnoringModifiers: nil, modifiers: [], hasMarkedText: false),
            .dismiss
        )
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 48, charactersIgnoringModifiers: "\t", modifiers: [], hasMarkedText: true),
            .none,
            "Active IME composition must never be intercepted by autocomplete"
        )
        XCTAssertEqual(
            ComposerAutocompleteKeyAction.resolve(keyCode: 36, charactersIgnoringModifiers: "\r", modifiers: [.shift], hasMarkedText: false),
            .none,
            "Shift+Return must not accept autocomplete"
        )

        // 3. Thread composer `@mention` selection binds and transmits m.mentions
        let mockClient = MockAlkemioClient()
        let roomId = "room-thread-mention"
        let rootId = "evt-root-1"
        let peer = FfiRoomMember(
            actorId: "actor-polina",
            matrixUserId: "@actor-polina:alkem.io",
            displayName: "Polina Boneva",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        mockClient.rooms = [
            FfiRoomSummary(
                id: roomId,
                matrixRoomId: "!\(roomId):alkem.io",
                kind: .group,
                title: "Team",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: rootId,
                lastMessagePreview: "Root",
                lastMessageTsMs: 1_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]
        mockClient.members = [peer]
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-polish-\(UUID().uuidString)",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            clientFactory: { _, _ in mockClient }
        )
        await store.signIn(with: AppConnectionConfig())
        store.selectRoom(roomId)
        await store.loadMembers(for: roomId)
        store.openThread(rootMessageId: rootId)
        store.onThreadComposerTextChanged("👋 @Pol")
        let query = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.threadComposerText))
        store.applyThreadMention(.member(peer), query: query, rootId: rootId)
        XCTAssertEqual(store.threadComposerText, "👋 @Polina Boneva ")
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMentions.last?.userIds, ["actor-polina"])
        // "👋 " is 5 UTF-8 bytes (4-byte emoji + 1-byte space); "@Polina Boneva" is 14 UTF-8 bytes -> 5..<19.
        XCTAssertEqual(
            mockClient.sentMentionSpans.last,
            [FfiMentionSpan(startUtf8: 5, endUtf8: 19, actorUuid: "actor-polina")],
            "Exact UTF-8 mention byte spans must account for multi-byte Unicode before the mention"
        )

        // Exact occurrence span preservation when `@Anna` is followed by literal ` Smith`
        // while another member is named `Anna Smith`:
        let anna = FfiRoomMember(
            actorId: "actor-anna",
            matrixUserId: "@actor-anna:alkem.io",
            displayName: "Anna",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let annaSmith = FfiRoomMember(
            actorId: "actor-anna-smith",
            matrixUserId: "@actor-anna-smith:alkem.io",
            displayName: "Anna Smith",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let exactAnna = MentionParser.extractMentions(
            in: "@Anna Smith",
            members: [anna, annaSmith],
            selections: [SelectedMention(target: .actor(anna.actorId), token: "@Anna", location: 0)],
            allowRoomMention: false
        )
        XCTAssertEqual(exactAnna.userIds, ["actor-anna"])
        XCTAssertEqual(
            exactAnna.mentionSpans,
            [FfiMentionSpan(startUtf8: 0, endUtf8: 5, actorUuid: "actor-anna")],
            "Selected @Anna followed by literal ' Smith' must emit ONLY @Anna's exact byte span"
        )

        // Round 2 Finding #1: Duplicate display names ("Alex" x2) must NOT be guessed by
        // hand-typed fallback, and editing an existing message mentioning alex2 must preserve
        // alex2's exact actor UUID and span.
        let alex1Id = "11111111-0000-4000-8000-000000000001"
        let alex2Id = "22222222-0000-4000-8000-000000000002"
        let alex1 = FfiRoomMember(
            actorId: alex1Id,
            matrixUserId: "@\(alex1Id):alkem.io",
            displayName: "Alex",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let alex2 = FfiRoomMember(
            actorId: alex2Id,
            matrixUserId: "@\(alex2Id):alkem.io",
            displayName: "Alex",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let ambiguousHandTyped = MentionParser.extractMentions(
            in: "Hey @Alex",
            members: [alex1, alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(ambiguousHandTyped.userIds.isEmpty, "Ambiguous hand-typed @Alex must not guess an actor UUID")
        XCTAssertTrue(ambiguousHandTyped.mentionSpans.isEmpty, "Ambiguous hand-typed @Alex must not emit a span")

        mockClient.members = [alex1, alex2]
        await store.loadMembers(for: roomId)
        let existingAlex2Message = FfiTimelineItem(
            id: "evt-edit-alex2",
            matrixEventId: "$evt-edit-alex2",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_500,
            bodyPlain: "Hey @Alex please review",
            bodyHtml: "Hey <a href=\"https://matrix.to/#/@\(alex2Id):alkem.io\">@Alex</a> please review",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Hey "),
                    .link(label: "@Alex", url: "https://matrix.to/#/@\(alex2Id):alkem.io"),
                    .text(text: " please review"),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.beginEdit(item: existingAlex2Message)
        let oldLen = store.composerText.count
        store.onComposerTextChanged(
            "Hey @Alex please review soon",
            edit: TextEditRange(replacedRange: oldLen..<oldLen, replacementLength: 5)
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.last?.userIds, [alex2Id])
        XCTAssertEqual(
            mockClient.sentMentionSpans.last,
            [FfiMentionSpan(startUtf8: 4, endUtf8: 9, actorUuid: alex2Id)],
            "Editing a message with a duplicate-display-name mention must preserve the original actor UUID and span"
        )

        // Round 3 Finding #1: Two ambiguous "Anna Smith" members + one unique "Anna" member.
        // Hand-typing "Hi @Anna Smith" must reserve the longer ambiguous token so "@Anna"
        // cannot steal the prefix and mention the wrong person.
        let annaUnique = FfiRoomMember(
            actorId: "712a4d1b-0000-4000-8000-000000000001",
            matrixUserId: "@712a4d1b-0000-4000-8000-000000000001:alkem.io",
            displayName: "Anna",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let annaSmith1 = FfiRoomMember(
            actorId: "712a4d1b-0000-4000-8000-000000000002",
            matrixUserId: "@712a4d1b-0000-4000-8000-000000000002:alkem.io",
            displayName: "Anna Smith",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let annaSmith2 = FfiRoomMember(
            actorId: "712a4d1b-0000-4000-8000-000000000003",
            matrixUserId: "@712a4d1b-0000-4000-8000-000000000003:alkem.io",
            displayName: "Anna Smith",
            avatarMxc: nil,
            role: .member,
            presence: .online
        )
        let ambiguousPrefixResult = MentionParser.extractMentions(
            in: "Hi @Anna Smith please check",
            members: [annaUnique, annaSmith1, annaSmith2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            ambiguousPrefixResult.userIds.isEmpty,
            "Unique shorter @Anna must NOT steal the prefix of an ambiguous @Anna Smith"
        )
        XCTAssertTrue(
            ambiguousPrefixResult.mentionSpans.isEmpty,
            "No mention span should be emitted for an ambiguous longer display name"
        )

        // Round 3 Finding #2: When a message contains literal `@Alex` inside a code span BEFORE
        // a real `@Alex` pill, `reconstructSelections` must skip past the code span and bind the
        // real pill's offset so editing preserves the real mention instead of attaching to code.
        let codeThenRealPill = FfiTimelineItem(
            id: "evt-edit-code-then-pill",
            matrixEventId: "$evt-edit-code-then-pill",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_600,
            bodyPlain: "Use `@Alex` like @Alex does",
            bodyHtml: "Use <code>@Alex</code> like <a href=\"https://matrix.to/#/@\(alex2Id):alkem.io\">@Alex</a> does",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Use "),
                    .code(code: "@Alex"),
                    .text(text: " like "),
                    .link(label: "@Alex", url: "https://matrix.to/#/@\(alex2Id):alkem.io"),
                    .text(text: " does"),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let reconstructed = MentionParser.reconstructSelections(from: codeThenRealPill)
        XCTAssertEqual(
            reconstructed,
            [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: 17)],
            "reconstructSelections must bind to the real @Alex pill (UTF-16 offset 17), not the earlier `@Alex` code span (offset 5)"
        )

        // Round 4 Finding #1: Multiline inline code (`foo\n@Alex`) normalizes `\n` -> `' '` in
        // `FfiInlineSpan.code`, so `reconstructSelections` must still advance past the multiline
        // code span in `bodyPlain` and bind the later real `@Alex` pill.
        let multilineCodeThenRealPill = FfiTimelineItem(
            id: "evt-edit-multiline-code",
            matrixEventId: "$evt-edit-multiline-code",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_650,
            bodyPlain: "Run `foo\n@Alex` then @Alex",
            bodyHtml: "Run <code>foo @Alex</code> then <a href=\"https://matrix.to/#/@\(alex2Id):alkem.io\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Run "),
                    .code(code: "foo @Alex"),
                    .text(text: " then "),
                    .link(label: "@Alex", url: "https://matrix.to/#/@\(alex2Id):alkem.io"),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        XCTAssertEqual(
            MentionParser.reconstructSelections(from: multilineCodeThenRealPill),
            [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: 21)],
            "reconstructSelections must advance past multiline inline code (`foo\\n@Alex`) to bind the real @Alex at offset 21"
        )

        // Round 4 #2 + Round 5 #1: A plain `matrix.to` profile link whose actor is NOT in
        // `item.mentionedUserIds` must reconstruct as `.literal` so `extractMentions` hand-typed
        // fallback cannot promote it into a mention during an unrelated edit.
        let profileLinkNotMentioned = FfiTimelineItem(
            id: "evt-edit-profile-link",
            matrixEventId: "$evt-edit-profile-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_660,
            bodyPlain: "See @Alex profile",
            bodyHtml: "See <a href=\"https://matrix.to/#/@\(alex2Id):alkem.io\">@Alex</a> profile",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "@Alex", url: "https://matrix.to/#/@\(alex2Id):alkem.io"),
                    .text(text: " profile"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let profileSelections = MentionParser.reconstructSelections(from: profileLinkNotMentioned)
        let profileURL = "https://matrix.to/#/@\(alex2Id):alkem.io"
        XCTAssertEqual(
            profileSelections,
            [SelectedMention(target: .preservedLink(url: profileURL), token: "@Alex", location: 4)],
            "Plain matrix.to profile link must reconstruct as .preservedLink to preserve its anchor without mentioning"
        )
        let profileExtract = MentionParser.extractMentions(
            in: "See @Alex profile!",
            members: [alex2],
            selections: profileSelections,
            allowRoomMention: false
        )
        XCTAssertTrue(
            profileExtract.userIds.isEmpty && profileExtract.mentionSpans.isEmpty,
            "Hand-typed fallback must NOT promote a plain matrix.to profile link into a mention on edit"
        )
        XCTAssertEqual(
            profileExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 9, url: profileURL)],
            "Unrelated edit of a plain matrix.to profile link must preserve its anchor via preservedLinks"
        )

        // Round 7 #1 & #2: `"See Alex and ask @Alex"` where first `Alex` is a non-mention profile
        // link and second `@Alex` is a genuine mention of `alex2`:
        // - Cursor must NOT skip ahead over `Alex` to consume `@Alex`.
        // - Unrelated edit must preserve the profile link in `editMessage.preservedLinks` AND keep
        //   `alex2` in `mentionUserIds`/`mentionSpans`.
        let alex1ProfileURL = "https://matrix.to/#/@\(alex1Id):alkem.io"
        let profileThenMentionItem = FfiTimelineItem(
            id: "evt-edit-profile-then-mention",
            matrixEventId: "$evt-edit-profile-then-mention",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_662,
            bodyPlain: "See Alex and ask @Alex",
            bodyHtml: "See <a href=\"\(alex1ProfileURL)\">Alex</a> and ask <a href=\"\(profileURL)\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "Alex", url: alex1ProfileURL),
                    .text(text: " and ask "),
                    .link(label: "@Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.beginEdit(item: profileThenMentionItem)
        let prevEditLen = store.composerText.count
        store.onComposerTextChanged(
            "See Alex and ask @Alex today",
            edit: TextEditRange(replacedRange: prevEditLen..<prevEditLen, replacementLength: 6)
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.last?.userIds, [alex2Id])
        XCTAssertEqual(
            mockClient.sentMentionSpans.last,
            [FfiMentionSpan(startUtf8: 17, endUtf8: 22, actorUuid: alex2Id)]
        )
        XCTAssertEqual(
            mockClient.sentPreservedLinks.last,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 8, url: alex1ProfileURL)]
        )

        // Round 7 #2b: Plain non-mention profile link `"See Alex"` edited cleanly -> `preservedLinks`
        // sent with empty `userIds`/`mentionSpans`; wrapping `Alex` in backticks drops `preservedLinks`.
        let plainProfileItem = FfiTimelineItem(
            id: "evt-edit-plain-profile",
            matrixEventId: "$evt-edit-plain-profile",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_663,
            bodyPlain: "See Alex",
            bodyHtml: "See <a href=\"\(alex1ProfileURL)\">Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "Alex", url: alex1ProfileURL),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let plainProfileSelections = MentionParser.reconstructSelections(from: plainProfileItem)
        let plainProfileBackticked = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                plainProfileSelections,
                from: "See Alex",
                to: "See `Alex",
                edit: TextEditRange(replacedRange: 4..<4, replacementLength: 1)
            ),
            from: "See `Alex",
            to: "See `Alex`",
            edit: TextEditRange(replacedRange: 9..<9, replacementLength: 1)
        )
        let backtickedProfileExtract = MentionParser.extractMentions(
            in: "See `Alex`",
            members: [alex1],
            selections: plainProfileBackticked,
            allowRoomMention: false
        )
        XCTAssertTrue(
            backtickedProfileExtract.preservedLinks.isEmpty && backtickedProfileExtract.userIds.isEmpty,
            "Wrapping a preserved link in inline backticks must drop preservedLinks via Rust prose check"
        )

        // Round 5 #2: Earlier HTML `<code>foo</code>` (no backticks in `bodyPlain`) + middle
        // `@Alex` mention pill + later backtick `` `foo` `` — `advanceCursorPastInlineCode` must
        // pick the earlier HTML match rather than jumping over `@Alex` to the later backtick span.
        let htmlCodeBeforeBacktickCode = FfiTimelineItem(
            id: "evt-edit-html-then-backtick",
            matrixEventId: "$evt-edit-html-then-backtick",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_665,
            bodyPlain: "Use foo with @Alex and `foo`",
            bodyHtml: "Use <code>foo</code> with <a href=\"https://matrix.to/#/@\(alex2Id):alkem.io\">@Alex</a> and <code>foo</code>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Use "),
                    .code(code: "foo"),
                    .text(text: " with "),
                    .link(label: "@Alex", url: "https://matrix.to/#/@\(alex2Id):alkem.io"),
                    .text(text: " and "),
                    .code(code: "foo"),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        XCTAssertEqual(
            MentionParser.reconstructSelections(from: htmlCodeBeforeBacktickCode),
            [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: 13)],
            "Earlier HTML <code>foo</code> must not jump past middle @Alex pill to later backtick `foo`"
        )

        // Round 4 #3 + Round 5 #3: `mentionsRoom == true` with 1 prose `@room` binds `.room`;
        // with multiple prose `@room`s, binds a `.preservedRoom` group that preserves
        // `mentionRoom == true` on unrelated edits and drops it if ANY occurrence is deleted.
        let singleProseRoomMention = FfiTimelineItem(
            id: "evt-edit-room-single",
            matrixEventId: "$evt-edit-room-single",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_670,
            bodyPlain: "Use `@room` carefully, @room!",
            bodyHtml: "Use <code>@room</code> carefully, @room!",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Use "),
                    .code(code: "@room"),
                    .text(text: " carefully, @room!"),
                ])
            ],
            mentionedUserIds: [],
            mentionsRoom: true,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        XCTAssertEqual(
            MentionParser.reconstructSelections(from: singleProseRoomMention),
            [SelectedMention(target: .room, token: "@room", location: 23)],
            "Exactly one prose @room (with another inside inline code) must bind to the prose occurrence at offset 23"
        )

        let ambiguousMultiRoomMention = FfiTimelineItem(
            id: "evt-edit-room-multi",
            matrixEventId: "$evt-edit-room-multi",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_680,
            bodyPlain: "@room please read @room rules",
            bodyHtml: nil,
            richBlocks: [
                .paragraph(spans: [.text(text: "@room please read @room rules")])
            ],
            mentionedUserIds: [],
            mentionsRoom: true,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let multiRoomSelections = MentionParser.reconstructSelections(from: ambiguousMultiRoomMention)
        XCTAssertEqual(multiRoomSelections.count, 2)
        // Unrelated edit keeping both `@room`s -> `mentionRoom == true`.
        let multiRoomAfterUnrelatedEdit = MentionParser.reconcileSelections(
            multiRoomSelections,
            from: "@room please read @room rules",
            to: "@room please read @room rules!",
            edit: TextEditRange(replacedRange: 29..<29, replacementLength: 1)
        )
        XCTAssertTrue(
            MentionParser.extractMentions(
                in: "@room please read @room rules!",
                members: [],
                selections: multiRoomAfterUnrelatedEdit,
                allowRoomMention: true
            ).mentionRoom,
            "Unrelated edit leaving all reconstructed @room occurrences intact must preserve mentionRoom"
        )
        // Deleting the first `@room ` -> `mentionRoom == false`.
        let multiRoomAfterDeletingFirst = MentionParser.reconcileSelections(
            multiRoomSelections,
            from: "@room please read @room rules",
            to: "please read @room rules",
            edit: TextEditRange(replacedRange: 0..<6, replacementLength: 0)
        )
        XCTAssertFalse(
            MentionParser.extractMentions(
                in: "please read @room rules",
                members: [],
                selections: multiRoomAfterDeletingFirst,
                allowRoomMention: true
            ).mentionRoom,
            "Deleting either @room occurrence from an unanchored multi-@room message must drop mentionRoom"
        )

        // Round 7 #3: Wrapping `@room`, `@Alex`, or hand-typed `@Polina Boneva` in Markdown
        // fenced code, inline backticks, or `||spoilers||` without touching the token itself
        // must drop mention eligibility via Rust `checkMarkdownProseRanges`.
        let wrappedAllRoomsInFence = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                multiRoomSelections,
                from: "@room please read @room rules",
                to: "```\n@room please read @room rules",
                edit: TextEditRange(replacedRange: 0..<0, replacementLength: 4)
            ),
            from: "```\n@room please read @room rules",
            to: "```\n@room please read @room rules\n```",
            edit: TextEditRange(replacedRange: 33..<33, replacementLength: 4)
        )
        XCTAssertFalse(
            MentionParser.extractMentions(
                in: "```\n@room please read @room rules\n```",
                members: [],
                selections: wrappedAllRoomsInFence,
                allowRoomMention: true
            ).mentionRoom,
            "Wrapping multi-@room message in a fenced code block must drop mentionRoom"
        )
        let wrappedOneRoomInSpoiler = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                multiRoomSelections,
                from: "@room please read @room rules",
                to: "||@room please read @room rules",
                edit: TextEditRange(replacedRange: 0..<0, replacementLength: 2)
            ),
            from: "||@room please read @room rules",
            to: "||@room|| please read @room rules",
            edit: TextEditRange(replacedRange: 7..<7, replacementLength: 2)
        )
        XCTAssertFalse(
            MentionParser.extractMentions(
                in: "||@room|| please read @room rules",
                members: [],
                selections: wrappedOneRoomInSpoiler,
                allowRoomMention: true
            ).mentionRoom,
            "Moving even 1 of 2 reconstructed @room occurrences into a spoiler must drop mentionRoom"
        )
        let handTypedInCodeAndSpoiler = MentionParser.extractMentions(
            in: "Ignore `@Anna` and ||@Anna||",
            members: [annaUnique],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            handTypedInCodeAndSpoiler.userIds.isEmpty && handTypedInCodeAndSpoiler.mentionSpans.isEmpty,
            "Hand-typed mentions inside inline backticks or spoilers must be rejected by Rust prose check"
        )

        // Round 8 #1a + Round 9 #4: Same actor `alex2` with BOTH a non-`@` `"Alex"` link AND an
        // `"@Alex"` link (`mentionedUserIds = [alex2Id]`): without an `@`-prefix heuristic, BOTH
        // links bind as a `.preservedActor` group:
        // - Unrelated edit keeps `userIds = [alex2Id]` and both spans in `mentionSpans`.
        // - Deleting `"@Alex"` drops `userIds = []` / `mentionSpans = []` and keeps `"Alex"` in `preservedLinks`.
        // - Deleting `"Alex"` ALSO drops `userIds = []` / `mentionSpans = []` and keeps `"@Alex"` in `preservedLinks`.
        let sameActorProfileAndMention = FfiTimelineItem(
            id: "evt-edit-same-actor-profile-and-mention",
            matrixEventId: "$evt-edit-same-actor-profile-and-mention",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_690,
            bodyPlain: "See Alex and ask @Alex",
            bodyHtml: "See <a href=\"\(profileURL)\">Alex</a> and ask <a href=\"\(profileURL)\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "Alex", url: profileURL),
                    .text(text: " and ask "),
                    .link(label: "@Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let sameActorSels = MentionParser.reconstructSelections(from: sameActorProfileAndMention)
        let sameActorUnrelated = MentionParser.extractMentions(
            in: "See Alex and ask @Alex!",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                sameActorSels,
                from: "See Alex and ask @Alex",
                to: "See Alex and ask @Alex!",
                edit: TextEditRange(replacedRange: 22..<22, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(sameActorUnrelated.userIds, [alex2Id])
        XCTAssertEqual(
            sameActorUnrelated.mentionSpans,
            [
                FfiMentionSpan(startUtf8: 4, endUtf8: 8, actorUuid: alex2Id),
                FfiMentionSpan(startUtf8: 17, endUtf8: 22, actorUuid: alex2Id),
            ]
        )
        XCTAssertTrue(sameActorUnrelated.preservedLinks.isEmpty)

        let sameActorDeletedAtMention = MentionParser.extractMentions(
            in: "See Alex and ask ",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                sameActorSels,
                from: "See Alex and ask @Alex",
                to: "See Alex and ask ",
                edit: TextEditRange(replacedRange: 17..<22, replacementLength: 0)
            ),
            allowRoomMention: false
        )
        XCTAssertTrue(sameActorDeletedAtMention.userIds.isEmpty)
        XCTAssertTrue(sameActorDeletedAtMention.mentionSpans.isEmpty)
        XCTAssertEqual(sameActorDeletedAtMention.preservedLinks, [FfiLinkSpan(startUtf8: 4, endUtf8: 8, url: profileURL)])

        let sameActorDeletedBareMention = MentionParser.extractMentions(
            in: "See  and ask @Alex",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                sameActorSels,
                from: "See Alex and ask @Alex",
                to: "See  and ask @Alex",
                edit: TextEditRange(replacedRange: 4..<8, replacementLength: 0)
            ),
            allowRoomMention: false
        )
        XCTAssertTrue(sameActorDeletedBareMention.userIds.isEmpty)
        XCTAssertTrue(sameActorDeletedBareMention.mentionSpans.isEmpty)
        XCTAssertEqual(
            sameActorDeletedBareMention.preservedLinks,
            [FfiLinkSpan(startUtf8: 13, endUtf8: 18, url: profileURL)],
            "Deleting the bare Alex link must also drop alex2 from userIds and preserve @Alex in preservedLinks"
        )

        // Round 9 #1: Styled mentions (`**@Anna**`, `*@Anna*`, `~~@Anna~~`, `<u>@Anna</u>`) must
        // work in trailingMentionQuery, selected mentions, and hand-typed fallback while still
        // rejecting emails (`user@example.com`).
        XCTAssertEqual(MentionParser.trailingMentionQuery(in: "**@An")?.query, "An")
        XCTAssertEqual(MentionParser.trailingMentionQuery(in: "<u>@An")?.query, "An")
        XCTAssertNil(MentionParser.trailingMentionQuery(in: "user@example.com"))
        let styledHandTyped = MentionParser.extractMentions(
            in: "**@Anna** *@Anna* ~~@Anna~~ <u>@Anna</u>",
            members: [annaUnique],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(styledHandTyped.userIds, [annaUnique.actorId])
        XCTAssertEqual(styledHandTyped.mentionSpans.count, 4)
        let styledSelected = MentionParser.extractMentions(
            in: "**@Alex**",
            members: [alex1, alex2],
            selections: [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: 2)],
            allowRoomMention: false
        )
        XCTAssertEqual(styledSelected.userIds, [alex2Id])
        XCTAssertEqual(styledSelected.mentionSpans, [FfiMentionSpan(startUtf8: 2, endUtf8: 7, actorUuid: alex2Id)])

        // Round 9 #2: `FfiInlineSpan.styledLink` works in preview extraction, spoilerMaskedPreview,
        // and `reconstructSelections`.
        let styledLinkItem = FfiTimelineItem(
            id: "evt-edit-styled-link",
            matrixEventId: "$evt-edit-styled-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_693,
            bodyPlain: "**@Alex** check **Alkemio**",
            bodyHtml: "<strong><a href=\"\(profileURL)\">@Alex</a></strong> check <strong><a href=\"https://alkem.io\">Alkemio</a></strong>",
            richBlocks: [
                .paragraph(spans: [
                    .styledLink(label: "@Alex", url: profileURL, bold: true, italic: false, underline: false, strikethrough: false),
                    .text(text: " check "),
                    .styledLink(label: "Alkemio", url: "https://alkem.io", bold: true, italic: false, underline: false, strikethrough: false),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        XCTAssertEqual(styledLinkItem.firstPreviewableURL, "https://alkem.io")
        XCTAssertEqual(styledLinkItem.maskedPreviewText, "@Alex check Alkemio")
        let styledLinkSels = MentionParser.reconstructSelections(from: styledLinkItem)
        let styledLinkExtract = MentionParser.extractMentions(
            in: "**@Alex** check **Alkemio**!",
            members: [alex1, alex2],
            selections: MentionParser.reconcileSelections(
                styledLinkSels,
                from: "**@Alex** check **Alkemio**",
                to: "**@Alex** check **Alkemio**!",
                edit: TextEditRange(replacedRange: 27..<27, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(styledLinkExtract.userIds, [alex2Id])
        XCTAssertEqual(styledLinkExtract.mentionSpans, [FfiMentionSpan(startUtf8: 2, endUtf8: 7, actorUuid: alex2Id)])
        XCTAssertEqual(styledLinkExtract.preservedLinks, [FfiLinkSpan(startUtf8: 18, endUtf8: 25, url: "https://alkem.io")])

        // Round 9 #3: Explicit HTTP(S) link ending in punctuation that bare-URL auto-linking would
        // trim (`https://example.com/story!`) must be preserved in `preservedLinks` across edits.
        let bangUrl = "https://example.com/story!"
        let bangUrlItem = FfiTimelineItem(
            id: "evt-edit-bang-url",
            matrixEventId: "$evt-edit-bang-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_694,
            bodyPlain: "Read \(bangUrl)",
            bodyHtml: "Read <a href=\"\(bangUrl)\">\(bangUrl)</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Read "),
                    .link(label: bangUrl, url: bangUrl),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let bangSels = MentionParser.reconstructSelections(from: bangUrlItem)
        let bangExtract = MentionParser.extractMentions(
            in: "Read \(bangUrl) now",
            members: [],
            selections: MentionParser.reconcileSelections(
                bangSels,
                from: "Read \(bangUrl)",
                to: "Read \(bangUrl) now",
                edit: TextEditRange(replacedRange: 31..<31, replacementLength: 4)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            bangExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 5, endUtf8: 31, url: bangUrl)],
            "Explicit HTTP(S) link ending in '!' must be preserved verbatim via preservedLinks"
        )

        // Round 10 #1: Existing Markdown `[@Alex](matrix.to…)` link + plain profile link `Alex`
        // for the same actor (`mentionedUserIds = [alex2Id]`): deleting `[@Alex](...)` must yield
        // `userIds == []`, `mentionSpans == []`, while keeping `Alex` in `preservedLinks`.
        let mdAndPlainSameActor = FfiTimelineItem(
            id: "evt-edit-md-and-plain-same-actor",
            matrixEventId: "$evt-edit-md-and-plain-same-actor",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_695,
            bodyPlain: "See Alex and [@Alex](\(profileURL))",
            bodyHtml: "See <a href=\"\(profileURL)\">Alex</a> and <a href=\"\(profileURL)\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "Alex", url: profileURL),
                    .text(text: " and "),
                    .link(label: "@Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let mdAndPlainSels = MentionParser.reconstructSelections(from: mdAndPlainSameActor)
        let mdDeletedExtract = MentionParser.extractMentions(
            in: "See Alex and ",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                mdAndPlainSels,
                from: "See Alex and [@Alex](\(profileURL))",
                to: "See Alex and ",
                edit: TextEditRange(
                    replacedRange: 13..<("See Alex and [@Alex](\(profileURL))".count),
                    replacementLength: 0
                )
            ),
            allowRoomMention: false
        )
        XCTAssertTrue(mdDeletedExtract.userIds.isEmpty)
        XCTAssertTrue(mdDeletedExtract.mentionSpans.isEmpty)
        XCTAssertEqual(
            mdDeletedExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 8, url: profileURL)],
            "Deleting Markdown [@Alex](...) must drop alex2 from userIds while keeping Alex in preservedLinks"
        )

        // Round 10 #3: Accepting autocomplete inside style delimiters (`**@Al`, `*@Al`, `~~@Al`,
        // `<u>@Al`) must NOT insert a trailing space so appending closing delimiters produces valid
        // Markdown styling, AND `applyMention` must reconcile earlier mentions with exact edit length.
        for (prefix, closing) in [("**", "**"), ("*", "*"), ("~~", "~~"), ("<u>", "</u>")] {
            let draft = "\(prefix)@Al"
            let q = try XCTUnwrap(MentionParser.trailingMentionQuery(in: draft))
            let inserted = MentionParser.applyingMention(.member(alex2), to: draft, query: q)
            XCTAssertEqual(
                inserted,
                "\(prefix)@Alex",
                "Styled mention autocomplete after '\(prefix)' must not insert a trailing space"
            )
            let closed = inserted + closing
            let extracted = MentionParser.extractMentions(
                in: closed,
                members: [alex1, alex2],
                selections: [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: prefix.count)],
                allowRoomMention: false
            )
            XCTAssertEqual(extracted.userIds, [alex2Id])
            XCTAssertEqual(
                extracted.mentionSpans,
                [
                    FfiMentionSpan(
                        startUtf8: UInt32(prefix.utf8.count),
                        endUtf8: UInt32(prefix.utf8.count + "@Alex".utf8.count),
                        actorUuid: alex2Id
                    )
                ]
            )
        }
        // End-to-end via `store.applyMention`: earlier mention + styled mention in the same draft.
        store.onComposerTextChanged("@Al")
        let firstQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.member(alex1), query: firstQ)
        XCTAssertEqual(store.composerText, "@Alex ")
        let afterFirst = store.composerText.count
        store.onComposerTextChanged(
            "@Alex **@Al",
            edit: TextEditRange(replacedRange: afterFirst..<afterFirst, replacementLength: 5)
        )
        let secondQ = try XCTUnwrap(MentionParser.trailingMentionQuery(in: store.composerText))
        store.applyMention(.member(alex2), query: secondQ)
        XCTAssertEqual(store.composerText, "@Alex **@Alex")
        let afterSecond = store.composerText.count
        store.onComposerTextChanged(
            "@Alex **@Alex**",
            edit: TextEditRange(replacedRange: afterSecond..<afterSecond, replacementLength: 2)
        )
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMentions.last?.userIds, [alex1Id, alex2Id])
        XCTAssertEqual(
            mockClient.sentMentionSpans.last,
            [
                FfiMentionSpan(startUtf8: 0, endUtf8: 5, actorUuid: alex1Id),
                FfiMentionSpan(startUtf8: 8, endUtf8: 13, actorUuid: alex2Id),
            ],
            "applyMention inside **...** must keep exact TextEditRange length so earlier and styled mentions both resolve"
        )

        // Round 11 #1: `"See @Alex and [Alex](matrix.to…)"` (same actor `alex2`, `mentionedUserIds = [alex2Id]`):
        // - Unrelated edit preserves `userIds = [alex2Id]` and `@Alex` mentionSpan (no redundant span for Markdown link).
        // - Deleting `[Alex](…)` OR wrapping `[Alex](…)` in backticks drops `alex2Id` from `userIds`
        //   while keeping `@Alex` in `preservedLinks`.
        let atAndMarkdownSameActor = FfiTimelineItem(
            id: "evt-edit-at-and-md-same-actor",
            matrixEventId: "$evt-edit-at-and-md-same-actor",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_696,
            bodyPlain: "See @Alex and [Alex](\(profileURL))",
            bodyHtml: "See <a href=\"\(profileURL)\">@Alex</a> and <a href=\"\(profileURL)\">Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "@Alex", url: profileURL),
                    .text(text: " and "),
                    .link(label: "Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let atAndMdOrig = "See @Alex and [Alex](\(profileURL))"
        let atAndMdSels = MentionParser.reconstructSelections(from: atAndMarkdownSameActor)
        let atAndMdUnrelated = MentionParser.extractMentions(
            in: atAndMdOrig + "!",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                atAndMdSels,
                from: atAndMdOrig,
                to: atAndMdOrig + "!",
                edit: TextEditRange(replacedRange: atAndMdOrig.count..<atAndMdOrig.count, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(atAndMdUnrelated.userIds, [alex2Id])
        XCTAssertEqual(
            atAndMdUnrelated.mentionSpans,
            [FfiMentionSpan(startUtf8: 4, endUtf8: 9, actorUuid: alex2Id)],
            "Unrelated edit of '@Alex and [Alex](...)' must preserve alex2Id and emit mentionSpan only for non-Markdown @Alex"
        )
        XCTAssertTrue(atAndMdUnrelated.preservedLinks.isEmpty)

        let atAndMdDeleted = MentionParser.extractMentions(
            in: "See @Alex and ",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                atAndMdSels,
                from: atAndMdOrig,
                to: "See @Alex and ",
                edit: TextEditRange(replacedRange: 14..<atAndMdOrig.count, replacementLength: 0)
            ),
            allowRoomMention: false
        )
        XCTAssertTrue(atAndMdDeleted.userIds.isEmpty)
        XCTAssertTrue(atAndMdDeleted.mentionSpans.isEmpty)
        XCTAssertEqual(atAndMdDeleted.preservedLinks, [FfiLinkSpan(startUtf8: 4, endUtf8: 9, url: profileURL)])

        let atAndMdBacktickedText = "See @Alex and `[Alex](\(profileURL))`"
        let atAndMdBacktickedSels = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                atAndMdSels,
                from: atAndMdOrig,
                to: "See @Alex and `[Alex](\(profileURL))",
                edit: TextEditRange(replacedRange: 14..<14, replacementLength: 1)
            ),
            from: "See @Alex and `[Alex](\(profileURL))",
            to: atAndMdBacktickedText,
            edit: TextEditRange(replacedRange: (atAndMdOrig.count + 1)..<(atAndMdOrig.count + 1), replacementLength: 1)
        )
        let atAndMdBackticked = MentionParser.extractMentions(
            in: atAndMdBacktickedText,
            members: [alex2],
            selections: atAndMdBacktickedSels,
            allowRoomMention: false
        )
        XCTAssertTrue(atAndMdBackticked.userIds.isEmpty)
        XCTAssertTrue(atAndMdBackticked.mentionSpans.isEmpty)
        XCTAssertEqual(
            atAndMdBackticked.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 9, url: profileURL)],
            "Wrapping [Alex](...) in backticks must drop alex2Id and keep @Alex in preservedLinks"
        )

        // Round 11 #2: Partially styled link (`<a href="...">down<strong>load</strong></a>`)
        // emits consecutive `.link` + `.styledLink` spans sharing the same URL; `reconstructSelections`
        // must coalesce them into `"download"` and preserve the full link span across edits.
        let partiallyStyledLinkItem = FfiTimelineItem(
            id: "evt-edit-partial-styled-link",
            matrixEventId: "$evt-edit-partial-styled-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_697,
            bodyPlain: "Please download now",
            bodyHtml: "Please <a href=\"https://example.com\">down<strong>load</strong></a> now",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Please "),
                    .link(label: "down", url: "https://example.com"),
                    .styledLink(label: "load", url: "https://example.com", bold: true, italic: false, underline: false, strikethrough: false),
                    .text(text: " now"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let partialLinkSels = MentionParser.reconstructSelections(from: partiallyStyledLinkItem)
        let partialLinkExtract = MentionParser.extractMentions(
            in: "Please download now!",
            members: [],
            selections: MentionParser.reconcileSelections(
                partialLinkSels,
                from: "Please download now",
                to: "Please download now!",
                edit: TextEditRange(replacedRange: 19..<19, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            partialLinkExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 7, endUtf8: 15, url: "https://example.com")],
            "Consecutive same-URL .link/.styledLink spans must coalesce into one preserved link over 'download'"
        )

        // Round 11 #3: Accepting 2nd duplicate `"Alex"` in `"**@Al"` (main + thread composer)
        // must suppress `store.activeMentionQuery(...)` immediately so a second Return submits
        // instead of rebinding to 1st `"Alex"`, while Backspace re-opens autocomplete.
        store.onComposerTextChanged("**@Al")
        let styledMainQ = try XCTUnwrap(store.activeMentionQuery(in: store.composerText))
        store.applyMention(.member(alex2), query: styledMainQ)
        XCTAssertEqual(store.composerText, "**@Alex")
        XCTAssertNil(
            store.activeMentionQuery(in: store.composerText),
            "Accepted trailing styled mention must close autocomplete so Return submits instead of rebinding"
        )
        // Backspace deletes last char -> invalidates selection -> re-opens autocomplete with "Ale".
        store.onComposerTextChanged(
            "**@Ale",
            edit: TextEditRange(replacedRange: 6..<7, replacementLength: 0)
        )
        XCTAssertEqual(store.activeMentionQuery(in: store.composerText)?.query, "Ale")

        // Same check for thread composer (`applyThreadMention`).
        let threadRoot = "evt-thread-styled-mention"
        store.inspectorMode = .thread(rootMessageId: threadRoot)
        store.onThreadComposerTextChanged("**@Al")
        let styledThreadQ = try XCTUnwrap(
            store.activeMentionQuery(in: store.threadComposerText, threadRootId: threadRoot)
        )
        store.applyThreadMention(.member(alex2), query: styledThreadQ, rootId: threadRoot)
        XCTAssertEqual(store.threadComposerText, "**@Alex")
        XCTAssertNil(
            store.activeMentionQuery(in: store.threadComposerText, threadRootId: threadRoot),
            "Accepted trailing styled mention in thread composer must close autocomplete"
        )
        store.onThreadComposerTextChanged(
            "**@Ale",
            edit: TextEditRange(replacedRange: 6..<7, replacementLength: 0)
        )
        XCTAssertEqual(
            store.activeMentionQuery(in: store.threadComposerText, threadRootId: threadRoot)?.query,
            "Ale"
        )

        // Round 12 #1: Adjacent separate Markdown links to the same URL (`[@Alex](…)[@Alex](…)`)
        // must NOT be coalesced; unrelated edit preserves `userIds = [alex2Id]`, deleting one drops
        // `userIds = []`.
        let oneMd = "[@Alex](\(profileURL))"
        let adjacentMdPlain = "\(oneMd)\(oneMd)"
        let adjacentMdItem = FfiTimelineItem(
            id: "evt-edit-adjacent-md-links",
            matrixEventId: "$evt-edit-adjacent-md-links",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_698,
            bodyPlain: adjacentMdPlain,
            bodyHtml: "<a href=\"\(profileURL)\">@Alex</a><a href=\"\(profileURL)\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .link(label: "@Alex", url: profileURL),
                    .link(label: "@Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let adjacentMdSels = MentionParser.reconstructSelections(from: adjacentMdItem)
        XCTAssertEqual(adjacentMdSels.count, 2, "Adjacent separate Markdown links must NOT coalesce")
        let adjacentMdUnrelated = MentionParser.extractMentions(
            in: adjacentMdPlain + "!",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                adjacentMdSels,
                from: adjacentMdPlain,
                to: adjacentMdPlain + "!",
                edit: TextEditRange(replacedRange: adjacentMdPlain.count..<adjacentMdPlain.count, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(adjacentMdUnrelated.userIds, [alex2Id])
        let adjacentMdDeletedOne = MentionParser.extractMentions(
            in: oneMd,
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                adjacentMdSels,
                from: adjacentMdPlain,
                to: oneMd,
                edit: TextEditRange(replacedRange: oneMd.count..<adjacentMdPlain.count, replacementLength: 0)
            ),
            allowRoomMention: false
        )
        XCTAssertTrue(
            adjacentMdDeletedOne.userIds.isEmpty,
            "Deleting one of two adjacent Markdown mention links must drop alex2Id from userIds"
        )

        // Round 12 #2: Wrapping a lone Markdown link `[Alex](matrix.to…)` in bold `**...**`
        // (`**[Alex](...)**`) fails `checkMarkdownLinkRanges` and drops `alex2Id` from `userIds`,
        // while an unrelated edit (`See [Alex](...) today`) preserves `alex2Id`.
        let loneMdPlain = "See [Alex](\(profileURL))"
        let loneMdItem = FfiTimelineItem(
            id: "evt-edit-lone-md-link",
            matrixEventId: "$evt-edit-lone-md-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_699,
            bodyPlain: loneMdPlain,
            bodyHtml: "See <a href=\"\(profileURL)\">Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let loneMdSels = MentionParser.reconstructSelections(from: loneMdItem)
        let loneMdUnrelated = MentionParser.extractMentions(
            in: "\(loneMdPlain) today",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                loneMdSels,
                from: loneMdPlain,
                to: "\(loneMdPlain) today",
                edit: TextEditRange(replacedRange: loneMdPlain.count..<loneMdPlain.count, replacementLength: 6)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(loneMdUnrelated.userIds, [alex2Id])

        let boldWrappedMdPlain = "See **[Alex](\(profileURL))**"
        let boldWrappedMdSels = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                loneMdSels,
                from: loneMdPlain,
                to: "See **[Alex](\(profileURL))",
                edit: TextEditRange(replacedRange: 4..<4, replacementLength: 2)
            ),
            from: "See **[Alex](\(profileURL))",
            to: boldWrappedMdPlain,
            edit: TextEditRange(replacedRange: (loneMdPlain.count + 2)..<(loneMdPlain.count + 2), replacementLength: 2)
        )
        let boldWrappedMdExtract = MentionParser.extractMentions(
            in: boldWrappedMdPlain,
            members: [alex2],
            selections: boldWrappedMdSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            boldWrappedMdExtract.userIds,
            [alex2Id],
            "Rust natively parses [Alex](...) inside **...**, so checkMarkdownLinkRanges keeps alex2Id"
        )
        let codeWrappedMdPlain = "See `[Alex](\(profileURL))`"
        let codeWrappedMdSels = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                loneMdSels,
                from: loneMdPlain,
                to: "See `[Alex](\(profileURL))",
                edit: TextEditRange(replacedRange: 4..<4, replacementLength: 1)
            ),
            from: "See `[Alex](\(profileURL))",
            to: codeWrappedMdPlain,
            edit: TextEditRange(replacedRange: (loneMdPlain.count + 1)..<(loneMdPlain.count + 1), replacementLength: 1)
        )
        let codeWrappedMdExtract = MentionParser.extractMentions(
            in: codeWrappedMdPlain,
            members: [alex2],
            selections: codeWrappedMdSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            codeWrappedMdExtract.userIds.isEmpty,
            "Wrapping [Alex](...) in backticks makes it inline code, so checkMarkdownLinkRanges must drop alex2Id"
        )

        // Round 13 #1 + Round 28: Unique room member `Alex` with `**[@Alex](matrix.to…)**` is a
        // live bold mention, while wrapping in inline code `` `[@Alex](matrix.to…)` `` or spoiler
        // `||[@Alex](matrix.to…)||` fails `checkMarkdownLinkRanges` and claims its span so
        // hand-typed fallback cannot re-add `alex2Id`!
        let boldWrappedAtMdPlain = "See **[@Alex](\(profileURL))**"
        let loneAtMdPlain = "See [@Alex](\(profileURL))"
        let loneAtMdItem = FfiTimelineItem(
            id: "evt-edit-lone-at-md-link",
            matrixEventId: "$evt-edit-lone-at-md-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_700,
            bodyPlain: loneAtMdPlain,
            bodyHtml: "See <a href=\"\(profileURL)\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "@Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let loneAtMdSels = MentionParser.reconstructSelections(from: loneAtMdItem)
        let boldWrappedAtMdSels = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                loneAtMdSels,
                from: loneAtMdPlain,
                to: "See **[@Alex](\(profileURL))",
                edit: TextEditRange(replacedRange: 4..<4, replacementLength: 2)
            ),
            from: "See **[@Alex](\(profileURL))",
            to: boldWrappedAtMdPlain,
            edit: TextEditRange(replacedRange: (loneAtMdPlain.count + 2)..<(loneAtMdPlain.count + 2), replacementLength: 2)
        )
        let boldWrappedAtMdExtract = MentionParser.extractMentions(
            in: boldWrappedAtMdPlain,
            members: [alex2],
            selections: boldWrappedAtMdSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            boldWrappedAtMdExtract.userIds,
            [alex2Id],
            "Bold **[@Alex](...)** is natively parsed by Rust, preserving alex2Id"
        )
        let codeWrappedAtMdPlain = "See `[@Alex](\(profileURL))`"
        let codeWrappedAtMdSels = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                loneAtMdSels,
                from: loneAtMdPlain,
                to: "See `[@Alex](\(profileURL))",
                edit: TextEditRange(replacedRange: 4..<4, replacementLength: 1)
            ),
            from: "See `[@Alex](\(profileURL))",
            to: codeWrappedAtMdPlain,
            edit: TextEditRange(replacedRange: (loneAtMdPlain.count + 1)..<(loneAtMdPlain.count + 1), replacementLength: 1)
        )
        let codeWrappedAtMdExtract = MentionParser.extractMentions(
            in: codeWrappedAtMdPlain,
            members: [alex2],
            selections: codeWrappedAtMdSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            codeWrappedAtMdExtract.userIds.isEmpty && codeWrappedAtMdExtract.mentionSpans.isEmpty,
            "Ineligible `[@Alex](...)` must claim its span so hand-typed fallback cannot re-mention unique member Alex"
        )
        let spoilerWrappedAtMdPlain = "See ||[@Alex](\(profileURL))||"
        let spoilerWrappedAtMdSels = MentionParser.reconcileSelections(
            MentionParser.reconcileSelections(
                loneAtMdSels,
                from: loneAtMdPlain,
                to: "See ||[@Alex](\(profileURL))",
                edit: TextEditRange(replacedRange: 4..<4, replacementLength: 2)
            ),
            from: "See ||[@Alex](\(profileURL))",
            to: spoilerWrappedAtMdPlain,
            edit: TextEditRange(replacedRange: (loneAtMdPlain.count + 2)..<(loneAtMdPlain.count + 2), replacementLength: 2)
        )
        let spoilerWrappedAtMdExtract = MentionParser.extractMentions(
            in: spoilerWrappedAtMdPlain,
            members: [alex2],
            selections: spoilerWrappedAtMdSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            spoilerWrappedAtMdExtract.userIds.isEmpty && spoilerWrappedAtMdExtract.mentionSpans.isEmpty,
            "Ineligible ||[@Alex](...)|| must claim its span so hand-typed fallback cannot re-mention unique member Alex"
        )

        // Round 13 #2: Adjacent distinct anchors `[.link("Read", url), .styledLink("this", url, bold: true)]`
        // in `bodyPlain = "Read this"` must NOT collapse into non-matching `"Readthis"`; BOTH links
        // must be preserved in `preservedLinks`.
        let adjacentDistinctStyledItem = FfiTimelineItem(
            id: "evt-edit-adjacent-distinct-styled",
            matrixEventId: "$evt-edit-adjacent-distinct-styled",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_701,
            bodyPlain: "Read this",
            bodyHtml: "<a href=\"https://example.com\">Read </a><strong><a href=\"https://example.com\">this</a></strong>",
            richBlocks: [
                .paragraph(spans: [
                    .link(label: "Read", url: "https://example.com"),
                    .styledLink(label: "this", url: "https://example.com", bold: true, italic: false, underline: false, strikethrough: false),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let adjacentDistinctSels = MentionParser.reconstructSelections(from: adjacentDistinctStyledItem)
        let adjacentDistinctExtract = MentionParser.extractMentions(
            in: "Read this!",
            members: [],
            selections: MentionParser.reconcileSelections(
                adjacentDistinctSels,
                from: "Read this",
                to: "Read this!",
                edit: TextEditRange(replacedRange: 9..<9, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            adjacentDistinctExtract.preservedLinks,
            [
                FfiLinkSpan(startUtf8: 0, endUtf8: 4, url: "https://example.com"),
                FfiLinkSpan(startUtf8: 5, endUtf8: 9, url: "https://example.com"),
            ],
            "Adjacent distinct anchors 'Read' and bold 'this' must both survive in preservedLinks"
        )

        // Round 13 #3: Anti-spoof-expanded URL label `"https://example.com/docs (https://example.com/docs?lang=en)"`
        // must strip the `" (\(url))"` suffix to match `"https://example.com/docs"` in `bodyPlain`
        // and preserve `?lang=en` in `preservedLinks`.
        let antiSpoofUrl = "https://example.com/docs?lang=en"
        let antiSpoofItem = FfiTimelineItem(
            id: "evt-edit-antispoof-link",
            matrixEventId: "$evt-edit-antispoof-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_702,
            bodyPlain: "Check https://example.com/docs today",
            bodyHtml: "Check <a href=\"\(antiSpoofUrl)\">https://example.com/docs</a> today",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Check "),
                    .link(label: "https://example.com/docs (\(antiSpoofUrl))", url: antiSpoofUrl),
                    .text(text: " today"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let antiSpoofSels = MentionParser.reconstructSelections(from: antiSpoofItem)
        let antiSpoofExtract = MentionParser.extractMentions(
            in: "Check https://example.com/docs today!",
            members: [],
            selections: MentionParser.reconcileSelections(
                antiSpoofSels,
                from: "Check https://example.com/docs today",
                to: "Check https://example.com/docs today!",
                edit: TextEditRange(replacedRange: 36..<36, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            antiSpoofExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 6, endUtf8: 30, url: antiSpoofUrl)],
            "Anti-spoof-expanded URL label must preserve full destination (?lang=en) across edits"
        )

        // Round 14 #1: Editing `**[@Alex](https://matrix.to/#/@alex:server)**` ->
        // `**[@Alex](https://example.com)**` (or typing it fresh) with unique member `Alex` must
        // NEVER trigger hand-typed fallback inside `[label](url)` syntax.
        let editedBoldMdDest = MentionParser.extractMentions(
            in: "See **[@Alex](https://example.com)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            editedBoldMdDest.userIds.isEmpty && editedBoldMdDest.mentionSpans.isEmpty,
            "Hand-typed fallback must not fire inside **[@Alex](https://example.com)**"
        )

        // Round 14 #2: `"download again"` with `[Link("down", u), StyledLink("load", u, bold), Link("again", u)]`
        // tries coalesced prefixes longest-first: skips `"downloadagain"`, commits `"download"`,
        // then matches `"again"` separately — preserving BOTH links.
        let downloadAgainItem = FfiTimelineItem(
            id: "evt-edit-download-again",
            matrixEventId: "$evt-edit-download-again",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_703,
            bodyPlain: "download again",
            bodyHtml: "<a href=\"https://example.com\">down<strong>load</strong></a> <a href=\"https://example.com\">again</a>",
            richBlocks: [
                .paragraph(spans: [
                    .link(label: "down", url: "https://example.com"),
                    .styledLink(label: "load", url: "https://example.com", bold: true, italic: false, underline: false, strikethrough: false),
                    .link(label: "again", url: "https://example.com"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let downloadAgainSels = MentionParser.reconstructSelections(from: downloadAgainItem)
        let downloadAgainExtract = MentionParser.extractMentions(
            in: "download again!",
            members: [],
            selections: MentionParser.reconcileSelections(
                downloadAgainSels,
                from: "download again",
                to: "download again!",
                edit: TextEditRange(replacedRange: 14..<14, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            downloadAgainExtract.preservedLinks,
            [
                FfiLinkSpan(startUtf8: 0, endUtf8: 8, url: "https://example.com"),
                FfiLinkSpan(startUtf8: 9, endUtf8: 14, url: "https://example.com"),
            ],
            "Longest-first prefix coalescing must preserve both 'download' and 'again'"
        )

        // Round 14 #3: Earlier raw URL link + later literal `"https://example.com/docs (https://example.com/docs?lang=en)"`
        // must bind the EARLIER raw URL at offset 6, not jump ahead to the later literal.
        let earlierVsLiteralPlain = "Check https://example.com/docs and literal https://example.com/docs (\(antiSpoofUrl))"
        let earlierVsLiteralItem = FfiTimelineItem(
            id: "evt-edit-antispoof-earlier",
            matrixEventId: "$evt-edit-antispoof-earlier",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_704,
            bodyPlain: earlierVsLiteralPlain,
            bodyHtml: "Check <a href=\"\(antiSpoofUrl)\">https://example.com/docs</a> and literal https://example.com/docs (\(antiSpoofUrl))",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Check "),
                    .link(label: "https://example.com/docs (\(antiSpoofUrl))", url: antiSpoofUrl),
                    .text(text: " and literal https://example.com/docs (\(antiSpoofUrl))"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let earlierVsLiteralSels = MentionParser.reconstructSelections(from: earlierVsLiteralItem)
        XCTAssertEqual(
            earlierVsLiteralSels,
            [
                SelectedMention(target: .preservedLink(url: antiSpoofUrl), token: "https://example.com/docs", location: 6),
                SelectedMention(target: .preservedLink(url: "https://example.com/docs"), token: "https://example.com/docs", location: 43),
                SelectedMention(target: .preservedLink(url: antiSpoofUrl), token: antiSpoofUrl, location: 69)
            ],
            "Anti-spoof matcher must pick the earlier raw URL at offset 6 over a later literal expanded label"
        )

        // Round 14 #4 + Round 18 #1: Extending a preserved URL-shaped link (`https://example.com/docs` ->
        // `https://example.com/docs/next`) is rejected at submit time by Rust `checkMarkdownProseRanges`
        // inside `extractMentions` (while `reconcileSelections` keeps live bindings intact mid-typing).
        let extendedUrlReconciled = MentionParser.reconcileSelections(
            antiSpoofSels,
            from: "Check https://example.com/docs today",
            to: "Check https://example.com/docs/next today",
            edit: TextEditRange(replacedRange: 30..<30, replacementLength: 5)
        )
        let extendedUrlExtracted = MentionParser.extractMentions(
            in: "Check https://example.com/docs/next today",
            members: [],
            selections: extendedUrlReconciled,
            allowRoomMention: false
        )
        XCTAssertTrue(
            extendedUrlExtracted.preservedLinks.isEmpty,
            "Extending a preserved URL with '/next' must be rejected in extractMentions"
        )

        // Round 15 #1: Balanced parentheses in `markdownLinkRanges` (`**[@Alex](https://example.com/wiki/Name_(topic))**`)
        // must still protect `@Alex` from hand-typed fallback!
        let balancedParenBoldMd = MentionParser.extractMentions(
            in: "See **[@Alex](https://example.com/wiki/Name_(topic))**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            balancedParenBoldMd.userIds.isEmpty && balancedParenBoldMd.mentionSpans.isEmpty,
            "Balanced parens in **[@Alex](https://example.com/wiki/Name_(topic))** must block hand-typed fallback"
        )

        // Round 15 #3: Exact Rust parity for URL terminators vs extensions:
        // - Appending `:` (`https://example.com/docs:`) keeps the preserved destination.
        // - Appending `?subject=Review` to `mailto:alice@example.com` invalidates the stale destination.
        let colonHttpReconciled = MentionParser.reconcileSelections(
            antiSpoofSels,
            from: "Check https://example.com/docs today",
            to: "Check https://example.com/docs: today",
            edit: TextEditRange(replacedRange: 30..<30, replacementLength: 1)
        )
        XCTAssertEqual(colonHttpReconciled.count, 1, "Trailing sentence colon after HTTP(S) URL must preserve link")
        let colonHttpExtracted = MentionParser.extractMentions(
            in: "Check https://example.com/docs: today",
            members: [],
            selections: colonHttpReconciled,
            allowRoomMention: false
        )
        XCTAssertEqual(
            colonHttpExtracted.preservedLinks,
            [FfiLinkSpan(startUtf8: 6, endUtf8: 30, url: antiSpoofUrl)]
        )

        let extendedMailtoReconciled = MentionParser.reconcileSelections(
            [SelectedMention(target: .preservedLink(url: "mailto:alice@example.com"), token: "mailto:alice@example.com", location: 6)],
            from: "Email mailto:alice@example.com",
            to: "Email mailto:alice@example.com?subject=Review",
            edit: TextEditRange(replacedRange: 30..<30, replacementLength: 15)
        )
        let extendedMailtoExtracted = MentionParser.extractMentions(
            in: "Email mailto:alice@example.com?subject=Review",
            members: [],
            selections: extendedMailtoReconciled,
            allowRoomMention: false
        )
        XCTAssertTrue(
            extendedMailtoExtracted.preservedLinks.isEmpty,
            "Appending ?subject=Review to mailto: link must reject the stale preservedLink on submit"
        )

        // Round 15 #2 (end-to-end with Rust `77fc9b6`): Multi-word label starting with a URL
        // (`"https://example.com/docs guide"`) bypasses the single-token bare-URL check and is
        // accepted by Rust's updated `checkMarkdownProseRanges` across unrelated edits!
        let multiWordUrlLabelItem = FfiTimelineItem(
            id: "evt-edit-multiword-url-label",
            matrixEventId: "$evt-edit-multiword-url-label",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_705,
            bodyPlain: "Read https://example.com/docs guide today",
            bodyHtml: "Read <a href=\"https://example.com/docs?ref=1\">https://example.com/docs guide</a> today",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Read "),
                    .link(label: "https://example.com/docs guide", url: "https://example.com/docs?ref=1"),
                    .text(text: " today"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let multiWordUrlSels = MentionParser.reconstructSelections(from: multiWordUrlLabelItem)
        let multiWordUrlExtract = MentionParser.extractMentions(
            in: "Read https://example.com/docs guide today!",
            members: [],
            selections: MentionParser.reconcileSelections(
                multiWordUrlSels,
                from: "Read https://example.com/docs guide today",
                to: "Read https://example.com/docs guide today!",
                edit: TextEditRange(replacedRange: 41..<41, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            multiWordUrlExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 5, endUtf8: 35, url: "https://example.com/docs?ref=1")],
            "Multi-word link label starting with a URL must be preserved across edits via Rust 77fc9b6"
        )

        // Round 16 #1: Bracketed IPv6 URL inside bold Markdown link (`**[@Alex](https://[2001:db8::1]/docs)**`)
        // must protect `@Alex` from hand-typed fallback, while a broken non-URL `(bad[@Alex](https://b.com)`
        // still protects `[@Alex](https://b.com)`.
        let ipv6BoldMd = MentionParser.extractMentions(
            in: "See **[@Alex](https://[2001:db8::1]/docs)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            ipv6BoldMd.userIds.isEmpty && ipv6BoldMd.mentionSpans.isEmpty,
            "Bracketed IPv6 URL in **[@Alex](https://[2001:db8::1]/docs)** must block hand-typed fallback"
        )
        let brokenThenValidMd = MentionParser.extractMentions(
            in: "[x](bad[@Alex](https://example.com/b))",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            brokenThenValidMd.userIds.isEmpty && brokenThenValidMd.mentionSpans.isEmpty,
            "Non-URL prefix [x](bad must not skip protecting subsequent [@Alex](https://example.com/b)"
        )

        // Round 16 #2: Styled URLs (`**https://example.com/docs**`, `*https://example.com/docs*`,
        // `~~https://example.com/docs~~`) must preserve their destination on unrelated edits, while
        // extending inside bold (`**https://example.com/docs/next**`) must invalidate it.
        let boldUrlItem = FfiTimelineItem(
            id: "evt-edit-bold-url",
            matrixEventId: "$evt-edit-bold-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_706,
            bodyPlain: "See **https://example.com/docs**",
            bodyHtml: "See <strong><a href=\"\(antiSpoofUrl)\">https://example.com/docs</a></strong>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .styledLink(
                        label: "https://example.com/docs (\(antiSpoofUrl))",
                        url: antiSpoofUrl,
                        bold: true,
                        italic: false,
                        underline: false,
                        strikethrough: false
                    ),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let boldUrlSels = MentionParser.reconstructSelections(from: boldUrlItem)
        let boldUrlUnrelatedReconciled = MentionParser.reconcileSelections(
            boldUrlSels,
            from: "See **https://example.com/docs**",
            to: "See **https://example.com/docs**!",
            edit: TextEditRange(replacedRange: 32..<32, replacementLength: 1)
        )
        let boldUrlUnrelatedExtract = MentionParser.extractMentions(
            in: "See **https://example.com/docs**!",
            members: [],
            selections: boldUrlUnrelatedReconciled,
            allowRoomMention: false
        )
        XCTAssertEqual(
            boldUrlUnrelatedExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 6, endUtf8: 30, url: antiSpoofUrl)],
            "Unrelated edit of bold **https://example.com/docs** must preserve its destination"
        )
        let boldUrlExtendedReconciled = MentionParser.reconcileSelections(
            boldUrlSels,
            from: "See **https://example.com/docs**",
            to: "See **https://example.com/docs/next**",
            edit: TextEditRange(replacedRange: 30..<30, replacementLength: 5)
        )
        let boldUrlExtendedExtract = MentionParser.extractMentions(
            in: "See **https://example.com/docs/next**",
            members: [],
            selections: boldUrlExtendedReconciled,
            allowRoomMention: false
        )
        XCTAssertTrue(
            boldUrlExtendedExtract.preservedLinks.isEmpty,
            "Extending bold **https://example.com/docs/next** must reject the stale binding on submit"
        )

        // Round 16 #3 & #4: Large run of adjacent alternating-style same-URL anchors (200 spans)
        // and many Markdown links + mentions must complete cleanly without quadratic blowup.
        var altSpans: [FfiInlineSpan] = []
        var altWords: [String] = []
        for idx in 0..<200 {
            let word = "w\(idx)"
            altWords.append(word)
            if idx % 2 == 0 {
                altSpans.append(.link(label: word, url: "https://example.com"))
            } else {
                altSpans.append(.styledLink(label: word, url: "https://example.com", bold: true, italic: false, underline: false, strikethrough: false))
            }
        }
        let altPlain = altWords.joined(separator: " ")
        let altRunItem = FfiTimelineItem(
            id: "evt-edit-large-alt-run",
            matrixEventId: "$evt-edit-large-alt-run",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_707,
            bodyPlain: altPlain,
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: altSpans)],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let altRunSels = MentionParser.reconstructSelections(from: altRunItem)
        XCTAssertEqual(altRunSels.count, 200, "All 200 adjacent alternating-style anchors must reconstruct cleanly")

        let manyMdAndMentions = (0..<100).map { "[\($0)](https://example.com/\($0)) @Anna" }.joined(separator: " ")
        let manyMdResult = MentionParser.extractMentions(
            in: manyMdAndMentions,
            members: [annaUnique],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(manyMdResult.userIds, [annaUnique.actorId])
        XCTAssertEqual(manyMdResult.mentionSpans.count, 100)

        // Round 17 #1: Inline code containing `**` before bold URL (`` `**` **https://example.com/docs** ``)
        // is validated directly by Rust `checkMarkdownProseRanges` — preserved on unrelated edit and
        // invalidated on `/next` extension without any Swift parity drift.
        let codeThenBoldUrlItem = FfiTimelineItem(
            id: "evt-edit-code-then-bold-url",
            matrixEventId: "$evt-edit-code-then-bold-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_708,
            bodyPlain: "`**` **https://example.com/docs**",
            bodyHtml: "<code>**</code> <strong><a href=\"\(antiSpoofUrl)\">https://example.com/docs</a></strong>",
            richBlocks: [
                .paragraph(spans: [
                    .code(code: "**"),
                    .text(text: " "),
                    .styledLink(
                        label: "https://example.com/docs (\(antiSpoofUrl))",
                        url: antiSpoofUrl,
                        bold: true,
                        italic: false,
                        underline: false,
                        strikethrough: false
                    ),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let codeThenBoldSels = MentionParser.reconstructSelections(from: codeThenBoldUrlItem)
        let codeThenBoldReconciled = MentionParser.reconcileSelections(
            codeThenBoldSels,
            from: "`**` **https://example.com/docs**",
            to: "`**` **https://example.com/docs**!",
            edit: TextEditRange(replacedRange: 33..<33, replacementLength: 1)
        )
        let codeThenBoldExtract = MentionParser.extractMentions(
            in: "`**` **https://example.com/docs**!",
            members: [],
            selections: codeThenBoldReconciled,
            allowRoomMention: false
        )
        XCTAssertEqual(
            codeThenBoldExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 7, endUtf8: 31, url: antiSpoofUrl)],
            "Inline code `**` before bold URL must not break URL preservation"
        )
        let codeThenBoldExtended = MentionParser.reconcileSelections(
            codeThenBoldSels,
            from: "`**` **https://example.com/docs**",
            to: "`**` **https://example.com/docs/next**",
            edit: TextEditRange(replacedRange: 31..<31, replacementLength: 5)
        )
        let codeThenBoldExtendedExtract = MentionParser.extractMentions(
            in: "`**` **https://example.com/docs/next**",
            members: [],
            selections: codeThenBoldExtended,
            allowRoomMention: false
        )
        XCTAssertTrue(
            codeThenBoldExtendedExtract.preservedLinks.isEmpty,
            "Extending bold URL after inline code `**` to /next must reject stale preservedLink on submit"
        )

        // Round 17 #2 + Round 18 #2: Unbalanced `(` (`**[x](https://a.example/(v)[@Alex](https://b.example)**`)
        // AND balanced nested parens (`**[docs](https://example.com/a_(b)(@Alex))**`) must BOTH protect `@Alex`!
        let unbalancedParenThenMention = MentionParser.extractMentions(
            in: "**[x](https://a.example/(v)[@Alex](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            unbalancedParenThenMention.userIds.isEmpty && unbalancedParenThenMention.mentionSpans.isEmpty,
            "Unbalanced '(' in [x](https://a.example/(v) must not skip protecting [@Alex](https://b.example)"
        )
        let balancedNestedParenMention = MentionParser.extractMentions(
            in: "**[docs](https://example.com/a_(b)(@Alex))**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertTrue(
            balancedNestedParenMention.userIds.isEmpty && balancedNestedParenMention.mentionSpans.isEmpty,
            "Balanced nested parens in **[docs](https://example.com/a_(b)(@Alex))** must protect @Alex"
        )

        // Round 18 #1: Keystroke-by-keystroke bold wrapping of a preserved URL (`See https://example.com/docs`
        // -> `*` -> `**` -> `*` -> `**`) must NOT drop the preserved link on the intermediate single `*`!
        let plainUrlSels = [
            SelectedMention(target: .preservedLink(url: antiSpoofUrl), token: "https://example.com/docs", location: 4)
        ]
        var stepSels = MentionParser.reconcileSelections(
            plainUrlSels,
            from: "See https://example.com/docs",
            to: "See *https://example.com/docs",
            edit: TextEditRange(replacedRange: 4..<4, replacementLength: 1)
        )
        stepSels = MentionParser.reconcileSelections(
            stepSels,
            from: "See *https://example.com/docs",
            to: "See **https://example.com/docs",
            edit: TextEditRange(replacedRange: 5..<5, replacementLength: 1)
        )
        stepSels = MentionParser.reconcileSelections(
            stepSels,
            from: "See **https://example.com/docs",
            to: "See **https://example.com/docs*",
            edit: TextEditRange(replacedRange: 30..<30, replacementLength: 1)
        )
        stepSels = MentionParser.reconcileSelections(
            stepSels,
            from: "See **https://example.com/docs*",
            to: "See **https://example.com/docs**",
            edit: TextEditRange(replacedRange: 31..<31, replacementLength: 1)
        )
        let keystrokeBoldExtract = MentionParser.extractMentions(
            in: "See **https://example.com/docs**",
            members: [],
            selections: stepSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            keystrokeBoldExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 6, endUtf8: 30, url: antiSpoofUrl)],
            "Keystroke-by-keystroke wrapping of a preserved URL in **...** must keep its destination intact"
        )

        // Round 18 #4: Many HTML `<code>` spans with no backticks in `bodyPlain` must complete
        // in O(1) backtick work per span without scanning to EOF.
        var manyHtmlCodeSpans: [FfiInlineSpan] = []
        var manyHtmlCodePlainParts: [String] = []
        for idx in 0..<200 {
            let token = "c\(idx)"
            manyHtmlCodeSpans.append(.code(code: token))
            manyHtmlCodeSpans.append(.text(text: " "))
            manyHtmlCodePlainParts.append(token)
        }
        manyHtmlCodeSpans.append(.link(label: "@Alex", url: profileURL))
        manyHtmlCodePlainParts.append("@Alex")
        let manyHtmlCodePlain = manyHtmlCodePlainParts.joined(separator: " ")
        let manyHtmlCodeItem = FfiTimelineItem(
            id: "evt-edit-many-html-code",
            matrixEventId: "$evt-edit-many-html-code",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_709,
            bodyPlain: manyHtmlCodePlain,
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: manyHtmlCodeSpans)],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let manyHtmlCodeSels = MentionParser.reconstructSelections(from: manyHtmlCodeItem)
        XCTAssertEqual(
            manyHtmlCodeSels,
            [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: manyHtmlCodePlain.count - 5)],
            "200 HTML <code> spans with no backticks must advance cleanly and bind the trailing @Alex pill"
        )

        // Round 19 #1: Unclosed `[x](https://a.example/` prefix before an inner `[label](url)` with
        // spaces in its label (with and without an earlier `(v)` in the outer URL) must still scan
        // and protect the inner `[@Alex profile](https://b.example)` in strict O(N).
        let unclosedOuterSpaceInner1 = MentionParser.extractMentions(
            in: "**[x](https://a.example/[@Alex profile](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(
            unclosedOuterSpaceInner1.userIds,
            [],
            "@Alex inside inner [@Alex profile](https://b.example) after unclosed outer URL must NOT trigger hand-typed mention"
        )
        let unclosedOuterSpaceInner2 = MentionParser.extractMentions(
            in: "**[x](https://a.example/(v)foo[@Alex profile](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(
            unclosedOuterSpaceInner2.userIds,
            [],
            "@Alex inside inner [@Alex profile](https://b.example) after fallback-closed outer (v) URL must NOT trigger hand-typed mention"
        )

        // Round 19 #2: 200 omitted HTML `<code>` spans against a large plain body followed by a
        // real `@Alex` pill must bail in O(1) via Aho-Corasick precomputation and bind `@Alex`.
        var omittedHtmlCodeSpans: [FfiInlineSpan] = (0..<200).map { .code(code: "omitted_token_\($0)") }
        omittedHtmlCodeSpans.append(.link(label: "@Alex", url: profileURL))
        let largePlainBody = String(repeating: "plain filler text ", count: 500) + "@Alex"
        let omittedHtmlCodeItem = FfiTimelineItem(
            id: "evt-edit-omitted-html-code",
            matrixEventId: "$evt-edit-omitted-html-code",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_710,
            bodyPlain: largePlainBody,
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: omittedHtmlCodeSpans)],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let omittedHtmlCodeSels = MentionParser.reconstructSelections(from: omittedHtmlCodeItem)
        XCTAssertEqual(
            omittedHtmlCodeSels,
            [SelectedMention(target: .actor(alex2Id), token: "@Alex", location: largePlainBody.count - 5)],
            "200 omitted HTML <code> spans over a large body must complete in O(N + S) and bind @Alex"
        )

        // Round 19 #3: Adjacent same-URL anchors where the first anchor is already independently
        // word-bounded (`Report` + bold `.pdf` on `"Report.pdf"`) must remain two separate bindings
        // so deleting `.pdf` preserves `Report`'s link.
        let reportPdfUrl = "https://example.com/report.pdf"
        let reportPdfItem = FfiTimelineItem(
            id: "evt-edit-report-pdf-separate",
            matrixEventId: "$evt-edit-report-pdf-separate",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_711,
            bodyPlain: "Report.pdf",
            bodyHtml: "<a href=\"\(reportPdfUrl)\">Report</a><a href=\"\(reportPdfUrl)\"><b>.pdf</b></a>",
            richBlocks: [
                .paragraph(spans: [
                    .link(label: "Report", url: reportPdfUrl),
                    .styledLink(label: ".pdf", url: reportPdfUrl, bold: true, italic: false, underline: false, strikethrough: false)
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let reportPdfSels = MentionParser.reconstructSelections(from: reportPdfItem)
        XCTAssertEqual(
            reportPdfSels,
            [
                SelectedMention(target: .preservedLink(url: reportPdfUrl), token: "Report", location: 0),
                SelectedMention(target: .preservedLink(url: reportPdfUrl), token: ".pdf", location: 6)
            ],
            "Independently word-bounded adjacent same-URL anchors (`Report` + bold `.pdf`) must stay two separate bindings"
        )
        let afterDeletePdfSels = MentionParser.reconcileSelections(
            reportPdfSels,
            from: "Report.pdf",
            to: "Report",
            edit: TextEditRange(replacedRange: 6..<10, replacementLength: 0)
        )
        let afterDeletePdfExtract = MentionParser.extractMentions(
            in: "Report",
            members: [],
            selections: afterDeletePdfSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            afterDeletePdfExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 0, endUtf8: 6, url: reportPdfUrl)],
            "Deleting `.pdf` from `Report.pdf` must keep `Report` linked in preservedLinks"
        )

        // Round 20 #1: Overlapping `[x](https://a.example/[note)` must NOT skip scanning the inner
        // `[note) @Alex](https://b.example)` link in `markdownLinkRanges(in:)`.
        let overlappingBracketParenMention = MentionParser.extractMentions(
            in: "**[x](https://a.example/[note) @Alex](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(
            overlappingBracketParenMention.userIds,
            [],
            "@Alex inside overlapping [note) @Alex](https://b.example) must NOT trigger hand-typed mention"
        )

        // Round 20 #2: Styled URL/email links where the first span ends on punctuation
        // (`<a href="mailto:alice@example.com">mailto:alice@<strong>example.com</strong></a>`)
        // must coalesce into the full URL binding instead of binding truncated `mailto:alice@`.
        let styledMailtoUrl = "mailto:alice@example.com"
        let styledMailtoItem = FfiTimelineItem(
            id: "evt-edit-styled-mailto",
            matrixEventId: "$evt-edit-styled-mailto",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_712,
            bodyPlain: "Contact mailto:alice@example.com please",
            bodyHtml: "Contact <a href=\"\(styledMailtoUrl)\">mailto:alice@<strong>example.com</strong></a> please",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Contact "),
                    .link(label: "mailto:alice@", url: styledMailtoUrl),
                    .styledLink(label: "example.com", url: styledMailtoUrl, bold: true, italic: false, underline: false, strikethrough: false),
                    .text(text: " please")
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let styledMailtoSels = MentionParser.reconstructSelections(from: styledMailtoItem)
        XCTAssertEqual(
            styledMailtoSels,
            [SelectedMention(target: .preservedLink(url: styledMailtoUrl), token: "mailto:alice@example.com", location: 8)],
            "Styled mailto:alice@ + bold example.com must coalesce into full mailto:alice@example.com"
        )
        let styledMailtoExtract = MentionParser.extractMentions(
            in: "Contact mailto:alice@example.com please",
            members: [],
            selections: styledMailtoSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            styledMailtoExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 8, endUtf8: 32, url: styledMailtoUrl)],
            "Coalesced styled mailto: link must survive submit-time Rust validation"
        )

        // Round 20 #3: Extending a URL inside a bold span (`**Guide https://example.com/docs**` ->
        // `**Guide https://example.com/docs/next**`) must reject the stale preserved link on submit.
        let guideBoldUrl = "https://example.com/docs"
        let guideBoldSels = [
            SelectedMention(target: .preservedLink(url: guideBoldUrl), token: "Guide https://example.com/docs", location: 2)
        ]
        let guideBoldExtendedSels = MentionParser.reconcileSelections(
            guideBoldSels,
            from: "**Guide https://example.com/docs**",
            to: "**Guide https://example.com/docs/next**",
            edit: TextEditRange(replacedRange: 32..<32, replacementLength: 5)
        )
        let guideBoldExtendedExtract = MentionParser.extractMentions(
            in: "**Guide https://example.com/docs/next**",
            members: [],
            selections: guideBoldExtendedSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            guideBoldExtendedExtract.preservedLinks.isEmpty,
            "Extending URL inside **Guide https://example.com/docs/next** must reject stale preservedLink on submit"
        )

        // Round 21 #1: Escaped `]` inside a Markdown link label (`**[Team \] @Alex](https://b.example)**`)
        // must match Rust's `close_bracket_open_paren` and protect `@Alex`.
        let escapedBracketLinkMention = MentionParser.extractMentions(
            in: "**[Team \\] @Alex](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(
            escapedBracketLinkMention.userIds,
            [],
            "@Alex inside **[Team \\] @Alex](https://b.example)** must NOT trigger hand-typed mention"
        )

        // Round 21 #2: Partially styled multi-word URL link
        // (`<a href="https://dest.example">Guide https://example.com/<strong>docs</strong></a>`)
        // must coalesce into `"Guide https://example.com/docs"` preserving the original `href`.
        let multiWordUrlDest = "https://dest.example"
        let multiWordUrlItem = FfiTimelineItem(
            id: "evt-edit-multiword-styled-url",
            matrixEventId: "$evt-edit-multiword-styled-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_713,
            bodyPlain: "See Guide https://example.com/docs today",
            bodyHtml: "See <a href=\"\(multiWordUrlDest)\">Guide https://example.com/<strong>docs</strong></a> today",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "Guide https://example.com/", url: multiWordUrlDest),
                    .styledLink(label: "docs", url: multiWordUrlDest, bold: true, italic: false, underline: false, strikethrough: false),
                    .text(text: " today")
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let multiWordStyledUrlSels = MentionParser.reconstructSelections(from: multiWordUrlItem)
        XCTAssertEqual(
            multiWordStyledUrlSels,
            [SelectedMention(target: .preservedLink(url: multiWordUrlDest), token: "Guide https://example.com/docs", location: 4)],
            "Multi-word styled URL prefix `Guide https://example.com/` + bold `docs` must coalesce into full link"
        )
        let multiWordStyledUrlExtract = MentionParser.extractMentions(
            in: "See Guide https://example.com/docs today",
            members: [],
            selections: multiWordStyledUrlSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            multiWordStyledUrlExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 34, url: multiWordUrlDest)],
            "Coalesced multi-word styled URL link must preserve its original href on submit"
        )

        // Round 21 #3: Extending an apostrophe `mailto:` link (`mailto:o'connor@example.com` ->
        // `mailto:o'connor@example.com?subject=Review`) must reject the stale preserved link on submit.
        let apostropheMailtoUrl = "mailto:o'connor@example.com"
        let apostropheMailtoSels = [
            SelectedMention(target: .preservedLink(url: apostropheMailtoUrl), token: apostropheMailtoUrl, location: 0)
        ]
        let apostropheMailtoExtendedSels = MentionParser.reconcileSelections(
            apostropheMailtoSels,
            from: apostropheMailtoUrl,
            to: "mailto:o'connor@example.com?subject=Review",
            edit: TextEditRange(replacedRange: 27..<27, replacementLength: 15)
        )
        let apostropheMailtoExtendedExtract = MentionParser.extractMentions(
            in: "mailto:o'connor@example.com?subject=Review",
            members: [],
            selections: apostropheMailtoExtendedSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            apostropheMailtoExtendedExtract.preservedLinks.isEmpty,
            "Extending mailto:o'connor@example.com with ?subject=Review must reject stale preservedLink on submit"
        )

        // Round 22 #3: Punctuation-prefixed styled URL (`URL=https://example.com/` + bold `docs`)
        // must coalesce into `"URL=https://example.com/docs"` preserving its original `href`.
        let eqPrefixUrlDest = "https://dest.example/eq"
        let eqPrefixUrlItem = FfiTimelineItem(
            id: "evt-edit-eq-prefix-styled-url",
            matrixEventId: "$evt-edit-eq-prefix-styled-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_714,
            bodyPlain: "Set URL=https://example.com/docs now",
            bodyHtml: "Set <a href=\"\(eqPrefixUrlDest)\">URL=https://example.com/<strong>docs</strong></a> now",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Set "),
                    .link(label: "URL=https://example.com/", url: eqPrefixUrlDest),
                    .styledLink(label: "docs", url: eqPrefixUrlDest, bold: true, italic: false, underline: false, strikethrough: false),
                    .text(text: " now")
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let eqPrefixUrlSels = MentionParser.reconstructSelections(from: eqPrefixUrlItem)
        XCTAssertEqual(
            eqPrefixUrlSels,
            [SelectedMention(target: .preservedLink(url: eqPrefixUrlDest), token: "URL=https://example.com/docs", location: 4)],
            "Punctuation-prefixed `URL=https://example.com/` + bold `docs` must coalesce into full link"
        )
        let eqPrefixUrlExtract = MentionParser.extractMentions(
            in: "Set URL=https://example.com/docs now",
            members: [],
            selections: eqPrefixUrlSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            eqPrefixUrlExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 32, url: eqPrefixUrlDest)],
            "Coalesced `URL=https://example.com/docs` must preserve its original href on submit"
        )

        // Round 22 #4: Escaped `\](note)` and `\[1\]` inside a Markdown link label must not break
        // `markdownLinkRanges(in:)` protection of `@Alex`.
        let escapedParenLinkMention = MentionParser.extractMentions(
            in: "**[Team \\](note) @Alex](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(
            escapedParenLinkMention.userIds,
            [],
            "@Alex inside **[Team \\](note) @Alex](https://b.example)** must NOT trigger hand-typed mention"
        )
        let escapedInnerBracketsMention = MentionParser.extractMentions(
            in: "**[Team \\[1\\] @Alex](https://b.example)**",
            members: [alex2],
            selections: [],
            allowRoomMention: false
        )
        XCTAssertEqual(
            escapedInnerBracketsMention.userIds,
            [],
            "@Alex inside **[Team \\[1\\] @Alex](https://b.example)** must NOT trigger hand-typed mention"
        )

        // Round 22 #1 & #2: Internal apostrophe in HTTP URL (`https://example.com/o'connor` ->
        // `https://example.com/o'connor/next`) rejects stale preserved link, while closing quote
        // `'mailto:o'connor@example.com',https://example.com/docs` validates the quoted email cleanly.
        let apostropheHttpUrl = "https://example.com/o'connor"
        let apostropheHttpExtendedSels = MentionParser.reconcileSelections(
            [SelectedMention(target: .preservedLink(url: apostropheHttpUrl), token: apostropheHttpUrl, location: 0)],
            from: apostropheHttpUrl,
            to: "https://example.com/o'connor/next",
            edit: TextEditRange(replacedRange: 28..<28, replacementLength: 5)
        )
        let apostropheHttpExtendedExtract = MentionParser.extractMentions(
            in: "https://example.com/o'connor/next",
            members: [],
            selections: apostropheHttpExtendedSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            apostropheHttpExtendedExtract.preservedLinks.isEmpty,
            "Extending https://example.com/o'connor with /next must reject stale preservedLink on submit"
        )
        let quotedMailtoThenHttp = "'mailto:o'connor@example.com',https://example.com/docs"
        let quotedMailtoExtract = MentionParser.extractMentions(
            in: quotedMailtoThenHttp,
            members: [],
            selections: [SelectedMention(target: .preservedLink(url: apostropheMailtoUrl), token: apostropheMailtoUrl, location: 1)],
            allowRoomMention: false
        )
        XCTAssertEqual(
            quotedMailtoExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 1, endUtf8: 28, url: apostropheMailtoUrl)],
            "Quoted 'mailto:o'connor@example.com',https://example.com/docs must keep quoted mailto preservedLink intact"
        )

        // Round 23 #1: Quoted URL with internal apostrophe before `/next` (`'https://example.com/o'/next'`)
        // must reject the stale `https://example.com/o'` preserved link on submit.
        let quotedSlashApostropheUrl = "https://example.com/o'"
        let quotedSlashExtendedSels = MentionParser.reconcileSelections(
            [SelectedMention(target: .preservedLink(url: quotedSlashApostropheUrl), token: quotedSlashApostropheUrl, location: 1)],
            from: "'https://example.com/o''",
            to: "'https://example.com/o'/next'",
            edit: TextEditRange(replacedRange: 23..<23, replacementLength: 5)
        )
        let quotedSlashExtendedExtract = MentionParser.extractMentions(
            in: "'https://example.com/o'/next'",
            members: [],
            selections: quotedSlashExtendedSels,
            allowRoomMention: false
        )
        XCTAssertTrue(
            quotedSlashExtendedExtract.preservedLinks.isEmpty,
            "Extending 'https://example.com/o' with /next inside quotes must reject stale preservedLink"
        )

        // Round 23 #2: `<a href="u">https://example.com/o<strong>'/next</strong></a>` reconstructed
        // via Rust `parseMessageBlocksForEdit` as ONE link and preserved on edit.
        let styledApostropheSlashDest = "https://dest.example/o-next"
        let styledApostropheSlashItem = FfiTimelineItem(
            id: "evt-edit-styled-apostrophe-slash",
            matrixEventId: "$evt-edit-styled-apostrophe-slash",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_715,
            bodyPlain: "See https://example.com/o'/next now",
            bodyHtml: "See <a href=\"\(styledApostropheSlashDest)\">https://example.com/o<strong>'/next</strong></a> now",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let styledApostropheSlashSels = MentionParser.reconstructSelections(from: styledApostropheSlashItem)
        XCTAssertEqual(
            styledApostropheSlashSels,
            [SelectedMention(target: .preservedLink(url: styledApostropheSlashDest), token: "https://example.com/o'/next", location: 4)],
            "Single HTML <a> with bold '/next must reconstruct as ONE link via parseMessageBlocksForEdit"
        )
        let styledApostropheSlashExtract = MentionParser.extractMentions(
            in: "See https://example.com/o'/next now",
            members: [],
            selections: styledApostropheSlashSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            styledApostropheSlashExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 31, url: styledApostropheSlashDest)],
            "Reconstructed https://example.com/o'/next link must survive submit-time validation"
        )

        // Round 23 #3: Separate adjacent same-URL anchors
        // `<a href="u">URL=https://example.com/docs</a><a href="u"><strong>(more)</strong></a>`
        // must reconstruct as TWO separate links so deleting `(more)` keeps `URL=https://example.com/docs` linked!
        let adjacentUrlMoreDest = "https://dest.example/docs"
        let adjacentUrlMoreItem = FfiTimelineItem(
            id: "evt-edit-adjacent-url-more",
            matrixEventId: "$evt-edit-adjacent-url-more",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_716,
            bodyPlain: "URL=https://example.com/docs(more)",
            bodyHtml: "<a href=\"\(adjacentUrlMoreDest)\">URL=https://example.com/docs</a><a href=\"\(adjacentUrlMoreDest)\"><strong>(more)</strong></a>",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let adjacentUrlMoreSels = MentionParser.reconstructSelections(from: adjacentUrlMoreItem)
        XCTAssertEqual(
            adjacentUrlMoreSels,
            [
                SelectedMention(target: .preservedLink(url: adjacentUrlMoreDest), token: "URL=https://example.com/docs", location: 0),
                SelectedMention(target: .preservedLink(url: adjacentUrlMoreDest), token: "(more)", location: 28)
            ],
            "Separate adjacent same-URL <a> tags must remain TWO distinct bindings via parseMessageBlocksForEdit"
        )
        let afterDeleteMoreSels = MentionParser.reconcileSelections(
            adjacentUrlMoreSels,
            from: "URL=https://example.com/docs(more)",
            to: "URL=https://example.com/docs",
            edit: TextEditRange(replacedRange: 28..<34, replacementLength: 0)
        )
        let afterDeleteMoreExtract = MentionParser.extractMentions(
            in: "URL=https://example.com/docs",
            members: [],
            selections: afterDeleteMoreSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            afterDeleteMoreExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 0, endUtf8: 28, url: adjacentUrlMoreDest)],
            "Deleting `(more)` must keep `URL=https://example.com/docs` linked to its original href"
        )

        // Round 25 #1: Non-link-emitting `.room` and `.literal` selections MUST NOT be batched
        // with link-emitting selections in `checkMarkdownProseRanges`, so `"https://example.com/(@room"`
        // cannot chain `.preservedLink("https://example.com/(")` (or `.literal`) with `.room("@room")`.
        let urlRoomChainText = "https://example.com/(@room"
        let urlRoomWithPreservedLink = MentionParser.extractMentions(
            in: urlRoomChainText,
            members: [],
            selections: [
                SelectedMention(target: .preservedLink(url: "https://dest.example"), token: "https://example.com/(", location: 0),
                SelectedMention(target: .room, token: "@room", location: 21)
            ],
            allowRoomMention: true
        )
        XCTAssertFalse(
            urlRoomWithPreservedLink.mentionRoom,
            "@room inside https://example.com/(@room must NOT chain with adjacent preservedLink to set mentionRoom"
        )
        XCTAssertEqual(
            urlRoomWithPreservedLink.preservedLinks,
            [],
            "Truncated https://example.com/( inside https://example.com/(@room must NOT emit preservedLink"
        )
        let urlRoomWithLiteral = MentionParser.extractMentions(
            in: urlRoomChainText,
            members: [],
            selections: [
                SelectedMention(target: .literal, token: "https://example.com/(", location: 0),
                SelectedMention(target: .room, token: "@room", location: 21)
            ],
            allowRoomMention: true
        )
        XCTAssertFalse(
            urlRoomWithLiteral.mentionRoom,
            "@room inside https://example.com/(@room must NOT chain with adjacent .literal to set mentionRoom"
        )
        XCTAssertEqual(urlRoomWithLiteral.preservedLinks, [])

        // Round 25 #2: `"https://example.com/name';v=2"` must reject stale
        // `.preservedLink("https://example.com/name'")` on submit.
        let semicolonApostropheUrl = "https://example.com/name'"
        let semicolonApostropheExtract = MentionParser.extractMentions(
            in: "https://example.com/name';v=2",
            members: [],
            selections: [
                SelectedMention(target: .preservedLink(url: semicolonApostropheUrl), token: semicolonApostropheUrl, location: 0)
            ],
            allowRoomMention: false
        )
        XCTAssertTrue(
            semicolonApostropheExtract.preservedLinks.isEmpty,
            "Extending https://example.com/name' with ;v=2 must reject stale preservedLink on submit"
        )

        // Round 26 #2: Bold/styled HTML URL whose label equals its href
        // (`bodyPlain: "**https://example.com/docs**"`,
        // `bodyHtml: "<strong><a href=\"https://example.com/docs\">https://example.com/docs</a></strong>"`)
        // MUST still reconstruct `.preservedLink` so unrelated edits keep the hyperlink inside `**...**`.
        let boldSameHrefUrl = "https://example.com/docs"
        let boldSameHrefItem = FfiTimelineItem(
            id: "evt-edit-bold-same-href-url",
            matrixEventId: "$evt-edit-bold-same-href-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_717,
            bodyPlain: "**\(boldSameHrefUrl)**",
            bodyHtml: "<strong><a href=\"\(boldSameHrefUrl)\">\(boldSameHrefUrl)</a></strong>",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let boldSameHrefSels = MentionParser.reconstructSelections(from: boldSameHrefItem)
        XCTAssertEqual(
            boldSameHrefSels,
            [SelectedMention(target: .preservedLink(url: boldSameHrefUrl), token: boldSameHrefUrl, location: 2)],
            "Bold HTML anchor with label == href must still emit .preservedLink"
        )
        let boldSameHrefEditedSels = MentionParser.reconcileSelections(
            boldSameHrefSels,
            from: "**\(boldSameHrefUrl)**",
            to: "**\(boldSameHrefUrl)**!",
            edit: TextEditRange(replacedRange: 28..<28, replacementLength: 1)
        )
        let boldSameHrefExtract = MentionParser.extractMentions(
            in: "**\(boldSameHrefUrl)**!",
            members: [],
            selections: boldSameHrefEditedSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            boldSameHrefExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 2, endUtf8: 26, url: boldSameHrefUrl)],
            "Unrelated edit on **https://example.com/docs** must keep preservedLink intact"
        )

        // Round 26 #1: Semicolon-separated quoted URLs (`'https://example.com/a';'https://example.com/b'`)
        // must preserve BOTH links across an unrelated edit.
        let semiQuotedA = "https://example.com/a"
        let semiQuotedB = "https://example.com/b"
        let semiQuotedPlain = "'\(semiQuotedA)';'\(semiQuotedB)'"
        let semiQuotedItem = FfiTimelineItem(
            id: "evt-edit-semicolon-quoted-urls",
            matrixEventId: "$evt-edit-semicolon-quoted-urls",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_718,
            bodyPlain: semiQuotedPlain,
            bodyHtml: "'<a href=\"\(semiQuotedA)\">\(semiQuotedA)</a>';'<a href=\"\(semiQuotedB)\">\(semiQuotedB)</a>'",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let semiQuotedSels = MentionParser.reconstructSelections(from: semiQuotedItem)
        let semiQuotedEditedSels = MentionParser.reconcileSelections(
            semiQuotedSels,
            from: semiQuotedPlain,
            to: "\(semiQuotedPlain)!",
            edit: TextEditRange(replacedRange: semiQuotedPlain.count..<semiQuotedPlain.count, replacementLength: 1)
        )
        let semiQuotedExtract = MentionParser.extractMentions(
            in: "\(semiQuotedPlain)!",
            members: [],
            selections: semiQuotedEditedSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            semiQuotedExtract.preservedLinks,
            [
                FfiLinkSpan(startUtf8: 1, endUtf8: 22, url: semiQuotedA),
                FfiLinkSpan(startUtf8: 25, endUtf8: 46, url: semiQuotedB)
            ],
            "Semicolon-separated quoted URLs must preserve both links across an unrelated edit"
        )

        // Round 28 #1 & #2: Rust natively parses `[label](url)` inside `**...**`, so
        // `**[Docs](https://example.com/docs)**` reconstructs as `.literal` (keeping `preservedLinks == []`
        // so Rust renders exact `<strong><a href="https://example.com/docs">Docs</a></strong>!` with no
        // raw brackets/URL exposed!), and `**[@Alex](matrix.to…)**` stays `isMarkdownSyntax: true` BOTH
        // while bold and after removing `**...**`.
        let boldMdLinkUrl = "https://example.com/docs"
        let boldMdLinkPlain = "**[Docs](\(boldMdLinkUrl))**"
        let boldMdLinkItem = FfiTimelineItem(
            id: "evt-edit-bold-md-link",
            matrixEventId: "$evt-edit-bold-md-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_719,
            bodyPlain: boldMdLinkPlain,
            bodyHtml: "<strong><a href=\"\(boldMdLinkUrl)\">Docs</a></strong>",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let boldMdLinkSels = MentionParser.reconstructSelections(from: boldMdLinkItem)
        XCTAssertEqual(
            boldMdLinkSels,
            [SelectedMention(target: .literal, token: "[Docs](\(boldMdLinkUrl))", location: 2)],
            "**[Docs](https://example.com/docs)** must reconstruct as .literal so Rust parses it natively"
        )
        let boldMdLinkEditedSels = MentionParser.reconcileSelections(
            boldMdLinkSels,
            from: boldMdLinkPlain,
            to: "\(boldMdLinkPlain)!",
            edit: TextEditRange(replacedRange: boldMdLinkPlain.count..<boldMdLinkPlain.count, replacementLength: 1)
        )
        let boldMdLinkEditedExtract = MentionParser.extractMentions(
            in: "\(boldMdLinkPlain)!",
            members: [],
            selections: boldMdLinkEditedSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            boldMdLinkEditedExtract.preservedLinks,
            [],
            "Unrelated edit on **[Docs](https://example.com/docs)**! must keep preservedLinks empty so Rust renders exact <strong><a>Docs</a></strong>!"
        )
        XCTAssertEqual(
            checkMarkdownLinkRanges(
                plain: "\(boldMdLinkPlain)!",
                ranges: [FfiByteRange(startUtf8: 2, endUtf8: 34)]
            ),
            [true],
            "Rust checkMarkdownLinkRanges must treat [Docs](https://example.com/docs) inside **...** as a live Markdown link"
        )

        // Round 28 #2: `**[@Alex](matrix.to…)**` (`mentionedUserIds = [alex2Id]`): removing `**`
        // keeps `userIds == [alex2Id]` cleanly without losing the mention!
        let boldAtMdPlain = "**[@Alex](\(profileURL))**"
        let boldAtMdItem = FfiTimelineItem(
            id: "evt-edit-bold-at-md-mention",
            matrixEventId: "$evt-edit-bold-at-md-mention",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_720,
            bodyPlain: boldAtMdPlain,
            bodyHtml: "<strong><a href=\"\(profileURL)\">@Alex</a></strong>",
            richBlocks: [],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let boldAtMdSels = MentionParser.reconstructSelections(from: boldAtMdItem)
        let unwrappedAtMdStep1 = MentionParser.reconcileSelections(
            boldAtMdSels,
            from: boldAtMdPlain,
            to: "[@Alex](\(profileURL))**",
            edit: TextEditRange(replacedRange: 0..<2, replacementLength: 0)
        )
        let unwrappedAtMdStep2 = MentionParser.reconcileSelections(
            unwrappedAtMdStep1,
            from: "[@Alex](\(profileURL))**",
            to: "[@Alex](\(profileURL))",
            edit: TextEditRange(replacedRange: (boldAtMdPlain.count - 4)..<(boldAtMdPlain.count - 2), replacementLength: 0)
        )
        let unwrappedAtMdExtract = MentionParser.extractMentions(
            in: "[@Alex](\(profileURL))",
            members: [alex1, alex2],
            selections: unwrappedAtMdStep2,
            allowRoomMention: false
        )
        XCTAssertEqual(
            unwrappedAtMdExtract.userIds,
            [alex2Id],
            "Removing ** around **[@Alex](matrix.to…)** must preserve alex2Id in userIds"
        )

        // Round 28 #3: `'(https://example.com/docs)'` preserves clean `https://example.com/docs`
        // without trailing `)'`.
        let parenQuotedUrl = "https://example.com/docs"
        let parenQuotedPlain = "'(\(parenQuotedUrl))'"
        let parenQuotedItem = FfiTimelineItem(
            id: "evt-edit-paren-quoted-url",
            matrixEventId: "$evt-edit-paren-quoted-url",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_721,
            bodyPlain: parenQuotedPlain,
            bodyHtml: "'(<a href=\"\(parenQuotedUrl)\">\(parenQuotedUrl)</a>)'",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let parenQuotedSels = MentionParser.reconstructSelections(from: parenQuotedItem)
        let parenQuotedEditedSels = MentionParser.reconcileSelections(
            parenQuotedSels,
            from: parenQuotedPlain,
            to: "\(parenQuotedPlain)!",
            edit: TextEditRange(replacedRange: parenQuotedPlain.count..<parenQuotedPlain.count, replacementLength: 1)
        )
        let parenQuotedExtract = MentionParser.extractMentions(
            in: "\(parenQuotedPlain)!",
            members: [],
            selections: parenQuotedEditedSels,
            allowRoomMention: false
        )
        XCTAssertEqual(
            parenQuotedExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 2, endUtf8: 26, url: parenQuotedUrl)],
            "'(https://example.com/docs)' must preserve clean https://example.com/docs without trailing )'"
        )

        // Round 32: `markdownLinkRange(wrapping:url:)` must handle balanced parens and CommonMark
        // backslash-escaped punctuation (`\(` -> `(`) inside styled Markdown links.
        let balancedParenStyledUrl = "https://example.com/wiki/Name_(topic)/*"
        let balancedParenStyledPlain = "*[Docs](\(balancedParenStyledUrl))*"
        let balancedParenStyledItem = FfiTimelineItem(
            id: "evt-edit-balanced-paren-styled-md",
            matrixEventId: "$evt-edit-balanced-paren-styled-md",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_722,
            bodyPlain: balancedParenStyledPlain,
            bodyHtml: "<em><a href=\"\(balancedParenStyledUrl)\">Docs</a></em>",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let balancedParenStyledSels = MentionParser.reconstructSelections(from: balancedParenStyledItem)
        XCTAssertEqual(
            balancedParenStyledSels,
            [SelectedMention(target: .literal, token: "[Docs](\(balancedParenStyledUrl))", location: 1)],
            "Balanced-paren styled Markdown link must reconstruct as .literal over [Docs](...)"
        )
        let balancedParenStyledEditedExtract = MentionParser.extractMentions(
            in: "\(balancedParenStyledPlain)!",
            members: [],
            selections: MentionParser.reconcileSelections(
                balancedParenStyledSels,
                from: balancedParenStyledPlain,
                to: "\(balancedParenStyledPlain)!",
                edit: TextEditRange(replacedRange: balancedParenStyledPlain.count..<balancedParenStyledPlain.count, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(balancedParenStyledEditedExtract.preservedLinks, [])

        let escapedParenStyledRawUrl = "https://example.com/a\\(b"
        let escapedParenStyledHref = "https://example.com/a(b"
        let escapedParenStyledPlain = "*[Docs](\(escapedParenStyledRawUrl))*"
        let escapedParenStyledItem = FfiTimelineItem(
            id: "evt-edit-escaped-paren-styled-md",
            matrixEventId: "$evt-edit-escaped-paren-styled-md",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_723,
            bodyPlain: escapedParenStyledPlain,
            bodyHtml: "<em><a href=\"\(escapedParenStyledHref)\">Docs</a></em>",
            richBlocks: [],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let escapedParenStyledSels = MentionParser.reconstructSelections(from: escapedParenStyledItem)
        XCTAssertEqual(
            escapedParenStyledSels,
            [SelectedMention(target: .literal, token: "[Docs](\(escapedParenStyledRawUrl))", location: 1)],
            "Backslash-escaped \\( in styled Markdown link must reconstruct as .literal over [Docs](https://example.com/a\\(b)"
        )

        // Round 34 #3: Nested rejected `[a]([a]([a]...)))` candidates in `reconstructSelections`
        // must complete in strict O(N + total_url_len) via precomputed paren matching + O(1) length gate.
        let nestedDepth = 2_000
        let nestedPlain = String(repeating: "[a](", count: nestedDepth) + "end" + String(repeating: ")", count: nestedDepth)
        let nestedSpans: [FfiInlineSpan] = (0..<nestedDepth).map { _ in
            .link(label: "a", url: "https://example.com/x")
        }
        let nestedRejectedItem = FfiTimelineItem(
            id: "evt-edit-nested-rejected-md",
            matrixEventId: "$evt-edit-nested-rejected-md",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_724,
            bodyPlain: nestedPlain,
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: nestedSpans)],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let nestedStart = Date()
        let nestedSels = MentionParser.reconstructSelections(from: nestedRejectedItem)
        let nestedElapsed = Date().timeIntervalSince(nestedStart)
        XCTAssertEqual(
            nestedSels.count,
            nestedDepth,
            "All 2,000 nested rejected `[a](` anchors must still bind their `a` labels cleanly"
        )
        XCTAssertLessThan(
            nestedElapsed,
            1.0,
            "2,000 nested rejected `[a](` anchors must complete in linear time well under 1s (took \(nestedElapsed)s)"
        )

        // Row height sanitization: NaN / infinity / greatestFiniteMagnitude / fractional sentinels
        // (e.g. 0.37 * greatestFiniteMagnitude that would overflow when 3 rows sum) / <= 0 must
        // fall back to 44pt while genuinely tall finite rows (e.g. 150,000pt) are preserved.
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(.nan), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(.infinity), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(-.infinity), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(.greatestFiniteMagnitude), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(0.37 * .greatestFiniteMagnitude), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(CGFloat(Float.greatestFiniteMagnitude)), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(0), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(-12), 44)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(12.2), 24)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(61.2), 62)
        XCTAssertEqual(TimelineViewportPlanner.sanitizedRowHeight(150_000.0), 150_000.0)
        XCTAssertTrue((TimelineViewportPlanner.maxRepresentableRowHeight * 3).isFinite)

        // Last selected chat restoration on launch:
        // 1. Archived saved chat still resolves `store.selectedRoom`, restores its draft, AND
        //    computes its unread divider even with `showArchivedRooms == false`.
        // 2. Failed `logout()` does NOT wipe the saved room.
        // 3. Switching chats while `logout()` is suspended is still cleared when teardown commits.
        // 4. Failed startup restore followed by signing into a different homeserver must NOT
        //    reopen a same-UUID room on the new server or overwrite its saved room.
        let restoreMock = MockAlkemioClient()
        restoreMock.restoreResult = true
        restoreMock.timelines["!room-2:alkem.io"] = [
            makeMessage(id: "arch-evt-1", roomId: "!room-2:alkem.io", ts: 1_000, body: "Read msg"),
            makeMessage(id: "arch-evt-2", roomId: "!room-2:alkem.io", ts: 2_000, body: "Unread archived msg"),
        ]
        restoreMock.rooms = [
            FfiRoomSummary(
                id: "!room-1:alkem.io",
                matrixRoomId: "!room-1:alkem.io",
                kind: .group,
                title: "Alpha",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: 1_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "!room-2:alkem.io",
                matrixRoomId: "!room-2:alkem.io",
                kind: .group,
                title: "Beta Archived",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 1,
                highlightCount: 0,
                lastMessagePreview: "Unread archived msg",
                lastMessageTsMs: 2_000,
                typingActorIds: [],
                isPinned: false,
                isMuted: false,
                isArchived: true,
                draftText: "Saved archived draft",
                fullyReadEventId: "arch-evt-1",
                fullyReadUpToTsMs: 1_000,
                peerReadEventId: nil,
                peerReadUpToTsMs: nil
            ),
        ]
        var persistedSelections: [(String?, String)] = []
        let restoreStore = MessengerStore(
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            initialSelectedRoomId: "!room-2:alkem.io",
            clientFactory: { _, _ in restoreMock }
        )
        restoreStore.onSelectedRoomChanged = { roomId, homeserver in
            persistedSelections.append((roomId, homeserver))
        }
        await restoreStore.bootstrap()
        XCTAssertEqual(
            restoreStore.selectedRoomId,
            "!room-2:alkem.io",
            "App launch must automatically reopen the last selected chat when present in joined rooms"
        )
        XCTAssertEqual(
            restoreStore.selectedRoom?.id,
            "!room-2:alkem.io",
            "An archived saved chat must still resolve `selectedRoom` even when `showArchivedRooms == false`"
        )
        XCTAssertEqual(
            restoreStore.composerText,
            "Saved archived draft",
            "Reopening a hidden archived room must restore its persisted draft"
        )
        XCTAssertEqual(
            restoreStore.unreadDividerBeforeEventId,
            "arch-evt-2",
            "Reopening a hidden archived room must restore its unread divider"
        )
        // Transient failure of the archive-inclusive cache read must NOT evict the open archived
        // room as departed (keeping `selectedRoom` resolved and preserving its thread draft).
        restoreStore.openThread(rootMessageId: "arch-evt-2")
        restoreStore.threadComposerText = "pending archived thread draft"
        restoreMock.cachedConversationsIncludeArchivedError = FfiError.Storage(message: "transient busy")
        restoreStore.refreshCachedRooms()
        XCTAssertEqual(
            restoreStore.selectedRoom?.id,
            "!room-2:alkem.io",
            "Failed includeArchived:true cache read must not evict an open archived room"
        )
        XCTAssertEqual(
            restoreStore.threadComposerText,
            "pending archived thread draft",
            "Failed includeArchived:true cache read must not evict thread drafts for an archived room"
        )
        restoreMock.cachedConversationsIncludeArchivedError = nil
        restoreStore.selectRoom("!room-1:alkem.io")
        XCTAssertEqual(persistedSelections.last?.0, "!room-1:alkem.io")

        // Round 39 #1a: Freshly archived room when `includeArchived: true` fails must NOT be
        // evicted as departed or lose its thread draft.
        restoreStore.openThread(rootMessageId: "evt-1")
        restoreStore.threadComposerText = "freshly archived thread draft"
        restoreMock.rooms[0].isArchived = true
        restoreMock.cachedConversationsIncludeArchivedError = FfiError.Storage(message: "transient busy")
        restoreStore.refreshCachedRooms()
        XCTAssertEqual(
            restoreStore.selectedRoom?.id,
            "!room-1:alkem.io",
            "Freshly archived room must not be evicted when includeArchived:true cache read fails"
        )
        XCTAssertEqual(
            restoreStore.threadComposerText,
            "freshly archived thread draft",
            "Freshly archived room must keep its thread draft when includeArchived:true cache read fails"
        )

        // Round 39 #1b: When BOTH unfiltered reads (`includeArchived: false` and `true`) fail
        // under a narrowed filter tab, existing joined rooms outside the filter must still survive.
        restoreMock.cachedConversationsUnfilteredNonArchivedError = FfiError.Storage(message: "transient busy")
        restoreStore.selectFilter(.direct)
        XCTAssertEqual(
            restoreStore.selectedRoom?.id,
            "!room-1:alkem.io",
            "Existing joined room must not be evicted when both unfiltered cache reads fail"
        )
        XCTAssertEqual(
            restoreStore.threadComposerText,
            "freshly archived thread draft",
            "Thread draft must survive when both unfiltered cache reads fail"
        )
        restoreMock.cachedConversationsIncludeArchivedError = nil
        restoreMock.cachedConversationsUnfilteredNonArchivedError = nil
        restoreMock.rooms[0].isArchived = false
        restoreStore.selectFilter(.all)

        // Round 40 #1 & #2: Per-instance staging root, read-only 0o444 staged copies, byte-exact
        // reuse without overwriting same-size or different-size external edits, failed-open
        // cleanup, and isolated per-instance teardown sweep.
        #if os(macOS)
        let sampleSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r40-src-\(UUID().uuidString).pdf")
        try Data("PDF-TEST-CONTENT".utf8).write(to: sampleSource)
        defer { try? FileManager.default.removeItem(at: sampleSource) }

        let scopeA = UUID().uuidString
        let scopeB = UUID().uuidString
        func forceRemoveTree(_ root: URL) {
            let fm = FileManager.default
            if let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    _ = Darwin.chmod(url.path, 0o700)
                }
            }
            _ = Darwin.chmod(root.path, 0o700)
            try? fm.removeItem(at: root)
        }
        defer {
            forceRemoveTree(AttachmentFileActions.stagedOpenRootDirectory(scopeId: scopeA))
            forceRemoveTree(AttachmentFileActions.stagedOpenRootDirectory(scopeId: scopeB))
        }

        let openURL1 = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Quarterly Spec.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r40-spec",
            scopeId: scopeA
        )
        let openURL2 = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Quarterly Spec.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r40-spec",
            scopeId: scopeA
        )
        XCTAssertEqual(openURL1, openURL2, "Repeated opens for unchanged attachment must reuse the deterministic staged path")
        let attrs1 = try FileManager.default.attributesOfItem(atPath: openURL1.path)
        XCTAssertEqual((attrs1[.posixPermissions] as? NSNumber)?.int16Value, Int16(0o444), "Staged open copy must be read-only (0o444)")
        let dirAttrs1 = try FileManager.default.attributesOfItem(atPath: openURL1.deletingLastPathComponent().path)
        XCTAssertEqual((dirAttrs1[.posixPermissions] as? NSNumber)?.int16Value, Int16(0o555), "Staged open parent directory must be read-only (0o555)")

        // Same-size external modification: must neither return the modified file nor overwrite it.
        _ = Darwin.chmod(openURL1.deletingLastPathComponent().path, 0o700)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: openURL1.path)
        try Data("MOD-TEST-CONTENT".utf8).write(to: openURL1)
        let openURLSameSizeFallback = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Quarterly Spec.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r40-spec",
            scopeId: scopeA
        )
        XCTAssertNotEqual(openURLSameSizeFallback, openURL1, "Same-size external modification must not be reused as original")
        XCTAssertEqual(try Data(contentsOf: openURL1), Data("MOD-TEST-CONTENT".utf8), "Same-size external modification must not be overwritten")
        XCTAssertEqual(try Data(contentsOf: openURLSameSizeFallback), Data("PDF-TEST-CONTENT".utf8), "Fallback copy must hold original bytes")

        // Round 41 #1: A 3rd open after modifying the first copy must reuse the untouched fallback
        // copy instead of allocating yet another UUID directory.
        let openURLThirdOpen = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Quarterly Spec.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r40-spec",
            scopeId: scopeA
        )
        XCTAssertEqual(
            openURLThirdOpen,
            openURLSameSizeFallback,
            "Reopening after modifying the primary staged copy must reuse the untouched fallback copy"
        )

        // Different-size external modification on BOTH primary and fallback: must preserve both.
        try Data("USER-EDITED-LONGER-CONTENT".utf8).write(to: openURL1)
        _ = Darwin.chmod(openURLSameSizeFallback.deletingLastPathComponent().path, 0o700)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: openURLSameSizeFallback.path)
        try Data("FALLBACK-EDITED".utf8).write(to: openURLSameSizeFallback)
        let openURLDiffSizeFallback = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Quarterly Spec.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r40-spec",
            scopeId: scopeA
        )
        XCTAssertNotEqual(openURLDiffSizeFallback, openURL1)
        XCTAssertNotEqual(openURLDiffSizeFallback, openURLSameSizeFallback)
        XCTAssertEqual(try Data(contentsOf: openURL1), Data("USER-EDITED-LONGER-CONTENT".utf8), "Different-size external modification must be preserved")
        XCTAssertEqual(try Data(contentsOf: openURLDiffSizeFallback), Data("PDF-TEST-CONTENT".utf8))

        // Failed macOS open immediately deletes its staged copy & directory.
        XCTAssertFalse(
            AttachmentFileActions.openStagedFileOnMac(openURLDiffSizeFallback, opener: { _ in false }),
            "Failed NSWorkspace open must propagate false"
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: openURLDiffSizeFallback.path),
            "Failed macOS open must immediately delete the staged attachment copy"
        )

        // Two client instances' teardowns must NOT delete each other's staged files, and
        // cleanup must preserve externally edited copies while deleting unmodified copies.
        let openURLScopeAUnmodified = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Unmodified.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r42-unmodified",
            scopeId: scopeA
        )
        let openURLScopeB = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "Quarterly Spec.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/r40-spec",
            scopeId: scopeB
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: openURLScopeAUnmodified.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: openURLScopeB.path))
        AttachmentFileActions.cleanupStagedOpenFiles(scopeId: scopeA)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: openURLScopeAUnmodified.path),
            "Tearing down scopeA must sweep scopeA's unmodified staged files"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: openURL1.path),
            "Tearing down scopeA must preserve externally edited staged files"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: openURLScopeB.path),
            "Tearing down scopeA must NOT delete scopeB's staged files"
        )

        // Round 45 #4: Concurrent opens on the same attachment publish atomically via `.stage-*`
        // -> `rename`, with all 4 concurrent callers succeeding and reusing the same primary path.
        let concurrentScope = UUID().uuidString
        defer { forceRemoveTree(AttachmentFileActions.stagedOpenRootDirectory(scopeId: concurrentScope)) }
        let concurrentURLs = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await AttachmentFileActions.stageOpenableCopyAsync(
                        cachedURL: sampleSource,
                        filename: "Concurrent.pdf",
                        mimeType: "application/pdf",
                        contentKey: "mxc://alkem.io/r45-concurrent",
                        scopeId: concurrentScope
                    )
                }
            }
            var results: [URL] = []
            for try await url in group {
                results.append(url)
            }
            return results
        }
        XCTAssertEqual(concurrentURLs.count, 4)
        XCTAssertEqual(
            Set(concurrentURLs.map { $0.resolvingSymlinksInPath() }).count,
            1,
            "All 4 concurrent opens must succeed and reuse the exact same primary staged path"
        )

        // Round 46 #4: 4-way concurrent opens when the primary directory already holds an edited
        // copy must serialize per scope and share ONE single fallback directory (no duplicates).
        let primaryConcurrentURL = concurrentURLs[0]
        _ = Darwin.chmod(primaryConcurrentURL.deletingLastPathComponent().path, 0o700)
        _ = Darwin.chmod(primaryConcurrentURL.path, 0o644)
        try Data("EDITED-PRIMARY-COPY".utf8).write(to: primaryConcurrentURL)
        let concurrentFallbackURLs = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await AttachmentFileActions.stageOpenableCopyAsync(
                        cachedURL: sampleSource,
                        filename: "Concurrent.pdf",
                        mimeType: "application/pdf",
                        contentKey: "mxc://alkem.io/r45-concurrent",
                        scopeId: concurrentScope
                    )
                }
            }
            var results: [URL] = []
            for try await url in group {
                results.append(url)
            }
            return results
        }
        XCTAssertEqual(concurrentFallbackURLs.count, 4)
        XCTAssertEqual(
            Set(concurrentFallbackURLs.map { $0.resolvingSymlinksInPath() }).count,
            1,
            "All 4 concurrent opens after editing the primary copy must share ONE single fallback directory"
        )
        XCTAssertNotEqual(
            concurrentFallbackURLs[0].resolvingSymlinksInPath(),
            primaryConcurrentURL.resolvingSymlinksInPath()
        )
        XCTAssertEqual(try Data(contentsOf: primaryConcurrentURL), Data("EDITED-PRIMARY-COPY".utf8))

        // Round 46 #5: Overlapping slower Export 1 + faster Export 2 to the same destination must
        // execute in strict FIFO approval order so Export 2 always wins.
        let exportSrc1 = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r46-exp1-\(UUID().uuidString).txt")
        let exportSrc2 = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r46-exp2-\(UUID().uuidString).txt")
        let exportDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r46-dest-\(UUID().uuidString).txt")
        try Data("OLDER-EXPORT-1".utf8).write(to: exportSrc1)
        try Data("NEWER-EXPORT-2".utf8).write(to: exportSrc2)
        defer {
            try? FileManager.default.removeItem(at: exportSrc1)
            try? FileManager.default.removeItem(at: exportSrc2)
            try? FileManager.default.removeItem(at: exportDest)
        }
        let export1Gate = AsyncGate()
        let export1Task = Task {
            try await MediaLightboxView.saveImageAtomicallyAsync(
                from: exportSrc1,
                to: exportDest,
                beforeCopy: { await export1Gate.enterAndWait() }
            )
        }
        await export1Gate.waitUntilEntered()
        let export2Task = Task {
            try await MediaLightboxView.saveImageAtomicallyAsync(
                from: exportSrc2,
                to: exportDest
            )
        }
        // Yield briefly so Export 2 registers in FIFO queue behind Export 1 before releasing Export 1.
        try? await Task.sleep(nanoseconds: 25_000_000)
        await export1Gate.release()
        try await export1Task.value
        try await export2Task.value
        XCTAssertEqual(
            try Data(contentsOf: exportDest),
            Data("NEWER-EXPORT-2".utf8),
            "Per-destination FIFO export queue must guarantee Export 2 wins over slower Export 1"
        )

        // Round 48 #1a: `.mustNotExist` must refuse to overwrite an unapproved file created
        // after NSSavePanel validation (atomic RENAME_EXCL -> EEXIST) and preserve its bytes.
        do {
            try await MediaLightboxView.saveImageAtomicallyAsync(
                from: exportSrc1,
                to: exportDest,
                target: .mustNotExist
            )
            XCTFail(".mustNotExist must throw EEXIST instead of overwriting an existing file")
        } catch let posix as POSIXError {
            XCTAssertEqual(posix.code, .EEXIST)
        }
        XCTAssertEqual(
            try Data(contentsOf: exportDest),
            Data("NEWER-EXPORT-2".utf8),
            "Rejected exclusive save must preserve the existing file's bytes untouched"
        )

        // Round 48 #1b: `.replaceExisting(dev, ino)` captured at validation time must refuse to
        // overwrite if an unrelated file (different inode) was swapped in externally before commit.
        let approvedOriginal = MediaLightboxView.ApprovedSaveTarget.capture(at: exportDest)
        let swappedTemp = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r48-swapped-\(UUID().uuidString).txt")
        try Data("EXTERNALLY-SWAPPED-FILE".utf8).write(to: swappedTemp)
        _ = try FileManager.default.replaceItemAt(exportDest, withItemAt: swappedTemp)
        do {
            try await MediaLightboxView.saveImageAtomicallyAsync(
                from: exportSrc1,
                to: exportDest,
                target: approvedOriginal
            )
            XCTFail(".replaceExisting(dev, ino) must throw EEXIST when a different inode was swapped in")
        } catch let posix as POSIXError {
            XCTAssertEqual(posix.code, .EEXIST)
        }
        XCTAssertEqual(
            try Data(contentsOf: exportDest),
            Data("EXTERNALLY-SWAPPED-FILE".utf8),
            "Swapped-in file with different inode must be preserved untouched"
        )

        // Round 48 #2: Global FIFO queue serializes overlapping exports even across case-insensitive
        // APFS aliases (`Report.pdf` vs `report.pdf`) and symlinked parent directories.
        let realExportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r47-real-\(UUID().uuidString)", isDirectory: true)
        let linkExportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r47-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: realExportDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkExportDir, withDestinationURL: realExportDir)
        defer {
            try? FileManager.default.removeItem(at: linkExportDir)
            try? FileManager.default.removeItem(at: realExportDir)
        }
        let upperDest = realExportDir.appendingPathComponent("Report.pdf")
        let lowerLinkDest = linkExportDir.appendingPathComponent("report.pdf")
        let symGate = AsyncGate()
        let symExp1 = Task {
            try await MediaLightboxView.saveImageAtomicallyAsync(
                from: exportSrc1,
                to: upperDest,
                beforeCopy: { await symGate.enterAndWait() }
            )
        }
        await symGate.waitUntilEntered()
        let symExp2 = Task {
            try await MediaLightboxView.saveImageAtomicallyAsync(
                from: exportSrc2,
                to: lowerLinkDest
            )
        }
        try? await Task.sleep(nanoseconds: 25_000_000)
        await symGate.release()
        try await symExp1.value
        try await symExp2.value
        XCTAssertEqual(
            try Data(contentsOf: lowerLinkDest),
            Data("NEWER-EXPORT-2".utf8),
            "Global FIFO export queue must serialize Report.pdf and symlinked report.pdf in approval order"
        )

        // Round 45 #2, #3, #5: Verify-after-rename zero-TOCTOU sweep, exact `545ace7` writable
        // 64-hex URI-hash sidecar format, and PID-only reclamation (no unsafe non-PID sweep).
        let pidSweepBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-pid-sweep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pidSweepBase, withIntermediateDirectories: true)
        defer { forceRemoveTree(pidSweepBase) }
        let livePid = ProcessInfo.processInfo.processIdentifier
        let oldContent = Data("verified-unmodified-bytes".utf8)
        let oldDigest = SHA256.hash(data: oldContent).map { String(format: "%02x", $0) }.joined()

        // 1. Dead-PID directory with verified read-only unmodified content (0o555 dir, 0o444 file) -> MUST be swept.
        let deadDir = pidSweepBase.appendingPathComponent("alkemio-open-pid999991-dead", isDirectory: true)
        let deadVerifiedLeaf = deadDir.appendingPathComponent(oldDigest, isDirectory: true)
        try FileManager.default.createDirectory(at: deadVerifiedLeaf, withIntermediateDirectories: true)
        let deadFile = deadVerifiedLeaf.appendingPathComponent("file.pdf")
        try oldContent.write(to: deadFile)
        _ = Darwin.chmod(deadFile.path, 0o444)
        _ = Darwin.chmod(deadVerifiedLeaf.path, 0o555)

        // 2. Dead-PID directory with exact `545ace7` format: writable 0o755 dir named with a 64-hex
        // URI/filename hash (different from content digest!) containing `.alkemio-sha256` + 0o444 file.
        let deadSidecarDir = pidSweepBase.appendingPathComponent("alkemio-open-pid999993-sidecar", isDirectory: true)
        let cleanUriHash = SHA256.hash(data: Data("mxc://alkem.io/clean|clean.pdf".utf8)).map { String(format: "%02x", $0) }.joined()
        let cleanSidecarLeaf = deadSidecarDir.appendingPathComponent(cleanUriHash, isDirectory: true)
        try FileManager.default.createDirectory(at: cleanSidecarLeaf, withIntermediateDirectories: true)
        let cleanSidecarFile = cleanSidecarLeaf.appendingPathComponent("clean.pdf")
        try oldContent.write(to: cleanSidecarFile)
        try oldDigest.write(to: cleanSidecarLeaf.appendingPathComponent(".alkemio-sha256"), atomically: true, encoding: .utf8)
        _ = Darwin.chmod(cleanSidecarFile.path, 0o444)
        _ = Darwin.chmod(cleanSidecarLeaf.path, 0o755)

        let dirtyUriHash = SHA256.hash(data: Data("mxc://alkem.io/dirty|dirty.pdf".utf8)).map { String(format: "%02x", $0) }.joined()
        let dirtySidecarLeaf = deadSidecarDir.appendingPathComponent(dirtyUriHash, isDirectory: true)
        try FileManager.default.createDirectory(at: dirtySidecarLeaf, withIntermediateDirectories: true)
        let dirtySidecarFile = dirtySidecarLeaf.appendingPathComponent("dirty.pdf")
        try Data("edited-sidecar-bytes".utf8).write(to: dirtySidecarFile)
        try oldDigest.write(to: dirtySidecarLeaf.appendingPathComponent(".alkemio-sha256"), atomically: true, encoding: .utf8)
        _ = Darwin.chmod(dirtySidecarFile.path, 0o444)
        _ = Darwin.chmod(dirtySidecarLeaf.path, 0o755)

        // 3. Round 46 #2: Interrupted `.reclaim-<UUID>__<origName>` directories are resumed on sweep:
        //    - unmodified reclaimed dir is deleted cleanly
        //    - edited reclaimed dir is atomically restored to `<origName>`!
        let deadResumeDir = pidSweepBase.appendingPathComponent("alkemio-open-pid999994-resume", isDirectory: true)
        let reclaimCleanDir = deadResumeDir.appendingPathComponent(".reclaim-\(UUID().uuidString)__\(oldDigest)", isDirectory: true)
        try FileManager.default.createDirectory(at: reclaimCleanDir, withIntermediateDirectories: true)
        let reclaimCleanFile = reclaimCleanDir.appendingPathComponent("clean.pdf")
        try oldContent.write(to: reclaimCleanFile)
        _ = Darwin.chmod(reclaimCleanFile.path, 0o444)
        _ = Darwin.chmod(reclaimCleanDir.path, 0o555)

        let editedOrigName = "\(oldDigest)-edited-resume"
        let reclaimEditedDir = deadResumeDir.appendingPathComponent(".reclaim-\(UUID().uuidString)__\(editedOrigName)", isDirectory: true)
        try FileManager.default.createDirectory(at: reclaimEditedDir, withIntermediateDirectories: true)
        let reclaimEditedFile = reclaimEditedDir.appendingPathComponent("edited.pdf")
        try Data("resumed-user-edit".utf8).write(to: reclaimEditedFile)
        _ = Darwin.chmod(reclaimEditedFile.path, 0o644)
        _ = Darwin.chmod(reclaimEditedDir.path, 0o700)

        // Round 47 #3a: Occupied `.reclaim-*` holding an edited file must recover to a visible
        // non-hidden sibling `<origName>-recovered-<shortUUID>` instead of staying hidden.
        let occupiedOrigName = "\(oldDigest)-occupied"
        let occupiedExistingDir = deadResumeDir.appendingPathComponent(occupiedOrigName, isDirectory: true)
        try FileManager.default.createDirectory(at: occupiedExistingDir, withIntermediateDirectories: true)
        try Data("occupying-edit".utf8).write(to: occupiedExistingDir.appendingPathComponent("existing.pdf"))
        let reclaimOccupiedDir = deadResumeDir.appendingPathComponent(".reclaim-\(UUID().uuidString)__\(occupiedOrigName)", isDirectory: true)
        try FileManager.default.createDirectory(at: reclaimOccupiedDir, withIntermediateDirectories: true)
        try Data("occupied-recovered-edit".utf8).write(to: reclaimOccupiedDir.appendingPathComponent("recovered.pdf"))

        // Round 47 #3b: Dead-process leftover `.stage-*` partial staging directory MUST be swept.
        let deadPartialStageDir = deadResumeDir.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: deadPartialStageDir, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: deadPartialStageDir.appendingPathComponent("partial.tmp"))

        // Round 49 #4: Simulated crash leaving a two-phase `.delete-<UUID>__<64-hex>` dir (already
        // `0o700`) MUST be cleanly deleted ONLY when its contents verify against `<64-hex>`, while
        // an arbitrary bogus `.delete-unrelated` dir with unverified contents is preserved!
        let deadInterruptedDeleteDir = deadResumeDir.appendingPathComponent(".delete-\(UUID().uuidString)__\(oldDigest)", isDirectory: true)
        try FileManager.default.createDirectory(at: deadInterruptedDeleteDir, withIntermediateDirectories: true)
        try oldContent.write(to: deadInterruptedDeleteDir.appendingPathComponent("gone.pdf"))
        _ = Darwin.chmod(deadInterruptedDeleteDir.path, 0o700)

        let bogusDeleteDir = deadResumeDir.appendingPathComponent(".delete-unrelated", isDirectory: true)
        try FileManager.default.createDirectory(at: bogusDeleteDir, withIntermediateDirectories: true)
        let bogusDeleteFile = bogusDeleteDir.appendingPathComponent("keep-me.txt")
        try Data("unverified-bogus-delete-file".utf8).write(to: bogusDeleteFile)

        // Round 48 #3: Symlinks (`alkemio-open-pid999999-link` and `.stage-link`) pointing to an
        // external read-only `0o555` directory MUST NOT alter the target's permissions or contents.
        let externalRODir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r48-ext-ro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: externalRODir, withIntermediateDirectories: true)
        defer { forceRemoveTree(externalRODir) }
        let externalROFile = externalRODir.appendingPathComponent("keep.txt")
        try Data("external-secret".utf8).write(to: externalROFile)
        _ = Darwin.chmod(externalROFile.path, 0o444)
        _ = Darwin.chmod(externalRODir.path, 0o555)
        try FileManager.default.createSymbolicLink(
            at: pidSweepBase.appendingPathComponent("alkemio-open-pid999999-link"),
            withDestinationURL: externalRODir
        )
        try FileManager.default.createSymbolicLink(
            at: deadResumeDir.appendingPathComponent(".stage-link"),
            withDestinationURL: externalRODir
        )

        // 4. Dead-PID directory with invalid (non-64-hex, no sidecar) subdir -> MUST be preserved fail-closed.
        let deadUnverifiedDir = pidSweepBase.appendingPathComponent("alkemio-open-pid999992-unverified", isDirectory: true)
        let invalidLeaf = deadUnverifiedDir.appendingPathComponent("not-a-sha256", isDirectory: true)
        try FileManager.default.createDirectory(at: invalidLeaf, withIntermediateDirectories: true)
        let unverifiedFile = invalidLeaf.appendingPathComponent("precious.pdf")
        try oldContent.write(to: unverifiedFile)
        _ = Darwin.chmod(unverifiedFile.path, 0o444)
        _ = Darwin.chmod(invalidLeaf.path, 0o555)

        // 4. Live-PID dir and non-PID dir -> MUST NEVER be touched by orphan sweep.
        let liveDir = pidSweepBase.appendingPathComponent("alkemio-open-pid\(livePid)-live", isDirectory: true)
        let nonPidUuidDir = pidSweepBase.appendingPathComponent("alkemio-open-\(UUID().uuidString)", isDirectory: true)
        for dir in [liveDir, nonPidUuidDir] {
            let leaf = dir.appendingPathComponent(oldDigest, isDirectory: true)
            try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
            let f = leaf.appendingPathComponent("file.pdf")
            try oldContent.write(to: f)
            _ = Darwin.chmod(f.path, 0o444)
            _ = Darwin.chmod(leaf.path, 0o555)
        }

        AttachmentFileActions.cleanupOrphanedDeadProcessStagingDirs(
            in: pidSweepBase,
            isProcessAlive: { $0 == livePid }
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: deadDir.path), "Dead-PID dir with verified unmodified file must be swept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cleanSidecarFile.path), "Unmodified writable 64-hex URI-hash 545ace7 sidecar dir must be reclaimed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dirtySidecarFile.path), "Modified 545ace7 sidecar dir must be preserved at original path")
        XCTAssertFalse(FileManager.default.fileExists(atPath: reclaimCleanDir.path), "Interrupted .reclaim-* dir holding unmodified file must be deleted on resume")
        let restoredEditedFile = deadResumeDir.appendingPathComponent(editedOrigName, isDirectory: true).appendingPathComponent("edited.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: restoredEditedFile.path), "Interrupted .reclaim-* dir holding edited file must be restored to <origName>")
        XCTAssertEqual(try Data(contentsOf: restoredEditedFile), Data("resumed-user-edit".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: reclaimOccupiedDir.path), "Occupied .reclaim-* dir must not remain stranded under hidden .reclaim-* name")
        let recoveredSiblings = (try? FileManager.default.contentsOfDirectory(at: deadResumeDir, includingPropertiesForKeys: nil, options: []))?
            .filter { $0.lastPathComponent.hasPrefix("\(occupiedOrigName)-recovered-") } ?? []
        XCTAssertEqual(recoveredSiblings.count, 1, "Occupied .reclaim-* dir must be moved to a visible <origName>-recovered-* sibling")
        if let recoveredDir = recoveredSiblings.first {
            XCTAssertEqual(
                try Data(contentsOf: recoveredDir.appendingPathComponent("recovered.pdf")),
                Data("occupied-recovered-edit".utf8)
            )
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: deadPartialStageDir.path), "Dead-process leftover .stage-* partial staging dir must be swept")
        XCTAssertFalse(FileManager.default.fileExists(atPath: deadInterruptedDeleteDir.path), "Interrupted two-phase .delete-<UUID>__<64-hex> dir with verified content must be cleaned up on next sweep")
        XCTAssertTrue(FileManager.default.fileExists(atPath: bogusDeleteFile.path), "Bogus .delete-unrelated dir without valid UUID+SHA256 must NOT be deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalROFile.path), "External target of symlinked dead-PID / .stage-* entry must NEVER be deleted")
        let extAttrs = try FileManager.default.attributesOfItem(atPath: externalRODir.path)
        XCTAssertEqual((extAttrs[.posixPermissions] as? NSNumber)?.int16Value, Int16(0o555), "External symlink target permissions must NEVER be chmodded")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unverifiedFile.path), "Subdir without valid 64-hex digest or sidecar must be preserved fail-closed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveDir.path), "Live-PID staging dir must be untouched")
        XCTAssertTrue(FileManager.default.fileExists(atPath: nonPidUuidDir.path), "Non-PID staging dir must NEVER be deleted by orphan sweep")
        #endif

        // Round 40 #3: Transient failure of unfiltered non-archived cache read under a narrowed
        // filter must NOT undercount the Dock badge or prune notification snapshots (no duplicate
        // notifications upon recovery).
        let badgeMock = MockAlkemioClient()
        badgeMock.restoreResult = true
        badgeMock.rooms = [
            FfiRoomSummary(
                id: "!grp-unread:alkem.io",
                matrixRoomId: "!grp-unread:alkem.io",
                kind: .group,
                title: "Unread Group",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 3,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: "Group ping",
                lastMessageTsMs: 5_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
            FfiRoomSummary(
                id: "!dm-read:alkem.io",
                matrixRoomId: "!dm-read:alkem.io",
                kind: .direct,
                title: "Direct Peer",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: "Hi",
                lastMessageTsMs: 4_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]
        var emittedNotifications: [IncomingMessageNotification] = []
        var emittedBadges: [String?] = []
        let badgeStore = MessengerStore(
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            clientFactory: { _, _ in badgeMock }
        )
        badgeStore.onIncomingUnreadNotification = { emittedNotifications.append($0) }
        badgeStore.onUnreadBadgeChanged = { emittedBadges.append($0) }
        await badgeStore.bootstrap()
        XCTAssertEqual(badgeStore.dockBadgeLabel, "3")
        XCTAssertTrue(emittedNotifications.isEmpty, "Initial baseline priming must not fire notifications")

        // Narrow to `.direct` while BOTH unfiltered reads transiently fail: Dock badge must not
        // undercount and recovery must not fire duplicate notifications.
        badgeMock.cachedConversationsUnfilteredNonArchivedError = FfiError.Storage(message: "transient busy")
        badgeMock.cachedConversationsIncludeArchivedError = FfiError.Storage(message: "transient busy")
        badgeStore.selectFilter(.direct)
        XCTAssertEqual(
            badgeStore.dockBadgeLabel,
            "3",
            "Dock badge must not undercount when both unfiltered cache reads fail under .direct filter"
        )

        // Recover unfiltered reads with the exact same unread group: must NOT fire a duplicate notification.
        badgeMock.cachedConversationsUnfilteredNonArchivedError = nil
        badgeMock.cachedConversationsIncludeArchivedError = nil
        badgeStore.selectFilter(.all)
        XCTAssertEqual(badgeStore.dockBadgeLabel, "3")
        XCTAssertTrue(
            emittedNotifications.isEmpty,
            "Recovering from a transient unfiltered cache read failure must NOT fire duplicate notifications for already-seen unread rooms"
        )

        // Round 42 #3: When BOTH unfiltered reads fail and an archive-enabled filtered read
        // returns a newly archived room, that room must be evicted from `allNonArchivedRooms`
        // so it is no longer counted in `dockBadgeLabel`.
        badgeMock.rooms[0].isArchived = true
        badgeStore.showArchivedRooms = true
        badgeMock.cachedConversationsUnfilteredNonArchivedError = FfiError.Storage(message: "transient busy")
        badgeMock.cachedConversationsIncludeArchivedError = FfiError.Storage(message: "transient busy")
        badgeStore.selectFilter(.groups)
        XCTAssertNil(
            badgeStore.dockBadgeLabel,
            "Confirmed archived room returned in archive-enabled filtered read must be evicted from allNonArchivedRooms even when both unfiltered reads fail"
        )
        badgeMock.cachedConversationsUnfilteredNonArchivedError = nil
        badgeMock.cachedConversationsIncludeArchivedError = nil
        badgeStore.showArchivedRooms = false
        badgeMock.rooms[0].isArchived = false
        badgeStore.selectFilter(.all)
        XCTAssertEqual(badgeStore.dockBadgeLabel, "3")

        // Round 41 #3: When `includeArchived: false` fails BUT `includeArchived: true` succeeds
        // with a newly archived room, `allNonArchivedRooms` must be derived from `allJoined` so
        // the Dock badge drops stale unread counts immediately.
        badgeMock.rooms[0].isArchived = true
        badgeMock.cachedConversationsUnfilteredNonArchivedError = FfiError.Storage(message: "transient busy")
        badgeStore.selectFilter(.direct)
        XCTAssertNil(
            badgeStore.dockBadgeLabel,
            "When includeArchived:false fails but includeArchived:true succeeds, allNonArchivedRooms must derive from allJoined and drop newly archived unreads"
        )
        badgeMock.cachedConversationsUnfilteredNonArchivedError = nil

        // Round 43 #1 & #2: Normal quit (`shutdown()`) sweeps unmodified staged files (including
        // dotfiles like `.env` and `.alkemio-sha256` with zero sidecar collision) while preserving
        // any staged file (including edited `.env`) modified in place.
        #if os(macOS)
        defer {
            forceRemoveTree(AttachmentFileActions.stagedOpenRootDirectory(scopeId: badgeStore.stagingScopeId))
        }
        let sidecarNamedURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: ".alkemio-sha256",
            mimeType: "text/plain",
            contentKey: "mxc://alkem.io/literal-sidecar-name",
            scopeId: badgeStore.stagingScopeId
        )
        XCTAssertEqual(
            try Data(contentsOf: sidecarNamedURL),
            Data("PDF-TEST-CONTENT".utf8),
            "Attachment literally named .alkemio-sha256 must stage with original bytes intact"
        )
        // Round 46 #1: A single-file attachment literally named `.alkemio-sha256` edited to
        // contain a valid 64-hex string must be preserved untouched across shutdown().
        let editedSidecarSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r46-sidecar-src-\(UUID().uuidString)")
        try Data("initial-sidecar-attachment".utf8).write(to: editedSidecarSource)
        defer { try? FileManager.default.removeItem(at: editedSidecarSource) }
        let editedSidecarNamedURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: editedSidecarSource,
            filename: ".alkemio-sha256",
            mimeType: "text/plain",
            contentKey: "mxc://alkem.io/literal-sidecar-edited",
            scopeId: badgeStore.stagingScopeId
        )
        let fake64HexEdit = String(repeating: "a", count: 64)
        _ = Darwin.chmod(editedSidecarNamedURL.deletingLastPathComponent().path, 0o700)
        _ = Darwin.chmod(editedSidecarNamedURL.path, 0o644)
        try Data(fake64HexEdit.utf8).write(to: editedSidecarNamedURL)
        let dotEnvSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r43-env-\(UUID().uuidString)")
        try Data("API_KEY=initial\n".utf8).write(to: dotEnvSource)
        defer { try? FileManager.default.removeItem(at: dotEnvSource) }
        let editedDotEnvURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: dotEnvSource,
            filename: ".env",
            mimeType: "text/plain",
            contentKey: "mxc://alkem.io/dotenv-edited",
            scopeId: badgeStore.stagingScopeId
        )
        _ = Darwin.chmod(editedDotEnvURL.deletingLastPathComponent().path, 0o700)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: editedDotEnvURL.path)
        try Data("API_KEY=user-edited\n".utf8).write(to: editedDotEnvURL)

        let unmodifiedDotEnvSource = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r43-env-clean-\(UUID().uuidString)")
        try Data("API_KEY=clean-unmodified\n".utf8).write(to: unmodifiedDotEnvSource)
        defer { try? FileManager.default.removeItem(at: unmodifiedDotEnvSource) }
        let unmodifiedDotEnvURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: unmodifiedDotEnvSource,
            filename: ".env",
            mimeType: "text/plain",
            contentKey: "mxc://alkem.io/dotenv-clean",
            scopeId: badgeStore.stagingScopeId
        )

        let quitUnmodifiedURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "QuitCleanup.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/quit-cleanup",
            scopeId: badgeStore.stagingScopeId
        )
        let quitEditedURL = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: sampleSource,
            filename: "QuitEdited.pdf",
            mimeType: "application/pdf",
            contentKey: "mxc://alkem.io/quit-edited",
            scopeId: badgeStore.stagingScopeId
        )
        _ = Darwin.chmod(quitEditedURL.deletingLastPathComponent().path, 0o700)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: Int16(0o644))], ofItemAtPath: quitEditedURL.path)
        try Data("USER-EXTERNAL-EDIT".utf8).write(to: quitEditedURL)
        try await badgeStore.shutdown()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: sidecarNamedURL.path),
            "Unmodified .alkemio-sha256 attachment must be cleaned up on shutdown"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: editedSidecarNamedURL.path),
            "Edited single-file .alkemio-sha256 attachment containing 64-hex string must be preserved across shutdown"
        )
        XCTAssertEqual(try Data(contentsOf: editedSidecarNamedURL), Data(fake64HexEdit.utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: unmodifiedDotEnvURL.path),
            "Unmodified .env dotfile must be cleaned up on shutdown"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: editedDotEnvURL.path),
            "Externally edited .env dotfile must be preserved across shutdown"
        )
        XCTAssertEqual(try Data(contentsOf: editedDotEnvURL), Data("API_KEY=user-edited\n".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: quitUnmodifiedURL.path),
            "Graceful shutdown() must sweep unmodified staged open files"
        )
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: quitEditedURL.path),
            "Graceful shutdown() must preserve externally edited staged files"
        )
        XCTAssertEqual(try Data(contentsOf: quitEditedURL), Data("USER-EXTERNAL-EDIT".utf8))
        #endif

        // Failed logout preserves the saved room (teardown did not commit).
        restoreMock.logoutError = FfiError.Storage(message: "keychain locked")
        await restoreStore.signOut()
        XCTAssertEqual(
            persistedSelections.last?.0,
            "!room-1:alkem.io",
            "Failed logout must NOT clear the persisted last selected room"
        )
        restoreMock.logoutError = nil

        // Switching rooms while logout is suspended is still cleared when teardown commits,
        // and `stagingScopeId` rotates so a delayed sweep of the old scope never touches the next session.
        let priorScopeId = restoreStore.stagingScopeId
        let logoutGate = AsyncGate()
        restoreMock.logoutGate = logoutGate
        let signOutTask = Task { await restoreStore.signOut() }
        await logoutGate.waitUntilEntered()
        restoreStore.selectRoom("!room-2:alkem.io")
        XCTAssertEqual(persistedSelections.last?.0, "!room-2:alkem.io")
        await logoutGate.release()
        await signOutTask.value
        XCTAssertNil(
            persistedSelections.last?.0,
            "Committed sign-out teardown must clear any room persisted before or during suspended logout"
        )
        XCTAssertNotEqual(
            restoreStore.stagingScopeId,
            priorScopeId,
            "Local session teardown must rotate stagingScopeId for the next session"
        )

        // Round 48 #5: Sign-out teardown sweep completes STRICTLY BEFORE `stageOpenableCopyAsync`
        // writes into `retiredScopeId`, proving `resolveAndStageCopy`'s own post-staging cleanup
        // empties `retiredScopeId` (not signOut's earlier sweep!).
        let lateStageMock = MockAlkemioClient()
        lateStageMock.restoreResult = true
        let lateSrc = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-r48-late-\(UUID().uuidString).pdf")
        try Data("LATE-STAGE-PAYLOAD".utf8).write(to: lateSrc)
        defer { try? FileManager.default.removeItem(at: lateSrc) }
        lateStageMock.mediaFilePathToReturn = lateSrc.path
        let lateStore = MessengerStore(
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            clientFactory: { _, _ in lateStageMock }
        )
        await lateStore.bootstrap()
        let retiredScopeId = lateStore.stagingScopeId
        let retiredRoot = AttachmentFileActions.stagedOpenRootDirectory(scopeId: retiredScopeId)
        var stagedPublishedAfterTeardown = false
        let lateStagedResult = try await AttachmentFileActions.resolveAndStageCopy(
            mxcUri: "mxc://alkem.io/late-stage",
            filename: "Late.pdf",
            mimeType: "application/pdf",
            store: lateStore,
            reuseByContentKey: true,
            beforeStageHook: {
                // Sign out AND await sign-out's OWN teardown sweep task to finish FIRST!
                await lateStore.signOut()
                await lateStore.lastTeardownStagingCleanupTask?.value
            },
            afterStageHook: {
                // Now verify `stageOpenableCopyAsync` actually published AFTER teardown finished.
                stagedPublishedAfterTeardown = FileManager.default.fileExists(atPath: retiredRoot.path)
            }
        )
        XCTAssertTrue(stagedPublishedAfterTeardown, "Staging must have published into retiredScopeId strictly after signOut teardown finished")
        XCTAssertNil(lateStagedResult, "Post-sign-out resolveAndStageCopy must return nil")
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: retiredRoot.path),
            "resolveAndStageCopy's post-staging cleanup must empty retiredScopeId even when staging published after teardown's sweep"
        )

        // Cross-homeserver isolation: if startup restore fails on Server A and the user signs in
        // to Server B, a same-UUID room on Server B must NOT be auto-opened or persisted.
        let crossServerMock = MockAlkemioClient()
        crossServerMock.restoreResult = false
        crossServerMock.rooms = [
            FfiRoomSummary(
                id: "!same-uuid:server",
                matrixRoomId: "!same-uuid:server",
                kind: .group,
                title: "Server B Room",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: 1_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]
        var crossServerPersisted: [(String?, String)] = []
        let crossServerStore = MessengerStore(
            connectionConfig: AppConnectionConfig(
                homeserverURL: "https://server-a.example",
                serverName: "server-a.example",
                oauthClientID: "alkemio-apple",
                oauthRedirectURI: "io.alkem.messenger:/callback"
            ),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: MockOAuthAuthorizer(),
            initialSelectedRoomId: "!same-uuid:server",
            clientFactory: { _, _ in crossServerMock }
        )
        crossServerStore.onSelectedRoomChanged = { roomId, homeserver in
            crossServerPersisted.append((roomId, homeserver))
        }
        await crossServerStore.bootstrap()
        XCTAssertEqual(crossServerStore.sessionState, .signedOut)
        await crossServerStore.signIn(
            with: AppConnectionConfig(
                homeserverURL: "https://server-b.example",
                serverName: "server-b.example",
                oauthClientID: "alkemio-apple",
                oauthRedirectURI: "io.alkem.messenger:/callback"
            )
        )
        XCTAssertEqual(crossServerStore.sessionState, .signedIn)
        XCTAssertNil(
            crossServerStore.selectedRoomId,
            "Pending initial room from Server A must NOT auto-open a same-UUID room after signing into Server B"
        )
        XCTAssertTrue(
            crossServerPersisted.isEmpty,
            "Signing into Server B must NOT overwrite Server B's saved room with Server A's pending room"
        )

        // Canceled sign-in rollback: if startup restore fails on Server A, sign-in to Server B is
        // canceled (rolling connectionConfig back to Server A), and the user then signs into
        // Server A, Server A's pending initial room must still be restored.
        let rollbackMock = MockAlkemioClient()
        rollbackMock.restoreResult = false
        rollbackMock.rooms = [
            FfiRoomSummary(
                id: "!room-a:server-a",
                matrixRoomId: "!room-a:server-a",
                kind: .group,
                title: "Server A Room",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: 1_000,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            ),
        ]
        let rollbackAuthorizer = MockOAuthAuthorizer()
        let serverAConfig = AppConnectionConfig(
            homeserverURL: "https://server-a.example",
            serverName: "server-a.example",
            oauthClientID: "alkemio-apple",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        let serverBConfig = AppConnectionConfig(
            homeserverURL: "https://server-b.example",
            serverName: "server-b.example",
            oauthClientID: "alkemio-apple",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        let rollbackStore = MessengerStore(
            connectionConfig: serverAConfig,
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: rollbackAuthorizer,
            initialSelectedRoomId: "!room-a:server-a",
            clientFactory: { _, _ in rollbackMock }
        )
        await rollbackStore.bootstrap()
        XCTAssertEqual(rollbackStore.sessionState, .signedOut)
        rollbackAuthorizer.result = .failure(OAuthAuthorizerError.cancelled)
        await rollbackStore.signIn(with: serverBConfig)
        XCTAssertEqual(rollbackStore.sessionState, .signedOut)
        XCTAssertEqual(rollbackStore.connectionConfig.homeserverURL, serverAConfig.homeserverURL)
        rollbackAuthorizer.result = .success(OAuthCallbackPayload(code: "code-a", state: "state-12345678"))
        await rollbackStore.signIn(with: serverAConfig)
        XCTAssertEqual(rollbackStore.sessionState, .signedIn)
        XCTAssertEqual(
            rollbackStore.selectedRoomId,
            "!room-a:server-a",
            "Canceling sign-in to Server B and rolling back to Server A must preserve Server A's pending initial room restore"
        )

        // Round 27 #1: Unquoted `"https://example.com/?q=o';https://other.example/path"` must
        // reject stale `.preservedLink("https://example.com/?q=o'")` on submit.
        let unquotedSemiQueryUrl = "https://example.com/?q=o'"
        let unquotedSemiQueryExtract = MentionParser.extractMentions(
            in: "https://example.com/?q=o';https://other.example/path",
            members: [],
            selections: [
                SelectedMention(target: .preservedLink(url: unquotedSemiQueryUrl), token: unquotedSemiQueryUrl, location: 0)
            ],
            allowRoomMention: false
        )
        XCTAssertTrue(
            unquotedSemiQueryExtract.preservedLinks.isEmpty,
            "Unquoted https://example.com/?q=o';https://other.example/path must reject stale preservedLink on submit"
        )

        // Round 8 #1b: Same actor `alex2` with TWO `"@Alex"` links (`mentionedUserIds = [alex2Id]`):
        // - Unrelated edit keeps `userIds = [alex2Id]` and both `mentionSpans`.
        // - Deleting one `"@Alex"` drops `userIds = []` / `mentionSpans = []` and keeps the
        //   surviving `"@Alex"` in `preservedLinks` (blocking hand-typed fallback).
        let sameActorTwoAtLinks = FfiTimelineItem(
            id: "evt-edit-same-actor-two-at",
            matrixEventId: "$evt-edit-same-actor-two-at",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_691,
            bodyPlain: "See @Alex and ask @Alex",
            bodyHtml: "See <a href=\"\(profileURL)\">@Alex</a> and ask <a href=\"\(profileURL)\">@Alex</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "See "),
                    .link(label: "@Alex", url: profileURL),
                    .text(text: " and ask "),
                    .link(label: "@Alex", url: profileURL),
                ])
            ],
            mentionedUserIds: [alex2Id],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let twoAtSels = MentionParser.reconstructSelections(from: sameActorTwoAtLinks)
        let twoAtUnrelated = MentionParser.extractMentions(
            in: "See @Alex and ask @Alex!",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                twoAtSels,
                from: "See @Alex and ask @Alex",
                to: "See @Alex and ask @Alex!",
                edit: TextEditRange(replacedRange: 23..<23, replacementLength: 1)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(twoAtUnrelated.userIds, [alex2Id])
        XCTAssertEqual(
            twoAtUnrelated.mentionSpans,
            [
                FfiMentionSpan(startUtf8: 4, endUtf8: 9, actorUuid: alex2Id),
                FfiMentionSpan(startUtf8: 18, endUtf8: 23, actorUuid: alex2Id),
            ]
        )
        XCTAssertTrue(twoAtUnrelated.preservedLinks.isEmpty)

        let twoAtDeletedSecond = MentionParser.extractMentions(
            in: "See @Alex and ask ",
            members: [alex2],
            selections: MentionParser.reconcileSelections(
                twoAtSels,
                from: "See @Alex and ask @Alex",
                to: "See @Alex and ask ",
                edit: TextEditRange(replacedRange: 18..<23, replacementLength: 0)
            ),
            allowRoomMention: false
        )
        XCTAssertTrue(twoAtDeletedSecond.userIds.isEmpty)
        XCTAssertTrue(twoAtDeletedSecond.mentionSpans.isEmpty)
        XCTAssertEqual(
            twoAtDeletedSecond.preservedLinks,
            [FfiLinkSpan(startUtf8: 4, endUtf8: 9, url: profileURL)],
            "Deleting one of two @Alex links must drop the mention and keep the surviving link in preservedLinks"
        )

        // Round 8 #3: `mailto:` link where label == url must NOT be treated as a bare auto-linked
        // HTTP URL, so unrelated edits preserve its anchor in `preservedLinks`.
        let mailtoItem = FfiTimelineItem(
            id: "evt-edit-mailto",
            matrixEventId: "$evt-edit-mailto",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 1_692,
            bodyPlain: "Email mailto:alice@example.com",
            bodyHtml: "Email <a href=\"mailto:alice@example.com\">mailto:alice@example.com</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Email "),
                    .link(label: "mailto:alice@example.com", url: "mailto:alice@example.com"),
                ])
            ],
            mentionedUserIds: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let mailtoSels = MentionParser.reconstructSelections(from: mailtoItem)
        let mailtoExtract = MentionParser.extractMentions(
            in: "Email mailto:alice@example.com soon",
            members: [],
            selections: MentionParser.reconcileSelections(
                mailtoSels,
                from: "Email mailto:alice@example.com",
                to: "Email mailto:alice@example.com soon",
                edit: TextEditRange(replacedRange: 30..<30, replacementLength: 5)
            ),
            allowRoomMention: false
        )
        XCTAssertEqual(
            mailtoExtract.preservedLinks,
            [FfiLinkSpan(startUtf8: 6, endUtf8: 30, url: "mailto:alice@example.com")],
            "mailto: link with label == url must be preserved across unrelated edits"
        )

        #if os(macOS)
        // Round 2 Finding #3: Download failure during Save As must throw AttachmentSaveError.downloadFailed
        // instead of silently returning false like a user-canceled NSSavePanel.
        mockClient.fetchMediaError = FfiError.Internal(message: "network down")
        do {
            _ = try await AttachmentFileActions.saveAttachmentWithPanel(
                mxcUri: "mxc://alkem.io/missing-file",
                filename: "slides.pptx",
                mimeType: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                store: store
            )
            XCTFail("Expected AttachmentSaveError.downloadFailed when media download fails")
        } catch AttachmentSaveError.downloadFailed {
            // Expected
        }
        mockClient.fetchMediaError = nil
        #endif

        // 4. Matrix mention links (`https://matrix.to/#/@...`) must be excluded from URL link
        // previews and external-browser link menus so real links later in the message still unfurl.
        let mentionWithLink = FfiTimelineItem(
            id: "evt-mention-link",
            matrixEventId: "$evt-mention-link",
            roomId: roomId,
            senderId: "user-self",
            senderName: "Self",
            timestampMs: 2_000,
            bodyPlain: "Hey @Polina Boneva check https://alkem.io",
            bodyHtml: "<a href=\"https://matrix.to/#/@512a4d1b-0000-4000-8000-000000000001:alkem.io\">@Polina Boneva</a> check <a href=\"https://alkem.io\">https://alkem.io</a>",
            richBlocks: [
                .paragraph(spans: [
                    .text(text: "Hey "),
                    .link(
                        label: "@Polina Boneva",
                        url: "https://matrix.to/#/@512a4d1b-0000-4000-8000-000000000001:alkem.io"
                    ),
                    .text(text: " check "),
                    .link(label: "https://alkem.io", url: "https://alkem.io"),
                ])
            ],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        XCTAssertEqual(
            mentionWithLink.firstPreviewableURL,
            "https://alkem.io",
            "Matrix mention links must not be treated as previewable HTTP URLs or eclipse real links"
        )
        XCTAssertEqual(mentionWithLink.extractedHttpURLs, ["https://alkem.io"])

        await store.signOut()
    }

    func testClaritySlice1UserFacingErrorsOpenOrCreateDirectMimeLabelsCallTilesAndTeardown() async {
        // 1. Every single FfiError variant maps to plain human copy with zero protocol jargon.
        let allFfiErrors: [FfiError] = [
            .InvalidArgument(message: "bad homeserver url"),
            .Unauthenticated(message: "OAuth token expired"),
            .SecondFactorRequired,
            .Forbidden(message: "M_FORBIDDEN"),
            .NotFound(message: "room not found on homeserver"),
            .Network(message: "Matrix sync HTTP 503"),
            .Unavailable(message: "LiveKit SFU 404"),
            .Storage(message: "sqlite busy"),
            .RateLimited(retryAfterMs: 4500),
            .Internal(message: "unexpected panic in Matrix worker"),
        ]
        let forbiddenTokens = ["ffierror", "matrix", "homeserver", "oauth", "m_forbidden", "sqlite", "503", "404"]
        for err in allFfiErrors {
            let rendered = UserFacingError.message(for: err)
            XCTAssertFalse(rendered.isEmpty, "Mapped error must never be empty")
            let lowered = rendered.lowercased()
            for token in forbiddenTokens {
                XCTAssertFalse(
                    lowered.contains(token),
                    "User-facing error '\(rendered)' must not contain protocol jargon '\(token)'"
                )
            }
        }
        XCTAssertTrue(
            UserFacingError.message(for: FfiError.RateLimited(retryAfterMs: 4500)).contains("4 seconds"),
            "RateLimited should display retryAfterMs in human seconds"
        )
        XCTAssertEqual(
            UserFacingError.message(for: OAuthAuthorizerError.cancelled),
            "Sign-in was canceled."
        )

        // 2. Friendly MIME labels never expose raw MIME strings containing '/'.
        let mimeCases: [(String?, Bool, String)] = [
            ("audio/ogg", true, "Voice message"),
            ("audio/mpeg", false, "Audio"),
            ("application/pdf", false, "PDF"),
            ("application/vnd.openxmlformats-officedocument.presentationml.presentation", false, "Presentation"),
            ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", false, "Spreadsheet"),
            ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", false, "Document"),
            ("image/png", false, "Image"),
            ("video/mp4", false, "Video"),
            ("application/octet-stream", false, "File"),
            (nil, false, "File"),
        ]
        for (mime, isVoice, expected) in mimeCases {
            let label = UserFacingError.friendlyMimeLabel(mimeType: mime, isVoiceNote: isVoice)
            XCTAssertEqual(label, expected)
            XCTAssertFalse(label.contains("/"), "Friendly MIME label must never contain '/'")
        }

        // 3. Call participant label & initials helpers prevent '(You) (You)' and fix two-word initials.
        XCTAssertEqual(UserFacingError.callParticipantLabel(name: "Alex Mercer", isLocal: true), "You")
        XCTAssertEqual(UserFacingError.callParticipantLabel(name: "Alex Mercer (You)", isLocal: true), "You")
        XCTAssertEqual(UserFacingError.callParticipantLabel(name: "Alex Mercer (You)", isLocal: false), "Alex Mercer")
        XCTAssertEqual(UserFacingError.callParticipantLabel(name: "   ", isLocal: false), "Unknown person")
        XCTAssertEqual(UserFacingError.participantInitials(for: "Alex Mercer"), "AM")
        XCTAssertEqual(UserFacingError.participantInitials(for: "Alex Mercer (You)"), "AM")
        XCTAssertEqual(UserFacingError.participantInitials(for: "Polina"), "P")

        // 4. ChatFilterTab uses plain "People" label instead of "DM".
        XCTAssertEqual(ChatFilterTab.direct.title, "People")

        // 5. Idempotent startDirectMessage uses openOrCreateDirect, returns Bool, and signOut clears errorBanner.
        let mock = MockAlkemioClient()
        var persistedShowArchived: Bool?
        let store = MessengerStore(
            dataDir: "/tmp/alkemio-slice1-test",
            showArchivedRooms: false,
            clientFactory: { _, _ in mock }
        )
        store.onShowArchivedRoomsChanged = { persistedShowArchived = $0 }
        await store.bootstrap()

        store.setShowArchivedRooms(true)
        XCTAssertTrue(store.showArchivedRooms)
        XCTAssertEqual(persistedShowArchived, true)

        mock.openOrCreateDirectError = FfiError.Unavailable(message: "backend 503")
        let failed = await store.startDirectMessage(with: "peer-uuid-1")
        XCTAssertFalse(failed, "startDirectMessage must return false on failure so sheet stays open")
        XCTAssertEqual(mock.openedOrCreatedDirects, ["peer-uuid-1"])
        XCTAssertEqual(
            store.errorBanner,
            "Alkemio is temporarily unavailable. Try again in a moment.",
            "Failure must surface friendly errorBanner without raw FfiError details"
        )

        mock.openOrCreateDirectError = nil
        let succeeded = await store.startDirectMessage(with: "peer-uuid-2")
        XCTAssertTrue(succeeded, "startDirectMessage must return true on success")
        XCTAssertEqual(mock.openedOrCreatedDirects, ["peer-uuid-1", "peer-uuid-2"])
        XCTAssertEqual(store.selectedRoomId, "dm-peer-uuid-2")

        // Error banner must clear cleanly on sign-out / local session teardown.
        store.errorBanner = "Stale error from previous session"
        await store.signOut()
        XCTAssertNil(store.errorBanner, "performLocalSessionTeardown must clear errorBanner")
    }

    func testClaritySlice1Round2CancelSignInDirectFenceRichCaptionAndPreservedConfig() async {
        // #1 & #2: Real sign-in cancel tears down active OAuth session, retires any switched
        // candidate engine & restores previous server config, ignores late callbacks, stays
        // non-cancellable during completeLogin, and allows an immediate retry to succeed.
        @MainActor
        final class ControlledOAuthAuthorizer: OAuthAuthorizer {
            var authorizeCalls = 0
            var cancelCalls = 0
            var autoResumeOnCancel = true
            var pendingContinuation: CheckedContinuation<OAuthCallbackPayload, Error>?
            var immediatePayload: OAuthCallbackPayload?
            private var authorizeStartedWaiter: CheckedContinuation<Bool, Never>?
            private var authorizeStartedCount = 0
            private var exitedEarly = false

            func resetEarlyExit() {
                exitedEarly = false
            }

            func signalTaskExited() {
                exitedEarly = true
                authorizeStartedWaiter?.resume(returning: false)
                authorizeStartedWaiter = nil
            }

            func waitForAuthorizeStart(expectedCall: Int) async -> Bool {
                if authorizeStartedCount >= expectedCall { return true }
                if exitedEarly { return false }
                return await withCheckedContinuation { cont in
                    authorizeStartedWaiter = cont
                }
            }

            func authorize(
                authorizeURL: URL,
                expectedRedirectURI: URL,
                expectedState: String
            ) async throws -> OAuthCallbackPayload {
                authorizeCalls += 1
                if let immediatePayload {
                    authorizeStartedCount += 1
                    authorizeStartedWaiter?.resume(returning: true)
                    authorizeStartedWaiter = nil
                    return OAuthCallbackPayload(code: immediatePayload.code, state: expectedState)
                }
                return try await withCheckedThrowingContinuation { cont in
                    pendingContinuation = cont
                    authorizeStartedCount += 1
                    authorizeStartedWaiter?.resume(returning: true)
                    authorizeStartedWaiter = nil
                }
            }

            func cancelActiveSession() {
                cancelCalls += 1
                if autoResumeOnCancel, let cont = pendingContinuation {
                    pendingContinuation = nil
                    cont.resume(throwing: OAuthAuthorizerError.cancelled)
                }
            }
        }

        let initialConfig = AppConnectionConfig(
            homeserverURL: "https://alkem.io",
            graphqlURL: "https://alkem.io/graphql",
            serverName: "alkem.io"
        )
        let switchedConfig = AppConnectionConfig(
            homeserverURL: "https://dev.alkem.io",
            graphqlURL: "https://dev.alkem.io/graphql",
            serverName: "dev.alkem.io"
        )

        var createdClients: [(config: FfiEngineConfig, client: MockAlkemioClient)] = []
        let authorizer = ControlledOAuthAuthorizer()
        let authStore = MessengerStore(
            connectionConfig: initialConfig,
            dataDir: "/tmp/alkemio-slice1-r2-auth",
            oauthAuthorizer: authorizer,
            clientFactory: { config, _ in
                let mock = MockAlkemioClient()
                mock.restoreResult = false
                createdClients.append((config, mock))
                return mock
            }
        )
        await authStore.bootstrap()
        XCTAssertEqual(authStore.sessionState, .signedOut)

        // Switch server -> start sign-in -> cancel while waiting on browser:
        // must retire switched candidate client, restore initialConfig, and return to .signedOut.
        authorizer.resetEarlyExit()
        let switchedSignIn = Task {
            defer { authorizer.signalTaskExited() }
            await authStore.signIn(with: switchedConfig)
        }
        let reachedFirstAuth = await authorizer.waitForAuthorizeStart(expectedCall: 1)
        XCTAssertTrue(reachedFirstAuth, "signIn exited before reaching oauthAuthorizer.authorize")
        XCTAssertEqual(authStore.sessionState, .signingIn)
        XCTAssertTrue(authStore.canCancelSignIn)
        XCTAssertEqual(authStore.connectionConfig.homeserverURL, "https://dev.alkem.io")

        authStore.cancelSignIn()
        await switchedSignIn.value
        XCTAssertEqual(authorizer.cancelCalls, 1)
        XCTAssertEqual(authStore.sessionState, .signedOut)
        XCTAssertFalse(authStore.canCancelSignIn)
        XCTAssertEqual(
            authStore.connectionConfig,
            initialConfig,
            "Cancelling sign-in after switching servers must restore previous connectionConfig"
        )
        XCTAssertEqual(
            createdClients.last?.client.didShutdown,
            true,
            "Cancelling sign-in after switching servers must retire the candidate engine"
        )

        // Simulate a late callback arriving even after cancelSignIn() was invoked (non-throwing mock).
        authorizer.autoResumeOnCancel = false
        authorizer.resetEarlyExit()
        let lateCallbackSignIn = Task {
            defer { authorizer.signalTaskExited() }
            await authStore.signIn()
        }
        let reachedSecondAuth = await authorizer.waitForAuthorizeStart(expectedCall: 2)
        XCTAssertTrue(reachedSecondAuth, "signIn exited before reaching second oauthAuthorizer.authorize")
        authStore.cancelSignIn()
        XCTAssertEqual(authorizer.cancelCalls, 2)
        authorizer.pendingContinuation?.resume(returning: OAuthCallbackPayload(code: "late-code", state: "s2"))
        authorizer.pendingContinuation = nil
        await lateCallbackSignIn.value
        XCTAssertEqual(
            createdClients.last?.client.completeLoginCalls,
            0,
            "Late callback after cancelSignIn must never reach completeLogin"
        )
        XCTAssertEqual(authStore.sessionState, .signedOut)

        // Immediate retry must NOT be blocked by stale isAuthenticating, and once browser returns
        // canCancelSignIn becomes false so cancelSignIn() is a no-op during completeLogin.
        authorizer.autoResumeOnCancel = true
        authorizer.immediatePayload = OAuthCallbackPayload(code: "fresh-code", state: "s3")
        await authStore.signIn()
        XCTAssertEqual(authorizer.authorizeCalls, 3)
        XCTAssertEqual(createdClients.last?.client.completeLoginCalls, 1)
        XCTAssertEqual(authStore.sessionState, .signedIn)
        XCTAssertFalse(authStore.canCancelSignIn)
        await authStore.signOut()

        // #2: startDirectMessage is fenced by sessionEpoch on BOTH success and failure paths
        // (synchronized deterministically via CheckedContinuation readiness signal).
        let dmMock = MockAlkemioClient()
        var dmSuccessContinuation: CheckedContinuation<String, Error>?
        var dmSuccessStartedWaiter: CheckedContinuation<Bool, Never>?
        var dmSuccessExitedEarly = false
        dmMock.openOrCreateDirectHook = { _ in
            try await withCheckedThrowingContinuation { cont in
                dmSuccessContinuation = cont
                dmSuccessStartedWaiter?.resume(returning: true)
                dmSuccessStartedWaiter = nil
            }
        }
        let dmStore = MessengerStore(
            dataDir: "/tmp/alkemio-slice1-r2-dm",
            clientFactory: { _, _ in dmMock }
        )
        await dmStore.bootstrap()
        dmStore.showNewChatSheet = true

        let staleSuccessTask = Task {
            defer {
                dmSuccessExitedEarly = true
                dmSuccessStartedWaiter?.resume(returning: false)
                dmSuccessStartedWaiter = nil
            }
            return await dmStore.startDirectMessage(with: "peer-late-ok")
        }
        if dmSuccessContinuation == nil && !dmSuccessExitedEarly {
            let started = await withCheckedContinuation { cont in
                dmSuccessStartedWaiter = cont
            }
            XCTAssertTrue(started, "startDirectMessage exited before reaching openOrCreateDirectHook")
        }
        await dmStore.signOut()
        dmSuccessContinuation?.resume(returning: "dm-peer-late-ok")
        dmSuccessContinuation = nil
        let staleSuccessResult = await staleSuccessTask.value
        XCTAssertFalse(staleSuccessResult, "Late openOrCreateDirect success after signOut must return false")
        XCTAssertNil(dmStore.selectedRoomId, "Late openOrCreateDirect success after signOut must not select room")
        XCTAssertNil(dmStore.errorBanner)

        // Re-bootstrap and test late failure after signOut.
        var dmFailureContinuation: CheckedContinuation<String, Error>?
        var dmFailureStartedWaiter: CheckedContinuation<Bool, Never>?
        var dmFailureExitedEarly = false
        dmMock.openOrCreateDirectHook = { _ in
            try await withCheckedThrowingContinuation { cont in
                dmFailureContinuation = cont
                dmFailureStartedWaiter?.resume(returning: true)
                dmFailureStartedWaiter = nil
            }
        }
        await dmStore.bootstrap()
        let staleFailTask = Task {
            defer {
                dmFailureExitedEarly = true
                dmFailureStartedWaiter?.resume(returning: false)
                dmFailureStartedWaiter = nil
            }
            return await dmStore.startDirectMessage(with: "peer-late-err")
        }
        if dmFailureContinuation == nil && !dmFailureExitedEarly {
            let started = await withCheckedContinuation { cont in
                dmFailureStartedWaiter = cont
            }
            XCTAssertTrue(started, "startDirectMessage exited before reaching failure openOrCreateDirectHook")
        }
        await dmStore.signOut()
        dmFailureContinuation?.resume(throwing: FfiError.Unavailable(message: "late 503"))
        dmFailureContinuation = nil
        let staleFailResult = await staleFailTask.value
        XCTAssertFalse(staleFailResult, "Late openOrCreateDirect failure after signOut must return false")
        XCTAssertNil(dmStore.errorBanner, "Late openOrCreateDirect failure after signOut must not set errorBanner")

        // #5: isRedundantAttachmentFilename matches Rust optional_caption (never hides HTML or mentions).
        func makeMediaItem(
            bodyPlain: String,
            bodyHtml: String? = nil,
            mentionedUserIds: [String] = [],
            mentionsRoom: Bool = false,
            filename: String? = "slides.pdf"
        ) -> FfiTimelineItem {
            FfiTimelineItem(
                id: "ev-1",
                matrixEventId: "$ev-1",
                roomId: "room-1",
                senderId: "actor-1",
                senderName: "Alex",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "A",
                senderAvatarColorIndex: 0,
                timestampMs: 1_700_000_000_000,
                bodyPlain: bodyPlain,
                bodyHtml: bodyHtml,
                richBlocks: [],
                mentionedUserIds: mentionedUserIds,
                mentionsRoom: mentionsRoom,
                mediaMxcUri: "mxc://alkem.io/media1",
                mediaMimeType: "application/pdf",
                mediaFilename: filename,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent
            )
        }
        XCTAssertTrue(
            TimelineView.isRedundantAttachmentFilename(for: makeMediaItem(bodyPlain: "slides.pdf")),
            "Plain filename fallback with no HTML or mentions should be suppressed"
        )
        XCTAssertFalse(
            TimelineView.isRedundantAttachmentFilename(
                for: makeMediaItem(bodyPlain: "slides.pdf", bodyHtml: "<a href=\"https://alkem.io\">slides.pdf</a>")
            ),
            "HTML-formatted caption whose plain text equals filename must NOT be hidden"
        )
        XCTAssertFalse(
            TimelineView.isRedundantAttachmentFilename(
                for: makeMediaItem(bodyPlain: "slides.pdf", mentionedUserIds: ["actor-2"])
            ),
            "Caption with user mention must NOT be hidden"
        )
        XCTAssertFalse(
            TimelineView.isRedundantAttachmentFilename(
                for: makeMediaItem(bodyPlain: "slides.pdf", mentionsRoom: true)
            ),
            "Caption with room mention must NOT be hidden"
        )
        XCTAssertFalse(
            TimelineView.isRedundantAttachmentFilename(for: makeMediaItem(bodyPlain: "Check these slides")),
            "Real caption distinct from filename must NOT be hidden"
        )

        // #6: SignInView.resolveConnectionConfig preserves custom serverName & graphqlURL when unchanged.
        let customExisting = AppConnectionConfig(
            homeserverURL: "https://chat.custom.org",
            graphqlURL: "https://api.custom.org/graphql",
            serverName: "custom.org",
            oauthClientID: "alkemio-messenger",
            oauthRedirectURI: "io.alkem.messenger:/callback"
        )
        let unchanged = SignInView.resolveConnectionConfig(
            selectedServerURL: "https://chat.custom.org/",
            existingConfig: customExisting
        )
        XCTAssertEqual(unchanged, customExisting, "Unchanged server URL must preserve saved serverName and graphqlURL")

        let switched = SignInView.resolveConnectionConfig(
            selectedServerURL: "https://dev.alkem.io",
            existingConfig: customExisting
        )
        XCTAssertEqual(switched.homeserverURL, "https://dev.alkem.io")
        XCTAssertEqual(switched.serverName, "dev.alkem.io")
        XCTAssertEqual(switched.graphqlURL, "https://dev.alkem.io/graphql")
    }

    func testClaritySlice1Round4UncachedRoomDefersMarkReadAndShowsUnreadDividerOnRealSummary() async {
        let mock = MockAlkemioClient()
        let roomId = "room-uncached-unread"
        let msg1 = FfiTimelineItem(
            id: "m1",
            matrixEventId: "$m1",
            roomId: roomId,
            senderId: "peer-1",
            senderName: "Alex Mercer",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 1_000,
            bodyPlain: "Already read",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let msg2 = FfiTimelineItem(
            id: "m2",
            matrixEventId: "$m2",
            roomId: roomId,
            senderId: "peer-1",
            senderName: "Alex Mercer",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 2_000,
            bodyPlain: "First unread",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let msg3 = FfiTimelineItem(
            id: "m3",
            matrixEventId: "$m3",
            roomId: roomId,
            senderId: "peer-1",
            senderName: "Alex Mercer",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 3_000,
            bodyPlain: "Second unread",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        // Room is not yet in `rooms` when opened via startDirectMessage (awaiting Sliding Sync).
        mock.restoreResult = true
        mock.rooms = []
        mock.timelines[roomId] = [msg1, msg2, msg3]
        mock.openOrCreateDirectHook = { _ in roomId }

        var persistedSelections: [String?] = []
        let store = MessengerStore(
            dataDir: "/tmp/alkemio-slice1-r4-uncached",
            clientFactory: { _, _ in mock }
        )
        store.onSelectedRoomChanged = { roomId, _ in
            persistedSelections.append(roomId)
        }
        await store.bootstrap()
        let opened = await store.startDirectMessage(with: "peer-1")
        XCTAssertTrue(opened)

        // While selectedRoom is nil (awaiting Sliding Sync):
        // - pendingOpeningRoomId matches roomId so TimelineView shows "Opening chat…" with Cancel.
        // - onSelectedRoomChanged MUST NOT persist the uncached room ID yet.
        // - markRead MUST be deferred.
        // - fetchRoomHistory MUST NOT be called yet (avoiding dropped pages before membership_gen exists).
        XCTAssertNil(store.selectedRoom)
        XCTAssertEqual(store.selectedRoomId, roomId)
        XCTAssertEqual(store.pendingOpeningRoomId, roomId)
        XCTAssertTrue(persistedSelections.isEmpty, "Uncached pending room must not be persisted as last-selected before summary arrives")
        XCTAssertNil(store.unreadDividerBeforeEventId)
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertTrue(
            mock.markedReadCalls.isEmpty,
            "markCurrentRoomReadIfNeeded must not send markRead before real room summary arrives"
        )
        await Task.yield()
        XCTAssertTrue(
            mock.fetchHistoryCalls.isEmpty,
            "selectRoom for an uncached room must NOT call fetchRoomHistory before Sliding Sync delivers the room"
        )

        // Verify cancelPendingRoomOpen() clears pendingOpeningRoomId & selectedRoomId cleanly
        // without having persisted the cancelled room ID.
        store.cancelPendingRoomOpen()
        XCTAssertNil(store.pendingOpeningRoomId)
        XCTAssertNil(store.selectedRoomId)
        XCTAssertTrue(persistedSelections.isEmpty)

        // Re-open uncached room and deliver the real summary from Sliding Sync with 2 unread messages.
        let reopened = await store.startDirectMessage(with: "peer-1")
        XCTAssertTrue(reopened)
        XCTAssertEqual(store.pendingOpeningRoomId, roomId)

        let realRoom = FfiRoomSummary(
            id: roomId,
            matrixRoomId: "!\(roomId):alkem.io",
            kind: .direct,
            title: "Alex Mercer",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 2,
            highlightCount: 0,
            lastMessagePreview: "Second unread",
            lastMessageTsMs: 3_000,
            typingActorIds: [],
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil,
            fullyReadEventId: "m1",
            fullyReadUpToTsMs: 1_000,
            peerReadEventId: nil,
            peerReadUpToTsMs: nil
        )
        mock.rooms = [realRoom]
        store.handleCoreEvent(.roomsUpdated(rooms: [realRoom]))

        // Wait with a bounded timeout for the deferred fetchRoomHistory task launched on room arrival.
        if mock.fetchHistoryCalls.isEmpty {
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                mock.fetchHistoryStartedWaiter?.resume(returning: false)
                mock.fetchHistoryStartedWaiter = nil
            }
            let started = await withCheckedContinuation { cont in
                mock.fetchHistoryStartedWaiter = cont
            }
            timeoutTask.cancel()
            XCTAssertTrue(started, "Deferred fetchRoomHistory did not start within 2s after real summary arrived")
        }

        XCTAssertEqual(store.selectedRoom?.id, roomId)
        XCTAssertNil(store.pendingOpeningRoomId, "Real summary arrival must clear pendingOpeningRoomId")
        XCTAssertEqual(persistedSelections, [roomId], "Last-selected room must be persisted once real summary arrives")
        XCTAssertEqual(
            mock.fetchHistoryCalls,
            [roomId],
            "fetchRoomHistory must run once the authoritative room summary arrives"
        )
        XCTAssertEqual(
            store.unreadDividerBeforeEventId,
            "m2",
            "Arriving real summary after selecting an uncached room must restore the unread divider before the first unread message"
        )

        // Once the real summary has arrived, markRead works normally.
        await store.markCurrentRoomReadIfNeeded()
        XCTAssertEqual(mock.markedReadCalls.last?.roomId, roomId)
        XCTAssertEqual(mock.markedReadCalls.last?.eventId, "m3")

        // Departing a previously open room clears selectedRoomId AND inspector/thread/composer state.
        store.inspectorMode = .thread(rootMessageId: "m1")
        store.threadComposerText = "Lingering reply"
        store.composerText = "Unsent text"
        mock.rooms = []
        store.handleCoreEvent(.roomsUpdated(rooms: []))
        XCTAssertNil(
            store.selectedRoomId,
            "Departing an open room must clear selectedRoomId so TimelineView returns to Select a chat"
        )
        XCTAssertEqual(store.inspectorMode, .none, "Departing an open room must close the inspector")
        XCTAssertTrue(store.threadItems.isEmpty)
        XCTAssertEqual(store.threadComposerText, "")
        XCTAssertEqual(store.composerText, "")

        // Leave-first departure (leaveRoom) must clear the exact same room-scoped state.
        mock.rooms = [realRoom]
        store.handleCoreEvent(.roomsUpdated(rooms: [realRoom]))
        store.selectRoom(roomId)
        store.inspectorMode = .thread(rootMessageId: "m1")
        store.threadComposerText = "Unsent thread reply"
        store.composerText = "Unsent composer draft"
        await store.leaveRoom(roomId: roomId)
        XCTAssertNil(store.selectedRoomId, "leaveRoom must clear selectedRoomId")
        XCTAssertEqual(store.inspectorMode, .none, "leaveRoom must close the inspector")
        XCTAssertTrue(store.threadItems.isEmpty)
        XCTAssertEqual(store.threadComposerText, "")
        XCTAssertEqual(store.composerText, "")

        // Slow DM open must not hijack a newer createGroup action (newChatActionEpoch fence).
        var slowDmContinuation: CheckedContinuation<String, Error>?
        var slowDmStartedWaiter: CheckedContinuation<Bool, Never>?
        var slowDmExitedEarly = false
        mock.openOrCreateDirectHook = { _ in
            try await withCheckedThrowingContinuation { cont in
                slowDmContinuation = cont
                slowDmStartedWaiter?.resume(returning: true)
                slowDmStartedWaiter = nil
            }
        }
        let slowDmTask = Task {
            defer {
                slowDmExitedEarly = true
                slowDmStartedWaiter?.resume(returning: false)
                slowDmStartedWaiter = nil
            }
            return await store.startDirectMessage(with: "peer-slow")
        }
        if slowDmContinuation == nil && !slowDmExitedEarly {
            let started = await withCheckedContinuation { cont in
                slowDmStartedWaiter = cont
            }
            XCTAssertTrue(started, "Slow DM task exited before reaching openOrCreateDirectHook")
        }
        let createdGroup = await store.createGroup(name: "Design", topic: nil, memberActorIds: ["peer-2"])
        XCTAssertTrue(createdGroup)
        XCTAssertEqual(store.selectedRoomId, "group-Design")

        slowDmContinuation?.resume(returning: "dm-peer-slow")
        slowDmContinuation = nil
        let slowDmResult = await slowDmTask.value
        XCTAssertFalse(slowDmResult, "Stale DM open completing after newer createGroup must return false")
        XCTAssertEqual(
            store.selectedRoomId,
            "group-Design",
            "Stale DM open must not hijack selection from newer group creation"
        )

        // Closing New Chat sheet must cancel an in-flight DM open even if the sheet is reopened.
        store.showNewChatSheet = true
        var dismissedDmContinuation: CheckedContinuation<String, Error>?
        var dismissedDmStartedWaiter: CheckedContinuation<Bool, Never>?
        var dismissedDmExitedEarly = false
        mock.openOrCreateDirectHook = { _ in
            try await withCheckedThrowingContinuation { cont in
                dismissedDmContinuation = cont
                dismissedDmStartedWaiter?.resume(returning: true)
                dismissedDmStartedWaiter = nil
            }
        }
        let dismissedDmTask = Task {
            defer {
                dismissedDmExitedEarly = true
                dismissedDmStartedWaiter?.resume(returning: false)
                dismissedDmStartedWaiter = nil
            }
            return await store.startDirectMessage(with: "peer-dismissed")
        }
        if dismissedDmContinuation == nil && !dismissedDmExitedEarly {
            let started = await withCheckedContinuation { cont in
                dismissedDmStartedWaiter = cont
            }
            XCTAssertTrue(started)
        }
        // Dismiss and immediately reopen the sheet before the slow DM resolves.
        store.showNewChatSheet = false
        store.showNewChatSheet = true
        dismissedDmContinuation?.resume(returning: "dm-peer-dismissed")
        dismissedDmContinuation = nil
        let dismissedDmResult = await dismissedDmTask.value
        XCTAssertFalse(dismissedDmResult, "Closing New Chat must cancel an in-flight DM open even after reopening")
        XCTAssertEqual(store.selectedRoomId, "group-Design")
        store.showNewChatSheet = false

        // Defense-in-depth banner sanitizer preserves human copy and strips raw protocol errors.
        store.handleCoreEvent(.error(message: "Message couldn't be sent. Try again."))
        XCTAssertEqual(store.errorBanner, "Message couldn't be sent. Try again.")
        store.handleCoreEvent(.error(message: "HTTP 503 Service Unavailable <!doctype html>"))
        XCTAssertEqual(store.errorBanner, "Something went wrong. Try again.")
        store.handleCoreEvent(.error(message: "M_FORBIDDEN: not allowed"))
        XCTAssertEqual(store.errorBanner, "Something went wrong. Try again.")

        // searchUsers immediately clears prior results while a new query is pending and on failure.
        let alice = FfiUserDirectoryEntry(
            actorId: "actor-alice",
            matrixUserId: "@actor-alice:alkem.io",
            displayName: "Alice",
            avatarMxc: nil,
            avatarMonogram: "A",
            avatarColorIndex: 0
        )
        mock.searchUsersHook = { term in
            term == "Alice" ? [alice] : []
        }
        await store.searchUsers(term: "Alice")
        XCTAssertEqual(store.userDirectoryResults.map(\.actorId), ["actor-alice"])
        XCTAssertFalse(store.isSearchingUsers)

        var bobContinuation: CheckedContinuation<[FfiUserDirectoryEntry], Error>?
        var bobStartedWaiter: CheckedContinuation<Bool, Never>?
        var bobExitedEarly = false
        mock.searchUsersHook = { _ in
            try await withCheckedThrowingContinuation { cont in
                bobContinuation = cont
                bobStartedWaiter?.resume(returning: true)
                bobStartedWaiter = nil
            }
        }
        let bobTask = Task {
            defer {
                bobExitedEarly = true
                bobStartedWaiter?.resume(returning: false)
                bobStartedWaiter = nil
            }
            await store.searchUsers(term: "Bob")
        }
        if bobContinuation == nil && !bobExitedEarly {
            let started = await withCheckedContinuation { cont in
                bobStartedWaiter = cont
            }
            XCTAssertTrue(started)
        }
        XCTAssertTrue(
            store.userDirectoryResults.isEmpty,
            "Starting a new search must immediately clear previous query results while pending"
        )
        XCTAssertTrue(store.isSearchingUsers)

        // searchUsers failure sets inline userSearchError without polluting workspace errorBanner.
        store.errorBanner = nil
        bobContinuation?.resume(throwing: FfiError.Network(message: "offline"))
        bobContinuation = nil
        await bobTask.value
        XCTAssertTrue(
            store.userDirectoryResults.isEmpty,
            "Failed search must keep userDirectoryResults empty instead of showing stale results"
        )
        XCTAssertFalse(store.isSearchingUsers)
        XCTAssertEqual(
            store.userSearchError,
            "You're offline. We'll keep trying.",
            "Failed search must populate userSearchError so the sheet shows an error + Try Again instead of No one found"
        )
        XCTAssertNil(
            store.errorBanner,
            "Sheet-scoped searchUsers failure must not leak into the workspace errorBanner"
        )

        // Empty query clears userSearchError cleanly.
        await store.searchUsers(term: "")
        XCTAssertNil(store.userSearchError)

        // clearUserDirectorySearch() (used by AddMembersSheet dismissal) invalidates an in-flight search.
        var addMemberContinuation: CheckedContinuation<[FfiUserDirectoryEntry], Error>?
        var addMemberStartedWaiter: CheckedContinuation<Bool, Never>?
        var addMemberExitedEarly = false
        mock.searchUsersHook = { _ in
            try await withCheckedThrowingContinuation { cont in
                addMemberContinuation = cont
                addMemberStartedWaiter?.resume(returning: true)
                addMemberStartedWaiter = nil
            }
        }
        let addMemberSearchTask = Task {
            defer {
                addMemberExitedEarly = true
                addMemberStartedWaiter?.resume(returning: false)
                addMemberStartedWaiter = nil
            }
            await store.searchUsers(term: "Alice")
        }
        if addMemberContinuation == nil && !addMemberExitedEarly {
            let started = await withCheckedContinuation { cont in
                addMemberStartedWaiter = cont
            }
            XCTAssertTrue(started)
        }
        store.clearUserDirectorySearch()
        addMemberContinuation?.resume(returning: [alice])
        addMemberContinuation = nil
        await addMemberSearchTask.value
        XCTAssertTrue(
            store.userDirectoryResults.isEmpty,
            "clearUserDirectorySearch must invalidate in-flight search results so Add Members dismissal cannot leak stale rows"
        )
        XCTAssertNil(store.userSearchError)

        await store.signOut()
    }

    func testProdCallsMatrixRtcDefaultEmptyCallIdRotatedAcceptAndErrorFeedback() async {
        let mock = MockAlkemioClient()
        let mockTransport = MockCallTransport()
        mock.restoreResult = true
        mock.rooms = [
            FfiRoomSummary(
                id: "room-dm-1",
                matrixRoomId: "!room-dm-1:alkem.io",
                kind: .direct,
                title: "Neil Smyth",
                topic: nil,
                avatarMxc: nil,
                unreadCount: 0,
                highlightCount: 0,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                isPinned: false,
                isMuted: false,
                isArchived: false,
                draftText: nil
            )
        ]

        let store = MessengerStore(
            dataDir: "/tmp/alkemio-prod-calls-test",
            callTransport: mockTransport,
            clientFactory: { _, _ in mock }
        )
        await store.bootstrap()

        // 1. Outgoing fresh call defaults to "" (standard MatrixRTC MSC4143 room-scoped call).
        await store.startOrJoinCall(roomId: "room-dm-1", isVideo: true)
        XCTAssertEqual(mock.joinedCalls.last?.roomId, "room-dm-1")
        XCTAssertEqual(mock.joinedCalls.last?.callId, "")
        XCTAssertEqual(store.activeCall?.callId, "")
        await store.leaveActiveCall()

        // 2. Incoming ring whose caller rotated `call.member` event_id (e.g. `expires` refresh)
        //    on the same room-scoped call (`callId == ""`) STILL joins cleanly on Accept!
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        mock.rooms[0].activeCallId = ""
        mock.rooms[0].activeCallParticipants = ["actor-neil"]
        mock.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-neil", eventId: "$mem-initial", callId: "")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mock.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-dm-1",
                callerId: "actor-neil",
                callerName: "Neil Smyth",
                callId: "",
                isVideo: true,
                eventId: "evt-ring-1",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-initial"
            )
        )
        XCTAssertEqual(store.incomingCall?.eventId, "evt-ring-1")

        // Caller's membership rotates to `$mem-refreshed` on the same `callId == ""` right before Accept:
        mock.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-neil", eventId: "$mem-refreshed", callId: "")
        ]
        await store.acceptIncomingCall(asVideo: true)
        XCTAssertNil(store.incomingCall)
        XCTAssertEqual(store.activeCall?.roomId, "room-dm-1")
        XCTAssertEqual(store.activeCall?.callId, "")
        XCTAssertNil(store.errorBanner)
        await store.leaveActiveCall()

        // 3. Accepting a ring after the caller already hung up NEVER silently vanishes — shows
        //    "This call has ended." feedback.
        mock.rooms[0].activeCallMemberships = [
            FfiActiveCallMembership(actorId: "actor-neil", eventId: "$mem-2", callId: "")
        ]
        store.handleCoreEvent(.roomsUpdated(rooms: mock.rooms))
        store.handleCoreEvent(
            .incomingCall(
                roomId: "room-dm-1",
                callerId: "actor-neil",
                callerName: "Neil Smyth",
                callId: "",
                isVideo: false,
                eventId: "evt-ring-ended",
                timestampMs: nowMs,
                expiresAtMs: nowMs + 60_000,
                memberEventId: "$mem-2"
            )
        )
        XCTAssertNotNil(store.incomingCall)
        mock.rooms[0].activeCallId = nil
        mock.rooms[0].activeCallParticipants = []
        mock.rooms[0].activeCallMemberships = []
        await store.acceptIncomingCall(asVideo: false)
        XCTAssertNil(store.activeCall)
        XCTAssertEqual(store.errorBanner, "This call has ended.")

        // 4. Join failure surfaces actionable error detail rather than swallowing it.
        store.errorBanner = nil
        mock.joinCallError = FfiError.Network(message: "[livekit/sfu/get] 502 Bad Gateway")
        await store.startOrJoinCall(roomId: "room-dm-1", isVideo: true)
        XCTAssertNil(store.activeCall)
        XCTAssertFalse(store.showCallStage)
        XCTAssertEqual(
            store.errorBanner,
            "\(ClarityStrings.callsJoinFailed) You're offline. We'll keep trying."
        )
        mock.joinCallError = nil

        await store.signOut()
    }

    func testR1ThreadReadReceiptsDedupLiveAdvanceRootOnlyAndBackgroundGating() async throws {
        let mock = MockAlkemioClient()
        mock.restoreResult = true
        let room = FfiRoomSummary(
            id: "room-thread-r1",
            matrixRoomId: "!room-thread-r1:alkem.io",
            kind: .group,
            title: "Thread Room",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 2,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        let rootItem = makeMessage(id: "root-1", roomId: room.id, ts: 1000, body: "Thread root")
        let reply1 = FfiTimelineItem(
            id: "reply-1",
            matrixEventId: "$reply-1",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 2000,
            bodyPlain: "First reply",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: rootItem.id,
            threadRootId: rootItem.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let reply2 = FfiTimelineItem(
            id: "reply-2",
            matrixEventId: "$reply-2",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 3000,
            bodyPlain: "Second reply",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: rootItem.id,
            threadRootId: rootItem.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let pendingEcho = FfiTimelineItem(
            id: "local-echo-reply",
            matrixEventId: "",
            roomId: room.id,
            senderId: "actor-me",
            senderName: "Me",
            timestampMs: 2500,
            bodyPlain: "Sending...",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: rootItem.id,
            threadRootId: rootItem.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .localEcho
        )
        mock.rooms = [room]
        mock.timelines[room.id] = [rootItem]
        mock.threads[rootItem.id] = [rootItem, reply1]

        let store = MessengerStore(
            dataDir: "/tmp/alkemio-r1-thread-read-test-\(UUID().uuidString)",
            clientFactory: { _, _ in mock }
        )
        await store.bootstrap()
        store.selectRoom(room.id)
        store.setForegroundActive(true)

        // 1. Opening a thread with `.sent` replies sends markRead(roomUuid, latestReplyId, threadRootUuid: rootId) once.
        store.openThread(rootMessageId: rootItem.id)
        let deadline1 = Date().addingTimeInterval(1.5)
        while mock.markedReadCalls.filter({ $0.2 == rootItem.id }).isEmpty && Date() < deadline1 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let threadCalls1 = mock.markedReadCalls.filter { $0.2 == rootItem.id }
        XCTAssertEqual(threadCalls1.count, 1)
        XCTAssertEqual(threadCalls1.first?.0, room.id)
        XCTAssertEqual(threadCalls1.first?.1, "reply-1")
        XCTAssertEqual(threadCalls1.first?.2 ?? nil, rootItem.id)

        // Repeat refresh on the same latest reply is deduped.
        store.refreshCachedThread(roomId: room.id, rootId: rootItem.id)
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(mock.markedReadCalls.filter({ $0.2 == rootItem.id }).count, 1)

        // 2. Live incoming `.sent` reply while open & foreground sends markRead for the new reply.
        mock.threads[rootItem.id] = [rootItem, reply1, reply2]
        store.refreshCachedThread(roomId: room.id, rootId: rootItem.id)
        let deadline2 = Date().addingTimeInterval(1.5)
        while mock.markedReadCalls.filter({ $0.2 == rootItem.id }).count < 2 && Date() < deadline2 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let threadCalls2 = mock.markedReadCalls.filter { $0.2 == rootItem.id }
        XCTAssertEqual(threadCalls2.count, 2)
        XCTAssertEqual(threadCalls2.last?.1, "reply-2")
        XCTAssertEqual(threadCalls2.last?.2 ?? nil, rootItem.id)

        // 3. Root-only thread or only `.localEcho` reply does NOT send thread markRead.
        store.closeThread()
        let root2 = makeMessage(id: "root-2", roomId: room.id, ts: 4000, body: "Root only")
        mock.timelines[room.id] = [rootItem, root2]
        mock.threads[root2.id] = [root2, pendingEcho]
        store.openThread(rootMessageId: root2.id)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(mock.markedReadCalls.filter({ $0.2 == root2.id }).isEmpty)

        // 4. Backgrounded state suppresses thread markRead until foregrounded.
        store.closeThread()
        store.setForegroundActive(false)
        let reply3 = FfiTimelineItem(
            id: "reply-3",
            matrixEventId: "$reply-3",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 5000,
            bodyPlain: "While backgrounded",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: root2.id,
            threadRootId: root2.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        mock.threads[root2.id] = [root2, reply3]
        store.openThread(rootMessageId: root2.id)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(
            mock.markedReadCalls.filter({ $0.2 == root2.id }).isEmpty,
            "Backgrounded app must NOT send thread markRead"
        )

        store.setForegroundActive(true)
        let deadline4 = Date().addingTimeInterval(1.5)
        while mock.markedReadCalls.filter({ $0.2 == root2.id }).isEmpty && Date() < deadline4 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let threadCalls4 = mock.markedReadCalls.filter { $0.2 == root2.id }
        XCTAssertEqual(threadCalls4.count, 1)
        XCTAssertEqual(threadCalls4.first?.1, "reply-3")
        XCTAssertEqual(threadCalls4.first?.2 ?? nil, root2.id)

        // 5. Activity section & full-screen Call Stage suppress thread markRead until returning to Chats / leaving stage.
        let reply4 = FfiTimelineItem(
            id: "reply-4",
            matrixEventId: "$reply-4",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 6000,
            bodyPlain: "While in Activity",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: root2.id,
            threadRootId: root2.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.selectNavSection(.activity)
        mock.threads[root2.id] = [root2, reply3, reply4]
        store.refreshCachedThread(roomId: room.id, rootId: root2.id)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(
            mock.markedReadCalls.filter({ $0.2 == root2.id }).count,
            1,
            "Activity section must suppress thread markRead"
        )
        store.selectNavSection(.chats)
        let deadline5 = Date().addingTimeInterval(1.5)
        while mock.markedReadCalls.filter({ $0.2 == root2.id }).count < 2 && Date() < deadline5 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(mock.markedReadCalls.filter({ $0.2 == root2.id }).last?.1, "reply-4")

        let reply5 = FfiTimelineItem(
            id: "reply-5",
            matrixEventId: "$reply-5",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 7000,
            bodyPlain: "While in Call Stage",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: root2.id,
            threadRootId: root2.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        store.activeCall = ActiveCallSession(
            roomId: room.id,
            roomTitle: room.title,
            callId: "call-1",
            joinToken: "tok",
            isVideoInitial: false
        )
        store.showCallStage = true
        XCTAssertEqual(store.callSurfaceMode, .stage)
        mock.threads[root2.id] = [root2, reply3, reply4, reply5]
        store.refreshCachedThread(roomId: room.id, rootId: root2.id)
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(
            mock.markedReadCalls.filter({ $0.2 == root2.id }).count,
            2,
            "Full-screen Call Stage must suppress thread markRead"
        )
        store.showCallStage = false
        let deadline6 = Date().addingTimeInterval(1.5)
        while mock.markedReadCalls.filter({ $0.2 == root2.id }).count < 3 && Date() < deadline6 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(mock.markedReadCalls.filter({ $0.2 == root2.id }).last?.1, "reply-5")
        store.activeCall = nil

        // 6. Follow-up reply arriving while an earlier thread markRead is in flight stays coalesced (no concurrent duplicate).
        let reply6 = FfiTimelineItem(
            id: "reply-6",
            matrixEventId: "$reply-6",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 8000,
            bodyPlain: "In-flight first",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: root2.id,
            threadRootId: root2.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let reply7 = FfiTimelineItem(
            id: "reply-7",
            matrixEventId: "$reply-7",
            roomId: room.id,
            senderId: "actor-peer",
            senderName: "Peer",
            timestampMs: 9000,
            bodyPlain: "In-flight follow-up",
            bodyHtml: nil,
            richBlocks: [],
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: root2.id,
            threadRootId: root2.id,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent
        )
        let gate6 = AsyncGate()
        let gate7 = AsyncGate()
        mock.markReadGatesByEventId["reply-6"] = gate6
        mock.markReadGatesByEventId["reply-7"] = gate7

        mock.threads[root2.id] = [root2, reply3, reply4, reply5, reply6]
        store.refreshCachedThread(roomId: room.id, rootId: root2.id)
        await gate6.waitUntilEntered()

        // While reply-6 is in flight, reply-7 arrives; releasing reply-6 advances inside the SAME in-flight loop.
        mock.threads[root2.id] = [root2, reply3, reply4, reply5, reply6, reply7]
        store.refreshCachedThread(roomId: room.id, rootId: root2.id)
        await gate6.release()
        await gate7.waitUntilEntered()

        // Calling refresh again while reply-7 is in flight MUST be coalesced (not spawn a second reply-7 call).
        store.refreshCachedThread(roomId: room.id, rootId: root2.id)
        await gate7.release()

        let deadline7 = Date().addingTimeInterval(1.5)
        while mock.markedReadCalls.filter({ $0.2 == root2.id }).count < 5 && Date() < deadline7 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        let reply7Calls = mock.markedReadCalls.filter { $0.1 == "reply-7" && $0.2 == root2.id }
        XCTAssertEqual(reply7Calls.count, 1, "Follow-up send must remain protected in inFlightThreadReadKeys")

        await store.signOut()
    }

    func testLivePresenceUpdatedHydratesActorMapUpdatesRoomMembersWithoutClobberingAndClearsOnSignOut() async throws {
        let mock = MockAlkemioClient()
        mock.restoreResult = true
        var dmRoom = FfiRoomSummary(
            id: "room-dm-presence",
            matrixRoomId: "!dm-p:alkem.io",
            kind: .direct,
            title: "Elena Vance",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        dmRoom.directPeerId = "actor-elena"
        var aiRoom = FfiRoomSummary(
            id: "room-ai-presence",
            matrixRoomId: "!ai-p:alkem.io",
            kind: .direct,
            title: "Alkemio Assistant",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        aiRoom.directPeerId = "actor-ai"
        aiRoom.isVirtualContributor = true
        let groupRoom = FfiRoomSummary(
            id: "room-group-presence",
            matrixRoomId: "!grp-p:alkem.io",
            kind: .group,
            title: "Core Team",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        mock.rooms = [dmRoom, aiRoom, groupRoom]
        mock.members = [
            FfiRoomMember(
                actorId: "actor-elena",
                matrixUserId: "@actor-elena:alkem.io",
                displayName: "Elena Vance",
                avatarMxc: nil,
                avatarMonogram: "EV",
                avatarColorIndex: 1,
                role: .member,
                presence: .offline
            ),
            FfiRoomMember(
                actorId: "actor-marcus",
                matrixUserId: "@actor-marcus:alkem.io",
                displayName: "Marcus Chen",
                avatarMxc: nil,
                avatarMonogram: "MC",
                avatarColorIndex: 2,
                role: .member,
                presence: .online
            ),
        ]
        mock.cachedPresenceEntries = [
            FfiActorPresence(actorId: "actor-elena", presence: .unavailable)
        ]

        let store = MessengerStore(
            dataDir: "/tmp/alkemio-live-presence-test-\(UUID().uuidString)",
            clientFactory: { _, _ in mock }
        )
        await store.bootstrap()

        // 1. Initial session hydration populates `actorPresenceById` and resolves human DM vs AI DM vs unresolved DM.
        XCTAssertEqual(store.actorPresenceById["actor-elena"], .unavailable)
        XCTAssertEqual(store.resolvedPeerPresence(for: dmRoom), .unavailable)
        XCTAssertNil(store.resolvedPeerPresence(for: aiRoom), "AI virtual contributors must never show a presence dot")

        var unresolvedDm = FfiRoomSummary(
            id: "room-dm-unresolved",
            matrixRoomId: "!dm-u:alkem.io",
            kind: .direct,
            title: "Cold Start Peer",
            topic: nil,
            avatarMxc: nil,
            unreadCount: 0,
            highlightCount: 0,
            lastMessagePreview: nil,
            lastMessageTsMs: nil,
            isPinned: false,
            isMuted: false,
            isArchived: false,
            draftText: nil
        )
        unresolvedDm.directPeerId = "actor-unknown-kind"
        unresolvedDm.peerPresence = nil
        XCTAssertNil(
            store.resolvedPeerPresence(for: unresolvedDm),
            "Unresolved cold-start DM peers must NOT fall back to a premature offline dot"
        )

        // Group VC members and VC timeline senders MUST suppress presence dots even if actorPresenceById has an entry.
        let vcMember = FfiRoomMember(
            actorId: "actor-elena",
            matrixUserId: "@actor-elena:alkem.io",
            displayName: "AI Helper",
            avatarMxc: nil,
            avatarMonogram: "AI",
            avatarColorIndex: 0,
            role: .member,
            presence: .online,
            isVirtualContributor: true
        )
        XCTAssertNil(
            store.resolvedGroupMemberPresence(for: vcMember),
            "Group virtual contributors must never show a presence dot"
        )
        var vcMessage = makeMessage(id: "vc-msg-1", roomId: groupRoom.id, ts: 1234, body: "Hello from AI")
        vcMessage.senderId = "actor-elena"
        vcMessage.senderIsVirtualContributor = true
        XCTAssertNil(
            store.resolvedGroupSenderPresence(for: vcMessage),
            "Virtual contributor group timeline senders must never show a presence dot"
        )
        var humanMessage = makeMessage(id: "human-msg-1", roomId: groupRoom.id, ts: 1235, body: "Hello from Elena")
        humanMessage.senderId = "actor-elena"
        humanMessage.senderIsVirtualContributor = false
        XCTAssertEqual(store.resolvedGroupSenderPresence(for: humanMessage), .unavailable)

        // 2. Load group members: Marcus is `.online` from listMembers, Elena is `.offline`.
        store.selectRoom(groupRoom.id)
        await store.loadMembers(for: groupRoom.id)
        XCTAssertEqual(store.roomMembers.first(where: { $0.actorId == "actor-marcus" })?.presence, .online)

        // 3. `.presenceUpdated` updates Elena to `.online` in `actorPresenceById` AND in open `roomMembers`,
        //    WITHOUT clobbering Marcus's existing `.online` state to `.offline`.
        mock.cachedPresenceEntries = [
            FfiActorPresence(actorId: "actor-elena", presence: .online)
        ]
        mock.listener?.onEvent(event: .presenceUpdated)
        let deadline = Date().addingTimeInterval(1.5)
        while store.actorPresenceById["actor-elena"] != .online && Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(store.actorPresenceById["actor-elena"], .online)
        XCTAssertEqual(store.resolvedPeerPresence(for: dmRoom), .online)
        XCTAssertEqual(store.roomMembers.first(where: { $0.actorId == "actor-elena" })?.presence, .online)
        XCTAssertEqual(
            store.roomMembers.first(where: { $0.actorId == "actor-marcus" })?.presence,
            .online,
            "Members absent from cachedActorPresence must NOT be clobbered from .online to .offline"
        )

        // 4. Single-actor refresh updates presence cleanly.
        mock.refreshedPresenceByActorId["actor-elena"] = .offline
        await store.refreshActorPresence(actorId: "actor-elena")
        XCTAssertEqual(store.actorPresenceById["actor-elena"], .offline)
        XCTAssertEqual(store.roomMembers.first(where: { $0.actorId == "actor-elena" })?.presence, .offline)

        // 5. Sign out clears `actorPresenceById`.
        await store.signOut()
        XCTAssertTrue(store.actorPresenceById.isEmpty)
    }
}

@MainActor
private final class MockMutablePublication: CallTrackMuteTarget {
    var isMuted: Bool = false
    var muteGate: AsyncGate?
    var muteFinishedGate: AsyncGate?
    var muteErrorAfterGate: Error?
    var nextMuteError: Error?
    var unmuteGate: AsyncGate?

    func mute() async throws {
        // Mirror LiveKit 2.21.0: stop track (async suspension) BEFORE flipping `isMuted = true`.
        let finishedGate = muteFinishedGate
        defer {
            if let finishedGate {
                Task { await finishedGate.release() }
            }
        }
        if let gate = muteGate {
            let err = muteErrorAfterGate
            await gate.enterAndWait()
            if let err { throw err }
        }
        if let err = nextMuteError {
            nextMuteError = nil
            throw err
        }
        isMuted = true
    }

    func unmute() async throws {
        // Mirror LiveKit 2.21.0: no-op if `isMuted` is already `false`.
        guard isMuted else { return }
        if let gate = unmuteGate {
            await gate.enterAndWait()
        }
        isMuted = false
    }
}

@MainActor
private final class MockCallTransport: CallTransport {
    var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
    var connectionState: CallConnectionState = .disconnected
    var isMicEnabled: Bool = false
    var isCameraEnabled: Bool = false
    var activeScreenShareSource: ScreenShareSourceDescriptor?
    var lastScreenShareOptions: ScreenShareOptions?
    var stopScreenShareError: Error?
    var disconnectGate: AsyncGate?
    var disconnectCount: Int = 0
    var setMicrophoneEnableGate: AsyncGate?
    var setMicrophoneCalls: [Bool] = []
    var lastConnectEnableMic: Bool?
    var lastConnectEnableVideo: Bool?
    var startScreenShareGate: AsyncGate?
    var startScreenShareErrorAfterGate: Error?
    private var micEpoch: UInt64 = 0

    func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {
        lastConnectEnableMic = enableMic
        lastConnectEnableVideo = enableVideo
        connectionState = .connected
        isMicEnabled = enableMic
        isCameraEnabled = enableVideo
        emit()
    }

    func disconnect() async {
        if let disconnectGate {
            await disconnectGate.enterAndWait()
        }
        disconnectCount += 1
        connectionState = .disconnected
        isMicEnabled = false
        isCameraEnabled = false
        activeScreenShareSource = nil
        emit()
    }

    func setMicrophone(enabled: Bool) async throws {
        setMicrophoneCalls.append(enabled)
        micEpoch &+= 1
        let myEpoch = micEpoch
        if enabled, let gate = setMicrophoneEnableGate {
            await gate.enterAndWait()
        }
        guard micEpoch == myEpoch else { return }
        isMicEnabled = enabled
        emit()
    }

    func setCamera(enabled: Bool) async throws {
        isCameraEnabled = enabled
        emit()
    }

    func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {
        if let gate = startScreenShareGate {
            let err = startScreenShareErrorAfterGate
            await gate.enterAndWait()
            if let err {
                throw err
            }
        }
        activeScreenShareSource = source
        lastScreenShareOptions = options
        emit()
    }

    func stopScreenShare() async throws {
        if let stopScreenShareError {
            throw stopScreenShareError
        }
        activeScreenShareSource = nil
        emit()
    }

    func selectAudioInput(deviceId: String) async {}
    func selectAudioOutput(deviceId: String) async {}

    private func emit() {
        onSnapshotChanged?(
            CallTransportSnapshot(
                connectionState: connectionState,
                participants: [],
                isMicEnabled: isMicEnabled,
                isCameraEnabled: isCameraEnabled,
                activeScreenShareSource: activeScreenShareSource
            )
        )
    }
}

private extension FfiRoomSummary {
    init(
        id: String,
        matrixRoomId: String,
        kind: FfiRoomKind,
        title: String,
        topic: String?,
        avatarMxc: String?,
        unreadCount: UInt32,
        highlightCount: UInt32,
        lastMessageId: String? = nil,
        lastMessagePreview: String?,
        lastMessageTsMs: Int64?,
        isPinned: Bool,
        isMuted: Bool,
        isArchived: Bool,
        draftText: String?
    ) {
        self.init(
            id: id,
            matrixRoomId: matrixRoomId,
            kind: kind,
            title: title,
            topic: topic,
            avatarMxc: avatarMxc,
            avatarMonogram: String(title.prefix(1)).uppercased(),
            avatarColorIndex: 0,
            unreadCount: unreadCount,
            highlightCount: highlightCount,
            lastMessageId: lastMessageId,
            lastMessagePreview: lastMessagePreview,
            lastMessageTsMs: lastMessageTsMs,
            typingActorIds: [],
            isPinned: isPinned,
            isMuted: isMuted,
            isArchived: isArchived,
            isMarkedUnread: false,
            draftText: draftText,
            fullyReadEventId: nil,
            fullyReadUpToTsMs: nil,
            peerReadEventId: nil,
            peerReadUpToTsMs: nil,
            directPeerId: nil,
            isVirtualContributor: false,
            canEditInfo: false,
            canInvite: false,
            canKickBan: false,
            canManageRoles: false,
            canResetConversation: false,
            activeCallId: nil,
            activeCallParticipants: [],
            activeCallMemberships: []
        )
    }

    init(
        id: String,
        matrixRoomId: String,
        kind: FfiRoomKind,
        title: String,
        topic: String?,
        avatarMxc: String?,
        unreadCount: UInt32,
        highlightCount: UInt32,
        lastMessagePreview: String?,
        lastMessageTsMs: Int64?,
        typingActorIds: [String],
        isPinned: Bool,
        isMuted: Bool,
        isArchived: Bool,
        draftText: String?,
        fullyReadEventId: String?,
        fullyReadUpToTsMs: Int64?,
        peerReadEventId: String?,
        peerReadUpToTsMs: Int64?
    ) {
        self.init(
            id: id,
            matrixRoomId: matrixRoomId,
            kind: kind,
            title: title,
            topic: topic,
            avatarMxc: avatarMxc,
            avatarMonogram: String(title.prefix(1)).uppercased(),
            avatarColorIndex: 0,
            unreadCount: unreadCount,
            highlightCount: highlightCount,
            lastMessageId: nil,
            lastMessagePreview: lastMessagePreview,
            lastMessageTsMs: lastMessageTsMs,
            typingActorIds: typingActorIds,
            isPinned: isPinned,
            isMuted: isMuted,
            isArchived: isArchived,
            isMarkedUnread: false,
            draftText: draftText,
            fullyReadEventId: fullyReadEventId,
            fullyReadUpToTsMs: fullyReadUpToTsMs,
            peerReadEventId: peerReadEventId,
            peerReadUpToTsMs: peerReadUpToTsMs,
            directPeerId: nil,
            isVirtualContributor: false,
            canEditInfo: false,
            canInvite: false,
            canKickBan: false,
            canManageRoles: false,
            canResetConversation: false,
            activeCallId: nil,
            activeCallParticipants: [],
            activeCallMemberships: []
        )
    }
}

private extension FfiRoomMember {
    init(
        actorId: String,
        matrixUserId: String,
        displayName: String?,
        avatarMxc: String?,
        role: FfiMemberRole,
        presence: FfiPresenceState
    ) {
        self.init(
            actorId: actorId,
            matrixUserId: matrixUserId,
            displayName: displayName,
            avatarMxc: avatarMxc,
            avatarMonogram: String((displayName ?? actorId).prefix(1)).uppercased(),
            avatarColorIndex: 0,
            role: role,
            presence: presence
        )
    }
}

private extension FfiActorProfile {
    init(
        id: String,
        isSelf: Bool,
        actorType: String,
        kind: FfiActorKind,
        handle: String?,
        displayName: String?,
        tagline: String?,
        description: String?,
        avatarFileId: String?,
        avatarMxcUri: String?,
        locationCity: String?,
        locationCountry: String?,
        locationDisplay: String?,
        firstName: String?,
        lastName: String?,
        email: String?,
        phone: String?,
        skills: [String],
        keywords: [String],
        agentKind: FfiAgentKind?,
        knowledgeDescription: String?,
        legalName: String?,
        domain: String?,
        website: String?,
        contactEmail: String?,
        links: [FfiActorLink],
        can: FfiActorCapabilities
    ) {
        self.init(
            id: id,
            isSelf: isSelf,
            actorType: actorType,
            kind: kind,
            handle: handle,
            displayName: displayName,
            tagline: tagline,
            description: description,
            avatarFileId: avatarFileId,
            avatarMxcUri: avatarMxcUri,
            avatarMonogram: String((displayName ?? id).prefix(1)).uppercased(),
            avatarColorIndex: 0,
            locationCity: locationCity,
            locationCountry: locationCountry,
            locationDisplay: locationDisplay,
            firstName: firstName,
            lastName: lastName,
            email: email,
            phone: phone,
            skills: skills,
            keywords: keywords,
            agentKind: agentKind,
            knowledgeDescription: knowledgeDescription,
            legalName: legalName,
            domain: domain,
            website: website,
            contactEmail: contactEmail,
            links: links,
            can: can
        )
    }
}

private extension FfiTimelineItem {
    init(
        id: String,
        matrixEventId: String?,
        roomId: String,
        senderId: String,
        senderName: String?,
        timestampMs: Int64,
        bodyPlain: String,
        bodyHtml: String?,
        richBlocks: [FfiRichBlock],
        mentionedUserIds: [String] = [],
        mentionsRoom: Bool = false,
        mediaMxcUri: String?,
        mediaMimeType: String?,
        mediaFilename: String?,
        isVoiceNote: Bool,
        isRedacted: Bool,
        isEdited: Bool,
        replyToId: String?,
        threadRootId: String?,
        threadReplyCount: UInt32,
        reactions: [FfiReactionGroup],
        sendState: FfiSendState
    ) {
        self.init(
            id: id,
            matrixEventId: matrixEventId ?? "",
            roomId: roomId,
            senderId: senderId,
            senderName: senderName,
            senderAvatarMxc: nil,
            senderAvatarMonogram: String((senderName ?? senderId).prefix(1)).uppercased(),
            senderAvatarColorIndex: 0,
            timestampMs: timestampMs,
            bodyPlain: bodyPlain,
            bodyHtml: bodyHtml,
            richBlocks: richBlocks,
            mentionedUserIds: mentionedUserIds,
            mentionsRoom: mentionsRoom,
            mediaMxcUri: mediaMxcUri,
            mediaMimeType: mediaMimeType,
            mediaFilename: mediaFilename,
            isVoiceNote: isVoiceNote,
            isRedacted: isRedacted,
            isEdited: isEdited,
            replyToId: replyToId,
            threadRootId: threadRootId,
            threadReplyCount: threadReplyCount,
            reactions: reactions,
            sendState: sendState,
            localEchoId: nil,
            serverTsObserved: sendState == .sent
        )
    }

    init(
        id: String,
        matrixEventId: String,
        roomId: String,
        senderId: String,
        senderName: String?,
        senderAvatarMxc: String?,
        senderAvatarMonogram: String,
        senderAvatarColorIndex: UInt8,
        timestampMs: Int64,
        bodyPlain: String,
        bodyHtml: String?,
        richBlocks: [FfiRichBlock],
        mentionedUserIds: [String],
        mentionsRoom: Bool,
        mediaMxcUri: String?,
        mediaMimeType: String?,
        mediaFilename: String?,
        isVoiceNote: Bool,
        isRedacted: Bool,
        isEdited: Bool,
        replyToId: String?,
        threadRootId: String?,
        threadReplyCount: UInt32,
        reactions: [FfiReactionGroup],
        sendState: FfiSendState
    ) {
        self.init(
            id: id,
            matrixEventId: matrixEventId,
            roomId: roomId,
            senderId: senderId,
            senderName: senderName,
            senderAvatarMxc: senderAvatarMxc,
            senderAvatarMonogram: senderAvatarMonogram,
            senderAvatarColorIndex: senderAvatarColorIndex,
            timestampMs: timestampMs,
            bodyPlain: bodyPlain,
            bodyHtml: bodyHtml,
            richBlocks: richBlocks,
            mentionedUserIds: mentionedUserIds,
            mentionsRoom: mentionsRoom,
            mediaMxcUri: mediaMxcUri,
            mediaMimeType: mediaMimeType,
            mediaFilename: mediaFilename,
            isVoiceNote: isVoiceNote,
            isRedacted: isRedacted,
            isEdited: isEdited,
            replyToId: replyToId,
            threadRootId: threadRootId,
            threadReplyCount: threadReplyCount,
            reactions: reactions,
            sendState: sendState,
            localEchoId: nil,
            serverTsObserved: sendState == .sent
        )
    }
}

private extension FfiTimelinePage {
    init(items: [FfiTimelineItem], nextBatch: String?) {
        self.init(
            items: items,
            nextBatch: nextBatch,
            persistedMainItemIds: items.filter { $0.threadRootId == nil }.map(\.id)
        )
    }
}
