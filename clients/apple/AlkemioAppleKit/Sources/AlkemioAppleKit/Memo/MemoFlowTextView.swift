import AlkemioFFI
import Foundation
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Converts a `MemoFlow` into a rich `NSAttributedString` using Alkemio Clarity typography,
/// preserving exact UTF-16 character offsets (`MemoParagraph.start..end`) so `NSTextView` and
/// `UITextView` selections map 1:1 to Rust `MemoPoint.offset`.
public enum MemoFlowRenderer {
    #if os(macOS)
    public typealias PlatformFont = NSFont
    public typealias PlatformColor = NSColor
    #else
    public typealias PlatformFont = UIFont
    public typealias PlatformColor = UIColor
    #endif

    /// Normalizes Rust's `MemoFlow.text` (which appends a trailing `\n` after every paragraph,
    /// including the last) to the displayed text in `NSTextView` / `UITextView` so plain caret
    /// moves never trigger spurious full textStorage rebuilds.
    public static func normalizedDisplayText(for flow: MemoFlow) -> String {
        if flow.text.hasSuffix("\n") {
            return String(flow.text.dropLast())
        }
        return flow.text
    }

    public static func attributedString(
        for flow: MemoFlow,
        findQuery: String = "",
        isDark: Bool = false
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseTextColor = resolvedColor(isDark ? (0.93, 0.94, 0.95, 1.0) : (0.10, 0.12, 0.14, 1.0))
        let secondaryColor = resolvedColor(isDark ? (0.68, 0.72, 0.76, 1.0) : (0.36, 0.40, 0.45, 1.0))
        let accentColor = resolvedColor(isDark ? (0.18, 0.77, 0.85, 1.0) : (0.04, 0.45, 0.52, 1.0))
        let codeBg = resolvedColor(isDark ? (0.16, 0.18, 0.21, 1.0) : (0.94, 0.95, 0.96, 1.0))
        let highlightBg = resolvedColor(isDark ? (0.45, 0.38, 0.12, 0.55) : (1.00, 0.93, 0.55, 0.65))
        let findBg = resolvedColor(isDark ? (0.18, 0.77, 0.85, 0.35) : (0.04, 0.45, 0.52, 0.22))

        if flow.paragraphs.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: bodyFont(size: 15, weight: .regular, italic: false, mono: false),
                .foregroundColor: baseTextColor,
            ]
            return NSAttributedString(string: normalizedDisplayText(for: flow), attributes: attrs)
        }

        for (index, paragraph) in flow.paragraphs.enumerated() {
            let pStyle = NSMutableParagraphStyle()
            let (fontSize, baseWeight, isCodeBlock) = paragraphMetrics(for: paragraph)
            pStyle.lineSpacing = isCodeBlock ? 3 : 4
            pStyle.paragraphSpacing = paragraph.kind == .heading ? 8 : 6
            if paragraph.quoteDepth > 0 || !paragraph.list.isEmpty {
                let indent = CGFloat(paragraph.quoteDepth) * 16 + CGFloat(paragraph.list.count) * 18
                pStyle.headIndent = indent
                pStyle.firstLineHeadIndent = indent
            }

            if !paragraph.runs.isEmpty {
                for run in paragraph.runs {
                    var isBold = (baseWeight == .bold || baseWeight == .semibold)
                    var isItalic = false
                    var isUnderline = false
                    var isStrike = false
                    var isInlineCode = isCodeBlock
                    var isHighlight = false
                    var linkHref: String?

                    for mark in run.marks {
                        switch mark.kind {
                        case .bold: isBold = true
                        case .italic: isItalic = true
                        case .underline: isUnderline = true
                        case .strike: isStrike = true
                        case .code: isInlineCode = true
                        case .highlight: isHighlight = true
                        case .link: linkHref = mark.href
                        }
                    }

                    let font = bodyFont(
                        size: isInlineCode ? max(12.5, fontSize - 1) : fontSize,
                        weight: isBold ? .bold : baseWeight,
                        italic: isItalic,
                        mono: isInlineCode
                    )
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: linkHref != nil ? accentColor : (paragraph.quoteDepth > 0 ? secondaryColor : baseTextColor),
                        .paragraphStyle: pStyle,
                    ]
                    if isUnderline || linkHref != nil {
                        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if isStrike {
                        attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                    }
                    if isInlineCode {
                        attrs[.backgroundColor] = codeBg
                    } else if isHighlight {
                        attrs[.backgroundColor] = highlightBg
                    }
                    if let href = linkHref, let url = URL(string: href) {
                        attrs[.link] = url
                    }
                    result.append(NSAttributedString(string: run.text, attributes: attrs))
                }
            }

            if index + 1 < flow.paragraphs.count {
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: bodyFont(size: fontSize, weight: baseWeight, italic: false, mono: isCodeBlock),
                    .foregroundColor: baseTextColor,
                    .paragraphStyle: pStyle,
                ]))
            }
        }

        // Apply Find-in-Memo highlight spans without mutating UTF-16 length.
        let needle = findQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            let nsText = result.string as NSString
            var searchRange = NSRange(location: 0, length: nsText.length)
            while searchRange.location < nsText.length {
                let found = nsText.range(
                    of: needle,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchRange
                )
                if found.location == NSNotFound { break }
                result.addAttribute(.backgroundColor, value: findBg, range: found)
                searchRange.location = found.location + max(1, found.length)
                searchRange.length = nsText.length - searchRange.location
            }
        }

        return result
    }

    private static func paragraphMetrics(for paragraph: MemoParagraph) -> (CGFloat, PlatformFont.Weight, Bool) {
        switch paragraph.kind {
        case .heading:
            switch paragraph.attributes.level ?? 1 {
            case 1: return (24, .bold, false)
            case 2: return (20, .bold, false)
            case 3: return (17, .semibold, false)
            default: return (15.5, .semibold, false)
            }
        case .codeBlock:
            return (13.5, .regular, true)
        default:
            return (15, .regular, false)
        }
    }

    private static func resolvedColor(_ rgba: (CGFloat, CGFloat, CGFloat, CGFloat)) -> PlatformColor {
        #if os(macOS)
        return NSColor(srgbRed: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3)
        #else
        return UIColor(red: rgba.0, green: rgba.1, blue: rgba.2, alpha: rgba.3)
        #endif
    }

    private static func bodyFont(
        size: CGFloat,
        weight: PlatformFont.Weight,
        italic: Bool,
        mono: Bool
    ) -> PlatformFont {
        if mono {
            return PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)
        }
        let base = PlatformFont.systemFont(ofSize: size, weight: weight)
        if !italic { return base }
        #if os(macOS)
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        #else
        if let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return base
        #endif
    }

    /// Parses `#RRGGBB` collaborator color strings into a SwiftUI `Color`, lifting dark colors
    /// in Dark Mode so remote carets & pills maintain >= 4.5:1 contrast on `#1C1E22`.
    public static func color(fromHex hex: String, isDark: Bool = false) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return ClarityTokens.Colors.accent
        }
        var r = Double((value >> 16) & 0xFF) / 255.0
        var g = Double((value >> 8) & 0xFF) / 255.0
        var b = Double(value & 0xFF) / 255.0
        if isDark {
            let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if luminance < 0.45 {
                let lift = 0.35
                r = min(1.0, r + (1.0 - r) * lift)
                g = min(1.0, g + (1.0 - g) * lift)
                b = min(1.0, b + (1.0 - b) * lift)
            }
        }
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    /// Computes the next UTF-16 caret location after a local text mutation so sequential typing
    /// (`"a"`, `"b"`, `"c"`) advances forward cleanly (`"abc"`, never reversed).
    public static func nextCaretOffset(start: UInt32, replacement: String) -> Int {
        Int(start) + (replacement as NSString).length
    }
}

/// Native Flow Mirror editor for a single `MemoFlow` segment (or table cell), backed by
/// `NSTextView` on macOS and `UITextView` on iOS/iPadOS.
public struct MemoFlowTextView: View {
    public let segmentIndex: UInt32
    public let cellIndex: UInt32?
    public let isLastSegment: Bool
    public let flow: MemoFlow
    public let revision: UInt64
    public let collaborators: [Collaborator]
    public let isEditable: Bool
    public let findQuery: String
    public let pendingScrollSelection: MemoSelection?
    public let onMutateText: (UInt32, UInt32, String) -> Void
    public let onSelectionChanged: (MemoSelection?) -> Void
    public let onSlashTriggered: () -> Void
    public let onClearPendingScroll: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat

    public init(
        segmentIndex: UInt32,
        cellIndex: UInt32? = nil,
        isLastSegment: Bool = true,
        flow: MemoFlow,
        revision: UInt64,
        collaborators: [Collaborator],
        isEditable: Bool,
        findQuery: String = "",
        pendingScrollSelection: MemoSelection? = nil,
        onMutateText: @escaping (UInt32, UInt32, String) -> Void,
        onSelectionChanged: @escaping (MemoSelection?) -> Void,
        onSlashTriggered: @escaping () -> Void = {},
        onClearPendingScroll: @escaping () -> Void = {}
    ) {
        self.segmentIndex = segmentIndex
        self.cellIndex = cellIndex
        self.isLastSegment = isLastSegment
        self.flow = flow
        self.revision = revision
        self.collaborators = collaborators
        self.isEditable = isEditable
        self.findQuery = findQuery
        self.pendingScrollSelection = pendingScrollSelection
        self.onMutateText = onMutateText
        self.onSelectionChanged = onSelectionChanged
        self.onSlashTriggered = onSlashTriggered
        self.onClearPendingScroll = onClearPendingScroll
        let initialMin: CGFloat = cellIndex != nil ? 34 : (isLastSegment ? 96 : 36)
        self._measuredHeight = State(initialValue: initialMin)
    }

    private var relevantCollaborators: [Collaborator] {
        collaborators.filter { c in
            guard let sel = c.selection else { return false }
            return sel.head.segment == segmentIndex && sel.head.cell == cellIndex
        }
    }

    private var minSegmentHeight: CGFloat {
        if cellIndex != nil { return 34 }
        return isLastSegment ? 96 : 28
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            #if os(macOS)
            MacMemoFlowTextRepresentable(
                segmentIndex: segmentIndex,
                cellIndex: cellIndex,
                minHeight: minSegmentHeight,
                flow: flow,
                revision: revision,
                collaborators: relevantCollaborators,
                isEditable: isEditable,
                findQuery: findQuery,
                isDark: colorScheme == .dark,
                pendingScrollSelection: pendingScrollSelection,
                measuredHeight: $measuredHeight,
                onMutateText: onMutateText,
                onSelectionChanged: onSelectionChanged,
                onSlashTriggered: onSlashTriggered,
                onClearPendingScroll: onClearPendingScroll
            )
            #else
            IOSMemoFlowTextRepresentable(
                segmentIndex: segmentIndex,
                cellIndex: cellIndex,
                minHeight: minSegmentHeight,
                flow: flow,
                revision: revision,
                isEditable: isEditable,
                findQuery: findQuery,
                isDark: colorScheme == .dark,
                pendingScrollSelection: pendingScrollSelection,
                measuredHeight: $measuredHeight,
                onMutateText: onMutateText,
                onSelectionChanged: onSelectionChanged,
                onSlashTriggered: onSlashTriggered,
                onClearPendingScroll: onClearPendingScroll
            )
            #endif
        }
    }
}

#if os(macOS)
/// Public testable coordinator for `NSTextView` Flow Mirror editing (typing order, IME marked
/// text composition, and remote snapshot reconciliation).
public final class MacMemoFlowCoordinator: NSObject, NSTextViewDelegate {
    var segmentIndex: UInt32
    var cellIndex: UInt32?
    var isEditable: Bool
    var isDark: Bool
    var onMutateText: (UInt32, UInt32, String) -> Void
    var onSelectionChanged: (MemoSelection?) -> Void
    var onSlashTriggered: () -> Void

    var isApplyingRemote = false
    var lastAppliedRevision: UInt64 = .max
    var lastAppliedFindQuery: String = ""
    var lastAppliedDark: Bool = false
    var pendingLocalCaret: NSRange?
    var wasComposing: Bool = false
    var preCompositionText: String = ""
    var caretViews: [NSView] = []
    var decorationViews: [NSView] = []

    public init(
        segmentIndex: UInt32,
        cellIndex: UInt32?,
        isEditable: Bool,
        isDark: Bool,
        onMutateText: @escaping (UInt32, UInt32, String) -> Void,
        onSelectionChanged: @escaping (MemoSelection?) -> Void,
        onSlashTriggered: @escaping () -> Void = {}
    ) {
        self.segmentIndex = segmentIndex
        self.cellIndex = cellIndex
        self.isEditable = isEditable
        self.isDark = isDark
        self.onMutateText = onMutateText
        self.onSelectionChanged = onSelectionChanged
        self.onSlashTriggered = onSlashTriggered
    }

    public func textView(
        _ textView: NSTextView,
        shouldChangeTextIn affectedCharRange: NSRange,
        replacementString: String?
    ) -> Bool {
        guard !isApplyingRemote else { return true }
        guard isEditable else { return false }
        guard let replacement = replacementString else { return false }

        // B3: While IME / dead-key composition is active, let AppKit manage marked text natively
        // without sending half-composed syllables to Rust.
        if textView.hasMarkedText() {
            if !wasComposing {
                wasComposing = true
                preCompositionText = textView.string
            }
            return true
        }

        let start = UInt32(max(0, affectedCharRange.location))
        let end = UInt32(max(0, affectedCharRange.location + affectedCharRange.length))
        // B2: Compute the post-edit caret position BEFORE dispatching so typing "abc" advances
        // 0 -> 1 -> 2 -> 3 instead of reverting to the old caret and reversing text.
        let targetCaret = MemoFlowRenderer.nextCaretOffset(start: start, replacement: replacement)
        pendingLocalCaret = NSRange(location: targetCaret, length: 0)

        if replacement == "/" && affectedCharRange.length == 0 {
            onSlashTriggered()
        }
        onMutateText(start, end, replacement)
        return false
    }

    public func textDidChange(_ notification: Notification) {
        guard !isApplyingRemote, let tv = notification.object as? NSTextView else { return }
        if tv.hasMarkedText() {
            if !wasComposing {
                wasComposing = true
                preCompositionText = tv.string
            }
            return
        }
        // B3: Commit finished IME composition as a single minimal UTF-16 Replace.
        if wasComposing {
            wasComposing = false
            let newText = tv.string
            let oldText = preCompositionText
            preCompositionText = ""
            if newText != oldText {
                let (start, end, inserted) = Self.minimalUtf16Diff(old: oldText, new: newText)
                pendingLocalCaret = NSRange(
                    location: MemoFlowRenderer.nextCaretOffset(start: start, replacement: inserted),
                    length: 0
                )
                onMutateText(start, end, inserted)
            }
        }
    }

    public func textViewDidChangeSelection(_ notification: Notification) {
        guard !isApplyingRemote, let tv = notification.object as? NSTextView else { return }
        guard !tv.hasMarkedText() else { return }
        let range = tv.selectedRange()
        guard range.location != NSNotFound else { return }
        let anchor = MemoPoint(
            segment: segmentIndex,
            cell: cellIndex,
            offset: UInt32(range.location)
        )
        let head = MemoPoint(
            segment: segmentIndex,
            cell: cellIndex,
            offset: UInt32(range.location + range.length)
        )
        onSelectionChanged(MemoSelection(anchor: anchor, head: head))
    }

    /// Reconciles `tv` against `flow` at `revision`, preserving active IME marked text and
    /// applying `pendingLocalCaret` for forward typing order.
    public func applyFlow(
        to tv: NSTextView,
        flow: MemoFlow,
        revision: UInt64,
        findQuery: String,
        isDark: Bool
    ) {
        // B3: Never clobber active IME composition.
        guard !tv.hasMarkedText() else { return }

        let displayText = MemoFlowRenderer.normalizedDisplayText(for: flow)
        let needsTextUpdate =
            lastAppliedRevision != revision
            || lastAppliedFindQuery != findQuery
            || lastAppliedDark != isDark
            || tv.string != displayText

        guard needsTextUpdate else { return }

        let desiredSelection = pendingLocalCaret ?? tv.selectedRange()
        pendingLocalCaret = nil

        isApplyingRemote = true
        let rendered = MemoFlowRenderer.attributedString(for: flow, findQuery: findQuery, isDark: isDark)
        tv.textStorage?.setAttributedString(rendered)
        let maxLen = rendered.length
        if desiredSelection.location != NSNotFound {
            let safeLoc = min(desiredSelection.location, maxLen)
            let safeLen = min(desiredSelection.length, maxLen - safeLoc)
            tv.setSelectedRange(NSRange(location: safeLoc, length: safeLen))
        }
        isApplyingRemote = false
        lastAppliedRevision = revision
        lastAppliedFindQuery = findQuery
        lastAppliedDark = isDark
    }

    func updateParagraphDecorations(on textView: NSTextView, flow: MemoFlow, isDark: Bool) {
        for view in decorationViews {
            view.removeFromSuperview()
        }
        decorationViews.removeAll()
        guard let layoutManager = textView.layoutManager else { return }
        let textLen = (textView.string as NSString).length
        guard textLen > 0 else { return }

        let markerColor = isDark
            ? NSColor(srgbRed: 0.68, green: 0.72, blue: 0.76, alpha: 1.0)
            : NSColor(srgbRed: 0.36, green: 0.40, blue: 0.45, alpha: 1.0)

        for paragraph in flow.paragraphs {
            let clampedStart = min(Int(paragraph.start), max(0, textLen - 1))
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: clampedStart)
            var rect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y

            if paragraph.quoteDepth > 0 {
                let bar = NSView(frame: CGRect(
                    x: rect.minX + 4,
                    y: rect.minY + 2,
                    width: 3,
                    height: max(16, rect.height - 4)
                ))
                bar.wantsLayer = true
                bar.layer?.backgroundColor = markerColor.withAlphaComponent(0.55).cgColor
                bar.layer?.cornerRadius = 1.5
                textView.addSubview(bar)
                decorationViews.append(bar)
            } else if paragraph.showMarker, let level = paragraph.list.last {
                let symbol: String
                switch level.kind {
                case .orderedList:
                    symbol = "\(Int(level.start) + Int(level.index))."
                case .taskList, .taskItem:
                    symbol = (level.checked == true) ? "☑" : "☐"
                default:
                    symbol = "•"
                }
                let label = NSTextField(labelWithString: symbol)
                label.font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
                label.textColor = markerColor
                label.sizeToFit()
                let indentX = max(2, CGFloat(paragraph.list.count - 1) * 18 + 4)
                label.frame.origin = CGPoint(x: textView.textContainerOrigin.x + indentX, y: rect.minY + 1)
                textView.addSubview(label)
                decorationViews.append(label)
            }
        }
    }

    func updateRemoteCarets(on textView: NSTextView, collaborators: [Collaborator], isDark: Bool) {
        for view in caretViews {
            view.removeFromSuperview()
        }
        caretViews.removeAll()

        guard let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer
        else { return }
        let textLen = (textView.string as NSString).length

        for collab in collaborators {
            guard let sel = collab.selection else { continue }
            let clamped = min(Int(sel.head.offset), textLen)
            let glyphIndex = layoutManager.glyphIndexForCharacter(at: min(clamped, max(0, textLen - 1)))
            var rect = textLen > 0
                ? layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: textContainer)
                : CGRect(x: 0, y: 0, width: 2, height: 18)
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y

            let color = NSColor(MemoFlowRenderer.color(fromHex: collab.color, isDark: isDark))
            // Offset 1.5 pt caret left of glyph edge so it never merges with adjacent letters.
            let bar = NSView(frame: CGRect(
                x: max(0, rect.minX - 1.5),
                y: rect.minY,
                width: 1.5,
                height: max(16, rect.height)
            ))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = color.cgColor
            bar.layer?.cornerRadius = 0.75
            textView.addSubview(bar)
            caretViews.append(bar)

            let pill = NSTextField(labelWithString: " \(collab.name) ")
            pill.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
            pill.textColor = isDark ? NSColor(srgbRed: 0.05, green: 0.07, blue: 0.09, alpha: 1.0) : .white
            pill.wantsLayer = true
            pill.layer?.backgroundColor = color.cgColor
            pill.layer?.cornerRadius = 4
            pill.sizeToFit()
            pill.frame.origin = CGPoint(x: max(0, rect.minX - 1.5), y: max(0, rect.minY - pill.frame.height - 2))
            textView.addSubview(pill)
            caretViews.append(pill)
        }
    }

    private static func minimalUtf16Diff(old: String, new: String) -> (UInt32, UInt32, String) {
        let a = Array(old.utf16)
        let b = Array(new.utf16)
        var prefix = 0
        while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < (a.count - prefix) && suffix < (b.count - prefix)
            && a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
        {
            suffix += 1
        }
        let inserted = String(utf16CodeUnits: Array(b[prefix ..< (b.count - suffix)]), count: b.count - suffix - prefix)
        return (UInt32(prefix), UInt32(a.count - suffix), inserted)
    }
}

private struct MacMemoFlowTextRepresentable: NSViewRepresentable {
    let segmentIndex: UInt32
    let cellIndex: UInt32?
    let minHeight: CGFloat
    let flow: MemoFlow
    let revision: UInt64
    let collaborators: [Collaborator]
    let isEditable: Bool
    let findQuery: String
    let isDark: Bool
    let pendingScrollSelection: MemoSelection?
    @Binding var measuredHeight: CGFloat
    let onMutateText: (UInt32, UInt32, String) -> Void
    let onSelectionChanged: (MemoSelection?) -> Void
    let onSlashTriggered: () -> Void
    let onClearPendingScroll: () -> Void

    func makeCoordinator() -> MacMemoFlowCoordinator {
        MacMemoFlowCoordinator(
            segmentIndex: segmentIndex,
            cellIndex: cellIndex,
            isEditable: isEditable,
            isDark: isDark,
            onMutateText: onMutateText,
            onSelectionChanged: onSelectionChanged,
            onSlashTriggered: onSlashTriggered
        )
    }

    func makeNSView(context: Context) -> NSTextView {
        let tv = NSTextView()
        tv.delegate = context.coordinator
        tv.drawsBackground = false
        tv.isRichText = true
        tv.isEditable = isEditable
        tv.isSelectable = true
        tv.allowsUndo = false // Undo/redo is owned by Rust `yrs` UndoManager
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isContinuousSpellCheckingEnabled = true
        tv.isGrammarCheckingEnabled = true
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.textContainerInset = NSSize(width: cellIndex == nil ? 4 : 6, height: cellIndex == nil ? 4 : 4)
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        let coord = context.coordinator
        coord.segmentIndex = segmentIndex
        coord.cellIndex = cellIndex
        coord.isEditable = isEditable
        coord.isDark = isDark
        coord.onMutateText = onMutateText
        coord.onSelectionChanged = onSelectionChanged
        coord.onSlashTriggered = onSlashTriggered
        tv.isEditable = isEditable

        coord.applyFlow(to: tv, flow: flow, revision: revision, findQuery: findQuery, isDark: isDark)

        if let pending = pendingScrollSelection,
           pending.head.segment == segmentIndex,
           pending.head.cell == cellIndex
        {
            let maxLen = (tv.string as NSString).length
            let loc = min(Int(pending.head.offset), maxLen)
            tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
            DispatchQueue.main.async {
                onClearPendingScroll()
            }
        }

        coord.updateParagraphDecorations(on: tv, flow: flow, isDark: isDark)
        coord.updateRemoteCarets(on: tv, collaborators: collaborators, isDark: isDark)

        if let layoutManager = tv.layoutManager, let textContainer = tv.textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let used = ceil(layoutManager.usedRect(for: textContainer).height + tv.textContainerInset.height * 2 + 4)
            if abs(measuredHeight - used) > 1 {
                DispatchQueue.main.async {
                    measuredHeight = used
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView tv: NSTextView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width ?? ClarityTokens.Layout.textMeasure
        guard let layoutManager = tv.layoutManager, let textContainer = tv.textContainer else {
            return CGSize(width: proposedWidth, height: max(minHeight, measuredHeight))
        }
        let containerWidth = max(60, proposedWidth - tv.textContainerInset.width * 2)
        if abs(textContainer.containerSize.width - containerWidth) > 0.5 {
            textContainer.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
        }
        layoutManager.ensureLayout(for: textContainer)
        let used = ceil(layoutManager.usedRect(for: textContainer).height + tv.textContainerInset.height * 2 + 6)
        return CGSize(width: proposedWidth, height: max(minHeight, used))
    }
}
#else
private struct IOSMemoFlowTextRepresentable: UIViewRepresentable {
    let segmentIndex: UInt32
    let cellIndex: UInt32?
    let minHeight: CGFloat
    let flow: MemoFlow
    let revision: UInt64
    let isEditable: Bool
    let findQuery: String
    let isDark: Bool
    let pendingScrollSelection: MemoSelection?
    @Binding var measuredHeight: CGFloat
    let onMutateText: (UInt32, UInt32, String) -> Void
    let onSelectionChanged: (MemoSelection?) -> Void
    let onSlashTriggered: () -> Void
    let onClearPendingScroll: () -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSMemoFlowTextRepresentable
        var isApplyingRemote = false
        var lastAppliedRevision: UInt64 = .max
        var lastAppliedFindQuery: String = ""
        var lastAppliedDark: Bool = false
        var pendingLocalCaret: NSRange?
        var wasComposing: Bool = false
        var preCompositionText: String = ""

        init(parent: IOSMemoFlowTextRepresentable) {
            self.parent = parent
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            guard !isApplyingRemote else { return true }
            guard parent.isEditable else { return false }
            // B3: Allow native IME marked text composition on iOS/iPadOS.
            if textView.markedTextRange != nil {
                if !wasComposing {
                    wasComposing = true
                    preCompositionText = textView.text ?? ""
                }
                return true
            }
            let start = UInt32(max(0, range.location))
            let end = UInt32(max(0, range.location + range.length))
            pendingLocalCaret = NSRange(
                location: MemoFlowRenderer.nextCaretOffset(start: start, replacement: text),
                length: 0
            )
            if text == "/" && range.length == 0 {
                parent.onSlashTriggered()
            }
            parent.onMutateText(start, end, text)
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isApplyingRemote else { return }
            if textView.markedTextRange != nil {
                if !wasComposing {
                    wasComposing = true
                    preCompositionText = textView.text ?? ""
                }
                return
            }
            if wasComposing {
                wasComposing = false
                let newText = textView.text ?? ""
                let oldText = preCompositionText
                preCompositionText = ""
                if newText != oldText {
                    let a = Array(oldText.utf16)
                    let b = Array(newText.utf16)
                    var prefix = 0
                    while prefix < a.count && prefix < b.count && a[prefix] == b[prefix] { prefix += 1 }
                    var suffix = 0
                    while suffix < (a.count - prefix) && suffix < (b.count - prefix)
                        && a[a.count - 1 - suffix] == b[b.count - 1 - suffix]
                    { suffix += 1 }
                    let inserted = String(utf16CodeUnits: Array(b[prefix ..< (b.count - suffix)]), count: b.count - suffix - prefix)
                    pendingLocalCaret = NSRange(
                        location: MemoFlowRenderer.nextCaretOffset(start: UInt32(prefix), replacement: inserted),
                        length: 0
                    )
                    parent.onMutateText(UInt32(prefix), UInt32(a.count - suffix), inserted)
                }
            }
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingRemote, textView.markedTextRange == nil else { return }
            let range = textView.selectedRange
            guard range.location != NSNotFound else { return }
            let anchor = MemoPoint(
                segment: parent.segmentIndex,
                cell: parent.cellIndex,
                offset: UInt32(range.location)
            )
            let head = MemoPoint(
                segment: parent.segmentIndex,
                cell: parent.cellIndex,
                offset: UInt32(range.location + range.length)
            )
            parent.onSelectionChanged(MemoSelection(anchor: anchor, head: head))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.isEditable = isEditable
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.textContainerInset = UIEdgeInsets(
            top: cellIndex == nil ? 6 : 6,
            left: cellIndex == nil ? 2 : 6,
            bottom: cellIndex == nil ? 6 : 6,
            right: cellIndex == nil ? 2 : 6
        )
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        tv.isEditable = isEditable
        guard tv.markedTextRange == nil else { return }

        let displayText = MemoFlowRenderer.normalizedDisplayText(for: flow)
        let needsTextUpdate =
            context.coordinator.lastAppliedRevision != revision
            || context.coordinator.lastAppliedFindQuery != findQuery
            || context.coordinator.lastAppliedDark != isDark
            || tv.text != displayText

        if needsTextUpdate {
            let desiredSelection = context.coordinator.pendingLocalCaret ?? tv.selectedRange
            context.coordinator.pendingLocalCaret = nil
            context.coordinator.isApplyingRemote = true
            let rendered = MemoFlowRenderer.attributedString(for: flow, findQuery: findQuery, isDark: isDark)
            tv.attributedText = rendered
            let maxLen = rendered.length
            if desiredSelection.location != NSNotFound {
                let safeLoc = min(desiredSelection.location, maxLen)
                let safeLen = min(desiredSelection.length, maxLen - safeLoc)
                tv.selectedRange = NSRange(location: safeLoc, length: safeLen)
            }
            context.coordinator.isApplyingRemote = false
            context.coordinator.lastAppliedRevision = revision
            context.coordinator.lastAppliedFindQuery = findQuery
            context.coordinator.lastAppliedDark = isDark
        }

        if let pending = pendingScrollSelection,
           pending.head.segment == segmentIndex,
           pending.head.cell == cellIndex
        {
            let maxLen = (tv.text as NSString).length
            let loc = min(Int(pending.head.offset), maxLen)
            tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
            DispatchQueue.main.async {
                onClearPendingScroll()
            }
        }

        let width = max(120, tv.bounds.width)
        let fitting = ceil(tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height + 4)
        if abs(measuredHeight - fitting) > 1 {
            DispatchQueue.main.async {
                measuredHeight = fitting
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: UITextView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width ?? ClarityTokens.Layout.textMeasure
        let fitting = ceil(tv.sizeThatFits(CGSize(width: max(60, proposedWidth), height: .greatestFiniteMagnitude)).height + 6)
        return CGSize(width: proposedWidth, height: max(minHeight, fitting))
    }
}
#endif

/// Renders a `MemoSegment.table` as a structured Clarity grid with per-cell editable `MemoFlowTextView`.
public struct MemoTableSegmentView: View {
    public let segmentIndex: UInt32
    public let cells: [MemoCell]
    public let revision: UInt64
    public let collaborators: [Collaborator]
    public let isEditable: Bool
    public let findQuery: String
    public let pendingScrollSelection: MemoSelection?
    public let onMutateText: (UInt32, UInt32, UInt32, String) -> Void
    public let onSelectionChanged: (MemoSelection?) -> Void
    public let onClearPendingScroll: () -> Void

    private var rowCount: Int {
        Int((cells.map(\.row).max() ?? 0)) + 1
    }

    private var colCount: Int {
        Int((cells.map(\.column).max() ?? 0)) + 1
    }

    public var body: some View {
        VStack(spacing: 0) {
            ForEach(0 ..< rowCount, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(0 ..< colCount, id: \.self) { c in
                        if let cellIdx = cells.firstIndex(where: { Int($0.row) == r && Int($0.column) == c }) {
                            let cell = cells[cellIdx]
                            MemoFlowTextView(
                                segmentIndex: segmentIndex,
                                cellIndex: UInt32(cellIdx),
                                isLastSegment: false,
                                flow: cell.flow,
                                revision: revision,
                                collaborators: collaborators,
                                isEditable: isEditable,
                                findQuery: findQuery,
                                pendingScrollSelection: pendingScrollSelection,
                                onMutateText: { start, end, text in
                                    onMutateText(UInt32(cellIdx), start, end, text)
                                },
                                onSelectionChanged: onSelectionChanged,
                                onClearPendingScroll: onClearPendingScroll
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(cell.header ? ClarityTokens.Colors.surfaceRaised : ClarityTokens.Colors.surfaceCanvas)
                            .overlay(
                                Rectangle()
                                    .stroke(ClarityTokens.Colors.separator, lineWidth: 0.5)
                            )
                        }
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }
}
