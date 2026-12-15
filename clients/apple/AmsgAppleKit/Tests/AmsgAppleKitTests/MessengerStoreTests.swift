import AmsgAppleKit
import AmsgFFI
import Foundation
import XCTest

private final class MockSubscription: FfiSubscriptionProtocol, @unchecked Sendable {
    var cancelled = false
    func cancel() {
        cancelled = true
    }
}

@MainActor
private final class MockOAuthAuthorizer: OAuthAuthorizer {
    var result: Result<OAuthCallbackPayload, Error> = .success(
        OAuthCallbackPayload(code: "test-code", state: "state-12345678")
    )

    func authorize(authorizeURL: URL, expectedState: String) async throws -> OAuthCallbackPayload {
        switch result {
        case .success(let payload): return payload
        case .failure(let error): throw error
        }
    }
}

private final class MockAmsgClient: AmsgClientProtocol, @unchecked Sendable {
    var restoreResult: Bool = false
    var loginRequest = FfiLoginRequest(
        authorizeUrl: "https://alkem.io/oauth2/auth?state=state-12345678",
        state: "state-12345678",
        deviceId: "device-1"
    )
    var rooms: [FfiRoomSummary] = []
    var timelines: [String: [FfiTimelineItem]] = [:]
    var threads: [String: [FfiTimelineItem]] = [:]
    var members: [FfiRoomMember] = []
    var searchResults = FfiSearchResults(hits: [], approximateCount: 0, nextBatch: nil)

    var startedSync = false
    var loggedOut = false
    var sentMessages: [(roomId: String, plain: String, replyTo: String?, threadRoot: String?)] = []
    var editedMessages: [(roomId: String, targetId: String, plain: String)] = []
    var sentReactions: [(roomId: String, targetId: String, emoji: String)] = []
    var redactedEvents: [(roomId: String, targetId: String)] = []
    var savedDrafts: [String: String] = [:]
    var listener: FfiEventListener?
    let subscription = MockSubscription()

    func banMember(roomUuid: String, actorUuid: String, reason: String?) async throws {}
    func beginLogin() async throws -> FfiLoginRequest { loginRequest }
    func cachedConversations(filter: FfiChatFilter, includeArchived: Bool) throws -> [FfiRoomSummary] {
        rooms.filter { room in
            if !includeArchived && room.isArchived { return false }
            switch filter {
            case .all: return true
            case .unread: return room.unreadCount > 0
            case .direct: return room.kind == .direct
            case .groups: return room.kind == .group
            case .customFolder: return true
            }
        }
    }
    func cachedThread(roomUuid: String, threadRootUuid: String, limit: UInt32) throws -> [FfiTimelineItem] {
        threads[threadRootUuid] ?? []
    }
    func cachedTimeline(roomUuid: String, beforeTsMs: Int64?, limit: UInt32) throws -> [FfiTimelineItem] {
        timelines[roomUuid] ?? []
    }
    func cancelOutboxItem(txnUuid: String) async throws {}
    func completeLogin(code: String, state: String) async throws {}
    func createDirect(peerActorUuid: String) async throws -> String { "dm-\(peerActorUuid)" }
    func createGroup(name: String?, topic: String?, inviteeUuids: [String], avatarMxc: String?) async throws -> String {
        "group-\(name ?? "unnamed")"
    }
    func editMessage(roomUuid: String, targetUuid: String, plain: String, html: String?) async throws -> String {
        editedMessages.append((roomUuid, targetUuid, plain))
        return "edit-evt-1"
    }
    func fetchMediaPath(mxcUri: String, thumbWidth: UInt32?, thumbHeight: UInt32?) async throws -> String {
        "/tmp/cached-media.png"
    }
    func fetchRoomHistory(roomUuid: String, fromToken: String?, limit: UInt32) async throws -> FfiTimelinePage {
        FfiTimelinePage(items: timelines[roomUuid] ?? [], nextBatch: nil)
    }
    func fetchThreadReplies(roomUuid: String, rootUuid: String, fromToken: String?, limit: UInt32) async throws -> FfiTimelinePage {
        FfiTimelinePage(items: threads[rootUuid] ?? [], nextBatch: nil)
    }
    func inviteMember(roomUuid: String, actorUuid: String) async throws {}
    func joinCall(roomUuid: String, callId: String) async throws -> FfiLiveKitJoin {
        FfiLiveKitJoin(livekitUrl: "wss://lk.test", jwt: "jwt", roomAlias: roomUuid, callId: callId)
    }
    func kickMember(roomUuid: String, actorUuid: String, reason: String?) async throws {}
    func leaveCall(roomUuid: String) async throws {}
    func leaveRoom(roomUuid: String) async throws {}
    func listMembers(roomUuid: String) async throws -> [FfiRoomMember] { members }
    func loadHierarchyScope(scopeUuid: String?) throws -> FfiHierarchyScope {
        FfiHierarchyScope(current: nil, breadcrumb: [], directRooms: [], childSubspaces: [], childForums: [])
    }
    func logout() async throws { loggedOut = true }
    func markRead(roomUuid: String, eventUuid: String, `private`: Bool, threadRootUuid: String?) async throws {}
    func redactMessage(roomUuid: String, targetUuid: String, reason: String?) async throws -> String {
        redactedEvents.append((roomUuid, targetUuid))
        return "redact-1"
    }
    func registerPushToken(transport: FfiPushTransport, deviceToken: String, userAgent: String?) async throws -> String {
        "sub-1"
    }
    func resetPushBadge() async throws {}
    func resetVirtualContributorConversation(roomUuid: String) async throws {}
    func restoreSession() async throws -> Bool { restoreResult }
    func retryOutboxItem(txnUuid: String) async throws {}
    func saveDraft(roomUuid: String, text: String, replyToUuid: String?, threadRootUuid: String?, editingUuid: String?) throws {
        savedDrafts[roomUuid] = text
    }
    func searchMessages(term: String, roomUuids: [String]?, limit: UInt32, nextBatch: String?) async throws -> FfiSearchResults {
        searchResults
    }
    func searchUsers(term: String, limit: UInt32) async throws -> [FfiUserDirectoryEntry] { [] }
    func sendMediaFile(req: FfiSendMediaRequest) async throws -> FfiOutboxReceipt {
        FfiOutboxReceipt(txnId: "txn-media", localEchoId: "echo-media")
    }
    func sendReaction(roomUuid: String, targetUuid: String, emojiKey: String) async throws -> String {
        sentReactions.append((roomUuid, targetUuid, emojiKey))
        return "react-evt-1"
    }
    func sendTextMessage(roomUuid: String, plain: String, html: String?, replyToUuid: String?, threadRootUuid: String?) async throws -> FfiOutboxReceipt {
        sentMessages.append((roomUuid, plain, replyToUuid, threadRootUuid))
        return FfiOutboxReceipt(txnId: "txn-1", localEchoId: "echo-1")
    }
    func setMemberRole(roomUuid: String, actorUuid: String, role: FfiMemberRole) async throws {}
    func setPresence(presence: FfiPresenceState, statusMsg: String?) async throws {}
    func setRoomArchived(roomUuid: String, archived: Bool) async throws {}
    func setRoomName(roomUuid: String, name: String) async throws {}
    func setRoomPinned(roomUuid: String, pinned: Bool) async throws {}
    func setTyping(roomUuid: String, typing: Bool) async throws {}
    func startSync() async throws { startedSync = true }
    func stopSync() async { startedSync = false }
    func subscribeEvents(listener: FfiEventListener) async -> FfiSubscription {
        self.listener = listener
        return FfiSubscription(noHandle: .init())
    }
}

@MainActor
final class MessengerStoreTests: XCTestCase {
    func testOAuthCallbackParsingValidatesStateAndAccessDenied() throws {
        let validURL = URL(string: "io.alkem.messenger:/callback?code=abc123&state=state-12345678")!
        let parsed = try parseOAuthCallbackURL(validURL, expectedState: "state-12345678")
        XCTAssertEqual(parsed, OAuthCallbackPayload(code: "abc123", state: "state-12345678"))

        let deniedURL = URL(
            string: "io.alkem.messenger:/callback?error=access_denied&error_description=cancelled"
        )!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(deniedURL, expectedState: "state-12345678")
        ) { error in
            XCTAssertEqual(error as? OAuthAuthorizerError, .accessDenied(description: "cancelled"))
        }

        let badStateURL = URL(string: "io.alkem.messenger:/callback?code=abc123&state=wrong")!
        XCTAssertThrowsError(
            try parseOAuthCallbackURL(badStateURL, expectedState: "state-12345678")
        ) { error in
            XCTAssertEqual(error as? OAuthAuthorizerError, .stateMismatch)
        }
    }

    func testSignInMessagingThreadsReactionsAndLogout() async throws {
        let mockClient = MockAmsgClient()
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
        let msg = FfiTimelineItem(
            id: "msg-1",
            matrixEventId: "$msg-1",
            roomId: "room-dm-1",
            senderId: "actor-alex",
            senderName: "Alex",
            timestampMs: 1_700_000_000_000,
            bodyPlain: "See you soon",
            bodyHtml: nil,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 1,
            reactions: [
                FfiReactionGroup(
                    key: "👍",
                    count: 1,
                    reactedByMe: true,
                    myReactionEventId: "react-existing"
                )
            ],
            sendState: .sent
        )
        mockClient.rooms = [dmRoom]
        mockClient.timelines["room-dm-1"] = [msg]
        mockClient.threads["msg-1"] = [msg]

        let mockOAuth = MockOAuthAuthorizer()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(homeserverURL: "https://alkem.io"),
            dataDir: "/tmp/amsg-test",
            secureStore: InMemorySecureStore(),
            oauthAuthorizer: mockOAuth,
            featureFlags: .mvp,
            clientFactory: { _, _ in mockClient }
        )

        // MVP exposes only Chats in the left rail (zero placeholder Spaces/Activity/Calendar tabs)
        XCTAssertEqual(store.featureFlags.visibleSections, [.chats])

        await store.signIn()
        XCTAssertEqual(store.sessionState, .signedIn)
        XCTAssertTrue(mockClient.startedSync)
        XCTAssertEqual(store.rooms.count, 1)

        // Selecting a room restores draft & timeline instantly from SQLite cache
        store.selectRoom("room-dm-1")
        XCTAssertEqual(store.composerText, "Draft hello")
        XCTAssertEqual(store.timeline.count, 1)

        // Reply & send message
        store.beginReply(to: msg)
        store.composerText = "On my way!"
        await store.submitComposerMessage()
        XCTAssertEqual(mockClient.sentMessages.count, 1)
        XCTAssertEqual(mockClient.sentMessages[0].replyTo, "msg-1")
        XCTAssertEqual(store.composerText, "")

        // Toggling existing reaction redacts it; adding new reaction sends it
        await store.toggleReaction(on: msg, emoji: "👍")
        XCTAssertEqual(mockClient.redactedEvents.last?.targetId, "react-existing")
        await store.toggleReaction(on: msg, emoji: "🔥")
        XCTAssertEqual(mockClient.sentReactions.last?.emoji, "🔥")

        // Open thread inspector and send thread reply
        store.openThread(rootMessageId: "msg-1")
        XCTAssertEqual(store.inspectorMode, .thread(rootMessageId: "msg-1"))
        store.threadComposerText = "Thread follow-up"
        await store.sendThreadReply()
        XCTAssertEqual(mockClient.sentMessages.last?.threadRoot, "msg-1")

        // Clean sign-out wipes UI state and delegates to Rust logout()
        await store.signOut()
        XCTAssertTrue(mockClient.loggedOut)
        XCTAssertEqual(store.sessionState, .signedOut)
        XCTAssertTrue(store.rooms.isEmpty)
        XCTAssertNil(store.selectedRoomId)
        XCTAssertEqual(store.inspectorMode, .none)
    }
}
