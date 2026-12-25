import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native Clarity Pop-Out Memo Window (macOS) & Full-Screen Memo Editor (iOS/iPadOS) (`WP-COLLAB-1b`).
///
/// Layout invariants:
/// - Single 52 pt Clarity header (title rename, presence stack, honest Saved/Saving/Offline pill,
///   overflow/export menu) — zero second persistent toolbar.
/// - Single floating formatting palette pill (shown on selection or toggled cleanly).
/// - All 11 `CollabBanner` states rendered inline at 36 pt with recovery actions.
/// - Memo-scoped keyboard shortcuts (`⌘K`, `⌘E`, `⌘F`, `⌘Shift+E`, etc.) never clash with global
///   app shortcuts.
public struct MemoEditorWindowView: View {
    @Bindable public var session: MemoDocumentSession
    public let isDocked: Bool
    public let discussionCount: Int?
    public let isDiscussionOpen: Bool
    public let onToggleDiscussion: (() -> Void)?
    public let onPopOut: (() -> Void)?
    public let onClose: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPresencePopover: Bool = false
    @State private var showOverflowMenu: Bool = false
    @State private var isExportingPdf: Bool = false
    #if os(macOS)
    @State private var hostWindow: NSWindow?
    @State private var bypassCloseConfirmation: Bool = false
    #endif

    public init(
        session: MemoDocumentSession,
        isDocked: Bool = false,
        discussionCount: Int? = nil,
        isDiscussionOpen: Bool = false,
        onToggleDiscussion: (() -> Void)? = nil,
        onPopOut: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.session = session
        self.isDocked = isDocked
        self.discussionCount = discussionCount
        self.isDiscussionOpen = isDiscussionOpen
        self.onToggleDiscussion = onToggleDiscussion
        self.onPopOut = onPopOut
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            memoHeader
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            if let banner = session.activeBanner {
                inlineBanner(banner)
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
            }

            if session.showFindBar {
                findBar
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
            }

            #if os(macOS)
            if isDocked && session.canEdit {
                HStack {
                    Spacer(minLength: 0)
                    floatingFormatPalette
                    Spacer(minLength: 0)
                }
                .padding(.vertical, ClarityTokens.Space.s8)
                .background(ClarityTokens.Colors.surfaceCanvas)
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
            }
            #endif

            ZStack(alignment: .top) {
                editorScrollCanvas
                    .popover(isPresented: $session.showSlashMenu) {
                        slashCommandPopover
                    }

                #if os(macOS)
                let showFloatingToolbar = !isDocked && session.canEdit && (session.showFormatPalette || hasNonEmptySelection)
                #else
                let showFloatingToolbar = session.canEdit && (session.showFormatPalette || hasNonEmptySelection)
                #endif
                if showFloatingToolbar {
                    floatingFormatPalette
                        .padding(.top, ClarityTokens.Space.s8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                // Dedicated anchor for link popover so it never shares a view with slashCommandPopover
                Color.clear
                    .frame(width: 1, height: 1)
                    .popover(isPresented: $session.showLinkPopover) {
                        linkPopover
                    }

                if let toast = session.toastMessage {
                    VStack {
                        Spacer()
                        toastPill(toast)
                            .padding(.bottom, ClarityTokens.Space.s16)
                    }
                    .transition(.opacity)
                }
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        #if os(macOS)
        .background(
            Group {
                if !isDocked {
                    MemoWindowCloseInterceptor(
                        onAttachWindow: { window in
                            if hostWindow !== window {
                                hostWindow = window
                            }
                        },
                        shouldConfirmClose: {
                            !bypassCloseConfirmation && session.requiresUnsavedCloseConfirmation
                        },
                        onNeedsConfirmation: { session.showUnsavedCloseAlert = true },
                        onConfirmedClose: {
                            session.closeWindowNow()
                            onClose?()
                        }
                    )
                }
            }
        )
        #endif
        .focusedSceneValue(\.activeMemoSession, isDocked ? nil : session)
        .task(id: session.documentId) {
            session.ensureOpened()
        }
        .onDisappear {
            if !isDocked && !session.isClosed && !session.requiresUnsavedCloseConfirmation {
                session.closeWindowNow()
            }
        }
        .alert(
            ClarityStrings.docDelete,
            isPresented: $session.showDeleteConfirm
        ) {
            Button(ClarityStrings.docDelete, role: .destructive) {
                Task {
                    if await session.deleteDocument() {
                        performClose()
                    }
                }
            }
            Button(ClarityStrings.signinCancel, role: .cancel) {}
        } message: {
            Text(ClarityStrings.docDeleteConfirm.replacingOccurrences(of: "{title}", with: session.displayTitle))
        }
        .alert(
            ClarityStrings.docUnsavedTitle,
            isPresented: $session.showUnsavedCloseAlert
        ) {
            Button(ClarityStrings.docActionKeepOpen, role: .cancel) {}
            Button(ClarityStrings.docActionExportMine) {
                exportMarkdownFile()
            }
            Button(ClarityStrings.docActionDiscardClose, role: .destructive) {
                session.closeWindowNow()
                performClose()
            }
        } message: {
            Text(ClarityStrings.docUnsavedBody)
        }
        // Memo-scoped shortcuts (only mounted for dedicated pop-out/full-screen windows so a
        // docked Space Memo never hijacks main-window ⌘K, ⌘F, ⌘Z, ⌘B, ⌘I, ⌘U, or ⌘E).
        .background {
            if !isDocked {
                memoScopedShortcutTriggers
            }
        }
    }

    private var hasNonEmptySelection: Bool {
        guard let sel = session.currentSelection else { return false }
        return sel.anchor != sel.head
    }

    // MARK: - 52 pt Clarity Header

    private var memoHeader: some View {
        HStack(spacing: isDocked ? ClarityTokens.Space.s8 : ClarityTokens.Space.s12) {
            #if os(iOS)
            if !isDocked {
                Button {
                    requestClose()
                } label: {
                    ClarityIconView(.actionClose, size: 17, lineWidth: 1.9)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            #endif

            ClarityIconView(.docMemo, size: 18, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.accent)

            VStack(alignment: .leading, spacing: 1) {
                if session.isRenamingTitle {
                    TextField(ClarityStrings.docKindMemo, text: $session.renameTitleDraft)
                        .textFieldStyle(.plain)
                        .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .onSubmit {
                            Task { await session.commitRename() }
                        }
                } else {
                    Text(session.displayTitle)
                        .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                        .onTapGesture(count: 2) {
                            guard session.canRename else { return }
                            session.renameTitleDraft = session.displayTitle
                            session.isRenamingTitle = true
                        }
                }
                Text(session.contextLine)
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Spacer(minLength: 4)

            // Presence stack (up to 3 avatars in docked header per SPACES-UX-CONCEPT.md §2)
            if !session.snapshot.collaborators.isEmpty {
                Button {
                    showPresencePopover.toggle()
                } label: {
                    HStack(spacing: -4) {
                        ForEach(Array(session.snapshot.collaborators.prefix(isDocked ? 3 : 4)), id: \.clientId) { collab in
                            Circle()
                                .fill(MemoFlowRenderer.color(fromHex: collab.color, isDark: colorScheme == .dark))
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Text(Self.initials(for: collab.name))
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.white)
                                )
                                .overlay(
                                    Circle().stroke(ClarityTokens.Colors.surfaceCanvas, lineWidth: 1.5)
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showPresencePopover) {
                    presencePopover
                }
                .accessibilityLabel(
                    ClarityStrings.docPeopleHere.replacingOccurrences(
                        of: "{count}",
                        with: "\(session.snapshot.collaborators.count)"
                    )
                )
            }

            // Honest status pill
            statusPillView
                .fixedSize()

            // `Discussion (n)` toggle stays in the docked Memo header at every width (§2)
            if isDocked, let onToggleDiscussion {
                Button(action: onToggleDiscussion) {
                    HStack(spacing: 4) {
                        ClarityIconView(.navChats, size: 13, lineWidth: 1.75)
                        Text(
                            discussionCount.map { "\(ClarityStrings.spacesDiscussion) (\($0))" }
                                ?? ClarityStrings.spacesDiscussion
                        )
                        .font(ClarityTokens.Typography.caption.font.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                    }
                    .foregroundStyle(isDiscussionOpen ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        isDiscussionOpen ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(
                                isDiscussionOpen ? ClarityTokens.Colors.accent.opacity(0.45) : ClarityTokens.Colors.separator,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            if isDocked, let onPopOut {
                ClarityIconButton(
                    icon: .docPopOut,
                    size: 14,
                    buttonSize: 28,
                    helpText: ClarityStrings.spacesMemoPopout
                ) {
                    onPopOut()
                }
            }

            // Floating format palette toggle (in header on pop-out; moved inside `⋯` when docked per §2)
            if session.canEdit && !isDocked {
                Button {
                    withAnimation(ClarityTokens.Motion.fast) {
                        session.showFormatPalette.toggle()
                    }
                } label: {
                    Text("Aa")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(
                            session.showFormatPalette ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                        )
                        .frame(width: 28, height: 28)
                        .background(
                            session.showFormatPalette ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
                .help("Formatting")
            }

            // Overflow / Export menu (crisp explicit button + popover on macOS so icon never vanishes)
            Button {
                showOverflowMenu.toggle()
            } label: {
                ClarityIconView(.actionMore, size: 16, lineWidth: 1.85)
                    .foregroundStyle(
                        showOverflowMenu ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                    )
                    .frame(width: 28, height: 28)
                    .background(
                        showOverflowMenu ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("More actions")
            .accessibilityLabel("More actions")
            .popover(isPresented: $showOverflowMenu, arrowEdge: .bottom) {
                overflowMenuPopover
            }

            if isDocked && onClose != nil {
                ClarityIconButton(
                    icon: .actionClose,
                    size: 13.5,
                    buttonSize: 28,
                    helpText: ClarityStrings.inspectorClose
                ) {
                    requestClose()
                }
            }
        }
        .padding(.horizontal, isDocked ? ClarityTokens.Space.s12 : ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private var overflowMenuPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            if isDocked && session.canEdit {
                overflowMenuRow(title: "Formatting (Aa)", icon: .messageEdit) {
                    showOverflowMenu = false
                    withAnimation(ClarityTokens.Motion.fast) {
                        session.showFormatPalette.toggle()
                    }
                }
            }

            overflowMenuRow(title: ClarityStrings.memoFind, icon: .actionSearch) {
                showOverflowMenu = false
                session.showFindBar.toggle()
            }

            Divider().padding(.vertical, 4)

            overflowMenuRow(
                title: ClarityStrings.docExportPdf,
                icon: .docExport,
                disabled: isExportingPdf
            ) {
                showOverflowMenu = false
                exportPdfFile()
            }

            overflowMenuRow(title: ClarityStrings.docExportMarkdown, icon: .docMemo) {
                showOverflowMenu = false
                exportMarkdownFile()
            }

            if let url = session.browserUrl {
                Divider().padding(.vertical, 4)
                overflowMenuRow(title: ClarityStrings.docCopyLink, icon: .messageLink) {
                    showOverflowMenu = false
                    copyStringToPasteboard(url.absoluteString)
                }
                overflowMenuRow(title: ClarityStrings.docOpenInBrowser, icon: .messageExternalLink) {
                    showOverflowMenu = false
                    MessengerStore.openExternalURLInOS(url)
                }
            }

            if session.canRename || session.canDelete {
                Divider().padding(.vertical, 4)
                if session.canRename {
                    overflowMenuRow(title: ClarityStrings.docRename, icon: .messageEdit) {
                        showOverflowMenu = false
                        session.renameTitleDraft = session.displayTitle
                        session.isRenamingTitle = true
                    }
                }
                if session.canDelete {
                    overflowMenuRow(title: ClarityStrings.docDelete, icon: .messageDelete, destructive: true) {
                        showOverflowMenu = false
                        session.showDeleteConfirm = true
                    }
                }
            }
        }
        .padding(ClarityTokens.Space.s8)
        .frame(minWidth: 200)
    }

    private func overflowMenuRow(
        title: String,
        icon: ClarityIcon,
        destructive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(icon, size: 14, lineWidth: 1.75)
                    .foregroundStyle(
                        destructive
                            ? ClarityTokens.Colors.danger
                            : (disabled ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.textSecondary)
                    )
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(
                        destructive
                            ? ClarityTokens.Colors.danger
                            : (disabled ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.textPrimary)
                    )
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private static func initials(for name: String) -> String {
        let parts = name
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        if parts.count >= 2 {
            return String((parts[0].prefix(1) + parts[1].prefix(1))).uppercased()
        }
        if let first = parts.first {
            return String(first.prefix(2)).uppercased()
        }
        return "?"
    }

    private var statusPillView: some View {
        let pill = session.statusPill
        let fg: Color = {
            switch pill.tone {
            case .info: return ClarityTokens.Colors.textSecondary
            case .warning: return ClarityTokens.Colors.warning
            case .danger: return ClarityTokens.Colors.danger
            }
        }()
        return HStack(spacing: 5) {
            ClarityIconView(pill.icon, size: 13, lineWidth: 1.75)
            Text(pill.label)
                .font(ClarityTokens.Typography.badge.font.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(fg)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
    }

    // MARK: - Inline 36 pt Banner

    private func inlineBanner(_ banner: MemoBannerPresentation) -> some View {
        let tint: Color = {
            switch banner.severity {
            case .info: return ClarityTokens.Colors.accent
            case .warning: return ClarityTokens.Colors.warning
            case .danger: return ClarityTokens.Colors.danger
            }
        }()
        return HStack(spacing: ClarityTokens.Space.s8) {
            ClarityIconView(.statusAlert, size: 14, lineWidth: 1.75)
                .foregroundStyle(tint)
            Text(banner.message)
                .font(ClarityTokens.Typography.caption.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if let primary = banner.primaryAction {
                bannerActionButton(primary, isPrimary: true)
            }
            if let secondary = banner.secondaryAction {
                bannerActionButton(secondary, isPrimary: false)
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(minHeight: ClarityTokens.Layout.docBannerHeight)
        .padding(.vertical, 4)
        .background(tint.opacity(0.10))
    }

    private func bannerActionButton(_ action: MemoBannerAction, isPrimary: Bool) -> some View {
        Button(action.label) {
            if action == .exportMine {
                exportMarkdownFile()
            } else {
                session.handleBannerAction(action)
            }
        }
        .buttonStyle(.plain)
        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
        .foregroundStyle(isPrimary ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            ClarityTokens.Colors.surfaceCanvas.opacity(0.85),
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    // MARK: - Find Bar

    private var findBar: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            ClarityIconView(.actionSearch, size: 14, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.textTertiary)
            TextField(ClarityStrings.memoFind, text: $session.findQuery)
                .textFieldStyle(.plain)
                .font(ClarityTokens.Typography.secondary.font)
            if !session.findQuery.isEmpty {
                Button {
                    session.findQuery = ""
                } label: {
                    ClarityIconView(.actionClose, size: 12, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                }
                .buttonStyle(.plain)
            }
            Button {
                session.findQuery = ""
                session.showFindBar = false
            } label: {
                Text("Done")
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: 36)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    // MARK: - Main Scrollable Flow Canvas (680 pt measure)

    private var editorScrollCanvas: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
                if session.isOpening && session.snapshot.segments.isEmpty {
                    HStack(spacing: ClarityTokens.Space.s8) {
                        ProgressView().controlSize(.small)
                        Text(ClarityStrings.docOpening)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    .padding(.top, ClarityTokens.Space.s24)
                } else {
                    // R3 #5: Use ONE ForEach with a stable segment 0 identity when empty so typing
                    // the first character in a brand-new Memo never recreates the text view or drops focus.
                    let displayedSegments: [MemoSegment] = session.snapshot.segments.isEmpty
                        ? [.flow(flow: MemoFlow(text: "", paragraphs: []))]
                        : session.snapshot.segments
                    let segmentCount = displayedSegments.count
                    ForEach(Array(displayedSegments.enumerated()), id: \.offset) { segIdx, segment in
                        switch segment {
                        case let .flow(flow):
                            MemoFlowTextView(
                                segmentIndex: UInt32(segIdx),
                                cellIndex: nil,
                                isLastSegment: segIdx == segmentCount - 1,
                                flow: flow,
                                revision: session.snapshot.revision,
                                collaborators: session.snapshot.collaborators,
                                isEditable: session.canEdit,
                                findQuery: session.findQuery,
                                pendingScrollSelection: session.pendingScrollToSelection,
                                onMutateText: { start, end, text in
                                    session.applyTextMutation(
                                        segment: UInt32(segIdx),
                                        cell: nil,
                                        startOffset: start,
                                        endOffset: end,
                                        replacement: text
                                    )
                                },
                                onSelectionChanged: { sel in
                                    session.updateSelection(sel)
                                },
                                onSlashTriggered: {
                                    session.slashQuery = ""
                                    session.showSlashMenu = true
                                },
                                onClearPendingScroll: {
                                    session.pendingScrollToSelection = nil
                                }
                            )
                        case let .table(_, cells):
                            MemoTableSegmentView(
                                segmentIndex: UInt32(segIdx),
                                cells: cells,
                                revision: session.snapshot.revision,
                                collaborators: session.snapshot.collaborators,
                                isEditable: session.canEdit,
                                findQuery: session.findQuery,
                                pendingScrollSelection: session.pendingScrollToSelection,
                                onMutateText: { cellIdx, start, end, text in
                                    session.applyTextMutation(
                                        segment: UInt32(segIdx),
                                        cell: cellIdx,
                                        startOffset: start,
                                        endOffset: end,
                                        replacement: text
                                    )
                                },
                                onSelectionChanged: { sel in
                                    session.updateSelection(sel)
                                },
                                onClearPendingScroll: {
                                    session.pendingScrollToSelection = nil
                                }
                            )
                        }
                    }
                }
            }
            .frame(maxWidth: ClarityTokens.Layout.textMeasure, alignment: .leading)
            .padding(.horizontal, ClarityTokens.Space.s24)
            .padding(.top, (session.canEdit && (session.showFormatPalette || hasNonEmptySelection)) ? 56 : ClarityTokens.Space.s20)
            .padding(.bottom, ClarityTokens.Space.s20)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Single Floating Formatting Palette

    private var floatingFormatPaletteButtons: some View {
        HStack(spacing: 4) {
            formatButton(.memoUndo, help: ClarityStrings.docUndo, disabled: !session.snapshot.canUndo) {
                session.undo()
            }
            formatButton(.memoRedo, help: ClarityStrings.docRedo, disabled: !session.snapshot.canRedo) {
                session.redo()
            }
            paletteDivider
            formatButton(.memoBold, help: ClarityStrings.memoBold) {
                session.toggleMark(.bold)
            }
            formatButton(.memoItalic, help: ClarityStrings.memoItalic) {
                session.toggleMark(.italic)
            }
            formatButton(.memoUnderline, help: ClarityStrings.memoUnderline) {
                session.toggleMark(.underline)
            }
            formatButton(.memoStrikethrough, help: ClarityStrings.memoStrikethrough) {
                session.toggleMark(.strike)
            }
            formatButton(.memoCode, help: ClarityStrings.memoInlineCode) {
                session.toggleMark(.code)
            }
            formatButton(.memoHighlight, help: ClarityStrings.memoHighlight) {
                session.toggleMark(.highlight)
            }
            formatButton(.messageLink, help: ClarityStrings.memoLink) {
                session.linkDraftUrl = ""
                session.linkDraftText = ""
                session.showLinkPopover = true
            }
            paletteDivider
            formatButton(.memoHeading, help: ClarityStrings.memoHeading) {
                session.insertBlock(.heading, headingLevel: 2)
            }
            formatButton(.memoBulletList, help: ClarityStrings.memoBulletList) {
                session.insertBlock(.bulletList)
            }
            formatButton(.memoNumberedList, help: ClarityStrings.memoNumberedList) {
                session.insertBlock(.orderedList)
            }
            formatButton(.memoQuote, help: ClarityStrings.memoQuote) {
                session.insertBlock(.blockquote)
            }
            formatButton(.memoCodeBlock, help: ClarityStrings.memoCodeBlock) {
                session.insertBlock(.codeBlock)
            }
            formatButton(.memoDivider, help: ClarityStrings.memoDivider) {
                session.insertBlock(.divider)
            }
            formatButton(.memoTable, help: ClarityStrings.memoTable) {
                session.insertBlock(.table)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var floatingFormatPalette: some View {
        Group {
            #if os(macOS)
            floatingFormatPaletteButtons
                .fixedSize()
            #else
            ScrollView(.horizontal, showsIndicators: false) {
                floatingFormatPaletteButtons
            }
            .fixedSize(horizontal: false, vertical: true)
            #endif
        }
        .background(
            ClarityTokens.Colors.surfaceOverlay,
            in: Capsule(style: .circular)
        )
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(
            color: ClarityTokens.Elevation.e1.color,
            radius: ClarityTokens.Elevation.e1.radius,
            x: ClarityTokens.Elevation.e1.x,
            y: ClarityTokens.Elevation.e1.y
        )
        .padding(.horizontal, ClarityTokens.Space.s16)
    }

    private var paletteDivider: some View {
        Rectangle()
            .fill(ClarityTokens.Colors.separator)
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
    }

    private func formatButton(
        _ icon: ClarityIcon,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ClarityIconView(icon, size: 15, lineWidth: 1.75)
                .foregroundStyle(disabled ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.textPrimary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: - Popovers (Presence, Slash Commands, Link)

    private var presencePopover: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            Text(
                ClarityStrings.docPeopleHere.replacingOccurrences(
                    of: "{count}",
                    with: "\(session.snapshot.collaborators.count)"
                )
            )
            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
            .foregroundStyle(ClarityTokens.Colors.textSecondary)

            ForEach(session.snapshot.collaborators, id: \.clientId) { collab in
                HStack(spacing: ClarityTokens.Space.s8) {
                    Circle()
                        .fill(MemoFlowRenderer.color(fromHex: collab.color, isDark: colorScheme == .dark))
                        .frame(width: 10, height: 10)
                    Text(collab.name)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Spacer()
                    if collab.selection != nil {
                        Button(ClarityStrings.docJumpToCursor) {
                            session.jumpToCollaborator(collab)
                            showPresencePopover = false
                        }
                        .buttonStyle(.plain)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    }
                }
            }
        }
        .padding(ClarityTokens.Space.s12)
        .frame(minWidth: 230)
    }

    private struct SlashItem: Identifiable {
        let id: String
        let title: String
        let icon: ClarityIcon
        let kind: MemoNodeKind
        let level: UInt32?
    }

    private var slashItems: [SlashItem] {
        let all: [SlashItem] = [
            SlashItem(id: "p", title: ClarityStrings.memoStyleText, icon: .docMemo, kind: .paragraph, level: nil),
            SlashItem(id: "h1", title: ClarityStrings.memoStyleHeading.replacingOccurrences(of: "{level}", with: "1"), icon: .memoHeading, kind: .heading, level: 1),
            SlashItem(id: "h2", title: ClarityStrings.memoStyleHeading.replacingOccurrences(of: "{level}", with: "2"), icon: .memoHeading, kind: .heading, level: 2),
            SlashItem(id: "h3", title: ClarityStrings.memoStyleHeading.replacingOccurrences(of: "{level}", with: "3"), icon: .memoHeading, kind: .heading, level: 3),
            SlashItem(id: "ul", title: ClarityStrings.memoBulletList, icon: .memoBulletList, kind: .bulletList, level: nil),
            SlashItem(id: "ol", title: ClarityStrings.memoNumberedList, icon: .memoNumberedList, kind: .orderedList, level: nil),
            SlashItem(id: "q", title: ClarityStrings.memoQuote, icon: .memoQuote, kind: .blockquote, level: nil),
            SlashItem(id: "code", title: ClarityStrings.memoCodeBlock, icon: .memoCodeBlock, kind: .codeBlock, level: nil),
            SlashItem(id: "hr", title: ClarityStrings.memoDivider, icon: .memoDivider, kind: .divider, level: nil),
            SlashItem(id: "tbl", title: ClarityStrings.memoTable, icon: .memoTable, kind: .table, level: nil),
        ]
        let q = session.slashQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.title.lowercased().contains(q) }
    }

    private var slashCommandPopover: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            TextField(ClarityStrings.memoSlashHint, text: $session.slashQuery)
                .textFieldStyle(.roundedBorder)
                .font(ClarityTokens.Typography.secondary.font)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(slashItems) { item in
                        Button {
                            session.insertBlock(item.kind, headingLevel: item.level, stripTriggerSlash: true)
                            session.showSlashMenu = false
                        } label: {
                            HStack(spacing: ClarityTokens.Space.s8) {
                                ClarityIconView(item.icon, size: 14, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                Text(item.title)
                                    .font(ClarityTokens.Typography.secondary.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                Spacer()
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(ClarityTokens.Space.s12)
        .frame(width: 240)
    }

    private var linkPopover: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            Text(ClarityStrings.memoLink)
                .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
            TextField(ClarityStrings.memoLinkUrl, text: $session.linkDraftUrl)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button(ClarityStrings.memoLinkRemove) {
                    session.toggleMark(.link, href: nil, enabled: false)
                    session.showLinkPopover = false
                }
                .buttonStyle(.plain)
                .foregroundStyle(ClarityTokens.Colors.danger)
                Spacer()
                Button(ClarityStrings.docOpen) {
                    let href = session.linkDraftUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !href.isEmpty {
                        session.toggleMark(.link, href: href, enabled: true)
                    }
                    session.showLinkPopover = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(session.linkDraftUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(ClarityTokens.Space.s12)
        .frame(width: 280)
    }

    private func toastPill(_ message: String) -> some View {
        Text(message)
            .font(ClarityTokens.Typography.caption.font.weight(.medium))
            .foregroundStyle(ClarityTokens.Colors.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1))
            .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
            .onTapGesture {
                session.toastMessage = nil
            }
    }

    // MARK: - Memo-Scoped Keyboard Shortcuts

    private var memoScopedShortcutTriggers: some View {
        Group {
            Button("") { session.toggleMark(.bold) }
                .keyboardShortcut("b", modifiers: .command)
            Button("") { session.toggleMark(.italic) }
                .keyboardShortcut("i", modifiers: .command)
            Button("") { session.toggleMark(.underline) }
                .keyboardShortcut("u", modifiers: .command)
            Button("") { session.toggleMark(.strike) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            Button("") { session.toggleMark(.code) }
                .keyboardShortcut("e", modifiers: .command)
            Button("") { session.toggleMark(.highlight) }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Button("") {
                session.linkDraftUrl = ""
                session.showLinkPopover = true
            }
            .keyboardShortcut("k", modifiers: .command)
            Button("") { session.showFindBar = true }
                .keyboardShortcut("f", modifiers: .command)
            if !session.showFindBar && !session.isRenamingTitle {
                Button("") { session.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                Button("") { session.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            Button("") { exportPdfFile() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
        }
        .opacity(0)
        .allowsHitTesting(false)
    }

    // MARK: - Export & Close Helpers

    private func requestClose() {
        if session.requiresUnsavedCloseConfirmation {
            session.showUnsavedCloseAlert = true
        } else {
            session.closeWindowNow()
            performClose()
        }
    }

    private func performClose() {
        onClose?()
        // When docked inside the main Space Workbench, only close the split pane via `onClose`;
        // never call `dismiss()` or `hostWindow?.close()` on the main window.
        guard !isDocked else { return }
        #if os(macOS)
        // R3 #6: Actually close the pop-out NSWindow on "Discard & Close" and Delete instead of
        // leaving an empty window behind.
        bypassCloseConfirmation = true
        if let window = hostWindow {
            window.close()
        } else {
            dismiss()
        }
        #else
        dismiss()
        #endif
    }

    private func exportMarkdownFile() {
        guard let markdown = session.exportMarkdown() else { return }
        let safeName = sanitizedFilename(session.displayTitle, ext: "md")
        saveExportedData(Data(markdown.utf8), filename: safeName, contentType: .plainText)
    }

    private func exportPdfFile() {
        guard !isExportingPdf else { return }
        isExportingPdf = true
        Task { @MainActor in
            defer { isExportingPdf = false }
            guard let data = await session.exportPdf() else { return }
            let safeName = sanitizedFilename(session.displayTitle, ext: "pdf")
            saveExportedData(data, filename: safeName, contentType: .pdf)
        }
    }

    private func sanitizedFilename(_ title: String, ext: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = title.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let stem = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(stem.isEmpty ? "Memo" : stem).\(ext)"
    }

    private func saveExportedData(_ data: Data, filename: String, contentType: UTType) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [contentType]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                session.toastMessage = ClarityStrings.docExportFailed
            }
        }
        #else
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: tmp, options: .atomic)
            presentIOSShareSheet(url: tmp)
        } catch {
            session.toastMessage = ClarityStrings.docExportFailed
        }
        #endif
    }

    private func copyStringToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    #if os(iOS)
    private func presentIOSShareSheet(url: URL) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController
        else { return }
        var presenter = root
        while let presented = presenter.presentedViewController {
            presenter = presented
        }
        let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        activity.popoverPresentationController?.sourceView = presenter.view
        presenter.present(activity, animated: true)
    }
    #endif
}

#if os(macOS)
/// Intercepts the macOS window close button so unsaveable local edits prompt before closing
/// (`WP-COLLAB-1b` unsaved-close contract) and normal closes invoke `closeWindowNow()`.
private struct MemoWindowCloseInterceptor: NSViewRepresentable {
    let onAttachWindow: (NSWindow) -> Void
    let shouldConfirmClose: () -> Bool
    let onNeedsConfirmation: () -> Void
    let onConfirmedClose: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onAttachWindow: onAttachWindow,
            shouldConfirmClose: shouldConfirmClose,
            onNeedsConfirmation: onNeedsConfirmation,
            onConfirmedClose: onConfirmedClose
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onAttachWindow = onAttachWindow
        context.coordinator.shouldConfirmClose = shouldConfirmClose
        context.coordinator.onNeedsConfirmation = onNeedsConfirmation
        context.coordinator.onConfirmedClose = onConfirmedClose
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        var onAttachWindow: (NSWindow) -> Void
        var shouldConfirmClose: () -> Bool
        var onNeedsConfirmation: () -> Void
        var onConfirmedClose: () -> Void
        private weak var attachedWindow: NSWindow?
        private weak var previousDelegate: (any NSWindowDelegate)?
        private var didConfirmClose = false

        init(
            onAttachWindow: @escaping (NSWindow) -> Void,
            shouldConfirmClose: @escaping () -> Bool,
            onNeedsConfirmation: @escaping () -> Void,
            onConfirmedClose: @escaping () -> Void
        ) {
            self.onAttachWindow = onAttachWindow
            self.shouldConfirmClose = shouldConfirmClose
            self.onNeedsConfirmation = onNeedsConfirmation
            self.onConfirmedClose = onConfirmedClose
        }

        func attach(to window: NSWindow?) {
            guard let window, attachedWindow !== window else { return }
            if window.delegate !== self {
                previousDelegate = window.delegate
                window.delegate = self
            }
            attachedWindow = window
            didConfirmClose = false
            onAttachWindow(window)
        }

        func detach() {
            if let window = attachedWindow, window.delegate === self {
                window.delegate = previousDelegate
            }
            attachedWindow = nil
            previousDelegate = nil
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            if shouldConfirmClose() {
                onNeedsConfirmation()
                return false
            }
            return previousDelegate?.windowShouldClose?(sender) ?? true
        }

        func windowWillClose(_ notification: Notification) {
            if !didConfirmClose {
                didConfirmClose = true
                onConfirmedClose()
            }
            previousDelegate?.windowWillClose?(notification)
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if super.responds(to: aSelector) {
                return true
            }
            return previousDelegate?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let previousDelegate, previousDelegate.responds(to: aSelector) {
                return previousDelegate
            }
            return super.forwardingTarget(for: aSelector)
        }
    }
}
#endif
