import SwiftUI

/// Reusable fluid-width Clarity Composer Bar.
///
/// Places the Attach (`paperclip`) button outside the leading edge and the Send (`arrow-up`)
/// button outside the trailing edge of the `surfaceRaised` rounded text pill (`14 pt` radius,
/// `1 pt` `separator` border), scaling fluidly across the full chat pane width inside `20 pt`
/// (`ClarityTokens.Space.s20`) horizontal padding so macOS Writing Tools affordances on the
/// focused `NSTextView` never overlap the Attach button.
public struct ComposerBar<EmojiPopoverContent: View>: View {
    public let placeholder: String
    @Binding public var text: String
    public let contextID: String
    public let sendKeyBehavior: SendKeyBehavior
    public let canSubmit: Bool
    public let maxLines: Int
    public let horizontalPadding: CGFloat
    public let insertionRequest: ComposerInsertionRequest?
    @Binding public var showEmojiPicker: Bool
    public let onAttach: (() -> Void)?
    public let onAttachPhotoVideo: (() -> Void)?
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
        horizontalPadding: CGFloat = ClarityTokens.Space.s20,
        insertionRequest: ComposerInsertionRequest? = nil,
        showEmojiPicker: Binding<Bool>,
        onAttach: (() -> Void)? = nil,
        onAttachPhotoVideo: (() -> Void)? = nil,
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
        self.horizontalPadding = horizontalPadding
        self.insertionRequest = insertionRequest
        self._showEmojiPicker = showEmojiPicker
        self.onAttach = onAttach
        self.onAttachPhotoVideo = onAttachPhotoVideo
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

    private var attachIconCircle: some View {
        ClarityIconView(.composerAttach, size: 17, lineWidth: 1.75)
            .foregroundStyle(ClarityTokens.Colors.textSecondary)
            .frame(width: 34, height: 34)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: Circle()
            )
            .overlay(
                Circle()
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
            .contentShape(Circle())
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: ClarityTokens.Space.s8) {
            if let onAttach, let onAttachPhotoVideo {
                Menu {
                    Button(action: onAttachPhotoVideo) {
                        Label(ClarityStrings.composerAttachPhotoVideo, systemImage: "photo.on.rectangle")
                    }
                    Button(action: onAttach) {
                        Label(ClarityStrings.composerAttachFile, systemImage: "doc")
                    }
                } label: {
                    attachIconCircle
                }
                #if os(macOS)
                .menuStyle(.borderlessButton)
                #endif
                .help(ClarityStrings.a11yAttachFile)
                .accessibilityLabel(ClarityStrings.a11yAttachFile)
                .padding(.bottom, 3)
            } else if let onAttach {
                Button(action: onAttach) {
                    attachIconCircle
                }
                .buttonStyle(.plain)
                .help(ClarityStrings.a11yAttachFile)
                .accessibilityLabel(ClarityStrings.a11yAttachFile)
                .padding(.bottom, 3)
            }

            HStack(alignment: .bottom, spacing: ClarityTokens.Space.s8) {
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
                .help(ClarityStrings.a11yChooseEmoji)
                .accessibilityLabel(ClarityStrings.a11yChooseEmoji)
                .popover(isPresented: $showEmojiPicker, arrowEdge: .top) {
                    emojiPopoverContent()
                }
            }
            .padding(.leading, ClarityTokens.Space.s12)
            .padding(.trailing, ClarityTokens.Space.s8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )

            Button(action: onSubmit) {
                ZStack {
                    Circle()
                        .fill(canSubmit ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator)
                        .frame(width: 34, height: 34)
                    ClarityIconView(.composerSend, size: 16, lineWidth: 2)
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
            .accessibilityLabel(ClarityStrings.a11ySendMessage)
            .padding(.bottom, 3)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ClarityStrings.a11yMessageComposer)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, ClarityTokens.Space.s12)
    }
}
