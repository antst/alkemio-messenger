import AlkemioFFI
import LiveKit
import SwiftUI
#if os(iOS)
import Photos
import PhotosUI
import UIKit
#endif

// MARK: - Swipe-Left-to-Reply Message Row (§8.5)

/// Wraps a mobile message row with a Telegram-grade swipe-left-to-reply gesture that arms at
/// `56 pt` with a light haptic and avoids colliding with iOS's left-edge back navigation gesture.
public struct MobileSwipeToReplyRow<Content: View>: View {
    public static var armThreshold: CGFloat { 56 }
    public static var maxDragOffset: CGFloat { 78 }

    let onReply: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat = 0
    @State private var armed: Bool = false

    public init(onReply: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.onReply = onReply
        self.content = content
    }

    public var body: some View {
        ZStack(alignment: .trailing) {
            // Trailing reply indicator revealed as the message drags left
            if dragOffset < -8 {
                let progress = min(1, abs(dragOffset) / Self.armThreshold)
                ZStack {
                    Circle()
                        .fill(armed ? ClarityTokens.Colors.accent : ClarityTokens.Colors.surfaceRaised)
                        .frame(width: 32, height: 32)
                    ClarityIconView(.messageReply, size: 15, lineWidth: 1.9)
                        .foregroundStyle(
                            armed ? ClarityTokens.Colors.textOnAccent : ClarityTokens.Colors.textSecondary
                        )
                }
                .scaleEffect(0.75 + 0.25 * progress)
                .opacity(progress)
                .padding(.trailing, 14)
            }

            content()
                .offset(x: dragOffset)
                #if os(iOS)
                .background(
                    HorizontalLeftSwipeInstaller(
                        onChanged: { translationX in
                            let clamped = max(-Self.maxDragOffset, min(0, translationX * 0.72))
                            dragOffset = clamped
                            let nowArmed = abs(clamped) >= Self.armThreshold
                            if nowArmed && !armed {
                                armed = true
                                MobileHaptics.light()
                            } else if !nowArmed && armed {
                                armed = false
                            }
                        },
                        onEnded: {
                            let shouldTrigger = armed
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                                dragOffset = 0
                                armed = false
                            }
                            if shouldTrigger {
                                onReply()
                            }
                        }
                    )
                )
                #endif
        }
    }
}

#if os(iOS)
/// Attaches a `UIPanGestureRecognizer` to the row's hosting container whose
/// `gestureRecognizerShouldBegin` strictly requires a leftward horizontal velocity
/// (`v.x < 0 && abs(v.x) > abs(v.y) * 1.5`). Unlike SwiftUI's `DragGesture`, this NEVER claims
/// vertical drags from the parent `UIScrollView`/`UITableView`, eliminating frozen chat scrolling.
private struct HorizontalLeftSwipeInstaller: UIViewRepresentable {
    let onChanged: (CGFloat) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChanged: onChanged, onEnded: onEnded)
    }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onSuperviewChanged = { [weak coordinator = context.coordinator] host in
            coordinator?.attach(to: host)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.attach(to: uiView.superview)
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class AnchorView: UIView {
        var onSuperviewChanged: ((UIView?) -> Void)?

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            onSuperviewChanged?(superview)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChanged: (CGFloat) -> Void
        var onEnded: () -> Void
        private weak var attachedView: UIView?
        private var panGesture: UIPanGestureRecognizer?

        init(onChanged: @escaping (CGFloat) -> Void, onEnded: @escaping () -> Void) {
            self.onChanged = onChanged
            self.onEnded = onEnded
        }

        func attach(to view: UIView?) {
            guard attachedView !== view else { return }
            detach()
            guard let view else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = true
            view.addGestureRecognizer(pan)
            attachedView = view
            panGesture = pan
        }

        func detach() {
            if let view = attachedView, let pan = panGesture {
                view.removeGestureRecognizer(pan)
            }
            attachedView = nil
            panGesture = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view
            else { return false }
            let velocity = pan.velocity(in: view)
            return velocity.x < -20 && abs(velocity.x) > abs(velocity.y) * 1.5
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            switch pan.state {
            case .began, .changed:
                let tx = pan.translation(in: view).x
                onChanged(tx)
            case .ended, .cancelled, .failed:
                onEnded()
            default:
                break
            }
        }
    }
}
#endif

// MARK: - Telegram-Style Long-Press Message Overlay (§8.5)

/// Telegram-style blurred overlay lifting a message with a 6-emoji quick reaction bar
/// (from Rust `topReactionEmojis(limit: 6)` + `"+"` full emoji picker) above, and a clean
/// Clarity action list below.
public struct TelegramLongPressOverlay: View {
    public let item: FfiTimelineItem
    @Bindable var store: MessengerStore
    public let onDismiss: () -> Void
    public let onOpenEmojiPicker: () -> Void
    public let onOpenReactionsSheet: () -> Void
    public let onOpenReadBySheet: (([FfiMessageReader]) -> Void)?
    public let onRequestDelete: ((FfiTimelineItem) -> Void)?
    @State private var selectedExcerpt: String? = nil

    public init(
        item: FfiTimelineItem,
        store: MessengerStore,
        onDismiss: @escaping () -> Void,
        onOpenEmojiPicker: @escaping () -> Void,
        onOpenReactionsSheet: @escaping () -> Void,
        onOpenReadBySheet: (([FfiMessageReader]) -> Void)? = nil,
        onRequestDelete: ((FfiTimelineItem) -> Void)? = nil
    ) {
        self.item = item
        self.store = store
        self.onDismiss = onDismiss
        self.onOpenEmojiPicker = onOpenEmojiPicker
        self.onOpenReactionsSheet = onOpenReactionsSheet
        self.onOpenReadBySheet = onOpenReadBySheet
        self.onRequestDelete = onRequestDelete
    }

    private var quickEmojis: [String] {
        let top = Array(store.topReactionEmojis.prefix(6))
        return top.isEmpty ? EmojiCatalog.defaultQuickEmojis : top
    }

    public var body: some View {
        let liveItem = store.timeline.first(where: { $0.id == item.id }) ?? item
        ZStack {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.28))
                .ignoresSafeArea(edges: .vertical)
                .onTapGesture { onDismiss() }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: ClarityTokens.Space.s12) {
                    // 1. Top 6-emoji quick reaction pill bar + "+" full Rust picker
                    HStack(spacing: 6) {
                        ForEach(quickEmojis, id: \.self) { emoji in
                            Button {
                                MobileHaptics.light()
                                onDismiss()
                                Task { await store.toggleReaction(on: liveItem, emoji: emoji) }
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 24))
                                    .frame(width: 38, height: 38)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("React with \(emoji)")
                        }

                        Button {
                            onDismiss()
                            onOpenEmojiPicker()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .frame(width: 34, height: 34)
                                .background(ClarityTokens.Colors.surfaceRaised, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ClarityStrings.a11yChooseEmoji)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        ClarityTokens.Colors.surfaceOverlay,
                        in: Capsule(style: .circular)
                    )
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                    .shadow(
                        color: ClarityTokens.Elevation.e2.color,
                        radius: ClarityTokens.Elevation.e2.radius,
                        x: ClarityTokens.Elevation.e2.x,
                        y: ClarityTokens.Elevation.e2.y
                    )

                    // 2. Lifted message preview card (height-bounded so action rows are always reachable)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            AvatarView(
                                monogram: liveItem.senderAvatarMonogram,
                                colorIndex: liveItem.senderAvatarColorIndex,
                                avatarMxc: liveItem.senderAvatarMxc,
                                size: 26,
                                store: store
                            )
                            Text(store.displayName(for: liveItem.senderId, fallback: liveItem.senderName))
                                .font(ClarityTokens.Typography.rowTitle.font)
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            Spacer()
                            Text(formatMessageTime(liveItem.timestampMs))
                                .font(ClarityTokens.Typography.badge.font)
                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        }
                        if liveItem.replyToId != nil {
                            let quoteExcerpt = liveItem.replyQuoteExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let isQuoteReply = quoteExcerpt.map { !$0.isEmpty } ?? false
                            let resolvedSender = liveItem.replySenderName ?? ClarityStrings.timelineReply
                            let resolvedPreview: String = {
                                if let quoteExcerpt, !quoteExcerpt.isEmpty {
                                    return quoteExcerpt
                                }
                                return liveItem.replyPreviewSnippet ?? ""
                            }()
                            HStack(alignment: .top, spacing: 8) {
                                Capsule()
                                    .fill(ClarityTokens.Colors.accent)
                                    .frame(width: 2.5)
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
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 8)
                            .background(
                                ClarityTokens.Colors.accent.opacity(0.08),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        #if os(iOS)
                        let displayBody = liveItem.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !displayBody.isEmpty {
                            MobileSelectableMessageTextView(
                                text: liveItem.bodyPlain,
                                fontSize: ClarityTokens.Typography.body.size,
                                selectedText: $selectedExcerpt
                            )
                        } else {
                            let effectiveDisplayBlocks = liveItem.displayRichBlocks.isEmpty ? liveItem.richBlocks : liveItem.displayRichBlocks
                            RichMessageView(
                                blocks: effectiveDisplayBlocks,
                                fallbackPlain: liveItem.bodyPlain,
                                fontSize: ClarityTokens.Typography.body.size
                            )
                        }
                        #else
                        let effectiveDisplayBlocks = liveItem.displayRichBlocks.isEmpty ? liveItem.richBlocks : liveItem.displayRichBlocks
                        RichMessageView(
                            blocks: effectiveDisplayBlocks,
                            fallbackPlain: liveItem.bodyPlain,
                            fontSize: ClarityTokens.Typography.body.size
                        )
                        #endif
                    }
                    .padding(ClarityTokens.Space.s12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        ClarityTokens.Colors.surfaceCanvas,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.accent.opacity(0.35), lineWidth: 1)
                    )
                    .shadow(
                        color: ClarityTokens.Elevation.e2.color,
                        radius: ClarityTokens.Elevation.e2.radius,
                        x: ClarityTokens.Elevation.e2.x,
                        y: ClarityTokens.Elevation.e2.y
                    )

                    // 3. Action list card below
                    let seenReaders = store.messageReaders(for: liveItem)
                    VStack(spacing: 0) {
                        if !seenReaders.isEmpty {
                            Button {
                                MobileHaptics.light()
                                onDismiss()
                                onOpenReadBySheet?(seenReaders)
                            } label: {
                                SeenBySummaryRowView(readers: seenReaders, store: store)
                                    .padding(.horizontal, ClarityTokens.Space.s16)
                                    .frame(height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            actionDivider
                        }
                        actionRow(icon: .messageReply, title: ClarityStrings.timelineReply) {
                            store.beginReply(to: liveItem)
                            onDismiss()
                        }
                        if !liveItem.bodyPlain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let quotePayload = selectedExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let hasSelection = quotePayload.map { !$0.isEmpty } ?? false
                            actionDivider
                            actionRow(
                                icon: .messageReply,
                                title: hasSelection ? "Quote Selection" : "Quote"
                            ) {
                                store.beginQuotedReply(
                                    to: liveItem,
                                    quote: hasSelection ? quotePayload! : liveItem.bodyPlain
                                )
                                onDismiss()
                            }
                        }
                        actionDivider
                        actionRow(icon: .messageThread, title: ClarityStrings.composerPlaceholderThread) {
                            store.openThread(rootMessageId: liveItem.threadRootId ?? liveItem.id)
                            onDismiss()
                        }
                        actionDivider
                        let copyPayload = selectedExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
                        let hasCopySelection = copyPayload.map { !$0.isEmpty } ?? false
                        actionRow(
                            icon: .messageCopy,
                            title: hasCopySelection ? "Copy Selection" : ClarityStrings.timelineCopyMessage
                        ) {
                            let textToCopy = hasCopySelection ? copyPayload! : liveItem.bodyPlain
                            #if os(iOS)
                            UIPasteboard.general.string = textToCopy
                            #elseif os(macOS)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(textToCopy, forType: .string)
                            #endif
                            onDismiss()
                        }
                        if liveItem.sendState == .sent {
                            actionDivider
                            actionRow(icon: .messageForward, title: ClarityStrings.timelineForwardMessage) {
                                store.forwardMessageTarget = liveItem
                                onDismiss()
                            }
                        }
                        if !liveItem.reactions.isEmpty {
                            actionDivider
                            actionRow(icon: .composerEmoji, title: ClarityStrings.timelineViewReactions) {
                                onDismiss()
                                onOpenReactionsSheet()
                            }
                        }
                        if MessengerStore.canEditMessage(liveItem, myActorId: store.myActorId) {
                            actionDivider
                            actionRow(icon: .messageEdit, title: ClarityStrings.timelineEditMessage) {
                                store.beginEdit(item: liveItem)
                                onDismiss()
                            }
                        }
                        if MessengerStore.canDeleteMessage(liveItem, myActorId: store.myActorId) {
                            actionDivider
                            actionRow(
                                icon: .messageDelete,
                                title: ClarityStrings.timelineDeleteMessage,
                                isDestructive: true
                            ) {
                                onDismiss()
                                if let onRequestDelete {
                                    onRequestDelete(liveItem)
                                } else {
                                    Task { await store.redact(item: liveItem) }
                                }
                            }
                        }
                    }
                    .frame(width: 248)
                    .background(
                        ClarityTokens.Colors.surfaceOverlay,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                    .shadow(
                        color: ClarityTokens.Elevation.e2.color,
                        radius: ClarityTokens.Elevation.e2.radius,
                        x: ClarityTokens.Elevation.e2.x,
                        y: ClarityTokens.Elevation.e2.y
                    )
                }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, ClarityTokens.Space.s16)
                .padding(.vertical, ClarityTokens.Space.s24)
                .frame(maxWidth: .infinity)
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { onDismiss() }
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ClarityStrings.a11yMessageActions)
    }

    private func actionRow(
        icon: ClarityIcon,
        title: String,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: ClarityTokens.Space.s12) {
                Text(title)
                    .font(ClarityTokens.Typography.body.font)
                    .foregroundStyle(
                        isDestructive ? ClarityTokens.Colors.danger : ClarityTokens.Colors.textPrimary
                    )
                Spacer()
                ClarityIconView(icon, size: 16, lineWidth: 1.75)
                    .foregroundStyle(
                        isDestructive ? ClarityTokens.Colors.danger : ClarityTokens.Colors.textSecondary
                    )
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var actionDivider: some View {
        Rectangle()
            .fill(ClarityTokens.Colors.separator)
            .frame(height: 1)
    }
}

// MARK: - Reactions Bottom Sheet (§8.5)

/// Medium/expandable reactions bottom sheet (`"All N"` + per-emoji tabs) opened on
/// long-press of a reaction pill or via the long-press action menu.
public struct ReactionsBottomSheet: View {
    public let item: FfiTimelineItem
    @Bindable var store: MessengerStore
    @State private var selectedEmoji: String?
    @State private var senders: [FfiReactionSender] = []
    @State private var isLoading: Bool = true

    public init(item: FfiTimelineItem, store: MessengerStore, initialEmoji: String? = nil) {
        self.item = item
        self.store = store
        self._selectedEmoji = State(initialValue: initialEmoji)
    }

    private var filteredSenders: [FfiReactionSender] {
        guard let selectedEmoji else { return senders }
        return senders.filter { $0.emojiKey == selectedEmoji }
    }

    public var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: ClarityTokens.Space.s8) {
                    let totalCount = item.reactions.reduce(UInt32(0)) { $0 + $1.count }
                    tabChip(label: "All \(totalCount)", isSelected: selectedEmoji == nil) {
                        selectedEmoji = nil
                    }
                    ForEach(item.reactions, id: \.key) { group in
                        tabChip(label: "\(group.key) \(group.count)", isSelected: selectedEmoji == group.key) {
                            selectedEmoji = group.key
                        }
                    }
                }
                .padding(.horizontal, ClarityTokens.Space.s16)
                .padding(.vertical, ClarityTokens.Space.s12)
            }

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredSenders, id: \.eventId) { sender in
                    HStack(spacing: ClarityTokens.Space.s12) {
                        AvatarView(
                            monogram: sender.avatarMonogram,
                            colorIndex: sender.avatarColorIndex,
                            avatarMxc: sender.avatarMxc,
                            size: 34,
                            store: store
                        )
                        Text(sender.displayName ?? sender.actorId)
                            .font(ClarityTokens.Typography.rowTitle.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        Spacer()
                        Text(sender.emojiKey)
                            .font(.system(size: 18))
                    }
                }
                .listStyle(.plain)
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .task {
            isLoading = true
            senders = await store.loadMessageReactions(roomId: item.roomId, targetEventId: item.id)
            isLoading = false
        }
    }

    private func tabChip(label: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(
                    isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                )
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                    in: Capsule(style: .circular)
                )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Mobile Media Lightbox (§8.5)

/// Edge-to-edge mobile media lightbox with tap-to-toggle chrome, pinch zoom up to 800%,
/// double-tap `Fit ↔ 2.5×`, vertical drag-to-dismiss, and Save to Photos (`PHPhotoLibrary` add-only).
public struct MobileMediaLightboxView: View {
    public let item: LightboxMediaItem
    @Bindable var store: MessengerStore
    public let onDismiss: () -> Void

    @State private var showChrome: Bool = true
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var dragDismissY: CGFloat = 0
    @State private var panOffset: CGSize = .zero
    @State private var panStartOffset: CGSize = .zero
    @State private var saveStatusText: String?

    public init(item: LightboxMediaItem, store: MessengerStore, onDismiss: @escaping () -> Void) {
        self.item = item
        self.store = store
        self.onDismiss = onDismiss
    }

    public var body: some View {
        ZStack {
            Color.black
                .opacity(max(0.25, 1.0 - abs(dragDismissY) / 320.0))
                .ignoresSafeArea()

            CachedMediaImageView(
                mxcUri: item.mxcUri,
                maxWidth: 1200,
                maxHeight: 1200,
                store: store
            )
            .scaleEffect(zoomScale)
            .offset(
                x: zoomScale > 1.01 ? panOffset.width : 0,
                y: zoomScale > 1.01 ? panOffset.height : dragDismissY
            )
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        zoomScale = min(8.0, max(1.0, lastZoomScale * value))
                    }
                    .onEnded { _ in
                        lastZoomScale = zoomScale
                        if zoomScale <= 1.01 {
                            panOffset = .zero
                            panStartOffset = .zero
                        }
                    }
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { value in
                        if zoomScale > 1.01 {
                            panOffset = CGSize(
                                width: panStartOffset.width + value.translation.width,
                                height: panStartOffset.height + value.translation.height
                            )
                        } else if abs(value.translation.height) > abs(value.translation.width) {
                            dragDismissY = value.translation.height
                        }
                    }
                    .onEnded { value in
                        if zoomScale > 1.01 {
                            panStartOffset = panOffset
                        } else if abs(value.translation.height) > 110 {
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                dragDismissY = 0
                            }
                        }
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if zoomScale > 1.05 {
                        zoomScale = 1.0
                        lastZoomScale = 1.0
                        panOffset = .zero
                        panStartOffset = .zero
                    } else {
                        zoomScale = 2.5
                        lastZoomScale = 2.5
                    }
                }
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showChrome.toggle()
                }
            }

            if showChrome {
                VStack {
                    HStack {
                        Button(action: onDismiss) {
                            ClarityIconView(.actionClose, size: 17, lineWidth: 2)
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(ClarityTokens.Colors.surfaceHud, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ClarityStrings.inspectorClose)

                        Spacer()

                        if let status = saveStatusText {
                            Text(status)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                        }

                        #if os(iOS)
                        Button {
                            Task { await saveToPhotos() }
                        } label: {
                            ClarityIconView(.mediaDownload, size: 17, lineWidth: 1.9)
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(ClarityTokens.Colors.surfaceHud, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Save to Photos")
                        #endif
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    Spacer()
                }
            }
        }
        #if !os(macOS)
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        #endif
    }

    #if os(iOS)
    private func saveToPhotos() async {
        guard let url = await store.resolveMediaURL(mxcUri: item.mxcUri, thumbWidth: nil, thumbHeight: nil) else {
            return
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveStatusText = "Photos access denied"
            return
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
            }
            saveStatusText = "Saved to Photos"
        } catch {
            saveStatusText = "Couldn't save photo"
        }
    }
    #endif
}

// MARK: - Mobile Call Stage & Minimized Bubble (§8.6)

/// Compact phone Call Stage: 1 full screen, 2 stacked + draggable local PiP corner tile,
/// 3–4 2×2, 5–6 2×3, and mobile bottom capsule (`Mic`, `Camera`, `Flip`, `Speaker`, `Leave`).
public struct MobileCallStageView: View {
    @Bindable var store: MessengerStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pipBaseOffset: CGSize = .zero
    @State private var pipDragOffset: CGSize = .zero
    @State private var isSpeakerEnabled: Bool = true
    private let fixedElapsedSeconds: UInt64?

    public init(store: MessengerStore, fixedElapsedSeconds: UInt64? = nil) {
        self.store = store
        self.fixedElapsedSeconds = fixedElapsedSeconds
    }

    public var body: some View {
        ZStack {
            ClarityTokens.Colors.surfaceStage
                .ignoresSafeArea()

            // Adaptive mobile participant layout
            mobileStageGrid
                .padding(.top, 64)
                .padding(.bottom, 108)
                .padding(.horizontal, 12)

            // Top bar: room + live elapsed timer + minimize button
            VStack {
                HStack {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(ClarityTokens.Colors.success)
                            .frame(width: 8, height: 8)
                        Text(store.activeCall?.roomTitle ?? ClarityStrings.appName)
                            .font(ClarityTokens.Typography.rowTitle.font)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(Color.white.opacity(0.45))
                        if let fixedElapsedSeconds {
                            Text(formatCallElapsedDuration(elapsedSecs: fixedElapsedSeconds))
                                .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                                .foregroundStyle(Color.white.opacity(0.82))
                        } else {
                            SwiftUI.TimelineView(.periodic(from: .now, by: 1.0)) { context in
                                let started = store.activeCall?.startedAt ?? context.date
                                let elapsed = UInt64(max(0, context.date.timeIntervalSince(started)))
                                Text(formatCallElapsedDuration(elapsedSecs: elapsed))
                                    .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                                    .foregroundStyle(Color.white.opacity(0.82))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))

                    Spacer()

                    HStack(spacing: 8) {
                        Button {
                            store.toggleCallChat()
                        } label: {
                            ZStack(alignment: .topTrailing) {
                                ClarityIconView(.callChat, size: 16, lineWidth: 1.8)
                                    .foregroundStyle(store.isCallChatVisible ? ClarityTokens.Colors.textOnAccent : .white)
                                    .frame(width: 44, height: 44)
                                    .background(
                                        store.isCallChatVisible ? ClarityTokens.Colors.accent : ClarityTokens.Colors.surfaceHud,
                                        in: Circle()
                                    )
                                if store.callRoomUnreadCount > 0 && !store.isCallChatVisible {
                                    Text("\(min(store.callRoomUnreadCount, 99))")
                                        .font(ClarityTokens.Typography.badge.font.weight(.bold))
                                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
                                        .offset(x: 4, y: -2)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(store.isCallChatVisible ? ClarityStrings.callsHideChat : ClarityStrings.callsShowChat)

                        Button {
                            store.showCallStage = false
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(ClarityTokens.Colors.surfaceHud, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ClarityStrings.callsBackToChat)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)

                Spacer()
            }

            // Bottom floating mobile call capsule (Mic, Camera, Flip, Speaker, Leave)
            VStack {
                Spacer()
                HStack(spacing: 10) {
                    mobileHudCircle(
                        icon: store.isCallMicEnabled ? .composerMic : .composerMicOff,
                        label: store.isCallMicEnabled ? ClarityStrings.callsMuteMic : ClarityStrings.callsUnmuteMic,
                        isAlert: !store.isCallMicEnabled
                    ) {
                        Task { await store.toggleCallMic() }
                    }

                    mobileHudCircle(
                        icon: store.isCallCameraEnabled ? .callVideo : .callVideoOff,
                        label: store.isCallCameraEnabled ? ClarityStrings.callsCameraOff : ClarityStrings.callsCameraOn,
                        isActive: store.isCallCameraEnabled
                    ) {
                        Task { await store.toggleCallCamera() }
                    }

                    if store.isCallCameraEnabled {
                        Button {
                            MobileHaptics.light()
                            Task { await store.switchCallCameraPosition() }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.camera")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 48, height: 48)
                                .background(Color.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Flip camera")
                    }

                    mobileHudCircle(
                        icon: .callSpeaker,
                        label: ClarityStrings.callsAudioDevices,
                        isActive: isSpeakerEnabled
                    ) {
                        isSpeakerEnabled.toggle()
                        #if os(iOS)
                        IOSCallKitCoordinator.shared.setSpeakerOutputEnabled(isSpeakerEnabled)
                        #endif
                    }

                    Button(role: .destructive) {
                        Task { await store.leaveActiveCall() }
                    } label: {
                        HStack(spacing: 6) {
                            ClarityIconView(.callPhoneOff, size: 16, lineWidth: 2)
                            Text(ClarityStrings.callsLeave)
                                .font(ClarityTokens.Typography.bodySmall.font.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                        .background(ClarityTokens.Colors.danger, in: Capsule(style: .circular))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ClarityStrings.callsLeave)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                )
                .padding(.bottom, 22)
            }
        }
        .onAppear {
            #if os(iOS)
            isSpeakerEnabled = IOSCallKitCoordinator.shared.isSpeakerOutputEnabled
            #endif
        }
        .sheet(isPresented: $store.isCallChatVisible) {
            InCallChatPane(store: store, showCloseButton: true)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private var mobileStageGrid: some View {
        let remotes = store.callParticipants.filter { !$0.isLocal }
        let local = store.callParticipants.first(where: { $0.isLocal })
        let sharePresenter = store.callParticipants.first(where: { !$0.isLocal && $0.screenShareVideoTrack != nil })
            ?? store.callParticipants.first(where: { $0.screenShareVideoTrack != nil })

        if let sharePresenter, let shareTrack = sharePresenter.screenShareVideoTrack {
            let tileLabel: String = sharePresenter.isLocal
                ? "Your screen"
                : ClarityStrings.callsScreenShareTile.replacingOccurrences(
                    of: "{name}",
                    with: normalizeCallParticipantName(rawName: sharePresenter.name, isLocal: false)
                )
            VStack(spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    SwiftUIVideoView(shareTrack, layoutMode: .fit, mirrorMode: .off)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.accent.opacity(0.6), lineWidth: 1.5)
                        )
                    HStack(spacing: 6) {
                        Circle()
                            .fill(ClarityTokens.Colors.accent)
                            .frame(width: 7, height: 7)
                        Text(tileLabel)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                    .padding(10)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(store.callParticipants) { participant in
                            mobileParticipantTile(participant, avatarSize: 32)
                                .frame(width: 112, height: 84)
                        }
                    }
                }
                .frame(height: 88)
            }
        } else if store.callParticipants.count == 2, let remote = remotes.first, let local {
            // 2-person mobile call: remote fills stage + draggable local corner PiP
            ZStack(alignment: .topTrailing) {
                mobileParticipantTile(remote, avatarSize: 80)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                mobileParticipantTile(local, avatarSize: 40)
                    .frame(width: 112, height: 152)
                    .shadow(color: .black.opacity(0.35), radius: 10, x: 0, y: 4)
                    .offset(
                        x: pipBaseOffset.width + pipDragOffset.width,
                        y: pipBaseOffset.height + pipDragOffset.height
                    )
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                pipDragOffset = value.translation
                            }
                            .onEnded { value in
                                pipBaseOffset = CGSize(
                                    width: pipBaseOffset.width + value.translation.width,
                                    height: pipBaseOffset.height + value.translation.height
                                )
                                pipDragOffset = .zero
                            }
                    )
                    .padding(12)
            }
        } else if store.callParticipants.count == 1, let sole = store.callParticipants.first {
            mobileParticipantTile(sole, avatarSize: 80)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 2)
            GeometryReader { geo in
                let visibleRows = min(3, max(1, (store.callParticipants.count + 1) / 2))
                let tileH = max(140, (geo.size.height - CGFloat(visibleRows - 1) * 10) / CGFloat(visibleRows))
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(store.callParticipants) { participant in
                            mobileParticipantTile(participant, avatarSize: 52)
                                .frame(height: tileH)
                        }
                    }
                }
            }
        }
    }

    private func mobileParticipantTile(_ participant: CallParticipantState, avatarSize: CGFloat) -> some View {
        let displayName = normalizeCallParticipantName(
            rawName: participant.name,
            isLocal: participant.isLocal
        )
        let monogram: String = participant.isLocal
            ? (store.myProfile?.avatarMonogram ?? UserFacingError.participantInitials(for: participant.name))
            : UserFacingError.participantInitials(for: participant.name)
        let colorIdx: UInt8 = participant.isLocal
            ? (store.myProfile?.avatarColorIndex ?? 0)
            : ClarityAvatarPalette.colorIndex(for: participant.id)
        let ringColor = participant.isSpeaking
            ? ClarityTokens.Colors.success
            : Color.white.opacity(0.14)

        return ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.07))

            if let shareTrack = participant.screenShareVideoTrack, participant.hasScreenShare {
                SwiftUIVideoView(shareTrack, layoutMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else if let cameraTrack = participant.cameraVideoTrack, participant.hasCamera {
                SwiftUIVideoView(cameraTrack, layoutMode: .fill)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                AvatarView(
                    monogram: monogram,
                    colorIndex: colorIdx,
                    avatarMxc: participant.isLocal ? store.myProfile?.avatarMxcUri : nil,
                    size: avatarSize,
                    store: store
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: 4) {
                if participant.isMuted {
                    ClarityIconView(.composerMicOff, size: 11, lineWidth: 2)
                        .foregroundStyle(ClarityTokens.Colors.danger)
                }
                Text(displayName)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.black.opacity(0.62), in: Capsule(style: .circular))
            .padding(10)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(ringColor, lineWidth: participant.isSpeaking ? 2 : 1)
        )
        .shadow(
            color: participant.isSpeaking ? ClarityTokens.Colors.success.opacity(0.45) : .clear,
            radius: participant.isSpeaking ? 8 : 0
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: participant.isSpeaking)
    }

    private func mobileHudCircle(
        icon: ClarityIcon,
        label: String,
        isActive: Bool = false,
        isAlert: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let fill: Color = isAlert
            ? ClarityTokens.Colors.danger.opacity(0.28)
            : (isActive ? ClarityTokens.Colors.accent : Color.white.opacity(0.14))
        let fg: Color = isAlert
            ? ClarityTokens.Colors.danger
            : (isActive ? ClarityTokens.Colors.textOnAccent : .white)

        return Button(action: action) {
            ClarityIconView(icon, size: 18, lineWidth: 1.9)
                .foregroundStyle(fg)
                .frame(width: 48, height: 48)
                .background(fill, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Floating minimized call bubble for compact phone layout when call stage is minimized.
public struct MinimizedCallBubble: View {
    public let session: ActiveCallSession
    @Bindable var store: MessengerStore

    public init(session: ActiveCallSession, store: MessengerStore) {
        self.session = session
        self.store = store
    }

    public var body: some View {
        Button {
            store.showCallStage = true
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(ClarityTokens.Colors.success)
                    .frame(width: 8, height: 8)
                Text(session.roomTitle)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                    .lineLimit(1)
                ClarityIconView(.callPhone, size: 13, lineWidth: 2)
                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
            .shadow(
                color: ClarityTokens.Elevation.e2.color,
                radius: ClarityTokens.Elevation.e2.radius,
                x: ClarityTokens.Elevation.e2.x,
                y: ClarityTokens.Elevation.e2.y
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(ClarityStrings.callsExpandStage)
    }
}

#if os(iOS)
/// Telegram-style selectable read-only `UITextView` used inside `TelegramLongPressOverlay`'s lifted
/// message card so users can highlight any exact phrase to quote or copy on iOS/iPadOS without
/// interfering with timeline long-press gestures.
private struct MobileSelectableMessageTextView: UIViewRepresentable {
    let text: String
    let fontSize: CGFloat
    @Binding var selectedText: String?

    func makeCoordinator() -> Coordinator {
        Coordinator(selectedText: $selectedText)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.font = .systemFont(ofSize: fontSize)
        tv.textColor = .label
        tv.tintColor = UIColor(ClarityTokens.Colors.accent)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.delegate = context.coordinator
        tv.text = text
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.selectedText = $selectedText
        if uiView.text != text {
            uiView.text = text
        }
        uiView.font = .systemFont(ofSize: fontSize)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let targetWidth = proposal.width ?? UIScreen.main.bounds.width - 56
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: targetWidth, height: min(fitted.height, 220))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var selectedText: Binding<String?>

        init(selectedText: Binding<String?>) {
            self.selectedText = selectedText
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            let range = textView.selectedRange
            guard range.length > 0,
                  let nsText = textView.text as NSString?,
                  NSMaxRange(range) <= nsText.length
            else {
                if selectedText.wrappedValue != nil {
                    DispatchQueue.main.async { self.selectedText.wrappedValue = nil }
                }
                return
            }
            let excerpt = nsText.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let next: String? = excerpt.isEmpty ? nil : excerpt
            if selectedText.wrappedValue != next {
                DispatchQueue.main.async { self.selectedText.wrappedValue = next }
            }
        }
    }
}
#endif
