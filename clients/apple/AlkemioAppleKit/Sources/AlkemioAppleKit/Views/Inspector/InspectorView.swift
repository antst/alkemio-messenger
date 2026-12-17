import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

/// Collapsible 320px Right Inspector per `docs/UI-CONCEPT.md` (closed by default).
/// Hosts Threads, Room Info & Members, Shared Media, and Server-Side Message Search.
public struct InspectorView: View {
    @Bindable var store: MessengerStore
    @State private var showThreadEmojiPicker: Bool = false
    @State private var threadInsertion: ComposerInsertionRequest?
    @State private var showThreadFileImporter: Bool = false
    @State private var pendingThreadPickerTarget: (roomId: String, rootId: String, sessionEpoch: UInt64)?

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
            .help("Close Inspector")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var headerTitle: String {
        switch store.inspectorMode {
        case .none: return ""
        case .thread: return "Thread"
        case .roomInfo: return "Room Info"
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
                        }
                    ) {
                        Task { await store.sendThreadReply() }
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
                        Text(room.title)
                            .font(.headline)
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
                        Text("MEMBERS (\(store.roomMembers.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(store.roomMembers, id: \.actorId) { member in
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
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Divider()

                    Button(role: .destructive) {
                        Task { await store.leaveCurrentRoom() }
                    } label: {
                        Label("Leave Conversation", systemImage: "rectangle.portrait.and.arrow.right")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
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
