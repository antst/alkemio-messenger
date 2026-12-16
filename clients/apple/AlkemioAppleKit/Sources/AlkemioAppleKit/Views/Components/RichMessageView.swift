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

    @State private var spoilersRevealed: Bool = false

    public init(blocks: [FfiRichBlock], fallbackPlain: String, fontSize: CGFloat = 13.5) {
        self.blocks = blocks
        self.fallbackPlain = fallbackPlain
        self.fontSize = fontSize
    }

    public var body: some View {
        if blocks.isEmpty {
            Text(fallbackPlain)
                .font(.system(size: fontSize))
                .textSelection(.enabled)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .paragraph(let spans):
                        richSpanLine(spans: spans)
                    case .quote(let spans):
                        HStack(alignment: .top, spacing: 8) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(Color.accentColor.opacity(0.75))
                                .frame(width: 3)
                            richSpanLine(spans: spans, muted: true)
                                .padding(.vertical, 2)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                    case .bulletList(let items):
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(items.enumerated()), id: \.offset) { _, itemSpans in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("•")
                                        .font(.system(size: fontSize, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    richSpanLine(spans: itemSpans)
                                }
                            }
                        }
                        .padding(.leading, 4)
                    case .orderedList(let start, let items):
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(items.enumerated()), id: \.offset) { idx, itemSpans in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("\(Int(start) + idx).")
                                        .font(.system(size: fontSize, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                    richSpanLine(spans: itemSpans)
                                }
                            }
                        }
                        .padding(.leading, 4)
                    case .codeBlock(let language, let code):
                        CodeBlockCardView(language: language, code: code)
                    }
                }
            }
        }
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
            .textSelection(.enabled)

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
                var attr = AttributedString(label)
                attr.foregroundColor = Color.accentColor
                attr.underlineStyle = .single
                if let url = URL(string: urlString),
                   let scheme = url.scheme?.lowercased(),
                   scheme == "https" || scheme == "http" || scheme == "mailto"
                {
                    attr.link = url
                }
                result += attr
            }
        }
        return result
    }
}

private struct CodeBlockCardView: View {
    let language: String?
    let code: String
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
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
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
            case .link(let label, _):
                return label
            }
        }.joined()
    }
}
