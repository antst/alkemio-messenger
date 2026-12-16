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

    public var body: some View {
        ZStack {
            if let localImageURL, let image = loadPlatformImage(from: localImageURL) {
                image
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: gradientColors(for: seed),
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Text(initials(from: title))
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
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
            let px = UInt32(max(64, Int(size * 2)))
            localImageURL = await store.resolveMediaURL(
                mxcUri: avatarMxc,
                thumbWidth: px,
                thumbHeight: px
            )
        }
    }

    private func initials(from title: String) -> String {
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
        Group {
            if let localURL, let image = loadPlatformImage(from: localURL) {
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
            localURL = await store.resolveMediaURL(
                mxcUri: mxcUri,
                thumbWidth: UInt32(maxWidth * 2),
                thumbHeight: UInt32(maxHeight * 2)
            )
        }
    }
}

func loadPlatformImage(from url: URL) -> Image? {
    #if canImport(AppKit)
    guard let nsImage = NSImage(contentsOf: url) else { return nil }
    return Image(nsImage: nsImage)
    #elseif canImport(UIKit)
    guard let uiImage = UIImage(contentsOfFile: url.path) else { return nil }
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
