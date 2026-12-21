@testable import AlkemioAppleKit
import AlkemioFFI
import CoreGraphics
import Foundation
import SwiftUI
import XCTest

#if os(macOS)
import AppKit
#endif

private final class AdvancedBoardSessionMock: FfiBoardSessionProtocol, @unchecked Sendable {
    let sid: String
    let docId: String
    var currentStatus: CollabStatus
    var currentFrame: BoardFrame
    var currentMinimap: BoardMinimap
    var searchHitsByQuery: [String: [BoardSearchHit]]
    var fitElementCalls: [String] = []
    var commands: [BoardCommand] = []
    var viewportCalls: [BoardRect] = []
    var minimapCalls: Int = 0
    var discardCalls: Int = 0
    var reloadSavedCalls: Int = 0
    var commandError: Error?

    init(
        sessionId: String = "adv-board-sess-1",
        documentId: String = "44444444-4444-4444-4444-444444444444",
        status: CollabStatus,
        frame: BoardFrame,
        minimap: BoardMinimap,
        searchHitsByQuery: [String: [BoardSearchHit]] = [:]
    ) {
        self.sid = sessionId
        self.docId = documentId
        self.currentStatus = status
        self.currentFrame = frame
        self.currentMinimap = minimap
        self.searchHitsByQuery = searchHitsByQuery
    }

    func sessionId() -> String { sid }
    func documentId() -> String { docId }
    func status() throws -> CollabStatus { currentStatus }
    func takeFrame(sinceRev: UInt64?) throws -> BoardFrame { currentFrame }
    func pointerBatch(samples: [BoardPointerSample], camera: BoardCamera) throws {}
    func command(command: BoardCommand) throws {
        if let err = commandError {
            throw err
        }
        commands.append(command)
        if case .cancelTextEdit = command {
            currentFrame.textEdit = nil
        } else if case .commitTextEdit = command {
            currentFrame.textEdit = nil
        } else if case let .pinElbowSegment(_, segmentIndex, pinned) = command, !pinned,
                  var ui = currentFrame.ui
        {
            // Simulate Rust `elbow.rs` rerouting & re-indexing remaining pinned segments after an unpin.
            ui.selectedElbowPinnedSegments.removeAll { $0 == segmentIndex }
            ui.selectedElbowPinnedSegments = ui.selectedElbowPinnedSegments.map { $0 > segmentIndex ? $0 - 1 : $0 }
            currentFrame.ui = ui
        }
    }
    func sendReaction(emoji: String, x: Double, y: Double) throws {}
    func startTimer(durationSecs: UInt32) throws {}
    func cancelTimer() throws {}
    func uploadBoardImage(input: BoardImageUpload) async throws -> String { "img-1" }
    func exportExcalidrawJson() async throws -> String { "{}" }
    func setViewport(rect: BoardRect) throws { viewportCalls.append(rect) }
    func setPointer(point: BoardPoint?, button: BoardPointerButton, tool: BoardPointerTool) throws {}
    func follow(id: UInt64?) throws {}
    func minimap() throws -> BoardMinimap {
        minimapCalls += 1
        return currentMinimap
    }
    func findText(query: String) throws -> [BoardSearchHit] {
        searchHitsByQuery[query.lowercased()] ?? []
    }
    func fitElement(id: String) throws {
        fitElementCalls.append(id)
    }
    func fitScene() throws {}
    func fitFrame(id: String) throws {}
    func exportSvg(id: String?) throws -> String { "<svg/>" }
    func exportPdf(id: String?) async throws -> Data { Data("%PDF-1.4".utf8) }
    func resolveAsset(storageId: String, size: BoardImageSize) async throws -> String {
        throw FfiError.NotFound(message: "unused")
    }
    func park() throws {}
    func retry() throws {}
    func discardLocalEdits() throws { discardCalls += 1 }
    func reloadSaved() throws { reloadSavedCalls += 1 }
    func closeWindow() throws {}
}

@MainActor
final class WPCollab4bWhiteboardAdvancedTests: XCTestCase {
    func testMinimapProjectionPanFindOnCanvasImageCropElbowPinAndFocusLossGuard() {
        // 1. Minimap pure projection round-trip
        let scene = BoardRect(x: -100, y: 50, width: 1000, height: 500)
        let proj = WhiteboardMinimapProjection(sceneBounds: scene, viewSize: CGSize(width: 200, height: 120), padding: 10)
        let pt = BoardPoint(x: 400, y: 300)
        let miniPt = proj.sceneToMini(pt)
        let roundTrip = proj.miniToScene(miniPt)
        XCTAssertEqual(roundTrip.x, pt.x, accuracy: 1e-4)
        XCTAssertEqual(roundTrip.y, pt.y, accuracy: 1e-4)

        // 2. Session Minimap toggle, pan, Find on Canvas, Image Crop, Elbow Pin, and focus-loss elementId guard
        let status = CollabStatus(
            phase: .live,
            save: .saved,
            banner: nil,
            editable: true,
            viewOnly: false,
            hasUnsavedEdits: false,
            users: 2
        )
        let hit1 = BoardSearchHit(
            elementId: "sel-1",
            snippet: "Architecture",
            bounds: BoardRect(x: 240, y: 120, width: 220, height: 120),
            isFrame: false
        )
        let hit2 = BoardSearchHit(
            elementId: "dia-1",
            snippet: "Architecture Decision",
            bounds: BoardRect(x: 540, y: 120, width: 160, height: 120),
            isFrame: false
        )
        let minimap = BoardMinimap(
            sceneBounds: BoardRect(x: 0, y: 0, width: 800, height: 500),
            viewport: BoardRect(x: 100, y: 50, width: 600, height: 360),
            items: [
                BoardMinimapItem(id: "sel-1", bounds: hit1.bounds, fillColor: "#e0f2fe", strokeColor: "#0b7285", isFrame: false, isSelected: true),
                BoardMinimapItem(id: "dia-1", bounds: hit2.bounds, fillColor: "#ffec99", strokeColor: "#b45309", isFrame: false, isSelected: false),
            ]
        )
        let frame = BoardFrame(
            rev: 1,
            full: true,
            upserts: [],
            removes: [],
            order: [],
            backgroundColor: "#ffffff",
            sceneBounds: minimap.sceneBounds,
            frames: [],
            overlay: nil,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: nil,
            textEdit: BoardTextEditRequest(
                elementId: "txt-new",
                containerId: nil,
                text: "",
                bounds: BoardRect(x: 100, y: 100, width: 120, height: 32),
                angle: 0,
                fontFamily: 2,
                fontSize: 16
            )
        )
        let mock = AdvancedBoardSessionMock(
            status: status,
            frame: frame,
            minimap: minimap,
            searchHitsByQuery: ["arch": [hit1, hit2]]
        )
        let session = WhiteboardDocumentSession(
            documentId: mock.docId,
            requestedIntent: .edit,
            initialStatus: status,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Alex Rivera", color: "#0B7285") }
        )
        session.updateViewportSize(CGSize(width: 900, height: 600))
        session.refreshFromSession(full: true)

        // Toggle minimap fetches minimap data & panCameraCenter centers scene point
        XCTAssertFalse(session.showMinimap)
        session.toggleMinimap()
        XCTAssertTrue(session.showMinimap)
        XCTAssertEqual(mock.minimapCalls, 1)
        XCTAssertEqual(session.minimap?.items.count, 2)
        session.panCameraCenter(toScenePoint: BoardPoint(x: 500, y: 250), viewportSize: CGSize(width: 900, height: 600))
        let visCenter = session.camera.visibleSceneRect(viewSize: CGSize(width: 900, height: 600))
        XCTAssertEqual(visCenter.midX, 500, accuracy: 1e-3)
        XCTAssertEqual(visCenter.midY, 250, accuracy: 1e-3)

        // Find on Canvas: query -> hit 1 -> next -> hit 2 -> prev -> hit 1 -> close clears highlight
        session.openFind()
        XCTAssertTrue(session.isFindVisible)
        session.updateFindQuery("arch")
        XCTAssertEqual(session.findHits.count, 2)
        XCTAssertEqual(session.activeFindIndex, 0)
        XCTAssertEqual(session.highlightedSearchBounds, hit1.bounds)
        XCTAssertEqual(mock.fitElementCalls, ["sel-1"])

        session.nextFindHit()
        XCTAssertEqual(session.activeFindIndex, 1)
        XCTAssertEqual(session.highlightedSearchBounds, hit2.bounds)
        XCTAssertEqual(mock.fitElementCalls, ["sel-1", "dia-1"])

        session.previousFindHit()
        XCTAssertEqual(session.activeFindIndex, 0)
        XCTAssertEqual(mock.fitElementCalls, ["sel-1", "dia-1", "sel-1"])

        session.closeFind()
        XCTAssertFalse(session.isFindVisible)
        XCTAssertNil(session.highlightedSearchBounds)

        // SetImageCrop + reset (nil) & PinElbowSegment
        let crop = BoardImageCrop(x: 10, y: 10, width: 80, height: 80, naturalWidth: 100, naturalHeight: 100)
        session.setImageCrop(elementId: "img-1", crop: crop)
        session.setImageCrop(elementId: "img-1", crop: nil)
        session.pinElbowSegment(elementId: "elbow-1", segmentIndex: 1, pinned: true)
        XCTAssertEqual(mock.commands, [
            .setImageCrop(elementId: "img-1", crop: crop),
            .setImageCrop(elementId: "img-1", crop: nil),
            .pinElbowSegment(elementId: "elbow-1", segmentIndex: 1, pinned: true),
        ])

        // Focus-loss elementId guard: stale focus-loss for "txt-old" MUST NOT cancel newly active "txt-new"!
        let commandsBefore = mock.commands.count
        session.commitOrCancelActiveTextEditIfNeeded(forElementId: "txt-old")
        XCTAssertEqual(session.textEdit?.elementId, "txt-new")
        XCTAssertEqual(mock.commands.count, commandsBefore)

        // Matching focus-loss for "txt-new" cancels unchanged empty draft cleanly
        session.commitOrCancelActiveTextEditIfNeeded(forElementId: "txt-new")
        XCTAssertNil(session.textEdit)
        XCTAssertEqual(mock.commands.last, .cancelTextEdit)

        // Authoritative BoardUiState: selectedImageId / selectedImageCrop + selectedElbowId / interior segments (>= 2) / multi-pin reset
        let authCrop = BoardImageCrop(x: 20, y: 10, width: 160, height: 90, naturalWidth: 400, naturalHeight: 300)
        mock.currentFrame.ui = BoardUiState(
            tool: .select,
            toolLocked: false,
            selectionCount: 1,
            locked: false,
            grouped: false,
            style: BoardStyleSummary(values: WhiteboardStyleInspectorView.emptyPatch(), mixed: []),
            canUndo: true,
            canRedo: false,
            gridEnabled: false,
            snapEnabled: true,
            cursorKind: .default,
            selectedIds: ["elbow-9"],
            selectedImageId: "img-9",
            selectedImageCrop: authCrop,
            selectedElbowId: "elbow-9",
            selectedElbowInteriorSegments: [2, 3, 4],
            selectedElbowPinnedSegments: [2, 4]
        )
        session.refreshFromSession()
        XCTAssertEqual(session.selectedImageId, "img-9")
        XCTAssertEqual(session.selectedImageNaturalSize(for: "img-9"), CGSize(width: 400, height: 300))

        mock.commands.removeAll()
        session.pinMiddleElbowSegment()
        session.resetElbowPins()
        XCTAssertTrue(session.selectedElbowPinnedSegments.isEmpty)
        XCTAssertEqual(mock.commands, [
            .pinElbowSegment(elementId: "elbow-9", segmentIndex: 3, pinned: true),
            .pinElbowSegment(elementId: "elbow-9", segmentIndex: 2, pinned: false),
            .pinElbowSegment(elementId: "elbow-9", segmentIndex: 3, pinned: false),
        ])

        // sendCommand surfaces Rust errors cleanly via toastMessage instead of swallowing
        mock.commandError = FfiError.NotFound(message: "invalid segment index")
        session.sendCommand(.undo)
        XCTAssertNotNil(session.toastMessage)
        mock.commandError = nil

        // Real WP-COLLAB-5a recovery: discardLocalEdits() & reloadSaved()
        session.discardLocalEdits()
        session.reloadSaved()
        XCTAssertEqual(mock.discardCalls, 1)
        XCTAssertEqual(mock.reloadSavedCalls, 1)
    }

    // MARK: - WP-COLLAB-4b Visual QA Capture (Minimap + Find on Canvas + Style Inspector, Light & Dark)

    private static func buildAKDL(version: UInt16 = 2, _ write: (inout Data) -> Void) -> Data {
        var d = Data([0x41, 0x4B, 0x44, 0x4C])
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

    func testCaptureWPCollab4bVisualQABundle() throws {
        guard let outDir = ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPCOLLAB4B_QA"], !outDir.isEmpty else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPCOLLAB4B_QA=/path/to/dir to capture WP-COLLAB-4b Visual QA PNGs.")
        }
        #if os(macOS)
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let rectOps = Self.buildAKDL(version: 2) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 12); Self.appendF64(&d, 0)
            d.append(3); Self.appendF64(&d, 208); Self.appendF64(&d, 0)
            d.append(4); Self.appendF64(&d, 220); Self.appendF64(&d, 0); Self.appendF64(&d, 220); Self.appendF64(&d, 12)
            d.append(3); Self.appendF64(&d, 220); Self.appendF64(&d, 108)
            d.append(4); Self.appendF64(&d, 220); Self.appendF64(&d, 120); Self.appendF64(&d, 208); Self.appendF64(&d, 120)
            d.append(3); Self.appendF64(&d, 12); Self.appendF64(&d, 120)
            d.append(4); Self.appendF64(&d, 0); Self.appendF64(&d, 120); Self.appendF64(&d, 0); Self.appendF64(&d, 108)
            d.append(3); Self.appendF64(&d, 0); Self.appendF64(&d, 12)
            d.append(4); Self.appendF64(&d, 0); Self.appendF64(&d, 0); Self.appendF64(&d, 12); Self.appendF64(&d, 0)
            d.append(6)
            d.append(7); d.append(contentsOf: [224, 242, 254, 255])
            d.append(12); d.append(contentsOf: [11, 114, 133, 55]); Self.appendF64(&d, 14.0); Self.appendF64(&d, -Double.pi / 4.0); Self.appendF64(&d, 1.25); Self.appendF64(&d, 7.0); Self.appendF64(&d, 7.0); d.append(0)
            d.append(8); d.append(contentsOf: [11, 114, 133, 255]); Self.appendF64(&d, 2.0); d.append(1); d.append(1); Self.appendU32(&d, 0); Self.appendF64(&d, 0)
            d.append(9); Self.appendU16(&d, 2); Self.appendF64(&d, 17); d.append(contentsOf: [15, 23, 42, 255]); Self.appendF64(&d, 12); Self.appendF64(&d, 56); Self.appendF64(&d, 196); d.append(1); Self.appendString(&d, "Sync Architecture")
            d.append(9); Self.appendU16(&d, 3); Self.appendF64(&d, 12); d.append(contentsOf: [51, 65, 85, 255]); Self.appendF64(&d, 12); Self.appendF64(&d, 80); Self.appendF64(&d, 196); d.append(1); Self.appendString(&d, "CRDT + AKDL v2")
        }

        let diamondOps = Self.buildAKDL(version: 2) { d in
            d.append(1); d.append(0)
            d.append(2); Self.appendF64(&d, 80); Self.appendF64(&d, 0)
            d.append(3); Self.appendF64(&d, 160); Self.appendF64(&d, 60)
            d.append(3); Self.appendF64(&d, 80); Self.appendF64(&d, 120)
            d.append(3); Self.appendF64(&d, 0); Self.appendF64(&d, 60)
            d.append(6)
            d.append(12); d.append(contentsOf: [217, 119, 6, 95]); Self.appendF64(&d, 14.0); Self.appendF64(&d, -0.5); Self.appendF64(&d, 1.5); Self.appendF64(&d, 4.0); Self.appendF64(&d, 11.0); d.append(1)
            d.append(8); d.append(contentsOf: [180, 83, 9, 255]); Self.appendF64(&d, 2.0); d.append(1); d.append(1); Self.appendU32(&d, 0); Self.appendF64(&d, 0)
            d.append(9); Self.appendU16(&d, 2); Self.appendF64(&d, 14); d.append(contentsOf: [15, 23, 42, 255]); Self.appendF64(&d, 16); Self.appendF64(&d, 64); Self.appendF64(&d, 128); d.append(1); Self.appendString(&d, "Sync Gate")
        }

        let items: [BoardDrawItem] = [
            BoardDrawItem(id: "sel-1", epoch: 1, x: 240, y: 120, width: 220, height: 120, angle: 0, bounds: BoardRect(x: 240, y: 120, width: 220, height: 120), opacity: 1, clip: nil, layer: .base, ops: rectOps),
            BoardDrawItem(id: "dia-1", epoch: 1, x: 540, y: 120, width: 160, height: 120, angle: 0, bounds: BoardRect(x: 540, y: 120, width: 160, height: 120), opacity: 1, clip: nil, layer: .base, ops: diamondOps),
        ]
        let selBox = BoardSelectionBox(
            bounds: BoardRect(x: 236, y: 116, width: 228, height: 128),
            angle: 0,
            handles: [
                BoardHandle(kind: .northWest, position: BoardPoint(x: 236, y: 116)),
                BoardHandle(kind: .north, position: BoardPoint(x: 350, y: 116)),
                BoardHandle(kind: .northEast, position: BoardPoint(x: 464, y: 116)),
                BoardHandle(kind: .east, position: BoardPoint(x: 464, y: 180)),
                BoardHandle(kind: .southEast, position: BoardPoint(x: 464, y: 244)),
                BoardHandle(kind: .south, position: BoardPoint(x: 350, y: 244)),
                BoardHandle(kind: .southWest, position: BoardPoint(x: 236, y: 244)),
                BoardHandle(kind: .west, position: BoardPoint(x: 236, y: 180)),
                BoardHandle(kind: .rotate, position: BoardPoint(x: 350, y: 92)),
            ]
        )
        var styleVals = WhiteboardStyleInspectorView.emptyPatch()
        styleVals.strokeColor = "#0b7285"
        styleVals.backgroundColor = "#e0f2fe"
        styleVals.fillStyle = .hachure
        styleVals.strokeStyle = .solid
        styleVals.roughness = 1.0
        styleVals.rounded = true
        styleVals.opacity = 100.0
        let ui = BoardUiState(
            tool: .select,
            toolLocked: false,
            selectionCount: 1,
            locked: false,
            grouped: false,
            style: BoardStyleSummary(values: styleVals, mixed: [.strokeWidth]),
            canUndo: true,
            canRedo: false,
            gridEnabled: true,
            snapEnabled: true,
            cursorKind: .default
        )
        let minimap = BoardMinimap(
            sceneBounds: BoardRect(x: 120, y: 40, width: 680, height: 320),
            viewport: BoardRect(x: 140, y: 40, width: 660, height: 360),
            items: [
                BoardMinimapItem(id: "frame-1", bounds: BoardRect(x: 180, y: 70, width: 570, height: 220), fillColor: nil, strokeColor: "#94a3b8", isFrame: true, isSelected: false),
                BoardMinimapItem(id: "sel-1", bounds: items[0].bounds, fillColor: "#e0f2fe", strokeColor: "#0b7285", isFrame: false, isSelected: true),
                BoardMinimapItem(id: "dia-1", bounds: items[1].bounds, fillColor: "#ffec99", strokeColor: "#b45309", isFrame: false, isSelected: false),
            ]
        )
        let hits = [
            BoardSearchHit(elementId: "sel-1", snippet: "Sync Architecture", bounds: items[0].bounds, isFrame: false),
            BoardSearchHit(elementId: "dia-1", snippet: "Sync Gate", bounds: items[1].bounds, isFrame: false),
        ]
        let frame = BoardFrame(
            rev: 14,
            full: true,
            upserts: items,
            removes: [],
            order: items.map(\.id),
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 160, y: 40, width: 620, height: 320),
            frames: [],
            overlay: BoardOverlay(
                cursors: [
                    BoardCursor(clientId: 7, displayName: "Sofia Lind", color: "#0B7285", x: 580, y: 255, button: .up, tool: .pointer, viewportBounds: nil, isFollowed: false, selectedElementIds: []),
                ],
                laserTrails: [],
                timer: nil,
                frameLabels: [],
                presenter: nil,
                selectionBox: selBox,
                marquee: nil,
                snapGuides: [],
                bindingHalo: nil,
                eraserTrail: [],
                gridSpacing: 20.0
            ),
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: ui,
            textEdit: nil
        )
        let status = CollabStatus(phase: .live, save: .saved, banner: nil, editable: true, viewOnly: false, hasUnsavedEdits: false, users: 2)
        let info = FfiDocumentInfo(
            card: FfiDocumentCard(id: "doc-adv-1", kind: .whiteboard, title: "Q3 Product Architecture", url: "https://alkem.io/board/doc-adv-1", previewUrl: nil, context: "Design Systems"),
            can: DocumentCan(read: true, edit: true, rename: true, delete: false, share: true, sign: false),
            updatedAt: "2026-12-21T09:15:00Z",
            draftExpiresAt: nil
        )

        func makeSession(viewport: CGSize) -> WhiteboardDocumentSession {
            let mock = AdvancedBoardSessionMock(status: status, frame: frame, minimap: minimap, searchHitsByQuery: ["sync": hits])
            let s = WhiteboardDocumentSession(
                documentId: mock.docId,
                requestedIntent: .edit,
                info: info,
                initialStatus: status,
                ffiSession: mock,
                openHandler: { _, _, _ in mock },
                infoHandler: { _ in info },
                identityProvider: { CollabIdentity(name: "Alex Rivera", color: "#0B7285") }
            )
            s.updateViewportSize(viewport)
            s.refreshFromSession(full: true)
            s.fitToScene(viewportSize: viewport)
            s.zoomBy(factor: 0.72, viewportSize: viewport)
            s.panBy(deltaX: 110, deltaY: 16, viewportSize: viewport)
            s.toggleMinimap()
            s.openFind()
            s.updateFindQuery("Sync")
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

        let desktopSession = makeSession(viewport: CGSize(width: 1180, height: 708))
        try renderPNG(
            WhiteboardWindowView(session: desktopSession, isCompactPhone: false).preferredColorScheme(.light),
            size: CGSize(width: 1180, height: 760),
            appearance: .aqua,
            filename: "01-whiteboard-advanced-desktop-light.png"
        )
        try renderPNG(
            WhiteboardWindowView(session: desktopSession, isCompactPhone: false).preferredColorScheme(.dark),
            size: CGSize(width: 1180, height: 760),
            appearance: .darkAqua,
            filename: "01-whiteboard-advanced-desktop-dark.png"
        )

        let ipadSession = makeSession(viewport: CGSize(width: 1024, height: 716))
        try renderPNG(
            WhiteboardWindowView(session: ipadSession, isCompactPhone: false).preferredColorScheme(.light),
            size: CGSize(width: 1024, height: 768),
            appearance: .aqua,
            filename: "02-whiteboard-advanced-ipad-light.png"
        )
        try renderPNG(
            WhiteboardWindowView(session: ipadSession, isCompactPhone: false).preferredColorScheme(.dark),
            size: CGSize(width: 1024, height: 768),
            appearance: .darkAqua,
            filename: "02-whiteboard-advanced-ipad-dark.png"
        )
        #endif
    }
}
