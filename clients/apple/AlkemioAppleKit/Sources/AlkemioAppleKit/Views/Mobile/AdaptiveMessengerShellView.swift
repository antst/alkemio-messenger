import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

/// Compact phone bottom navigation tabs (`Chats`, `Spaces`, `Activity`, `Settings`).
public enum MobileRootTab: String, CaseIterable, Identifiable, Sendable {
    case chats
    case spaces
    case activity
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chats: return ClarityStrings.navChats
        case .spaces: return ClarityStrings.navSpaces
        case .activity: return ClarityStrings.navActivity
        case .settings: return ClarityStrings.navSettings
        }
    }

    public var icon: ClarityIcon {
        switch self {
        case .chats: return .navChats
        case .spaces: return .navSpaces
        case .activity: return .navActivity
        case .settings: return .navSettings
        }
    }
}

/// Adaptive cross-Apple Messenger Shell (`WP-M4a`):
/// - **Compact (`< 600 pt`, iPhone)**: 2-tab bottom bar (`Chats` + `Settings`, hidden inside pushed chat),
///   `NavigationStack(path:)` driven directly by `store.selectedRoomId` (supporting notification taps,
///   Quick Switcher, New Chat, deep links, and native edge-swipe-back), `72 pt` phone chat rows with
///   `52 pt` avatars and swipe actions (`Read`/`Unread`, `Pin`, `Mute`, `Archive`), full `TimelineView`
///   parity inside pushed chat, Telegram-style long-press overlay, and full-screen modals.
/// - **Medium (`600–839 pt`, iPad Split View / mini)**: `64 pt` rail + `300 pt` chat list + timeline +
///   `360 pt` trailing slide-over Inspector over dimmed scrim.
/// - **Expanded (`840–1099 pt`) & Wide (`>= 1100 pt`, iPad full / Stage Manager)**: `64 pt` rail +
///   `320 pt` list + timeline (+ persistent 3rd-column Inspector at `>= 1100 pt`).
public struct AdaptiveMessengerShellView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var store: MessengerStore
    private let overrideWidth: CGFloat?
    private let initialLongPressItemId: String?
    private let fixedCallElapsedSeconds: UInt64?
    private let onActiveRoomFocusChanged: ((String?) -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedTab: MobileRootTab = .chats
    @State private var compactNavigationPath: [String] = []
    @State private var compactSpacesPath: [String] = []
    @State private var compactActivityPath: [String] = []
    @State private var localSearchQuery: String = ""
    @State private var longPressedMessage: FfiTimelineItem?
    @State private var confirmDeleteItem: FfiTimelineItem?
    @State private var reactionsSheetItem: FfiTimelineItem?
    @State private var readBySheetReaders: [FfiMessageReader]?
    @State private var emojiPickerTargetItem: FfiTimelineItem?
    @State private var showMobileFileImporter: Bool = false

    public init(
        store: MessengerStore,
        overrideWidth: CGFloat? = nil,
        initialLongPressItemId: String? = nil,
        fixedCallElapsedSeconds: UInt64? = nil,
        onActiveRoomFocusChanged: ((String?) -> Void)? = nil
    ) {
        self.store = store
        self.overrideWidth = overrideWidth
        self.initialLongPressItemId = initialLongPressItemId
        self.fixedCallElapsedSeconds = fixedCallElapsedSeconds
        self.onActiveRoomFocusChanged = onActiveRoomFocusChanged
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
            .onChange(of: breakpoint, initial: true) { _, nextBreakpoint in
                syncCompactPathFromSelectedRoom(for: nextBreakpoint)
                reportActiveFocusedRoom(for: nextBreakpoint)
            }
            .onChange(of: store.selectedRoomId, initial: true) { _, _ in
                syncCompactPathFromSelectedRoom(for: breakpoint)
                reportActiveFocusedRoom(for: breakpoint)
            }
            .task(id: store.sessionState) {
                if store.sessionState == .signedIn {
                    store.refreshAppPreferences()
                    if store.myProfile == nil {
                        await store.loadMyProfile(silent: true)
                    }
                    store.hydrateOpenedActivityItemIds()
                    await store.startSpaceLiveEventsSubscription()
                    if store.experimentalSpacesEnabled {
                        store.bootstrapExperimentalSpaces()
                    }
                }
            }
            .onChange(of: store.experimentalSpacesEnabled) { _, enabled in
                if !enabled && selectedTab == .spaces {
                    compactSpacesPath.removeAll()
                    selectedTab = .chats
                }
            }
            .onChange(of: compactNavigationPath) { _, nextPath in
                if breakpoint == .compact, nextPath.isEmpty, store.selectedRoomId != nil {
                    store.deselectRoom()
                }
                reportActiveFocusedRoom(for: breakpoint)
            }
        }
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            store.setForegroundActive(newPhase == .active)
        }
        .onAppear {
            if let initialLongPressItemId,
               let match = store.timeline.first(where: { $0.id == initialLongPressItemId })
            {
                longPressedMessage = match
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
            get: { readBySheetReaders != nil },
            set: { if !$0 { readBySheetReaders = nil } }
        )) {
            if let readers = readBySheetReaders {
                ReadByBottomSheet(readers: readers, store: store)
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
        .fileImporter(
            isPresented: $showMobileFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                let epoch = store.sessionEpoch
                for url in urls {
                    store.stagePickedFile(url: url, expectedSessionEpoch: epoch)
                }
            }
        }
        .fullScreenCoverIfSupported(item: $store.lightboxMedia) { media in
            MobileMediaLightboxView(item: media, store: store) {
                store.lightboxMedia = nil
            }
        }
        .fullScreenCoverIfSupported(
            item: Binding<IdentifiableDocumentID?>(
                get: { store.activeMobileDocumentId.map(IdentifiableDocumentID.init) },
                set: { store.activeMobileDocumentId = $0?.id }
            ),
            onDismiss: { store.flushPendingMobileCoverIfNeeded() }
        ) { target in
            MemoEditorWindowView(
                session: store.memoSession(for: target.id),
                onClose: { store.closePopoutMemo(documentId: target.id) }
            )
        }
        .fullScreenCoverIfSupported(
            item: Binding<IdentifiableDocumentID?>(
                get: { store.activeMobileWhiteboardId.map(IdentifiableDocumentID.init) },
                set: { store.activeMobileWhiteboardId = $0?.id }
            ),
            onDismiss: { store.flushPendingMobileCoverIfNeeded() }
        ) { target in
            WhiteboardWindowView(
                session: store.whiteboardSession(for: target.id),
                isCompactPhone: WhiteboardDocumentSession.defaultDeviceIntent == .view,
                onClose: { store.closeWhiteboardSession(documentId: target.id) }
            )
        }
        .fullScreenCoverIfSupported(
            item: Binding<IdentifiableDocumentID?>(
                get: { store.presentedIOSWopiDocId.map(IdentifiableDocumentID.init) },
                set: { if $0 == nil, let docId = store.presentedIOSWopiDocId { store.closeWopiDocument(documentId: docId) } }
            ),
            onDismiss: { store.flushPendingMobileCoverIfNeeded() }
        ) { target in
            WopiDocumentWindowView(
                store: store,
                documentId: target.id,
                isCompactPhone: horizontalSizeClass == .compact,
                onClose: { store.closeWopiDocument(documentId: target.id) }
            )
        }
        .fullScreenCoverIfSupported(
            item: Binding<IdentifiableDocumentID?>(
                get: { store.presentedIOSPdfDocId.map(IdentifiableDocumentID.init) },
                set: { if $0 == nil, let docId = store.presentedIOSPdfDocId { store.closePdfDocument(documentId: docId) } }
            ),
            onDismiss: { store.flushPendingMobileCoverIfNeeded() }
        ) { target in
            PdfDocumentWindowView(
                store: store,
                documentId: target.id,
                isCompactPhone: horizontalSizeClass == .compact,
                onClose: { store.closePdfDocument(documentId: target.id) }
            )
        }
        .environment(\.openURL, OpenURLAction { url in
            store.handleInAppURL(url) ? .handled : .systemAction
        })
        .alert(
            ClarityStrings.timelineDeleteMessage,
            isPresented: Binding(
                get: { confirmDeleteItem != nil },
                set: { if !$0 { confirmDeleteItem = nil } }
            )
        ) {
            Button(ClarityStrings.timelineDeleteMessage, role: .destructive) {
                if let item = confirmDeleteItem {
                    confirmDeleteItem = nil
                    Task { await store.redact(item: item) }
                }
            }
            Button(ClarityStrings.signinCancel, role: .cancel) {
                confirmDeleteItem = nil
            }
        } message: {
            Text("This removes the message for everyone in the chat.")
        }
    }

    private func syncCompactPathFromSelectedRoom(for breakpoint: ClarityBreakpoint) {
        guard breakpoint == .compact else { return }
        if let roomId = store.selectedRoomId {
            if compactNavigationPath.last != roomId {
                selectedTab = .chats
                compactNavigationPath = [roomId]
            }
        } else if !compactNavigationPath.isEmpty {
            compactNavigationPath.removeAll()
        }
    }

    private func reportActiveFocusedRoom(for breakpoint: ClarityBreakpoint) {
        let activeRoomId: String?
        if breakpoint == .compact {
            activeRoomId = compactNavigationPath.last
        } else {
            activeRoomId = store.selectedRoomId
        }
        onActiveRoomFocusChanged?(activeRoomId)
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
                MobileCallStageView(store: store, fixedElapsedSeconds: fixedCallElapsedSeconds)
            } else {
                VStack(spacing: 0) {
                    switch selectedTab {
                    case .chats:
                        NavigationStack(path: $compactNavigationPath) {
                            compactChatsTabView
                                #if os(iOS)
                                .toolbar(.hidden, for: .navigationBar)
                                #endif
                                .navigationDestination(for: String.self) { roomId in
                                    compactPushedTimelineView(roomId: roomId)
                                }
                        }
                    case .spaces:
                        NavigationStack(path: $compactSpacesPath) {
                            Group {
                                if store.isPlatformForumActive {
                                    PlatformForumListView(
                                        store: store,
                                        isCompactPhone: true,
                                        onSelectPost: { post in
                                            compactSpacesPath = [post.id]
                                        }
                                    )
                                } else if store.activeSpaceLensId == nil {
                                    SpacesSwitcherView(store: store, isCompactPhone: true)
                                } else {
                                    SpaceWorkingListView(
                                        store: store,
                                        isCompactPhone: true,
                                        onSelectPost: { post in
                                            compactSpacesPath = [post.id]
                                        }
                                    )
                                }
                            }
                            #if os(iOS)
                            .toolbar(.hidden, for: .navigationBar)
                            #endif
                            .navigationDestination(for: String.self) { _ in
                                SpaceDetailReaderView(
                                    store: store,
                                    isCompactPhone: true,
                                    onBack: { compactSpacesPath.removeAll() }
                                )
                                #if os(iOS)
                                .toolbar(.hidden, for: .navigationBar)
                                #endif
                            }
                        }
                    case .activity:
                        NavigationStack(path: $compactActivityPath) {
                            AlkemioNotificationsFeedView(
                                store: store,
                                showCloseButton: false,
                                titleOverride: ClarityStrings.navActivity,
                                isCompactPhone: true,
                                onPushDetail: { notificationId in
                                    compactActivityPath = [notificationId]
                                }
                            )
                            #if os(iOS)
                            .toolbar(.hidden, for: .navigationBar)
                            #endif
                            .navigationDestination(for: String.self) { notificationId in
                                ActivityDetailCanvasView(
                                    store: store,
                                    notificationId: notificationId,
                                    isCompactPhone: true,
                                    onBack: { compactActivityPath.removeAll() }
                                )
                                #if os(iOS)
                                .toolbar(.hidden, for: .navigationBar)
                                #endif
                            }
                        }
                    case .settings:
                        compactSettingsTabView
                    }
                    if (selectedTab != .chats || compactNavigationPath.isEmpty)
                        && (selectedTab != .spaces || compactSpacesPath.isEmpty)
                        && (selectedTab != .activity || compactActivityPath.isEmpty)
                    {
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
                    onOpenReactionsSheet: { reactionsSheetItem = target },
                    onOpenReadBySheet: { readers in readBySheetReaders = readers },
                    onRequestDelete: { item in confirmDeleteItem = item }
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
            // Compact Chats Header: own avatar, "Chats", bell with unread badge, New Chat (>= 44pt targets)
            HStack(spacing: ClarityTokens.Space.s8) {
                Button {
                    Task { await store.openMyProfile() }
                } label: {
                    AvatarView(
                        monogram: store.myProfile?.avatarMonogram ?? "ME",
                        colorIndex: store.myProfile?.avatarColorIndex ?? 0,
                        avatarMxc: store.myProfile?.avatarMxcUri,
                        size: 34,
                        store: store
                    )
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.a11yEditProfile)

                Text(ClarityStrings.navChats)
                    .font(ClarityTokens.Typography.display.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)

                Spacer()

                Button {
                    store.showNewChatSheet = true
                } label: {
                    ClarityIconView(.actionNewChat, size: 19, lineWidth: 1.8)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.chatlistNewChat)
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .padding(.top, 4)
            .padding(.bottom, 4)

            // Search bar below header (§8.3)
            HStack(spacing: 8) {
                ClarityIconView(.actionSearch, size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                TextField(ClarityStrings.chatlistSearchPlaceholder, text: $localSearchQuery)
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.bodySmall.font)
                if !localSearchQuery.isEmpty {
                    Button { localSearchQuery = "" } label: {
                        ClarityIconView(.actionClose, size: 12, lineWidth: 2)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .frame(width: 28, height: 28)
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

            FolderStripView(store: store)
                .frame(minHeight: 44)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            List(filteredRooms, id: \.id) { room in
                compactChatRow(room)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.selectRoom(room.id)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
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
                                room.unreadCount > 0 || room.isMarkedUnread ? "Read" : ClarityStrings.filterUnread,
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
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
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
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(ClarityStrings.a11yChatList)
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    /// Mobile Clarity §8.3 chat row: `72 pt` height, `52 pt` avatar, `16 pt` side gutter.
    private func compactChatRow(_ room: FfiRoomSummary) -> some View {
        let hasActiveCall = !room.activeCallParticipants.isEmpty
            || store.activeCall?.roomId == room.id
            || store.activeCallRoomIds.contains(room.id)

        return HStack(spacing: ClarityTokens.Space.s12) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(
                    monogram: room.avatarMonogram,
                    colorIndex: room.avatarColorIndex,
                    avatarMxc: store.roomAvatarMxc(for: room),
                    size: 52,
                    store: store
                )
                if let presence = store.resolvedPeerPresence(for: room) {
                    PresenceDotView(
                        presence: presence,
                        size: 12,
                        strokeColor: ClarityTokens.Colors.surfaceCanvas,
                        strokeWidth: 2
                    )
                    .offset(x: 1, y: 1)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if room.kind == .group {
                        ClarityIconView(.peopleUsers, size: 13, lineWidth: 1.8)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    Text(room.title)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    if room.isVirtualContributor {
                        Text("AI")
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(ClarityTokens.Colors.surfaceSelected, in: Capsule(style: .circular))
                    }
                    if room.isMuted {
                        ClarityIconView(.actionMute, size: 12, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    Spacer(minLength: 4)
                    if let ts = room.lastMessageTsMs {
                        Text(formatCompactTimestamp(ts))
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                }

                HStack(spacing: 6) {
                    if !room.typingNames.isEmpty {
                        Text("\(room.typingNames[0]) is \(ClarityStrings.chatlistTyping)")
                            .font(ClarityTokens.Typography.bodySmall.font)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                            .lineLimit(1)
                    } else if let draft = room.draftText, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        HStack(spacing: 3) {
                            Text(ClarityStrings.chatlistDraftPrefix)
                                .font(ClarityTokens.Typography.bodySmall.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.danger)
                            Text(draft)
                                .font(ClarityTokens.Typography.bodySmall.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text(room.lastMessagePreview ?? "")
                            .font(ClarityTokens.Typography.bodySmall.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if hasActiveCall {
                        HStack(spacing: 3) {
                            ClarityIconView(.callPhone, size: 10, lineWidth: 2)
                            Text("Live")
                                .font(ClarityTokens.Typography.badge.font)
                        }
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(ClarityTokens.Colors.success, in: Capsule(style: .circular))
                    }

                    if room.highlightCount > 0 {
                        Text("@")
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                            .frame(width: 20, height: 20)
                            .background(ClarityTokens.Colors.accent, in: Circle())
                    }

                    if room.unreadCount > 0 {
                        ClarityCountBadge(count: Int(room.unreadCount), isMuted: room.isMuted)
                    } else if room.isMarkedUnread {
                        Circle()
                            .fill(ClarityTokens.Colors.accent)
                            .frame(width: 9, height: 9)
                    } else if room.isPinned {
                        ClarityIconView(.actionPin, size: 12, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                }
            }
        }
        .frame(height: 72)
    }

    /// Full-parity pushed chat on iPhone: reuses `TimelineView(store:)` (bottom-anchoring,
    /// read-marking, pagination, attachments, upload progress, retry, reply quotes, typing,
    /// reactions, Forward sheet, Delete confirmation) inside `NavigationStack`.
    private func compactPushedTimelineView(roomId: String) -> some View {
        let room = store.selectedRoom ?? store.rooms.first(where: { $0.id == roomId })
        return TimelineView(
            store: store,
            showHeader: false,
            onMobileLongPressMessage: { item in
                longPressedMessage = item
            }
        )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceCanvas)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if let room {
                        Button {
                            store.toggleInspector(.roomInfo)
                        } label: {
                            HStack(spacing: 8) {
                                AvatarView(
                                    monogram: room.avatarMonogram,
                                    colorIndex: room.avatarColorIndex,
                                    avatarMxc: store.roomAvatarMxc(for: room),
                                    size: 30,
                                    store: store
                                )
                                VStack(alignment: .leading, spacing: 0) {
                                    Text(room.title)
                                        .font(ClarityTokens.Typography.rowTitle.font)
                                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                        .lineLimit(1)
                                    Text(room.kind == .direct ? ClarityStrings.inspectorContactInfo : ClarityStrings.inspectorGroupInfo)
                                        .font(ClarityTokens.Typography.badge.font)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if let room, MessengerStore.canStartCall(in: room) {
                        Menu {
                            Button {
                                Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
                            } label: {
                                Label(ClarityStrings.headerVoiceCall, systemImage: "phone")
                            }
                            Button {
                                Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
                            } label: {
                                Label(ClarityStrings.headerVideoCall, systemImage: "video")
                            }
                        } label: {
                            ClarityIconView(.callPhone, size: 17, lineWidth: 1.8)
                                .foregroundStyle(ClarityTokens.Colors.accent)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel(ClarityStrings.headerVoiceCall)
                    }
                }
            }
            #endif
            .sheet(isPresented: Binding(
                get: { store.inspectorMode != .none },
                set: { if !$0 { store.inspectorMode = .none } }
            )) {
                InspectorView(store: store)
            }
    }

    private var compactSettingsTabView: some View {
        SettingsSheetView(store: store)
    }

    private var compactBottomTabBar: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)
            HStack(spacing: 0) {
                let visibleTabs = MobileRootTab.allCases.filter { tab in
                    tab != .spaces || store.experimentalSpacesEnabled
                }
                ForEach(visibleTabs) { tab in
                    let isSelected = (selectedTab == tab)
                    Button {
                        MobileHaptics.selection()
                        selectedTab = tab
                        if tab == .spaces {
                            if isSelected && store.activeSpaceLensId != nil {
                                compactSpacesPath.removeAll()
                                Task { await store.selectSpaceLens(nil) }
                            } else {
                                store.selectNavSection(.spaces)
                            }
                        } else if tab == .activity {
                            store.selectNavSection(.activity)
                        } else if tab == .chats {
                            store.selectNavSection(.chats)
                        } else {
                            store.cancelNotificationDwellTimer()
                        }
                    } label: {
                        VStack(spacing: 4) {
                            ZStack(alignment: .topTrailing) {
                                ClarityIconView(tab.icon, size: 22, lineWidth: isSelected ? 2.1 : 1.75)
                                    .foregroundStyle(
                                        isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                                    )
                                if tab == .chats && store.effectiveBadgeCount > 0 {
                                    ClarityCountBadge(count: Int(store.effectiveBadgeCount), isMuted: false)
                                        .offset(x: 10, y: -5)
                                } else if tab == .activity && store.activityNeedsYouBadgeCount > 0 {
                                    ClarityCountBadge(count: Int(store.activityNeedsYouBadgeCount), isMuted: false)
                                        .offset(x: 10, y: -5)
                                }
                            }
                            Text(tab.title)
                                .font(ClarityTokens.Typography.badge.font.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(
                                    isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                                )
                        }
                        .frame(maxWidth: .infinity, minHeight: 49)
                        .padding(.vertical, 6)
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
                    CallStageView(store: store, fixedElapsedSeconds: fixedCallElapsedSeconds)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if store.isCallChatVisible {
                        Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                        InCallChatPane(store: store)
                            .frame(width: 320)
                    }
                } else if store.isActivitySectionActive {
                    // ADR-0016: Activity owns both Column 2 (feed) and Column 3 (detail canvas).
                    AlkemioNotificationsFeedView(
                        store: store,
                        showCloseButton: false,
                        isCompactPhone: false
                    )
                    .frame(width: breakpoint.sidebarWidth)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

                    ActivityDetailCanvasView(store: store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ClarityTokens.Colors.surfaceCanvas)
                } else if store.isSpacesSectionActive {
                    GeometryReader { tabletGeo in
                        let logicalWidth = UInt32(max(600, Int(tabletGeo.size.width.rounded()) + Int(breakpoint.railWidth)))
                        let dockedMode: FfiDockedMemoLayoutMode? = store.dockedSpaceMemoId != nil
                            ? resolveDockedMemoLayout(windowWidthLogical: logicalWidth)
                            : nil
                        let hideSidebarForMemo = (dockedMode != nil && dockedMode != .fullWorkbench)

                        HStack(spacing: 0) {
                            if !hideSidebarForMemo {
                                Group {
                                    if store.isPlatformForumActive && !store.showSpaceSwitcherSidebar {
                                        PlatformForumListView(store: store, isCompactPhone: false)
                                    } else if store.activeSpaceLensId == nil || store.showSpaceSwitcherSidebar {
                                        SpacesSwitcherView(store: store, isCompactPhone: false)
                                    } else {
                                        SpaceWorkingListView(store: store, isCompactPhone: false)
                                    }
                                }
                                .frame(width: breakpoint.sidebarWidth)
                                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                            }

                            SpaceDetailReaderView(
                                store: store,
                                isCompactPhone: false,
                                windowWidthLogical: logicalWidth
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(ClarityTokens.Colors.surfaceCanvas)
                        }
                    }
                } else {
                    ChatListView(store: store)
                        .frame(width: breakpoint.sidebarWidth)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

                    TimelineView(
                        store: store,
                        onMobileLongPressMessage: { item in
                            longPressedMessage = item
                        }
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(ClarityTokens.Colors.surfaceCanvas)
                        .overlay {
                            if let target = longPressedMessage {
                                TelegramLongPressOverlay(
                                    item: target,
                                    store: store,
                                    onDismiss: { longPressedMessage = nil },
                                    onOpenEmojiPicker: { emojiPickerTargetItem = target },
                                    onOpenReactionsSheet: { reactionsSheetItem = target },
                                    onOpenReadBySheet: { readers in readBySheetReaders = readers },
                                    onRequestDelete: { item in confirmDeleteItem = item }
                                )
                            }
                        }
                        .clipped()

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
        .sheet(isPresented: $store.showPostComposerSheet) {
            SpacePostComposerView(store: store)
        }
        .sheet(isPresented: $store.showStandaloneDocSheet) {
            SpaceStandaloneDocumentSheet(store: store)
        }
        .sheet(isPresented: $store.showSpaceSearchSheet) {
            SpaceSearchSheetView(store: store)
        }
        .sheet(isPresented: $store.showSpaceApplicationSheet) {
            SpaceApplicationSheetView(store: store)
        }
    }
}

private struct IdentifiableDocumentID: Identifiable {
    let id: String
}

private extension View {
    @ViewBuilder
    func fullScreenCoverIfSupported<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        #if os(iOS)
        self.fullScreenCover(item: item, onDismiss: onDismiss, content: content)
        #else
        self.sheet(item: item, onDismiss: onDismiss, content: content)
        #endif
    }
}
