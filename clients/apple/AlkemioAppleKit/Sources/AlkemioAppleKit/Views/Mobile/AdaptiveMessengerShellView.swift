import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

/// Compact phone bottom navigation tabs (§8.4 locked user decision: 2 tabs — `Chats` + `Settings`).
public enum MobileRootTab: String, CaseIterable, Identifiable, Sendable {
    case chats
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chats: return ClarityStrings.navChats
        case .settings: return ClarityStrings.navSettings
        }
    }

    public var icon: ClarityIcon {
        switch self {
        case .chats: return .navChats
        case .settings: return .navSettings
        }
    }
}

/// Adaptive cross-Apple Messenger Shell (`WP-M4a`):
/// - **Compact (`< 600 pt`, iPhone)**: 2-tab bottom bar (`Chats` + `Settings`, hidden inside pushed chat),
///   swipe-action chat list (`Chat actions` default vs `Switch folders`), pushed chat timeline with
///   swipe-left-to-reply + Telegram-style long-press overlay, mobile composer, and full-screen modals.
/// - **Medium (`600–839 pt`, iPad Split View / mini)**: `64 pt` rail + `300 pt` chat list + timeline +
///   `360 pt` trailing slide-over Inspector over dimmed scrim.
/// - **Expanded (`840–1099 pt`) & Wide (`>= 1100 pt`, iPad full / Stage Manager)**: `64 pt` rail +
///   `320 pt` list + timeline (+ persistent 3rd-column Inspector at `>= 1100 pt`).
public struct AdaptiveMessengerShellView: View {
    @Bindable var store: MessengerStore
    private let overrideWidth: CGFloat?

    @State private var selectedTab: MobileRootTab = .chats
    @State private var pushedRoomId: String?
    @State private var showSearchField: Bool = false
    @State private var localSearchQuery: String = ""
    @State private var chatListSwipeMode: ChatListSwipeMode = ChatListSwipeMode.load()
    @State private var longPressedMessage: FfiTimelineItem?
    @State private var reactionsSheetItem: FfiTimelineItem?
    @State private var emojiPickerTargetItem: FfiTimelineItem?
    @State private var showMobileComposerEmoji: Bool = false
    @State private var showMobileFileImporter: Bool = false
    @State private var showNotificationsSheet: Bool = false

    public init(store: MessengerStore, overrideWidth: CGFloat? = nil) {
        self.store = store
        self.overrideWidth = overrideWidth
    }

    public var body: some View {
        GeometryReader { geo in
            let width = overrideWidth ?? geo.size.width
            let breakpoint = ClarityBreakpoint.forWidth(width)

            Group {
                switch store.sessionState {
                case .restoring:
                    VStack(spacing: 12) {
                        AlkemioAppMarkView(size: 56, cornerRadius: 15)
                        ProgressView()
                        Text(ClarityStrings.signinRestoring)
                            .font(ClarityTokens.Typography.bodySmall.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ClarityTokens.Colors.surfaceCanvas)
                case .signedOut, .signingIn:
                    SignInView(store: store)
                case .signedIn:
                    signedInAdaptiveWorkspace(for: breakpoint)
                }
            }
        }
        .sheet(isPresented: $store.showNewChatSheet) {
            NewChatSheet(store: store)
        }
        .sheet(isPresented: $store.showActorProfileSheet) {
            ActorProfileSheet(store: store)
        }
        .sheet(isPresented: $store.showQuickSwitcher) {
            QuickSwitcherView(store: store) {
                store.showQuickSwitcher = false
            }
        }
        .sheet(item: $store.folderEditorTarget) { target in
            FolderEditorSheet(target: target, store: store) {
                store.folderEditorTarget = nil
            }
        }
        .sheet(isPresented: Binding(
            get: { reactionsSheetItem != nil },
            set: { if !$0 { reactionsSheetItem = nil } }
        )) {
            if let item = reactionsSheetItem {
                ReactionsBottomSheet(item: item, store: store)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: Binding(
            get: { emojiPickerTargetItem != nil },
            set: { if !$0 { emojiPickerTargetItem = nil } }
        )) {
            if let item = emojiPickerTargetItem {
                EmojiPickerView { emoji in
                    emojiPickerTargetItem = nil
                    Task { await store.toggleReaction(on: item, emoji: emoji) }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showNotificationsSheet) {
            AlkemioNotificationsFeedView(store: store)
        }
        .fileImporter(
            isPresented: $showMobileFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                store.stageAttachments(urls: urls)
            }
        }
        .fullScreenCoverIfSupported(item: $store.lightboxMedia) { media in
            MobileMediaLightboxView(item: media, store: store) {
                store.lightboxMedia = nil
            }
        }
    }

    @ViewBuilder
    private func signedInAdaptiveWorkspace(for breakpoint: ClarityBreakpoint) -> some View {
        switch breakpoint {
        case .compact:
            compactPhoneWorkspace
        case .medium, .expanded, .wide:
            tabletWorkspace(for: breakpoint)
        }
    }

    // MARK: - Compact Phone Layout (< 600 pt)

    private var compactPhoneWorkspace: some View {
        ZStack(alignment: .topTrailing) {
            if store.callSurfaceMode == .stage {
                MobileCallStageView(store: store)
            } else {
                VStack(spacing: 0) {
                    if let roomId = pushedRoomId, store.selectedRoomId == roomId {
                        compactPushedTimelineView
                    } else {
                        if selectedTab == .chats {
                            compactChatsTabView
                        } else {
                            compactSettingsTabView
                        }
                        compactBottomTabBar
                    }
                }
            }

            if store.callSurfaceMode == .minimizedCard, let session = store.activeCall {
                MinimizedCallBubble(session: session, store: store)
                    .padding(.top, 12)
                    .padding(.trailing, 14)
            }

            if let ring = store.incomingCall {
                IncomingCallOverlayCard(ring: ring, store: store)
                    .padding(.top, 12)
                    .padding(.trailing, 12)
            }

            if let target = longPressedMessage {
                TelegramLongPressOverlay(
                    item: target,
                    store: store,
                    onDismiss: { longPressedMessage = nil },
                    onOpenEmojiPicker: { emojiPickerTargetItem = target },
                    onOpenReactionsSheet: { reactionsSheetItem = target }
                )
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private var compactChatsTabView: some View {
        let filteredRooms: [FfiRoomSummary] = {
            let q = localSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !q.isEmpty else { return store.rooms }
            return store.rooms.filter {
                $0.title.lowercased().contains(q)
                    || ($0.lastMessagePreview?.lowercased().contains(q) ?? false)
            }
        }()

        return VStack(spacing: 0) {
            // Compact Chats Header: own avatar, "Chats", bell with unread badge, New Chat
            HStack(spacing: ClarityTokens.Space.s12) {
                Button {
                    Task { await store.openMyProfile() }
                } label: {
                    AvatarView(
                        monogram: store.myProfile?.avatarMonogram ?? "ME",
                        colorIndex: store.myProfile?.avatarColorIndex ?? 0,
                        avatarMxc: store.myProfile?.avatarMxcUri,
                        size: 32,
                        store: store
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.a11yEditProfile)

                Text(ClarityStrings.navChats)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)

                Spacer()

                Button {
                    showSearchField.toggle()
                } label: {
                    ClarityIconView(.actionSearch, size: 17, lineWidth: 1.8)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.a11ySearchInChat)

                Button {
                    showNotificationsSheet = true
                    Task { await store.loadAlkemioNotifications(reset: true) }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        ClarityIconView(.navActivity, size: 18, lineWidth: 1.8)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .frame(width: 32, height: 32)
                        if store.alkemioNotificationsUnreadCount > 0 {
                            ClarityCountBadge(
                                count: Int(store.alkemioNotificationsUnreadCount),
                                isMuted: false
                            )
                            .offset(x: 4, y: -2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.a11yOpenNotifications)

                Button {
                    store.showNewChatSheet = true
                } label: {
                    ClarityIconView(.actionNewChat, size: 18, lineWidth: 1.8)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.chatlistNewChat)
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .padding(.vertical, 10)

            if showSearchField {
                HStack(spacing: 8) {
                    ClarityIconView(.actionSearch, size: 14, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    TextField(ClarityStrings.chatlistSearchPlaceholder, text: $localSearchQuery)
                        .textFieldStyle(.plain)
                        .font(ClarityTokens.Typography.bodySmall.font)
                    if !localSearchQuery.isEmpty {
                        Button { localSearchQuery = "" } label: {
                            ClarityIconView(.actionClose, size: 12, lineWidth: 2)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .padding(.horizontal, ClarityTokens.Space.s16)
                .padding(.bottom, 8)
            }

            FolderStripView(store: store)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            List(filteredRooms, id: \.id) { room in
                ChatListRowView(
                    room: room,
                    isSelected: false,
                    hasActiveCall: !room.activeCallParticipants.isEmpty
                        || store.activeCall?.roomId == room.id
                        || store.activeCallRoomIds.contains(room.id),
                    store: store
                )
                .listRowInsets(EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .contentShape(Rectangle())
                .onTapGesture {
                    store.selectRoom(room.id)
                    pushedRoomId = room.id
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if chatListSwipeMode == .chatActions {
                        Button {
                            MobileHaptics.light()
                            Task {
                                await store.setMarkedUnread(
                                    roomId: room.id,
                                    markedUnread: room.unreadCount == 0 && !room.isMarkedUnread
                                )
                            }
                        } label: {
                            Label(
                                room.unreadCount > 0 || room.isMarkedUnread ? "Read" : "Unread",
                                systemImage: room.unreadCount > 0 || room.isMarkedUnread
                                    ? "envelope.open"
                                    : "envelope.badge"
                            )
                        }
                        .tint(ClarityTokens.Colors.accent)

                        Button {
                            MobileHaptics.light()
                            Task { await store.setPinned(roomId: room.id, pinned: !room.isPinned) }
                        } label: {
                            Label(
                                room.isPinned ? "Unpin" : "Pin",
                                systemImage: room.isPinned ? "pin.slash" : "pin"
                            )
                        }
                        .tint(ClarityTokens.Colors.warning)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    if chatListSwipeMode == .chatActions {
                        Button {
                            MobileHaptics.light()
                            Task { await store.setArchived(roomId: room.id, archived: !room.isArchived) }
                        } label: {
                            Label(
                                room.isArchived ? "Unarchive" : "Archive",
                                systemImage: "archivebox"
                            )
                        }
                        .tint(.gray)

                        Button {
                            MobileHaptics.light()
                            Task { await store.setMuted(roomId: room.id, muted: !room.isMuted) }
                        } label: {
                            Label(
                                room.isMuted ? "Unmute" : "Mute",
                                systemImage: room.isMuted ? "bell" : "bell.slash"
                            )
                        }
                        .tint(.indigo)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(ClarityStrings.a11yChatList)
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private var compactPushedTimelineView: some View {
        let room = store.selectedRoom
        return VStack(spacing: 0) {
            // Mobile pushed chat header
            HStack(spacing: ClarityTokens.Space.s8) {
                Button {
                    pushedRoomId = nil
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.navChats)

                if let room {
                    Button {
                        store.toggleInspector(.roomInfo)
                    } label: {
                        HStack(spacing: ClarityTokens.Space.s8) {
                            AvatarView(
                                monogram: room.avatarMonogram,
                                colorIndex: room.avatarColorIndex,
                                avatarMxc: store.roomAvatarMxc(for: room),
                                size: 32,
                                store: store
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(room.title)
                                    .font(ClarityTokens.Typography.rowTitle.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .lineLimit(1)
                                Text(room.kind == .direct ? "Direct message" : "Group chat")
                                    .font(ClarityTokens.Typography.badge.font)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if let room, MessengerStore.canStartCall(in: room) {
                    ClarityIconButton(icon: .callPhone, size: 16, buttonSize: 32, helpText: ClarityStrings.headerVoiceCall) {
                        Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
                    }
                    .accessibilityLabel(ClarityStrings.a11yStartVoiceCall)

                    ClarityIconButton(icon: .callVideo, size: 16, buttonSize: 32, helpText: ClarityStrings.headerVideoCall) {
                        Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
                    }
                    .accessibilityLabel(ClarityStrings.a11yStartVideoCall)
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
            .padding(.vertical, 8)
            .background(ClarityTokens.Colors.surfaceSidebar)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            // Message list with Swipe-Left-to-Reply & Telegram Long-Press Overlay
            ScrollView {
                LazyVStack(alignment: .leading, spacing: ClarityTokens.Space.s12) {
                    ForEach(store.timeline, id: \.id) { item in
                        MobileSwipeToReplyRow(onReply: {
                            store.beginReply(to: item)
                        }) {
                            compactTimelineRow(item)
                        }
                        .onLongPressGesture(minimumDuration: 0.32) {
                            MobileHaptics.medium()
                            longPressedMessage = item
                        }
                    }
                }
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, ClarityTokens.Space.s12)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityLabel(ClarityStrings.a11yMessageTimeline)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            MobileComposerBar(
                store: store,
                onAttachFile: { showMobileFileImporter = true },
                onOpenEmojiPicker: { showMobileComposerEmoji = true },
                onSubmit: { Task { await store.submitComposerMessage() } }
            )
        }
        .sheet(isPresented: $showMobileComposerEmoji) {
            EmojiPickerView { emoji in
                showMobileComposerEmoji = false
                store.onComposerTextChanged(store.composerText + emoji)
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: Binding(
            get: { store.inspectorMode != .none },
            set: { if !$0 { store.inspectorMode = .none } }
        )) {
            InspectorView(store: store)
        }
    }

    private func compactTimelineRow(_ item: FfiTimelineItem) -> some View {
        HStack(alignment: .top, spacing: ClarityTokens.Space.s8) {
            AvatarView(
                monogram: item.senderAvatarMonogram,
                colorIndex: item.senderAvatarColorIndex,
                avatarMxc: item.senderAvatarMxc,
                size: 32,
                store: store
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(store.displayName(for: item.senderId, fallback: item.senderName))
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Text(formatMessageTime(item.timestampMs))
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                }

                if item.isRedacted {
                    Text("Message deleted")
                        .font(ClarityTokens.Typography.bodySmall.font)
                        .italic()
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                } else {
                    RichMessageView(
                        blocks: item.richBlocks,
                        fallbackPlain: item.bodyPlain,
                        fontSize: ClarityTokens.Typography.body.size
                    )
                }

                if !item.reactions.isEmpty {
                    ClarityFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(item.reactions, id: \.key) { group in
                            HStack(spacing: 4) {
                                Text(group.key)
                                    .font(.system(size: 13))
                                Text("\(group.count)")
                                    .font(ClarityTokens.Typography.badge.font)
                                    .foregroundStyle(
                                        group.reactedByMe
                                            ? ClarityTokens.Colors.accent
                                            : ClarityTokens.Colors.textSecondary
                                    )
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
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
                            .onTapGesture {
                                MobileHaptics.light()
                                Task { await store.toggleReaction(on: item, emoji: group.key) }
                            }
                            .onLongPressGesture {
                                MobileHaptics.medium()
                                reactionsSheetItem = item
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var compactSettingsTabView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                Text(ClarityStrings.navSettings)
                    .font(ClarityTokens.Typography.display.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)

                // Mobile-specific swipe mode preference (§8.5)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Swiping the chat list")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Picker("Swiping the chat list", selection: $chatListSwipeMode) {
                        ForEach(ChatListSwipeMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: chatListSwipeMode) { _, next in
                        next.save()
                    }
                }
                .padding(ClarityTokens.Space.s16)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )

                Button {
                    store.showSettingsSheet = true
                } label: {
                    HStack {
                        Text("All Settings (Notifications, Folders, Privacy)")
                            .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        Spacer()
                        ClarityIconView(.actionChevronRight, size: 13, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    .padding(ClarityTokens.Space.s16)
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
            }
            .padding(ClarityTokens.Space.s16)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheetView(store: store)
        }
    }

    private var compactBottomTabBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)
            HStack(spacing: 0) {
                ForEach(MobileRootTab.allCases) { tab in
                    let isSelected = (selectedTab == tab)
                    Button {
                        MobileHaptics.selection()
                        selectedTab = tab
                    } label: {
                        VStack(spacing: 4) {
                            ZStack(alignment: .topTrailing) {
                                ClarityIconView(tab.icon, size: 21, lineWidth: isSelected ? 2.1 : 1.75)
                                    .foregroundStyle(
                                        isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                                    )
                                if tab == .chats && store.effectiveBadgeCount > 0 {
                                    ClarityCountBadge(count: Int(store.effectiveBadgeCount), isMuted: false)
                                        .offset(x: 10, y: -5)
                                }
                            }
                            Text(tab.title)
                                .font(ClarityTokens.Typography.badge.font.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(
                                    isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                                )
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tab.title)
                }
            }
            .background(ClarityTokens.Colors.surfaceSidebar)
        }
    }

    // MARK: - Tablet / iPad Layout (Medium / Expanded / Wide, >= 600 pt)

    private func tabletWorkspace(for breakpoint: ClarityBreakpoint) -> some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 0) {
                NavigationRailView(store: store)
                    .frame(width: breakpoint.railWidth)
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

                if store.callSurfaceMode == .stage {
                    CallStageView(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    if store.showAlkemioNotificationsFeed {
                        AlkemioNotificationsFeedView(store: store)
                        Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                    } else {
                        ChatListView(store: store)
                            .frame(width: breakpoint.sidebarWidth)
                        Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                    }

                    TimelineView(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ClarityTokens.Colors.surfaceCanvas)

                    // Wide iPad (>= 1100 pt): persistent 3rd-column Inspector
                    if !breakpoint.usesSlideOverInspector && store.inspectorMode != .none {
                        Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                        InspectorView(store: store)
                            .frame(width: 340)
                            .background(ClarityTokens.Colors.surfaceSidebar)
                    }
                }
            }

            // Medium / Expanded iPad (600–1099 pt): 360 pt trailing slide-over Inspector over scrim
            if breakpoint.usesSlideOverInspector && store.inspectorMode != .none && store.callSurfaceMode != .stage {
                ZStack(alignment: .trailing) {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .onTapGesture { store.inspectorMode = .none }
                    InspectorView(store: store)
                        .frame(width: 360)
                        .background(ClarityTokens.Colors.surfaceSidebar)
                        .shadow(color: .black.opacity(0.25), radius: 16, x: -4, y: 0)
                }
            }

            if let ring = store.incomingCall {
                IncomingCallOverlayCard(ring: ring, store: store)
                    .padding(.top, 14)
                    .padding(.trailing, 16)
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        // iPad hardware keyboard shortcuts (`⌘K`, `⌘,`)
        .background {
            Group {
                Button("") { store.showQuickSwitcher = true }
                    .keyboardShortcut("k", modifiers: .command)
                Button("") { store.showSettingsSheet = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
            .opacity(0)
            .allowsHitTesting(false)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheetView(store: store)
        }
    }
}

private extension View {
    @ViewBuilder
    func fullScreenCoverIfSupported<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        #if os(iOS)
        self.fullScreenCover(item: item, content: content)
        #else
        self.sheet(item: item, content: content)
        #endif
    }
}
