import AlkemioFFI
import XCTest
@testable import AlkemioAppleKit

@MainActor
final class ClaritySlice3Tests: XCTestCase {
    func testFolderDisplayTitleFallsBackToBuiltInLabels() {
        let allFolder = FfiChatFolder(id: "all", kind: .all, title: nil, iconEmoji: nil, position: 0, isHidden: false, showsUnreadCount: true)
        let peopleFolder = FfiChatFolder(id: "people", kind: .people, title: "", iconEmoji: nil, position: 1, isHidden: false, showsUnreadCount: true)
        let groupsFolder = FfiChatFolder(id: "groups", kind: .groups, title: nil, iconEmoji: nil, position: 2, isHidden: false, showsUnreadCount: true)
        let unreadFolder = FfiChatFolder(id: "unread", kind: .unread, title: nil, iconEmoji: nil, position: 3, isHidden: false, showsUnreadCount: true)
        let customFolder = FfiChatFolder(id: "f-work", kind: .custom, title: "Product Launch", iconEmoji: "🚀", position: 4, isHidden: false, showsUnreadCount: true)

        XCTAssertEqual(FolderStripView.displayTitle(for: allFolder), ClarityStrings.foldersAll)
        XCTAssertEqual(FolderStripView.displayTitle(for: peopleFolder), ClarityStrings.foldersPeople)
        XCTAssertEqual(FolderStripView.displayTitle(for: groupsFolder), ClarityStrings.foldersGroups)
        XCTAssertEqual(FolderStripView.displayTitle(for: unreadFolder), ClarityStrings.foldersUnread)
        XCTAssertEqual(FolderStripView.displayTitle(for: customFolder), "Product Launch")
    }

    func testFolderSelectionCyclingAndQuickSwitcherFallback() {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice3-\(UUID().uuidString)",
            secureStore: Slice3SecureStore(),
            oauthAuthorizer: Slice3OAuthAuthorizer()
        )
        let allSummary = FfiChatFolderSummary(
            folder: FfiChatFolder(id: "all", kind: .all, title: "All", iconEmoji: nil, position: 0, isHidden: false, showsUnreadCount: true),
            chatCount: 3, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 1
        )
        let customSummary = FfiChatFolderSummary(
            folder: FfiChatFolder(id: "f-design", kind: .custom, title: "Design", iconEmoji: "🎨", position: 1, isHidden: false, showsUnreadCount: true),
            chatCount: 2, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0
        )
        let hiddenSummary = FfiChatFolderSummary(
            folder: FfiChatFolder(id: "f-hidden", kind: .custom, title: "Hidden", iconEmoji: nil, position: 2, isHidden: true, showsUnreadCount: true),
            chatCount: 1, unreadChatCount: 0, mutedUnreadChatCount: 0, mentionCount: 0
        )
        store.chatFolders = [allSummary, customSummary, hiddenSummary]

        XCTAssertEqual(store.visibleChatFolders.count, 2)
        XCTAssertEqual(store.activeFfiFilter, .all)

        store.selectVisibleFolder(at: 1)
        XCTAssertEqual(store.selectedFolderId, "f-design")
        XCTAssertEqual(store.activeFfiFilter, .folder(id: "f-design"))
        XCTAssertTrue(store.isFolderSelected(customSummary))
        XCTAssertFalse(store.isFolderSelected(allSummary))

        store.cycleVisibleFolder(forward: true)
        XCTAssertNil(store.selectedFolderId)
        XCTAssertEqual(store.activeFfiFilter, .all)

        // Quick Switcher fallback returns matching folders
        let results = store.quickSwitcherSearch(query: "des")
        XCTAssertTrue(results.contains(where: { $0.kind == .folder && $0.id == "f-design" }))
    }

    func testFolderCandidateRoomsReturnsAllNonArchivedRoomsUnderFilteredSidebar() {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice3-filter-\(UUID().uuidString)",
            secureStore: Slice3SecureStore(),
            oauthAuthorizer: Slice3OAuthAuthorizer()
        )
        let unreadRoom = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000001",
            matrixRoomId: "!r1:alkem.io", kind: .direct, title: "Unread Peer",
            topic: nil, avatarMxc: nil, avatarMonogram: "UP", avatarColorIndex: 0,
            unreadCount: 2, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Hi",
            lastMessageTsMs: 1_000, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: .online, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: nil, isVirtualContributor: false, canEditInfo: true,
            canInvite: true, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: ["f-custom"]
        )
        let readRoom = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000002",
            matrixRoomId: "!r2:alkem.io", kind: .group, title: "Read Group",
            topic: nil, avatarMxc: nil, avatarMonogram: "RG", avatarColorIndex: 1,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Done",
            lastMessageTsMs: 900, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: nil, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: nil, isVirtualContributor: false, canEditInfo: true,
            canInvite: true, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )

        // Simulate Unread or Custom Folder filter active: store.rooms has only 1 room,
        // while store.allNonArchivedRooms has all 2 non-archived rooms.
        store.selectedFilter = .unread
        store.rooms = [unreadRoom]
        store.allNonArchivedRooms = [unreadRoom, readRoom]

        XCTAssertEqual(store.rooms.count, 1)
        XCTAssertEqual(store.folderCandidateRooms.map(\.id), [unreadRoom.id, readRoom.id])
    }

    func testInspectorHeaderTitleSplitsDirectContactAndGroupInfo() {
        XCTAssertEqual(InspectorView.headerTitle(for: .roomInfo, roomKind: .direct), "Contact Info")
        XCTAssertEqual(InspectorView.headerTitle(for: .roomInfo, roomKind: .group), "Group Info")
        XCTAssertEqual(InspectorView.headerTitle(for: .roomInfo, roomKind: nil), "Group Info")
        XCTAssertEqual(InspectorView.headerTitle(for: .thread(rootMessageId: "evt-1"), roomKind: .direct), "Thread")
        XCTAssertEqual(InspectorView.headerTitle(for: .sharedMedia, roomKind: .direct), ClarityStrings.inspectorSharedMedia)
        XCTAssertEqual(InspectorView.headerTitle(for: .search, roomKind: .group), "Search Messages")
        XCTAssertEqual(InspectorView.headerTitle(for: .none, roomKind: .direct), "")
    }

    func testInspectorDirectPeerProfileIsFencedAcrossRoomSwitches() async {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice3-inspector-\(UUID().uuidString)",
            secureStore: Slice3SecureStore(),
            oauthAuthorizer: Slice3OAuthAuthorizer()
        )
        let directA = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000101",
            matrixRoomId: "!da:alkem.io", kind: .direct, title: "Sofia Lind",
            topic: nil, avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Hey",
            lastMessageTsMs: 1_000, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: .online, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: "actor-sofia", isVirtualContributor: false, canEditInfo: false,
            canInvite: false, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )
        let directB = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000102",
            matrixRoomId: "!db:alkem.io", kind: .direct, title: "Marcus Chen",
            topic: nil, avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Hello",
            lastMessageTsMs: 900, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: .unavailable, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: "actor-marcus", isVirtualContributor: false, canEditInfo: false,
            canInvite: false, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )
        let groupC = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000103",
            matrixRoomId: "!gc:alkem.io", kind: .group, title: "Product Design",
            topic: "Clarity", avatarMxc: nil, avatarMonogram: "PD", avatarColorIndex: 0,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Shipped",
            lastMessageTsMs: 800, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: nil, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: nil, isVirtualContributor: false, canEditInfo: true,
            canInvite: true, canKickBan: true, canManageRoles: true,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )
        store.rooms = [directA, directB, groupC]
        store.allNonArchivedRooms = [directA, directB, groupC]
        store.selectedRoomId = directA.id

        var sofiaContinuation: CheckedContinuation<FfiActorProfile, Error>?
        let sofiaProfile = Self.makeProfile(id: "actor-sofia", handle: "sofialind", name: "Sofia Lind", tagline: "Design Systems Lead")
        let marcusProfile = Self.makeProfile(id: "actor-marcus", handle: "marcusc", name: "Marcus Chen", tagline: "Principal Engineer")

        store.inspectorDirectPeerProfileLoaderOverride = { peerId in
            if peerId == "actor-sofia" {
                return try await withCheckedThrowingContinuation { cont in
                    sofiaContinuation = cont
                }
            }
            return marcusProfile
        }

        // Start slow load for Room A (Sofia), then switch to Room B (Marcus) before Sofia resolves.
        let slowTaskA = Task {
            await store.loadInspectorDirectPeerProfile(for: directA.id)
        }
        await Task.yield()
        XCTAssertTrue(store.isLoadingInspectorDirectPeerProfile)

        store.selectedRoomId = directB.id
        await store.loadInspectorDirectPeerProfile(for: directB.id)
        XCTAssertEqual(store.inspectorDirectPeerProfile?.id, "actor-marcus")
        XCTAssertEqual(store.inspectorDirectPeerProfileRoomId, directB.id)

        // Now resolve stale Sofia response — fence MUST reject it and keep Marcus active!
        sofiaContinuation?.resume(returning: sofiaProfile)
        await slowTaskA.value
        XCTAssertEqual(store.inspectorDirectPeerProfile?.id, "actor-marcus")
        XCTAssertEqual(store.inspectorDirectPeerProfileRoomId, directB.id)

        // Switching to a Group room clears inspectorDirectPeerProfile.
        store.selectedRoomId = groupC.id
        await store.loadInspectorDirectPeerProfile(for: groupC.id)
        XCTAssertNil(store.inspectorDirectPeerProfile)
        XCTAssertNil(store.inspectorDirectPeerProfileRoomId)
    }

    func testTimelineMemoryCacheServesWarmRoomInstantlyAndInvalidatesOnTimelineUpdated() {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice3-lru-\(UUID().uuidString)",
            secureStore: Slice3SecureStore(),
            oauthAuthorizer: Slice3OAuthAuthorizer()
        )
        let roomA = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000201",
            matrixRoomId: "!la:alkem.io", kind: .direct, title: "Room A",
            topic: nil, avatarMxc: nil, avatarMonogram: "RA", avatarColorIndex: 0,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Hi",
            lastMessageTsMs: 1_000, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: .online, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: "actor-a", isVirtualContributor: false, canEditInfo: false,
            canInvite: false, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )
        let roomB = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000202",
            matrixRoomId: "!lb:alkem.io", kind: .direct, title: "Room B",
            topic: nil, avatarMxc: nil, avatarMonogram: "RB", avatarColorIndex: 1,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Yo",
            lastMessageTsMs: 900, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: .online, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: "actor-b", isVirtualContributor: false, canEditInfo: false,
            canInvite: false, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )
        store.rooms = [roomA, roomB]
        store.allNonArchivedRooms = [roomA, roomB]

        let msgA = FfiTimelineItem(
            id: "evt-a1",
            matrixEventId: "$evt-a1",
            roomId: roomA.id,
            senderId: "actor-a",
            senderName: "Alice",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "A",
            senderAvatarColorIndex: 0,
            timestampMs: 1_000,
            bodyPlain: "Cached instant message",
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
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true
        )
        store.cacheTimelineSnapshot([msgA], forRoomId: roomA.id)

        // Switching to Room A serves the cached timeline immediately without any FFI client.
        store.selectRoom(roomA.id)
        XCTAssertEqual(store.timeline.map(\.id), ["evt-a1"])

        // Switching to Room B then receiving .timelineUpdated(roomA.id) invalidates Room A's cache.
        store.selectRoom(roomB.id)
        store.handleCoreEvent(.timelineUpdated(roomId: roomA.id))
        XCTAssertNil(store.cachedTimelineSnapshot(forRoomId: roomA.id))
    }

    func testTimelineResizeStickyBottomAndScrolledUpAnchorPreservation() {
        // 1. Vertical shrink while pinned to bottom: maxOffsetY increases from 1400 -> 1600,
        //    sticky-bottom MUST keep the bottom message glued at 1600.
        XCTAssertTrue(
            TimelineViewportPlanner.isViewportHeightResize(previousHeight: 800, currentHeight: 600)
        )
        XCTAssertFalse(
            TimelineViewportPlanner.isViewportHeightResize(previousHeight: 800, currentHeight: 800.2)
        )
        XCTAssertEqual(
            TimelineViewportPlanner.resizeTargetOffsetY(
                wasPinnedToBottom: true,
                minOffsetY: -12,
                maxOffsetY: 1600
            ),
            1600
        )

        // 2. Vertical grow while pinned to bottom: maxOffsetY decreases to 1100 -> glued at 1100.
        XCTAssertEqual(
            TimelineViewportPlanner.resizeTargetOffsetY(
                wasPinnedToBottom: true,
                minOffsetY: -12,
                maxOffsetY: 1100
            ),
            1100
        )

        // 3. Short timeline (contentHeight < viewportHeight -> maxOffsetY == minOffsetY):
        //    stays cleanly clamped at minOffsetY without detaching.
        XCTAssertEqual(
            TimelineViewportPlanner.resizeTargetOffsetY(
                wasPinnedToBottom: true,
                minOffsetY: -12,
                maxOffsetY: -12
            ),
            -12
        )

        // 4. Scrolled up reading older history on vertical-only resize: returns nil (never jumps to bottom).
        XCTAssertNil(
            TimelineViewportPlanner.resizeTargetOffsetY(
                wasPinnedToBottom: false,
                minOffsetY: -12,
                maxOffsetY: 1600,
                reanchoredTopOffsetY: nil
            )
        )

        // 5. Scrolled up reading older history on horizontal width re-wrap: restores clamped top-edge anchor.
        XCTAssertEqual(
            TimelineViewportPlanner.resizeTargetOffsetY(
                wasPinnedToBottom: false,
                minOffsetY: -12,
                maxOffsetY: 1600,
                reanchoredTopOffsetY: 420
            ),
            420
        )
        XCTAssertEqual(
            TimelineViewportPlanner.resizeTargetOffsetY(
                wasPinnedToBottom: false,
                minOffsetY: -12,
                maxOffsetY: 300,
                reanchoredTopOffsetY: 420
            ),
            300
        )
    }

    private static func makeProfile(id: String, handle: String, name: String, tagline: String) -> FfiActorProfile {
        FfiActorProfile(
            id: id,
            isSelf: false,
            actorType: "USER",
            kind: .user,
            handle: handle,
            displayName: name,
            tagline: tagline,
            description: "Building collaborative tools at Alkemio.",
            avatarFileId: nil,
            avatarMxcUri: nil,
            avatarMonogram: String(name.prefix(2)).uppercased(),
            avatarColorIndex: 2,
            locationCity: "Amsterdam",
            locationCountry: "Netherlands",
            locationDisplay: "Amsterdam, Netherlands",
            firstName: nil,
            lastName: nil,
            email: nil,
            phone: nil,
            skills: ["SwiftUI", "Design Systems"],
            keywords: ["Clarity"],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [FfiActorLink(id: "l1", role: "WEBSITE", uri: "https://alkem.io", title: "alkem.io", description: nil, sortOrder: 0)],
            can: FfiActorCapabilities(read: true, update: false, delete: false, message: true, invite: false)
        )
    }
}

private final class Slice3SecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "slice3-test" }
}

private final class Slice3OAuthAuthorizer: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(authorizeURL: URL, expectedRedirectURI: URL, expectedState: String) async throws -> OAuthCallbackPayload {
        throw NSError(domain: "Slice3Test", code: 1)
    }
}
