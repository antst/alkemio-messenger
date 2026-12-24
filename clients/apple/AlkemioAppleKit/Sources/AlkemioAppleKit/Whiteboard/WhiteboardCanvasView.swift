import AlkemioFFI
import CoreGraphics
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native Core Graphics AKDL v1/v2 Whiteboard Canvas with local GPU/CG camera, interactive pointer
/// & Apple Pencil pipeline, editing overlays, inline text editing, and crisp screen-space
/// collaboration overlays (`WP-COLLAB-2b` & `WP-COLLAB-3b`).
public struct WhiteboardCanvasView: View {
    @Bindable public var session: WhiteboardDocumentSession
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isInlineTextFocused: Bool
    @State private var focusedTextElementId: String?

    public init(session: WhiteboardDocumentSession) {
        self.session = session
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                #if os(macOS)
                MacWhiteboardCanvasRepresentable(
                    session: session,
                    isDark: colorScheme == .dark,
                    renderRevision: session.renderRevision,
                    camera: session.camera,
                    cursorKind: session.ui?.cursorKind ?? .default
                )
                #else
                IOSWhiteboardCanvasRepresentable(
                    session: session,
                    isDark: colorScheme == .dark,
                    renderRevision: session.renderRevision,
                    camera: session.camera
                )
                #endif

                screenSpaceOverlays(viewSize: geo.size)
                    .allowsHitTesting(false)

                if let editReq = session.textEdit, session.canEdit {
                    inlineTextEditorOverlay(editReq)
                }
            }
            .onAppear {
                session.updateViewportSize(geo.size)
            }
            .onChange(of: geo.size) { _, nextSize in
                session.updateViewportSize(nextSize)
            }
            .onChange(of: session.textEdit?.elementId) { _, nextId in
                isInlineTextFocused = (nextId != nil)
                if let nextId {
                    focusedTextElementId = nextId
                }
            }
            .onChange(of: isInlineTextFocused) { wasFocused, nowFocused in
                if nowFocused {
                    focusedTextElementId = session.textEdit?.elementId
                } else if wasFocused && !nowFocused, let expectedId = focusedTextElementId {
                    focusedTextElementId = nil
                    session.commitOrCancelActiveTextEditIfNeeded(forElementId: expectedId)
                }
            }
        }
    }

    // MARK: - Inline Native Text Editor Overlay

    @ViewBuilder
    private func inlineTextEditorOverlay(_ req: BoardTextEditRequest) -> some View {
        let cam = session.camera
        let origin = cam.sceneToView(CGPoint(x: req.bounds.x, y: req.bounds.y))
        let w = max(120, req.bounds.width * cam.zoom)
        let h = max(36, req.bounds.height * cam.zoom)
        let scaledFontSize = max(11, min(72, req.fontSize * cam.zoom))

        VStack(alignment: .leading, spacing: 4) {
            TextEditor(text: $session.activeTextDraft)
                .focused($isInlineTextFocused)
                .font(.system(size: scaledFontSize))
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(width: w, height: h)
                .background(Color.white.opacity(0.95), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.accent, lineWidth: 1.5)
                )
                .foregroundStyle(Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0))
                .rotationEffect(.radians(req.angle))
                .onKeyPress(.escape) {
                    session.cancelTextEdit()
                    return .handled
                }
                .onKeyPress(keys: [.return]) { press in
                    if press.modifiers.contains(.command) || press.modifiers.contains(.control) {
                        session.commitTextEdit(elementId: req.elementId, text: session.activeTextDraft)
                        return .handled
                    }
                    return .ignored
                }

            HStack(spacing: 6) {
                Button("Done") {
                    session.commitTextEdit(elementId: req.elementId, text: session.activeTextDraft)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                Button(ClarityStrings.signinCancel) {
                    session.cancelTextEdit()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .offset(x: origin.x, y: origin.y)
        .onAppear {
            isInlineTextFocused = true
        }
    }

    // MARK: - Crisp 1x Screen-Space Overlays

    @ViewBuilder
    private func screenSpaceOverlays(viewSize: CGSize) -> some View {
        let cam = session.camera
        ZStack(alignment: .topLeading) {
            // 1. Frame labels above each frame
            let labels = session.overlay?.frameLabels ?? session.frames
            ForEach(labels, id: \.id) { frame in
                if !frame.name.isEmpty {
                    let pt = cam.sceneToView(CGPoint(x: frame.x, y: frame.y))
                    if pt.x > -240 && pt.x < viewSize.width + 240 && pt.y > -60 && pt.y < viewSize.height + 60 {
                        Text(frame.name)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                ClarityTokens.Colors.surfaceCanvas.opacity(0.85),
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                            .position(x: pt.x + 48, y: pt.y - 12)
                    }
                }
            }

            // 1b. Editing overlays (constant screen size: binding halo, snap guides, marquee, eraser trail, selection box)
            if let overlay = session.overlay {
                Canvas { context, _ in
                    // Arrow binding halo
                    if let halo = overlay.bindingHalo {
                        let tl = cam.sceneToView(CGPoint(x: halo.x, y: halo.y))
                        let rect = CGRect(
                            x: tl.x - 4,
                            y: tl.y - 4,
                            width: halo.width * cam.zoom + 8,
                            height: halo.height * cam.zoom + 8
                        )
                        let path = Path(roundedRect: rect, cornerRadius: 8)
                        context.stroke(
                            path,
                            with: .color(Color(red: 11.0 / 255.0, green: 114.0 / 255.0, blue: 133.0 / 255.0).opacity(0.7)),
                            style: StrokeStyle(lineWidth: 2.5)
                        )
                    }

                    // Snap alignment guides
                    for guide in overlay.snapGuides {
                        var path = Path()
                        path.move(to: cam.sceneToView(CGPoint(x: guide.start.x, y: guide.start.y)))
                        path.addLine(to: cam.sceneToView(CGPoint(x: guide.end.x, y: guide.end.y)))
                        context.stroke(
                            path,
                            with: .color(Color(red: 225.0 / 255.0, green: 29.0 / 255.0, blue: 72.0 / 255.0).opacity(0.85)),
                            style: StrokeStyle(lineWidth: 1.0, dash: [4, 3])
                        )
                    }

                    // Marquee box
                    if let marquee = overlay.marquee {
                        let tl = cam.sceneToView(CGPoint(x: marquee.x, y: marquee.y))
                        let rect = CGRect(
                            x: tl.x,
                            y: tl.y,
                            width: marquee.width * cam.zoom,
                            height: marquee.height * cam.zoom
                        )
                        let path = Path(rect)
                        let accent = Color(red: 11.0 / 255.0, green: 114.0 / 255.0, blue: 133.0 / 255.0)
                        context.fill(path, with: .color(accent.opacity(0.10)))
                        context.stroke(path, with: .color(accent.opacity(0.85)), style: StrokeStyle(lineWidth: 1.0))
                    }

                    // Eraser trail
                    if overlay.eraserTrail.count >= 2 {
                        var path = Path()
                        for (idx, pt) in overlay.eraserTrail.enumerated() {
                            let v = cam.sceneToView(CGPoint(x: pt.x, y: pt.y))
                            if idx == 0 { path.move(to: v) } else { path.addLine(to: v) }
                        }
                        context.stroke(
                            path,
                            with: .color(Color(red: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0).opacity(0.55)),
                            style: StrokeStyle(lineWidth: 12.0, lineCap: .round, lineJoin: .round)
                        )
                    }

                    // Selection bounding box + constant-size handles
                    if let sel = overlay.selectionBox {
                        let accent = Color(red: 11.0 / 255.0, green: 114.0 / 255.0, blue: 133.0 / 255.0)
                        let cx = sel.bounds.x + sel.bounds.width * 0.5
                        let cy = sel.bounds.y + sel.bounds.height * 0.5
                        let centerView = cam.sceneToView(CGPoint(x: cx, y: cy))
                        let vw = sel.bounds.width * cam.zoom
                        let vh = sel.bounds.height * cam.zoom

                        var boxCtx = context
                        boxCtx.translateBy(x: centerView.x, y: centerView.y)
                        boxCtx.rotate(by: .radians(sel.angle))
                        let boxRect = CGRect(x: -vw * 0.5, y: -vh * 0.5, width: vw, height: vh)
                        boxCtx.stroke(Path(boxRect), with: .color(accent), style: StrokeStyle(lineWidth: 1.5))

                        // Rotation stem if a rotate handle is present
                        if let rotHandle = sel.handles.first(where: { $0.kind == .rotate }) {
                            let rotView = cam.sceneToView(CGPoint(x: rotHandle.position.x, y: rotHandle.position.y))
                            let topMid = CGPoint(
                                x: centerView.x + sin(sel.angle) * (vh * 0.5),
                                y: centerView.y - cos(sel.angle) * (vh * 0.5)
                            )
                            var stem = Path()
                            stem.move(to: topMid)
                            stem.addLine(to: rotView)
                            context.stroke(stem, with: .color(accent), style: StrokeStyle(lineWidth: 1.25))
                        }

                        for handle in sel.handles {
                            let hp = cam.sceneToView(CGPoint(x: handle.position.x, y: handle.position.y))
                            switch handle.kind {
                            case .rotate, .start, .end:
                                let circle = Path(ellipseIn: CGRect(x: hp.x - 4.5, y: hp.y - 4.5, width: 9, height: 9))
                                context.fill(circle, with: .color(.white))
                                context.stroke(circle, with: .color(accent), style: StrokeStyle(lineWidth: 1.5))
                            default:
                                let sq = Path(roundedRect: CGRect(x: hp.x - 4, y: hp.y - 4, width: 8, height: 8), cornerRadius: 1.5)
                                context.fill(sq, with: .color(.white))
                                context.stroke(sq, with: .color(accent), style: StrokeStyle(lineWidth: 1.5))
                            }
                        }
                    }
                }
            }

            // 1c. Find on Canvas highlights (subtle tint on ALL matches, prominent border on active match)
            if session.isFindVisible && !session.findHits.isEmpty {
                ForEach(Array(session.findHits.enumerated()), id: \.offset) { idx, hit in
                    let isActive = idx == session.activeFindIndex
                    let tl = cam.sceneToView(CGPoint(x: hit.bounds.x, y: hit.bounds.y))
                    let w = max(12, hit.bounds.width * cam.zoom)
                    let h = max(12, hit.bounds.height * cam.zoom)
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(red: 245.0 / 255.0, green: 158.0 / 255.0, blue: 11.0 / 255.0).opacity(isActive ? 0.18 : 0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    Color(red: 217.0 / 255.0, green: 119.0 / 255.0, blue: 6.0 / 255.0).opacity(isActive ? 1.0 : 0.55),
                                    lineWidth: isActive ? 2.5 : 1.5
                                )
                        )
                        .frame(width: w + 10, height: h + 10)
                        .position(x: tl.x + w * 0.5, y: tl.y + h * 0.5)
                }
            }

            // 2. Laser trails (use canvas luminance so crimson laser stays saturated on white boards under Dark chrome)
            if let trails = session.overlay?.laserTrails, !trails.isEmpty {
                let canvasIsDark = AKDLRenderer.isDarkBackground(
                    fromHex: session.backgroundColor,
                    fallbackIsDark: colorScheme == .dark
                )
                Canvas { context, _ in
                    for trail in trails where trail.points.count >= 2 {
                        var path = Path()
                        for (idx, pt) in trail.points.enumerated() {
                            let viewPt = cam.sceneToView(CGPoint(x: pt.x, y: pt.y))
                            if idx == 0 {
                                path.move(to: viewPt)
                            } else {
                                path.addLine(to: viewPt)
                            }
                        }
                        let color = MemoFlowRenderer.color(fromHex: trail.color, isDark: canvasIsDark)
                        context.stroke(
                            path,
                            with: .color(color.opacity(0.85)),
                            style: StrokeStyle(lineWidth: 3.0, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
            }

            // 3. Remote collaborator cursors
            if let cursors = session.overlay?.cursors {
                ForEach(cursors, id: \.clientId) { cursor in
                    let pt = cam.sceneToView(CGPoint(x: cursor.x, y: cursor.y))
                    if pt.x > -100 && pt.x < viewSize.width + 100 && pt.y > -60 && pt.y < viewSize.height + 60 {
                        remoteCursorView(cursor)
                            .position(x: pt.x + 28, y: pt.y + 12)
                    }
                }
            }

            // 4. Floating emoji reactions
            ForEach(session.floatingReactions) { reaction in
                let pt = cam.sceneToView(CGPoint(x: reaction.x, y: reaction.y))
                VStack(spacing: 2) {
                    Text(reaction.emoji)
                        .font(.system(size: 26))
                    if !reaction.senderName.isEmpty {
                        let bg = MemoFlowRenderer.color(fromHex: reaction.color, isDark: colorScheme == .dark)
                        let ink = Self.contrastingInk(forHex: reaction.color, isDark: colorScheme == .dark)
                        Text(reaction.senderName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(bg, in: Capsule(style: .circular))
                    }
                }
                .position(x: pt.x, y: pt.y - 24)
                .transition(.scale.combined(with: .opacity))
            }

            // 5. Countdown timer chip (top-center; offset below floating Tool Palette when editable)
            if let timer = session.overlay?.timer {
                HStack(spacing: 6) {
                    ClarityIconView(.boardTimer, size: 14, lineWidth: 1.8)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    Text(Self.formatTimer(timer.remainingSeconds))
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    if !timer.startedBy.isEmpty {
                        Text("· \(timer.startedBy)")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
                .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.top, session.canEdit ? 56 : 12)
            }
        }
    }

    private func remoteCursorView(_ cursor: BoardCursor) -> some View {
        let accent = MemoFlowRenderer.color(fromHex: cursor.color, isDark: colorScheme == .dark)
        return HStack(alignment: .top, spacing: 3) {
            Path { p in
                p.move(to: CGPoint(x: 0, y: 0))
                p.addLine(to: CGPoint(x: 11, y: 9))
                p.addLine(to: CGPoint(x: 5.5, y: 9.5))
                p.addLine(to: CGPoint(x: 3.5, y: 14.5))
                p.closeSubpath()
            }
            .fill(accent)
            .overlay(
                Path { p in
                    p.move(to: CGPoint(x: 0, y: 0))
                    p.addLine(to: CGPoint(x: 11, y: 9))
                    p.addLine(to: CGPoint(x: 5.5, y: 9.5))
                    p.addLine(to: CGPoint(x: 3.5, y: 14.5))
                    p.closeSubpath()
                }
                .stroke(Color.white, lineWidth: 1)
            )
            .frame(width: 12, height: 15)

            if !cursor.displayName.isEmpty {
                let ink = Self.contrastingInk(forHex: cursor.color, isDark: colorScheme == .dark)
                Text(cursor.displayName)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent, in: Capsule(style: .circular))
                    .offset(y: 7)
            }
        }
    }

    /// Selects dark or white ink based on higher WCAG 2.1 contrast ratio against the pill background.
    static func contrastingInk(forHex raw: String, isDark: Bool) -> Color {
        let color = MemoFlowRenderer.color(fromHex: raw, isDark: isDark)
        #if os(macOS)
        let resolved = NSColor(color).usingColorSpace(.sRGB)
        let r = Double(resolved?.redComponent ?? 0.04)
        let g = Double(resolved?.greenComponent ?? 0.45)
        let b = Double(resolved?.blueComponent ?? 0.52)
        #else
        var rF: CGFloat = 0.04
        var gF: CGFloat = 0.45
        var bF: CGFloat = 0.52
        var aF: CGFloat = 1.0
        UIColor(color).getRed(&rF, green: &gF, blue: &bF, alpha: &aF)
        let r = Double(rF)
        let g = Double(gF)
        let b = Double(bF)
        #endif
        func linearize(_ c: Double) -> Double {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let lum = 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        let contrastWithWhite = (1.0 + 0.05) / (lum + 0.05)
        let contrastWithDark = (lum + 0.05) / (0.015 + 0.05)
        return contrastWithDark > contrastWithWhite
            ? Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0)
            : .white
    }

    public static func formatTimer(_ remainingSeconds: UInt32) -> String {
        if remainingSeconds == 0 {
            return ClarityStrings.boardTimerDone
        }
        let mins = remainingSeconds / 60
        let secs = remainingSeconds % 60
        return String(format: "%d:%02d", mins, secs)
    }

    /// Shared viewport-culled Core Graphics draw pass used by both macOS and iOS canvas views.
    @MainActor
    static func drawBoard(
        session: WhiteboardDocumentSession,
        in ctx: CGContext,
        viewSize: CGSize,
        isDark: Bool
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: CGRect(origin: .zero, size: viewSize))

        let canvasIsDark = AKDLRenderer.isDarkBackground(fromHex: session.backgroundColor, fallbackIsDark: isDark)

        // Fill background
        ctx.saveGState()
        ctx.setFillColor(AKDLRenderer.cgColor(fromHex: session.backgroundColor, fallbackIsDark: isDark))
        ctx.fill(CGRect(origin: .zero, size: viewSize))
        ctx.restoreGState()

        let cam = session.camera
        let visibleScene = cam.visibleSceneRect(viewSize: viewSize).insetBy(dx: -64, dy: -64)

        // Optional canvas dot grid (`overlay.gridSpacing`)
        if let spacing = session.overlay?.gridSpacing, spacing > 1.0, spacing * cam.zoom >= 6.0 {
            ctx.saveGState()
            let dotColor = canvasIsDark
                ? AKDLColor(r: 255, g: 255, b: 255, a: 36).cgColor
                : AKDLColor(r: 15, g: 23, b: 42, a: 32).cgColor
            ctx.setFillColor(dotColor)
            let startX = floor(visibleScene.minX / spacing) * spacing
            let startY = floor(visibleScene.minY / spacing) * spacing
            let endX = visibleScene.maxX
            let endY = visibleScene.maxY
            var x = startX
            while x <= endX {
                var y = startY
                while y <= endY {
                    let vp = cam.sceneToView(CGPoint(x: x, y: y))
                    ctx.fill(CGRect(x: vp.x - 0.75, y: vp.y - 0.75, width: 1.5, height: 1.5))
                    y += spacing
                }
                x += spacing
            }
            ctx.restoreGState()
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: cam.offsetX, y: cam.offsetY)
        ctx.scaleBy(x: cam.zoom, y: cam.zoom)

        // Render base layer first, then lifted layer in retained z-order, culling off-screen bounds.
        for targetLayer in [BoardLayer.base, BoardLayer.lifted] {
            for id in session.itemOrder {
                guard let item = session.itemsById[id], item.layer == targetLayer else { continue }
                let b = CGRect(x: item.bounds.x, y: item.bounds.y, width: item.bounds.width, height: item.bounds.height)
                if b.width > 0 && b.height > 0 && !visibleScene.intersects(b) {
                    continue
                }
                guard let decoded = session.decodedOpsById[id], !decoded.ops.isEmpty else { continue }
                AKDLRenderer.renderItem(item, ops: decoded.ops, in: ctx, images: session.imagesByFileId, isDark: canvasIsDark)
            }
        }
    }
}

#if os(macOS)
private struct MacWhiteboardCanvasRepresentable: NSViewRepresentable {
    let session: WhiteboardDocumentSession
    let isDark: Bool
    let renderRevision: UInt64
    let camera: AKDLRenderer.Camera
    let cursorKind: BoardCursorKind

    func makeNSView(context: Context) -> MacWhiteboardNSView {
        MacWhiteboardNSView(session: session, isDark: isDark)
    }

    func updateNSView(_ nsView: MacWhiteboardNSView, context: Context) {
        nsView.session = session
        nsView.isDark = isDark
        nsView.cursorKind = cursorKind
        nsView.needsDisplay = true
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

private final class MacWhiteboardNSView: NSView {
    var session: WhiteboardDocumentSession
    var isDark: Bool
    var cursorKind: BoardCursorKind = .default
    private var lastPanPoint: CGPoint?
    private var isPointerStrokeActive: Bool = false
    private var lastStrokePoint: CGPoint = .zero
    private var isSpaceHeld: Bool = false
    private var trackingArea: NSTrackingArea?
    private var appResignObserver: NSObjectProtocol?
    private var windowResignObserver: NSObjectProtocol?
    private var wheelHoverDebounceTask: Task<Void, Never>?

    init(session: WhiteboardDocumentSession, isDark: Bool) {
        self.session = session
        self.isDark = isDark
        super.init(frame: .zero)
        // Clip Core Graphics drawing strictly to the canvas bounds so shapes never bleed over header chrome.
        wantsLayer = true
        layer?.masksToBounds = true
        // Redraw cleanly during live window resize so Core Graphics content never stretches.
        layerContentsRedrawPolicy = .duringViewResize
        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cancelActiveStrokeAndPanState()
        }
    }

    deinit {
        wheelHoverDebounceTask?.cancel()
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
        }
        if let windowResignObserver {
            NotificationCenter.default.removeObserver(windowResignObserver)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let windowResignObserver {
            NotificationCenter.default.removeObserver(windowResignObserver)
            self.windowResignObserver = nil
        }
        if newWindow == nil {
            cancelActiveStrokeAndPanState()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let win = window else { return }
        windowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: win,
            queue: .main
        ) { [weak self] _ in
            self?.cancelActiveStrokeAndPanState()
        }
    }

    private func cancelActiveStrokeAndPanState() {
        isSpaceHeld = false
        lastPanPoint = nil
        if isPointerStrokeActive {
            isPointerStrokeActive = false
            let cancelSample = BoardPointerSample(
                position: BoardPoint(x: lastStrokePoint.x, y: lastStrokePoint.y),
                phase: .cancel,
                device: .mouse,
                modifiers: BoardModifiers(shift: false, alt: false, control: false),
                pressure: 0,
                predicted: false,
                clickCount: 0
            )
            MainActor.assumeIsolated {
                session.sendPointerBatch([cancelSample])
            }
        }
        window?.invalidateCursorRects(for: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        let cursor: NSCursor
        if isSpaceHeld || lastPanPoint != nil {
            cursor = lastPanPoint != nil ? .closedHand : .openHand
        } else {
            switch cursorKind {
            case .default: cursor = .arrow
            case .crosshair, .eraser, .resize, .rotate: cursor = .crosshair
            case .grab: cursor = .openHand
            case .grabbing: cursor = .closedHand
            case .text: cursor = .iBeam
            }
        }
        addCursorRect(bounds, cursor: cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        MainActor.assumeIsolated {
            WhiteboardCanvasView.drawBoard(session: session, in: ctx, viewSize: bounds.size, isDark: isDark)
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 { // Space
            isSpaceHeld = true
            window?.invalidateCursorRects(for: self)
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            isSpaceHeld = false
            window?.invalidateCursorRects(for: self)
            return
        }
        super.keyUp(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let factor = exp(Double(event.scrollingDeltaY) * 0.008)
            MainActor.assumeIsolated {
                session.zoomBy(factor: factor, anchor: loc, viewportSize: bounds.size)
                if event.phase == .ended || event.momentumPhase == .ended {
                    wheelHoverDebounceTask?.cancel()
                    session.syncCameraHover(viewPoint: loc)
                } else if event.phase.isEmpty {
                    // Debounce discrete mouse wheel ticks before syncing hover camera to Rust.
                    wheelHoverDebounceTask?.cancel()
                    wheelHoverDebounceTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        guard let self, !Task.isCancelled else { return }
                        self.session.syncCameraHover(viewPoint: loc)
                    }
                }
            }
        } else {
            let mult: Double = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            MainActor.assumeIsolated {
                session.panBy(
                    deltaX: Double(event.scrollingDeltaX) * mult,
                    deltaY: Double(event.scrollingDeltaY) * mult,
                    viewportSize: bounds.size
                )
            }
        }
    }

    override func magnify(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        let factor = max(0.25, min(4.0, 1.0 + Double(event.magnification)))
        MainActor.assumeIsolated {
            session.zoomBy(factor: factor, anchor: loc, viewportSize: bounds.size)
            if event.phase == .ended || event.phase == .cancelled {
                session.syncCameraHover(viewPoint: loc)
            }
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        lastPanPoint = convert(event.locationInWindow, from: nil)
        window?.invalidateCursorRects(for: self)
    }

    override func otherMouseDragged(with event: NSEvent) {
        guard let prev = lastPanPoint else { return }
        let loc = convert(event.locationInWindow, from: nil)
        lastPanPoint = loc
        MainActor.assumeIsolated {
            session.panBy(deltaX: loc.x - prev.x, deltaY: loc.y - prev.y, viewportSize: bounds.size)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        lastPanPoint = nil
        window?.invalidateCursorRects(for: self)
    }

    private func makeSample(event: NSEvent, phase: BoardPointerPhase) -> BoardPointerSample {
        let loc = convert(event.locationInWindow, from: nil)
        let mods = event.modifierFlags
        let isPen = event.subtype == .tabletPoint
        let pressure: Double = isPen ? Double(max(0, min(1, event.pressure))) : 0.5
        return BoardPointerSample(
            position: BoardPoint(x: loc.x, y: loc.y),
            phase: phase,
            device: isPen ? .pen : .mouse,
            modifiers: BoardModifiers(
                shift: mods.contains(.shift),
                alt: mods.contains(.option),
                control: mods.contains(.command) || mods.contains(.control)
            ),
            pressure: pressure,
            predicted: false,
            clickCount: UInt8(min(max(event.clickCount, 0), 255))
        )
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let loc = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated {
            if !session.canEdit || session.activeTool == .hand || isSpaceHeld {
                session.commitOrCancelActiveTextEditIfNeeded()
                lastPanPoint = loc
                isPointerStrokeActive = false
            } else {
                isPointerStrokeActive = true
                lastStrokePoint = loc
                lastPanPoint = nil
                session.sendPointerBatch([makeSample(event: event, phase: .down)])
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated {
            if isPointerStrokeActive {
                lastStrokePoint = loc
                session.sendPointerBatch([makeSample(event: event, phase: .move)])
            } else if let prev = lastPanPoint {
                lastPanPoint = loc
                session.panBy(deltaX: loc.x - prev.x, deltaY: loc.y - prev.y, viewportSize: bounds.size)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        MainActor.assumeIsolated {
            if isPointerStrokeActive {
                isPointerStrokeActive = false
                session.sendPointerBatch([makeSample(event: event, phase: .up)])
            }
            lastPanPoint = nil
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        MainActor.assumeIsolated {
            let scenePt = session.camera.viewToScene(loc)
            session.updatePointer(scenePoint: BoardPoint(x: scenePt.x, y: scenePt.y))
        }
    }

    override func mouseExited(with event: NSEvent) {
        MainActor.assumeIsolated {
            session.updatePointer(scenePoint: nil)
        }
    }
}
#else
private struct IOSWhiteboardCanvasRepresentable: UIViewRepresentable {
    let session: WhiteboardDocumentSession
    let isDark: Bool
    let renderRevision: UInt64
    let camera: AKDLRenderer.Camera

    func makeUIView(context: Context) -> IOSWhiteboardUIView {
        IOSWhiteboardUIView(session: session, isDark: isDark)
    }

    func updateUIView(_ uiView: IOSWhiteboardUIView, context: Context) {
        uiView.session = session
        uiView.isDark = isDark
        uiView.setNeedsDisplay()
    }
}

private final class IOSWhiteboardUIView: UIView {
    var session: WhiteboardDocumentSession
    var isDark: Bool
    private var activeStrokeTouch: UITouch?
    private var activeStrokeStartTime: TimeInterval = 0
    private var activeStrokeWasTouch: Bool = false

    init(session: WhiteboardDocumentSession, isDark: Bool) {
        self.session = session
        self.isDark = isDark
        super.init(frame: .zero)
        isOpaque = true
        clipsToBounds = true
        isMultipleTouchEnabled = true
        // Redraw cleanly on rotation / Split View resize instead of UIKit's default `.scaleToFill` bitmap stretch.
        contentMode = .redraw

        let directOnly: [NSNumber] = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 2
        pan.allowedTouchTypes = directOnly
        pan.cancelsTouchesInView = false
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = directOnly
        pinch.cancelsTouchesInView = false
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.allowedTouchTypes = directOnly
        doubleTap.cancelsTouchesInView = false
        addGestureRecognizer(pan)
        addGestureRecognizer(pinch)
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        MainActor.assumeIsolated {
            WhiteboardCanvasView.drawBoard(session: session, in: ctx, viewSize: bounds.size, isDark: isDark)
        }
    }

    private func makeTouchSample(_ touch: UITouch, phase: BoardPointerPhase, predicted: Bool) -> BoardPointerSample {
        let loc = touch.location(in: self)
        let isPen = touch.type == .pencil
        let pressure: Double
        if touch.maximumPossibleForce > 0 {
            pressure = Double(max(0, min(1, touch.force / touch.maximumPossibleForce)))
        } else {
            pressure = 0.5
        }
        return BoardPointerSample(
            position: BoardPoint(x: loc.x, y: loc.y),
            phase: phase,
            device: isPen ? .pen : .touch,
            modifiers: BoardModifiers(shift: false, alt: false, control: false),
            pressure: pressure,
            predicted: predicted,
            clickCount: UInt8(min(max(touch.tapCount, 0), 255))
        )
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        MainActor.assumeIsolated {
            guard session.canEdit, session.activeTool != .hand else { return }
            let allTouches = event?.allTouches ?? touches

            // Apple Pencil always wins: even if a resting palm (.direct) is touching the screen,
            // Pencil DOWN cancels any active finger stroke and begins its own stroke immediately.
            if let pencilTouch = touches.first(where: { $0.type == .pencil }) {
                if let active = activeStrokeTouch, active !== pencilTouch {
                    session.sendPointerBatch([makeTouchSample(active, phase: .cancel, predicted: false)])
                }
                activeStrokeTouch = pencilTouch
                activeStrokeStartTime = Date().timeIntervalSinceReferenceDate
                activeStrokeWasTouch = false
                session.sendPointerBatch([makeTouchSample(pencilTouch, phase: .down, predicted: false)])
                return
            }

            // Ignore palm/finger touches while an Apple Pencil stroke is active.
            if activeStrokeTouch?.type == .pencil {
                return
            }

            let directCount = allTouches.filter { $0.type == .direct }.count
            // 150 ms two-finger pinch override: if a 2nd finger lands within 150 ms of a touch stroke, cancel stroke!
            if let active = activeStrokeTouch,
               activeStrokeWasTouch,
               directCount >= 2,
               (Date().timeIntervalSinceReferenceDate - activeStrokeStartTime) <= 0.15
            {
                let cancelSample = makeTouchSample(active, phase: .cancel, predicted: false)
                activeStrokeTouch = nil
                session.sendPointerBatch([cancelSample])
                return
            }
            guard activeStrokeTouch == nil, directCount == 1, let touch = touches.first else { return }
            activeStrokeTouch = touch
            activeStrokeStartTime = Date().timeIntervalSinceReferenceDate
            activeStrokeWasTouch = true
            session.sendPointerBatch([makeTouchSample(touch, phase: .down, predicted: false)])
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        MainActor.assumeIsolated {
            guard let active = activeStrokeTouch, touches.contains(active) else { return }
            var samples: [BoardPointerSample] = []
            if let coalesced = event?.coalescedTouches(for: active), !coalesced.isEmpty {
                for t in coalesced {
                    samples.append(makeTouchSample(t, phase: .move, predicted: false))
                }
            } else {
                samples.append(makeTouchSample(active, phase: .move, predicted: false))
            }
            if active.type == .pencil, let predicted = event?.predictedTouches(for: active), !predicted.isEmpty {
                for p in predicted {
                    samples.append(makeTouchSample(p, phase: .move, predicted: true))
                }
            }
            session.sendPointerBatch(samples)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        MainActor.assumeIsolated {
            guard let active = activeStrokeTouch, touches.contains(active) else { return }
            activeStrokeTouch = nil
            session.sendPointerBatch([makeTouchSample(active, phase: .up, predicted: false)])
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        MainActor.assumeIsolated {
            guard let active = activeStrokeTouch, touches.contains(active) else { return }
            activeStrokeTouch = nil
            session.sendPointerBatch([makeTouchSample(active, phase: .cancel, predicted: false)])
        }
    }

    @objc private func handlePan(_ gr: UIPanGestureRecognizer) {
        MainActor.assumeIsolated {
            // Suppress camera pan while ANY edit stroke (Pencil or finger) is active.
            if activeStrokeTouch != nil {
                gr.setTranslation(.zero, in: self)
                return
            }
            // When editable and non-hand tool is active, require 2 fingers to pan (1 finger/Pencil draws).
            if session.canEdit && session.activeTool != .hand && gr.numberOfTouches < 2 {
                gr.setTranslation(.zero, in: self)
                return
            }
            let delta = gr.translation(in: self)
            gr.setTranslation(.zero, in: self)
            if gr.state == .changed {
                session.panBy(deltaX: delta.x, deltaY: delta.y, viewportSize: bounds.size)
            }
        }
    }

    @objc private func handlePinch(_ gr: UIPinchGestureRecognizer) {
        MainActor.assumeIsolated {
            // Suppress camera pinch while ANY edit stroke (Pencil or finger) is active.
            if activeStrokeTouch != nil {
                gr.scale = 1.0
                return
            }
            let anchor = gr.location(in: self)
            if gr.state == .changed {
                let factor = Double(gr.scale)
                gr.scale = 1.0
                session.zoomBy(factor: factor, anchor: anchor, viewportSize: bounds.size)
            } else if gr.state == .ended || gr.state == .cancelled {
                gr.scale = 1.0
                session.syncCameraHover(viewPoint: anchor)
            }
        }
    }

    @objc private func handleDoubleTap(_ gr: UITapGestureRecognizer) {
        MainActor.assumeIsolated {
            guard activeStrokeTouch?.type != .pencil else { return }
            guard !session.canEdit || session.activeTool == .hand else { return }
            session.fitToScene(viewportSize: bounds.size)
        }
    }
}
#endif
