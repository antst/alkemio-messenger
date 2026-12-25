import AlkemioFFI
import SwiftUI

/// Server-backed Scoped Search sheet (`searchAlkemio`, `WP-M7-2b`).
///
/// Defaults to current Space scope when a Space Lens is active, with scope selector
/// (Current Space / Current Stage / All Alkemio), optional category filter pills,
/// cursor pagination (`cursorsJson`), and direct in-app routing on hit click.
public struct SpaceSearchSheetView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    private let categoryOptions: [(id: String?, label: String)] = [
        (nil, ClarityStrings.spacesScopeAll),
        ("SPACES", ClarityStrings.spacesTitle),
        ("COLLABORATION_TOOLS", ClarityStrings.spacesScopeDocs),
        ("FRAMINGS", ClarityStrings.spacesScopePosts),
        ("CONTRIBUTIONS", ClarityStrings.spacesResponses),
        ("CONTRIBUTORS", ClarityStrings.spacesMembers),
    ]

    public init(store: MessengerStore) {
        self.store = store
    }

    private var placeholderText: String {
        if store.spaceSearchScope != .allAlkemio,
           let spaceName = store.activeSpaceSummary?.displayName,
           !spaceName.isEmpty
        {
            return ClarityStrings.format(ClarityStrings.spacesSearchPlaceholder, ["space": spaceName])
        }
        return ClarityStrings.spacesSearchAllPlaceholder
    }

    private var hasMorePages: Bool {
        store.spaceSearchBuckets.contains(where: { ($0.cursor?.isEmpty == false) })
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Search input header
            HStack(spacing: 10) {
                ClarityIconView(.actionSearch, size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                TextField(placeholderText, text: $store.spaceSearchQuery)
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .onSubmit {
                        Task { await store.runSpaceSearch(loadMore: false) }
                    }
                if store.isSearchingSpaces {
                    ProgressView().controlSize(.small)
                } else if !store.spaceSearchQuery.isEmpty {
                    Button {
                        store.clearSpaceSearch()
                    } label: {
                        Text("Clear")
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
                    }
                    .buttonStyle(.plain)
                }
                ClarityIconButton(icon: .actionClose, size: 14, buttonSize: 28, helpText: ClarityStrings.inspectorClose) {
                    store.showSpaceSearchSheet = false
                    dismiss()
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            // Scope & category pills
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if store.activeSpaceLensId != nil {
                        scopeChip(
                            title: store.activeSpaceSummary?.displayName ?? ClarityStrings.spacesTitle,
                            scope: .currentSpace
                        )
                        if store.activeSpaceStageId != nil {
                            scopeChip(title: ClarityStrings.spacesThisStage, scope: .currentStage)
                        }
                    }
                    scopeChip(title: "All Alkemio", scope: .allAlkemio)
                    Spacer()
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(categoryOptions, id: \.label) { opt in
                            let isSelected = (store.spaceSearchCategory == opt.id)
                            Button {
                                store.spaceSearchCategory = opt.id
                                Task { await store.runSpaceSearch(loadMore: false) }
                            } label: {
                                Text(opt.label)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? ClarityTokens.Colors.accent.opacity(0.12) : ClarityTokens.Colors.surfaceRaised,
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
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .padding(.vertical, 10)
            .background(ClarityTokens.Colors.surfaceSidebar)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            resultsBody
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 500)
        #endif
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private func scopeChip(title: String, scope: SpaceSearchScope) -> some View {
        let isSelected = (store.spaceSearchScope == scope)
        return Button {
            store.spaceSearchScope = scope
            Task { await store.runSpaceSearch(loadMore: false) }
        } label: {
            Text(title)
                .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? ClarityTokens.Colors.textOnAccent : ClarityTokens.Colors.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.surfaceCanvas,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.clear : ClarityTokens.Colors.separator,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var resultsBody: some View {
        if let err = store.spaceSearchError {
            VStack(spacing: 8) {
                ClarityIconView(.statusAlert, size: 22, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.warning)
                Text(err)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.spaceSearchBuckets.allSatisfy({ $0.hits.isEmpty }) {
            VStack(spacing: 8) {
                ClarityIconView(.actionSearch, size: 24, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Text(
                    store.spaceSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? placeholderText
                        : ClarityStrings.spacesSearchNoResults
                )
                .font(ClarityTokens.Typography.secondary.font)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(store.spaceSearchBuckets.filter { !$0.hits.isEmpty }, id: \.category) { bucket in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Text(bucketTitle(bucket.category).uppercased())
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                if let total = bucket.total {
                                    Text("(\(total))")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                }
                            }
                            .padding(.horizontal, 4)

                            ForEach(bucket.hits, id: \.id) { hit in
                                searchHitRow(hit)
                            }
                        }
                    }

                    if hasMorePages {
                        Button {
                            Task { await store.runSpaceSearch(loadMore: true) }
                        } label: {
                            Text(ClarityStrings.feedLoadMore)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accentText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isSearchingSpaces)
                    }
                }
                .padding(ClarityTokens.Space.s16)
            }
        }
    }

    private func searchHitRow(_ hit: FfiAlkemioSearchHit) -> some View {
        Button {
            Task {
                await store.openSearchHit(hit)
                dismiss()
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                ClarityIconView(icon(for: hit), size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                    .frame(width: 28, height: 28)
                    .background(ClarityTokens.Colors.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.title)
                        .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    if let snippet = hit.snippet, !snippet.isEmpty {
                        Text(snippet)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .lineLimit(2)
                    }
                    if let spaceTitle = hit.spaceTitle, !spaceTitle.isEmpty {
                        Text(spaceTitle)
                            .font(ClarityTokens.Typography.badge.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.accentText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)
                ClarityIconView(.actionChevronRight, size: 12, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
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

    private func icon(for hit: FfiAlkemioSearchHit) -> ClarityIcon {
        if let docKind = hit.documentKind {
            return SpaceDocumentPresentation.icon(for: docKind)
        }
        if hit.entityType.uppercased().contains("SPACE") {
            return .navSpaces
        }
        return .messageEdit
    }

    private func bucketTitle(_ category: String) -> String {
        switch category.uppercased() {
        case "SPACES": return ClarityStrings.spacesTitle
        case "COLLABORATION_TOOLS": return ClarityStrings.spacesScopeDocs
        case "FRAMINGS": return ClarityStrings.spacesScopePosts
        case "CONTRIBUTIONS": return ClarityStrings.spacesResponses
        case "CONTRIBUTORS": return ClarityStrings.spacesMembers
        default: return category
        }
    }
}
