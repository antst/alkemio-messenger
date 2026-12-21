import AlkemioFFI
import SwiftUI

/// Pure coordinate projection between Whiteboard scene coordinates and minimap view coordinates (`WP-COLLAB-4b`).
public struct WhiteboardMinimapProjection: Equatable, Sendable {
    public let sceneBounds: BoardRect
    public let viewSize: CGSize
    public let padding: CGFloat
    public let scale: Double
    public let originX: Double
    public let originY: Double

    public init(sceneBounds: BoardRect, viewSize: CGSize, padding: CGFloat = 10) {
        self.sceneBounds = sceneBounds
        self.viewSize = viewSize
        self.padding = padding
        let availW = max(1.0, Double(viewSize.width) - Double(padding) * 2.0)
        let availH = max(1.0, Double(viewSize.height) - Double(padding) * 2.0)
        let sw = max(1.0, sceneBounds.width)
        let sh = max(1.0, sceneBounds.height)
        let s = min(availW / sw, availH / sh)
        self.scale = s
        let drawnW = sw * s
        let drawnH = sh * s
        self.originX = Double(padding) + (availW - drawnW) * 0.5
        self.originY = Double(padding) + (availH - drawnH) * 0.5
    }

    public func sceneToMini(_ pt: BoardPoint) -> CGPoint {
        CGPoint(
            x: originX + (pt.x - sceneBounds.x) * scale,
            y: originY + (pt.y - sceneBounds.y) * scale
        )
    }

    public func sceneRectToMini(_ rect: BoardRect) -> CGRect {
        let tl = sceneToMini(BoardPoint(x: rect.x, y: rect.y))
        return CGRect(
            x: tl.x,
            y: tl.y,
            width: max(2.0, rect.width * scale),
            height: max(2.0, rect.height * scale)
        )
    }

    public func miniToScene(_ pt: CGPoint) -> BoardPoint {
        BoardPoint(
            x: sceneBounds.x + (Double(pt.x) - originX) / max(scale, 1e-6),
            y: sceneBounds.y + (Double(pt.y) - originY) / max(scale, 1e-6)
        )
    }
}

/// Toggleable bottom-left floating Minimap card (`WP-COLLAB-4b`).
///
/// Renders `BoardMinimap` items (frames, shapes, selected highlights) and the live viewport
/// rectangle; click or drag smoothly pans the local camera without FFI spam.
public struct WhiteboardMinimapView: View {
    @Bindable public var session: WhiteboardDocumentSession
    public let viewportSize: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @State private var dragFrozenProjection: WhiteboardMinimapProjection?

    private let minimapSize = CGSize(width: 196, height: 128)

    public init(session: WhiteboardDocumentSession, viewportSize: CGSize) {
        self.session = session
        self.viewportSize = viewportSize
    }

    public var body: some View {
        let data = session.minimap
        let baseBounds = data?.sceneBounds ?? session.sceneBounds ?? BoardRect(x: 0, y: 0, width: 800, height: 500)
        let liveViewport: BoardRect = {
            if let serverVp = data?.viewport, serverVp.width > 0, serverVp.height > 0, session.camera.zoom == 1.0 && session.camera.offsetX == 0 && session.camera.offsetY == 0 {
                return serverVp
            }
            let vis = session.camera.visibleSceneRect(viewSize: viewportSize)
            return BoardRect(x: vis.minX, y: vis.minY, width: vis.width, height: vis.height)
        }()
        // Union scene bounds with a padded view so the viewport rectangle stays visibly framed inside the minimap.
        let unionMinX = min(baseBounds.x, liveViewport.x)
        let unionMinY = min(baseBounds.y, liveViewport.y)
        let unionMaxX = max(baseBounds.x + baseBounds.width, liveViewport.x + liveViewport.width)
        let unionMaxY = max(baseBounds.y + baseBounds.height, liveViewport.y + liveViewport.height)
        let bounds = BoardRect(
            x: unionMinX - 24,
            y: unionMinY - 24,
            width: max(1, unionMaxX - unionMinX + 48),
            height: max(1, unionMaxY - unionMinY + 48)
        )
        let proj = dragFrozenProjection ?? WhiteboardMinimapProjection(sceneBounds: bounds, viewSize: minimapSize)
        let canvasIsDark = AKDLRenderer.isDarkBackground(fromHex: session.backgroundColor, fallbackIsDark: false)
        let frameStrokeColor = canvasIsDark
            ? Color(red: 203.0 / 255.0, green: 213.0 / 255.0, blue: 225.0 / 255.0) // #CBD5E1 (>= 5.9:1 on dark)
            : Color(red: 71.0 / 255.0, green: 85.0 / 255.0, blue: 105.0 / 255.0)   // #475569 (>= 5.9:1 on light)
        let cardBorderColor = colorScheme == .dark
            ? Color(red: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0).opacity(0.75)
            : ClarityTokens.Colors.separator

        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                let boardBg = Color(cgColor: AKDLRenderer.cgColor(fromHex: session.backgroundColor, fallbackIsDark: false))
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(boardBg))

                let accent = Color(red: 11.0 / 255.0, green: 114.0 / 255.0, blue: 133.0 / 255.0)
                for item in data?.items ?? [] {
                    let r = proj.sceneRectToMini(item.bounds)
                    let path = Path(roundedRect: r, cornerRadius: item.isFrame ? 2 : 1.5)
                    if let fillHex = item.fillColor, !fillHex.isEmpty, fillHex.lowercased() != "transparent" {
                        let fill = Color(cgColor: AKDLRenderer.cgColor(fromHex: fillHex, fallbackIsDark: false))
                        context.fill(path, with: .color(fill.opacity(0.85)))
                    }
                    if item.isFrame {
                        context.stroke(path, with: .color(frameStrokeColor), style: StrokeStyle(lineWidth: 1.25, dash: [3, 2]))
                    } else {
                        let strokeHex = item.isSelected ? "#0b7285" : item.strokeColor
                        let strokeColor = Color(cgColor: AKDLRenderer.cgColor(fromHex: strokeHex, fallbackIsDark: false))
                        context.stroke(path, with: .color(strokeColor.opacity(item.isSelected ? 1.0 : 0.85)), style: StrokeStyle(lineWidth: item.isSelected ? 1.5 : 0.9))
                    }
                }

                // Live viewport highlight rectangle
                let vpRect = proj.sceneRectToMini(liveViewport)
                let vpPath = Path(roundedRect: vpRect, cornerRadius: 2)
                context.fill(vpPath, with: .color(accent.opacity(0.14)))
                context.stroke(vpPath, with: .color(accent), style: StrokeStyle(lineWidth: 1.5))
            }
            .frame(width: minimapSize.width, height: minimapSize.height)
            .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let activeProj: WhiteboardMinimapProjection
                        if let frozen = dragFrozenProjection {
                            activeProj = frozen
                        } else {
                            dragFrozenProjection = proj
                            activeProj = proj
                        }
                        let scenePt = activeProj.miniToScene(value.location)
                        session.panCameraCenter(toScenePoint: scenePt, viewportSize: viewportSize)
                    }
                    .onEnded { _ in
                        dragFrozenProjection = nil
                    }
            )
        }
        .background(ClarityTokens.Colors.surfaceOverlay, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 1)
        )
        .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
        .accessibilityLabel(ClarityStrings.boardViewMinimap)
    }
}
