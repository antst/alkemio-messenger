import AlkemioFFI
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Shared Clarity icon button with subtle hover surface and Lucide vector icon.
public struct ClarityIconButton: View {
    public let icon: ClarityIcon
    public let size: CGFloat
    public let buttonSize: CGFloat
    public let helpText: String
    public let foreground: Color
    public let action: () -> Void

    @State private var isHovered: Bool = false

    public init(
        icon: ClarityIcon,
        size: CGFloat = 15,
        buttonSize: CGFloat = 28,
        helpText: String,
        foreground: Color = ClarityTokens.Colors.textSecondary,
        action: @escaping () -> Void
    ) {
        self.icon = icon
        self.size = size
        self.buttonSize = buttonSize
        self.helpText = helpText
        self.foreground = foreground
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            ClarityIconView(icon, size: size)
                .foregroundStyle(isHovered ? ClarityTokens.Colors.textPrimary : foreground)
                .frame(width: buttonSize, height: buttonSize)
                .background(
                    isHovered ? ClarityTokens.Colors.surfaceHover : Color.clear,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

/// Shared Clarity icon-only `Menu` button that reliably renders Lucide `ClarityIconView` vectors
/// on macOS (where AppKit `NSPopUpButton`-backed `.borderlessButton` menus cannot paint custom
/// SwiftUI `Shape` labels directly) as well as iOS/iPadOS.
public struct ClarityIconMenu<Content: View>: View {
    public let icon: ClarityIcon
    public let size: CGFloat
    public let lineWidth: CGFloat
    public let buttonSize: CGFloat
    public let helpText: String
    public let foreground: Color
    public let borderedSurface: Bool
    private let content: () -> Content

    @State private var isHovered: Bool = false

    public init(
        icon: ClarityIcon,
        size: CGFloat = 15,
        lineWidth: CGFloat = 1.75,
        buttonSize: CGFloat = 28,
        helpText: String,
        foreground: Color = ClarityTokens.Colors.textSecondary,
        borderedSurface: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.icon = icon
        self.size = size
        self.lineWidth = lineWidth
        self.buttonSize = buttonSize
        self.helpText = helpText
        self.foreground = foreground
        self.borderedSurface = borderedSurface
        self.content = content
    }

    public var body: some View {
        ZStack {
            Menu {
                content()
            } label: {
                Color.clear
                    .frame(width: buttonSize, height: buttonSize)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: buttonSize, height: buttonSize)

            ClarityIconView(icon, size: size, lineWidth: lineWidth)
                .foregroundStyle(foreground)
                .allowsHitTesting(false)
        }
        .frame(width: buttonSize, height: buttonSize)
        .background(
            borderedSurface
                ? ClarityTokens.Colors.surfaceCanvas
                : (isHovered ? ClarityTokens.Colors.surfaceHover : Color.clear),
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                .strokeBorder(
                    borderedSurface ? ClarityTokens.Colors.separator : Color.clear,
                    lineWidth: 1
                )
        )
        .onHover { hovering in
            isHovered = hovering
        }
        .help(helpText)
        .accessibilityLabel(helpText)
    }
}

/// Shared Clarity unread/count pill badge using `ClarityTokens.Typography.badge`.
public struct ClarityCountBadge: View {
    public let count: Int
    public let isMuted: Bool

    public init(count: Int, isMuted: Bool = false) {
        self.count = count
        self.isMuted = isMuted
    }

    public var body: some View {
        if count > 0 {
            Text(count > 99 ? "99+" : "\(count)")
                .font(ClarityTokens.Typography.badge.font)
                .foregroundStyle(isMuted ? ClarityTokens.Colors.textSecondary : ClarityTokens.Colors.textOnAccent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(minWidth: 18, minHeight: 18)
                .background(
                    isMuted ? ClarityTokens.Colors.surfaceRaised : ClarityTokens.Colors.accent,
                    in: Capsule()
                )
        }
    }
}

/// Wrapping horizontal flow layout for reaction pills and chips so items wrap cleanly onto
/// subsequent lines without ever compressing or overlapping emoji/count text.
public struct ClarityFlowLayout: Layout {
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(horizontalSpacing: CGFloat = 5, verticalSpacing: CGFloat = 5) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentY += rowHeight + verticalSpacing
                currentX = 0
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: totalWidth, height: currentY + rowHeight)
    }

    public func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentY += rowHeight + verticalSpacing
                currentX = bounds.minX
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// Pure, unit-testable geometry & copy helpers for Clarity Slice 2 overlays:
/// - Pill-anchored Reaction Popover & Emoji Picker placement (viewport edge-avoiding)
/// - Non-colliding Floating Hover Toolbar placement
/// - Dynamic Reaction Popover height (`min 3 / max 8` rows without scroll)
/// - Instant reaction tooltip formatting from `previewSenders` + `count`
public enum ClarityAnchoredPlacement {
    public enum PreferredVerticalEdge: Sendable {
        case above
        case below
    }

    /// Computes the exact height of the Reaction Popover so it fits `min 3 / max 8` reactor
    /// rows without scrolling and scrolls vertically only when `rowCount > 8`.
    public static func reactionPopoverHeight(rowCount: Int) -> CGFloat {
        let clampedRows = min(
            max(CGFloat(rowCount), ClarityTokens.Layout.reactionPopoverMinRows),
            ClarityTokens.Layout.reactionPopoverMaxRows
        )
        let tabHeight = ClarityTokens.Layout.reactionPopoverTabHeight
        let rowHeight = ClarityTokens.Layout.reactionPopoverRowHeight
        let dividerHeight: CGFloat = 1
        let listVerticalPadding: CGFloat = 12
        return tabHeight + dividerHeight + (clampedRows * rowHeight) + listVerticalPadding
    }

    /// Computes a clamped top-left origin for an anchored flyout (Reaction Popover or Emoji
    /// Picker) relative to `anchor` inside `containerSize`, preferring `preferredEdge`, flipping
    /// when space is insufficient, and guaranteeing `>= margin` inset from all 4 container edges.
    public static func popoverOrigin(
        anchor: CGRect,
        contentSize: CGSize,
        containerSize: CGSize,
        margin: CGFloat = 8,
        gap: CGFloat = 6,
        preferredEdge: PreferredVerticalEdge = .above
    ) -> CGPoint {
        let spaceAbove = anchor.minY - margin - gap
        let spaceBelow = (containerSize.height - anchor.maxY) - margin - gap

        let rawY: CGFloat
        switch preferredEdge {
        case .above:
            if spaceAbove >= contentSize.height {
                rawY = anchor.minY - gap - contentSize.height
            } else if spaceBelow >= contentSize.height {
                rawY = anchor.maxY + gap
            } else if spaceAbove >= spaceBelow {
                rawY = anchor.minY - gap - contentSize.height
            } else {
                rawY = anchor.maxY + gap
            }
        case .below:
            if spaceBelow >= contentSize.height {
                rawY = anchor.maxY + gap
            } else if spaceAbove >= contentSize.height {
                rawY = anchor.minY - gap - contentSize.height
            } else if spaceBelow >= spaceAbove {
                rawY = anchor.maxY + gap
            } else {
                rawY = anchor.minY - gap - contentSize.height
            }
        }

        let maxX = max(margin, containerSize.width - contentSize.width - margin)
        let maxY = max(margin, containerSize.height - contentSize.height - margin)
        let clampedX = min(max(anchor.minX, margin), maxX)
        let clampedY = min(max(rawY, margin), maxY)
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Maximum horizontal distance from the row's leading edge for the hover toolbar's trailing
    /// edge on wide desktop monitors, keeping the pill ergonomically close to the reading column.
    public static let hoverToolbarErgonomicMaxTrailingOffset: CGFloat = 760

    /// Computes an ergonomic, non-stealing top-left origin for the Floating Hover Toolbar:
    /// - Vertically placed **inside** `rowRect` (`rowRect.minY + 2` for tall rows, vertically
    ///   centered for compact rows) so moving horizontally never crosses into the row above.
    /// - Horizontally capped around `rowRect.minX + 760` on wide monitors so users don't have
    ///   to travel to the far-right edge of a 1600+ pt window.
    public static func hoverToolbarOrigin(
        rowRect: CGRect,
        toolbarSize: CGSize = CGSize(
            width: ClarityTokens.Layout.hoverToolbarWidth,
            height: ClarityTokens.Layout.hoverToolbarHeight
        ),
        containerSize: CGSize,
        margin: CGFloat = 8
    ) -> CGPoint {
        let trailingAnchor = min(
            rowRect.maxX - 12,
            rowRect.minX + hoverToolbarErgonomicMaxTrailingOffset
        )
        let desiredX = trailingAnchor - toolbarSize.width

        let rawY: CGFloat
        if rowRect.height >= toolbarSize.height + 4 {
            rawY = rowRect.minY + 2
        } else {
            rawY = rowRect.midY - toolbarSize.height / 2
        }

        let maxX = max(margin, containerSize.width - toolbarSize.width - margin)
        let maxY = max(margin, containerSize.height - toolbarSize.height - margin)
        return CGPoint(
            x: min(max(desiredX, margin), maxX),
            y: min(max(rawY, margin), maxY)
        )
    }

    /// Formats the instant reaction hover tooltip from `previewSenders` (up to 3 cached display
    /// names from Rust) and total `count`.
    public static func reactionTooltipText(
        previewSenders: [String],
        totalCount: UInt32
    ) -> String {
        let names = previewSenders
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let total = Int(totalCount)
        guard !names.isEmpty else {
            return total == 1 ? "1 reaction" : "\(total) reactions"
        }
        if total <= 1 || names.count == 1 && total <= 1 {
            return names[0]
        }
        if total == 2, names.count >= 2 {
            return ClarityStrings.format(
                ClarityStrings.timelineReactionsTooltipTwo,
                ["first": names[0], "second": names[1]]
            )
        }
        if total == 3, names.count >= 3 {
            return ClarityStrings.format(
                ClarityStrings.timelineReactionsTooltipThree,
                ["first": names[0], "second": names[1], "third": names[2]]
            )
        }
        if names.count >= 2 {
            let remaining = max(1, total - 2)
            return ClarityStrings.format(
                ClarityStrings.timelineReactionsTooltipOthers,
                ["first": names[0], "second": names[1], "count": "\(remaining)"]
            )
        }
        let remaining = max(1, total - 1)
        return remaining == 1
            ? ClarityStrings.format(
                ClarityStrings.timelineReactionsTooltipTwo,
                ["first": names[0], "second": "1 other"]
            )
            : "\(names[0]) and \(remaining) others"
    }

    /// Computes initial fit-to-window zoom scale for an image of `imageSize` inside
    /// `viewportSize`, never upscaling small images past 100% (`1.0`).
    public static func fitToWindowScale(
        imageSize: CGSize,
        viewportSize: CGSize,
        padding: CGFloat = 48
    ) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0 else { return 1.0 }
        let availW = max(1, viewportSize.width - padding * 2)
        let availH = max(1, viewportSize.height - padding * 2)
        let ratio = min(availW / imageSize.width, availH / imageSize.height)
        return min(1.0, max(0.05, ratio))
    }
}

/// Bridges native `NSTableView`/`UICollectionView` row subviews back into `TimelineView`'s outer
/// overlay coordinate space (top-left origin), so pill-anchored popovers and the floating hover
/// toolbar land at exact pixel coordinates even across `NSHostingView` cell boundaries.
@MainActor
public final class TimelineOverlayCoordinateBridge {
    #if os(macOS)
    weak var containerView: NSView?

    public func rectInOverlay(for sourceView: NSView) -> CGRect? {
        guard let container = containerView,
              sourceView.window != nil,
              sourceView.window === container.window
        else {
            return nil
        }
        let converted = sourceView.convert(sourceView.bounds, to: container)
        if container.isFlipped {
            return converted
        }
        return CGRect(
            x: converted.origin.x,
            y: container.bounds.height - converted.maxY,
            width: converted.width,
            height: converted.height
        )
    }
    #elseif canImport(UIKit)
    weak var containerView: UIView?

    public func rectInOverlay(for sourceView: UIView) -> CGRect? {
        guard let container = containerView,
              sourceView.window != nil,
              sourceView.window === container.window
        else {
            return nil
        }
        return sourceView.convert(sourceView.bounds, to: container)
    }
    #endif

    public init() {}
}

#if os(macOS)
/// Installs a passive `NSView` inside the timeline overlay container to serve as the coordinate target.
public struct TimelineOverlayContainerProbe: NSViewRepresentable {
    public let bridge: TimelineOverlayCoordinateBridge

    public init(bridge: TimelineOverlayCoordinateBridge) {
        self.bridge = bridge
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        bridge.containerView = view
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        bridge.containerView = nsView
    }
}

/// Captures a passive `NSView` handle for a row or pill so its exact rect in the timeline overlay
/// can be read on-demand at hover or click time without continuous layout preference churn.
public final class TimelineRectAnchorBox: @unchecked Sendable {
    weak var view: NSView?
    public init() {}
}

public struct TimelineRectAnchorProbe: NSViewRepresentable {
    public let box: TimelineRectAnchorBox

    public init(box: TimelineRectAnchorBox) {
        self.box = box
    }

    public func makeNSView(context: Context) -> NSView {
        let view = NSView()
        box.view = view
        return view
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        box.view = nsView
    }
}
#elseif canImport(UIKit)
public struct TimelineOverlayContainerProbe: UIViewRepresentable {
    public let bridge: TimelineOverlayCoordinateBridge

    public init(bridge: TimelineOverlayCoordinateBridge) {
        self.bridge = bridge
    }

    public func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        bridge.containerView = view
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        bridge.containerView = uiView
    }
}

public final class TimelineRectAnchorBox: @unchecked Sendable {
    weak var view: UIView?
    public init() {}
}

public struct TimelineRectAnchorProbe: UIViewRepresentable {
    public let box: TimelineRectAnchorBox

    public init(box: TimelineRectAnchorBox) {
        self.box = box
    }

    public func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        box.view = view
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        box.view = uiView
    }
}
#endif
