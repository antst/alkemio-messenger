import AlkemioFFI
import SwiftUI

/// Elevated in-window `⌘K` Quick Switcher overlay powered by Rust `quickSwitcherSearch`.
///
/// Ranks BOTH matching Chats and Custom/Built-in Folders with ↑↓ keyboard navigation, `↵` open,
/// `Esc` dismiss, and full-message search fallback.
public struct QuickSwitcherView: View {
    @Bindable var store: MessengerStore
    public let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIndex: Int = 0
    @State private var results: [FfiQuickSwitcherItem] = []
    @FocusState private var isInputFocused: Bool

    public init(store: MessengerStore, onDismiss: @escaping () -> Void = {}) {
        self.store = store
        self.onDismiss = onDismiss
    }

    private var chatItems: [FfiQuickSwitcherItem] {
        results.filter { $0.kind == .chat }
    }

    private var folderItems: [FfiQuickSwitcherItem] {
        results.filter { $0.kind == .folder }
    }

    private var orderedItems: [FfiQuickSwitcherItem] {
        chatItems + folderItems
    }

    private func refreshResults() {
        results = store.quickSwitcherSearch(query: query, limit: 16)
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Search input header
            HStack(spacing: 10) {
                ClarityIconView(.actionSearch, size: 17, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                TextField(ClarityStrings.quickSwitcherPlaceholder, text: $query)
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .focused($isInputFocused)
                    .onSubmit {
                        activateSelectedOrSearch()
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        selectedIndex = 0
                    } label: {
                        ClarityIconView(.actionClose, size: 13, lineWidth: 2)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !chatItems.isEmpty {
                        sectionHeader(query.isEmpty ? ClarityStrings.quickSwitcherRecent : ClarityStrings.quickSwitcherChats)
                        ForEach(Array(chatItems.enumerated()), id: \.element.id) { idx, item in
                            switcherRow(item: item, isSelected: selectedIndex == idx) {
                                activate(item)
                            }
                        }
                    }

                    if !folderItems.isEmpty {
                        sectionHeader(ClarityStrings.quickSwitcherFolders)
                            .padding(.top, chatItems.isEmpty ? 0 : 8)
                        ForEach(Array(folderItems.enumerated()), id: \.element.id) { offset, item in
                            let globalIndex = chatItems.count + offset
                            switcherRow(item: item, isSelected: selectedIndex == globalIndex) {
                                activate(item)
                            }
                        }
                    }

                    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        Divider().padding(.vertical, 6)
                        Button {
                            runGlobalMessageSearch(trimmed)
                        } label: {
                            HStack(spacing: 10) {
                                ClarityIconView(.actionSearch, size: 15, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                    .frame(width: 28, height: 28)
                                    .background(ClarityTokens.Colors.surfaceSelected, in: Circle())
                                Text(ClarityStrings.format(ClarityStrings.quickSwitcherSearchMessages, ["query": trimmed]))
                                    .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
            }
            .frame(maxHeight: 460)

            Divider()

            // Footer keyboard hint
            HStack {
                Text(ClarityStrings.quickSwitcherFooterHint)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(ClarityTokens.Colors.surfaceSidebar.opacity(0.6))
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(width: 640)
        #endif
        .background(
            ClarityTokens.Colors.surfaceOverlay,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(
            color: ClarityTokens.Elevation.e2.color,
            radius: ClarityTokens.Elevation.e2.radius,
            x: ClarityTokens.Elevation.e2.x,
            y: ClarityTokens.Elevation.e2.y
        )
        .onKeyPress(.upArrow) {
            moveSelection(delta: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            moveSelection(delta: 1)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onAppear {
            refreshResults()
            isInputFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
            refreshResults()
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(ClarityTokens.Typography.caption.font)
            .foregroundStyle(ClarityTokens.Colors.textTertiary)
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }

    private func switcherRow(
        item: FfiQuickSwitcherItem,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if item.kind == .folder {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised)
                            .frame(width: 28, height: 28)
                        if let emoji = item.iconEmoji, !emoji.isEmpty {
                            Text(emoji).font(.system(size: 14))
                        } else {
                            ClarityIconView(.actionFolder, size: 14, lineWidth: 1.75)
                                .foregroundStyle(ClarityTokens.Colors.accent)
                        }
                    }
                } else {
                    AvatarView(
                        monogram: item.avatarMonogram,
                        colorIndex: item.avatarColorIndex,
                        avatarMxc: item.avatarMxc,
                        size: 28,
                        store: store
                    )
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if item.unreadCount > 0 {
                    ClarityCountBadge(count: Int(item.unreadCount), isMuted: item.isMuted)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func moveSelection(delta: Int) {
        let count = orderedItems.count
        guard count > 0 else { return }
        selectedIndex = (selectedIndex + delta + count) % count
    }

    private func activateSelectedOrSearch() {
        let items = orderedItems
        if items.indices.contains(selectedIndex) {
            activate(items[selectedIndex])
        } else {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                runGlobalMessageSearch(trimmed)
            }
        }
    }

    private func activate(_ item: FfiQuickSwitcherItem) {
        switch item.kind {
        case .chat:
            store.selectRoom(item.id)
        case .folder:
            if let summary = store.chatFolders.first(where: { $0.folder.id == item.id }) {
                store.selectFolder(summary)
            }
        }
        onDismiss()
    }

    private func runGlobalMessageSearch(_ trimmed: String) {
        store.searchQuery = trimmed
        store.inspectorMode = .search
        Task { await store.runMessageSearch(term: trimmed, scopedToCurrentRoom: false) }
        onDismiss()
    }
}
