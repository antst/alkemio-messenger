import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

/// Collapsible 320px Right Inspector per `docs/UI-CONCEPT.md` (closed by default).
/// Hosts Threads, Room Info & Members, Shared Media, and Server-Side Message Search.
public struct InspectorView: View {
    @Bindable var store: MessengerStore
    @State private var showThreadEmojiPicker: Bool = false
    @State private var threadInsertion: ComposerInsertionRequest?
    @State private var selectedThreadMentionIndex: Int = 0
    @State private var dismissedThreadMentionQuery: String?
    @State private var showThreadFileImporter: Bool = false
    @State private var pendingThreadPickerTarget: (roomId: String, rootId: String, sessionEpoch: UInt64)?
    @State private var isEditingRoomName: Bool = false
    @State private var editedRoomName: String = ""
    @State private var showAvatarFileImporter: Bool = false
    @State private var pendingAvatarTarget: (roomId: String, sessionEpoch: UInt64)?
    @State private var showAddMembersSheet: Bool = false
    @State private var showBannedSection: Bool = false
    @State private var pendingKickTarget: (member: FfiRoomMember, roomId: String, sessionEpoch: UInt64)?
    @State private var pendingBanTarget: (member: FfiRoomMember, roomId: String, sessionEpoch: UInt64)?
    @State private var banReasonText: String = ""
    @State private var pendingLeaveTarget: (roomId: String, sessionEpoch: UInt64)?
    @State private var pendingResetTarget: (roomId: String, sessionEpoch: UInt64)?

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Divider()

            switch store.inspectorMode {
            case .none:
                EmptyView()
            case .thread(let rootId):
                threadInspector(rootId: rootId)
            case .roomInfo:
                roomInfoInspector
            case .sharedMedia:
                sharedMediaInspector
            case .search:
                searchInspector
            }
        }
        .frame(width: 320)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    private var inspectorHeader: some View {
        HStack {
            Text(headerTitle)
                .font(.headline)
            Spacer()
            Button {
                store.inspectorMode = .none
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var headerTitle: String {
        switch store.inspectorMode {
        case .none: return ""
        case .thread: return "Thread"
        case .roomInfo: return "Chat Info"
        case .sharedMedia: return "Shared Media"
        case .search: return "Search Messages"
        }
    }

    // MARK: - Thread Panel

    private func threadInspector(rootId: String) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let root = store.activeThreadRootItem {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.displayName(for: root.senderId, fallback: root.senderName))
                                .font(.caption.weight(.semibold))
                            RichMessageView(
                                blocks: root.richBlocks,
                                fallbackPlain: root.bodyPlain,
                                fontSize: 13
                            )
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

                        Divider()
                    }

                    ForEach(store.threadItems.filter { $0.id != rootId }, id: \.id) { reply in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(store.displayName(for: reply.senderId, fallback: reply.senderName))
                                    .font(.caption.weight(.semibold))
                                Text(formatMessageTime(reply.timestampMs))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if reply.isRedacted {
                                Text("Message deleted")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                            } else {
                                RichMessageView(
                                    blocks: reply.richBlocks,
                                    fallbackPlain: reply.bodyPlain,
                                    fontSize: 13
                                )
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .padding(14)
            }

            Divider()

            let threadStaged = store.currentThreadStagedAttachments(rootId: rootId)
            if !threadStaged.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(threadStaged) { attachment in
                            StagedAttachmentChipView(attachment: attachment) {
                                store.removeStagedAttachment(
                                    id: attachment.id,
                                    threadRootId: rootId
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .background(Color.primary.opacity(0.03))
                Divider()
            }

            if let mentionQuery = store.activeMentionQuery(in: store.threadComposerText, threadRootId: rootId),
               dismissedThreadMentionQuery != mentionQuery.query
            {
                let suggestions = MentionParser.candidates(
                    for: mentionQuery.query,
                    members: store.roomMembers,
                    myActorId: store.myActorId,
                    allowRoomMention: store.selectedRoom?.kind != .direct
                )
                MentionAutocompleteBarView(
                    suggestions: suggestions,
                    selectedIndex: selectedThreadMentionIndex,
                    store: store
                ) { candidate in
                    selectedThreadMentionIndex = 0
                    dismissedThreadMentionQuery = nil
                    store.applyThreadMention(candidate, query: mentionQuery, rootId: rootId)
                }
            }

            if let shortcode = EmojiCatalog.trailingShortcodeQuery(in: store.threadComposerText) {
                EmojiShortcodeBarView(
                    suggestions: EmojiCatalog.shared.search(query: shortcode.query, limit: 8)
                ) { entry in
                    let start = store.threadComposerText.distance(
                        from: store.threadComposerText.startIndex,
                        to: shortcode.range.lowerBound
                    )
                    let end = store.threadComposerText.distance(
                        from: store.threadComposerText.startIndex,
                        to: shortcode.range.upperBound
                    )
                    let updated = EmojiCatalog.applyingShortcode(
                        entry.emoji,
                        to: store.threadComposerText,
                        query: shortcode
                    )
                    store.onThreadComposerTextChanged(
                        updated,
                        edit: TextEditRange(
                            replacedRange: start..<end,
                            replacementLength: updated.count - (store.threadComposerText.count - (end - start))
                        )
                    )
                }
            }

            HStack(alignment: .bottom, spacing: 6) {
                Button {
                    if let roomId = store.selectedRoomId {
                        pendingThreadPickerTarget = (
                            roomId: roomId,
                            rootId: rootId,
                            sessionEpoch: store.sessionEpoch
                        )
                        showThreadFileImporter = true
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 26)
                }
                .buttonStyle(.plain)
                .help("Attach file or image to thread")

                HStack(alignment: .bottom, spacing: 4) {
                    ComposerTextInput(
                        placeholder: threadStaged.isEmpty ? "Reply in thread…" : "Add a caption…",
                        text: Binding(
                            get: { store.threadComposerText },
                            set: { store.onThreadComposerTextChanged($0) }
                        ),
                        contextID: "\(store.sessionEpoch)|\(store.selectedRoomId ?? "")|\(rootId)",
                        sendKeyBehavior: store.sendKeyBehavior,
                        maxLines: 4,
                        fontSize: 13,
                        insertionRequest: threadInsertion,
                        onConsumeInsertion: { id in
                            if threadInsertion?.id == id {
                                threadInsertion = nil
                            }
                        },
                        isInsertionStillValid: { req, nativeText in
                            guard threadInsertion?.id == req.id,
                                  let roomId = store.selectedRoomId,
                                  case .thread(let activeRoot) = store.inspectorMode,
                                  activeRoot == rootId,
                                  req.contextID == "\(store.sessionEpoch)|\(roomId)|\(rootId)",
                                  store.currentDraftRevision(roomId: roomId, threadRootId: rootId) == req.draftRevision,
                                  nativeText == store.threadComposerText
                            else { return false }
                            return true
                        },
                        onTextEdited: { newValue, edit in
                            store.onThreadComposerTextChanged(newValue, edit: edit)
                        },
                        onPasteAttachments: { pasted in
                            guard let roomId = store.selectedRoomId else { return }
                            store.stagePastedAttachments(
                                pasted,
                                targetRoomId: roomId,
                                threadRootId: rootId
                            )
                        },
                        onAutocompleteKey: { acAction in
                            guard let mentionQuery = store.activeMentionQuery(in: store.threadComposerText, threadRootId: rootId),
                                  dismissedThreadMentionQuery != mentionQuery.query
                            else { return false }
                            let suggestions = MentionParser.candidates(
                                for: mentionQuery.query,
                                members: store.roomMembers,
                                myActorId: store.myActorId,
                                allowRoomMention: store.selectedRoom?.kind != .direct
                            )
                            guard !suggestions.isEmpty else { return false }
                            switch acAction {
                            case .moveUp:
                                selectedThreadMentionIndex = (selectedThreadMentionIndex - 1 + suggestions.count) % suggestions.count
                                return true
                            case .moveDown:
                                selectedThreadMentionIndex = (selectedThreadMentionIndex + 1) % suggestions.count
                                return true
                            case .accept:
                                let idx = min(max(selectedThreadMentionIndex, 0), suggestions.count - 1)
                                selectedThreadMentionIndex = 0
                                dismissedThreadMentionQuery = nil
                                store.applyThreadMention(suggestions[idx], query: mentionQuery, rootId: rootId)
                                return true
                            case .dismiss:
                                dismissedThreadMentionQuery = mentionQuery.query
                                selectedThreadMentionIndex = 0
                                return true
                            case .none:
                                return false
                            }
                        }
                    ) {
                        Task { await store.sendThreadReply() }
                    }
                    .onChange(of: store.threadComposerText) { _, newText in
                        let currentQuery = store.activeMentionQuery(in: newText, threadRootId: rootId)?.query
                        if currentQuery != dismissedThreadMentionQuery {
                            dismissedThreadMentionQuery = nil
                        }
                        selectedThreadMentionIndex = 0
                    }

                    Button {
                        showThreadEmojiPicker.toggle()
                    } label: {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("Insert emoji")
                    .popover(isPresented: $showThreadEmojiPicker, arrowEdge: .top) {
                        EmojiPickerView { emoji in
                            if let roomId = store.selectedRoomId {
                                threadInsertion = ComposerInsertionRequest(
                                    text: emoji,
                                    contextID: "\(store.sessionEpoch)|\(roomId)|\(rootId)",
                                    draftRevision: store.currentDraftRevision(roomId: roomId, threadRootId: rootId)
                                )
                            }
                            showThreadEmojiPicker = false
                        }
                    }
                    .onDisappear {
                        showThreadEmojiPicker = false
                        threadInsertion = nil
                    }
                    .onChange(of: store.selectedRoomId) { _, _ in
                        showThreadEmojiPicker = false
                        threadInsertion = nil
                    }
                    .onChange(of: store.inspectorMode) { _, _ in
                        showThreadEmojiPicker = false
                        threadInsertion = nil
                    }
                    .onChange(of: rootId) { _, _ in
                        showThreadEmojiPicker = false
                    }
                }
                .padding(.leading, 20)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
                .padding(.leading, 6)
                Button {
                    Task { await store.sendThreadReply() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(.plain)
                .disabled(!store.canSubmitThreadComposer(rootId: rootId))
                .help(store.sendKeyBehavior.sendButtonTooltip)
            }
            .padding(12)
            .fileImporter(
                isPresented: $showThreadFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                let target = pendingThreadPickerTarget
                pendingThreadPickerTarget = nil
                guard let target,
                      case .success(let urls) = result,
                      let url = urls.first
                else { return }
                store.stagePickedFile(
                    url: url,
                    targetRoomId: target.roomId,
                    expectedSessionEpoch: target.sessionEpoch,
                    threadRootId: target.rootId
                )
            }
        }
    }

    // MARK: - Room Info & Members

    private var roomInfoInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let room = store.selectedRoom {
                    VStack(spacing: 8) {
                        AvatarView(
                            monogram: room.avatarMonogram,
                            colorIndex: room.avatarColorIndex,
                            avatarMxc: store.roomAvatarMxc(for: room),
                            size: 64,
                            store: store
                        )

                        if room.canEditInfo {
                            HStack(spacing: 8) {
                                Button("Change Photo…") {
                                    pendingAvatarTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                                    showAvatarFileImporter = true
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isMutatingRoomInfo)

                                if room.avatarMxc != nil {
                                    Button("Remove Photo", role: .destructive) {
                                        Task { await store.clearRoomAvatar(roomId: room.id) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .disabled(store.isMutatingRoomInfo)
                                }
                            }
                        }

                        if isEditingRoomName && room.canEditInfo {
                            VStack(spacing: 6) {
                                TextField("Group name", text: $editedRoomName)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.subheadline)
                                HStack(spacing: 8) {
                                    Button("Cancel") {
                                        isEditingRoomName = false
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)

                                    Button("Save") {
                                        let next = editedRoomName
                                        Task {
                                            if await store.renameRoom(roomId: room.id, name: next) {
                                                isEditingRoomName = false
                                            }
                                        }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(!MessengerStore.isValidGroupRename(editedRoomName) || store.isMutatingRoomInfo)
                                }
                            }
                            .padding(.top, 2)
                        } else {
                            HStack(spacing: 6) {
                                Text(room.title)
                                    .font(.headline)
                                    .multilineTextAlignment(.center)
                                if room.isVirtualContributor {
                                    HStack(spacing: 3) {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 9.5, weight: .semibold))
                                        Text("AI")
                                            .font(.system(size: 10, weight: .semibold))
                                    }
                                    .foregroundStyle(.purple)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.14), in: Capsule())
                                }
                                if room.canEditInfo {
                                    Button {
                                        editedRoomName = room.title
                                        isEditingRoomName = true
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Rename group")
                                }
                            }
                        }

                        if let topic = room.topic, !topic.isEmpty {
                            Text(topic)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    Divider()

                    Toggle(
                        isOn: Binding(
                            get: { room.isMuted },
                            set: { muted in
                                Task { await store.setMuted(roomId: room.id, muted: muted) }
                            }
                        )
                    ) {
                        Label(
                            room.isMuted ? "Notifications Muted" : "Mute Notifications",
                            systemImage: room.isMuted ? "bell.slash.fill" : "bell"
                        )
                        .font(.subheadline)
                    }
                    .toggleStyle(.switch)

                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("MEMBERS (\(store.roomMembers.count))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if room.canInvite {
                                Button {
                                    showAddMembersSheet = true
                                } label: {
                                    Label("Add Members", systemImage: "person.badge.plus")
                                        .font(.caption2.weight(.semibold))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }

                        ForEach(store.roomMembers, id: \.actorId) { member in
                            let isSelf = (member.actorId == store.myActorId)
                            let canModerateThisMember = !isSelf
                                && room.kind == .group
                                && (room.canManageRoles || (room.canKickBan && member.role != .admin))
                            HStack(spacing: 8) {
                                Button {
                                    Task { await store.openActorProfile(actorId: member.actorId) }
                                } label: {
                                    HStack(spacing: 8) {
                                        ZStack(alignment: .bottomTrailing) {
                                            AvatarView(
                                                monogram: member.avatarMonogram,
                                                colorIndex: member.avatarColorIndex,
                                                avatarMxc: member.avatarMxc,
                                                size: 30,
                                                store: store
                                            )
                                            if member.presence == .online {
                                                Circle()
                                                    .fill(Color.green)
                                                    .frame(width: 9, height: 9)
                                                    .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                            }
                                        }
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(member.displayName ?? member.actorId)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                            Text(roleLabel(member.role))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if canModerateThisMember {
                                    Menu {
                                        if room.canManageRoles {
                                            if member.role == .admin {
                                                Button("Remove Admin") {
                                                    Task {
                                                        await store.setMemberRole(
                                                            roomId: room.id,
                                                            actorId: member.actorId,
                                                            role: .member
                                                        )
                                                    }
                                                }
                                            } else {
                                                Button("Make Admin") {
                                                    Task {
                                                        await store.setMemberRole(
                                                            roomId: room.id,
                                                            actorId: member.actorId,
                                                            role: .admin
                                                        )
                                                    }
                                                }
                                            }
                                        }
                                        if room.canKickBan && member.role != .admin {
                                            if room.canManageRoles { Divider() }
                                            Button("Remove from Group", role: .destructive) {
                                                pendingKickTarget = (
                                                    member: member,
                                                    roomId: room.id,
                                                    sessionEpoch: store.sessionEpoch
                                                )
                                            }
                                            Button("Ban from Group…", role: .destructive) {
                                                banReasonText = ""
                                                pendingBanTarget = (
                                                    member: member,
                                                    roomId: room.id,
                                                    sessionEpoch: store.sessionEpoch
                                                )
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis.circle")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24, height: 24)
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }

                    if room.canKickBan {
                        Divider()
                        DisclosureGroup(isExpanded: $showBannedSection) {
                            VStack(alignment: .leading, spacing: 8) {
                                if store.isLoadingBannedMembers {
                                    ProgressView()
                                        .controlSize(.small)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                } else if store.bannedMembers.isEmpty {
                                    Text("No banned members")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .padding(.vertical, 4)
                                } else {
                                    ForEach(store.bannedMembers, id: \.actorId) { entry in
                                        HStack(spacing: 8) {
                                            AvatarView(
                                                monogram: entry.avatarMonogram,
                                                colorIndex: entry.avatarColorIndex,
                                                avatarMxc: entry.avatarMxc,
                                                size: 26,
                                                store: store
                                            )
                                            Text(entry.displayName ?? entry.actorId)
                                                .font(.caption.weight(.medium))
                                                .lineLimit(1)
                                            Spacer()
                                            Button("Unban") {
                                                Task {
                                                    await store.unbanMember(
                                                        roomId: room.id,
                                                        actorId: entry.actorId
                                                    )
                                                }
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.mini)
                                        }
                                    }
                                }
                            }
                            .padding(.top, 6)
                        } label: {
                            Text("BANNED MEMBERS")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .onChange(of: showBannedSection) { _, expanded in
                            if expanded {
                                Task { await store.loadBannedMembers(roomId: room.id) }
                            }
                        }
                    }

                    if room.canResetConversation {
                        Divider()
                        Button(role: .destructive) {
                            pendingResetTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                        } label: {
                            Label("Reset Conversation", systemImage: "arrow.counterclockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.isMutatingRoomInfo)
                    }

                    Divider()

                    Button(role: .destructive) {
                        pendingLeaveTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                    } label: {
                        Label("Leave Group", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
        }
        .onChange(of: store.selectedRoomId) { _, _ in
            isEditingRoomName = false
            showBannedSection = false
            pendingAvatarTarget = nil
            pendingKickTarget = nil
            pendingBanTarget = nil
            pendingLeaveTarget = nil
            pendingResetTarget = nil
        }
        .onChange(of: store.sessionEpoch) { _, _ in
            isEditingRoomName = false
            showBannedSection = false
            pendingAvatarTarget = nil
            pendingKickTarget = nil
            pendingBanTarget = nil
            pendingLeaveTarget = nil
            pendingResetTarget = nil
        }
        .fileImporter(
            isPresented: $showAvatarFileImporter,
            allowedContentTypes: [.image],
            allowsMultipleSelection: false
        ) { result in
            let target = pendingAvatarTarget
            pendingAvatarTarget = nil
            guard let target,
                  target.sessionEpoch == store.sessionEpoch,
                  case .success(let urls) = result,
                  let url = urls.first
            else { return }
            Task {
                await store.setRoomAvatarFromFile(
                    roomId: target.roomId,
                    fileURL: url,
                    expectedSessionEpoch: target.sessionEpoch
                )
            }
        }
        .sheet(isPresented: $showAddMembersSheet) {
            if let roomId = store.selectedRoomId {
                AddMembersSheet(roomId: roomId, store: store) {
                    showAddMembersSheet = false
                }
            }
        }
        .confirmationDialog(
            "Remove \(pendingKickTarget?.member.displayName ?? "member") from group?",
            isPresented: Binding(
                get: { pendingKickTarget != nil },
                set: { if !$0 { pendingKickTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let target = pendingKickTarget {
                    pendingKickTarget = nil
                    Task {
                        await store.kickMember(
                            roomId: target.roomId,
                            actorId: target.member.actorId,
                            expectedSessionEpoch: target.sessionEpoch
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingKickTarget = nil
            }
        }
        .alert(
            "Ban \(pendingBanTarget?.member.displayName ?? "member")?",
            isPresented: Binding(
                get: { pendingBanTarget != nil },
                set: { if !$0 { pendingBanTarget = nil } }
            )
        ) {
            TextField("Reason (optional)", text: $banReasonText)
            Button("Ban", role: .destructive) {
                if let target = pendingBanTarget {
                    let reason = banReasonText
                    pendingBanTarget = nil
                    banReasonText = ""
                    Task {
                        await store.banMember(
                            roomId: target.roomId,
                            actorId: target.member.actorId,
                            reason: reason,
                            expectedSessionEpoch: target.sessionEpoch
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingBanTarget = nil
                banReasonText = ""
            }
        } message: {
            Text("Banned members are removed and cannot rejoin until unbanned.")
        }
        .confirmationDialog(
            "Leave this conversation?",
            isPresented: Binding(
                get: { pendingLeaveTarget != nil },
                set: { if !$0 { pendingLeaveTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Leave Group", role: .destructive) {
                if let target = pendingLeaveTarget {
                    pendingLeaveTarget = nil
                    Task {
                        await store.leaveRoom(
                            roomId: target.roomId,
                            expectedSessionEpoch: target.sessionEpoch
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingLeaveTarget = nil
            }
        } message: {
            Text("You will stop receiving messages from this conversation.")
        }
        .confirmationDialog(
            "Reset AI Conversation?",
            isPresented: Binding(
                get: { pendingResetTarget != nil },
                set: { if !$0 { pendingResetTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Reset Conversation", role: .destructive) {
                if let target = pendingResetTarget {
                    pendingResetTarget = nil
                    Task {
                        await store.resetVirtualContributorConversation(
                            roomId: target.roomId,
                            expectedSessionEpoch: target.sessionEpoch
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingResetTarget = nil
            }
        } message: {
            Text("This clears the conversation history and resets the AI assistant's context.")
        }
    }

    // MARK: - Shared Media

    private var sharedMediaInspector: some View {
        let mediaItems = store.timeline.filter { $0.mediaMxcUri != nil && !$0.isRedacted }
        return ScrollView {
            if mediaItems.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.title)
                        .foregroundStyle(.tertiary)
                    Text("No shared media yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                    ForEach(mediaItems, id: \.id) { item in
                        if let mxc = item.mediaMxcUri {
                            if (item.mediaMimeType ?? "").hasPrefix("image/") {
                                Button {
                                    store.lightboxMedia = LightboxMediaItem(
                                        mxcUri: mxc,
                                        filename: item.mediaFilename
                                    )
                                } label: {
                                    CachedMediaImageView(
                                        mxcUri: mxc,
                                        maxWidth: 140,
                                        maxHeight: 120,
                                        store: store
                                    )
                                }
                                .buttonStyle(.plain)
                            } else {
                                Button {
                                    let capturedEpoch = store.sessionEpoch
                                    Task { @MainActor in
                                        do {
                                            #if os(macOS)
                                            guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                                                mxcUri: mxc,
                                                filename: item.mediaFilename,
                                                mimeType: item.mediaMimeType,
                                                store: store,
                                                reuseByContentKey: true
                                            ) else { return }
                                            if !AttachmentFileActions.openStagedFileOnMac(openURL),
                                               store.sessionEpoch == capturedEpoch
                                            {
                                                store.errorBanner = "Unable to open attachment"
                                            }
                                            #elseif canImport(UIKit)
                                            guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                                                mxcUri: mxc,
                                                filename: item.mediaFilename,
                                                mimeType: item.mediaMimeType,
                                                store: store,
                                                reuseByContentKey: false
                                            ) else { return }
                                            _ = AttachmentFileActions.presentFileOnIOS(openURL)
                                            #endif
                                        } catch {
                                            if store.sessionEpoch == capturedEpoch {
                                                store.errorBanner = "Couldn't open file. \(UserFacingError.message(for: error))"
                                            }
                                        }
                                    }
                                } label: {
                                    VStack(spacing: 4) {
                                        Image(systemName: "doc.fill")
                                            .font(.title2)
                                            .foregroundStyle(Color.accentColor)
                                        Text(item.mediaFilename ?? "File")
                                            .font(.caption2)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 80)
                                    .padding(8)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .help("Download and open \(item.mediaFilename ?? "File")")
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    // MARK: - Server-Side Search

    private var searchInspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search messages…", text: $store.searchQuery)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        Task {
                            await store.runMessageSearch(
                                term: store.searchQuery,
                                scopedToCurrentRoom: true
                            )
                        }
                    }
                if store.isSearching {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(12)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let results = store.searchResults {
                        if results.hits.isEmpty {
                            Text("No matches found.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.top, 24)
                        } else {
                            ForEach(results.hits, id: \.message.id) { hit in
                                Button {
                                    store.selectSearchHit(hit)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(hit.message.senderName ?? "Message")
                                                .font(.caption.weight(.semibold))
                                            Spacer()
                                            Text(formatCompactTimestamp(hit.message.timestampMs))
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(hit.message.maskedPreviewText)
                                            .font(.caption)
                                            .foregroundStyle(.primary)
                                            .lineLimit(3)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        Text("Press Return to search conversation history.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    }
                }
                .padding(12)
            }
        }
    }

    private func roleLabel(_ role: FfiMemberRole) -> String {
        switch role {
        case .admin: return "Admin"
        case .moderator: return "Moderator"
        case .member: return "Member"
        case .readOnly: return "Read-only"
        }
    }
}

/// Sheet for inviting additional Alkemio users into a group conversation (`room.canInvite`).
private struct AddMembersSheet: View {
    let roomId: String
    @Bindable var store: MessengerStore
    let onDismiss: () -> Void

    @State private var query: String = ""
    @State private var selectedIds: Set<String> = []
    @State private var isInviting: Bool = false

    private var existingMemberIds: Set<String> {
        Set(store.roomMembers.map(\.actorId))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Add Members")
                    .font(.headline)
                Spacer()
                Button("Cancel") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search people…", text: $query)
                    .textFieldStyle(.plain)
                    .onChange(of: query) { _, newValue in
                        Task { await store.searchUsers(term: newValue) }
                    }
            }
            .padding(10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(12)

            List {
                let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let candidates = store.userDirectoryResults.filter { !existingMemberIds.contains($0.actorId) }
                if !trimmedQuery.isEmpty && store.isSearchingUsers && candidates.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if !trimmedQuery.isEmpty, let searchError = store.userSearchError, candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(searchError)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Try Again") {
                            let retryTerm = query
                            Task { await store.searchUsers(term: retryTerm) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else if candidates.isEmpty {
                    Text(trimmedQuery.isEmpty
                         ? "Type a name to search people."
                         : "No one found for \"\(trimmedQuery)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(candidates, id: \.actorId) { user in
                        let isSelected = selectedIds.contains(user.actorId)
                        Button {
                            if isSelected {
                                selectedIds.remove(user.actorId)
                            } else {
                                selectedIds.insert(user.actorId)
                            }
                        } label: {
                            HStack(spacing: 10) {
                                AvatarView(
                                    monogram: user.avatarMonogram,
                                    colorIndex: user.avatarColorIndex,
                                    avatarMxc: user.avatarMxc,
                                    size: 28,
                                    store: store
                                )
                                let trimmedName = user.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                                Text(trimmedName.isEmpty ? "Unknown person" : trimmedName)
                                    .font(.subheadline)
                                Spacer()
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            HStack {
                Text(selectedIds.isEmpty ? "Select people to invite" : "\(selectedIds.count) selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Invite") {
                    let ids = Array(selectedIds)
                    isInviting = true
                    Task {
                        let ok = await store.inviteMembers(roomId: roomId, actorIds: ids)
                        isInviting = false
                        if ok { onDismiss() }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedIds.isEmpty || isInviting)
            }
            .padding(14)
        }
        .frame(width: 400, height: 420)
        .onDisappear {
            store.clearUserDirectorySearch()
        }
    }
}
