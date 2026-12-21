import AlkemioFFI
import CoreGraphics
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native Core Graphics AKDL v1/v2 Whiteboard Canvas with local GPU/CG camera & crisp screen-space
/// collaboration overlays (`WP-COLLAB-2b`).
public struct WhiteboardCanvasView: View {
    @Bindable public var session: WhiteboardDocumentSession
    @Environment(\.colorScheme) private var colorScheme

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
                    camera: session.camera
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
            }
            .onAppear {
                session.updateViewportSize(geo.size)
            }
            .onChange(of: geo.size) { _, nextSize in
                session.updateViewportSize(nextSize)
            }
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

            // 5. Countdown timer chip (top-center)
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
                .padding(.top, 12)
            }
        }
    }

    private func remoteCursorView(_ cursor: BoardCursor) -> some View {
        let accent = MemoFlowRenderer.color(fromHex: cursor.color, isDark: colorScheme == .dark)
        return HStack(alignment: .top, spacing: 3) {
            // Crisp vector pointer arrow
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
        let contrastWithDark = (lum + 0.05) / (0.015 + 0.05) // #0F172A relative luminance ~0.015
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
        // Fill background
        ctx.saveGState()
        ctx.setFillColor(AKDLRenderer.cgColor(fromHex: session.backgroundColor, fallbackIsDark: isDark))
        ctx.fill(CGRect(origin: .zero, size: viewSize))
        ctx.restoreGState()

        let cam = session.camera
        let visibleScene = cam.visibleSceneRect(viewSize: viewSize).insetBy(dx: -64, dy: -64)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: cam.offsetX, y: cam.offsetY)
        ctx.scaleBy(x: cam.zoom, y: cam.zoom)

        // Render base layer first, then lifted layer in retained z-order, culling off-screen bounds.
        let canvasIsDark = AKDLRenderer.isDarkBackground(fromHex: session.backgroundColor, fallbackIsDark: isDark)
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

    func makeNSView(context: Context) -> MacWhiteboardNSView {
        let view = MacWhiteboardNSView(session: session, isDark: isDark)
        return view
    }

    func updateNSView(_ nsView: MacWhiteboardNSView, context: Context) {
        nsView.session = session
        nsView.isDark = isDark
        nsView.needsDisplay = true
    }
}

private final class MacWhiteboardNSView: NSView {
    var session: WhiteboardDocumentSession
    var isDark: Bool
    private var lastDragPoint: CGPoint?
    private var trackingArea: NSTrackingArea?

    init(session: WhiteboardDocumentSession, isDark: Bool) {
        self.session = session
        self.isDark = isDark
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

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

    override func scrollWheel(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.control) {
            let factor = exp(Double(event.scrollingDeltaY) * 0.008)
            MainActor.assumeIsolated {
                session.zoomBy(factor: factor, anchor: loc, viewportSize: bounds.size)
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
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastDragPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        if let prev = lastDragPoint {
            let dx = Double(loc.x - prev.x)
            let dy = Double(loc.y - prev.y)
            MainActor.assumeIsolated {
                session.panBy(deltaX: dx, deltaY: dy, viewportSize: bounds.size)
            }
        }
        lastDragPoint = loc
    }

    override func mouseUp(with event: NSEvent) {
        lastDragPoint = nil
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

    init(session: WhiteboardDocumentSession, isDark: Bool) {
        self.session = session
        self.isDark = isDark
        super.init(frame: .zero)
        isOpaque = true

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        addGestureRecognizer(pinch)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        MainActor.assumeIsolated {
            WhiteboardCanvasView.drawBoard(session: session, in: ctx, viewSize: bounds.size, isDark: isDark)
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let delta = gesture.translation(in: self)
        gesture.setTranslation(.zero, in: self)
        MainActor.assumeIsolated {
            session.panBy(deltaX: Double(delta.x), deltaY: Double(delta.y), viewportSize: bounds.size)
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        let loc = gesture.location(in: self)
        let scale = Double(gesture.scale)
        gesture.scale = 1.0
        MainActor.assumeIsolated {
            session.zoomBy(factor: scale, anchor: loc, viewportSize: bounds.size)
        }
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        MainActor.assumeIsolated {
            session.fitToScene(viewportSize: bounds.size)
        }
    }
}
#endif
