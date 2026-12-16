import AlkemioFFI
import SwiftUI
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Renders Rust-parsed `[FfiRichBlock]` message bodies (`Paragraph` with inline `code` spans
/// and fenced `CodeBlock`s with language badge and one-click copy).
public struct RichMessageView: View {
    public let blocks: [FfiRichBlock]
    public let fallbackPlain: String
    public var fontSize: CGFloat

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
                        Text(attributedParagraph(spans: spans))
                            .font(.system(size: fontSize))
                            .textSelection(.enabled)
                    case .codeBlock(let language, let code):
                        CodeBlockCardView(language: language, code: code)
                    }
                }
            }
        }
    }

    private func attributedParagraph(spans: [FfiInlineSpan]) -> AttributedString {
        var result = AttributedString()
        for span in spans {
            switch span {
            case .text(let text):
                result += AttributedString(text)
            case .code(let code):
                var attr = AttributedString(" \(code) ")
                attr.font = .system(size: max(11.5, fontSize - 1), design: .monospaced)
                attr.backgroundColor = Color.primary.opacity(0.08)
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
