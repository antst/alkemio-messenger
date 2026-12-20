import AlkemioFFI
import SwiftUI

/// Non-colliding timeline-level Floating Hover Toolbar per Alkemio Clarity §3.5 / §7.3.
///
/// Compact `~200 pt × 32 pt` floating pill rendered at the timeline overlay level above the
/// top-right edge of the hovered message row (`ClarityAnchoredPlacement.hoverToolbarOrigin`),
/// keeping 3 quick emojis (`👍`, `❤️`, `😂`), `+` emoji picker, Reply, and More (`⋯`) without
/// overlapping short message text or reaction pills.
public struct FloatingHoverToolbarView: View {
    public static let quickEmojis = ["👍", "❤️", "😂"]

    public let item: FfiTimelineItem
    public let isOutgoing: Bool
    public let quickEmojis: [String]
    public let onQuickReact: (String) -> Void
    public let onOpenEmojiPicker: () -> Void
    public let onReply: () -> Void
    public let onOpenThread: () -> Void
    public let onForward: () -> Void
    public let onCopy: () -> Void
    public let onInspectReactions: () -> Void
    public let onEdit: () -> Void
    public let onDelete: () -> Void
    public let onHoverChanged: (Bool) -> Void

    public init(
        item: FfiTimelineItem,
        isOutgoing: Bool,
        quickEmojis: [String] = FloatingHoverToolbarView.quickEmojis,
        onQuickReact: @escaping (String) -> Void,
        onOpenEmojiPicker: @escaping () -> Void,
        onReply: @escaping () -> Void,
        onOpenThread: @escaping () -> Void,
        onForward: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onInspectReactions: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onHoverChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.item = item
        self.isOutgoing = isOutgoing
        self.quickEmojis = quickEmojis.isEmpty ? Self.quickEmojis : Array(quickEmojis.prefix(3))
        self.onQuickReact = onQuickReact
        self.onOpenEmojiPicker = onOpenEmojiPicker
        self.onReply = onReply
        self.onOpenThread = onOpenThread
        self.onForward = onForward
        self.onCopy = onCopy
        self.onInspectReactions = onInspectReactions
        self.onEdit = onEdit
        self.onDelete = onDelete
        self.onHoverChanged = onHoverChanged
    }

    public var body: some View {
        HStack(spacing: 2) {
            ForEach(quickEmojis, id: \.self) { emoji in
                QuickEmojiButton(emoji: emoji) {
                    onQuickReact(emoji)
                }
            }

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 2)

            ClarityIconButton(
                icon: .messageReact,
                size: 14,
                buttonSize: 26,
                helpText: ClarityStrings.timelineReactionsAdd,
                action: onOpenEmojiPicker
            )

            ClarityIconButton(
                icon: .messageReply,
                size: 14,
                buttonSize: 26,
                helpText: ClarityStrings.timelineReply,
                action: onReply
            )

            ZStack {
                Menu {
                    Button(ClarityStrings.inspectorThread, action: onOpenThread)
                    if !item.bodyPlain.isEmpty {
                        Button(ClarityStrings.timelineCopyMessage, action: onCopy)
                    }
                    Button(ClarityStrings.timelineForwardMessage, action: onForward)
                    if !item.reactions.isEmpty {
                        Button(ClarityStrings.timelineReactions, action: onInspectReactions)
                    }
                    if isOutgoing && item.sendState == .sent {
                        Divider()
                        if item.mediaMxcUri == nil {
                            Button(ClarityStrings.timelineEditMessage, action: onEdit)
                        }
                        Button(ClarityStrings.timelineDeleteMessage, role: .destructive, action: onDelete)
                    }
                } label: {
                    Color.clear
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 26, height: 26)

                ClarityIconView(.actionMore, size: 14)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .allowsHitTesting(false)
            }
            .frame(width: 26, height: 26)
            .help(ClarityStrings.timelineMoreActions)
            .accessibilityLabel(ClarityStrings.timelineMoreActions)
        }
        .padding(.horizontal, 6)
        .frame(height: ClarityTokens.Layout.hoverToolbarHeight)
        .background(
            ClarityTokens.Colors.surfaceOverlay,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
        .shadow(
            color: ClarityTokens.Elevation.e1.color,
            radius: ClarityTokens.Elevation.e1.radius,
            x: ClarityTokens.Elevation.e1.x,
            y: ClarityTokens.Elevation.e1.y
        )
        .onHover(perform: onHoverChanged)
    }
}

private struct QuickEmojiButton: View {
    let emoji: String
    let action: () -> Void
    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            Text(emoji)
                .font(.system(size: 14))
                .frame(width: 24, height: 26)
                .background(
                    isHovered ? ClarityTokens.Colors.surfaceHover : Color.clear,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
