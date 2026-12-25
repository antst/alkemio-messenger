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
        case .all: return ClarityStrings.activityFilterEverything
        case .unread: return ClarityStrings.activityFilterUnreadOnly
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
    @State private var isSearching: Bool = false
    @State private var searchQuery: String = ""
    @State private var stillOpenExpandedOverride: Bool? = nil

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
        let filtered = Self.filteredItems(store.alkemioNotifications, filter: store.activityFilter)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return filtered }
        return filtered.filter { item in
            item.title.lowercased().contains(q)
                || item.body.lowercased().contains(q)
                || (item.actorName?.lowercased().contains(q) ?? false)
                || (item.targetSpaceName?.lowercased().contains(q) ?? false)
        }
    }

    private var currentBriefing: ActivityBriefingSectioning {
        ActivityBriefingSectioning(
            items: displayedItems,
            respondedRequestIds: store.respondedRequestIds,
            votedPollPostIds: store.votedPollPostIds,
            completedQueueItemIds: store.completedActivityQueueItemIds
        )
    }

    public var body: some View {
        let briefing = currentBriefing
        ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 0) {
                if store.showActivityEarlierList {
                    earlierHeader
                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(height: 1)
                    earlierBody(briefing: briefing)
                } else {
                    feedHeader(summary: briefing.summary)
                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(height: 1)

                    if isSearching {
                        searchBar
                        Rectangle()
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 1)
                    }

                    if store.activityFilter != .all {
                        activeFilterChipBar
                        Rectangle()
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 1)
                    }

                    feedBody(briefing: briefing)
                }
            }

            if isCompactPhone && !store.showActivityEarlierList && !briefing.needsYou.isEmpty {
                Button {
                    if let first = briefing.needsYou.first {
                        store.openActivityItemFromBriefing(first, needsYouQueueIds: briefing.needsYou.map(\.id))
                        onPushDetail?(first.id)
                    }
                } label: {
                    Text("\(ClarityStrings.activityQueueNext) (\(briefing.needsYou.count))")
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .padding(.trailing, ClarityTokens.Space.s16)
                .padding(.bottom, ClarityTokens.Space.s16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
        .task(id: store.sessionEpoch) {
            if store.alkemioNotifications.isEmpty && !store.isLoadingAlkemioNotifications {
                await store.loadAlkemioNotifications(reset: true)
            }
        }
    }

    private func feedHeader(summary: FfiActivityBriefingSummary) -> some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(titleOverride ?? ClarityStrings.navActivity)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(
                    ActivityBriefingGroupFormatter.sinceSubtitle(
                        distinctSpaceCount: summary.distinctSpaceCount
                    )
                )
                .font(ClarityTokens.Typography.badge.font)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            ClarityIconButton(
                icon: .actionSearch,
                size: 14,
                buttonSize: 28,
                helpText: "Search Activity"
            ) {
                withAnimation(ClarityTokens.Motion.fast) {
                    isSearching.toggle()
                    if !isSearching { searchQuery = "" }
                }
            }

            Menu {
                Section(ClarityStrings.activityFilterShow) {
                    ForEach(AlkemioFeedFilter.allCases) { tab in
                        Button {
                            store.activityFilter = tab
                        } label: {
                            if store.activityFilter == tab {
                                Label(tab.title, systemImage: "checkmark")
                            } else {
                                Text(tab.title)
                            }
                        }
                    }
                }
                Divider()
                Button(ClarityStrings.feedMarkAllRead) {
                    Task { await store.markAllAlkemioNotificationsRead() }
                }
                .disabled(store.alkemioNotificationsUnreadCount == 0)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions")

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

    private var earlierHeader: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            Button {
                store.showActivityEarlierList = false
            } label: {
                HStack(spacing: 4) {
                    ClarityIconView(.actionChevronLeft, size: 14, lineWidth: 2.0)
                    Text(ClarityStrings.navActivity)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                }
                .foregroundStyle(ClarityTokens.Colors.accent)
            }
            .buttonStyle(.plain)

            Spacer()

            Text(ClarityStrings.activityEarlier)
                .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textPrimary)

            Spacer()
        }
        .padding(.horizontal, ClarityTokens.Space.s12)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            ClarityIconView(.actionSearch, size: 13, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.textTertiary)
            TextField("Search Activity…", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(ClarityTokens.Typography.secondary.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    ClarityIconView(.actionClose, size: 11, lineWidth: 2)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ClarityTokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
        .padding(.horizontal, ClarityTokens.Space.s12)
        .padding(.vertical, 6)
    }

    private var activeFilterChipBar: some View {
        HStack(spacing: 6) {
            Button {
                store.activityFilter = .all
            } label: {
                HStack(spacing: 5) {
                    Text(store.activityFilter.title)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    ClarityIconView(.actionClose, size: 10, lineWidth: 2.0)
                }
                .foregroundStyle(ClarityTokens.Colors.accentText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(ClarityTokens.Colors.accent.opacity(0.10), in: Capsule(style: .circular))
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(ClarityTokens.Colors.accent.opacity(0.35), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            Spacer()
        }
        .padding(.horizontal, ClarityTokens.Space.s12)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func earlierBody(briefing: ActivityBriefingSectioning) -> some View {
        let itemsById = Dictionary(
            displayedItems.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(briefing.earlierGroups, id: \.groupId) { group in
                    briefingGroupView(group, itemsById: itemsById)
                }
            }
            .padding(ClarityTokens.Space.s12)
        }
    }

    @ViewBuilder
    private func feedBody(briefing: ActivityBriefingSectioning) -> some View {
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
            let itemsById = Dictionary(
                displayedItems.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            let isStillOpenExpanded = stillOpenExpandedOverride ?? briefing.summary.stillOpenExpandedByDefault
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

                    caughtUpDivider

                    if !briefing.stillOpenGroups.isEmpty || !briefing.earlierGroups.isEmpty {
                        HStack(spacing: 8) {
                            if !briefing.stillOpenGroups.isEmpty {
                                Button {
                                    withAnimation(ClarityTokens.Motion.fast) {
                                        stillOpenExpandedOverride = !isStillOpenExpanded
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(
                                            ClarityStrings.format(
                                                ClarityStrings.activityStillOpenCount,
                                                ["count": "\(briefing.summary.stillOpenCount)"]
                                            )
                                        )
                                        ClarityIconView(
                                            isStillOpenExpanded ? .actionChevronUp : .actionChevronDown,
                                            size: 10,
                                            lineWidth: 1.8
                                        )
                                    }
                                    .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                }
                                .buttonStyle(.plain)
                            }

                            if !briefing.stillOpenGroups.isEmpty && !briefing.earlierGroups.isEmpty {
                                Text("·")
                                    .font(ClarityTokens.Typography.caption.font)
                                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                            }

                            if !briefing.earlierGroups.isEmpty {
                                Button {
                                    store.showActivityEarlierList = true
                                } label: {
                                    Text(ClarityStrings.activityEarlierDisclosure)
                                        .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                        .foregroundStyle(ClarityTokens.Colors.accentText)
                                }
                                .buttonStyle(.plain)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                    }

                    if isStillOpenExpanded && !briefing.stillOpenGroups.isEmpty {
                        ForEach(briefing.stillOpenGroups, id: \.groupId) { group in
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
            .refreshable {
                await store.loadAlkemioNotifications(reset: true)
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
                if MessengerStore.isPersonalMentionNotification(item) {
                    store.openActivityItemFromBriefing(item, needsYouQueueIds: currentBriefing.needsYou.map(\.id))
                }
                store.openNotificationTarget(item, openInBrowser: { openURL($0) }, forceBrowser: false)
            } else {
                store.openActivityItemFromBriefing(item, needsYouQueueIds: currentBriefing.needsYou.map(\.id))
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
        store.openActivityItemFromBriefing(item, needsYouQueueIds: currentBriefing.needsYou.map(\.id))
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
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(formatCompactTimestamp(item.createdAtMs))
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .fixedSize()
                }

                // Line 2: <Real Space name (<=40%)> · <reason or excerpt> — NEVER generic "Spaces"
                // Avoid repeating the card title verbatim as the Space name (e.g. invitation cards).
                let rawSpaceName = resolvedSpaceName(for: item)
                let spaceName: String? = rawSpaceName.flatMap { name in
                    name.caseInsensitiveCompare(item.title) == .orderedSame ? nil : name
                }
                HStack(spacing: 4) {
                    if let spaceName, !spaceName.isEmpty {
                        Text(spaceName)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.accentText)
                            .lineLimit(1)
                            .frame(maxWidth: 105, alignment: .leading)
                        if !item.body.isEmpty {
                            Text("·")
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        }
                    }
                    if !item.body.isEmpty {
                        Text(item.body)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(
                                isSelected ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary
                            )
                            .lineLimit(1)
                    }
                }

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

    private func resolvedSpaceName(
        for group: FfiActivityBriefingGroup,
        primaryItem: FfiAlkemioNotificationItem?
    ) -> String? {
        if let name = group.targetSpaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let spaceId = group.targetSpaceId,
           let cached = store.spaces.first(where: { $0.id == spaceId })?.displayName,
           !cached.isEmpty
        {
            return cached
        }
        return primaryItem.flatMap { resolvedSpaceName(for: $0) }
    }

    /// Returns `true` when a collapsed grouped Activity card owns the currently selected notification
    /// on Desktop/iPad so Column 2 visually highlights the active group just like single cards.
    public static func isGroupedCardSelected(
        selectedNotificationId: String?,
        groupItemIds: [String],
        isExpanded: Bool,
        isCompactPhone: Bool
    ) -> Bool {
        guard !isCompactPhone, !isExpanded, let selectedId = selectedNotificationId else {
            return false
        }
        return groupItemIds.contains(selectedId)
    }

    private func groupedNotificationCard(
        group: FfiActivityBriefingGroup,
        items: [FfiAlkemioNotificationItem],
        primaryItem: FfiAlkemioNotificationItem?
    ) -> some View {
        let isExpanded = expandedGroupIds.contains(group.groupId)
        let isGroupSelected = Self.isGroupedCardSelected(
            selectedNotificationId: store.selectedNotificationId,
            groupItemIds: group.itemIds,
            isExpanded: isExpanded,
            isCompactPhone: isCompactPhone
        )
        let hasUnread = group.unreadCount > 0
        let unreadIds = items.filter { !$0.isRead }.map(\.id)
        let allUniqueActors: [FfiAlkemioNotificationItem] = {
            var seen = Set<String>()
            var result: [FfiAlkemioNotificationItem] = []
            for item in items {
                let key = item.actorName ?? item.actorAvatarMonogram
                if seen.insert(key).inserted {
                    result.append(item)
                }
            }
            return result
        }()
        let visibleAvatars = Array(allUniqueActors.prefix(3))
        let overflowActors = max(0, allUniqueActors.count - 3)
        let workTitle = ActivityBriefingGroupFormatter.workTitle(for: group, fallbackTitle: primaryItem?.title)
        let spaceName = resolvedSpaceName(for: group, primaryItem: primaryItem)
        let reasonText = ActivityBriefingGroupFormatter.reasonText(for: group, fallbackBody: primaryItem?.body)

        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 5) {
                // Top meta row: stacked avatars (+N) + unread dot + time + trailing expand chevron
                HStack(alignment: .center, spacing: 6) {
                    ZStack(alignment: .topLeading) {
                        HStack(spacing: -4) {
                            ForEach(visibleAvatars, id: \.id) { avatarItem in
                                AvatarView(
                                    monogram: avatarItem.actorAvatarMonogram,
                                    colorIndex: avatarItem.actorAvatarColorIndex,
                                    avatarMxc: avatarItem.actorAvatarMxc,
                                    size: 22,
                                    store: store
                                )
                                .overlay(
                                    Circle().stroke(ClarityTokens.Colors.surfaceSidebar, lineWidth: 1.5)
                                )
                            }
                            if overflowActors > 0 {
                                Text("+\(overflowActors)")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    .frame(width: 22, height: 22)
                                    .background(ClarityTokens.Colors.surfaceRaised, in: Circle())
                                    .overlay(
                                        Circle().stroke(ClarityTokens.Colors.surfaceSidebar, lineWidth: 1.5)
                                    )
                            }
                        }
                        if hasUnread {
                            Circle()
                                .fill(ClarityTokens.Colors.accent)
                                .frame(width: 7.5, height: 7.5)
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

                    Button {
                        withAnimation(ClarityTokens.Motion.fast) {
                            if isExpanded {
                                expandedGroupIds.remove(group.groupId)
                            } else {
                                expandedGroupIds.insert(group.groupId)
                            }
                        }
                    } label: {
                        ClarityIconView(
                            isExpanded ? .actionChevronUp : .actionChevronDown,
                            size: 12,
                            lineWidth: 1.9
                        )
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? ClarityStrings.activityGroupCollapse : ClarityStrings.format(ClarityStrings.activityGroupExpand, ["count": "\(group.totalCount)"]))
                }

                // Line 1 (Subject-first): <Work title> · N new (using `group.unreadCount`; title truncates BEFORE count!)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(workTitle)
                        .font(ClarityTokens.Typography.rowTitle.font.weight(hasUnread ? .semibold : .medium))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    if group.unreadCount > 0 {
                        let countBadge = ClarityStrings.format(
                            ClarityStrings.activityGroupNewCount,
                            ["title": "", "count": "\(group.unreadCount)"]
                        ).trimmingCharacters(in: .whitespaces)
                        Text(countBadge)
                            .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.accentText)
                            .fixedSize()
                    }
                }

                // Line 2: <Real Space name (<=40%)> · <reason>
                HStack(spacing: 4) {
                    if let spaceName, !spaceName.isEmpty {
                        Text(spaceName)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.accentText)
                            .lineLimit(1)
                            .frame(maxWidth: 105, alignment: .leading)
                        Text("·")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    Text(reasonText)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(
                            isGroupSelected ? ClarityTokens.Colors.textPrimary : ClarityTokens.Colors.textSecondary
                        )
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isGroupSelected
                    ? ClarityTokens.Colors.accent.opacity(0.08)
                    : (hasUnread
                        ? ClarityTokens.Colors.accent.opacity(0.06)
                        : ClarityTokens.Colors.surfaceRaised.opacity(0.6)),
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(
                        isGroupSelected
                            ? ClarityTokens.Colors.accent.opacity(0.65)
                            : (hasUnread ? ClarityTokens.Colors.accent.opacity(0.32) : ClarityTokens.Colors.separator),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
            .onTapGesture {
                if let primary = primaryItem ?? items.first {
                    store.openActivityItemFromBriefing(primary, needsYouQueueIds: currentBriefing.needsYou.map(\.id))
                    if isCompactPhone {
                        onPushDetail?(primary.id)
                    }
                }
            }
            .contextMenu {
                if !unreadIds.isEmpty {
                    Button {
                        Task { await store.markAlkemioNotificationsRead(ids: unreadIds) }
                    } label: {
                        Label(ClarityStrings.feedMarkRead, systemImage: "checkmark.circle")
                    }
                }
                Button {
                    withAnimation(ClarityTokens.Motion.fast) {
                        if isExpanded {
                            expandedGroupIds.remove(group.groupId)
                        } else {
                            expandedGroupIds.insert(group.groupId)
                        }
                    }
                } label: {
                    Label(
                        isExpanded ? ClarityStrings.activityGroupCollapse : ClarityStrings.format(ClarityStrings.activityGroupExpand, ["count": "\(group.totalCount)"]),
                        systemImage: isExpanded ? "chevron.up" : "chevron.down"
                    )
                }
            }

            if isExpanded {
                let visibleChildren = Array(items.prefix(5))
                let extraCount = max(0, items.count - 5)
                HStack(alignment: .top, spacing: 8) {
                    Rectangle()
                        .fill(ClarityTokens.Colors.separator)
                        .frame(width: 2)
                        .padding(.vertical, 4)
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(visibleChildren, id: \.id) { child in
                            compactExpandedChildRow(child)
                        }
                        if extraCount > 0, let primary = primaryItem ?? items.first {
                            Button {
                                Task { await store.openNotificationCommentDeepLink(primary) }
                            } label: {
                                Text(
                                    ClarityStrings.format(
                                        ClarityStrings.activityGroupMoreInDiscussion,
                                        ["count": "\(extraCount)"]
                                    )
                                )
                                .font(ClarityTokens.Typography.badge.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accentText)
                                .padding(.vertical, 4)
                                .padding(.horizontal, 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.leading, 8)
            }
        }
    }

    /// Compact 1–2 line expanded child row (`Author · time · excerpt`, strictly 1–2 lines total, `§3.4`).
    private func compactExpandedChildRow(_ child: FfiAlkemioNotificationItem) -> some View {
        let isSelected = !isCompactPhone && (store.selectedNotificationId == child.id)
        let author = child.actorName ?? child.actorAvatarMonogram
        let timeStr = formatCompactTimestamp(child.createdAtMs)
        return Button {
            if child.targetRoomId != nil && child.targetMessageId != nil {
                Task { await store.openNotificationCommentDeepLink(child) }
            } else {
                handlePrimaryTap(on: child)
            }
        } label: {
            HStack(alignment: .top, spacing: 6) {
                if !child.isRead {
                    Circle()
                        .fill(ClarityTokens.Colors.accent)
                        .frame(width: 6, height: 6)
                        .padding(.top, 5)
                }
                (
                    Text(author)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundColor(ClarityTokens.Colors.textPrimary)
                    + Text(" · \(timeStr)")
                        .font(ClarityTokens.Typography.badge.font)
                        .foregroundColor(ClarityTokens.Colors.textSecondary)
                    + (child.body.isEmpty
                        ? Text("")
                        : Text(" · \(child.body)")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundColor(ClarityTokens.Colors.textSecondary))
                )
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? ClarityTokens.Colors.accent.opacity(0.08) : ClarityTokens.Colors.surfaceRaised.opacity(0.55),
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    .strokeBorder(
                        isSelected ? ClarityTokens.Colors.accent.opacity(0.5) : ClarityTokens.Colors.separator,
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous))
        }
        .buttonStyle(.plain)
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
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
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
