import AlkemioFFI
import XCTest
@testable import AlkemioAppleKit

@MainActor
final class WPM4aTests: XCTestCase {
    func testClarityBreakpointsAcrossPhoneAndIPadWidths() {
        XCTAssertEqual(ClarityBreakpoint.forWidth(375), .compact)
        XCTAssertEqual(ClarityBreakpoint.forWidth(393), .compact)
        XCTAssertEqual(ClarityBreakpoint.forWidth(599.9), .compact)
        XCTAssertFalse(ClarityBreakpoint.compact.usesSlideOverInspector)

        XCTAssertEqual(ClarityBreakpoint.forWidth(600), .medium)
        XCTAssertEqual(ClarityBreakpoint.forWidth(768), .medium)
        XCTAssertEqual(ClarityBreakpoint.forWidth(839.9), .medium)
        XCTAssertTrue(ClarityBreakpoint.medium.usesSlideOverInspector)

        XCTAssertEqual(ClarityBreakpoint.forWidth(840), .expanded)
        XCTAssertEqual(ClarityBreakpoint.forWidth(1024), .expanded)
        XCTAssertEqual(ClarityBreakpoint.forWidth(1099.9), .expanded)
        XCTAssertTrue(ClarityBreakpoint.expanded.usesSlideOverInspector)

        XCTAssertEqual(ClarityBreakpoint.forWidth(1100), .wide)
        XCTAssertEqual(ClarityBreakpoint.forWidth(1194), .wide)
        XCTAssertEqual(ClarityBreakpoint.forWidth(1366), .wide)
        XCTAssertFalse(ClarityBreakpoint.wide.usesSlideOverInspector)
    }

    func testChatListSwipeModeDefaultsAndPersists() {
        let suiteName = "net.antst.alkemio.tests.wpm4a.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Expected isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(ChatListSwipeMode.load(from: defaults), .chatActions)

        ChatListSwipeMode.switchFolders.save(to: defaults)
        XCTAssertEqual(ChatListSwipeMode.load(from: defaults), .switchFolders)

        ChatListSwipeMode.chatActions.save(to: defaults)
        XCTAssertEqual(ChatListSwipeMode.load(from: defaults), .chatActions)
    }

    func testDeterministicAvatarPaletteIndexIsStableAndBounded() {
        let samples = [
            "",
            "actor-alice",
            "actor-marcus",
            "room-product-design",
            "room-release-v2",
            "emoji-🚀-room",
        ]
        for key in samples {
            let first = ClarityAvatarPalette.colorIndex(for: key)
            let second = ClarityAvatarPalette.colorIndex(for: key)
            XCTAssertEqual(first, second, "FNV-1a index must be deterministic across calls for \(key)")
            XCTAssertTrue((0..<8).contains(first), "Index must be in 0..<8, got \(first)")
        }
    }

    func testMobileRootTabsAreChatsSpacesActivityAndSettings() {
        XCTAssertEqual(MobileRootTab.allCases, [.chats, .spaces, .activity, .settings])
        XCTAssertEqual(MobileRootTab.allCases.count, 4)
    }

    func testReadByPopoverHeightFitsOneToEightRowsAndClampsAboveEight() {
        let h1 = ReadByPopoverView.preferredHeight(readerCount: 1)
        let h3 = ReadByPopoverView.preferredHeight(readerCount: 3)
        let h8 = ReadByPopoverView.preferredHeight(readerCount: 8)
        let h20 = ReadByPopoverView.preferredHeight(readerCount: 20)
        XCTAssertLessThan(h1, h3)
        XCTAssertLessThan(h3, h8)
        XCTAssertEqual(h8, h20, "ReadByPopoverView height must clamp at 8 rows and scroll beyond 8")
    }

    func testSidebarWidthClampingPreservesValidValuesAndBoundsOutliers() {
        XCTAssertEqual(
            MessengerShellView.clampedSidebarWidth(300),
            300
        )
        XCTAssertEqual(
            MessengerShellView.clampedSidebarWidth(50),
            ClarityTokens.Layout.sidebarMinWidth
        )
        XCTAssertEqual(
            MessengerShellView.clampedSidebarWidth(900),
            ClarityTokens.Layout.sidebarMaxWidth
        )
        XCTAssertEqual(
            MessengerShellView.clampedSidebarWidth(.nan),
            ClarityTokens.Layout.sidebarDefaultWidth
        )
    }

    func testFolderReorderingSupportsBuiltInsAndCustomFolders() {
        let initial = ["all", "unread", "people", "groups", "f-launch", "f-design"]
        let movedCustomFirst = FolderStripView.reorderedFolderIds(
            allFolderIds: initial,
            movingId: "f-launch",
            targetId: "all"
        )
        XCTAssertEqual(movedCustomFirst, ["f-launch", "all", "unread", "people", "groups", "f-design"])

        let movedBuiltInAll = FolderStripView.reorderedFolderIds(
            allFolderIds: initial,
            movingId: "all",
            targetId: "groups"
        )
        XCTAssertEqual(movedBuiltInAll, ["unread", "people", "groups", "all", "f-launch", "f-design"])

        XCTAssertNil(FolderStripView.reorderedFolderIds(allFolderIds: initial, movingId: "all", targetId: "all"))
    }

    func testRestoreLastSelectedFolderOnRestartAndFallbackWhenHiddenOrMissing() {
        let suiteName = "net.antst.alkemio.tests.folder-restore.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            XCTFail("Expected isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-folder-restore-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = MessengerStore(
            dataDir: tempDir.path,
            secureStore: WPM4aInMemorySecureStore(),
            oauthAuthorizer: WPM4aNoopOAuthAuthorizer()
        )
        store.chatFolders = [
            FfiChatFolderSummary(folder: FfiChatFolder(id: "f-launch", kind: .custom, title: "Launch", iconEmoji: "🚀", position: 0, isHidden: false, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "all", kind: .all, title: "All", iconEmoji: nil, position: 1, isHidden: false, showsUnreadCount: false), chatCount: 6, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 0),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "groups", kind: .groups, title: "Groups", iconEmoji: nil, position: 2, isHidden: false, showsUnreadCount: true), chatCount: 2, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0),
        ]
        // Verify visibleChatFolders respects custom position ahead of built-in "all"
        XCTAssertEqual(store.visibleChatFolders.map(\.folder.id), ["f-launch", "all", "groups"])

        // 1. Restore saved custom folder
        store.persistLastSelectedFolderId("f-launch", to: defaults)
        XCTAssertTrue(store.restoreLastSelectedFolderIfNeeded(from: defaults))
        XCTAssertEqual(store.selectedFolderId, "f-launch")

        // 2. Fallback to All when saved folder no longer exists or is hidden
        let store2 = MessengerStore(
            dataDir: tempDir.path,
            secureStore: WPM4aInMemorySecureStore(),
            oauthAuthorizer: WPM4aNoopOAuthAuthorizer()
        )
        store2.chatFolders = [
            FfiChatFolderSummary(folder: FfiChatFolder(id: "all", kind: .all, title: "All", iconEmoji: nil, position: 0, isHidden: false, showsUnreadCount: false), chatCount: 6, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 0),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "f-launch", kind: .custom, title: "Launch", iconEmoji: "🚀", position: 1, isHidden: true, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0),
        ]
        XCTAssertFalse(store2.restoreLastSelectedFolderIfNeeded(from: defaults))
        XCTAssertNil(store2.selectedFolderId)
        XCTAssertEqual(store2.selectedFilter, .all)
    }
}

private final class WPM4aInMemorySecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "wpm4a-tests" }
}

private final class WPM4aNoopOAuthAuthorizer: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        throw NSError(domain: "WPM4aTests", code: 1)
    }
}
