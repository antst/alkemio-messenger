import AlkemioFFI
import SwiftUI

/// Root Alkemio desktop & iPadOS shell implementing `docs/UI-CONCEPT.md`:
/// - Left Navigation Rail (60px)
/// - Contextual Sidebar (Chats flat list, or Spaces Scoped Drill-Down once enabled)
/// - Unified Active Canvas (Timeline + Composer)
/// - Collapsible Right Inspector (320px, closed by default)
public struct MessengerShellView: View {
    @Bindable var store: MessengerStore

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            switch store.sessionState {
            case .restoring:
                ProgressView("Restoring session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .signedOut, .signingIn:
                SignInView(store: store)
            case .signedIn:
                workspaceLayout
            }
        }
        .sheet(isPresented: $store.showQuickSwitcher) {
            QuickSwitcherView(store: store)
        }
        .sheet(isPresented: $store.showNewChatSheet) {
            NewChatSheet(store: store)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheetView(store: store)
        }
        .sheet(isPresented: $store.showActorProfileSheet) {
            ActorProfileSheet(store: store)
        }
        .sheet(item: $store.lightboxMedia) { media in
            MediaLightboxView(media: media, store: store) {
                store.lightboxMedia = nil
            }
        }
        .task(id: store.sessionState) {
            if store.sessionState == .signedIn && store.myProfile == nil {
                await store.loadMyProfile(silent: true)
            }
        }
    }

    private var workspaceLayout: some View {
        VStack(spacing: 0) {
            if let banner = store.errorBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(banner)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        store.errorBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.bold())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.14))
                Divider()
            }

            HStack(spacing: 0) {
                NavigationRailView(store: store)
                Divider()

                sidebarForCurrentSection
                Divider()

                TimelineView(store: store)
                    .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)

                if store.inspectorMode != .none {
                    Divider()
                    InspectorView(store: store)
                }
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            store.handleInAppURL(url) ? .handled : .systemAction
        })
    }

    @ViewBuilder
    private var sidebarForCurrentSection: some View {
        switch store.selectedNavSection {
        case .chats:
            ChatListView(store: store)
        case .spaces:
            HierarchySidebarView(store: store)
        case .activity:
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "bell")
                    .font(.title)
                    .foregroundStyle(.tertiary)
                Text("Activity feed")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(width: 296)
        case .calendar:
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "calendar")
                    .font(.title)
                    .foregroundStyle(.tertiary)
                Text("Calendar")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(width: 296)
        }
    }
}
