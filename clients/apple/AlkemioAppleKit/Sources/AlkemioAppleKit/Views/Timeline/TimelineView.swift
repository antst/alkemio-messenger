import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import PhotosUI
import UIKit
#endif

/// Unified Telegram-grade Conversation Timeline & Composer canvas.
public struct TimelineView: View {
    @Bindable var store: MessengerStore
    @State private var showFileImporter: Bool = false
    #if os(iOS)
    @State private var showPhotoPicker: Bool = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    #endif
    @State private var pendingPickerTarget: (roomId: String, sessionEpoch: UInt64)?
    @State private var isDropTargeted: Bool = false
    @State private var showComposerEmojiPicker: Bool = false
    @State private var composerInsertion: ComposerInsertionRequest?
    @State private var isViewportAtBottom: Bool = true
    @State private var positionedRoomId: String?
    @State private var scrollToBottomTrigger: UInt64 = 0
    @State private var pendingDeleteTarget: (item: FfiTimelineItem, sessionEpoch: UInt64)?
    @State private var pendingResetTarget: (roomId: String, sessionEpoch: UInt64)?
    @State private var selectedMentionIndex: Int = 0
    @State private var dismissedMentionQuery: String?

    // Timeline-level overlay state (§3.5 Floating Hover Toolbar, §3.6 Pill-Anchored Reaction Popover)
    @State private var overlayBridge = TimelineOverlayCoordinateBridge()
    @State private var timelineViewportSize: CGSize = .zero
    @State private var hoveredRow: (messageId: String, isOutgoing: Bool, rect: CGRect)?
    @State private var hoverShowTask: Task<Void, Never>?
    @State private var hoverHideTask: Task<Void, Never>?
    @State private var isPointerInHoverToolbar: Bool = false
    @State private var reactionPopoverTarget: (item: FfiTimelineItem, initialEmoji: String?, anchorRect: CGRect)?
    @State private var reactionPopoverSelectedEmoji: String?
    @State private var reactionPopoverSenders: [FfiReactionSender] = []
    @State private var reactionPopoverLoading: Bool = false
    @State private var reactionPopoverError: String?
    @State private var reactionPopoverFetchTask: Task<Void, Never>?
    @State private var emojiPickerTarget: (item: FfiTimelineItem, anchorRect: CGRect)?
    @State private var readByPopoverTarget: (item: FfiTimelineItem, readers: [FfiMessageReader], anchorRect: CGRect)?
    @State private var readByHoverDelayTask: Task<Void, Never>?

    private static let timelineOverlayCoordinateSpace = "alkemioTimelineOverlay"

    /// Returns `true` only when a media item's body is a plain-text Matrix filename fallback
    /// with no HTML formatting and no user/room mentions (matching Rust `optional_caption` 1:1).
    public static func isRedundantAttachmentFilename(for item: FfiTimelineItem) -> Bool {
        guard item.mediaMxcUri != nil,
              item.bodyHtml == nil,
              item.mentionedUserIds.isEmpty,
              !item.mentionsRoom,
              let filename = item.mediaFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
              !filename.isEmpty
        else {
            return false
        }
        return item.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines) == filename
    }

    private let showHeader: Bool
    private let isSurfaceVisible: Bool
    private let onMobileLongPressMessage: ((FfiTimelineItem) -> Void)?

    public init(
        store: MessengerStore,
        showHeader: Bool = true,
        isSurfaceVisible: Bool = true,
        onMobileLongPressMessage: ((FfiTimelineItem) -> Void)? = nil
    ) {
        self.store = store
        self.showHeader = showHeader
        self.isSurfaceVisible = isSurfaceVisible
        self.onMobileLongPressMessage = onMobileLongPressMessage
    }

    public var body: some View {
        timelineContent
            .onChange(of: isSurfaceVisible) { _, visible in
                if !visible {
                    reactionPopoverTarget = nil
                    emojiPickerTarget = nil
                    readByPopoverTarget = nil
                    hoveredRow = nil
                    isPointerInHoverToolbar = false
                }
            }
    }

    @ViewBuilder
    private var timelineContent: some View {
        if let room = store.selectedRoom, !store.pendingUnreadOpenAwaitingRealSummary {
            VStack(spacing: 0) {
                if showHeader {
                    roomHeader(room)
                    Divider()
                }

                if !room.activeCallParticipants.isEmpty && store.callSurfaceMode == .hidden {
                    HStack(spacing: 10) {
                        Image(systemName: "phone.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Color.green, in: Circle())
                        let count = room.activeCallParticipants.count
                        Text(count == 1 ? "Call in progress · 1 participant" : "Call in progress · \(count) participants")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Button("Join Audio") {
                            Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .controlSize(.small)
                        Button("Join Video") {
                            Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Color.green.opacity(0.12))
                    Divider()
                }

                ZStack(alignment: .topLeading) {
                    messageList(room: room)
                        .background(
                            ZStack {
                                TimelineOverlayContainerProbe(bridge: overlayBridge)
                                GeometryReader { geo in
                                    Color.clear
                                        .onAppear { timelineViewportSize = geo.size }
                                        .onChange(of: geo.size) { _, newSize in
                                            timelineViewportSize = newSize
                                        }
                                }
                            }
                            .allowsHitTesting(false)
                        )

                    timelineFloatingOverlays

                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                            .background(Color.accentColor.opacity(0.08))
                            .overlay {
                                Label("Drop to attach", systemImage: "paperclip")
                                    .font(.headline)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(12)
                    }
                }
                .coordinateSpace(name: Self.timelineOverlayCoordinateSpace)
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDroppedFiles(providers, targetRoomId: room.id)
                }

                Divider()
                composerBar
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                let target = pendingPickerTarget
                pendingPickerTarget = nil
                guard let target,
                      case .success(let urls) = result,
                      let url = urls.first
                else { return }
                store.stagePickedFile(
                    url: url,
                    targetRoomId: target.roomId,
                    expectedSessionEpoch: target.sessionEpoch
                )
            }
            #if os(iOS)
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotoItems,
                maxSelectionCount: 5,
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .onChange(of: selectedPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let items = newItems
                selectedPhotoItems = []
                let target = pendingPickerTarget ?? store.selectedRoomId.map {
                    (roomId: $0, sessionEpoch: store.sessionEpoch)
                }
                pendingPickerTarget = nil
                guard let target else { return }
                Task {
                    await importSelectedPhotosPickerItems(
                        items,
                        store: store,
                        targetRoomId: target.roomId,
                        expectedSessionEpoch: target.sessionEpoch
                    )
                }
            }
            #endif
            .sheet(
                isPresented: Binding(
                    get: { store.forwardMessageTarget != nil },
                    set: { if !$0 { store.forwardMessageTarget = nil } }
                )
            ) {
                if let target = store.forwardMessageTarget {
                    ForwardMessageSheet(item: target, store: store) {
                        store.forwardMessageTarget = nil
                    }
                }
            }
        } else if store.selectedRoomId != nil && store.pendingOpeningRoomId == store.selectedRoomId {
            VStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)
                Text("Opening chat…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Cancel") {
                    store.cancelPendingRoomOpen()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyState
        }
    }

    private func roomHeader(_ room: FfiRoomSummary) -> some View {
        let peerPresence = store.resolvedPeerPresence(for: room)

        return HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                AvatarView(
                    monogram: room.avatarMonogram,
                    colorIndex: room.avatarColorIndex,
                    avatarMxc: store.roomAvatarMxc(for: room),
                    size: 34,
                    store: store
                )
                if let peerPresence {
                    PresenceDotView(
                        presence: peerPresence,
                        size: 9,
                        strokeColor: ClarityTokens.Colors.surfaceCanvas,
                        strokeWidth: 2
                    )
                    .offset(x: 1, y: 1)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(room.title)
                        .font(ClarityTokens.Typography.title.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    if room.isVirtualContributor {
                        HStack(spacing: 3) {
                            ClarityIconView(.statusSparkles, size: 9.5, lineWidth: 1.75)
                            Text("AI")
                                .font(ClarityTokens.Typography.badge.font)
                        }
                        .foregroundStyle(ClarityTokens.Colors.ai)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(ClarityTokens.Colors.ai.opacity(0.14), in: Capsule(style: .circular))
                    }
                }
                if let typing = store.typingIndicatorText(for: room) {
                    Text(typing)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .lineLimit(1)
                } else if let presence = peerPresence {
                    let presenceText: String = {
                        switch presence {
                        case .online: return ClarityStrings.headerOnline
                        case .unavailable: return ClarityStrings.headerAway
                        case .offline: return ClarityStrings.headerOffline
                        }
                    }()
                    Text(presenceText)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(presence == .online ? ClarityTokens.Colors.success : ClarityTokens.Colors.textSecondary)
                        .lineLimit(1)
                } else if let topic = room.topic, !topic.isEmpty {
                    Text(topic)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(1)
                } else {
                    Text(room.isVirtualContributor ? ClarityStrings.profileAiAssistant : (room.kind == .direct ? "Direct chat" : "Group chat"))
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                if MessengerStore.canStartCall(in: room) {
                    ClarityIconButton(
                        icon: .callPhone,
                        size: 16,
                        buttonSize: 32,
                        helpText: ClarityStrings.headerVoiceCall
                    ) {
                        Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
                    }
                    .accessibilityLabel(ClarityStrings.a11yStartVoiceCall)

                    ClarityIconButton(
                        icon: .callVideo,
                        size: 16,
                        buttonSize: 32,
                        helpText: ClarityStrings.headerVideoCall
                    ) {
                        Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
                    }
                    .accessibilityLabel(ClarityStrings.a11yStartVideoCall)
                } else if room.canResetConversation {
                    ClarityIconButton(
                        icon: .statusRefresh,
                        size: 15,
                        buttonSize: 32,
                        helpText: "Reset AI Conversation"
                    ) {
                        pendingResetTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                    }
                    .onChange(of: store.selectedRoomId) { _, _ in
                        pendingResetTarget = nil
                    }
                    .onChange(of: store.sessionEpoch) { _, _ in
                        pendingResetTarget = nil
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

                ClarityIconButton(
                    icon: .actionSearch,
                    size: 16,
                    buttonSize: 32,
                    helpText: "\(ClarityStrings.headerSearchInChat) (⌘F)",
                    foreground: store.inspectorMode == .search
                        ? ClarityTokens.Colors.accent
                        : ClarityTokens.Colors.textSecondary
                ) {
                    store.toggleInspector(.search)
                }
                .accessibilityLabel(ClarityStrings.a11ySearchInChat)

                ClarityIconButton(
                    icon: .composerImage,
                    size: 16,
                    buttonSize: 32,
                    helpText: ClarityStrings.inspectorShared,
                    foreground: store.inspectorMode == .sharedMedia
                        ? ClarityTokens.Colors.accent
                        : ClarityTokens.Colors.textSecondary
                ) {
                    store.openSharedContent(tab: .media)
                }
                .accessibilityLabel(ClarityStrings.inspectorShared)

                ClarityIconButton(
                    icon: .messageInfo,
                    size: 16,
                    buttonSize: 32,
                    helpText: "\(ClarityStrings.headerChatInfo) (⌘⇧I)",
                    foreground: store.inspectorMode == .roomInfo
                        ? ClarityTokens.Colors.accent
                        : ClarityTokens.Colors.textSecondary
                ) {
                    store.toggleInspector(.roomInfo)
                }
                .accessibilityLabel(ClarityStrings.a11yToggleInspector)
            }
        }
        .padding(.horizontal, 20)
        .frame(height: ClarityTokens.Layout.headerHeight)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private func buildTimelineRows(
        from items: [FfiTimelineItem],
        room: FfiRoomSummary
    ) -> [TimelineRowModel] {
        var itemsById: [String: FfiTimelineItem] = Dictionary(minimumCapacity: items.count)
        for item in items {
            itemsById[item.id] = item
        }
        let myActorId = store.myActorId
        let dividerEventId = store.unreadDividerBeforeEventId
        let highlightedId = store.scrollToMessageId
        let linkPreviewsEnabled = store.linkPreviewsEnabled
        let activeTransfers = store.activeMediaTransfers
        var rows: [TimelineRowModel] = []
        rows.reserveCapacity(items.count)
        var previous: FfiTimelineItem?
        for (index, item) in items.enumerated() {
            let next = (index + 1 < items.count) ? items[index + 1] : nil
            let replyTarget = item.replyToId.flatMap { itemsById[$0] }
            let replyTargetSenderName = replyTarget.map {
                store.displayName(for: $0.senderId, fallback: $0.senderName)
            }
            let isOutgoing = (myActorId != nil && item.senderId == myActorId)
            let isReadByPeer = MessengerStore.isOutgoingMessageRead(
                item: item,
                room: room,
                myActorId: myActorId
            )
            let hasActiveUpload = item.sendState == .localEcho && activeTransfers[item.id] != nil
            let showDate = shouldShowDateDivider(item: item, previous: previous)
            let showUnread = (dividerEventId == item.id)
            let showHeader = shouldShowSenderHeader(item: item, previous: previous) || showDate || showUnread
            let isLastInTurn: Bool = {
                guard let next else { return true }
                if shouldShowSenderHeader(item: next, previous: item) { return true }
                if shouldShowDateDivider(item: next, previous: item) { return true }
                if dividerEventId == next.id { return true }
                return false
            }()
            let showContinuationTimestamp: Bool = {
                guard !showHeader, let previous else { return false }
                return (item.timestampMs / 60_000) != (previous.timestampMs / 60_000)
            }()
            rows.append(
                TimelineRowModel(
                    item: item,
                    senderDisplayName: store.displayName(for: item.senderId, fallback: item.senderName),
                    senderAvatarMxc: item.senderAvatarMxc ?? store.avatarMxc(for: item.senderId),
                    showSenderHeader: showHeader,
                    isLastInTurn: isLastInTurn,
                    showContinuationTimestamp: showContinuationTimestamp,
                    isFirstRowInTimeline: index == 0,
                    showDateDivider: showDate,
                    showUnreadDividerBefore: showUnread,
                    isOutgoing: isOutgoing,
                    isReadByPeer: isReadByPeer,
                    isHighlighted: highlightedId == item.id,
                    hasActiveUpload: hasActiveUpload,
                    linkPreviewsEnabled: linkPreviewsEnabled,
                    replyTarget: replyTarget,
                    replyTargetSenderName: replyTargetSenderName
                )
            )
            previous = item
        }
        return rows
    }

    private func messageList(room: FfiRoomSummary) -> some View {
        let rows = buildTimelineRows(from: store.timeline, room: room)
        return NativeTimelineListView(
            roomId: room.id,
            roomSelectionEpoch: store.roomSelectionEpoch,
            sessionEpoch: store.sessionEpoch,
            isSurfaceVisible: isSurfaceVisible,
            rows: rows,
            unreadCount: room.unreadCount,
            isMarkedUnread: room.isMarkedUnread,
            manualUnreadEpoch: store.manualUnreadEpoch(for: room.id),
            historyNextBatch: store.historyNextBatch,
            isLoadingHistory: store.isLoadingHistory,
            unreadDividerBeforeEventId: store.unreadDividerBeforeEventId,
            scrollToMessageId: store.scrollToMessageId,
            scrollToMessageNonce: store.scrollToMessageNonce,
            scrollToBottomTrigger: scrollToBottomTrigger,
            paginationRestoreGeneration: store.paginationRestoreGeneration,
            pinnedSearchMessageId: store.pinnedSearchMessageId,
            onLoadOlderHistory: { reportedRoomId, reportedSelectionEpoch, reportedSessionEpoch in
                guard store.selectedRoomId == reportedRoomId,
                      store.roomSelectionEpoch == reportedSelectionEpoch,
                      store.sessionEpoch == reportedSessionEpoch
                else { return }
                Task {
                    guard store.selectedRoomId == reportedRoomId,
                          store.roomSelectionEpoch == reportedSelectionEpoch,
                          store.sessionEpoch == reportedSessionEpoch
                    else { return }
                    await store.hydrateRoomHistory(roomId: reportedRoomId, paginateOlder: true)
                }
            },
            onViewportStateChanged: { reportedRoomId, reportedSelectionEpoch, reportedSessionEpoch, atBottom, isPositioned in
                guard reportedRoomId == store.selectedRoomId,
                      reportedSelectionEpoch == store.roomSelectionEpoch,
                      reportedSessionEpoch == store.sessionEpoch
                else { return }
                isViewportAtBottom = atBottom
                positionedRoomId = isPositioned ? reportedRoomId : nil
            },
            onReachedBottom: { reportedRoomId, reportedSelectionEpoch, reportedSessionEpoch, reportedNewestSentEventId, reportedWasMarkedUnread, reportedManualUnreadEpoch in
                guard store.selectedRoomId == reportedRoomId,
                      store.roomSelectionEpoch == reportedSelectionEpoch,
                      store.sessionEpoch == reportedSessionEpoch
                else { return }
                Task {
                    guard store.selectedRoomId == reportedRoomId,
                          store.roomSelectionEpoch == reportedSelectionEpoch,
                          store.sessionEpoch == reportedSessionEpoch
                    else { return }
                    await store.markCurrentRoomReadIfNeeded(
                        target: .pinned(
                            eventId: reportedNewestSentEventId,
                            allowEmptyUnreadClear: reportedWasMarkedUnread,
                            expectedManualUnreadEpoch: reportedManualUnreadEpoch
                        )
                    )
                }
            },
            onDidScrollToMessage: { reportedRoomId, reportedSelectionEpoch, reportedSessionEpoch, messageId, nonce in
                store.didExecuteScrollToMessage(
                    roomId: reportedRoomId,
                    roomSelectionEpoch: reportedSelectionEpoch,
                    sessionEpoch: reportedSessionEpoch,
                    messageId: messageId,
                    nonce: nonce
                )
            },
            onCancelScrollToMessage: { reportedRoomId, reportedSelectionEpoch, reportedSessionEpoch, nonce in
                store.cancelPendingScrollToMessage(
                    roomId: reportedRoomId,
                    roomSelectionEpoch: reportedSelectionEpoch,
                    sessionEpoch: reportedSessionEpoch,
                    nonce: nonce
                )
            },
            rowContent: { row in
                VStack(alignment: .leading, spacing: 0) {
                    if row.showDateDivider {
                        datePill(timestampMs: row.item.timestampMs)
                    }
                    if row.showUnreadDividerBefore {
                        unreadDividerView
                    }
                    #if os(iOS)
                    MobileSwipeToReplyRow(onReply: {
                        store.beginReply(to: row.item)
                    }) {
                        MessageRowView(
                            item: row.item,
                            senderDisplayName: row.senderDisplayName,
                            senderAvatarMxc: row.senderAvatarMxc,
                            showSenderHeader: row.showSenderHeader,
                            isLastInTurn: row.isLastInTurn,
                            showContinuationTimestamp: row.showContinuationTimestamp,
                            isFirstRowInTimeline: row.isFirstRowInTimeline || row.showDateDivider || row.showUnreadDividerBefore,
                            isOutgoing: row.isOutgoing,
                            isReadByPeer: row.isReadByPeer,
                            isHighlighted: row.isHighlighted,
                            replyTarget: row.replyTarget,
                            replyTargetSenderName: row.replyTargetSenderName,
                            store: store,
                            overlayCoordinateSpaceName: Self.timelineOverlayCoordinateSpace,
                            overlayBridge: overlayBridge,
                            onRowHoverChanged: { hovering, rect in
                                handleRowHover(item: row.item, isOutgoing: row.isOutgoing, hovering: hovering, rect: rect)
                            },
                            onInspectReactions: { initialEmoji, anchorRect in
                                openReactionPopover(for: row.item, initialEmoji: initialEmoji, anchorRect: anchorRect)
                            },
                            onOpenEmojiPicker: { anchorRect in
                                openEmojiPicker(for: row.item, anchorRect: anchorRect)
                            },
                            onRequestDelete: {
                                pendingDeleteTarget = (item: row.item, sessionEpoch: store.sessionEpoch)
                            },
                            onInspectReaders: { anchorRect in
                                openReadByPopover(for: row.item, anchorRect: anchorRect)
                            },
                            onCheckmarkHoverChanged: { hovering, anchorRect in
                                handleCheckmarkHover(for: row.item, hovering: hovering, anchorRect: anchorRect)
                            },
                            onMobileLongPress: onMobileLongPressMessage
                        )
                    }
                    #else
                    MessageRowView(
                        item: row.item,
                        senderDisplayName: row.senderDisplayName,
                        senderAvatarMxc: row.senderAvatarMxc,
                        showSenderHeader: row.showSenderHeader,
                        isLastInTurn: row.isLastInTurn,
                        showContinuationTimestamp: row.showContinuationTimestamp,
                        isFirstRowInTimeline: row.isFirstRowInTimeline || row.showDateDivider || row.showUnreadDividerBefore,
                        isOutgoing: row.isOutgoing,
                        isReadByPeer: row.isReadByPeer,
                        isHighlighted: row.isHighlighted,
                        replyTarget: row.replyTarget,
                        replyTargetSenderName: row.replyTargetSenderName,
                        store: store,
                        overlayCoordinateSpaceName: Self.timelineOverlayCoordinateSpace,
                        overlayBridge: overlayBridge,
                        onRowHoverChanged: { hovering, rect in
                            handleRowHover(item: row.item, isOutgoing: row.isOutgoing, hovering: hovering, rect: rect)
                        },
                        onInspectReactions: { initialEmoji, anchorRect in
                            openReactionPopover(for: row.item, initialEmoji: initialEmoji, anchorRect: anchorRect)
                        },
                        onOpenEmojiPicker: { anchorRect in
                            openEmojiPicker(for: row.item, anchorRect: anchorRect)
                        },
                        onRequestDelete: {
                            pendingDeleteTarget = (item: row.item, sessionEpoch: store.sessionEpoch)
                        },
                        onInspectReaders: { anchorRect in
                            openReadByPopover(for: row.item, anchorRect: anchorRect)
                        },
                        onCheckmarkHoverChanged: { hovering, anchorRect in
                            handleCheckmarkHover(for: row.item, hovering: hovering, anchorRect: anchorRect)
                        },
                        onMobileLongPress: nil
                    )
                    #endif
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        )
        .onChange(of: store.selectedRoomId) { _, _ in
            pendingDeleteTarget = nil
            positionedRoomId = nil
            dismissAllTimelineOverlays()
        }
        .onChange(of: store.roomSelectionEpoch) { _, _ in
            pendingDeleteTarget = nil
            positionedRoomId = nil
            dismissAllTimelineOverlays()
        }
        .onChange(of: store.sessionEpoch) { _, _ in
            pendingDeleteTarget = nil
            positionedRoomId = nil
            dismissAllTimelineOverlays()
        }
        .onDisappear {
            pendingDeleteTarget = nil
            dismissAllTimelineOverlays()
        }
        .confirmationDialog(
            "Delete this message?",
            isPresented: Binding(
                get: { pendingDeleteTarget != nil },
                set: { if !$0 { pendingDeleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let target = pendingDeleteTarget {
                    pendingDeleteTarget = nil
                    Task {
                        await store.redact(
                            item: target.item,
                            expectedSessionEpoch: target.sessionEpoch,
                            expectedSelectedRoomId: target.item.roomId
                        )
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteTarget = nil
            }
        } message: {
            Text("This message will be removed for everyone in the conversation.")
        }
        .overlay(alignment: .bottomTrailing) {
            if !isViewportAtBottom {
                scrollToBottomButton(unreadCount: room.unreadCount) {
                    store.clearHighlightedSearchHit()
                    scrollToBottomTrigger &+= 1
                }
                .padding(.trailing, 18)
                .padding(.bottom, 14)
            }
        }
    }

    private var unreadDividerView: some View {
        HStack(spacing: 10) {
            Rectangle()
                .fill(Color.accentColor.opacity(0.35))
                .frame(height: 1)
            Text("Unread Messages")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
            Rectangle()
                .fill(Color.accentColor.opacity(0.35))
                .frame(height: 1)
        }
        .padding(.vertical, 6)
    }

    private func scrollToBottomButton(
        unreadCount: UInt32,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .top) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.regularMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)

                if unreadCount > 0 {
                    Text(unreadCount > 99 ? "99+" : "\(unreadCount)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.accentColor, in: Capsule())
                        .offset(y: -10)
                }
            }
        }
        .buttonStyle(.plain)
        .help(unreadCount > 0 ? "Jump to bottom (\(unreadCount) unread)" : "Scroll to bottom")
    }

    private var composerBar: some View {
        VStack(spacing: 0) {
            // Reply or Edit context strip
            switch store.composerMode {
            case .normal:
                EmptyView()
            case .reply(let target):
                composerContextStrip(
                    icon: "arrowshape.turn.up.left.fill",
                    title: "Replying to \(store.displayName(for: target.senderId, fallback: target.senderName))",
                    snippet: target.maskedPreviewText
                )
            case .edit(let target):
                composerContextStrip(
                    icon: "pencil",
                    title: "Editing message",
                    snippet: target.bodyPlain
                )
            }

            // Staged clipboard/dropped attachments preview strip
            let staged = store.currentStagedAttachments
            if !staged.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(staged) { attachment in
                            StagedAttachmentChipView(attachment: attachment) {
                                store.removeStagedAttachment(id: attachment.id)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .background(Color.primary.opacity(0.03))
                Divider()
            }

            // Inline `@mention` autocomplete (room members + `@room`)
            let activeMentionQuery = store.activeMentionQuery(in: store.composerText)
            let activeMentionSuggestions: [MentionCandidate] = {
                guard let mentionQuery = activeMentionQuery,
                      dismissedMentionQuery != mentionQuery.query
                else { return [] }
                return MentionParser.candidates(
                    for: mentionQuery.query,
                    members: store.roomMembers,
                    myActorId: store.myActorId,
                    allowRoomMention: store.selectedRoom?.kind != .direct
                )
            }()
            if let mentionQuery = activeMentionQuery, !activeMentionSuggestions.isEmpty {
                MentionAutocompleteBarView(
                    suggestions: activeMentionSuggestions,
                    selectedIndex: selectedMentionIndex,
                    store: store
                ) { candidate in
                    selectedMentionIndex = 0
                    dismissedMentionQuery = nil
                    store.applyMention(candidate, query: mentionQuery)
                }
            }

            // Inline `:shortcode` emoji autocomplete
            if let shortcode = EmojiCatalog.trailingShortcodeQuery(in: store.composerText) {
                EmojiShortcodeBarView(
                    suggestions: EmojiCatalog.shared.search(query: shortcode.query, limit: 8)
                ) { entry in
                    let start = store.composerText.distance(
                        from: store.composerText.startIndex,
                        to: shortcode.range.lowerBound
                    )
                    let end = store.composerText.distance(
                        from: store.composerText.startIndex,
                        to: shortcode.range.upperBound
                    )
                    let updated = EmojiCatalog.applyingShortcode(
                        entry.emoji,
                        to: store.composerText,
                        query: shortcode
                    )
                    store.onComposerTextChanged(
                        updated,
                        edit: TextEditRange(
                            replacedRange: start..<end,
                            replacementLength: updated.count - (store.composerText.count - (end - start))
                        )
                    )
                }
            }

            ComposerBar(
                placeholder: staged.isEmpty
                    ? ClarityStrings.format(ClarityStrings.composerPlaceholderChat, ["name": store.selectedRoom?.title ?? ClarityStrings.appName])
                    : ClarityStrings.composerPlaceholderCaption,
                text: Binding(
                    get: { store.composerText },
                    set: { store.onComposerTextChanged($0) }
                ),
                contextID: "\(store.sessionEpoch)|\(store.selectedRoomId ?? "")",
                sendKeyBehavior: store.sendKeyBehavior,
                canSubmit: store.canSubmitComposer,
                maxLines: 10,
                insertionRequest: composerInsertion,
                showEmojiPicker: $showComposerEmojiPicker,
                onAttach: {
                    if let roomId = store.selectedRoomId {
                        pendingPickerTarget = (roomId: roomId, sessionEpoch: store.sessionEpoch)
                        showFileImporter = true
                    }
                },
                onAttachPhotoVideo: {
                    #if os(iOS)
                    return {
                        if let roomId = store.selectedRoomId {
                            pendingPickerTarget = (roomId: roomId, sessionEpoch: store.sessionEpoch)
                            showPhotoPicker = true
                        }
                    }
                    #else
                    return nil
                    #endif
                }(),
                onConsumeInsertion: { id in
                    if composerInsertion?.id == id {
                        composerInsertion = nil
                    }
                },
                isInsertionStillValid: { req, nativeText in
                    guard composerInsertion?.id == req.id,
                          let roomId = store.selectedRoomId,
                          req.contextID == "\(store.sessionEpoch)|\(roomId)",
                          store.currentDraftRevision(roomId: roomId) == req.draftRevision,
                          nativeText == store.composerText
                    else { return false }
                    return true
                },
                onTextEdited: { newValue, edit in
                    store.onComposerTextChanged(newValue, edit: edit)
                },
                onPasteAttachments: { pasted in
                    store.stagePastedAttachments(pasted)
                },
                onAutocompleteKey: { acAction in
                    guard let mentionQuery = store.activeMentionQuery(in: store.composerText),
                          dismissedMentionQuery != mentionQuery.query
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
                        selectedMentionIndex = (selectedMentionIndex - 1 + suggestions.count) % suggestions.count
                        return true
                    case .moveDown:
                        selectedMentionIndex = (selectedMentionIndex + 1) % suggestions.count
                        return true
                    case .accept:
                        let idx = min(max(selectedMentionIndex, 0), suggestions.count - 1)
                        selectedMentionIndex = 0
                        dismissedMentionQuery = nil
                        store.applyMention(suggestions[idx], query: mentionQuery)
                        return true
                    case .dismiss:
                        dismissedMentionQuery = mentionQuery.query
                        selectedMentionIndex = 0
                        return true
                    case .none:
                        return false
                    }
                },
                onUpArrowInEmptyComposer: {
                    store.beginEditLastOwnMessage()
                },
                onEscape: {
                    store.handleEscapeKey()
                },
                onSubmit: {
                    Task { await store.submitComposerMessage() }
                }
            ) {
                EmojiPickerView { emoji in
                    if let roomId = store.selectedRoomId {
                        composerInsertion = ComposerInsertionRequest(
                            text: emoji,
                            contextID: "\(store.sessionEpoch)|\(roomId)",
                            draftRevision: store.currentDraftRevision(roomId: roomId)
                        )
                    }
                    showComposerEmojiPicker = false
                }
            }
            .onChange(of: store.composerText) { _, newText in
                let currentQuery = store.activeMentionQuery(in: newText)?.query
                if currentQuery != dismissedMentionQuery {
                    dismissedMentionQuery = nil
                }
                selectedMentionIndex = 0
            }
            .onDisappear {
                showComposerEmojiPicker = false
                composerInsertion = nil
            }
            .onChange(of: store.selectedRoomId) { _, _ in
                showComposerEmojiPicker = false
                composerInsertion = nil
            }
        }
        .frame(maxWidth: .infinity)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private func composerContextStrip(icon: String, title: String, snippet: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .font(.caption.weight(.semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                store.cancelComposerMode()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.08))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("Select a conversation to start messaging")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("Press ⌘K to jump to any chat or ⌘N to start a new one.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func datePill(timestampMs: Int64) -> some View {
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let label: String = {
            let cal = Calendar.current
            if cal.isDateInToday(date) { return "Today" }
            if cal.isDateInYesterday(date) { return "Yesterday" }
            return date.formatted(date: .abbreviated, time: .omitted)
        }()
        return HStack {
            Spacer()
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer()
        }
        .padding(.vertical, ClarityTokens.Layout.timelineTurnGapDesktop)
    }

    private func shouldShowSenderHeader(
        item: FfiTimelineItem,
        previous: FfiTimelineItem?
    ) -> Bool {
        guard let previous else { return true }
        if previous.senderId != item.senderId { return true }
        return (item.timestampMs - previous.timestampMs) > 5 * 60 * 1000
    }

    private func shouldShowDateDivider(
        item: FfiTimelineItem,
        previous: FfiTimelineItem?
    ) -> Bool {
        let d1 = Date(timeIntervalSince1970: TimeInterval(item.timestampMs) / 1000.0)
        guard let previous else { return true }
        let d0 = Date(timeIntervalSince1970: TimeInterval(previous.timestampMs) / 1000.0)
        return !Calendar.current.isDate(d0, inSameDayAs: d1)
    }

    private func handleDroppedFiles(
        _ providers: [NSItemProvider],
        targetRoomId: String
    ) -> Bool {
        guard !providers.isEmpty else { return false }
        let capturedEpoch = store.sessionEpoch
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil)
                else { return }
                Task { @MainActor in
                    guard store.sessionEpoch == capturedEpoch else { return }
                    store.stageAttachments(
                        urls: [url],
                        targetRoomId: targetRoomId,
                        isClipboardTemp: false
                    )
                }
            }
        }
        return true
    }
}

struct StagedAttachmentChipView: View {
    let attachment: StagedAttachment
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ZStack(alignment: .topTrailing) {
                if attachment.isImage, let img = loadPlatformImage(from: attachment.fileURL) {
                    img
                        .resizable()
                        .scaledToFill()
                        .frame(width: 68, height: 68)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: attachment.mimeType.hasPrefix("video/") ? "film.fill" : "doc.fill")
                            .foregroundStyle(Color.accentColor)
                        Text(attachment.filename)
                            .font(.caption)
                            .lineLimit(1)
                            .frame(maxWidth: 140, alignment: .leading)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 10)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                }

                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white, Color.black.opacity(0.65))
                }
                .buttonStyle(.plain)
                .offset(x: 5, y: -5)
                .help("Remove attachment")
            }
            if let preserved = attachment.preservedCaption, !preserved.isEmpty {
                Text(preserved)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: attachment.isImage ? 76 : 156, alignment: .leading)
                    .help("Pending caption: \(preserved)")
            }
        }
        .padding(.top, 4)
        .padding(.trailing, 4)
    }
}

private extension TimelineView {
    // MARK: - Timeline Floating Overlays (§3.5 Floating Hover Toolbar & §3.6 Pill-Anchored Reaction Popover)

    @ViewBuilder
    var timelineFloatingOverlays: some View {
        // 1. Non-colliding Floating Hover Toolbar above hovered row's top-right edge
        if let hovered = hoveredRow,
           let liveHoveredItem = store.timeline.first(where: { $0.id == hovered.messageId }),
           !liveHoveredItem.isRedacted,
           reactionPopoverTarget == nil,
           emojiPickerTarget == nil,
           timelineViewportSize.width > 0,
           timelineViewportSize.height > 0
        {
            let toolbarOrigin = ClarityAnchoredPlacement.hoverToolbarOrigin(
                rowRect: hovered.rect,
                containerSize: timelineViewportSize
            )
            FloatingHoverToolbarView(
                item: liveHoveredItem,
                isOutgoing: hovered.isOutgoing,
                quickEmojis: Array(store.topReactionEmojis.prefix(3)),
                onQuickReact: { emoji in
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    RecentEmojiStore.shared.record(emoji)
                    Task { await store.toggleReaction(on: current, emoji: emoji) }
                },
                onOpenEmojiPicker: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    let anchor = CGRect(
                        x: toolbarOrigin.x + ClarityTokens.Layout.hoverToolbarWidth * 0.5,
                        y: toolbarOrigin.y,
                        width: 28,
                        height: ClarityTokens.Layout.hoverToolbarHeight
                    )
                    openEmojiPicker(for: current, anchorRect: anchor)
                },
                onReply: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    store.beginReply(to: current)
                },
                onOpenThread: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    store.openThread(rootMessageId: current.id)
                },
                onForward: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    store.forwardMessageTarget = current
                },
                onCopy: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    copyPlainText(current.bodyPlain)
                },
                onInspectReactions: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    let anchor = CGRect(
                        x: toolbarOrigin.x,
                        y: toolbarOrigin.y,
                        width: ClarityTokens.Layout.hoverToolbarWidth,
                        height: ClarityTokens.Layout.hoverToolbarHeight
                    )
                    openReactionPopover(for: current, initialEmoji: nil, anchorRect: anchor)
                },
                onEdit: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    store.beginEdit(item: current)
                },
                onDelete: {
                    guard let current = store.timeline.first(where: { $0.id == hovered.messageId }), !current.isRedacted else { return }
                    pendingDeleteTarget = (item: current, sessionEpoch: store.sessionEpoch)
                },
                onHoverChanged: { hoveringToolbar in
                    isPointerInHoverToolbar = hoveringToolbar
                    if hoveringToolbar {
                        hoverHideTask?.cancel()
                        hoverHideTask = nil
                    } else {
                        scheduleHoverToolbarHide()
                    }
                }
            )
            .offset(x: toolbarOrigin.x, y: toolbarOrigin.y)
            .zIndex(20)
            .transition(.opacity)
        }

        // 2. Pill-Anchored Tabbed Reaction Popover (§3.6)
        if let target = reactionPopoverTarget,
           timelineViewportSize.width > 0,
           timelineViewportSize.height > 0
        {
            let liveItem = store.timeline.first(where: { $0.id == target.item.id }) ?? target.item
            let expectedRows: Int = {
                if reactionPopoverLoading { return Int(ClarityTokens.Layout.reactionPopoverMinRows) }
                if reactionPopoverError != nil { return Int(ClarityTokens.Layout.reactionPopoverMinRows) }
                if let activeEmoji = reactionPopoverSelectedEmoji {
                    return reactionPopoverSenders.filter { $0.emojiKey == activeEmoji }.count
                }
                return reactionPopoverSenders.count
            }()
            let popoverSize = CGSize(
                width: ClarityTokens.Layout.reactionPopoverWidth,
                height: ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: expectedRows)
            )
            let origin = ClarityAnchoredPlacement.popoverOrigin(
                anchor: target.anchorRect,
                contentSize: popoverSize,
                containerSize: timelineViewportSize
            )

            Color.clear
                .contentShape(Rectangle())
                .frame(width: timelineViewportSize.width, height: timelineViewportSize.height)
                .onTapGesture {
                    dismissReactionPopover()
                }
                .zIndex(30)

            ReactionPopoverView(
                reactions: liveItem.reactions,
                senders: reactionPopoverSenders,
                isLoading: reactionPopoverLoading,
                loadError: reactionPopoverError,
                currentActorId: store.myActorId,
                store: store,
                initialFilterEmoji: target.initialEmoji,
                onRetry: {
                    loadReactionPopoverSenders(for: liveItem, forceRefresh: true)
                },
                onSelectActor: { actorId in
                    dismissReactionPopover()
                    Task { await store.openActorProfile(actorId: actorId) }
                },
                onSelectedEmojiChanged: { newEmoji in
                    reactionPopoverSelectedEmoji = newEmoji
                }
            )
            .offset(x: origin.x, y: origin.y)
            .zIndex(31)
            .background(
                Button("") { dismissReactionPopover() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
            )
        }

        // 4. Anchored "Read by (N)" Popover (local SQLite read receipts)
        if let readTarget = readByPopoverTarget,
           timelineViewportSize.width > 0,
           timelineViewportSize.height > 0
        {
            let popoverSize = CGSize(
                width: ReadByPopoverView.popoverWidth,
                height: ReadByPopoverView.preferredHeight(readerCount: readTarget.readers.count)
            )
            let origin = ClarityAnchoredPlacement.popoverOrigin(
                anchor: readTarget.anchorRect,
                contentSize: popoverSize,
                containerSize: timelineViewportSize
            )

            Color.clear
                .contentShape(Rectangle())
                .frame(width: timelineViewportSize.width, height: timelineViewportSize.height)
                .onTapGesture {
                    dismissReadByPopover()
                }
                .zIndex(34)

            ReadByPopoverView(
                readers: readTarget.readers,
                store: store,
                onSelectActor: { actorId in
                    dismissReadByPopover()
                    Task { await store.openActorProfile(actorId: actorId) }
                }
            )
            .offset(x: origin.x, y: origin.y)
            .zIndex(35)
            .background(
                Button("") { dismissReadByPopover() }
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
            )
        }

        // 3. Anchored Emoji Picker
        if let pickerTarget = emojiPickerTarget,
           timelineViewportSize.width > 0,
           timelineViewportSize.height > 0
        {
            let pickerSize = CGSize(width: 300, height: 320)
            let origin = ClarityAnchoredPlacement.popoverOrigin(
                anchor: pickerTarget.anchorRect,
                contentSize: pickerSize,
                containerSize: timelineViewportSize
            )

            Color.clear
                .contentShape(Rectangle())
                .frame(width: timelineViewportSize.width, height: timelineViewportSize.height)
                .onTapGesture {
                    emojiPickerTarget = nil
                }
                .zIndex(35)

            EmojiPickerView { emoji in
                let targetItem = pickerTarget.item
                emojiPickerTarget = nil
                RecentEmojiStore.shared.record(emoji)
                Task { await store.toggleReaction(on: targetItem, emoji: emoji) }
            }
            .background(
                ClarityTokens.Colors.surfaceOverlay,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.18), radius: 14, y: 6)
            .offset(x: origin.x, y: origin.y)
            .zIndex(36)
            .background(
                Button("") { emojiPickerTarget = nil }
                    .keyboardShortcut(.escape, modifiers: [])
                    .opacity(0)
                    .frame(width: 0, height: 0)
            )
        }
    }

    private func handleRowHover(item: FfiTimelineItem, isOutgoing: Bool, hovering: Bool, rect: CGRect) {
        if hovering {
            // Hover-lock: never let an adjacent row steal the active toolbar while the pointer
            // is inside the floating toolbar pill.
            if isPointerInHoverToolbar, hoveredRow?.messageId != item.id {
                return
            }
            hoverHideTask?.cancel()
            hoverHideTask = nil
            if hoveredRow?.messageId == item.id {
                hoveredRow = (messageId: item.id, isOutgoing: isOutgoing, rect: rect)
                return
            }
            hoverShowTask?.cancel()
            let targetMessageId = item.id
            // Safe-corridor delay (160 ms) when switching from an already-active toolbar to a
            // different row so a brief diagonal graze while heading toward the pill never steals
            // focus; normal show delay when opening from idle.
            let switchDelayMs = hoveredRow != nil
                ? max(160, ClarityTokens.Motion.hoverToolbarShowMs)
                : ClarityTokens.Motion.hoverToolbarShowMs
            hoverShowTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(switchDelayMs))
                guard !Task.isCancelled, !isPointerInHoverToolbar else { return }
                withAnimation(ClarityTokens.Motion.fast) {
                    hoveredRow = (messageId: targetMessageId, isOutgoing: isOutgoing, rect: rect)
                }
            }
        } else {
            hoverShowTask?.cancel()
            hoverShowTask = nil
            if hoveredRow?.messageId == item.id {
                scheduleHoverToolbarHide()
            }
        }
    }

    private func scheduleHoverToolbarHide() {
        hoverHideTask?.cancel()
        hoverHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(ClarityTokens.Motion.hoverToolbarExitGraceMs))
            guard !Task.isCancelled, !isPointerInHoverToolbar else { return }
            withAnimation(ClarityTokens.Motion.fast) {
                hoveredRow = nil
            }
        }
    }

    private func openReactionPopover(for item: FfiTimelineItem, initialEmoji: String?, anchorRect: CGRect) {
        emojiPickerTarget = nil
        hoveredRow = nil
        let safeAnchor = anchorRect.isEmpty
            ? CGRect(x: timelineViewportSize.width * 0.5, y: timelineViewportSize.height * 0.5, width: 40, height: 26)
            : anchorRect
        reactionPopoverTarget = (item: item, initialEmoji: initialEmoji, anchorRect: safeAnchor)
        reactionPopoverSelectedEmoji = initialEmoji
        loadReactionPopoverSenders(for: item, forceRefresh: false)
    }

    private func loadReactionPopoverSenders(for item: FfiTimelineItem, forceRefresh: Bool) {
        reactionPopoverFetchTask?.cancel()
        reactionPopoverLoading = true
        reactionPopoverError = nil
        let roomId = item.roomId
        let eventId = item.id
        let expectedSignature = MessengerStore.reactionsSignature(for: item.reactions)
        let capturedSession = store.sessionEpoch
        reactionPopoverFetchTask = Task { @MainActor in
            do {
                let loaded = try await store.fetchMessageReactions(
                    roomId: roomId,
                    targetEventId: eventId,
                    expectedReactionsSignature: expectedSignature,
                    forceRefresh: forceRefresh
                )
                guard !Task.isCancelled,
                      store.sessionEpoch == capturedSession,
                      reactionPopoverTarget?.item.id == eventId
                else { return }
                reactionPopoverSenders = loaded
                reactionPopoverLoading = false
                reactionPopoverError = nil
            } catch {
                guard !Task.isCancelled,
                      store.sessionEpoch == capturedSession,
                      reactionPopoverTarget?.item.id == eventId
                else { return }
                reactionPopoverLoading = false
                reactionPopoverError = UserFacingError.message(for: error)
            }
        }
    }

    private func dismissReactionPopover() {
        reactionPopoverFetchTask?.cancel()
        reactionPopoverFetchTask = nil
        reactionPopoverTarget = nil
        reactionPopoverSelectedEmoji = nil
        reactionPopoverLoading = false
        reactionPopoverError = nil
    }

    private func openEmojiPicker(for item: FfiTimelineItem, anchorRect: CGRect) {
        dismissReactionPopover()
        hoveredRow = nil
        let safeAnchor = anchorRect.isEmpty
            ? CGRect(x: timelineViewportSize.width * 0.5, y: timelineViewportSize.height * 0.5, width: 32, height: 26)
            : anchorRect
        emojiPickerTarget = (item: item, anchorRect: safeAnchor)
    }

    private func openReadByPopover(for item: FfiTimelineItem, anchorRect: CGRect) {
        readByHoverDelayTask?.cancel()
        readByHoverDelayTask = nil
        let readers = store.messageReaders(for: item)
        guard !readers.isEmpty else { return }
        dismissReactionPopover()
        emojiPickerTarget = nil
        hoveredRow = nil
        let safeAnchor = anchorRect.isEmpty
            ? CGRect(x: timelineViewportSize.width * 0.5, y: timelineViewportSize.height * 0.5, width: 24, height: 18)
            : anchorRect
        readByPopoverTarget = (item: item, readers: readers, anchorRect: safeAnchor)
    }

    private func handleCheckmarkHover(for item: FfiTimelineItem, hovering: Bool, anchorRect: CGRect) {
        readByHoverDelayTask?.cancel()
        readByHoverDelayTask = nil
        guard hovering else { return }
        let readers = store.messageReaders(for: item)
        guard !readers.isEmpty else { return }
        readByHoverDelayTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            openReadByPopover(for: item, anchorRect: anchorRect)
        }
    }

    private func dismissReadByPopover() {
        readByHoverDelayTask?.cancel()
        readByHoverDelayTask = nil
        readByPopoverTarget = nil
    }

    private func dismissAllTimelineOverlays() {
        hoverShowTask?.cancel()
        hoverShowTask = nil
        hoverHideTask?.cancel()
        hoverHideTask = nil
        isPointerInHoverToolbar = false
        hoveredRow = nil
        emojiPickerTarget = nil
        dismissReactionPopover()
        dismissReadByPopover()
    }

    private func copyPlainText(_ text: String) {
        guard !text.isEmpty else { return }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}

/// Telegram-style message row with avatar grouping, reply preview, media rendering + lightbox,
/// hover quick-reactions + full Unicode emoji picker, thread launcher, and send-state feedback.
struct MessageRowView: View {
    let item: FfiTimelineItem
    let senderDisplayName: String
    let senderAvatarMxc: String?
    let showSenderHeader: Bool
    var isLastInTurn: Bool = true
    var showContinuationTimestamp: Bool = false
    var isFirstRowInTimeline: Bool = false
    let isOutgoing: Bool
    let isReadByPeer: Bool
    let isHighlighted: Bool
    let replyTarget: FfiTimelineItem?
    let replyTargetSenderName: String?
    let store: MessengerStore
    let overlayCoordinateSpaceName: String
    let overlayBridge: TimelineOverlayCoordinateBridge?
    let onRowHoverChanged: (Bool, CGRect) -> Void
    let onInspectReactions: (String?, CGRect) -> Void
    let onOpenEmojiPicker: (CGRect) -> Void
    let onRequestDelete: () -> Void
    let onInspectReaders: (CGRect) -> Void
    let onCheckmarkHoverChanged: (Bool, CGRect) -> Void
    let onMobileLongPress: ((FfiTimelineItem) -> Void)?

    @State private var isHovered: Bool = false
    @State private var isLongPressing: Bool = false
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    private var isPhoneLayout: Bool {
        #if os(iOS)
        return horizontalSizeClass == .compact
        #else
        return false
        #endif
    }

    private var shouldShowDeliveryGlyph: Bool {
        guard isOutgoing else { return false }
        if isLastInTurn { return true }
        return item.sendState == .localEcho || item.sendState == .failed
    }
    @State private var rowAnchorBox = TimelineRectAnchorBox()
    @State private var fallbackRowRect: CGRect = .zero
    @State private var checkmarkAnchorBox = TimelineRectAnchorBox()
    @State private var fallbackCheckmarkRect: CGRect = .zero

    private var resolvedCheckmarkRect: CGRect {
        if let bridge = overlayBridge, let view = checkmarkAnchorBox.view, let r = bridge.rectInOverlay(for: view) {
            return r
        }
        return fallbackCheckmarkRect
    }

    private var quickEmojis: [String] {
        store.topReactionEmojis
    }

    private var resolvedRowRect: CGRect {
        if let bridge = overlayBridge, let view = rowAnchorBox.view, let r = bridge.rectInOverlay(for: view) {
            return r
        }
        return fallbackRowRect
    }

    private var mentionsCurrentUser: Bool {
        if item.mentionsRoom { return true }
        if let myId = store.myActorId {
            return item.mentionedUserIds.contains(myId)
        }
        return false
    }

    var body: some View {
        let burstGap = isPhoneLayout
            ? ClarityTokens.Layout.timelineBurstGapMobile
            : ClarityTokens.Layout.timelineBurstGapDesktop
        let turnGap = isPhoneLayout
            ? ClarityTokens.Layout.timelineTurnGapMobile
            : ClarityTokens.Layout.timelineTurnGapDesktop
        let ownPad = isPhoneLayout
            ? ClarityTokens.Layout.timelineOwnPanelPaddingMobile
            : ClarityTokens.Layout.timelineOwnPanelPaddingDesktop
        let ownBleed = ClarityTokens.Layout.timelineOwnPanelBleed
        let ownTurnShape = UnevenRoundedRectangle(
            topLeadingRadius: showSenderHeader ? ClarityTokens.Radius.r10 : 0,
            bottomLeadingRadius: isLastInTurn ? ClarityTokens.Radius.r10 : 0,
            bottomTrailingRadius: isLastInTurn ? ClarityTokens.Radius.r10 : 0,
            topTrailingRadius: showSenderHeader ? ClarityTokens.Radius.r10 : 0,
            style: .continuous
        )
        let innerTopPad: CGFloat = isOutgoing
            ? (showSenderHeader ? ownPad : burstGap / 2)
            : (showSenderHeader ? 0 : burstGap / 2)
        let innerBottomPad: CGFloat = isOutgoing
            ? (isLastInTurn ? ownPad : burstGap / 2)
            : (isLastInTurn ? 0 : burstGap / 2)
        let outerTopPad: CGFloat = (showSenderHeader && !isFirstRowInTimeline) ? turnGap : 0

        return HStack(alignment: .top, spacing: 10) {
            if showSenderHeader {
                Button {
                    Task { await store.openActorProfile(actorId: item.senderId) }
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        AvatarView(
                            monogram: item.senderAvatarMonogram,
                            colorIndex: item.senderAvatarColorIndex,
                            avatarMxc: senderAvatarMxc,
                            size: 32,
                            store: store
                        )
                        if store.selectedRoom?.kind == .group,
                           !isOutgoing,
                           let senderPresence = store.resolvedGroupSenderPresence(for: item)
                        {
                            PresenceDotView(
                                presence: senderPresence,
                                size: 9,
                                strokeColor: ClarityTokens.Colors.surfaceCanvas,
                                strokeWidth: 1.5
                            )
                            .offset(x: 1, y: 1)
                        }
                    }
                }
                .buttonStyle(.plain)
            } else {
                Color.clear
                    .frame(width: 32, height: 18)
                    .overlay(alignment: .trailing) {
                        let showGutterTime: Bool = {
                            #if os(macOS)
                            return isHovered
                            #else
                            return showContinuationTimestamp
                            #endif
                        }()
                        Text(formatMessageTime(item.timestampMs))
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .fixedSize()
                            .opacity(showGutterTime ? 1 : 0)
                    }
                    .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 4) {
                if showSenderHeader {
                    HStack(spacing: 6) {
                        Button {
                            Task { await store.openActorProfile(actorId: item.senderId) }
                        } label: {
                            Text(senderDisplayName)
                                .font(ClarityTokens.Typography.rowTitle.font)
                                .foregroundStyle(
                                    isOutgoing ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary
                                )
                        }
                        .buttonStyle(.plain)
                        Text(formatMessageTime(item.timestampMs))
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        if item.isEdited {
                            Text(ClarityStrings.timelineEdited)
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        if shouldShowDeliveryGlyph {
                            sendStateIcon
                        }
                    }
                }

                if let replyToId = item.replyToId {
                    let quoteExcerpt = item.replyQuoteExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isQuoteReply = quoteExcerpt.map { !$0.isEmpty } ?? false
                    let resolvedSender = item.replySenderName ?? replyTargetSenderName ?? ClarityStrings.timelineReply
                    let resolvedPreview: String = {
                        if let quoteExcerpt, !quoteExcerpt.isEmpty {
                            return quoteExcerpt
                        }
                        if let snippet = item.replyPreviewSnippet, !snippet.isEmpty {
                            return snippet
                        }
                        return replyTarget?.maskedPreviewText ?? ""
                    }()
                    Button {
                        store.jumpToMessage(id: replyTarget?.id ?? replyToId)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Capsule()
                                .fill(ClarityTokens.Colors.accent)
                                .frame(width: 3)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(resolvedSender)
                                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                        .foregroundStyle(ClarityTokens.Colors.accent)
                                        .lineLimit(1)
                                    if isQuoteReply {
                                        Spacer(minLength: 4)
                                        Text("❞")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(ClarityTokens.Colors.accent.opacity(0.75))
                                    }
                                }
                                if !resolvedPreview.isEmpty {
                                    Text(resolvedPreview)
                                        .font(ClarityTokens.Typography.caption.font)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                        .lineLimit(isQuoteReply ? 3 : 1)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                        }
                        #if os(macOS)
                        .frame(maxWidth: 520, alignment: .leading)
                        #endif
                        .padding(.vertical, 6)
                        .padding(.horizontal, 9)
                        .background(
                            ClarityTokens.Colors.surfaceCanvas,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Jump to replied message")
                }

                if item.isRedacted {
                    Text("Message deleted")
                        .font(.system(size: 13.5))
                        .italic()
                        .foregroundStyle(.secondary)
                } else {
                    mediaAttachmentView
                    let isRedundantAttachmentFilename = TimelineView.isRedundantAttachmentFilename(for: item)
                    let effectiveDisplayBlocks = item.displayRichBlocks.isEmpty ? item.richBlocks : item.displayRichBlocks
                    if (!item.bodyPlain.isEmpty || !effectiveDisplayBlocks.isEmpty) && !isRedundantAttachmentFilename {
                        HStack(alignment: .bottom, spacing: 6) {
                            RichMessageView(
                                blocks: effectiveDisplayBlocks,
                                fallbackPlain: item.bodyPlain,
                                fontSize: 13.5,
                                isInOwnSurface: isOutgoing
                            )
                            if !showSenderHeader && shouldShowDeliveryGlyph {
                                sendStateIcon
                                    .padding(.bottom, 1)
                            }
                        }
                    } else if !showSenderHeader && shouldShowDeliveryGlyph {
                        sendStateIcon
                    }
                    if store.linkPreviewsEnabled, let previewURL = item.firstPreviewableURL {
                        UrlPreviewCardView(url: previewURL, store: store, isInOwnSurface: isOutgoing)
                    }
                }

                if item.sendState == .localEcho, let upload = store.activeMediaTransfers[item.id] {
                    HStack(spacing: 8) {
                        if let fraction = upload.fractionCompleted {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .frame(width: 96)
                            Text("\(Int((fraction * 100).rounded()))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Uploading…")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            Task { await store.cancelMediaTransfer(transferId: upload.transferId) }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Cancel upload")
                    }
                    .padding(.vertical, 2)
                }

                if item.sendState == .failed {
                    HStack(spacing: 8) {
                        Text("Failed to send")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button("Retry") {
                            Task { await store.retryFailedMessage(itemId: item.id) }
                        }
                        .font(.caption.weight(.medium))
                        Button("Cancel") {
                            Task { await store.cancelFailedMessage(itemId: item.id) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                // Reactions & Thread Summary footer (§3.6 — pill-anchored popover, no separate person.2 button)
                if !item.reactions.isEmpty || item.threadReplyCount > 0 {
                    VStack(alignment: .leading, spacing: 5) {
                        if !item.reactions.isEmpty {
                            ReactionPillsBarView(
                                item: item,
                                isRowHovered: isHovered,
                                coordinateSpaceName: overlayCoordinateSpaceName,
                                overlayBridge: overlayBridge,
                                store: store,
                                onToggleReaction: { emoji in
                                    Task { await store.toggleReaction(on: item, emoji: emoji) }
                                },
                                onInspectReactions: { emoji, pillRect in
                                    onInspectReactions(emoji, pillRect)
                                },
                                onOpenEmojiPicker: { pillRect in
                                    onOpenEmojiPicker(pillRect)
                                }
                            )
                        }

                        if item.threadReplyCount > 0 {
                            Button {
                                store.openThread(rootMessageId: item.id)
                            } label: {
                                HStack(spacing: 4) {
                                    ClarityIconView(.messageThread, size: 12, lineWidth: 1.75)
                                    Text(
                                        item.threadReplyCount == 1
                                            ? "1 reply"
                                            : "\(item.threadReplyCount) replies"
                                    )
                                    .font(ClarityTokens.Typography.caption.font)
                                    ClarityIconView(.actionChevronRight, size: 10, lineWidth: 1.8)
                                }
                                .foregroundStyle(ClarityTokens.Colors.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(ClarityTokens.Colors.surfaceSelected, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.top, innerTopPad)
        .padding(.bottom, innerBottomPad)
        .padding(.horizontal, ownBleed)
        .background(
            ZStack {
                if isOutgoing {
                    ownTurnShape
                        .fill(ClarityTokens.Colors.surfaceOwn)
                        .padding(.top, showSenderHeader ? 0 : -1)
                        .padding(.bottom, isLastInTurn ? 0 : -1)
                    if colorSchemeContrast == .increased {
                        OwnTurnOuterBorderShape(
                            roundTop: showSenderHeader,
                            roundBottom: isLastInTurn,
                            radius: ClarityTokens.Radius.r10
                        )
                        .stroke(ClarityTokens.Colors.separator, lineWidth: 1)
                    }
                }
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    .fill(
                        isHighlighted
                            ? ClarityTokens.Colors.surfaceSelected
                            : (mentionsCurrentUser
                                ? ClarityTokens.Colors.surfaceSelected.opacity(0.6)
                                : (isLongPressing
                                    ? ClarityTokens.Colors.surfacePressed
                                    : (isHovered ? ClarityTokens.Colors.surfaceHover : Color.clear)))
                    )
                    .padding(.horizontal, isOutgoing ? 2 : 0)
                    .padding(.vertical, isOutgoing ? 1 : 0)
                TimelineRectAnchorProbe(box: rowAnchorBox)
                    .allowsHitTesting(false)
                GeometryReader { geo in
                    Color.clear
                        .onAppear { fallbackRowRect = geo.frame(in: .named(overlayCoordinateSpaceName)) }
                        .onChange(of: geo.frame(in: .named(overlayCoordinateSpaceName))) { _, newRect in
                            fallbackRowRect = newRect
                        }
                }
                .allowsHitTesting(false)
            }
        )
        .padding(.top, outerTopPad)
        .onDisappear {
            if isHovered {
                isHovered = false
                onRowHoverChanged(false, .zero)
            }
        }
        .onChange(of: store.selectedRoomId) { _, _ in
            isHovered = false
        }
        .onChange(of: item.id) { _, _ in
            isHovered = false
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
            onRowHoverChanged(hovering, resolvedRowRect)
        }
        .onTapGesture(count: 2) {
            if !item.isRedacted {
                store.beginReply(to: item)
            }
        }
        #if os(macOS)
        .overlay {
            if !item.isRedacted && isHovered {
                MacMessageContextMenuOverlay(
                    quickEmojis: quickEmojis,
                    fetchSeenReaders: { store.messageReaders(for: item) },
                    store: store,
                    canEdit: MessengerStore.canEditMessage(item, myActorId: store.myActorId),
                    canDelete: MessengerStore.canDeleteMessage(item, myActorId: store.myActorId),
                    canForward: !item.isRedacted && item.sendState == .sent,
                    hasReactions: !item.reactions.isEmpty,
                    bodyPlain: item.bodyPlain,
                    httpLinks: item.extractedHttpURLs,
                    onReact: { emoji in
                        RecentEmojiStore.shared.record(emoji)
                        Task { await store.toggleReaction(on: item, emoji: emoji) }
                    },
                    onMoreEmojis: { onOpenEmojiPicker(resolvedRowRect) },
                    onWhoReacted: { onInspectReactions(nil, resolvedRowRect) },
                    onShowReaders: { onInspectReaders(resolvedRowRect) },
                    onReply: { store.beginReply(to: item) },
                    onQuoteReply: { snippet in store.beginQuotedReply(to: item, quote: snippet) },
                    onForward: { store.forwardMessageTarget = item },
                    onOpenThread: { store.openThread(rootMessageId: item.id) },
                    onSaveAttachment: item.mediaMxcUri.map { mxc in
                        {
                            let capturedEpoch = store.sessionEpoch
                            Task { @MainActor in
                                do {
                                    _ = try await AttachmentFileActions.saveAttachmentWithPanel(
                                        mxcUri: mxc,
                                        filename: item.mediaFilename,
                                        mimeType: item.mediaMimeType,
                                        store: store
                                    )
                                } catch {
                                    if store.sessionEpoch == capturedEpoch {
                                        store.errorBanner = "Couldn't save file. \(UserFacingError.message(for: error))"
                                    }
                                }
                            }
                        }
                    },
                    onEdit: { store.beginEdit(item: item) },
                    onDelete: onRequestDelete
                )
            }
        }
        #else
        .scaleEffect(isLongPressing ? 0.975 : 1.0)
        .animation(.easeInOut(duration: 0.16), value: isLongPressing)
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.24, maximumDistance: 14) {
            guard !item.isRedacted else { return }
            isLongPressing = false
            MobileHaptics.medium()
            onMobileLongPress?(item)
        } onPressingChanged: { pressing in
            guard !item.isRedacted else { return }
            isLongPressing = pressing
        }
        #endif
    }

    @ViewBuilder
    private var mediaAttachmentView: some View {
        if let mxcUri = item.mediaMxcUri {
            let mime = (item.mediaMimeType ?? "").lowercased()
            if mime.hasPrefix("image/") {
                Button {
                    store.lightboxMedia = LightboxMediaItem.from(item: item) ?? LightboxMediaItem(
                        mxcUri: mxcUri,
                        filename: item.mediaFilename,
                        mimeType: item.mediaMimeType,
                        isVideo: false,
                        messageId: item.id,
                        senderName: senderDisplayName,
                        senderAvatarMxc: senderAvatarMxc,
                        senderAvatarMonogram: item.senderAvatarMonogram,
                        senderAvatarColorIndex: item.senderAvatarColorIndex,
                        timestampMs: item.timestampMs
                    )
                } label: {
                    CachedMediaImageView(mxcUri: mxcUri, store: store)
                }
                .buttonStyle(.plain)
                .help("Click to view full size")
            } else if mime.hasPrefix("video/") {
                InlineVideoPlayerView(
                    mxcUri: mxcUri,
                    filename: item.mediaFilename,
                    mimeType: item.mediaMimeType,
                    durationMs: item.mediaDurationMs,
                    mediaWidth: item.mediaWidth,
                    mediaHeight: item.mediaHeight,
                    store: store,
                    onOpenLightbox: {
                        store.lightboxMedia = LightboxMediaItem.from(item: item) ?? LightboxMediaItem(
                            mxcUri: mxcUri,
                            filename: item.mediaFilename,
                            mimeType: item.mediaMimeType,
                            isVideo: true,
                            messageId: item.id,
                            senderName: senderDisplayName,
                            senderAvatarMxc: senderAvatarMxc,
                            senderAvatarMonogram: item.senderAvatarMonogram,
                            senderAvatarColorIndex: item.senderAvatarColorIndex,
                            timestampMs: item.timestampMs
                        )
                    }
                )
            } else if item.isVoiceNote || mime.hasPrefix("audio/") {
                InlineAudioPlayerView(
                    mxcUri: mxcUri,
                    filename: item.mediaFilename,
                    mimeType: item.mediaMimeType,
                    isVoiceNote: item.isVoiceNote,
                    store: store
                )
            } else {
                FileAttachmentCardView(
                    mxcUri: mxcUri,
                    filename: item.mediaFilename,
                    mimeType: item.mediaMimeType,
                    store: store,
                    isInOwnSurface: isOutgoing
                )
            }
        }
    }

    @ViewBuilder
    private var sendStateIcon: some View {
        switch item.sendState {
        case .localEcho:
            Image(systemName: "clock")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help("Sending…")
        case .sent:
            if isOutgoing {
                let readers = store.messageReaders(for: item)
                if isReadByPeer || !readers.isEmpty {
                    Button {
                        onInspectReaders(resolvedCheckmarkRect)
                    } label: {
                        HStack(spacing: -5) {
                            Image(systemName: "checkmark")
                            Image(systemName: "checkmark")
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .padding(.horizontal, 2)
                        .padding(.vertical, 1)
                        .contentShape(Rectangle())
                        .background(
                            ZStack {
                                TimelineRectAnchorProbe(box: checkmarkAnchorBox)
                                    .allowsHitTesting(false)
                                GeometryReader { geo in
                                    Color.clear
                                        .onAppear { fallbackCheckmarkRect = geo.frame(in: .named(overlayCoordinateSpaceName)) }
                                        .onChange(of: geo.frame(in: .named(overlayCoordinateSpaceName))) { _, newRect in
                                            fallbackCheckmarkRect = newRect
                                        }
                                }
                            }
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        onCheckmarkHoverChanged(hovering, resolvedCheckmarkRect)
                    }
                    .help(
                        readers.isEmpty
                            ? "Read"
                            : ClarityStrings.format(ClarityStrings.timelineReadByTitle, ["count": "\(readers.count)"])
                    )
                } else {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .help("Sent")
                }
            }
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.red)
                .help("Failed to send")
        }
    }
}

#if os(macOS)
/// Intercepts right-click / Control-click anywhere on a message row (including over
/// `.textSelection(.enabled)` text) so Alkemio's message context menu always appears
/// without breaking left-click text selection, links, spoilers, or hover controls.
private struct MacMessageContextMenuOverlay: NSViewRepresentable {
    let quickEmojis: [String]
    let fetchSeenReaders: () -> [FfiMessageReader]
    let store: MessengerStore
    let canEdit: Bool
    let canDelete: Bool
    let canForward: Bool
    let hasReactions: Bool
    let bodyPlain: String
    let httpLinks: [String]
    let onReact: (String) -> Void
    let onMoreEmojis: () -> Void
    let onWhoReacted: () -> Void
    let onShowReaders: () -> Void
    let onReply: () -> Void
    let onQuoteReply: (String) -> Void
    let onForward: () -> Void
    let onOpenThread: () -> Void
    let onSaveAttachment: (() -> Void)?
    let onEdit: () -> Void
    let onDelete: () -> Void

    func makeNSView(context: Context) -> RightClickCatcherView {
        let view = RightClickCatcherView()
        view.configure(from: self)
        return view
    }

    func updateNSView(_ nsView: RightClickCatcherView, context: Context) {
        nsView.configure(from: self)
    }

    @MainActor
    final class RightClickCatcherView: NSView {
        private var quickEmojis: [String] = []
        private var fetchSeenReaders: (() -> [FfiMessageReader])?
        private weak var store: MessengerStore?
        private var canEdit: Bool = false
        private var canDelete: Bool = false
        private var canForward: Bool = false
        private var hasReactions: Bool = false
        private var bodyPlain: String = ""
        private var httpLinks: [String] = []
        private var onReact: ((String) -> Void)?
        private var onMoreEmojis: (() -> Void)?
        private var onWhoReacted: (() -> Void)?
        private var onShowReaders: (() -> Void)?
        private var onReply: (() -> Void)?
        private var onQuoteReply: ((String) -> Void)?
        private var onForward: (() -> Void)?
        private var onOpenThread: (() -> Void)?
        private var onSaveAttachment: (() -> Void)?
        private var onEdit: (() -> Void)?
        private var onDelete: (() -> Void)?

        func configure(from parent: MacMessageContextMenuOverlay) {
            quickEmojis = parent.quickEmojis
            fetchSeenReaders = parent.fetchSeenReaders
            store = parent.store
            canEdit = parent.canEdit
            canDelete = parent.canDelete
            canForward = parent.canForward
            hasReactions = parent.hasReactions
            bodyPlain = parent.bodyPlain
            httpLinks = parent.httpLinks
            onReact = parent.onReact
            onMoreEmojis = parent.onMoreEmojis
            onWhoReacted = parent.onWhoReacted
            onShowReaders = parent.onShowReaders
            onReply = parent.onReply
            onQuoteReply = parent.onQuoteReply
            onForward = parent.onForward
            onOpenThread = parent.onOpenThread
            onSaveAttachment = parent.onSaveAttachment
            onEdit = parent.onEdit
            onDelete = parent.onDelete
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent else { return nil }
            let isContextClick = event.type == .rightMouseDown
                || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
            guard isContextClick else { return nil }
            let local = convert(point, from: superview)
            return bounds.contains(local) ? self : nil
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let menu = NSMenu(title: "Message")
            menu.autoenablesItems = false

            // Telegram-style quick-reaction strip right at the cursor (native NSButton targets
            // guarantee clicks fire reliably during AppKit NSMenu tracking on every macOS version).
            let stripEmojis = quickEmojis.isEmpty
                ? ["👍", "❤️", "😂", "🎉", "👀", "🔥"]
                : Array(quickEmojis.prefix(6))
            let stripItem = NSMenuItem()
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 4
            stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
            for emoji in stripEmojis {
                let button = NSButton(title: emoji, target: self, action: #selector(triggerQuickStripEmoji(_:)))
                button.isBordered = false
                button.font = NSFont.systemFont(ofSize: 16)
                button.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    button.widthAnchor.constraint(equalToConstant: 30),
                    button.heightAnchor.constraint(equalToConstant: 28),
                ])
                stack.addArrangedSubview(button)
            }
            let moreButton = NSButton(title: "+", target: self, action: #selector(triggerQuickStripMore(_:)))
            moreButton.isBordered = false
            moreButton.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
            moreButton.contentTintColor = NSColor.secondaryLabelColor
            moreButton.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                moreButton.widthAnchor.constraint(equalToConstant: 28),
                moreButton.heightAnchor.constraint(equalToConstant: 28),
            ])
            stack.addArrangedSubview(moreButton)
            stack.frame = NSRect(x: 0, y: 0, width: 256, height: 36)
            stripItem.view = stack
            menu.addItem(stripItem)
            menu.addItem(.separator())

            let seenReaders = fetchSeenReaders?() ?? []
            if !seenReaders.isEmpty, let store {
                let seenItem = NSMenuItem()
                let container = NSView(frame: NSRect(x: 0, y: 0, width: 256, height: 32))
                let hosting = NSHostingView(
                    rootView: SeenBySummaryRowView(readers: seenReaders, store: store)
                        .padding(.horizontal, 14)
                        .frame(width: 256, height: 32)
                )
                hosting.frame = container.bounds
                container.addSubview(hosting)

                let clickCatcher = NSButton(frame: container.bounds)
                clickCatcher.title = ""
                clickCatcher.isBordered = false
                clickCatcher.isTransparent = true
                clickCatcher.target = self
                clickCatcher.action = #selector(triggerShowReaders(_:))
                container.addSubview(clickCatcher)

                seenItem.view = container
                menu.addItem(seenItem)
                menu.addItem(.separator())
            }

            if let textView = window?.firstResponder as? NSTextView {
                let range = textView.selectedRange()
                let ns = textView.string as NSString
                if range.length > 0 && NSMaxRange(range) <= ns.length {
                    let selected = ns.substring(with: range)
                    if !selected.isEmpty {
                        let quoteReply = NSMenuItem(
                            title: "Quote & Reply",
                            action: #selector(triggerQuoteReply(_:)),
                            keyEquivalent: ""
                        )
                        quoteReply.target = self
                        quoteReply.representedObject = selected
                        menu.addItem(quoteReply)

                        let copySel = NSMenuItem(
                            title: "Copy Selected Text",
                            action: #selector(copySelectedText(_:)),
                            keyEquivalent: ""
                        )
                        copySel.target = self
                        copySel.representedObject = selected
                        menu.addItem(copySel)
                    }
                }
            }

            if !bodyPlain.isEmpty {
                let copyMsg = NSMenuItem(
                    title: "Copy Message",
                    action: #selector(copyFullMessage(_:)),
                    keyEquivalent: ""
                )
                copyMsg.target = self
                menu.addItem(copyMsg)
            }

            if httpLinks.count == 1, let link = httpLinks.first {
                let openLink = NSMenuItem(
                    title: "Open Link in Browser",
                    action: #selector(openLinkInBrowser(_:)),
                    keyEquivalent: ""
                )
                openLink.target = self
                openLink.representedObject = link
                menu.addItem(openLink)

                let copyLink = NSMenuItem(
                    title: "Copy Link",
                    action: #selector(copyLinkURL(_:)),
                    keyEquivalent: ""
                )
                copyLink.target = self
                copyLink.representedObject = link
                menu.addItem(copyLink)
            } else if httpLinks.count > 1 {
                let linksSub = NSMenu(title: "Links")
                for link in httpLinks {
                    let perLinkSub = NSMenu(title: link)
                    let openItem = NSMenuItem(
                        title: "Open in Browser",
                        action: #selector(openLinkInBrowser(_:)),
                        keyEquivalent: ""
                    )
                    openItem.target = self
                    openItem.representedObject = link
                    perLinkSub.addItem(openItem)

                    let copyItem = NSMenuItem(
                        title: "Copy Link",
                        action: #selector(copyLinkURL(_:)),
                        keyEquivalent: ""
                    )
                    copyItem.target = self
                    copyItem.representedObject = link
                    perLinkSub.addItem(copyItem)

                    let label = link.count > 48 ? String(link.prefix(45)) + "…" : link
                    let entry = NSMenuItem(title: label, action: nil, keyEquivalent: "")
                    entry.submenu = perLinkSub
                    linksSub.addItem(entry)
                }
                let linksRoot = NSMenuItem(title: "Links", action: nil, keyEquivalent: "")
                linksRoot.submenu = linksSub
                menu.addItem(linksRoot)
            }

            if !bodyPlain.isEmpty || !httpLinks.isEmpty {
                menu.addItem(.separator())
            }

            let reactSub = NSMenu(title: "React")
            for emoji in quickEmojis {
                let item = NSMenuItem(
                    title: emoji,
                    action: #selector(reactWithEmoji(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = emoji
                reactSub.addItem(item)
            }
            reactSub.addItem(.separator())
            let moreItem = NSMenuItem(
                title: "More Emojis…",
                action: #selector(openMoreEmojis(_:)),
                keyEquivalent: ""
            )
            moreItem.target = self
            reactSub.addItem(moreItem)

            let reactRoot = NSMenuItem(title: "React", action: nil, keyEquivalent: "")
            reactRoot.submenu = reactSub
            menu.addItem(reactRoot)

            if hasReactions {
                let whoReactedItem = NSMenuItem(
                    title: "Who Reacted…",
                    action: #selector(triggerWhoReacted(_:)),
                    keyEquivalent: ""
                )
                whoReactedItem.target = self
                menu.addItem(whoReactedItem)
            }

            let replyItem = NSMenuItem(title: "Reply", action: #selector(triggerReply(_:)), keyEquivalent: "")
            replyItem.target = self
            menu.addItem(replyItem)

            if canForward {
                let forwardItem = NSMenuItem(title: "Forward…", action: #selector(triggerForward(_:)), keyEquivalent: "")
                forwardItem.target = self
                menu.addItem(forwardItem)
            }

            let threadItem = NSMenuItem(title: "Open Thread", action: #selector(triggerOpenThread(_:)), keyEquivalent: "")
            threadItem.target = self
            menu.addItem(threadItem)

            if onSaveAttachment != nil {
                let saveItem = NSMenuItem(title: "Save Attachment As…", action: #selector(triggerSaveAttachment(_:)), keyEquivalent: "")
                saveItem.target = self
                menu.addItem(saveItem)
            }

            if canEdit {
                let editItem = NSMenuItem(title: "Edit", action: #selector(triggerEdit(_:)), keyEquivalent: "")
                editItem.target = self
                menu.addItem(editItem)
            }

            if canDelete {
                menu.addItem(.separator())

                let deleteItem = NSMenuItem(title: "Delete Message", action: #selector(triggerDelete(_:)), keyEquivalent: "")
                deleteItem.target = self
                menu.addItem(deleteItem)
            }

            return menu
        }

        @objc private func copySelectedText(_ sender: NSMenuItem) {
            guard let text = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        @objc private func copyFullMessage(_ sender: Any?) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(bodyPlain, forType: .string)
        }

        @objc private func openLinkInBrowser(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String,
                  let url = UrlPreviewCardView.openTargetURL(messageURL: raw)
            else { return }
            NSWorkspace.shared.open(url)
        }

        @objc private func copyLinkURL(_ sender: NSMenuItem) {
            guard let raw = sender.representedObject as? String else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(raw, forType: .string)
        }

        @objc private func reactWithEmoji(_ sender: NSMenuItem) {
            guard let emoji = sender.representedObject as? String else { return }
            onReact?(emoji)
        }

        @objc private func triggerQuickStripEmoji(_ sender: NSButton) {
            sender.enclosingMenuItem?.menu?.cancelTracking()
            let emoji = sender.title
            guard !emoji.isEmpty else { return }
            onReact?(emoji)
        }

        @objc private func triggerQuickStripMore(_ sender: NSButton) {
            sender.enclosingMenuItem?.menu?.cancelTracking()
            onMoreEmojis?()
        }

        @objc private func triggerShowReaders(_ sender: NSButton) {
            sender.enclosingMenuItem?.menu?.cancelTracking()
            onShowReaders?()
        }

        @objc private func triggerQuoteReply(_ sender: NSMenuItem) {
            guard let snippet = sender.representedObject as? String else { return }
            onQuoteReply?(snippet)
        }

        @objc private func openMoreEmojis(_ sender: Any?) { onMoreEmojis?() }
        @objc private func triggerWhoReacted(_ sender: Any?) { onWhoReacted?() }
        @objc private func triggerReply(_ sender: Any?) { onReply?() }
        @objc private func triggerForward(_ sender: Any?) { onForward?() }
        @objc private func triggerOpenThread(_ sender: Any?) { onOpenThread?() }
        @objc private func triggerSaveAttachment(_ sender: Any?) { onSaveAttachment?() }
        @objc private func triggerEdit(_ sender: Any?) { onEdit?() }
        @objc private func triggerDelete(_ sender: Any?) { onDelete?() }
    }
}
#endif

/// Draws only the outer perimeter of a virtualized multi-row own-turn panel in High Contrast mode
/// (top edge on the first row, bottom edge on the last row, side edges on every row) so interior
/// continuation rows never draw double horizontal separator lines.
private struct OwnTurnOuterBorderShape: Shape {
    let roundTop: Bool
    let roundBottom: Bool
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let minX = rect.minX + 0.5
        let maxX = rect.maxX - 0.5
        let minY = roundTop ? rect.minY + 0.5 : rect.minY
        let maxY = roundBottom ? rect.maxY - 0.5 : rect.maxY
        let insetRect = CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
        let r = min(radius, min(insetRect.width, insetRect.height) / 2)
        let topR = roundTop ? r : 0
        let botR = roundBottom ? r : 0
        var path = Path()

        // Left vertical edge + optional rounded corners
        path.move(to: CGPoint(x: insetRect.minX, y: insetRect.maxY - botR))
        path.addLine(to: CGPoint(x: insetRect.minX, y: insetRect.minY + topR))
        if roundTop {
            path.addQuadCurve(
                to: CGPoint(x: insetRect.minX + topR, y: insetRect.minY),
                control: CGPoint(x: insetRect.minX, y: insetRect.minY)
            )
            path.addLine(to: CGPoint(x: insetRect.maxX - topR, y: insetRect.minY))
            path.addQuadCurve(
                to: CGPoint(x: insetRect.maxX, y: insetRect.minY + topR),
                control: CGPoint(x: insetRect.maxX, y: insetRect.minY)
            )
        } else {
            path.move(to: CGPoint(x: insetRect.maxX, y: insetRect.minY))
        }
        path.addLine(to: CGPoint(x: insetRect.maxX, y: insetRect.maxY - botR))
        if roundBottom {
            path.addQuadCurve(
                to: CGPoint(x: insetRect.maxX - botR, y: insetRect.maxY),
                control: CGPoint(x: insetRect.maxX, y: insetRect.maxY)
            )
            path.addLine(to: CGPoint(x: insetRect.minX + botR, y: insetRect.maxY))
            path.addQuadCurve(
                to: CGPoint(x: insetRect.minX, y: insetRect.maxY - botR),
                control: CGPoint(x: insetRect.minX, y: insetRect.maxY)
            )
        }
        return path
    }
}
