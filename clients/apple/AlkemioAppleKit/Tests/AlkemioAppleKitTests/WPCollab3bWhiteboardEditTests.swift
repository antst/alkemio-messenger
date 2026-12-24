@testable import AlkemioAppleKit
import AlkemioFFI
import CoreGraphics
import Foundation
import SwiftUI
import XCTest

#if os(macOS)
import AppKit
#endif

private final class EditableBoardSessionMock: FfiBoardSessionProtocol, @unchecked Sendable {
    let sid: String
    let docId: String
    var currentStatus: CollabStatus
    var currentFrame: BoardFrame
    var pointerBatches: [([BoardPointerSample], BoardCamera)] = []
    var commands: [BoardCommand] = []
    var reactions: [(String, Double, Double)] = []
    var timerStarts: [UInt32] = []
    var timerCancels: Int = 0
    var uploadedImages: [BoardImageUpload] = []
    var pointerUpdates: [BoardPoint?] = []
    var exportExcalidrawCount: Int = 0
    var parkCount: Int = 0
    var closeCount: Int = 0

    init(
        sessionId: String = "edit-board-sess-1",
        documentId: String = "33333333-3333-3333-3333-333333333333",
        status: CollabStatus,
        frame: BoardFrame
    ) {
        self.sid = sessionId
        self.docId = documentId
        self.currentStatus = status
        self.currentFrame = frame
    }

    func sessionId() -> String { sid }
    func documentId() -> String { docId }
    func status() throws -> CollabStatus { currentStatus }
    func takeFrame(sinceRev: UInt64?) throws -> BoardFrame { currentFrame }
    func pointerBatch(samples: [BoardPointerSample], camera: BoardCamera) throws {
        pointerBatches.append((samples, camera))
    }
    func command(command: BoardCommand) throws {
        commands.append(command)
    }
    func sendReaction(emoji: String, x: Double, y: Double) throws {
        reactions.append((emoji, x, y))
    }
    func startTimer(durationSecs: UInt32) throws {
        timerStarts.append(durationSecs)
    }
    func cancelTimer() throws {
        timerCancels += 1
    }
    func uploadBoardImage(input: BoardImageUpload) async throws -> String {
        uploadedImages.append(input)
        return "img-el-1"
    }
    func exportExcalidrawJson() async throws -> String {
        exportExcalidrawCount += 1
        return #"{"type":"excalidraw","version":2,"elements":[]}"#
    }
    func setViewport(rect: BoardRect) throws {}
    func setPointer(point: BoardPoint?, button: BoardPointerButton, tool: BoardPointerTool) throws {
        pointerUpdates.append(point)
    }
    func follow(id: UInt64?) throws {}
    func fitScene() throws {}
    func fitFrame(id: String) throws {}
    func minimap() throws -> BoardMinimap { BoardMinimap(sceneBounds: nil, viewport: nil, items: []) }
    func findText(query: String) throws -> [BoardSearchHit] { [] }
    func fitElement(id: String) throws {}
    func exportSvg(id: String?) throws -> String { "<svg/>" }
    func exportPdf(id: String?) async throws -> Data { Data("%PDF-1.4".utf8) }
    func resolveAsset(storageId: String, size: BoardImageSize) async throws -> String {
        throw FfiError.NotFound(message: "unused")
    }
    func park() throws { parkCount += 1 }
    func retry() throws {}
    func discardLocalEdits() throws {}
    func reloadSaved() throws {}
    func closeWindow() throws { closeCount += 1 }
}

@MainActor
final class WPCollab3bWhiteboardEditTests: XCTestCase {
    private static func emptyStylePatch() -> BoardStylePatch {
        WhiteboardStyleInspectorView.emptyPatch()
    }

    private static func makeEditableStatus(
        phase: CollabPhase = .live,
        save: CollabSaveState = .saved,
        banner: CollabBanner? = nil,
        editable: Bool = true,
        viewOnly: Bool = false,
        hasUnsavedEdits: Bool = false
    ) -> CollabStatus {
        CollabStatus(
            phase: phase,
            save: save,
            banner: banner,
            editable: editable,
            viewOnly: viewOnly,
            hasUnsavedEdits: hasUnsavedEdits,
            users: 2
        )
    }

    private static func makeEditableUiState(
        tool: BoardTool = .select,
        selectionCount: UInt64 = 1,
        mixed: [BoardStyleField] = [.strokeColor, .strokeWidth],
        strokeColor: String? = nil
    ) -> BoardUiState {
        var values = emptyStylePatch()
        values.strokeColor = strokeColor
        values.backgroundColor = "#e0f2fe"
        values.fillStyle = .hachure
        values.strokeStyle = .solid
        values.roughness = 1.0
        values.rounded = true
        values.opacity = 100.0
        return BoardUiState(
            tool: tool,
            toolLocked: false,
            selectionCount: selectionCount,
            locked: false,
            grouped: false,
            style: BoardStyleSummary(values: values, mixed: mixed),
            canUndo: true,
            canRedo: false,
            gridEnabled: true,
            snapEnabled: true,
            cursorKind: .default
        )
    }

    func testDeviceClassIntentEditingPipelineStyleInspectorMixedCalmPillAndTrailingPointerThrottle() async throws {
        // 1. macOS defaults to `.edit`
        #if os(macOS)
        XCTAssertEqual(WhiteboardDocumentSession.defaultDeviceIntent, .edit)
        #endif

        // 2. iPhone (`requestedIntent: .view`) stays strictly read-only even if server says editable
        let phoneFrame = BoardFrame(
            rev: 1,
            full: true,
            upserts: [],
            removes: [],
            order: [],
            backgroundColor: "#ffffff",
            sceneBounds: nil,
            frames: [],
            overlay: nil,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: Self.makeEditableUiState(),
            textEdit: nil
        )
        let phoneMock = EditableBoardSessionMock(status: Self.makeEditableStatus(), frame: phoneFrame)
        let phoneSession = WhiteboardDocumentSession(
            documentId: phoneMock.docId,
            requestedIntent: .view,
            initialStatus: Self.makeEditableStatus(),
            ffiSession: phoneMock,
            openHandler: { _, _, _ in phoneMock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Phone User", color: "#0B7285") }
        )
        phoneSession.refreshFromSession(full: true)
        XCTAssertFalse(phoneSession.canEdit)
        XCTAssertTrue(phoneSession.isPhoneViewOnly)
        XCTAssertFalse(phoneSession.shouldShowStyleInspector)
        XCTAssertEqual(phoneSession.statusPill.label, ClarityStrings.boardViewOnly)
        phoneSession.sendCommand(.undo)
        XCTAssertTrue(phoneMock.commands.isEmpty, "Phone view-only session must never emit editing commands")

        // 3. Editable desktop/iPad session: pointerBatch, commands, inline text edit, reactions, timer, image upload, excalidraw export
        let editTextReq = BoardTextEditRequest(
            elementId: "txt-1",
            containerId: "node-1",
            text: "Architecture Notes",
            bounds: BoardRect(x: 100, y: 80, width: 180, height: 40),
            angle: 0,
            fontFamily: 2,
            fontSize: 18
        )
        let editFrame = BoardFrame(
            rev: 1,
            full: true,
            upserts: [],
            removes: [],
            order: [],
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 0, y: 0, width: 800, height: 500),
            frames: [],
            overlay: nil,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: Self.makeEditableUiState(tool: .select, selectionCount: 2, mixed: [.strokeColor, .strokeWidth]),
            textEdit: editTextReq
        )
        let editMock = EditableBoardSessionMock(
            status: Self.makeEditableStatus(phase: .live, save: .saving, hasUnsavedEdits: true),
            frame: editFrame
        )
        let editSession = WhiteboardDocumentSession(
            documentId: editMock.docId,
            requestedIntent: .edit,
            initialStatus: editMock.currentStatus,
            ffiSession: editMock,
            openHandler: { _, _, _ in editMock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Alex Rivera", color: "#0B7285") }
        )
        editSession.refreshFromSession(full: true)
        XCTAssertTrue(editSession.canEdit)
        XCTAssertTrue(editSession.shouldShowStyleInspector)
        XCTAssertEqual(editSession.ui?.style.mixed, [BoardStyleField.strokeColor, .strokeWidth])
        XCTAssertEqual(editSession.textEdit?.elementId, "txt-1")

        // Calm "Saved" pill parity with Memos: Live + (.saving | .unconfirmed) stays calmly on "Saved", instant close!
        XCTAssertEqual(editSession.statusPill.label, ClarityStrings.docStatusSaved)
        XCTAssertFalse(editSession.requiresCloseConfirmation)
        editMock.currentStatus = Self.makeEditableStatus(phase: .live, save: .unconfirmed, hasUnsavedEdits: true)
        editSession.refreshFromSession()
        XCTAssertEqual(editSession.statusPill.label, ClarityStrings.docStatusSaved)
        XCTAssertFalse(editSession.requiresCloseConfirmation)

        // Real Rust unsaveable status: phase = .ended, editable = false, hasUnsavedEdits = true, banner = .editsNotSaved
        // MUST show "Can't save" (NOT "View only") and MUST trigger close confirmation!
        editMock.currentStatus = Self.makeEditableStatus(
            phase: .ended,
            save: .unconfirmed,
            banner: .editsNotSaved,
            editable: false,
            viewOnly: false,
            hasUnsavedEdits: true
        )
        editSession.refreshFromSession()
        XCTAssertFalse(editSession.canEdit)
        XCTAssertEqual(editSession.statusPill.label, ClarityStrings.docStatusProblem)
        XCTAssertTrue(editSession.requiresCloseConfirmation)

        // Guaranteed .up / .cancel forwarding even when canEdit flipped to false mid-stroke!
        let cancelSample = BoardPointerSample(
            position: BoardPoint(x: 120, y: 90),
            phase: .cancel,
            device: .pen,
            modifiers: BoardModifiers(shift: false, alt: false, control: false),
            pressure: 0,
            predicted: false,
            clickCount: 0
        )
        editSession.sendPointerBatch([cancelSample])
        XCTAssertEqual(editMock.pointerBatches.count, 1)
        XCTAssertEqual(editMock.pointerBatches.first?.0.first?.phase, BoardPointerPhase.cancel)

        // Restore live editable state for remaining pipeline checks
        editMock.currentStatus = Self.makeEditableStatus(phase: .live, save: .saved)
        editSession.refreshFromSession()

        // Inline text edit draft safety: editing draft + canvas DOWN auto-commits changed draft
        editSession.activeTextDraft = "Edited Inline"
        let sample = BoardPointerSample(
            position: BoardPoint(x: 120, y: 90),
            phase: .down,
            device: .pen,
            modifiers: BoardModifiers(shift: false, alt: false, control: false),
            pressure: 0.72,
            predicted: false,
            clickCount: 1
        )
        editSession.sendPointerBatch([sample])
        XCTAssertEqual(editMock.pointerBatches.count, 2)
        XCTAssertEqual(editMock.pointerBatches.last?.0.first?.device, BoardPointerDevice.pen)
        XCTAssertEqual(editMock.commands.first, .commitTextEdit(elementId: "txt-1", text: "Edited Inline"))

        // Commands + explicit cancel
        editSession.sendCommand(.setTool(tool: .rectangle))
        editSession.cancelTextEdit()
        XCTAssertEqual(editMock.commands.count, 3)

        // Reactions & timer
        editSession.sendReaction(emoji: "🚀", scenePoint: BoardPoint(x: 200, y: 150))
        editSession.startTimer(durationSecs: 300)
        editSession.cancelTimer()
        XCTAssertEqual(editMock.reactions.count, 1)
        XCTAssertEqual(editMock.timerStarts, [300])
        XCTAssertEqual(editMock.timerCancels, 1)

        // Image upload & Excalidraw JSON export
        let uploadedId = await editSession.uploadBoardImage(
            filename: "diagram.png",
            mimeType: "image/png",
            data: Data([0x89, 0x50, 0x4E, 0x47]),
            width: 320,
            height: 240
        )
        XCTAssertEqual(uploadedId, "img-el-1")
        XCTAssertEqual(editMock.uploadedImages.count, 1)

        let excalJson = await editSession.exportExcalidrawJson()
        XCTAssertNotNil(excalJson)
        XCTAssertEqual(editMock.exportExcalidrawCount, 1)

        // Trailing hover pointer throttle delivers final resting coordinate
        editSession.updatePointer(scenePoint: BoardPoint(x: 10, y: 10))
        editSession.updatePointer(scenePoint: BoardPoint(x: 42, y: 84))
        XCTAssertEqual(editMock.pointerUpdates.count, 1)
        let pointerDeadline = Date().addingTimeInterval(1.5)
        while editMock.pointerUpdates.count < 2 && Date() < pointerDeadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(editMock.pointerUpdates.count, 2)
        XCTAssertEqual(editMock.pointerUpdates.last??.x, 42)
    }

    // MARK: - WP-COLLAB-3b Visual QA Capture (Desktop & iPad Editable Canvas, Light & Dark)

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

    private static func makeEditableQAFrame() -> BoardFrame {
        let rectOps = buildAKDL(version: 2) { d in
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
            // Subtle teal hachure matching the selected `Hatch` chip in the Style Inspector
            d.append(12); d.append(contentsOf: [11, 114, 133, 55]); appendF64(&d, 14.0); appendF64(&d, -Double.pi / 4.0); appendF64(&d, 1.25); appendF64(&d, 7.0); appendF64(&d, 7.0); d.append(0)
            d.append(8); d.append(contentsOf: [11, 114, 133, 255]); appendF64(&d, 2.0); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            d.append(9); appendU16(&d, 2); appendF64(&d, 17); d.append(contentsOf: [15, 23, 42, 255]); appendF64(&d, 12); appendF64(&d, 56); appendF64(&d, 196); d.append(1); appendString(&d, "Selected Component")
            d.append(9); appendU16(&d, 3); appendF64(&d, 12); d.append(contentsOf: [51, 65, 85, 255]); appendF64(&d, 12); appendF64(&d, 80); appendF64(&d, 196); d.append(1); appendString(&d, "Editable Selection")
        }

        let diamondOps = buildAKDL(version: 2) { d in
            d.append(1); d.append(0)
            d.append(2); appendF64(&d, 80); appendF64(&d, 0)
            d.append(3); appendF64(&d, 160); appendF64(&d, 60)
            d.append(3); appendF64(&d, 80); appendF64(&d, 120)
            d.append(3); appendF64(&d, 0); appendF64(&d, 60)
            d.append(6)
            d.append(12); d.append(contentsOf: [217, 119, 6, 95]); appendF64(&d, 14.0); appendF64(&d, -0.5); appendF64(&d, 1.5); appendF64(&d, 4.0); appendF64(&d, 11.0); d.append(1)
            d.append(8); d.append(contentsOf: [180, 83, 9, 255]); appendF64(&d, 2.0); d.append(1); d.append(1); appendU32(&d, 0); appendF64(&d, 0)
            d.append(9); appendU16(&d, 2); appendF64(&d, 14); d.append(contentsOf: [15, 23, 42, 255]); appendF64(&d, 16); appendF64(&d, 64); appendF64(&d, 128); d.append(1); appendString(&d, "Decision")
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

        let overlay = BoardOverlay(
            cursors: [
                BoardCursor(clientId: 7, displayName: "Sofia Lind", color: "#0B7285", x: 580, y: 255, button: .up, tool: .pointer, viewportBounds: nil, isFollowed: false, selectedElementIds: []),
            ],
            laserTrails: [],
            timer: nil,
            frameLabels: [],
            presenter: nil,
            selectionBox: selBox,
            marquee: nil,
            snapGuides: [
                BoardSnapGuide(start: BoardPoint(x: 236, y: 180), end: BoardPoint(x: 720, y: 180)),
            ],
            bindingHalo: nil,
            eraserTrail: [],
            gridSpacing: 20.0
        )

        return BoardFrame(
            rev: 12,
            full: true,
            upserts: items,
            removes: [],
            order: items.map(\.id),
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 160, y: 40, width: 620, height: 320),
            frames: [],
            overlay: overlay,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: Self.makeEditableUiState(tool: .select, selectionCount: 1, mixed: [.strokeWidth], strokeColor: "#0b7285"),
            textEdit: nil
        )
    }

    func testCaptureWPCollab3bVisualQABundle() throws {
        guard let outDir = ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPCOLLAB3B_QA"], !outDir.isEmpty else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPCOLLAB3B_QA=/path/to/dir to capture WP-COLLAB-3b Visual QA PNGs.")
        }
        #if os(macOS)
        try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)

        let frame = Self.makeEditableQAFrame()
        let status = Self.makeEditableStatus(phase: .live, save: .saved)
        let info = FfiDocumentInfo(
            card: FfiDocumentCard(
                id: "doc-edit-board-1",
                kind: .whiteboard,
                title: "Q3 Product Architecture",
                url: "https://alkem.io/board/doc-edit-board-1",
                previewUrl: nil,
                context: "Design Systems"
            ),
            can: DocumentCan(read: true, edit: true, rename: true, delete: false, share: true, sign: false),
            updatedAt: "2026-12-21T08:30:00Z",
            draftExpiresAt: nil
        )

        func makeSession(viewport: CGSize) -> WhiteboardDocumentSession {
            let mock = EditableBoardSessionMock(status: status, frame: frame)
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
            // Shift camera slightly right of the contextual Style Inspector so all 8 selection handles are unobstructed.
            s.zoomBy(factor: 0.72, viewportSize: viewport)
            s.panBy(deltaX: 110, deltaY: 16, viewportSize: viewport)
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

        // Desktop Editable Whiteboard (Light & Dark)
        let desktopSession = makeSession(viewport: CGSize(width: 1180, height: 708))
        try renderPNG(
            WhiteboardWindowView(session: desktopSession, isCompactPhone: false).preferredColorScheme(.light),
            size: CGSize(width: 1180, height: 760),
            appearance: .aqua,
            filename: "01-whiteboard-edit-desktop-light.png"
        )
        try renderPNG(
            WhiteboardWindowView(session: desktopSession, isCompactPhone: false).preferredColorScheme(.dark),
            size: CGSize(width: 1180, height: 760),
            appearance: .darkAqua,
            filename: "01-whiteboard-edit-desktop-dark.png"
        )

        // iPad Editable Whiteboard (Light & Dark)
        let ipadSession = makeSession(viewport: CGSize(width: 1024, height: 716))
        try renderPNG(
            WhiteboardWindowView(session: ipadSession, isCompactPhone: false).preferredColorScheme(.light),
            size: CGSize(width: 1024, height: 768),
            appearance: .aqua,
            filename: "02-whiteboard-edit-ipad-light.png"
        )
        try renderPNG(
            WhiteboardWindowView(session: ipadSession, isCompactPhone: false).preferredColorScheme(.dark),
            size: CGSize(width: 1024, height: 768),
            appearance: .darkAqua,
            filename: "02-whiteboard-edit-ipad-dark.png"
        )
        #endif
    }

    func testDeltaFrameNilOverlayPreservesSelectionBoxWhileFullFrameNilOverlayClearsIt() {
        let selBox = BoardSelectionBox(
            bounds: BoardRect(x: 100, y: 80, width: 200, height: 120),
            angle: 0,
            handles: [
                BoardHandle(kind: .northWest, position: BoardPoint(x: 100, y: 80)),
                BoardHandle(kind: .southEast, position: BoardPoint(x: 300, y: 200)),
            ]
        )
        let initialOverlay = BoardOverlay(
            cursors: [],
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
        )
        let fullWithSelection = BoardFrame(
            rev: 1,
            full: true,
            upserts: [],
            removes: [],
            order: [],
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 0, y: 0, width: 800, height: 600),
            frames: [],
            overlay: initialOverlay,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: Self.makeEditableUiState(tool: .select, selectionCount: 1),
            textEdit: nil
        )
        let mock = EditableBoardSessionMock(status: Self.makeEditableStatus(), frame: fullWithSelection)
        let session = WhiteboardDocumentSession(
            documentId: mock.docId,
            requestedIntent: .edit,
            initialStatus: mock.currentStatus,
            ffiSession: mock,
            openHandler: { _, _, _ in mock },
            infoHandler: { _ in nil },
            identityProvider: { CollabIdentity(name: "Alex Rivera", color: "#0B7285") }
        )
        session.refreshFromSession(full: true)
        XCTAssertEqual(session.overlay?.selectionBox, selBox)

        // Delta frame with overlay == nil (e.g., mouseUp leaving selection unchanged) MUST preserve selectionBox.
        mock.currentFrame = BoardFrame(
            rev: 2,
            full: false,
            upserts: [],
            removes: [],
            order: nil,
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 0, y: 0, width: 800, height: 600),
            frames: [],
            overlay: nil,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: nil,
            textEdit: nil
        )
        session.refreshFromSession()
        XCTAssertEqual(session.overlay?.selectionBox, selBox, "Delta frame with nil overlay must preserve existing selectionBox")

        // Full frame with overlay == nil MUST clear overlay.
        mock.currentFrame = BoardFrame(
            rev: 3,
            full: true,
            upserts: [],
            removes: [],
            order: [],
            backgroundColor: "#ffffff",
            sceneBounds: BoardRect(x: 0, y: 0, width: 800, height: 600),
            frames: [],
            overlay: nil,
            cameraRequest: nil,
            effects: [],
            assetRequests: [],
            ui: Self.makeEditableUiState(tool: .select, selectionCount: 0),
            textEdit: nil
        )
        session.refreshFromSession(full: true)
        XCTAssertNil(session.overlay, "Full frame with nil overlay must clear overlay")
    }
}
