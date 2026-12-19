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
        store.badgeSummary.unreadMessages > 0
            ? store.badgeSummary.unreadMessages
            : store.totalUnmutedUnreadCount
    }

    public var body: some View {
        VStack(spacing: 10) {
            AlkemioAppMarkView(size: 32, cornerRadius: 9)
                .padding(.bottom, 6)
                .help(ClarityStrings.appName)

            ForEach(store.featureFlags.visibleSections) { section in
                railSectionButton(
                    section: section,
                    isSelected: store.selectedNavSection == section,
                    badgeCount: section == .chats ? railUnreadCount : 0
                ) {
                    store.selectedNavSection = section
                    if section == .spaces {
                        store.loadHierarchyScope(scopeId: nil)
                    }
                }
            }

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(width: 24, height: 1)
                .padding(.vertical, 4)

            // Quick Switcher (⌘K)
            railUtilityButton(
                icon: .actionSearch,
                help: "\(ClarityStrings.chatlistSearchPlaceholder) (⌘K)"
            ) {
                store.showQuickSwitcher = true
            }

            // New Chat / Group (⌘N)
            railUtilityButton(
                icon: .actionNewChat,
                help: "\(ClarityStrings.chatlistNewChat) (⌘N)"
            ) {
                store.showNewChatSheet = true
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
                        monogram: String((me.displayName ?? "?").prefix(2)).uppercased(),
                        colorIndex: 0,
                        avatarMxc: me.avatarMxcUri,
                        size: 30,
                        store: store
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                } else {
                    ClarityIconView(.navSettings, size: 17, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 36, height: 36)
                }
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.navSettings)
            .accessibilityLabel(ClarityStrings.navSettings)
        }
        .padding(.vertical, 14)
        .frame(width: 56)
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
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                ClarityIconView(clarityIcon(for: section), size: 19, lineWidth: isSelected ? 2.0 : 1.75)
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
        }
        .buttonStyle(.plain)
        .help(section.title)
        .accessibilityLabel(section.title)
    }

    private func railUtilityButton(
        icon: ClarityIcon,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ClarityIconView(icon, size: 17, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .frame(width: 38, height: 34)
                .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }
}
