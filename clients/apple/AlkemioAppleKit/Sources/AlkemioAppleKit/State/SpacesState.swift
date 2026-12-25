import AlkemioFFI
import Foundation

/// Scope filter pills inside a Space Lens Working List (`WP-M7-1e`, §3).
/// Note: `Needs you (n)` is rendered as a dedicated deduplicated band above `This stage`,
/// never as a scope chip.
public enum SpaceWorkingScope: String, CaseIterable, Identifiable, Sendable {
    case all
    case posts
    case docs
    case updates

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return ClarityStrings.spacesScopeAll
        case .posts: return ClarityStrings.spacesScopePosts
        case .docs: return ClarityStrings.spacesScopeDocs
        case .updates: return ClarityStrings.spacesScopeUpdates
        }
    }
}

/// Scoped search scope selector (`WP-M7-2b`).
public enum SpaceSearchScope: String, CaseIterable, Identifiable, Sendable {
    case currentSpace
    case currentStage
    case allAlkemio

    public var id: String { rawValue }
}

/// Pure label/category helpers for `FfiPostDraftKind` (`WP-M7-2b`).
public enum PostDraftKindPresentation {
    public static let allCreatableKinds: [FfiPostDraftKind] = [
        .text,
        .link,
        .memo,
        .whiteboard,
        .officeText,
        .officeSheet,
        .officeSlides,
        .officeDrawing,
    ]

    public static func label(for kind: FfiPostDraftKind) -> String {
        switch kind {
        case .text: return ClarityStrings.spacesCreateTextPost
        case .link: return ClarityStrings.spacesCreateLinkPost
        case .memo: return ClarityStrings.spacesCreateMemo
        case .whiteboard: return ClarityStrings.spacesCreateWhiteboard
        case .officeText: return ClarityStrings.spacesCreateOfficeDoc
        case .officeSheet: return ClarityStrings.spacesCreateOfficeSheet
        case .officeSlides: return ClarityStrings.spacesCreateOfficeSlides
        case .officeDrawing: return ClarityStrings.officeTypeDrawing
        }
    }

    public static func icon(for kind: FfiPostDraftKind) -> ClarityIcon {
        switch kind {
        case .text: return .messageEdit
        case .link: return .messageLink
        case .memo: return .docMemo
        case .whiteboard: return .docWhiteboard
        case .officeText: return .docOfficeText
        case .officeSheet: return .docOfficeSheet
        case .officeSlides: return .docOfficeSlides
        case .officeDrawing: return .docOfficeDrawing
        }
    }

    public static func documentKind(for kind: FfiPostDraftKind) -> DocumentKind? {
        switch kind {
        case .text, .link: return nil
        case .memo: return .memo
        case .whiteboard: return .whiteboard
        case .officeText: return .officeText
        case .officeSheet: return .officeSheet
        case .officeSlides: return .officeSlides
        case .officeDrawing: return .officeDrawing
        }
    }
}

/// Queued replacement iOS `.fullScreenCover` target presented immediately upon the prior cover's
/// `onDismiss` callback (event-driven, zero sleep/race).
public enum PendingMobileDocumentCover: Equatable, Sendable {
    case memo(String)
    case whiteboard(String)
    case wopi(String)
    case pdf(String)
}

/// Compact single-line Return Strip target when drilled deep from a conversation or post.
public struct SpaceReturnTarget: Equatable, Sendable {
    public let title: String
    public let spaceId: String?
    public let postId: String?
    public let roomId: String?

    public init(
        title: String,
        spaceId: String? = nil,
        postId: String? = nil,
        roomId: String? = nil
    ) {
        self.title = title
        self.spaceId = spaceId
        self.postId = postId
        self.roomId = roomId
    }
}

/// Attached Discussion / Comments / Updates room context bound to the active Space object
/// (Post, Response, Updates scope, or popped-out WOPI / PDF Document window).
/// Named `RoomInterest` slot ownership lives in Rust (`setRoomInterestSlot` / `clearAllRoomInterestSlots`).
public struct SpaceDiscussionContext: Equatable, Sendable {
    public let roomId: String
    public let roomKind: FfiRoomKind
    public let title: String
    public var items: [FfiTimelineItem]
    public var highlightedMessageId: String?
    public var draftText: String
    public var canSend: Bool
    public var isLoading: Bool
    public var errorMessage: String?

    public init(
        roomId: String,
        roomKind: FfiRoomKind,
        title: String,
        items: [FfiTimelineItem] = [],
        highlightedMessageId: String? = nil,
        draftText: String = "",
        canSend: Bool = true,
        isLoading: Bool = false,
        errorMessage: String? = nil
    ) {
        self.roomId = roomId
        self.roomKind = roomKind
        self.title = title
        self.items = items
        self.highlightedMessageId = highlightedMessageId
        self.draftText = draftText
        self.canSend = canSend
        self.isLoading = isLoading
        self.errorMessage = errorMessage
    }
}

/// Pure, unit-testable poll choice selection delegating min/max/hint evaluation to Rust
/// (`evaluatePollSelection`) with an explicit `Submit` button (NEVER auto-votes on tap).
public struct SpacePollSelectionState: Equatable, Sendable {
    public var selectedOptionIds: [String]

    public init(selectedOptionIds: [String] = []) {
        self.selectedOptionIds = selectedOptionIds
    }

    public mutating func toggleOption(_ optionId: String, poll: FfiPollContentView) {
        guard poll.status == .open else { return }
        if !poll.allowsMultiple {
            if selectedOptionIds == [optionId] && poll.minChoices == 0 {
                selectedOptionIds = []
            } else {
                selectedOptionIds = [optionId]
            }
            return
        }
        if let idx = selectedOptionIds.firstIndex(of: optionId) {
            selectedOptionIds.remove(at: idx)
        } else if poll.maxChoices == 0 || selectedOptionIds.count < Int(poll.maxChoices) {
            // `maxChoices == 0` means unlimited multi-select choices.
            selectedOptionIds.append(optionId)
        }
    }

    public func canSubmit(poll: FfiPollContentView) -> Bool {
        guard poll.status == .open else { return false }
        let eval = evaluatePollSelection(
            minChoices: poll.minChoices,
            maxChoices: poll.maxChoices,
            allowsMultiple: poll.allowsMultiple,
            selectedCount: UInt32(selectedOptionIds.count)
        )
        return eval.canSubmit && Set(selectedOptionIds) != Set(poll.myVotes)
    }

    /// Human-readable selection hint derived from Rust `evaluatePollSelection` and generated `ClarityStrings`.
    public static func choiceHint(for poll: FfiPollContentView) -> String {
        let eval = evaluatePollSelection(
            minChoices: poll.minChoices,
            maxChoices: poll.maxChoices,
            allowsMultiple: poll.allowsMultiple,
            selectedCount: 0
        )
        switch eval.hintKind {
        case .exactOne:
            return ClarityStrings.spacesPollChooseOne
        case .exactCount:
            return ClarityStrings.format(
                ClarityStrings.spacesPollChooseExact,
                ["count": "\(eval.effectiveMin)"]
            )
        case .range:
            return ClarityStrings.format(
                ClarityStrings.spacesPollChooseRange,
                ["min": "\(eval.effectiveMin)", "max": "\(eval.effectiveMax)"]
            )
        case .atLeast:
            return ClarityStrings.format(
                ClarityStrings.spacesPollChooseAtLeast,
                ["min": "\(eval.effectiveMin)"]
            )
        }
    }
}

/// Pure, unit-testable formatter for Rust-grouped Activity Briefing cards (`WP-M7-1d` / `WP-M7-1e`).
public enum ActivityBriefingGroupFormatter {
    /// Subject-first work title for Line 1 of a collapsed Activity card (`§3.4`).
    public static func workTitle(for group: FfiActivityBriefingGroup, fallbackTitle: String? = nil) -> String {
        if let t = group.targetTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            return t
        }
        if let f = fallbackTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty {
            return f
        }
        return ClarityStrings.navActivity
    }

    /// Subject-first reason / excerpt for Line 2 of a collapsed Activity card (`§3.4`).
    /// Follows Rust `reasonKind` priority: mention -> reply -> commentsOnResponse -> latestUpdate.
    public static func reasonText(for group: FfiActivityBriefingGroup, fallbackBody: String? = nil) -> String {
        let actor = (group.reasonActor?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? group.actorNames.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            ?? "Someone"
        let excerpt = (group.reasonExcerpt?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? (fallbackBody?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? ""

        switch group.reasonKind {
        case .mention:
            return ClarityStrings.format(
                ClarityStrings.activityGroupReasonMentioned,
                ["actor": actor, "excerpt": excerpt]
            )
        case .reply:
            return ClarityStrings.format(
                ClarityStrings.activityGroupReasonReplied,
                ["actor": actor, "excerpt": excerpt]
            )
        case .commentsOnResponse:
            return ClarityStrings.format(
                ClarityStrings.activityGroupReasonCommentsOnResponse,
                ["count": "\(group.totalCount)"]
            )
        case .latestUpdate, .none:
            if !excerpt.isEmpty {
                return ClarityStrings.format(
                    ClarityStrings.activityGroupReasonLatest,
                    ["actor": actor, "excerpt": excerpt]
                )
            }
            return actor
        }
    }

    /// Quiet header subtitle: `"Since yesterday · 1 Space"` / `"Since yesterday · N Spaces"` (`§3.4`).
    public static func sinceSubtitle(
        distinctSpaceCount: UInt32,
        sinceLabel: String = ClarityStrings.activitySinceYesterday
    ) -> String {
        if distinctSpaceCount == 1 {
            return ClarityStrings.format(
                ClarityStrings.activitySinceSpacesOne,
                ["since": sinceLabel]
            )
        }
        return ClarityStrings.format(
            ClarityStrings.activitySinceSpacesMany,
            ["since": sinceLabel, "count": "\(distinctSpaceCount)"]
        )
    }

    /// Primary navigation CTA label: `"Open in <Space>"` when real Space name is known,
    /// `"Open in Space"` when unknown — NEVER generic `"Spaces"`.
    public static func openInSpaceLabel(spaceName: String?) -> String {
        if let name = spaceName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return ClarityStrings.format(ClarityStrings.activityOpenInNamedSpace, ["space": name])
        }
        return ClarityStrings.spacesOpenInSpace
    }

    public static func summary(for group: FfiActivityBriefingGroup) -> String {
        let count = "\(group.totalCount)"
        let target = (group.targetTitle?.isEmpty == false ? group.targetTitle : nil)
            ?? ClarityStrings.spacesTitle
        let actors = group.actorNames.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        switch actors.count {
        case 0:
            return ClarityStrings.format(
                ClarityStrings.activityGroupSummarySingleActor,
                ["first": "Someone", "count": count, "target": target]
            )
        case 1:
            return ClarityStrings.format(
                ClarityStrings.activityGroupSummarySingleActor,
                ["first": actors[0], "count": count, "target": target]
            )
        case 2:
            return ClarityStrings.format(
                ClarityStrings.activityGroupSummaryTwo,
                ["first": actors[0], "second": actors[1], "count": count, "target": target]
            )
        case 3:
            return ClarityStrings.format(
                ClarityStrings.activityGroupSummaryThree,
                ["first": actors[0], "second": actors[1], "count": count, "target": target]
            )
        default:
            return ClarityStrings.format(
                ClarityStrings.activityGroupSummaryMany,
                [
                    "first": actors[0],
                    "second": actors[1],
                    "others": "\(actors.count - 2)",
                    "count": count,
                    "target": target,
                ]
            )
        }
    }
}

/// Pure, unit-testable sectioning, grouping & Queue Reader helper for the Actionable Finite
/// Activity Briefing, delegating classification and reply grouping directly to Rust FFI
/// (`classifyActivityBriefingSection` & `groupActivityBriefingItems`).
public struct ActivityBriefingSectioning: Equatable, Sendable {
    public let needsYou: [FfiAlkemioNotificationItem]
    public let moved: [FfiAlkemioNotificationItem]
    public let stillOpen: [FfiAlkemioNotificationItem]
    public let earlier: [FfiAlkemioNotificationItem]

    public let needsYouGroups: [FfiActivityBriefingGroup]
    public let movedGroups: [FfiActivityBriefingGroup]
    public let stillOpenGroups: [FfiActivityBriefingGroup]
    public let earlierGroups: [FfiActivityBriefingGroup]
    public let summary: FfiActivityBriefingSummary

    public init(
        items: [FfiAlkemioNotificationItem],
        respondedRequestIds: Set<String> = [],
        votedPollPostIds: Set<String> = [],
        completedQueueItemIds: Set<String> = []
    ) {
        var needsYou: [FfiAlkemioNotificationItem] = []
        var moved: [FfiAlkemioNotificationItem] = []
        var stillOpen: [FfiAlkemioNotificationItem] = []
        var earlier: [FfiAlkemioNotificationItem] = []

        let answeredArr = Array(respondedRequestIds)
        let votedArr = Array(votedPollPostIds)
        let completedArr = Array(completedQueueItemIds)

        for item in items {
            let section = classifyActivityBriefingSection(
                item: item,
                answeredRequestIds: answeredArr,
                votedPollPostIds: votedArr,
                completedQueueItemIds: completedArr
            )
            switch section {
            case .needsYou:
                needsYou.append(item)
            case .moved:
                moved.append(item)
            case .stillOpen:
                stillOpen.append(item)
            case .earlier:
                earlier.append(item)
            }
        }
        self.needsYou = needsYou
        self.moved = moved
        self.stillOpen = stillOpen
        self.earlier = earlier

        let allGroups = groupActivityBriefingItems(
            items: items,
            answeredRequestIds: answeredArr,
            votedPollPostIds: votedArr,
            completedQueueItemIds: completedArr
        )
        var nyGroups: [FfiActivityBriefingGroup] = []
        var mvGroups: [FfiActivityBriefingGroup] = []
        var soGroups: [FfiActivityBriefingGroup] = []
        var erGroups: [FfiActivityBriefingGroup] = []
        for g in allGroups {
            switch g.section {
            case .needsYou: nyGroups.append(g)
            case .moved: mvGroups.append(g)
            case .stillOpen: soGroups.append(g)
            case .earlier: erGroups.append(g)
            }
        }
        self.needsYouGroups = nyGroups
        self.movedGroups = mvGroups
        self.stillOpenGroups = soGroups
        self.earlierGroups = erGroups
        self.summary = summarizeActivityBriefing(
            items: items,
            answeredRequestIds: answeredArr,
            votedPollPostIds: votedArr,
            completedQueueItemIds: completedArr
        )
    }

    /// Returns `(1-based index, total)` if `notificationId` is in the `Needs you` queue.
    public func queuePosition(for notificationId: String) -> (index: Int, total: Int)? {
        guard let idx = needsYou.firstIndex(where: { $0.id == notificationId }) else {
            return nil
        }
        return (index: idx + 1, total: needsYou.count)
    }

    /// Returns the next `Needs you` notification ID after `currentId`, or `nil` when finished.
    public func nextNeedsYouId(after currentId: String) -> String? {
        guard let idx = needsYou.firstIndex(where: { $0.id == currentId }) else {
            return needsYou.first?.id
        }
        let nextIdx = idx + 1
        return nextIdx < needsYou.count ? needsYou[nextIdx].id : nil
    }
}
