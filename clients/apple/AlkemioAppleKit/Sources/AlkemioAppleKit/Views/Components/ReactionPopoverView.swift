import AlkemioFFI
import SwiftUI

/// Pill-anchored, `300 pt`-wide tabbed Reaction Popover per Alkemio Clarity §3.6.
///
/// - Horizontal scrollable tab bar (`All N`, then one tab per emoji + count)
/// - Dynamic height fitting **min 3 / max 8** users without scrolling; scrolls vertically only when > 8
/// - Zero horizontal scrolling in the reactor list
/// - Explicit loading skeleton and retryable error state (never falsely shows "No reactions yet")
public struct ReactionPopoverView: View {
    public let reactions: [FfiReactionGroup]
    public let senders: [FfiReactionSender]
    public let isLoading: Bool
    public let loadError: String?
    public let currentActorId: String?
    public let store: MessengerStore
    public let initialFilterEmoji: String?
    public let onRetry: () -> Void
    public let onSelectActor: (String) -> Void
    public let onSelectedEmojiChanged: ((String?) -> Void)?

    @State private var selectedEmoji: String?

    public init(
        reactions: [FfiReactionGroup],
        senders: [FfiReactionSender],
        isLoading: Bool,
        loadError: String?,
        currentActorId: String?,
        store: MessengerStore,
        initialFilterEmoji: String? = nil,
        onRetry: @escaping () -> Void,
        onSelectActor: @escaping (String) -> Void = { _ in },
        onSelectedEmojiChanged: ((String?) -> Void)? = nil
    ) {
        self.reactions = reactions
        self.senders = senders
        self.isLoading = isLoading
        self.loadError = loadError
        self.currentActorId = currentActorId
        self.store = store
        self.initialFilterEmoji = initialFilterEmoji
        self.onRetry = onRetry
        self.onSelectActor = onSelectActor
        self.onSelectedEmojiChanged = onSelectedEmojiChanged
        self._selectedEmoji = State(initialValue: initialFilterEmoji)
    }

    private var totalReactionCount: Int {
        let fromGroups = reactions.reduce(0) { $0 + Int($1.count) }
        return max(fromGroups, senders.count)
    }

    private var filteredSenders: [FfiReactionSender] {
        guard let selectedEmoji else { return senders }
        return senders.filter { $0.emojiKey == selectedEmoji }
    }

    private var expectedRowCount: Int {
        if isLoading {
            return Int(ClarityTokens.Layout.reactionPopoverMinRows)
        }
        if loadError != nil {
            return Int(ClarityTokens.Layout.reactionPopoverMinRows)
        }
        return filteredSenders.count
    }

    public var computedHeight: CGFloat {
        ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: expectedRowCount)
    }

    public var body: some View {
        VStack(spacing: 0) {
            tabBar
                .frame(height: ClarityTokens.Layout.reactionPopoverTabHeight)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: ClarityTokens.Layout.reactionPopoverWidth, height: computedHeight)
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
        .onChange(of: selectedEmoji) { _, newValue in
            onSelectedEmojiChanged?(newValue)
        }
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: ClarityTokens.Space.s4) {
                tabButton(
                    title: ClarityStrings.timelineReactionsAll,
                    emoji: nil,
                    count: totalReactionCount,
                    isSelected: selectedEmoji == nil
                ) {
                    selectedEmoji = nil
                }

                ForEach(reactions, id: \.key) { group in
                    tabButton(
                        title: nil,
                        emoji: group.key,
                        count: Int(group.count),
                        isSelected: selectedEmoji == group.key
                    ) {
                        selectedEmoji = group.key
                    }
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s8)
        }
    }

    private func tabButton(
        title: String?,
        emoji: String?,
        count: Int,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let emoji {
                    Text(emoji)
                        .font(.system(size: 14))
                }
                if let title {
                    Text(title)
                        .font(ClarityTokens.Typography.secondary.font.weight(isSelected ? .semibold : .medium))
                }
                Text("\(count)")
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
            }
            .foregroundStyle(isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textPrimary)
            .padding(.horizontal, ClarityTokens.Space.s8)
            .padding(.vertical, 5)
            .background(
                isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
            )
            .fixedSize()
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var contentArea: some View {
        if isLoading {
            VStack(spacing: 0) {
                ForEach(0..<Int(ClarityTokens.Layout.reactionPopoverMinRows), id: \.self) { _ in
                    HStack(spacing: ClarityTokens.Space.s8) {
                        Circle()
                            .fill(ClarityTokens.Colors.surfaceRaised)
                            .frame(width: ClarityTokens.Avatar.compact, height: ClarityTokens.Avatar.compact)
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r4)
                            .fill(ClarityTokens.Colors.surfaceRaised)
                            .frame(width: 120, height: 12)
                        Spacer()
                    }
                    .padding(.horizontal, ClarityTokens.Space.s12)
                    .frame(height: ClarityTokens.Layout.reactionPopoverRowHeight)
                }
            }
            .padding(.vertical, 6)
        } else if let loadError {
            VStack(spacing: ClarityTokens.Space.s8) {
                Spacer()
                Text(loadError)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, ClarityTokens.Space.s16)
                Button(ClarityStrings.timelineRetry, action: onRetry)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Spacer()
            }
        } else if filteredSenders.isEmpty {
            VStack {
                Spacer()
                Text(ClarityStrings.timelineReactionsEmpty)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Spacer()
            }
        } else {
            ScrollView(.vertical, showsIndicators: filteredSenders.count > Int(ClarityTokens.Layout.reactionPopoverMaxRows)) {
                LazyVStack(spacing: 0) {
                    ForEach(filteredSenders, id: \.eventId) { sender in
                        let isSelf = (currentActorId != nil && sender.actorId == currentActorId)
                        let displayName: String = {
                            if isSelf { return "You" }
                            let trimmed = sender.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            return trimmed.isEmpty ? ClarityStrings.headerUnknownPerson : trimmed
                        }()
                        Button {
                            onSelectActor(sender.actorId)
                        } label: {
                            HStack(spacing: ClarityTokens.Space.s8) {
                                AvatarView(
                                    monogram: sender.avatarMonogram,
                                    colorIndex: sender.avatarColorIndex,
                                    avatarMxc: sender.avatarMxc,
                                    size: ClarityTokens.Avatar.compact,
                                    store: store
                                )
                                Text(displayName)
                                    .font(ClarityTokens.Typography.bodySmall.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: ClarityTokens.Space.s8)
                                if selectedEmoji == nil {
                                    Text(sender.emojiKey)
                                        .font(.system(size: 16))
                                }
                            }
                            .padding(.horizontal, ClarityTokens.Space.s12)
                            .frame(height: ClarityTokens.Layout.reactionPopoverRowHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(filteredSenders.count > Int(ClarityTokens.Layout.reactionPopoverMaxRows) ? .visible : .hidden)
        }
    }
}

/// Wrapping reaction pill strip below a message using `ClarityFlowLayout` with 400 ms hover
/// tooltips, spring toggle feedback, and pill-anchored reactor popover & emoji picker triggers.
public struct ReactionPillsBarView: View {
    public let item: FfiTimelineItem
    public let isRowHovered: Bool
    public let coordinateSpaceName: String
    public let overlayBridge: TimelineOverlayCoordinateBridge?
    public let store: MessengerStore
    public let onToggleReaction: (String) -> Void
    public let onInspectReactions: (String?, CGRect) -> Void
    public let onOpenEmojiPicker: (CGRect) -> Void

    @State private var hoveredEmoji: String?
    @State private var tooltipEmoji: String?
    @State private var tooltipTask: Task<Void, Never>?
    @State private var bumpedEmoji: String?

    public init(
        item: FfiTimelineItem,
        isRowHovered: Bool,
        coordinateSpaceName: String,
        overlayBridge: TimelineOverlayCoordinateBridge? = nil,
        store: MessengerStore,
        onToggleReaction: @escaping (String) -> Void,
        onInspectReactions: @escaping (String?, CGRect) -> Void,
        onOpenEmojiPicker: @escaping (CGRect) -> Void
    ) {
        self.item = item
        self.isRowHovered = isRowHovered
        self.coordinateSpaceName = coordinateSpaceName
        self.overlayBridge = overlayBridge
        self.store = store
        self.onToggleReaction = onToggleReaction
        self.onInspectReactions = onInspectReactions
        self.onOpenEmojiPicker = onOpenEmojiPicker
    }

    public var body: some View {
        ClarityFlowLayout(horizontalSpacing: 5, verticalSpacing: 5) {
            ForEach(item.reactions, id: \.key) { reaction in
                ReactionPillButton(
                    reaction: reaction,
                    isHovered: hoveredEmoji == reaction.key,
                    showTooltip: tooltipEmoji == reaction.key,
                    isBumped: bumpedEmoji == reaction.key,
                    coordinateSpaceName: coordinateSpaceName,
                    overlayBridge: overlayBridge,
                    onHoverChanged: { hovering in
                        handleHover(emoji: reaction.key, hovering: hovering)
                    },
                    onToggle: {
                        withAnimation(ClarityTokens.Motion.spring) {
                            bumpedEmoji = reaction.key
                        }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(180))
                            if bumpedEmoji == reaction.key {
                                withAnimation(ClarityTokens.Motion.fast) {
                                    bumpedEmoji = nil
                                }
                            }
                        }
                        onToggleReaction(reaction.key)
                    },
                    onInspect: { rect in
                        onInspectReactions(reaction.key, rect)
                    }
                )
            }

            if !item.reactions.isEmpty && !item.isRedacted && isRowHovered {
                AddReactionPillButton(
                    coordinateSpaceName: coordinateSpaceName,
                    overlayBridge: overlayBridge,
                    onTap: onOpenEmojiPicker
                )
            }
        }
        .onDisappear {
            tooltipTask?.cancel()
            tooltipTask = nil
            hoveredEmoji = nil
            tooltipEmoji = nil
        }
    }

    private func handleHover(emoji: String, hovering: Bool) {
        tooltipTask?.cancel()
        tooltipTask = nil
        if hovering {
            hoveredEmoji = emoji
            tooltipTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(ClarityTokens.Motion.reactionTooltipDelayMs))
                guard !Task.isCancelled, hoveredEmoji == emoji else { return }
                tooltipEmoji = emoji
            }
        } else {
            if hoveredEmoji == emoji {
                hoveredEmoji = nil
            }
            if tooltipEmoji == emoji {
                tooltipEmoji = nil
            }
        }
    }
}

private struct ReactionPillButton: View {
    let reaction: FfiReactionGroup
    let isHovered: Bool
    let showTooltip: Bool
    let isBumped: Bool
    let coordinateSpaceName: String
    let overlayBridge: TimelineOverlayCoordinateBridge?
    let onHoverChanged: (Bool) -> Void
    let onToggle: () -> Void
    let onInspect: (CGRect) -> Void

    @State private var pillRect: CGRect = .zero
    @State private var anchorBox = TimelineRectAnchorBox()

    private var resolvedRect: CGRect {
        if let bridge = overlayBridge, let view = anchorBox.view, let r = bridge.rectInOverlay(for: view) {
            return r
        }
        return pillRect
    }

    private var tooltipText: String {
        ClarityAnchoredPlacement.reactionTooltipText(
            previewSenders: reaction.previewSenders,
            totalCount: reaction.count
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                Text(reaction.key)
                    .font(.system(size: 15))
                    .fixedSize()
            }
            .buttonStyle(.plain)

            Button {
                onInspect(resolvedRect)
            } label: {
                Text("\(reaction.count)")
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(
                        reaction.reactedByMe
                            ? ClarityTokens.Colors.accent
                            : ClarityTokens.Colors.textSecondary
                    )
                    .fixedSize()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, ClarityTokens.Space.s8)
        .frame(height: ClarityTokens.Layout.reactionPillHeight)
        .background(
            reaction.reactedByMe
                ? ClarityTokens.Colors.surfaceSelected
                : (isHovered ? ClarityTokens.Colors.surfaceHover : ClarityTokens.Colors.surfaceRaised),
            in: Capsule(style: .circular)
        )
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(
                    reaction.reactedByMe ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator,
                    lineWidth: reaction.reactedByMe ? 1 : 0.5
                )
        )
        .scaleEffect(isBumped ? 1.10 : 1.0)
        .fixedSize()
        .background(
            ZStack {
                TimelineRectAnchorProbe(box: anchorBox)
                GeometryReader { geo in
                    Color.clear
                        .onAppear { pillRect = geo.frame(in: .named(coordinateSpaceName)) }
                        .onChange(of: geo.frame(in: .named(coordinateSpaceName))) { _, newRect in
                            pillRect = newRect
                        }
                }
            }
            .allowsHitTesting(false)
        )
        .onHover(perform: onHoverChanged)
        .overlay(alignment: .top) {
            if showTooltip {
                Text(tooltipText)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(ClarityTokens.Colors.surfaceHud, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
                    .offset(y: -28)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .contextMenu {
            Button(ClarityStrings.timelineViewReactions) {
                onInspect(resolvedRect)
            }
        }
        .accessibilityLabel("\(reaction.key) \(tooltipText)")
    }
}

private struct AddReactionPillButton: View {
    let coordinateSpaceName: String
    let overlayBridge: TimelineOverlayCoordinateBridge?
    let onTap: (CGRect) -> Void
    @State private var pillRect: CGRect = .zero
    @State private var anchorBox = TimelineRectAnchorBox()
    @State private var isHovered: Bool = false

    private var resolvedRect: CGRect {
        if let bridge = overlayBridge, let view = anchorBox.view, let r = bridge.rectInOverlay(for: view) {
            return r
        }
        return pillRect
    }

    var body: some View {
        Button {
            onTap(resolvedRect)
        } label: {
            ClarityIconView(.actionPlus, size: 12, lineWidth: 2)
                .foregroundStyle(isHovered ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary)
                .padding(.horizontal, ClarityTokens.Space.s8)
                .frame(height: ClarityTokens.Layout.reactionPillHeight)
                .background(
                    isHovered ? ClarityTokens.Colors.surfaceHover : ClarityTokens.Colors.surfaceRaised,
                    in: Capsule(style: .circular)
                )
                .overlay(
                    Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.separator, lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .background(
            ZStack {
                TimelineRectAnchorProbe(box: anchorBox)
                GeometryReader { geo in
                    Color.clear
                        .onAppear { pillRect = geo.frame(in: .named(coordinateSpaceName)) }
                        .onChange(of: geo.frame(in: .named(coordinateSpaceName))) { _, newRect in
                            pillRect = newRect
                        }
                }
            }
            .allowsHitTesting(false)
        )
        .help(ClarityStrings.timelineReactionsAdd)
        .accessibilityLabel(ClarityStrings.timelineReactionsAdd)
    }
}
