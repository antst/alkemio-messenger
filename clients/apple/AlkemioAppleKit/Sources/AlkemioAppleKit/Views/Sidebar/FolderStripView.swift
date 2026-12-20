import AlkemioFFI
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Data-driven horizontal capsule Folder Strip per Alkemio Clarity Slice 3b.
///
/// Renders built-in folders (`All`, `People`, `Groups`, `Unread`) plus user-defined Custom Chat
/// Folders with optional emoji icon, per-folder unread count badges, drag-and-drop room assignment,
/// right-click folder management, overflow menu, `+` create trigger, and `⌘1`–`⌘9` shortcuts.
public struct FolderStripView: View {
    public static let folderDragPrefix = "alkemio-folder:"

    @Bindable var store: MessengerStore
    @State private var pendingDeleteFolder: FfiChatFolderSummary?
    @State private var dropTargetedFolderId: String?
    @State private var draggingFolderId: String?
    @State private var isScrolledFromLeading: Bool = false

    /// Pure deterministic reorder helper moving `movingId` to the position of `targetId` across
    /// all folders (built-ins + custom), preserving any hidden folders in their relative order.
    public static func reorderedFolderIds(
        allFolderIds: [String],
        movingId: String,
        targetId: String
    ) -> [String]? {
        guard movingId != targetId,
              let fromIdx = allFolderIds.firstIndex(of: movingId),
              let toIdx = allFolderIds.firstIndex(of: targetId)
        else {
            return nil
        }
        var updated = allFolderIds
        let moved = updated.remove(at: fromIdx)
        updated.insert(moved, at: toIdx)
        return updated
    }

    public init(store: MessengerStore) {
        self.store = store
    }

    private var displayedFolders: [FfiChatFolderSummary] {
        let visible = store.visibleChatFolders
        if !visible.isEmpty {
            return visible
        }
        return [
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "all", kind: .all, title: ClarityStrings.foldersAll, iconEmoji: nil, position: 0, isHidden: false, showsUnreadCount: false),
                chatCount: UInt32(store.rooms.count),
                unreadChatCount: store.badgeSummary.unreadChats,
                mutedUnreadChatCount: 0,
                mentionCount: store.badgeSummary.mentions
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "unread", kind: .unread, title: ClarityStrings.foldersUnread, iconEmoji: nil, position: 1, isHidden: false, showsUnreadCount: true),
                chatCount: 0, unreadChatCount: 0, mutedUnreadChatCount: 0, mentionCount: 0
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "people", kind: .people, title: ClarityStrings.foldersPeople, iconEmoji: nil, position: 2, isHidden: false, showsUnreadCount: true),
                chatCount: 0, unreadChatCount: 0, mutedUnreadChatCount: 0, mentionCount: 0
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "groups", kind: .groups, title: ClarityStrings.foldersGroups, iconEmoji: nil, position: 3, isHidden: false, showsUnreadCount: true),
                chatCount: 0, unreadChatCount: 0, mutedUnreadChatCount: 0, mentionCount: 0
            ),
        ]
    }

    /// True whenever any overflow folder beyond the first 3 chips has unread chats (spec §6.3).
    private var hasOverflowUnread: Bool {
        displayedFolders.dropFirst(3).contains { summary in
            summary.folder.showsUnreadCount && summary.unreadChatCount > 0
        }
    }

    public static func displayTitle(for folder: FfiChatFolder) -> String {
        if let customTitle = folder.title?.trimmingCharacters(in: .whitespacesAndNewlines), !customTitle.isEmpty {
            return customTitle
        }
        switch folder.kind {
        case .all: return ClarityStrings.foldersAll
        case .unread: return ClarityStrings.foldersUnread
        case .people: return ClarityStrings.foldersPeople
        case .groups: return ClarityStrings.foldersGroups
        case .custom: return ClarityStrings.foldersNewFolder
        }
    }

    public var body: some View {
        HStack(spacing: 4) {
            ScrollViewReader { scrollProxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(displayedFolders, id: \.folder.id) { summary in
                            folderChip(summary)
                                .id(summary.folder.id)
                        }
                    }
                    .padding(.leading, 12)
                    .padding(.trailing, 18)
                    .padding(.vertical, 2)
                    .background(
                        ZStack {
                            GeometryReader { geo in
                                Color.clear
                                    .preference(
                                        key: FolderStripLeadingOffsetKey.self,
                                        value: geo.frame(in: .named("folder-strip-scroll")).minX
                                    )
                            }
                            #if os(macOS)
                            FolderStripWheelScrollBridge()
                            #endif
                        }
                    )
                }
                .coordinateSpace(name: "folder-strip-scroll")
                .onPreferenceChange(FolderStripLeadingOffsetKey.self) { minX in
                    let scrolled = minX < -2
                    if scrolled != isScrolledFromLeading {
                        isScrolledFromLeading = scrolled
                    }
                }
                .onAppear {
                    if store.selectedFolderId != nil {
                        scrollProxy.scrollTo(store.activeFolderChipId, anchor: .center)
                    }
                }
                .onChange(of: store.activeFolderChipId) { _, newId in
                    withAnimation(ClarityTokens.Motion.fast) {
                        scrollProxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
            .mask(
                HStack(spacing: 0) {
                    if isScrolledFromLeading {
                        LinearGradient(
                            colors: [.clear, .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 16)
                    }
                    Rectangle().fill(Color.black)
                    LinearGradient(
                        colors: [.black, .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 16)
                }
            )

            HStack(spacing: 2) {
                if displayedFolders.count > 4 {
                    overflowMenu
                }

                Button {
                    store.folderEditorTarget = .create
                } label: {
                    ClarityIconView(.actionFolderPlus, size: 13.5, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(ClarityStrings.foldersNewFolder)
                .accessibilityLabel(ClarityStrings.foldersNewFolder)
            }
            .padding(.trailing, 10)
        }
        .padding(.bottom, 8)
        .background(
            // Hidden ⌘1–⌘9 folder switch shortcuts (disabled while Lightbox is open to avoid ⌘1 collision)
            Group {
                if store.lightboxMedia == nil {
                    ForEach(0..<9, id: \.self) { idx in
                        if let key = Character("\(idx + 1)").unicodeScalars.first.map({ KeyEquivalent(Character($0)) }) {
                            Button("") {
                                store.selectVisibleFolder(at: idx)
                            }
                            .keyboardShortcut(key, modifiers: .command)
                        }
                    }
                }
            }
            .opacity(0)
            .frame(width: 0, height: 0)
        )
        .confirmationDialog(
            ClarityStrings.foldersDeleteFolder,
            isPresented: Binding(
                get: { pendingDeleteFolder != nil },
                set: { if !$0 { pendingDeleteFolder = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(ClarityStrings.foldersDeleteFolder, role: .destructive) {
                if let target = pendingDeleteFolder {
                    pendingDeleteFolder = nil
                    Task { await store.deleteChatFolder(folderId: target.folder.id) }
                }
            }
            Button(ClarityStrings.signinCancel, role: .cancel) {
                pendingDeleteFolder = nil
            }
        } message: {
            Text(ClarityStrings.foldersDeleteFolderConfirm)
        }
    }

    @ViewBuilder
    private func folderChip(_ summary: FfiChatFolderSummary) -> some View {
        let isSelected = store.isFolderSelected(summary)
        let isDropTargeted = dropTargetedFolderId == summary.folder.id
        let title = Self.displayTitle(for: summary.folder)
        let showUnread = summary.folder.kind != .all
            && summary.folder.showsUnreadCount
            && (summary.unreadChatCount > 0 || summary.mutedUnreadChatCount > 0)
        let badgeCount = summary.unreadChatCount > 0 ? summary.unreadChatCount : summary.mutedUnreadChatCount
        let isMutedBadge = summary.unreadChatCount == 0 && summary.mutedUnreadChatCount > 0

        Button {
            store.selectFolder(summary)
        } label: {
            HStack(spacing: 5) {
                if let emoji = summary.folder.iconEmoji, !emoji.isEmpty {
                    Text(emoji)
                        .font(.system(size: 12))
                }
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                    .lineLimit(1)
                if showUnread && badgeCount > 0 {
                    Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundStyle(
                            isMutedBadge
                                ? ClarityTokens.Colors.textSecondary
                                : ClarityTokens.Colors.textOnAccent
                        )
                        .padding(.horizontal, 5)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(
                            isMutedBadge
                                ? ClarityTokens.Colors.separator
                                : ClarityTokens.Colors.accent,
                            in: Capsule(style: .circular)
                        )
                }
            }
            .padding(.horizontal, 10)
            #if os(iOS)
            .frame(height: 32)
            #else
            .frame(height: 26)
            #endif
            .background(
                isSelected || isDropTargeted
                    ? ClarityTokens.Colors.surfaceSelected
                    : ClarityTokens.Colors.surfaceRaised,
                in: Capsule(style: .circular)
            )
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(
                        isSelected || isDropTargeted
                            ? ClarityTokens.Colors.accent.opacity(0.45)
                            : ClarityTokens.Colors.separator,
                        lineWidth: isSelected || isDropTargeted ? 1 : 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .opacity(draggingFolderId == summary.folder.id ? 0.55 : 1.0)
        .scaleEffect(draggingFolderId == summary.folder.id ? 1.04 : 1.0)
        .draggable(Self.folderDragPrefix + summary.folder.id) {
            HStack(spacing: 5) {
                if let emoji = summary.folder.iconEmoji, !emoji.isEmpty {
                    Text(emoji).font(.system(size: 12))
                }
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.accent)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(ClarityTokens.Colors.surfaceSelected, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.accent.opacity(0.5), lineWidth: 1))
            .onAppear {
                draggingFolderId = summary.folder.id
                MobileHaptics.light()
            }
            .onDisappear {
                if draggingFolderId == summary.folder.id {
                    draggingFolderId = nil
                }
            }
        }
        .dropDestination(for: String.self) { payloads, _ in
            defer {
                draggingFolderId = nil
                dropTargetedFolderId = nil
            }
            guard let first = payloads.first else { return false }
            if first.hasPrefix(Self.folderDragPrefix) {
                let sourceFolderId = String(first.dropFirst(Self.folderDragPrefix.count))
                let allIds = store.chatFolders.isEmpty
                    ? displayedFolders.map(\.folder.id)
                    : store.chatFolders.map(\.folder.id)
                guard let reordered = Self.reorderedFolderIds(
                    allFolderIds: allIds,
                    movingId: sourceFolderId,
                    targetId: summary.folder.id
                ) else {
                    return false
                }
                MobileHaptics.selection()
                Task {
                    await store.reorderChatFolders(orderedFolderIds: reordered)
                }
                return true
            }
            guard summary.folder.kind == .custom,
                  UUID(uuidString: first) != nil
            else { return false }
            Task {
                await store.setChatFolderMembership(
                    folderId: summary.folder.id,
                    roomUuid: first,
                    isMember: true
                )
            }
            return true
        } isTargeted: { targeted in
            if summary.folder.kind == .custom {
                dropTargetedFolderId = targeted ? summary.folder.id : (dropTargetedFolderId == summary.folder.id ? nil : dropTargetedFolderId)
            }
        }
        .contextMenu {
            if summary.folder.kind == .custom {
                Button(ClarityStrings.foldersEditFolder) {
                    store.folderEditorTarget = .edit(summary)
                }
            }
            if summary.unreadChatCount > 0 || summary.mutedUnreadChatCount > 0 {
                Button(ClarityStrings.foldersMarkAllRead) {
                    Task { await store.markFolderRead(folderId: summary.folder.id) }
                }
            }
            if summary.folder.kind == .custom {
                Divider()
                Button(ClarityStrings.foldersDeleteFolder, role: .destructive) {
                    pendingDeleteFolder = summary
                }
            }
        }
        .accessibilityLabel(title)
    }

    private var overflowMenu: some View {
        ZStack {
            Menu {
                ForEach(displayedFolders, id: \.folder.id) { summary in
                    let title = Self.displayTitle(for: summary.folder)
                    let prefix = summary.folder.iconEmoji.map { "\($0) " } ?? ""
                    let suffix = summary.unreadChatCount > 0 ? " (\(summary.unreadChatCount))" : ""
                    Button("\(prefix)\(title)\(suffix)") {
                        store.selectFolder(summary)
                    }
                }
                Divider()
                Button(ClarityStrings.foldersNewFolder) {
                    store.folderEditorTarget = .create
                }
            } label: {
                Color.clear.frame(width: 24, height: 26)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 24, height: 26)

            ClarityIconView(.actionMore, size: 13.5, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .allowsHitTesting(false)

            if hasOverflowUnread {
                Circle()
                    .fill(ClarityTokens.Colors.accent)
                    .frame(width: 6, height: 6)
                    .offset(x: 7, y: -7)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 24, height: 26)
        .help(ClarityStrings.foldersMoreFolders)
        .accessibilityLabel(ClarityStrings.foldersMoreFolders)
    }
}

private struct FolderStripLeadingOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

#if os(macOS)
/// Translates vertical mouse-wheel scrolling over `FolderStripView` into smooth horizontal
/// scrolling of its enclosing `NSScrollView`, while preserving native trackpad horizontal swipes.
private struct FolderStripWheelScrollBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> WheelScrollBridgeNSView {
        WheelScrollBridgeNSView()
    }

    func updateNSView(_ nsView: WheelScrollBridgeNSView, context: Context) {}

    @MainActor
    final class WheelScrollBridgeNSView: NSView {
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installMonitorIfNeeded()
            } else {
                removeMonitor()
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        private func installMonitorIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self,
                      let window = self.window,
                      event.window === window,
                      let scrollView = self.enclosingScrollView
                else {
                    return event
                }
                let localPoint = scrollView.convert(event.locationInWindow, from: nil)
                guard scrollView.bounds.contains(localPoint) else {
                    return event
                }
                let dy = event.scrollingDeltaY
                let dx = event.scrollingDeltaX
                guard abs(dy) > abs(dx), abs(dy) > 0.01 else {
                    return event
                }
                guard let documentView = scrollView.documentView else {
                    return event
                }
                let clipView = scrollView.contentView
                let maxX = max(0, documentView.bounds.width - clipView.bounds.width)
                guard maxX > 0.5 else {
                    return event
                }
                let step = event.hasPreciseScrollingDeltas ? dy : dy * 14.0
                let currentX = clipView.bounds.origin.x
                let nextX = min(max(0, currentX - step), maxX)
                if abs(nextX - currentX) > 0.1 {
                    clipView.scroll(to: NSPoint(x: nextX, y: clipView.bounds.origin.y))
                    scrollView.reflectScrolledClipView(clipView)
                }
                return nil
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
#endif
