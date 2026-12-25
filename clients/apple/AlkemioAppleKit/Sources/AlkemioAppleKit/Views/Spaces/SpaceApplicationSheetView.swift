import AlkemioFFI
import SwiftUI

/// Native Space Membership Application Form Sheet (`SpaceDetail.applicationForm` + `applyToSpace`, `WP-M7-2b`).
///
/// CRITICAL CONTRACT:
/// - Submits `FfiSpaceApplicationAnswer` with the **verbatim** `question` string from `applicationForm`
///   (NEVER trims or mutates the `question` key sent to `server-go`!) and the exact `sortOrder: Double`.
public struct SpaceApplicationSheetView: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var answersBySortOrderKey: [String: String] = [:]

    public init(store: MessengerStore) {
        self.store = store
    }

    private var spaceDetail: FfiSpaceDetail? {
        store.activeSpaceDetail
    }

    private var sortedQuestions: [FfiSpaceApplicationQuestion] {
        (spaceDetail?.applicationForm?.questions ?? []).sorted { $0.sortOrder < $1.sortOrder }
    }

    private func answerKey(for question: FfiSpaceApplicationQuestion) -> String {
        "\(question.sortOrder)::\(question.question)"
    }

    private var canSubmit: Bool {
        guard !store.isSubmittingSpaceApplication else { return false }
        for q in sortedQuestions {
            let val = (answersBySortOrderKey[answerKey(for: q)] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if q.required && val.isEmpty {
                return false
            }
            if q.maxLength > 0 && (answersBySortOrderKey[answerKey(for: q)] ?? "").unicodeScalars.count > Int(q.maxLength) {
                return false
            }
        }
        return true
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ClarityIconView(.navSpaces, size: 16, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.accent)
                Text(ClarityStrings.spacesApplyToJoin)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                if let name = spaceDetail?.summary.displayName {
                    Text("· \(name)")
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(1)
                }
                Spacer()
                ClarityIconButton(icon: .actionClose, size: 14, buttonSize: 28, helpText: ClarityStrings.inspectorClose) {
                    store.showSpaceApplicationSheet = false
                    dismiss()
                }
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .frame(height: ClarityTokens.Layout.headerHeight)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                    if let desc = spaceDetail?.applicationForm?.description, !desc.isEmpty {
                        Text(desc)
                            .font(ClarityTokens.Typography.body.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ForEach(Array(sortedQuestions.enumerated()), id: \.offset) { _, q in
                        let key = answerKey(for: q)
                        let currentValue = answersBySortOrderKey[key] ?? ""
                        let scalarCount = currentValue.unicodeScalars.count
                        let isOverLimit = q.maxLength > 0 && scalarCount > Int(q.maxLength)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(q.question)
                                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if q.required {
                                    Text("*")
                                        .font(ClarityTokens.Typography.rowTitle.font.weight(.bold))
                                        .foregroundStyle(ClarityTokens.Colors.danger)
                                }
                                Spacer(minLength: 4)
                                if q.maxLength > 0 {
                                    Text("\(scalarCount) / \(q.maxLength)")
                                        .font(ClarityTokens.Typography.badge.font)
                                        .foregroundStyle(
                                            isOverLimit ? ClarityTokens.Colors.danger : ClarityTokens.Colors.textSecondary
                                        )
                                        .fixedSize()
                                }
                            }

                            if let explanation = q.explanation, !explanation.isEmpty {
                                Text(explanation)
                                    .font(ClarityTokens.Typography.caption.font)
                                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }

                            TextEditor(
                                text: Binding(
                                    get: { answersBySortOrderKey[key] ?? "" },
                                    set: { answersBySortOrderKey[key] = $0 }
                                )
                            )
                            .enableMacOSSpellAndGrammarChecking()
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 80)
                            .padding(8)
                            .background(
                                ClarityTokens.Colors.surfaceRaised,
                                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                                    .strokeBorder(
                                        isOverLimit ? ClarityTokens.Colors.danger : ClarityTokens.Colors.separator,
                                        lineWidth: 1
                                    )
                            )
                        }
                    }
                    if let appError = store.spaceApplicationError, !appError.isEmpty {
                        HStack(spacing: 8) {
                            ClarityIconView(.statusAlert, size: 14, lineWidth: 1.75)
                                .foregroundStyle(ClarityTokens.Colors.danger)
                            Text(appError)
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.danger)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(10)
                        .background(
                            ClarityTokens.Colors.danger.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        )
                    }
                }
                .padding(ClarityTokens.Space.s20)
            }

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            HStack {
                Spacer()
                Button {
                    Task { await submit() }
                } label: {
                    HStack(spacing: 6) {
                        if store.isSubmittingSpaceApplication {
                            ProgressView().controlSize(.small)
                        }
                        Text(ClarityStrings.spacesApplySubmit)
                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    }
                    .foregroundStyle(canSubmit ? ClarityTokens.Colors.textOnAccent : ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        canSubmit ? ClarityTokens.Colors.accent : ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(
                                canSubmit ? Color.clear : ClarityTokens.Colors.separator,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, ClarityTokens.Space.s16)
            .padding(.vertical, ClarityTokens.Space.s12)
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
        #endif
        .background(ClarityTokens.Colors.surfaceCanvas)
        .onAppear { store.spaceApplicationError = nil }
    }

    private func submit() async {
        guard let spaceId = spaceDetail?.summary.id else { return }
        let answers = Self.buildSubmissionAnswers(
            questions: sortedQuestions,
            rawValuesByKey: answersBySortOrderKey
        )
        if await store.submitSpaceApplication(spaceId: spaceId, answers: answers) {
            dismiss()
        }
    }

    /// Pure helper constructing `FfiSpaceApplicationAnswer` preserving verbatim `question` strings
    /// and exact `sortOrder: Double` values (never trims `question` keys!).
    public static func buildSubmissionAnswers(
        questions: [FfiSpaceApplicationQuestion],
        rawValuesByKey: [String: String]
    ) -> [FfiSpaceApplicationAnswer] {
        questions
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { q in
                let key = "\(q.sortOrder)::\(q.question)"
                return FfiSpaceApplicationAnswer(
                    question: q.question,
                    value: (rawValuesByKey[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                    sortOrder: q.sortOrder
                )
            }
    }
}
