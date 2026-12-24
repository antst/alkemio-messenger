@testable import AlkemioAppleKit
import AlkemioFFI
import Foundation
import SwiftUI
import XCTest

#if os(macOS)
import AppKit
#endif

private final class ADR0016DummySecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "adr0016-test-scope" }
}

private final class ADR0016DummyOAuth: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        OAuthCallbackPayload(code: "dummy", state: expectedState)
    }
}

@MainActor
final class ADR0016ActivityCanvasTests: XCTestCase {
    private static func makeSampleNotifications() -> [FfiAlkemioNotificationItem] {
        [
            FfiAlkemioNotificationItem(
                id: "notif-memo-1",
                category: "DOCUMENTS",
                kind: "DOCUMENT_MENTION",
                title: "Sofia Lind · Q3 Launch Plan",
                body: "Mentioned you in Q3 Launch Plan — ready for final review before Thursday's release cut.",
                actorName: "Sofia Lind",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "SL",
                actorAvatarColorIndex: 1,
                isRead: false,
                createdAtMs: 1_735_000_000_000,
                browserUrl: "https://alkem.io/memo/11111111-1111-1111-1111-111111111111",
                documentTarget: FfiNotificationDocumentTarget(
                    id: "11111111-1111-1111-1111-111111111111",
                    kind: .memo,
                    title: "Q3 Launch Plan",
                    url: "https://alkem.io/memo/11111111-1111-1111-1111-111111111111"
                ),
                briefingSection: .needsYou
            ),
            FfiAlkemioNotificationItem(
                id: "notif-board-2",
                category: "DOCUMENTS",
                kind: "DOCUMENT_UPDATED",
                title: "Marcus Chen · Sync Architecture Map",
                body: "Added offline CRDT journal flow diagram to Sync Architecture Map.",
                actorName: "Marcus Chen",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "MC",
                actorAvatarColorIndex: 2,
                isRead: false,
                createdAtMs: 1_734_995_000_000,
                browserUrl: "https://alkem.io/board/22222222-2222-2222-2222-222222222222",
                documentTarget: FfiNotificationDocumentTarget(
                    id: "22222222-2222-2222-2222-222222222222",
                    kind: .whiteboard,
                    title: "Sync Architecture Map",
                    url: "https://alkem.io/board/22222222-2222-2222-2222-222222222222"
                ),
                briefingSection: .moved
            ),
            FfiAlkemioNotificationItem(
                id: "notif-space-3",
                category: "SPACES",
                kind: "SPACE_UPDATE",
                title: "Elena Park · Product Engineering",
                body: "Posted a weekly status update summarizing v0.0.1 multi-platform release milestones and next steps for Activity triage.",
                actorName: "Elena Park",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "EP",
                actorAvatarColorIndex: 3,
                isRead: true,
                createdAtMs: 1_734_960_000_000,
                browserUrl: "https://alkem.io/spaces/product-engineering/updates/42",
                documentTarget: nil,
                briefingSection: .earlier
            ),
            FfiAlkemioNotificationItem(
                id: "notif-invite-4",
                category: "INVITATIONS",
                kind: "SPACE_INVITATION",
                title: "Liam O'Connor · Design Systems",
                body: "Invited you to collaborate in the Design Systems hub.",
                actorName: "Liam O'Connor",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "LO",
                actorAvatarColorIndex: 4,
                isRead: false,
                createdAtMs: 1_734_920_000_000,
                browserUrl: "https://alkem.io/spaces/design-systems/invitations",
                documentTarget: nil,
                briefingSection: .moved
            ),
        ]
    }

    private func makeStore() -> MessengerStore {
        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory.path,
            secureStore: ADR0016DummySecureStore(),
            oauthAuthorizer: ADR0016DummyOAuth()
        )
        store.alkemioNotifications = Self.makeSampleNotifications()
        store.alkemioNotificationsUnreadCount = 3
        return store
    }

    func testSectionOwnedColumn3PreservesChatAndActivitySelectionsIndependently() {
        let store = makeStore()
        store.selectRoom("!room-alpha:alkem.io")
        XCTAssertEqual(store.selectedRoomId, "!room-alpha:alkem.io")
        XCTAssertFalse(store.isActivitySectionActive)

        // Switching to Activity gives Column 3 to Activity while preserving Chats' selectedRoomId
        store.selectNavSection(.activity)
        XCTAssertTrue(store.isActivitySectionActive)
        XCTAssertEqual(store.selectedRoomId, "!room-alpha:alkem.io")
        XCTAssertNil(store.selectedNotificationId)

        // Select a notification in Activity
        store.selectNotification("notif-memo-1", startDwellTimer: false)
        XCTAssertEqual(store.selectedNotificationId, "notif-memo-1")

        // Switch back to Chats -> selectedRoomId still intact AND selectedNotificationId preserved
        store.selectNavSection(.chats)
        XCTAssertFalse(store.isActivitySectionActive)
        XCTAssertEqual(store.selectedRoomId, "!room-alpha:alkem.io")
        XCTAssertEqual(store.selectedNotificationId, "notif-memo-1")

        // Switch back to Activity -> selectedNotificationId restored
        store.selectNavSection(.activity)
        XCTAssertTrue(store.isActivitySectionActive)
        XCTAssertEqual(store.selectedNotificationId, "notif-memo-1")

        // Blocker #1: Interactively selecting a chat (e.g. Quick Switcher / push tap) while on
        // Activity switches back to `.chats` — even when selecting the already-selected room!
        store.selectRoom("!room-alpha:alkem.io")
        XCTAssertFalse(store.isActivitySectionActive)
        XCTAssertEqual(store.selectedNavSection, .chats)
        XCTAssertEqual(store.selectedRoomId, "!room-alpha:alkem.io")
    }

    func testMarkReadAndUnreadRollbackOnErrorAndAdoptServerUnreadCount() async {
        let store = makeStore()
        // Server returns authoritative unread count 1 (e.g. another device read one too)
        store.alkemioNotificationsMarkReadOverride = { _ in 1 }
        await store.markAlkemioNotificationRead(id: "notif-memo-1")
        XCTAssertTrue(store.alkemioNotifications[0].isRead)
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 1)

        // Failing mark-unread rolls back both isRead and unreadCount
        store.alkemioNotificationsMarkUnreadOverride = { _ in
            throw FfiError.Network(message: "offline")
        }
        await store.markAlkemioNotificationUnread(id: "notif-memo-1")
        XCTAssertTrue(store.alkemioNotifications[0].isRead, "Failed mark-unread must roll back isRead")
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 1, "Failed mark-unread must roll back unreadCount")
        XCTAssertNotNil(store.errorBanner)

        // Succeeding mark-unread adopts server unread count
        store.errorBanner = nil
        store.alkemioNotificationsMarkUnreadOverride = { _ in 4 }
        await store.markAlkemioNotificationUnread(id: "notif-memo-1")
        XCTAssertFalse(store.alkemioNotifications[0].isRead)
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 4)

        // Failing mark-read rolls back
        store.alkemioNotificationsMarkReadOverride = { _ in
            throw FfiError.Network(message: "offline")
        }
        await store.markAlkemioNotificationRead(id: "notif-memo-1")
        XCTAssertFalse(store.alkemioNotifications[0].isRead, "Failed mark-read must roll back isRead")
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 4, "Failed mark-read must roll back unreadCount")
    }

    func testFourFilterChipsFilterMentionsInvitationsUnreadAndAll() {
        let items = Self.makeSampleNotifications()
        XCTAssertEqual(AlkemioNotificationsFeedView.filteredItems(items, filter: .all).count, 4)
        XCTAssertEqual(AlkemioNotificationsFeedView.filteredItems(items, filter: .unread).map(\.id), ["notif-memo-1", "notif-board-2", "notif-invite-4"])
        XCTAssertEqual(AlkemioNotificationsFeedView.filteredItems(items, filter: .mentions).map(\.id), ["notif-memo-1"])
        XCTAssertEqual(AlkemioNotificationsFeedView.filteredItems(items, filter: .invitations).map(\.id), ["notif-invite-4"])
    }

    func testDwellTimerMarksReadAfterDelayAndCancelsOnSkimOrSectionLeave() async throws {
        let store = makeStore()
        var markedReadIds: [[String]] = []
        store.alkemioNotificationsMarkReadOverride = { ids in
            markedReadIds.append(ids)
            return 2
        }

        store.selectNavSection(.activity)

        // Skim: select notif-memo-1 with a 5s dwell timer, then immediately switch to notif-board-2
        // with a 60ms dwell timer -> notif-memo-1 MUST stay unread even under heavy CI VM jitter.
        store.notificationDwellDelayNs = 5_000_000_000
        store.selectNotification("notif-memo-1", startDwellTimer: true)
        store.notificationDwellDelayNs = 60_000_000
        store.selectNotification("notif-board-2", startDwellTimer: true)

        let dwellDeadline = Date().addingTimeInterval(2.0)
        while markedReadIds.isEmpty && Date() < dwellDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }

        XCTAssertFalse(store.alkemioNotifications[0].isRead, "Skimmed notification must NOT be marked read")
        XCTAssertTrue(store.alkemioNotifications[1].isRead, "Dwelled notification MUST be marked read")
        XCTAssertEqual(markedReadIds, [["notif-board-2"]])
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 2)

        // Leave Activity immediately before dwell completes -> notif-invite-4 MUST stay unread
        store.notificationDwellDelayNs = 150_000_000
        store.selectNotification("notif-invite-4", startDwellTimer: true)
        store.selectNavSection(.chats)
        try await Task.sleep(nanoseconds: 250_000_000)

        XCTAssertFalse(store.alkemioNotifications[3].isRead, "Leaving Activity must cancel pending dwell timer")
        XCTAssertEqual(markedReadIds.count, 1)
    }

    func testOpenNotificationMarksReadImmediatelyAndToggleUnreadWorks() async throws {
        let store = makeStore()
        store.notificationDwellDelayNs = 5_000_000_000 // 5s so dwell cannot fire during test
        var readCalls: [[String]] = []
        var unreadCalls: [[String]] = []
        store.alkemioNotificationsMarkReadOverride = { ids in
            readCalls.append(ids)
            return 2
        }
        store.alkemioNotificationsMarkUnreadOverride = { ids in
            unreadCalls.append(ids)
            return 3
        }
        var openedMemoIds: [String] = []
        store.onOpenDocumentWindow = { openedMemoIds.append($0) }

        store.selectNavSection(.activity)
        let memoItem = store.alkemioNotifications[0]

        // Opening target marks read immediately & opens native Memo window
        store.openNotificationTarget(memoItem, openInBrowser: { _ in }, forceBrowser: false)
        let openDeadline = Date().addingTimeInterval(1.0)
        while readCalls.isEmpty && Date() < openDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(openedMemoIds, ["11111111-1111-1111-1111-111111111111"])
        XCTAssertTrue(store.alkemioNotifications[0].isRead)
        XCTAssertEqual(readCalls, [["notif-memo-1"]])
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 2)

        // Toggle read -> unread (`M` shortcut / button)
        await store.toggleAlkemioNotificationRead(id: "notif-memo-1")
        XCTAssertFalse(store.alkemioNotifications[0].isRead)
        XCTAssertEqual(unreadCalls, [["notif-memo-1"]])
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 3)

        // Keyboard triage navigation
        store.selectNextNotification()
        XCTAssertEqual(store.selectedNotificationId, "notif-memo-1")
        store.selectNextNotification()
        XCTAssertEqual(store.selectedNotificationId, "notif-board-2")
        store.selectPreviousNotification()
        XCTAssertEqual(store.selectedNotificationId, "notif-memo-1")
        store.clearSelectedNotification()
        XCTAssertNil(store.selectedNotificationId)
    }

    func testCaptureADR0016VisualQABundle() throws {
        guard let outDir = ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_ADR0016_QA"], !outDir.isEmpty else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_ADR0016_QA=/path/to/dir to capture ADR-0016 Visual QA PNGs.")
        }
        #if os(macOS)
        let fm = FileManager.default
        try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        func renderPNG<V: View>(_ view: V, size: CGSize, appearance: NSAppearance.Name, filename: String) throws {
            let hosted = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            hosted.appearance = NSAppearance(named: appearance)
            hosted.frame = CGRect(origin: .zero, size: size)
            hosted.layoutSubtreeIfNeeded()
            guard let rep = hosted.bitmapImageRepForCachingDisplay(in: hosted.bounds) else {
                XCTFail("Failed to allocate bitmap rep for \(filename)")
                return
            }
            hosted.cacheDisplay(in: hosted.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(filename))
        }

        // Helper: populate and select a real chat room BEFORE switching to Activity so all desktop
        // QA screenshots prove zero stale chat-timeline leakage in Column 3 (ui-qa Blocker #6).
        func makeActivityStore(selectedNotification: String?) -> MessengerStore {
            let store = makeStore()
            store.sessionState = .signedIn
            store.rooms = [
                FfiRoomSummary(
                    id: "!room-alpha:alkem.io",
                    matrixRoomId: "!room-alpha:alkem.io",
                    kind: .group,
                    title: "Core Engineering",
                    topic: "Release engineering & architecture",
                    avatarMxc: nil,
                    avatarMonogram: "CE",
                    avatarColorIndex: 2,
                    unreadCount: 0,
                    highlightCount: 0,
                    lastMessageId: "$evt-1",
                    lastMessagePreview: "This chat timeline must NEVER leak into Activity Column 3.",
                    lastMessageTsMs: 1_735_000_000_000,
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
                    canKickBan: false,
                    canManageRoles: false,
                    canResetConversation: false,
                    activeCallId: nil,
                    activeCallParticipants: [],
                    activeCallMemberships: []
                ),
            ]
            store.selectRoom("!room-alpha:alkem.io")
            store.selectNavSection(.activity)
            store.selectNotification(selectedNotification, startDwellTimer: false)
            return store
        }

        // 1. Desktop 3-column Activity Empty Canvas (no selection, after having selected a chat!)
        let emptyStore = makeActivityStore(selectedNotification: nil)

        try renderPNG(
            MessengerShellView(store: emptyStore).preferredColorScheme(.light),
            size: CGSize(width: 1180, height: 720),
            appearance: .aqua,
            filename: "01-activity-empty-canvas-light.png"
        )
        try renderPNG(
            MessengerShellView(store: emptyStore).preferredColorScheme(.dark),
            size: CGSize(width: 1180, height: 720),
            appearance: .darkAqua,
            filename: "01-activity-empty-canvas-dark.png"
        )

        // 2. Desktop 3-column Activity Detail: Memo target
        let memoStore = makeActivityStore(selectedNotification: "notif-memo-1")

        try renderPNG(
            MessengerShellView(store: memoStore).preferredColorScheme(.light),
            size: CGSize(width: 1180, height: 720),
            appearance: .aqua,
            filename: "02-activity-detail-memo-light.png"
        )
        try renderPNG(
            MessengerShellView(store: memoStore).preferredColorScheme(.dark),
            size: CGSize(width: 1180, height: 720),
            appearance: .darkAqua,
            filename: "02-activity-detail-memo-dark.png"
        )

        // 3. Desktop 3-column Activity Detail: Space update
        let spaceStore = makeActivityStore(selectedNotification: "notif-space-3")

        try renderPNG(
            MessengerShellView(store: spaceStore).preferredColorScheme(.light),
            size: CGSize(width: 1180, height: 720),
            appearance: .aqua,
            filename: "03-activity-detail-space-light.png"
        )
        try renderPNG(
            MessengerShellView(store: spaceStore).preferredColorScheme(.dark),
            size: CGSize(width: 1180, height: 720),
            appearance: .darkAqua,
            filename: "03-activity-detail-space-dark.png"
        )

        // 4. Compact Phone Pushed Activity Detail Shell (393x852, single-row header with Back + icon actions)
        try renderPNG(
            ActivityDetailCanvasView(
                store: spaceStore,
                notificationId: "notif-space-3",
                isCompactPhone: true,
                onBack: {}
            )
            .preferredColorScheme(.light),
            size: CGSize(width: 393, height: 852),
            appearance: .aqua,
            filename: "04-activity-phone-detail-light.png"
        )
        try renderPNG(
            ActivityDetailCanvasView(
                store: spaceStore,
                notificationId: "notif-space-3",
                isCompactPhone: true,
                onBack: {}
            )
            .preferredColorScheme(.dark),
            size: CGSize(width: 393, height: 852),
            appearance: .darkAqua,
            filename: "04-activity-phone-detail-dark.png"
        )
        #endif
    }
}
