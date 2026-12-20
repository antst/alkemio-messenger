import AlkemioFFI
import SwiftUI

/// Anchored Clarity `"Read by (N)"` popover card (macOS / iPadOS) matching `ReactionPopoverView`
/// sizing rules: fits 1–8 readers with zero scrollbar, scrolls smoothly when > 8 readers.
public struct ReadByPopoverView: View {
    public let readers: [FfiMessageReader]
    public let store: MessengerStore
    public let onSelectActor: ((String) -> Void)?

    public static let popoverWidth: CGFloat = 264
    public static let rowHeight: CGFloat = 38
    public static let headerHeight: CGFloat = 38

    public init(
        readers: [FfiMessageReader],
        store: MessengerStore,
        onSelectActor: ((String) -> Void)? = nil
    ) {
        self.readers = readers
        self.store = store
        self.onSelectActor = onSelectActor
    }

    /// Computes exact popover height for `readerCount` rows (clamped to max 8 visible rows).
    public static func preferredHeight(readerCount: Int) -> CGFloat {
        let clampedRows = max(1, min(8, readerCount))
        return headerHeight + CGFloat(clampedRows) * rowHeight + 16
    }

    public var body: some View {
        let needsScroll = readers.count > 8
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ClarityIconView(.actionCheckDouble, size: 13, lineWidth: 2)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                Text(
                    ClarityStrings.format(
                        ClarityStrings.timelineReadByTitle,
                        ["count": "\(readers.count)"]
                    )
                )
                .font(ClarityTokens.Typography.rowTitle.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 12)
            .frame(height: Self.headerHeight)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            if readers.isEmpty {
                Text(ClarityStrings.timelineReadByEmpty)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 12)
            } else if needsScroll {
                ScrollView(.vertical, showsIndicators: true) {
                    readerRows
                }
                .frame(height: Self.rowHeight * 8 + 8)
            } else {
                readerRows
            }
        }
        .frame(width: Self.popoverWidth)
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

    private var readerRows: some View {
        VStack(spacing: 0) {
            ForEach(readers, id: \.actorId) { reader in
                ReadByRowView(reader: reader, store: store, onTap: {
                    onSelectActor?(reader.actorId)
                })
            }
        }
        .padding(.vertical, 4)
    }
}

/// Compact iOS bottom sheet displaying who read a sent group message.
public struct ReadByBottomSheet: View {
    public let readers: [FfiMessageReader]
    public let store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    public init(readers: [FfiMessageReader], store: MessengerStore) {
        self.readers = readers
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                ClarityIconView(.actionCheckDouble, size: 15, lineWidth: 2)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                Text(
                    ClarityStrings.format(
                        ClarityStrings.timelineReadByTitle,
                        ["count": "\(readers.count)"]
                    )
                )
                .font(ClarityTokens.Typography.title.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    ClarityIconView(.actionClose, size: 14, lineWidth: 2)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 36, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ClarityStrings.inspectorClose)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            if readers.isEmpty {
                Text(ClarityStrings.timelineReadByEmpty)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(16)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(readers, id: \.actorId) { reader in
                            ReadByRowView(reader: reader, store: store, onTap: nil)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
    }
}

/// Single reader row shared by `ReadByPopoverView` and `ReadByBottomSheet`.
private struct ReadByRowView: View {
    let reader: FfiMessageReader
    let store: MessengerStore
    let onTap: (() -> Void)?

    var body: some View {
        let name = store.displayName(for: reader.actorId, fallback: reader.displayName)
        let row = HStack(spacing: 10) {
            AvatarView(
                monogram: reader.avatarMonogram,
                colorIndex: reader.avatarColorIndex,
                avatarMxc: reader.avatarMxc,
                size: 26,
                store: store
            )
            Text(name)
                .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if let readAtMs = reader.readAtMs {
                Text(formatMessageTime(readAtMs))
                    .font(ClarityTokens.Typography.caption.font.monospacedDigit())
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: ReadByPopoverView.rowHeight)
        .contentShape(Rectangle())

        if let onTap {
            Button(action: onTap) { row }
                .buttonStyle(.plain)
        } else {
            row
        }
    }
}

/// Telegram-style `✓✓ N Seen` row with up to 3 overlapping `18 pt` mini-avatars, used in both
/// the macOS right-click message menu and the iOS `TelegramLongPressOverlay`.
public struct SeenBySummaryRowView: View {
    public let readers: [FfiMessageReader]
    public let store: MessengerStore

    public init(readers: [FfiMessageReader], store: MessengerStore) {
        self.readers = readers
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 8) {
            ClarityIconView(.actionCheckDouble, size: 13, lineWidth: 2)
                .foregroundStyle(ClarityTokens.Colors.accent)
            Text(
                ClarityStrings.format(
                    ClarityStrings.timelineSeenByCount,
                    ["count": "\(readers.count)"]
                )
            )
            .font(ClarityTokens.Typography.bodySmall.font.weight(.medium))
            .foregroundStyle(ClarityTokens.Colors.textPrimary)
            .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: -6) {
                ForEach(Array(readers.prefix(3).enumerated()), id: \.element.actorId) { idx, reader in
                    AvatarView(
                        monogram: reader.avatarMonogram,
                        colorIndex: reader.avatarColorIndex,
                        avatarMxc: reader.avatarMxc,
                        size: 18,
                        store: store
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(ClarityTokens.Colors.surfaceOverlay, lineWidth: 1.5)
                    )
                    .zIndex(Double(3 - idx))
                }
            }
        }
    }
}
