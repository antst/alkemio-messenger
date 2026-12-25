import AlkemioFFI
import SwiftUI

/// Column 3 Space Detail Reader + Review Mode + Attached Discussion Drawer (`WP-M7-1b`).
///
/// - **Post Reader**: 680 pt centered reading measure, inline Poll (`SpacePollSelectionState` with
///   explicit `Submit` enforcing `minChoices`/`maxChoices`/`allowsMultiple` — NEVER auto-voting),
///   Callout `Review responses` button, supporting Document card routing Memo/Whiteboard/Office
///   documents into their dedicated environments (`ADR-0018`), `Quote in discussion`, and
///   `Comments` drawer toggle (on-demand `RoomInterest`).
/// - **Review Mode**: Clean response queue beside the selected response reader.
/// - **Attached Discussion Drawer**: Docked trailing pane on Desktop/iPad (`SpaceDiscussionDrawerView`),
///   highlighting `highlightedMessageId` from `/context` deep-links.
public struct SpaceDetailReaderView: View {
    @Bindable var store: MessengerStore
    @Environment(\.openURL) private var openURL
    private let isCompactPhone: Bool
    private let onBack: (() -> Void)?

    @State private var pollSelectionsByPostId: [String: SpacePollSelectionState] = [:]
    @State private var showMobileDiscussionSheet: Bool = false

    public init(
        store: MessengerStore,
        isCompactPhone: Bool = false,
        initialPollSelections: [String: [String]] = [:],
        onBack: (() -> Void)? = nil
    ) {
        self.store = store
        self.isCompactPhone = isCompactPhone
        self._pollSelectionsByPostId = State(
            initialValue: initialPollSelections.mapValues { SpacePollSelectionState(selectedOptionIds: $0) }
        )
        self.onBack = onBack
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if store.reviewModePostId != nil {
                    reviewModeCanvas
                } else if let post = store.selectedSpacePost {
                    postHeader(for: post)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                    postReaderBody(for: post)
                } else {
                    emptySpaceCanvas
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceCanvas)

            if !isCompactPhone, let dockedMemoId = store.dockedSpaceMemoId {
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                MemoEditorWindowView(
                    session: store.memoSession(for: dockedMemoId),
                    isDocked: true,
                    onPopOut: { store.popOutDockedSpaceMemo() },
                    onClose: { store.closeDockedSpaceMemo(closeSession: true, promoteIfUnsaved: false) }
                )
                .frame(minWidth: 320, idealWidth: 440, maxHeight: .infinity)
            }

            if !isCompactPhone,
               let discussion = store.spaceDiscussion,
               discussion.roomKind != .updates
            {
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                SpaceDiscussionDrawerView(store: store, discussion: discussion)
                    .frame(width: 320)
            }
        }
        .sheet(isPresented: $showMobileDiscussionSheet, onDismiss: {
            Task { await store.closeSpaceDiscussion() }
        }) {
            if let discussion = store.spaceDiscussion {
                SpaceDiscussionDrawerView(store: store, discussion: discussion)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
    }

    // MARK: - Empty Canvas

    private var emptySpaceCanvas: some View {
        VStack(spacing: ClarityTokens.Space.s12) {
            Spacer()
            ZStack {
                Circle()
                    .fill(ClarityTokens.Colors.surfaceRaised)
                    .frame(width: 56, height: 56)
                ClarityIconView(.navSpaces, size: 24, lineWidth: 1.6)
                    .foregroundStyle(ClarityTokens.Colors.accent)
            }
            Text(store.activeSpaceSummary?.displayName ?? ClarityStrings.spacesTitle)
                .font(ClarityTokens.Typography.title.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            Text(
                store.activeSpaceSummary == nil
                    ? "Select a Space to start working"
                    : ClarityStrings.spacesEmptyNeedsYou
            )
                .font(ClarityTokens.Typography.secondary.font)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Spacer()
        }
        .padding(ClarityTokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Post Header

    private func postHeader(for post: FfiPostItem) -> some View {
        HStack(spacing: ClarityTokens.Space.s8) {
            if isCompactPhone, let onBack {
                Button(action: onBack) {
                    ClarityIconView(.actionChevronLeft, size: 17, lineWidth: 2.0)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }

            if let stage = post.stageName, !stage.isEmpty {
                Text(stage)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(ClarityTokens.Colors.accent.opacity(0.12), in: Capsule(style: .circular))
            }

            Spacer(minLength: 6)

            if post.responseKind != nil {
                Button {
                    Task { await store.openReviewMode(for: post) }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(.navSpaces, size: 13.5, lineWidth: 1.75)
                        Text("\(ClarityStrings.spacesReviewMode) (\(post.responseCount))")
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    }
                    .foregroundStyle(ClarityTokens.Colors.accent)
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

            if let room = post.room, post.commentsEnabled {
                let isOpen = (store.spaceDiscussion?.roomId == room.id)
                Button {
                    if isOpen {
                        Task { await store.closeSpaceDiscussion() }
                        showMobileDiscussionSheet = false
                    } else {
                        Task {
                            await store.openSpaceDiscussion(
                                roomId: room.id,
                                kind: room.kind,
                                title: post.title,
                                canSend: room.canCreateMessage
                            )
                            if isCompactPhone {
                                showMobileDiscussionSheet = true
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(.navChats, size: 13.5, lineWidth: 1.75)
                        Text(ClarityStrings.spacesComments)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                    }
                    .foregroundStyle(isOpen ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isOpen ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(
                                isOpen ? ClarityTokens.Colors.accent.opacity(0.4) : ClarityTokens.Colors.separator,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    // MARK: - Post Reader Body

    private func postReaderBody(for post: FfiPostItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                if let author = post.author {
                    HStack(spacing: 10) {
                        AvatarView(
                            monogram: author.avatarMonogram,
                            colorIndex: author.avatarColorIndex,
                            avatarMxc: author.avatarMxc,
                            size: 36,
                            store: store
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(author.displayName)
                                .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            if let handle = author.handle, !handle.isEmpty {
                                Text("@\(handle)")
                                    .font(ClarityTokens.Typography.caption.font)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            }
                        }
                        Spacer()
                    }
                }

                Text(post.title)
                    .font(ClarityTokens.Typography.title.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if let tagline = post.tagline, !tagline.isEmpty {
                    Text(RichMessageView.autolinkedAttributedString(from: tagline))
                        .font(ClarityTokens.Typography.body.font.weight(.medium))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let description = post.description, !description.isEmpty {
                    Text(RichMessageView.autolinkedAttributedString(from: description))
                        .font(ClarityTokens.Typography.body.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let poll = post.poll {
                    pollCard(post: post, poll: poll)
                }

                if let doc = post.document {
                    documentLaunchCard(doc: doc, post: post)
                }

                if let event = post.event {
                    eventCard(event)
                }

                if let link = post.link {
                    linkCard(link)
                }

                if !post.tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(post.tags, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
                        }
                    }
                }

                HStack(spacing: 10) {
                    if post.room != nil && post.commentsEnabled {
                        Button {
                            let excerpt = post.tagline ?? post.description ?? post.title
                            Task {
                                await store.quoteInSpaceDiscussion(excerpt, post: post)
                                if isCompactPhone {
                                    showMobileDiscussionSheet = true
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                ClarityIconView(.messageReply, size: 13.5, lineWidth: 1.75)
                                Text(ClarityStrings.spacesQuoteInDiscussion)
                                    .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            }
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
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
                        .buttonStyle(.plain)
                    }

                    if let rawUrl = post.url, let url = URL(string: rawUrl) {
                        Button {
                            MessengerStore.openExternalURLInOS(url)
                        } label: {
                            HStack(spacing: 5) {
                                ClarityIconView(.messageLink, size: 13.5, lineWidth: 1.75)
                                Text(ClarityStrings.feedOpenInBrowser)
                                    .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            }
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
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
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
            .padding(ClarityTokens.Space.s24)
            .frame(maxWidth: ClarityTokens.Layout.textMeasure, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Inline Poll Card (Explicit Submit, Min/Max Enforced)

    private func pollCard(post: FfiPostItem, poll: FfiPollContentView) -> some View {
        let state = pollSelectionsByPostId[post.id]
            ?? SpacePollSelectionState(selectedOptionIds: poll.myVotes)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(poll.question)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                Text(poll.status == .open ? SpacePollSelectionState.choiceHint(for: poll) : ClarityStrings.spacesPollClosed)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(
                        poll.status == .open
                            ? ClarityTokens.Colors.accent
                            : ClarityTokens.Colors.textTertiary
                    )
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ClarityTokens.Colors.surfaceCanvas, in: Capsule(style: .circular))
            }

            ForEach(poll.options.sorted { $0.sortOrder < $1.sortOrder }, id: \.id) { option in
                let isSelected = state.selectedOptionIds.contains(option.id)
                Button {
                    guard poll.status == .open else { return }
                    var updated = state
                    updated.toggleOption(option.id, poll: poll)
                    pollSelectionsByPostId[post.id] = updated
                } label: {
                    HStack(spacing: 10) {
                        Image(
                            systemName: poll.allowsMultiple
                                ? (isSelected ? "checkmark.square.fill" : "square")
                                : (isSelected ? "largecircle.fill.circle" : "circle")
                        )
                        .foregroundStyle(
                            isSelected ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textTertiary
                        )
                        Text(option.value)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        if let pct = option.percentage {
                            Text("\(pct)%")
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceCanvas,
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
                .disabled(poll.status != .open)
            }

            if poll.status == .open {
                HStack {
                    if let total = poll.totalVotes {
                        Text(
                            total == 1
                                ? ClarityStrings.spacesPollVotesOne
                                : ClarityStrings.format(
                                    ClarityStrings.spacesPollVotesMany,
                                    ["count": "\(total)"]
                                )
                        )
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                    Spacer()
                    Button {
                        let chosen = state.selectedOptionIds
                        Task { await store.voteSpacePoll(postId: post.id, optionIds: chosen) }
                    } label: {
                        Text(ClarityStrings.spacesPollSubmit)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                state.canSubmit(poll: poll) ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textTertiary,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!state.canSubmit(poll: poll))
                }
            }
        }
        .padding(14)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    // MARK: - Supporting Document Launcher (`ADR-0018`)

    private func documentLaunchCard(doc: FfiSpaceDocumentSummary, post: FfiPostItem) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    .fill(ClarityTokens.Colors.accent.opacity(0.12))
                    .frame(width: 40, height: 40)
                ClarityIconView(SpaceDocumentPresentation.icon(for: doc.docType), size: 19, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(doc.title)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                Text(SpaceDocumentPresentation.label(for: doc.docType))
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }

            Spacer()

            if !isCompactPhone && doc.docType == .memo {
                let isDockedHere = (store.dockedSpaceMemoId == doc.id)
                Button {
                    if isDockedHere {
                        store.closeDockedSpaceMemo(closeSession: true)
                    } else {
                        store.dockSpaceMemo(
                            documentId: doc.id,
                            title: doc.title,
                            fallbackUrl: doc.url ?? post.url
                        )
                    }
                } label: {
                    Text(ClarityStrings.spacesMemoDock)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                        .foregroundStyle(
                            isDockedHere ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textPrimary
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            isDockedHere ? ClarityTokens.Colors.accent.opacity(0.1) : ClarityTokens.Colors.surfaceCanvas,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                .strokeBorder(
                                    isDockedHere ? ClarityTokens.Colors.accent.opacity(0.5) : ClarityTokens.Colors.separator,
                                    lineWidth: 1
                                )
                        )
                }
                .buttonStyle(.plain)
            }

            Button {
                launchDocument(doc, from: post)
            } label: {
                Text(doc.docType == .memo && !isCompactPhone ? ClarityStrings.spacesMemoPopout : openLabel(for: doc.docType))
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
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
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    private func openLabel(for docType: DocumentKind) -> String {
        SpaceDocumentPresentation.openActionLabel(for: docType)
    }

    private func launchDocument(_ doc: FfiSpaceDocumentSummary, from post: FfiPostItem) {
        store.openDocument(
            id: doc.id,
            kind: doc.docType,
            title: doc.title,
            fallbackUrl: doc.url ?? post.url,
            discussionRoomId: post.room?.id,
            openInBrowser: { openURL($0) }
        )
    }

    private func eventCard(_ event: FfiEventContentView) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let start = event.startsAt ?? event.startsOn {
                Text(start)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
            }
            if let loc = event.location, !loc.isEmpty {
                Text(loc)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            ClarityTokens.Colors.surfaceRaised,
            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
        )
    }

    private func linkCard(_ link: FfiLinkContentView) -> some View {
        Button {
            Task {
                await store.openLink(link.url, openExternal: { openURL($0) })
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(link.title ?? link.url)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.accent)
                    .lineLimit(2)
                if let desc = link.description, !desc.isEmpty {
                    Text(desc)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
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

    // MARK: - Review Mode (Callout Responses Queue + Reader)

    private var reviewModeCanvas: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    store.exitReviewMode()
                } label: {
                    HStack(spacing: 4) {
                        ClarityIconView(.actionChevronLeft, size: 14, lineWidth: 2.0)
                        Text(ClarityStrings.spacesBackToPost)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    }
                    .foregroundStyle(ClarityTokens.Colors.accent)
                }
                .buttonStyle(.plain)

                Spacer()

                let totalCount = max(store.reviewResponses.count, Int(store.selectedSpacePost?.responseCount ?? 0))
                Text(
                    totalCount == 1
                        ? ClarityStrings.spacesResponsesOne
                        : ClarityStrings.format(
                            ClarityStrings.spacesResponsesMany,
                            ["count": "\(totalCount)"]
                        )
                )
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(store.reviewResponses, id: \.id) { response in
                            let isSelected = (store.selectedReviewResponseId == response.id)
                            Button {
                                store.selectedReviewResponseId = response.id
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(response.title)
                                        .font(ClarityTokens.Typography.secondary.font.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                        .lineLimit(2)
                                    if let author = response.author {
                                        Text(author.displayName)
                                            .font(ClarityTokens.Typography.caption.font)
                                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(
                                    isSelected ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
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
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isLoadingMoreReviewResponses)
                        }
                    }
                    .padding(10)
                }
                .frame(width: isCompactPhone ? 140 : 220)
                .background(ClarityTokens.Colors.surfaceSidebar)

                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

                if let response = store.selectedReviewResponse {
                    postReaderBody(for: response)
                } else {
                    Text("Select a response to review")
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// Attached on-demand Discussion / Comments drawer (`RoomInterest`).
///
/// Highlights `discussion.highlightedMessageId` when opened via `/context` deep-link,
/// and releases the `RoomInterest` lease cleanly when closed.
/// Identifies which named Rust `RoomInterest` slot a `SpaceDiscussionDrawerView` is bound to.
public enum SpaceDiscussionSlot: Equatable, Sendable {
    case space
    case wopi(String)
    case pdf(String)
}

public struct SpaceDiscussionDrawerView: View {
    @Bindable var store: MessengerStore
    let discussion: SpaceDiscussionContext
    let slot: SpaceDiscussionSlot

    public init(
        store: MessengerStore,
        discussion: SpaceDiscussionContext,
        slot: SpaceDiscussionSlot = .space
    ) {
        self.store = store
        self.discussion = discussion
        self.slot = slot
    }

    private var currentDraftText: String {
        switch slot {
        case .space:
            return store.spaceDiscussion?.draftText ?? ""
        case .wopi(let docId):
            return store.wopiDiscussionsByDocId[docId]?.draftText ?? ""
        case .pdf(let docId):
            return store.pdfDiscussionsByDocId[docId]?.draftText ?? ""
        }
    }

    private func setDraftText(_ newValue: String) {
        switch slot {
        case .space:
            store.spaceDiscussion?.draftText = newValue
        case .wopi(let docId):
            store.wopiDiscussionsByDocId[docId]?.draftText = newValue
        case .pdf(let docId):
            store.pdfDiscussionsByDocId[docId]?.draftText = newValue
        }
    }

    private func closeCurrentSlot() async {
        switch slot {
        case .space:
            await store.closeSpaceDiscussion()
        case .wopi(let docId):
            await store.closeWopiDiscussion(documentId: docId)
        case .pdf(let docId):
            await store.closePdfDiscussion(documentId: docId)
        }
    }

    private func sendCurrentSlotMessage() async {
        switch slot {
        case .space:
            await store.sendSpaceDiscussionMessage()
        case .wopi(let docId):
            await store.sendWopiDiscussionMessage(documentId: docId)
        case .pdf(let docId):
            await store.sendPdfDiscussionMessage(documentId: docId)
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ClarityIconView(.navChats, size: 15, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                Text(discussion.title)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                Spacer()
                ClarityIconButton(
                    icon: .actionClose,
                    size: 13.5,
                    buttonSize: 26,
                    helpText: ClarityStrings.inspectorClose
                ) {
                    Task {
                        await closeCurrentSlot()
                    }
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s12)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            if discussion.isLoading && discussion.items.isEmpty {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading comments…")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if discussion.items.isEmpty {
                VStack(spacing: 6) {
                    Text("No comments yet")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Text("Start the discussion below.")
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(discussion.items, id: \.id) { item in
                                let isHighlighted = (discussion.highlightedMessageId == item.id)
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 7) {
                                        AvatarView(
                                            monogram: item.senderAvatarMonogram,
                                            colorIndex: item.senderAvatarColorIndex,
                                            avatarMxc: item.senderAvatarMxc,
                                            size: 20,
                                            store: store
                                        )
                                        Text(item.senderName ?? item.senderId)
                                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(formatCompactTimestamp(item.timestampMs))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    }
                                    RichMessageView(
                                        blocks: item.richBlocks,
                                        fallbackPlain: item.bodyPlain,
                                        fontSize: 13.0
                                    )
                                    .foregroundStyle(
                                        isHighlighted
                                            ? ClarityTokens.Colors.textPrimary
                                            : ClarityTokens.Colors.textSecondary
                                    )
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(
                                    isHighlighted
                                        ? ClarityTokens.Colors.accent.opacity(0.08)
                                        : ClarityTokens.Colors.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        .strokeBorder(
                                            isHighlighted ? ClarityTokens.Colors.accent : ClarityTokens.Colors.separator,
                                            lineWidth: isHighlighted ? 1.5 : 1
                                        )
                                )
                                .id(item.id)
                            }
                        }
                        .padding(ClarityTokens.Space.s12)
                    }
                    .onAppear {
                        if let target = discussion.highlightedMessageId {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }

            if discussion.canSend {
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                HStack(spacing: 8) {
                    TextField(
                        "Write a comment…",
                        text: Binding(
                            get: { currentDraftText },
                            set: { setDraftText($0) }
                        ),
                        axis: .vertical
                    )
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.secondary.font)
                    .lineLimit(1...4)
                    .onSubmit {
                        Task { await sendCurrentSlotMessage() }
                    }

                    Button {
                        Task { await sendCurrentSlotMessage() }
                    } label: {
                        ClarityIconView(.composerSend, size: 15, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .disabled(currentDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(ClarityTokens.Colors.surfaceRaised)
            }
        }
        .background(ClarityTokens.Colors.surfaceSidebar)
    }
}
