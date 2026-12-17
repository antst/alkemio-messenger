import AlkemioFFI
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Deterministic Telegram-style gradient monogram avatar with optional cached `mxc://` photo.
public struct AvatarView: View {
    public let title: String
    public let seed: String
    public let avatarMxc: String?
    public let size: CGFloat
    public let store: MessengerStore?

    @State private var localImageURL: URL?

    public init(
        title: String,
        seed: String,
        avatarMxc: String? = nil,
        size: CGFloat = 40,
        store: MessengerStore? = nil
    ) {
        self.title = title
        self.seed = seed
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
                    colors: gradientColors(for: seed),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                let text = Self.initials(from: title)
                Text(text)
                    .font(
                        .system(
                            size: size * (text.count >= 3 ? 0.34 : 0.4),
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

    /// Computes avatar monogram initials.
    /// For comma-separated dynamic Matrix group names (e.g. `"Evgeni Dimitrov, Polina Boneva"`),
    /// takes the first letter of each participant's first name (up to 3 letters, e.g. `"EP"` or
    /// `"ASB"`) instead of duplicating the first person's `"First Last"` initials.
    public static func initials(from title: String) -> String {
        if title.contains(",") {
            let rawSegments = title
                .split(separator: ",")
                .flatMap { segment -> [String] in
                    let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let range = trimmed.range(of: " and ", options: .caseInsensitive) {
                        let left = String(trimmed[..<range.lowerBound])
                        let right = String(trimmed[range.upperBound...])
                        return [left, right]
                    }
                    return [trimmed]
                }
            var letters: [Character] = []
            for segment in rawSegments {
                var cleaned = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                if cleaned.lowercased().hasPrefix("and ") {
                    cleaned = String(cleaned.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                // Skip Matrix summary tails like "2 others" / "3 other"
                if let firstChar = cleaned.first, firstChar.isNumber {
                    continue
                }
                if let firstLetter = cleaned.first(where: { $0.isLetter || $0.isNumber }) {
                    letters.append(firstLetter)
                    if letters.count == 3 { break }
                }
            }
            if !letters.isEmpty {
                return String(letters).uppercased()
            }
        }
        let words = title.split(whereSeparator: { $0.isWhitespace })
        if words.count >= 2, let first = words[0].first, let second = words[1].first {
            return String([first, second]).uppercased()
        }
        if let first = title.trimmingCharacters(in: .whitespacesAndNewlines).first {
            return String(first).uppercased()
        }
        return "?"
    }

    private func gradientColors(for seed: String) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red: 0.22, green: 0.56, blue: 0.96), Color(red: 0.14, green: 0.40, blue: 0.85)],
            [Color(red: 0.19, green: 0.72, blue: 0.54), Color(red: 0.10, green: 0.55, blue: 0.44)],
            [Color(red: 0.94, green: 0.49, blue: 0.28), Color(red: 0.82, green: 0.32, blue: 0.25)],
            [Color(red: 0.58, green: 0.42, blue: 0.92), Color(red: 0.41, green: 0.26, blue: 0.78)],
            [Color(red: 0.16, green: 0.67, blue: 0.82), Color(red: 0.12, green: 0.49, blue: 0.68)],
            [Color(red: 0.87, green: 0.38, blue: 0.62), Color(red: 0.71, green: 0.23, blue: 0.47)],
        ]
        var hash = 5381
        for scalar in seed.unicodeScalars {
            hash = ((hash << 5) &+ hash) &+ Int(scalar.value)
        }
        return palettes[abs(hash) % palettes.count]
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
