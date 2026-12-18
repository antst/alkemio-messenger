import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Unified Telegram-grade Conversation Timeline & Composer canvas.
public struct TimelineView: View {
    @Bindable var store: MessengerStore
    @State private var showFileImporter: Bool = false
    @State private var pendingPickerTarget: (roomId: String, sessionEpoch: UInt64)?
    @State private var isDropTargeted: Bool = false
    @State private var showComposerEmojiPicker: Bool = false
    @State private var composerInsertion: ComposerInsertionRequest?
    /// Tracks the last room + tail message ID so room switching opens instantly at the bottom
    /// or unread divider without any visible scroll-through animation.
    @State private var observedRoomId: String?
    @State private var observedLastMessageId: String?
    /// Room ID whose bottom sentinel is currently visible in the viewport.
    @State private var bottomSentinelRoomId: String?
    /// Room ID + message ID of the tail message row if it is currently visible in the viewport.
    @State private var visibleTailRoomId: String?
    @State private var visibleTailMessageId: String?
    @State private var hasCompletedInitialPositioningForRoomId: String?
    @State private var snappedUnreadDividerForRoomId: String?
    private struct RowFrameMetrics: Equatable {
        let minY: CGFloat
        let height: CGFloat
        let prependGeneration: UInt64
    }

    private struct PaginationAnchor: Equatable {
        let requestId: UUID?
        let roomId: String
        let messageId: String
        var startPrependGeneration: UInt64
        let capturedMinY: CGFloat
        let anchorUnitY: CGFloat
        let needsPixelOffsetCorrection: Bool
        let startViewportIntentGeneration: UInt64
        let startUserScrollGeneration: UInt64
        var appliedIntermediatePrepend: Bool = false
    }

    private struct VisibleRowFramePreferenceKey: PreferenceKey {
        static let defaultValue: [String: RowFrameMetrics] = [:]
        static func reduce(value: inout [String: RowFrameMetrics], nextValue: () -> [String: RowFrameMetrics]) {
            value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
        }
    }

    private struct PendingPixelCorrection {
        let roomId: String
        let anchorMessageId: String
        var expectedPrependGeneration: UInt64
        let desiredMinY: CGFloat
        var didBringAnchorIntoViewForGen: UInt64? = nil
        let guardToken: DeferredScrollAdjustmentGuard
    }

    /// Captures an actually visible row and its viewport offset right before older-history
    /// pagination so prepending earlier messages preserves exact offset without jumping — and
    /// cancels the restore if the user scrolls while the fetch is in flight.
    @State private var visibleRowIds: Set<String> = []
    @State private var visibleRowFrames: [String: RowFrameMetrics] = [:]
    @State private var scrollViewportHeight: CGFloat = 0
    @State private var activePaginationRequestId: UUID?
    @State private var lastAppliedPrependGeneration: UInt64 = 0
    @State private var paginationAnchor: PaginationAnchor?
    @State private var pendingPixelCorrection: PendingPixelCorrection?
    @State private var nativeScrollViewRef = TimelineNativeScrollViewRef()
    /// Monotonic counter incremented on every user/programmatic scroll intent (reply jump,
    /// jump-to-bottom, unread-divider snap, room/session change, or manual scroll) so a deferred
    /// pagination pixel correction can never override a newer viewport position in the same room.
    @State private var viewportIntentGeneration: UInt64 = 0
    @State private var pendingDeleteTarget: (item: FfiTimelineItem, sessionEpoch: UInt64)?
    @State private var pendingResetTarget: (roomId: String, sessionEpoch: UInt64)?

    private static let unreadDividerAnchorId = "__alkemio_unread_divider__"
    private static let bottomAnchorId = "__alkemio_timeline_bottom__"
    private static let timelineScrollSpace = "alkemio_timeline_scroll_space"

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        if let room = store.selectedRoom {
            VStack(spacing: 0) {
                roomHeader(room)
                Divider()

                if !room.activeCallParticipants.isEmpty && store.activeCall?.roomId != room.id {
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

                ZStack {
                    messageList(room: room)

                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                            .background(Color.accentColor.opacity(0.08))
                            .overlay {
                                Label("Drop file to stage", systemImage: "paperclip")
                                    .font(.headline)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(12)
                    }
                }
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
        } else {
            emptyState
        }
    }

    private func roomHeader(_ room: FfiRoomSummary) -> some View {
        HStack(spacing: 12) {
            AvatarView(
                monogram: room.avatarMonogram,
                colorIndex: room.avatarColorIndex,
                avatarMxc: store.roomAvatarMxc(for: room),
                size: 34,
                store: store
            )

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(room.title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .lineLimit(1)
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
                }
                if let typing = store.typingIndicatorText(for: room) {
                    Text(typing)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                } else if let topic = room.topic, !topic.isEmpty {
                    Text(topic)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(room.isVirtualContributor ? "AI Virtual Contributor" : (room.kind == .direct ? "Direct Message" : "Group Chat"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                if !room.isVirtualContributor {
                    Button {
                        Task { await store.startOrJoinCall(roomId: room.id, isVideo: false) }
                    } label: {
                        Image(systemName: "phone")
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Start Audio Call")

                    Button {
                        Task { await store.startOrJoinCall(roomId: room.id, isVideo: true) }
                    } label: {
                        Image(systemName: "video")
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Start Video Call")
                } else if room.canResetConversation {
                    Button {
                        pendingResetTarget = (roomId: room.id, sessionEpoch: store.sessionEpoch)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .help("Reset AI Conversation")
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
                        Button("Cancel", role: .cancel) {
                            pendingResetTarget = nil
                        }
                    } message: {
                        Text("This clears the conversation history and resets the AI assistant's context.")
                    }
                }

                Button {
                    store.toggleInspector(.search)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Search in conversation (⌘F)")

                Button {
                    store.toggleInspector(.sharedMedia)
                } label: {
                    Image(systemName: "photo.on.rectangle")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Shared Media")

                Button {
                    store.toggleInspector(.roomInfo)
                } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Room Info & Members (⌘⇧I)")
            }
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private struct TimelineRowModel: Identifiable {
        let item: FfiTimelineItem
        let senderDisplayName: String
        let senderAvatarMxc: String?
        let showSenderHeader: Bool
        let showDateDivider: Bool
        let showUnreadDividerBefore: Bool
        let isOutgoing: Bool
        let isReadByPeer: Bool
        let replyTarget: FfiTimelineItem?
        let replyTargetSenderName: String?
        var id: String { item.id }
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
        var rows: [TimelineRowModel] = []
        rows.reserveCapacity(items.count)
        var previous: FfiTimelineItem?
        for item in items {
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
            rows.append(
                TimelineRowModel(
                    item: item,
                    senderDisplayName: store.displayName(for: item.senderId, fallback: item.senderName),
                    senderAvatarMxc: item.senderAvatarMxc ?? store.avatarMxc(for: item.senderId),
                    showSenderHeader: shouldShowSenderHeader(item: item, previous: previous),
                    showDateDivider: shouldShowDateDivider(item: item, previous: previous),
                    showUnreadDividerBefore: dividerEventId == item.id,
                    isOutgoing: isOutgoing,
                    isReadByPeer: isReadByPeer,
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
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if store.historyNextBatch != nil {
                        HStack {
                            Spacer()
                            Button {
                                triggerOlderHistoryPagination(roomId: room.id)
                            } label: {
                                if store.isLoadingHistory {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Load earlier messages")
                                        .font(.caption)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                        .onAppear {
                            if hasCompletedInitialPositioningForRoomId == room.id,
                               !store.isLoadingHistory
                            {
                                triggerOlderHistoryPagination(roomId: room.id)
                            }
                        }
                    }

                    let currentPrependGeneration = store.paginationPrependGeneration
                    let lastRowId = rows.last?.id
                    ForEach(rows) { row in
                        if row.showDateDivider {
                            datePill(timestampMs: row.item.timestampMs)
                        }

                        if row.showUnreadDividerBefore {
                            unreadDividerView
                                .id(Self.unreadDividerAnchorId)
                        }

                        MessageRowView(
                            item: row.item,
                            senderDisplayName: row.senderDisplayName,
                            senderAvatarMxc: row.senderAvatarMxc,
                            showSenderHeader: row.showSenderHeader,
                            isOutgoing: row.isOutgoing,
                            isReadByPeer: row.isReadByPeer,
                            isHighlighted: store.scrollToMessageId == row.item.id,
                            replyTarget: row.replyTarget,
                            replyTargetSenderName: row.replyTargetSenderName,
                            store: store,
                            onRequestDelete: {
                                pendingDeleteTarget = (item: row.item, sessionEpoch: store.sessionEpoch)
                            }
                        )
                        .id(row.id)
                        .background {
                            if store.historyNextBatch != nil
                                || paginationAnchor != nil
                                || pendingPixelCorrection != nil
                                || !isViewportAtBottom(roomId: room.id, lastRowId: lastRowId)
                            {
                                GeometryReader { geo in
                                    let frame = geo.frame(in: .named(Self.timelineScrollSpace))
                                    Color.clear.preference(
                                        key: VisibleRowFramePreferenceKey.self,
                                        value: [
                                            row.id: RowFrameMetrics(
                                                minY: frame.minY,
                                                height: frame.height,
                                                prependGeneration: currentPrependGeneration
                                            )
                                        ]
                                    )
                                }
                            }
                        }
                        .onAppear {
                            visibleRowIds.insert(row.id)
                            if row.id == lastRowId {
                                visibleTailRoomId = room.id
                                visibleTailMessageId = row.id
                                if hasCompletedInitialPositioningForRoomId == room.id {
                                    Task { await store.markCurrentRoomReadIfNeeded() }
                                }
                            }
                        }
                        .onDisappear {
                            visibleRowIds.remove(row.id)
                            if let anchor = paginationAnchor,
                               anchor.roomId == room.id,
                               anchor.messageId == row.id,
                               !anchor.appliedIntermediatePrepend,
                               pendingPixelCorrection == nil,
                               store.paginationPrependGeneration == anchor.startPrependGeneration,
                               store.timeline.contains(where: { $0.id == row.id })
                            {
                                // Anchor row left the viewport before the older page prepended
                                // (e.g. scrollbar drag) while still in `store.timeline`: cancel
                                // restore. Do NOT cancel if a live refresh trimmed it or if
                                // `paginationPrependGeneration` already advanced.
                                paginationAnchor = nil
                                viewportIntentGeneration &+= 1
                            }
                            if visibleTailRoomId == room.id && visibleTailMessageId == row.id {
                                visibleTailRoomId = nil
                                visibleTailMessageId = nil
                            }
                        }
                    }

                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomAnchorId)
                        .onAppear {
                            bottomSentinelRoomId = room.id
                            if hasCompletedInitialPositioningForRoomId == room.id {
                                Task { await store.markCurrentRoomReadIfNeeded() }
                            }
                        }
                        .onDisappear {
                            if bottomSentinelRoomId == room.id {
                                bottomSentinelRoomId = nil
                            }
                        }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(TimelineScrollViewFinder(ref: nativeScrollViewRef))
            }
            .coordinateSpace(name: Self.timelineScrollSpace)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear { scrollViewportHeight = geo.size.height }
                        .onChange(of: geo.size.height) { _, newHeight in
                            scrollViewportHeight = newHeight
                        }
                }
            )
            .onPreferenceChange(VisibleRowFramePreferenceKey.self) { frames in
                visibleRowFrames = frames
                applyPendingPixelCorrectionIfReady(roomId: room.id, frames: frames, proxy: proxy)
                if let anchor = paginationAnchor,
                   anchor.roomId == room.id,
                   !anchor.appliedIntermediatePrepend,
                   store.paginationPrependGeneration == anchor.startPrependGeneration,
                   let currentMetrics = frames[anchor.messageId],
                   abs(currentMetrics.minY - anchor.capturedMinY) > 12
                {
                    // Reader scrolled before the older page prepended: cancel restore.
                    paginationAnchor = nil
                    viewportIntentGeneration &+= 1
                }
            }
            .defaultScrollAnchor(.bottom)
            .id(room.id)
            .onChange(of: store.selectedRoomId) { _, _ in
                pendingDeleteTarget = nil
                activePaginationRequestId = nil
                lastAppliedPrependGeneration = 0
                paginationAnchor = nil
                pendingPixelCorrection = nil
                viewportIntentGeneration &+= 1
                visibleRowIds.removeAll()
                visibleRowFrames.removeAll()
                nativeScrollViewRef.scrollView = nil
            }
            .onChange(of: store.sessionEpoch) { _, _ in
                pendingDeleteTarget = nil
                activePaginationRequestId = nil
                lastAppliedPrependGeneration = 0
                paginationAnchor = nil
                pendingPixelCorrection = nil
                viewportIntentGeneration &+= 1
                visibleRowIds.removeAll()
                visibleRowFrames.removeAll()
                nativeScrollViewRef.scrollView = nil
            }
            .onChange(of: store.paginationPrependGeneration) { _, newPrependGen in
                guard store.scrollToMessageId == nil else {
                    paginationAnchor = nil
                    pendingPixelCorrection = nil
                    return
                }
                guard newPrependGen != lastAppliedPrependGeneration else { return }
                // Preserve an already-armed `PendingPixelCorrection` across a subsequent
                // generation bump (e.g. an in-place echo confirmation) so the reader's original
                // anchor & `desiredMinY` are never discarded before the snap lands.
                if var existingPending = pendingPixelCorrection,
                   existingPending.roomId == room.id,
                   store.timeline.contains(where: { $0.id == existingPending.anchorMessageId }),
                   existingPending.guardToken.shouldApply(
                       currentRoomId: store.selectedRoomId,
                       currentSessionEpoch: store.sessionEpoch,
                       currentScrollView: nativeScrollViewRef.scrollView,
                       currentViewportIntentGeneration: viewportIntentGeneration,
                       currentUserScrollGeneration: nativeScrollViewRef.userScrollGeneration,
                       isUserActivelyScrolling: nativeScrollViewRef.isUserActivelyScrolling
                   )
                {
                    existingPending.expectedPrependGeneration = newPrependGen
                    pendingPixelCorrection = existingPending
                    if var existingAnchor = paginationAnchor, existingAnchor.roomId == room.id {
                        if store.isLoadingHistory {
                            existingAnchor.startPrependGeneration = newPrependGen
                            existingAnchor.appliedIntermediatePrepend = true
                            paginationAnchor = existingAnchor
                        } else {
                            paginationAnchor = nil
                        }
                    }
                    applyPendingPixelCorrectionIfReady(roomId: room.id, frames: visibleRowFrames, proxy: proxy)
                    return
                }
                var resolvedAnchor: PaginationAnchor?
                if let existing = paginationAnchor,
                   existing.roomId == room.id,
                   newPrependGen != existing.startPrependGeneration
                {
                    resolvedAnchor = existing
                } else if paginationAnchor == nil,
                          !isViewportAtBottom(roomId: room.id, lastRowId: store.timeline.last?.id),
                          !nativeScrollViewRef.isUserActivelyScrolling
                {
                    // Late older-row prepend (e.g. a live refresh after a failed `cachedTimeline`
                    // read exposing persisted older rows): synthesize a restore anchor from the
                    // pre-prepend visible frames so the reader's viewport never jumps.
                    resolvedAnchor = captureVisiblePaginationAnchor(roomId: room.id)
                }
                guard var anchor = resolvedAnchor,
                      store.timeline.contains(where: { $0.id == anchor.messageId })
                else {
                    if !store.isLoadingHistory {
                        paginationAnchor = nil
                    }
                    return
                }
                // Only restore scroll position if the reader did not scroll (wheel/trackpad/drag)
                // or jump while the fetch ran.
                guard DeferredScrollAdjustmentGuard.shouldBeginPaginationRestore(
                          startViewportIntentGeneration: anchor.startViewportIntentGeneration,
                          currentViewportIntentGeneration: viewportIntentGeneration,
                          startUserScrollGeneration: anchor.startUserScrollGeneration,
                          currentUserScrollGeneration: nativeScrollViewRef.userScrollGeneration,
                          isUserActivelyScrolling: nativeScrollViewRef.isUserActivelyScrolling
                      )
                else {
                    paginationAnchor = nil
                    return
                }
                if store.isLoadingHistory {
                    // Intermediate event-first prepend while `hydrateRoomHistory` is still in
                    // flight: keep `paginationAnchor` armed for the expanded-window commit!
                    anchor.startPrependGeneration = newPrependGen
                    anchor.appliedIntermediatePrepend = true
                    paginationAnchor = anchor
                } else {
                    paginationAnchor = nil
                }
                if anchor.needsPixelOffsetCorrection {
                    // Do NOT issue `proxy.scrollTo(.top)` while the anchor is still rendered:
                    // apply exact native offset directly once the post-prepend layout pass reports
                    // `anchor.messageId` (and only use a single `scrollTo(.top)` fallback if the
                    // prepend pushed the anchor completely off-screen).
                    pendingPixelCorrection = PendingPixelCorrection(
                        roomId: room.id,
                        anchorMessageId: anchor.messageId,
                        expectedPrependGeneration: newPrependGen,
                        desiredMinY: anchor.capturedMinY,
                        guardToken: DeferredScrollAdjustmentGuard(
                            expectedRoomId: room.id,
                            expectedSessionEpoch: store.sessionEpoch,
                            expectedScrollView: nativeScrollViewRef.scrollView,
                            expectedViewportIntentGeneration: viewportIntentGeneration,
                            expectedUserScrollGeneration: nativeScrollViewRef.userScrollGeneration
                        )
                    )
                    applyPendingPixelCorrectionIfReady(roomId: room.id, frames: visibleRowFrames, proxy: proxy)
                } else {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        proxy.scrollTo(anchor.messageId, anchor: UnitPoint(x: 0.5, y: anchor.anchorUnitY))
                    }
                }
            }
            .onDisappear {
                pendingDeleteTarget = nil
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
                let isAtBottom = isViewportAtBottom(roomId: room.id, lastRowId: rows.last?.id)
                if !isAtBottom && hasCompletedInitialPositioningForRoomId == room.id {
                    scrollToBottomButton(unreadCount: room.unreadCount) {
                        paginationAnchor = nil
                        pendingPixelCorrection = nil
                        viewportIntentGeneration &+= 1
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(Self.bottomAnchorId, anchor: .bottom)
                        }
                        bottomSentinelRoomId = room.id
                        if let tailId = rows.last?.id {
                            visibleTailRoomId = room.id
                            visibleTailMessageId = tailId
                        }
                        Task { await store.markCurrentRoomReadIfNeeded(force: true) }
                    }
                    .padding(.trailing, 18)
                    .padding(.bottom, 14)
                }
            }
            .onAppear {
                observedRoomId = room.id
                observedLastMessageId = store.timeline.last?.id
                hasCompletedInitialPositioningForRoomId = nil
                snappedUnreadDividerForRoomId = nil

                if store.unreadDividerBeforeEventId != nil {
                    snapToUnreadDivider(proxy: proxy, roomId: room.id)
                } else {
                    bottomSentinelRoomId = room.id
                    hasCompletedInitialPositioningForRoomId = room.id
                    if room.unreadCount > 0 {
                        Task { await store.markCurrentRoomReadIfNeeded() }
                    }
                }
            }
            .onChange(of: store.unreadDividerBeforeEventId) { _, dividerId in
                if dividerId != nil, snappedUnreadDividerForRoomId != room.id {
                    snapToUnreadDivider(proxy: proxy, roomId: room.id)
                }
            }
            .onChange(of: store.scrollToMessageId) { _, targetId in
                if let targetId {
                    paginationAnchor = nil
                    pendingPixelCorrection = nil
                    viewportIntentGeneration &+= 1
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(targetId, anchor: .center)
                    }
                }
            }
            .onChange(of: store.timeline.last?.id) { _, lastId in
                let isSameOpenRoom = observedRoomId == room.id
                let hadPreviousTail = observedLastMessageId != nil
                let isNewTail = lastId != nil && lastId != observedLastMessageId
                let isAtBottom = isViewportAtBottom(roomId: room.id, lastRowId: observedLastMessageId ?? lastId)
                observedRoomId = room.id
                observedLastMessageId = lastId

                // Only animate when a genuinely new message arrives in the already-open room
                // AND the user is currently at the bottom (never yank a scrolled-up reader or
                // animate on room switch / initial cold hydration).
                if isSameOpenRoom, hadPreviousTail, isNewTail, isAtBottom,
                   store.scrollToMessageId == nil,
                   store.unreadDividerBeforeEventId == nil
                {
                    viewportIntentGeneration &+= 1
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(Self.bottomAnchorId, anchor: .bottom)
                    }
                }

                // Bottom sentinel `.onAppear` does not re-fire when already visible at the tail,
                // so explicitly advance `markRead` when a newer sent message arrives while at bottom.
                if isSameOpenRoom, isNewTail, isAtBottom,
                   hasCompletedInitialPositioningForRoomId == room.id,
                   store.timeline.last?.sendState == .sent
                {
                    Task { await store.markCurrentRoomReadIfNeeded() }
                }
            }
            .onChange(of: room.unreadCount) { _, newUnread in
                if newUnread > 0,
                   isViewportAtBottom(roomId: room.id, lastRowId: rows.last?.id),
                   hasCompletedInitialPositioningForRoomId == room.id
                {
                    Task { await store.markCurrentRoomReadIfNeeded() }
                }
            }
        }
    }

    private func captureVisiblePaginationAnchor(
        roomId: String,
        requestId: UUID? = nil
    ) -> PaginationAnchor? {
        // Prefer a visible `.sent` row that fits naturally inside the viewport so a leading
        // local-echo confirmation cannot invalidate the anchor ID.
        let sentNaturalFitRow = store.timeline.first { item in
            guard item.sendState == .sent,
                  visibleRowIds.contains(item.id),
                  let metrics = visibleRowFrames[item.id]
            else { return false }
            let denom = scrollViewportHeight - metrics.height
            guard denom > 0.5 else { return false }
            return metrics.minY >= 0 && metrics.minY <= denom
        }
        let anyNaturalFitRow = sentNaturalFitRow ?? store.timeline.first { item in
            guard visibleRowIds.contains(item.id),
                  let metrics = visibleRowFrames[item.id]
            else { return false }
            let denom = scrollViewportHeight - metrics.height
            guard denom > 0.5 else { return false }
            return metrics.minY >= 0 && metrics.minY <= denom
        }
        let candidateRow = anyNaturalFitRow
            ?? store.timeline.first { item in
                item.sendState == .sent
                    && visibleRowIds.contains(item.id)
                    && (visibleRowFrames[item.id]?.minY ?? -1) >= 0
            }
            ?? store.timeline.first { item in
                visibleRowIds.contains(item.id) && (visibleRowFrames[item.id]?.minY ?? -1) >= 0
            }
            ?? store.timeline.first { item in
                visibleRowIds.contains(item.id)
            }
        guard let candidateRow else { return nil }
        let metrics = visibleRowFrames[candidateRow.id]
            ?? RowFrameMetrics(minY: 0, height: 0, prependGeneration: store.paginationPrependGeneration)
        // SwiftUI's `scrollTo(id, anchor: UnitPoint(x: 0.5, y: u))` places the row's top at
        // `u * (viewportHeight - rowHeight)` (including when `rowHeight > viewportHeight` or
        // `minY` is outside `[0, denominator]`), so keep `u` unclamped whenever `abs(denom) > 0.5`.
        let denominator = scrollViewportHeight - metrics.height
        let hasZeroDenominator = abs(denominator) <= 0.5
        let unitY: CGFloat = hasZeroDenominator
            ? 0.0
            : (metrics.minY / denominator)
        return PaginationAnchor(
            requestId: requestId,
            roomId: roomId,
            messageId: candidateRow.id,
            startPrependGeneration: store.paginationPrependGeneration,
            capturedMinY: metrics.minY,
            anchorUnitY: unitY,
            needsPixelOffsetCorrection: hasZeroDenominator && abs(metrics.minY) > 0.5,
            startViewportIntentGeneration: viewportIntentGeneration,
            startUserScrollGeneration: nativeScrollViewRef.userScrollGeneration
        )
    }

    private func triggerOlderHistoryPagination(roomId: String) {
        guard store.selectedRoomId == roomId,
              store.historyNextBatch != nil,
              !store.isLoadingHistory,
              activePaginationRequestId == nil
        else { return }
        let requestId = UUID()
        activePaginationRequestId = requestId
        paginationAnchor = captureVisiblePaginationAnchor(roomId: roomId, requestId: requestId)
        Task {
            defer {
                if activePaginationRequestId == requestId {
                    activePaginationRequestId = nil
                }
            }
            await store.hydrateRoomHistory(
                roomId: roomId,
                paginateOlder: true
            )
            if paginationAnchor?.requestId == requestId,
               paginationAnchor?.roomId == roomId,
               paginationAnchor?.startPrependGeneration == store.paginationPrependGeneration
            {
                paginationAnchor = nil
            }
        }
    }

    private func applyPendingPixelCorrectionIfReady(
        roomId: String,
        frames: [String: RowFrameMetrics],
        proxy: ScrollViewProxy
    ) {
        guard var pending = pendingPixelCorrection else { return }
        let guardStillValid = store.scrollToMessageId == nil
            && pending.guardToken.shouldApply(
                currentRoomId: store.selectedRoomId,
                currentSessionEpoch: store.sessionEpoch,
                currentScrollView: nativeScrollViewRef.scrollView,
                currentViewportIntentGeneration: viewportIntentGeneration,
                currentUserScrollGeneration: nativeScrollViewRef.userScrollGeneration,
                isUserActivelyScrolling: nativeScrollViewRef.isUserActivelyScrolling
            )
        let requiredGen = max(pending.expectedPrependGeneration, store.paginationPrependGeneration)
        if pending.roomId != roomId
            || !guardStillValid
            || !store.timeline.contains(where: { $0.id == pending.anchorMessageId })
        {
            pendingPixelCorrection = nil
        } else if let measured = frames[pending.anchorMessageId],
                  DeferredScrollAdjustmentGuard.hasMeasuredPostPrependFrame(
                      measuredPrependGeneration: measured.prependGeneration,
                      expectedPrependGeneration: requiredGen
                  ),
                  DeferredScrollAdjustmentGuard.hasFallbackScrollSettled(
                      didBringAnchorIntoView: pending.didBringAnchorIntoViewForGen != nil,
                      currentAnchorMinY: measured.minY,
                      isAtTopScrollClamp: nativeScrollViewRef.scrollClampState.isAtTop,
                      isAtBottomScrollClamp: nativeScrollViewRef.scrollClampState.isAtBottom
                  )
        {
            // Confirmed post-prepend layout measurement for the anchor row (and settled off-screen
            // fallback scroll if one was issued): apply exact residual pixel delta once and record
            // `lastAppliedPrependGeneration` + sync `paginationAnchor` so `.onChange` cannot double-apply.
            pendingPixelCorrection = nil
            lastAppliedPrependGeneration = requiredGen
            if var existingAnchor = paginationAnchor, existingAnchor.roomId == roomId {
                if store.isLoadingHistory {
                    existingAnchor.startPrependGeneration = max(existingAnchor.startPrependGeneration, requiredGen)
                    existingAnchor.appliedIntermediatePrepend = true
                    paginationAnchor = existingAnchor
                } else {
                    paginationAnchor = nil
                }
            }
            nativeScrollViewRef.adjustVerticalOffset(
                forDesiredMinY: pending.desiredMinY,
                currentAnchorMinY: measured.minY
            )
        } else if pending.didBringAnchorIntoViewForGen != requiredGen,
                  frames[pending.anchorMessageId] == nil,
                  !visibleRowIds.contains(pending.anchorMessageId),
                  frames.values.contains(where: {
                      DeferredScrollAdjustmentGuard.hasMeasuredPostPrependFrame(
                          measuredPrependGeneration: $0.prependGeneration,
                          expectedPrependGeneration: requiredGen
                      )
                  })
        {
            // Anchor is truly absent from both `frames` and `visibleRowIds` after `requiredGen`:
            // bring it back into `LazyVStack`'s rendered range once for this generation via
            // non-animated `scrollTo(.top)` (immune to concurrent tail growth), then wait for
            // geometric `.top` / clamp settlement before snapping to exact `desiredMinY`.
            pending.didBringAnchorIntoViewForGen = requiredGen
            pendingPixelCorrection = pending
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                proxy.scrollTo(pending.anchorMessageId, anchor: .top)
            }
        }
    }

    private func isViewportAtBottom(roomId: String, lastRowId: String?) -> Bool {
        if bottomSentinelRoomId == roomId {
            return true
        }
        if let lastRowId, visibleTailRoomId == roomId, visibleTailMessageId == lastRowId {
            return true
        }
        return false
    }

    private func snapToUnreadDivider(proxy: ScrollViewProxy, roomId: String) {
        snappedUnreadDividerForRoomId = roomId
        pendingPixelCorrection = nil
        viewportIntentGeneration &+= 1
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            proxy.scrollTo(Self.unreadDividerAnchorId, anchor: UnitPoint(x: 0.5, y: 0.25))
        }
        Task { @MainActor in
            // Allow SwiftUI's post-scroll layout pass to settle so `bottomAnchorId` and the tail
            // message row's `.onAppear` / `.onDisappear` reflect whether unread items extend below
            // the viewport.
            try? await Task.sleep(for: .milliseconds(80))
            guard store.selectedRoomId == roomId else { return }
            hasCompletedInitialPositioningForRoomId = roomId
            // If all unread messages already fit in the viewport (bottom sentinel or tail message
            // is visible), mark the room read immediately so the unread badge and `↓ N` button
            // don't stay stuck.
            if isViewportAtBottom(roomId: roomId, lastRowId: store.timeline.last?.id) {
                await store.markCurrentRoomReadIfNeeded()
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
            if let mentionQuery = MentionParser.trailingMentionQuery(in: store.composerText) {
                let suggestions = MentionParser.candidates(
                    for: mentionQuery.query,
                    members: store.roomMembers,
                    myActorId: store.myActorId,
                    allowRoomMention: store.selectedRoom?.kind != .direct
                )
                MentionAutocompleteBarView(suggestions: suggestions, store: store) { candidate in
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

            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    if let roomId = store.selectedRoomId {
                        pendingPickerTarget = (roomId: roomId, sessionEpoch: store.sessionEpoch)
                        showFileImporter = true
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Attach file or image")

                HStack(alignment: .bottom, spacing: 6) {
                    ComposerTextInput(
                        placeholder: staged.isEmpty ? "Write a message…" : "Add a caption…",
                        text: Binding(
                            get: { store.composerText },
                            set: { store.onComposerTextChanged($0) }
                        ),
                        contextID: "\(store.sessionEpoch)|\(store.selectedRoomId ?? "")",
                        sendKeyBehavior: store.sendKeyBehavior,
                        maxLines: 10,
                        fontSize: 14,
                        insertionRequest: composerInsertion,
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
                        onUpArrowInEmptyComposer: {
                            store.beginEditLastOwnMessage()
                        },
                        onEscape: {
                            store.handleEscapeKey()
                        }
                    ) {
                        Task { await store.submitComposerMessage() }
                    }

                    Button {
                        showComposerEmojiPicker.toggle()
                    } label: {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help("Insert emoji")
                    .popover(isPresented: $showComposerEmojiPicker, arrowEdge: .top) {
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
                    .onDisappear {
                        showComposerEmojiPicker = false
                        composerInsertion = nil
                    }
                    .onChange(of: store.selectedRoomId) { _, _ in
                        showComposerEmojiPicker = false
                        composerInsertion = nil
                    }
                }
                .padding(.leading, 22)
                .padding(.trailing, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))
                .padding(.leading, 8)

                Button {
                    Task { await store.submitComposerMessage() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(
                            store.canSubmitComposer
                                ? Color.accentColor
                                : Color.secondary.opacity(0.4)
                        )
                }
                .buttonStyle(.plain)
                .disabled(!store.canSubmitComposer)
                .help(store.sendKeyBehavior.sendButtonTooltip)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.bar)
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
        .padding(.vertical, 6)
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
                        Image(systemName: "doc.fill")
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

/// Telegram-style message row with avatar grouping, reply preview, media rendering + lightbox,
/// hover quick-reactions + full Unicode emoji picker, thread launcher, and send-state feedback.
struct MessageRowView: View {
    let item: FfiTimelineItem
    let senderDisplayName: String
    let senderAvatarMxc: String?
    let showSenderHeader: Bool
    let isOutgoing: Bool
    let isReadByPeer: Bool
    let isHighlighted: Bool
    let replyTarget: FfiTimelineItem?
    let replyTargetSenderName: String?
    let store: MessengerStore
    let onRequestDelete: () -> Void

    @State private var isHovered: Bool = false
    @State private var showReactionPicker: Bool = false
    @State private var showReactionSenders: Bool = false
    @State private var reactionSenders: [FfiReactionSender] = []
    @State private var isLoadingReactionSenders: Bool = false

    private let quickEmojis = EmojiCatalog.defaultQuickEmojis

    private var mentionsCurrentUser: Bool {
        if item.mentionsRoom { return true }
        if let myId = store.myActorId {
            return item.mentionedUserIds.contains(myId)
        }
        return false
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showSenderHeader {
                Button {
                    Task { await store.openActorProfile(actorId: item.senderId) }
                } label: {
                    AvatarView(
                        monogram: item.senderAvatarMonogram,
                        colorIndex: item.senderAvatarColorIndex,
                        avatarMxc: senderAvatarMxc,
                        size: 32,
                        store: store
                    )
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 32)
            }

            VStack(alignment: .leading, spacing: 4) {
                if showSenderHeader {
                    HStack(spacing: 6) {
                        Button {
                            Task { await store.openActorProfile(actorId: item.senderId) }
                        } label: {
                            Text(senderDisplayName)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        Text(formatMessageTime(item.timestampMs))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if item.isEdited {
                            Text("(edited)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        sendStateIcon
                    }
                }

                if let replyTarget {
                    Button {
                        store.jumpToMessage(id: replyTarget.id)
                    } label: {
                        HStack(spacing: 6) {
                            Rectangle()
                                .fill(Color.accentColor)
                                .frame(width: 2.5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(replyTargetSenderName ?? "Reply")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                Text(replyTarget.maskedPreviewText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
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
                    if !item.bodyPlain.isEmpty || !item.richBlocks.isEmpty {
                        HStack(alignment: .bottom, spacing: 6) {
                            RichMessageView(
                                blocks: item.richBlocks,
                                fallbackPlain: item.bodyPlain,
                                fontSize: 13.5
                            )
                            if !showSenderHeader && isOutgoing {
                                sendStateIcon
                                    .padding(.bottom, 1)
                            }
                        }
                    } else if !showSenderHeader && isOutgoing {
                        sendStateIcon
                    }
                    if store.linkPreviewsEnabled, let previewURL = item.firstPreviewableURL {
                        UrlPreviewCardView(url: previewURL, store: store)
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

                // Reactions & Thread Summary footer
                if !item.reactions.isEmpty || item.threadReplyCount > 0 {
                    HStack(spacing: 6) {
                        ForEach(item.reactions, id: \.key) { reaction in
                            Button {
                                Task { await store.toggleReaction(on: item, emoji: reaction.key) }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(reaction.key)
                                    Text("\(reaction.count)")
                                        .font(.caption2.weight(.semibold))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    reaction.reactedByMe
                                        ? Color.accentColor.opacity(0.22)
                                        : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        reaction.reactedByMe ? Color.accentColor : Color.clear,
                                        lineWidth: 1
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                            .help(reactionTooltip(reaction))
                        }

                        if !item.reactions.isEmpty && !item.isRedacted {
                            Button {
                                showReactionPicker = true
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("Add reaction")

                            Button {
                                openReactionSenders()
                            } label: {
                                Image(systemName: "person.2")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 5)
                                    .background(Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("See who reacted")
                        }

                        if item.threadReplyCount > 0 {
                            Button {
                                store.openThread(rootMessageId: item.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.caption2)
                                    Text(
                                        item.threadReplyCount == 1
                                            ? "1 reply"
                                            : "\(item.threadReplyCount) replies"
                                    )
                                    .font(.caption.weight(.medium))
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9))
                                }
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 24)
        }
        .padding(.vertical, showSenderHeader ? 4 : 1)
        .padding(.horizontal, 4)
        .background(
            isHighlighted
                ? Color.accentColor.opacity(0.14)
                : (mentionsCurrentUser
                    ? Color.accentColor.opacity(0.08)
                    : (isHovered ? Color.primary.opacity(0.03) : Color.clear)),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .background(alignment: .topTrailing) {
            // Mount popover anchors lazily on hover (and keep mounted while either popover is
            // open) so room switches never instantiate 100+ hidden popover hosts up front while
            // still preventing AppKit NSPopover detachment on hover exit.
            if isHovered || showReactionPicker || showReactionSenders {
                HStack(spacing: 4) {
                    Color.clear
                        .frame(width: 24, height: 22)
                        .popover(isPresented: $showReactionPicker, arrowEdge: .bottom) {
                            EmojiPickerView { emoji in
                                showReactionPicker = false
                                Task { await store.toggleReaction(on: item, emoji: emoji) }
                            }
                        }
                    Color.clear
                        .frame(width: 24, height: 22)
                        .popover(isPresented: $showReactionSenders, arrowEdge: .bottom) {
                            reactionSendersPopover
                        }
                }
                .offset(x: -56, y: -12)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !item.isRedacted && (isHovered || showReactionPicker) {
                hoverActionBar
                    .offset(x: -4, y: -12)
            }
        }
        .onDisappear {
            showReactionPicker = false
            showReactionSenders = false
            isHovered = false
        }
        .onChange(of: store.selectedRoomId) { _, _ in
            showReactionPicker = false
            showReactionSenders = false
            isHovered = false
        }
        .onChange(of: item.isRedacted) { _, redacted in
            if redacted {
                showReactionPicker = false
                showReactionSenders = false
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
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
                    canEdit: isOutgoing,
                    canForward: !item.isRedacted && item.sendState == .sent,
                    hasReactions: !item.reactions.isEmpty,
                    bodyPlain: item.bodyPlain,
                    httpLinks: item.extractedHttpURLs,
                    onReact: { emoji in
                        RecentEmojiStore.shared.record(emoji)
                        Task { await store.toggleReaction(on: item, emoji: emoji) }
                    },
                    onMoreEmojis: { showReactionPicker = true },
                    onWhoReacted: { openReactionSenders() },
                    onReply: { store.beginReply(to: item) },
                    onQuoteReply: { snippet in store.beginQuotedReply(to: item, quote: snippet) },
                    onForward: { store.forwardMessageTarget = item },
                    onOpenThread: { store.openThread(rootMessageId: item.id) },
                    onEdit: { store.beginEdit(item: item) },
                    onDelete: onRequestDelete
                )
            }
        }
        #else
        .contextMenu {
            if !item.isRedacted {
                if !item.bodyPlain.isEmpty {
                    Button("Copy Message") {
                        UIPasteboard.general.string = item.bodyPlain
                    }
                }
                let links = item.extractedHttpURLs
                if links.count == 1, let onlyLink = links.first {
                    Button("Open Link in Browser") {
                        if let url = UrlPreviewCardView.openTargetURL(messageURL: onlyLink) {
                            UIApplication.shared.open(url)
                        }
                    }
                    Button("Copy Link") {
                        UIPasteboard.general.string = onlyLink
                    }
                } else if links.count > 1 {
                    Menu("Links") {
                        ForEach(links, id: \.self) { rawLink in
                            Menu(rawLink) {
                                Button("Open in Browser") {
                                    if let url = UrlPreviewCardView.openTargetURL(messageURL: rawLink) {
                                        UIApplication.shared.open(url)
                                    }
                                }
                                Button("Copy Link") {
                                    UIPasteboard.general.string = rawLink
                                }
                            }
                        }
                    }
                }
                Menu("React") {
                    ForEach(quickEmojis, id: \.self) { emoji in
                        Button(emoji) {
                            RecentEmojiStore.shared.record(emoji)
                            Task { await store.toggleReaction(on: item, emoji: emoji) }
                        }
                    }
                    Divider()
                    Button("More Emojis…") {
                        showReactionPicker = true
                    }
                }
                Button("Reply") {
                    store.beginReply(to: item)
                }
                if item.sendState == .sent {
                    Button("Forward…") {
                        store.forwardMessageTarget = item
                    }
                }
                Button("Open Thread") {
                    store.openThread(rootMessageId: item.id)
                }
                if isOutgoing {
                    Button("Edit") {
                        store.beginEdit(item: item)
                    }
                }
                Divider()
                Button("Delete Message", role: .destructive) {
                    onRequestDelete()
                }
            }
        }
        #endif
    }

    private var hoverActionBar: some View {
        HStack(spacing: 2) {
            ForEach(quickEmojis, id: \.self) { emoji in
                Button {
                    RecentEmojiStore.shared.record(emoji)
                    Task { await store.toggleReaction(on: item, emoji: emoji) }
                } label: {
                    Text(emoji)
                        .font(.system(size: 13))
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
            }

            Button {
                showReactionPicker.toggle()
            } label: {
                Image(systemName: "face.smiling")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("More reactions")

            Divider()
                .frame(height: 14)
                .padding(.horizontal, 2)

            Button {
                store.beginReply(to: item)
            } label: {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("Reply")

            if item.sendState == .sent {
                Button {
                    store.forwardMessageTarget = item
                } label: {
                    Image(systemName: "arrowshape.turn.up.right")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help("Forward…")
            }

            Button {
                store.openThread(rootMessageId: item.id)
            } label: {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .help("Reply in thread")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
    }

    private func openReactionSenders() {
        showReactionSenders = true
        isLoadingReactionSenders = true
        let roomId = item.roomId
        let eventId = item.id
        Task {
            let loaded = await store.loadMessageReactions(roomId: roomId, targetEventId: eventId)
            reactionSenders = loaded
            isLoadingReactionSenders = false
        }
    }

    @ViewBuilder
    private var reactionSendersPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reactions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if isLoadingReactionSenders {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 10)
            } else if reactionSenders.isEmpty {
                Text("No reactions yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(reactionSenders, id: \.eventId) { sender in
                            Button {
                                showReactionSenders = false
                                Task { await store.openActorProfile(actorId: sender.actorId) }
                            } label: {
                                HStack(spacing: 8) {
                                    AvatarView(
                                        monogram: sender.avatarMonogram,
                                        colorIndex: sender.avatarColorIndex,
                                        avatarMxc: sender.avatarMxc,
                                        size: 24,
                                        store: store
                                    )
                                    Text(
                                        sender.displayName
                                            ?? store.displayName(for: sender.actorId, fallback: nil)
                                    )
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(sender.emojiKey)
                                        .font(.system(size: 15))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        }
        .padding(12)
        .frame(width: 240)
    }

    private func reactionTooltip(_ reaction: FfiReactionGroup) -> String {
        let countLabel = reaction.count == 1 ? "1 reaction" : "\(reaction.count) reactions"
        let actionHint = reaction.reactedByMe ? "Click to remove your reaction" : "Click to react"
        return "\(reaction.key) · \(countLabel) — \(actionHint)"
    }

    @ViewBuilder
    private var mediaAttachmentView: some View {
        if let mxcUri = item.mediaMxcUri {
            let mime = (item.mediaMimeType ?? "").lowercased()
            if mime.hasPrefix("image/") {
                Button {
                    store.lightboxMedia = LightboxMediaItem(
                        mxcUri: mxcUri,
                        filename: item.mediaFilename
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
                    store: store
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
                HStack(spacing: 8) {
                    Image(systemName: "doc.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.mediaFilename ?? "Attachment")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if !mime.isEmpty {
                            Text(mime)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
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
                if isReadByPeer {
                    HStack(spacing: -5) {
                        Image(systemName: "checkmark")
                        Image(systemName: "checkmark")
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .help("Read")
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
    let canEdit: Bool
    let canForward: Bool
    let hasReactions: Bool
    let bodyPlain: String
    let httpLinks: [String]
    let onReact: (String) -> Void
    let onMoreEmojis: () -> Void
    let onWhoReacted: () -> Void
    let onReply: () -> Void
    let onQuoteReply: (String) -> Void
    let onForward: () -> Void
    let onOpenThread: () -> Void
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
        private var canEdit: Bool = false
        private var canForward: Bool = false
        private var hasReactions: Bool = false
        private var bodyPlain: String = ""
        private var httpLinks: [String] = []
        private var onReact: ((String) -> Void)?
        private var onMoreEmojis: (() -> Void)?
        private var onWhoReacted: (() -> Void)?
        private var onReply: (() -> Void)?
        private var onQuoteReply: ((String) -> Void)?
        private var onForward: (() -> Void)?
        private var onOpenThread: (() -> Void)?
        private var onEdit: (() -> Void)?
        private var onDelete: (() -> Void)?

        func configure(from parent: MacMessageContextMenuOverlay) {
            quickEmojis = parent.quickEmojis
            canEdit = parent.canEdit
            canForward = parent.canForward
            hasReactions = parent.hasReactions
            bodyPlain = parent.bodyPlain
            httpLinks = parent.httpLinks
            onReact = parent.onReact
            onMoreEmojis = parent.onMoreEmojis
            onWhoReacted = parent.onWhoReacted
            onReply = parent.onReply
            onQuoteReply = parent.onQuoteReply
            onForward = parent.onForward
            onOpenThread = parent.onOpenThread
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

            if canEdit {
                let editItem = NSMenuItem(title: "Edit", action: #selector(triggerEdit(_:)), keyEquivalent: "")
                editItem.target = self
                menu.addItem(editItem)
            }

            menu.addItem(.separator())

            let deleteItem = NSMenuItem(title: "Delete Message", action: #selector(triggerDelete(_:)), keyEquivalent: "")
            deleteItem.target = self
            menu.addItem(deleteItem)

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

        @objc private func triggerQuoteReply(_ sender: NSMenuItem) {
            guard let snippet = sender.representedObject as? String else { return }
            onQuoteReply?(snippet)
        }

        @objc private func openMoreEmojis(_ sender: Any?) { onMoreEmojis?() }
        @objc private func triggerWhoReacted(_ sender: Any?) { onWhoReacted?() }
        @objc private func triggerReply(_ sender: Any?) { onReply?() }
        @objc private func triggerForward(_ sender: Any?) { onForward?() }
        @objc private func triggerOpenThread(_ sender: Any?) { onOpenThread?() }
        @objc private func triggerEdit(_ sender: Any?) { onEdit?() }
        @objc private func triggerDelete(_ sender: Any?) { onDelete?() }
    }
}
#endif

/// Guards a deferred native scroll-view pixel adjustment so a rapid room switch, session
/// transition, scroll-view replacement, or any newer user/programmatic scroll in the same room
/// (reply jump, jump-to-bottom, unread-divider snap, or real user live scroll) cancels the
/// adjustment — while SwiftUI's own `scrollTo(.top)` layout shift never falsely cancels it.
public struct DeferredScrollAdjustmentGuard {
    public let expectedRoomId: String
    public let expectedSessionEpoch: UInt64
    public weak var expectedScrollView: AnyObject?
    public let expectedViewportIntentGeneration: UInt64
    public let expectedUserScrollGeneration: UInt64

    public init(
        expectedRoomId: String,
        expectedSessionEpoch: UInt64,
        expectedScrollView: AnyObject?,
        expectedViewportIntentGeneration: UInt64 = 0,
        expectedUserScrollGeneration: UInt64 = 0
    ) {
        self.expectedRoomId = expectedRoomId
        self.expectedSessionEpoch = expectedSessionEpoch
        self.expectedScrollView = expectedScrollView
        self.expectedViewportIntentGeneration = expectedViewportIntentGeneration
        self.expectedUserScrollGeneration = expectedUserScrollGeneration
    }

    public func shouldApply(
        currentRoomId: String?,
        currentSessionEpoch: UInt64,
        currentScrollView: AnyObject?,
        currentViewportIntentGeneration: UInt64 = 0,
        currentUserScrollGeneration: UInt64 = 0,
        isUserActivelyScrolling: Bool = false
    ) -> Bool {
        guard !isUserActivelyScrolling,
              let expected = expectedScrollView,
              let current = currentScrollView,
              expected === current,
              currentRoomId == expectedRoomId,
              currentSessionEpoch == expectedSessionEpoch,
              currentViewportIntentGeneration == expectedViewportIntentGeneration,
              currentUserScrollGeneration == expectedUserScrollGeneration
        else { return false }
        return true
    }

    /// Computes the residual pixel shift (`desiredMinY - currentAnchorMinY`) needed after
    /// SwiftUI's `scrollTo(anchorId, anchor: .top)` layout pass.
    public static func residualMinYDelta(desiredMinY: CGFloat, currentAnchorMinY: CGFloat) -> CGFloat {
        desiredMinY - currentAnchorMinY
    }

    /// Returns `true` iff no user scroll, wheel event, or programmatic viewport jump occurred
    /// while the older-history pagination fetch was in flight.
    public static func shouldBeginPaginationRestore(
        startViewportIntentGeneration: UInt64,
        currentViewportIntentGeneration: UInt64,
        startUserScrollGeneration: UInt64,
        currentUserScrollGeneration: UInt64,
        isUserActivelyScrolling: Bool
    ) -> Bool {
        !isUserActivelyScrolling
            && currentViewportIntentGeneration == startViewportIntentGeneration
            && currentUserScrollGeneration == startUserScrollGeneration
    }

    /// Returns `true` iff the measured row frame was emitted by the post-prepend layout pass
    /// for `expectedPrependGeneration` (rejecting stale pre-prepend preference snapshots).
    public static func hasMeasuredPostPrependFrame(
        measuredPrependGeneration: UInt64,
        expectedPrependGeneration: UInt64
    ) -> Bool {
        measuredPrependGeneration == expectedPrependGeneration
    }

    /// Returns `true` when either no off-screen fallback `scrollTo(.top)` was issued, OR the
    /// issued fallback scroll has geometrically settled at `.top` (`abs(minY) <= 4`) or at the
    /// scroll view's top/bottom clamp (immune to unrelated offset shifts).
    public static func hasFallbackScrollSettled(
        didBringAnchorIntoView: Bool,
        currentAnchorMinY: CGFloat,
        isAtTopScrollClamp: Bool,
        isAtBottomScrollClamp: Bool
    ) -> Bool {
        guard didBringAnchorIntoView else { return true }
        if abs(currentAnchorMinY) <= 4.0 {
            return true
        }
        if currentAnchorMinY > 4.0 && isAtBottomScrollClamp {
            return true
        }
        if currentAnchorMinY < -4.0 && isAtTopScrollClamp {
            return true
        }
        return false
    }
}

/// Weakly holds the native backing scroll view (`NSScrollView` on macOS, `UIScrollView` on iOS)
/// and tracks real user live-scroll & wheel events so older-history pagination can restore exact
/// pixel scroll offset for viewport-height rows without racing SwiftUI's `scrollTo(.top)`.
@MainActor
private final class TimelineNativeScrollViewRef {
    var userScrollGeneration: UInt64 = 0

    #if os(macOS)
    private var liveScrollObservers: [NSObjectProtocol] = []
    private var wheelEventMonitor: Any?
    private var isLiveScrolling: Bool = false

    var scrollClampState: (isAtTop: Bool, isAtBottom: Bool) {
        guard let scrollView, let docView = scrollView.documentView else {
            return (false, false)
        }
        let clipView = scrollView.contentView
        let maxY = max(0, docView.bounds.height - clipView.bounds.height)
        let y = clipView.bounds.origin.y
        if docView.isFlipped {
            return (isAtTop: y <= 1.0, isAtBottom: y >= maxY - 1.0)
        } else {
            return (isAtTop: y >= maxY - 1.0, isAtBottom: y <= 1.0)
        }
    }

    weak var scrollView: NSScrollView? {
        didSet {
            guard oldValue !== scrollView else { return }
            for token in liveScrollObservers {
                NotificationCenter.default.removeObserver(token)
            }
            liveScrollObservers.removeAll()
            if let monitor = wheelEventMonitor {
                NSEvent.removeMonitor(monitor)
                wheelEventMonitor = nil
            }
            isLiveScrolling = false
            guard let sv = scrollView else { return }
            // Observe live-scroll notifications synchronously on the posting (main) thread
            // (`queue: nil`) so trackpad/Magic Mouse scrolling bumps `userScrollGeneration`
            // immediately before any pending correction can run.
            let startToken = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: sv,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = true
                    self?.userScrollGeneration &+= 1
                }
            }
            let scrollToken = NotificationCenter.default.addObserver(
                forName: NSScrollView.didLiveScrollNotification,
                object: sv,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.userScrollGeneration &+= 1
                }
            }
            let endToken = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: sv,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = false
                }
            }
            liveScrollObservers = [startToken, scrollToken, endToken]
            // Install a local event monitor for genuinely NEW `.scrollWheel` events targeting
            // this scroll view (catches legacy non-live mouse wheels synchronously without ever
            // firing on SwiftUI's own programmatic `scrollTo(.top)` when `NSApp.currentEvent`
            // still holds an earlier wheel event).
            wheelEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let sv = self.scrollView, event.window === sv.window else { return }
                    let localPoint = sv.convert(event.locationInWindow, from: nil)
                    if sv.bounds.contains(localPoint) {
                        self.userScrollGeneration &+= 1
                    }
                }
                return event
            }
        }
    }

    var isUserActivelyScrolling: Bool { isLiveScrolling }

    func adjustVerticalOffset(forDesiredMinY desiredMinY: CGFloat, currentAnchorMinY: CGFloat) {
        let delta = DeferredScrollAdjustmentGuard.residualMinYDelta(
            desiredMinY: desiredMinY,
            currentAnchorMinY: currentAnchorMinY
        )
        guard abs(delta) > 0.5 else { return }
        guard let scrollView, let docView = scrollView.documentView else { return }
        let clipView = scrollView.contentView
        let visibleHeight = clipView.bounds.height
        let docHeight = docView.bounds.height
        let maxY = max(0, docHeight - visibleHeight)
        let currentOrigin = clipView.bounds.origin
        let adjustedY = docView.isFlipped
            ? (currentOrigin.y - delta)
            : (currentOrigin.y + delta)
        let clampedY = min(max(adjustedY, 0), maxY)
        clipView.scroll(to: NSPoint(x: currentOrigin.x, y: clampedY))
        scrollView.reflectScrolledClipView(clipView)
    }

    deinit {
        for token in liveScrollObservers {
            NotificationCenter.default.removeObserver(token)
        }
        if let monitor = wheelEventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }
    #else
    private final class PanGestureObserver: NSObject {
        weak var owner: TimelineNativeScrollViewRef?

        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            if recognizer.state == .began || recognizer.state == .changed {
                MainActor.assumeIsolated {
                    owner?.userScrollGeneration &+= 1
                }
            }
        }
    }

    private lazy var panObserver: PanGestureObserver = {
        let obs = PanGestureObserver()
        obs.owner = self
        return obs
    }()

    var scrollClampState: (isAtTop: Bool, isAtBottom: Bool) {
        guard let scrollView else { return (false, false) }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(
            minY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let y = scrollView.contentOffset.y
        return (isAtTop: y <= minY + 1.0, isAtBottom: y >= maxY - 1.0)
    }

    weak var scrollView: UIScrollView? {
        didSet {
            guard oldValue !== scrollView else { return }
            oldValue?.panGestureRecognizer.removeTarget(
                panObserver,
                action: #selector(PanGestureObserver.handlePan(_:))
            )
            scrollView?.panGestureRecognizer.addTarget(
                panObserver,
                action: #selector(PanGestureObserver.handlePan(_:))
            )
        }
    }

    var isUserActivelyScrolling: Bool {
        guard let scrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
    }

    func adjustVerticalOffset(forDesiredMinY desiredMinY: CGFloat, currentAnchorMinY: CGFloat) {
        let delta = DeferredScrollAdjustmentGuard.residualMinYDelta(
            desiredMinY: desiredMinY,
            currentAnchorMinY: currentAnchorMinY
        )
        guard abs(delta) > 0.5 else { return }
        guard let scrollView else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(
            minY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        let clampedY = min(max(scrollView.contentOffset.y - delta, minY), maxY)
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: clampedY), animated: false)
    }
    #endif
}

#if os(macOS)
private struct TimelineScrollViewFinder: NSViewRepresentable {
    let ref: TimelineNativeScrollViewRef

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { [weak view] in
            if let sv = view?.enclosingScrollView {
                ref.scrollView = sv
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let sv = nsView.enclosingScrollView {
            ref.scrollView = sv
        }
    }
}
#else
private struct TimelineScrollViewFinder: UIViewRepresentable {
    let ref: TimelineNativeScrollViewRef

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        DispatchQueue.main.async { [weak view] in
            ref.scrollView = Self.findEnclosingScrollView(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let sv = Self.findEnclosingScrollView(from: uiView) {
            ref.scrollView = sv
        }
    }

    private static func findEnclosingScrollView(from view: UIView?) -> UIScrollView? {
        var cursor = view?.superview
        while let current = cursor {
            if let sv = current as? UIScrollView {
                return sv
            }
            cursor = current.superview
        }
        return nil
    }
}
#endif
