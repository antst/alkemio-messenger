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
        let viewportHeight: CGFloat
        let prependGeneration: UInt64
    }

    private struct FallbackAnchorCandidate: Equatable {
        let messageId: String
        var capturedMinY: CGFloat
        var capturedRowHeight: CGFloat
    }

    private enum AnchorReference: Equatable {
        case serverRow(messageId: String, capturedRowHeight: CGFloat)
        case fallbackRows([FallbackAnchorCandidate])
    }

    private struct PaginationAnchor: Equatable {
        let requestId: UUID?
        let roomId: String
        var reference: AnchorReference
        var startPrependGeneration: UInt64
        var capturedMinY: CGFloat
        var capturedViewportHeight: CGFloat
        let startViewportIntentGeneration: UInt64
        let startUserScrollGeneration: UInt64
        var expectedRestoreGeneration: UInt64? = nil
        var expectedQualifyingRowIds: Set<String> = []
    }

    private struct ActivePaginationRequest: Equatable {
        let id: UUID
        let roomId: String
        let startPrependGeneration: UInt64
        var awaitingInitialAnchor: Bool
        var wasCanceled: Bool = false
        let startViewportIntentGeneration: UInt64
        let startUserScrollGeneration: UInt64
    }

    private struct PendingHeightRestore: Equatable {
        let requestId: UUID?
        let roomId: String
        var messageId: String
        let qualifyingRowIds: Set<String>
        let expectedRestoreGeneration: UInt64
        var anchorTargetKind: TimelineScrollAnchorTargetKind
        var anchorUnitY: CGFloat
        var lastScrollPrependGeneration: UInt64
        var isTopEdgeTarget: Bool
        let desiredMinY: CGFloat
        var expectedMinY: CGFloat
        var usedRowHeight: CGFloat
        var usedViewportHeight: CGFloat
        let expectedSessionEpoch: UInt64
        let expectedViewportIntentGeneration: UInt64
        let expectedUserScrollGeneration: UInt64
    }

    private struct VisibleRowFramePreferenceKey: PreferenceKey {
        static let defaultValue: [String: RowFrameMetrics] = [:]
        static func reduce(value: inout [String: RowFrameMetrics], nextValue: () -> [String: RowFrameMetrics]) {
            value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
        }
    }

    /// Captures an actually visible row and its viewport offset right before older-history
    /// pagination so prepending earlier messages preserves exact offset without jumping — and
    /// cancels the restore if the user scrolls while the fetch is in flight.
    @State private var visibleRowIds: Set<String> = []
    @State private var visibleRowFrames: [String: RowFrameMetrics] = [:]
    @State private var activePaginationRequest: ActivePaginationRequest?
    @State private var paginationAnchor: PaginationAnchor?
    @State private var pendingHeightRestore: PendingHeightRestore?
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
        return GeometryReader { scrollGeo in
            let viewportHeight = scrollGeo.size.height
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if store.historyNextBatch != nil {
                        HStack {
                            Spacer()
                            Button {
                                triggerOlderHistoryPagination(roomId: room.id, viewportHeight: viewportHeight)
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
                                triggerOlderHistoryPagination(roomId: room.id, viewportHeight: viewportHeight)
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

                        Color.clear
                            .frame(height: 1)
                            .allowsHitTesting(false)
                            .id(DeferredScrollAdjustmentGuard.rowTopAnchorId(row.id))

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
                        .padding(.vertical, 2)
                        .id(row.id)
                        .background {
                            if store.historyNextBatch != nil
                                || paginationAnchor != nil
                                || pendingHeightRestore != nil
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
                                                viewportHeight: viewportHeight,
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
                               case .serverRow(let anchorMessageId, _) = anchor.reference,
                               anchorMessageId == row.id,
                               anchor.expectedRestoreGeneration == nil,
                               store.paginationPrependGeneration == anchor.startPrependGeneration,
                               store.timeline.contains(where: { $0.id == row.id })
                            {
                                // Anchor row left the viewport before the older page prepended
                                // (e.g. scrollbar drag) while still in `store.timeline`: cancel
                                // restore. Do NOT cancel if a live refresh trimmed it or if
                                // `paginationPrependGeneration` already advanced.
                                paginationAnchor = nil
                                if let activeReq = activePaginationRequest, activeReq.roomId == room.id {
                                    activePaginationRequest?.wasCanceled = true
                                    activePaginationRequest?.awaitingInitialAnchor = false
                                    if pendingHeightRestore?.requestId == activeReq.id {
                                        pendingHeightRestore = nil
                                    }
                                }
                                viewportIntentGeneration &+= 1
                                syncPaginationScrollObservation()
                            }
                            if visibleTailRoomId == room.id && visibleTailMessageId == row.id {
                                visibleTailRoomId = nil
                                visibleTailMessageId = nil
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .allowsHitTesting(false)
                            .id(DeferredScrollAdjustmentGuard.rowBottomAnchorId(row.id))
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
            .onKeyPress(
                keys: [.upArrow, .downArrow, .pageUp, .pageDown, .home, .end, .space],
                phases: [.down, .repeat]
            ) { _ in
                nativeScrollViewRef.userScrollGeneration &+= 1
                pendingHeightRestore = nil
                syncPaginationScrollObservation()
                return .ignored
            }
            .onPreferenceChange(VisibleRowFramePreferenceKey.self) { frames in
                visibleRowFrames = frames
                if paginationAnchor == nil,
                   var activeReq = activePaginationRequest,
                   activeReq.awaitingInitialAnchor,
                   !activeReq.wasCanceled,
                   activeReq.roomId == room.id
                {
                    if DeferredScrollAdjustmentGuard.shouldBeginPaginationRestore(
                        startViewportIntentGeneration: activeReq.startViewportIntentGeneration,
                        currentViewportIntentGeneration: viewportIntentGeneration,
                        startUserScrollGeneration: activeReq.startUserScrollGeneration,
                        currentUserScrollGeneration: nativeScrollViewRef.userScrollGeneration,
                        isUserActivelyScrolling: nativeScrollViewRef.isUserActivelyScrolling
                    ) {
                        if let captured = captureVisiblePaginationAnchor(
                            roomId: room.id,
                            viewportHeight: viewportHeight,
                            requestId: activeReq.id,
                            maxPrependGeneration: activeReq.startPrependGeneration,
                            startViewportIntentGeneration: activeReq.startViewportIntentGeneration,
                            startUserScrollGeneration: activeReq.startUserScrollGeneration
                        ) {
                            paginationAnchor = captured
                            activeReq.awaitingInitialAnchor = false
                            activePaginationRequest = activeReq
                        }
                    } else {
                        activeReq.wasCanceled = true
                        activeReq.awaitingInitialAnchor = false
                        activePaginationRequest = activeReq
                        if pendingHeightRestore?.requestId == activeReq.id {
                            pendingHeightRestore = nil
                        }
                    }
                }
                reconcilePendingHeightRestore(
                    roomId: room.id,
                    frames: frames,
                    proxy: proxy,
                    allowFrameEvaluation: true
                )
                if var anchor = paginationAnchor,
                   anchor.roomId == room.id,
                   anchor.expectedRestoreGeneration == nil
                {
                    switch anchor.reference {
                    case .serverRow(let anchorMessageId, let capturedRowHeight):
                        if let currentMetrics = frames[anchorMessageId],
                           currentMetrics.prependGeneration == anchor.startPrependGeneration
                        {
                            if abs(currentMetrics.viewportHeight - anchor.capturedViewportHeight) > 0.5 {
                                // Viewport resized (e.g. window resize / keyboard toggle) before prepend:
                                // update baseline without canceling so post-resize position is preserved
                                // and subsequent user scrolls still detect > 12pt displacement.
                                anchor.capturedMinY = currentMetrics.minY
                                anchor.capturedViewportHeight = currentMetrics.viewportHeight
                                let updatedHeight = currentMetrics.height > 0 ? currentMetrics.height : capturedRowHeight
                                anchor.reference = .serverRow(
                                    messageId: anchorMessageId,
                                    capturedRowHeight: updatedHeight
                                )
                                paginationAnchor = anchor
                            } else if DeferredScrollAdjustmentGuard.shouldCancelServerAnchorForPrePrependDisplacement(
                                capturedMinY: anchor.capturedMinY,
                                currentMinY: currentMetrics.minY,
                                capturedViewportHeight: anchor.capturedViewportHeight,
                                currentViewportHeight: currentMetrics.viewportHeight
                            ) {
                                // Reader scrolled before the older page prepended: cancel restore.
                                paginationAnchor = nil
                                if let activeReq = activePaginationRequest, activeReq.roomId == room.id {
                                    activePaginationRequest?.wasCanceled = true
                                    activePaginationRequest?.awaitingInitialAnchor = false
                                    if pendingHeightRestore?.requestId == activeReq.id {
                                        pendingHeightRestore = nil
                                    }
                                }
                                viewportIntentGeneration &+= 1
                            } else if currentMetrics.height > 0 {
                                // Track live row height changes (e.g. reaction/edit growth while fetch is
                                // in flight) so restore-time anchor resolution stays 0.0pt accurate even
                                // if the prepend pushes the row off-screen.
                                anchor.reference = .serverRow(
                                    messageId: anchorMessageId,
                                    capturedRowHeight: currentMetrics.height
                                )
                                paginationAnchor = anchor
                            }
                        }
                    case .fallbackRows(var candidates):
                        var didUpdate = false
                        var updatedViewportHeight = anchor.capturedViewportHeight
                        for idx in candidates.indices {
                            if let currentMetrics = frames[candidates[idx].messageId],
                               currentMetrics.prependGeneration == anchor.startPrependGeneration
                            {
                                if abs(currentMetrics.viewportHeight - anchor.capturedViewportHeight) > 0.5 {
                                    candidates[idx].capturedMinY = currentMetrics.minY
                                    updatedViewportHeight = currentMetrics.viewportHeight
                                    didUpdate = true
                                }
                                if currentMetrics.height > 0 && abs(currentMetrics.height - candidates[idx].capturedRowHeight) > 0.5 {
                                    candidates[idx].capturedRowHeight = currentMetrics.height
                                    didUpdate = true
                                }
                            }
                        }
                        if didUpdate {
                            anchor.capturedViewportHeight = updatedViewportHeight
                            anchor.reference = .fallbackRows(candidates)
                            paginationAnchor = anchor
                        }
                    }
                }
                syncPaginationScrollObservation()
            }
            .onChange(of: store.timeline.map(\.id)) { _, _ in
                if pendingHeightRestore != nil {
                    reconcilePendingHeightRestore(
                        roomId: room.id,
                        frames: visibleRowFrames,
                        proxy: proxy,
                        allowFrameEvaluation: false
                    )
                    syncPaginationScrollObservation()
                }
            }
            .defaultScrollAnchor(.bottom)
            .id(room.id)
            .onChange(of: store.selectedRoomId) { _, _ in
                pendingDeleteTarget = nil
                activePaginationRequest = nil
                paginationAnchor = nil
                pendingHeightRestore = nil
                viewportIntentGeneration &+= 1
                visibleRowIds.removeAll()
                visibleRowFrames.removeAll()
                nativeScrollViewRef.isObservingPaginationScroll = false
                nativeScrollViewRef.scrollView = nil
            }
            .onChange(of: store.roomSelectionEpoch) { _, _ in
                pendingDeleteTarget = nil
                activePaginationRequest = nil
                paginationAnchor = nil
                pendingHeightRestore = nil
                nativeScrollViewRef.isObservingPaginationScroll = false
                viewportIntentGeneration &+= 1
            }
            .onChange(of: store.sessionEpoch) { _, _ in
                pendingDeleteTarget = nil
                activePaginationRequest = nil
                paginationAnchor = nil
                pendingHeightRestore = nil
                viewportIntentGeneration &+= 1
                visibleRowIds.removeAll()
                visibleRowFrames.removeAll()
                nativeScrollViewRef.isObservingPaginationScroll = false
                nativeScrollViewRef.scrollView = nil
            }
            .onChange(of: store.paginationRestoreGeneration) { _, newRestoreGen in
                defer { syncPaginationScrollObservation() }
                guard store.scrollToMessageId == nil else {
                    paginationAnchor = nil
                    pendingHeightRestore = nil
                    return
                }
                let currentTimelineIds = Set(store.timeline.map(\.id))
                guard let anchor = paginationAnchor,
                      anchor.roomId == room.id,
                      DeferredScrollAdjustmentGuard.shouldRestoreForGeneration(
                          anchorExpectedRestoreGeneration: anchor.expectedRestoreGeneration,
                          newRestoreGeneration: newRestoreGen,
                          qualifyingRowIds: anchor.expectedQualifyingRowIds,
                          currentTimelineIds: currentTimelineIds
                      )
                else {
                    pendingHeightRestore = nil
                    if paginationAnchor?.expectedRestoreGeneration != nil {
                        paginationAnchor = nil
                    }
                    return
                }
                // Consume `paginationAnchor` so `.onChange(of: paginationRestoreGeneration)` fires
                // at most one initial restore per request (never reused by another generation);
                // `pendingHeightRestore` handles any pre-settlement row/viewport size refinement
                // until settled or invalidated by user scroll/intent/new prepend.
                paginationAnchor = nil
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
                    pendingHeightRestore = nil
                    return
                }
                let resolvedAnchor: (id: String, desiredMinY: CGFloat, capturedRowHeight: CGFloat)
                switch anchor.reference {
                case .serverRow(let messageId, let capturedRowHeight):
                    guard currentTimelineIds.contains(messageId) else {
                        pendingHeightRestore = nil
                        return
                    }
                    resolvedAnchor = (messageId, anchor.capturedMinY, capturedRowHeight)
                case .fallbackRows(let candidates):
                    guard let match = DeferredScrollAdjustmentGuard.resolveFirstSurvivingFallbackCandidate(
                        candidates: candidates,
                        messageId: \.messageId,
                        in: store.timeline
                    ) else {
                        // All captured fallback rows disappeared/were canceled before restore:
                        // do not clamp a deleted row's offset to an unrelated boundary marker.
                        pendingHeightRestore = nil
                        return
                    }
                    resolvedAnchor = (
                        match.resolvedId,
                        match.candidate.capturedMinY,
                        match.candidate.capturedRowHeight
                    )
                }
                let measuredHeight = visibleRowFrames[resolvedAnchor.id]?.height
                let currentRowHeight = (measuredHeight ?? 0) > 0 ? measuredHeight! : resolvedAnchor.capturedRowHeight
                let target = DeferredScrollAdjustmentGuard.resolveScrollAnchorTarget(
                    rowId: resolvedAnchor.id,
                    rowMinY: resolvedAnchor.desiredMinY,
                    rowHeight: currentRowHeight,
                    viewportHeight: viewportHeight
                )
                if currentRowHeight > 0 {
                    let targetKind = DeferredScrollAdjustmentGuard.anchorTargetKind(
                        for: target.scrollTargetId,
                        rowId: resolvedAnchor.id
                    )
                    let isTopEdgeTarget = targetKind == .topEdge
                    pendingHeightRestore = PendingHeightRestore(
                        requestId: anchor.requestId,
                        roomId: room.id,
                        messageId: resolvedAnchor.id,
                        qualifyingRowIds: anchor.expectedQualifyingRowIds,
                        expectedRestoreGeneration: store.paginationRestoreGeneration,
                        anchorTargetKind: targetKind,
                        anchorUnitY: target.anchorUnitY,
                        lastScrollPrependGeneration: store.paginationPrependGeneration,
                        isTopEdgeTarget: isTopEdgeTarget,
                        desiredMinY: resolvedAnchor.desiredMinY,
                        expectedMinY: target.expectedMinY,
                        usedRowHeight: currentRowHeight,
                        usedViewportHeight: viewportHeight,
                        expectedSessionEpoch: store.sessionEpoch,
                        expectedViewportIntentGeneration: viewportIntentGeneration,
                        expectedUserScrollGeneration: nativeScrollViewRef.userScrollGeneration
                    )
                } else {
                    pendingHeightRestore = nil
                }
                nativeScrollViewRef.performProgrammaticScroll {
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        proxy.scrollTo(
                            target.scrollTargetId,
                            anchor: UnitPoint(x: 0.5, y: target.anchorUnitY)
                        )
                    }
                }
            }
            .onDisappear {
                pendingDeleteTarget = nil
                nativeScrollViewRef.isObservingPaginationScroll = false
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
                        pendingHeightRestore = nil
                        viewportIntentGeneration &+= 1
                        syncPaginationScrollObservation()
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
                    pendingHeightRestore = nil
                    viewportIntentGeneration &+= 1
                    syncPaginationScrollObservation()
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
    }

    private func syncPaginationScrollObservation() {
        nativeScrollViewRef.isObservingPaginationScroll =
            activePaginationRequest != nil || paginationAnchor != nil || pendingHeightRestore != nil
    }

    private func reconcilePendingHeightRestore(
        roomId: String,
        frames: [String: RowFrameMetrics],
        proxy: ScrollViewProxy,
        allowFrameEvaluation: Bool
    ) {
        guard var restore = pendingHeightRestore else { return }
        let activeMessageId = DeferredScrollAdjustmentGuard.resolveSurvivingAnchorMessageId(
            restore.messageId,
            in: store.timeline
        )
        let isValid = restore.roomId == roomId
            && store.selectedRoomId == roomId
            && store.sessionEpoch == restore.expectedSessionEpoch
            && store.scrollToMessageId == nil
            && DeferredScrollAdjustmentGuard.isPendingHeightRestoreValidForGenerations(
                expectedRestoreGeneration: restore.expectedRestoreGeneration,
                currentRestoreGeneration: store.paginationRestoreGeneration
            )
            && DeferredScrollAdjustmentGuard.shouldBeginPaginationRestore(
                startViewportIntentGeneration: restore.expectedViewportIntentGeneration,
                currentViewportIntentGeneration: viewportIntentGeneration,
                startUserScrollGeneration: restore.expectedUserScrollGeneration,
                currentUserScrollGeneration: nativeScrollViewRef.userScrollGeneration,
                isUserActivelyScrolling: nativeScrollViewRef.isUserActivelyScrolling
            )
            && activeMessageId != nil
            && store.timeline.contains(where: { restore.qualifyingRowIds.contains($0.id) })
        guard isValid, let activeMessageId else {
            pendingHeightRestore = nil
            nativeScrollViewRef.completeProgrammaticScroll()
            return
        }
        if DeferredScrollAdjustmentGuard.shouldReIssuePendingRestoreForConfirmationHandoff(
            previousMessageId: restore.messageId,
            activeMessageId: activeMessageId
        ) {
            // Local echo confirmed before layout settled: unconditionally retarget and re-issue
            // `proxy.scrollTo` against the confirmed server ID even if height is unchanged or the
            // confirmed row reordered outside the currently rendered window.
            let measured = frames[activeMessageId]
            let effectiveHeight = (measured?.height ?? 0) > 0 ? measured!.height : restore.usedRowHeight
            let effectiveViewportHeight = (measured?.viewportHeight ?? 0) > 2
                ? measured!.viewportHeight
                : restore.usedViewportHeight
            let reTarget = DeferredScrollAdjustmentGuard.resolveScrollAnchorTarget(
                rowId: activeMessageId,
                rowMinY: restore.desiredMinY,
                rowHeight: effectiveHeight,
                viewportHeight: effectiveViewportHeight
            )
            let reTargetKind = DeferredScrollAdjustmentGuard.anchorTargetKind(
                for: reTarget.scrollTargetId,
                rowId: activeMessageId
            )
            restore.messageId = activeMessageId
            restore.anchorTargetKind = reTargetKind
            restore.anchorUnitY = reTarget.anchorUnitY
            restore.lastScrollPrependGeneration = store.paginationPrependGeneration
            restore.isTopEdgeTarget = reTargetKind == .topEdge
            restore.expectedMinY = reTarget.expectedMinY
            restore.usedRowHeight = effectiveHeight
            restore.usedViewportHeight = effectiveViewportHeight
            pendingHeightRestore = restore
            nativeScrollViewRef.performProgrammaticScroll {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    proxy.scrollTo(
                        reTarget.scrollTargetId,
                        anchor: UnitPoint(x: 0.5, y: reTarget.anchorUnitY)
                    )
                }
            }
            return
        }
        guard allowFrameEvaluation else { return }
        let currentPrependGen = store.paginationPrependGeneration
        if let measured = frames[activeMessageId],
           DeferredScrollAdjustmentGuard.shouldEvaluatePendingRestoreFrame(
               allowFrameEvaluation: allowFrameEvaluation,
               measuredPrependGeneration: measured.prependGeneration,
               currentPrependGeneration: currentPrependGen
           ),
           measured.height > 0
        {
            let clamp = nativeScrollViewRef.scrollClampState
            let predictedMinY = DeferredScrollAdjustmentGuard.predictedPostScrollMinY(
                targetKind: restore.anchorTargetKind,
                anchorUnitY: restore.anchorUnitY,
                measuredRowHeight: measured.height,
                measuredViewportHeight: measured.viewportHeight
            )
            let landedNearTarget = DeferredScrollAdjustmentGuard.didAnchorLandNearPredictedScrollTarget(
                measuredMinY: measured.minY,
                predictedMinY: predictedMinY,
                isAtTopScrollClamp: clamp.isAtTop,
                isAtBottomScrollClamp: clamp.isAtBottom
            )
            if landedNearTarget {
                // Case A: `proxy.scrollTo` landed near the predicted post-scroll position (or clamp).
                // Clear programmatic-scroll suppression and lock the settled baseline.
                nativeScrollViewRef.completeProgrammaticScroll()
                if DeferredScrollAdjustmentGuard.shouldReResolveAnchorForHeightChange(
                    isTopEdgeTarget: restore.isTopEdgeTarget,
                    usedRowHeight: restore.usedRowHeight,
                    measuredRowHeight: measured.height,
                    usedViewportHeight: restore.usedViewportHeight,
                    currentViewportHeight: measured.viewportHeight
                ) {
                    let reTarget = DeferredScrollAdjustmentGuard.resolveScrollAnchorTarget(
                        rowId: activeMessageId,
                        rowMinY: restore.desiredMinY,
                        rowHeight: measured.height,
                        viewportHeight: measured.viewportHeight
                    )
                    let reTargetKind = DeferredScrollAdjustmentGuard.anchorTargetKind(
                        for: reTarget.scrollTargetId,
                        rowId: activeMessageId
                    )
                    restore.anchorTargetKind = reTargetKind
                    restore.anchorUnitY = reTarget.anchorUnitY
                    restore.lastScrollPrependGeneration = currentPrependGen
                    restore.isTopEdgeTarget = reTargetKind == .topEdge
                    restore.expectedMinY = reTarget.expectedMinY
                    restore.usedRowHeight = measured.height
                    restore.usedViewportHeight = measured.viewportHeight
                    pendingHeightRestore = restore
                    nativeScrollViewRef.performProgrammaticScroll {
                        var tx = Transaction()
                        tx.disablesAnimations = true
                        withTransaction(tx) {
                            proxy.scrollTo(
                                reTarget.scrollTargetId,
                                anchor: UnitPoint(x: 0.5, y: reTarget.anchorUnitY)
                            )
                        }
                    }
                } else if DeferredScrollAdjustmentGuard.hasHeightRestoreSettled(
                    measuredMinY: measured.minY,
                    expectedMinY: restore.expectedMinY,
                    isAtTopScrollClamp: clamp.isAtTop,
                    isAtBottomScrollClamp: clamp.isAtBottom
                ) {
                    // Restore has settled at the achievable offset (or hit scroll clamp)
                    // with matching dimensions: disarm so later scrolls/resizes are safe.
                    pendingHeightRestore = nil
                }
            } else if nativeScrollViewRef.didObserveOffsetChangeWhileAwaitingProgrammaticScroll,
                      currentPrependGen == restore.lastScrollPrependGeneration
            {
                // Case B: scrollView moved during the programmatic-scroll window, yet the anchor
                // is > 12pt away from its predicted target (and not clamped) -> reader/VoiceOver
                // scrolled away; disarm without issuing another `proxy.scrollTo`.
                nativeScrollViewRef.completeProgrammaticScroll()
                pendingHeightRestore = nil
            }
            // Case C: `didObserveOffsetChangeWhileAwaitingProgrammaticScroll == false` and anchor
            // hasn't moved to `predictedMinY` yet -> pre-`scrollTo` frame; wait for post-`scrollTo`.
        } else if nativeScrollViewRef.didObserveOffsetChangeWhileAwaitingProgrammaticScroll,
                  currentPrependGen == restore.lastScrollPrependGeneration,
                  frames.values.contains(where: { $0.prependGeneration == currentPrependGen })
        {
            // Case B (off-screen): scrollView moved and fresh frames arrived, yet `activeMessageId`
            // is no longer visible -> reader/VoiceOver scrolled away; disarm cleanly.
            nativeScrollViewRef.completeProgrammaticScroll()
            pendingHeightRestore = nil
        }
    }

    private func captureVisiblePaginationAnchor(
        roomId: String,
        viewportHeight: CGFloat,
        requestId: UUID? = nil,
        maxPrependGeneration: UInt64? = nil,
        startViewportIntentGeneration: UInt64? = nil,
        startUserScrollGeneration: UInt64? = nil
    ) -> PaginationAnchor? {
        // Only select rows that have a real measured frame intersecting the viewport (`height > 0`,
        // never off-screen rows retained by `LazyVStack`). Prefer a visible `.sent` row whose top
        // edge is inside `[1, viewportHeight)` (its 1pt top-edge anchor is invariant to row height growth).
        let isEligibleMeasuredFrame: (RowFrameMetrics) -> Bool = { metrics in
            guard metrics.height > 0 else { return false }
            if let maxGen = maxPrependGeneration, metrics.prependGeneration > maxGen {
                return false
            }
            return true
        }
        let hasTopEdgeInViewport: (FfiTimelineItem) -> Bool = { item in
            guard visibleRowIds.contains(item.id),
                  let metrics = visibleRowFrames[item.id],
                  isEligibleMeasuredFrame(metrics)
            else { return false }
            return metrics.minY >= 1 && metrics.minY < viewportHeight
        }
        let hasMeasuredFrame: (FfiTimelineItem) -> Bool = { item in
            guard visibleRowIds.contains(item.id),
                  let metrics = visibleRowFrames[item.id],
                  isEligibleMeasuredFrame(metrics)
            else { return false }
            return DeferredScrollAdjustmentGuard.isFrameIntersectingViewport(
                minY: metrics.minY,
                height: metrics.height,
                viewportHeight: viewportHeight
            )
        }
        // Prefer a server-confirmed `.sent` row with an observed server timestamp (immutable ID
        // and ordering across confirmation).
        if let candidateRow = store.timeline.first(where: { DeferredScrollAdjustmentGuard.isEligiblePaginationAnchor($0) && hasTopEdgeInViewport($0) })
            ?? store.timeline.first(where: { DeferredScrollAdjustmentGuard.isEligiblePaginationAnchor($0) && hasMeasuredFrame($0) }),
           let metrics = visibleRowFrames[candidateRow.id],
           isEligibleMeasuredFrame(metrics)
        {
            return PaginationAnchor(
                requestId: requestId,
                roomId: roomId,
                reference: .serverRow(messageId: candidateRow.id, capturedRowHeight: metrics.height),
                startPrependGeneration: maxPrependGeneration ?? store.paginationPrependGeneration,
                capturedMinY: metrics.minY,
                capturedViewportHeight: metrics.viewportHeight,
                startViewportIntentGeneration: startViewportIntentGeneration ?? viewportIntentGeneration,
                startUserScrollGeneration: startUserScrollGeneration ?? nativeScrollViewRef.userScrollGeneration
            )
        }
        // Fallback when zero server-observed `.sent` rows are visible (e.g. only pending/failed/
        // client-clock rows are in view): capture ALL visible measured rows ordered by
        // `hasTopEdgeInViewport` first, then remaining measured rows, so if the primary row is
        // canceled before restore we fall back to the next surviving visible row at its exact minY.
        let topEdgeRows = store.timeline.filter { hasTopEdgeInViewport($0) }
        let topEdgeIds = Set(topEdgeRows.map(\.id))
        let remainingMeasuredRows = store.timeline.filter { !topEdgeIds.contains($0.id) && hasMeasuredFrame($0) }
        let orderedFallbackRows = topEdgeRows + remainingMeasuredRows
        var candidates: [FallbackAnchorCandidate] = []
        var fallbackViewportHeight = viewportHeight
        for item in orderedFallbackRows {
            if let metrics = visibleRowFrames[item.id], isEligibleMeasuredFrame(metrics) {
                if candidates.isEmpty {
                    fallbackViewportHeight = metrics.viewportHeight
                }
                candidates.append(FallbackAnchorCandidate(
                    messageId: item.id,
                    capturedMinY: metrics.minY,
                    capturedRowHeight: metrics.height
                ))
            }
        }
        guard let firstCandidate = candidates.first else { return nil }
        return PaginationAnchor(
            requestId: requestId,
            roomId: roomId,
            reference: .fallbackRows(candidates),
            startPrependGeneration: maxPrependGeneration ?? store.paginationPrependGeneration,
            capturedMinY: firstCandidate.capturedMinY,
            capturedViewportHeight: fallbackViewportHeight,
            startViewportIntentGeneration: startViewportIntentGeneration ?? viewportIntentGeneration,
            startUserScrollGeneration: startUserScrollGeneration ?? nativeScrollViewRef.userScrollGeneration
        )
    }

    private func triggerOlderHistoryPagination(roomId: String, viewportHeight: CGFloat) {
        guard store.selectedRoomId == roomId,
              store.historyNextBatch != nil,
              !store.isLoadingHistory,
              activePaginationRequest == nil
        else { return }
        let requestId = UUID()
        let startGen = store.paginationPrependGeneration
        let startIntentGen = viewportIntentGeneration
        let startScrollGen = nativeScrollViewRef.userScrollGeneration
        pendingHeightRestore = nil
        nativeScrollViewRef.isObservingPaginationScroll = true
        let initialAnchor = captureVisiblePaginationAnchor(
            roomId: roomId,
            viewportHeight: viewportHeight,
            requestId: requestId,
            maxPrependGeneration: startGen,
            startViewportIntentGeneration: startIntentGen,
            startUserScrollGeneration: startScrollGen
        )
        paginationAnchor = initialAnchor
        activePaginationRequest = ActivePaginationRequest(
            id: requestId,
            roomId: roomId,
            startPrependGeneration: startGen,
            awaitingInitialAnchor: initialAnchor == nil,
            startViewportIntentGeneration: startIntentGen,
            startUserScrollGeneration: startScrollGen
        )
        Task {
            defer {
                if activePaginationRequest?.id == requestId {
                    activePaginationRequest = nil
                }
                syncPaginationScrollObservation()
            }
            let restoreToken = await store.hydrateRoomHistory(
                roomId: roomId,
                paginateOlder: true
            )
            if let req = activePaginationRequest, req.id == requestId {
                let stillAllowed = !req.wasCanceled
                    && DeferredScrollAdjustmentGuard.shouldBeginPaginationRestore(
                        startViewportIntentGeneration: req.startViewportIntentGeneration,
                        currentViewportIntentGeneration: viewportIntentGeneration,
                        startUserScrollGeneration: req.startUserScrollGeneration,
                        currentUserScrollGeneration: nativeScrollViewRef.userScrollGeneration,
                        isUserActivelyScrolling: nativeScrollViewRef.isUserActivelyScrolling
                    )
                if !stillAllowed || restoreToken == nil {
                    if paginationAnchor?.requestId == requestId {
                        paginationAnchor = nil
                    }
                    if pendingHeightRestore?.requestId == requestId {
                        pendingHeightRestore = nil
                    }
                } else if let restoreToken {
                    if paginationAnchor == nil && req.awaitingInitialAnchor {
                        paginationAnchor = captureVisiblePaginationAnchor(
                            roomId: roomId,
                            viewportHeight: viewportHeight,
                            requestId: requestId,
                            maxPrependGeneration: req.startPrependGeneration,
                            startViewportIntentGeneration: req.startViewportIntentGeneration,
                            startUserScrollGeneration: req.startUserScrollGeneration
                        )
                    }
                    if paginationAnchor?.requestId == requestId {
                        paginationAnchor?.expectedRestoreGeneration = restoreToken.generation
                        paginationAnchor?.expectedQualifyingRowIds = restoreToken.qualifyingRowIds
                    }
                }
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
        pendingHeightRestore = nil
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

public enum TimelineScrollAnchorTargetKind: Equatable, Sendable {
    case topEdge
    case bottomEdge
    case directRow
}

/// Single-call SwiftUI `ScrollViewProxy.scrollTo` target resolved by the 1pt Edge-Anchor Theorem.
/// Always produces `anchorUnitY ∈ [0, 1]` and restores exact pixel `rowMinY` for every row height
/// (short, tall, viewport-height, or giant) and every scroll offset (including partially clipped
/// viewport-height rows) without native scroll-view offset manipulation.
public struct TimelineScrollAnchorTarget: Equatable, Sendable {
    public let scrollTargetId: String
    public let anchorUnitY: CGFloat
    public let expectedMinY: CGFloat

    public init(scrollTargetId: String, anchorUnitY: CGFloat, expectedMinY: CGFloat) {
        self.scrollTargetId = scrollTargetId
        self.anchorUnitY = anchorUnitY
        self.expectedMinY = expectedMinY
    }
}

/// Guards older-history pagination scroll restoration and computes exact `ScrollViewProxy.scrollTo`
/// anchor targets using the 1pt Edge-Anchor Theorem.
public enum DeferredScrollAdjustmentGuard {
    public static func rowTopAnchorId(_ rowId: String) -> String {
        "__alkemio_row_top__\(rowId)"
    }

    public static func rowBottomAnchorId(_ rowId: String) -> String {
        "__alkemio_row_bottom__\(rowId)"
    }

    /// Resolves a single-call `proxy.scrollTo(target.scrollTargetId, anchor: UnitPoint(x: 0.5, y: target.anchorUnitY))`
    /// target with `anchorUnitY ∈ [0, 1]` that restores `rowMinY` to 0.0pt error whenever either
    /// row edge is inside the viewport or `abs(viewportHeight - rowHeight) > 0.5`, and reports
    /// the achievable `expectedMinY` so clamped restores can still settle and disarm cleanly.
    public static func resolveScrollAnchorTarget(
        rowId: String,
        rowMinY: CGFloat,
        rowHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> TimelineScrollAnchorTarget {
        guard rowHeight > 0 && viewportHeight > 2 else {
            return TimelineScrollAnchorTarget(scrollTargetId: rowId, anchorUnitY: 0, expectedMinY: 0)
        }
        let span = viewportHeight - 1
        let rowMaxY = rowMinY + rowHeight
        // Case 1: Top edge inside [1, V] -> target the 1pt top edge anchor at [rowMinY - 1, rowMinY].
        if rowMinY >= 1 && rowMinY <= viewportHeight {
            let unitY = (rowMinY - 1) / span
            return TimelineScrollAnchorTarget(
                scrollTargetId: rowTopAnchorId(rowId),
                anchorUnitY: unitY,
                expectedMinY: unitY * span + 1
            )
        }
        // Case 2: Bottom edge inside [0, V - 1] -> target the 1pt bottom edge anchor at [rowMaxY, rowMaxY + 1].
        if rowMaxY >= 0 && rowMaxY <= viewportHeight - 1 {
            let unitY = rowMaxY / span
            return TimelineScrollAnchorTarget(
                scrollTargetId: rowBottomAnchorId(rowId),
                anchorUnitY: unitY,
                expectedMinY: unitY * span - rowHeight
            )
        }
        // Case 3a: Neither edge is inside the viewport (row spans viewport) and H != V ->
        // direct row anchor has `u = clamp(rowMinY / (V - H), 0, 1)` with achievable `u * (V - H)`.
        let denominator = viewportHeight - rowHeight
        if abs(denominator) > 0.5 {
            let clamped = min(max(rowMinY / denominator, 0), 1)
            return TimelineScrollAnchorTarget(
                scrollTargetId: rowId,
                anchorUnitY: clamped,
                expectedMinY: clamped * denominator
            )
        }
        // Case 3b: Row fills the entire viewport (`|V - H| <= 0.5` and `rowMinY ∈ (-1.5, 1.0)`).
        return TimelineScrollAnchorTarget(scrollTargetId: rowId, anchorUnitY: 0, expectedMinY: 0)
    }

    /// Returns `true` iff a row's measured frame actually intersects the visible viewport
    /// `(0, viewportHeight)` (rejecting off-screen rows retained above or below by `LazyVStack`).
    public static func isFrameIntersectingViewport(
        minY: CGFloat,
        height: CGFloat,
        viewportHeight: CGFloat
    ) -> Bool {
        height > 0 && viewportHeight > 0 && (minY + height) > 0 && minY < viewportHeight
    }

    public static func anchorTargetKind(
        for scrollTargetId: String,
        rowId: String
    ) -> TimelineScrollAnchorTargetKind {
        if scrollTargetId == rowTopAnchorId(rowId) {
            return .topEdge
        }
        if scrollTargetId == rowBottomAnchorId(rowId) {
            return .bottomEdge
        }
        return .directRow
    }

    /// Predicts the post-`scrollTo` `minY` of the anchor row given its actual post-layout
    /// `measuredRowHeight` and `measuredViewportHeight` (e.g. for a bottom-edge anchor whose row
    /// shrunk `620 -> 590pt`, predicts `-34.0pt` matching SwiftUI's actual landing position).
    public static func predictedPostScrollMinY(
        targetKind: TimelineScrollAnchorTargetKind,
        anchorUnitY: CGFloat,
        measuredRowHeight: CGFloat,
        measuredViewportHeight: CGFloat
    ) -> CGFloat {
        let span = max(1, measuredViewportHeight - 1)
        switch targetKind {
        case .topEdge:
            return anchorUnitY * span + 1
        case .bottomEdge:
            return anchorUnitY * span - measuredRowHeight
        case .directRow:
            return anchorUnitY * (measuredViewportHeight - measuredRowHeight)
        }
    }

    /// Returns `true` iff the anchor row landed within `tolerance` of `predictedMinY` (or hit the
    /// native scroll clamp in the direction of `predictedMinY`).
    public static func didAnchorLandNearPredictedScrollTarget(
        measuredMinY: CGFloat,
        predictedMinY: CGFloat,
        isAtTopScrollClamp: Bool = false,
        isAtBottomScrollClamp: Bool = false,
        tolerance: CGFloat = 12.0
    ) -> Bool {
        if abs(measuredMinY - predictedMinY) <= tolerance {
            return true
        }
        if measuredMinY > predictedMinY + tolerance && isAtBottomScrollClamp {
            return true
        }
        if measuredMinY < predictedMinY - tolerance && isAtTopScrollClamp {
            return true
        }
        return false
    }

    /// Returns `true` iff `reconcilePendingHeightRestore` may evaluate a measured row frame for
    /// height refinement or settlement: requires `allowFrameEvaluation == true` (never from cached
    /// `visibleRowFrames` inside `.onChange(of: timeline)`) AND exact match to
    /// `currentPrependGeneration` so a stale frame from before a sync-first bump cannot settle it.
    public static func shouldEvaluatePendingRestoreFrame(
        allowFrameEvaluation: Bool,
        measuredPrependGeneration: UInt64,
        currentPrependGeneration: UInt64
    ) -> Bool {
        allowFrameEvaluation && measuredPrependGeneration == currentPrependGeneration
    }

    /// Returns `true` iff `PendingHeightRestore` remains valid for the current pagination restore
    /// generation. Keyed on `paginationRestoreGeneration` (NOT `paginationPrependGeneration`) so a
    /// sync-first confirmation advancing `paginationPrependGeneration` does not discard the
    /// restore before outbox completion links `localEchoId`, while a newer pagination prepend still
    /// invalidates it.
    public static func isPendingHeightRestoreValidForGenerations(
        expectedRestoreGeneration: UInt64,
        currentRestoreGeneration: UInt64
    ) -> Bool {
        expectedRestoreGeneration == currentRestoreGeneration
    }

    /// Returns `true` iff `PendingHeightRestore` observed a local-echo confirmation handoff to a
    /// new confirmed server ID and must immediately re-issue `proxy.scrollTo` against
    /// `activeMessageId` (even when row height is unchanged or the row moved off-screen).
    public static func shouldReIssuePendingRestoreForConfirmationHandoff(
        previousMessageId: String,
        activeMessageId: String
    ) -> Bool {
        previousMessageId != activeMessageId
    }

    /// Returns `true` iff `item` is eligible as a pagination scroll anchor. Strictly requires
    /// server-confirmed `.sent` rows with an observed server timestamp whose ID and ordering are
    /// immutable across confirmation.
    public static func isEligiblePaginationAnchor(_ item: FfiTimelineItem) -> Bool {
        item.sendState == .sent && item.serverTsObserved
    }

    /// Returns `true` iff a `.serverRow` pagination anchor moving before the prepend should cancel
    /// restore. Requires unchanged viewport height (`<= 0.5pt`) so a window/keyboard resize clamp
    /// does not discard the anchor without reader input.
    public static func shouldCancelServerAnchorForPrePrependDisplacement(
        capturedMinY: CGFloat,
        currentMinY: CGFloat,
        capturedViewportHeight: CGFloat,
        currentViewportHeight: CGFloat
    ) -> Bool {
        abs(currentViewportHeight - capturedViewportHeight) <= 0.5
            && abs(currentMinY - capturedMinY) > 12
    }

    /// Picks the first surviving candidate in `candidates` (resolving confirmed local echoes via
    /// `localEchoId`), returning `nil` when every captured fallback candidate was deleted/canceled.
    public static func resolveFirstSurvivingFallbackCandidate<Candidate>(
        candidates: [Candidate],
        messageId: (Candidate) -> String,
        in timeline: [FfiTimelineItem]
    ) -> (candidate: Candidate, resolvedId: String)? {
        for candidate in candidates {
            if let resolvedId = resolveSurvivingAnchorMessageId(messageId(candidate), in: timeline) {
                return (candidate, resolvedId)
            }
        }
        return nil
    }

    /// Resolves a fallback anchor ID against `timeline`: returns `anchorMessageId` if still
    /// present, or the confirmed row's `id` if the fallback row was a local echo that confirmed
    /// (`item.localEchoId == anchorMessageId`).
    public static func resolveSurvivingAnchorMessageId(
        _ anchorMessageId: String,
        in timeline: [FfiTimelineItem]
    ) -> String? {
        if timeline.contains(where: { $0.id == anchorMessageId }) {
            return anchorMessageId
        }
        return timeline.first(where: { $0.localEchoId == anchorMessageId })?.id
    }

    /// Returns `true` iff an observed native scroll-offset change during in-flight pagination
    /// should be counted as a user/accessibility scroll (both content height and viewport height
    /// unchanged while offset moved by > 1pt; an event-first prepend changes content height and a
    /// window/keyboard resize changes viewport height, so neither false-cancels).
    public static func shouldCountObservedOffsetChangeAsUserScroll(
        isObservingPaginationScroll: Bool,
        previousOffsetY: CGFloat?,
        currentOffsetY: CGFloat,
        previousContentHeight: CGFloat?,
        currentContentHeight: CGFloat,
        previousViewportHeight: CGFloat?,
        currentViewportHeight: CGFloat
    ) -> Bool {
        guard isObservingPaginationScroll,
              let prevY = previousOffsetY,
              let prevH = previousContentHeight,
              let prevVH = previousViewportHeight
        else { return false }
        return abs(currentContentHeight - prevH) <= 0.5
            && abs(currentViewportHeight - prevVH) <= 0.5
            && abs(currentOffsetY - prevY) > 1.0
    }

    /// Returns `true` iff an anchor target should be re-resolved with a pure `proxy.scrollTo`
    /// after the post-prepend layout pass reports a changed row or viewport height. Top-edge
    /// anchors are invariant to row height growth and only re-resolve on viewport height changes.
    public static func shouldReResolveAnchorForHeightChange(
        isTopEdgeTarget: Bool,
        usedRowHeight: CGFloat,
        measuredRowHeight: CGFloat,
        usedViewportHeight: CGFloat,
        currentViewportHeight: CGFloat
    ) -> Bool {
        guard usedRowHeight > 0,
              measuredRowHeight > 0,
              usedViewportHeight > 2,
              currentViewportHeight > 2
        else { return false }
        if abs(currentViewportHeight - usedViewportHeight) > 0.5 {
            return true
        }
        return !isTopEdgeTarget && abs(measuredRowHeight - usedRowHeight) > 0.5
    }

    /// Returns `true` iff a post-prepend restore has settled at its achievable `expectedMinY`
    /// (or reached the native scroll view's top/bottom clamp in the direction of `expectedMinY`)
    /// so `pendingHeightRestore` can disarm and never override later user scrolling or resizes.
    public static func hasHeightRestoreSettled(
        measuredMinY: CGFloat,
        expectedMinY: CGFloat,
        isAtTopScrollClamp: Bool = false,
        isAtBottomScrollClamp: Bool = false
    ) -> Bool {
        if abs(measuredMinY - expectedMinY) <= 4.0 {
            return true
        }
        if measuredMinY > expectedMinY + 4.0 && isAtBottomScrollClamp {
            return true
        }
        if measuredMinY < expectedMinY - 4.0 && isAtTopScrollClamp {
            return true
        }
        return false
    }

    /// Returns `true` iff `.onChange(of: store.paginationRestoreGeneration)` should fire the
    /// initial scroll restore for `newRestoreGeneration`: matches strictly the request's exact
    /// stamped `expectedRestoreGeneration` AND verifies at least one qualifying persisted page row
    /// still survives in `currentTimelineIds`. Pre-settlement row/viewport size refinement is
    /// handled separately by `PendingHeightRestore`.
    public static func shouldRestoreForGeneration(
        anchorExpectedRestoreGeneration: UInt64?,
        newRestoreGeneration: UInt64,
        qualifyingRowIds: Set<String>,
        currentTimelineIds: Set<String>
    ) -> Bool {
        anchorExpectedRestoreGeneration == newRestoreGeneration
            && !qualifyingRowIds.isEmpty
            && !qualifyingRowIds.isDisjoint(with: currentTimelineIds)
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
}

/// Pure, platform-shared state machine that classifies native scroll-offset callbacks during
/// pagination observation. Keeps pre-pass `(contentHeight, viewportHeight)` intact across
/// multi-callback layout passes (e.g. prepend `100 -> 220 -> 240 pt` or resize clamp) until the
/// post-commit runloop sync adopts the settled dimensions, and holds programmatic `proxy.scrollTo`
/// suppression strictly until `completeProgrammaticScroll(...)` confirms landing (never cleared
/// prematurely by a run-loop phase callback).
public struct PaginationScrollOffsetTracker: Equatable, Sendable {
    public private(set) var isObserving: Bool = false
    public private(set) var isAwaitingProgrammaticScroll: Bool = false
    public private(set) var didObserveOffsetChangeWhileAwaitingProgrammaticScroll: Bool = false
    public private(set) var settledOffsetY: CGFloat?
    public private(set) var lastObservedOffsetY: CGFloat?
    public private(set) var lastObservedContentHeight: CGFloat?
    public private(set) var lastObservedViewportHeight: CGFloat?

    public init() {}

    public mutating func setObserving(
        _ observing: Bool,
        offsetY: CGFloat?,
        contentHeight: CGFloat?,
        viewportHeight: CGFloat?
    ) {
        isObserving = observing
        if observing {
            settledOffsetY = offsetY
            lastObservedOffsetY = offsetY
            lastObservedContentHeight = contentHeight
            lastObservedViewportHeight = viewportHeight
        } else {
            isAwaitingProgrammaticScroll = false
            didObserveOffsetChangeWhileAwaitingProgrammaticScroll = false
            settledOffsetY = nil
            lastObservedOffsetY = nil
            lastObservedContentHeight = nil
            lastObservedViewportHeight = nil
        }
    }

    public mutating func beginProgrammaticScroll() {
        isAwaitingProgrammaticScroll = true
        didObserveOffsetChangeWhileAwaitingProgrammaticScroll = false
    }

    public mutating func completeProgrammaticScroll(
        offsetY: CGFloat?,
        contentHeight: CGFloat?,
        viewportHeight: CGFloat?
    ) {
        isAwaitingProgrammaticScroll = false
        didObserveOffsetChangeWhileAwaitingProgrammaticScroll = false
        guard isObserving else { return }
        settledOffsetY = offsetY
        lastObservedOffsetY = offsetY
        lastObservedContentHeight = contentHeight
        lastObservedViewportHeight = viewportHeight
    }

    public mutating func syncLayoutDimensions(
        offsetY: CGFloat?,
        contentHeight: CGFloat?,
        viewportHeight: CGFloat?
    ) {
        guard isObserving, !isAwaitingProgrammaticScroll else { return }
        if let offsetY {
            settledOffsetY = offsetY
            lastObservedOffsetY = offsetY
        }
        lastObservedContentHeight = contentHeight
        lastObservedViewportHeight = viewportHeight
    }

    public mutating func recordObservedOffsetChange(
        offsetY: CGFloat,
        contentHeight: CGFloat,
        viewportHeight: CGFloat
    ) -> (isUserScroll: Bool, needsLayoutDimensionSync: Bool) {
        guard isObserving else {
            return (false, false)
        }
        if isAwaitingProgrammaticScroll {
            if let prevY = lastObservedOffsetY, abs(offsetY - prevY) > 1.0 {
                didObserveOffsetChangeWhileAwaitingProgrammaticScroll = true
            }
            lastObservedOffsetY = offsetY
            return (false, false)
        }
        guard let prevY = lastObservedOffsetY,
              let prevH = lastObservedContentHeight,
              let prevVH = lastObservedViewportHeight
        else {
            settledOffsetY = offsetY
            lastObservedOffsetY = offsetY
            lastObservedContentHeight = contentHeight
            lastObservedViewportHeight = viewportHeight
            return (false, false)
        }
        if abs(contentHeight - prevH) > 0.5 || abs(viewportHeight - prevVH) > 0.5 {
            // Do NOT overwrite `settledOffsetY`, `lastObservedContentHeight`, or
            // `lastObservedViewportHeight` synchronously: subsequent layout-driven offset
            // callbacks in the same pass must still see pre-pass dimensions until post-commit
            // `syncLayoutDimensions` runs.
            lastObservedOffsetY = offsetY
            return (false, true)
        }
        lastObservedOffsetY = offsetY
        return (abs(offsetY - prevY) > 1.0, false)
    }
}

/// Weakly holds the native backing scroll view (`NSScrollView` on macOS, `UIScrollView` on iOS)
/// and tracks real user live-scroll, wheel, and VoiceOver/accessibility scroll events so
/// older-history pagination cancels its `proxy.scrollTo` restore immediately if the reader scrolls
/// while a history fetch or restore is pending.
@MainActor
private final class TimelineNativeScrollViewRef {
    var userScrollGeneration: UInt64 = 0
    private var offsetTracker = PaginationScrollOffsetTracker()
    private var postCommitObserver: CFRunLoopObserver?
    private var needsLayoutDimensionSync: Bool = false

    var isObservingPaginationScroll: Bool {
        get { offsetTracker.isObserving }
        set {
            guard offsetTracker.isObserving != newValue else { return }
            if !newValue {
                needsLayoutDimensionSync = false
            }
            let metrics = currentScrollMetrics()
            offsetTracker.setObserving(
                newValue,
                offsetY: metrics?.offsetY,
                contentHeight: metrics?.contentHeight,
                viewportHeight: metrics?.viewportHeight
            )
        }
    }

    var didObserveOffsetChangeWhileAwaitingProgrammaticScroll: Bool {
        offsetTracker.didObserveOffsetChangeWhileAwaitingProgrammaticScroll
    }

    /// Brackets our own pagination `proxy.scrollTo` calls so only the observed-offset heuristic
    /// ignores our own programmatic scroll (wheel/trackpad/pan/keyboard/accessibility events are
    /// never suppressed). Suppression stays active until `completeProgrammaticScroll()` confirms
    /// landing in `reconcilePendingHeightRestore` (never cleared prematurely by a run-loop phase).
    func performProgrammaticScroll(_ body: () -> Void) {
        offsetTracker.beginProgrammaticScroll()
        body()
    }

    func completeProgrammaticScroll() {
        needsLayoutDimensionSync = false
        let metrics = currentScrollMetrics()
        offsetTracker.completeProgrammaticScroll(
            offsetY: metrics?.offsetY,
            contentHeight: metrics?.contentHeight,
            viewportHeight: metrics?.viewportHeight
        )
    }

    private func installPostCommitObserver() {
        invalidatePostCommitObserver()
        let activities = CFRunLoopActivity.beforeTimers.rawValue
            | CFRunLoopActivity.beforeSources.rawValue
            | CFRunLoopActivity.beforeWaiting.rawValue
            | CFRunLoopActivity.afterWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault,
            activities,
            true,
            CFIndex.max
        ) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.needsLayoutDimensionSync else { return }
                self.needsLayoutDimensionSync = false
                guard self.offsetTracker.isObserving, !self.offsetTracker.isAwaitingProgrammaticScroll else {
                    return
                }
                let metrics = self.currentScrollMetrics()
                self.offsetTracker.syncLayoutDimensions(
                    offsetY: metrics?.offsetY,
                    contentHeight: metrics?.contentHeight,
                    viewportHeight: metrics?.viewportHeight
                )
            }
        }
        if let observer {
            postCommitObserver = observer
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    private func invalidatePostCommitObserver() {
        if let observer = postCommitObserver {
            CFRunLoopObserverInvalidate(observer)
            postCommitObserver = nil
        }
    }

    /// Marks layout dimensions dirty so the pre-registered persistent `CFRunLoopObserver` flushes
    /// settled `(offsetY, contentHeight, viewportHeight)` at the end of the current commit pass
    /// (keeping pre-pass dimensions intact across multi-callback prepend/resize passes while
    /// syncing offset-neutral live appends before the next VoiceOver/accessibility scroll arrives).
    private func scheduleLayoutDimensionSync() {
        guard offsetTracker.isObserving else { return }
        needsLayoutDimensionSync = true
    }

    private func handleObservedOffsetChange() {
        guard let metrics = currentScrollMetrics() else { return }
        let result = offsetTracker.recordObservedOffsetChange(
            offsetY: metrics.offsetY,
            contentHeight: metrics.contentHeight,
            viewportHeight: metrics.viewportHeight
        )
        if result.isUserScroll {
            userScrollGeneration &+= 1
        }
        if result.needsLayoutDimensionSync {
            scheduleLayoutDimensionSync()
        }
    }

    #if os(macOS)
    private var liveScrollObservers: [NSObjectProtocol] = []
    private var wheelEventMonitor: Any?
    private var isLiveScrolling: Bool = false

    private func currentScrollMetrics() -> (offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat)? {
        guard let sv = scrollView, let docView = sv.documentView else { return nil }
        return (
            offsetY: sv.contentView.bounds.origin.y,
            contentHeight: docView.bounds.height,
            viewportHeight: sv.contentView.bounds.height
        )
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
            needsLayoutDimensionSync = false
            invalidatePostCommitObserver()
            let wasObserving = offsetTracker.isObserving
            let metrics = currentScrollMetrics()
            offsetTracker.setObserving(
                wasObserving,
                offsetY: metrics?.offsetY,
                contentHeight: metrics?.contentHeight,
                viewportHeight: metrics?.viewportHeight
            )
            guard let sv = scrollView else { return }
            installPostCommitObserver()
            sv.contentView.postsBoundsChangedNotifications = true
            sv.contentView.postsFrameChangedNotifications = true
            sv.documentView?.postsFrameChangedNotifications = true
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
            let boundsToken = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: sv.contentView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleObservedOffsetChange()
                }
            }
            let clipFrameToken = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: sv.contentView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleLayoutDimensionSync()
                }
            }
            var observers: [NSObjectProtocol] = [startToken, scrollToken, endToken, boundsToken, clipFrameToken]
            if let docView = sv.documentView {
                let docFrameToken = NotificationCenter.default.addObserver(
                    forName: NSView.frameDidChangeNotification,
                    object: docView,
                    queue: nil
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.scheduleLayoutDimensionSync()
                    }
                }
                observers.append(docFrameToken)
            }
            liveScrollObservers = observers
            // Install a local event monitor for genuinely NEW `.scrollWheel` events, keyboard
            // scroll-navigation `.keyDown` events, and vertical-scrollbar clicks/drags targeting
            // this scroll view so real user input NEVER gets suppressed by layout/programmatic flags.
            wheelEventMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .keyDown, .leftMouseDown, .leftMouseDragged]
            ) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self, let sv = self.scrollView, event.window === sv.window else { return }
                    if event.type == .scrollWheel {
                        let localPoint = sv.convert(event.locationInWindow, from: nil)
                        if sv.bounds.contains(localPoint) {
                            self.userScrollGeneration &+= 1
                        }
                    } else if event.type == .leftMouseDown || event.type == .leftMouseDragged {
                        if let scroller = sv.verticalScroller, !scroller.isHidden {
                            let scrollerPoint = scroller.convert(event.locationInWindow, from: nil)
                            if scroller.bounds.contains(scrollerPoint) {
                                self.userScrollGeneration &+= 1
                            }
                        }
                    } else if event.type == .keyDown,
                              let responder = sv.window?.firstResponder as? NSView,
                              responder.isDescendant(of: sv),
                              !(responder is NSTextView),
                              [49, 115, 116, 119, 121, 125, 126].contains(event.keyCode)
                    {
                        self.userScrollGeneration &+= 1
                    }
                }
                return event
            }
        }
    }

    var isUserActivelyScrolling: Bool { isLiveScrolling }

    var scrollClampState: (isAtTop: Bool, isAtBottom: Bool) {
        guard let sv = scrollView, let docView = sv.documentView else {
            return (false, false)
        }
        let clipBounds = sv.contentView.bounds
        let maxOffset = max(0, docView.bounds.height - clipBounds.height)
        let y = clipBounds.origin.y
        if docView.isFlipped {
            return (isAtTop: y <= 1.0, isAtBottom: y >= maxOffset - 1.0)
        } else {
            return (isAtTop: y >= maxOffset - 1.0, isAtBottom: y <= 1.0)
        }
    }

    deinit {
        if let observer = postCommitObserver {
            CFRunLoopObserverInvalidate(observer)
        }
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

        @MainActor @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            if recognizer.state == .began || recognizer.state == .changed {
                owner?.userScrollGeneration &+= 1
            }
        }
    }

    private lazy var panObserver: PanGestureObserver = {
        let obs = PanGestureObserver()
        obs.owner = self
        return obs
    }()

    private var contentOffsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?
    private var accessibilityFocusObserver: NSObjectProtocol?

    private func currentScrollMetrics() -> (offsetY: CGFloat, contentHeight: CGFloat, viewportHeight: CGFloat)? {
        guard let sv = scrollView else { return nil }
        return (
            offsetY: sv.contentOffset.y,
            contentHeight: sv.contentSize.height,
            viewportHeight: sv.bounds.height
        )
    }

    private static func isAccessibilityElement(_ element: Any, inside scrollView: UIScrollView) -> Bool {
        if let view = element as? UIView {
            return view.isDescendant(of: scrollView)
        }
        if let accElement = element as? UIAccessibilityElement {
            var container = accElement.accessibilityContainer
            while let current = container {
                if let view = current as? UIView {
                    return view.isDescendant(of: scrollView)
                }
                if let parentElement = current as? UIAccessibilityElement {
                    container = parentElement.accessibilityContainer
                } else {
                    break
                }
            }
        }
        if let nsObj = element as? NSObject {
            let frame = nsObj.accessibilityFrame
            guard !frame.isEmpty else { return false }
            let scrollViewScreenFrame = UIAccessibility.convertToScreenCoordinates(
                scrollView.bounds,
                in: scrollView
            )
            return frame.intersects(scrollViewScreenFrame)
        }
        return false
    }

    weak var scrollView: UIScrollView? {
        didSet {
            guard oldValue !== scrollView else { return }
            oldValue?.panGestureRecognizer.removeTarget(
                panObserver,
                action: #selector(PanGestureObserver.handlePan(_:))
            )
            contentOffsetObservation?.invalidate()
            contentOffsetObservation = nil
            contentSizeObservation?.invalidate()
            contentSizeObservation = nil
            boundsObservation?.invalidate()
            boundsObservation = nil
            if let token = accessibilityFocusObserver {
                NotificationCenter.default.removeObserver(token)
                accessibilityFocusObserver = nil
            }
            needsLayoutDimensionSync = false
            invalidatePostCommitObserver()
            let wasObserving = offsetTracker.isObserving
            let metrics = currentScrollMetrics()
            offsetTracker.setObserving(
                wasObserving,
                offsetY: metrics?.offsetY,
                contentHeight: metrics?.contentHeight,
                viewportHeight: metrics?.viewportHeight
            )
            guard let sv = scrollView else { return }
            installPostCommitObserver()
            sv.panGestureRecognizer.addTarget(
                panObserver,
                action: #selector(PanGestureObserver.handlePan(_:))
            )
            contentOffsetObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.handleObservedOffsetChange()
                }
            }
            contentSizeObservation = sv.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.scheduleLayoutDimensionSync()
                }
            }
            boundsObservation = sv.observe(\.bounds, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.scheduleLayoutDimensionSync()
                }
            }
            // Scoped VoiceOver focus-change observer: only cancels when focus belongs to THIS
            // timeline scroll view AND the timeline actually scrolled away from `settledOffsetY`
            // (focusing the composer/toolbar or moving focus between already-visible rows never
            // cancels pagination).
            accessibilityFocusObserver = NotificationCenter.default.addObserver(
                forName: UIAccessibility.elementFocusedNotification,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    guard let self,
                          self.isObservingPaginationScroll,
                          let sv = self.scrollView,
                          let focused = notification.userInfo?[UIAccessibility.focusedElementUserInfoKey],
                          Self.isAccessibilityElement(focused, inside: sv),
                          let settledY = self.offsetTracker.settledOffsetY,
                          abs(sv.contentOffset.y - settledY) > 1.0
                    else { return }
                    self.userScrollGeneration &+= 1
                }
            }
        }
    }

    var isUserActivelyScrolling: Bool {
        guard let scrollView else { return false }
        return scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating
    }

    var scrollClampState: (isAtTop: Bool, isAtBottom: Bool) {
        guard let sv = scrollView else { return (false, false) }
        let minOffset = -sv.adjustedContentInset.top
        let maxOffset = max(
            minOffset,
            sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
        )
        let y = sv.contentOffset.y
        return (isAtTop: y <= minOffset + 1.0, isAtBottom: y >= maxOffset - 1.0)
    }

    deinit {
        if let observer = postCommitObserver {
            CFRunLoopObserverInvalidate(observer)
        }
        contentOffsetObservation?.invalidate()
        contentSizeObservation?.invalidate()
        boundsObservation?.invalidate()
        if let token = accessibilityFocusObserver {
            NotificationCenter.default.removeObserver(token)
        }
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
