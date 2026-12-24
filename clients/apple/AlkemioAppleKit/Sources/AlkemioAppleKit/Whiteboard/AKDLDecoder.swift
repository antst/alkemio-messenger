import AlkemioFFI
import CoreGraphics
import CoreText
import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Errors thrown while decoding an AKDL v1/v2 binary display list (`tools/collab-fixtures/BOARD-VIEWER.md`).
public enum AKDLError: Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedVersion(UInt16)
    case truncated
    case unknownTag(UInt8)
    case invalidUtf8
    case invalidEnumValue(tag: UInt8, value: UInt8)
    case invalidPathState(tag: UInt8)
    case nonFiniteValue
    case negativeDimension
    case invalidRectangle
    case invalidTileGeometry
}

public struct AKDLColor: Equatable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8
    public let a: UInt8

    public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public var cgColor: CGColor {
        CGColor(
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            components: [
                CGFloat(r) / 255.0,
                CGFloat(g) / 255.0,
                CGFloat(b) / 255.0,
                CGFloat(a) / 255.0,
            ]
        )!
    }
}

public enum AKDLFillRule: UInt8, Equatable, Sendable {
    case nonZero = 0
    case evenOdd = 1

    public var cgFillRule: CGPathFillRule {
        switch self {
        case .nonZero: return .winding
        case .evenOdd: return .evenOdd
        }
    }
}

public enum AKDLLineCap: UInt8, Equatable, Sendable {
    case butt = 0
    case round = 1
    case square = 2

    public var cgLineCap: CGLineCap {
        switch self {
        case .butt: return .butt
        case .round: return .round
        case .square: return .square
        }
    }
}

public enum AKDLLineJoin: UInt8, Equatable, Sendable {
    case miter = 0
    case round = 1
    case bevel = 2

    public var cgLineJoin: CGLineJoin {
        switch self {
        case .miter: return .miter
        case .round: return .round
        case .bevel: return .bevel
        }
    }
}

public enum AKDLTextAlign: UInt8, Equatable, Sendable {
    case left = 0
    case center = 1
    case right = 2
}

public enum AKDLPlaceholderKind: UInt8, Equatable, Sendable {
    case pendingImage = 0
    case failedImage = 1
    case embed = 2
}

public struct AKDLRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Decoded AKDL v1/v2 drawing operations (`tools/collab-fixtures/BOARD-VIEWER.md`).
public enum AKDLOp: Equatable, Sendable {
    case pathBegin(fillRule: AKDLFillRule)
    case move(x: Double, y: Double)
    case line(x: Double, y: Double)
    case quad(cx: Double, cy: Double, x: Double, y: Double)
    case cubic(c1x: Double, c1y: Double, c2x: Double, c2y: Double, x: Double, y: Double)
    case close
    case fill(color: AKDLColor)
    case stroke(
        color: AKDLColor,
        width: Double,
        cap: AKDLLineCap,
        join: AKDLLineJoin,
        dashes: [Double],
        dashPhase: Double
    )
    case textLine(
        fontId: UInt16,
        size: Double,
        color: AKDLColor,
        x: Double,
        baselineY: Double,
        width: Double,
        align: AKDLTextAlign,
        text: String
    )
    case image(
        fileId: String,
        dest: AKDLRect,
        srcCrop: AKDLRect,
        flipHorizontal: Bool,
        flipVertical: Bool
    )
    case placeholder(
        kind: AKDLPlaceholderKind,
        rect: AKDLRect,
        label: String
    )
    case tileFill(
        color: AKDLColor,
        tileSize: Double,
        rotation: Double,
        strokeWidth: Double,
        edgeY: Double,
        middleY: Double,
        zigzag: Bool
    )
}

public struct AKDLStream: Equatable, Sendable {
    public let version: UInt16
    public let ops: [AKDLOp]
}

/// Zero-copy little-endian binary decoder for AKDL v1 & v2 display lists.
public enum AKDLDecoder {
    public static func decode(_ data: Data) throws -> AKDLStream {
        var cursor = BinaryCursor(data)
        let b0 = try cursor.readU8()
        let b1 = try cursor.readU8()
        let b2 = try cursor.readU8()
        let b3 = try cursor.readU8()
        guard b0 == 0x41, b1 == 0x4B, b2 == 0x44, b3 == 0x4C else { // "AKDL"
            throw AKDLError.invalidMagic
        }
        let version = try cursor.readU16LE()
        guard version == 1 || version == 2 else {
            throw AKDLError.unsupportedVersion(version)
        }

        var ops: [AKDLOp] = []
        var hasOpenPath = false
        var hasCurrentPoint = false
        while !cursor.isAtEnd {
            let tag = try cursor.readU8()
            switch tag {
            case 1: // PATH_BEGIN
                let raw = try cursor.readU8()
                guard let rule = AKDLFillRule(rawValue: raw) else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: raw)
                }
                hasOpenPath = true
                hasCurrentPoint = false
                ops.append(.pathBegin(fillRule: rule))
            case 2: // MOVE
                guard hasOpenPath else { throw AKDLError.invalidPathState(tag: tag) }
                let x = try cursor.readF64LE()
                let y = try cursor.readF64LE()
                hasCurrentPoint = true
                ops.append(.move(x: x, y: y))
            case 3: // LINE
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                let x = try cursor.readF64LE()
                let y = try cursor.readF64LE()
                ops.append(.line(x: x, y: y))
            case 4: // QUAD
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                let cx = try cursor.readF64LE()
                let cy = try cursor.readF64LE()
                let x = try cursor.readF64LE()
                let y = try cursor.readF64LE()
                ops.append(.quad(cx: cx, cy: cy, x: x, y: y))
            case 5: // CUBIC
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                let c1x = try cursor.readF64LE()
                let c1y = try cursor.readF64LE()
                let c2x = try cursor.readF64LE()
                let c2y = try cursor.readF64LE()
                let x = try cursor.readF64LE()
                let y = try cursor.readF64LE()
                ops.append(.cubic(c1x: c1x, c1y: c1y, c2x: c2x, c2y: c2y, x: x, y: y))
            case 6: // CLOSE
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                ops.append(.close)
            case 7: // FILL
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                let color = try cursor.readColor()
                ops.append(.fill(color: color))
            case 8: // STROKE
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                let color = try cursor.readColor()
                let width = try cursor.readNonNegativeF64LE()
                let capRaw = try cursor.readU8()
                guard let cap = AKDLLineCap(rawValue: capRaw) else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: capRaw)
                }
                let joinRaw = try cursor.readU8()
                guard let join = AKDLLineJoin(rawValue: joinRaw) else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: joinRaw)
                }
                let dashCount = Int(try cursor.readU32LE())
                guard dashCount <= cursor.remainingBytes / 8 else {
                    throw AKDLError.truncated
                }
                var dashes: [Double] = []
                dashes.reserveCapacity(dashCount)
                for _ in 0..<dashCount {
                    dashes.append(try cursor.readNonNegativeF64LE())
                }
                let dashPhase = try cursor.readF64LE()
                ops.append(.stroke(
                    color: color,
                    width: width,
                    cap: cap,
                    join: join,
                    dashes: dashes,
                    dashPhase: dashPhase
                ))
            case 9: // TEXT_LINE
                let fontId = try cursor.readU16LE()
                let size = try cursor.readNonNegativeF64LE()
                let color = try cursor.readColor()
                let x = try cursor.readF64LE()
                let baselineY = try cursor.readF64LE()
                let width = try cursor.readNonNegativeF64LE()
                let alignRaw = try cursor.readU8()
                guard let align = AKDLTextAlign(rawValue: alignRaw) else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: alignRaw)
                }
                let text = try cursor.readString()
                hasOpenPath = false
                hasCurrentPoint = false
                ops.append(.textLine(
                    fontId: fontId,
                    size: size,
                    color: color,
                    x: x,
                    baselineY: baselineY,
                    width: width,
                    align: align,
                    text: text
                ))
            case 10: // IMAGE
                let fileId = try cursor.readString()
                let dest = try cursor.readRect()
                let srcCrop = try cursor.readRect()
                let flags = try cursor.readU8()
                guard flags <= 3 else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: flags)
                }
                hasOpenPath = false
                hasCurrentPoint = false
                ops.append(.image(
                    fileId: fileId,
                    dest: dest,
                    srcCrop: srcCrop,
                    flipHorizontal: (flags & 1) != 0,
                    flipVertical: (flags & 2) != 0
                ))
            case 11: // PLACEHOLDER
                let kindRaw = try cursor.readU8()
                guard let kind = AKDLPlaceholderKind(rawValue: kindRaw) else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: kindRaw)
                }
                let rect = try cursor.readRect()
                let label = try cursor.readString()
                hasOpenPath = false
                hasCurrentPoint = false
                ops.append(.placeholder(kind: kind, rect: rect, label: label))
            case 12: // TILE_FILL (v2)
                guard version >= 2 else {
                    throw AKDLError.unknownTag(tag)
                }
                guard hasCurrentPoint else { throw AKDLError.invalidPathState(tag: tag) }
                let color = try cursor.readColor()
                let tileSize = try cursor.readF64LE()
                let rotation = try cursor.readF64LE()
                let strokeWidth = try cursor.readF64LE()
                let edgeY = try cursor.readF64LE()
                let middleY = try cursor.readF64LE()
                let zigzagRaw = try cursor.readU8()
                guard zigzagRaw <= 1 else {
                    throw AKDLError.invalidEnumValue(tag: tag, value: zigzagRaw)
                }
                guard tileSize > 0.0,
                      strokeWidth > 0.0,
                      strokeWidth <= tileSize,
                      edgeY >= 0.0, edgeY <= tileSize,
                      middleY >= 0.0, middleY <= tileSize
                else {
                    throw AKDLError.invalidTileGeometry
                }
                ops.append(.tileFill(
                    color: color,
                    tileSize: tileSize,
                    rotation: rotation,
                    strokeWidth: strokeWidth,
                    edgeY: edgeY,
                    middleY: middleY,
                    zigzag: zigzagRaw != 0
                ))
            default:
                throw AKDLError.unknownTag(tag)
            }
        }
        return AKDLStream(version: version, ops: ops)
    }

    private struct BinaryCursor {
        private let bytes: [UInt8]
        private var offset: Int = 0

        init(_ data: Data) {
            self.bytes = Array(data)
        }

        var isAtEnd: Bool { offset >= bytes.count }
        var remainingBytes: Int { max(0, bytes.count - offset) }

        mutating func readU8() throws -> UInt8 {
            guard offset + 1 <= bytes.count else { throw AKDLError.truncated }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func readU16LE() throws -> UInt16 {
            guard offset + 2 <= bytes.count else { throw AKDLError.truncated }
            let val = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            offset += 2
            return val
        }

        mutating func readU32LE() throws -> UInt32 {
            guard offset + 4 <= bytes.count else { throw AKDLError.truncated }
            let val = UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
            offset += 4
            return val
        }

        mutating func readF64LE() throws -> Double {
            guard offset + 8 <= bytes.count else { throw AKDLError.truncated }
            var bits: UInt64 = 0
            for i in 0..<8 {
                bits |= UInt64(bytes[offset + i]) << (i * 8)
            }
            offset += 8
            let value = Double(bitPattern: bits)
            guard value.isFinite else { throw AKDLError.nonFiniteValue }
            return value
        }

        mutating func readNonNegativeF64LE() throws -> Double {
            let value = try readF64LE()
            guard value >= 0.0 else { throw AKDLError.negativeDimension }
            return value
        }

        mutating func readColor() throws -> AKDLColor {
            let r = try readU8()
            let g = try readU8()
            let b = try readU8()
            let a = try readU8()
            return AKDLColor(r: r, g: g, b: b, a: a)
        }

        mutating func readRect() throws -> AKDLRect {
            let x = try readF64LE()
            let y = try readF64LE()
            let w = try readNonNegativeF64LE()
            let h = try readNonNegativeF64LE()
            guard (x + w).isFinite, (y + h).isFinite else {
                throw AKDLError.invalidRectangle
            }
            return AKDLRect(x: x, y: y, width: w, height: h)
        }

        mutating func readString() throws -> String {
            let len = Int(try readU32LE())
            guard len >= 0, offset + len <= bytes.count else { throw AKDLError.truncated }
            let slice = bytes[offset..<(offset + len)]
            offset += len
            guard let str = String(bytes: slice, encoding: .utf8) else {
                throw AKDLError.invalidUtf8
            }
            return str
        }
    }
}

/// Core Graphics renderer for AKDL v1 & v2 draw items (`WP-COLLAB-2b`).
///
/// Renders `TILE_FILL` (tag 12) using a native clipped `CGPattern` — never emitting per-line
/// world-extent path loops — and uses CoreText for native glyph rendering with Excalidraw font mapping.
public enum AKDLRenderer {
    /// Camera transform mapping scene coordinates -> view points: `view = scene * zoom + offset`.
    public struct Camera: Equatable, Sendable {
        public var offsetX: Double
        public var offsetY: Double
        public var zoom: Double

        public init(offsetX: Double = 0, offsetY: Double = 0, zoom: Double = 1.0) {
            self.offsetX = offsetX
            self.offsetY = offsetY
            self.zoom = zoom
        }

        public func sceneToView(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: pt.x * zoom + offsetX, y: pt.y * zoom + offsetY)
        }

        public func viewToScene(_ pt: CGPoint) -> CGPoint {
            CGPoint(x: (pt.x - offsetX) / max(zoom, 0.01), y: (pt.y - offsetY) / max(zoom, 0.01))
        }

        public func visibleSceneRect(viewSize: CGSize) -> CGRect {
            let topLeft = viewToScene(.zero)
            let bottomRight = viewToScene(CGPoint(x: viewSize.width, y: viewSize.height))
            return CGRect(
                x: topLeft.x,
                y: topLeft.y,
                width: max(1, bottomRight.x - topLeft.x),
                height: max(1, bottomRight.y - topLeft.y)
            )
        }
    }

    /// Renders a single `BoardDrawItem` (with pre-decoded `[AKDLOp]`) into a scene-space `CGContext`
    /// where Y grows downward (standard top-left origin).
    public static func renderItem(
        _ item: BoardDrawItem,
        ops: [AKDLOp],
        in ctx: CGContext,
        images: [String: CGImage],
        isDark: Bool = false
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        // 1. Apply clip in scene coordinates BEFORE local item transform.
        if let clip = item.clip {
            ctx.clip(to: CGRect(x: clip.x, y: clip.y, width: clip.width, height: clip.height))
        }

        // 2. Translate to item origin and rotate around element box center.
        ctx.translateBy(x: item.x, y: item.y)
        if abs(item.angle) > 1e-9 {
            let cx = item.width * 0.5
            let cy = item.height * 0.5
            ctx.translateBy(x: cx, y: cy)
            ctx.rotate(by: item.angle)
            ctx.translateBy(x: -cx, y: -cy)
        }

        if item.opacity < 0.999 {
            ctx.setAlpha(max(0, min(1, item.opacity)))
        }

        execute(ops: ops, in: ctx, images: images, isDark: isDark)
    }

    public static func execute(
        ops: [AKDLOp],
        in ctx: CGContext,
        images: [String: CGImage],
        isDark: Bool = false
    ) {
        var activePath = CGMutablePath()
        var activeFillRule: AKDLFillRule = .nonZero

        for op in ops {
            switch op {
            case let .pathBegin(fillRule):
                activePath = CGMutablePath()
                activeFillRule = fillRule
            case let .move(x, y):
                activePath.move(to: CGPoint(x: x, y: y))
            case let .line(x, y):
                activePath.addLine(to: CGPoint(x: x, y: y))
            case let .quad(cx, cy, x, y):
                activePath.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
            case let .cubic(c1x, c1y, c2x, c2y, x, y):
                activePath.addCurve(
                    to: CGPoint(x: x, y: y),
                    control1: CGPoint(x: c1x, y: c1y),
                    control2: CGPoint(x: c2x, y: c2y)
                )
            case .close:
                activePath.closeSubpath()
            case let .fill(color):
                guard !activePath.isEmpty else { continue }
                ctx.saveGState()
                ctx.addPath(activePath)
                ctx.setFillColor(color.cgColor)
                ctx.fillPath(using: activeFillRule.cgFillRule)
                ctx.restoreGState()
            case let .stroke(color, width, cap, join, dashes, dashPhase):
                guard !activePath.isEmpty else { continue }
                ctx.saveGState()
                ctx.addPath(activePath)
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(max(0.25, width))
                ctx.setLineCap(cap.cgLineCap)
                ctx.setLineJoin(join.cgLineJoin)
                if !dashes.isEmpty {
                    ctx.setLineDash(phase: dashPhase, lengths: dashes.map { CGFloat($0) })
                }
                ctx.strokePath()
                ctx.restoreGState()
            case let .textLine(fontId, size, color, x, baselineY, width, align, text):
                drawTextLine(
                    text: text,
                    fontId: fontId,
                    size: size,
                    color: color,
                    x: x,
                    baselineY: baselineY,
                    width: width,
                    align: align,
                    in: ctx
                )
            case let .image(fileId, dest, srcCrop, flipH, flipV):
                drawImage(
                    fileId: fileId,
                    dest: dest.cgRect,
                    srcCrop: srcCrop.cgRect,
                    flipH: flipH,
                    flipV: flipV,
                    images: images,
                    in: ctx
                )
            case let .placeholder(kind, rect, label):
                drawPlaceholder(kind: kind, rect: rect.cgRect, label: label, isDark: isDark, in: ctx)
            case let .tileFill(color, tileSize, rotation, strokeWidth, edgeY, middleY, zigzag):
                guard !activePath.isEmpty, tileSize > 0.5 else { continue }
                drawTileFill(
                    activePath: activePath,
                    fillRule: activeFillRule,
                    color: color,
                    tileSize: tileSize,
                    rotation: rotation,
                    strokeWidth: strokeWidth,
                    edgeY: edgeY,
                    middleY: middleY,
                    zigzag: zigzag,
                    in: ctx
                )
            }
        }
    }

    // MARK: - Tag 12: Native Clipped CGPattern Tile Fill

    private final class TileFillInfo {
        let color: CGColor
        let tileSize: CGFloat
        let strokeWidth: CGFloat
        let edgeY: CGFloat
        let middleY: CGFloat
        let zigzag: Bool

        init(
            color: CGColor,
            tileSize: CGFloat,
            strokeWidth: CGFloat,
            edgeY: CGFloat,
            middleY: CGFloat,
            zigzag: Bool
        ) {
            self.color = color
            self.tileSize = tileSize
            self.strokeWidth = strokeWidth
            self.edgeY = edgeY
            self.middleY = middleY
            self.zigzag = zigzag
        }
    }

    private static let tileFillCallbacks = CGPatternCallbacks(
        version: 0,
        drawPattern: { infoPtr, ctx in
            guard let infoPtr else { return }
            let info = Unmanaged<TileFillInfo>.fromOpaque(infoPtr).takeUnretainedValue()
            ctx.setStrokeColor(info.color)
            ctx.setLineWidth(max(0.5, info.strokeWidth))
            // Use `.butt` line caps so semi-transparent tile strokes never double-paint a dot at cell seams.
            ctx.setLineCap(.butt)
            ctx.setLineJoin(.round)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: info.edgeY))
            if info.zigzag {
                ctx.addLine(to: CGPoint(x: info.tileSize * 0.5, y: info.middleY))
                ctx.addLine(to: CGPoint(x: info.tileSize, y: info.edgeY))
            } else {
                ctx.addQuadCurve(
                    to: CGPoint(x: info.tileSize, y: info.edgeY),
                    control: CGPoint(x: info.tileSize * 0.5, y: info.middleY)
                )
            }
            ctx.strokePath()
        },
        releaseInfo: { infoPtr in
            guard let infoPtr else { return }
            Unmanaged<TileFillInfo>.fromOpaque(infoPtr).release()
        }
    )

    private static func drawTileFill(
        activePath: CGPath,
        fillRule: AKDLFillRule,
        color: AKDLColor,
        tileSize: Double,
        rotation: Double,
        strokeWidth: Double,
        edgeY: Double,
        middleY: Double,
        zigzag: Bool,
        in ctx: CGContext
    ) {
        // Stroke the tile cell opaque and apply `color.a` ONCE via a transparency layer so
        // angled zigzag/hatch strokes meeting at tile edges never double-paint semi-transparent seams.
        let opaqueColor = AKDLColor(r: color.r, g: color.g, b: color.b, a: 255).cgColor
        let info = TileFillInfo(
            color: opaqueColor,
            tileSize: CGFloat(tileSize),
            strokeWidth: CGFloat(strokeWidth),
            edgeY: CGFloat(edgeY),
            middleY: CGFloat(middleY),
            zigzag: zigzag
        )
        let retained = Unmanaged.passRetained(info).toOpaque()
        var callbacks = tileFillCallbacks
        // Rotate tile lattice around draw item's local origin, concatenated with current CTM.
        let patternMatrix = CGAffineTransform(rotationAngle: CGFloat(rotation)).concatenating(ctx.ctm)
        let bounds = CGRect(x: 0, y: 0, width: tileSize, height: tileSize)
        guard let pattern = CGPattern(
            info: retained,
            bounds: bounds,
            matrix: patternMatrix,
            xStep: CGFloat(tileSize),
            yStep: CGFloat(tileSize),
            tiling: .constantSpacing,
            isColored: true,
            callbacks: &callbacks
        ),
            let patternSpace = CGColorSpace(patternBaseSpace: nil)
        else {
            Unmanaged<TileFillInfo>.fromOpaque(retained).release()
            return
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(activePath)
        ctx.clip(using: fillRule.cgFillRule)
        let tileAlpha = CGFloat(color.a) / 255.0
        if tileAlpha < 0.999 {
            ctx.setAlpha(tileAlpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        ctx.setFillColorSpace(patternSpace)
        var alpha: CGFloat = 1.0
        ctx.setFillPattern(pattern, colorComponents: &alpha)
        ctx.fill(activePath.boundingBoxOfPath.insetBy(dx: -strokeWidth, dy: -strokeWidth))
        if tileAlpha < 0.999 {
            ctx.endTransparencyLayer()
        }
    }

    // MARK: - Tag 9: Native CoreText Rendering with Excalidraw Font Mapping

    private static func ctFont(for fontId: UInt16, size: Double) -> CTFont {
        let ptSize = CGFloat(max(4.0, size))
        switch fontId {
        case 1, 5, 8: // Virgil / Excalifont / Comic Shanns (hand-drawn)
            let name: CFString = "ChalkboardSE-Regular" as CFString
            let font = CTFontCreateWithName(name, ptSize, nil)
            return font
        case 3: // Cascadia / Monospace
            return CTFontCreateUIFontForLanguage(.userFixedPitch, ptSize, nil)
                ?? CTFontCreateWithName("Menlo-Regular" as CFString, ptSize, nil)
        case 6: // Nunito (rounded)
            return CTFontCreateWithName("AvenirNext-Regular" as CFString, ptSize, nil)
        case 7: // Lilita One (display bold)
            return CTFontCreateWithName("AvenirNext-Bold" as CFString, ptSize, nil)
        default: // 2 = Helvetica / Sans
            return CTFontCreateWithName("HelveticaNeue" as CFString, ptSize, nil)
        }
    }

    /// Resolves horizontal draw origin from Rust `Op::TextLine.x` anchor point
    /// (`0.0` for `.left`, `w / 2.0` for `.center`, `w` for `.right`).
    public static func textLineDrawX(
        anchorX: Double,
        lineWidth: Double,
        align: AKDLTextAlign
    ) -> Double {
        switch align {
        case .left:
            return anchorX
        case .center:
            return anchorX - lineWidth * 0.5
        case .right:
            return anchorX - lineWidth
        }
    }

    private static func drawTextLine(
        text: String,
        fontId: UInt16,
        size: Double,
        color: AKDLColor,
        x: Double,
        baselineY: Double,
        width: Double,
        align: AKDLTextAlign,
        in ctx: CGContext
    ) {
        guard !text.isEmpty else { return }
        let font = ctFont(for: fontId, size: size)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color.cgColor,
        ]
        guard let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary) else {
            return
        }
        let line = CTLineCreateWithAttributedString(attrStr)
        let lineWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
        let drawX = textLineDrawX(anchorX: x, lineWidth: lineWidth, align: align)

        ctx.saveGState()
        defer { ctx.restoreGState() }
        // In a top-left-origin flipped CGContext, flip textMatrix vertically so CoreText glyphs draw upright.
        ctx.textMatrix = CGAffineTransform(scaleX: 1.0, y: -1.0)
        ctx.textPosition = CGPoint(x: drawX, y: baselineY)
        CTLineDraw(line, ctx)
    }

    // MARK: - Tag 10 & 11: Image & Placeholder

    private static func drawImage(
        fileId: String,
        dest: CGRect,
        srcCrop: CGRect,
        flipH: Bool,
        flipV: Bool,
        images: [String: CGImage],
        in ctx: CGContext
    ) {
        guard let img = images[fileId] else {
            drawPlaceholder(kind: .pendingImage, rect: dest, label: "Loading image…", in: ctx)
            return
        }
        let croppedImg: CGImage
        if srcCrop.width > 0.001 && srcCrop.height > 0.001
            && (srcCrop.minX > 0.001 || srcCrop.minY > 0.001 || srcCrop.width < 0.999 || srcCrop.height < 0.999)
        {
            let pxRect = CGRect(
                x: srcCrop.minX * CGFloat(img.width),
                y: srcCrop.minY * CGFloat(img.height),
                width: srcCrop.width * CGFloat(img.width),
                height: srcCrop.height * CGFloat(img.height)
            )
            croppedImg = img.cropping(to: pxRect) ?? img
        } else {
            croppedImg = img
        }

        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: dest.midX, y: dest.midY)
        // CGContext.draw(_:in:) draws bottom-up; unflip Y in our top-down canvas, plus honor flipH/flipV.
        ctx.scaleBy(x: flipH ? -1.0 : 1.0, y: flipV ? 1.0 : -1.0)
        ctx.draw(croppedImg, in: CGRect(x: -dest.width * 0.5, y: -dest.height * 0.5, width: dest.width, height: dest.height))
    }

    private static func drawPlaceholder(
        kind: AKDLPlaceholderKind,
        rect: CGRect,
        label: String,
        isDark: Bool = false,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let rounded = CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(rounded)
        let fill: AKDLColor
        let stroke: AKDLColor
        switch kind {
        case .pendingImage:
            fill = AKDLColor(r: 148, g: 163, b: 184, a: 28)
            stroke = AKDLColor(r: 148, g: 163, b: 184, a: 140)
        case .failedImage:
            fill = AKDLColor(r: 220, g: 38, b: 38, a: 22)
            stroke = AKDLColor(r: 220, g: 38, b: 38, a: 150)
        case .embed:
            fill = AKDLColor(r: 11, g: 114, b: 133, a: 24)
            stroke = AKDLColor(r: 11, g: 114, b: 133, a: 150)
        }
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        ctx.addPath(rounded)
        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(1.25)
        ctx.setLineDash(phase: 0, lengths: [6, 4])
        ctx.strokePath()

        let text = label.isEmpty ? "Embedded content" : label
        let textColor = isDark
            ? AKDLColor(r: 203, g: 213, b: 225, a: 245)
            : AKDLColor(r: 71, g: 85, b: 105, a: 245)
        drawTextLine(
            text: text,
            fontId: 2,
            size: 13,
            color: textColor,
            x: rect.minX + 8,
            baselineY: rect.midY + 4,
            width: max(0, rect.width - 16),
            align: .center,
            in: ctx
        )
    }

    /// Parses a `#RRGGBB` / `#RGB` / `transparent` background hex string into a `CGColor`.
    public static func cgColor(fromHex raw: String, fallbackIsDark: Bool) -> CGColor {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleaned == "transparent" || cleaned.isEmpty {
            return fallbackIsDark
                ? AKDLColor(r: 24, g: 26, b: 31, a: 255).cgColor
                : AKDLColor(r: 255, g: 255, b: 255, a: 255).cgColor
        }
        let hex = cleaned.hasPrefix("#") ? String(cleaned.dropFirst()) : cleaned
        if hex.count == 6, let value = UInt32(hex, radix: 16) {
            return AKDLColor(
                r: UInt8((value >> 16) & 0xFF),
                g: UInt8((value >> 8) & 0xFF),
                b: UInt8(value & 0xFF),
                a: 255
            ).cgColor
        }
        if hex.count == 3, let value = UInt32(hex, radix: 16) {
            let r = UInt8(((value >> 8) & 0xF) * 17)
            let g = UInt8(((value >> 4) & 0xF) * 17)
            let b = UInt8((value & 0xF) * 17)
            return AKDLColor(r: r, g: g, b: b, a: 255).cgColor
        }
        return fallbackIsDark
            ? AKDLColor(r: 24, g: 26, b: 31, a: 255).cgColor
            : AKDLColor(r: 255, g: 255, b: 255, a: 255).cgColor
    }

    /// Returns true if the resolved canvas background color is perceptually dark.
    public static func isDarkBackground(fromHex raw: String, fallbackIsDark: Bool) -> Bool {
        let color = cgColor(fromHex: raw, fallbackIsDark: fallbackIsDark)
        guard let comps = color.components, comps.count >= 3 else { return fallbackIsDark }
        let lum = 0.2126 * comps[0] + 0.7152 * comps[1] + 0.0722 * comps[2]
        return lum < 0.45
    }
}
