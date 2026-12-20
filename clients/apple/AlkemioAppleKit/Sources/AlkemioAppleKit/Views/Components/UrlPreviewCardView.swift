import AlkemioFFI
import Foundation
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

public extension FfiTimelineItem {
    /// Returns all unique safe `http://` / `https://` URLs present in the message body,
    /// strictly excluding redacted messages, code blocks, inline code, and `.spoiler` spans.
    var extractedHttpURLs: [String] {
        guard !isRedacted else { return [] }
        var seen = Set<String>()
        var urls: [String] = []
        func appendUnique(_ raw: String) {
            if Self.isSafeHttpURL(raw), seen.insert(raw).inserted {
                urls.append(raw)
            }
        }
        if !richBlocks.isEmpty {
            for block in richBlocks {
                switch block {
                case .paragraph(let spans), .quote(let spans):
                    for url in Self.extractPreviewableURLs(in: spans) {
                        appendUnique(url)
                    }
                case .bulletList(let items), .orderedList(_, let items):
                    for itemSpans in items {
                        for url in Self.extractPreviewableURLs(in: itemSpans) {
                            appendUnique(url)
                        }
                    }
                case .codeBlock:
                    continue
                }
            }
            return urls
        }
        guard !bodyPlain.contains("||") else { return [] }
        for url in Self.extractAllHttpURLs(from: bodyPlain) {
            appendUnique(url)
        }
        return urls
    }

    /// Returns the first safe `http://` or `https://` URL eligible for link-preview unfurling,
    /// strictly excluding redacted messages, code blocks, inline code, and `.spoiler` spans.
    var firstPreviewableURL: String? {
        extractedHttpURLs.first
    }

    private static func extractPreviewableURLs(in spans: [FfiInlineSpan]) -> [String] {
        var found: [String] = []
        for span in spans {
            switch span {
            case .spoiler, .code:
                // CRITICAL: Never unfurl or expose URLs hidden inside spoilers or inline code.
                continue
            case .link(_, let urlString), .styledLink(_, let urlString, _, _, _, _):
                if isSafeHttpURL(urlString) {
                    found.append(urlString)
                }
            case .text(let text), .bold(let text), .italic(let text),
                 .underline(let text), .strikethrough(let text):
                found.append(contentsOf: extractAllHttpURLs(from: text))
            }
        }
        return found
    }

    private static func isSafeHttpURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host,
              !host.isEmpty,
              MessengerStore.parseMatrixLink(url) == nil
        else {
            return false
        }
        return true
    }

    private static func extractAllHttpURLs(from text: String) -> [String] {
        guard text.contains("http://") || text.contains("https://") else { return [] }
        let pattern = #"https?://[^\s<>()\[\]\"']+"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var result: [String] = []
        for match in matches {
            var candidate = nsText.substring(with: match.range)
            while let last = candidate.last, ".,;:!?".contains(last) {
                candidate.removeLast()
            }
            if isSafeHttpURL(candidate) {
                result.append(candidate)
            }
        }
        return result
    }
}

/// Telegram-style left-accented URL link preview card backed by Rust's SSRF-safe `fetchUrlPreview`.
public struct UrlPreviewCardView: View {
    public let url: String
    public let store: MessengerStore
    public let isInOwnSurface: Bool

    @Environment(\.openURL) private var openURL
    @State private var loadedPreview: (url: String, preview: FfiUrlPreview)?

    public init(url: String, store: MessengerStore, isInOwnSurface: Bool = false) {
        self.url = url
        self.store = store
        self.isInOwnSurface = isInOwnSurface
    }

    /// Always opens the message's own validated `http`/`https` URL (never a page-supplied
    /// `canonicalUrl` / `og:url` that could redirect the user to an unexpected host).
    public static func openTargetURL(messageURL: String) -> URL? {
        guard let target = URL(string: messageURL),
              let scheme = target.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = target.host,
              !host.isEmpty
        else {
            return nil
        }
        return target
    }

    public var body: some View {
        Group {
            if let loaded = loadedPreview, loaded.url == url, hasVisibleMetadata(loaded.preview) {
                let preview = loaded.preview
                Button {
                    if let target = Self.openTargetURL(messageURL: url) {
                        openURL(target)
                    }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(Color.accentColor)
                            .frame(width: 3)

                        VStack(alignment: .leading, spacing: 3) {
                            if let site = preview.siteName, !site.isEmpty {
                                Text(site)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .lineLimit(1)
                            }
                            if let title = preview.title, !title.isEmpty {
                                Text(title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            if let desc = preview.description, !desc.isEmpty {
                                Text(desc)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: 360, alignment: .leading)

                        if let localPath = previewLocalImagePath(preview),
                           let image = loadPlatformImage(from: URL(fileURLWithPath: localPath))
                        {
                            image
                                .resizable()
                                .scaledToFill()
                                .frame(width: 60, height: 60)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(
                        isInOwnSurface ? ClarityTokens.Colors.surfaceCanvas : Color.accentColor.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(url)
                .contextMenu {
                    Button {
                        if let target = Self.openTargetURL(messageURL: url) {
                            openURL(target)
                        }
                    } label: {
                        Label("Open in Browser", systemImage: "safari")
                    }
                    Button {
                        copyURLToClipboard(url)
                    } label: {
                        Label("Copy Link", systemImage: "link")
                    }
                }
            }
        }
        .task(id: url) {
            let requestedURL = url
            if loadedPreview?.url != requestedURL {
                loadedPreview = nil
            }
            let fetched = await store.urlPreview(for: requestedURL)
            guard !Task.isCancelled, self.url == requestedURL else { return }
            if let fetched {
                loadedPreview = (url: requestedURL, preview: fetched)
            } else {
                loadedPreview = nil
            }
        }
    }

    private func hasVisibleMetadata(_ preview: FfiUrlPreview) -> Bool {
        let hasSite = !(preview.siteName ?? "").isEmpty
        let hasTitle = !(preview.title ?? "").isEmpty
        let hasDesc = !(preview.description ?? "").isEmpty
        return hasSite || hasTitle || hasDesc
    }

    /// Reads the Rust-cached SSRF-safe local thumbnail path when available.
    /// Never loads remote image URLs directly from SwiftUI.
    private func previewLocalImagePath(_ preview: FfiUrlPreview) -> String? {
        guard let path = preview.imageLocalPath, !path.isEmpty else { return nil }
        return path
    }

    private func copyURLToClipboard(_ rawURL: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(rawURL, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = rawURL
        #endif
    }
}
