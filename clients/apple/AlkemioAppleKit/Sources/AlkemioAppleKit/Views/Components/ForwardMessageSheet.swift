import AlkemioFFI
import SwiftUI

/// Telegram-style destination room picker sheet for forwarding a message (`5.7`).
public struct ForwardMessageSheet: View {
    public let item: FfiTimelineItem
    public let store: MessengerStore
    public let onDismiss: () -> Void

    @State private var searchQuery: String = ""
    @State private var forwardingToRoomId: String?

    public init(
        item: FfiTimelineItem,
        store: MessengerStore,
        onDismiss: @escaping () -> Void
    ) {
        self.item = item
        self.store = store
        self.onDismiss = onDismiss
    }

    private var candidateRooms: [FfiRoomSummary] {
        let base = store.allForwardableRooms
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.title.lowercased().contains(q) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Forward Message")
                    .font(.headline)
                Spacer()
                Button("Cancel") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // Compact preview of the message being forwarded
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor)
                    .frame(width: 3, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.displayName(for: item.senderId, fallback: item.senderName))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(item.mediaMxcUri != nil ? (item.mediaFilename ?? "Media attachment") : item.maskedPreviewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.system(size: 13))
                TextField("Search chats…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if candidateRooms.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("No matching conversations")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(candidateRooms, id: \.id) { room in
                            let isSendingHere = forwardingToRoomId == room.id
                            Button {
                                guard forwardingToRoomId == nil else { return }
                                forwardingToRoomId = room.id
                                Task {
                                    let ok = await store.forwardMessage(item, to: room.id)
                                    forwardingToRoomId = nil
                                    if ok {
                                        onDismiss()
                                    }
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    AvatarView(
                                        monogram: room.avatarMonogram,
                                        colorIndex: room.avatarColorIndex,
                                        avatarMxc: store.roomAvatarMxc(for: room),
                                        size: 32,
                                        store: store
                                    )
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(room.title)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(room.kind == .direct ? "Direct chat" : "Group chat")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if isSendingHere {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "arrowshape.turn.up.right")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(forwardingToRoomId != nil)
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                }
                #if os(iOS)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #else
                .frame(minHeight: 220, maxHeight: 340)
                #endif
            }
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(width: 360)
        #endif
    }
}
