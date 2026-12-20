import AlkemioFFI
import SwiftUI

/// Modern Clarity sheet for creating or editing a user-defined Custom Chat Folder.
public struct FolderEditorSheet: View {
    public let target: FolderEditorTarget
    @Bindable var store: MessengerStore
    public let onDismiss: () -> Void

    @State private var title: String = ""
    @State private var selectedEmoji: String? = nil
    @State private var showsUnreadCount: Bool = true
    @State private var selectedRoomIds: Set<String> = []
    @State private var searchText: String = ""
    @State private var isSaving: Bool = false
    @State private var showDeleteConfirm: Bool = false

    private static let presetEmojis = ["📁", "💼", "🚀", "🎨", "💬", "⭐", "🔥", "🧪", "🏠", "📌"]

    public init(
        target: FolderEditorTarget,
        store: MessengerStore,
        onDismiss: @escaping () -> Void
    ) {
        self.target = target
        self.store = store
        self.onDismiss = onDismiss
    }

    private var isEditing: Bool {
        if case .edit = target { return true }
        return false
    }

    private var candidateRooms: [FfiRoomSummary] {
        let base = store.folderCandidateRooms
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter { $0.title.lowercased().contains(q) }
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Text(isEditing ? ClarityStrings.foldersEditFolder : ClarityStrings.foldersNewFolder)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                Button {
                    onDismiss()
                } label: {
                    ClarityIconView(.actionClose, size: 15, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.inspectorClose)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            VStack(alignment: .leading, spacing: 14) {
                // Folder name & emoji icon picker
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                .fill(ClarityTokens.Colors.surfaceRaised)
                                .frame(width: 40, height: 40)
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                            if let emoji = selectedEmoji {
                                Text(emoji).font(.system(size: 18))
                            } else {
                                ClarityIconView(.actionFolder, size: 18, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                            }
                        }

                        TextField(ClarityStrings.foldersNamePlaceholder, text: $title)
                            .textFieldStyle(.plain)
                            .font(ClarityTokens.Typography.body.font)
                            .padding(.horizontal, 12)
                            .frame(height: 40)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                    }

                    // Quick emoji bar
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Button {
                                selectedEmoji = nil
                            } label: {
                                ClarityIconView(.actionFolder, size: 13, lineWidth: 1.75)
                                    .foregroundStyle(selectedEmoji == nil ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                                    .frame(width: 28, height: 28)
                                    .background(
                                        selectedEmoji == nil ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                                        in: Circle()
                                    )
                            }
                            .buttonStyle(.plain)

                            ForEach(Self.presetEmojis, id: \.self) { emoji in
                                let picked = selectedEmoji == emoji
                                Button {
                                    selectedEmoji = emoji
                                } label: {
                                    Text(emoji)
                                        .font(.system(size: 14))
                                        .frame(width: 28, height: 28)
                                        .background(
                                            picked ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                                            in: Circle()
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(
                                                    picked ? ClarityTokens.Colors.accent : Color.clear,
                                                    lineWidth: 1
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Toggle(ClarityStrings.foldersShowUnreadCount, isOn: $showsUnreadCount)
                    .font(ClarityTokens.Typography.bodySmall.font)

                // Included chats picker
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(ClarityStrings.foldersSelectChats)
                            .font(ClarityTokens.Typography.rowTitle.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        Spacer()
                        Text("\(selectedRoomIds.count) selected")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }

                    HStack(spacing: 6) {
                        ClarityIconView(.actionSearch, size: 13, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        TextField(ClarityStrings.chatlistSearchPlaceholder, text: $searchText)
                            .textFieldStyle(.plain)
                            .font(ClarityTokens.Typography.bodySmall.font)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )

                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(candidateRooms, id: \.id) { room in
                                let isIncluded = selectedRoomIds.contains(room.id)
                                Button {
                                    if isIncluded {
                                        selectedRoomIds.remove(room.id)
                                    } else {
                                        selectedRoomIds.insert(room.id)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        AvatarView(
                                            monogram: room.avatarMonogram,
                                            colorIndex: room.avatarColorIndex,
                                            avatarMxc: store.roomAvatarMxc(for: room),
                                            size: 28,
                                            store: store
                                        )
                                        Text(room.title)
                                            .font(ClarityTokens.Typography.bodySmall.font)
                                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                        ZStack {
                                            Circle()
                                                .fill(isIncluded ? ClarityTokens.Colors.accent : Color.clear)
                                                .frame(width: 20, height: 20)
                                                .overlay(
                                                    Circle()
                                                        .strokeBorder(
                                                            isIncluded ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator,
                                                            lineWidth: 1.2
                                                        )
                                                )
                                            if isIncluded {
                                                ClarityIconView(.actionCheck, size: 11, lineWidth: 2.2)
                                                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(
                                        isIncluded ? ClarityTokens.Colors.surfaceSelected.opacity(0.6) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 210)
                }
            }
            .padding(20)

            Divider()

            // Footer actions
            HStack {
                if case .edit(let summary) = target {
                    Button(ClarityStrings.foldersDeleteFolder, role: .destructive) {
                        showDeleteConfirm = true
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ClarityTokens.Colors.danger)
                    .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                    .confirmationDialog(
                        ClarityStrings.foldersDeleteFolder,
                        isPresented: $showDeleteConfirm,
                        titleVisibility: .visible
                    ) {
                        Button(ClarityStrings.foldersDeleteFolder, role: .destructive) {
                            Task {
                                await store.deleteChatFolder(folderId: summary.folder.id)
                                onDismiss()
                            }
                        }
                        Button(ClarityStrings.signinCancel, role: .cancel) {}
                    } message: {
                        Text(ClarityStrings.foldersDeleteFolderConfirm)
                    }
                }

                Spacer()

                Button(ClarityStrings.signinCancel) {
                    onDismiss()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Button(isEditing ? ClarityStrings.mediaSave : ClarityStrings.newChatCreate) {
                    saveFolder()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(width: 440)
        #endif
        .background(ClarityTokens.Colors.surfaceOverlay)
        .onAppear {
            if case .edit(let summary) = target {
                title = summary.folder.title ?? ""
                selectedEmoji = summary.folder.iconEmoji
                showsUnreadCount = summary.folder.showsUnreadCount
                selectedRoomIds = Set(
                    store.folderCandidateRooms
                        .filter { $0.folderIds.contains(summary.folder.id) }
                        .map(\.id)
                )
            }
        }
    }

    private func saveFolder() {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSaving = true
        Task { @MainActor in
            defer { isSaving = false }
            switch target {
            case .create:
                if let created = await store.createChatFolder(
                    title: trimmed,
                    iconEmoji: selectedEmoji,
                    roomUuids: Array(selectedRoomIds)
                ) {
                    if !showsUnreadCount {
                        _ = await store.updateChatFolder(
                            folderId: created.id,
                            title: nil,
                            iconEmoji: nil,
                            clearIcon: false,
                            isHidden: nil,
                            showsUnreadCount: false
                        )
                    }
                    onDismiss()
                }
            case .edit(let summary):
                let folderId = summary.folder.id
                let updated = await store.updateChatFolder(
                    folderId: folderId,
                    title: trimmed,
                    iconEmoji: selectedEmoji,
                    clearIcon: selectedEmoji == nil,
                    isHidden: nil,
                    showsUnreadCount: showsUnreadCount
                )
                guard updated != nil else { return }
                let previousMembers = Set(
                    store.folderCandidateRooms
                        .filter { $0.folderIds.contains(folderId) }
                        .map(\.id)
                )
                for addedId in selectedRoomIds.subtracting(previousMembers) {
                    await store.setChatFolderMembership(folderId: folderId, roomUuid: addedId, isMember: true)
                }
                for removedId in previousMembers.subtracting(selectedRoomIds) {
                    await store.setChatFolderMembership(folderId: folderId, roomUuid: removedId, isMember: false)
                }
                onDismiss()
            }
        }
    }
}
