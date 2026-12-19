import AlkemioFFI
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Telegram-pure flat Conversations sidebar (280–320px): Search trigger, filter pills
/// (`All | Unread | DM | Groups`), pinned rooms, inline red `Draft:` indicator, and muted vs.
/// accented unread badges.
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

    public var body: some View {
        VStack(spacing: 0) {
            // Search bar & Quick Switcher trigger
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    TextField("Search chats (⌘K)", text: $localFilterQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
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
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

                Button {
                    store.showNewChatSheet = true
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("New Chat or Group")
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .onAppear {
                // Prevent macOS from auto-focusing the sidebar search field at launch, which
                // spawns macOS 27's floating AutoFill/Suggestions `SPRoundedWindow` overlay.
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

            // Telegram-style folder/filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ChatFilterTab.allCases) { tab in
                        let selected = store.selectedFilter == tab
                        Button {
                            store.selectFilter(tab)
                        } label: {
                            Text(tab.title)
                                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    selected ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.bottom, 8)

            Divider()

            if filteredRooms.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                    Text(localFilterQuery.isEmpty ? "No conversations yet" : "No matching chats")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    if localFilterQuery.isEmpty {
                        Button("Start a Conversation") {
                            store.showNewChatSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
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
                            .contextMenu {
                                let hasUnread = room.unreadCount > 0 || room.isMarkedUnread
                                Button(hasUnread ? "Mark as Read" : "Mark as Unread") {
                                    Task {
                                        await store.setMarkedUnread(
                                            roomId: room.id,
                                            markedUnread: !hasUnread
                                        )
                                    }
                                }
                                Divider()
                                Button(room.isMuted ? "Unmute Notifications" : "Mute Notifications") {
                                    Task {
                                        await store.setMuted(roomId: room.id, muted: !room.isMuted)
                                    }
                                }
                                Button(room.isPinned ? "Unpin" : "Pin to Top") {
                                    Task {
                                        await store.setPinned(roomId: room.id, pinned: !room.isPinned)
                                    }
                                }
                                Button(room.isArchived ? "Unarchive" : "Archive") {
                                    Task {
                                        await store.setArchived(
                                            roomId: room.id,
                                            archived: !room.isArchived
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
            }
        }
        .frame(minWidth: 260, idealWidth: 296, maxWidth: 340)
        .background(Color.primary.opacity(0.02))
    }
}

private struct ChatListRowView: View {
    let room: FfiRoomSummary
    let isSelected: Bool
    let hasActiveCall: Bool
    let store: MessengerStore

    var body: some View {
        HStack(spacing: 10) {
            AvatarView(
                monogram: room.avatarMonogram,
                colorIndex: room.avatarColorIndex,
                avatarMxc: store.roomAvatarMxc(for: room),
                size: 42,
                store: store
            )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    if room.kind == .group {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
                    }
                    Text(room.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? .white : .primary)

                    if room.isVirtualContributor {
                        HStack(spacing: 2) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("AI")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(isSelected ? .white : Color.purple)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            isSelected ? Color.white.opacity(0.22) : Color.purple.opacity(0.14),
                            in: Capsule()
                        )
                    }

                    if room.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(isSelected ? .white.opacity(0.75) : .secondary)
                    }

                    Spacer(minLength: 4)

                    if let ts = room.lastMessageTsMs {
                        Text(formatCompactTimestamp(ts))
                            .font(.system(size: 11))
                            .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
                    }
                }

                HStack(spacing: 6) {
                    previewText
                        .font(.system(size: 12.5))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if hasActiveCall {
                        Image(systemName: "phone.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.green, in: Capsule())
                    }

                    if room.highlightCount > 0 {
                        Text("@")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.accentColor, in: Capsule())
                    }

                    if room.unreadCount > 0 {
                        Text(room.unreadCount > 99 ? "99+" : "\(room.unreadCount)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.accentColor : .white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                isSelected
                                    ? Color.white
                                    : (room.isMuted ? Color.secondary.opacity(0.55) : Color.accentColor),
                                in: Capsule()
                            )
                    } else if room.isMarkedUnread {
                        Circle()
                            .fill(
                                isSelected
                                    ? Color.white
                                    : (room.isMuted ? Color.secondary.opacity(0.55) : Color.accentColor)
                            )
                            .frame(width: 9, height: 9)
                            .help("Marked as unread")
                    } else if room.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(isSelected ? .white.opacity(0.8) : .secondary)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            isSelected ? Color.accentColor : Color.clear,
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var previewText: some View {
        if let typing = store.typingIndicatorText(for: room) {
            Text(typing)
                .fontWeight(.medium)
                .foregroundStyle(isSelected ? Color.white.opacity(0.95) : Color.accentColor)
        } else if let draft = room.draftText, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(spacing: 3) {
                Text("Draft:")
                    .fontWeight(.medium)
                    .foregroundStyle(isSelected ? .white : .red)
                Text(draft)
                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
            }
        } else if let preview = room.lastMessagePreview, !preview.isEmpty {
            Text(preview)
                .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
        } else {
            Text("No messages yet")
                .italic()
                .foregroundStyle(isSelected ? Color.white.opacity(0.7) : Color.secondary.opacity(0.65))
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
