import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Semantic keyboard modifiers relevant to composer Return/Enter and formatting shortcuts.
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

/// Pure, unit-testable keyboard navigation actions for active inline autocomplete popups
/// (`@mention` / `:emoji:`): `↑`/`↓` move selection, `Tab`/`Return`/`Enter` accept, `Esc` dismiss.
public enum ComposerAutocompleteKeyAction: Equatable, Sendable {
    case moveUp
    case moveDown
    case accept
    case dismiss
    case none

    public static func resolve(
        keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        modifiers: ComposerKeyModifiers,
        hasMarkedText: Bool
    ) -> ComposerAutocompleteKeyAction {
        guard !hasMarkedText, modifiers.isEmpty else {
            return .none
        }
        // macOS virtual key codes: 126 = Up, 125 = Down, 48 = Tab, 53 = Escape, 36/76 = Return/Enter
        switch keyCode {
        case 126:
            return .moveUp
        case 125:
            return .moveDown
        case 48:
            return .accept
        case 53:
            return .dismiss
        default:
            if ComposerKeyAction.isReturnOrEnterKey(
                keyCode: keyCode,
                charactersIgnoringModifiers: charactersIgnoringModifiers
            ) {
                return .accept
            }
            return .none
        }
    }
}

/// Pure, unit-testable Telegram composer navigation/cancel shortcuts (`↑` in empty composer, `Esc`).
public enum ComposerShortcutAction: Equatable, Sendable {
    case editLastMessage
    case cancelMode
    case none

    public static func resolve(
        keyCode: UInt16,
        modifiers: ComposerKeyModifiers,
        hasMarkedText: Bool,
        isTextEmpty: Bool
    ) -> ComposerShortcutAction {
        guard !hasMarkedText, modifiers.isEmpty else {
            return .none
        }
        // macOS virtual key codes: 126 = kVK_UpArrow, 53 = kVK_Escape
        if keyCode == 126 && isTextEmpty {
            return .editLastMessage
        }
        if keyCode == 53 {
            return .cancelMode
        }
        return .none
    }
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

/// Telegram-style text formatting transformations exposed in the composer right-click
/// **Transformations** submenu and keyboard shortcuts.
public enum ComposerTextTransform: Equatable, Sendable {
    case bold
    case italic
    case underline
    case strikethrough
    case monospace
    case codeBlock
    case quote
    case spoiler
    case link(url: String)
    case clearFormatting
}

public struct ComposerTransformResult: Equatable, Sendable {
    public let replacement: String
    public let relativeSelection: NSRange
}

/// Pure, unit-testable Markdown transformation engine shared by right-click Transformations
/// and formatting shortcuts (`⌘B`, `⌘I`, `⌘U`, `⌘⇧X`, `⌘⇧M`, `⌘⌥C`, `⌘⇧Q`, `⌘⇧P`, `⌘⇧K`, `⌘\`).
public enum ComposerFormatting {
    /// Computes the replacement text and new relative selection range for a selected slice.
    public static func transform(
        selectedText: String,
        transform: ComposerTextTransform
    ) -> ComposerTransformResult {
        switch transform {
        case .bold:
            return wrap(selectedText, prefix: "**", suffix: "**")
        case .italic:
            return wrap(selectedText, prefix: "*", suffix: "*")
        case .underline:
            return wrap(selectedText, prefix: "<u>", suffix: "</u>")
        case .strikethrough:
            return wrap(selectedText, prefix: "~~", suffix: "~~")
        case .monospace:
            return wrap(selectedText, prefix: "`", suffix: "`")
        case .spoiler:
            return wrap(selectedText, prefix: "||", suffix: "||")
        case .codeBlock:
            if selectedText.isEmpty {
                let rep = "```\n\n```"
                return ComposerTransformResult(
                    replacement: rep,
                    relativeSelection: NSRange(location: 4, length: 0)
                )
            }
            let rep = "```\n\(selectedText)\n```"
            return ComposerTransformResult(
                replacement: rep,
                relativeSelection: NSRange(location: 4, length: (selectedText as NSString).length)
            )
        case .quote:
            if selectedText.isEmpty {
                return ComposerTransformResult(
                    replacement: "> ",
                    relativeSelection: NSRange(location: 2, length: 0)
                )
            }
            let lines = selectedText.components(separatedBy: "\n")
            let allQuoted = lines.allSatisfy { $0.hasPrefix("> ") || $0 == ">" }
            let transformed = lines.map { line -> String in
                if allQuoted {
                    if line.hasPrefix("> ") { return String(line.dropFirst(2)) }
                    if line == ">" { return "" }
                    return line
                }
                return line.isEmpty ? ">" : "> \(line)"
            }.joined(separator: "\n")
            return ComposerTransformResult(
                replacement: transformed,
                relativeSelection: NSRange(location: 0, length: (transformed as NSString).length)
            )
        case .link(let rawURL):
            let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = selectedText.isEmpty ? url : selectedText
            let rep = "[\(label)](\(url))"
            return ComposerTransformResult(
                replacement: rep,
                relativeSelection: NSRange(location: (rep as NSString).length, length: 0)
            )
        case .clearFormatting:
            let cleaned = stripMarkdownFormatting(selectedText)
            return ComposerTransformResult(
                replacement: cleaned,
                relativeSelection: NSRange(location: 0, length: (cleaned as NSString).length)
            )
        }
    }

    /// Maps macOS keyboard shortcuts when the composer has focus.
    /// Deliberately avoids `⌘K` (reserved for Quick Switcher) by using `⌘⇧K` for Add Link.
    public static func shortcutTransform(
        charactersIgnoringModifiers: String?,
        modifiers: ComposerKeyModifiers
    ) -> ComposerTextTransform? {
        guard let ch = charactersIgnoringModifiers?.lowercased() else { return nil }
        switch (ch, modifiers) {
        case ("b", .command): return .bold
        case ("i", .command): return .italic
        case ("u", .command): return .underline
        case ("x", [.command, .shift]): return .strikethrough
        case ("m", [.command, .shift]): return .monospace
        case ("c", [.command, .option]): return .codeBlock
        case ("q", [.command, .shift]): return .quote
        case ("p", [.command, .shift]): return .spoiler
        case ("\\", .command): return .clearFormatting
        default: return nil
        }
    }

    public static func isAddLinkShortcut(
        charactersIgnoringModifiers: String?,
        modifiers: ComposerKeyModifiers
    ) -> Bool {
        charactersIgnoringModifiers?.lowercased() == "k" && modifiers == [.command, .shift]
    }

    private static func wrap(
        _ text: String,
        prefix: String,
        suffix: String
    ) -> ComposerTransformResult {
        if !text.isEmpty && text.hasPrefix(prefix) && text.hasSuffix(suffix)
            && text.count >= prefix.count + suffix.count
        {
            let unwrapped = String(text.dropFirst(prefix.count).dropLast(suffix.count))
            return ComposerTransformResult(
                replacement: unwrapped,
                relativeSelection: NSRange(location: 0, length: (unwrapped as NSString).length)
            )
        }
        let wrapped = "\(prefix)\(text)\(suffix)"
        let prefixLen = (prefix as NSString).length
        let innerLen = (text as NSString).length
        return ComposerTransformResult(
            replacement: wrapped,
            relativeSelection: NSRange(location: prefixLen, length: innerLen)
        )
    }

    private static func stripMarkdownFormatting(_ text: String) -> String {
        var result = text
        // Unwrap fenced code block if entire selection is fenced
        let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") && trimmed.hasSuffix("```") && trimmed.count >= 6 {
            let lines = trimmed.components(separatedBy: "\n")
            if lines.count >= 2 {
                result = lines.dropFirst().dropLast().joined(separator: "\n")
            }
        }
        // Strip blockquote prefixes line-by-line
        result = result
            .components(separatedBy: "\n")
            .map { line in
                if line.hasPrefix("> ") { return String(line.dropFirst(2)) }
                if line == ">" { return "" }
                return line
            }
            .joined(separator: "\n")
        // Strip common inline wrappers (`**`, `~~`, `||`, `<u>`, `` ` ``, `*`, `[label](url)`)
        let patterns: [(String, String)] = [
            (#"\[([^\]]+)\]\((https?://[^)\s]+|mailto:[^)\s]+)\)"#, "$1"),
            (#"<u>(.*?)</u>"#, "$1"),
            (#"\*\*(.+?)\*\*"#, "$1"),
            (#"~~(.+?)~~"#, "$1"),
            (#"\|\|(.+?)\|\|"#, "$1"),
            (#"`([^`]+)`"#, "$1"),
            (#"\*([^*\n]+)\*"#, "$1"),
        ]
        for (pattern, template) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) {
                let nsRange = NSRange(location: 0, length: (result as NSString).length)
                result = regex.stringByReplacingMatches(in: result, range: nsRange, withTemplate: template)
            }
        }
        return result
    }
}

/// Token triggering insertion of a string (e.g., picked emoji) at the composer's current caret,
/// bound to `contextID` and `draftRevision` so remounting, sending, or editing can never replay
/// a stale token onto a newer draft.
public struct ComposerInsertionRequest: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let contextID: String
    public let draftRevision: UInt64

    public init(
        id: UUID = UUID(),
        text: String,
        contextID: String = "",
        draftRevision: UInt64 = 0
    ) {
        self.id = id
        self.text = text
        self.contextID = contextID
        self.draftRevision = draftRevision
    }
}

/// A clipboard attachment produced by `ComposerTextInput` with explicit temporary-file ownership
/// so cleanup NEVER relies on path substring heuristics (which could delete user files).
public struct PastedAttachment: Equatable, Sendable {
    public let url: URL
    public let isTemporary: Bool

    public init(url: URL, isTemporary: Bool) {
        self.url = url
        self.isTemporary = isTemporary
    }
}

/// Multiline chat/thread message composer supporting `Shift+Enter` newlines,
/// configurable `Enter` vs `⌘+Enter` sending, Telegram-style right-click **Transformations**,
/// formatting shortcuts, clipboard image/file paste, caret emoji insertion, and IME safety.
public struct ComposerTextInput: View {
    let placeholder: String
    @Binding var text: String
    let contextID: String
    let sendKeyBehavior: SendKeyBehavior
    let maxLines: Int
    let fontSize: CGFloat
    let insertionRequest: ComposerInsertionRequest?
    let onConsumeInsertion: ((UUID) -> Void)?
    let isInsertionStillValid: ((ComposerInsertionRequest, String) -> Bool)?
    let onTextChanged: ((String) -> Void)?
    let onTextEdited: ((String, TextEditRange?) -> Void)?
    let onPasteAttachments: (([PastedAttachment]) -> Void)?
    let onAutocompleteKey: ((ComposerAutocompleteKeyAction) -> Bool)?
    let onUpArrowInEmptyComposer: (() -> Bool)?
    let onEscape: (() -> Bool)?
    let onSend: () -> Void
    #if os(macOS)
    @State private var measuredHeight: CGFloat
    @Environment(\.alkemioSurfaceVisible) private var isSurfaceVisible
    #endif

    public init(
        placeholder: String,
        text: Binding<String>,
        contextID: String = "",
        sendKeyBehavior: SendKeyBehavior,
        maxLines: Int = 6,
        fontSize: CGFloat = 14,
        insertionRequest: ComposerInsertionRequest? = nil,
        onConsumeInsertion: ((UUID) -> Void)? = nil,
        isInsertionStillValid: ((ComposerInsertionRequest, String) -> Bool)? = nil,
        onTextChanged: ((String) -> Void)? = nil,
        onTextEdited: ((String, TextEditRange?) -> Void)? = nil,
        onPasteAttachments: (([PastedAttachment]) -> Void)? = nil,
        onAutocompleteKey: ((ComposerAutocompleteKeyAction) -> Bool)? = nil,
        onUpArrowInEmptyComposer: (() -> Bool)? = nil,
        onEscape: (() -> Bool)? = nil,
        onSend: @escaping () -> Void
    ) {
        self.placeholder = placeholder
        self._text = text
        self.contextID = contextID
        self.sendKeyBehavior = sendKeyBehavior
        self.maxLines = max(1, maxLines)
        self.fontSize = fontSize
        self.insertionRequest = insertionRequest
        self.onConsumeInsertion = onConsumeInsertion
        self.isInsertionStillValid = isInsertionStillValid
        self.onTextChanged = onTextChanged
        self.onTextEdited = onTextEdited
        self.onPasteAttachments = onPasteAttachments
        self.onAutocompleteKey = onAutocompleteKey
        self.onUpArrowInEmptyComposer = onUpArrowInEmptyComposer
        self.onEscape = onEscape
        self.onSend = onSend
        #if os(macOS)
        self._measuredHeight = State(initialValue: ceil(fontSize * 1.3 + 4))
        #endif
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
                measuredHeight: $measuredHeight,
                contextID: contextID,
                isSurfaceVisible: isSurfaceVisible,
                sendKeyBehavior: sendKeyBehavior,
                maxLines: maxLines,
                fontSize: fontSize,
                insertionRequest: insertionRequest,
                onConsumeInsertion: onConsumeInsertion,
                isInsertionStillValid: isInsertionStillValid,
                onTextChanged: onTextChanged,
                onTextEdited: onTextEdited,
                onPasteAttachments: onPasteAttachments,
                onAutocompleteKey: onAutocompleteKey,
                onUpArrowInEmptyComposer: onUpArrowInEmptyComposer,
                onEscape: onEscape,
                onSend: onSend
            )
            .frame(maxWidth: .infinity, minHeight: measuredHeight, maxHeight: measuredHeight, alignment: .leading)
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #elseif canImport(UIKit)
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: fontSize))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .padding(.top, 4)
                    .allowsHitTesting(false)
            }
            IOSComposerTextView(
                text: $text,
                contextID: contextID,
                maxLines: maxLines,
                fontSize: fontSize,
                insertionRequest: insertionRequest,
                onConsumeInsertion: onConsumeInsertion,
                isInsertionStillValid: isInsertionStillValid,
                onTextChanged: onTextChanged,
                onTextEdited: onTextEdited,
                onAutocompleteKey: onAutocompleteKey
            )
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        TextField(
            placeholder,
            text: Binding(
                get: { text },
                set: { newValue in
                    if let onTextEdited {
                        onTextEdited(newValue, nil)
                    } else {
                        text = newValue
                        onTextChanged?(newValue)
                    }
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
    var onPasteAttachments: (([PastedAttachment]) -> Void)?
    var onAutocompleteKey: ((ComposerAutocompleteKeyAction) -> Bool)?
    var onUpArrowInEmptyComposer: (() -> Bool)?
    var onEscape: (() -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Only handle composer shortcuts when THIS composer actually has focus.
        guard window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }
        let modifiers = ComposerKeyModifiers(nsEventFlags: event.modifierFlags)
        let acAction = ComposerAutocompleteKeyAction.resolve(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers,
            hasMarkedText: hasMarkedText()
        )
        if acAction != .none,
           (acAction == .moveUp || acAction == .moveDown || !event.isARepeat),
           onAutocompleteKey?(acAction) == true
        {
            return true
        }
        let action = ComposerKeyAction.resolve(
            isReturnOrEnterKey: ComposerKeyAction.isReturnOrEnterKey(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            ),
            modifiers: modifiers,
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
        if !hasMarkedText() {
            if ComposerFormatting.isAddLinkShortcut(
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifiers: modifiers
            ) {
                if !event.isARepeat {
                    promptAndInsertLink()
                }
                return true
            }
            if let transform = ComposerFormatting.shortcutTransform(
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifiers: modifiers
            ) {
                if !event.isARepeat {
                    applyTransform(transform)
                }
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = ComposerKeyModifiers(nsEventFlags: event.modifierFlags)
        let acAction = ComposerAutocompleteKeyAction.resolve(
            keyCode: event.keyCode,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            modifiers: modifiers,
            hasMarkedText: hasMarkedText()
        )
        if acAction != .none,
           (acAction == .moveUp || acAction == .moveDown || !event.isARepeat),
           onAutocompleteKey?(acAction) == true
        {
            return
        }
        let shortcut = ComposerShortcutAction.resolve(
            keyCode: event.keyCode,
            modifiers: modifiers,
            hasMarkedText: hasMarkedText(),
            isTextEmpty: string.isEmpty
        )
        switch shortcut {
        case .editLastMessage:
            if !event.isARepeat, onUpArrowInEmptyComposer?() == true {
                return
            }
        case .cancelMode:
            if !event.isARepeat, onEscape?() == true {
                return
            }
        case .none:
            break
        }

        let action = ComposerKeyAction.resolve(
            isReturnOrEnterKey: ComposerKeyAction.isReturnOrEnterKey(
                keyCode: event.keyCode,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            ),
            modifiers: modifiers,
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

    override func cancelOperation(_ sender: Any?) {
        if !hasMarkedText(), onEscape?() == true {
            return
        }
        super.cancelOperation(sender)
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.readablePasteboardTypes
        for extra: NSPasteboard.PasteboardType in [.png, .tiff, .fileURL] where !types.contains(extra) {
            types.append(extra)
        }
        return types
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.paste(_:)) {
            if isEditable && onPasteAttachments != nil {
                let pb = NSPasteboard.general
                if pb.availableType(from: [.png, .tiff, .fileURL, .string]) != nil {
                    return true
                }
            }
        }
        return super.validateUserInterfaceItem(item)
    }

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let onPasteAttachments, let pasted = extractClipboardAttachments(from: pasteboard), !pasted.isEmpty {
            onPasteAttachments(pasted)
            return
        }
        // Always paste plain text so rich HTML/RTF styling from browsers never pollutes composer fonts.
        pasteAsPlainText(sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        let transformMenu = buildTelegramTransformationsMenu()

        // Replace macOS's minimal default "Transformations" submenu (Upper/Lower/Capitalize)
        // with Telegram's full Transformations submenu (keeping case transforms at the bottom).
        if let existingIdx = baseMenu.items.firstIndex(where: {
            $0.title == "Transformations"
                || $0.submenu?.items.contains(where: { $0.action == #selector(NSResponder.uppercaseWord(_:)) }) == true
        }) {
            baseMenu.items[existingIdx].title = "Transformations"
            baseMenu.items[existingIdx].submenu = transformMenu
        } else {
            let item = NSMenuItem(title: "Transformations", action: nil, keyEquivalent: "")
            item.submenu = transformMenu
            baseMenu.insertItem(item, at: 0)
            baseMenu.insertItem(.separator(), at: 1)
        }
        return baseMenu
    }

    private func buildTelegramTransformationsMenu() -> NSMenu {
        let sub = NSMenu(title: "Transformations")
        sub.autoenablesItems = false

        func addFormatItem(
            _ title: String,
            action: Selector,
            key: String,
            modifiers: NSEvent.ModifierFlags
        ) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.isEnabled = isEditable
            sub.addItem(item)
        }

        addFormatItem("Bold", action: #selector(menuBold(_:)), key: "b", modifiers: [.command])
        addFormatItem("Italic", action: #selector(menuItalic(_:)), key: "i", modifiers: [.command])
        addFormatItem("Underline", action: #selector(menuUnderline(_:)), key: "u", modifiers: [.command])
        addFormatItem("Strikethrough", action: #selector(menuStrikethrough(_:)), key: "x", modifiers: [.command, .shift])
        sub.addItem(.separator())
        addFormatItem("Monospace", action: #selector(menuMonospace(_:)), key: "m", modifiers: [.command, .shift])
        addFormatItem("Code Block", action: #selector(menuCodeBlock(_:)), key: "c", modifiers: [.command, .option])
        addFormatItem("Quote", action: #selector(menuQuote(_:)), key: "q", modifiers: [.command, .shift])
        addFormatItem("Spoiler", action: #selector(menuSpoiler(_:)), key: "p", modifiers: [.command, .shift])
        sub.addItem(.separator())
        addFormatItem("Add Link…", action: #selector(menuAddLink(_:)), key: "k", modifiers: [.command, .shift])
        addFormatItem("Clear Formatting", action: #selector(menuClearFormatting(_:)), key: "\\", modifiers: [.command])
        sub.addItem(.separator())

        let upper = NSMenuItem(title: "Make Upper Case", action: #selector(NSResponder.uppercaseWord(_:)), keyEquivalent: "")
        upper.isEnabled = isEditable && selectedRange().length > 0
        sub.addItem(upper)
        let lower = NSMenuItem(title: "Make Lower Case", action: #selector(NSResponder.lowercaseWord(_:)), keyEquivalent: "")
        lower.isEnabled = isEditable && selectedRange().length > 0
        sub.addItem(lower)
        let cap = NSMenuItem(title: "Capitalize", action: #selector(NSResponder.capitalizeWord(_:)), keyEquivalent: "")
        cap.isEnabled = isEditable && selectedRange().length > 0
        sub.addItem(cap)

        return sub
    }

    @objc private func menuBold(_ sender: Any?) { applyTransform(.bold) }
    @objc private func menuItalic(_ sender: Any?) { applyTransform(.italic) }
    @objc private func menuUnderline(_ sender: Any?) { applyTransform(.underline) }
    @objc private func menuStrikethrough(_ sender: Any?) { applyTransform(.strikethrough) }
    @objc private func menuMonospace(_ sender: Any?) { applyTransform(.monospace) }
    @objc private func menuCodeBlock(_ sender: Any?) { applyTransform(.codeBlock) }
    @objc private func menuQuote(_ sender: Any?) { applyTransform(.quote) }
    @objc private func menuSpoiler(_ sender: Any?) { applyTransform(.spoiler) }
    @objc private func menuAddLink(_ sender: Any?) { promptAndInsertLink() }
    @objc private func menuClearFormatting(_ sender: Any?) { applyTransform(.clearFormatting) }

    func applyTransform(_ transform: ComposerTextTransform) {
        guard isEditable else { return }
        let range = selectedRange()
        let nsText = string as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= nsText.length else { return }
        let selected = nsText.substring(with: range)
        let result = ComposerFormatting.transform(selectedText: selected, transform: transform)
        if shouldChangeText(in: range, replacementString: result.replacement) {
            textStorage?.replaceCharacters(in: range, with: result.replacement)
            didChangeText()
            let newRange = NSRange(
                location: range.location + result.relativeSelection.location,
                length: result.relativeSelection.length
            )
            setSelectedRange(newRange)
        }
    }

    func insertTextAtCaret(_ insertion: String) {
        guard isEditable else { return }
        let range = selectedRange()
        let nsLen = (string as NSString).length
        let safeRange: NSRange = (range.location != NSNotFound && NSMaxRange(range) <= nsLen)
            ? range
            : NSRange(location: nsLen, length: 0)
        if shouldChangeText(in: safeRange, replacementString: insertion) {
            textStorage?.replaceCharacters(in: safeRange, with: insertion)
            didChangeText()
            let caret = safeRange.location + (insertion as NSString).length
            setSelectedRange(NSRange(location: caret, length: 0))
        }
    }

    private func promptAndInsertLink() {
        let alert = NSAlert()
        alert.messageText = "Add Link"
        alert.informativeText = "Enter the destination URL (https:// or mailto:)."
        alert.addButton(withTitle: "Add Link")
        alert.addButton(withTitle: "Cancel")

        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        input.placeholderString = "https://alkem.io"
        // Pre-fill if clipboard already holds an http(s) URL.
        if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           clip.hasPrefix("https://") || clip.hasPrefix("http://")
        {
            input.stringValue = clip
        }
        alert.accessoryView = input
        alert.window.initialFirstResponder = input

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let url = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        let normalized = (url.hasPrefix("https://") || url.hasPrefix("http://") || url.hasPrefix("mailto:"))
            ? url
            : "https://\(url)"
        applyTransform(.link(url: normalized))
    }

    /// Extracts pasted file URLs or clipboard images (PNG/TIFF/NSImage) with explicit temporary-file
    /// ownership ready for staging/upload. Returns `nil` for plain text clipboards.
    private func extractClipboardAttachments(from pasteboard: NSPasteboard) -> [PastedAttachment]? {
        // 1. Check copied Finder files first (excluding directories).
        //    Finder files are ALWAYS owned by the user (`isTemporary: false`) regardless of path!
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            let fileURLs = urls.filter { url in
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
            }
            if !fileURLs.isEmpty {
                return fileURLs.map { PastedAttachment(url: $0, isTemporary: false) }
            }
        }

        // 2. Check raw PNG/TIFF image data (screenshots, Preview, browser "Copy Image").
        //    Skip only if clipboard carries rich-text documents (`.rtf`/`.rtfd`) alongside text,
        //    so browser "Copy Image" (which often includes a fallback URL string or `<img ...>` HTML)
        //    still pastes the image cleanly while rich-text copies paste plain text.
        let types = pasteboard.types ?? []
        let isRichTextDocument = types.contains(.rtf) || types.contains(.rtfd)
        if !isRichTextDocument {
            if let pngData = pasteboard.data(forType: .png),
               let tempURL = writeClipboardPNG(pngData)
            {
                return [PastedAttachment(url: tempURL, isTemporary: true)]
            }
            if let tiffData = pasteboard.data(forType: .tiff),
               let rep = NSBitmapImageRep(data: tiffData),
               let pngData = rep.representation(using: .png, properties: [:]),
               let tempURL = writeClipboardPNG(pngData)
            {
                return [PastedAttachment(url: tempURL, isTemporary: true)]
            }
        }
        return nil
    }

    private func writeClipboardPNG(_ pngData: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-clipboard", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let fileURL = dir.appendingPathComponent("image-\(stamp)-\(UUID().uuidString.prefix(6)).png")
        do {
            try pngData.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }
}

@MainActor
private final class AlkemioComposerScrollView: NSScrollView {
    var maxLines: Int = 6
    var fontSize: CGFloat = 14
    var onMeasuredHeightChanged: ((CGFloat) -> Void)?
    private var lastReportedHeight: CGFloat = 0

    override func layout() {
        super.layout()
        syncDocumentWidthAndHeight()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDocumentWidthAndHeight()
    }

    func syncDocumentWidthAndHeight() {
        guard let textView = documentView as? NSTextView,
              let textContainer = textView.textContainer,
              let layoutManager = textView.layoutManager
        else { return }

        let width = contentSize.width > 40 ? contentSize.width : (bounds.width > 40 ? bounds.width : 240)
        if abs(textView.frame.size.width - width) > 0.5 {
            textView.frame.size.width = width
        }
        if abs(textContainer.containerSize.width - width) > 0.5 {
            textContainer.containerSize = NSSize(
                width: width,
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

        if abs(clampedHeight - lastReportedHeight) > 0.5 {
            lastReportedHeight = clampedHeight
            let callback = onMeasuredHeightChanged
            DispatchQueue.main.async {
                callback?(clampedHeight)
            }
        }
    }
}

private struct MacComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let contextID: String
    let isSurfaceVisible: Bool
    let sendKeyBehavior: SendKeyBehavior
    let maxLines: Int
    let fontSize: CGFloat
    let insertionRequest: ComposerInsertionRequest?
    let onConsumeInsertion: ((UUID) -> Void)?
    let isInsertionStillValid: ((ComposerInsertionRequest, String) -> Bool)?
    let onTextChanged: ((String) -> Void)?
    let onTextEdited: ((String, TextEditRange?) -> Void)?
    let onPasteAttachments: (([PastedAttachment]) -> Void)?
    let onAutocompleteKey: ((ComposerAutocompleteKeyAction) -> Bool)?
    let onUpArrowInEmptyComposer: (() -> Bool)?
    let onEscape: (() -> Bool)?
    let onSend: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> AlkemioComposerScrollView {
        let scrollView = AlkemioComposerScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.clipsToBounds = true
        scrollView.contentView.clipsToBounds = true
        scrollView.maxLines = maxLines
        scrollView.fontSize = fontSize
        scrollView.onMeasuredHeightChanged = { [weak coordinator = context.coordinator] newHeight in
            coordinator?.updateMeasuredHeight(newHeight)
        }

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(
            size: NSSize(width: 240, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0
        layoutManager.addTextContainer(textContainer)

        let textView = AlkemioComposerNSTextView(
            frame: NSRect(x: 0, y: 0, width: 240, height: 24),
            textContainer: textContainer
        )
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
        textView.isContinuousSpellCheckingEnabled = true
        textView.isGrammarCheckingEnabled = true
        textView.isAutomaticSpellingCorrectionEnabled = false
        if #available(macOS 15.0, *) {
            // Keep Writing Tools available (Edit menu & right-click -> Writing Tools) while
            // avoiding macOS 27.2's inline CampoLightweightUI floating overlay glitch.
            textView.writingToolsBehavior = .limited
        }
        textView.sendKeyBehavior = sendKeyBehavior
        textView.onSend = onSend
        textView.onPasteAttachments = onPasteAttachments
        textView.onAutocompleteKey = onAutocompleteKey
        textView.onUpArrowInEmptyComposer = onUpArrowInEmptyComposer
        textView.onEscape = onEscape
        textView.string = text

        scrollView.documentView = textView
        scrollView.isHidden = !isSurfaceVisible
        scrollView.syncDocumentWidthAndHeight()
        return scrollView
    }

    func updateNSView(_ scrollView: AlkemioComposerScrollView, context: Context) {
        context.coordinator.parent = self
        scrollView.isHidden = !isSurfaceVisible
        guard let textView = scrollView.documentView as? AlkemioComposerNSTextView else {
            return
        }
        if !isSurfaceVisible,
           let window = scrollView.window,
           let firstResponder = window.firstResponder as? NSView,
           firstResponder.isDescendant(of: scrollView)
        {
            window.makeFirstResponder(nil)
        }
        scrollView.maxLines = maxLines
        scrollView.fontSize = fontSize
        scrollView.onMeasuredHeightChanged = { [weak coordinator = context.coordinator] newHeight in
            coordinator?.updateMeasuredHeight(newHeight)
        }
        textView.sendKeyBehavior = sendKeyBehavior
        textView.onSend = onSend
        textView.onPasteAttachments = onPasteAttachments
        textView.onAutocompleteKey = onAutocompleteKey
        textView.onUpArrowInEmptyComposer = onUpArrowInEmptyComposer
        textView.onEscape = onEscape
        let desiredFont = NSFont.systemFont(ofSize: fontSize)
        if textView.font != desiredFont {
            textView.font = desiredFont
        }
        let contextChanged = contextID != context.coordinator.lastContextID
        if contextChanged {
            context.coordinator.pendingInsertionTask?.cancel()
            context.coordinator.pendingInsertionTask = nil
        }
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
        }
        if let req = insertionRequest,
           req.id != context.coordinator.lastInsertionID,
           req.contextID.isEmpty || req.contextID == contextID
        {
            context.coordinator.lastInsertionID = req.id
            let expectedContextID = contextID
            let coordinator = context.coordinator
            coordinator.pendingInsertionTask?.cancel()
            coordinator.pendingInsertionTask = Task { @MainActor [weak textView] in
                defer { coordinator.pendingInsertionTask = nil }
                guard !Task.isCancelled,
                      !coordinator.isDismantled,
                      let textView,
                      coordinator.lastContextID == expectedContextID
                else { return }
                guard coordinator.parent.isInsertionStillValid?(req, textView.string) ?? true else {
                    coordinator.parent.onConsumeInsertion?(req.id)
                    return
                }
                textView.insertTextAtCaret(req.text)
                coordinator.parent.onConsumeInsertion?(req.id)
            }
        }
        scrollView.syncDocumentWidthAndHeight()
    }

    static func dismantleNSView(_ scrollView: AlkemioComposerScrollView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.pendingInsertionTask?.cancel()
        coordinator.pendingInsertionTask = nil
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacComposerTextView
        var lastSyncedText: String
        var lastContextID: String
        var lastInsertionID: UUID?
        var pendingInsertionTask: Task<Void, Never>?
        var isDismantled: Bool = false
        /// Exact character-offset edit captured in `shouldChangeTextIn` before `textDidChange`.
        var pendingEditRange: TextEditRange?
        /// Per-composer undo manager so resetting undo history when switching threads never
        /// wipes the main chat composer's window undo stack (and vice versa).
        let undoManager = UndoManager()

        init(parent: MacComposerTextView) {
            self.parent = parent
            self.lastSyncedText = parent.text
            self.lastContextID = parent.contextID
        }

        func updateMeasuredHeight(_ height: CGFloat) {
            if abs(parent.measuredHeight - height) > 0.5 {
                parent.measuredHeight = height
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            let current = textView.string
            if let range = Range(affectedCharRange, in: current) {
                let start = current.distance(from: current.startIndex, to: range.lowerBound)
                let end = current.distance(from: current.startIndex, to: range.upperBound)
                pendingEditRange = TextEditRange(
                    replacedRange: start..<end,
                    replacementLength: (replacementString ?? "").count
                )
            } else {
                pendingEditRange = nil
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            let newValue = textView.string
            let edit = pendingEditRange
            pendingEditRange = nil
            lastSyncedText = newValue
            if let onTextEdited = parent.onTextEdited {
                onTextEdited(newValue, edit)
            } else {
                parent.text = newValue
                parent.onTextChanged?(newValue)
            }
            (textView.enclosingScrollView as? AlkemioComposerScrollView)?.syncDocumentWidthAndHeight()
        }
    }
}
#elseif canImport(UIKit)
@MainActor
private final class AlkemioComposerUITextView: UITextView {
    var onAutocompleteKey: ((ComposerAutocompleteKeyAction) -> Bool)?
    var isPasting: Bool = false

    override func paste(_ sender: Any?) {
        isPasting = true
        defer { isPasting = false }
        super.paste(sender)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let endLocation = ((text ?? "") as NSString).length
        if markedTextRange == nil,
           selectedRange.length == 0,
           selectedRange.location == endLocation,
           let onAutocompleteKey
        {
            var handled = false
            for press in presses {
                guard let key = press.key else { continue }
                let relevantModifiers = key.modifierFlags.intersection([.shift, .control, .alternate, .command])
                guard relevantModifiers.isEmpty else { continue }
                let action: ComposerAutocompleteKeyAction
                switch key.keyCode {
                case .keyboardUpArrow:
                    action = .moveUp
                case .keyboardDownArrow:
                    action = .moveDown
                case .keyboardTab, .keyboardReturnOrEnter, .keypadEnter:
                    action = .accept
                case .keyboardEscape:
                    action = .dismiss
                default:
                    action = .none
                }
                if action != .none, onAutocompleteKey(action) {
                    handled = true
                }
            }
            if handled {
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }
}

private struct IOSComposerTextView: UIViewRepresentable {
    @Binding var text: String
    let contextID: String
    let maxLines: Int
    let fontSize: CGFloat
    let insertionRequest: ComposerInsertionRequest?
    let onConsumeInsertion: ((UUID) -> Void)?
    let isInsertionStillValid: ((ComposerInsertionRequest, String) -> Bool)?
    let onTextChanged: ((String) -> Void)?
    let onTextEdited: ((String, TextEditRange?) -> Void)?
    let onAutocompleteKey: ((ComposerAutocompleteKeyAction) -> Bool)?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = AlkemioComposerUITextView()
        textView.delegate = context.coordinator
        textView.onAutocompleteKey = onAutocompleteKey
        textView.backgroundColor = .clear
        textView.font = UIFont.systemFont(ofSize: fontSize)
        textView.textColor = .label
        textView.isScrollEnabled = false
        textView.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.text = text
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        if let customView = textView as? AlkemioComposerUITextView {
            customView.onAutocompleteKey = onAutocompleteKey
        }
        let desiredFont = UIFont.systemFont(ofSize: fontSize)
        if textView.font != desiredFont {
            textView.font = desiredFont
        }
        let contextChanged = contextID != context.coordinator.lastContextID
        if contextChanged {
            context.coordinator.pendingInsertionTask?.cancel()
            context.coordinator.pendingInsertionTask = nil
        }
        if contextChanged || text != context.coordinator.lastSyncedText {
            if textView.text != text {
                context.coordinator.isProgrammaticChange = true
                textView.text = text
                context.coordinator.isProgrammaticChange = false
            }
            context.coordinator.lastSyncedText = text
            context.coordinator.lastContextID = contextID
        }
        if let req = insertionRequest,
           req.id != context.coordinator.lastInsertionID,
           req.contextID.isEmpty || req.contextID == contextID
        {
            context.coordinator.lastInsertionID = req.id
            let expectedContextID = contextID
            let coordinator = context.coordinator
            coordinator.pendingInsertionTask?.cancel()
            coordinator.pendingInsertionTask = Task { @MainActor [weak textView] in
                defer { coordinator.pendingInsertionTask = nil }
                guard !Task.isCancelled,
                      !coordinator.isDismantled,
                      let textView,
                      coordinator.lastContextID == expectedContextID
                else { return }
                let current = textView.text ?? ""
                guard coordinator.parent.isInsertionStillValid?(req, current) ?? true else {
                    coordinator.parent.onConsumeInsertion?(req.id)
                    return
                }
                let targetRange = textView.selectedTextRange
                    ?? textView.textRange(from: textView.endOfDocument, to: textView.endOfDocument)
                let editRange: TextEditRange
                if let targetRange {
                    let startUtf16 = textView.offset(from: textView.beginningOfDocument, to: targetRange.start)
                    let endUtf16 = textView.offset(from: textView.beginningOfDocument, to: targetRange.end)
                    let nsRange = NSRange(location: startUtf16, length: max(0, endUtf16 - startUtf16))
                    if let swiftRange = Range(nsRange, in: current) {
                        let start = current.distance(from: current.startIndex, to: swiftRange.lowerBound)
                        let end = current.distance(from: current.startIndex, to: swiftRange.upperBound)
                        editRange = TextEditRange(replacedRange: start..<end, replacementLength: req.text.count)
                    } else {
                        let end = current.count
                        editRange = TextEditRange(replacedRange: end..<end, replacementLength: req.text.count)
                    }
                    coordinator.isProgrammaticChange = true
                    textView.replace(targetRange, withText: req.text)
                    coordinator.isProgrammaticChange = false
                } else {
                    let end = current.count
                    editRange = TextEditRange(replacedRange: end..<end, replacementLength: req.text.count)
                    coordinator.isProgrammaticChange = true
                    textView.text = current + req.text
                    coordinator.isProgrammaticChange = false
                }
                let updated = textView.text ?? ""
                coordinator.commitChange(newValue: updated, edit: editRange)
                coordinator.parent.onConsumeInsertion?(req.id)
                textView.invalidateIntrinsicContentSize()
            }
        }
        textView.invalidateIntrinsicContentSize()
    }

    static func dismantleUIView(_ textView: UITextView, coordinator: Coordinator) {
        coordinator.isDismantled = true
        coordinator.pendingInsertionTask?.cancel()
        coordinator.pendingInsertionTask = nil
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView textView: UITextView,
        context: Context
    ) -> CGSize? {
        let width = proposal.width ?? max(120, textView.bounds.width)
        let lineHeight = ceil(fontSize * 1.3)
        let minH = lineHeight + 8
        let maxH = lineHeight * CGFloat(maxLines) + 8
        let fitting = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let target = min(maxH, max(minH, ceil(fitting)))
        textView.isScrollEnabled = fitting > maxH
        return CGSize(width: width, height: target)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSComposerTextView
        var lastSyncedText: String
        var lastContextID: String
        var lastInsertionID: UUID?
        var pendingInsertionTask: Task<Void, Never>?
        var isDismantled: Bool = false
        var pendingEditRange: TextEditRange?
        var isProgrammaticChange: Bool = false

        init(parent: IOSComposerTextView) {
            self.parent = parent
            self.lastSyncedText = parent.text
            self.lastContextID = parent.contextID
        }

        func commitChange(newValue: String, edit: TextEditRange?) {
            lastSyncedText = newValue
            if let onTextEdited = parent.onTextEdited {
                onTextEdited(newValue, edit)
            } else {
                parent.text = newValue
                parent.onTextChanged?(newValue)
            }
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard !isProgrammaticChange else { return true }
            let current = textView.text ?? ""
            let isPasting = (textView as? AlkemioComposerUITextView)?.isPasting ?? false
            if !isPasting,
               textView.markedTextRange == nil,
               range.length == 0,
               range.location == (current as NSString).length,
               (text == "\n" || text == "\t"),
               parent.onAutocompleteKey?(.accept) == true
            {
                return false
            }
            if let swiftRange = Range(range, in: current) {
                let start = current.distance(from: current.startIndex, to: swiftRange.lowerBound)
                let end = current.distance(from: current.startIndex, to: swiftRange.upperBound)
                pendingEditRange = TextEditRange(
                    replacedRange: start..<end,
                    replacementLength: text.count
                )
            } else {
                pendingEditRange = nil
            }
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isProgrammaticChange else { return }
            let newValue = textView.text ?? ""
            let edit = pendingEditRange
            pendingEditRange = nil
            commitChange(newValue: newValue, edit: edit)
            textView.invalidateIntrinsicContentSize()
        }
    }
}
#endif

// MARK: - Surface Visibility Environment (keeps hidden macOS AppKit views inert)

private struct AlkemioSurfaceVisibleKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    public var alkemioSurfaceVisible: Bool {
        get { self[AlkemioSurfaceVisibleKey.self] }
        set { self[AlkemioSurfaceVisibleKey.self] = newValue }
    }
}

// MARK: - macOS SwiftUI TextEditor / TextField Spell & Grammar Checking Helper

extension View {
    /// Enables native macOS continuous spellchecking and grammar checking (red/blue underlines +
    /// right-click Spelling and Grammar menu, with automatic spelling correction disabled by default)
    /// on SwiftUI `TextEditor` / multiline `TextField` surfaces. No-op on iOS/iPadOS where `UITextView`
    /// already uses `.default` OS spellchecking.
    public func enableMacOSSpellAndGrammarChecking() -> some View {
        #if os(macOS)
        background(MacOSSpellCheckProbeView())
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct MacOSSpellCheckProbeView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { Self.configureNearbyTextViews(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { Self.configureNearbyTextViews(from: nsView) }
    }

    private static func configureNearbyTextViews(from anchor: NSView) {
        guard let container = anchor.superview else { return }
        applyRecursive(in: container)
    }

    private static func applyRecursive(in root: NSView) {
        if let tv = root as? NSTextView {
            guard !tv.isFieldEditor else { return }
            if !tv.isContinuousSpellCheckingEnabled {
                tv.isContinuousSpellCheckingEnabled = true
            }
            if !tv.isGrammarCheckingEnabled {
                tv.isGrammarCheckingEnabled = true
            }
            if tv.isAutomaticSpellingCorrectionEnabled {
                tv.isAutomaticSpellingCorrectionEnabled = false
            }
            return
        }
        for child in root.subviews {
            applyRecursive(in: child)
        }
    }
}
#endif
