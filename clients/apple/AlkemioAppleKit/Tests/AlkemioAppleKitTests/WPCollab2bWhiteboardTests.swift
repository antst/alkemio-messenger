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
    func closeWindow() throws { closeCount += 1 }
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

        // Follow Presenter
        session.follow(clientId: 7)
        XCTAssertEqual(session.followedClientId, 7)
        XCTAssertEqual(mock.followCalls, [7])

        // Exports: default PDF (nil), frame PDF ("frame-1"), and SVG (nil)
        _ = await session.exportPdf(frameId: nil)
        _ = await session.exportPdf(frameId: "frame-1")
        _ = session.exportSvg(frameId: nil)
        XCTAssertEqual(mock.exportPdfCalls, [nil, "frame-1"])
        XCTAssertEqual(mock.exportSvgCalls, [nil])

        session.closeWindowNow()
        XCTAssertEqual(mock.closeCount, 1)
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

    private static func makeSyntheticQABoardFrame(isDarkBoard: Bool = false) throws -> BoardFrame {
        let patternBytes = try Self.fixtureData("akdl-pattern.v2")
        let hatchedTextRGBA: [UInt8] = isDarkBoard ? [232, 238, 245, 255] : [15, 23, 42, 255]
        let hatchedTileRGBA: [UInt8] = isDarkBoard ? [56, 189, 212, 105] : [11, 114, 133, 95]
        let hatchedStrokeRGBA: [UInt8] = isDarkBoard ? [56, 189, 212, 230] : [11, 114, 133, 255]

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

        // 2. Hatched teal rectangle (AKDL v2 `TILE_FILL` tag 12 rendered via native clipped `CGPattern`)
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
            // Tag 12: TILE_FILL (RGBA, tileSize=14, rotation=-pi/4, strokeWidth=1.5, edgeY=7, middleY=7, zigzag=0)
            d.append(12)
            d.append(contentsOf: hatchedTileRGBA)
            appendF64(&d, 14.0)
            appendF64(&d, -Double.pi / 4.0)
            appendF64(&d, 1.5)
            appendF64(&d, 7.0)
            appendF64(&d, 7.0)
            d.append(0)
            // Crisp border stroke
            d.append(8); d.append(contentsOf: hatchedStrokeRGBA); appendF64(&d, 2.0); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            // Label
            d.append(9); appendU16(&d, 1); appendF64(&d, 17); d.append(contentsOf: hatchedTextRGBA); appendF64(&d, 12); appendF64(&d, 66); appendF64(&d, 196); d.append(1); appendString(&d, "Yjs CRDT Scene")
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
        ]

        let frameInfo = BoardFrameInfo(id: "frame-1", name: "System Architecture", x: 0, y: 0, width: 680, height: 420)
        return BoardFrame(
            rev: 5,
            full: true,
            upserts: items,
            removes: [],
            order: items.map(\.id),
            backgroundColor: isDarkBoard ? "#181A1F" : "#ffffff",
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

        let lightFrame = try Self.makeSyntheticQABoardFrame(isDarkBoard: false)
        let darkFrame = try Self.makeSyntheticQABoardFrame(isDarkBoard: true)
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

        // Desktop Light & Dark
        let desktopLightSession = makeSession(frame: lightFrame, viewport: CGSize(width: 1080, height: 668))
        try renderPNG(
            WhiteboardWindowView(session: desktopLightSession, isCompactPhone: false).preferredColorScheme(.light),
            size: CGSize(width: 1080, height: 720),
            appearance: .aqua,
            filename: "01-whiteboard-desktop-light.png"
        )
        let desktopDarkSession = makeSession(frame: darkFrame, viewport: CGSize(width: 1080, height: 668))
        try renderPNG(
            WhiteboardWindowView(session: desktopDarkSession, isCompactPhone: false).preferredColorScheme(.dark),
            size: CGSize(width: 1080, height: 720),
            appearance: .darkAqua,
            filename: "01-whiteboard-desktop-dark.png"
        )

        // Compact Phone Light & Dark
        let phoneLightSession = makeSession(frame: lightFrame, viewport: CGSize(width: 393, height: 740))
        try renderPNG(
            WhiteboardWindowView(session: phoneLightSession, isCompactPhone: true).preferredColorScheme(.light),
            size: CGSize(width: 393, height: 852),
            appearance: .aqua,
            filename: "02-whiteboard-phone-light.png"
        )
        let phoneDarkSession = makeSession(frame: darkFrame, viewport: CGSize(width: 393, height: 740))
        try renderPNG(
            WhiteboardWindowView(session: phoneDarkSession, isCompactPhone: true).preferredColorScheme(.dark),
            size: CGSize(width: 393, height: 852),
            appearance: .darkAqua,
            filename: "02-whiteboard-phone-dark.png"
        )
        #endif
    }
}
