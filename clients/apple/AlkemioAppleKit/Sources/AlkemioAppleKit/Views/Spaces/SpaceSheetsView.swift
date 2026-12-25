import AlkemioFFI
import SwiftUI

/// Single Space Outline sheet (`Title ⌄` in Space Lens header):
/// Description, Subspaces (switching lens), Stages (with `Current` badge), Leads & Members,
/// external `Join video meeting ↗`, `Open in browser`, `Pin/Unpin`, and `Join Space` (with `wouldJoin`).
public struct SpaceOutlineSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(store.activeSpaceSummary?.displayName ?? ClarityStrings.spacesOutline)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                ClarityIconButton(
                    icon: .actionClose,
                    size: 14,
                    buttonSize: 28,
                    helpText: ClarityStrings.inspectorClose
                ) {
                    dismiss()
                }
            }
            .padding(.horizontal, 18)
            .frame(height: 52)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let detail = store.activeSpaceDetail {
                        if let desc = detail.description, !desc.isEmpty {
                            Text(desc)
                                .font(ClarityTokens.Typography.body.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        // Membership / Join Space / Apply to join (`WP-M7-2b`)
                        if detail.membership.status != .member && detail.can.join {
                            VStack(alignment: .leading, spacing: 8) {
                                if !detail.membership.wouldJoin.isEmpty {
                                    Text("Joining also includes: \(detail.membership.wouldJoin.map(\.displayName).joined(separator: ", "))")
                                        .font(ClarityTokens.Typography.caption.font)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                }
                                Button {
                                    Task {
                                        await store.joinActiveSpace()
                                        dismiss()
                                    }
                                } label: {
                                    Text(ClarityStrings.spacesJoinSpace)
                                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            ClarityTokens.Colors.accent,
                                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(12)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            )
                        } else if detail.membership.status != .member && detail.can.apply {
                            HStack(spacing: 10) {
                                if store.appliedSpaceIds.contains(detail.summary.id)
                                    || detail.membership.status == .applied
                                {
                                    Text(ClarityStrings.spacesApplyPending)
                                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                        .foregroundStyle(ClarityTokens.Colors.accentText)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(ClarityTokens.Colors.accent.opacity(0.12), in: Capsule(style: .circular))
                                } else {
                                    Button {
                                        dismiss()
                                        store.showSpaceApplicationSheet = true
                                    } label: {
                                        Text(ClarityStrings.spacesApplyToJoin)
                                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(
                                                ClarityTokens.Colors.accent,
                                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                                Spacer()
                            }
                            .padding(12)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            )
                        }

                        // Stages
                        if !store.visibleActiveSpaceStages.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(ClarityStrings.spacesStages.uppercased())
                                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                ForEach(store.visibleActiveSpaceStages, id: \.id) { stage in
                                    Button {
                                        dismiss()
                                        Task { await store.setSpaceStage(stage.id) }
                                    } label: {
                                        HStack(alignment: .top) {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(stage.name)
                                                    .font(ClarityTokens.Typography.secondary.font.weight(.medium))
                                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                                if let stageDesc = stage.description, !stageDesc.isEmpty {
                                                    Text(stageDesc)
                                                        .font(ClarityTokens.Typography.caption.font)
                                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                                        .fixedSize(horizontal: false, vertical: true)
                                                        .multilineTextAlignment(.leading)
                                                }
                                            }
                                            Spacer()
                                            if stage.isCurrent {
                                                Text("Current")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 2)
                                                    .background(
                                                        ClarityTokens.Colors.accent.opacity(0.12),
                                                        in: Capsule(style: .circular)
                                                    )
                                            }
                                        }
                                        .padding(10)
                                        .background(
                                            ClarityTokens.Colors.surfaceRaised,
                                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Subspaces
                        if !detail.subspaces.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(ClarityStrings.spacesSubspaces.uppercased())
                                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                ForEach(detail.subspaces, id: \.id) { sub in
                                    Button {
                                        dismiss()
                                        Task { await store.selectSpaceLens(sub.id) }
                                    } label: {
                                        HStack {
                                            Text(sub.displayName)
                                                .font(ClarityTokens.Typography.secondary.font.weight(.medium))
                                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                            Spacer()
                                            ClarityIconView(.actionChevronRight, size: 12, lineWidth: 1.75)
                                                .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                        }
                                        .padding(10)
                                        .background(
                                            ClarityTokens.Colors.surfaceRaised,
                                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Leads & Members
                        if !detail.leads.isEmpty || !store.activeSpaceMembers.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(ClarityStrings.spacesMembers.uppercased())
                                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                                ForEach(detail.leads, id: \.id) { lead in
                                    memberRow(actor: lead, badge: "Lead")
                                }
                                ForEach(store.activeSpaceMembers, id: \.id) { member in
                                    if !detail.leads.contains(where: { $0.id == member.actor.id }) {
                                        memberRow(actor: member.actor, badge: member.roles.first)
                                    }
                                }
                                if store.activeSpaceMembersHasMore {
                                    Button {
                                        Task { await store.loadMoreSpaceMembers() }
                                    } label: {
                                        Text(ClarityStrings.feedLoadMore)
                                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                            .foregroundStyle(ClarityTokens.Colors.accent)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 6)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(store.isLoadingMoreSpaceMembers)
                                }
                            }
                        }

                        // Space actions placed BELOW structure per SPACES-UX-CONCEPT.md §3.5
                        Rectangle()
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 1)

                        HStack(spacing: 8) {
                            Button {
                                store.togglePinSpace(detail.summary.id)
                            } label: {
                                Text(detail.summary.isPinnedLocal ? ClarityStrings.spacesUnpin : ClarityStrings.spacesPin)
                                    .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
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

                            if let videoRaw = detail.videoCallUrl, let videoUrl = URL(string: videoRaw) {
                                Button {
                                    MessengerStore.openExternalURLInOS(videoUrl)
                                } label: {
                                    HStack(spacing: 5) {
                                        ClarityIconView(.callVideo, size: 13.5, lineWidth: 1.75)
                                        Text(ClarityStrings.spacesJoinVideoMeeting)
                                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                        ClarityIconView(.messageExternalLink, size: 11.5, lineWidth: 1.75)
                                    }
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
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

                            if let webRaw = detail.summary.url, let webUrl = URL(string: webRaw) {
                                Button {
                                    MessengerStore.openExternalURLInOS(webUrl)
                                } label: {
                                    Text(ClarityStrings.feedOpenInBrowser)
                                        .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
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
                        }
                    }
                }
                .padding(18)
            }
        }
        .frame(minWidth: 420, minHeight: 460)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private func memberRow(actor: FfiSpaceActorSummary, badge: String?) -> some View {
        HStack(spacing: 10) {
            AvatarView(
                monogram: actor.avatarMonogram,
                colorIndex: actor.avatarColorIndex,
                avatarMxc: actor.avatarMxc,
                size: 30,
                store: store
            )
            Text(actor.displayName)
                .font(ClarityTokens.Typography.secondary.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Spacer()
            if let badge, !badge.isEmpty {
                Text(badge)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
            }
        }
        .padding(.vertical, 3)
    }
}

/// One-time Space Welcome sheet (persisted via `dismissSpaceWelcome(spaceId:)`).
public struct SpaceWelcomeSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(store.activeSpaceSummary?.displayName ?? ClarityStrings.spacesTitle)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
            }

            if let tagline = store.activeSpaceSummary?.tagline, !tagline.isEmpty {
                Text(tagline)
                    .font(ClarityTokens.Typography.body.font.weight(.medium))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
            }

            if let desc = store.activeSpaceDetail?.description, !desc.isEmpty {
                Text(desc)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .lineLimit(6)
            }

            HStack {
                Spacer()
                Button {
                    if let spaceId = store.activeSpaceLensId {
                        store.dismissSpaceWelcome(spaceId: spaceId)
                    }
                    dismiss()
                } label: {
                    Text(ClarityStrings.spacesWelcomeContinue)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(
                            ClarityTokens.Colors.accent,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 6)
        }
        .padding(22)
        .frame(minWidth: 380, maxWidth: 460)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }
}
