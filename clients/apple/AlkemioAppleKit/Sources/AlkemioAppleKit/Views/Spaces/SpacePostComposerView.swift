import AlkemioFFI
import SwiftUI

/// Native Spaces Phase 2 Post / Response Composer & Edit Sheet (`WP-M7-2b`).
///
/// Supports:
/// - Creating new Posts & structured Responses across all 8 `FfiPostDraftKind` kinds
///   (`.text`, `.link`, `.memo`, `.whiteboard`, `.officeText`, `.officeSheet`, `.officeSlides`, `.officeDrawing`).
/// - Durable local draft autosave via `store.savePostDraftLocally(_:)` (NEVER auto-publishes!).
/// - Confirmed publish via `store.publishPostDraft(draftId:)`, disabling edits while `.publishing`
///   and surfacing inline error + `Retry publish` when `.failed`.
/// - Editing an existing Post (`editingPost != nil`) via `store.updateSpacePost(_:)`.
public struct SpacePostComposerView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var titleText: String = ""
    @State private var taglineText: String = ""
    @State private var bodyText: String = ""
    @State private var linkUrlText: String = ""
    @State private var selectedKind: FfiPostDraftKind = .text
    @State private var commentsEnabled: Bool = true
    @State private var notifyMembers: Bool = false
    @State private var didSeedFields: Bool = false
    @State private var savedBannerText: String? = nil

    public init(store: MessengerStore) {
        self.store = store
    }

    private var isEditMode: Bool {
        store.editingPostTarget != nil
    }

    private var isPublishing: Bool {
        store.isSubmittingPostAction || store.activePostComposerDraft?.publishState == .publishing
    }

    private var currentFailedError: String? {
        guard store.activePostComposerDraft?.publishState == .failed else { return nil }
        return store.activePostComposerDraft?.lastError ?? ClarityStrings.spacesDraftPublishFailed
    }

    private var canSubmit: Bool {
        let trimmedTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !isPublishing else { return false }
        if !isEditMode && selectedKind == .link {
            let trimmedUrl = linkUrlText.trimmingCharacters(in: .whitespacesAndNewlines)
            return !trimmedUrl.isEmpty
        }
        return true
    }

    public var body: some View {
        VStack(spacing: 0) {
            composerHeader
            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            if let failedErr = currentFailedError {
                HStack(spacing: 8) {
                    ClarityIconView(.statusAlert, size: 14, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.danger)
                    Text(failedErr)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, ClarityTokens.Space.s16)
                .padding(.vertical, 8)
                .background(ClarityTokens.Colors.danger.opacity(0.12))
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                    if !isEditMode {
                        kindPickerSection
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(ClarityStrings.spacesDraftTitlePlaceholder)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        TextField(ClarityStrings.spacesDraftTitlePlaceholder, text: $titleText)
                            .textFieldStyle(.plain)
                            .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .padding(10)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(ClarityStrings.spacesDraftTaglinePlaceholder)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        TextField(ClarityStrings.spacesDraftTaglinePlaceholder, text: $taglineText)
                            .textFieldStyle(.plain)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .padding(10)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                    }

                    if !isEditMode && selectedKind == .link {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(ClarityStrings.spacesCreateLinkPost)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            TextField(ClarityStrings.spacesDraftLinkPlaceholder, text: $linkUrlText)
                                .textFieldStyle(.plain)
                                .font(ClarityTokens.Typography.secondary.font)
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .padding(10)
                                .background(
                                    ClarityTokens.Colors.surfaceRaised,
                                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                )
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Body")
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        TextEditor(text: $bodyText)
                            .enableMacOSSpellAndGrammarChecking()
                            .font(ClarityTokens.Typography.body.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 130)
                            .padding(8)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(ClarityStrings.spacesComments, isOn: $commentsEnabled)
                            .font(ClarityTokens.Typography.secondary.font)
                        if !isEditMode {
                            Toggle(ClarityStrings.spacesDraftNotifyMembers, isOn: $notifyMembers)
                                .font(ClarityTokens.Typography.secondary.font)
                        }
                    }
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                }
                .padding(ClarityTokens.Space.s20)
                .disabled(isPublishing)
                .opacity(isPublishing ? 0.65 : 1.0)
            }

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
            composerFooter
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 520)
        #endif
        .interactiveDismissDisabled(isEditMode && hasUnsavedEdits)
        .background(ClarityTokens.Colors.surfaceCanvas)
        .onAppear { seedInitialFieldsIfNeeded() }
        .onChange(of: titleText) { _, _ in autosaveDraftIfApplicable() }
        .onChange(of: taglineText) { _, _ in autosaveDraftIfApplicable() }
        .onChange(of: bodyText) { _, _ in autosaveDraftIfApplicable() }
        .onChange(of: linkUrlText) { _, _ in autosaveDraftIfApplicable() }
        .onChange(of: selectedKind) { _, _ in autosaveDraftIfApplicable() }
        .onChange(of: commentsEnabled) { _, _ in autosaveDraftIfApplicable() }
        .onChange(of: notifyMembers) { _, _ in autosaveDraftIfApplicable() }
    }

    private var composerHeader: some View {
        HStack(spacing: 10) {
            ClarityIconView(
                isEditMode ? .messageEdit : PostDraftKindPresentation.icon(for: selectedKind),
                size: 16,
                lineWidth: 1.75
            )
            .foregroundStyle(ClarityTokens.Colors.accent)

            Text(headerTitle)
                .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textPrimary)

            if let savedBannerText, !isEditMode {
                Text(savedBannerText)
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
            }

            Spacer()

            ClarityIconButton(
                icon: .actionClose,
                size: 14,
                buttonSize: 28,
                helpText: ClarityStrings.inspectorClose
            ) {
                store.showPostComposerSheet = false
                dismiss()
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
    }

    private var headerTitle: String {
        if isEditMode {
            return ClarityStrings.spacesPostEdit
        }
        if store.activePostComposerDraft?.parentIsPost == true {
            return ClarityStrings.spacesAddResponse
        }
        if store.isPlatformForumActive {
            return ClarityStrings.spacesForumNewDiscussion
        }
        return ClarityStrings.spacesNewPost
    }

    private var kindPickerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ClarityStrings.spacesQuickCreate.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 108), spacing: 6)], spacing: 6) {
                ForEach(PostDraftKindPresentation.allCreatableKinds, id: \.self) { kind in
                    let isSelected = (selectedKind == kind)
                    Button {
                        selectedKind = kind
                    } label: {
                        HStack(spacing: 5) {
                            ClarityIconView(PostDraftKindPresentation.icon(for: kind), size: 13, lineWidth: 1.75)
                            Text(PostDraftKindPresentation.label(for: kind))
                                .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(isSelected ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        .background(
                            isSelected ? ClarityTokens.Colors.accent.opacity(0.12) : ClarityTokens.Colors.surfaceRaised,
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
            }
        }
    }

    private var composerFooter: some View {
        HStack(spacing: 10) {
            if !isEditMode, let draft = store.activePostComposerDraft {
                Button {
                    store.discardPostDraft(draftId: draft.id)
                    dismiss()
                } label: {
                    Text(ClarityStrings.spacesDraftDiscard)
                        .font(ClarityTokens.Typography.caption.font.weight(.medium))
                        .foregroundStyle(ClarityTokens.Colors.danger)
                }
                .buttonStyle(.plain)
                .disabled(isPublishing)
            }

            Spacer()

            if !isEditMode {
                Button {
                    saveDraftExplicitly()
                    store.showPostComposerSheet = false
                    dismiss()
                } label: {
                    Text(ClarityStrings.spacesDraftSave)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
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
                .disabled(isPublishing)
            }

            Button {
                Task { await handlePrimarySubmit() }
            } label: {
                HStack(spacing: 6) {
                    if isPublishing {
                        ProgressView().controlSize(.small)
                    }
                    Text(primarySubmitLabel)
                        .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                }
                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    canSubmit ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textTertiary,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .padding(.vertical, ClarityTokens.Space.s12)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private var hasUnsavedEdits: Bool {
        guard let post = store.editingPostTarget else { return false }
        return titleText != post.title
            || taglineText != (post.tagline ?? "")
            || bodyText != (post.description ?? "")
            || commentsEnabled != post.commentsEnabled
    }

    private var primarySubmitLabel: String {
        if isPublishing {
            return ClarityStrings.spacesDraftPublishing
        }
        if isEditMode {
            return "Save"
        }
        if store.activePostComposerDraft?.publishState == .failed {
            return ClarityStrings.spacesDraftRetryPublish
        }
        return ClarityStrings.spacesDraftPublish
    }

    private func seedInitialFieldsIfNeeded() {
        guard !didSeedFields else { return }
        didSeedFields = true
        if let post = store.editingPostTarget {
            titleText = post.title
            taglineText = post.tagline ?? ""
            bodyText = post.description ?? ""
            commentsEnabled = post.commentsEnabled
        } else if let draft = store.activePostComposerDraft {
            titleText = draft.title
            taglineText = draft.tagline ?? ""
            bodyText = draft.description ?? draft.initialMarkdown ?? ""
            linkUrlText = draft.linkUrl ?? ""
            selectedKind = draft.kind
            commentsEnabled = draft.commentsEnabled
            notifyMembers = draft.notifyMembers
        }
    }

    private func buildUpdatedDraft() -> FfiSpacePostDraft? {
        guard var draft = store.activePostComposerDraft else { return nil }
        draft.kind = selectedKind
        draft.title = titleText
        draft.tagline = taglineText.isEmpty ? nil : taglineText
        if selectedKind == .memo {
            draft.initialMarkdown = bodyText.isEmpty ? nil : bodyText
            draft.description = bodyText.isEmpty ? nil : bodyText
        } else {
            draft.description = bodyText.isEmpty ? nil : bodyText
            draft.initialMarkdown = nil
        }
        draft.linkUrl = selectedKind == .link && !linkUrlText.isEmpty ? linkUrlText : nil
        draft.commentsEnabled = commentsEnabled
        draft.notifyMembers = notifyMembers
        return draft
    }

    private func autosaveDraftIfApplicable() {
        guard didSeedFields, !isEditMode, !isPublishing, let draft = buildUpdatedDraft() else { return }
        let hasAnyContent = !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(draft.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !(draft.linkUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasAnyContent else { return }
        if store.savePostDraftLocally(draft) != nil {
            savedBannerText = ClarityStrings.spacesDraftSaved
        }
    }

    private func saveDraftExplicitly() {
        guard !isEditMode, !isPublishing, let draft = buildUpdatedDraft() else { return }
        if store.savePostDraftLocally(draft) != nil {
            savedBannerText = ClarityStrings.spacesDraftSaved
        }
    }

    private func handlePrimarySubmit() async {
        if let post = store.editingPostTarget {
            let trimmedTagline = taglineText.trimmingCharacters(in: .whitespacesAndNewlines)
            let hadTagline = !(post.tagline ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let taglinePayload: String? = trimmedTagline.isEmpty ? (hadTagline ? "" : nil) : taglineText

            let trimmedBody = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
            let hadBody = !(post.description ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let bodyPayload: String? = trimmedBody.isEmpty ? (hadBody ? "" : nil) : bodyText

            let req = FfiUpdatePostRequest(
                postId: post.id,
                displayName: titleText.trimmingCharacters(in: .whitespacesAndNewlines),
                tagline: taglinePayload,
                description: bodyPayload,
                tags: post.tags,
                commentsEnabled: commentsEnabled
            )
            if await store.updateSpacePost(req) != nil {
                dismiss()
            }
            return
        }
        guard !isPublishing, let draft = buildUpdatedDraft() else { return }
        guard let saved = store.savePostDraftLocally(draft) else { return }
        if await store.publishPostDraft(draftId: saved.id) != nil {
            dismiss()
        }
    }
}

/// Standalone `"New document"` creation sheet (`createStandaloneDocument`, `space.can.createDocument`).
public struct SpaceStandaloneDocumentSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var displayName: String = ""
    @State private var selectedKind: DocumentKind = .memo

    private let docKinds: [DocumentKind] = [
        .memo, .whiteboard, .officeText, .officeSheet, .officeSlides, .officeDrawing
    ]

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(ClarityStrings.spacesCreateOfficeDoc)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Spacer()
                ClarityIconButton(icon: .actionClose, size: 14, buttonSize: 28, helpText: ClarityStrings.inspectorClose) {
                    store.showStandaloneDocSheet = false
                    dismiss()
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                TextField(ClarityStrings.spacesDraftTitlePlaceholder, text: $displayName)
                    .textFieldStyle(.plain)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .padding(10)
                    .background(
                        ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: 8)], spacing: 8) {
                    ForEach(docKinds, id: \.self) { kind in
                        let isSelected = (selectedKind == kind)
                        Button {
                            selectedKind = kind
                        } label: {
                            HStack(spacing: 6) {
                                ClarityIconView(SpaceDocumentPresentation.icon(for: kind), size: 14, lineWidth: 1.75)
                                Text(SpaceDocumentPresentation.label(for: kind))
                                    .font(ClarityTokens.Typography.caption.font.weight(isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isSelected ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? ClarityTokens.Colors.accent.opacity(0.12) : ClarityTokens.Colors.surfaceRaised,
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
                }

                Spacer()

                HStack {
                    Spacer()
                    Button {
                        guard let parentId = store.activeSpaceLensId else { return }
                        Task {
                            if await store.createStandaloneSpaceDocument(
                                parentId: parentId,
                                displayName: displayName,
                                docType: selectedKind
                            ) != nil {
                                dismiss()
                            }
                        }
                    } label: {
                        Text(ClarityStrings.spacesQuickCreate)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? ClarityTokens.Colors.textTertiary
                                    : ClarityTokens.Colors.accent,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isSubmittingPostAction)
                }
            }
            .padding(ClarityTokens.Space.s20)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
        .background(ClarityTokens.Colors.surfaceCanvas)
    }
}
