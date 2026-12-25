import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
#endif

/// Resizable Right Inspector (`300–420 pt`, closed by default) per Alkemio Clarity.
/// Hosts Threads, distinct Contact Info (Direct) vs Group Info (Group), Shared Media,
/// and Server-Side Message Search.
public struct InspectorView: View {
    @Bindable var store: MessengerStore
    @Environment(\.openURL) private var openURL

    @State private var showThreadEmojiPicker: Bool = false
    @State private var threadInsertion: ComposerInsertionRequest?
    @State private var selectedThreadMentionIndex: Int = 0
    @State private var dismissedThreadMentionQuery: String?
    @State private var showThreadFileImporter: Bool = false
    #if os(iOS)
    @State private var showThreadPhotoPicker: Bool = false
    @State private var selectedThreadPhotoItems: [PhotosPickerItem] = []
    #endif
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

    /// Pure inspector header title helper (enables direct unit testing of Direct vs Group split).
    public static func headerTitle(for mode: InspectorMode, roomKind: FfiRoomKind?) -> String {
        switch mode {
        case .none:
            return ""
        case .thread:
            return "Thread"
        case .roomInfo:
            return roomKind == .direct ? "Contact Info" : "Group Info"
        case .sharedMedia:
            return ClarityStrings.inspectorShared
        case .search:
            return "Search Messages"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }

    /// Pure thread subtitle helper (`in <chat> · 1 reply` / `in <chat> · N replies`).
    public static func threadSubtitle(chatTitle: String, replyCount: Int) -> String {
        if replyCount == 1 {
            return ClarityStrings.threadSubtitleOne.replacingOccurrences(of: "{chat}", with: chatTitle)
        }
        return ClarityStrings.threadSubtitleMany
            .replacingOccurrences(of: "{chat}", with: chatTitle)
            .replacingOccurrences(of: "{count}", with: "\(replyCount)")
    }

    private var inspectorHeader: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            if store.inspectorMode == .sharedMedia {
                Button {
                    store.inspectorMode = .roomInfo
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Back to Info")
                .accessibilityLabel("Back to Info")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(Self.headerTitle(for: store.inspectorMode, roomKind: store.selectedRoom?.kind))
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                if case .thread(let rootId) = store.inspectorMode {
                    let replyCount = store.threadItems.filter { $0.id != rootId }.count
                    let chatTitle = store.selectedRoom?.title ?? ClarityStrings.navChats
                    Text(Self.threadSubtitle(chatTitle: chatTitle, replyCount: replyCount))
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            ClarityIconButton(
                icon: .actionClose,
                size: 15,
                buttonSize: 28,
                helpText: ClarityStrings.inspectorClose
            ) {
                if case .thread = store.inspectorMode {
                    store.closeThread()
                } else {
                    store.inspectorMode = .none
                }
            }
            .accessibilityLabel(ClarityStrings.inspectorClose)
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    // MARK: - Thread Panel (Rich Replies: Avatars, Media, Reactions & Actions)

    private func threadInspector(rootId: String) -> some View {
        let replies = store.threadItems.filter { $0.id != rootId }
        return VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ClarityTokens.Space.s12) {
                    if let root = store.activeThreadRootItem {
                        threadMessageRow(root, isRoot: true)
                            .padding(ClarityTokens.Space.s12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                ClarityTokens.Colors.surfaceSelected,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            )

                        Rectangle()
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 1)
                    }

                    ForEach(replies, id: \.id) { reply in
                        threadMessageRow(reply, isRoot: false)
                            .padding(.vertical, 4)
                    }
                }
                .padding(ClarityTokens.Space.s16)
            }
            .scrollDismissesKeyboard(.interactively)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            let threadStaged = store.currentThreadStagedAttachments(rootId: rootId)
            if !threadStaged.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: ClarityTokens.Space.s8) {
                        ForEach(threadStaged) { attachment in
                            StagedAttachmentChipView(attachment: attachment) {
                                store.removeStagedAttachment(
                                    id: attachment.id,
                                    threadRootId: rootId
                                )
                            }
                        }
                    }
                    .padding(.horizontal, ClarityTokens.Space.s12)
                    .padding(.vertical, 6)
                }
                .background(ClarityTokens.Colors.surfaceCanvas.opacity(0.6))
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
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

            ComposerBar(
                placeholder: threadStaged.isEmpty ? ClarityStrings.threadReplyPlaceholder : ClarityStrings.composerPlaceholderCaption,
                text: Binding(
                    get: { store.threadComposerText },
                    set: { store.onThreadComposerTextChanged($0) }
                ),
                contextID: "\(store.sessionEpoch)|\(store.selectedRoomId ?? "")|\(rootId)",
                sendKeyBehavior: store.sendKeyBehavior,
                canSubmit: store.canSubmitThreadComposer(rootId: rootId),
                maxLines: 4,
                horizontalPadding: ClarityTokens.Space.s12,
                insertionRequest: threadInsertion,
                showEmojiPicker: $showThreadEmojiPicker,
                onAttach: {
                    if let roomId = store.selectedRoomId {
                        pendingThreadPickerTarget = (
                            roomId: roomId,
                            rootId: rootId,
                            sessionEpoch: store.sessionEpoch
                        )
                        showThreadFileImporter = true
                    }
                },
                onAttachPhotoVideo: {
                    #if os(iOS)
                    return {
                        if let roomId = store.selectedRoomId {
                            pendingThreadPickerTarget = (
                                roomId: roomId,
                                rootId: rootId,
                                sessionEpoch: store.sessionEpoch
                            )
                            showThreadPhotoPicker = true
                        }
                    }
                    #else
                    return nil
                    #endif
                }(),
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
                },
                onSubmit: {
                    Task { await store.sendThreadReply() }
                }
            ) {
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
            .onChange(of: store.threadComposerText) { _, newText in
                let currentQuery = store.activeMentionQuery(in: newText, threadRootId: rootId)?.query
                if currentQuery != dismissedThreadMentionQuery {
                    dismissedThreadMentionQuery = nil
                }
                selectedThreadMentionIndex = 0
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
            #if os(iOS)
            .photosPicker(
                isPresented: $showThreadPhotoPicker,
                selection: $selectedThreadPhotoItems,
                maxSelectionCount: 5,
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .onChange(of: selectedThreadPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let items = newItems
                selectedThreadPhotoItems = []
                let target = pendingThreadPickerTarget ?? store.selectedRoomId.map {
                    (roomId: $0, rootId: rootId, sessionEpoch: store.sessionEpoch)
                }
                pendingThreadPickerTarget = nil
                guard let target else { return }
                Task {
                    await importSelectedPhotosPickerItems(
                        items,
                        store: store,
                        targetRoomId: target.roomId,
                        expectedSessionEpoch: target.sessionEpoch,
                        threadRootId: target.rootId
                    )
                }
            }
            #endif
        }
    }

    // MARK: - Room Info (Direct Contact Info vs Group Info)

    private var roomInfoInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                if let room = store.selectedRoom {
                    if room.kind == .direct {
                        directContactInfoContent(for: room)
                    } else {
                        groupInfoContent(for: room)
                    }
                }
            }
            .padding(ClarityTokens.Space.s16)
        }
        .task(id: "\(store.sessionEpoch)|\(store.selectedRoomId ?? "")") {
            if let room = store.selectedRoom, room.kind == .direct {
                await store.loadInspectorDirectPeerProfile(for: room.id)
            }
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
            "Remove \(pendingKickTarget?.member.displayName ?? "person") from group?",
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
            Button(ClarityStrings.signinCancel, role: .cancel) {
                pendingKickTarget = nil
            }
        }
        .alert(
            "Ban \(pendingBanTarget?.member.displayName ?? "person")?",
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
            Button(ClarityStrings.signinCancel, role: .cancel) {
                pendingBanTarget = nil
                banReasonText = ""
            }
        } message: {
            Text("Banned people are removed and cannot rejoin until unbanned.")
        }
        .confirmationDialog(
            "Leave this group?",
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
            Button(ClarityStrings.signinCancel, role: .cancel) {
                pendingLeaveTarget = nil
            }
        } message: {
            Text("You will stop receiving messages from this group.")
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
            Button(ClarityStrings.signinCancel, role: .cancel) {
                pendingResetTarget = nil
            }
        } message: {
            Text("This clears the conversation history and resets the AI assistant's context.")
        }
    }

    // MARK: - 1-on-1 Direct Contact Info

    @ViewBuilder
    private func directContactInfoContent(for room: FfiRoomSummary) -> some View {
        let profile = (store.inspectorDirectPeerProfileRoomId == room.id)
            ? store.inspectorDirectPeerProfile
            : nil
        let displayName = nonEmpty(profile?.displayName) ?? room.title
        let handle = nonEmpty(profile?.handle)
        let peerPresence = store.resolvedPeerPresence(for: room)

        // Rich Person Hero
        VStack(spacing: ClarityTokens.Space.s8) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(
                    monogram: profile?.avatarMonogram ?? room.avatarMonogram,
                    colorIndex: profile?.avatarColorIndex ?? room.avatarColorIndex,
                    avatarMxc: profile?.avatarMxcUri ?? store.roomAvatarMxc(for: room),
                    size: ClarityTokens.Avatar.info,
                    store: store
                )
                if let peerPresence {
                    PresenceDotView(
                        presence: peerPresence,
                        size: 14,
                        strokeColor: ClarityTokens.Colors.surfaceSidebar,
                        strokeWidth: 2.5
                    )
                }
            }

            VStack(spacing: 3) {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(ClarityTokens.Typography.title.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .multilineTextAlignment(.center)
                    if room.isVirtualContributor {
                        aiBadgePill
                    }
                }

                if let handle {
                    Text(handle.hasPrefix("@") ? handle : "@\(handle)")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }

                if let peerPresence {
                    HStack(spacing: 5) {
                        PresenceDotView(
                            presence: peerPresence,
                            size: 7,
                            strokeColor: .clear,
                            strokeWidth: 0
                        )
                        Text(presenceStatusLabel(for: peerPresence))
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(
                                peerPresence == .online
                                    ? ClarityTokens.Colors.success
                                    : ClarityTokens.Colors.textSecondary
                            )
                    }
                    .padding(.top, 1)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)

        // 4-Button Clarity Quick Action Bar
        quickActionBar {
            if MessengerStore.canStartCall(in: room) {
                quickActionButton(
                    icon: .callPhone,
                    label: "Call"
                ) {
                    Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
                }
                quickActionButton(
                    icon: .callVideo,
                    label: "Video"
                ) {
                    Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
                }
            }
            quickActionButton(
                icon: room.isMuted ? .actionMute : .actionUnmute,
                label: room.isMuted ? "Unmute" : "Mute",
                isActive: room.isMuted
            ) {
                Task { await store.setMuted(roomId: room.id, muted: !room.isMuted) }
            }
            quickActionButton(
                icon: .actionSearch,
                label: "Search"
            ) {
                store.toggleInspector(.search)
            }
        }

        // Inline Alkemio Profile Details
        if let profile {
            inlineAlkemioProfileSection(profile: profile, peerId: room.directPeerId)
        } else if store.isLoadingInspectorDirectPeerProfile {
            HStack(spacing: ClarityTokens.Space.s8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading profile…")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, ClarityTokens.Space.s8)
        } else if let peerId = room.directPeerId, !peerId.isEmpty {
            viewFullProfileButton(peerId: peerId)
        }

        inspectorDivider
        foldersSection(for: room)
        sharedMediaRowButton

        inspectorDivider
        quietFooterActions(for: room, includeLeaveGroup: false)
    }

    @ViewBuilder
    private func inlineAlkemioProfileSection(profile: FfiActorProfile, peerId: String?) -> some View {
        let tagline = nonEmpty(profile.tagline)
        let bio = nonEmpty(profile.description)
        let location = nonEmpty(profile.locationDisplay)
        let tags = mergedProfileTags(skills: profile.skills, keywords: profile.keywords)
        let validLinks = profile.links.filter { !($0.uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
        let hasDetails = tagline != nil || bio != nil || location != nil || !tags.isEmpty || !validLinks.isEmpty

        if hasDetails {
            inspectorDivider
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s12) {
                if let tagline {
                    Text(tagline)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let bio {
                    Text(bio)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let location {
                    HStack(spacing: 6) {
                        ClarityIconView(.navSpaces, size: 13, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        Text(location)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }

                if !validLinks.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(validLinks, id: \.id) { link in
                            if let url = normalizedExternalURL(link.uri) {
                                Button {
                                    openURL(url)
                                } label: {
                                    HStack(spacing: 6) {
                                        ClarityIconView(.messageExternalLink, size: 12.5, lineWidth: 1.75)
                                            .foregroundStyle(ClarityTokens.Colors.accent)
                                        Text(nonEmpty(link.title) ?? displayHost(for: url))
                                            .font(ClarityTokens.Typography.caption.font)
                                            .foregroundStyle(ClarityTokens.Colors.accent)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help(url.absoluteString)
                            }
                        }
                    }
                }

                if !tags.isEmpty {
                    ClarityFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(ClarityTokens.Typography.badge.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    ClarityTokens.Colors.surfaceRaised,
                                    in: Capsule(style: .circular)
                                )
                                .overlay(
                                    Capsule(style: .circular)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                        }
                    }
                }

                if let peerId, !peerId.isEmpty {
                    viewFullProfileButton(peerId: peerId)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let peerId, !peerId.isEmpty {
            viewFullProfileButton(peerId: peerId)
        }
    }

    private func viewFullProfileButton(peerId: String) -> some View {
        Button {
            Task { await store.openActorProfile(actorId: peerId) }
        } label: {
            HStack(spacing: 6) {
                ClarityIconView(.peopleUser, size: 13.5, lineWidth: 1.75)
                Text("View Full Profile…")
                    .font(ClarityTokens.Typography.caption.font.weight(.medium))
                Spacer()
                ClarityIconView(.actionChevronRight, size: 12, lineWidth: 1.75)
            }
            .foregroundStyle(ClarityTokens.Colors.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                ClarityTokens.Colors.surfaceSelected,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Group Info

    @ViewBuilder
    private func groupInfoContent(for room: FfiRoomSummary) -> some View {
        let memberCount = store.roomMembers.count

        // Group Hero
        VStack(spacing: ClarityTokens.Space.s8) {
            AvatarView(
                monogram: room.avatarMonogram,
                colorIndex: room.avatarColorIndex,
                avatarMxc: store.roomAvatarMxc(for: room),
                size: ClarityTokens.Avatar.info,
                store: store
            )

            if room.canEditInfo {
                HStack(spacing: ClarityTokens.Space.s8) {
                    Button {
                        pendingAvatarTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                        showAvatarFileImporter = true
                    } label: {
                        HStack(spacing: 4) {
                            ClarityIconView(.peopleCamera, size: 12.5, lineWidth: 1.75)
                            Text("Change Photo")
                                .font(ClarityTokens.Typography.caption.font)
                        }
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            ClarityTokens.Colors.surfaceRaised,
                            in: Capsule(style: .circular)
                        )
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isMutatingRoomInfo)

                    if room.avatarMxc != nil {
                        Button(role: .destructive) {
                            Task { await store.clearRoomAvatar(roomId: room.id) }
                        } label: {
                            Text("Remove")
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.danger)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(
                                    ClarityTokens.Colors.surfaceRaised,
                                    in: Capsule(style: .circular)
                                )
                                .overlay(
                                    Capsule(style: .circular)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isMutatingRoomInfo)
                    }
                }
            }

            if isEditingRoomName && room.canEditInfo {
                VStack(spacing: 6) {
                    TextField("Group name", text: $editedRoomName)
                        .textFieldStyle(.roundedBorder)
                        .font(ClarityTokens.Typography.body.font)
                    HStack(spacing: ClarityTokens.Space.s8) {
                        Button(ClarityStrings.signinCancel) {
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
                VStack(spacing: 3) {
                    HStack(spacing: 6) {
                        Text(room.title)
                            .font(ClarityTokens.Typography.title.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .multilineTextAlignment(.center)
                        if room.canEditInfo {
                            Button {
                                editedRoomName = room.title
                                isEditingRoomName = true
                            } label: {
                                ClarityIconView(.messageEdit, size: 13, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("Rename group")
                        }
                    }

                    Text(memberCount == 1 ? "1 person" : "\(memberCount) people")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)

                    if let topic = nonEmpty(room.topic) {
                        Text(topic)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)

        // 4-Button Clarity Quick Action Bar
        quickActionBar {
            quickActionButton(icon: .callPhone, label: "Call") {
                Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
            }
            quickActionButton(icon: .callVideo, label: "Video") {
                Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
            }
            quickActionButton(
                icon: room.isMuted ? .actionMute : .actionUnmute,
                label: room.isMuted ? "Unmute" : "Mute",
                isActive: room.isMuted
            ) {
                Task { await store.setMuted(roomId: room.id, muted: !room.isMuted) }
            }
            if room.canInvite {
                quickActionButton(icon: .peopleUserPlus, label: "Add") {
                    showAddMembersSheet = true
                }
            } else {
                quickActionButton(icon: .actionSearch, label: "Search") {
                    store.toggleInspector(.search)
                }
            }
        }

        inspectorDivider
        foldersSection(for: room)
        sharedMediaRowButton

        inspectorDivider
        peopleSection(for: room)

        if room.canKickBan {
            inspectorDivider
            bannedPeopleSection(for: room)
        }

        inspectorDivider
        quietFooterActions(for: room, includeLeaveGroup: true)
    }

    private func peopleSection(for room: FfiRoomSummary) -> some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            HStack {
                Text("People (\(store.roomMembers.count))")
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Spacer()
                if room.canInvite {
                    Button {
                        showAddMembersSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            ClarityIconView(.peopleUserPlus, size: 12.5, lineWidth: 1.75)
                            Text("Add People")
                                .font(ClarityTokens.Typography.caption.font.weight(.medium))
                        }
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 4) {
                ForEach(store.roomMembers, id: \.actorId) { member in
                    groupPersonRow(member: member, room: room)
                }
            }
        }
    }

    private func groupPersonRow(member: FfiRoomMember, room: FfiRoomSummary) -> some View {
        let isSelf = (member.actorId == store.myActorId)
        let canModerateThisMember = !isSelf
            && room.kind == .group
            && (room.canManageRoles || (room.canKickBan && member.role != .admin))
        let memberPresence = store.resolvedGroupMemberPresence(for: member)

        return HStack(spacing: ClarityTokens.Space.s8) {
            Button {
                Task { await store.openActorProfile(actorId: member.actorId) }
            } label: {
                HStack(spacing: ClarityTokens.Space.s8) {
                    ZStack(alignment: .bottomTrailing) {
                        AvatarView(
                            monogram: member.avatarMonogram,
                            colorIndex: member.avatarColorIndex,
                            avatarMxc: member.avatarMxc,
                            size: 32,
                            store: store
                        )
                        if let memberPresence {
                            PresenceDotView(
                                presence: memberPresence,
                                size: 9,
                                strokeColor: ClarityTokens.Colors.surfaceSidebar,
                                strokeWidth: 1.5
                            )
                            .offset(x: 1, y: 1)
                        }
                    }

                    Text(member.displayName ?? member.actorId)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)

                    if let badge = elevatedRoleBadge(for: member.role) {
                        Text(badge)
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                ClarityTokens.Colors.surfaceSelected,
                                in: Capsule(style: .circular)
                            )
                    }

                    Spacer(minLength: 4)
                }
                .padding(.vertical, 4)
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
                    ClarityIconView(.actionMore, size: 15, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            } else {
                ClarityIconView(.actionChevronRight, size: 12, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
            }
        }
    }

    private func bannedPeopleSection(for room: FfiRoomSummary) -> some View {
        DisclosureGroup(isExpanded: $showBannedSection) {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
                if store.isLoadingBannedMembers {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } else if store.bannedMembers.isEmpty {
                    Text("No banned people")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(store.bannedMembers, id: \.actorId) { entry in
                        HStack(spacing: ClarityTokens.Space.s8) {
                            AvatarView(
                                monogram: entry.avatarMonogram,
                                colorIndex: entry.avatarColorIndex,
                                avatarMxc: entry.avatarMxc,
                                size: 26,
                                store: store
                            )
                            Text(entry.displayName ?? entry.actorId)
                                .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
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
            Text("Banned People")
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
        }
        .onChange(of: showBannedSection) { _, expanded in
            if expanded {
                Task { await store.loadBannedMembers(roomId: room.id) }
            }
        }
    }

    // MARK: - Shared Inspector Building Blocks (Quick Actions, Folders, Media, Footer)

    private func quickActionBar<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            content()
        }
        .frame(maxWidth: .infinity)
    }

    private func quickActionButton(
        icon: ClarityIcon,
        label: String,
        isActive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                ClarityIconView(icon, size: 16, lineWidth: 1.75)
                    .foregroundStyle(
                        isActive ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary
                    )
                Text(label)
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(
                        isActive ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                    )
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                isActive ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(
                        isActive ? ClarityTokens.Colors.accent.opacity(0.35) : ClarityTokens.Colors.separator,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private func foldersSection(for room: FfiRoomSummary) -> some View {
        let customFolders = store.chatFolders.filter { $0.folder.kind == .custom }
        let assignedFolders = customFolders.filter { room.folderIds.contains($0.folder.id) }

        return VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            HStack {
                Text("Folders")
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Spacer()
                Menu {
                    if customFolders.isEmpty {
                        Button(ClarityStrings.foldersNewFolder) {
                            store.folderEditorTarget = .create
                        }
                    } else {
                        ForEach(customFolders, id: \.folder.id) { summary in
                            let isMember = room.folderIds.contains(summary.folder.id)
                            Button {
                                Task {
                                    await store.setChatFolderMembership(
                                        folderId: summary.folder.id,
                                        roomUuid: room.id,
                                        isMember: !isMember
                                    )
                                }
                            } label: {
                                let emoji = summary.folder.iconEmoji.map { "\($0) " } ?? ""
                                let title = FolderStripView.displayTitle(for: summary.folder)
                                Label(
                                    "\(emoji)\(title)",
                                    systemImage: isMember ? "checkmark" : ""
                                )
                            }
                        }
                        Divider()
                        Button(ClarityStrings.foldersNewFolder) {
                            store.folderEditorTarget = .create
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        ClarityIconView(.actionFolderPlus, size: 12.5, lineWidth: 1.75)
                        Text("Add to Folder")
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                    }
                    .foregroundStyle(ClarityTokens.Colors.accent)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if assignedFolders.isEmpty {
                Text("Not in any custom folder")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
            } else {
                ClarityFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(assignedFolders, id: \.folder.id) { summary in
                        HStack(spacing: 4) {
                            if let emoji = summary.folder.iconEmoji, !emoji.isEmpty {
                                Text(emoji)
                                    .font(.system(size: 11))
                            } else {
                                ClarityIconView(.actionFolder, size: 11, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                            Text(FolderStripView.displayTitle(for: summary.folder))
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            ClarityTokens.Colors.surfaceRaised,
                            in: Capsule(style: .circular)
                        )
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    private var sharedMediaRowButton: some View {
        let counts = store.sharedContentCounts
        return VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            Text(ClarityStrings.inspectorShared)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)

            VStack(spacing: 0) {
                sharedSummaryRow(
                    icon: .composerImage,
                    title: ClarityStrings.inspectorSharedMedia,
                    count: counts.mediaCount
                ) {
                    store.openSharedContent(tab: .media)
                }
                inspectorDivider
                    .padding(.leading, 34)
                sharedSummaryRow(
                    icon: .composerFile,
                    title: ClarityStrings.inspectorSharedFiles,
                    count: counts.filesCount
                ) {
                    store.openSharedContent(tab: .files)
                }
                inspectorDivider
                    .padding(.leading, 34)
                sharedSummaryRow(
                    systemImage: "link",
                    title: ClarityStrings.inspectorSharedLinks,
                    count: counts.linksCount
                ) {
                    store.openSharedContent(tab: .links)
                }
            }
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
        }
    }

    private func sharedSummaryRow(
        icon: ClarityIcon? = nil,
        systemImage: String? = nil,
        title: String,
        count: UInt32,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: ClarityTokens.Space.s8) {
                if let icon {
                    ClarityIconView(icon, size: 15, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 18)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 18)
                }
                Text(title)
                    .font(ClarityTokens.Typography.body.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                Text("\(count)")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                ClarityIconView(.actionChevronRight, size: 12.5, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func quietFooterActions(for room: FfiRoomSummary, includeLeaveGroup: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            quietFooterRow(
                icon: room.isPinned ? .actionUnpin : .actionPin,
                label: room.isPinned ? "Unpin Chat" : "Pin Chat"
            ) {
                Task { await store.setPinned(roomId: room.id, pinned: !room.isPinned) }
            }

            quietFooterRow(
                icon: room.isArchived ? .actionUnarchive : .actionArchive,
                label: room.isArchived ? "Unarchive Chat" : "Archive Chat"
            ) {
                Task { await store.setArchived(roomId: room.id, archived: !room.isArchived) }
            }

            if room.isVirtualContributor && room.canResetConversation {
                quietFooterRow(
                    icon: .statusRefresh,
                    label: "Reset Conversation",
                    isDestructive: true,
                    disabled: store.isMutatingRoomInfo
                ) {
                    pendingResetTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                }
            }

            if includeLeaveGroup {
                quietFooterRow(
                    icon: .statusLogOut,
                    label: "Leave Group",
                    isDestructive: true
                ) {
                    pendingLeaveTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                }
            }
        }
    }

    private func quietFooterRow(
        icon: ClarityIcon,
        label: String,
        isDestructive: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(icon, size: 15, lineWidth: 1.75)
                    .foregroundStyle(
                        isDestructive
                            ? ClarityTokens.Colors.danger
                            : ClarityTokens.Colors.textSecondary
                    )
                Text(label)
                    .font(ClarityTokens.Typography.body.font)
                    .foregroundStyle(
                        isDestructive
                            ? ClarityTokens.Colors.danger
                            : ClarityTokens.Colors.textPrimary
                    )
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private var inspectorDivider: some View {
        Rectangle()
            .fill(ClarityTokens.Colors.separator)
            .frame(height: 1)
    }

    private var aiBadgePill: some View {
        HStack(spacing: 3) {
            ClarityIconView(.statusSparkles, size: 10, lineWidth: 1.75)
            Text("AI")
                .font(ClarityTokens.Typography.badge.font)
        }
        .foregroundStyle(Color.purple)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.purple.opacity(0.14), in: Capsule(style: .circular))
    }

    // MARK: - Shared Content (Media | Files | Links)

    private var sharedMediaInspector: some View {
        VStack(spacing: 0) {
            sharedContentTabBar
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, 10)
            inspectorDivider

            ScrollView {
                VStack(spacing: ClarityTokens.Space.s12) {
                    if store.sharedContentItems.isEmpty && !store.isLoadingSharedContent {
                        sharedContentEmptyState
                    } else {
                        switch store.sharedContentTab {
                        case .media:
                            sharedMediaGrid
                        case .files:
                            sharedFilesList
                        case .links:
                            sharedLinksList
                        }

                        if store.sharedContentHasMore, let roomId = store.selectedRoomId {
                            Button {
                                store.loadSharedContent(
                                    for: roomId,
                                    kind: store.sharedContentTab,
                                    reset: false
                                )
                            } label: {
                                if store.isLoadingSharedContent {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Load more")
                                        .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(store.isLoadingSharedContent)
                            .padding(.top, 4)
                        }
                    }
                }
                .padding(ClarityTokens.Space.s12)
            }
        }
    }

    private var sharedContentTabBar: some View {
        let counts = store.sharedContentCounts
        return HStack(spacing: 4) {
            sharedTabPill(
                kind: .media,
                title: ClarityStrings.inspectorSharedMedia,
                count: counts.mediaCount
            )
            sharedTabPill(
                kind: .files,
                title: ClarityStrings.inspectorSharedFiles,
                count: counts.filesCount
            )
            sharedTabPill(
                kind: .links,
                title: ClarityStrings.inspectorSharedLinks,
                count: counts.linksCount
            )
        }
        .padding(3)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    private func sharedTabPill(
        kind: FfiSharedContentKind,
        title: String,
        count: UInt32
    ) -> some View {
        let isSelected = (store.sharedContentTab == kind)
        return Button {
            if let roomId = store.selectedRoomId {
                store.loadSharedContent(for: roomId, kind: kind, reset: true)
            } else {
                store.sharedContentTab = kind
            }
        } label: {
            Text(count > 0 ? "\(title) · \(count)" : title)
                .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isSelected ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary
                )
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var sharedContentEmptyState: some View {
        let (systemIcon, message): (String, String) = switch store.sharedContentTab {
        case .media: ("photo.on.rectangle", ClarityStrings.inspectorSharedEmptyMedia)
        case .files: ("doc", ClarityStrings.inspectorSharedEmptyFiles)
        case .links: ("link", ClarityStrings.inspectorSharedEmptyLinks)
        }
        return VStack(spacing: ClarityTokens.Space.s8) {
            Image(systemName: systemIcon)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(ClarityTokens.Colors.textTertiary)
            Text(message)
                .font(ClarityTokens.Typography.bodySmall.font)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }

    private var sharedMediaGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6)
        ]
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(Array(store.sharedContentItems.enumerated()), id: \.offset) { _, item in
                if let mxc = item.mxcUri {
                    let isVideo = (item.mediaKind == .video) || (item.mimeType ?? "").hasPrefix("video/")
                    Button {
                        store.lightboxMedia = LightboxMediaItem(
                            mxcUri: mxc,
                            filename: item.filename,
                            mimeType: item.mimeType,
                            isVideo: isVideo,
                            messageId: item.messageId,
                            senderName: item.senderName,
                            timestampMs: item.timestampMs
                        )
                    } label: {
                        ZStack(alignment: .bottomTrailing) {
                            Color.clear
                                .aspectRatio(1, contentMode: .fit)
                                .overlay {
                                    CachedMediaImageView(
                                        mxcUri: mxc,
                                        maxWidth: 120,
                                        maxHeight: 120,
                                        store: store
                                    )
                                    .scaledToFill()
                                }
                                .clipped()
                                .background(ClarityTokens.Colors.surfaceRaised)
                                .clipShape(
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 0.75)
                                )

                            if isVideo {
                                HStack(spacing: 3) {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 8, weight: .bold))
                                    if let ms = item.durationMs, ms > 0 {
                                        Text(formatDurationLabel(ms: ms))
                                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    }
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.62), in: Capsule(style: .circular))
                                .padding(4)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .help(item.filename ?? "View media")
                }
            }
        }
    }

    private var sharedFilesList: some View {
        LazyVStack(spacing: ClarityTokens.Space.s8) {
            ForEach(Array(store.sharedContentItems.enumerated()), id: \.offset) { _, item in
                Button {
                    guard let mxc = item.mxcUri else { return }
                    let capturedEpoch = store.sessionEpoch
                    Task { @MainActor in
                        do {
                            #if os(macOS)
                            guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                                mxcUri: mxc,
                                filename: item.filename,
                                mimeType: item.mimeType,
                                store: store,
                                reuseByContentKey: true
                            ) else { return }
                            if !AttachmentFileActions.openStagedFileOnMac(
                                openURL,
                                onBlockedExecutable: {
                                    store.errorBanner = ClarityStrings.filesBlockedExecutableToast
                                }
                            ),
                               store.sessionEpoch == capturedEpoch
                            {
                                store.errorBanner = "Unable to open attachment"
                            }
                            #elseif canImport(UIKit)
                            guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                                mxcUri: mxc,
                                filename: item.filename,
                                mimeType: item.mimeType,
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
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                .fill(ClarityTokens.Colors.surfaceSelected)
                                .frame(width: 34, height: 34)
                            ClarityIconView(
                                item.mediaKind == .audio ? .mediaPlay : .composerFile,
                                size: 15,
                                lineWidth: 1.75
                            )
                            .foregroundStyle(ClarityTokens.Colors.accent)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.filename ?? "File")
                                .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                if let size = item.sizeBytes, size > 0 {
                                    Text(formatByteSize(size))
                                }
                                if let sender = nonEmpty(item.senderName) {
                                    Text(sender)
                                }
                                Text(formatCompactTimestamp(item.timestampMs))
                            }
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                            .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                    }
                    .padding(10)
                    .background(
                        ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var sharedLinksList: some View {
        LazyVStack(spacing: ClarityTokens.Space.s8) {
            ForEach(Array(store.sharedContentItems.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "link")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ClarityTokens.Colors.accent)
                        Text(item.urlDomain ?? item.url ?? ClarityStrings.inspectorSharedLinkFallback)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.accent)
                            .lineLimit(1)
                        Spacer()
                        if let rawUrl = item.url, let parsedUrl = normalizedExternalURL(rawUrl) {
                            Button {
                                openURL(parsedUrl)
                            } label: {
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(ClarityStrings.inspectorSharedOpenLink)
                            .accessibilityLabel(ClarityStrings.inspectorSharedOpenLink)
                        }
                        Button {
                            store.jumpToMessage(id: item.messageId)
                        } label: {
                            Text(ClarityStrings.inspectorSharedJump)
                                .font(ClarityTokens.Typography.badge.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    ClarityTokens.Colors.surfaceCanvas,
                                    in: Capsule(style: .circular)
                                )
                                .overlay(
                                    Capsule(style: .circular)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(ClarityStrings.inspectorSharedJump)
                        .accessibilityLabel(ClarityStrings.inspectorSharedJump)
                    }

                    if let rawUrl = item.url, let parsedUrl = normalizedExternalURL(rawUrl) {
                        Button {
                            openURL(parsedUrl)
                        } label: {
                            Text(rawUrl)
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        .buttonStyle(.plain)
                    }

                    if let snippet = nonEmpty(item.textSnippet) {
                        Text(snippet)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 6) {
                        if let sender = nonEmpty(item.senderName) {
                            Text(sender)
                        }
                        Text(formatCompactTimestamp(item.timestampMs))
                    }
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }
        }
    }

    private func formatDurationLabel(ms: UInt64) -> String {
        let totalSeconds = Int(ms / 1000)
        return String(format: "%d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

    private func formatByteSize(_ bytes: UInt64) -> String {
        formatFileSizeLabel(bytes: bytes)
    }

    // MARK: - Rich Thread Row (Avatar + Rich Text + Media + Reactions + Context Actions)

    @ViewBuilder
    private func threadMessageRow(_ item: FfiTimelineItem, isRoot: Bool) -> some View {
        let senderDisplay = store.displayName(for: item.senderId, fallback: item.senderName)
        HStack(alignment: .top, spacing: ClarityTokens.Space.s8) {
            AvatarView(
                monogram: item.senderAvatarMonogram,
                colorIndex: item.senderAvatarColorIndex,
                avatarMxc: item.senderAvatarMxc,
                size: 28,
                store: store
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(senderDisplay)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Text(formatMessageTime(item.timestampMs))
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    if item.isEdited && !item.isRedacted {
                        Text("edited")
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    Spacer(minLength: 0)
                }

                if item.isRedacted {
                    Text("Message deleted")
                        .font(ClarityTokens.Typography.bodySmall.font)
                        .italic()
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                } else {
                    let showText = !item.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && (item.mediaMxcUri == nil || item.bodyPlain != item.mediaFilename)
                    if showText {
                        RichMessageView(
                            blocks: item.richBlocks,
                            fallbackPlain: item.bodyPlain,
                            fontSize: ClarityTokens.Typography.bodySmall.size
                        )
                    }

                    if let mxc = item.mediaMxcUri {
                        threadMediaAttachmentView(item: item, mxcUri: mxc)
                    }

                    if !item.reactions.isEmpty {
                        ClarityFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
                            ForEach(item.reactions, id: \.key) { group in
                                Button {
                                    Task { await store.toggleReaction(on: item, emoji: group.key) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(group.key)
                                            .font(.system(size: 12))
                                        Text("\(group.count)")
                                            .font(ClarityTokens.Typography.badge.font)
                                            .foregroundStyle(
                                                group.reactedByMe
                                                    ? ClarityTokens.Colors.accent
                                                    : ClarityTokens.Colors.textSecondary
                                            )
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        group.reactedByMe
                                            ? ClarityTokens.Colors.surfaceSelected
                                            : ClarityTokens.Colors.surfaceRaised,
                                        in: Capsule(style: .circular)
                                    )
                                    .overlay(
                                        Capsule(style: .circular)
                                            .strokeBorder(
                                                group.reactedByMe
                                                    ? ClarityTokens.Colors.accent.opacity(0.45)
                                                    : ClarityTokens.Colors.separator,
                                                lineWidth: 1
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(group.key) \(group.count)")
                            }
                        }
                        .padding(.top, 2)
                    }
                }
            }
        }
        .contextMenu {
            if !item.isRedacted {
                Button("React 👍") {
                    Task { await store.toggleReaction(on: item, emoji: "👍") }
                }
                Button(ClarityStrings.timelineCopyMessage) {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.bodyPlain, forType: .string)
                    #elseif canImport(UIKit)
                    UIPasteboard.general.string = item.bodyPlain
                    #endif
                }
                if !isRoot && MessengerStore.canDeleteMessage(item, myActorId: store.myActorId) {
                    Divider()
                    Button(ClarityStrings.timelineDeleteMessage, role: .destructive) {
                        Task { await store.redact(item: item) }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(senderDisplay): \(item.isRedacted ? "Message deleted" : item.bodyPlain)")
    }

    @ViewBuilder
    private func threadMediaAttachmentView(item: FfiTimelineItem, mxcUri: String) -> some View {
        let mime = item.mediaMimeType ?? ""
        if mime.hasPrefix("image/") || item.mediaKind == .image {
            Button {
                store.lightboxMedia = LightboxMediaItem(
                    mxcUri: mxcUri,
                    filename: item.mediaFilename,
                    mimeType: item.mediaMimeType,
                    isVideo: false,
                    messageId: item.id,
                    senderName: item.senderName,
                    timestampMs: item.timestampMs
                )
            } label: {
                CachedMediaImageView(
                    mxcUri: mxcUri,
                    maxWidth: 220,
                    maxHeight: 150,
                    store: store
                )
                .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.mediaFilename ?? "Image attachment")
        } else if mime.hasPrefix("video/") || item.mediaKind == .video {
            Button {
                store.lightboxMedia = LightboxMediaItem(
                    mxcUri: mxcUri,
                    filename: item.mediaFilename,
                    mimeType: item.mediaMimeType,
                    isVideo: true,
                    messageId: item.id,
                    senderName: item.senderName,
                    timestampMs: item.timestampMs
                )
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .fill(ClarityTokens.Colors.surfaceSelected)
                            .frame(width: 34, height: 34)
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(ClarityTokens.Colors.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.mediaFilename ?? "Video")
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(1)
                        if let bytes = item.mediaSizeBytes, bytes > 0 {
                            Text(formatFileSizeLabel(bytes: bytes))
                                .font(ClarityTokens.Typography.badge.font)
                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(8)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.mediaFilename ?? "Video attachment")
        } else {
            Button {
                let capturedEpoch = store.sessionEpoch
                Task { @MainActor in
                    do {
                        #if os(macOS)
                        guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                            mxcUri: mxcUri,
                            filename: item.mediaFilename,
                            mimeType: item.mediaMimeType,
                            store: store,
                            reuseByContentKey: true
                        ) else { return }
                        if !AttachmentFileActions.openStagedFileOnMac(
                            openURL,
                            onBlockedExecutable: {
                                store.errorBanner = ClarityStrings.filesBlockedExecutableToast
                            }
                        ),
                           store.sessionEpoch == capturedEpoch
                        {
                            store.errorBanner = "Unable to open attachment"
                        }
                        #elseif canImport(UIKit)
                        guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                            mxcUri: mxcUri,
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
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .fill(ClarityTokens.Colors.surfaceSelected)
                            .frame(width: 32, height: 32)
                        ClarityIconView(.composerFile, size: 14, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.mediaFilename ?? "File")
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(1)
                        if let bytes = item.mediaSizeBytes, bytes > 0 {
                            Text(formatFileSizeLabel(bytes: bytes))
                                .font(ClarityTokens.Typography.badge.font)
                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .padding(8)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.mediaFilename ?? "File attachment")
        }
    }

    // MARK: - Server-Side Search

    private var searchInspector: some View {
        VStack(spacing: 0) {
            HStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.actionSearch, size: 14, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                TextField("Search messages…", text: $store.searchQuery)
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.body.font)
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
            .padding(.horizontal, ClarityTokens.Space.s12)
            .padding(.vertical, 8)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
            .padding(ClarityTokens.Space.s12)

            inspectorDivider

            ScrollView {
                LazyVStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
                    if let results = store.searchResults {
                        if results.hits.isEmpty {
                            Text("No matches found.")
                                .font(ClarityTokens.Typography.body.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.top, 24)
                        } else {
                            ForEach(results.hits, id: \.message.id) { hit in
                                Button {
                                    store.selectSearchHit(hit)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(hit.message.senderName ?? "Message")
                                                .font(ClarityTokens.Typography.rowTitle.font)
                                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                            Spacer()
                                            Text(formatCompactTimestamp(hit.message.timestampMs))
                                                .font(ClarityTokens.Typography.badge.font)
                                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                        }
                                        Text(hit.message.maskedPreviewText)
                                            .font(ClarityTokens.Typography.caption.font)
                                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                            .lineLimit(3)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        ClarityTokens.Colors.surfaceRaised,
                                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } else {
                        Text("Press Return to search conversation history.")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .padding(.top, 24)
                    }
                }
                .padding(ClarityTokens.Space.s12)
            }
        }
    }

    // MARK: - Formatting Helpers

    private func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func presenceStatusLabel(for presence: FfiPresenceState?) -> String {
        switch presence {
        case .online: return ClarityStrings.headerOnline
        case .unavailable: return ClarityStrings.headerAway
        case .offline, .none: return ClarityStrings.headerOffline
        }
    }

    /// Only elevated roles receive a subtle pill; regular members show no noisy label.
    private func elevatedRoleBadge(for role: FfiMemberRole) -> String? {
        switch role {
        case .admin: return "Admin"
        case .moderator: return "Moderator"
        case .member, .readOnly: return nil
        }
    }

    private func mergedProfileTags(skills: [String], keywords: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for raw in skills + keywords {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    private func normalizedExternalURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           scheme == "https" || scheme == "http"
        {
            return url
        }
        if !trimmed.contains("://") {
            return URL(string: "https://\(trimmed)")
        }
        return nil
    }

    private func displayHost(for url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Sheet for inviting additional Alkemio people into a group conversation (`room.canInvite`).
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
                Text("Add People")
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                Button(ClarityStrings.signinCancel) { onDismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(ClarityTokens.Space.s16)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            HStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.actionSearch, size: 14, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                TextField("Search people…", text: $query)
                    .textFieldStyle(.plain)
                    .onChange(of: query) { _, newValue in
                        Task { await store.searchUsers(term: newValue) }
                    }
            }
            .padding(10)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .padding(ClarityTokens.Space.s12)

            List {
                let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                let candidates = store.userDirectoryResults.filter { !existingMemberIds.contains($0.actorId) }
                if !trimmedQuery.isEmpty && store.isSearchingUsers && candidates.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Searching…")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                } else if !trimmedQuery.isEmpty, let searchError = store.userSearchError, candidates.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(searchError)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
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
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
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
                                    .font(ClarityTokens.Typography.body.font)
                                Spacer()
                                ClarityIconView(
                                    isSelected ? .actionCheck : .actionPlus,
                                    size: 14,
                                    lineWidth: 2
                                )
                                .foregroundStyle(
                                    isSelected
                                        ? ClarityTokens.Colors.accent
                                        : ClarityTokens.Colors.textTertiary
                                )
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            HStack {
                Text(selectedIds.isEmpty ? "Select people to invite" : "\(selectedIds.count) selected")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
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
            .padding(ClarityTokens.Space.s16)
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(width: 400, height: 420)
        #endif
        .onDisappear {
            store.clearUserDirectorySearch()
        }
    }
}
