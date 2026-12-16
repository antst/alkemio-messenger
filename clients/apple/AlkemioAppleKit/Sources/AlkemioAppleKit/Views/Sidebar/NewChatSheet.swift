import AlkemioFFI
import SwiftUI

/// Modal sheet for starting a Direct Message (via Matrix user directory search)
/// or creating a new Group conversation.
public struct NewChatSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode: CreationMode = .direct
    @State private var searchText: String = ""
    @State private var groupName: String = ""
    @State private var groupTopic: String = ""
    @State private var selectedMembers: [FfiUserDirectoryEntry] = []

    private enum CreationMode: String, CaseIterable {
        case direct = "Direct Message"
        case group = "New Group"
    }

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(mode.rawValue)
                    .font(.headline)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Picker("Mode", selection: $mode) {
                ForEach(CreationMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if mode == .group {
                VStack(spacing: 8) {
                    TextField("Group name", text: $groupName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Topic (optional)", text: $groupTopic)
                        .textFieldStyle(.roundedBorder)
                }

                if !selectedMembers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(selectedMembers, id: \.actorId) { member in
                                HStack(spacing: 4) {
                                    Text(member.displayName ?? member.matrixUserId)
                                        .font(.caption)
                                    Button {
                                        selectedMembers.removeAll { $0.actorId == member.actorId }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                            }
                        }
                    }
                }
            }

            TextField("Search people by name…", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .onChange(of: searchText) { _, newValue in
                    Task { await store.searchUsers(term: newValue) }
                }

            List(store.userDirectoryResults, id: \.actorId) { entry in
                HStack(spacing: 10) {
                    AvatarView(
                        title: entry.displayName ?? entry.matrixUserId,
                        seed: entry.actorId,
                        avatarMxc: entry.avatarMxc,
                        size: 32,
                        store: store
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.displayName ?? entry.actorId)
                            .font(.subheadline.weight(.medium))
                        Text(entry.matrixUserId)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if mode == .direct {
                        Button("Message") {
                            Task {
                                await store.startDirectMessage(with: entry.actorId)
                                dismiss()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        let isPicked = selectedMembers.contains { $0.actorId == entry.actorId }
                        Button(isPicked ? "Added" : "Add") {
                            if isPicked {
                                selectedMembers.removeAll { $0.actorId == entry.actorId }
                            } else {
                                selectedMembers.append(entry)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 200)

            if mode == .group {
                HStack {
                    Spacer()
                    Button("Create Group") {
                        let ids = selectedMembers.map(\.actorId)
                        Task {
                            await store.createGroup(
                                name: groupName,
                                topic: groupTopic,
                                memberActorIds: ids
                            )
                            dismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 420)
    }
}
