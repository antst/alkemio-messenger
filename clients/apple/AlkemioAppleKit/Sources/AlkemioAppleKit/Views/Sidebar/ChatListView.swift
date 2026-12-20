import AlkemioFFI
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Modern Alkemio Clarity Conversations Sidebar (Slice 3 & 3b):
/// - Clean search bar & New Chat trigger
/// - Data-driven `FolderStripView` (built-in + user-defined custom folders)
/// - Crisp `60 pt` chat rows with `38 pt` avatar + live presence dot, structured preview precedence,
///   subtle `surfaceSelected` highlight (no harsh blue fill), drag-to-folder, and folder context menu.
public struct ChatListView: View {
    @Bindable var store: MessengerStore
    @State private var localFilterQuery: String = ""
    @FocusState private var isSearchFocused: Bool

    public init(store: MessengerStore) {
        self.store = store
    }

    private var filteredRooms: [FfiRoomSummary] {
        let query = localFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return store.rooms }
        return store.rooms.filter {
            $0.title.lowercased().contains(query)
                || ($0.lastMessagePreview?.lowercased().contains(query) ?? false)
        }
    }

    private var customFolders: [FfiChatFolderSummary] {
        store.chatFolders.filter { $0.folder.kind == .custom }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Sidebar header ("Chats" + New Chat)
            HStack(spacing: 8) {
                Text(ClarityStrings.navChats)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                Button {
                    store.showNewChatSheet = true
                } label: {
                    ClarityIconView(.actionNewChat, size: 15, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("\(ClarityStrings.chatlistNewChat) (⌘N)")
                .accessibilityLabel(ClarityStrings.chatlistNewChat)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            // Search bar with ⌘K Quick Switcher hint
            HStack(spacing: 7) {
                ClarityIconView(.actionSearch, size: 13.5, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                TextField(ClarityStrings.chatlistSearchPlaceholder, text: $localFilterQuery)
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .focused($isSearchFocused)
                    .autocorrectionDisabled(true)
                    .disableWritingToolsIfAvailable()
                    #if os(iOS)
                    .textContentType(.none)
                    #endif
                if !localFilterQuery.isEmpty {
                    Button {
                        localFilterQuery = ""
                    } label: {
                        ClarityIconView(.actionClose, size: 11, lineWidth: 2)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ClarityStrings.inspectorClose)
                } else {
                    Button {
                        store.showQuickSwitcher = true
                    } label: {
                        Text("⌘K")
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                ClarityTokens.Colors.surfaceCanvas,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r4, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r4, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Quick Switcher (⌘K)")
                    .accessibilityLabel("Quick Switcher")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 0.5)
            )
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .onAppear {
                isSearchFocused = false
                #if os(macOS)
                DispatchQueue.main.async {
                    if localFilterQuery.isEmpty,
                       let window = NSApp.keyWindow,
                       window.firstResponder is NSTextView
                    {
                        window.makeFirstResponder(nil)
                    }
                }
                #endif
            }

            // Data-driven Folder Strip (built-in + custom folders)
            FolderStripView(store: store)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            if filteredRooms.isEmpty {
                emptyFolderState
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filteredRooms, id: \.id) { room in
                            ChatListRowView(
                                room: room,
                                isSelected: store.selectedRoomId == room.id,
                                hasActiveCall: !room.activeCallParticipants.isEmpty
                                    || store.activeCall?.roomId == room.id
                                    || store.activeCallRoomIds.contains(room.id),
                                store: store
                            )
                            .onTapGesture {
                                store.selectRoom(room.id)
                            }
                            .draggable(room.id)
                            .contextMenu {
                                roomContextMenu(for: room)
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
                .accessibilityLabel(ClarityStrings.a11yChatList)
            }

            if store.callSurfaceMode == .minimizedCard, let activeSession = store.activeCall {
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
                MinimizedCallSidebarCard(session: activeSession, store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    @ViewBuilder
    private var emptyFolderState: some View {
        VStack(spacing: 10) {
            Spacer()
            ClarityIconView(store.selectedFolderId != nil ? .actionFolder : .navChats, size: 26, lineWidth: 1.5)
                .foregroundStyle(ClarityTokens.Colors.textTertiary)
            if store.selectedFolderId != nil && localFilterQuery.isEmpty {
                Text(ClarityStrings.foldersEmptyTitle)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Text(ClarityStrings.foldersEmptyBody)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20)
            } else {
                Text(localFilterQuery.isEmpty ? ClarityStrings.chatlistEmptyAll : ClarityStrings.composerNoOneFound)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                if localFilterQuery.isEmpty {
                    Button(ClarityStrings.chatlistEmptyAllCta) {
                        store.showNewChatSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func roomContextMenu(for room: FfiRoomSummary) -> some View {
        let hasUnread = room.unreadCount > 0 || room.isMarkedUnread
        Button(hasUnread ? "Mark as Read" : "Mark as Unread") {
            Task {
                await store.setMarkedUnread(roomId: room.id, markedUnread: !hasUnread)
            }
        }

        // Custom Folder assignment submenu
        Menu(ClarityStrings.foldersAddToFolder) {
            ForEach(customFolders, id: \.folder.id) { summary in
                let isMember = room.folderIds.contains(summary.folder.id)
                let label = FolderStripView.displayTitle(for: summary.folder)
                let prefix = summary.folder.iconEmoji.map { "\($0) " } ?? ""
                Button {
                    Task {
                        await store.setChatFolderMembership(
                            folderId: summary.folder.id,
                            roomUuid: room.id,
                            isMember: !isMember
                        )
                    }
                } label: {
                    if isMember {
                        Label("\(prefix)\(label)", systemImage: "checkmark")
                    } else {
                        Text("\(prefix)\(label)")
                    }
                }
            }
            if !customFolders.isEmpty {
                Divider()
            }
            Button(ClarityStrings.foldersNewFolder) {
                store.folderEditorTarget = .create
            }
        }

        Divider()

        Button(room.isMuted ? "Unmute Notifications" : "Mute Notifications") {
            Task { await store.setMuted(roomId: room.id, muted: !room.isMuted) }
        }
        Button(room.isPinned ? "Unpin" : "Pin to Top") {
            Task { await store.setPinned(roomId: room.id, pinned: !room.isPinned) }
        }
        Button(room.isArchived ? "Unarchive" : "Archive") {
            Task { await store.setArchived(roomId: room.id, archived: !room.isArchived) }
        }
    }
}

/// Modern `60 pt` Clarity Chat List Row with `38 pt` avatar + live presence dot, subtle
/// `surfaceSelected` highlight, structured preview precedence, and muted vs. accent badges.
public struct ChatListRowView: View {
    public let room: FfiRoomSummary
    public let isSelected: Bool
    public let hasActiveCall: Bool
    public let store: MessengerStore

    @State private var isHovered: Bool = false

    public init(
        room: FfiRoomSummary,
        isSelected: Bool,
        hasActiveCall: Bool,
        store: MessengerStore
    ) {
        self.room = room
        self.isSelected = isSelected
        self.hasActiveCall = hasActiveCall
        self.store = store
    }

    private var presenceColor: Color? {
        guard room.kind == .direct, !room.isVirtualContributor else { return nil }
        switch room.peerPresence {
        case .online: return ClarityTokens.Colors.success
        case .unavailable: return ClarityTokens.Colors.warning
        case .offline, nil: return nil
        }
    }

    public var body: some View {
        HStack(spacing: 11) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(
                    monogram: room.avatarMonogram,
                    colorIndex: room.avatarColorIndex,
                    avatarMxc: store.roomAvatarMxc(for: room),
                    size: ClarityTokens.Avatar.list,
                    store: store
                )
                if let dotColor = presenceColor {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 10, height: 10)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceSidebar,
                                    lineWidth: 2
                                )
                        )
                        .offset(x: 1, y: 1)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if room.kind == .group {
                        ClarityIconView(.peopleUsers, size: 11, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    Text(room.title)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)

                    if room.isVirtualContributor {
                        HStack(spacing: 2) {
                            ClarityIconView(.statusSparkles, size: 9, lineWidth: 1.75)
                            Text("AI")
                                .font(ClarityTokens.Typography.badge.font)
                        }
                        .foregroundStyle(ClarityTokens.Colors.ai)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(ClarityTokens.Colors.ai.opacity(0.14), in: Capsule(style: .circular))
                    }

                    if room.isMuted {
                        ClarityIconView(.actionMute, size: 10.5, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }

                    Spacer(minLength: 4)

                    if let ts = room.lastMessageTsMs {
                        Text(formatCompactTimestamp(ts))
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                }

                HStack(spacing: 6) {
                    previewText
                        .font(ClarityTokens.Typography.secondary.font)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if hasActiveCall {
                        HStack(spacing: 3) {
                            ClarityIconView(.callPhone, size: 9.5, lineWidth: 2)
                            Text("Live")
                                .font(ClarityTokens.Typography.badge.font)
                        }
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(ClarityTokens.Colors.success, in: Capsule(style: .circular))
                    }

                    if room.highlightCount > 0 {
                        Text("@")
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                            .padding(.horizontal, 5)
                            .frame(height: 18)
                            .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
                    }

                    if room.unreadCount > 0 {
                        ClarityCountBadge(count: Int(room.unreadCount), isMuted: room.isMuted)
                    } else if room.isMarkedUnread {
                        Circle()
                            .fill(room.isMuted ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.accent)
                            .frame(width: 8, height: 8)
                            .help("Marked as unread")
                    } else if room.isPinned {
                        ClarityIconView(.actionPin, size: 10.5, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 60)
        .background(
            isSelected
                ? ClarityTokens.Colors.surfaceSelected
                : (isHovered ? ClarityTokens.Colors.surfaceHover : Color.clear),
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private var remoteTypingText: String? {
        // Guard against self-typing if typingActorIds only contains myActorId
        if let myId = store.myActorId,
           !room.typingActorIds.isEmpty,
           room.typingActorIds.allSatisfy({ $0 == myId })
        {
            return nil
        }
        if !room.typingNames.isEmpty {
            let names = room.typingNames.prefix(2).joined(separator: ", ")
            return room.typingNames.count == 1
                ? "\(names) is \(ClarityStrings.chatlistTyping)"
                : "\(names) are \(ClarityStrings.chatlistTyping)"
        }
        return store.typingIndicatorText(for: room)
    }

    @ViewBuilder
    private var previewText: some View {
        if let typing = remoteTypingText {
            Text(typing)
                .fontWeight(.medium)
                .foregroundStyle(ClarityTokens.Colors.accent)
        } else if let draft = room.draftText, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(spacing: 3) {
                Text(ClarityStrings.chatlistDraftPrefix)
                    .fontWeight(.semibold)
                    .foregroundStyle(ClarityTokens.Colors.danger)
                Text(draft)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
        } else if let preview = room.lastMessagePreview, !preview.isEmpty {
            Text(preview)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
        } else if hasActiveCall {
            Text(ClarityStrings.chatlistInCall)
                .fontWeight(.medium)
                .foregroundStyle(ClarityTokens.Colors.success)
        } else {
            Text(ClarityStrings.timelineSayHello)
                .foregroundStyle(ClarityTokens.Colors.textTertiary)
        }
    }
}

private extension View {
    @ViewBuilder
    func disableWritingToolsIfAvailable() -> some View {
        if #available(macOS 15.0, iOS 18.0, *) {
            self.writingToolsBehavior(.disabled)
        } else {
            self
        }
    }
}
