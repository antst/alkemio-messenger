import AlkemioFFI
import SwiftUI

/// Filter tabs for the Alkemio In-App Notifications Feed (`WP-UI4`).
public enum AlkemioFeedFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return ClarityStrings.feedTabAll
        case .unread: return ClarityStrings.feedTabUnread
        }
    }
}

/// Alkemio In-App Notifications Feed (`WP-UI4` Slice 4).
///
/// Displays non-chat Alkemio updates (Spaces, Challenges, Posts) already deduplicated against
/// synced Matrix rooms in Rust. Clicking an item marks it read and opens `browserUrl` in the
/// user's default browser.
public struct AlkemioNotificationsFeedView: View {
    @Bindable var store: MessengerStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var filter: AlkemioFeedFilter = .all
    private let showCloseButton: Bool
    private let titleOverride: String?

    public init(
        store: MessengerStore,
        initialFilter: AlkemioFeedFilter = .all,
        showCloseButton: Bool = true,
        titleOverride: String? = nil
    ) {
        self.store = store
        self._filter = State(initialValue: initialFilter)
        self.showCloseButton = showCloseButton
        self.titleOverride = titleOverride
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
        }
    }

    private var displayedItems: [FfiAlkemioNotificationItem] {
        Self.filteredItems(store.alkemioNotifications, filter: filter)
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
        .frame(maxWidth: {
            #if os(iOS)
            horizontalSizeClass == .compact ? .infinity : 380
            #else
            380
            #endif
        }(), maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
        .task(id: store.sessionEpoch) {
            if store.alkemioNotifications.isEmpty && !store.isLoadingAlkemioNotifications {
                await store.loadAlkemioNotifications(reset: true)
            }
        }
    }

    private var feedHeader: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            Text(titleOverride ?? ClarityStrings.feedTitle)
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
            if showCloseButton {
                ClarityIconButton(
                    icon: .actionClose,
                    size: 15,
                    buttonSize: 28,
                    helpText: "Close"
                ) {
                    store.showAlkemioNotificationsFeed = false
                    dismiss()
                }
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(AlkemioFeedFilter.allCases) { tab in
                let isSelected = (filter == tab)
                Button {
                    filter = tab
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.title)
                            .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                        if tab == .unread && store.alkemioNotificationsUnreadCount > 0 {
                            ClarityCountBadge(count: Int(store.alkemioNotificationsUnreadCount), isMuted: false)
                        }
                    }
                    .foregroundStyle(isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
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
            }
            Spacer()
            ClarityIconButton(
                icon: .statusRefresh,
                size: 13.5,
                buttonSize: 26,
                helpText: "Refresh"
            ) {
                Task { await store.loadAlkemioNotifications(reset: true) }
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(displayedItems, id: \.id) { item in
                        notificationRow(item)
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

    private func notificationRow(_ item: FfiAlkemioNotificationItem) -> some View {
        Button {
            #if os(macOS)
            let forceBrowser = NSEvent.modifierFlags.contains(.command)
            #else
            let forceBrowser = false
            #endif
            Task { await store.markAlkemioNotificationRead(id: item.id) }
            store.handleNotificationDocumentTap(
                item,
                openInBrowser: { url in openURL(url) },
                forceBrowser: forceBrowser
            )
        } label: {
            HStack(alignment: .top, spacing: 10) {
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
                    }

                    if !item.body.isEmpty {
                        Text(item.body)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let target = item.documentTarget {
                        HStack(spacing: 4) {
                            ClarityIconView(
                                target.kind == .memo ? .docMemo : .docWhiteboard,
                                size: 11.5,
                                lineWidth: 1.75
                            )
                            Text(
                                target.kind == .memo
                                    ? "\(ClarityStrings.docOpen) \(ClarityStrings.docKindMemo)"
                                    : "\(ClarityStrings.docOpen) \(ClarityStrings.docKindWhiteboard)"
                            )
                            .font(ClarityTokens.Typography.badge.font.weight(.medium))
                        }
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .padding(.top, 2)
                    } else if item.browserUrl != nil {
                        HStack(spacing: 4) {
                            ClarityIconView(.messageExternalLink, size: 11, lineWidth: 1.75)
                            Text(ClarityStrings.feedOpenInBrowser)
                                .font(ClarityTokens.Typography.badge.font)
                        }
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .padding(.top, 2)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                item.isRead
                    ? ClarityTokens.Colors.surfaceRaised.opacity(0.6)
                    : ClarityTokens.Colors.surfaceSelected.opacity(0.45),
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(
                        item.isRead ? ClarityTokens.Colors.separator : ClarityTokens.Colors.accent.opacity(0.28),
                        lineWidth: 1
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let target = item.documentTarget, target.kind == .memo {
                Button {
                    Task { await store.markAlkemioNotificationRead(id: item.id) }
                    store.handleNotificationDocumentTap(
                        item,
                        openInBrowser: { url in openURL(url) },
                        forceBrowser: false
                    )
                } label: {
                    Label("\(ClarityStrings.docOpen) \(ClarityStrings.docKindMemo)", systemImage: "doc.text")
                }
            }
            if let raw = item.documentTarget?.url ?? item.browserUrl,
               let url = URL(string: raw),
               let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
            {
                Button {
                    Task { await store.markAlkemioNotificationRead(id: item.id) }
                    openURL(url)
                } label: {
                    Label(ClarityStrings.docOpenInBrowser, systemImage: "safari")
                }
                Button {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    #else
                    UIPasteboard.general.string = url.absoluteString
                    #endif
                } label: {
                    Label(ClarityStrings.docCopyLink, systemImage: "link")
                }
            }
        }
    }
}
