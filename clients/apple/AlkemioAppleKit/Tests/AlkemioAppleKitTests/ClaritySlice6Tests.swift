import AlkemioFFI
import Foundation
import XCTest

@testable import AlkemioAppleKit

private final class Slice6SecureStore: FfiSecureStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    func set(key: String, value: String) throws { values[key] = value }
    func get(key: String) throws -> String? { values[key] }
    func delete(key: String) throws { values.removeValue(forKey: key) }
    func writerScopeId() -> String? { nil }
}

private final class Slice6OAuthAuthorizer: OAuthAuthorizer {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        OAuthCallbackPayload(code: "test", state: expectedState)
    }
}

@MainActor
final class ClaritySlice6Tests: XCTestCase {

    private func makeStore() -> MessengerStore {
        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("alkemio-slice6-\(UUID().uuidString)")
                .path,
            secureStore: Slice6SecureStore(),
            oauthAuthorizer: Slice6OAuthAuthorizer()
        )
        store.sessionState = .signedIn
        return store
    }

    func testSingleCallSurfaceModeResolution() {
        let store = makeStore()
        XCTAssertEqual(store.callSurfaceMode, .hidden)

        store.activeCall = ActiveCallSession(
            roomId: "room-1",
            roomTitle: "Product Design",
            callId: "call-1",
            joinToken: "tok-1",
            isVideoInitial: true
        )
        store.showCallStage = true
        XCTAssertEqual(store.callSurfaceMode, .stage)

        store.showCallStage = false
        XCTAssertEqual(store.callSurfaceMode, .minimizedCard)

        store.activeCall = nil
        store.showCallStage = true
        XCTAssertEqual(store.callSurfaceMode, .hidden)
    }

    func testCallParticipantNameNormalizationAndGridColumns() {
        XCTAssertEqual(normalizeCallParticipantName(rawName: "You", isLocal: true), "You")
        XCTAssertEqual(normalizeCallParticipantName(rawName: "Elena Vance", isLocal: true), "You")
        XCTAssertEqual(normalizeCallParticipantName(rawName: "Marcus Chen", isLocal: false), "Marcus Chen")

        XCTAssertEqual(computeCallGridColumns(participantCount: 1, layoutMode: .grid), 1)
        XCTAssertEqual(computeCallGridColumns(participantCount: 2, layoutMode: .grid), 2)
        XCTAssertEqual(computeCallGridColumns(participantCount: 4, layoutMode: .grid), 2)
        XCTAssertGreaterThanOrEqual(computeCallGridColumns(participantCount: 6, layoutMode: .grid), 3)

        XCTAssertEqual(formatCallElapsedDuration(elapsedSecs: 65), "01:05")
        XCTAssertEqual(formatCallElapsedDuration(elapsedSecs: 3661), "1:01:01")
    }

    func testAiChatCallGatingAndScreenShareCapabilities() {
        XCTAssertFalse(canStartCallInRoom(roomKind: .direct, peerIsAi: true))
        XCTAssertTrue(canStartCallInRoom(roomKind: .direct, peerIsAi: false))
        XCTAssertTrue(canStartCallInRoom(roomKind: .group, peerIsAi: false))

        let textFps = screenShareTargetFps(optimization: .sharpText)
        let motionFps = screenShareTargetFps(optimization: .smoothVideo)
        XCTAssertGreaterThan(motionFps, textFps)

        let caps = ScreenSharePickerSheet.platformCapabilities
        #if os(macOS)
        XCTAssertTrue(caps.canEnumerateDisplays)
        XCTAssertTrue(caps.canEnumerateWindows)
        XCTAssertTrue(caps.canCaptureSystemAudio)
        XCTAssertTrue(caps.canToggleCursor)
        XCTAssertFalse(caps.usesSystemPickerPortal)
        #else
        XCTAssertTrue(caps.usesSystemPickerPortal)
        #endif
    }

    func testRustBackedEmojiCatalogAndShortcodeDetection() {
        let catalog = EmojiCatalog.shared
        XCTAssertGreaterThan(catalog.all.count, 500)

        let rocketHits = catalog.search(query: "rocket", limit: 10)
        XCTAssertTrue(rocketHits.contains(where: { $0.emoji == "🚀" }))

        let match = EmojiCatalog.trailingShortcodeQuery(in: "Ship it :roc")
        XCTAssertEqual(match?.query, "roc")

        XCTAssertNil(EmojiCatalog.trailingShortcodeQuery(in: "Check https://alkem.io"))
    }

    func testRustBackedMentionParserAndReplacementText() {
        let query = MentionParser.trailingMentionQuery(in: "Hello @Mar")
        XCTAssertEqual(query?.query, "Mar")
        XCTAssertNil(MentionParser.trailingMentionQuery(in: "email test@example.com"))

        let members = [
            FfiRoomMember(
                actorId: "actor-me",
                matrixUserId: "@me:alkem.io",
                displayName: "Elena Vance",
                avatarMxc: nil,
                avatarMonogram: "EV",
                avatarColorIndex: 0,
                role: .admin,
                presence: .online
            ),
            FfiRoomMember(
                actorId: "actor-marcus",
                matrixUserId: "@marcus:alkem.io",
                displayName: "Marcus Chen",
                avatarMxc: nil,
                avatarMonogram: "MC",
                avatarColorIndex: 1,
                role: .member,
                presence: .online
            ),
        ]
        let hits = MentionParser.candidates(
            for: "Mar",
            members: members,
            myActorId: "actor-me",
            allowRoomMention: true
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.insertLabel, "Marcus Chen")

        if let boldQuery = MentionParser.trailingMentionQuery(in: "**@Mar"),
           let first = hits.first
        {
            XCTAssertEqual(
                MentionParser.replacementText(for: first, in: "**@Mar", query: boldQuery),
                "@Marcus Chen"
            )
        } else {
            XCTFail("Expected bold mention query to match")
        }
    }

    func testRichThreadSubtitleAndSharedMediaHelpers() {
        XCTAssertEqual(
            InspectorView.threadSubtitle(chatTitle: "Product Design", replyCount: 1),
            "in Product Design · 1 reply"
        )
        XCTAssertEqual(
            InspectorView.threadSubtitle(chatTitle: "Product Design", replyCount: 3),
            "in Product Design · 3 replies"
        )
        XCTAssertEqual(inferMimeTypeFromFilename(filename: "diagram.png"), "image/png")
        XCTAssertEqual(mediaKindForMime(mime: "image/png"), .image)
        XCTAssertFalse(formatFileSizeLabel(bytes: 2_400_000).isEmpty)
    }

    func testMentionParserCandidatesHandlesDuplicateActorIdsWithoutCrashing() {
        let duplicatedMembers = [
            FfiRoomMember(
                actorId: "actor-dup",
                matrixUserId: "@marcus:alkem.io",
                displayName: "Marcus Old",
                avatarMxc: nil,
                avatarMonogram: "MO",
                avatarColorIndex: 1,
                role: .member,
                presence: .offline
            ),
            FfiRoomMember(
                actorId: "actor-dup",
                matrixUserId: "@marcus:alkem.io",
                displayName: "Marcus Chen",
                avatarMxc: nil,
                avatarMonogram: "MC",
                avatarColorIndex: 1,
                role: .member,
                presence: .online
            ),
        ]
        let hits = MentionParser.candidates(
            for: "Mar",
            members: duplicatedMembers,
            myActorId: "actor-me",
            allowRoomMention: false
        )
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits.first?.insertLabel, "Marcus Chen")
    }
}
