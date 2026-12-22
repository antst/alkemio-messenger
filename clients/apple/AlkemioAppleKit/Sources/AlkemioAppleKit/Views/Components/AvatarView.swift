import AlkemioFFI
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Thin native avatar view driven entirely by Rust core (`avatarMxc`, `avatarMonogram`,
/// `avatarColorIndex`) per ADR-0011 ("Avatars always come from Rust core").
public struct AvatarView: View {
    public let monogram: String
    public let colorIndex: UInt8
    public let avatarMxc: String?
    public let size: CGFloat
    public let store: MessengerStore?

    @State private var localImageURL: URL?

    public init(
        monogram: String,
        colorIndex: UInt8,
        avatarMxc: String? = nil,
        size: CGFloat = 40,
        store: MessengerStore? = nil
    ) {
        self.monogram = monogram
        self.colorIndex = colorIndex
        self.avatarMxc = avatarMxc
        self.size = size
        self.store = store
    }

    private static let avatarThumbPx: UInt32 = 128

    public var body: some View {
        let resolvedURL = localImageURL ?? avatarMxc.flatMap {
            store?.cachedMediaURL(
                mxcUri: $0,
                thumbWidth: Self.avatarThumbPx,
                thumbHeight: Self.avatarThumbPx
            )
        }
        ZStack {
            if let resolvedURL, let image = loadPlatformImage(from: resolvedURL) {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: Self.gradientColors(for: colorIndex),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                let label = monogram.isEmpty ? "?" : monogram
                Text(label)
                    .font(
                        .system(
                            size: size * (label.count >= 3 ? 0.34 : 0.4),
                            weight: .semibold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: avatarMxc) {
            guard let avatarMxc, let store else {
                localImageURL = nil
                return
            }
            if let cached = store.cachedMediaURL(
                mxcUri: avatarMxc,
                thumbWidth: Self.avatarThumbPx,
                thumbHeight: Self.avatarThumbPx
            ) {
                localImageURL = cached
                return
            }
            localImageURL = await store.resolveMediaURL(
                mxcUri: avatarMxc,
                thumbWidth: Self.avatarThumbPx,
                thumbHeight: Self.avatarThumbPx
            )
        }
    }

    /// 8 deterministic Telegram-style gradient palettes indexed by Rust's `avatarColorIndex` (`0..<8`).
    private static func gradientColors(for colorIndex: UInt8) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.22, green: 0.56, blue: 0.96), Color(red: 0.14, green: 0.40, blue: 0.85)],
            [Color(red: 0.19, green: 0.72, blue: 0.54), Color(red: 0.10, green: 0.55, blue: 0.44)],
            [Color(red: 0.94, green: 0.49, blue: 0.28), Color(red: 0.82, green: 0.32, blue: 0.25)],
            [Color(red: 0.58, green: 0.42, blue: 0.92), Color(red: 0.41, green: 0.26, blue: 0.78)],
            [Color(red: 0.16, green: 0.67, blue: 0.82), Color(red: 0.12, green: 0.49, blue: 0.68)],
            [Color(red: 0.87, green: 0.38, blue: 0.62), Color(red: 0.71, green: 0.23, blue: 0.47)],
            [Color(red: 0.88, green: 0.62, blue: 0.18), Color(red: 0.74, green: 0.45, blue: 0.10)],
            [Color(red: 0.36, green: 0.50, blue: 0.88), Color(red: 0.24, green: 0.34, blue: 0.72)],
        ]
        return palettes[Int(colorIndex) % palettes.count]
    }
}

/// Unified Clarity presence indicator dot for human DMs, group timeline sender avatars,
/// and group member lists:
/// - `.online`: solid `success` green dot with surface cutout stroke
/// - `.unavailable`: solid `warning` amber dot with surface cutout stroke
/// - `.offline` / `nil`: subtle low-emphasis muted dot with surface cutout stroke
/// Callers MUST omit this view for AI virtual contributors (`isVirtualContributor == true`).
public struct PresenceDotView: View {
    public let presence: FfiPresenceState?
    public let size: CGFloat
    public let strokeColor: Color
    public let strokeWidth: CGFloat

    public init(
        presence: FfiPresenceState?,
        size: CGFloat = 10,
        strokeColor: Color = ClarityTokens.Colors.surfaceCanvas,
        strokeWidth: CGFloat = 2
    ) {
        self.presence = presence
        self.size = size
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
    }

    private var fillColor: Color {
        switch presence {
        case .online:
            return ClarityTokens.Colors.success
        case .unavailable:
            return ClarityTokens.Colors.warning
        case .offline, nil:
            return ClarityTokens.Colors.textTertiary.opacity(0.65)
        }
    }

    private var accessibilityText: String {
        switch presence {
        case .online: return ClarityStrings.headerOnline
        case .unavailable: return ClarityStrings.headerAway
        case .offline, nil: return ClarityStrings.headerOffline
        }
    }

    public var body: some View {
        Circle()
            .fill(fillColor)
            .frame(width: size, height: size)
            .overlay {
                if strokeWidth > 0 {
                    Circle()
                        .strokeBorder(strokeColor, lineWidth: strokeWidth)
                }
            }
            .accessibilityLabel(accessibilityText)
    }
}

/// Authenticated `mxc://` media image backed by Rust's Bearer download + LRU disk cache.
public struct CachedMediaImageView: View {
    public let mxcUri: String
    public let maxWidth: CGFloat
    public let maxHeight: CGFloat
    public let store: MessengerStore

    @State private var localURL: URL?

    public init(
        mxcUri: String,
        maxWidth: CGFloat = 320,
        maxHeight: CGFloat = 240,
        store: MessengerStore
    ) {
        self.mxcUri = mxcUri
        self.maxWidth = maxWidth
        self.maxHeight = maxHeight
        self.store = store
    }

    public var body: some View {
        let thumbW = UInt32(maxWidth * 2)
        let thumbH = UInt32(maxHeight * 2)
        let resolvedURL = localURL ?? store.cachedMediaURL(
            mxcUri: mxcUri,
            thumbWidth: thumbW,
            thumbHeight: thumbH
        )
        Group {
            if let resolvedURL, let image = loadPlatformImage(from: resolvedURL) {
                image
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: maxWidth, maxHeight: maxHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.quaternary)
                    .frame(width: min(maxWidth, 220), height: 140)
                    .overlay {
                        ProgressView()
                            .controlSize(.small)
                    }
            }
        }
        .task(id: mxcUri) {
            if let cached = store.cachedMediaURL(
                mxcUri: mxcUri,
                thumbWidth: thumbW,
                thumbHeight: thumbH
            ) {
                localURL = cached
                return
            }
            localURL = await store.resolveMediaURL(
                mxcUri: mxcUri,
                thumbWidth: thumbW,
                thumbHeight: thumbH
            )
        }
    }
}

#if canImport(AppKit)
private final class PlatformImageCache: @unchecked Sendable {
    static let shared = PlatformImageCache()
    private let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 256
        return c
    }()

    func image(for url: URL) -> NSImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        cache.setObject(loaded, forKey: key)
        return loaded
    }
}
#elseif canImport(UIKit)
private final class PlatformImageCache: @unchecked Sendable {
    static let shared = PlatformImageCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 256
        return c
    }()

    func image(for url: URL) -> UIImage? {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let loaded = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(loaded, forKey: key)
        return loaded
    }
}
#endif

func loadPlatformImage(from url: URL) -> Image? {
    #if canImport(AppKit)
    guard let nsImage = PlatformImageCache.shared.image(for: url) else { return nil }
    return Image(nsImage: nsImage)
    #elseif canImport(UIKit)
    guard let uiImage = PlatformImageCache.shared.image(for: url) else { return nil }
    return Image(uiImage: uiImage)
    #else
    return nil
    #endif
}

func formatCompactTimestamp(_ timestampMs: Int64) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
    let calendar = Calendar.current
    if calendar.isDateInToday(date) {
        return date.formatted(date: .omitted, time: .shortened)
    }
    if calendar.isDateInYesterday(date) {
        return "Yesterday"
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
}

func formatMessageTime(_ timestampMs: Int64) -> String {
    let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
    return date.formatted(date: .omitted, time: .shortened)
}
