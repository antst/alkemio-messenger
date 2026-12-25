import AlkemioFFI
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Renders Rust-parsed `[FfiRichBlock]` message bodies:
/// paragraphs, quotes, bullet/ordered lists, fenced code blocks with language badge & copy,
/// bold, italic, underline, strikethrough, inline monospace code, tap-to-reveal spoilers,
/// and clickable links.
public struct RichMessageView: View {
    public let blocks: [FfiRichBlock]
    public let fallbackPlain: String
    public var fontSize: CGFloat
    public var isInOwnSurface: Bool

    @State private var spoilersRevealed: Bool = false

    public init(
        blocks: [FfiRichBlock],
        fallbackPlain: String,
        fontSize: CGFloat = 13.5,
        isInOwnSurface: Bool = false
    ) {
        self.blocks = blocks
        self.fallbackPlain = fallbackPlain
        self.fontSize = fontSize
        self.isInOwnSurface = isInOwnSurface
    }

    public var body: some View {
        if blocks.isEmpty {
            Text(Self.autolinkedAttributedString(from: fallbackPlain))
                .font(.system(size: fontSize))
                .desktopTextSelectionEnabled()
        } else {
            VStack(alignment: .leading, spacing: ClarityTokens.Layout.timelineParagraphGap) {
                ForEach(Array(groupedSegments(from: blocks).enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .prose(let proseBlocks):
                        richProseView(blocks: proseBlocks)
                    case .quote(let spans):
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(ClarityTokens.Colors.textTertiary)
                                .frame(width: 3)
                            richSpanLine(spans: spans, muted: true)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.vertical, 1)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 2)
                    case .codeBlock(let language, let code):
                        CodeBlockCardView(language: language, code: code, isInOwnSurface: isInOwnSurface)
                    }
                }
            }
        }
    }

    private enum RichSegment {
        case prose([FfiRichBlock])
        case quote([FfiInlineSpan])
        case codeBlock(language: String?, code: String)
    }

    /// Combines consecutive paragraphs, bullet lists, and ordered lists into a single
    /// `Text(AttributedString)` so macOS users can drag-select across multiple paragraphs and list
    /// items in one smooth gesture while keeping quotes and code blocks styled as rich cards.
    private func groupedSegments(from blocks: [FfiRichBlock]) -> [RichSegment] {
        var result: [RichSegment] = []
        var pendingProse: [FfiRichBlock] = []

        func flushProse() {
            if !pendingProse.isEmpty {
                result.append(.prose(pendingProse))
                pendingProse.removeAll()
            }
        }

        for block in blocks {
            switch block {
            case .paragraph, .bulletList, .orderedList:
                pendingProse.append(block)
            case .quote(let spans):
                flushProse()
                result.append(.quote(spans))
            case .codeBlock(let language, let code):
                flushProse()
                result.append(.codeBlock(language: language, code: code))
            }
        }
        flushProse()
        return result
    }

    @ViewBuilder
    private func richProseView(blocks: [FfiRichBlock]) -> some View {
        let hasSpoiler = blocks.contains { block in
            switch block {
            case .paragraph(let spans), .quote(let spans):
                return spans.contains { if case .spoiler = $0 { return true }; return false }
            case .bulletList(let items), .orderedList(_, let items):
                return items.contains { itemSpans in
                    itemSpans.contains { if case .spoiler = $0 { return true }; return false }
                }
            case .codeBlock:
                return false
            }
        }
        let textView = Text(attributedProse(blocks: blocks, revealSpoilers: spoilersRevealed))
            .font(.system(size: fontSize))
            .foregroundStyle(.primary)
            .desktopTextSelectionEnabled()

        if hasSpoiler && !spoilersRevealed {
            textView
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        spoilersRevealed = true
                    }
                }
                .help("Click to reveal spoiler")
        } else {
            textView
        }
    }

    private func attributedProse(
        blocks: [FfiRichBlock],
        revealSpoilers: Bool
    ) -> AttributedString {
        var result = AttributedString()
        for (blockIndex, block) in blocks.enumerated() {
            if blockIndex > 0 {
                result += AttributedString("\n\n")
            }
            switch block {
            case .paragraph(let spans):
                result += attributedSpans(spans: spans, revealSpoilers: revealSpoilers)
            case .bulletList(let items):
                for (idx, itemSpans) in items.enumerated() {
                    if idx > 0 { result += AttributedString("\n") }
                    var bullet = AttributedString("• ")
                    bullet.font = .system(size: fontSize, weight: .semibold)
                    bullet.foregroundColor = .secondary
                    result += bullet
                    result += attributedSpans(spans: itemSpans, revealSpoilers: revealSpoilers)
                }
            case .orderedList(let start, let items):
                for (idx, itemSpans) in items.enumerated() {
                    if idx > 0 { result += AttributedString("\n") }
                    var prefix = AttributedString("\(Int(start) + idx). ")
                    prefix.font = .system(size: fontSize, weight: .medium).monospacedDigit()
                    prefix.foregroundColor = .secondary
                    result += prefix
                    result += attributedSpans(spans: itemSpans, revealSpoilers: revealSpoilers)
                }
            case .quote(let spans):
                result += attributedSpans(spans: spans, revealSpoilers: revealSpoilers)
            case .codeBlock(_, let code):
                result += AttributedString(code)
            }
        }
        return result
    }

    @ViewBuilder
    private func richSpanLine(spans: [FfiInlineSpan], muted: Bool = false) -> some View {
        let hasSpoiler = spans.contains {
            if case .spoiler = $0 { return true }
            return false
        }
        let textView = Text(attributedSpans(spans: spans, revealSpoilers: spoilersRevealed))
            .font(.system(size: fontSize))
            .foregroundStyle(muted ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .desktopTextSelectionEnabled()

        if hasSpoiler && !spoilersRevealed {
            textView
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        spoilersRevealed = true
                    }
                }
                .help("Click to reveal spoiler")
        } else {
            textView
        }
    }

    private func attributedSpans(
        spans: [FfiInlineSpan],
        revealSpoilers: Bool
    ) -> AttributedString {
        var result = AttributedString()
        for span in spans {
            switch span {
            case .text(let text):
                result += AttributedString(text)
            case .bold(let text):
                var attr = AttributedString(text)
                attr.font = .system(size: fontSize, weight: .bold)
                result += attr
            case .italic(let text):
                var attr = AttributedString(text)
                attr.font = .system(size: fontSize).italic()
                result += attr
            case .underline(let text):
                var attr = AttributedString(text)
                attr.underlineStyle = .single
                result += attr
            case .strikethrough(let text):
                var attr = AttributedString(text)
                attr.strikethroughStyle = .single
                result += attr
            case .code(let code):
                var attr = AttributedString(" \(code) ")
                attr.font = .system(size: max(11.5, fontSize - 1), design: .monospaced)
                attr.backgroundColor = Color.primary.opacity(0.08)
                result += attr
            case .spoiler(let text):
                if revealSpoilers {
                    var attr = AttributedString(text)
                    attr.backgroundColor = Color.primary.opacity(0.06)
                    result += attr
                } else {
                    let mask = String(repeating: "█", count: min(max(text.count, 3), 24))
                    var attr = AttributedString(mask)
                    attr.foregroundColor = Color.secondary.opacity(0.35)
                    attr.backgroundColor = Color.secondary.opacity(0.30)
                    result += attr
                }
            case .link(let label, let urlString):
                result += Self.renderLinkSpan(
                    label: label,
                    urlString: urlString,
                    bold: false,
                    italic: false,
                    underline: false,
                    strikethrough: false,
                    fontSize: fontSize
                )
            case .styledLink(let label, let urlString, let bold, let italic, let underline, let strikethrough):
                result += Self.renderLinkSpan(
                    label: label,
                    urlString: urlString,
                    bold: bold,
                    italic: italic,
                    underline: underline,
                    strikethrough: strikethrough,
                    fontSize: fontSize
                )
            }
        }
        return result
    }

    private static func renderLinkSpan(
        label: String,
        urlString: String,
        bold: Bool,
        italic: Bool,
        underline: Bool,
        strikethrough: Bool,
        fontSize: CGFloat
    ) -> AttributedString {
        let parsedURL = URL(string: urlString)
        let isUserMention: Bool = {
            guard let parsedURL else { return false }
            if case .user = MessengerStore.parseMatrixLink(parsedURL) {
                return true
            }
            return false
        }()
        let displayLabel = isUserMention
            ? " \(label.hasPrefix("@") ? label : "@\(label)") "
            : label
        var attr = AttributedString(displayLabel)
        attr.foregroundColor = Color.accentColor
        if isUserMention {
            var font: Font = .system(size: fontSize, weight: bold ? .bold : .semibold)
            if italic { font = font.italic() }
            attr.font = font
            attr.backgroundColor = Color.accentColor.opacity(0.14)
            if underline { attr.underlineStyle = .single }
        } else {
            var font: Font = bold
                ? .system(size: fontSize, weight: .bold)
                : .system(size: fontSize)
            if italic { font = font.italic() }
            if bold || italic { attr.font = font }
            attr.underlineStyle = .single
        }
        if strikethrough {
            attr.strikethroughStyle = .single
        }
        if let url = parsedURL,
           let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http" || scheme == "mailto" || scheme == "matrix"
        {
            attr.link = url
        }
        return attr
    }
}

private struct CodeBlockCardView: View {
    let language: String?
    let code: String
    var isInOwnSurface: Bool = false
    @State private var copied: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text((language?.isEmpty == false ? language! : "code").uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    copyToClipboard(code)
                    copied = true
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(
                        copied ? "Copied" : "Copy",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    )
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(copied ? Color.green : Color.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.05))

            Divider()

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code)
                    .font(.system(size: 12.5, design: .monospaced))
                    .desktopTextSelectionEnabled()
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            isInOwnSurface ? ClarityTokens.Colors.surfaceCanvas : Color.primary.opacity(0.04),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
    }
}

public extension FfiTimelineItem {
    /// Single-line preview string with all `.spoiler` spans masked as `"████"` so reply quotes
    /// and search snippets never reveal spoiler content prematurely.
    var maskedPreviewText: String {
        guard !richBlocks.isEmpty else { return bodyPlain }
        var parts: [String] = []
        for block in richBlocks {
            switch block {
            case .paragraph(let spans), .quote(let spans):
                parts.append(Self.renderMaskedSpans(spans))
            case .bulletList(let items), .orderedList(_, let items):
                parts.append(items.map(Self.renderMaskedSpans).joined(separator: " · "))
            case .codeBlock(_, let code):
                let firstLine = code
                    .split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first(where: { !$0.isEmpty }) ?? "Code"
                parts.append(firstLine)
            }
        }
        let joined = parts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? bodyPlain : joined
    }

    private static func renderMaskedSpans(_ spans: [FfiInlineSpan]) -> String {
        spans.map { span in
            switch span {
            case .text(let t), .bold(let t), .italic(let t), .underline(let t),
                 .strikethrough(let t), .code(let t):
                return t
            case .spoiler:
                return "████"
            case .link(let label, _), .styledLink(let label, _, _, _, _, _):
                return label
            }
        }.joined()
    }
}

extension RichMessageView {
    private static let urlDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    /// Converts plain text into an `AttributedString` with clickable `http`/`https` autolinks
    /// styled with `ClarityTokens.Colors.accent`, routing taps through SwiftUI's `openURL` environment.
    public static func autolinkedAttributedString(from plain: String) -> AttributedString {
        var result = AttributedString(plain)
        guard !plain.isEmpty, let detector = urlDetector else { return result }
        let nsRange = NSRange(plain.startIndex..<plain.endIndex, in: plain)
        for match in detector.matches(in: plain, options: [], range: nsRange) {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  scheme == "https" || scheme == "http",
                  let swiftRange = Range(match.range, in: plain),
                  let attrStart = AttributedString.Index(swiftRange.lowerBound, within: result),
                  let attrEnd = AttributedString.Index(swiftRange.upperBound, within: result)
            else { continue }
            result[attrStart..<attrEnd].link = url
            result[attrStart..<attrEnd].foregroundColor = ClarityTokens.Colors.accentText
            result[attrStart..<attrEnd].underlineStyle = .single
        }
        return result
    }
}

private extension View {
    /// Enables inline mouse text selection on macOS while keeping iOS message text free of
    /// UIKit's competing system long-press selector so long-pressing anywhere on a message reliably
    /// opens `TelegramLongPressOverlay`.
    @ViewBuilder
    func desktopTextSelectionEnabled() -> some View {
        #if os(macOS)
        self.textSelection(.enabled)
        #else
        self
        #endif
    }
}
