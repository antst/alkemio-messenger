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

    private struct FolderChipDragState: Equatable {
        let folderId: String
        let translationX: CGFloat
    }

    @Bindable var store: MessengerStore
    @State private var pendingDeleteFolder: FfiChatFolderSummary?
    @State private var dropTargetedFolderId: String?
    @GestureState private var activeDrag: FolderChipDragState? = nil
    @State private var dragTargetFolderId: String?
    @State private var chipFramesById: [String: CGRect] = [:]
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

    /// Pure deterministic hit-test helper mapping a horizontal drag X coordinate in the folder strip
    /// content coordinate space to the target folder ID across ALL visible folders (built-in + custom).
    public static func targetFolderId(
        forDragX dragX: CGFloat,
        orderedIds: [String],
        framesById: [String: CGRect]
    ) -> String? {
        let laidOut: [(id: String, frame: CGRect)] = orderedIds.compactMap { id in
            guard let frame = framesById[id], frame.width > 0 else { return nil }
            return (id: id, frame: frame)
        }
        guard let first = laidOut.first, let last = laidOut.last else { return nil }
        if dragX <= first.frame.minX {
            return first.id
        }
        if dragX >= last.frame.maxX {
            return last.id
        }
        if let direct = laidOut.first(where: { dragX >= $0.frame.minX && dragX <= $0.frame.maxX }) {
            return direct.id
        }
        // Dragging over a 5pt inter-chip gap: snap to the chip whose edge is closest.
        return laidOut.min(by: {
            let d0 = min(abs($0.frame.minX - dragX), abs($0.frame.maxX - dragX))
            let d1 = min(abs($1.frame.minX - dragX), abs($1.frame.maxX - dragX))
            return d0 < d1
        })?.id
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
                    .coordinateSpace(name: "folder-strip-content")
                    .padding(.leading, 12)
                    .padding(.trailing, 18)
                    .padding(.vertical, 2)
                    .onPreferenceChange(FolderChipFramesKey.self) { frames in
                        chipFramesById = frames
                    }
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
                #if os(iOS)
                overflowMenu
                #else
                if displayedFolders.count > 4 {
                    overflowMenu
                }
                #endif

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
        let folderId = summary.folder.id
        let isSelected = store.isFolderSelected(summary)
        let isDragging = (activeDrag?.folderId == folderId)
        let isReorderTarget = (activeDrag != nil && dragTargetFolderId == folderId && !isDragging)
        let isDropTargeted = (dropTargetedFolderId == folderId) || isReorderTarget
        let title = Self.displayTitle(for: summary.folder)
        let showUnread = summary.folder.kind != .all
            && summary.folder.showsUnreadCount
            && (summary.unreadChatCount > 0 || summary.mutedUnreadChatCount > 0)
        let badgeCount = summary.unreadChatCount > 0 ? summary.unreadChatCount : summary.mutedUnreadChatCount
        let isMutedBadge = summary.unreadChatCount == 0 && summary.mutedUnreadChatCount > 0

        let reorderGesture = LongPressGesture(minimumDuration: 0.25)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("folder-strip-content")))
            .updating($activeDrag) { value, state, _ in
                if case .second(true, let drag) = value {
                    if state?.folderId != folderId {
                        MobileHaptics.light()
                    }
                    state = FolderChipDragState(
                        folderId: folderId,
                        translationX: drag?.translation.width ?? 0
                    )
                }
            }
            .onChanged { value in
                if case .second(true, let drag) = value, let drag {
                    let nextTarget = Self.targetFolderId(
                        forDragX: drag.location.x,
                        orderedIds: displayedFolders.map(\.folder.id),
                        framesById: chipFramesById
                    )
                    if let nextTarget, nextTarget != dragTargetFolderId {
                        dragTargetFolderId = nextTarget
                        MobileHaptics.selection()
                    }
                }
            }
            .onEnded { value in
                let finalTarget: String?
                if case .second(true, let drag) = value, let drag {
                    finalTarget = Self.targetFolderId(
                        forDragX: drag.location.x,
                        orderedIds: displayedFolders.map(\.folder.id),
                        framesById: chipFramesById
                    ) ?? dragTargetFolderId
                } else {
                    finalTarget = nil
                }
                dragTargetFolderId = nil
                guard let targetId = finalTarget, folderId != targetId else { return }
                let allIds = store.chatFolders.isEmpty
                    ? displayedFolders.map(\.folder.id)
                    : store.chatFolders.map(\.folder.id)
                guard let reordered = Self.reorderedFolderIds(
                    allFolderIds: allIds,
                    movingId: folderId,
                    targetId: targetId
                ) else { return }
                Task {
                    await store.reorderChatFolders(orderedFolderIds: reordered)
                }
            }

        Button {
            guard activeDrag == nil else { return }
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
                        isReorderTarget
                            ? ClarityTokens.Colors.accent
                            : (isSelected || isDropTargeted
                                ? ClarityTokens.Colors.accent.opacity(0.45)
                                : ClarityTokens.Colors.separator),
                        lineWidth: isReorderTarget ? 1.75 : (isSelected || isDropTargeted ? 1 : 0.5)
                    )
            )
        }
        .buttonStyle(.plain)
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: FolderChipFramesKey.self,
                    value: [folderId: geo.frame(in: .named("folder-strip-content"))]
                )
            }
        )
        .scaleEffect(isDragging ? 1.06 : 1.0)
        .offset(x: isDragging ? (activeDrag?.translationX ?? 0) : 0)
        .shadow(color: isDragging ? Color.black.opacity(0.18) : .clear, radius: isDragging ? 6 : 0, y: isDragging ? 2 : 0)
        .zIndex(isDragging ? 10 : 0)
        .simultaneousGesture(reorderGesture)
        .onChange(of: activeDrag == nil) { _, ended in
            if ended {
                dragTargetFolderId = nil
            }
        }
        .dropDestination(for: String.self) { payloads, _ in
            defer {
                dropTargetedFolderId = nil
            }
            guard let first = payloads.first,
                  summary.folder.kind == .custom,
                  UUID(uuidString: first) != nil
            else { return false }
            Task {
                await store.setChatFolderMembership(
                    folderId: folderId,
                    roomUuid: first,
                    isMember: true
                )
            }
            return true
        } isTargeted: { targeted in
            if summary.folder.kind == .custom {
                dropTargetedFolderId = targeted ? folderId : (dropTargetedFolderId == folderId ? nil : dropTargetedFolderId)
            }
        }
        #if os(macOS)
        .contextMenu {
            if summary.folder.kind == .custom {
                Button(ClarityStrings.foldersEditFolder) {
                    store.folderEditorTarget = .edit(summary)
                }
            }
            if summary.unreadChatCount > 0 || summary.mutedUnreadChatCount > 0 {
                Button(ClarityStrings.foldersMarkAllRead) {
                    Task { await store.markFolderRead(folderId: folderId) }
                }
            }
            if summary.folder.kind == .custom {
                Divider()
                Button(ClarityStrings.foldersDeleteFolder, role: .destructive) {
                    pendingDeleteFolder = summary
                }
            }
        }
        #endif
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
                #if os(iOS)
                if let active = displayedFolders.first(where: { store.isFolderSelected($0) }) {
                    Divider()
                    if active.folder.kind == .custom {
                        Button(ClarityStrings.foldersEditFolder) {
                            store.folderEditorTarget = .edit(active)
                        }
                    }
                    if active.unreadChatCount > 0 || active.mutedUnreadChatCount > 0 {
                        Button(ClarityStrings.foldersMarkAllRead) {
                            Task { await store.markFolderRead(folderId: active.folder.id) }
                        }
                    }
                    if active.folder.kind == .custom {
                        Button(ClarityStrings.foldersDeleteFolder, role: .destructive) {
                            pendingDeleteFolder = active
                        }
                    }
                }
                #endif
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

private struct FolderChipFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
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
