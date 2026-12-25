import AlkemioFFI
import SwiftUI

/// Personal Spaces Switcher (Column 2 on Desktop/iPad, root tab on iPhone).
///
/// Strictly personal & action-oriented — zero Space homepages:
/// 1. `Continue working` (`listContinueWorking(limit: 12)`) — recent posts, responses, memos,
///    whiteboards, and Collabora Office docs across Spaces.
/// 2. `Pinned` — local quick-access lens bookmarks (NEVER subscribes to Matrix rooms).
/// 3. `All my Spaces` — instant paint from `cachedSpaces()`, refreshed from `listMySpaces()`.
public struct SpacesSwitcherView: View {
    @Bindable var store: MessengerStore
    private let isCompactPhone: Bool

    @State private var searchQuery: String = ""

    public init(store: MessengerStore, isCompactPhone: Bool = false) {
        self.store = store
        self.isCompactPhone = isCompactPhone
    }

    private var filteredSpaces: [FfiSpaceSummary] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.spaces }
        return store.spaces.filter { space in
            space.displayName.lowercased().contains(q)
                || (space.parentTitle?.lowercased().contains(q) ?? false)
                || (space.tagline?.lowercased().contains(q) ?? false)
        }
    }

    private var filteredPinned: [FfiSpaceSummary] {
        filteredSpaces.filter { $0.isPinnedLocal }
    }

    private var filteredOtherSpaces: [FfiSpaceSummary] {
        filteredSpaces.filter { !$0.isPinnedLocal }
    }

    private var filteredContinueWorking: [FfiContinueWorkingItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return store.continueWorkingItems }
        return store.continueWorkingItems.filter { item in
            item.title.lowercased().contains(q)
                || (item.spaceTitle?.lowercased().contains(q) ?? false)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            switcherHeader
            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            searchField
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, 8)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            switcherBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
        .task(id: store.sessionEpoch) {
            if store.spaces.isEmpty && !store.isLoadingSpaces {
                await store.loadSpaces(refreshRemote: true)
            }
        }
    }

    private var switcherHeader: some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            Text(ClarityStrings.spacesTitle)
                .font(ClarityTokens.Typography.title.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Spacer()
            ClarityIconButton(
                icon: .actionSearch,
                size: 13.5,
                buttonSize: 26,
                helpText: ClarityStrings.spacesSearchAllPlaceholder
            ) {
                store.openSpaceSearch(defaultScope: .allAlkemio)
            }
            ClarityIconButton(
                icon: .statusRefresh,
                size: 13.5,
                buttonSize: 26,
                helpText: "Refresh"
            ) {
                Task { await store.loadSpaces(refreshRemote: true) }
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            ClarityIconView(.actionSearch, size: 13.5, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.textTertiary)
            TextField(ClarityStrings.spacesTitle, text: $searchQuery)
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
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var switcherBody: some View {
        if let err = store.spacesError, store.spaces.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.statusAlert, size: 24, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.warning)
                Text(err)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") {
                    Task { await store.loadSpaces(refreshRemote: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.isLoadingSpaces && store.spaces.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ProgressView().controlSize(.small)
                Text("Loading…")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.spaces.isEmpty && store.continueWorkingItems.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.navSpaces, size: 28, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Text(ClarityStrings.spacesEmptyList)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(ClarityStrings.spacesEmptyNeedsYou)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if !store.spacePostDrafts.isEmpty {
                        sectionHeader(
                            ClarityStrings.format(
                                ClarityStrings.spacesDraftsSection,
                                ["count": "\(store.spacePostDrafts.count)"]
                            ),
                            isFirst: true
                        )
                        ForEach(store.spacePostDrafts, id: \.id) { draft in
                            Button {
                                store.openExistingPostDraft(draft)
                            } label: {
                                HStack(spacing: 8) {
                                    ClarityIconView(PostDraftKindPresentation.icon(for: draft.kind), size: 14, lineWidth: 1.75)
                                        .foregroundStyle(ClarityTokens.Colors.accent)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(draft.title.isEmpty ? ClarityStrings.spacesDraftBadge : draft.title)
                                            .font(ClarityTokens.Typography.secondary.font.weight(.semibold))
                                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                            .lineLimit(1)
                                        Text(
                                            draft.publishState == .failed
                                                ? (draft.lastError ?? ClarityStrings.spacesDraftPublishFailed)
                                                : ClarityStrings.spacesDraftBadge
                                        )
                                        .font(ClarityTokens.Typography.badge.font)
                                        .foregroundStyle(
                                            draft.publishState == .failed
                                                ? ClarityTokens.Colors.danger
                                                : ClarityTokens.Colors.textSecondary
                                        )
                                        .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(
                                    ClarityTokens.Colors.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !filteredContinueWorking.isEmpty {
                        sectionHeader(
                            ClarityStrings.spacesContinueWorking,
                            isFirst: store.spacePostDrafts.isEmpty
                        )
                        ForEach(filteredContinueWorking, id: \.objectId) { item in
                            continueWorkingRow(item)
                        }
                    }

                    if !filteredPinned.isEmpty {
                        sectionHeader(
                            ClarityStrings.spacesPinned,
                            isFirst: store.spacePostDrafts.isEmpty && filteredContinueWorking.isEmpty
                        )
                        ForEach(filteredPinned, id: \.id) { space in
                            spaceRow(space)
                        }
                    }

                    // Per SPACES-UX-CONCEPT.md §3.5: Do NOT duplicate pinned Spaces — show
                    // `Other Spaces` when pins exist, `All my Spaces` only when there are no pins.
                    let remainingSpaces = filteredPinned.isEmpty ? filteredSpaces : filteredOtherSpaces
                    if !remainingSpaces.isEmpty {
                        sectionHeader(
                            filteredPinned.isEmpty
                                ? ClarityStrings.spacesAllMySpaces
                                : ClarityStrings.spacesOtherSpaces,
                            isFirst: store.spacePostDrafts.isEmpty && filteredContinueWorking.isEmpty && filteredPinned.isEmpty
                        )
                        ForEach(remainingSpaces, id: \.id) { space in
                            spaceRow(space)
                        }
                    }

                    if let forum = store.platformForum, forum.canRead {
                        sectionHeader(
                            ClarityStrings.spacesForumTitle,
                            isFirst: store.spacePostDrafts.isEmpty && filteredContinueWorking.isEmpty && filteredPinned.isEmpty && remainingSpaces.isEmpty
                        )
                        Button {
                            Task { await store.openPlatformForum() }
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        .fill(ClarityTokens.Colors.accent.opacity(0.12))
                                        .frame(width: 32, height: 32)
                                    ClarityIconView(.navChats, size: 15, lineWidth: 1.75)
                                        .foregroundStyle(ClarityTokens.Colors.accent)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ClarityStrings.spacesForumTitle)
                                        .font(ClarityTokens.Typography.rowTitle.font.weight(.medium))
                                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    Text("\(forum.categories.filter { !$0.archived }.count) categories")
                                        .font(ClarityTokens.Typography.caption.font)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                }
                                Spacer()
                                ClarityIconView(.actionChevronRight, size: 12, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                store.isPlatformForumActive ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, ClarityTokens.Space.s12)
            }
        }
    }

    private func sectionHeader(_ title: String, isFirst: Bool = false) -> some View {
        Text(title.uppercased())
            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
            .foregroundStyle(ClarityTokens.Colors.textTertiary)
            .padding(.horizontal, 4)
            .padding(.top, isFirst ? 0 : 8)
    }

    private func continueWorkingRow(_ item: FfiContinueWorkingItem) -> some View {
        Button {
            openContinueWorkingItem(item)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        .fill(ClarityTokens.Colors.surfaceRaised)
                        .frame(width: 32, height: 32)
                    ClarityIconView(icon(for: item.kind), size: 15, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(item.title)
                            .font(ClarityTokens.Typography.rowTitle.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(1)
                        if item.isLocalDraft {
                            Text("Draft")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ClarityTokens.Colors.warning)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(
                                    ClarityTokens.Colors.warning.opacity(0.14),
                                    in: Capsule(style: .circular)
                                )
                        }
                    }
                    if let spaceTitle = item.spaceTitle, !spaceTitle.isEmpty {
                        Text(spaceTitle)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                ClarityIconView(.actionChevronRight, size: 12, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, isCompactPhone ? 10 : 8)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func spaceRow(_ space: FfiSpaceSummary) -> some View {
        let isSelected = (store.activeSpaceLensId == space.id)
        return HStack(spacing: 10) {
            Button {
                if space.id == store.activeSpaceLensId {
                    // Per SPACES-UX-CONCEPT.md §3.2: tapping the already-active Space in the
                    // sidebar Switcher simply closes the Switcher without resetting active work!
                    store.showSpaceSwitcherSidebar = false
                } else {
                    Task { await store.selectSpaceLens(space.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    AvatarView(
                        monogram: space.avatarMonogram,
                        colorIndex: space.avatarColorIndex,
                        avatarMxc: nil,
                        size: isCompactPhone ? 40 : 34,
                        store: store
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        if let parent = space.parentTitle, !parent.isEmpty {
                            Text(parent)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                .lineLimit(1)
                        }
                        Text(space.displayName)
                            .font(ClarityTokens.Typography.rowTitle.font.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(1)
                        HStack(spacing: 6) {
                            if let stage = space.currentStageName, !stage.isEmpty {
                                Text(stage)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                    .lineLimit(1)
                            }
                            if let count = space.memberCount, count > 0 {
                                Text(
                                    count == 1
                                        ? ClarityStrings.spacesMembersOne
                                        : ClarityStrings.format(
                                            ClarityStrings.spacesMembersMany,
                                            ["count": "\(count)"]
                                        )
                                )
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                store.togglePinSpace(space.id)
            } label: {
                ClarityIconView(.actionPin, size: 13.5, lineWidth: 1.75)
                    .foregroundStyle(
                        space.isPinnedLocal
                            ? ClarityTokens.Colors.accent
                            : ClarityTokens.Colors.textTertiary
                    )
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(space.isPinnedLocal ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin)
            .accessibilityLabel(space.isPinnedLocal ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, isCompactPhone ? 10 : 8)
        .background(
            isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(
                    isSelected ? ClarityTokens.Colors.accent.opacity(0.45) : ClarityTokens.Colors.separator,
                    lineWidth: 1
                )
        )
    }

    private func icon(for kind: FfiWorkObjectKind) -> ClarityIcon {
        switch kind {
        case .post, .response: return .navSpaces
        case .memo: return .docMemo
        case .whiteboard: return .docWhiteboard
        case .officeDoc: return .docOfficeText
        case .pdf: return .docMemo
        case .space: return .navSpaces
        }
    }

    private func openContinueWorkingItem(_ item: FfiContinueWorkingItem) {
        switch item.kind {
        case .memo:
            store.openDocument(id: item.objectId, kind: .memo, title: item.title)
        case .whiteboard:
            store.openDocument(id: item.objectId, kind: .whiteboard, title: item.title)
        case .officeDoc:
            store.openDocument(id: item.objectId, kind: .officeText, title: item.title)
        case .pdf:
            store.openDocument(id: item.objectId, kind: .pdf, title: item.title)
        case .space:
            Task { await store.selectSpaceLens(item.objectId) }
        case .post, .response:
            if let spaceId = item.spaceId {
                Task { await store.selectSpaceLens(spaceId, initialPostId: item.objectId) }
            }
        }
    }
}
