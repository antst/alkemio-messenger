import AlkemioFFI
import SwiftUI

/// Calm 56px Left Navigation Rail per `docs/UI-CONCEPT.md`.
///
/// Renders only MVP-active sections (`Chats`) + quick actions (Search/Quick Switcher, New Chat,
/// Settings) while structurally ready to light up `Spaces`, `Activity`, and `Calendar` without
/// layout changes.
public struct NavigationRailView: View {
    @Bindable var store: MessengerStore

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 10) {
            AlkemioAppMarkView(size: 30, cornerRadius: 8)
                .padding(.bottom, 4)
                .help("Alkemio")

            ForEach(store.featureFlags.visibleSections) { section in
                railButton(
                    title: section.title,
                    systemImage: section.systemImage,
                    isSelected: store.selectedNavSection == section,
                    badgeCount: section == .chats ? totalUnreadCount : 0
                ) {
                    store.selectedNavSection = section
                    if section == .spaces {
                        store.loadHierarchyScope(scopeId: nil)
                    }
                }
            }

            Divider()
                .padding(.horizontal, 10)
                .padding(.vertical, 4)

            // Quick Switcher (Cmd+K)
            railIconButton(
                help: "Quick Switcher (⌘K)",
                systemImage: "magnifyingglass"
            ) {
                store.showQuickSwitcher = true
            }

            // New Chat / Group (Cmd+N)
            railIconButton(
                help: "New Chat or Group (⌘N)",
                systemImage: "square.and.pencil"
            ) {
                store.showNewChatSheet = true
            }

            Spacer()

            // Live Sliding Sync connection indicator
            syncStatusIndicator
                .padding(.bottom, 4)

            // Settings & Account
            railIconButton(
                help: "Settings & Account",
                systemImage: "gearshape"
            ) {
                store.showSettingsSheet = true
            }
        }
        .padding(.vertical, 14)
        .frame(width: 60)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    private var totalUnreadCount: UInt32 {
        store.rooms
            .filter { !$0.isMuted }
            .reduce(0) { $0 + $1.unreadCount }
    }

    private var syncStatusIndicator: some View {
        let (color, label): (Color, String) = {
            switch store.syncStatus {
            case .syncing: return (.green, "Connected (Sliding Sync)")
            case .connecting: return (.yellow, "Connecting…")
            case .backoff: return (.orange, "Reconnecting…")
            case .idle: return (.secondary, "Idle")
            case .disconnected: return (.red, "Disconnected")
            }
        }()

        return Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .help(label)
    }

    private func railButton(
        title: String,
        systemImage: String,
        isSelected: Bool,
        badgeCount: UInt32,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: systemImage)
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 36, height: 32)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                    if badgeCount > 0 {
                        Text(badgeCount > 99 ? "99+" : "\(badgeCount)")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.accentColor, in: Capsule())
                            .offset(x: 4, y: -2)
                    }
                }
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func railIconButton(
        help: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
