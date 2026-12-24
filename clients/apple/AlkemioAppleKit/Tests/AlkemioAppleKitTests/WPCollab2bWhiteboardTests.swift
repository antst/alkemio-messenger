@testable import AlkemioAppleKit
import AlkemioFFI
import CoreGraphics
import Foundation
import SwiftUI
import XCTest

#if os(macOS)
import AppKit
#endif

private final class InMemoryBoardSessionMock: FfiBoardSessionProtocol, @unchecked Sendable {
    let sid: String
    let docId: String
    var currentStatus: CollabStatus
    var queuedFrames: [BoardFrame]
    var lastFrame: BoardFrame
    var parkCount: Int = 0
    var takeFrameCount: Int = 0
    var followCalls: [UInt64?] = []
    var fitSceneCount: Int = 0
    var fitFrameCalls: [String] = []
    var exportPdfCalls: [String?] = []
    var exportSvgCalls: [String?] = []
    var viewportCalls: [BoardRect] = []
    var closeCount: Int = 0

    init(
        sessionId: String = "board-sess-1",
        documentId: String = "22222222-2222-2222-2222-222222222222",
        status: CollabStatus,
        initialFrame: BoardFrame
    ) {
        self.sid = sessionId
        self.docId = documentId
        self.currentStatus = status
        self.queuedFrames = [initialFrame]
        self.lastFrame = initialFrame
    }

    func sessionId() -> String { sid }
    func documentId() -> String { docId }
    func status() throws -> CollabStatus { currentStatus }
    func takeFrame(sinceRev: UInt64?) throws -> BoardFrame {
        takeFrameCount += 1
        if !queuedFrames.isEmpty {
            lastFrame = queuedFrames.removeFirst()
        }
        return lastFrame
    }
    func setViewport(rect: BoardRect) throws { viewportCalls.append(rect) }
    func setPointer(point: BoardPoint?, button: BoardPointerButton, tool: BoardPointerTool) throws {}
    func follow(id: UInt64?) throws { followCalls.append(id) }
    func fitScene() throws { fitSceneCount += 1 }
    func fitFrame(id: String) throws { fitFrameCalls.append(id) }
    func exportSvg(id: String?) throws -> String {
        exportSvgCalls.append(id)
        return "<svg xmlns=\"http://www.w3.org/2000/svg\"></svg>"
    }
    func exportPdf(id: String?) async throws -> Data {
        exportPdfCalls.append(id)
        return Data("%PDF-1.4".utf8)
    }
    func resolveAsset(storageId: String, size: BoardImageSize) async throws -> String {
        throw FfiError.NotFound(message: "unused")
    }
    func park() throws { parkCount += 1 }
    func retry() throws {}
    func discardLocalEdits() throws {}
    func reloadSaved() throws {}
    func closeWindow() throws { closeCount += 1 }
    func pointerBatch(samples: [BoardPointerSample], camera: BoardCamera) throws {}
    func command(command: BoardCommand) throws {}
    func sendReaction(emoji: String, x: Double, y: Double) throws {}
    func startTimer(durationSecs: UInt32) throws {}
    func cancelTimer() throws {}
    func uploadBoardImage(input: BoardImageUpload) async throws -> String { "img-1" }
    func exportExcalidrawJson() async throws -> String { "{}" }
    func minimap() throws -> BoardMinimap { BoardMinimap(sceneBounds: nil, viewport: nil, items: []) }
    func findText(query: String) throws -> [BoardSearchHit] { [] }
    func fitElement(id: String) throws {}
}

@MainActor
final class WPCollab2bWhiteboardTests: XCTestCase {
    private static func repoRootURL() -> URL {
        // .../clients/apple/AlkemioAppleKit/Tests/AlkemioAppleKitTests/WPCollab2bWhiteboardTests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func fixtureData(_ name: String) throws -> Data {
        let url = repoRootURL()
            .appendingPathComponent("crates/alkemio-collab/tests/fixtures")
            .appendingPathComponent(name)
        return try Data(contentsOf: url)
    }

    // MARK: - Golden AKDL v1 & v2 Decoding + CGPattern Rendering

    func testDecodeGoldenAKDLv1AndV2FixturesAndRenderToCoreGraphics() throws {
        // 1. Golden AKDL v1 fixture (all v1 ops + non-ASCII text run)
        let v1Bytes = try Self.fixtureData("akdl.v1")
        let v1Stream = try AKDLDecoder.decode(v1Bytes)
        XCTAssertEqual(v1Stream.version, 1)
        XCTAssertFalse(v1Stream.ops.isEmpty)
        XCTAssertTrue(v1Stream.ops.contains { if case .pathBegin = $0 { return true }; return false })
        XCTAssertTrue(v1Stream.ops.contains { if case .fill = $0 { return true }; return false })
        XCTAssertTrue(v1Stream.ops.contains { if case .stroke = $0 { return true }; return false })
        XCTAssertTrue(v1Stream.ops.contains { if case .textLine = $0 { return true }; return false })
        XCTAssertTrue(v1Stream.ops.contains { if case .image = $0 { return true }; return false })
        XCTAssertTrue(v1Stream.ops.contains { if case .placeholder = $0 { return true }; return false })

        // 2. Golden AKDL v2 pattern fixture (`TILE_FILL` tag 12 rendered via native CGPattern)
        let v2Bytes = try Self.fixtureData("akdl-pattern.v2")
        let v2Stream = try AKDLDecoder.decode(v2Bytes)
        XCTAssertEqual(v2Stream.version, 2)
        XCTAssertTrue(v2Stream.ops.contains { if case .tileFill = $0 { return true }; return false })

        // 3. Render both streams into a 256x256 RGBA CGContext (flipped top-down) and assert pixels drawn
        for ops in [v1Stream.ops, v2Stream.ops] {
            var pixels = [UInt8](repeating: 0, count: 256 * 256 * 4)
            let ctx = CGContext(
                data: &pixels,
                width: 256,
                height: 256,
                bitsPerComponent: 8,
                bytesPerRow: 256 * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.translateBy(x: 0, y: 256)
            ctx.scaleBy(x: 1, y: -1)
            AKDLRenderer.execute(ops: ops, in: ctx, images: [:])
            let nonZero = pixels.contains { $0 != 0 }
            XCTAssertTrue(nonZero, "Expected AKDL render to produce visible pixels")
        }
    }

    func testWhiteboardSessionIncrementalUpsertRemoveParkFollowAndExports() async throws {
        let v2Bytes = try Self.fixtureData("akdl-pattern.v2")
        let item1 = BoardDrawItem(
            id: "rect-1",
            epoch: 1,
            x: 40,
            y: 40,
            width: 180,
            height: 110,
            angle: 0,
            bounds: BoardRect(x: 40, y: 40, width: 180, height: 110),
            opacity: 1.0,
            clip: nil,
            layer: .base,
            ops: v2Bytes
        )
        let frame1 = BoardFrame(
            rev: 1,
            full: true,
            upserts: [item1],
            removes: [],
            order: ["rect-1"],
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 0, y: 0, width: 400, height: 300),
            frames: [BoardFrameInfo(id: "frame-1", name: "Overview", x: 0, y: 0, width: 400, height: 300)],
            overlay: BoardOverlay(
                cursors: [
                    BoardCursor(
                        clientId: 7,
                        displayName: "Sofia Lind",
                        color: "#0B7285",
                        x: 120,
                        y: 90,
                        button: .up,
                        tool: .pointer,
                        viewportBounds: nil,
                        isFollowed: false,
                        selectedElementIds: []
                    ),
                ],
                laserTrails: [],
                timer: BoardTimer(startedBy: "Sofia Lind", remainingSeconds: 185),
                frameLabels: [BoardFrameInfo(id: "frame-1", name: "Overview", x: 0, y: 0, width: 400, height: 300)],
                presenter: 7
            ),
            cameraRequest: nil,
            effects: [],
            assetRequests: []
        )
        let liveStatus = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: false,
            viewOnly: true,
            hasUnsavedEdits: false,
            users: 2
        )
        let mock = InMemoryBoardSessionMock(status: liveStatus, initialFrame: frame1)
        let session = WhiteboardDocumentSession(
            documentId: mock.docId,
            fallbackTitle: "Sync Architecture Map",
            initialStatus: liveStatus,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Test Viewer", color: "#0B7285") }
        )

        // Full pull + park()
        session.refreshFromSession(full: true)
        XCTAssertEqual(session.itemOrder, ["rect-1"])
        XCTAssertNotNil(session.decodedOpsById["rect-1"])
        XCTAssertEqual(mock.parkCount, 1)

        // Delta frame: upsert item2, remove rect-1, apply cameraRequest
        let item2 = BoardDrawItem(
            id: "note-2",
            epoch: 2,
            x: 240,
            y: 60,
            width: 140,
            height: 80,
            angle: 0,
            bounds: BoardRect(x: 240, y: 60, width: 140, height: 80),
            opacity: 1.0,
            clip: nil,
            layer: .lifted,
            ops: v2Bytes
        )
        let delta = BoardFrame(
            rev: 2,
            full: false,
            upserts: [item2],
            removes: ["rect-1"],
            order: ["note-2"],
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 200, y: 40, width: 220, height: 140),
            frames: frame1.frames,
            overlay: frame1.overlay,
            cameraRequest: .fitRect(rect: BoardRect(x: 200, y: 40, width: 220, height: 140)),
            effects: [.reaction(emoji: "🔥", x: 260, y: 80, senderName: "Sofia Lind", color: "#0B7285")],
            assetRequests: []
        )
        mock.queuedFrames.append(delta)
        session.refreshFromSession()
        XCTAssertEqual(session.itemOrder, ["note-2"])
        XCTAssertNil(session.itemsById["rect-1"])
        XCTAssertEqual(session.floatingReactions.count, 1)
        XCTAssertEqual(mock.parkCount, 2)

        // Follow Presenter + cancel on resetZoom / fitToScene + follow-ended toast on peer disconnect
        session.follow(clientId: 7)
        XCTAssertEqual(session.followedClientId, 7)
        XCTAssertEqual(mock.followCalls, [7])
        session.resetZoom()
        XCTAssertNil(session.followedClientId)
        XCTAssertEqual(mock.followCalls, [7, nil])

        // Re-follow peer 7, then peer 7 leaves -> shows ClarityStrings.boardFollowEnded toast
        session.follow(clientId: 7)
        let peerLeftFrame = BoardFrame(
            rev: 3,
            full: false,
            upserts: [],
            removes: [],
            order: nil,
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 200, y: 40, width: 220, height: 140),
            frames: frame1.frames,
            overlay: BoardOverlay(cursors: [], laserTrails: [], timer: nil, frameLabels: [], presenter: nil),
            cameraRequest: nil,
            effects: [],
            assetRequests: []
        )
        mock.queuedFrames.append(peerLeftFrame)
        session.refreshFromSession()
        XCTAssertNil(session.followedClientId)
        XCTAssertEqual(
            session.toastMessage,
            ClarityStrings.boardFollowEnded.replacingOccurrences(of: "{name}", with: "Sofia Lind")
        )

        // browserUrl rejects hostless URLs
        let hostlessSession = WhiteboardDocumentSession(
            documentId: "hostless",
            fallbackUrl: "https://",
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Test", color: "#0B7285") }
        )
        XCTAssertNil(hostlessSession.browserUrl)

        // Exports: default PDF (nil), frame PDF ("frame-1"), and SVG (nil)
        _ = await session.exportPdf(frameId: nil)
        _ = await session.exportPdf(frameId: "frame-1")
        _ = session.exportSvg(frameId: nil)
        XCTAssertEqual(mock.exportPdfCalls, [nil, "frame-1"])
        XCTAssertEqual(mock.exportSvgCalls, [nil])

        session.closeWindowNow()
        XCTAssertEqual(mock.closeCount, 1)
    }

    func testAKDLDecoderStrictValidationRejectsMalformedAndHostileStreams() {
        // 1. Bad magic
        XCTAssertThrowsError(try AKDLDecoder.decode(Data("NOPE\u{01}\u{00}".utf8))) { err in
            XCTAssertEqual(err as? AKDLError, .invalidMagic)
        }
        // 2. Versions 0 & 3
        XCTAssertThrowsError(try AKDLDecoder.decode(Self.buildAKDL(version: 0) { _ in })) { err in
            XCTAssertEqual(err as? AKDLError, .unsupportedVersion(0))
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(Self.buildAKDL(version: 3) { _ in })) { err in
            XCTAssertEqual(err as? AKDLError, .unsupportedVersion(3))
        }
        // 3. Tag 12 (TILE_FILL) in v1
        let tileInV1 = Self.buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
            d.append(12); d.append(contentsOf: [0, 0, 0, 255])
            Self.appendF64(&d, 10); Self.appendF64(&d, 0); Self.appendF64(&d, 1); Self.appendF64(&d, 5); Self.appendF64(&d, 5); d.append(0)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(tileInV1)) { err in
            XCTAssertEqual(err as? AKDLError, .unknownTag(12))
        }
        // 4. Truncation & hostile dash count / string length
        XCTAssertThrowsError(try AKDLDecoder.decode(Data([0x41, 0x4B, 0x44]))) { err in
            XCTAssertEqual(err as? AKDLError, .truncated)
        }
        let hostileDash = Self.buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
            d.append(8); d.append(contentsOf: [0, 0, 0, 255]); Self.appendF64(&d, 1.0); d.append(0); d.append(0)
            Self.appendU32(&d, 0xFFFF_FFFF)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(hostileDash)) { err in
            XCTAssertEqual(err as? AKDLError, .truncated)
        }
        let hostileString = Self.buildAKDL(version: 1) { d in
            d.append(9); Self.appendU16(&d, 1); Self.appendF64(&d, 12); d.append(contentsOf: [0, 0, 0, 255])
            Self.appendF64(&d, 0); Self.appendF64(&d, 0); Self.appendF64(&d, 10); d.append(0)
            Self.appendU32(&d, 0x7FFF_FFFF)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(hostileString)) { err in
            XCTAssertEqual(err as? AKDLError, .truncated)
        }
        // 5. Invalid UTF-8
        let badUtf8 = Self.buildAKDL(version: 1) { d in
            d.append(9); Self.appendU16(&d, 1); Self.appendF64(&d, 12); d.append(contentsOf: [0, 0, 0, 255])
            Self.appendF64(&d, 0); Self.appendF64(&d, 0); Self.appendF64(&d, 10); d.append(0)
            Self.appendU32(&d, 2); d.append(contentsOf: [0xFF, 0xFE])
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(badUtf8)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidUtf8)
        }
        // 6. Out-of-range enums: image flags > 3 & zigzag > 1
        let badImageFlags = Self.buildAKDL(version: 1) { d in
            d.append(10); Self.appendString(&d, "f1")
            Self.appendF64(&d, 0); Self.appendF64(&d, 0); Self.appendF64(&d, 10); Self.appendF64(&d, 10)
            Self.appendF64(&d, 0); Self.appendF64(&d, 0); Self.appendF64(&d, 1); Self.appendF64(&d, 1)
            d.append(4) // invalid flags (> 3)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(badImageFlags)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidEnumValue(tag: 10, value: 4))
        }
        let badZigzag = Self.buildAKDL(version: 2) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
            d.append(12); d.append(contentsOf: [0, 0, 0, 255])
            Self.appendF64(&d, 10); Self.appendF64(&d, 0); Self.appendF64(&d, 1); Self.appendF64(&d, 5); Self.appendF64(&d, 5)
            d.append(2) // invalid zigzag (> 1)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(badZigzag)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidEnumValue(tag: 12, value: 2))
        }
        // 7. Path state machine violations
        let moveWithoutBegin = Self.buildAKDL(version: 1) { d in
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(moveWithoutBegin)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidPathState(tag: 2))
        }
        let lineBeforeMove = Self.buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(3); Self.appendF64(&d, 10); Self.appendF64(&d, 10)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(lineBeforeMove)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidPathState(tag: 3))
        }
        let fillAfterTextReset = Self.buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
            d.append(9); Self.appendU16(&d, 1); Self.appendF64(&d, 12); d.append(contentsOf: [0, 0, 0, 255])
            Self.appendF64(&d, 0); Self.appendF64(&d, 0); Self.appendF64(&d, 10); d.append(0); Self.appendString(&d, "hi")
            d.append(7); d.append(contentsOf: [0, 0, 0, 255])
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(fillAfterTextReset)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidPathState(tag: 7))
        }
        // 8. Non-finite coordinates, negative dimensions & rect overflow
        let nanMove = Self.buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, .nan); Self.appendF64(&d, 0)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(nanMove)) { err in
            XCTAssertEqual(err as? AKDLError, .nonFiniteValue)
        }
        let negStroke = Self.buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
            d.append(8); d.append(contentsOf: [0, 0, 0, 255]); Self.appendF64(&d, -1.0); d.append(0); d.append(0); Self.appendU32(&d, 0); Self.appendF64(&d, 0)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(negStroke)) { err in
            XCTAssertEqual(err as? AKDLError, .negativeDimension)
        }
        let overflowRect = Self.buildAKDL(version: 1) { d in
            d.append(11); d.append(0)
            Self.appendF64(&d, Double.greatestFiniteMagnitude); Self.appendF64(&d, 0)
            Self.appendF64(&d, Double.greatestFiniteMagnitude); Self.appendF64(&d, 10)
            Self.appendString(&d, "overflow")
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(overflowRect)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidRectangle)
        }
        // 9. Tile geometry checks
        let badTileWidth = Self.buildAKDL(version: 2) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 0); Self.appendF64(&d, 0)
            d.append(12); d.append(contentsOf: [0, 0, 0, 255])
            Self.appendF64(&d, 10); Self.appendF64(&d, 0); Self.appendF64(&d, 12); Self.appendF64(&d, 5); Self.appendF64(&d, 5); d.append(0)
        }
        XCTAssertThrowsError(try AKDLDecoder.decode(badTileWidth)) { err in
            XCTAssertEqual(err as? AKDLError, .invalidTileGeometry)
        }
    }

    // MARK: - AKDL Binary Builder Helper for Rich Synthetic QA Scene

    private static func buildAKDL(version: UInt16 = 2, _ write: (inout Data) -> Void) -> Data {
        var d = Data([0x41, 0x4B, 0x44, 0x4C]) // "AKDL"
        d.append(UInt8(version & 0xFF))
        d.append(UInt8((version >> 8) & 0xFF))
        write(&d)
        return d
    }

    private static func appendF64(_ d: inout Data, _ v: Double) {
        var bits = v.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { d.append(contentsOf: $0) }
    }

    private static func appendU32(_ d: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func appendU16(_ d: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func appendString(_ d: inout Data, _ s: String) {
        let utf8 = Array(s.utf8)
        appendU32(&d, UInt32(utf8.count))
        d.append(contentsOf: utf8)
    }

    private static func makeSyntheticQABoardFrame() throws -> BoardFrame {
        let patternBytes = try Self.fixtureData("akdl-pattern.v2")

        // 1. Frame border
        let frameOps = buildAKDL(version: 1) { d in
            d.append(1); d.append(0) // PATH_BEGIN nonzero
            d.append(2); appendF64(&d, 0); appendF64(&d, 0)
            d.append(3); appendF64(&d, 680); appendF64(&d, 0)
            d.append(3); appendF64(&d, 680); appendF64(&d, 420)
            d.append(3); appendF64(&d, 0); appendF64(&d, 420)
            d.append(6) // CLOSE
            d.append(8); d.append(contentsOf: [148, 163, 184, 180]); appendF64(&d, 1.5); d.append(1); d.append(1); appendU32(&d, 2); appendF64(&d, 8); appendF64(&d, 6); appendF64(&d, 0)
        }

        // 2. Cross-hatched teal rectangle (AKDL v2 `TILE_FILL` tag 12 rendered via native clipped `CGPattern`)
        let hatchedOps = buildAKDL(version: 2) { d in
            d.append(1); d.append(0) // PATH_BEGIN nonzero
            d.append(2); appendF64(&d, 12); appendF64(&d, 0)
            d.append(3); appendF64(&d, 208); appendF64(&d, 0)
            d.append(4); appendF64(&d, 220); appendF64(&d, 0); appendF64(&d, 220); appendF64(&d, 12)
            d.append(3); appendF64(&d, 220); appendF64(&d, 108)
            d.append(4); appendF64(&d, 220); appendF64(&d, 120); appendF64(&d, 208); appendF64(&d, 120)
            d.append(3); appendF64(&d, 12); appendF64(&d, 120)
            d.append(4); appendF64(&d, 0); appendF64(&d, 120); appendF64(&d, 0); appendF64(&d, 108)
            d.append(3); appendF64(&d, 0); appendF64(&d, 12)
            d.append(4); appendF64(&d, 0); appendF64(&d, 0); appendF64(&d, 12); appendF64(&d, 0)
            d.append(6) // CLOSE
            // Tag 12 pass 1: hachure (-45 deg)
            d.append(12)
            d.append(contentsOf: [11, 114, 133, 85])
            appendF64(&d, 14.0)
            appendF64(&d, -Double.pi / 4.0)
            appendF64(&d, 1.5)
            appendF64(&d, 7.0)
            appendF64(&d, 7.0)
            d.append(0)
            // Tag 12 pass 2: cross-hatch (+45 deg)
            d.append(12)
            d.append(contentsOf: [11, 114, 133, 60])
            appendF64(&d, 14.0)
            appendF64(&d, Double.pi / 4.0)
            appendF64(&d, 1.25)
            appendF64(&d, 7.0)
            appendF64(&d, 7.0)
            d.append(0)
            // Crisp border stroke
            d.append(8); d.append(contentsOf: [11, 114, 133, 255]); appendF64(&d, 2.0); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            // Label
            d.append(9); appendU16(&d, 1); appendF64(&d, 17); d.append(contentsOf: [15, 23, 42, 255]); appendF64(&d, 12); appendF64(&d, 66); appendF64(&d, 196); d.append(1); appendString(&d, "Yjs CRDT Scene")
        }
        let hatchedRect = BoardDrawItem(
            id: "hatched-card",
            epoch: 1,
            x: 40,
            y: 60,
            width: 220,
            height: 120,
            angle: 0,
            bounds: BoardRect(x: 40, y: 60, width: 220, height: 120),
            opacity: 1.0,
            clip: nil,
            layer: .base,
            ops: hatchedOps
        )
        _ = patternBytes

        // 2b. Zigzag-filled amber badge (`TILE_FILL` tag 12 with `zigzag = 1`)
        let zigzagOps = buildAKDL(version: 2) { d in
            d.append(1); d.append(0)
            d.append(2); appendF64(&d, 10); appendF64(&d, 0)
            d.append(3); appendF64(&d, 190); appendF64(&d, 0)
            d.append(4); appendF64(&d, 200); appendF64(&d, 0); appendF64(&d, 200); appendF64(&d, 10)
            d.append(3); appendF64(&d, 200); appendF64(&d, 66)
            d.append(4); appendF64(&d, 200); appendF64(&d, 76); appendF64(&d, 190); appendF64(&d, 76)
            d.append(3); appendF64(&d, 10); appendF64(&d, 76)
            d.append(4); appendF64(&d, 0); appendF64(&d, 76); appendF64(&d, 0); appendF64(&d, 66)
            d.append(3); appendF64(&d, 0); appendF64(&d, 10)
            d.append(4); appendF64(&d, 0); appendF64(&d, 0); appendF64(&d, 10); appendF64(&d, 0)
            d.append(6)
            // Tag 12: zigzag=1 tile fill
            d.append(12)
            d.append(contentsOf: [217, 119, 6, 95])
            appendF64(&d, 14.0)
            appendF64(&d, -0.35)
            appendF64(&d, 1.5)
            appendF64(&d, 4.0)
            appendF64(&d, 11.0)
            d.append(1) // zigzag = 1
            d.append(8); d.append(contentsOf: [180, 83, 9, 255]); appendF64(&d, 1.8); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            d.append(9); appendU16(&d, 2); appendF64(&d, 13); d.append(contentsOf: [15, 23, 42, 255]); appendF64(&d, 10); appendF64(&d, 43); appendF64(&d, 180); d.append(1); appendString(&d, "Zigzag Pattern v2")
        }
        let zigzagCard = BoardDrawItem(
            id: "zigzag-card",
            epoch: 1,
            x: 420,
            y: 310,
            width: 200,
            height: 76,
            angle: 0,
            bounds: BoardRect(x: 420, y: 310, width: 200, height: 76),
            opacity: 1.0,
            clip: nil,
            layer: .base,
            ops: zigzagOps
        )

        // 3. Arrow connecting hatched card -> ellipse node
        let arrowOps = buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); appendF64(&d, 0); appendF64(&d, 20)
            d.append(4); appendF64(&d, 70); appendF64(&d, -10); appendF64(&d, 140); appendF64(&d, 20)
            d.append(8); d.append(contentsOf: [11, 114, 133, 255]); appendF64(&d, 2.5); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            d.append(1); d.append(0)
            d.append(2); appendF64(&d, 128); appendF64(&d, 11)
            d.append(3); appendF64(&d, 140); appendF64(&d, 20)
            d.append(3); appendF64(&d, 128); appendF64(&d, 29)
            d.append(8); d.append(contentsOf: [11, 114, 133, 255]); appendF64(&d, 2.5); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
        }

        // 4. Rounded architecture node with fill + stroke + text
        let nodeOps = buildAKDL(version: 1) { d in
            d.append(1); d.append(0)
            d.append(2); appendF64(&d, 12); appendF64(&d, 0)
            d.append(3); appendF64(&d, 208); appendF64(&d, 0)
            d.append(4); appendF64(&d, 220); appendF64(&d, 0); appendF64(&d, 220); appendF64(&d, 12)
            d.append(3); appendF64(&d, 220); appendF64(&d, 108)
            d.append(4); appendF64(&d, 220); appendF64(&d, 120); appendF64(&d, 208); appendF64(&d, 120)
            d.append(3); appendF64(&d, 12); appendF64(&d, 120)
            d.append(4); appendF64(&d, 0); appendF64(&d, 120); appendF64(&d, 0); appendF64(&d, 108)
            d.append(3); appendF64(&d, 0); appendF64(&d, 12)
            d.append(4); appendF64(&d, 0); appendF64(&d, 0); appendF64(&d, 12); appendF64(&d, 0)
            d.append(6)
            d.append(7); d.append(contentsOf: [224, 242, 254, 255])
            d.append(8); d.append(contentsOf: [11, 114, 133, 255]); appendF64(&d, 2.0); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            // TEXT_LINE
            d.append(9); appendU16(&d, 2); appendF64(&d, 18); d.append(contentsOf: [15, 23, 42, 255]); appendF64(&d, 12); appendF64(&d, 54); appendF64(&d, 196); d.append(1); appendString(&d, "Rust AKDL v2 Engine")
            d.append(9); appendU16(&d, 3); appendF64(&d, 13); d.append(contentsOf: [51, 65, 85, 255]); appendF64(&d, 12); appendF64(&d, 80); appendF64(&d, 196); d.append(1); appendString(&d, "CGPattern + CoreText")
        }

        // 5. Embed placeholder
        let embedOps = buildAKDL(version: 1) { d in
            d.append(11); d.append(2); appendF64(&d, 0); appendF64(&d, 0); appendF64(&d, 260); appendF64(&d, 110); appendString(&d, "Embedded Roadmap Spec")
        }

        let items: [BoardDrawItem] = [
            BoardDrawItem(id: "frame-box", epoch: 1, x: 0, y: 0, width: 680, height: 420, angle: 0, bounds: BoardRect(x: 0, y: 0, width: 680, height: 420), opacity: 1, clip: nil, layer: .base, ops: frameOps),
            hatchedRect,
            BoardDrawItem(id: "arrow-1", epoch: 1, x: 268, y: 100, width: 144, height: 40, angle: 0, bounds: BoardRect(x: 268, y: 100, width: 144, height: 40), opacity: 1, clip: nil, layer: .base, ops: arrowOps),
            BoardDrawItem(id: "node-1", epoch: 1, x: 420, y: 60, width: 220, height: 120, angle: 0, bounds: BoardRect(x: 420, y: 60, width: 220, height: 120), opacity: 1, clip: nil, layer: .base, ops: nodeOps),
            BoardDrawItem(id: "embed-1", epoch: 1, x: 40, y: 240, width: 260, height: 110, angle: 0, bounds: BoardRect(x: 40, y: 240, width: 260, height: 110), opacity: 1, clip: nil, layer: .base, ops: embedOps),
            zigzagCard,
        ]

        let frameInfo = BoardFrameInfo(id: "frame-1", name: "System Architecture", x: 0, y: 0, width: 680, height: 420)
        return BoardFrame(
            rev: 5,
            full: true,
            upserts: items,
            removes: [],
            order: items.map(\.id),
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: -20, y: -30, width: 720, height: 470),
            frames: [frameInfo],
            overlay: BoardOverlay(
                cursors: [
                    BoardCursor(clientId: 7, displayName: "Sofia Lind", color: "#0B7285", x: 470, y: 155, button: .up, tool: .pointer, viewportBounds: nil, isFollowed: true, selectedElementIds: []),
                    BoardCursor(clientId: 9, displayName: "Marcus Chen", color: "#D97706", x: 240, y: 340, button: .up, tool: .pointer, viewportBounds: nil, isFollowed: false, selectedElementIds: []),
                ],
                laserTrails: [
                    BoardLaserTrail(clientId: 7, color: "#E11D48", points: [
                        BoardPoint(x: 340, y: 260),
                        BoardPoint(x: 410, y: 240),
                        BoardPoint(x: 490, y: 265),
                        BoardPoint(x: 560, y: 235),
                    ]),
                ],
                timer: BoardTimer(startedBy: "Sofia Lind", remainingSeconds: 245),
                frameLabels: [frameInfo],
                presenter: 7
            ),
            cameraRequest: nil,
            effects: [.reaction(emoji: "🚀", x: 520, y: 60, senderName: "Marcus", color: "#D97706")],
            assetRequests: []
        )
    }

    func testCaptureWPCollab2bVisualQABundle() throws {
        guard let outDir = ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPCOLLAB2B_QA"], !outDir.isEmpty else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPCOLLAB2B_QA=/path/to/dir to capture WP-COLLAB-2b Visual QA PNGs.")
        }
        #if os(macOS)
        let fm = FileManager.default
        try fm.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        // Render the SAME light-authored board under BOTH Light and Dark window chrome (matching client-web & Android).
        let boardFrame = try Self.makeSyntheticQABoardFrame()
        let liveStatus = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: false,
            viewOnly: true,
            hasUnsavedEdits: false,
            users: 3
        )
        let info = FfiDocumentInfo(
            card: FfiDocumentCard(
                id: "doc-board-1",
                kind: .whiteboard,
                title: "Sync Architecture Map",
                url: "https://alkem.io/board/doc-board-1",
                previewUrl: nil,
                context: "Product Engineering"
            ),
            can: DocumentCan(read: true, edit: false, rename: false, delete: false, share: true, sign: false),
            updatedAt: "2026-12-21T07:00:00Z",
            draftExpiresAt: nil
        )
        func makeSession(frame: BoardFrame, viewport: CGSize) -> WhiteboardDocumentSession {
            let mock = InMemoryBoardSessionMock(status: liveStatus, initialFrame: frame)
            let s = WhiteboardDocumentSession(
                documentId: mock.docId,
                info: info,
                initialStatus: liveStatus,
                ffiSession: mock,
                openHandler: { _, _, _ in mock },
                infoHandler: { _ in info },
                identityProvider: { CollabIdentity(name: "Alex Rivera", color: "#0B7285") }
            )
            s.updateViewportSize(viewport)
            s.refreshFromSession(full: true)
            s.fitToScene(viewportSize: viewport)
            return s
        }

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

        // Desktop Light & Dark (same light-authored board under Light vs Dark chrome & HUD)
        let desktopSession = makeSession(frame: boardFrame, viewport: CGSize(width: 1080, height: 668))
        try renderPNG(
            WhiteboardWindowView(session: desktopSession, isCompactPhone: false).preferredColorScheme(.light),
            size: CGSize(width: 1080, height: 720),
            appearance: .aqua,
            filename: "01-whiteboard-desktop-light.png"
        )
        try renderPNG(
            WhiteboardWindowView(session: desktopSession, isCompactPhone: false).preferredColorScheme(.dark),
            size: CGSize(width: 1080, height: 720),
            appearance: .darkAqua,
            filename: "01-whiteboard-desktop-dark.png"
        )

        // Compact Phone Light & Dark
        let phoneSession = makeSession(frame: boardFrame, viewport: CGSize(width: 393, height: 740))
        try renderPNG(
            WhiteboardWindowView(session: phoneSession, isCompactPhone: true).preferredColorScheme(.light),
            size: CGSize(width: 393, height: 852),
            appearance: .aqua,
            filename: "02-whiteboard-phone-light.png"
        )
        try renderPNG(
            WhiteboardWindowView(session: phoneSession, isCompactPhone: true).preferredColorScheme(.dark),
            size: CGSize(width: 393, height: 852),
            appearance: .darkAqua,
            filename: "02-whiteboard-phone-dark.png"
        )
        #endif
    }

    @MainActor
    func testFitToSceneFallbackRefreshesAndComputesLocalBounds() {
        let status = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: true,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 1
        )
        let item = BoardDrawItem(
            id: "rect-1",
            epoch: 1,
            x: 200,
            y: 100,
            width: 400,
            height: 200,
            angle: 0,
            bounds: BoardRect(x: 200, y: 100, width: 400, height: 200),
            opacity: 1,
            clip: nil,
            layer: .base,
            ops: Data()
        )
        // Frame with nil sceneBounds so fitToScene must use local itemsById union AND call fitScene + refreshFromSession!
        let frame = BoardFrame(
            rev: 1,
            full: true,
            upserts: [item],
            removes: [],
            order: ["rect-1"],
            backgroundColor: "#ffffff",
            sceneBounds: nil,
            frames: [],
            overlay: BoardOverlay(
                cursors: [],
                laserTrails: [],
                timer: nil,
                frameLabels: [],
                presenter: nil,
                gridSpacing: nil
            ),
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: nil
        )
        let mock = InMemoryBoardSessionMock(status: status, initialFrame: frame)
        let session = WhiteboardDocumentSession(
            documentId: mock.docId,
            info: nil,
            initialStatus: status,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Alex Mercer", color: "#0B7285") }
        )
        session.updateViewportSize(CGSize(width: 800, height: 600))
        session.refreshFromSession(full: true)
        XCTAssertNil(session.sceneBounds)

        let beforeTakeCount = mock.takeFrameCount
        // Pass zero viewportSize to verify fallback to lastViewportSize (800x600)
        session.fitToScene(viewportSize: .zero)

        XCTAssertEqual(mock.fitSceneCount, 1, "Must call ffiSession.fitScene() when sceneBounds is nil")
        XCTAssertGreaterThan(mock.takeFrameCount, beforeTakeCount, "Must pull refreshFromSession() after fitScene()")
        // Camera should center on (200..600, 100..300) -> center (400, 200) inside 800x600 viewport
        let centerInView = session.camera.sceneToView(CGPoint(x: 400, y: 200))
        XCTAssertEqual(centerInView.x, 400, accuracy: 2.0)
        XCTAssertEqual(centerInView.y, 300, accuracy: 2.0)
    }

    func testTextLineDrawXAnchorsLeftCenterAndRight() {
        // Left: anchor at x = 0
        XCTAssertEqual(AKDLRenderer.textLineDrawX(anchorX: 0, lineWidth: 80, align: .left), 0, accuracy: 0.001)
        // Center: anchor at w/2 = 100, lineWidth = 80 -> drawX = 60 (centered in 0..200, NOT shifted right!)
        XCTAssertEqual(AKDLRenderer.textLineDrawX(anchorX: 100, lineWidth: 80, align: .center), 60, accuracy: 0.001)
        // Right: anchor at w = 200, lineWidth = 80 -> drawX = 120 (flush right inside 0..200)
        XCTAssertEqual(AKDLRenderer.textLineDrawX(anchorX: 200, lineWidth: 80, align: .right), 120, accuracy: 0.001)

        // Render a real `.placeholder` op into a bitmap CGContext and verify the label's dark text
        // pixels are horizontally centered around `rect.midX` (fails if `drawPlaceholder` regresses
        // to `rect.minX + 8`!).
        let width = 320
        let height = 140
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("Failed to create bitmap CGContext")
            return
        }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let rect = CGRect(x: 30, y: 20, width: 260, height: 100)
        AKDLRenderer.execute(
            ops: [.placeholder(kind: .pendingImage, rect: AKDLRect(x: 30, y: 20, width: 260, height: 100), label: "Image")],
            in: ctx,
            images: [:]
        )

        // Find dark label pixels inside the interior of the placeholder box (excluding the dashed border).
        var minDarkX = width
        var maxDarkX = -1
        for y in 30..<(height - 30) {
            for x in 40..<(width - 40) {
                let offset = (y * width + x) * 4
                let r = pixels[offset]
                let g = pixels[offset + 1]
                let b = pixels[offset + 2]
                // Placeholder fill is ~(241, 245, 249); label text is ~(100, 116, 139) -> r < 180.
                if r < 180 && g < 190 && b < 210 {
                    minDarkX = min(minDarkX, x)
                    maxDarkX = max(maxDarkX, x)
                }
            }
        }
        XCTAssertLessThan(minDarkX, maxDarkX, "Placeholder label must render visible text pixels")
        let labelCenterX = Double(minDarkX + maxDarkX) * 0.5
        XCTAssertEqual(labelCenterX, Double(rect.midX), accuracy: 8.0, "Placeholder label must be centered around rect.midX")
    }
}
