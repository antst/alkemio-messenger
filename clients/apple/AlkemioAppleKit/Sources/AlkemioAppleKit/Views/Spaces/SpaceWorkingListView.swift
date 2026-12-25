import AlkemioFFI
import SwiftUI

/// Scoped Space Working List (Column 2 when a Space Lens is active).
///
/// Features:
/// - Space header: `Title ⌄` opening the single `SpaceOutlineSheet` + `All Spaces` clear button.
/// - Optional Return strip (`Return to {title}`) when navigated from Activity or a doc.
/// - Scope chips: `All | Needs you | Posts | Docs | Updates`.
/// - Stage picker (skipping `isHidden` stages).
/// - Typed Post / Callout / Poll / Event / Link / Gallery / Document / Curated cards.
/// - Updates stream (on-demand `RoomInterest` `.updates` room) when `Updates` scope is active.
public struct SpaceWorkingListView: View {
    @Bindable var store: MessengerStore
    @Environment(\.colorScheme) private var colorScheme
    private let isCompactPhone: Bool
    private let onSelectPost: ((FfiPostItem) -> Void)?
    @State private var showAllNeedsYou: Bool = false

    public init(
        store: MessengerStore,
        isCompactPhone: Bool = false,
        onSelectPost: ((FfiPostItem) -> Void)? = nil
    ) {
        self.store = store
        self.isCompactPhone = isCompactPhone
        self.onSelectPost = onSelectPost
    }

    private var filteredPosts: [FfiPostItem] {
        let posts = store.activeSpacePosts
        switch store.activeSpaceScope {
        case .all, .updates:
            return posts
        case .posts:
            return posts.filter { $0.contentKind != .document }
        case .docs:
            return posts.filter { $0.document != nil || $0.contentKind == .document }
        }
    }

    private static func postNeedsYou(_ post: FfiPostItem) -> Bool {
        let hasOpenUnvotedPoll = (post.poll?.status == .open && (post.poll?.myVotes.isEmpty ?? false))
        return postNeedsUserAttention(hasOpenUnvotedPoll: hasOpenUnvotedPoll, canVote: post.can.vote)
    }

    private var needsYouPosts: [FfiPostItem] {
        guard store.activeSpaceScope == .all else { return [] }
        return filteredPosts.filter(Self.postNeedsYou)
    }

    private var stagePosts: [FfiPostItem] {
        let nyIds = Set(needsYouPosts.map(\.id))
        return filteredPosts.filter { !nyIds.contains($0.id) }
    }

    public var body: some View {
        VStack(spacing: 0) {
            if !isCompactPhone, store.reviewModePostId != nil {
                reviewModeSidebarQueue
            } else {
                spaceHeader
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

                if let ret = store.spaceReturnTarget {
                    returnStrip(ret)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                }

                scopeChipsBar
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

                workingBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
        .sheet(isPresented: $store.showSpaceOutlineSheet) {
            SpaceOutlineSheet(store: store)
        }
        .sheet(isPresented: $store.showSpaceWelcomeSheet, onDismiss: {
            if let id = store.activeSpaceLensId {
                store.dismissSpaceWelcome(spaceId: id)
            }
        }) {
            SpaceWelcomeSheet(store: store)
        }
    }

    /// Unified Qt-pattern Sidebar-Swap Review Mode queue (`SPACES-UX-CONCEPT.md §3.2`).
    private var reviewModeSidebarQueue: some View {
        let calloutTitle = store.selectedSpacePost?.title ?? ClarityStrings.spacesReviewMode
        let total = max(store.reviewResponses.count, Int(store.selectedSpacePost?.responseCount ?? 0))
        let currentIdx = (store.selectedReviewResponseId.flatMap { id in
            store.reviewResponses.firstIndex(where: { $0.id == id })
        } ?? 0) + (store.reviewResponses.isEmpty ? 0 : 1)

        return VStack(spacing: 0) {
            HStack(spacing: 4) {
                let headerPrefix = ClarityStrings.format(
                    ClarityStrings.spacesReviewHeader,
                    ["title": calloutTitle, "current": "", "total": ""]
                )
                .replacingOccurrences(of: " ·  / ", with: "")
                .trimmingCharacters(in: .whitespaces)
                Text(headerPrefix)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                Text("· \(currentIdx) / \(max(total, currentIdx))")
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.accentText)
                    .fixedSize()

                Spacer(minLength: 4)

                ClarityIconButton(
                    icon: .actionClose,
                    size: 13.5,
                    buttonSize: 26,
                    helpText: ClarityStrings.inspectorClose
                ) {
                    store.exitReviewMode()
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(store.reviewResponses, id: \.id) { response in
                        let isSelected = (store.selectedReviewResponseId == response.id)
                        Button {
                            store.selectReviewResponse(response.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(response.title)
                                    .font(ClarityTokens.Typography.secondary.font.weight(isSelected ? .semibold : .medium))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let author = response.author {
                                    Text(author.displayName)
                                        .font(ClarityTokens.Typography.caption.font)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(
                                isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? ClarityTokens.Colors.accent.opacity(0.45) : ClarityTokens.Colors.separator,
                                        lineWidth: 1
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    if store.reviewResponsesHasMore {
                        Button {
                            Task { await store.loadMoreReviewResponses() }
                        } label: {
                            Text(ClarityStrings.feedLoadMore)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accentText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isLoadingMoreReviewResponses)
                    }
                }
                .padding(ClarityTokens.Space.s12)
            }
        }
    }

    private var spaceHeader: some View {
        HStack(spacing: 6) {
            Button {
                // Per SPACES-UX-CONCEPT.md §3.2: Space header `‹` chevron is a true exit from the
                // active Space Lens on Desktop, iPad, and Phone alike (while re-tapping the Spaces
                // rail icon remains the sidebar-only Switcher peek overlay).
                Task { await store.selectSpaceLens(nil) }
            } label: {
                ClarityIconView(.actionChevronLeft, size: 15, lineWidth: 2.0)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.spacesClearLens)
            .accessibilityLabel(ClarityStrings.spacesClearLens)

            Button {
                Task { await store.openSpaceOutline() }
            } label: {
                HStack(spacing: 5) {
                    Text(store.activeSpaceSummary?.displayName ?? ClarityStrings.spacesTitle)
                        .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    ClarityIconView(.actionChevronDown, size: 12, lineWidth: 2.0)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.spacesOutline)

            Spacer(minLength: 4)

            ClarityIconButton(
                icon: .actionSearch,
                size: 13.5,
                buttonSize: 26,
                helpText: ClarityStrings.spacesSearchAllPlaceholder
            ) {
                store.openSpaceSearch(defaultScope: .currentSpace)
            }

            if let detail = store.activeSpaceDetail, (detail.can.createPost || detail.can.createDocument) {
                ClarityIconMenu(
                    icon: .actionPlus,
                    size: 14,
                    lineWidth: 1.9,
                    buttonSize: 26,
                    helpText: ClarityStrings.spacesQuickCreate,
                    foreground: ClarityTokens.Colors.accent
                ) {
                    if detail.can.createPost {
                        Button(ClarityStrings.spacesNewPost) {
                            store.beginNewPostDraft(
                                spaceId: detail.summary.id,
                                parentId: detail.summary.id,
                                parentIsPost: false,
                                stageId: store.activeSpaceStageId,
                                kind: .text
                            )
                        }
                        Button(ClarityStrings.spacesCreateWhiteboard) {
                            store.beginNewPostDraft(
                                spaceId: detail.summary.id,
                                parentId: detail.summary.id,
                                parentIsPost: false,
                                stageId: store.activeSpaceStageId,
                                kind: .whiteboard
                            )
                        }
                        Button(ClarityStrings.spacesCreateMemo) {
                            store.beginNewPostDraft(
                                spaceId: detail.summary.id,
                                parentId: detail.summary.id,
                                parentIsPost: false,
                                stageId: store.activeSpaceStageId,
                                kind: .memo
                            )
                        }
                    }
                    if detail.can.createDocument {
                        if detail.can.createPost { Divider() }
                        Button(ClarityStrings.spacesCreateOfficeDoc) {
                            store.showStandaloneDocSheet = true
                        }
                    }
                }
            }

            if let space = store.activeSpaceSummary {
                ClarityIconButton(
                    icon: .actionPin,
                    size: 13.5,
                    buttonSize: 26,
                    helpText: space.isPinnedLocal ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin
                ) {
                    store.togglePinSpace(space.id)
                }
                .foregroundStyle(
                    space.isPinnedLocal
                        ? ClarityTokens.Colors.accent
                        : ClarityTokens.Colors.textSecondary
                )
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s12)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    private func returnStrip(_ target: SpaceReturnTarget) -> some View {
        Button {
            store.triggerSpaceReturnStrip()
        } label: {
            HStack(spacing: 6) {
                ClarityIconView(.actionChevronLeft, size: 12, lineWidth: 2.0)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                Text(
                    ClarityStrings.spacesReturnTo
                        .replacingOccurrences(of: "{title}", with: target.title)
                )
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.accent)
                .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
            .padding(.vertical, 6)
            .background(ClarityTokens.Colors.accent.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var scopeChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(SpaceWorkingScope.allCases) { scope in
                    let isSelected = (store.activeSpaceScope == scope)
                    Button {
                        Task { await store.setSpaceScope(scope) }
                    } label: {
                        Text(scopeTitle(scope))
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(
                                isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                            )
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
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
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
            .padding(.vertical, 8)
        }
        .clipped()
    }

    private var stagePickerBar: some View {
        let selectedStage = store.visibleActiveSpaceStages.first(where: { $0.id == store.activeSpaceStageId })
        return HStack(spacing: 6) {
            Menu {
                Button(ClarityStrings.spacesAllStages) {
                    Task { await store.setSpaceStage(nil) }
                }
                Divider()
                ForEach(store.visibleActiveSpaceStages, id: \.id) { stage in
                    Button {
                        Task { await store.setSpaceStage(stage.id) }
                    } label: {
                        Text(stage.isCurrent ? "\(stage.name) (\(ClarityStrings.spacesCurrentStage))" : stage.name)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if selectedStage?.isCurrent == true {
                        Circle()
                            .fill(ClarityTokens.Colors.accent)
                            .frame(width: 6, height: 6)
                    }
                    Text(selectedStage?.name ?? ClarityStrings.spacesAllStages)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    ClarityIconView(.actionChevronDown, size: 11, lineWidth: 1.8)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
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
        }
        .padding(.horizontal, ClarityTokens.Space.s12)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var workingBody: some View {
        if store.activeSpaceScope == .updates {
            updatesStreamList
        } else if store.isLoadingSpacePosts && store.activeSpacePosts.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ProgressView().controlSize(.small)
                Text("Loading…")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredPosts.isEmpty {
            VStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(.navSpaces, size: 24, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Text(ClarityStrings.spacesEmptyList)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(ClarityStrings.spacesEmptyNeedsYou)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let needsYou = needsYouPosts
            let remaining = stagePosts
            let visibleNeedsYou = showAllNeedsYou ? needsYou : Array(needsYou.prefix(3))
            let hiddenNeedsYouCount = max(0, needsYou.count - visibleNeedsYou.count)
            let isAllStages = (store.activeSpaceStageId == nil)
            let localDrafts = store.draftsForActiveSpace()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if !localDrafts.isEmpty {
                        Text(
                            ClarityStrings.format(
                                ClarityStrings.spacesDraftsSection,
                                ["count": "\(localDrafts.count)"]
                            ).uppercased()
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)

                        ForEach(localDrafts, id: \.id) { draft in
                            localDraftRow(draft)
                        }

                        Rectangle()
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 1)
                            .padding(.vertical, 4)
                    }

                    // Deduplicated `Needs you (n)` band (up to 3 rows + `+N more`, omitted when 0, `§3`)
                    if !needsYou.isEmpty {
                        Text(
                            ClarityStrings.format(
                                ClarityStrings.spacesNeedsYouBand,
                                ["count": "\(needsYou.count)"]
                            ).uppercased()
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .padding(.horizontal, 4)
                        .padding(.top, 2)

                        ForEach(visibleNeedsYou, id: \.id) { post in
                            postCard(post, showStageBadge: isAllStages)
                        }

                        if hiddenNeedsYouCount > 0 {
                            Button {
                                withAnimation(ClarityTokens.Motion.fast) {
                                    showAllNeedsYou = true
                                }
                            } label: {
                                Text(
                                    ClarityStrings.format(
                                        ClarityStrings.spacesNeedsYouMore,
                                        ["count": "\(hiddenNeedsYouCount)"]
                                    )
                                )
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accentText)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }

                        Rectangle()
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 1)
                            .padding(.vertical, 4)
                    }

                    // `This stage` header with integrated stage selector (`§3`)
                    if !store.visibleActiveSpaceStages.isEmpty {
                        thisStageHeaderBar
                    }

                    if isAllStages && !store.visibleActiveSpaceStages.isEmpty {
                        let groupedByStage = Dictionary(grouping: remaining) { $0.stageName ?? "" }
                        ForEach(store.visibleActiveSpaceStages, id: \.id) { stage in
                            if let items = groupedByStage[stage.name], !items.isEmpty {
                                Text(stage.name.uppercased())
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    .padding(.horizontal, 4)
                                    .padding(.top, 4)
                                ForEach(items, id: \.id) { post in
                                    postCard(post, showStageBadge: false)
                                }
                            }
                        }
                        let knownStageNames = Set(store.visibleActiveSpaceStages.map(\.name))
                        let unstaged = remaining.filter { post in
                            guard let name = post.stageName, !name.isEmpty else { return true }
                            return !knownStageNames.contains(name)
                        }
                        ForEach(unstaged, id: \.id) { post in
                            postCard(post, showStageBadge: false)
                        }
                    } else {
                        ForEach(remaining, id: \.id) { post in
                            postCard(post, showStageBadge: false)
                        }
                    }

                    if store.activeSpacePostsHasMore {
                        Button {
                            Task { await store.loadMoreSpacePosts() }
                        } label: {
                            HStack(spacing: 6) {
                                if store.isLoadingMoreSpacePosts {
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
                        .disabled(store.isLoadingMoreSpacePosts)
                    }
                }
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, ClarityTokens.Space.s8)
            }
        }
    }

    /// Stage selector integrated as the `THIS STAGE` section header (`SPACES-UX-CONCEPT.md §3`).
    private var thisStageHeaderBar: some View {
        let selectedStage = store.visibleActiveSpaceStages.first(where: { $0.id == store.activeSpaceStageId })
        return Menu {
            Button(ClarityStrings.spacesAllStages) {
                Task { await store.setSpaceStage(nil) }
            }
            Divider()
            ForEach(store.visibleActiveSpaceStages, id: \.id) { stage in
                Button {
                    Task { await store.setSpaceStage(stage.id) }
                } label: {
                    Text(stage.isCurrent ? "\(stage.name) (\(ClarityStrings.spacesCurrentStage))" : stage.name)
                }
            }
        } label: {
            HStack(spacing: 5) {
                if let selectedStage {
                    Text(ClarityStrings.spacesThisStage.uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Text("·")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Text(selectedStage.name)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                } else {
                    Text(ClarityStrings.spacesAllStages.uppercased())
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                ClarityIconView(.actionChevronDown, size: 10, lineWidth: 1.8)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func localDraftRow(_ draft: FfiSpacePostDraft) -> some View {
        let isPublishing = (draft.publishState == .publishing)
        let isFailed = (draft.publishState == .failed)
        return VStack(alignment: .leading, spacing: 6) {
            Button {
                store.openExistingPostDraft(draft)
            } label: {
                HStack(spacing: 6) {
                    ClarityIconView(PostDraftKindPresentation.icon(for: draft.kind), size: 12.5, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    Text(draft.title.isEmpty ? ClarityStrings.spacesDraftBadge : draft.title)
                        .font(ClarityTokens.Typography.secondary.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Text(isPublishing ? ClarityStrings.spacesDraftPublishing : ClarityStrings.spacesDraftBadge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(
                            isFailed
                                ? ClarityTokens.Colors.danger
                                : (colorScheme == .dark ? ClarityTokens.Colors.warning : Color(red: 0.54, green: 0.31, blue: 0.0))
                        )
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (isFailed ? ClarityTokens.Colors.danger : ClarityTokens.Colors.warning).opacity(colorScheme == .dark ? 0.16 : 0.14),
                            in: Capsule(style: .circular)
                        )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isFailed, let err = draft.lastError, !err.isEmpty {
                Text(err)
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(ClarityTokens.Colors.danger)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await store.publishPostDraft(draftId: draft.id) }
                } label: {
                    Text(isFailed ? ClarityStrings.spacesDraftRetryPublish : ClarityStrings.spacesDraftPublish)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(ClarityTokens.Colors.accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isPublishing)

                Button {
                    store.discardPostDraft(draftId: draft.id)
                } label: {
                    Text(ClarityStrings.spacesDraftDiscard)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .buttonStyle(.plain)
                .disabled(isPublishing)
                Spacer()
            }
        }
        .padding(10)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(isFailed ? ClarityTokens.Colors.danger.opacity(0.45) : ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var updatesStreamList: some View {
        if let discussion = store.spaceDiscussion, discussion.roomKind == .updates {
            VStack(spacing: 0) {
                if let spaceId = store.activeSpaceLensId {
                    let isWatched = store.isSpaceRoomWatchedCached(discussion.roomId)
                    let isInFlight = store.watchingRoomIdsInFlight.contains(discussion.roomId)
                    HStack {
                        Text(ClarityStrings.spacesScopeUpdates)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        Spacer()
                        Button {
                            Task {
                                await store.toggleWatchSpaceRoom(
                                    roomId: discussion.roomId,
                                    spaceId: spaceId,
                                    kind: .updates,
                                    title: store.activeSpaceSummary?.displayName ?? ClarityStrings.spacesScopeUpdates
                                )
                            }
                        } label: {
                            Text(isWatched ? ClarityStrings.spacesRoomWatching : ClarityStrings.spacesRoomWatch)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(isWatched ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    isWatched ? ClarityTokens.Colors.accent.opacity(0.12) : ClarityTokens.Colors.surfaceRaised,
                                    in: Capsule(style: .circular)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isInFlight)
                        .opacity(isInFlight ? 0.6 : 1.0)
                        .accessibilityLabel(isWatched ? ClarityStrings.spacesRoomWatching : ClarityStrings.spacesRoomWatch)
                        .accessibilityValue(isWatched ? "On" : "Off")
                    }
                    .padding(.horizontal, ClarityTokens.Space.s12)
                    .padding(.vertical, 6)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                }

                if discussion.isLoading && discussion.items.isEmpty {
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading updates…")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if discussion.items.isEmpty {
                    VStack(spacing: 8) {
                        ClarityIconView(.navActivity, size: 24, lineWidth: 1.5)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        Text("No updates yet")
                            .font(ClarityTokens.Typography.rowTitle.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(discussion.items, id: \.id) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.senderName ?? item.senderId)
                                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    Text(item.bodyPlain)
                                        .font(ClarityTokens.Typography.secondary.font)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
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
                        }
                        .padding(ClarityTokens.Space.s12)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                ClarityIconView(.navActivity, size: 24, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Text("Updates unavailable for this Space")
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func postCard(_ post: FfiPostItem, showStageBadge: Bool = false) -> some View {
        let isSelected = (store.selectedSpacePostId == post.id)
        return Button {
            store.selectSpacePost(post.id)
            onSelectPost?(post)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    kindPill(for: post)
                    if showStageBadge, let stageName = post.stageName, !stageName.isEmpty {
                        Text(stageName)
                            .font(.system(size: 10.5))
                            .foregroundStyle(
                                isSelected ? ClarityTokens.Colors.textSecondary : ClarityTokens.Colors.textTertiary
                            )
                            .lineLimit(1)
                    }
                    Spacer()
                    if let poll = post.poll, poll.status == .open, poll.myVotes.isEmpty {
                        Circle()
                            .fill(ClarityTokens.Colors.accent)
                            .frame(width: 7, height: 7)
                    }
                }

                Text(post.title)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let tagline = post.tagline, !tagline.isEmpty {
                    Text(tagline)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                HStack(spacing: 8) {
                    if let author = post.author {
                        Text(author.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if post.responseCount > 0 {
                        Text(
                            post.responseCount == 1
                                ? ClarityStrings.spacesResponsesOne
                                : ClarityStrings.format(
                                    ClarityStrings.spacesResponsesMany,
                                    ["count": "\(post.responseCount)"]
                                )
                        )
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(ClarityTokens.Colors.accent)
                    }
                    if let doc = post.document {
                        ClarityIconView(SpaceDocumentPresentation.icon(for: doc.docType), size: 12.5, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, isCompactPhone ? 11 : 9)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            .contentShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func kindPill(for post: FfiPostItem) -> some View {
        let label: String = {
            if post.responseKind != nil { return ClarityStrings.spacesResponses }
            switch post.contentKind {
            case .poll: return "Poll"
            case .document: return post.document.map { SpaceDocumentPresentation.label(for: $0.docType) } ?? "Doc"
            case .event: return "Event"
            case .gallery: return "Gallery"
            case .cta: return "Link"
            case .contributors: return "Contributors"
            case .spaces: return "Spaces"
            case .form, .formResponse: return "Form"
            case .taskBoard: return "Tasks"
            case .text, .unknown: return "Post"
            }
        }()
        return Text(label)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(ClarityTokens.Colors.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                ClarityTokens.Colors.accent.opacity(0.12),
                in: Capsule(style: .circular)
            )
    }

    private func scopeTitle(_ scope: SpaceWorkingScope) -> String {
        switch scope {
        case .all: return ClarityStrings.spacesScopeAll
        case .posts: return ClarityStrings.spacesScopePosts
        case .docs: return ClarityStrings.spacesScopeDocs
        case .updates: return ClarityStrings.spacesScopeUpdates
        }
    }
}

/// Shared icon & label mapping for Alkemio Document types (`ADR-0018`, `WP-M7-1c`).
public enum SpaceDocumentPresentation {
    public static func icon(for docType: DocumentKind) -> ClarityIcon {
        switch docType {
        case .memo: return .docMemo
        case .whiteboard: return .docWhiteboard
        case .officeText: return .docOfficeText
        case .officeSheet: return .docOfficeSheet
        case .officeSlides: return .docOfficeSlides
        case .officeDrawing: return .docOfficeDrawing
        case .pdf, .other: return .docMemo
        }
    }

    public static func label(for docType: DocumentKind) -> String {
        switch docType {
        case .memo: return ClarityStrings.docKindMemo
        case .whiteboard: return ClarityStrings.docKindWhiteboard
        case .officeText: return ClarityStrings.officeTypeText
        case .officeSheet: return ClarityStrings.officeTypeSheet
        case .officeSlides: return ClarityStrings.officeTypeSlides
        case .officeDrawing: return ClarityStrings.officeTypeDrawing
        case .pdf: return ClarityStrings.pdfKindLabel
        case .other: return ClarityStrings.officeTypeText
        }
    }

    public static func openActionLabel(for docType: DocumentKind) -> String {
        switch docType {
        case .memo: return ClarityStrings.feedOpenMemo
        case .whiteboard: return ClarityStrings.feedOpenWhiteboard
        case .officeText, .officeSheet, .officeSlides, .officeDrawing:
            return ClarityStrings.officeOpenDocument
        case .pdf:
            return ClarityStrings.pdfOpenDocument
        case .other:
            return ClarityStrings.feedOpenInBrowser
        }
    }

    public static func systemImageName(for docType: DocumentKind) -> String {
        switch docType {
        case .memo: return "doc.text"
        case .whiteboard: return "rectangle.on.rectangle"
        case .officeText: return "doc.richtext"
        case .officeSheet: return "tablecells"
        case .officeSlides: return "rectangle.on.rectangle.angled"
        case .officeDrawing: return "scribble.variable"
        case .pdf: return "doc.text.fill"
        case .other: return "safari"
        }
    }

    public static func isOffice(_ docType: DocumentKind) -> Bool {
        switch docType {
        case .officeText, .officeSheet, .officeSlides, .officeDrawing:
            return true
        case .memo, .whiteboard, .pdf, .other:
            return false
        }
    }
}
