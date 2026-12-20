import AlkemioFFI
import SwiftUI

/// Modal sheet for starting a chat with a person or creating a new group, aligned with `design/strings.json`.
public struct NewChatSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var mode: CreationMode = .person
    @State private var searchText: String = ""
    @State private var groupName: String = ""
    @State private var groupTopic: String = ""
    @State private var selectedMembers: [FfiUserDirectoryEntry] = []
    @State private var openingActorId: String?
    @State private var isCreatingGroup: Bool = false
    @State private var inlineError: String?
    @FocusState private var isSearchFocused: Bool

    private enum CreationMode: String, CaseIterable {
        case person = "New Chat"
        case group = "New Group"
    }

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(mode == .person ? "New Chat" : "New Group")
                    .font(.headline)
                Spacer()
                Button("Close") {
                    store.cancelNewChatActions()
                    dismiss()
                }
                    .keyboardShortcut(.cancelAction)
            }

            Picker("", selection: $mode) {
                ForEach(CreationMode.allCases, id: \.self) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .disabled(isCreatingGroup || openingActorId != nil)

            if let inlineError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(inlineError)
                        .font(.caption)
                        .lineLimit(3)
                    Spacer()
                }
                .padding(8)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if mode == .group {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Group name", text: $groupName)
                        .textFieldStyle(.roundedBorder)
                    TextField("Description (optional)", text: $groupTopic)
                        .textFieldStyle(.roundedBorder)
                    if let hint = groupValidationHint {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(isGroupMetadataInvalid ? .orange : .secondary)
                    }
                }

                if !selectedMembers.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(selectedMembers, id: \.actorId) { member in
                                HStack(spacing: 4) {
                                    Text(displayLabel(for: member))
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

            TextField("Search people", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .focused($isSearchFocused)
                .onChange(of: searchText) { _, newValue in
                    inlineError = nil
                    Task { await store.searchUsers(term: newValue) }
                }

            peopleList
                .frame(minHeight: 200)

            if mode == .group {
                HStack {
                    if !selectedMembers.isEmpty {
                        Text("\(selectedMembers.count) selected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(isCreatingGroup ? "Creating…" : "Create") {
                        guard !isCreatingGroup else { return }
                        inlineError = nil
                        isCreatingGroup = true
                        let ids = selectedMembers.map(\.actorId)
                        Task {
                            defer { isCreatingGroup = false }
                            let created = await store.createGroup(
                                name: groupName,
                                topic: groupTopic,
                                memberActorIds: ids
                            )
                            if created {
                                dismiss()
                            } else {
                                inlineError = store.errorBanner ?? "Something went wrong. Try again."
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canCreateGroup || isCreatingGroup)
                }
            }
        }
        .padding(20)
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(minWidth: 420, minHeight: 420)
        #endif
        .onAppear {
            isSearchFocused = true
        }
    }

    @ViewBuilder
    private var peopleList: some View {
        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedQuery.isEmpty && mode == .person && !existingDirectChats.isEmpty {
            List {
                Section("Recent") {
                    ForEach(existingDirectChats, id: \.id) { room in
                        Button {
                            store.selectRoom(room.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(
                                    monogram: room.avatarMonogram,
                                    colorIndex: room.avatarColorIndex,
                                    avatarMxc: store.roomAvatarMxc(for: room),
                                    size: 32,
                                    store: store
                                )
                                Text(room.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.inset)
        } else if !trimmedQuery.isEmpty && store.isSearchingUsers && store.userDirectoryResults.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Text("Searching…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if !trimmedQuery.isEmpty, let searchError = store.userSearchError, store.userDirectoryResults.isEmpty {
            VStack(spacing: 10) {
                Spacer()
                Text(searchError)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Button("Try Again") {
                    let retryTerm = searchText
                    Task { await store.searchUsers(term: retryTerm) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if !trimmedQuery.isEmpty && store.userDirectoryResults.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Text("No one found for \"\(trimmedQuery)\"")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            List(store.userDirectoryResults, id: \.actorId) { entry in
                HStack(spacing: 10) {
                    AvatarView(
                        monogram: entry.avatarMonogram,
                        colorIndex: entry.avatarColorIndex,
                        avatarMxc: entry.avatarMxc,
                        size: 32,
                        store: store
                    )
                    Text(displayLabel(for: entry))
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Spacer()
                    if mode == .person {
                        if openingActorId == entry.actorId {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Button("Message") {
                                openDirectChat(with: entry.actorId)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(openingActorId != nil)
                        }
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
                .contentShape(Rectangle())
                .onTapGesture {
                    if mode == .person {
                        openDirectChat(with: entry.actorId)
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func openDirectChat(with actorId: String) {
        guard openingActorId == nil else { return }
        inlineError = nil
        openingActorId = actorId
        Task {
            defer { openingActorId = nil }
            let ok = await store.startDirectMessage(with: actorId)
            if ok {
                dismiss()
            } else {
                inlineError = store.errorBanner ?? "Something went wrong. Try again."
            }
        }
    }

    private var existingDirectChats: [FfiRoomSummary] {
        store.rooms.filter { $0.kind == .direct }
    }

    private func displayLabel(for entry: FfiUserDirectoryEntry) -> String {
        let trimmed = entry.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unknown person" : trimmed
    }

    private var trimmedGroupName: String {
        groupName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isGroupMetadataInvalid: Bool {
        !trimmedGroupName.isEmpty && !(3...128).contains(trimmedGroupName.count)
    }

    private var canCreateGroup: Bool {
        !selectedMembers.isEmpty && selectedMembers.count <= 99 && !isGroupMetadataInvalid
    }

    private var groupValidationHint: String? {
        if isGroupMetadataInvalid {
            return "Group name must be 3–128 characters, or leave blank."
        }
        return nil
    }
}
