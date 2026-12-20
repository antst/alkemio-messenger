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

    func testMobileRootTabsAreStrictlyChatsAndSettings() {
        XCTAssertEqual(MobileRootTab.allCases, [.chats, .settings])
        XCTAssertEqual(MobileRootTab.allCases.count, 2)
    }
}
