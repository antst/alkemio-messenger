import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Semantic keyboard modifiers relevant to composer Return/Enter handling.
///
/// Intentionally excludes non-semantic hardware flags such as Caps Lock, Numeric Pad,
/// and Function so pressing Numpad Enter or typing with Caps Lock enabled never breaks
/// send/newline behavior.
public struct ComposerKeyModifiers: OptionSet, Equatable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let shift = ComposerKeyModifiers(rawValue: 1 << 0)
    public static let command = ComposerKeyModifiers(rawValue: 1 << 1)
    public static let control = ComposerKeyModifiers(rawValue: 1 << 2)
    public static let option = ComposerKeyModifiers(rawValue: 1 << 3)

    #if os(macOS)
    public init(nsEventFlags: NSEvent.ModifierFlags) {
        var result: ComposerKeyModifiers = []
        if nsEventFlags.contains(.shift) { result.insert(.shift) }
        if nsEventFlags.contains(.command) { result.insert(.command) }
        if nsEventFlags.contains(.control) { result.insert(.control) }
        if nsEventFlags.contains(.option) { result.insert(.option) }
        self = result
    }
    #endif
}

/// Pure, unit-testable key action decision for multiline chat & thread composers.
public enum ComposerKeyAction: Equatable, Sendable {
    case send
    case insertNewline
    case passThrough

    /// Returns true if a macOS/cross-platform key event represents Return or Numpad Enter.
    public static func isReturnOrEnterKey(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?
    ) -> Bool {
        // macOS virtual key codes: 36 = kVK_Return, 76 = kVK_ANSI_KeypadEnter
        if keyCode == 36 || keyCode == 76 {
            return true
        }
        guard let chars = charactersIgnoringModifiers else { return false }
        return chars == "\r" || chars == "\n" || chars == "\u{0003}"
    }

    /// Decides whether a key press should send, insert a newline, or pass through untouched.
    ///
    /// - Never intercepts Return/Enter while an IME composition (`hasMarkedText`) is active.
    /// - `Shift+Enter` ALWAYS inserts a newline in every mode.
    /// - In `.enter` mode: plain `Enter` sends; `Shift`/`Option`/`Control`+`Enter` inserts a newline.
    /// - In `.commandOrControlEnter` mode: `⌘+Enter` (or `Ctrl+Enter` when `useCommandModifier == false`)
    ///   sends; plain `Enter` and `Shift+Enter` (plus `Option`/`Control`+`Enter` on macOS) insert a newline.
    public static func resolve(
        isReturnOrEnterKey: Bool,
        modifiers: ComposerKeyModifiers,
        hasMarkedText: Bool,
        behavior: SendKeyBehavior,
        useCommandModifier: Bool = true
    ) -> ComposerKeyAction {
        guard isReturnOrEnterKey, !hasMarkedText else {
            return .passThrough
        }
        if modifiers.contains(.shift) {
            return .insertNewline
        }
        switch behavior {
        case .enter:
            if modifiers.isEmpty {
                return .send
            }
            if modifiers == .option || modifiers == .control {
                return .insertNewline
            }
            return .passThrough
        case .commandOrControlEnter:
            let primaryModifier: ComposerKeyModifiers = useCommandModifier ? .command : .control
            if modifiers == primaryModifier {
                return .send
            }
            if modifiers.isEmpty || modifiers == .option || (useCommandModifier && modifiers == .control) {
                return .insertNewline
            }
            return .passThrough
        }
    }
}

/// Multiline chat/thread message composer supporting `Shift+Enter` newlines,
/// configurable `Enter` vs `⌘+Enter` sending, IME composition safety, and auto-growing height.
public struct ComposerTextInput: View {
    let placeholder: String
    @Binding var text: String
    let contextID: String
    let sendKeyBehavior: SendKeyBehavior
    let maxLines: Int
    let fontSize: CGFloat
    let onTextChanged: ((String) -> Void)?
    let onSend: () -> Void

    public init(
        placeholder: String,
        text: Binding<String>,
        contextID: String = "",
        sendKeyBehavior: SendKeyBehavior,
        maxLines: Int = 6,
        fontSize: CGFloat = 14,
        onTextChanged: ((String) -> Void)? = nil,
        onSend: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self._text = text
        self.contextID = contextID
        self.sendKeyBehavior = sendKeyBehavior
        self.maxLines = max(1, maxLines)
        self.fontSize = fontSize
        self.onTextChanged = onTextChanged
        self.onSend = onSend
    }

    public var body: some View {
        #if os(macOS)
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: fontSize))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .padding(.top, 2)
                    .allowsHitTesting(false)
            }
            MacComposerTextView(
                text: $text,
                contextID: contextID,
                sendKeyBehavior: sendKeyBehavior,
                maxLines: maxLines,
                fontSize: fontSize,
                onTextChanged: onTextChanged,
                onSend: onSend
            )
        }
        #else
        TextField(
            placeholder,
            text: Binding(
                get: { text },
                set: { newValue in
                    text = newValue
                    onTextChanged?(newValue)
                }
            ),
            axis: .vertical
        )
        .textFieldStyle(.plain)
        .font(.system(size: fontSize))
        .lineLimit(1...maxLines)
        .onSubmit {
            onSend()
        }
        #endif
    }
}

#if os(macOS)
@MainActor
private final class AlkemioComposerNSTextView: NSTextView {
    var sendKeyBehavior: SendKeyBehavior = .enter
    var onSend: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Only handle key equivalents like `⌘+Enter` when THIS composer actually has focus
        // (avoids stealing `⌘+Enter` between the main timeline composer and the thread inspector).
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let action = ComposerKeyAction.resolve(
            isReturnOrEnterKey: ComposerKeyAction.isReturnOrEnterKey(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            ),
            modifiers: ComposerKeyModifiers(nsEventFlags: event.modifierFlags),
            hasMarkedText: hasMarkedText(),
            behavior: sendKeyBehavior,
            useCommandModifier: true
        )
        if action == .send {
            if !event.isARepeat {
                onSend?()
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let action = ComposerKeyAction.resolve(
            isReturnOrEnterKey: ComposerKeyAction.isReturnOrEnterKey(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            ),
            modifiers: ComposerKeyModifiers(nsEventFlags: event.modifierFlags),
            hasMarkedText: hasMarkedText(),
            behavior: sendKeyBehavior,
            useCommandModifier: true
        )
        switch action {
        case .send:
            if !event.isARepeat {
                onSend?()
            }
        case .insertNewline:
            insertNewlineIgnoringFieldEditor(nil)
        case .passThrough:
            super.keyDown(with: event)
        }
    }
}

private struct MacComposerTextView: NSViewRepresentable {
    @Binding var text: String
    let contextID: String
    let sendKeyBehavior: SendKeyBehavior
    let maxLines: Int
    let fontSize: CGFloat
    let onTextChanged: ((String) -> Void)?
    let onSend: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(
            size: NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)

        let textView = AlkemioComposerNSTextView(frame: .zero, textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.textColor = .labelColor
        textView.insertionPointColor = .controlAccentColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.sendKeyBehavior = sendKeyBehavior
        textView.onSend = onSend
        textView.string = text

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? AlkemioComposerNSTextView else {
            return
        }
        textView.sendKeyBehavior = sendKeyBehavior
        textView.onSend = onSend
        let desiredFont = NSFont.systemFont(ofSize: fontSize)
        if textView.font != desiredFont {
            textView.font = desiredFont
        }
        let contextChanged = contextID != context.coordinator.lastContextID
        if contextChanged || text != context.coordinator.lastSyncedText {
            if textView.hasMarkedText() {
                textView.inputContext?.discardMarkedText()
                textView.unmarkText()
            }
            if contextChanged {
                context.coordinator.undoManager.removeAllActions()
            }
            if textView.string != text {
                textView.string = text
            }
            let endPos = (text as NSString).length
            textView.setSelectedRange(NSRange(location: endPos, length: 0))
            context.coordinator.lastSyncedText = text
            context.coordinator.lastContextID = contextID
            scrollView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView scrollView: NSScrollView,
        context: Context
    ) -> CGSize? {
        guard let textView = scrollView.documentView as? NSTextView,
              let textContainer = textView.textContainer,
              let layoutManager = textView.layoutManager
        else {
            return nil
        }
        let fallbackWidth = scrollView.bounds.width > 40 ? scrollView.bounds.width : 240
        let targetWidth = max(proposal.width ?? fallbackWidth, 40)
        if abs(textContainer.containerSize.width - targetWidth) > 0.5 {
            textContainer.containerSize = NSSize(
                width: targetWidth,
                height: CGFloat.greatestFiniteMagnitude
            )
        }
        layoutManager.ensureLayout(for: textContainer)
        let usedRect = layoutManager.usedRect(for: textContainer)
        let extraRect = layoutManager.extraLineFragmentRect
        let contentHeight = max(usedRect.height, extraRect.maxY)
            + textView.textContainerInset.height * 2
        let font = textView.font ?? NSFont.systemFont(ofSize: fontSize)
        let lineHeight = max(
            layoutManager.defaultLineHeight(for: font),
            ceil(font.ascender - font.descender + font.leading)
        )
        let minHeight = ceil(lineHeight + textView.textContainerInset.height * 2)
        let maxHeight = ceil(lineHeight * CGFloat(maxLines) + textView.textContainerInset.height * 2)
        let clampedHeight = min(max(ceil(contentHeight), minHeight), maxHeight)
        return CGSize(width: targetWidth, height: clampedHeight)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacComposerTextView
        var lastSyncedText: String
        var lastContextID: String
        /// Per-composer undo manager so resetting undo history when switching threads never
        /// wipes the main chat composer's window undo stack (and vice versa).
        let undoManager = UndoManager()

        init(parent: MacComposerTextView) {
            self.parent = parent
            self.lastSyncedText = parent.text
            self.lastContextID = parent.contextID
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let newValue = textView.string
            lastSyncedText = newValue
            parent.text = newValue
            parent.onTextChanged?(newValue)
            textView.enclosingScrollView?.invalidateIntrinsicContentSize()
        }
    }
}
#endif
