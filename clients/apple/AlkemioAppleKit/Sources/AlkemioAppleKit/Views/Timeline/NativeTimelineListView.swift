import AlkemioFFI
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Pure row model passed into `NativeTimelineListView` for both macOS (`NSTableView`) and
/// iOS (`UICollectionView`). Conforms to `Equatable` so unchanged surviving rows are skipped
/// during in-place updates (preserving SwiftUI `@State` such as open popovers and media playback).
public struct TimelineRowModel: Identifiable, Equatable {
    public let item: FfiTimelineItem
    public let senderDisplayName: String
    public let senderAvatarMxc: String?
    public let showSenderHeader: Bool
    public let isLastInTurn: Bool
    public let showContinuationTimestamp: Bool
    public let isFirstRowInTimeline: Bool
    public let showDateDivider: Bool
    public let showUnreadDividerBefore: Bool
    public let isOutgoing: Bool
    public let isReadByPeer: Bool
    public let isHighlighted: Bool
    public let hasActiveUpload: Bool
    public let linkPreviewsEnabled: Bool
    public let replyTarget: FfiTimelineItem?
    public let replyTargetSenderName: String?

    public var id: String { item.id }

    public init(
        item: FfiTimelineItem,
        senderDisplayName: String,
        senderAvatarMxc: String?,
        showSenderHeader: Bool,
        isLastInTurn: Bool = true,
        showContinuationTimestamp: Bool = false,
        isFirstRowInTimeline: Bool = false,
        showDateDivider: Bool,
        showUnreadDividerBefore: Bool,
        isOutgoing: Bool,
        isReadByPeer: Bool,
        isHighlighted: Bool,
        hasActiveUpload: Bool = false,
        linkPreviewsEnabled: Bool = true,
        replyTarget: FfiTimelineItem?,
        replyTargetSenderName: String?
    ) {
        self.item = item
        self.senderDisplayName = senderDisplayName
        self.senderAvatarMxc = senderAvatarMxc
        self.showSenderHeader = showSenderHeader
        self.isLastInTurn = isLastInTurn
        self.showContinuationTimestamp = showContinuationTimestamp
        self.isFirstRowInTimeline = isFirstRowInTimeline
        self.showDateDivider = showDateDivider
        self.showUnreadDividerBefore = showUnreadDividerBefore
        self.isOutgoing = isOutgoing
        self.isReadByPeer = isReadByPeer
        self.isHighlighted = isHighlighted
        self.hasActiveUpload = hasActiveUpload
        self.linkPreviewsEnabled = linkPreviewsEnabled
        self.replyTarget = replyTarget
        self.replyTargetSenderName = replyTargetSenderName
    }
}

/// Captures a visible timeline row's top edge relative to the viewport top (`rowRect.minY - visibleRect.minY`)
/// right before a synchronous native list update. Negative values (e.g. `-64.0`) represent rows
/// whose top edge is scrolled above the viewport top.
public struct VisibleTimelineAnchor: Equatable, Sendable {
    public let messageId: String
    public let offsetFromViewportTop: CGFloat

    public init(messageId: String, offsetFromViewportTop: CGFloat) {
        self.messageId = messageId
        self.offsetFromViewportTop = offsetFromViewportTop
    }
}

/// Pure, platform-shared viewport and anchor math for `NativeTimelineListView` (`NSTableView` on
/// macOS, `UICollectionView` on iOS). Anchoring by top edge (`newRowMinY - offsetFromViewportTop`)
/// makes prepend scroll preservation `0.0pt` exact and invariant to row height changes (e.g. an
/// upload footer dropping from `620 -> 590pt`), reactions, edits, link previews, and dividers.
public enum TimelineViewportPlanner {
    public static let bottomThreshold: CGFloat = 24.0
    public static let autoPaginateTopThreshold: CGFloat = 120.0
    public static let loadEarlierHeaderId = "__alkemio_load_earlier_header__"
    public static let minRowHeight: CGFloat = 24.0
    public static let fallbackRowHeight: CGFloat = 44.0
    /// IEEE-754 sum-overflow-free upper bound (`~1.84e19`, strictly below both `Float` and
    /// `Double` unbounded proposal sentinels while remaining finite even when summed across
    /// `Int.max` rows in 64-bit `CGFloat`).
    public static let maxRepresentableRowHeight: CGFloat = CGFloat(Float.greatestFiniteMagnitude).squareRoot()

    /// Sanitizes a measured SwiftUI row height before passing it to `NSTableView` so non-finite
    /// (`NaN` / `±infinity`) or unbounded (`CGFloat.greatestFiniteMagnitude`, `Float.greatestFiniteMagnitude`,
    /// or fractions thereof) measurements can never overflow `NSTableView.tile()` into
    /// `Invalid view geometry: height is NaN`.
    public static func sanitizedRowHeight(
        _ rawHeight: CGFloat,
        fallback: CGFloat = fallbackRowHeight
    ) -> CGFloat {
        guard rawHeight.isFinite, rawHeight > 0, rawHeight < maxRepresentableRowHeight else {
            return fallback
        }
        return max(minRowHeight, ceil(rawHeight))
    }

    public static func clampOffsetY(
        _ offsetY: CGFloat,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat
    ) -> CGFloat {
        min(max(offsetY, minOffsetY), max(minOffsetY, maxOffsetY))
    }

    public static func isAtBottom(
        currentOffsetY: CGFloat,
        viewportHeight: CGFloat,
        contentHeight: CGFloat,
        topInset: CGFloat = 0,
        bottomInset: CGFloat = 0,
        threshold: CGFloat = bottomThreshold
    ) -> Bool {
        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight - viewportHeight + bottomInset)
        return (maxOffset - minOffset) <= 0.5 || (maxOffset - currentOffsetY) <= threshold
    }

    /// Returns `true` when `viewportHeight` changed enough to indicate a window/split resize
    /// rather than a user scroll at constant viewport height.
    public static func isViewportHeightResize(
        previousHeight: CGFloat,
        currentHeight: CGFloat,
        tolerance: CGFloat = 0.5
    ) -> Bool {
        previousHeight > 1 && currentHeight > 1 && abs(currentHeight - previousHeight) > tolerance
    }

    /// Computes the target scroll offset on mobile (iOS/iPadOS) when the timeline viewport height
    /// changes (e.g. software keyboard opening/closing, multiline composer growth, reply/edit banner):
    /// - **Shrink** (`deltaH > 0.5`, keyboard opening / composer expanding) while not actively
    ///   dragging: stays glued to bottom if `wasPinnedToBottom`, otherwise shifts upward by
    ///   `deltaH` (clamped) so messages just above the composer are never hidden.
    /// - **Grow** (`deltaH < -0.5`, keyboard dismissing / composer shrinking): stays glued to
    ///   bottom if `wasPinnedToBottom && !isUserInteracting`; when scrolled up (e.g. user scrolled
    ///   up into history to dismiss the keyboard), returns `nil` (clamping only if beyond
    ///   `maxOffsetY`) so reading position is never yanked upward.
    public static func verticalResizeTargetOffsetY(
        wasPinnedToBottom: Bool,
        previousOffsetY: CGFloat,
        previousViewportHeight: CGFloat,
        newViewportHeight: CGFloat,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat,
        isUserInteracting: Bool = false
    ) -> CGFloat? {
        guard previousViewportHeight > 1, newViewportHeight > 1 else { return nil }
        let deltaH = previousViewportHeight - newViewportHeight
        if deltaH > 0.5 {
            guard !isUserInteracting else { return nil }
            if wasPinnedToBottom {
                return bottomOffsetY(minOffsetY: minOffsetY, maxOffsetY: maxOffsetY)
            }
            return clampOffsetY(previousOffsetY + deltaH, minOffsetY: minOffsetY, maxOffsetY: maxOffsetY)
        }
        if deltaH < -0.5 {
            if wasPinnedToBottom && !isUserInteracting {
                return bottomOffsetY(minOffsetY: minOffsetY, maxOffsetY: maxOffsetY)
            }
            if previousOffsetY > maxOffsetY + 0.5 {
                return clampOffsetY(previousOffsetY, minOffsetY: minOffsetY, maxOffsetY: maxOffsetY)
            }
            return nil
        }
        return nil
    }

    /// Telegram-style upward history scroll keyboard dismissal:
    /// Dismisses the software keyboard once per drag gesture when the user scrolls upward into
    /// older messages by at least `distanceThreshold` (default `64 pt`) or flicks upward at
    /// `velocityY <= velocityThreshold` (default `-0.6 pt/ms` = `-600 pt/s`, with at least `8 pt`
    /// of upward travel so opposite-direction nudges never falsely dismiss).
    public static func shouldDismissKeyboardOnUpwardScroll(
        dragStartOffsetY: CGFloat?,
        currentOffsetY: CGFloat,
        velocityY: CGFloat?,
        isUserDragging: Bool,
        hasAlreadyDismissed: Bool,
        distanceThreshold: CGFloat = 64.0,
        velocityThreshold: CGFloat = -0.6
    ) -> Bool {
        guard isUserDragging, !hasAlreadyDismissed, let startY = dragStartOffsetY else {
            return false
        }
        let upwardDistance = startY - currentOffsetY
        if upwardDistance >= distanceThreshold {
            return true
        }
        if let velocityY, velocityY <= velocityThreshold, upwardDistance > 8.0 {
            return true
        }
        return false
    }

    /// Computes the target scroll offset after a viewport resize (vertical height change,
    /// horizontal width re-wrap, or diagonal live-drag resize).
    ///
    /// - When `wasPinnedToBottom` is `true`, always returns `bottomOffsetY` so the bottom-most
    ///   message stays glued to the bottom edge across both vertical and horizontal resizes.
    /// - When `wasPinnedToBottom` is `false` (reader is scrolled up in history), returns the
    ///   clamped `reanchoredTopOffsetY` if a width change re-wrapped rows, or `nil` on a
    ///   vertical-only resize so the reader's top anchor stays undisturbed without jumping.
    public static func resizeTargetOffsetY(
        wasPinnedToBottom: Bool,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat,
        reanchoredTopOffsetY: CGFloat? = nil
    ) -> CGFloat? {
        if wasPinnedToBottom {
            return bottomOffsetY(minOffsetY: minOffsetY, maxOffsetY: maxOffsetY)
        }
        if let reanchoredTopOffsetY {
            return clampOffsetY(reanchoredTopOffsetY, minOffsetY: minOffsetY, maxOffsetY: maxOffsetY)
        }
        return nil
    }

    public static func canCompleteInitialPositioning(
        rowCount: Int,
        unreadDividerBeforeEventId: String?,
        hasUnreadDividerRow: Bool,
        hasExplicitJumpTarget: Bool = false
    ) -> Bool {
        guard rowCount > 0 else { return false }
        if !hasExplicitJumpTarget && unreadDividerBeforeEventId != nil && !hasUnreadDividerRow {
            return false
        }
        return true
    }

    /// Cancels a pending message jump on manual user scrolling ONLY when the jump has not already
    /// been handled, the target row is already loaded in the timeline, AND the scroll is not the
    /// continuation of an ongoing live-scroll / pagination-assisted gesture that began while the
    /// target was still unloaded.
    public static func shouldCancelPendingJumpOnUserScroll(
        scrollToMessageId: String?,
        isPendingJump: Bool = true,
        targetExistsInTimeline: Bool,
        isOngoingPreservedGesture: Bool = false
    ) -> Bool {
        scrollToMessageId != nil && isPendingJump && targetExistsInTimeline && !isOngoingPreservedGesture
    }

    /// Pagination-assisted jumps (where the user scrolled up via mouse wheel / trackpad to load
    /// an older page containing the target) snap synchronously so subsequent discrete wheel ticks
    /// cannot cancel an in-flight animation.
    public static func shouldAnimatePendingJump(isPaginationAssisted: Bool) -> Bool {
        !isPaginationAssisted
    }

    /// Returns true ONLY when the viewport is already settled at `targetOffsetY` with no active
    /// programmatic scroll animation in flight. While an animation is running, the model layer
    /// (`contentOffset` / `bounds.origin`) already equals the previous target even though the
    /// visible presentation layer has not arrived yet, so short-circuiting would falsely complete
    /// a jump or read receipt before the viewport settles.
    public static func canShortCircuitOffsetChange(
        currentOffsetY: CGFloat,
        targetOffsetY: CGFloat,
        programmaticAnimationCount: Int,
        tolerance: CGFloat
    ) -> Bool {
        programmaticAnimationCount == 0 && abs(currentOffsetY - targetOffsetY) <= tolerance
    }

    public static func shouldAnimateTailAppend(
        hasCompletedInitialPositioning: Bool,
        hadPreviousTail: Bool,
        isNewTail: Bool,
        scrollToMessageId: String?,
        unreadDividerBeforeEventId: String?
    ) -> Bool {
        hasCompletedInitialPositioning
            && hadPreviousTail
            && isNewTail
            && scrollToMessageId == nil
            && unreadDividerBeforeEventId == nil
    }

    public static func shouldAutoTriggerOlderHistory(
        hasCompletedInitialPositioning: Bool,
        hasMoreHistory: Bool,
        isLoadingHistory: Bool,
        hasRequestedForCurrentEntries: Bool = false,
        currentOffsetY: CGFloat,
        topInset: CGFloat = 0,
        threshold: CGFloat = autoPaginateTopThreshold
    ) -> Bool {
        guard hasCompletedInitialPositioning,
              hasMoreHistory,
              !isLoadingHistory,
              !hasRequestedForCurrentEntries
        else {
            return false
        }
        return (currentOffsetY + topInset) <= threshold
    }

    public static func shouldResetAutoPaginateLatch(
        structureChanged: Bool,
        cursorChanged: Bool
    ) -> Bool {
        structureChanged || cursorChanged
    }

    public static func isAnimationCompletionValid(
        capturedEpoch: UInt64,
        currentEpoch: UInt64
    ) -> Bool {
        capturedEpoch == currentEpoch
    }

    public static func resolveRowIndex(
        forEntryId entryId: String,
        inCurrentIds currentEntryIds: [String]
    ) -> Int? {
        currentEntryIds.firstIndex(of: entryId)
    }

    /// Maps queued entry IDs (e.g. from deferred async height updates) to their current row
    /// indices in `currentEntryIds`, safely surviving prepends/removals between enqueue and drain.
    public static func resolveRowIndices(
        forEntryIds entryIds: Set<String>,
        inCurrentIds currentEntryIds: [String]
    ) -> IndexSet {
        guard !entryIds.isEmpty, !currentEntryIds.isEmpty else { return IndexSet() }
        var indices = IndexSet()
        for (idx, id) in currentEntryIds.enumerated() where entryIds.contains(id) {
            indices.insert(idx)
        }
        return indices
    }

    /// Walks visible anchor candidates captured synchronously right before a diff and returns the
    /// first candidate that survives in `newItems` (matching either exact `item.id` or confirmed
    /// `item.localEchoId`). Returns `nil` if all captured visible rows were removed/canceled.
    public static func resolveSurvivingAnchor(
        candidates: [VisibleTimelineAnchor],
        in newItems: [FfiTimelineItem]
    ) -> (candidate: VisibleTimelineAnchor, newIndex: Int)? {
        guard !candidates.isEmpty, !newItems.isEmpty else { return nil }
        var idToIndex: [String: Int] = Dictionary(minimumCapacity: newItems.count)
        var echoToIndex: [String: Int] = [:]
        for (idx, item) in newItems.enumerated() {
            idToIndex[item.id] = idx
            if let echoId = item.localEchoId, !echoId.isEmpty {
                echoToIndex[echoId] = idx
            }
        }
        for candidate in candidates {
            if let idx = idToIndex[candidate.messageId] {
                return (candidate, idx)
            }
            if let idx = echoToIndex[candidate.messageId] {
                return (candidate, idx)
            }
        }
        return nil
    }

    public static func prependRestoreOffsetY(
        newRowMinY: CGFloat,
        savedOffsetFromViewportTop: CGFloat,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat
    ) -> CGFloat {
        clampOffsetY(
            newRowMinY - savedOffsetFromViewportTop,
            minOffsetY: minOffsetY,
            maxOffsetY: maxOffsetY
        )
    }

    public static func unreadDividerOffsetY(
        dividerRowMinY: CGFloat,
        viewportHeight: CGFloat,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat
    ) -> CGFloat {
        clampOffsetY(
            dividerRowMinY - viewportHeight * 0.25,
            minOffsetY: minOffsetY,
            maxOffsetY: maxOffsetY
        )
    }

    public static func centeredMessageOffsetY(
        targetRowMidY: CGFloat,
        viewportHeight: CGFloat,
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat
    ) -> CGFloat {
        clampOffsetY(
            targetRowMidY - viewportHeight * 0.5,
            minOffsetY: minOffsetY,
            maxOffsetY: maxOffsetY
        )
    }

    public static func bottomOffsetY(
        minOffsetY: CGFloat,
        maxOffsetY: CGFloat
    ) -> CGFloat {
        max(minOffsetY, maxOffsetY)
    }

    public static func shouldPreserveScrollAnchor(
        programmaticAnimationCount: Int,
        didPrepend: Bool,
        isOlderHistoryPrepend: Bool = true,
        wasAtBottom: Bool,
        layoutMutated: Bool
    ) -> Bool {
        guard programmaticAnimationCount == 0 else { return false }
        if isOlderHistoryPrepend && didPrepend {
            return true
        }
        return !wasAtBottom && (didPrepend || layoutMutated)
    }

    public static func shouldFollowTailOnUpdate(
        didPrepend: Bool,
        isOlderHistoryPrepend: Bool = true,
        wasAtBottom: Bool,
        programmaticAnimationCount: Int,
        isAnimatingTailFollow: Bool,
        isUserDragging: Bool = false
    ) -> Bool {
        guard !isUserDragging else { return false }
        if isAnimatingTailFollow { return true }
        let blocksTailFollow = didPrepend && isOlderHistoryPrepend
        return !blocksTailFollow && wasAtBottom && programmaticAnimationCount == 0
    }

    public static func shouldMarkReadAfterTailFollow(
        carriedTailReadReceipt: Bool,
        didAppendAtTail: Bool,
        hasCompletedInitialPositioning: Bool,
        tailIsSent: Bool,
        hasLiveUnreadAtBottom: Bool = false
    ) -> Bool {
        carriedTailReadReceipt || (hasCompletedInitialPositioning && ((didAppendAtTail && tailIsSent) || hasLiveUnreadAtBottom))
    }

    public static func canAcknowledgeViewportReadReceipt(
        isAppActive: Bool,
        isWindowVisible: Bool,
        isSurfaceVisible: Bool = true
    ) -> Bool {
        isAppActive && isWindowVisible && isSurfaceVisible
    }

    public static func needsWidthRemeasurement(
        measuredWidth: CGFloat,
        currentWidth: CGFloat,
        entryCount: Int
    ) -> Bool {
        entryCount > 0 && abs(currentWidth - measuredWidth) > 0.5
    }
}

private enum TimelineListEntry: Equatable {
    case loadEarlierHeader(isLoading: Bool)
    case message(TimelineRowModel)

    var id: String {
        switch self {
        case .loadEarlierHeader:
            return TimelineViewportPlanner.loadEarlierHeaderId
        case .message(let row):
            return row.id
        }
    }
}

private struct LoadEarlierHeaderRowView: View {
    let isLoading: Bool
    let onLoadEarlier: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(action: onLoadEarlier) {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Load earlier messages")
                        .font(.caption)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isLoading)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

#if os(macOS)
/// Persistent `@MainActor` LRU row-height cache shared across `NativeTimelineListView` lifecycles
/// so returning from a docked `CallStageView` (where `TimelineView` unmounts) hits cached row heights
/// instead of synchronously re-measuring every message in the room. Automatically invalidated on
/// `sessionEpoch` changes (sign-out / account switch).
@MainActor
fileprivate final class TimelineHeightCacheStore {
    struct Bucket {
        var width: CGFloat
        var heights: [String: CGFloat]
        var entries: [String: TimelineListEntry]
    }

    static let shared = TimelineHeightCacheStore()

    private let maxCachedHeightRooms: Int = 24
    private let maxCachedHeightEntriesPerRoom: Int = 250
    private var bucketsByRoom: [String: Bucket] = [:]
    private var roomOrder: [String] = []
    private var sessionEpoch: UInt64 = 0

    func save(
        roomId: String,
        sessionEpoch: UInt64,
        width: CGFloat,
        heights: [String: CGFloat],
        entries: [String: TimelineListEntry],
        orderedEntries: [TimelineListEntry]
    ) {
        guard !roomId.isEmpty, !heights.isEmpty, width > 1 else { return }
        if sessionEpoch != self.sessionEpoch {
            self.sessionEpoch = sessionEpoch
            bucketsByRoom.removeAll()
            roomOrder.removeAll()
        }
        let boundedHeights: [String: CGFloat]
        let boundedEntries: [String: TimelineListEntry]
        if heights.count > maxCachedHeightEntriesPerRoom {
            let keepIds = Set(orderedEntries.suffix(maxCachedHeightEntriesPerRoom).map(\.id))
            boundedHeights = heights.filter { keepIds.contains($0.key) }
            boundedEntries = entries.filter { keepIds.contains($0.key) }
        } else {
            boundedHeights = heights
            boundedEntries = entries
        }
        bucketsByRoom[roomId] = Bucket(
            width: width,
            heights: boundedHeights,
            entries: boundedEntries
        )
        roomOrder.removeAll(where: { $0 == roomId })
        roomOrder.append(roomId)
        while roomOrder.count > maxCachedHeightRooms {
            let evicted = roomOrder.removeFirst()
            bucketsByRoom.removeValue(forKey: evicted)
        }
    }

    func restore(
        roomId: String,
        sessionEpoch: UInt64,
        expectedWidth: CGFloat
    ) -> Bucket? {
        if sessionEpoch != self.sessionEpoch {
            self.sessionEpoch = sessionEpoch
            bucketsByRoom.removeAll()
            roomOrder.removeAll()
            return nil
        }
        guard let bucket = bucketsByRoom[roomId],
              expectedWidth > 1,
              abs(bucket.width - expectedWidth) <= 0.5
        else {
            return nil
        }
        roomOrder.removeAll(where: { $0 == roomId })
        roomOrder.append(roomId)
        return bucket
    }
}

/// Native macOS timeline container backed by `NSScrollView` + `NSTableView` hosting SwiftUI
/// `MessageRowView` rows. Captures visible top-edge anchors synchronously right before applying
/// diffs so older-history prepends, live edits, and upload confirmations preserve exact `0.0pt`
/// reading position without SwiftUI `ScrollViewProxy` jitter.
struct NativeTimelineListView<RowContent: View>: NSViewRepresentable {
    let roomId: String
    let roomSelectionEpoch: UInt64
    let sessionEpoch: UInt64
    let isSurfaceVisible: Bool
    let rows: [TimelineRowModel]
    let unreadCount: UInt32
    let isMarkedUnread: Bool
    let manualUnreadEpoch: UInt64
    let historyNextBatch: String?
    let isLoadingHistory: Bool
    let unreadDividerBeforeEventId: String?
    let scrollToMessageId: String?
    let scrollToMessageNonce: UInt64
    let scrollToBottomTrigger: UInt64
    let paginationRestoreGeneration: UInt64
    let pinnedSearchMessageId: String?
    let onLoadOlderHistory: (_ roomId: String, _ roomSelectionEpoch: UInt64, _ sessionEpoch: UInt64) -> Void
    let onViewportStateChanged: (_ roomId: String, _ roomSelectionEpoch: UInt64, _ sessionEpoch: UInt64, _ isAtBottom: Bool, _ isPositioned: Bool) -> Void
    let onReachedBottom: (
        _ roomId: String,
        _ roomSelectionEpoch: UInt64,
        _ sessionEpoch: UInt64,
        _ newestSentEventId: String?,
        _ wasMarkedUnread: Bool,
        _ manualUnreadEpoch: UInt64
    ) -> Void
    let onDidScrollToMessage: (
        _ roomId: String,
        _ roomSelectionEpoch: UInt64,
        _ sessionEpoch: UInt64,
        _ messageId: String,
        _ nonce: UInt64
    ) -> Void
    let onCancelScrollToMessage: (
        _ roomId: String,
        _ roomSelectionEpoch: UInt64,
        _ sessionEpoch: UInt64,
        _ nonce: UInt64
    ) -> Void
    let rowContent: (TimelineRowModel) -> RowContent

    var hasMoreHistory: Bool { historyNextBatch != nil }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = TimelineNSScrollView()
        scrollView.onDidMoveToWindow = { [weak coordinator = context.coordinator] in
            coordinator?.flushDeferredReadReceiptIfActive()
        }
        scrollView.onUserScrollWheel = { [weak coordinator = context.coordinator] in
            coordinator?.handleUserScrollInterrupt()
        }
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 12, left: 0, bottom: 12, right: 0)
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.postsFrameChangedNotifications = true

        let tableView = TimelineNSTableView()
        tableView.style = .plain
        tableView.headerView = nil
        tableView.selectionHighlightStyle = .none
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = .zero
        tableView.gridStyleMask = []
        tableView.usesAutomaticRowHeights = false
        tableView.allowsColumnSelection = false
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.postsFrameChangedNotifications = true

        let column = NSTableColumn(identifier: Coordinator.columnId)
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator
        scrollView.documentView = tableView

        context.coordinator.attach(scrollView: scrollView, tableView: tableView)
        scrollView.isHidden = !isSurfaceVisible
        context.coordinator.applyUpdate(from: self, forceReset: true)
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let wasVisible = context.coordinator.isParentSurfaceVisible
        nsView.isHidden = !isSurfaceVisible
        if !isSurfaceVisible,
           let window = nsView.window,
           let firstResponder = window.firstResponder as? NSView,
           firstResponder.isDescendant(of: nsView)
        {
            window.makeFirstResponder(nil)
        }
        context.coordinator.applyUpdate(from: self, forceReset: false)
        if !wasVisible && isSurfaceVisible {
            context.coordinator.flushDeferredReadReceiptIfActive()
        }
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.persistActiveRoomHeightCacheOnUnmount()
    }

    private final class TimelineNSScrollView: NSScrollView {
        var onDidMoveToWindow: (() -> Void)?
        var onUserScrollWheel: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                onDidMoveToWindow?()
            }
        }

        override func scrollWheel(with event: NSEvent) {
            onUserScrollWheel?()
            super.scrollWheel(with: event)
        }
    }

    private final class TimelineNSTableView: NSTableView {
        override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
            // Allow interactive SwiftUI controls (buttons, text selection, links) inside cells
            // to receive clicks/focus without NSTableView intercepting them as row selection.
            true
        }
    }

    private final class HostingTableCellView<Content: View>: NSTableCellView {
        private let hostingController: NSHostingController<Content>
        private var lastReportedHeight: CGFloat = 0
        var onIntrinsicHeightChanged: ((HostingTableCellView<Content>, CGFloat) -> Void)?

        init(rootView: Content) {
            self.hostingController = NSHostingController(rootView: rootView)
            super.init(frame: .zero)
            hostingController.sizingOptions = [.intrinsicContentSize]
            let hostedView = hostingController.view
            hostedView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hostedView)
            NSLayoutConstraint.activate([
                hostedView.leadingAnchor.constraint(equalTo: leadingAnchor),
                hostedView.trailingAnchor.constraint(equalTo: trailingAnchor),
                hostedView.topAnchor.constraint(equalTo: topAnchor),
                hostedView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func update(rootView: Content, expectedHeight: CGFloat) {
            lastReportedHeight = expectedHeight
            hostingController.rootView = rootView
        }

        override func layout() {
            super.layout()
            let width = bounds.width
            guard width.isFinite, width > 1 else { return }
            let rawFitting = hostingController.sizeThatFits(
                in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
            ).height
            guard rawFitting.isFinite, rawFitting > 1, rawFitting < TimelineViewportPlanner.maxRepresentableRowHeight else { return }
            let fitting = TimelineViewportPlanner.sanitizedRowHeight(rawFitting)
            guard abs(fitting - lastReportedHeight) > 1.0 else { return }
            lastReportedHeight = fitting
            onIntrinsicHeightChanged?(self, fitting)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        static var columnId: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("TimelineColumn") }
        private static var messageCellId: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("TimelineMessageCell") }
        private static var headerCellId: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("TimelineLoadEarlierCell") }

        private var parent: NativeTimelineListView<RowContent>
        private weak var scrollView: NSScrollView?
        private weak var tableView: NSTableView?
        private var observers: [NSObjectProtocol] = []

        private var entries: [TimelineListEntry] = []
        private var lastRoomId: String = ""
        private var lastRoomSelectionEpoch: UInt64 = 0
        private var lastSessionEpoch: UInt64 = 0
        private var handledScrollToMessageNonce: UInt64 = 0
        private var activeAnimatedJumpNonce: UInt64?
        private var activeLiveScrollPreservesPendingJumpNonce: UInt64?
        private var paginationAssistedJumpNonce: UInt64?
        private var lastScrollToBottomTrigger: UInt64 = 0
        private var lastPaginationRestoreGeneration: UInt64 = 0
        private var snappedUnreadDividerForRoomId: String?
        private var hasCompletedInitialPositioning: Bool = false
        private var needsInitialPositioningOnLayout: Bool = false
        private var lastReportedViewportState: (roomId: String, roomSelectionEpoch: UInt64, sessionEpoch: UInt64, atBottom: Bool, isPositioned: Bool)?
        private var programmaticScrollDepth: Int = 0
        private var programmaticAnimationCount: Int = 0
        private var isAnimatingTailFollow: Bool = false
        private var tailFollowPendingReadReceipt: Bool = false
        private var animationEpoch: UInt64 = 0
        private var hasRequestedAutoPaginateForCurrentEntries: Bool = false
        private var hasDeferredReadReceiptWhileInactive: Bool = false
        private var isUserLiveScrolling: Bool = false

        @discardableResult
        private func withProgrammaticScroll<T>(_ body: () -> T) -> T {
            programmaticScrollDepth += 1
            defer { programmaticScrollDepth = max(0, programmaticScrollDepth - 1) }
            return body()
        }

        private func invalidateInFlightAnimations(cancelActiveAnimatedJump: Bool = true) {
            let hadActiveAnimation = programmaticAnimationCount > 0
            animationEpoch &+= 1
            programmaticAnimationCount = 0
            isAnimatingTailFollow = false
            tailFollowPendingReadReceipt = false
            if hadActiveAnimation, !isUserLiveScrolling, let sv = scrollView {
                let clipView = sv.contentView
                let presY = clipView.layer?.presentation()?.bounds.origin.y
                withProgrammaticScroll {
                    clipView.layer?.removeAllAnimations()
                    if let presY {
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0
                            clipView.setBoundsOrigin(NSPoint(x: 0, y: presY))
                        }
                        sv.reflectScrolledClipView(clipView)
                    }
                }
            }
            if let activeNonce = activeAnimatedJumpNonce {
                activeAnimatedJumpNonce = nil
                if cancelActiveAnimatedJump {
                    notifyCancelScrollToMessage(nonce: activeNonce)
                }
            }
        }

        var isParentSurfaceVisible: Bool { parent.isSurfaceVisible }

        private func canAcknowledgeReadReceiptNow() -> Bool {
            let isAppActive = NSApp?.isActive ?? false
            let isWindowVisible: Bool
            if let window = scrollView?.window {
                isWindowVisible = window.isVisible
                    && !window.isMiniaturized
                    && window.occlusionState.contains(.visible)
                    && (window.isKeyWindow || window.isMainWindow)
            } else {
                isWindowVisible = false
            }
            return TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: isAppActive,
                isWindowVisible: isWindowVisible,
                isSurfaceVisible: parent.isSurfaceVisible
            )
        }

        func flushDeferredReadReceiptIfActive() {
            guard hasDeferredReadReceiptWhileInactive,
                  hasCompletedInitialPositioning,
                  programmaticAnimationCount == 0,
                  !isUserLiveScrolling,
                  isCurrentlyAtBottom(),
                  canAcknowledgeReadReceiptNow()
            else { return }
            notifyReachedBottom()
        }

        func handleUserScrollInterrupt() {
            guard programmaticScrollDepth == 0 else { return }
            let isPending = parent.scrollToMessageId != nil
                && parent.scrollToMessageNonce != handledScrollToMessageNonce
            let targetExists = parent.scrollToMessageId.flatMap { entryIndex(forMessageId: $0) } != nil
            if isPending && !targetExists {
                paginationAssistedJumpNonce = parent.scrollToMessageNonce
            }
            let preservesCurrentJump = (isUserLiveScrolling
                && activeLiveScrollPreservesPendingJumpNonce == parent.scrollToMessageNonce)
                || (!isUserLiveScrolling && paginationAssistedJumpNonce == parent.scrollToMessageNonce)
            if TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                scrollToMessageId: parent.scrollToMessageId,
                isPendingJump: isPending,
                targetExistsInTimeline: targetExists,
                isOngoingPreservedGesture: preservesCurrentJump
            ) {
                let nonce = parent.scrollToMessageNonce
                handledScrollToMessageNonce = nonce
                notifyCancelScrollToMessage(nonce: nonce)
            }
            if programmaticAnimationCount > 0 || isAnimatingTailFollow {
                invalidateInFlightAnimations()
            }
            if !isCurrentlyAtBottom() {
                hasDeferredReadReceiptWhileInactive = false
            }
        }

        private func notifyDidScrollToMessage(messageId: String, nonce: UInt64) {
            let roomId = parent.roomId
            let roomSelectionEpoch = parent.roomSelectionEpoch
            let sessionEpoch = parent.sessionEpoch
            let callback = parent.onDidScrollToMessage
            DispatchQueue.main.async {
                callback(roomId, roomSelectionEpoch, sessionEpoch, messageId, nonce)
            }
        }

        private func notifyCancelScrollToMessage(nonce: UInt64) {
            let roomId = parent.roomId
            let roomSelectionEpoch = parent.roomSelectionEpoch
            let sessionEpoch = parent.sessionEpoch
            let callback = parent.onCancelScrollToMessage
            DispatchQueue.main.async {
                callback(roomId, roomSelectionEpoch, sessionEpoch, nonce)
            }
        }

        @discardableResult
        private func executePendingMessageJumpIfReady() -> Bool {
            guard hasCompletedInitialPositioning,
                  !isUserLiveScrolling,
                  let tv = tableView,
                  let targetId = parent.scrollToMessageId,
                  parent.scrollToMessageNonce != handledScrollToMessageNonce,
                  let idx = entryIndex(forMessageId: targetId)
            else { return false }
            let nonce = parent.scrollToMessageNonce
            let isPaginationAssisted = paginationAssistedJumpNonce == nonce
            if isPaginationAssisted {
                paginationAssistedJumpNonce = nil
            }
            handledScrollToMessageNonce = nonce
            snappedUnreadDividerForRoomId = parent.roomId
            let rect = tv.rect(ofRow: idx)
            let bounds = scrollBounds()
            let targetY = TimelineViewportPlanner.centeredMessageOffsetY(
                targetRowMidY: rect.midY,
                viewportHeight: bounds.viewportHeight,
                minOffsetY: bounds.minOffsetY,
                maxOffsetY: bounds.maxOffsetY
            )
            let animateJump = TimelineViewportPlanner.shouldAnimatePendingJump(
                isPaginationAssisted: isPaginationAssisted
            )
            setOffsetY(targetY, animated: animateJump, activeJumpNonce: nonce) { [weak self] in
                guard let self else { return }
                let wasActiveJump = self.activeAnimatedJumpNonce == nonce
                if wasActiveJump {
                    self.activeAnimatedJumpNonce = nil
                }
                guard let sv = self.scrollView,
                      let tv = self.tableView,
                      !self.isUserLiveScrolling,
                      self.programmaticAnimationCount == 0,
                      let currentIdx = self.entryIndex(forMessageId: targetId)
                else {
                    if wasActiveJump {
                        self.notifyCancelScrollToMessage(nonce: nonce)
                    }
                    return
                }
                tv.layoutSubtreeIfNeeded()
                let latestRect = tv.rect(ofRow: currentIdx)
                let latestBounds = self.scrollBounds()
                let latestTargetY = TimelineViewportPlanner.centeredMessageOffsetY(
                    targetRowMidY: latestRect.midY,
                    viewportHeight: latestBounds.viewportHeight,
                    minOffsetY: latestBounds.minOffsetY,
                    maxOffsetY: latestBounds.maxOffsetY
                )
                if abs(sv.contentView.bounds.origin.y - latestTargetY) > 0.5 {
                    self.setOffsetY(latestTargetY, animated: false)
                    self.reportViewportStateIfChanged()
                }
                self.notifyDidScrollToMessage(messageId: targetId, nonce: nonce)
                if self.isCurrentlyAtBottom() {
                    self.notifyReachedBottom()
                }
            }
            reportViewportStateIfChanged()
            return true
        }

        private func notifyLoadOlderHistory() {
            parent.onLoadOlderHistory(parent.roomId, parent.roomSelectionEpoch, parent.sessionEpoch)
        }

        private func notifyReachedBottom() {
            guard canAcknowledgeReadReceiptNow() else {
                hasDeferredReadReceiptWhileInactive = true
                return
            }
            hasDeferredReadReceiptWhileInactive = false
            let newestSentEventId = parent.rows.last(where: { $0.item.sendState == .sent })?.id
            parent.onReachedBottom(
                parent.roomId,
                parent.roomSelectionEpoch,
                parent.sessionEpoch,
                newestSentEventId,
                parent.isMarkedUnread,
                parent.manualUnreadEpoch
            )
        }

        private var lastMeasuredWidth: CGFloat = 0
        private var lastTableLayoutWidth: CGFloat = 0
        private var lastKnownViewportHeight: CGFloat = 0
        private var isPinnedToBottom: Bool = true
        private var heightCache: [String: CGFloat] = [:]
        private var heightMeasurementEntryById: [String: TimelineListEntry] = [:]
        private var sizingController: NSHostingController<AnyView>?
        private var pendingHeightNoteEntryIds: Set<String> = []
        private var isHeightNoteScheduled: Bool = false

        func persistActiveRoomHeightCacheOnUnmount() {
            saveCurrentRoomHeightCache(forRoomId: lastRoomId)
        }

        private func saveCurrentRoomHeightCache(forRoomId roomId: String) {
            TimelineHeightCacheStore.shared.save(
                roomId: roomId,
                sessionEpoch: lastSessionEpoch,
                width: lastMeasuredWidth,
                heights: heightCache,
                entries: heightMeasurementEntryById,
                orderedEntries: entries
            )
        }

        private func restoreOrClearHeightCache(
            forRoomId roomId: String,
            sessionEpoch: UInt64,
            expectedWidth: CGFloat
        ) {
            if let bucket = TimelineHeightCacheStore.shared.restore(
                roomId: roomId,
                sessionEpoch: sessionEpoch,
                expectedWidth: expectedWidth
            ) {
                heightCache = bucket.heights
                heightMeasurementEntryById = bucket.entries
                lastMeasuredWidth = bucket.width
            } else {
                heightCache.removeAll()
                heightMeasurementEntryById.removeAll()
                lastMeasuredWidth = 0
            }
        }

        init(parent: NativeTimelineListView<RowContent>) {
            self.parent = parent
        }

        deinit {
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func attach(scrollView: NSScrollView, tableView: NSTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            let boundsToken = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleViewportDidScroll()
                }
            }
            let frameToken = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleViewportDidResize()
                }
            }
            let appActiveToken = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.flushDeferredReadReceiptIfActive()
                }
            }
            let windowKeyToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let target = note.object as? NSWindow, target !== self.scrollView?.window { return }
                    self.flushDeferredReadReceiptIfActive()
                }
            }
            let windowMainToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeMainNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let target = note.object as? NSWindow, target !== self.scrollView?.window { return }
                    self.flushDeferredReadReceiptIfActive()
                }
            }
            let windowOcclusionToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let target = note.object as? NSWindow, target !== self.scrollView?.window { return }
                    self.flushDeferredReadReceiptIfActive()
                }
            }
            let liveScrollToken = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification,
                object: scrollView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isUserLiveScrolling = true
                    let isPending = self.parent.scrollToMessageId != nil
                        && self.parent.scrollToMessageNonce != self.handledScrollToMessageNonce
                    let targetExists = self.parent.scrollToMessageId.flatMap { self.entryIndex(forMessageId: $0) } != nil
                    if isPending && !targetExists {
                        self.activeLiveScrollPreservesPendingJumpNonce = self.parent.scrollToMessageNonce
                        self.paginationAssistedJumpNonce = self.parent.scrollToMessageNonce
                    } else {
                        self.activeLiveScrollPreservesPendingJumpNonce = nil
                        if TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                            scrollToMessageId: self.parent.scrollToMessageId,
                            isPendingJump: isPending,
                            targetExistsInTimeline: targetExists
                        ) {
                            let nonce = self.parent.scrollToMessageNonce
                            self.handledScrollToMessageNonce = nonce
                            self.notifyCancelScrollToMessage(nonce: nonce)
                        }
                    }
                    if self.programmaticAnimationCount > 0 || self.isAnimatingTailFollow {
                        self.invalidateInFlightAnimations()
                    }
                    self.hasDeferredReadReceiptWhileInactive = false
                }
            }
            let didLiveScrollToken = NotificationCenter.default.addObserver(
                forName: NSScrollView.didLiveScrollNotification,
                object: scrollView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleUserScrollInterrupt()
                }
            }
            let endLiveScrollToken = NotificationCenter.default.addObserver(
                forName: NSScrollView.didEndLiveScrollNotification,
                object: scrollView,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isUserLiveScrolling = false
                    self.activeLiveScrollPreservesPendingJumpNonce = nil
                    if self.executePendingMessageJumpIfReady() {
                        return
                    }
                    if self.hasCompletedInitialPositioning
                        && self.programmaticAnimationCount == 0
                        && self.isCurrentlyAtBottom()
                    {
                        self.notifyReachedBottom()
                    }
                }
            }
            let endLiveResizeToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didEndLiveResizeNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let target = note.object as? NSWindow, target !== self.scrollView?.window { return }
                    self.handleViewportDidResize()
                }
            }
            observers = [boundsToken, frameToken, appActiveToken, windowKeyToken, windowMainToken, windowOcclusionToken, liveScrollToken, didLiveScrollToken, endLiveScrollToken, endLiveResizeToken]
        }

        private func buildEntries(from view: NativeTimelineListView<RowContent>) -> [TimelineListEntry] {
            var result: [TimelineListEntry] = []
            result.reserveCapacity(view.rows.count + (view.hasMoreHistory ? 1 : 0))
            if view.hasMoreHistory {
                result.append(.loadEarlierHeader(isLoading: view.isLoadingHistory))
            }
            for row in view.rows {
                result.append(.message(row))
            }
            return result
        }

        private func currentWidth() -> CGFloat {
            let w = scrollView?.contentView.bounds.width ?? tableView?.bounds.width ?? 0
            return max(w, 320)
        }

        private func scrollBounds() -> (minOffsetY: CGFloat, maxOffsetY: CGFloat, viewportHeight: CGFloat, contentHeight: CGFloat, currentOffsetY: CGFloat) {
            guard let sv = scrollView, let tv = tableView else {
                return (0, 0, 0, 0, 0)
            }
            let topInset = sv.contentInsets.top
            let bottomInset = sv.contentInsets.bottom
            let viewportHeight = sv.contentView.bounds.height
            let contentHeight = tv.bounds.height
            let minOffset = -topInset
            let maxOffset = max(minOffset, contentHeight - viewportHeight + bottomInset)
            return (minOffset, maxOffset, viewportHeight, contentHeight, sv.contentView.bounds.origin.y)
        }

        private func isCurrentlyAtBottom() -> Bool {
            guard let sv = scrollView, let tv = tableView else { return true }
            return TimelineViewportPlanner.isAtBottom(
                currentOffsetY: sv.contentView.bounds.origin.y,
                viewportHeight: sv.contentView.bounds.height,
                contentHeight: tv.bounds.height,
                topInset: sv.contentInsets.top,
                bottomInset: sv.contentInsets.bottom
            )
        }

        private func captureVisibleAnchors() -> [VisibleTimelineAnchor] {
            guard let sv = scrollView, let tv = tableView else { return [] }
            let visibleRect = sv.contentView.bounds
            let range = tv.rows(in: visibleRect)
            guard range.length > 0 else { return [] }
            var anchors: [VisibleTimelineAnchor] = []
            anchors.reserveCapacity(range.length)
            for rowIdx in range.location..<(range.location + range.length) {
                guard rowIdx >= 0, rowIdx < entries.count else { continue }
                if case .message(let row) = entries[rowIdx] {
                    let rowRect = tv.rect(ofRow: rowIdx)
                    if rowRect.maxY > visibleRect.minY && rowRect.minY < visibleRect.maxY {
                        anchors.append(VisibleTimelineAnchor(
                            messageId: row.id,
                            offsetFromViewportTop: rowRect.minY - visibleRect.minY
                        ))
                    }
                }
            }
            return anchors
        }

        private func setOffsetY(
            _ targetY: CGFloat,
            animated: Bool,
            isTailFollow: Bool = false,
            pendingReadReceipt: Bool = false,
            activeJumpNonce: UInt64? = nil,
            onCompleted: (() -> Void)? = nil
        ) {
            guard let sv = scrollView else {
                if let activeJumpNonce {
                    invalidateInFlightAnimations()
                    activeAnimatedJumpNonce = activeJumpNonce
                }
                onCompleted?()
                return
            }
            let bounds = scrollBounds()
            let clamped = TimelineViewportPlanner.clampOffsetY(
                targetY,
                minOffsetY: bounds.minOffsetY,
                maxOffsetY: bounds.maxOffsetY
            )
            let clipView = sv.contentView
            if TimelineViewportPlanner.canShortCircuitOffsetChange(
                currentOffsetY: clipView.bounds.origin.y,
                targetOffsetY: clamped,
                programmaticAnimationCount: programmaticAnimationCount,
                tolerance: 0.25
            ) {
                if let activeJumpNonce {
                    invalidateInFlightAnimations()
                    activeAnimatedJumpNonce = activeJumpNonce
                }
                onCompleted?()
                return
            }
            if animated {
                invalidateInFlightAnimations()
                activeAnimatedJumpNonce = activeJumpNonce
                isAnimatingTailFollow = isTailFollow
                tailFollowPendingReadReceipt = isTailFollow && pendingReadReceipt
                let capturedEpoch = animationEpoch
                programmaticAnimationCount += 1
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.18
                    ctx.allowsImplicitAnimation = true
                    clipView.animator().setBoundsOrigin(NSPoint(x: 0, y: clamped))
                }, completionHandler: { [weak self] in
                    DispatchQueue.main.async {
                        guard let self,
                              TimelineViewportPlanner.isAnimationCompletionValid(
                                  capturedEpoch: capturedEpoch,
                                  currentEpoch: self.animationEpoch
                              )
                        else { return }
                        self.programmaticAnimationCount = max(0, self.programmaticAnimationCount - 1)
                        if isTailFollow {
                            self.isAnimatingTailFollow = false
                            self.tailFollowPendingReadReceipt = false
                        }
                        if let sv = self.scrollView {
                            sv.reflectScrolledClipView(sv.contentView)
                        }
                        if isTailFollow,
                           !self.isUserLiveScrolling,
                           self.programmaticAnimationCount == 0,
                           !self.entries.isEmpty,
                           let sv = self.scrollView
                        {
                            self.tableView?.layoutSubtreeIfNeeded()
                            let latestBounds = self.scrollBounds()
                            let latestBottomY = TimelineViewportPlanner.bottomOffsetY(
                                minOffsetY: latestBounds.minOffsetY,
                                maxOffsetY: latestBounds.maxOffsetY
                            )
                            if abs(sv.contentView.bounds.origin.y - latestBottomY) > 0.5 {
                                self.setOffsetY(latestBottomY, animated: false)
                            }
                        }
                        self.lastKnownViewportHeight = self.scrollBounds().viewportHeight
                        self.isPinnedToBottom = self.isCurrentlyAtBottom()
                        self.reportViewportStateIfChanged()
                        onCompleted?()
                    }
                })
                sv.reflectScrolledClipView(clipView)
            } else {
                if let activeJumpNonce {
                    invalidateInFlightAnimations()
                    activeAnimatedJumpNonce = activeJumpNonce
                }
                withProgrammaticScroll {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        clipView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
                    }
                    sv.reflectScrolledClipView(clipView)
                }
                lastKnownViewportHeight = scrollBounds().viewportHeight
                isPinnedToBottom = isCurrentlyAtBottom()
                onCompleted?()
            }
        }

        private func entryIndex(forMessageId messageId: String) -> Int? {
            entries.firstIndex { entry in
                if case .message(let row) = entry {
                    return row.id == messageId
                }
                return false
            }
        }

        private func entryIndex(forMessageIndex messageIndex: Int) -> Int {
            let headerOffset = entries.first.map {
                if case .loadEarlierHeader = $0 { return 1 } else { return 0 }
            } ?? 0
            return messageIndex + headerOffset
        }

        private func makeHostedView(for entry: TimelineListEntry) -> AnyView {
            switch entry {
            case .loadEarlierHeader(let isLoading):
                return AnyView(
                    LoadEarlierHeaderRowView(isLoading: isLoading) { [weak self] in
                        self?.notifyLoadOlderHistory()
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .id(entry.id)
                )
            case .message(let row):
                return AnyView(
                    parent.rowContent(row)
                        .padding(.horizontal, 12)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(entry.id)
                )
            }
        }

        private func measureHeight(for entry: TimelineListEntry, width: CGFloat) -> CGFloat {
            let safeWidth = width.isFinite && width > 1 ? width : 320
            if abs(safeWidth - lastMeasuredWidth) > 0.5 {
                heightCache.removeAll()
                heightMeasurementEntryById.removeAll()
                lastMeasuredWidth = safeWidth
            }
            if let cached = heightCache[entry.id],
               heightMeasurementEntryById[entry.id] == entry
            {
                return cached
            }
            let view = makeHostedView(for: entry)
            let controller: NSHostingController<AnyView>
            if let existing = sizingController {
                existing.rootView = view
                controller = existing
            } else {
                let created = NSHostingController(rootView: view)
                created.sizingOptions = [.intrinsicContentSize]
                sizingController = created
                controller = created
            }
            let rawHeight = controller.sizeThatFits(
                in: CGSize(width: safeWidth, height: CGFloat.greatestFiniteMagnitude)
            ).height
            let measured = ceil(TimelineViewportPlanner.sanitizedRowHeight(rawHeight))
            heightCache[entry.id] = measured
            heightMeasurementEntryById[entry.id] = entry
            return measured
        }

        private func reportViewportStateIfChanged() {
            let atBottom = isCurrentlyAtBottom()
            let roomId = parent.roomId
            let roomSelectionEpoch = parent.roomSelectionEpoch
            let sessionEpoch = parent.sessionEpoch
            let isPositioned = hasCompletedInitialPositioning
            if let last = lastReportedViewportState,
               last.roomId == roomId
                && last.roomSelectionEpoch == roomSelectionEpoch
                && last.sessionEpoch == sessionEpoch
                && last.atBottom == atBottom
                && last.isPositioned == isPositioned
            {
                return
            }
            lastReportedViewportState = (roomId, roomSelectionEpoch, sessionEpoch, atBottom, isPositioned)
            let callback = parent.onViewportStateChanged
            DispatchQueue.main.async {
                callback(roomId, roomSelectionEpoch, sessionEpoch, atBottom, isPositioned)
            }
        }

        private func triggerOlderHistoryIfNeeded() {
            guard let sv = scrollView,
                  TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                      hasCompletedInitialPositioning: hasCompletedInitialPositioning,
                      hasMoreHistory: parent.hasMoreHistory,
                      isLoadingHistory: parent.isLoadingHistory,
                      hasRequestedForCurrentEntries: hasRequestedAutoPaginateForCurrentEntries,
                      currentOffsetY: sv.contentView.bounds.origin.y,
                      topInset: sv.contentInsets.top
                  )
            else { return }
            hasRequestedAutoPaginateForCurrentEntries = true
            notifyLoadOlderHistory()
        }

        private func handleViewportDidScroll() {
            guard programmaticScrollDepth == 0 && programmaticAnimationCount == 0 else { return }
            let bounds = scrollBounds()
            if TimelineViewportPlanner.isViewportHeightResize(
                previousHeight: lastKnownViewportHeight,
                currentHeight: bounds.viewportHeight
            ) {
                // `boundsDidChangeNotification` fired as part of a window/split vertical resize
                // rather than user scrolling. Delegate to `handleViewportDidResize()` WITHOUT
                // clobbering `isPinnedToBottom` so bottom-pinned timelines stay glued on shrink
                // and scrolled-up timelines don't accidentally flip to bottom-pinned on grow.
                handleViewportDidResize()
                return
            }
            if bounds.viewportHeight > 1 {
                lastKnownViewportHeight = bounds.viewportHeight
            }
            let atBottom = isCurrentlyAtBottom()
            isPinnedToBottom = atBottom
            if !atBottom {
                hasDeferredReadReceiptWhileInactive = false
            }
            reportViewportStateIfChanged()
            if atBottom && hasCompletedInitialPositioning && !isUserLiveScrolling {
                notifyReachedBottom()
            }
            triggerOlderHistoryIfNeeded()
        }

        private func handleViewportDidResize() {
            guard programmaticScrollDepth == 0 else { return }
            guard let tv = tableView else { return }
            if needsInitialPositioningOnLayout && scrollBounds().viewportHeight > 1 {
                let width = currentWidth()
                if TimelineViewportPlanner.needsWidthRemeasurement(
                    measuredWidth: lastTableLayoutWidth,
                    currentWidth: width,
                    entryCount: entries.count
                ) {
                    heightCache.removeAll()
                    heightMeasurementEntryById.removeAll()
                    lastMeasuredWidth = width
                    lastTableLayoutWidth = width
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        tv.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
                    }
                    tv.layoutSubtreeIfNeeded()
                }
                positionInitialViewport(animated: false)
                return
            }
            // Capture sticky-bottom intent BEFORE any height/width layout mutation.
            let wasPinned = isPinnedToBottom
            let width = currentWidth()
            let widthChanged = TimelineViewportPlanner.needsWidthRemeasurement(
                measuredWidth: lastTableLayoutWidth,
                currentWidth: width,
                entryCount: entries.count
            )
            let anchors = (!wasPinned && widthChanged) ? captureVisibleAnchors() : []

            if widthChanged {
                heightCache.removeAll()
                heightMeasurementEntryById.removeAll()
                lastMeasuredWidth = width
                lastTableLayoutWidth = width
                withProgrammaticScroll {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        tv.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
                    }
                    tv.layoutSubtreeIfNeeded()
                }
            }

            let bounds = scrollBounds()
            var reanchoredTopY: CGFloat? = nil
            if !wasPinned, widthChanged, programmaticAnimationCount == 0,
               let match = TimelineViewportPlanner.resolveSurvivingAnchor(candidates: anchors, in: parent.rows.map(\.item))
            {
                let rowIdx = entryIndex(forMessageIndex: match.newIndex)
                if rowIdx < entries.count {
                    reanchoredTopY = TimelineViewportPlanner.prependRestoreOffsetY(
                        newRowMinY: tv.rect(ofRow: rowIdx).minY,
                        savedOffsetFromViewportTop: match.candidate.offsetFromViewportTop,
                        minOffsetY: bounds.minOffsetY,
                        maxOffsetY: bounds.maxOffsetY
                    )
                }
            }

            if !isUserLiveScrolling,
               programmaticAnimationCount == 0,
               let targetY = TimelineViewportPlanner.resizeTargetOffsetY(
                   wasPinnedToBottom: wasPinned,
                   minOffsetY: bounds.minOffsetY,
                   maxOffsetY: bounds.maxOffsetY,
                   reanchoredTopOffsetY: reanchoredTopY
               )
            {
                setOffsetY(targetY, animated: false)
            }

            // Preserve sticky-bottom intent across vertical/horizontal resize so shrinking never
            // detaches a bottom-pinned timeline and growing never falsely flips scrolled-up state.
            if bounds.viewportHeight > 1 {
                lastKnownViewportHeight = bounds.viewportHeight
            }
            isPinnedToBottom = wasPinned
            reportViewportStateIfChanged()
        }

        private func scheduleAsyncHeightUpdate(for cell: HostingTableCellView<AnyView>, newHeight: CGFloat) {
            guard let tv = tableView,
                  newHeight.isFinite,
                  newHeight > 0,
                  newHeight < TimelineViewportPlanner.maxRepresentableRowHeight
            else { return }
            let row = tv.row(for: cell)
            guard row >= 0, row < entries.count else { return }
            let entry = entries[row]
            let rounded = TimelineViewportPlanner.sanitizedRowHeight(newHeight)
            if let existing = heightCache[entry.id], abs(existing - rounded) <= 1.0 {
                return
            }
            heightCache[entry.id] = rounded
            heightMeasurementEntryById[entry.id] = entry
            pendingHeightNoteEntryIds.insert(entry.id)
            guard !isHeightNoteScheduled else { return }
            isHeightNoteScheduled = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let tv = self.tableView else { return }
                    self.isHeightNoteScheduled = false
                    let entryIds = self.pendingHeightNoteEntryIds
                    self.pendingHeightNoteEntryIds.removeAll()
                    let indices = TimelineViewportPlanner.resolveRowIndices(
                        forEntryIds: entryIds,
                        inCurrentIds: self.entries.map(\.id)
                    )
                    guard !indices.isEmpty else { return }
                    let wasAtBottom = self.isCurrentlyAtBottom()
                    let anchors = self.captureVisibleAnchors()
                    self.withProgrammaticScroll {
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0
                            tv.noteHeightOfRows(withIndexesChanged: indices)
                        }
                        tv.layoutSubtreeIfNeeded()
                    }
                    if wasAtBottom && !self.isUserLiveScrolling && self.programmaticAnimationCount == 0 {
                        let bounds = self.scrollBounds()
                        self.setOffsetY(
                            TimelineViewportPlanner.bottomOffsetY(
                                minOffsetY: bounds.minOffsetY,
                                maxOffsetY: bounds.maxOffsetY
                            ),
                            animated: false
                        )
                    } else if self.programmaticAnimationCount == 0,
                              let match = TimelineViewportPlanner.resolveSurvivingAnchor(
                        candidates: anchors,
                        in: self.parent.rows.map(\.item)
                    ) {
                        let rowIdx = self.entryIndex(forMessageIndex: match.newIndex)
                        if rowIdx < self.entries.count {
                            let bounds = self.scrollBounds()
                            let targetY = TimelineViewportPlanner.prependRestoreOffsetY(
                                newRowMinY: tv.rect(ofRow: rowIdx).minY,
                                savedOffsetFromViewportTop: match.candidate.offsetFromViewportTop,
                                minOffsetY: bounds.minOffsetY,
                                maxOffsetY: bounds.maxOffsetY
                            )
                            self.setOffsetY(targetY, animated: false)
                        }
                    }
                    self.reportViewportStateIfChanged()
                }
            }
        }

        func applyUpdate(from newParent: NativeTimelineListView<RowContent>, forceReset: Bool) {
            let oldParent = parent
            let oldEntries = entries
            let oldItems = oldParent.rows.map(\.item)
            let newEntries = buildEntries(from: newParent)
            let newItems = newParent.rows.map(\.item)

            let roomOrSessionChanged = forceReset
                || newParent.roomId != lastRoomId
                || newParent.roomSelectionEpoch != lastRoomSelectionEpoch
                || newParent.sessionEpoch != lastSessionEpoch

            parent = newParent
            lastRoomId = newParent.roomId
            lastRoomSelectionEpoch = newParent.roomSelectionEpoch
            lastSessionEpoch = newParent.sessionEpoch

            guard let tv = tableView else {
                entries = newEntries
                return
            }

            if roomOrSessionChanged {
                invalidateInFlightAnimations(cancelActiveAnimatedJump: false)
                hasCompletedInitialPositioning = false
                needsInitialPositioningOnLayout = false
                snappedUnreadDividerForRoomId = nil
                hasRequestedAutoPaginateForCurrentEntries = false
                hasDeferredReadReceiptWhileInactive = false
                isUserLiveScrolling = false
                activeLiveScrollPreservesPendingJumpNonce = nil
                paginationAssistedJumpNonce = nil
                handledScrollToMessageNonce = 0
                lastScrollToBottomTrigger = newParent.scrollToBottomTrigger
                lastPaginationRestoreGeneration = newParent.paginationRestoreGeneration
                if oldParent.sessionEpoch == newParent.sessionEpoch {
                    saveCurrentRoomHeightCache(forRoomId: oldParent.roomId)
                }
                let preReloadWidth = currentWidth()
                restoreOrClearHeightCache(
                    forRoomId: newParent.roomId,
                    sessionEpoch: newParent.sessionEpoch,
                    expectedWidth: preReloadWidth
                )
                pendingHeightNoteEntryIds.removeAll()
                lastTableLayoutWidth = 0
                entries = newEntries
                withProgrammaticScroll {
                    tv.reloadData()
                    tv.layoutSubtreeIfNeeded()
                    let postLayoutWidth = currentWidth()
                    if TimelineViewportPlanner.needsWidthRemeasurement(
                        measuredWidth: preReloadWidth,
                        currentWidth: postLayoutWidth,
                        entryCount: entries.count
                    ) {
                        heightCache.removeAll()
                        heightMeasurementEntryById.removeAll()
                        lastMeasuredWidth = postLayoutWidth
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0
                            tv.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
                        }
                        tv.layoutSubtreeIfNeeded()
                    }
                    lastTableLayoutWidth = currentWidth()
                }
                positionInitialViewport(animated: false)
                return
            }

            // Capture reading position synchronously BEFORE applying any diff.
            let wasAtBottom = isCurrentlyAtBottom()
            let visibleAnchors = captureVisibleAnchors()

            let oldIds = oldEntries.map(\.id)
            let newIds = newEntries.map(\.id)
            let structureChanged = oldIds != newIds
            let cursorChanged = newParent.historyNextBatch != oldParent.historyNextBatch
            if TimelineViewportPlanner.shouldResetAutoPaginateLatch(
                structureChanged: structureChanged,
                cursorChanged: cursorChanged
            ) {
                hasRequestedAutoPaginateForCurrentEntries = false
            }
            let didPrepend = !MessengerStore.prependedPrefixIds(
                from: oldItems,
                to: newItems,
                pinnedId: newParent.pinnedSearchMessageId
            ).isEmpty
            let isOlderHistoryPrepend = newParent.paginationRestoreGeneration != lastPaginationRestoreGeneration
            lastPaginationRestoreGeneration = newParent.paginationRestoreGeneration
            let hadPreviousTail = oldItems.last != nil
            let didAppendAtTail = hadPreviousTail && newItems.last?.id != oldItems.last?.id && newItems.last != nil

            entries = newEntries
            let width = currentWidth()
            var layoutMutated = structureChanged

            withProgrammaticScroll {
                if !structureChanged {
                    // Non-structural update: refresh changed cells in place without calling
                    // `reloadData()` so SwiftUI `@State` (open popovers, media playback) survives.
                    var changedHeightIndices = IndexSet()
                    for idx in newEntries.indices where oldEntries[idx] != newEntries[idx] {
                        let entry = newEntries[idx]
                        let oldHeight = heightCache[entry.id]
                        heightMeasurementEntryById.removeValue(forKey: entry.id)
                        let newHeight = measureHeight(for: entry, width: width)
                        if let cell = tv.view(atColumn: 0, row: idx, makeIfNecessary: false) as? HostingTableCellView<AnyView> {
                            cell.update(rootView: makeHostedView(for: entry), expectedHeight: newHeight)
                        }
                        if oldHeight == nil || abs((oldHeight ?? 0) - newHeight) > 0.5 {
                            changedHeightIndices.insert(idx)
                        }
                    }
                    if !changedHeightIndices.isEmpty {
                        layoutMutated = true
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0
                            tv.noteHeightOfRows(withIndexesChanged: changedHeightIndices)
                        }
                        tv.layoutSubtreeIfNeeded()
                    }
                } else {
                    // Structural update: apply exact `removeRows` + `insertRows` when there are no
                    // moves (so surviving cells stay mounted and keep SwiftUI `@State`), falling back
                    // to `reloadData()` if moves are present or the diff is large so `NSTableView`
                    // never throws `NSInternalInconsistencyException` on mixed move/remove/insert indices.
                    let oldById = Dictionary(oldEntries.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
                    let diff = newIds.difference(from: oldIds).inferringMoves()
                    let hasMoves = diff.contains { change in
                        switch change {
                        case .remove(_, _, let associated): return associated != nil
                        case .insert(_, _, let associated): return associated != nil
                        }
                    }
                    if oldIds.isEmpty || newIds.isEmpty || hasMoves || diff.count > 200 {
                        tv.reloadData()
                    } else {
                        NSAnimationContext.runAnimationGroup { ctx in
                            ctx.duration = 0
                            tv.beginUpdates()
                            var removed = IndexSet()
                            var inserted = IndexSet()
                            for change in diff {
                                switch change {
                                case .remove(let offset, _, _):
                                    removed.insert(offset)
                                case .insert(let offset, _, _):
                                    inserted.insert(offset)
                                }
                            }
                            if !removed.isEmpty {
                                tv.removeRows(at: removed, withAnimation: [])
                            }
                            if !inserted.isEmpty {
                                tv.insertRows(at: inserted, withAnimation: [])
                            }
                            tv.endUpdates()
                        }
                        // Refresh any surviving visible cells whose content changed in place.
                        var changedHeightIndices = IndexSet()
                        for idx in newEntries.indices {
                            let entry = newEntries[idx]
                            if let prev = oldById[entry.id], prev != entry {
                                let oldHeight = heightCache[entry.id]
                                heightMeasurementEntryById.removeValue(forKey: entry.id)
                                let newHeight = measureHeight(for: entry, width: width)
                                if let cell = tv.view(atColumn: 0, row: idx, makeIfNecessary: false) as? HostingTableCellView<AnyView> {
                                    cell.update(rootView: makeHostedView(for: entry), expectedHeight: newHeight)
                                }
                                if oldHeight == nil || abs((oldHeight ?? 0) - newHeight) > 0.5 {
                                    changedHeightIndices.insert(idx)
                                }
                            }
                        }
                        if !changedHeightIndices.isEmpty {
                            NSAnimationContext.runAnimationGroup { ctx in
                                ctx.duration = 0
                                tv.noteHeightOfRows(withIndexesChanged: changedHeightIndices)
                            }
                        }
                    }
                    tv.layoutSubtreeIfNeeded()
                }
                let postLayoutWidth = currentWidth()
                if TimelineViewportPlanner.needsWidthRemeasurement(
                    measuredWidth: lastTableLayoutWidth,
                    currentWidth: postLayoutWidth,
                    entryCount: entries.count
                ) {
                    heightCache.removeAll()
                    heightMeasurementEntryById.removeAll()
                    lastMeasuredWidth = postLayoutWidth
                    lastTableLayoutWidth = postLayoutWidth
                    layoutMutated = true
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0
                        tv.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<entries.count))
                    }
                    tv.layoutSubtreeIfNeeded()
                }
            }

            if needsInitialPositioningOnLayout && scrollBounds().viewportHeight > 1 {
                positionInitialViewport(animated: false)
                return
            }

            // 1. Explicit jump to bottom button (marks read ONLY once the viewport actually reaches bottom)
            if newParent.scrollToBottomTrigger != lastScrollToBottomTrigger {
                lastScrollToBottomTrigger = newParent.scrollToBottomTrigger
                let canceledNonce = newParent.scrollToMessageId != nil ? newParent.scrollToMessageNonce : nil
                paginationAssistedJumpNonce = nil
                handledScrollToMessageNonce = newParent.scrollToMessageNonce
                snappedUnreadDividerForRoomId = newParent.roomId
                invalidateInFlightAnimations()
                if let canceledNonce {
                    notifyCancelScrollToMessage(nonce: canceledNonce)
                }
                let bounds = scrollBounds()
                setOffsetY(
                    TimelineViewportPlanner.bottomOffsetY(
                        minOffsetY: bounds.minOffsetY,
                        maxOffsetY: bounds.maxOffsetY
                    ),
                    animated: true,
                    isTailFollow: true,
                    pendingReadReceipt: true
                ) { [weak self] in
                    guard let self, self.isCurrentlyAtBottom() else { return }
                    self.notifyReachedBottom()
                }
                reportViewportStateIfChanged()
                return
            }

            // 2. Explicit jump to message (search / reply jump)
            if executePendingMessageJumpIfReady() {
                return
            }

            // 3. Unread divider arrived for a room we haven't snapped yet
            if let dividerId = newParent.unreadDividerBeforeEventId,
               snappedUnreadDividerForRoomId != newParent.roomId,
               let idx = entryIndex(forMessageId: dividerId)
            {
                invalidateInFlightAnimations()
                snappedUnreadDividerForRoomId = newParent.roomId
                let rect = tv.rect(ofRow: idx)
                let bounds = scrollBounds()
                let targetY = TimelineViewportPlanner.unreadDividerOffsetY(
                    dividerRowMinY: rect.minY,
                    viewportHeight: bounds.viewportHeight,
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY
                )
                setOffsetY(targetY, animated: false)
                hasCompletedInitialPositioning = true
                needsInitialPositioningOnLayout = false
                reportViewportStateIfChanged()
                if isCurrentlyAtBottom() {
                    notifyReachedBottom()
                }
                return
            }

            // 4. Synchronous prepend or scrolled-up anchor preservation (0.0pt exact)
            var didStartTailAnimation = false
            var shouldNotifyReachedBottom = false
            if TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: programmaticAnimationCount,
                didPrepend: didPrepend,
                isOlderHistoryPrepend: isOlderHistoryPrepend,
                wasAtBottom: wasAtBottom,
                layoutMutated: layoutMutated
            ) {
                if let match = TimelineViewportPlanner.resolveSurvivingAnchor(
                    candidates: visibleAnchors,
                    in: newItems
                ) {
                    let rowIdx = entryIndex(forMessageIndex: match.newIndex)
                    if rowIdx < entries.count {
                        invalidateInFlightAnimations()
                        let bounds = scrollBounds()
                        let targetY = TimelineViewportPlanner.prependRestoreOffsetY(
                            newRowMinY: tv.rect(ofRow: rowIdx).minY,
                            savedOffsetFromViewportTop: match.candidate.offsetFromViewportTop,
                            minOffsetY: bounds.minOffsetY,
                            maxOffsetY: bounds.maxOffsetY
                        )
                        setOffsetY(targetY, animated: false)
                    }
                }
            } else if TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: didPrepend,
                isOlderHistoryPrepend: isOlderHistoryPrepend,
                wasAtBottom: wasAtBottom,
                programmaticAnimationCount: programmaticAnimationCount,
                isAnimatingTailFollow: isAnimatingTailFollow,
                isUserDragging: isUserLiveScrolling
            ) {
                // Reader is at bottom: stay pinned to tail (smoothly on new tail message,
                // synchronously on cold hydration / height growth).
                let bounds = scrollBounds()
                let targetY = TimelineViewportPlanner.bottomOffsetY(
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY
                )
                let shouldAnimate = TimelineViewportPlanner.shouldAnimateTailAppend(
                    hasCompletedInitialPositioning: hasCompletedInitialPositioning,
                    hadPreviousTail: hadPreviousTail,
                    isNewTail: didAppendAtTail,
                    scrollToMessageId: newParent.scrollToMessageId,
                    unreadDividerBeforeEventId: newParent.unreadDividerBeforeEventId
                )
                let wasAnimatingTailFollow = isAnimatingTailFollow
                let carriedTailReadReceipt = wasAnimatingTailFollow && tailFollowPendingReadReceipt
                let hasLiveUnreadAtBottom = (wasAnimatingTailFollow || newParent.unreadCount > oldParent.unreadCount)
                    && newParent.unreadCount > 0
                    && newParent.unreadDividerBeforeEventId == nil
                let shouldMarkReadAfterScroll = TimelineViewportPlanner.shouldMarkReadAfterTailFollow(
                    carriedTailReadReceipt: carriedTailReadReceipt,
                    didAppendAtTail: didAppendAtTail,
                    hasCompletedInitialPositioning: hasCompletedInitialPositioning,
                    tailIsSent: newItems.last?.sendState == .sent,
                    hasLiveUnreadAtBottom: hasLiveUnreadAtBottom
                )
                if shouldAnimate {
                    didStartTailAnimation = true
                    setOffsetY(
                        targetY,
                        animated: true,
                        isTailFollow: true,
                        pendingReadReceipt: shouldMarkReadAfterScroll
                            || (newParent.unreadCount > 0 && newParent.unreadDividerBeforeEventId == nil)
                    ) { [weak self] in
                        guard let self,
                              (shouldMarkReadAfterScroll
                                || (self.parent.unreadCount > 0 && self.parent.unreadDividerBeforeEventId == nil)),
                              self.isCurrentlyAtBottom()
                        else { return }
                        self.notifyReachedBottom()
                    }
                } else {
                    if isAnimatingTailFollow {
                        invalidateInFlightAnimations()
                    }
                    setOffsetY(targetY, animated: false)
                    if shouldMarkReadAfterScroll && isCurrentlyAtBottom() {
                        shouldNotifyReachedBottom = true
                    }
                }
            }

            if !didStartTailAnimation,
               !shouldNotifyReachedBottom,
               !isUserLiveScrolling,
               newParent.unreadCount > oldParent.unreadCount,
               hasCompletedInitialPositioning,
               programmaticAnimationCount == 0,
               newParent.unreadDividerBeforeEventId == nil,
               isCurrentlyAtBottom()
            {
                shouldNotifyReachedBottom = true
            }

            reportViewportStateIfChanged()
            if shouldNotifyReachedBottom {
                notifyReachedBottom()
            }
            if structureChanged || cursorChanged {
                triggerOlderHistoryIfNeeded()
            }
        }

        private func positionInitialViewport(animated: Bool) {
            guard let tv = tableView else { return }
            let bounds = scrollBounds()
            let hasUnreadDividerRow = parent.unreadDividerBeforeEventId.flatMap { entryIndex(forMessageId: $0) } != nil
            let hasPendingExplicitJump = parent.scrollToMessageId != nil
                && parent.scrollToMessageNonce != handledScrollToMessageNonce
            let hasExplicitJumpTarget = hasPendingExplicitJump
                && (parent.scrollToMessageId.flatMap { entryIndex(forMessageId: $0) } != nil)
            guard bounds.viewportHeight > 1,
                  TimelineViewportPlanner.canCompleteInitialPositioning(
                      rowCount: parent.rows.count,
                      unreadDividerBeforeEventId: parent.unreadDividerBeforeEventId,
                      hasUnreadDividerRow: hasUnreadDividerRow,
                      hasExplicitJumpTarget: hasExplicitJumpTarget
                  )
            else {
                needsInitialPositioningOnLayout = true
                reportViewportStateIfChanged()
                return
            }
            needsInitialPositioningOnLayout = false
            invalidateInFlightAnimations()
            if hasPendingExplicitJump,
               !isUserLiveScrolling,
               let targetId = parent.scrollToMessageId,
               let idx = entryIndex(forMessageId: targetId)
            {
                let nonce = parent.scrollToMessageNonce
                handledScrollToMessageNonce = nonce
                snappedUnreadDividerForRoomId = parent.roomId
                let rect = tv.rect(ofRow: idx)
                let targetY = TimelineViewportPlanner.centeredMessageOffsetY(
                    targetRowMidY: rect.midY,
                    viewportHeight: bounds.viewportHeight,
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY
                )
                setOffsetY(targetY, animated: false)
                hasCompletedInitialPositioning = true
                notifyDidScrollToMessage(messageId: targetId, nonce: nonce)
                reportViewportStateIfChanged()
                if isCurrentlyAtBottom() && !isUserLiveScrolling {
                    notifyReachedBottom()
                }
                triggerOlderHistoryIfNeeded()
                return
            }
            if let dividerId = parent.unreadDividerBeforeEventId,
               let idx = entryIndex(forMessageId: dividerId)
            {
                snappedUnreadDividerForRoomId = parent.roomId
                let rect = tv.rect(ofRow: idx)
                let targetY = TimelineViewportPlanner.unreadDividerOffsetY(
                    dividerRowMinY: rect.minY,
                    viewportHeight: bounds.viewportHeight,
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY
                )
                setOffsetY(targetY, animated: animated)
            } else {
                setOffsetY(
                    TimelineViewportPlanner.bottomOffsetY(
                        minOffsetY: bounds.minOffsetY,
                        maxOffsetY: bounds.maxOffsetY
                    ),
                    animated: animated
                )
            }
            hasCompletedInitialPositioning = true
            lastKnownViewportHeight = scrollBounds().viewportHeight
            isPinnedToBottom = isCurrentlyAtBottom()
            reportViewportStateIfChanged()
            if isCurrentlyAtBottom() && !isUserLiveScrolling {
                notifyReachedBottom()
            }
            triggerOlderHistoryIfNeeded()
        }

        // MARK: - NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            entries.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < entries.count else { return 44 }
            return measureHeight(for: entries[row], width: currentWidth())
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < entries.count else { return nil }
            let entry = entries[row]
            let cellId: NSUserInterfaceItemIdentifier = {
                switch entry {
                case .loadEarlierHeader: return Self.headerCellId
                case .message: return Self.messageCellId
                }
            }()
            let hosted = makeHostedView(for: entry)
            let expectedHeight = measureHeight(for: entry, width: currentWidth())
            if let reused = tableView.makeView(withIdentifier: cellId, owner: self) as? HostingTableCellView<AnyView> {
                reused.update(rootView: hosted, expectedHeight: expectedHeight)
                reused.onIntrinsicHeightChanged = { [weak self] cell, newHeight in
                    self?.scheduleAsyncHeightUpdate(for: cell, newHeight: newHeight)
                }
                return reused
            }
            let cell = HostingTableCellView(rootView: hosted)
            cell.identifier = cellId
            cell.update(rootView: hosted, expectedHeight: expectedHeight)
            cell.onIntrinsicHeightChanged = { [weak self] cell, newHeight in
                self?.scheduleAsyncHeightUpdate(for: cell, newHeight: newHeight)
            }
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }
    }
}
#else
/// Native iOS timeline container backed by `UICollectionView` + `UICollectionViewDiffableDataSource`
/// + `UIHostingConfiguration` hosting SwiftUI `MessageRowView` rows. Captures visible top-edge
/// anchors synchronously right before applying snapshots so older-history prepends preserve exact
/// `0.0pt` reading position and in-place `reconfigureItems` preserves SwiftUI `@State`.
struct NativeTimelineListView<RowContent: View>: UIViewRepresentable {
    let roomId: String
    let roomSelectionEpoch: UInt64
    let sessionEpoch: UInt64
    let isSurfaceVisible: Bool
    let rows: [TimelineRowModel]
    let unreadCount: UInt32
    let isMarkedUnread: Bool
    let manualUnreadEpoch: UInt64
    let historyNextBatch: String?
    let isLoadingHistory: Bool
    let unreadDividerBeforeEventId: String?
    let scrollToMessageId: String?
    let scrollToMessageNonce: UInt64
    let scrollToBottomTrigger: UInt64
    let paginationRestoreGeneration: UInt64
    let pinnedSearchMessageId: String?
    let onLoadOlderHistory: (_ roomId: String, _ roomSelectionEpoch: UInt64, _ sessionEpoch: UInt64) -> Void
    let onViewportStateChanged: (_ roomId: String, _ roomSelectionEpoch: UInt64, _ sessionEpoch: UInt64, _ isAtBottom: Bool, _ isPositioned: Bool) -> Void
    let onReachedBottom: (
        _ roomId: String,
        _ roomSelectionEpoch: UInt64,
        _ sessionEpoch: UInt64,
        _ newestSentEventId: String?,
        _ wasMarkedUnread: Bool,
        _ manualUnreadEpoch: UInt64
    ) -> Void
    let onDidScrollToMessage: (
        _ roomId: String,
        _ roomSelectionEpoch: UInt64,
        _ sessionEpoch: UInt64,
        _ messageId: String,
        _ nonce: UInt64
    ) -> Void
    let onCancelScrollToMessage: (
        _ roomId: String,
        _ roomSelectionEpoch: UInt64,
        _ sessionEpoch: UInt64,
        _ nonce: UInt64
    ) -> Void
    let rowContent: (TimelineRowModel) -> RowContent

    var hasMoreHistory: Bool { historyNextBatch != nil }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UICollectionView {
        let itemSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(64)
        )
        let item = NSCollectionLayoutItem(layoutSize: itemSize)
        let groupSize = NSCollectionLayoutSize(
            widthDimension: .fractionalWidth(1.0),
            heightDimension: .estimated(64)
        )
        let group = NSCollectionLayoutGroup.vertical(layoutSize: groupSize, subitems: [item])
        let section = NSCollectionLayoutSection(group: group)
        section.interGroupSpacing = 0
        section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16)
        let layout = UICollectionViewCompositionalLayout(section: section)

        let collectionView = TimelineUICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.onDidMoveToWindow = { [weak coordinator = context.coordinator] in
            coordinator?.flushDeferredReadReceiptIfActive()
        }
        collectionView.onBoundsSizeChanged = { [weak coordinator = context.coordinator] in
            coordinator?.handleViewportDidResize()
        }
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .interactive
        collectionView.delegate = context.coordinator

        context.coordinator.configure(collectionView: collectionView)
        context.coordinator.applyUpdate(from: self, forceReset: true)
        return collectionView
    }

    func updateUIView(_ uiView: UICollectionView, context: Context) {
        let wasVisible = context.coordinator.isParentSurfaceVisible
        context.coordinator.applyUpdate(from: self, forceReset: false)
        if !wasVisible && isSurfaceVisible {
            context.coordinator.flushDeferredReadReceiptIfActive()
        }
    }

    private final class TimelineUICollectionView: UICollectionView {
        var onDidMoveToWindow: (() -> Void)?
        var onBoundsSizeChanged: (() -> Void)?
        private var lastLaidOutBoundsSize: CGSize = .zero

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onDidMoveToWindow?()
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let currentSize = bounds.size
            if abs(currentSize.width - lastLaidOutBoundsSize.width) > 0.5
                || abs(currentSize.height - lastLaidOutBoundsSize.height) > 0.5
            {
                lastLaidOutBoundsSize = currentSize
                onBoundsSizeChanged?()
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDelegate {
        private var parent: NativeTimelineListView<RowContent>
        private weak var collectionView: UICollectionView?
        private var dataSource: UICollectionViewDiffableDataSource<Int, String>?

        private var entries: [TimelineListEntry] = []
        private var entryById: [String: TimelineListEntry] = [:]
        private var lastRoomId: String = ""
        private var lastRoomSelectionEpoch: UInt64 = 0
        private var lastSessionEpoch: UInt64 = 0
        private var handledScrollToMessageNonce: UInt64 = 0
        private var activeAnimatedJumpNonce: UInt64?
        private var lastScrollToBottomTrigger: UInt64 = 0
        private var lastPaginationRestoreGeneration: UInt64 = 0
        private var snappedUnreadDividerForRoomId: String?
        private var hasCompletedInitialPositioning: Bool = false
        private var needsInitialPositioningOnLayout: Bool = false
        private var boundsObservation: NSKeyValueObservation?
        private var lastReportedViewportState: (roomId: String, roomSelectionEpoch: UInt64, sessionEpoch: UInt64, atBottom: Bool, isPositioned: Bool)?
        private var programmaticScrollDepth: Int = 0
        private var programmaticAnimationCount: Int = 0
        private var isAnimatingTailFollow: Bool = false
        private var tailFollowPendingReadReceipt: Bool = false
        private var animationEpoch: UInt64 = 0
        private var hasRequestedAutoPaginateForCurrentEntries: Bool = false
        private var hasDeferredReadReceiptWhileInactive: Bool = false
        private var lastKnownViewportHeight: CGFloat = 0
        private var lastKnownViewportWidth: CGFloat = 0
        private var isPinnedToBottom: Bool = true
        private var dragStartOffsetY: CGFloat?
        private var hasDismissedKeyboardForCurrentDrag: Bool = false
        private var observers: [NSObjectProtocol] = []

        @discardableResult
        private func withProgrammaticScroll<T>(_ body: () -> T) -> T {
            programmaticScrollDepth += 1
            defer { programmaticScrollDepth = max(0, programmaticScrollDepth - 1) }
            return body()
        }

        private func invalidateInFlightAnimations(cancelActiveAnimatedJump: Bool = true) {
            let hadActiveAnimation = programmaticAnimationCount > 0
            animationEpoch &+= 1
            programmaticAnimationCount = 0
            isAnimatingTailFollow = false
            tailFollowPendingReadReceipt = false
            if hadActiveAnimation, !isUserInteractingWithScrollView(), let cv = collectionView {
                let presY = cv.layer.presentation()?.bounds.origin.y
                UIView.performWithoutAnimation {
                    cv.layer.removeAllAnimations()
                    if let presY {
                        withProgrammaticScroll {
                            cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: presY), animated: false)
                        }
                    }
                }
            }
            if let activeNonce = activeAnimatedJumpNonce {
                activeAnimatedJumpNonce = nil
                if cancelActiveAnimatedJump {
                    notifyCancelScrollToMessage(nonce: activeNonce)
                }
            }
        }

        var isParentSurfaceVisible: Bool { parent.isSurfaceVisible }

        private func canAcknowledgeReadReceiptNow() -> Bool {
            let sceneActive = collectionView?.window?.windowScene?.activationState == .foregroundActive
            let isWindowVisible = (collectionView?.window != nil) && !(collectionView?.window?.isHidden ?? true)
            return TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: sceneActive,
                isWindowVisible: isWindowVisible,
                isSurfaceVisible: parent.isSurfaceVisible
            )
        }

        private func isUserInteractingWithScrollView() -> Bool {
            guard let cv = collectionView else { return false }
            return cv.isDragging || cv.isDecelerating
        }

        func flushDeferredReadReceiptIfActive() {
            guard hasDeferredReadReceiptWhileInactive,
                  hasCompletedInitialPositioning,
                  programmaticAnimationCount == 0,
                  !isUserInteractingWithScrollView(),
                  isCurrentlyAtBottom(),
                  canAcknowledgeReadReceiptNow()
            else { return }
            notifyReachedBottom()
        }

        private func notifyLoadOlderHistory() {
            parent.onLoadOlderHistory(parent.roomId, parent.roomSelectionEpoch, parent.sessionEpoch)
        }

        private func notifyReachedBottom() {
            guard canAcknowledgeReadReceiptNow() else {
                hasDeferredReadReceiptWhileInactive = true
                return
            }
            hasDeferredReadReceiptWhileInactive = false
            let newestSentEventId = parent.rows.last(where: { $0.item.sendState == .sent })?.id
            parent.onReachedBottom(
                parent.roomId,
                parent.roomSelectionEpoch,
                parent.sessionEpoch,
                newestSentEventId,
                parent.isMarkedUnread,
                parent.manualUnreadEpoch
            )
        }

        init(parent: NativeTimelineListView<RowContent>) {
            self.parent = parent
        }

        deinit {
            boundsObservation?.invalidate()
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
        }

        func configure(collectionView: UICollectionView) {
            self.collectionView = collectionView
            for token in observers {
                NotificationCenter.default.removeObserver(token)
            }
            let appActiveToken = NotificationCenter.default.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.flushDeferredReadReceiptIfActive()
                }
            }
            let sceneActiveToken = NotificationCenter.default.addObserver(
                forName: UIScene.didActivateNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.flushDeferredReadReceiptIfActive()
                }
            }
            let windowVisibleToken = NotificationCenter.default.addObserver(
                forName: UIWindow.didBecomeVisibleNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let target = note.object as? UIWindow, target !== self.collectionView?.window { return }
                    self.flushDeferredReadReceiptIfActive()
                }
            }
            let windowKeyToken = NotificationCenter.default.addObserver(
                forName: UIWindow.didBecomeKeyNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let target = note.object as? UIWindow, target !== self.collectionView?.window { return }
                    self.flushDeferredReadReceiptIfActive()
                }
            }
            observers = [appActiveToken, sceneActiveToken, windowVisibleToken, windowKeyToken]
            boundsObservation?.invalidate()
            boundsObservation = collectionView.observe(\.bounds, options: [.new]) { [weak self] cv, _ in
                MainActor.assumeIsolated {
                    guard let self,
                          self.programmaticScrollDepth == 0,
                          cv.bounds.height > 1
                    else { return }
                    if self.needsInitialPositioningOnLayout {
                        self.lastKnownViewportHeight = cv.bounds.height
                        self.lastKnownViewportWidth = cv.bounds.width
                        self.positionInitialViewport()
                    } else if TimelineViewportPlanner.isViewportHeightResize(
                        previousHeight: self.lastKnownViewportHeight,
                        currentHeight: cv.bounds.height
                    ) || (self.lastKnownViewportWidth > 1 && abs(cv.bounds.width - self.lastKnownViewportWidth) > 0.5) {
                        self.handleViewportDidResize()
                    }
                }
            }
            let registration = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, itemId in
                guard let self, let entry = self.entryById[itemId] else { return }
                cell.backgroundConfiguration = UIBackgroundConfiguration.clear()
                cell.contentConfiguration = UIHostingConfiguration {
                    self.makeHostedView(for: entry)
                }
                .margins(.all, 0)
            }
            dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { cv, indexPath, itemId in
                cv.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: itemId)
            }
        }

        private func buildEntries(from view: NativeTimelineListView<RowContent>) -> [TimelineListEntry] {
            var result: [TimelineListEntry] = []
            result.reserveCapacity(view.rows.count + (view.hasMoreHistory ? 1 : 0))
            if view.hasMoreHistory {
                result.append(.loadEarlierHeader(isLoading: view.isLoadingHistory))
            }
            for row in view.rows {
                result.append(.message(row))
            }
            return result
        }

        private func makeHostedView(for entry: TimelineListEntry) -> AnyView {
            switch entry {
            case .loadEarlierHeader(let isLoading):
                return AnyView(
                    LoadEarlierHeaderRowView(isLoading: isLoading) { [weak self] in
                        self?.notifyLoadOlderHistory()
                    }
                    .id(entry.id)
                )
            case .message(let row):
                return AnyView(
                    parent.rowContent(row)
                        .id(entry.id)
                )
            }
        }

        private func scrollBounds() -> (minOffsetY: CGFloat, maxOffsetY: CGFloat, viewportHeight: CGFloat, contentHeight: CGFloat, currentOffsetY: CGFloat) {
            guard let cv = collectionView else { return (0, 0, 0, 0, 0) }
            let topInset = cv.adjustedContentInset.top
            let bottomInset = cv.adjustedContentInset.bottom
            let viewportHeight = cv.bounds.height
            let contentHeight = cv.contentSize.height
            let minOffset = -topInset
            let maxOffset = max(minOffset, contentHeight - viewportHeight + bottomInset)
            return (minOffset, maxOffset, viewportHeight, contentHeight, cv.contentOffset.y)
        }

        private func isCurrentlyAtBottom() -> Bool {
            guard let cv = collectionView else { return true }
            return TimelineViewportPlanner.isAtBottom(
                currentOffsetY: cv.contentOffset.y,
                viewportHeight: cv.bounds.height,
                contentHeight: cv.contentSize.height,
                topInset: cv.adjustedContentInset.top,
                bottomInset: cv.adjustedContentInset.bottom
            )
        }

        private func captureVisibleAnchors() -> [VisibleTimelineAnchor] {
            guard let cv = collectionView else { return [] }
            let visibleTop = cv.contentOffset.y
            let visibleBottom = visibleTop + cv.bounds.height
            let sortedPaths = cv.indexPathsForVisibleItems.sorted { $0.item < $1.item }
            var anchors: [VisibleTimelineAnchor] = []
            anchors.reserveCapacity(sortedPaths.count)
            for path in sortedPaths {
                guard path.item >= 0, path.item < entries.count else { continue }
                guard case .message(let row) = entries[path.item] else { continue }
                if let frame = cv.layoutAttributesForItem(at: path)?.frame,
                   frame.maxY > visibleTop && frame.minY < visibleBottom
                {
                    anchors.append(VisibleTimelineAnchor(
                        messageId: row.id,
                        offsetFromViewportTop: frame.minY - visibleTop
                    ))
                }
            }
            return anchors
        }

        private func setOffsetY(
            _ targetY: CGFloat,
            animated: Bool,
            isTailFollow: Bool = false,
            pendingReadReceipt: Bool = false,
            activeJumpNonce: UInt64? = nil,
            onCompleted: ((Bool) -> Void)? = nil
        ) {
            guard let cv = collectionView else {
                if let activeJumpNonce {
                    invalidateInFlightAnimations()
                    activeAnimatedJumpNonce = activeJumpNonce
                }
                onCompleted?(false)
                return
            }
            let bounds = scrollBounds()
            let clamped = TimelineViewportPlanner.clampOffsetY(
                targetY,
                minOffsetY: bounds.minOffsetY,
                maxOffsetY: bounds.maxOffsetY
            )
            let hadActiveAnimation = programmaticAnimationCount > 0
            if TimelineViewportPlanner.canShortCircuitOffsetChange(
                currentOffsetY: cv.contentOffset.y,
                targetOffsetY: clamped,
                programmaticAnimationCount: programmaticAnimationCount,
                tolerance: 0.5
            ) {
                if let activeJumpNonce {
                    invalidateInFlightAnimations()
                    activeAnimatedJumpNonce = activeJumpNonce
                }
                onCompleted?(true)
                return
            }
            if animated {
                invalidateInFlightAnimations()
                activeAnimatedJumpNonce = activeJumpNonce
                if hadActiveAnimation {
                    let presY = cv.layer.presentation()?.bounds.origin.y
                    UIView.performWithoutAnimation {
                        cv.layer.removeAllAnimations()
                        if let presY {
                            withProgrammaticScroll {
                                cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: presY), animated: false)
                            }
                        }
                    }
                }
                isAnimatingTailFollow = isTailFollow
                tailFollowPendingReadReceipt = isTailFollow && pendingReadReceipt
                let capturedEpoch = animationEpoch
                programmaticAnimationCount += 1
                UIView.animate(
                    withDuration: 0.22,
                    delay: 0,
                    options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                    animations: {
                        cv.contentOffset = CGPoint(x: cv.contentOffset.x, y: clamped)
                    },
                    completion: { [weak self] finished in
                        MainActor.assumeIsolated {
                            guard let self,
                                  TimelineViewportPlanner.isAnimationCompletionValid(
                                      capturedEpoch: capturedEpoch,
                                      currentEpoch: self.animationEpoch
                                  )
                            else { return }
                            self.programmaticAnimationCount = max(0, self.programmaticAnimationCount - 1)
                            if isTailFollow {
                                self.isAnimatingTailFollow = false
                                self.tailFollowPendingReadReceipt = false
                            }
                            onCompleted?(finished)
                            self.reportViewportStateIfChanged()
                        }
                    }
                )
            } else {
                if let activeJumpNonce {
                    invalidateInFlightAnimations()
                    activeAnimatedJumpNonce = activeJumpNonce
                }
                withProgrammaticScroll {
                    if hadActiveAnimation {
                        cv.layer.removeAllAnimations()
                    }
                    cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: clamped), animated: false)
                }
                onCompleted?(true)
            }
        }

        private func scrollToBottom(
            animated: Bool,
            isTailFollow: Bool = false,
            pendingReadReceipt: Bool = false,
            onCompleted: ((Bool) -> Void)? = nil
        ) {
            guard let cv = collectionView else {
                onCompleted?(false)
                return
            }
            if !animated, !entries.isEmpty {
                let lastPath = IndexPath(item: entries.count - 1, section: 0)
                withProgrammaticScroll {
                    cv.scrollToItem(at: lastPath, at: .bottom, animated: false)
                    cv.layoutIfNeeded()
                    let bounds = scrollBounds()
                    let bottomY = TimelineViewportPlanner.bottomOffsetY(
                        minOffsetY: bounds.minOffsetY,
                        maxOffsetY: bounds.maxOffsetY
                    )
                    if abs(cv.contentOffset.y - bottomY) > 0.25 {
                        cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: bottomY), animated: false)
                    }
                }
                onCompleted?(true)
                return
            }
            let bounds = scrollBounds()
            let bottomY = TimelineViewportPlanner.bottomOffsetY(
                minOffsetY: bounds.minOffsetY,
                maxOffsetY: bounds.maxOffsetY
            )
            setOffsetY(
                bottomY,
                animated: animated,
                isTailFollow: isTailFollow,
                pendingReadReceipt: pendingReadReceipt
            ) { [weak self] finished in
                guard let self, let cv = self.collectionView else { return }
                let userInteracting = self.isUserInteractingWithScrollView()
                if animated && finished && !userInteracting && !self.entries.isEmpty {
                    cv.layoutIfNeeded()
                    let latestBounds = self.scrollBounds()
                    let latestBottomY = TimelineViewportPlanner.bottomOffsetY(
                        minOffsetY: latestBounds.minOffsetY,
                        maxOffsetY: latestBounds.maxOffsetY
                    )
                    if abs(cv.contentOffset.y - latestBottomY) > 0.5 {
                        UIView.performWithoutAnimation {
                            CATransaction.begin()
                            CATransaction.setDisableActions(true)
                            self.scrollToBottom(animated: false)
                            CATransaction.commit()
                        }
                    }
                }
                onCompleted?(finished && !userInteracting)
            }
        }

        private func scrollToMessage(messageId targetId: String, animated: Bool, nonce: UInt64) {
            guard !isUserInteractingWithScrollView(),
                  let cv = collectionView,
                  let initialIdx = entryIndex(forMessageId: targetId)
            else {
                notifyCancelScrollToMessage(nonce: nonce)
                return
            }
            let initialPath = IndexPath(item: initialIdx, section: 0)
            if let attr = cv.layoutAttributesForItem(at: initialPath) {
                let bounds = scrollBounds()
                let targetY = TimelineViewportPlanner.centeredMessageOffsetY(
                    targetRowMidY: attr.frame.midY,
                    viewportHeight: bounds.viewportHeight,
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY
                )
                setOffsetY(targetY, animated: animated, activeJumpNonce: nonce) { [weak self] finished in
                    guard let self else { return }
                    let wasActiveJump = self.activeAnimatedJumpNonce == nonce
                    if wasActiveJump {
                        self.activeAnimatedJumpNonce = nil
                    }
                    guard let cv = self.collectionView,
                          finished && !self.isUserInteractingWithScrollView(),
                          let currentIdx = self.entryIndex(forMessageId: targetId)
                    else {
                        if wasActiveJump {
                            self.notifyCancelScrollToMessage(nonce: nonce)
                        }
                        return
                    }
                    if animated {
                        let currentPath = IndexPath(item: currentIdx, section: 0)
                        cv.layoutIfNeeded()
                        let isRealized = cv.cellForItem(at: currentPath) != nil
                        let currentAttr = cv.layoutAttributesForItem(at: currentPath)
                        let currentBounds = self.scrollBounds()
                        let refreshedTargetY = currentAttr.map {
                            TimelineViewportPlanner.centeredMessageOffsetY(
                                targetRowMidY: $0.frame.midY,
                                viewportHeight: currentBounds.viewportHeight,
                                minOffsetY: currentBounds.minOffsetY,
                                maxOffsetY: currentBounds.maxOffsetY
                            )
                        }
                        let isOffTarget = refreshedTargetY.map { abs(cv.contentOffset.y - $0) > 4.0 } ?? true
                        if !isRealized || isOffTarget {
                            UIView.performWithoutAnimation {
                                CATransaction.begin()
                                CATransaction.setDisableActions(true)
                                self.withProgrammaticScroll {
                                    cv.scrollToItem(at: currentPath, at: .centeredVertically, animated: false)
                                    cv.layoutIfNeeded()
                                }
                                CATransaction.commit()
                            }
                        }
                    }
                    self.reportViewportStateIfChanged()
                    self.notifyDidScrollToMessage(messageId: targetId, nonce: nonce)
                    if self.isCurrentlyAtBottom() {
                        self.notifyReachedBottom()
                    }
                }
            } else {
                withProgrammaticScroll {
                    cv.scrollToItem(at: initialPath, at: .centeredVertically, animated: false)
                    cv.layoutIfNeeded()
                }
                reportViewportStateIfChanged()
                notifyDidScrollToMessage(messageId: targetId, nonce: nonce)
                if isCurrentlyAtBottom() {
                    notifyReachedBottom()
                }
            }
        }

        private func entryIndex(forMessageId messageId: String) -> Int? {
            entries.firstIndex { entry in
                if case .message(let row) = entry {
                    return row.id == messageId
                }
                return false
            }
        }

        private func entryIndex(forMessageIndex messageIndex: Int) -> Int {
            let headerOffset = entries.first.map {
                if case .loadEarlierHeader = $0 { return 1 } else { return 0 }
            } ?? 0
            return messageIndex + headerOffset
        }

        private func reportViewportStateIfChanged() {
            let atBottom = isCurrentlyAtBottom()
            let roomId = parent.roomId
            let roomSelectionEpoch = parent.roomSelectionEpoch
            let sessionEpoch = parent.sessionEpoch
            let isPositioned = hasCompletedInitialPositioning
            if let last = lastReportedViewportState,
               last.roomId == roomId
                && last.roomSelectionEpoch == roomSelectionEpoch
                && last.sessionEpoch == sessionEpoch
                && last.atBottom == atBottom
                && last.isPositioned == isPositioned
            {
                return
            }
            lastReportedViewportState = (roomId, roomSelectionEpoch, sessionEpoch, atBottom, isPositioned)
            let callback = parent.onViewportStateChanged
            DispatchQueue.main.async {
                callback(roomId, roomSelectionEpoch, sessionEpoch, atBottom, isPositioned)
            }
        }

        private func triggerOlderHistoryIfNeeded() {
            guard let cv = collectionView,
                  TimelineViewportPlanner.shouldAutoTriggerOlderHistory(
                      hasCompletedInitialPositioning: hasCompletedInitialPositioning,
                      hasMoreHistory: parent.hasMoreHistory,
                      isLoadingHistory: parent.isLoadingHistory,
                      hasRequestedForCurrentEntries: hasRequestedAutoPaginateForCurrentEntries,
                      currentOffsetY: cv.contentOffset.y,
                      topInset: cv.adjustedContentInset.top
                  )
            else { return }
            hasRequestedAutoPaginateForCurrentEntries = true
            notifyLoadOlderHistory()
        }

        func applyUpdate(from newParent: NativeTimelineListView<RowContent>, forceReset: Bool) {
            let oldParent = parent
            let oldEntries = entries
            let oldById = entryById
            let oldItems = oldParent.rows.map(\.item)
            let newEntries = buildEntries(from: newParent)
            let newItems = newParent.rows.map(\.item)

            let roomOrSessionChanged = forceReset
                || newParent.roomId != lastRoomId
                || newParent.roomSelectionEpoch != lastRoomSelectionEpoch
                || newParent.sessionEpoch != lastSessionEpoch

            parent = newParent
            lastRoomId = newParent.roomId
            lastRoomSelectionEpoch = newParent.roomSelectionEpoch
            lastSessionEpoch = newParent.sessionEpoch

            let wasAtBottom = roomOrSessionChanged ? true : isCurrentlyAtBottom()
            let visibleAnchors = roomOrSessionChanged ? [] : captureVisibleAnchors()

            let oldIds = oldEntries.map(\.id)
            let newIds = newEntries.map(\.id)
            let structureChanged = oldIds != newIds
            let cursorChanged = newParent.historyNextBatch != oldParent.historyNextBatch

            if roomOrSessionChanged {
                invalidateInFlightAnimations(cancelActiveAnimatedJump: false)
                hasCompletedInitialPositioning = false
                needsInitialPositioningOnLayout = false
                snappedUnreadDividerForRoomId = nil
                hasRequestedAutoPaginateForCurrentEntries = false
                hasDeferredReadReceiptWhileInactive = false
                isPinnedToBottom = true
                dragStartOffsetY = nil
                hasDismissedKeyboardForCurrentDrag = false
                handledScrollToMessageNonce = 0
                lastScrollToBottomTrigger = newParent.scrollToBottomTrigger
                lastPaginationRestoreGeneration = newParent.paginationRestoreGeneration
            } else if TimelineViewportPlanner.shouldResetAutoPaginateLatch(
                structureChanged: structureChanged,
                cursorChanged: cursorChanged
            ) {
                hasRequestedAutoPaginateForCurrentEntries = false
            }

            entries = newEntries
            entryById = Dictionary(newEntries.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })

            guard let cv = collectionView, let dataSource else { return }

            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(newIds, toSection: 0)
            var reconfiguredIds: [String] = []
            if !roomOrSessionChanged {
                reconfiguredIds = newEntries.compactMap { entry -> String? in
                    guard let prev = oldById[entry.id], prev != entry else { return nil }
                    return entry.id
                }
                if !reconfiguredIds.isEmpty {
                    snapshot.reconfigureItems(reconfiguredIds)
                }
            }
            let layoutMutated = structureChanged || !reconfiguredIds.isEmpty

            let hadPreviousTail = !roomOrSessionChanged && oldItems.last != nil
            let didPrepend = !roomOrSessionChanged && !MessengerStore.prependedPrefixIds(
                from: oldItems,
                to: newItems,
                pinnedId: newParent.pinnedSearchMessageId
            ).isEmpty
            let isOlderHistoryPrepend = !roomOrSessionChanged
                && newParent.paginationRestoreGeneration != lastPaginationRestoreGeneration
            lastPaginationRestoreGeneration = newParent.paginationRestoreGeneration
            let didAppendAtTail = hadPreviousTail && newItems.last?.id != oldItems.last?.id && newItems.last != nil

            var pendingAnimatedAction: (() -> Void)?
            var shouldNotifyReachedBottom = false
            var didCompleteInitialPositioningNow = false
            var didStartTailAnimation = false

            // Apply snapshot AND any synchronous offset adjustment inside ONE CATransaction so
            // CoreAnimation never renders an intermediate jumped frame, while suppressing scroll
            // delegate callbacks during snapshot apply & layout clamping.
            UIView.performWithoutAnimation {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                withProgrammaticScroll {
                    dataSource.apply(snapshot, animatingDifferences: false)
                    cv.layoutIfNeeded()

                    if roomOrSessionChanged {
                        shouldNotifyReachedBottom = performInitialPositioningInTransaction()
                        didCompleteInitialPositioningNow = hasCompletedInitialPositioning
                    } else if needsInitialPositioningOnLayout && scrollBounds().viewportHeight > 1 {
                        shouldNotifyReachedBottom = performInitialPositioningInTransaction()
                        didCompleteInitialPositioningNow = hasCompletedInitialPositioning
                    } else if newParent.scrollToBottomTrigger != lastScrollToBottomTrigger {
                        // 1. Explicit jump to bottom button (marks read ONLY once the viewport actually reaches bottom)
                        lastScrollToBottomTrigger = newParent.scrollToBottomTrigger
                        let canceledNonce = newParent.scrollToMessageId != nil ? newParent.scrollToMessageNonce : nil
                        handledScrollToMessageNonce = newParent.scrollToMessageNonce
                        snappedUnreadDividerForRoomId = newParent.roomId
                        invalidateInFlightAnimations()
                        if let canceledNonce {
                            notifyCancelScrollToMessage(nonce: canceledNonce)
                        }
                        pendingAnimatedAction = { [weak self] in
                            self?.scrollToBottom(
                                animated: true,
                                isTailFollow: true,
                                pendingReadReceipt: true
                            ) { [weak self] settled in
                                guard let self, settled, self.isCurrentlyAtBottom() else { return }
                                self.notifyReachedBottom()
                            }
                        }
                    } else if let targetId = newParent.scrollToMessageId,
                              newParent.scrollToMessageNonce != handledScrollToMessageNonce,
                              !isUserInteractingWithScrollView(),
                              entryIndex(forMessageId: targetId) != nil
                    {
                        // 2. Explicit jump to message (search / reply jump)
                        let nonce = newParent.scrollToMessageNonce
                        handledScrollToMessageNonce = nonce
                        snappedUnreadDividerForRoomId = newParent.roomId
                        invalidateInFlightAnimations()
                        pendingAnimatedAction = { [weak self] in
                            self?.scrollToMessage(messageId: targetId, animated: true, nonce: nonce)
                        }
                    } else {
                        // 3. Unread divider arrived for a room we haven't snapped yet
                        if let dividerId = newParent.unreadDividerBeforeEventId,
                           snappedUnreadDividerForRoomId != newParent.roomId,
                           let idx = entryIndex(forMessageId: dividerId)
                        {
                            invalidateInFlightAnimations()
                            snappedUnreadDividerForRoomId = newParent.roomId
                            snapToUnreadDividerInTransaction(entryIndex: idx)
                            hasCompletedInitialPositioning = true
                            needsInitialPositioningOnLayout = false
                            didCompleteInitialPositioningNow = true
                            shouldNotifyReachedBottom = isCurrentlyAtBottom()
                        } else if TimelineViewportPlanner.shouldPreserveScrollAnchor(
                            programmaticAnimationCount: programmaticAnimationCount,
                            didPrepend: didPrepend,
                            isOlderHistoryPrepend: isOlderHistoryPrepend,
                            wasAtBottom: wasAtBottom,
                            layoutMutated: layoutMutated
                        ) {
                            // 4. Synchronous prepend or scrolled-up anchor preservation (0.0pt exact)
                            if let match = TimelineViewportPlanner.resolveSurvivingAnchor(
                                candidates: visibleAnchors,
                                in: newItems
                            ) {
                                let targetIdx = entryIndex(forMessageIndex: match.newIndex)
                                if targetIdx < entries.count {
                                    invalidateInFlightAnimations()
                                    let targetPath = IndexPath(item: targetIdx, section: 0)
                                    cv.scrollToItem(at: targetPath, at: .top, animated: false)
                                    cv.layoutIfNeeded()
                                    if let attr = cv.layoutAttributesForItem(at: targetPath) {
                                        let bounds = scrollBounds()
                                        let targetY = TimelineViewportPlanner.prependRestoreOffsetY(
                                            newRowMinY: attr.frame.minY,
                                            savedOffsetFromViewportTop: match.candidate.offsetFromViewportTop,
                                            minOffsetY: bounds.minOffsetY,
                                            maxOffsetY: bounds.maxOffsetY
                                        )
                                        cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: targetY), animated: false)
                                    }
                                }
                            }
                        } else if TimelineViewportPlanner.shouldFollowTailOnUpdate(
                            didPrepend: didPrepend,
                            isOlderHistoryPrepend: isOlderHistoryPrepend,
                            wasAtBottom: wasAtBottom,
                            programmaticAnimationCount: programmaticAnimationCount,
                            isAnimatingTailFollow: isAnimatingTailFollow,
                            isUserDragging: cv.isDragging || cv.isDecelerating
                        ) {
                            let shouldAnimate = TimelineViewportPlanner.shouldAnimateTailAppend(
                                hasCompletedInitialPositioning: hasCompletedInitialPositioning,
                                hadPreviousTail: hadPreviousTail,
                                isNewTail: didAppendAtTail,
                                scrollToMessageId: newParent.scrollToMessageId,
                                unreadDividerBeforeEventId: newParent.unreadDividerBeforeEventId
                            )
                            let wasAnimatingTailFollow = isAnimatingTailFollow
                            let carriedTailReadReceipt = wasAnimatingTailFollow && tailFollowPendingReadReceipt
                            let hasLiveUnreadAtBottom = (wasAnimatingTailFollow || newParent.unreadCount > oldParent.unreadCount)
                                && newParent.unreadCount > 0
                                && newParent.unreadDividerBeforeEventId == nil
                            let shouldMarkReadAfterScroll = TimelineViewportPlanner.shouldMarkReadAfterTailFollow(
                                carriedTailReadReceipt: carriedTailReadReceipt,
                                didAppendAtTail: didAppendAtTail,
                                hasCompletedInitialPositioning: hasCompletedInitialPositioning,
                                tailIsSent: newItems.last?.sendState == .sent,
                                hasLiveUnreadAtBottom: hasLiveUnreadAtBottom
                            )
                            if shouldAnimate {
                                didStartTailAnimation = true
                                invalidateInFlightAnimations()
                                pendingAnimatedAction = { [weak self] in
                                    self?.scrollToBottom(
                                        animated: true,
                                        isTailFollow: true,
                                        pendingReadReceipt: shouldMarkReadAfterScroll
                                            || (newParent.unreadCount > 0 && newParent.unreadDividerBeforeEventId == nil)
                                    ) { [weak self] settled in
                                        guard let self,
                                              settled,
                                              (shouldMarkReadAfterScroll
                                                || (self.parent.unreadCount > 0 && self.parent.unreadDividerBeforeEventId == nil)),
                                              self.isCurrentlyAtBottom()
                                        else { return }
                                        self.notifyReachedBottom()
                                    }
                                }
                            } else {
                                if isAnimatingTailFollow {
                                    invalidateInFlightAnimations()
                                }
                                scrollToBottom(animated: false)
                                if shouldMarkReadAfterScroll && isCurrentlyAtBottom() {
                                    shouldNotifyReachedBottom = true
                                }
                            }
                        }
                    }

                    if !didStartTailAnimation,
                       !shouldNotifyReachedBottom,
                       !isUserInteractingWithScrollView(),
                       newParent.unreadCount > oldParent.unreadCount,
                       hasCompletedInitialPositioning,
                       programmaticAnimationCount == 0,
                       newParent.unreadDividerBeforeEventId == nil,
                       isCurrentlyAtBottom()
                    {
                        shouldNotifyReachedBottom = true
                    }
                }

                CATransaction.commit()
            }

            if let pendingAnimatedAction {
                pendingAnimatedAction()
            }
            reportViewportStateIfChanged()
            if shouldNotifyReachedBottom {
                notifyReachedBottom()
            }
            if didCompleteInitialPositioningNow || structureChanged || cursorChanged {
                triggerOlderHistoryIfNeeded()
            }
        }

        private func snapToUnreadDividerInTransaction(entryIndex idx: Int) {
            guard let cv = collectionView else { return }
            let path = IndexPath(item: idx, section: 0)
            withProgrammaticScroll {
                cv.scrollToItem(at: path, at: .top, animated: false)
                cv.layoutIfNeeded()
                if let attr = cv.layoutAttributesForItem(at: path) {
                    let bounds = scrollBounds()
                    let targetY = TimelineViewportPlanner.unreadDividerOffsetY(
                        dividerRowMinY: attr.frame.minY,
                        viewportHeight: bounds.viewportHeight,
                        minOffsetY: bounds.minOffsetY,
                        maxOffsetY: bounds.maxOffsetY
                    )
                    cv.setContentOffset(CGPoint(x: cv.contentOffset.x, y: targetY), animated: false)
                }
            }
        }

        private func performInitialPositioningInTransaction() -> Bool {
            guard let cv = collectionView else { return false }
            let bounds = scrollBounds()
            let hasUnreadDividerRow = parent.unreadDividerBeforeEventId.flatMap { entryIndex(forMessageId: $0) } != nil
            let hasPendingExplicitJump = parent.scrollToMessageId != nil
                && parent.scrollToMessageNonce != handledScrollToMessageNonce
            let hasExplicitJumpTarget = hasPendingExplicitJump
                && (parent.scrollToMessageId.flatMap { entryIndex(forMessageId: $0) } != nil)
            guard bounds.viewportHeight > 1,
                  TimelineViewportPlanner.canCompleteInitialPositioning(
                      rowCount: parent.rows.count,
                      unreadDividerBeforeEventId: parent.unreadDividerBeforeEventId,
                      hasUnreadDividerRow: hasUnreadDividerRow,
                      hasExplicitJumpTarget: hasExplicitJumpTarget
                  )
            else {
                needsInitialPositioningOnLayout = true
                return false
            }
            needsInitialPositioningOnLayout = false
            invalidateInFlightAnimations()
            if hasPendingExplicitJump,
               !isUserInteractingWithScrollView(),
               let targetId = parent.scrollToMessageId,
               let idx = entryIndex(forMessageId: targetId)
            {
                let nonce = parent.scrollToMessageNonce
                handledScrollToMessageNonce = nonce
                snappedUnreadDividerForRoomId = parent.roomId
                let path = IndexPath(item: idx, section: 0)
                withProgrammaticScroll {
                    cv.scrollToItem(at: path, at: .centeredVertically, animated: false)
                    cv.layoutIfNeeded()
                }
                hasCompletedInitialPositioning = true
                notifyDidScrollToMessage(messageId: targetId, nonce: nonce)
                return isCurrentlyAtBottom() && !isUserInteractingWithScrollView()
            }
            if let dividerId = parent.unreadDividerBeforeEventId,
               let idx = entryIndex(forMessageId: dividerId)
            {
                snappedUnreadDividerForRoomId = parent.roomId
                snapToUnreadDividerInTransaction(entryIndex: idx)
            } else {
                scrollToBottom(animated: false)
            }
            hasCompletedInitialPositioning = true
            let finalBounds = scrollBounds()
            if finalBounds.viewportHeight > 1 {
                lastKnownViewportHeight = finalBounds.viewportHeight
            }
            if cv.bounds.width > 1 {
                lastKnownViewportWidth = cv.bounds.width
            }
            let atBottom = isCurrentlyAtBottom()
            isPinnedToBottom = atBottom
            return atBottom && !isUserInteractingWithScrollView()
        }

        func handleViewportDidResize() {
            guard programmaticScrollDepth == 0, let cv = collectionView else { return }
            let bounds = scrollBounds()
            if needsInitialPositioningOnLayout && bounds.viewportHeight > 1 {
                lastKnownViewportHeight = bounds.viewportHeight
                if cv.bounds.width > 1 {
                    lastKnownViewportWidth = cv.bounds.width
                }
                positionInitialViewport()
                return
            }
            guard hasCompletedInitialPositioning, bounds.viewportHeight > 1 else { return }

            let wasPinned = isPinnedToBottom
            let prevH = lastKnownViewportHeight
            let prevW = lastKnownViewportWidth
            let prevOffsetY = cv.contentOffset.y
            lastKnownViewportHeight = bounds.viewportHeight
            if cv.bounds.width > 1 {
                lastKnownViewportWidth = cv.bounds.width
            }

            let widthChanged = prevW > 1 && cv.bounds.width > 1 && abs(cv.bounds.width - prevW) > 0.5
            let targetY: CGFloat?
            if widthChanged && wasPinned && !isUserInteractingWithScrollView() {
                targetY = TimelineViewportPlanner.bottomOffsetY(
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY
                )
            } else {
                targetY = TimelineViewportPlanner.verticalResizeTargetOffsetY(
                    wasPinnedToBottom: wasPinned,
                    previousOffsetY: prevOffsetY,
                    previousViewportHeight: prevH,
                    newViewportHeight: bounds.viewportHeight,
                    minOffsetY: bounds.minOffsetY,
                    maxOffsetY: bounds.maxOffsetY,
                    isUserInteracting: isUserInteractingWithScrollView()
                )
            }

            if let targetY,
               programmaticAnimationCount == 0,
               abs(targetY - cv.contentOffset.y) > 0.5
            {
                withProgrammaticScroll {
                    let point = CGPoint(x: cv.contentOffset.x, y: targetY)
                    if UIView.inheritedAnimationDuration > 0 {
                        // Animate in lockstep with UIKit/SwiftUI keyboard slide transaction.
                        cv.contentOffset = point
                    } else {
                        cv.setContentOffset(point, animated: false)
                    }
                }
            }

            isPinnedToBottom = wasPinned || isCurrentlyAtBottom()
            reportViewportStateIfChanged()
        }

        private func positionInitialViewport() {
            var shouldNotifyReachedBottom = false
            UIView.performWithoutAnimation {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                withProgrammaticScroll {
                    shouldNotifyReachedBottom = performInitialPositioningInTransaction()
                }
                CATransaction.commit()
            }
            reportViewportStateIfChanged()
            if shouldNotifyReachedBottom {
                notifyReachedBottom()
            }
            if hasCompletedInitialPositioning {
                triggerOlderHistoryIfNeeded()
            }
        }

        private func notifyDidScrollToMessage(messageId: String, nonce: UInt64) {
            let roomId = parent.roomId
            let roomSelectionEpoch = parent.roomSelectionEpoch
            let sessionEpoch = parent.sessionEpoch
            let callback = parent.onDidScrollToMessage
            DispatchQueue.main.async {
                callback(roomId, roomSelectionEpoch, sessionEpoch, messageId, nonce)
            }
        }

        private func notifyCancelScrollToMessage(nonce: UInt64) {
            let roomId = parent.roomId
            let roomSelectionEpoch = parent.roomSelectionEpoch
            let sessionEpoch = parent.sessionEpoch
            let callback = parent.onCancelScrollToMessage
            DispatchQueue.main.async {
                callback(roomId, roomSelectionEpoch, sessionEpoch, nonce)
            }
        }

        @discardableResult
        private func executePendingMessageJumpIfReady() -> Bool {
            guard hasCompletedInitialPositioning,
                  !isUserInteractingWithScrollView(),
                  let targetId = parent.scrollToMessageId,
                  parent.scrollToMessageNonce != handledScrollToMessageNonce,
                  entryIndex(forMessageId: targetId) != nil
            else { return false }
            let nonce = parent.scrollToMessageNonce
            handledScrollToMessageNonce = nonce
            snappedUnreadDividerForRoomId = parent.roomId
            invalidateInFlightAnimations()
            scrollToMessage(messageId: targetId, animated: true, nonce: nonce)
            return true
        }

        // MARK: - UIScrollViewDelegate

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            dragStartOffsetY = scrollView.contentOffset.y
            hasDismissedKeyboardForCurrentDrag = false
            let isPending = parent.scrollToMessageId != nil
                && parent.scrollToMessageNonce != handledScrollToMessageNonce
            if TimelineViewportPlanner.shouldCancelPendingJumpOnUserScroll(
                scrollToMessageId: parent.scrollToMessageId,
                isPendingJump: isPending,
                targetExistsInTimeline: parent.scrollToMessageId.flatMap { entryIndex(forMessageId: $0) } != nil
            ) {
                let nonce = parent.scrollToMessageNonce
                handledScrollToMessageNonce = nonce
                notifyCancelScrollToMessage(nonce: nonce)
            }
            if programmaticAnimationCount > 0 || isAnimatingTailFollow {
                invalidateInFlightAnimations()
            }
            hasDeferredReadReceiptWhileInactive = false
        }

        func scrollViewWillEndDragging(
            _ scrollView: UIScrollView,
            withVelocity velocity: CGPoint,
            targetContentOffset: UnsafeMutablePointer<CGPoint>
        ) {
            if TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: dragStartOffsetY,
                currentOffsetY: scrollView.contentOffset.y,
                velocityY: velocity.y,
                isUserDragging: true,
                hasAlreadyDismissed: hasDismissedKeyboardForCurrentDrag
            ) {
                hasDismissedKeyboardForCurrentDrag = true
                scrollView.window?.endEditing(true)
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            dragStartOffsetY = nil
            hasDismissedKeyboardForCurrentDrag = false
            guard !decelerate else { return }
            if executePendingMessageJumpIfReady() {
                return
            }
            guard hasCompletedInitialPositioning,
                  programmaticAnimationCount == 0,
                  isCurrentlyAtBottom()
            else { return }
            notifyReachedBottom()
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            if executePendingMessageJumpIfReady() {
                return
            }
            guard hasCompletedInitialPositioning,
                  programmaticAnimationCount == 0,
                  isCurrentlyAtBottom()
            else { return }
            notifyReachedBottom()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard programmaticScrollDepth == 0 && programmaticAnimationCount == 0 else { return }
            let bounds = scrollBounds()
            if TimelineViewportPlanner.isViewportHeightResize(
                previousHeight: lastKnownViewportHeight,
                currentHeight: bounds.viewportHeight
            ) {
                // Delegate keyboard/composer vertical resize without clobbering `isPinnedToBottom`.
                handleViewportDidResize()
                return
            }
            if bounds.viewportHeight > 1 {
                lastKnownViewportHeight = bounds.viewportHeight
            }
            if scrollView.bounds.width > 1 {
                lastKnownViewportWidth = scrollView.bounds.width
            }
            let atBottom = isCurrentlyAtBottom()
            isPinnedToBottom = atBottom
            if !atBottom {
                hasDeferredReadReceiptWhileInactive = false
            }
            if scrollView.isDragging,
               TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                   dragStartOffsetY: dragStartOffsetY,
                   currentOffsetY: scrollView.contentOffset.y,
                   velocityY: nil,
                   isUserDragging: true,
                   hasAlreadyDismissed: hasDismissedKeyboardForCurrentDrag
               )
            {
                hasDismissedKeyboardForCurrentDrag = true
                scrollView.window?.endEditing(true)
            }
            reportViewportStateIfChanged()
            if atBottom && hasCompletedInitialPositioning && !isUserInteractingWithScrollView() {
                notifyReachedBottom()
            }
            triggerOlderHistoryIfNeeded()
        }
    }
}
#endif
