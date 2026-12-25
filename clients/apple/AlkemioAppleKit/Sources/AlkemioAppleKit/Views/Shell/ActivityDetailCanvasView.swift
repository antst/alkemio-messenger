import AlkemioFFI
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Column 3 Master-Detail Activity Canvas (`ADR-0016` / `WP-UX2`).
///
/// Renders either:
/// - A calm empty state when no notification is selected (with unread summary + "Mark all read"), or
/// - A typed Clarity detail card (`680 pt` max measure, `surfaceRaised` / `r10` / hairline border)
///   with full title, selectable body, actor metadata, read/unread toggle (`M`), copy link, and
///   target-aware primary CTA (`Open Memo`, `Open Whiteboard`, `Open Chat`, or `Open in Browser`).
///
/// Invariant: Memos ALWAYS open in their own pop-out window (macOS) or full-screen editor
/// (iOS/iPadOS) — never embedded inside Column 3.
public struct ActivityDetailCanvasView: View {
    @Bindable var store: MessengerStore
    private let explicitNotificationId: String?
    private let isCompactPhone: Bool
    private let onBack: (() -> Void)?

    @State private var copiedLinkFeedback: Bool = false

    public init(
        store: MessengerStore,
        notificationId: String? = nil,
        isCompactPhone: Bool = false,
        onBack: (() -> Void)? = nil
    ) {
        self.store = store
        self.explicitNotificationId = notificationId
        self.isCompactPhone = isCompactPhone
        self.onBack = onBack
    }

    private var activeId: String? {
        explicitNotificationId ?? store.selectedNotificationId
    }

    private var selectedItem: FfiAlkemioNotificationItem? {
        guard let id = activeId else { return nil }
        return store.alkemioNotifications.first(where: { $0.id == id })
    }

    public var body: some View {
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                if let item = selectedItem {
                    detailHeader(for: item)
                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(height: 1)
                    detailBody(for: item)
                } else {
                    emptyCanvas
                }
            }

            if isCompactPhone, let item = selectedItem, let queue = queueContext(for: item.id) {
                Button {
                    advanceQueue(from: item, nextId: queue.nextId)
                } label: {
                    Text(queue.nextId != nil ? ClarityStrings.activityQueueNext : ClarityStrings.activityQueueDone)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.trailing, ClarityTokens.Space.s16)
                .padding(.bottom, ClarityTokens.Space.s16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceCanvas)
        .onDisappear {
            if isCompactPhone {
                store.cancelNotificationDwellTimer()
            }
        }
    }

    private func queueContext(for itemId: String) -> (index: Int, total: Int, nextId: String?)? {
        let queueIds: [String]
        if !store.activityQueueSnapshotIds.isEmpty,
           store.activityQueueSnapshotIds.contains(itemId)
        {
            queueIds = store.activityQueueSnapshotIds
        } else {
            let briefing = ActivityBriefingSectioning(
                items: store.alkemioNotifications,
                respondedRequestIds: store.respondedRequestIds,
                votedPollPostIds: store.votedPollPostIds,
                completedQueueItemIds: store.completedActivityQueueItemIds
            )
            queueIds = briefing.needsYou.map(\.id)
        }
        guard let idx = queueIds.firstIndex(of: itemId) else { return nil }
        let nextIdx = idx + 1
        let nextId = nextIdx < queueIds.count ? queueIds[nextIdx] : nil
        return (index: idx + 1, total: queueIds.count, nextId: nextId)
    }

    private func advanceQueue(from item: FfiAlkemioNotificationItem, nextId: String?) {
        Task {
            let ok = await store.markAlkemioNotificationRead(id: item.id)
            // Per SPACES-UX-CONCEPT.md §3.4: ONLY clear attention on `Next` for personal mentions
            // (never on unacted invitations or unvoted polls — those move to `Still open`).
            if ok && MessengerStore.isPersonalMentionNotification(item) {
                store.completeActivityAttention(notificationId: item.id)
            }
            if let nextId {
                store.selectNotification(nextId, startDwellTimer: true)
            } else {
                store.activityQueueSnapshotIds = []
                store.clearSelectedNotification()
                if isCompactPhone {
                    onBack?()
                }
            }
        }
    }

    // MARK: - Empty Canvas (No Selection / All Caught Up)

    private var emptyCanvas: some View {
        VStack(spacing: ClarityTokens.Space.s12) {
            Spacer()

            ZStack {
                Circle()
                    .fill(ClarityTokens.Colors.surfaceRaised)
                    .frame(width: 56, height: 56)
                ClarityIconView(.navActivity, size: 24, lineWidth: 1.6)
                    .foregroundStyle(ClarityTokens.Colors.accent)
            }

            if store.alkemioNotifications.isEmpty {
                Text(ClarityStrings.feedEmptyTitle)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(ClarityStrings.feedEmptyBody)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            } else {
                Text(ClarityStrings.feedSelectTitle)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(ClarityStrings.feedSelectBody)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)

                if store.alkemioNotificationsUnreadCount > 0 {
                    let count = store.alkemioNotificationsUnreadCount
                    let countLabel = count == 1
                        ? ClarityStrings.feedUnreadCountOne
                        : ClarityStrings.feedUnreadCountMany.replacingOccurrences(of: "{count}", with: "\(count)")

                    HStack(spacing: ClarityTokens.Space.s12) {
                        Text(countLabel)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
                            .overlay(
                                Capsule(style: .circular)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )

                        Button {
                            Task { await store.markAllAlkemioNotificationsRead() }
                        } label: {
                            Text(ClarityStrings.feedMarkAllRead)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    ClarityTokens.Colors.accent,
                                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, ClarityTokens.Space.s8)
                }
            }

            Spacer()
        }
        .padding(ClarityTokens.Space.s24)
        .frame(maxWidth: ClarityTokens.Layout.textMeasure)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 52 pt Detail Header

    private func detailHeader(for item: FfiAlkemioNotificationItem) -> some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            if isCompactPhone, let onBack {
                Button(action: onBack) {
                    ClarityIconView(.actionChevronLeft, size: 17, lineWidth: 2.0)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }

            kindBadge(for: item)
            readStatusPill(isRead: item.isRead)

            if let queue = queueContext(for: item.id) {
                HStack(spacing: 8) {
                    Text(
                        ClarityStrings.format(
                            ClarityStrings.activityQueueHeader,
                            ["current": "\(queue.index)", "total": "\(queue.total)"]
                        )
                    )
                    .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    if !isCompactPhone {
                        Button {
                            advanceQueue(from: item, nextId: queue.nextId)
                        } label: {
                            Text(
                                queue.nextId != nil
                                    ? ClarityStrings.activityQueueNext
                                    : ClarityStrings.activityQueueDone
                            )
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.accentText)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(
                                ClarityTokens.Colors.accent.opacity(0.12),
                                in: Capsule(style: .circular)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 6)

            if isCompactPhone {
                // Single-row compact phone action buttons (zero line wrapping at 393 pt)
                ClarityIconButton(
                    icon: item.isRead ? .navActivity : .actionCheck,
                    size: 16,
                    buttonSize: 34,
                    helpText: item.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead
                ) {
                    Task { await store.toggleAlkemioNotificationRead(id: item.id) }
                }
                .accessibilityLabel(item.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead)

                if let url = resolvedUrl(for: item) {
                    ClarityIconButton(
                        icon: copiedLinkFeedback ? .actionCheck : .messageLink,
                        size: 16,
                        buttonSize: 34,
                        helpText: ClarityStrings.feedCopyLink
                    ) {
                        copyLink(url.absoluteString)
                    }
                    .accessibilityLabel(ClarityStrings.feedCopyLink)
                }
            } else {
                Button {
                    Task { await store.toggleAlkemioNotificationRead(id: item.id) }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(item.isRead ? .navActivity : .actionCheck, size: 13.5, lineWidth: 1.75)
                        Text(item.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help(item.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead)

                if let url = resolvedUrl(for: item) {
                    Button {
                        copyLink(url.absoluteString)
                    } label: {
                        HStack(spacing: 5) {
                            ClarityIconView(copiedLinkFeedback ? .actionCheck : .messageLink, size: 13.5, lineWidth: 1.75)
                            Text(copiedLinkFeedback ? "Copied" : ClarityStrings.feedCopyLink)
                                .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(
                            copiedLinkFeedback ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            ClarityTokens.Colors.surfaceRaised,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(ClarityStrings.feedCopyLink)
                }
            }
        }
        .padding(.horizontal, isCompactPhone ? ClarityTokens.Space.s12 : ClarityTokens.Space.s20)
        .frame(height: ClarityTokens.Layout.headerHeight)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    // MARK: - Detail Card (680 pt Centered Measure)

    private func detailBody(for item: FfiAlkemioNotificationItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                    // Actor header
                    HStack(spacing: ClarityTokens.Space.s12) {
                        AvatarView(
                            monogram: item.actorAvatarMonogram,
                            colorIndex: item.actorAvatarColorIndex,
                            avatarMxc: item.actorAvatarMxc,
                            size: 42,
                            store: store
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.actorName ?? item.title)
                                .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            Text(formatFullTimestamp(item.createdAtMs))
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        Spacer()
                    }

                    // Full notification title
                    Text(item.title)
                        .font(ClarityTokens.Typography.title.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    // Full body excerpt (with clickable autolinks)
                    if !item.body.isEmpty {
                        Text(RichMessageView.autolinkedAttributedString(from: item.body))
                            .font(ClarityTokens.Typography.body.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(height: 1)

                    // Typed CTA row
                    actionRow(for: item)
                }
                .padding(ClarityTokens.Space.s20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }
            .frame(maxWidth: ClarityTokens.Layout.textMeasure, alignment: .leading)
            .padding(.horizontal, ClarityTokens.Space.s24)
            .padding(.vertical, ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity)
        }
    }

    private func resolvedSpaceName(for item: FfiAlkemioNotificationItem) -> String? {
        if let name = item.targetSpaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let spaceId = item.targetSpaceId,
           let cached = store.spaces.first(where: { $0.id == spaceId })?.displayName,
           !cached.isEmpty
        {
            return cached
        }
        return nil
    }

    @ViewBuilder
    private func actionRow(for item: FfiAlkemioNotificationItem) -> some View {
        let openInSpaceLabel = ActivityBriefingGroupFormatter.openInSpaceLabel(
            spaceName: resolvedSpaceName(for: item)
        )
        HStack(spacing: ClarityTokens.Space.s12) {
            if let inviteAction = item.invitationAction,
               !store.respondedRequestIds.contains(inviteAction.requestId)
            {
                primaryActionButton(title: ClarityStrings.activityAcceptInvite, icon: .actionCheck) {
                    Task {
                        await store.respondToActivityInvitation(
                            notificationId: item.id,
                            action: inviteAction,
                            accept: true
                        )
                    }
                }
                secondaryActionButton(title: ClarityStrings.activityDeclineInvite, icon: .actionClose) {
                    Task {
                        await store.respondToActivityInvitation(
                            notificationId: item.id,
                            action: inviteAction,
                            accept: false
                        )
                    }
                }
                if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
                    if store.experimentalSpacesEnabled {
                        tonalActionButton(title: openInSpaceLabel, icon: .navSpaces) {
                            Task {
                                await store.markAlkemioNotificationRead(id: item.id)
                                store.spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                                await store.selectSpaceLens(spaceId, initialPostId: item.targetPostId)
                            }
                        }
                    } else if let url = resolvedUrl(for: item) {
                        tonalActionButton(title: ClarityStrings.feedOpenInBrowserAction, icon: .messageExternalLink) {
                            Task { await store.markAlkemioNotificationRead(id: item.id) }
                            MessengerStore.openExternalURLInOS(url)
                        }
                    }
                }
            } else if let target = item.documentTarget, target.kind != .other {
                primaryActionButton(
                    title: SpaceDocumentPresentation.openActionLabel(for: target.kind),
                    icon: SpaceDocumentPresentation.icon(for: target.kind)
                ) {
                    store.openNotificationTarget(
                        item,
                        openInBrowser: { MessengerStore.openExternalURLInOS($0) },
                        forceBrowser: false
                    )
                }
                if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
                    if store.experimentalSpacesEnabled {
                        tonalActionButton(title: openInSpaceLabel, icon: .navSpaces) {
                            Task {
                                await store.markAlkemioNotificationRead(id: item.id)
                                store.spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                                await store.selectSpaceLens(spaceId, initialPostId: item.targetPostId)
                            }
                        }
                    } else if let url = resolvedUrl(for: item) {
                        tonalActionButton(title: ClarityStrings.feedOpenInBrowserAction, icon: .messageExternalLink) {
                            Task { await store.markAlkemioNotificationRead(id: item.id) }
                            MessengerStore.openExternalURLInOS(url)
                        }
                    }
                }
            } else if let roomId = item.targetRoomId, !roomId.isEmpty,
                      let messageId = item.targetMessageId, !messageId.isEmpty
            {
                primaryActionButton(title: ClarityStrings.spacesComments, icon: .navChats) {
                    Task { await store.openNotificationCommentDeepLink(item) }
                }
                if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
                    if store.experimentalSpacesEnabled {
                        tonalActionButton(title: openInSpaceLabel, icon: .navSpaces) {
                            Task {
                                await store.markAlkemioNotificationRead(id: item.id)
                                store.spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                                await store.selectSpaceLens(spaceId, initialPostId: item.targetPostId)
                            }
                        }
                    } else if let url = resolvedUrl(for: item) {
                        tonalActionButton(title: ClarityStrings.feedOpenInBrowserAction, icon: .messageExternalLink) {
                            Task { await store.markAlkemioNotificationRead(id: item.id) }
                            MessengerStore.openExternalURLInOS(url)
                        }
                    }
                }
            } else if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
                if store.experimentalSpacesEnabled {
                    primaryActionButton(title: openInSpaceLabel, icon: .navSpaces) {
                        Task {
                            await store.markAlkemioNotificationRead(id: item.id)
                            store.spaceReturnTarget = SpaceReturnTarget(title: ClarityStrings.navActivity)
                            await store.selectSpaceLens(spaceId, initialPostId: item.targetPostId)
                        }
                    }
                } else if let url = resolvedUrl(for: item) {
                    primaryActionButton(title: ClarityStrings.feedOpenInBrowserAction, icon: .messageExternalLink) {
                        Task { await store.markAlkemioNotificationRead(id: item.id) }
                        MessengerStore.openExternalURLInOS(url)
                    }
                }
            } else if store.matchedChatRoomId(for: item) != nil {
                primaryActionButton(title: ClarityStrings.feedOpenChat, icon: .navChats) {
                    store.openNotificationTarget(
                        item,
                        openInBrowser: { MessengerStore.openExternalURLInOS($0) },
                        forceBrowser: false
                    )
                }
            }

            Spacer(minLength: 0)

            // Secondary `⋯` menu: `Open in browser ↗` (never filled per SPACES-UX-CONCEPT.md §3.4)
            if let url = resolvedUrl(for: item) {
                ClarityIconMenu(
                    icon: .actionMore,
                    size: 15,
                    lineWidth: 1.85,
                    buttonSize: 30,
                    helpText: "More actions",
                    borderedSurface: true
                ) {
                    Button {
                        Task { await store.markAlkemioNotificationRead(id: item.id) }
                        MessengerStore.openExternalURLInOS(url)
                    } label: {
                        Label(ClarityStrings.feedOpenInBrowserAction, systemImage: "arrow.up.right.square")
                    }
                    Button {
                        copyLink(url.absoluteString)
                    } label: {
                        Label(ClarityStrings.feedCopyLink, systemImage: "link")
                    }
                }
            }
        }
    }

    private func tonalActionButton(
        title: String,
        icon: ClarityIcon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ClarityIconView(icon, size: 15, lineWidth: 1.85)
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font.weight(.semibold))
            }
            .foregroundStyle(ClarityTokens.Colors.accentText)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                ClarityTokens.Colors.accent.opacity(0.12),
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func primaryActionButton(
        title: String,
        icon: ClarityIcon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ClarityIconView(icon, size: 15, lineWidth: 1.85)
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font.weight(.semibold))
            }
            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                ClarityTokens.Colors.accent,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private func secondaryActionButton(
        title: String,
        icon: ClarityIcon,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                ClarityIconView(icon, size: 14, lineWidth: 1.75)
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font.weight(.medium))
            }
            .foregroundStyle(ClarityTokens.Colors.textPrimary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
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
    }

    // MARK: - Kind & Status Helpers

    private func kindBadge(for item: FfiAlkemioNotificationItem) -> some View {
        let (icon, label): (ClarityIcon, String) = Self.kindPresentation(for: item)
        return HStack(spacing: 5) {
            ClarityIconView(icon, size: 13, lineWidth: 1.75)
            Text(label)
                .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                .lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(ClarityTokens.Colors.accent)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(ClarityTokens.Colors.surfaceSelected, in: Capsule(style: .circular))
    }

    private func readStatusPill(isRead: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isRead ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.accent)
                .frame(width: 6, height: 6)
            Text(isRead ? ClarityStrings.feedStatusRead : ClarityStrings.feedStatusUnread)
                .font(ClarityTokens.Typography.badge.font.weight(.medium))
                .lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(isRead ? ClarityTokens.Colors.textSecondary : ClarityTokens.Colors.textPrimary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
        .overlay(
            Capsule(style: .circular)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    public static func kindPresentation(for item: FfiAlkemioNotificationItem) -> (ClarityIcon, String) {
        if let target = item.documentTarget {
            switch target.kind {
            case .memo:
                return (.docMemo, ClarityStrings.feedKindMemo)
            case .whiteboard:
                return (.docWhiteboard, ClarityStrings.feedKindWhiteboard)
            case .officeText, .officeSheet, .officeSlides, .officeDrawing, .pdf, .other:
                return (
                    SpaceDocumentPresentation.icon(for: target.kind),
                    SpaceDocumentPresentation.label(for: target.kind)
                )
            }
        }
        let upper = "\(item.category) \(item.kind)".uppercased()
        if upper.contains("INVIT") {
            return (.peopleUserPlus, ClarityStrings.feedKindInvitation)
        }
        if upper.contains("MENTION") {
            return (.navActivity, ClarityStrings.feedKindMention)
        }
        if upper.contains("SPACE") || upper.contains("CHALLENGE") || upper.contains("HUB") {
            return (.navSpaces, ClarityStrings.feedKindSpace)
        }
        return (.navActivity, ClarityStrings.feedKindUpdate)
    }

    private func browserHint(for item: FfiAlkemioNotificationItem) -> String? {
        if item.documentTarget != nil {
            return nil
        }
        if store.matchedChatRoomId(for: item) != nil {
            return nil
        }
        return resolvedUrl(for: item) != nil ? ClarityStrings.feedSpaceBrowserHint : nil
    }

    private func resolvedUrl(for item: FfiAlkemioNotificationItem) -> URL? {
        guard let raw = item.documentTarget?.url ?? item.browserUrl,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }

    private func copyLink(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        copiedLinkFeedback = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copiedLinkFeedback = false
        }
    }

    private func formatFullTimestamp(_ epochMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000.0)
        return Self.fullDateFormatter.string(from: date)
    }

    private static let fullDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()
}
