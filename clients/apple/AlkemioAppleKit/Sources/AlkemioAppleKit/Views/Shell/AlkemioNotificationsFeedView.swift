import AlkemioFFI
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Filter tabs for the Alkemio Activity / Notifications Feed (`WP-UI4`, `ADR-0016`).
public enum AlkemioFeedFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case mentions
    case invitations

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return ClarityStrings.feedTabAll
        case .unread: return ClarityStrings.feedTabUnread
        case .mentions: return ClarityStrings.feedTabMentions
        case .invitations: return ClarityStrings.feedTabInvitations
        }
    }
}

/// Alkemio Activity / In-App Notifications Feed (Column 2, `WP-UI4` + `ADR-0016`).
///
/// - On Desktop & Wide Tablet (`!isCompactPhone`): single-click selects a notification into the
///   Column 3 `ActivityDetailCanvasView` (starting the 1-second dwell mark-as-read timer);
///   double-click opens the target immediately and marks it read.
/// - On Compact Phone (`isCompactPhone`): tapping a Chat, Memo, or Whiteboard notification opens
///   the target directly (marking it read immediately); tapping other updates pushes
///   `ActivityDetailCanvasView`.
public struct AlkemioNotificationsFeedView: View {
    @Bindable var store: MessengerStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    private let showCloseButton: Bool
    private let titleOverride: String?
    private let isCompactPhone: Bool
    private let onPushDetail: ((String) -> Void)?
    @State private var expandedGroupIds: Set<String>

    public init(
        store: MessengerStore,
        initialFilter: AlkemioFeedFilter? = nil,
        showCloseButton: Bool = true,
        titleOverride: String? = nil,
        isCompactPhone: Bool = false,
        initialExpandedGroupIds: Set<String> = [],
        onPushDetail: ((String) -> Void)? = nil
    ) {
        self.store = store
        if let initialFilter {
            store.activityFilter = initialFilter
        }
        self.showCloseButton = showCloseButton
        self.titleOverride = titleOverride
        self.isCompactPhone = isCompactPhone
        self._expandedGroupIds = State(initialValue: initialExpandedGroupIds)
        self.onPushDetail = onPushDetail
    }

    public static func filteredItems(
        _ items: [FfiAlkemioNotificationItem],
        filter: AlkemioFeedFilter
    ) -> [FfiAlkemioNotificationItem] {
        switch filter {
        case .all:
            return items
        case .unread:
            return items.filter { !$0.isRead }
        case .mentions:
            return items.filter { item in
                let upper = "\(item.category) \(item.kind)".uppercased()
                return upper.contains("MENTION")
            }
        case .invitations:
            return items.filter { item in
                let upper = "\(item.category) \(item.kind)".uppercased()
                return upper.contains("INVIT")
            }
        }
    }

    private var displayedItems: [FfiAlkemioNotificationItem] {
        Self.filteredItems(store.alkemioNotifications, filter: store.activityFilter)
    }

    public var body: some View {
        VStack(spacing: 0) {
            feedHeader
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            filterBar

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            feedBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
        .task(id: store.sessionEpoch) {
            if store.alkemioNotifications.isEmpty && !store.isLoadingAlkemioNotifications {
                await store.loadAlkemioNotifications(reset: true)
            }
        }
    }

    private var feedHeader: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            Text(titleOverride ?? ClarityStrings.navActivity)
                .font(ClarityTokens.Typography.title.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Spacer()
            if store.alkemioNotificationsUnreadCount > 0 {
                Button(ClarityStrings.feedMarkAllRead) {
                    Task { await store.markAllAlkemioNotificationsRead() }
                }
                .buttonStyle(.plain)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.accent)
            }
            ClarityIconButton(
                icon: .statusRefresh,
                size: 13.5,
                buttonSize: 26,
                helpText: "Refresh"
            ) {
                Task { await store.loadAlkemioNotifications(reset: true) }
            }
            if showCloseButton {
                ClarityIconButton(
                    icon: .actionClose,
                    size: 15,
                    buttonSize: 28,
                    helpText: "Close"
                ) {
                    store.selectNavSection(.chats)
                    dismiss()
                }
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(AlkemioFeedFilter.allCases) { tab in
                    let isSelected = (store.activityFilter == tab)
                    Button {
                        store.activityFilter = tab
                    } label: {
                        HStack(spacing: 4) {
                            Text(tab.title)
                                .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                            if tab == .unread && store.alkemioNotificationsUnreadCount > 0 {
                                ClarityCountBadge(count: Int(store.alkemioNotificationsUnreadCount), isMuted: false)
                            }
                        }
                        .foregroundStyle(isSelected ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? ClarityTokens.Colors.accent.opacity(0.08) : ClarityTokens.Colors.surfaceRaised,
                            in: Capsule(style: .circular)
                        )
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(
                                    isSelected ? ClarityTokens.Colors.accent.opacity(0.35) : ClarityTokens.Colors.separator,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var feedBody: some View {
        if let err = store.alkemioNotificationsError, displayedItems.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.statusAlert, size: 24, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.warning)
                Text(ClarityStrings.feedErrorLoading)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(err)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") {
                    Task { await store.loadAlkemioNotifications(reset: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.isLoadingAlkemioNotifications && displayedItems.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading…")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if displayedItems.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.navActivity, size: 26, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Text(ClarityStrings.feedEmptyTitle)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(ClarityStrings.feedEmptyBody)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let briefing = ActivityBriefingSectioning(
                items: displayedItems,
                respondedRequestIds: store.respondedRequestIds,
                votedPollPostIds: store.votedPollPostIds
            )
            let itemsById = Dictionary(
                displayedItems.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !briefing.needsYouGroups.isEmpty {
                        briefingSectionHeader(ClarityStrings.activityNeedsYou)
                        ForEach(briefing.needsYouGroups, id: \.groupId) { group in
                            briefingGroupView(group, itemsById: itemsById)
                        }
                    }

                    if !briefing.movedGroups.isEmpty {
                        briefingSectionHeader(ClarityStrings.activityMoved)
                        ForEach(briefing.movedGroups, id: \.groupId) { group in
                            briefingGroupView(group, itemsById: itemsById)
                        }
                    }

                    if !briefing.stillOpenGroups.isEmpty || !briefing.earlierGroups.isEmpty {
                        caughtUpDivider
                    }

                    if !briefing.stillOpenGroups.isEmpty {
                        briefingSectionHeader(ClarityStrings.activityStillOpen)
                        ForEach(briefing.stillOpenGroups, id: \.groupId) { group in
                            briefingGroupView(group, itemsById: itemsById)
                        }
                    }

                    if !briefing.earlierGroups.isEmpty {
                        briefingSectionHeader(ClarityStrings.activityEarlier)
                        ForEach(briefing.earlierGroups, id: \.groupId) { group in
                            briefingGroupView(group, itemsById: itemsById)
                        }
                    }

                    if store.alkemioNotificationsHasMore {
                        Button {
                            Task { await store.loadAlkemioNotifications(reset: false) }
                        } label: {
                            HStack(spacing: 6) {
                                if store.isLoadingAlkemioNotifications {
                                    ProgressView().controlSize(.small)
                                }
                                Text(ClarityStrings.feedLoadMore)
                                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isLoadingAlkemioNotifications)
                    }
                }
                .padding(ClarityTokens.Space.s12)
            }
        }
    }

    private func trailingOpenGlyph(for item: FfiAlkemioNotificationItem) -> ClarityIcon {
        if item.documentTarget != nil {
            return .docPopOut
        }
        if store.matchedChatRoomId(for: item) != nil {
            return .navChats
        }
        return .messageExternalLink
    }

    private func handlePrimaryTap(on item: FfiAlkemioNotificationItem) {
        if isCompactPhone {
            // Compact phone: direct open for Memo, Whiteboard, or matched Chat; push Detail for others.
            let isDirectOpen = item.documentTarget != nil || store.matchedChatRoomId(for: item) != nil
            if isDirectOpen {
                store.openNotificationTarget(item, openInBrowser: { openURL($0) }, forceBrowser: false)
            } else {
                store.selectNotification(item.id, startDwellTimer: true)
                onPushDetail?(item.id)
            }
            return
        }
        #if os(macOS)
        if NSEvent.modifierFlags.contains(.command) {
            store.openNotificationTarget(
                item,
                openInBrowser: { MessengerStore.openExternalURLInOS($0) },
                forceBrowser: true
            )
            return
        }
        #endif
        store.selectNotification(item.id, startDwellTimer: true)
    }

    private func notificationRow(_ item: FfiAlkemioNotificationItem) -> some View {
        let isSelected = !isCompactPhone && (store.selectedNotificationId == item.id)
        let rowBg: Color = {
            if isSelected {
                return ClarityTokens.Colors.accent.opacity(0.08)
            }
            return item.isRead
                ? ClarityTokens.Colors.surfaceRaised.opacity(0.55)
                : ClarityTokens.Colors.accent.opacity(0.04)
        }()
        let borderColor: Color = {
            if isSelected {
                return ClarityTokens.Colors.accent.opacity(0.65)
            }
            return item.isRead ? ClarityTokens.Colors.separator : ClarityTokens.Colors.accent.opacity(0.25)
        }()

        return HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .topLeading) {
                AvatarView(
                    monogram: item.actorAvatarMonogram,
                    colorIndex: item.actorAvatarColorIndex,
                    avatarMxc: item.actorAvatarMxc,
                    size: 36,
                    store: store
                )
                if !item.isRead {
                    Circle()
                        .fill(ClarityTokens.Colors.accent)
                        .frame(width: 8, height: 8)
                        .overlay(
                            Circle().stroke(ClarityTokens.Colors.surfaceSidebar, lineWidth: 1.5)
                        )
                        .offset(x: -2, y: -2)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.title)
                        .font(ClarityTokens.Typography.rowTitle.font.weight(item.isRead ? .medium : .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    Text(formatCompactTimestamp(item.createdAtMs))
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }

                if !item.body.isEmpty {
                    Text(item.body)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(
                            isSelected ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary
                        )
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 4) {
                    if let target = item.documentTarget, target.kind != .other {
                        ClarityIconView(
                            SpaceDocumentPresentation.icon(for: target.kind),
                            size: 11.5,
                            lineWidth: 1.75
                        )
                        Text(SpaceDocumentPresentation.openActionLabel(for: target.kind))
                            .font(ClarityTokens.Typography.badge.font.weight(.medium))
                    } else if let roomId = item.targetRoomId, !roomId.isEmpty,
                              let messageId = item.targetMessageId, !messageId.isEmpty
                    {
                        ClarityIconView(.navChats, size: 11.5, lineWidth: 1.75)
                        Text(ClarityStrings.spacesComments)
                            .font(ClarityTokens.Typography.badge.font.weight(.medium))
                    } else if let spaceId = item.targetSpaceId, !spaceId.isEmpty {
                        ClarityIconView(.navSpaces, size: 11.5, lineWidth: 1.75)
                        Text(store.spaces.first(where: { $0.id == spaceId })?.displayName ?? ClarityStrings.spacesTitle)
                            .font(ClarityTokens.Typography.badge.font.weight(.medium))
                            .lineLimit(1)
                    } else if store.matchedChatRoomId(for: item) != nil {
                        ClarityIconView(.navChats, size: 11.5, lineWidth: 1.75)
                        Text(ClarityStrings.feedOpenChat)
                            .font(ClarityTokens.Typography.badge.font.weight(.medium))
                    } else if item.browserUrl != nil {
                        Text(ClarityStrings.feedOpenInBrowser)
                            .font(ClarityTokens.Typography.badge.font)
                    }
                    Spacer(minLength: 4)
                    ClarityIconView(trailingOpenGlyph(for: item), size: 11.5, lineWidth: 1.6)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary.opacity(0.8))
                }
                .foregroundStyle(ClarityTokens.Colors.accentText)
                .padding(.top, 2)

                if let inviteAction = item.invitationAction,
                   !store.respondedRequestIds.contains(inviteAction.requestId)
                {
                    HStack(spacing: 8) {
                        Button {
                            Task {
                                await store.respondToActivityInvitation(
                                    notificationId: item.id,
                                    action: inviteAction,
                                    accept: true
                                )
                            }
                        } label: {
                            Text(ClarityStrings.activityAcceptInvite)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    ClarityTokens.Colors.accent,
                                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            Task {
                                await store.respondToActivityInvitation(
                                    notificationId: item.id,
                                    action: inviteAction,
                                    accept: false
                                )
                            }
                        } label: {
                            Text(ClarityStrings.activityDeclineInvite)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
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
                    .padding(.top, 4)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            rowBg,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(borderColor, lineWidth: isSelected ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .onTapGesture(count: 2) {
            store.openNotificationTarget(item, openInBrowser: { openURL($0) }, forceBrowser: false)
        }
        .onTapGesture(count: 1) {
            handlePrimaryTap(on: item)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
        .contextMenu {
            Button {
                Task { await store.toggleAlkemioNotificationRead(id: item.id) }
            } label: {
                Label(
                    item.isRead ? ClarityStrings.feedMarkUnread : ClarityStrings.feedMarkRead,
                    systemImage: item.isRead ? "envelope.badge" : "checkmark.circle"
                )
            }
            Divider()
            if let target = item.documentTarget, target.kind != .other {
                Button {
                    store.openNotificationTarget(item, openInBrowser: { openURL($0) }, forceBrowser: false)
                } label: {
                    Label(
                        SpaceDocumentPresentation.openActionLabel(for: target.kind),
                        systemImage: SpaceDocumentPresentation.systemImageName(for: target.kind)
                    )
                }
            } else if store.matchedChatRoomId(for: item) != nil {
                Button {
                    store.openNotificationTarget(item, openInBrowser: { openURL($0) }, forceBrowser: false)
                } label: {
                    Label(ClarityStrings.feedOpenChat, systemImage: "bubble.left.and.bubble.right")
                }
            }
            if let raw = item.documentTarget?.url ?? item.browserUrl,
               let url = URL(string: raw),
               let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
            {
                Button {
                    Task { await store.markAlkemioNotificationRead(id: item.id) }
                    MessengerStore.openExternalURLInOS(url)
                } label: {
                    Label(ClarityStrings.feedOpenInBrowserAction, systemImage: "safari")
                }
                Button {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    #else
                    UIPasteboard.general.string = url.absoluteString
                    #endif
                } label: {
                    Label(ClarityStrings.feedCopyLink, systemImage: "link")
                }
            }
        }
    }

    @ViewBuilder
    private func briefingGroupView(
        _ group: FfiActivityBriefingGroup,
        itemsById: [String: FfiAlkemioNotificationItem]
    ) -> some View {
        let groupItems = group.itemIds.compactMap { itemsById[$0] }
        let primaryItem = itemsById[group.primaryItemId] ?? groupItems.first
        if !group.isGrouped || groupItems.count < 2 {
            if let item = primaryItem {
                notificationRow(item)
            }
        } else {
            groupedNotificationCard(group: group, items: groupItems, primaryItem: primaryItem)
        }
    }

    private func groupedNotificationCard(
        group: FfiActivityBriefingGroup,
        items: [FfiAlkemioNotificationItem],
        primaryItem: FfiAlkemioNotificationItem?
    ) -> some View {
        let isExpanded = expandedGroupIds.contains(group.groupId)
        let hasUnread = group.unreadCount > 0
        let unreadIds = items.filter { !$0.isRead }.map(\.id)
        let uniqueAvatars: [FfiAlkemioNotificationItem] = {
            var seen = Set<String>()
            var result: [FfiAlkemioNotificationItem] = []
            for item in items {
                let key = item.actorName ?? item.actorAvatarMonogram
                if seen.insert(key).inserted {
                    result.append(item)
                }
                if result.count == 3 { break }
            }
            return result
        }()

        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    ZStack(alignment: .topLeading) {
                        HStack(spacing: -4) {
                            ForEach(uniqueAvatars, id: \.id) { avatarItem in
                                AvatarView(
                                    monogram: avatarItem.actorAvatarMonogram,
                                    colorIndex: avatarItem.actorAvatarColorIndex,
                                    avatarMxc: avatarItem.actorAvatarMxc,
                                    size: 24,
                                    store: store
                                )
                                .overlay(
                                    Circle().stroke(ClarityTokens.Colors.surfaceSidebar, lineWidth: 1.5)
                                )
                            }
                        }
                        if hasUnread {
                            Circle()
                                .fill(ClarityTokens.Colors.accent)
                                .frame(width: 8, height: 8)
                                .overlay(
                                    Circle().stroke(ClarityTokens.Colors.surfaceSidebar, lineWidth: 1.5)
                                )
                                .offset(x: -2, y: -2)
                        }
                    }

                    Spacer(minLength: 4)

                    Text(formatCompactTimestamp(group.latestCreatedAtMs))
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .fixedSize()
                }

                Text(ActivityBriefingGroupFormatter.summary(for: group))
                    .font(ClarityTokens.Typography.rowTitle.font.weight(hasUnread ? .semibold : .medium))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)

                if let latest = primaryItem ?? items.first, !latest.body.isEmpty {
                    Text(latest.body)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    Button {
                        withAnimation(ClarityTokens.Motion.fast) {
                            if isExpanded {
                                expandedGroupIds.remove(group.groupId)
                            } else {
                                expandedGroupIds.insert(group.groupId)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            ClarityIconView(
                                isExpanded ? .actionChevronUp : .actionChevronDown,
                                size: 11,
                                lineWidth: 1.85
                            )
                            Text(
                                isExpanded
                                    ? ClarityStrings.activityGroupCollapse
                                    : ClarityStrings.format(
                                        ClarityStrings.activityGroupExpand,
                                        ["count": "\(group.totalCount)"]
                                    )
                            )
                            .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize()
                        }
                        .foregroundStyle(ClarityTokens.Colors.accentText)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)

                    if !unreadIds.isEmpty {
                        Button {
                            Task { await store.markAlkemioNotificationsRead(ids: unreadIds) }
                        } label: {
                            Text(ClarityStrings.feedMarkRead)
                                .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    ClarityTokens.Colors.surfaceCanvas,
                                    in: Capsule(style: .circular)
                                )
                                .overlay(
                                    Capsule(style: .circular)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                hasUnread
                    ? ClarityTokens.Colors.accent.opacity(0.06)
                    : ClarityTokens.Colors.surfaceRaised.opacity(0.6),
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(
                        hasUnread ? ClarityTokens.Colors.accent.opacity(0.32) : ClarityTokens.Colors.separator,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
            .onTapGesture {
                if let primary = primaryItem ?? items.first {
                    store.selectNotification(primary.id, startDwellTimer: true)
                }
            }

            if isExpanded {
                HStack(alignment: .top, spacing: 8) {
                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(width: 2)
                        .padding(.vertical, 4)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(items, id: \.id) { item in
                            notificationRow(item)
                        }
                    }
                }
                .padding(.leading, 8)
            }
        }
    }

    private func briefingSectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(ClarityTokens.Colors.textSecondary)
            .padding(.horizontal, 4)
            .padding(.top, 4)
    }

    private var caughtUpDivider: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)
            HStack(spacing: 4) {
                ClarityIconView(.actionCheck, size: 11, lineWidth: 2.0)
                    .foregroundStyle(ClarityTokens.Colors.success)
                Text(ClarityStrings.activityAllCaughtUp)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    .lineLimit(1)
            }
            .fixedSize()
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)
        }
        .padding(.vertical, 6)
    }
}
