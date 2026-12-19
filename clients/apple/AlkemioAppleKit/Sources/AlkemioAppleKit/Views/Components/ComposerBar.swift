import SwiftUI

/// Reusable unified single-pill Clarity Composer Bar (Slice 3).
///
/// Wraps `ComposerTextInput` inside a sleek `surfaceRaised` rounded pill (`14 pt` radius,
/// `1 pt` `separator` border) centered within `ClarityTokens.Layout.textMeasure` (`680 pt`) with
/// Lucide attach, emoji, and accent Send buttons.
public struct ComposerBar<EmojiPopoverContent: View>: View {
    public let placeholder: String
    @Binding public var text: String
    public let contextID: String
    public let sendKeyBehavior: SendKeyBehavior
    public let canSubmit: Bool
    public let maxLines: Int
    public let insertionRequest: ComposerInsertionRequest?
    @Binding public var showEmojiPicker: Bool
    public let onAttach: (() -> Void)?
    public let onConsumeInsertion: (UUID) -> Void
    public let isInsertionStillValid: (ComposerInsertionRequest, String) -> Bool
    public let onTextEdited: (String, TextEditRange?) -> Void
    public let onPasteAttachments: ([PastedAttachment]) -> Void
    public let onAutocompleteKey: (ComposerAutocompleteKeyAction) -> Bool
    public let onUpArrowInEmptyComposer: () -> Bool
    public let onEscape: () -> Bool
    public let onSubmit: () -> Void
    @ViewBuilder public let emojiPopoverContent: () -> EmojiPopoverContent

    public init(
        placeholder: String,
        text: Binding<String>,
        contextID: String,
        sendKeyBehavior: SendKeyBehavior,
        canSubmit: Bool,
        maxLines: Int = 10,
        insertionRequest: ComposerInsertionRequest? = nil,
        showEmojiPicker: Binding<Bool>,
        onAttach: (() -> Void)? = nil,
        onConsumeInsertion: @escaping (UUID) -> Void = { _ in },
        isInsertionStillValid: @escaping (ComposerInsertionRequest, String) -> Bool = { _, _ in false },
        onTextEdited: @escaping (String, TextEditRange?) -> Void = { _, _ in },
        onPasteAttachments: @escaping ([PastedAttachment]) -> Void = { _ in },
        onAutocompleteKey: @escaping (ComposerAutocompleteKeyAction) -> Bool = { _ in false },
        onUpArrowInEmptyComposer: @escaping () -> Bool = { false },
        onEscape: @escaping () -> Bool = { false },
        onSubmit: @escaping () -> Void,
        @ViewBuilder emojiPopoverContent: @escaping () -> EmojiPopoverContent
    ) {
        self.placeholder = placeholder
        self._text = text
        self.contextID = contextID
        self.sendKeyBehavior = sendKeyBehavior
        self.canSubmit = canSubmit
        self.maxLines = maxLines
        self.insertionRequest = insertionRequest
        self._showEmojiPicker = showEmojiPicker
        self.onAttach = onAttach
        self.onConsumeInsertion = onConsumeInsertion
        self.isInsertionStillValid = isInsertionStillValid
        self.onTextEdited = onTextEdited
        self.onPasteAttachments = onPasteAttachments
        self.onAutocompleteKey = onAutocompleteKey
        self.onUpArrowInEmptyComposer = onUpArrowInEmptyComposer
        self.onEscape = onEscape
        self.onSubmit = onSubmit
        self.emojiPopoverContent = emojiPopoverContent
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if let onAttach {
                Button(action: onAttach) {
                    ClarityIconView(.composerAttach, size: 16, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 30, height: 30)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Attach file or image")
                .accessibilityLabel("Attach file or image")
            }

            ComposerTextInput(
                placeholder: placeholder,
                text: $text,
                contextID: contextID,
                sendKeyBehavior: sendKeyBehavior,
                maxLines: maxLines,
                fontSize: ClarityTokens.Typography.body.size,
                insertionRequest: insertionRequest,
                onConsumeInsertion: onConsumeInsertion,
                isInsertionStillValid: isInsertionStillValid,
                onTextEdited: onTextEdited,
                onPasteAttachments: onPasteAttachments,
                onAutocompleteKey: onAutocompleteKey,
                onUpArrowInEmptyComposer: onUpArrowInEmptyComposer,
                onEscape: onEscape,
                onSend: onSubmit
            )

            Button {
                showEmojiPicker.toggle()
            } label: {
                ClarityIconView(.composerEmoji, size: 17, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Insert emoji")
            .accessibilityLabel("Insert emoji")
            .popover(isPresented: $showEmojiPicker, arrowEdge: .top) {
                emojiPopoverContent()
            }

            Button(action: onSubmit) {
                ZStack {
                    Circle()
                        .fill(canSubmit ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator)
                        .frame(width: 30, height: 30)
                    ClarityIconView(.composerSend, size: 15, lineWidth: 2)
                        .foregroundStyle(
                            canSubmit
                                ? ClarityTokens.Colors.textOnAccent
                                : ClarityTokens.Colors.textTertiary
                        )
                }
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .help(sendKeyBehavior.sendButtonTooltip)
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .frame(maxWidth: ClarityTokens.Layout.textMeasure)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}
