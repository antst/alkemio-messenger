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

    public static func attributedString(
        for flow: MemoFlow,
        findQuery: String = "",
        isDark: Bool = false
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseTextColor = resolvedColor(isDark ? (0.93, 0.94, 0.95, 1.0) : (0.10, 0.12, 0.14, 1.0))
        let secondaryColor = resolvedColor(isDark ? (0.64, 0.67, 0.71, 1.0) : (0.38, 0.42, 0.47, 1.0))
        let accentColor = resolvedColor(isDark ? (0.18, 0.77, 0.85, 1.0) : (0.04, 0.45, 0.52, 1.0))
        let codeBg = resolvedColor(isDark ? (0.16, 0.18, 0.21, 1.0) : (0.94, 0.95, 0.96, 1.0))
        let highlightBg = resolvedColor(isDark ? (0.45, 0.38, 0.12, 0.55) : (1.00, 0.93, 0.55, 0.65))
        let findBg = resolvedColor(isDark ? (0.18, 0.77, 0.85, 0.35) : (0.04, 0.45, 0.52, 0.22))

        if flow.paragraphs.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: bodyFont(size: 15, weight: .regular, italic: false, mono: false),
                .foregroundColor: baseTextColor,
            ]
            return NSAttributedString(string: flow.text, attributes: attrs)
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

            if paragraph.runs.isEmpty {
                let placeholder = paragraph.kind == .divider ? "—" : ""
                if !placeholder.isEmpty {
                    result.append(NSAttributedString(string: placeholder, attributes: [
                        .font: bodyFont(size: fontSize, weight: baseWeight, italic: false, mono: isCodeBlock),
                        .foregroundColor: secondaryColor,
                        .paragraphStyle: pStyle,
                    ]))
                }
            } else {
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

    /// Parses `#RRGGBB` collaborator color strings into a SwiftUI `Color`.
    public static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else {
            return ClarityTokens.Colors.accent
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }
}

/// Native Flow Mirror editor for a single `MemoFlow` segment (or table cell), backed by
/// `NSTextView` on macOS and `UITextView` on iOS/iPadOS.
public struct MemoFlowTextView: View {
    public let segmentIndex: UInt32
    public let cellIndex: UInt32?
    public let flow: MemoFlow
    public let revision: UInt64
    public let collaborators: [Collaborator]
    public let isEditable: Bool
    public let findQuery: String
    public let pendingScrollSelection: MemoSelection?
    public let onReplaceText: (UInt32, UInt32, String) -> Void
    public let onSplit: (UInt32) -> Void
    public let onSelectionChanged: (MemoSelection?) -> Void
    public let onSlashTriggered: () -> Void
    public let onClearPendingScroll: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat

    public init(
        segmentIndex: UInt32,
        cellIndex: UInt32? = nil,
        flow: MemoFlow,
        revision: UInt64,
        collaborators: [Collaborator],
        isEditable: Bool,
        findQuery: String = "",
        pendingScrollSelection: MemoSelection? = nil,
        onReplaceText: @escaping (UInt32, UInt32, String) -> Void,
        onSplit: @escaping (UInt32) -> Void,
        onSelectionChanged: @escaping (MemoSelection?) -> Void,
        onSlashTriggered: @escaping () -> Void = {},
        onClearPendingScroll: @escaping () -> Void = {}
    ) {
        self.segmentIndex = segmentIndex
        self.cellIndex = cellIndex
        self.flow = flow
        self.revision = revision
        self.collaborators = collaborators
        self.isEditable = isEditable
        self.findQuery = findQuery
        self.pendingScrollSelection = pendingScrollSelection
        self.onReplaceText = onReplaceText
        self.onSplit = onSplit
        self.onSelectionChanged = onSelectionChanged
        self.onSlashTriggered = onSlashTriggered
        self.onClearPendingScroll = onClearPendingScroll
        self._measuredHeight = State(initialValue: cellIndex == nil ? 80 : 34)
    }

    private var relevantCollaborators: [Collaborator] {
        collaborators.filter { c in
            guard let sel = c.selection else { return false }
            return sel.head.segment == segmentIndex && sel.head.cell == cellIndex
        }
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            #if os(macOS)
            MacMemoFlowTextRepresentable(
                segmentIndex: segmentIndex,
                cellIndex: cellIndex,
                flow: flow,
                revision: revision,
                collaborators: relevantCollaborators,
                isEditable: isEditable,
                findQuery: findQuery,
                isDark: colorScheme == .dark,
                pendingScrollSelection: pendingScrollSelection,
                measuredHeight: $measuredHeight,
                onReplaceText: onReplaceText,
                onSplit: onSplit,
                onSelectionChanged: onSelectionChanged,
                onSlashTriggered: onSlashTriggered,
                onClearPendingScroll: onClearPendingScroll
            )
            .frame(minHeight: max(cellIndex == nil ? 120 : 34, measuredHeight))
            #else
            IOSMemoFlowTextRepresentable(
                segmentIndex: segmentIndex,
                cellIndex: cellIndex,
                flow: flow,
                revision: revision,
                isEditable: isEditable,
                findQuery: findQuery,
                isDark: colorScheme == .dark,
                pendingScrollSelection: pendingScrollSelection,
                measuredHeight: $measuredHeight,
                onReplaceText: onReplaceText,
                onSplit: onSplit,
                onSelectionChanged: onSelectionChanged,
                onSlashTriggered: onSlashTriggered,
                onClearPendingScroll: onClearPendingScroll
            )
            .frame(minHeight: max(cellIndex == nil ? 140 : 36, measuredHeight))
            #endif
        }
    }
}

#if os(macOS)
private struct MacMemoFlowTextRepresentable: NSViewRepresentable {
    let segmentIndex: UInt32
    let cellIndex: UInt32?
    let flow: MemoFlow
    let revision: UInt64
    let collaborators: [Collaborator]
    let isEditable: Bool
    let findQuery: String
    let isDark: Bool
    let pendingScrollSelection: MemoSelection?
    @Binding var measuredHeight: CGFloat
    let onReplaceText: (UInt32, UInt32, String) -> Void
    let onSplit: (UInt32) -> Void
    let onSelectionChanged: (MemoSelection?) -> Void
    let onSlashTriggered: () -> Void
    let onClearPendingScroll: () -> Void

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MacMemoFlowTextRepresentable
        var isApplyingRemote = false
        var lastAppliedRevision: UInt64 = .max
        var lastAppliedFindQuery: String = ""
        var lastAppliedDark: Bool = false
        var caretViews: [NSView] = []

        init(parent: MacMemoFlowTextRepresentable) {
            self.parent = parent
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            guard !isApplyingRemote else { return true }
            guard parent.isEditable else { return false }
            guard let replacement = replacementString else { return false }

            let start = UInt32(max(0, affectedCharRange.location))
            let end = UInt32(max(0, affectedCharRange.location + affectedCharRange.length))
            if replacement == "\n" && affectedCharRange.length == 0 {
                parent.onSplit(start)
                return false
            }
            if replacement == "/" && affectedCharRange.length == 0 {
                parent.onSlashTriggered()
            }
            parent.onReplaceText(start, end, replacement)
            return false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplyingRemote, let tv = notification.object as? NSTextView else { return }
            let range = tv.selectedRange()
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

        func updateRemoteCarets(on textView: NSTextView, collaborators: [Collaborator]) {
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

                let color = NSColor(MemoFlowRenderer.color(fromHex: collab.color))
                let bar = NSView(frame: CGRect(x: rect.minX, y: rect.minY, width: 2, height: max(16, rect.height)))
                bar.wantsLayer = true
                bar.layer?.backgroundColor = color.cgColor
                bar.layer?.cornerRadius = 1
                textView.addSubview(bar)
                caretViews.append(bar)

                let pill = NSTextField(labelWithString: " \(collab.name) ")
                pill.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
                pill.textColor = .white
                pill.wantsLayer = true
                pill.layer?.backgroundColor = color.cgColor
                pill.layer?.cornerRadius = 4
                pill.sizeToFit()
                pill.frame.origin = CGPoint(x: rect.minX, y: max(0, rect.minY - pill.frame.height - 1))
                textView.addSubview(pill)
                caretViews.append(pill)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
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
        tv.textContainerInset = NSSize(width: cellIndex == nil ? 4 : 6, height: cellIndex == nil ? 6 : 4)
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        return tv
    }

    func updateNSView(_ tv: NSTextView, context: Context) {
        context.coordinator.parent = self
        tv.isEditable = isEditable

        let needsTextUpdate =
            context.coordinator.lastAppliedRevision != revision
            || context.coordinator.lastAppliedFindQuery != findQuery
            || context.coordinator.lastAppliedDark != isDark
            || tv.string != flow.text

        if needsTextUpdate {
            let previousSelection = tv.selectedRange()
            context.coordinator.isApplyingRemote = true
            let rendered = MemoFlowRenderer.attributedString(for: flow, findQuery: findQuery, isDark: isDark)
            tv.textStorage?.setAttributedString(rendered)
            let maxLen = rendered.length
            let safeLoc = min(previousSelection.location, maxLen)
            let safeLen = min(previousSelection.length, maxLen - safeLoc)
            if safeLoc != NSNotFound {
                tv.setSelectedRange(NSRange(location: safeLoc, length: safeLen))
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
            let maxLen = (tv.string as NSString).length
            let loc = min(Int(pending.head.offset), maxLen)
            tv.scrollRangeToVisible(NSRange(location: loc, length: 0))
            DispatchQueue.main.async {
                onClearPendingScroll()
            }
        }

        context.coordinator.updateRemoteCarets(on: tv, collaborators: collaborators)

        if let layoutManager = tv.layoutManager, let textContainer = tv.textContainer {
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer).height + tv.textContainerInset.height * 2 + 12
            if abs(measuredHeight - used) > 2 {
                DispatchQueue.main.async {
                    measuredHeight = used
                }
            }
        }
    }
}
#else
private struct IOSMemoFlowTextRepresentable: UIViewRepresentable {
    let segmentIndex: UInt32
    let cellIndex: UInt32?
    let flow: MemoFlow
    let revision: UInt64
    let isEditable: Bool
    let findQuery: String
    let isDark: Bool
    let pendingScrollSelection: MemoSelection?
    @Binding var measuredHeight: CGFloat
    let onReplaceText: (UInt32, UInt32, String) -> Void
    let onSplit: (UInt32) -> Void
    let onSelectionChanged: (MemoSelection?) -> Void
    let onSlashTriggered: () -> Void
    let onClearPendingScroll: () -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: IOSMemoFlowTextRepresentable
        var isApplyingRemote = false
        var lastAppliedRevision: UInt64 = .max
        var lastAppliedFindQuery: String = ""
        var lastAppliedDark: Bool = false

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
            let start = UInt32(max(0, range.location))
            let end = UInt32(max(0, range.location + range.length))
            if text == "\n" && range.length == 0 {
                parent.onSplit(start)
                return false
            }
            if text == "/" && range.length == 0 {
                parent.onSlashTriggered()
            }
            parent.onReplaceText(start, end, text)
            return false
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isApplyingRemote else { return }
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
            top: cellIndex == nil ? 8 : 6,
            left: cellIndex == nil ? 2 : 6,
            bottom: cellIndex == nil ? 8 : 6,
            right: cellIndex == nil ? 2 : 6
        )
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        tv.isEditable = isEditable

        let needsTextUpdate =
            context.coordinator.lastAppliedRevision != revision
            || context.coordinator.lastAppliedFindQuery != findQuery
            || context.coordinator.lastAppliedDark != isDark
            || tv.text != flow.text

        if needsTextUpdate {
            let previousSelection = tv.selectedRange
            context.coordinator.isApplyingRemote = true
            let rendered = MemoFlowRenderer.attributedString(for: flow, findQuery: findQuery, isDark: isDark)
            tv.attributedText = rendered
            let maxLen = rendered.length
            let safeLoc = min(previousSelection.location, maxLen)
            let safeLen = min(previousSelection.length, maxLen - safeLoc)
            if safeLoc != NSNotFound {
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
        let fitting = tv.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height + 8
        if abs(measuredHeight - fitting) > 2 {
            DispatchQueue.main.async {
                measuredHeight = fitting
            }
        }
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
    public let onReplaceText: (UInt32, UInt32, UInt32, String) -> Void
    public let onSplit: (UInt32, UInt32) -> Void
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
                                flow: cell.flow,
                                revision: revision,
                                collaborators: collaborators,
                                isEditable: isEditable,
                                findQuery: findQuery,
                                pendingScrollSelection: pendingScrollSelection,
                                onReplaceText: { start, end, text in
                                    onReplaceText(UInt32(cellIdx), start, end, text)
                                },
                                onSplit: { offset in
                                    onSplit(UInt32(cellIdx), offset)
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
        .padding(.vertical, 6)
    }
}
