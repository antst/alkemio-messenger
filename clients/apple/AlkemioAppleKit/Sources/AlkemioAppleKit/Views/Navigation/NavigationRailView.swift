import AlkemioFFI
import SwiftUI

/// Crisp 56 pt Left Navigation Rail per Alkemio Clarity Slice 3.
///
/// Uses generated Clarity tokens & Lucide vector icons, unified `BadgeSummary` count pill matching
/// the Dock badge 1:1, subtle connection status dot, and user avatar at bottom.
public struct NavigationRailView: View {
    @Bindable var store: MessengerStore

    public init(store: MessengerStore) {
        self.store = store
    }

    private var railUnreadCount: UInt32 {
        store.effectiveBadgeCount
    }

    public var body: some View {
        VStack(spacing: 10) {
            AlkemioAppMarkView(size: 32, cornerRadius: 9)
                .padding(.bottom, 6)
                .help(ClarityStrings.appName)

            ForEach(store.featureFlags.visibleSections.filter { $0 != .spaces && $0 != .activity }) { section in
                railSectionButton(
                    section: section,
                    isSelected: !store.isActivitySectionActive && !store.isSpacesSectionActive && store.selectedNavSection == section,
                    badgeCount: section == .chats ? railUnreadCount : 0
                ) {
                    store.selectNavSection(section)
                }
            }

            // Alkemio Spaces section trigger (`WP-M7-1e`, §3.2):
            // - From Chats/Activity: restores last Space lens (or Switcher on cold launch)
            // - While in Spaces with an active lens: toggles sidebar-only Switcher keeping active work open
            railIconButton(
                icon: .navSpaces,
                title: ClarityStrings.navSpaces,
                isSelected: store.isSpacesSectionActive && (store.activeSpaceLensId == nil || store.showSpaceSwitcherSidebar),
                badgeCount: 0
            ) {
                store.handleSpacesRailTap()
            }

            // Alkemio Activity section trigger (`WP-M7-1e`, §3.4):
            // Badge counts each `Needs you` item once (even inside collapsed groups).
            railIconButton(
                icon: .navActivity,
                title: ClarityStrings.navActivity,
                isSelected: store.isActivitySectionActive,
                badgeCount: store.activityNeedsYouBadgeCount
            ) {
                store.selectNavSection(.activity)
            }

            // Pinned Space lens chips (strictly local bookmarks — zero badges, zero background sync)
            if !store.pinnedSpaces.isEmpty {
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(width: 24, height: 1)
                    .padding(.vertical, 2)

                ForEach(store.pinnedSpaces.prefix(6), id: \.id) { space in
                    let isSelected = store.isSpacesSectionActive && store.activeSpaceLensId == space.id
                    Button {
                        Task { await store.selectSpaceLens(space.id) }
                    } label: {
                        AvatarView(
                            monogram: space.avatarMonogram,
                            colorIndex: space.avatarColorIndex,
                            avatarMxc: nil,
                            size: 30,
                            store: store
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator,
                                    lineWidth: isSelected ? 2 : 1
                                )
                        )
                        .frame(width: 38, height: 36)
                        .background(
                            isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help(space.displayName)
                    .accessibilityLabel(space.displayName)
                }
            }

            Spacer()

            // Live connection status dot
            syncStatusIndicator
                .padding(.bottom, 4)

            // Current user avatar / Settings trigger
            Button {
                store.showSettingsSheet = true
            } label: {
                if let me = store.myProfile {
                    AvatarView(
                        monogram: me.avatarMonogram,
                        colorIndex: me.avatarColorIndex,
                        avatarMxc: me.avatarMxcUri,
                        size: 32,
                        store: store
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                    .contentShape(Circle())
                } else {
                    ClarityIconView(.navSettings, size: 18, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 38, height: 38)
                        .contentShape(Circle())
                }
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.a11yOpenSettings)
            .accessibilityLabel(ClarityStrings.a11yOpenSettings)
        }
        .padding(.vertical, 14)
        .frame(width: ClarityTokens.Layout.railWidth)
        .frame(maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceRail)
    }

    private func clarityIcon(for section: NavSection) -> ClarityIcon {
        switch section {
        case .chats: return .navChats
        case .spaces: return .navSpaces
        case .activity: return .navActivity
        case .calendar: return .navCalendar
        }
    }

    private var syncStatusIndicator: some View {
        let (color, label): (Color, String) = {
            switch store.syncStatus {
            case .syncing: return (ClarityTokens.Colors.success, ClarityStrings.settingsConnectionConnected)
            case .connecting, .idle: return (ClarityTokens.Colors.warning, ClarityStrings.settingsConnectionConnecting)
            case .backoff: return (ClarityTokens.Colors.warning, ClarityStrings.settingsConnectionReconnecting)
            case .disconnected: return (ClarityTokens.Colors.danger, ClarityStrings.settingsConnectionOffline)
            }
        }()

        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .help(label)
            .accessibilityLabel(label)
    }

    private func railSectionButton(
        section: NavSection,
        isSelected: Bool,
        badgeCount: UInt32,
        action: @escaping () -> Void
    ) -> some View {
        railIconButton(
            icon: clarityIcon(for: section),
            title: section.title,
            isSelected: isSelected,
            badgeCount: badgeCount,
            action: action
        )
    }

    private func railIconButton(
        icon: ClarityIcon,
        title: String,
        isSelected: Bool,
        badgeCount: UInt32,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                ClarityIconView(icon, size: 19, lineWidth: isSelected ? 2.0 : 1.75)
                    .foregroundStyle(isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                    .frame(width: 38, height: 36)
                    .background(
                        isSelected ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    )

                if badgeCount > 0 {
                    ClarityCountBadge(count: Int(badgeCount), isMuted: false)
                        .offset(x: 4, y: -3)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
