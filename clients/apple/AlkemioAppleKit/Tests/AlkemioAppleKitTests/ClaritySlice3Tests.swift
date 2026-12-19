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
