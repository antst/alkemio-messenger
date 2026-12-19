import AlkemioFFI
import SwiftUI

/// Scoped Drill-Down Spaces & Forums sidebar per `docs/UI-CONCEPT.md` §3.
///
/// Backed by `AlkemioClient.loadHierarchyScope(scopeUuid:)` from Day 1 so multi-level
/// `Space -> Subspace -> Forum -> Category -> Discussion` trees never degrade into deep
/// indented sidebar clutter. Activated automatically once `FeatureFlags.enableSpacesHierarchy` is on.
public struct HierarchySidebarView: View {
    @Bindable var store: MessengerStore

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            breadcrumbHeader
            Divider()

            if let scope = store.hierarchyScope {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !scope.directRooms.isEmpty {
                            sectionHeader("CHATS")
                            ForEach(scope.directRooms, id: \.id) { room in
                                Button {
                                    store.selectRoom(room.id)
                                } label: {
                                    HStack(spacing: 8) {
                                        Text("#")
                                            .fontWeight(.semibold)
                                            .foregroundStyle(.secondary)
                                        Text(room.title)
                                            .lineLimit(1)
                                        Spacer()
                                        if room.unreadCount > 0 {
                                            Text("\(room.unreadCount)")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor, in: Capsule())
                                                .foregroundStyle(.white)
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        store.selectedRoomId == room.id
                                            ? Color.accentColor.opacity(0.16)
                                            : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 7)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if !scope.childForums.isEmpty {
                            sectionHeader("FORUMS")
                            ForEach(scope.childForums, id: \.id) { forum in
                                drillRow(node: forum, icon: "text.bubble")
                            }
                        }

                        if !scope.childSubspaces.isEmpty {
                            sectionHeader(scope.current == nil ? "SPACES" : "SUBSPACES")
                            ForEach(scope.childSubspaces, id: \.id) { subspace in
                                drillRow(node: subspace, icon: "folder")
                            }
                        }
                    }
                    .padding(12)
                }
            } else {
                Spacer()
                Text("No spaces synced yet")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .frame(minWidth: 260, idealWidth: 296, maxWidth: 340)
        .onAppear {
            store.loadHierarchyScope(scopeId: store.hierarchyScope?.current?.id)
        }
    }

    private var breadcrumbHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let scope = store.hierarchyScope, !scope.breadcrumb.isEmpty {
                Button {
                    let parentId = scope.breadcrumb.dropLast().last?.entityId
                    store.loadHierarchyScope(scopeId: parentId)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                        Text(scope.breadcrumb.dropLast().last?.title ?? "All Spaces")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)

                Text(scope.current?.title ?? "Spaces")
                    .font(.headline)
                    .lineLimit(1)
            } else {
                Text("Spaces")
                    .font(.headline)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
    }

    private func drillRow(node: FfiHierarchyNode, icon: String) -> some View {
        Button {
            store.loadHierarchyScope(scopeId: node.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Text(node.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer()
                if node.unreadCount > 0 {
                    Text("\(node.unreadCount)")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
