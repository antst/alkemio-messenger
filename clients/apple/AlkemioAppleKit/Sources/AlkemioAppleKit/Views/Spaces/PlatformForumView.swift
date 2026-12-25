import AlkemioFFI
import SwiftUI

/// Platform Forum Working List (Column 2 when `store.isPlatformForumActive == true`, `WP-M7-2b`).
///
/// Mirrors the calm Space Working List: category pills, posts list, `+ New discussion` when
/// `category.canCreatePost`, and `‹` returning to Spaces Switcher.
public struct PlatformForumListView: View {
    @Bindable var store: MessengerStore
    private let isCompactPhone: Bool
    private let onSelectPost: ((FfiPostItem) -> Void)?

    public init(
        store: MessengerStore,
        isCompactPhone: Bool = false,
        onSelectPost: ((FfiPostItem) -> Void)? = nil
    ) {
        self.store = store
        self.isCompactPhone = isCompactPhone
        self.onSelectPost = onSelectPost
    }

    private var visibleCategories: [FfiForumCategoryView] {
        (store.platformForum?.categories ?? []).filter { !$0.archived }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Button {
                    store.isPlatformForumActive = false
                    store.showSpaceSwitcherSidebar = true
                    store.syncSpaceLiveContext()
                } label: {
                    ClarityIconView(.actionChevronLeft, size: 15, lineWidth: 2.0)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(ClarityStrings.spacesTitle)

                Text(ClarityStrings.spacesForumTitle)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)

                Spacer()

                if let forum = store.platformForum,
                   let cat = store.activeForumCategory,
                   cat.canCreatePost
                {
                    ClarityIconButton(
                        icon: .actionPlus,
                        size: 14,
                        buttonSize: 26,
                        helpText: ClarityStrings.spacesForumNewDiscussion
                    ) {
                        store.beginNewPostDraft(
                            spaceId: forum.id,
                            parentId: cat.id,
                            parentIsPost: false,
                            stageId: cat.id,
                            kind: .text
                        )
                    }
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            // Category pills
            if !visibleCategories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(visibleCategories, id: \.id) { category in
                            let isSelected = (store.activeForumCategory?.id == category.id)
                            Button {
                                store.selectForumCategory(category.id)
                            } label: {
                                Text(category.title)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                                        in: Capsule(style: .circular)
                                    )
                                    .overlay(
                                        Capsule(style: .circular)
                                            .strokeBorder(
                                                isSelected ? ClarityTokens.Colors.accent.opacity(0.4) : ClarityTokens.Colors.separator,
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
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
            }

            let posts = store.activeForumCategory?.posts ?? []
            if posts.isEmpty {
                VStack(spacing: 8) {
                    ClarityIconView(.navChats, size: 24, lineWidth: 1.5)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Text(ClarityStrings.spacesForumEmpty)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(posts, id: \.id) { post in
                            let isSelected = (store.selectedForumPostId == post.id)
                            Button {
                                store.selectForumPost(post.id)
                                onSelectPost?(post)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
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
                                    }
                                    HStack(spacing: 8) {
                                        if let author = post.author {
                                            Text(author.displayName)
                                                .font(.system(size: 11))
                                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if post.reactionTotal > 0 {
                                            HStack(spacing: 3) {
                                                ClarityIconView(.composerEmoji, size: 11, lineWidth: 1.6)
                                                Text("\(post.reactionTotal)")
                                                    .font(.system(size: 11, weight: .medium))
                                            }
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
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(ClarityTokens.Space.s12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ClarityTokens.Colors.surfaceSidebar)
    }
}
