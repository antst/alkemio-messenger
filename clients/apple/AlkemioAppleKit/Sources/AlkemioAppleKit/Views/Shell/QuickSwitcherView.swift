import AlkemioFFI
import SwiftUI

/// `⌘K` Quick Switcher overlay jumping across local DMs/Groups (and Spaces/Forums once enabled)
/// with instant keyboard navigation and server-side message search fallback.
public struct QuickSwitcherView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss
    @State private var query: String = ""

    public init(store: MessengerStore) {
        self.store = store
    }

    private var matchingRooms: [FfiRoomSummary] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return Array(store.rooms.prefix(12)) }
        return store.rooms.filter {
            $0.title.lowercased().contains(q)
                || ($0.topic?.lowercased().contains(q) ?? false)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Jump to conversation or search…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onSubmit {
                        if let first = matchingRooms.first {
                            store.selectRoom(first.id)
                            dismiss()
                        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            store.searchQuery = query
                            store.inspectorMode = .search
                            Task { await store.runMessageSearch(term: query, scopedToCurrentRoom: false) }
                            dismiss()
                        }
                    }
                Button("Esc") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
            .padding(14)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matchingRooms, id: \.id) { room in
                        Button {
                            store.selectRoom(room.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(
                                    monogram: room.avatarMonogram,
                                    colorIndex: room.avatarColorIndex,
                                    avatarMxc: store.roomAvatarMxc(for: room),
                                    size: 28,
                                    store: store
                                )
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(room.title)
                                        .font(.subheadline.weight(.medium))
                                    if let preview = room.lastMessagePreview {
                                        Text(preview)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                if room.unreadCount > 0 {
                                    Text("\(room.unreadCount)")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Divider().padding(.vertical, 6)
                        Button {
                            store.searchQuery = query
                            store.inspectorMode = .search
                            Task { await store.runMessageSearch(term: query, scopedToCurrentRoom: false) }
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "text.magnifyingglass")
                                    .foregroundStyle(Color.accentColor)
                                Text("Search all messages for “\(query)”")
                                    .font(.subheadline)
                                Spacer()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .frame(width: 480, height: 340)
    }
}
