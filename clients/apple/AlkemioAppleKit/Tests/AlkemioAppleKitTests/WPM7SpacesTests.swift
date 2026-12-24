import AlkemioFFI
import Foundation
import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import AlkemioAppleKit

#if os(macOS)
import AppKit
#endif

/// Unit, Concurrency & Visual QA tests for `WP-M7-1b` (Spaces Switcher, Scoped Space Lens,
/// Polls & Review Mode, On-Demand `RoomInterest`, Actionable Activity Briefing, and Isolated WOPI).
final class WPM7SpacesTests: XCTestCase {

    // MARK: - Pure Policy & State Unit Tests

    func testPollSelectionEnforcesSingleMultiAndUnlimitedMaxZeroWithoutAutoSubmit() {
        let singlePoll = FfiPollContentView(
            question: "Single?",
            status: .open,
            deadlineMs: nil,
            options: [],
            totalVotes: 0,
            myVotes: [],
            allowsMultiple: false,
            minChoices: 1,
            maxChoices: 1
        )
        var single = SpacePollSelectionState()
        XCTAssertFalse(single.canSubmit(poll: singlePoll))
        single.toggleOption("opt-a", poll: singlePoll)
        XCTAssertEqual(single.selectedOptionIds, ["opt-a"])
        XCTAssertTrue(single.canSubmit(poll: singlePoll))
        single.toggleOption("opt-b", poll: singlePoll)
        XCTAssertEqual(single.selectedOptionIds, ["opt-b"])
        XCTAssertTrue(single.canSubmit(poll: singlePoll))

        let boundedMultiPoll = FfiPollContentView(
            question: "Bounded Multi?",
            status: .open,
            deadlineMs: nil,
            options: [],
            totalVotes: 0,
            myVotes: [],
            allowsMultiple: true,
            minChoices: 2,
            maxChoices: 2
        )
        var multi = SpacePollSelectionState()
        multi.toggleOption("opt-1", poll: boundedMultiPoll)
        XCTAssertFalse(multi.canSubmit(poll: boundedMultiPoll), "Requires at least minChoices (2)")
        multi.toggleOption("opt-2", poll: boundedMultiPoll)
        XCTAssertTrue(multi.canSubmit(poll: boundedMultiPoll))
        multi.toggleOption("opt-3", poll: boundedMultiPoll)
        XCTAssertEqual(multi.selectedOptionIds, ["opt-1", "opt-2"], "Bounded maxChoices=2 caps at 2")

        // maxChoices == 0 means UNLIMITED choices!
        let unlimitedMin2Poll = FfiPollContentView(
            question: "Unlimited (min 2)?",
            status: .open,
            deadlineMs: nil,
            options: [],
            totalVotes: 0,
            myVotes: [],
            allowsMultiple: true,
            minChoices: 2,
            maxChoices: 0
        )
        var unlimited = SpacePollSelectionState()
        unlimited.toggleOption("a", poll: unlimitedMin2Poll)
        XCTAssertFalse(unlimited.canSubmit(poll: unlimitedMin2Poll))
        unlimited.toggleOption("b", poll: unlimitedMin2Poll)
        XCTAssertTrue(unlimited.canSubmit(poll: unlimitedMin2Poll))
        unlimited.toggleOption("c", poll: unlimitedMin2Poll)
        unlimited.toggleOption("d", poll: unlimitedMin2Poll)
        XCTAssertEqual(unlimited.selectedOptionIds, ["a", "b", "c", "d"])
        XCTAssertTrue(unlimited.canSubmit(poll: unlimitedMin2Poll))
        XCTAssertEqual(SpacePollSelectionState.choiceHint(for: unlimitedMin2Poll), "Choose at least 2")

        let unlimitedMin1Poll = FfiPollContentView(
            question: "Unlimited (min 1)?",
            status: .open,
            deadlineMs: nil,
            options: [],
            totalVotes: 0,
            myVotes: [],
            allowsMultiple: true,
            minChoices: 1,
            maxChoices: 0
        )
        var u1 = SpacePollSelectionState()
        u1.toggleOption("x", poll: unlimitedMin1Poll)
        u1.toggleOption("y", poll: unlimitedMin1Poll)
        u1.toggleOption("z", poll: unlimitedMin1Poll)
        XCTAssertEqual(u1.selectedOptionIds.count, 3)
        XCTAssertTrue(u1.canSubmit(poll: unlimitedMin1Poll))
        XCTAssertEqual(
            SpacePollSelectionState.choiceHint(for: unlimitedMin1Poll),
            ClarityStrings.format(ClarityStrings.spacesPollChooseAtLeast, ["min": "1"])
        )
    }

    func testRustWopiNavigationRefreshRetryAndSafeBrowserUrlPolicies() {
        let editorUrl = "https://office.alkem.io:8443/browser/dist/cool.html?WOPISrc=abc&access_token=SECRET"

        XCTAssertEqual(
            evaluateWopiNavigation(
                editorUrl: editorUrl,
                targetUrl: "https://office.alkem.io:8443/cool/ws/session",
                isMainFrame: true,
                isUserInitiated: false
            ),
            .allowInFrame
        )
        XCTAssertEqual(
            evaluateWopiNavigation(
                editorUrl: editorUrl,
                targetUrl: "about:blank",
                isMainFrame: true,
                isUserInitiated: false
            ),
            .allowInFrame
        )
        XCTAssertEqual(
            evaluateWopiNavigation(
                editorUrl: editorUrl,
                targetUrl: "https://user:pass@office.alkem.io:8443/cool.html",
                isMainFrame: true,
                isUserInitiated: true
            ),
            .block
        )
        XCTAssertEqual(
            evaluateWopiNavigation(
                editorUrl: editorUrl,
                targetUrl: "https://example.org/docs",
                isMainFrame: true,
                isUserInitiated: true
            ),
            .openExternalBrowser
        )
        XCTAssertEqual(
            evaluateWopiNavigation(
                editorUrl: editorUrl,
                targetUrl: "https://example.org/docs",
                isMainFrame: true,
                isUserInitiated: false
            ),
            .block
        )
        XCTAssertEqual(
            evaluateWopiNavigation(
                editorUrl: editorUrl,
                targetUrl: "https://example.org/docs",
                isMainFrame: false,
                isUserInitiated: true
            ),
            .block
        )
        for raw in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,<h1>hi</h1>"] {
            XCTAssertEqual(
                evaluateWopiNavigation(
                    editorUrl: editorUrl,
                    targetUrl: raw,
                    isMainFrame: true,
                    isUserInitiated: true
                ),
                .block
            )
        }

        // Rust 20-minute lead refresh (half remaining inside lead, nil when <= 2 min or expired)
        let nowMs: Int64 = 1_000_000
        XCTAssertEqual(
            computeWopiRefreshDelayMs(expiresAtMs: nowMs + 3_600_000, nowMs: nowMs),
            2_400_000
        )
        XCTAssertEqual(
            computeWopiRefreshDelayMs(expiresAtMs: nowMs + 300_000, nowMs: nowMs),
            150_000
        )
        XCTAssertNil(computeWopiRefreshDelayMs(expiresAtMs: nowMs + 60_000, nowMs: nowMs))
        XCTAssertNil(computeWopiRefreshDelayMs(expiresAtMs: 0, nowMs: nowMs))
        XCTAssertNotNil(computeWopiRetryDelayMs(expiresAtMs: nowMs + 300_000, nowMs: nowMs))
        XCTAssertNil(computeWopiRetryDelayMs(expiresAtMs: nowMs - 1000, nowMs: nowMs))

        // safeWopiBrowserUrl NEVER leaks editorUrl with token
        XCTAssertEqual(
            safeWopiBrowserUrl(
                canonicalWebUrl: "https://alkem.io/hub/climate/docs/1",
                editorUrl: editorUrl
            ),
            "https://alkem.io/hub/climate/docs/1"
        )
        XCTAssertNil(safeWopiBrowserUrl(canonicalWebUrl: nil, editorUrl: editorUrl))
        XCTAssertNil(safeWopiBrowserUrl(canonicalWebUrl: editorUrl, editorUrl: editorUrl))
    }

    func testRustActivityBriefingSectioningAndInvitationActionGating() {
        let req1 = "11111111-1111-1111-1111-111111111111"
        let reqOpen = "22222222-2222-2222-2222-222222222222"
        let space1 = "33333333-3333-3333-3333-333333333333"
        let id1 = "44444444-4444-4444-4444-444444444444"
        let id2 = "55555555-5555-5555-5555-555555555555"
        let id3 = "66666666-6666-6666-6666-666666666666"
        let id4 = "77777777-7777-7777-7777-777777777777"

        let invAction1 = FfiInvitationAction(
            requestId: req1,
            spaceId: space1,
            acceptEvent: "ACCEPT",
            rejectEvent: "REJECT"
        )
        let invActionOpen = FfiInvitationAction(
            requestId: reqOpen,
            spaceId: space1,
            acceptEvent: "ACCEPT",
            rejectEvent: "REJECT"
        )

        let invReceived = makeNotification(
            id: id1,
            category: "INVITATION",
            kind: "invitation_received",
            isRead: false,
            spaceId: space1,
            requestId: req1,
            invitationAction: invAction1
        )
        let adminSpaceResp = makeNotification(
            id: id2,
            category: "INVITATION",
            kind: "space_admin_community_invitation_response",
            isRead: false,
            spaceId: space1,
            requestId: "88888888-8888-8888-8888-888888888888",
            invitationAction: nil
        )
        let readOpenInvite = makeNotification(
            id: id3,
            category: "INVITATION",
            kind: "invitation_received",
            isRead: true,
            spaceId: space1,
            requestId: reqOpen,
            invitationAction: invActionOpen
        )
        let mention = makeNotification(
            id: id4,
            category: "MENTION",
            kind: "comment_mention",
            isRead: false
        )

        let before = ActivityBriefingSectioning(items: [invReceived, adminSpaceResp, mention, readOpenInvite])
        XCTAssertEqual(before.needsYou.map(\.id), [id1, id4])
        XCTAssertEqual(before.moved.map(\.id), [id2])
        XCTAssertEqual(before.stillOpen.map(\.id), [id3])

        let after = ActivityBriefingSectioning(
            items: [invReceived, readOpenInvite],
            respondedRequestIds: [req1, reqOpen]
        )
        XCTAssertTrue(after.needsYou.isEmpty)
        XCTAssertTrue(after.stillOpen.isEmpty)
        XCTAssertEqual(after.moved.map(\.id), [id1])
        XCTAssertEqual(after.earlier.map(\.id), [id3])
    }

    // MARK: - AsyncGate Concurrency & Lifecycle Tests (Opus #2, #3, #4, #6, #7, #8)

    @MainActor
    func testRapidDiscussionSwitchReleasesStaleMidFlightLeaseViaAsyncGate() async {
        let mock = SpacesMockClient()
        let gateR1 = AsyncGate()
        mock.acquireGatesByRoomId["room-r1"] = gateR1

        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        let taskR1 = Task { @MainActor in
            await store.openSpaceDiscussion(roomId: "room-r1", kind: .comments, title: "R1")
        }
        await gateR1.waitUntilEntered()

        // While R1's setRoomInterestSlot is suspended mid-flight, switch to R2!
        await store.openSpaceDiscussion(roomId: "room-r2", kind: .comments, title: "R2")
        XCTAssertEqual(store.spaceDiscussion?.roomId, "room-r2")

        // Now let R1's stale setRoomInterestSlot finish — active drawer must remain R2!
        await gateR1.release()
        await taskR1.value

        XCTAssertEqual(store.spaceDiscussion?.roomId, "room-r2", "Stale R1 must not hijack active R2 drawer")
        XCTAssertEqual(mock.slotUpdates.last?.slot, "main")
        XCTAssertEqual(mock.slotUpdates.last?.roomId, "room-r2")
    }

    @MainActor
    func testLoadMoreResetOnSpaceSwitchAndStageSwitchEpochGuardViaAsyncGate() async {
        let mock = SpacesMockClient()
        mock.enablePagination = true
        let loadMoreGate = AsyncGate()
        mock.listPostsGatesByCursor["cursor-page-2"] = loadMoreGate

        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        await store.selectSpaceLens("space-1")
        XCTAssertTrue(store.activeSpacePostsHasMore)

        let loadMoreTask = Task { @MainActor in
            await store.loadMoreSpacePosts()
        }
        await loadMoreGate.waitUntilEntered()
        XCTAssertTrue(store.isLoadingMoreSpacePosts)

        // Opus #2: switching Spaces mid-Load-More resets `isLoadingMoreSpacePosts` immediately!
        await store.selectSpaceLens("space-2")
        XCTAssertFalse(store.isLoadingMoreSpacePosts, "Must not stay stuck disabled after Space switch")
        await loadMoreGate.release()
        await loadMoreTask.value
        XCTAssertFalse(store.activeSpacePosts.contains(where: { $0.id == "post-page-2" }), "Stale page-2 must be dropped")

        // Opus #3: overlapping setSpaceStage calls guarded by spacePostsEpoch with distinct posts per stage
        let stage1Gate = AsyncGate()
        mock.listPostsGatesByStage["stage-1"] = stage1Gate
        let stage1Task = Task { @MainActor in
            await store.setSpaceStage("stage-1")
        }
        await stage1Gate.waitUntilEntered()
        await store.setSpaceStage("stage-2")
        XCTAssertEqual(store.activeSpaceStageId, "stage-2")
        XCTAssertEqual(store.activeSpacePosts.map(\.id), ["post-stage-2"])

        // Let stale stage-1 resolve -> must NOT overwrite stage-2's posts!
        await stage1Gate.release()
        await stage1Task.value
        XCTAssertEqual(store.activeSpaceStageId, "stage-2")
        XCTAssertEqual(store.activeSpacePosts.map(\.id), ["post-stage-2"], "Stale stage-1 posts must be dropped")

        // Also verify switching stage while loadMoreSpacePosts() is in flight resets isLoadingMoreSpacePosts
        let stageLoadGate = AsyncGate()
        mock.listPostsGatesByCursor["cursor-stage-2"] = stageLoadGate
        let stageMoreTask = Task { @MainActor in
            await store.loadMoreSpacePosts()
        }
        await stageLoadGate.waitUntilEntered()
        XCTAssertTrue(store.isLoadingMoreSpacePosts)
        mock.listPostsGatesByStage.removeValue(forKey: "stage-1")
        await store.setSpaceStage("stage-1")
        XCTAssertFalse(store.isLoadingMoreSpacePosts, "Stage switch must reset isLoadingMoreSpacePosts immediately")
        await stageLoadGate.release()
        await stageMoreTask.value
        XCTAssertEqual(store.activeSpacePosts.map(\.id), ["post-stage-1"])
    }

    @MainActor
    func testSpacesSwitcherPinningPostSwitchAndSectionSwitchReleaseSlots() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        await store.loadSpaces(refreshRemote: true)
        XCTAssertEqual(store.spaces.count, 2)
        XCTAssertEqual(store.pinnedSpaces.map(\.id), ["space-1"])

        await store.selectSpaceLens("space-1")
        XCTAssertTrue(store.showSpaceWelcomeSheet)
        store.dismissSpaceWelcome(spaceId: "space-1")
        XCTAssertFalse(store.showSpaceWelcomeSheet)

        store.togglePinSpace("space-1")
        XCTAssertEqual(store.activeSpaceSummary?.isPinnedLocal, false)
        store.togglePinSpace("space-1")
        XCTAssertEqual(store.activeSpaceSummary?.isPinnedLocal, true)

        await store.openSpaceDiscussion(roomId: "room-comments-1", kind: .comments, title: "Q3 Poll")
        XCTAssertEqual(mock.activeSlots["main"], "room-comments-1")
        store.selectSpacePost("post-doc")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(store.spaceDiscussion)
        XCTAssertNil(mock.activeSlots["main"], "Switching post must clear main RoomInterest slot")

        await store.openSpaceDiscussion(roomId: "room-comments-2", kind: .comments, title: "Playbooks")
        XCTAssertEqual(mock.activeSlots["main"], "room-comments-2")
        store.selectNavSection(.chats)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(store.spaceDiscussion)
        XCTAssertNil(mock.activeSlots["main"], "Switching nav section must clear main RoomInterest slot")
    }

    @MainActor
    func testCursorPaginationAppendsSpacePostsAndResponses() async {
        let mock = SpacesMockClient()
        mock.enablePagination = true
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        await store.selectSpaceLens("space-1")
        XCTAssertEqual(store.activeSpacePosts.count, 2)
        XCTAssertTrue(store.activeSpacePostsHasMore)
        XCTAssertEqual(store.activeSpacePostsEndCursor, "cursor-page-2")

        await store.loadMoreSpacePosts()
        XCTAssertEqual(store.activeSpacePosts.count, 3)
        XCTAssertFalse(store.activeSpacePostsHasMore)
        XCTAssertEqual(store.activeSpacePosts.last?.id, "post-page-2")

        await store.openReviewMode(for: store.activeSpacePosts[1])
        XCTAssertEqual(store.reviewResponses.count, 1)
        XCTAssertTrue(store.reviewResponsesHasMore)
        await store.loadMoreReviewResponses()
        XCTAssertEqual(store.reviewResponses.count, 2)
        XCTAssertFalse(store.reviewResponsesHasMore)
    }

    @MainActor
    func testNotificationInvitationRejectUsesServerGoVerbAndMarksResponded() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        let action = FfiInvitationAction(
            requestId: "req-42",
            spaceId: "space-1",
            acceptEvent: "ACCEPT",
            rejectEvent: "REJECT"
        )
        await store.respondToActivityInvitation(
            notificationId: "notif-inv",
            action: action,
            accept: false
        )
        XCTAssertEqual(mock.membershipResponses.last?.requestId, "req-42")
        XCTAssertEqual(mock.membershipResponses.last?.event, "REJECT", "Must send exact FfiInvitationAction.rejectEvent")
        XCTAssertTrue(store.respondedRequestIds.contains("req-42"))
    }

    @MainActor
    func testWopiCanonicalWebUrlAndSafeBackgroundRefresh() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        var openedWindowIds: [String] = []
        var closedWindowIds: [String] = []
        store.onOpenWopiWindow = { openedWindowIds.append($0) }
        store.onCloseWopiWindow = { closedWindowIds.append($0) }

        await store.openWopiDocument(
            documentId: "doc-office-1",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Watershed Proposal"
        )
        XCTAssertEqual(openedWindowIds, ["doc-office-1"])
        XCTAssertEqual(store.wopiWebUrlByDocId["doc-office-1"], "https://alkem.io/hub/climate-lab/docs/doc-office-1")

        mock.shouldFailWopiOpen = true
        await store.openWopiDocument(documentId: "doc-office-1", isBackgroundRefresh: true)
        XCTAssertEqual(openedWindowIds.count, 1, "Background refresh must not call onOpenWopiWindow")
        XCTAssertNotNil(store.wopiSessionsByDocId["doc-office-1"], "Live WebView session must remain open")
        XCTAssertNotNil(store.wopiRefreshWarningByDocId["doc-office-1"])

        await store.signOut()
        XCTAssertEqual(closedWindowIds, ["doc-office-1"])
        XCTAssertTrue(store.wopiSessionsByDocId.isEmpty)
    }

    @MainActor
    func testWopiDiscussionUpdatesLiveOnTimelineEventAndReleasesOldLeaseOnRoomSwitch() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        await store.openWopiDiscussion(documentId: "doc-office-1", roomId: "room-comments-1", title: "Watershed Proposal")
        XCTAssertEqual(store.wopiDiscussionsByDocId["doc-office-1"]?.items.count, 2)

        // Append a new live message to the mock's cached timeline and trigger refresh via timelineUpdated path
        mock.extraLiveMessages.append(
            FfiTimelineItem(
                id: "msg-live-3",
                matrixEventId: "$msg-live-3",
                roomId: "room-comments-1",
                senderId: "@nora:alkem.io",
                senderName: "Nora Chen",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "NC",
                senderAvatarColorIndex: 5,
                timestampMs: 1_760_000_030_000,
                bodyPlain: "Added the October sign-off checklist.",
                bodyHtml: nil,
                richBlocks: [],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent,
                localEchoId: nil,
                serverTsObserved: true
            )
        )
        // Opus WP-M7-1b Follow-up #1: trigger the REAL CoreEvent.timelineUpdated path!
        store.handleCoreEvent(.timelineUpdated(roomId: "room-comments-1"))
        XCTAssertEqual(store.wopiDiscussionsByDocId["doc-office-1"]?.items.count, 3)
        XCTAssertEqual(store.wopiDiscussionsByDocId["doc-office-1"]?.items.last?.id, "msg-live-3")

        // Switching WOPI discussion to a different room replaces the named slot "wopi:doc-office-1"!
        await store.openWopiDiscussion(documentId: "doc-office-1", roomId: "room-comments-2", title: "Other Room")
        XCTAssertEqual(mock.activeSlots["wopi:doc-office-1"], "room-comments-2")
    }

    @MainActor
    func testIndependentWopiDiscussionSlotAndInstanceTokenAndRefocusWithoutRemint() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        var openedWindowIds: [String] = []
        var closedWindowIds: [String] = []
        store.onOpenWopiWindow = { openedWindowIds.append($0) }
        store.onCloseWopiWindow = { closedWindowIds.append($0) }

        let token1 = store.registerWopiWindowInstance(documentId: "doc-office-1")
        await store.openWopiDocument(
            documentId: "doc-office-1",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Watershed Proposal"
        )
        XCTAssertEqual(mock.wopiOpenCallCount, 1)

        // Opus #6: Clicking already-open doc focuses window WITHOUT re-minting!
        await store.openWopiDocument(documentId: "doc-office-1")
        XCTAssertEqual(openedWindowIds, ["doc-office-1", "doc-office-1"])
        XCTAssertEqual(mock.wopiOpenCallCount, 1, "Must not re-mint when live session already exists")

        // Opus #4: WOPI Discussion is independent from main window's spaceDiscussion!
        await store.openWopiDiscussion(documentId: "doc-office-1", roomId: "room-comments-1", title: "Watershed Proposal")
        XCTAssertNotNil(store.wopiDiscussionsByDocId["doc-office-1"])
        store.selectSpacePost("post-doc")
        store.selectNavSection(.chats)
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertNotNil(store.wopiDiscussionsByDocId["doc-office-1"], "Main window navigation must not close WOPI discussion")

        // Opus #7: Stale `.onDisappear` from token1 MUST NOT wipe reopened window token2!
        let token2 = store.registerWopiWindowInstance(documentId: "doc-office-1")
        store.closeWopiDocument(documentId: "doc-office-1", instanceToken: token1)
        XCTAssertNotNil(store.wopiSessionsByDocId["doc-office-1"], "Stale token1 must not wipe active token2 window")
        XCTAssertNotNil(store.wopiDiscussionsByDocId["doc-office-1"])

        // Opus #7: Track error/loading windows too and close ALL on signOut!
        mock.shouldFailWopiOpen = true
        await store.openWopiDocument(documentId: "doc-error-2")
        XCTAssertTrue(store.openWopiWindowIds.contains("doc-error-2"))

        await store.signOut()
        XCTAssertTrue(closedWindowIds.contains("doc-office-1"))
        XCTAssertTrue(closedWindowIds.contains("doc-error-2"), "Even failed/loading WOPI windows must close on teardown")
        XCTAssertTrue(store.openWopiWindowIds.isEmpty)
        XCTAssertTrue(store.wopiDiscussionsByDocId.isEmpty)
        XCTAssertGreaterThanOrEqual(mock.clearAllSlotsCount, 1)
        _ = token2
    }

    // MARK: - WP-M7-1c Unified openLink, Activity Office/PDF Native Open, PDFKit Viewer & Autolinks

    @MainActor
    func testUnifiedOpenLinkRoutesAllFiveTargets() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        var openedMemos: [String] = []
        var openedBoards: [String] = []
        var openedWopi: [String] = []
        var openedPdfs: [String] = []
        var externalUrls: [String] = []
        store.onOpenDocumentWindow = { openedMemos.append($0) }
        store.onOpenWhiteboardWindow = { openedBoards.append($0) }
        store.onOpenWopiWindow = { openedWopi.append($0) }
        store.onOpenPdfWindow = { openedPdfs.append($0) }

        // 1. Chat
        mock.resolvedLinksByUrl["https://alkem.io/chat/room-99"] = .chat(roomId: "room-99")
        _ = await store.openLink("https://alkem.io/chat/room-99", openExternal: { externalUrls.append($0.absoluteString) })
        XCTAssertEqual(store.selectedNavSection, .chats)
        XCTAssertEqual(store.selectedRoomId, "room-99")

        // 2. Document -> Memo, Whiteboard, Office, PDF
        mock.resolvedLinksByUrl["https://alkem.io/docs/memo-1"] = .document(
            target: FfiResolvedDocumentTarget(
                id: "memo-1", kind: .memo, title: "Notes", url: "https://alkem.io/docs/memo-1",
                previewUrl: nil, context: nil, discussionRoomId: nil, canRead: true, canEdit: true,
                contentFileUrl: nil, contentFileMime: nil, contentFileSize: nil
            )
        )
        _ = await store.openLink("https://alkem.io/docs/memo-1", openExternal: { externalUrls.append($0.absoluteString) })
        XCTAssertEqual(openedMemos, ["memo-1"])

        mock.resolvedLinksByUrl["https://alkem.io/docs/board-1"] = .document(
            target: FfiResolvedDocumentTarget(
                id: "board-1", kind: .whiteboard, title: "Map", url: "https://alkem.io/docs/board-1",
                previewUrl: nil, context: nil, discussionRoomId: nil, canRead: true, canEdit: true,
                contentFileUrl: nil, contentFileMime: nil, contentFileSize: nil
            )
        )
        _ = await store.openLink("https://alkem.io/docs/board-1", openExternal: { externalUrls.append($0.absoluteString) })
        XCTAssertEqual(openedBoards, ["board-1"])

        mock.resolvedLinksByUrl["https://alkem.io/docs/office-1"] = .document(
            target: FfiResolvedDocumentTarget(
                id: "office-1", kind: .officeSheet, title: "Budget.xlsx", url: "https://alkem.io/docs/office-1",
                previewUrl: nil, context: nil, discussionRoomId: "room-comments-1", canRead: true, canEdit: true,
                contentFileUrl: nil, contentFileMime: nil, contentFileSize: nil
            )
        )
        _ = await store.openLink("https://alkem.io/docs/office-1", openExternal: { externalUrls.append($0.absoluteString) })
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(openedWopi, ["office-1"])
        XCTAssertEqual(store.wopiDiscussionMetaByDocId["office-1"]?.roomId, "room-comments-1")

        mock.resolvedLinksByUrl["https://alkem.io/docs/pdf-1"] = .document(
            target: FfiResolvedDocumentTarget(
                id: "pdf-1", kind: .pdf, title: "Q3 Report.pdf", url: "https://alkem.io/docs/pdf-1",
                previewUrl: nil, context: nil, discussionRoomId: "room-comments-1", canRead: true, canEdit: false,
                contentFileUrl: nil, contentFileMime: "application/pdf", contentFileSize: 4096
            )
        )
        _ = await store.openLink("https://alkem.io/docs/pdf-1", openExternal: { externalUrls.append($0.absoluteString) })
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(openedPdfs, ["pdf-1"])
        XCTAssertEqual(store.pdfDiscussionMetaByDocId["pdf-1"]?.roomId, "room-comments-1")

        // 3. Post -> Space Lens + selected post
        mock.resolvedLinksByUrl["https://alkem.io/hub/climate-lab/posts/post-poll"] = .post(
            spaceId: "space-1",
            postId: "post-poll",
            title: "Q3 Priority Poll",
            url: "https://alkem.io/hub/climate-lab/posts/post-poll"
        )
        _ = await store.openLink("https://alkem.io/hub/climate-lab/posts/post-poll", openExternal: { externalUrls.append($0.absoluteString) })
        XCTAssertEqual(store.activeSpaceLensId, "space-1")
        XCTAssertEqual(store.selectedSpacePostId, "post-poll")

        // 4. Space -> Space Lens
        mock.resolvedLinksByUrl["https://alkem.io/hub/sensor-mesh"] = .space(
            spaceId: "space-2",
            title: "Open Sensor Mesh",
            url: "https://alkem.io/hub/sensor-mesh"
        )
        _ = await store.openLink("https://alkem.io/hub/sensor-mesh", openExternal: { externalUrls.append($0.absoluteString) })
        XCTAssertEqual(store.activeSpaceLensId, "space-2")

        // 5. External URL -> OS browser
        mock.resolvedLinksByUrl["https://example.org/handbook"] = .externalUrl(url: "https://example.org/handbook")
        _ = await store.openLink("https://example.org/handbook", openExternal: { externalUrls.append($0.absoluteString) })
        XCTAssertEqual(externalUrls, ["https://example.org/handbook"])
    }

    @MainActor
    func testActivityCollaboraOfficeAndPdfNotificationsOpenNativelyWithDiscussion() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        var openedWopi: [String] = []
        var openedPdfs: [String] = []
        var browserUrls: [URL] = []
        store.onOpenWopiWindow = { openedWopi.append($0) }
        store.onOpenPdfWindow = { openedPdfs.append($0) }

        let officeNotif = makeNotification(
            id: "n-office-1",
            category: "DOCUMENTS",
            kind: "DOCUMENT_UPDATED",
            title: "Watershed Proposal.docx",
            isRead: false,
            documentTarget: FfiNotificationDocumentTarget(
                id: "doc-office-77",
                kind: .officeText,
                title: "Watershed Proposal.docx",
                url: "https://alkem.io/docs/doc-office-77",
                discussionRoomId: "room-comments-1"
            )
        )
        store.openNotificationTarget(officeNotif, openInBrowser: { browserUrls.append($0) }, forceBrowser: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(openedWopi, ["doc-office-77"])
        XCTAssertEqual(store.wopiDiscussionMetaByDocId["doc-office-77"]?.roomId, "room-comments-1")
        XCTAssertTrue(browserUrls.isEmpty)

        let pdfNotif = makeNotification(
            id: "n-pdf-1",
            category: "DOCUMENTS",
            kind: "DOCUMENT_UPDATED",
            title: "Hydrology Audit 2026.pdf",
            isRead: false,
            documentTarget: FfiNotificationDocumentTarget(
                id: "doc-pdf-88",
                kind: .pdf,
                title: "Hydrology Audit 2026.pdf",
                url: "https://alkem.io/docs/doc-pdf-88",
                discussionRoomId: "room-comments-1"
            )
        )
        store.openNotificationTarget(pdfNotif, openInBrowser: { browserUrls.append($0) }, forceBrowser: false)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(openedPdfs, ["doc-pdf-88"])
        XCTAssertEqual(store.pdfDiscussionMetaByDocId["doc-pdf-88"]?.roomId, "room-comments-1")
        XCTAssertTrue(browserUrls.isEmpty)
    }

    @MainActor
    func testNativePdfLifecycleDiscussionSlotAndSignOutTeardown() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        var openedPdfWindows: [String] = []
        var closedPdfWindows: [String] = []
        store.onOpenPdfWindow = { openedPdfWindows.append($0) }
        store.onClosePdfWindow = { closedPdfWindows.append($0) }

        let token1 = store.registerPdfWindowInstance(documentId: "doc-pdf-1")
        await store.openPdfDocument(
            documentId: "doc-pdf-1",
            webUrl: "https://alkem.io/docs/doc-pdf-1",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Hydrology Audit 2026.pdf"
        )
        XCTAssertEqual(mock.pdfFetchCallCount, 1)
        XCTAssertEqual(openedPdfWindows, ["doc-pdf-1"])
        XCTAssertEqual(store.pdfDocumentsByDocId["doc-pdf-1"]?.filename, "hydrology-audit-2026.pdf")

        // Clicking an already-open PDF brings window forward WITHOUT re-fetching
        await store.openPdfDocument(documentId: "doc-pdf-1")
        XCTAssertEqual(mock.pdfFetchCallCount, 1)

        // Open independent PDF Discussion drawer -> acquires Rust slot "pdf:doc-pdf-1"
        await store.openPdfDiscussion(documentId: "doc-pdf-1", roomId: "room-comments-1", title: "Hydrology Audit")
        XCTAssertEqual(mock.activeSlots["pdf:doc-pdf-1"], "room-comments-1")
        XCTAssertEqual(store.pdfDiscussionsByDocId["doc-pdf-1"]?.items.count, 2)

        // Live timeline event refreshes PDF discussion drawer automatically
        mock.extraLiveMessages.append(
            FfiTimelineItem(
                id: "msg-pdf-live-3",
                matrixEventId: "$msg-pdf-live-3",
                roomId: "room-comments-1",
                senderId: "@nora:alkem.io",
                senderName: "Nora Chen",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "NC",
                senderAvatarColorIndex: 5,
                timestampMs: 1_760_000_040_000,
                bodyPlain: "See updated chart at https://alkem.io/hub/climate-lab/posts/post-poll",
                bodyHtml: nil,
                richBlocks: [],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent,
                localEchoId: nil,
                serverTsObserved: true
            )
        )
        store.handleCoreEvent(.timelineUpdated(roomId: "room-comments-1"))
        XCTAssertEqual(store.pdfDiscussionsByDocId["doc-pdf-1"]?.items.count, 3)

        // Stale window instance token must NOT wipe reopened window
        let token2 = store.registerPdfWindowInstance(documentId: "doc-pdf-1")
        store.closePdfDocument(documentId: "doc-pdf-1", instanceToken: token1)
        XCTAssertNotNil(store.pdfDocumentsByDocId["doc-pdf-1"])

        // Sign-out closes all PDF windows & clears all RoomInterest slots with zero leaks
        await store.signOut()
        XCTAssertTrue(closedPdfWindows.contains("doc-pdf-1"))
        XCTAssertTrue(store.openPdfWindowIds.isEmpty)
        XCTAssertTrue(store.pdfDocumentsByDocId.isEmpty)
        XCTAssertTrue(store.pdfDiscussionsByDocId.isEmpty)
        XCTAssertGreaterThanOrEqual(mock.clearAllSlotsCount, 1)
        _ = token2
    }

    func testAutolinkedAttributedStringMakesUrlsClickableInCommentsAndPostBodies() {
        let text = "Check the spec at https://alkem.io/hub/climate-lab/posts/post-poll and https://example.org/guide before Friday."
        let attr = RichMessageView.autolinkedAttributedString(from: text)
        var detectedLinks: [String] = []
        for run in attr.runs {
            if let link = run.link {
                detectedLinks.append(link.absoluteString)
            }
        }
        XCTAssertEqual(
            detectedLinks,
            [
                "https://alkem.io/hub/climate-lab/posts/post-poll",
                "https://example.org/guide",
            ]
        )
    }

    @MainActor
    func testHandleInAppURLRoutesAlkemioInAppWhileExplicitBrowserCallsOpenExternalURLInOS() async {
        let mock = SpacesMockClient()
        mock.resolvedLinksByUrl["https://alkem.io/hub/climate-lab/posts/post-poll"] = .post(
            spaceId: "space-1",
            postId: "post-poll",
            title: "Q3 Priority Poll",
            url: "https://alkem.io/hub/climate-lab/posts/post-poll"
        )
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        var externalOpened: [String] = []
        MessengerStore.openExternalURLOverride = { externalOpened.append($0.absoluteString) }
        defer { MessengerStore.openExternalURLOverride = nil }

        let alkemioUrl = URL(string: "https://alkem.io/hub/climate-lab/posts/post-poll")!
        XCTAssertTrue(store.handleInAppURL(alkemioUrl), "Alkemio URL must be handled in-app")
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(store.activeSpaceLensId, "space-1")
        XCTAssertEqual(store.selectedSpacePostId, "post-poll")
        XCTAssertTrue(externalOpened.isEmpty, "In-app Alkemio link must not bounce to OS browser")

        let externalUrl = URL(string: "https://example.org/docs")!
        XCTAssertFalse(store.handleInAppURL(externalUrl), "Non-Alkemio URL must fall through to OS handler")

        // Explicit "Open in browser" button calls openExternalURLInOS directly, bypassing handleInAppURL!
        MessengerStore.openExternalURLInOS(alkemioUrl)
        XCTAssertEqual(externalOpened, [alkemioUrl.absoluteString])
    }

    @MainActor
    func testIOSDocumentCoverDismissalAndWopiToPdfTeardownOnOpenLinkAndOpenDocument() async {
        let mock = SpacesMockClient()
        mock.resolvedLinksByUrl["https://alkem.io/hub/climate-lab/posts/post-poll"] = .post(
            spaceId: "space-1",
            postId: "post-poll",
            title: "Q3 Priority Poll",
            url: "https://alkem.io/hub/climate-lab/posts/post-poll"
        )
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        // Simulate active iOS WOPI fullScreenCover with its own discussion slot.
        await store.openWopiDocument(documentId: "doc-office-1", discussionRoomId: "room-comments-1")
        store.presentedIOSWopiDocId = "doc-office-1"
        await store.openWopiDiscussion(documentId: "doc-office-1", roomId: "room-comments-1", title: "Proposal")
        XCTAssertEqual(mock.activeSlots["wopi:doc-office-1"], "room-comments-1")

        // Switching to a PDF document must dismiss & tear down the WOPI cover + slot!
        store.openDocument(id: "doc-pdf-1", kind: .pdf, title: "Audit.pdf")
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertNil(store.presentedIOSWopiDocId, "WOPI fullScreenCover must dismiss when opening PDF")
        XCTAssertNil(store.wopiSessionsByDocId["doc-office-1"], "WOPI session must tear down on iOS cover switch")
        XCTAssertNil(mock.activeSlots["wopi:doc-office-1"], "WOPI discussion slot must release on cover switch")

        // Now simulate active iOS PDF fullScreenCover + discussion slot, then click an Alkemio link inside it!
        store.presentedIOSPdfDocId = "doc-pdf-1"
        await store.openPdfDiscussion(documentId: "doc-pdf-1", roomId: "room-comments-1", title: "Audit")
        XCTAssertEqual(mock.activeSlots["pdf:doc-pdf-1"], "room-comments-1")

        _ = await store.openLink("https://alkem.io/hub/climate-lab/posts/post-poll")
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertNil(store.presentedIOSPdfDocId, "PDF fullScreenCover must dismiss when openLink navigates to a Post")
        XCTAssertNil(store.pdfDocumentsByDocId["doc-pdf-1"])
        XCTAssertNil(mock.activeSlots["pdf:doc-pdf-1"], "PDF discussion slot must release on cover dismissal")
        XCTAssertEqual(store.activeSpaceLensId, "space-1")
        XCTAssertEqual(store.selectedSpacePostId, "post-poll")
    }

    @MainActor
    func testClosingPdfWhileLoadingDoesNotRepopulateClosedWindowState() async {
        let mock = SpacesMockClient()
        let pdfGate = AsyncGate()
        mock.pdfFetchGatesByDocId["doc-pdf-midflight"] = pdfGate
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        let openTask = Task { @MainActor in
            await store.openPdfDocument(documentId: "doc-pdf-midflight")
        }
        await pdfGate.waitUntilEntered()

        // Close window while fetchDocumentPdf is still in flight.
        store.closePdfDocument(documentId: "doc-pdf-midflight")
        await pdfGate.release()
        await openTask.value

        XCTAssertNil(store.pdfDocumentsByDocId["doc-pdf-midflight"], "Closed PDF window must not repopulate after mid-flight close")
        XCTAssertFalse(store.openPdfWindowIds.contains("doc-pdf-midflight"))
        XCTAssertFalse(store.pdfLoadingDocIds.contains("doc-pdf-midflight"))
    }

    // MARK: - Env-Gated Real NSWindow Visual QA Capture (`ALKEMIO_CAPTURE_WPM7_QA=1`)

    #if os(macOS)
    @MainActor
    func testCaptureWPM7VisualQAScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPM7_QA"] == "1" else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPM7_QA=1 to capture WP-M7-1b Visual QA PNGs.")
        }
        let outDir = URL(fileURLWithPath: "/tmp/alkemio-wpm7-apple-qa-r3", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)
        store.sessionState = .signedIn
        store.syncStatus = .syncing
        await store.loadSpaces(refreshRemote: true)

        let qaNotifications: [FfiAlkemioNotificationItem] = [
            makeNotification(
                id: "qa-inv",
                category: "INVITATION",
                kind: "invitation_received",
                title: "Elena Novak invited you to Climate Resilience Lab",
                body: "Join the Q3 watershed working group to review open proposals.",
                actorName: "Elena Novak",
                isRead: false,
                spaceId: "space-1",
                requestId: "req-qa-1"
            ),
            makeNotification(
                id: "qa-mention",
                category: "MENTION",
                kind: "comment_mention",
                title: "Liam Brooks mentioned you in Q3 Priority Poll",
                body: "@alex Could you confirm whether we include the municipal sensor budget?",
                actorName: "Liam Brooks",
                isRead: false,
                roomId: "room-comments-1",
                messageId: "msg-target-7",
                spaceId: "space-1",
                postId: "post-poll"
            ),
            makeNotification(
                id: "qa-moved",
                category: "SPACE",
                kind: "post_published",
                title: "Nora Chen published Watershed Playbook v2",
                body: "Updated timeline milestones and attached the working draft.",
                actorName: "Nora Chen",
                isRead: false,
                spaceId: "space-1",
                postId: "post-doc"
            ),
            makeNotification(
                id: "qa-still-open",
                category: "INVITATION",
                kind: "invitation_received",
                title: "Clara Voss invited you to Open Sensor Mesh",
                body: "Read earlier, awaiting your decision to join the hardware working group.",
                actorName: "Clara Voss",
                isRead: true,
                spaceId: "space-2",
                requestId: "req-qa-2"
            ),
            makeNotification(
                id: "qa-earlier",
                category: "SPACE",
                kind: "post_published",
                title: "Alex Mercer archived Stage 1 notes",
                body: "Summary archived after sign-off.",
                actorName: "Alex Mercer",
                isRead: true,
                spaceId: "space-1"
            ),
        ]
        // ui-qa #1: Ensure MessengerShellView's `.task` loader returns the seeded QA fixture!
        store.alkemioNotificationsLoaderOverride = { _, _ in
            FfiAlkemioNotificationsPage(
                items: qaNotifications,
                unreadCount: 3,
                endCursor: nil,
                hasNextPage: false
            )
        }
        store.alkemioNotifications = qaNotifications
        store.alkemioNotificationsUnreadCount = 3

        func findWebView(in view: NSView) -> WKWebView? {
            if let wv = view as? WKWebView { return wv }
            for sub in view.subviews {
                if let found = findWebView(in: sub) { return found }
            }
            return nil
        }

        func captureWindowPNG<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name,
            filename: String,
            settleSeconds: TimeInterval = 0.14
        ) async throws {
            let colorScheme: ColorScheme = (appearance == .darkAqua) ? .dark : .light
            let root = view
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, colorScheme)
            let hosting = NSHostingView(rootView: root)
            hosting.frame = NSRect(origin: .zero, size: size)
            hosting.appearance = NSAppearance(named: appearance)

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            window.contentView = hosting
            window.orderFront(nil)
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: UInt64(settleSeconds * 1_000_000_000))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmapImageRep for \(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)

            let finalImage = NSImage(size: size)
            finalImage.lockFocus()
            rep.draw(in: NSRect(origin: .zero, size: size))
            if let wv = findWebView(in: hosting) {
                let snapConfig = WKSnapshotConfiguration()
                snapConfig.rect = wv.bounds
                if let wvSnap = try? await wv.takeSnapshot(configuration: snapConfig) {
                    let frameInHosting = wv.convert(wv.bounds, to: hosting)
                    let drawRect = hosting.isFlipped
                        ? NSRect(
                            x: frameInHosting.origin.x,
                            y: size.height - frameInHosting.maxY,
                            width: frameInHosting.width,
                            height: frameInHosting.height
                        )
                        : frameInHosting
                    wvSnap.draw(in: drawRect)
                }
            }
            finalImage.unlockFocus()

            guard let tiff = finalImage.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:])
            else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: outDir.appendingPathComponent(filename))
            window.orderOut(nil)
        }

        let desktopSize = CGSize(width: 1280, height: 800)

        // 1. Spaces Switcher (Light & Dark)
        store.selectNavSection(.spaces)
        await store.selectSpaceLens(nil)
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "01-spaces-switcher-light.png")
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "01-spaces-switcher-dark.png")

        // 2. Active Space Lens + Poll Reader (selected option + enabled Submit + "Choose 1–2") + Attached Comments Drawer (Light & Dark)
        await store.selectSpaceLens("space-1", initialPostId: "post-poll")
        store.showSpaceWelcomeSheet = false
        await store.setSpaceStage("stage-2")
        await store.openSpaceDiscussion(
            roomId: "room-comments-1",
            kind: .comments,
            title: "Q3 Priority Poll",
            highlightMessageId: "msg-target-7"
        )
        let pollWorkspace = HStack(spacing: 0) {
            NavigationRailView(store: store)
            Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
            SpaceWorkingListView(store: store, isCompactPhone: false)
                .frame(width: 300)
            Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
            SpaceDetailReaderView(
                store: store,
                isCompactPhone: false,
                initialPollSelections: ["post-poll": ["opt-a"]]
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        try await captureWindowPNG(pollWorkspace, size: desktopSize, appearance: .aqua, filename: "02-space-lens-poll-comments-light.png")
        try await captureWindowPNG(pollWorkspace, size: desktopSize, appearance: .darkAqua, filename: "02-space-lens-poll-comments-dark.png")

        // 3. Space Outline Sheet (Light & Dark)
        try await captureWindowPNG(SpaceOutlineSheet(store: store), size: CGSize(width: 480, height: 640), appearance: .aqua, filename: "03-space-outline-sheet-light.png")
        try await captureWindowPNG(SpaceOutlineSheet(store: store), size: CGSize(width: 480, height: 640), appearance: .darkAqua, filename: "03-space-outline-sheet-dark.png")

        // 4. Actionable Activity Briefing + Still open + Queue Reader (Light & Dark)
        await store.closeSpaceDiscussion()
        store.selectNavSection(.activity)
        store.selectNotification("qa-mention", startDwellTimer: false)
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "04-activity-briefing-light.png")
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "04-activity-briefing-dark.png")

        // 5. Real WKWebView Collabora Office Pop-Out Window + Attached Discussion Drawer (Light & Dark)
        let wopiSize = CGSize(width: 1120, height: 760)
        let lightHtml = """
        <!doctype html><html><body style="margin:0;padding:40px;background:#f4f6f8;font-family:-apple-system,sans-serif;color:#111827;">
        <div style="max-width:640px;margin:0 auto;background:#ffffff;border:1px solid #e5e7eb;border-radius:10px;padding:36px;">
        <h1 style="margin:0 0 12px 0;font-size:22px;">Watershed Proposal.docx</h1>
        <p style="color:#4b5563;font-size:14px;line-height:1.6;">Q3 Climate Resilience Roadmap — Working Draft</p>
        <ol style="font-size:14px;line-height:1.8;padding-left:20px;">
        <li>Establish shared watershed telemetry baselines across partner municipalities.</li>
        <li>Publish open-data flood response playbooks before the October review milestone.</li>
        <li>Confirm joint funding commitments with regional infrastructure leads.</li>
        </ol></div></body></html>
        """
        let darkHtml = """
        <!doctype html><html><body style="margin:0;padding:40px;background:#111418;font-family:-apple-system,sans-serif;color:#f3f4f6;">
        <div style="max-width:640px;margin:0 auto;background:#1a1f26;border:1px solid #2d3540;border-radius:10px;padding:36px;">
        <h1 style="margin:0 0 12px 0;font-size:22px;">Watershed Proposal.docx</h1>
        <p style="color:#9ca3af;font-size:14px;line-height:1.6;">Q3 Climate Resilience Roadmap — Working Draft</p>
        <ol style="font-size:14px;line-height:1.8;padding-left:20px;">
        <li>Establish shared watershed telemetry baselines across partner municipalities.</li>
        <li>Publish open-data flood response playbooks before the October review milestone.</li>
        <li>Confirm joint funding commitments with regional infrastructure leads.</li>
        </ol></div></body></html>
        """

        await store.openWopiDocument(
            documentId: "doc-office-1",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Watershed Proposal"
        )
        await store.openWopiDiscussion(
            documentId: "doc-office-1",
            roomId: "room-comments-1",
            title: "Watershed Proposal",
            highlightMessageId: "msg-target-7"
        )
        try await captureWindowPNG(
            WopiDocumentWindowView(store: store, documentId: "doc-office-1", previewHtml: lightHtml),
            size: wopiSize,
            appearance: .aqua,
            filename: "05-wopi-office-window-light.png",
            settleSeconds: 0.65
        )
        await store.openWopiDocument(
            documentId: "doc-office-dark",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-office-dark",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Watershed Proposal",
            forceReload: true
        )
        await store.openWopiDiscussion(
            documentId: "doc-office-dark",
            roomId: "room-comments-1",
            title: "Watershed Proposal",
            highlightMessageId: "msg-target-7"
        )
        try await captureWindowPNG(
            WopiDocumentWindowView(store: store, documentId: "doc-office-dark", previewHtml: darkHtml),
            size: wopiSize,
            appearance: .darkAqua,
            filename: "05-wopi-office-window-dark.png",
            settleSeconds: 0.65
        )

        // 6. Response Reader (Review Mode showing "Back to post", Light & Dark)
        store.selectNavSection(.spaces)
        await store.selectSpaceLens("space-1", initialPostId: "post-doc")
        store.showSpaceWelcomeSheet = false
        if let docPost = store.activeSpacePosts.first(where: { $0.id == "post-doc" }) {
            await store.openReviewMode(for: docPost)
        }
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "06-response-reader-light.png")
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "06-response-reader-dark.png")
    }

    @MainActor
    func testCaptureWPM71cVisualQAScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPM71C_QA"] == "1" else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPM71C_QA=1 to capture WP-M7-1c Visual QA PNGs.")
        }
        let outDir = URL(fileURLWithPath: "/tmp/alkemio-wpm71c-apple-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        // Generate a real 2-page PDF on disk so PDFKit renders genuine pages.
        let pdfUrl = outDir.appendingPathComponent("hydrology-audit-2026.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(url: pdfUrl as CFURL),
              let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            XCTFail("Failed to create PDF CGContext")
            return
        }
        let pages: [(String, String)] = [
            ("Hydrology Audit 2026 — Executive Summary", "Page 1 of 2 · Watershed Telemetry & Municipal Flood Playbooks\n\n1. North River gauge network reached 99.4% uptime across Q3.\n2. Joint flood alert thresholds harmonized across 14 river districts.\n3. Watershed Hydrology Report — Q4 field measurements and municipal calibration logs."),
            ("Appendix A — Sensor Station Inventory", "Page 2 of 2 · Regional Monitoring Nodes\n\n• Station NR-01 (Upper Basin) — Active\n• Station NR-02 (Confluence) — Active\n• Station NR-03 (Estuary Gate) — Scheduled calibration"),
        ]
        for (heading, body) in pages {
            pdfCtx.beginPDFPage(nil)
            pdfCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            pdfCtx.fill(mediaBox)
            pdfCtx.setFillColor(CGColor(red: 0.04, green: 0.45, blue: 0.52, alpha: 1))
            pdfCtx.fill(CGRect(x: 48, y: 716, width: 516, height: 4))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: pdfCtx, flipped: false)
            (heading as NSString).draw(
                in: CGRect(x: 48, y: 650, width: 516, height: 56),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 22, weight: .bold),
                    .foregroundColor: NSColor(calibratedRed: 0.07, green: 0.1, blue: 0.15, alpha: 1),
                ]
            )
            (body as NSString).draw(
                in: CGRect(x: 48, y: 380, width: 516, height: 240),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: 13.5, weight: .regular),
                    .foregroundColor: NSColor(calibratedRed: 0.22, green: 0.26, blue: 0.32, alpha: 1),
                ]
            )
            NSGraphicsContext.restoreGraphicsState()
            pdfCtx.endPDFPage()
        }
        pdfCtx.closePDF()

        let mock = SpacesMockClient()
        mock.samplePdfPath = pdfUrl.path
        mock.extraLiveMessages.append(
            FfiTimelineItem(
                id: "msg-qa-link",
                matrixEventId: "$msg-qa-link",
                roomId: "room-comments-1",
                senderId: "@nora:alkem.io",
                senderName: "Nora Chen",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "NC",
                senderAvatarColorIndex: 5,
                timestampMs: 1_760_000_050_000,
                bodyPlain: "Cross-check section 2 against https://alkem.io/hub/climate-lab/posts/post-poll before sign-off.",
                bodyHtml: nil,
                richBlocks: [],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: nil,
                mediaMimeType: nil,
                mediaFilename: nil,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent,
                localEchoId: nil,
                serverTsObserved: true
            )
        )

        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)
        store.sessionState = .signedIn
        store.syncStatus = .syncing
        await store.loadSpaces(refreshRemote: true)

        func findPDFView(in view: NSView) -> PDFView? {
            if let pv = view as? PDFView { return pv }
            for sub in view.subviews {
                if let found = findPDFView(in: sub) { return found }
            }
            return nil
        }

        func captureWindowPNG<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name,
            filename: String,
            settleSeconds: Double = 0.25,
            compositePDFPage: Bool = false
        ) async throws {
            let colorScheme: ColorScheme = (appearance == .darkAqua) ? .dark : .light
            let root = view
                .frame(width: size.width, height: size.height)
                .preferredColorScheme(colorScheme)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: appearance)
            hosting.frame = CGRect(origin: .zero, size: size)

            let window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: 40, y: 40), size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            window.contentView = hosting
            window.orderBack(nil)
            hosting.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: UInt64(settleSeconds * 1_000_000_000))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                window.orderOut(nil)
                XCTFail("Failed to allocate bitmap rep for \(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)

            // PDFView uses async CATiledLayer which NSView.cacheDisplay skips; composite the real
            // loaded PDFPage into the PDFView's exact rect so QA sees the genuine PDFKit page.
            if compositePDFPage,
               let pdfView = findPDFView(in: hosting),
               let page = pdfView.currentPage,
               let gctx = NSGraphicsContext(bitmapImageRep: rep)
            {
                let pdfRectRaw = pdfView.convert(pdfView.bounds, to: hosting)
                let pdfRectInHosting = hosting.isFlipped
                    ? CGRect(
                        x: pdfRectRaw.minX,
                        y: hosting.bounds.height - pdfRectRaw.maxY,
                        width: pdfRectRaw.width,
                        height: pdfRectRaw.height
                    )
                    : pdfRectRaw
                let ctx = gctx.cgContext
                ctx.saveGState()
                ctx.clip(to: pdfRectInHosting)
                let bgGray: CGFloat = (appearance == .darkAqua) ? 0.11 : 0.93
                ctx.setFillColor(CGColor(red: bgGray, green: bgGray, blue: bgGray + 0.01, alpha: 1))
                ctx.fill(pdfRectInHosting)

                let pageBounds = page.bounds(for: .mediaBox)
                let insetRect = pdfRectInHosting.insetBy(dx: 28, dy: 24)
                let scale = min(insetRect.width / pageBounds.width, insetRect.height / pageBounds.height)
                let drawnW = pageBounds.width * scale
                let drawnH = pageBounds.height * scale
                let originX = insetRect.midX - drawnW * 0.5
                let originY = insetRect.midY - drawnH * 0.5
                let pageTarget = CGRect(x: originX, y: originY, width: drawnW, height: drawnH)

                ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 10, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.18))
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(pageTarget)
                ctx.setShadow(offset: .zero, blur: 0, color: nil)

                ctx.translateBy(x: originX, y: originY)
                ctx.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: ctx)
                ctx.restoreGState()
            }

            window.orderOut(nil)
            guard let png = rep.representation(using: .png, properties: [:]) else {
                XCTFail("Failed to encode PNG for \(filename)")
                return
            }
            try png.write(to: outDir.appendingPathComponent(filename))
        }

        // 1. Native PDFKit Pop-Out Window + Attached Discussion Drawer (clickable autolink in comments!)
        await store.openPdfDocument(
            documentId: "doc-pdf-qa",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-pdf-qa",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Hydrology Audit 2026"
        )
        await store.openPdfDiscussion(
            documentId: "doc-pdf-qa",
            roomId: "room-comments-1",
            title: "Hydrology Audit 2026",
            highlightMessageId: "msg-qa-link"
        )
        let pdfSize = CGSize(width: 1120, height: 760)
        try await captureWindowPNG(
            PdfDocumentWindowView(store: store, documentId: "doc-pdf-qa"),
            size: pdfSize,
            appearance: .aqua,
            filename: "01-pdf-viewer-discussion-light.png",
            settleSeconds: 0.4,
            compositePDFPage: true
        )
        try await captureWindowPNG(
            PdfDocumentWindowView(store: store, documentId: "doc-pdf-qa"),
            size: pdfSize,
            appearance: .darkAqua,
            filename: "02-pdf-viewer-discussion-dark.png",
            settleSeconds: 0.4,
            compositePDFPage: true
        )

        // 2. Activity Detail Canvas showing Collabora Office & PDF cards + clickable link in body
        let pdfNotif = makeNotification(
            id: "11111111-1111-1111-1111-111111111111",
            category: "DOCUMENTS",
            kind: "DOCUMENT_MENTION",
            title: "Hydrology Audit 2026.pdf",
            body: "Elena Novak shared the signed PDF report and referenced https://alkem.io/hub/climate-lab/posts/post-poll for review.",
            actorName: "Elena Novak",
            actorColorIndex: 2,
            isRead: false,
            documentTarget: FfiNotificationDocumentTarget(
                id: "doc-pdf-qa",
                kind: .pdf,
                title: "Hydrology Audit 2026.pdf",
                url: "https://alkem.io/hub/climate-lab/docs/doc-pdf-qa",
                discussionRoomId: "room-comments-1"
            ),
            briefingSection: .needsYou
        )
        let officeNotif = makeNotification(
            id: "22222222-2222-2222-2222-222222222222",
            category: "DOCUMENTS",
            kind: "DOCUMENT_UPDATED",
            title: "Watershed Proposal.docx",
            body: "Nora Chen updated the Q3 budget table in Watershed Proposal.docx.",
            actorName: "Nora Chen",
            actorColorIndex: 5,
            isRead: false,
            documentTarget: FfiNotificationDocumentTarget(
                id: "doc-office-1",
                kind: .officeText,
                title: "Watershed Proposal.docx",
                url: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
                discussionRoomId: "room-comments-1"
            ),
            briefingSection: .moved
        )
        store.alkemioNotificationsLoaderOverride = { _, _ in
            FfiAlkemioNotificationsPage(
                items: [pdfNotif, officeNotif],
                unreadCount: 2,
                endCursor: nil,
                hasNextPage: false
            )
        }
        store.alkemioNotifications = [pdfNotif, officeNotif]
        store.alkemioNotificationsUnreadCount = 2
        store.selectNavSection(.activity)
        store.selectNotification(pdfNotif.id, startDwellTimer: false)

        let desktopSize = CGSize(width: 1200, height: 760)
        try await captureWindowPNG(
            MessengerShellView(store: store),
            size: desktopSize,
            appearance: .aqua,
            filename: "03-activity-office-pdf-light.png"
        )
        try await captureWindowPNG(
            MessengerShellView(store: store),
            size: desktopSize,
            appearance: .darkAqua,
            filename: "04-activity-office-pdf-dark.png"
        )

        // 3. Activity Detail Canvas with Collabora Office item selected ("Open document" CTA, Light & Dark)
        store.selectNotification(officeNotif.id, startDwellTimer: false)
        try await captureWindowPNG(
            MessengerShellView(store: store),
            size: desktopSize,
            appearance: .aqua,
            filename: "05-activity-office-detail-light.png"
        )
        try await captureWindowPNG(
            MessengerShellView(store: store),
            size: desktopSize,
            appearance: .darkAqua,
            filename: "06-activity-office-detail-dark.png"
        )
    }
    #endif

    // MARK: - Helpers

    private func makeNotification(
        id: String,
        category: String,
        kind: String,
        title: String = "Notification Title",
        body: String = "Notification Body",
        actorName: String = "Alex Mercer",
        actorColorIndex: UInt8 = 2,
        isRead: Bool,
        roomId: String? = nil,
        messageId: String? = nil,
        spaceId: String? = nil,
        postId: String? = nil,
        requestId: String? = nil,
        documentTarget: FfiNotificationDocumentTarget? = nil,
        invitationAction: FfiInvitationAction? = nil,
        briefingSection: FfiActivityBriefingSection = .earlier
    ) -> FfiAlkemioNotificationItem {
        let monogram = String(
            actorName
                .split(separator: " ")
                .compactMap(\.first)
                .prefix(2)
        ).uppercased()
        return FfiAlkemioNotificationItem(
            id: id,
            category: category,
            kind: kind,
            title: title,
            body: body,
            actorName: actorName,
            actorAvatarMxc: nil,
            actorAvatarMonogram: monogram.isEmpty ? String(actorName.prefix(2)).uppercased() : monogram,
            actorAvatarColorIndex: actorColorIndex,
            isRead: isRead,
            createdAtMs: 1_760_000_000_000,
            browserUrl: "https://alkem.io/hub/climate-lab",
            documentTarget: documentTarget,
            targetRoomId: roomId,
            targetMessageId: messageId,
            targetSpaceId: spaceId,
            targetPostId: postId,
            targetRequestId: requestId,
            invitationAction: invitationAction,
            briefingSection: briefingSection
        )
    }
}

// MARK: - Lightweight Test Doubles

private final class InMemoryTestSecureStore: FfiSecureStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    func get(key: String) throws -> String? { values[key] }
    func set(key: String, value: String) throws { values[key] = value }
    func delete(key: String) throws { values.removeValue(forKey: key) }
    func writerScopeId() -> String? { "test-scope" }
}

private final class NoopTestOAuth: OAuthAuthorizer, @unchecked Sendable {
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        OAuthCallbackPayload(code: "code", state: expectedState)
    }
    func cancelActiveSession() {}
}

private final class SpacesMockClient: MockAlkemioClient, @unchecked Sendable {
    var pinnedCalls: [(spaceId: String, pinned: Bool)] = []
    var lensStates: [String: FfiSpaceLensState] = [:]
    var nextLeaseId: UInt64 = 1
    var acquiredLeases: [(roomId: String, kind: FfiRoomKind, leaseId: UInt64)] = []
    var releasedLeaseIds: [UInt64] = []
    var slotUpdates: [(slot: String, roomId: String?, kind: FfiRoomKind)] = []
    var activeSlots: [String: String] = [:]
    var clearAllSlotsCount: Int = 0
    var resolvedLinksByUrl: [String: FfiAlkemioLinkTarget] = [:]
    var pdfFetchCallCount: Int = 0
    var pdfFetchGatesByDocId: [String: AsyncGate] = [:]
    var samplePdfPath: String = "/tmp/alkemio-test-sample.pdf"
    var votedPolls: [(postId: String, optionIds: [String])] = []
    var membershipResponses: [(requestId: String, event: String)] = []
    var contextFetches: [(roomId: String, eventId: String)] = []
    var enablePagination: Bool = false
    var shouldFailWopiOpen: Bool = false
    var wopiOpenCallCount: Int = 0
    var acquireGatesByRoomId: [String: AsyncGate] = [:]
    var listPostsGatesByCursor: [String: AsyncGate] = [:]
    var listPostsGatesByStage: [String: AsyncGate] = [:]
    var extraLiveMessages: [FfiTimelineItem] = []

    private let sampleSpaces: [FfiSpaceSummary] = [
        FfiSpaceSummary(
            id: "space-1",
            parentId: nil,
            parentTitle: "Alkemio Commons",
            handle: "climate-lab",
            displayName: "Climate Resilience Lab",
            tagline: "Watershed telemetry & municipal playbooks",
            url: "https://alkem.io/hub/climate-lab",
            kind: .space,
            status: .active,
            depth: 1,
            audience: .public,
            memberCount: 28,
            currentStageName: "Stage 2 · Proposals",
            avatarMonogram: "CR",
            avatarColorIndex: 1,
            isPinnedLocal: true,
            lastParticipatedAtMs: 1_760_000_000_000
        ),
        FfiSpaceSummary(
            id: "space-2",
            parentId: "space-1",
            parentTitle: "Climate Resilience Lab",
            handle: "sensor-mesh",
            displayName: "Open Sensor Mesh",
            tagline: "Field hardware specs and river nodes",
            url: "https://alkem.io/hub/sensor-mesh",
            kind: .forum,
            status: .active,
            depth: 2,
            audience: .restricted,
            memberCount: 11,
            currentStageName: "Stage 1 · Discovery",
            avatarMonogram: "OS",
            avatarColorIndex: 4,
            isPinnedLocal: false,
            lastParticipatedAtMs: 1_759_900_000_000
        ),
    ]

    private func makeSamplePosts() -> [FfiPostItem] {
        [
            FfiPostItem(
                id: "post-poll",
                spaceId: "space-1",
                spaceTitle: "Climate Resilience Lab",
                parentPostId: nil,
                stageId: "stage-2",
                stageName: "Stage 2 · Proposals",
                handle: "q3-priority-poll",
                url: "https://alkem.io/hub/climate-lab/posts/q3-priority-poll",
                title: "Q3 Priority Poll: Watershed Pilot Sites",
                tagline: "Select up to two pilot basins for the autumn telemetry rollout.",
                description: "Each municipality has committed local maintenance volunteers. Please review the hydrological profiles before submitting your vote.",
                tags: ["watershed", "q3-plan"],
                sortOrder: 1,
                status: .published,
                contentKind: .poll,
                responseKind: nil,
                responseCount: 0,
                commentsEnabled: true,
                author: FfiSpaceActorSummary(
                    id: "actor-elena",
                    displayName: "Elena Novak",
                    handle: "elenanovak",
                    actorType: "USER",
                    avatarMxc: nil,
                    avatarMonogram: "EN",
                    avatarColorIndex: 2
                ),
                createdAtMs: 1_760_000_000_000,
                updatedAtMs: 1_760_000_000_000,
                reactionTotal: 5,
                myReactionEmoji: nil,
                room: FfiPostRoomRef(id: "room-comments-1", kind: .comments, messageCount: 2, lastMessageAtMs: 1_760_000_020_000, canCreateMessage: true, canReact: true),
                can: FfiPostCan(read: true, update: false, delete: false, respond: false, readAllResponses: false, comment: true, react: true, vote: true),
                document: FfiSpaceDocumentSummary(
                    id: "doc-office-1",
                    docType: .officeText,
                    engine: "WOPI",
                    title: "Watershed Proposal.docx",
                    url: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
                    previewUrl: nil,
                    canRead: true,
                    canEdit: false,
                    updatedAtMs: 1_760_000_000_000
                ),
                poll: FfiPollContentView(
                    question: "Which pilot basins should launch first?",
                    status: .open,
                    deadlineMs: nil,
                    options: [
                        FfiPollOptionItem(id: "opt-a", value: "North River Basin", sortOrder: 1, votes: 9, percentage: 56, mine: false),
                        FfiPollOptionItem(id: "opt-b", value: "East Estuary Delta", sortOrder: 2, votes: 5, percentage: 31, mine: false),
                        FfiPollOptionItem(id: "opt-c", value: "Highland Reservoir", sortOrder: 3, votes: 2, percentage: 13, mine: false),
                    ],
                    totalVotes: 16,
                    myVotes: [],
                    allowsMultiple: true,
                    minChoices: 1,
                    maxChoices: 2
                ),
                event: nil,
                link: nil,
                gallery: [],
                curatedContributors: [],
                curatedSpaces: []
            ),
            FfiPostItem(
                id: "post-doc",
                spaceId: "space-1",
                spaceTitle: "Climate Resilience Lab",
                parentPostId: nil,
                stageId: "stage-2",
                stageName: "Stage 2 · Proposals",
                handle: "open-playbooks",
                url: "https://alkem.io/hub/climate-lab/posts/open-playbooks",
                title: "Municipal Flood Response Playbooks",
                tagline: "Submit local SOPs for peer review before October.",
                description: "Share existing response checklists so partner teams can harmonize alert thresholds across participating river districts.",
                tags: ["playbooks"],
                sortOrder: 2,
                status: .published,
                contentKind: .text,
                responseKind: "PROPOSAL",
                responseCount: 4,
                commentsEnabled: true,
                author: FfiSpaceActorSummary(
                    id: "actor-nora",
                    displayName: "Nora Chen",
                    handle: "norachen",
                    actorType: "USER",
                    avatarMxc: nil,
                    avatarMonogram: "NC",
                    avatarColorIndex: 5
                ),
                createdAtMs: 1_759_950_000_000,
                updatedAtMs: 1_759_950_000_000,
                reactionTotal: 3,
                myReactionEmoji: nil,
                room: FfiPostRoomRef(id: "room-comments-2", kind: .comments, messageCount: 0, lastMessageAtMs: nil, canCreateMessage: true, canReact: true),
                can: FfiPostCan(read: true, update: false, delete: false, respond: true, readAllResponses: true, comment: true, react: true, vote: false),
                document: nil,
                poll: nil,
                event: nil,
                link: nil,
                gallery: [],
                curatedContributors: [],
                curatedSpaces: []
            ),
        ]
    }

    private let sampleMessages: [FfiTimelineItem] = [
        FfiTimelineItem(
            id: "msg-1",
            matrixEventId: "$msg-1",
            roomId: "room-comments-1",
            senderId: "@elena:alkem.io",
            senderName: "Elena Novak",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "EN",
            senderAvatarColorIndex: 2,
            timestampMs: 1_760_000_010_000,
            bodyPlain: "Hydrological baselines for North River are attached in the proposal doc.",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true
        ),
        FfiTimelineItem(
            id: "msg-target-7",
            matrixEventId: "$msg-target-7",
            roomId: "room-comments-1",
            senderId: "@liam:alkem.io",
            senderName: "Liam Brooks",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "LB",
            senderAvatarColorIndex: 3,
            timestampMs: 1_760_000_020_000,
            bodyPlain: "@alex Could you confirm whether we include the municipal sensor budget in Q3?",
            bodyHtml: nil,
            richBlocks: [],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true
        ),
    ]

    override func acquireRoomInterest(roomUuid: String, kind: FfiRoomKind) async throws -> UInt64 {
        if let gate = acquireGatesByRoomId[roomUuid] {
            await gate.enterAndWait()
        }
        let id = nextLeaseId
        nextLeaseId += 1
        acquiredLeases.append((roomUuid, kind, id))
        return id
    }
    override func releaseRoomInterest(leaseId: UInt64) async throws { releasedLeaseIds.append(leaseId) }
    override func setRoomInterestSlot(slot: String, roomUuid: String?, kind: FfiRoomKind) async throws {
        if let roomUuid, let gate = acquireGatesByRoomId[roomUuid] {
            await gate.enterAndWait()
        }
        slotUpdates.append((slot, roomUuid, kind))
        if let roomUuid {
            activeSlots[slot] = roomUuid
        } else {
            activeSlots.removeValue(forKey: slot)
        }
    }
    override func clearAllRoomInterestSlots() async throws {
        clearAllSlotsCount += 1
        activeSlots.removeAll()
    }
    override func resolveAlkemioLink(url: String) async throws -> FfiAlkemioLinkTarget {
        resolvedLinksByUrl[url] ?? .externalUrl(url: url)
    }
    override func fetchDocumentPdf(documentUuid: String) async throws -> FfiCachedPdfDocument {
        if let gate = pdfFetchGatesByDocId[documentUuid] {
            await gate.enterAndWait()
        }
        pdfFetchCallCount += 1
        return FfiCachedPdfDocument(
            documentId: documentUuid,
            title: "Hydrology Audit 2026.pdf",
            localPath: samplePdfPath,
            filename: "hydrology-audit-2026.pdf",
            sizeBytes: 4096,
            url: "https://alkem.io/docs/\(documentUuid)",
            discussionRoomId: "room-comments-1"
        )
    }
    override func fetchRoomMessageContext(roomUuid: String, eventUuid: String, limit: UInt32) async throws -> FfiRoomMessageContextPage {
        contextFetches.append((roomUuid, eventUuid))
        return FfiRoomMessageContextPage(
            items: sampleMessages + extraLiveMessages,
            targetEventFound: true,
            startToken: nil,
            endToken: nil
        )
    }
    override func listMySpaces() async throws -> [FfiSpaceSummary] { sampleSpaces }
    override func cachedSpaces() throws -> [FfiSpaceSummary] { sampleSpaces }
    override func getSpaceDetail(spaceUuid: String) async throws -> FfiSpaceDetail? {
        let summary = sampleSpaces.first(where: { $0.id == spaceUuid }) ?? sampleSpaces[0]
        return FfiSpaceDetail(
            summary: summary,
            description: "Collaborative workspace for regional watershed monitoring and open flood response playbooks.",
            tags: ["climate", "watershed"],
            stages: [
                FfiSpaceStage(id: "stage-1", name: "Stage 1 · Discovery", description: "Baseline river telemetry inventory and municipal partner onboarding.", sortOrder: 1, isCurrent: false, isHidden: false),
                FfiSpaceStage(id: "stage-2", name: "Stage 2 · Proposals", description: "Select pilot basins and harmonize open flood response playbooks.", sortOrder: 2, isCurrent: true, isHidden: false),
                FfiSpaceStage(id: "stage-hidden", name: "Hidden Drafts", description: nil, sortOrder: 3, isCurrent: false, isHidden: true),
            ],
            currentStageId: "stage-2",
            subspaces: [sampleSpaces[1]],
            leads: [
                FfiSpaceActorSummary(
                    id: "actor-elena",
                    displayName: "Elena Novak",
                    handle: "elenanovak",
                    actorType: "USER",
                    avatarMxc: nil,
                    avatarMonogram: "EN",
                    avatarColorIndex: 2
                )
            ],
            host: nil,
            videoCallUrl: "https://meet.alkem.io/climate-lab",
            updatesRoomId: "room-updates-1",
            membership: FfiSpaceMembershipSummary(
                status: .member,
                roles: ["MEMBER"],
                requestId: nil,
                requestAvailableEvents: [],
                wouldJoin: []
            ),
            can: FfiSpaceCan(read: true, update: false, createPost: true, createEvent: false, createDocument: true, invite: false, readActivity: true, join: false, apply: false)
        )
    }
    override func listSpacePosts(spaceUuid: String, stageUuid: String?, kinds: [String]?, order: FfiPostOrder, first: UInt32, after: String?) async throws -> FfiPostPage {
        if let cursor = after, let gate = listPostsGatesByCursor[cursor] {
            await gate.enterAndWait()
        }
        if let stage = stageUuid, let gate = listPostsGatesByStage[stage] {
            await gate.enterAndWait()
        }
        if enablePagination && after == "cursor-page-2" {
            var p = makeSamplePosts()[1]
            p.id = "post-page-2"
            p.title = "Page 2 Hydrological Archive"
            return FfiPostPage(items: [p], endCursor: nil, hasNextPage: false)
        }
        if enablePagination && after == "cursor-stage-2" {
            var p = makeSamplePosts()[1]
            p.id = "post-stage-2-page-2"
            p.title = "Stage 2 Page 2"
            return FfiPostPage(items: [p], endCursor: nil, hasNextPage: false)
        }
        if enablePagination && stageUuid == "stage-1" {
            var p = makeSamplePosts()[0]
            p.id = "post-stage-1"
            p.stageId = "stage-1"
            return FfiPostPage(items: [p], endCursor: nil, hasNextPage: false)
        }
        if enablePagination && stageUuid == "stage-2" {
            var p = makeSamplePosts()[1]
            p.id = "post-stage-2"
            p.stageId = "stage-2"
            return FfiPostPage(items: [p], endCursor: "cursor-stage-2", hasNextPage: true)
        }
        return FfiPostPage(
            items: makeSamplePosts(),
            endCursor: enablePagination ? "cursor-page-2" : nil,
            hasNextPage: enablePagination
        )
    }
    override func listPostResponses(postUuid: String, mineOnly: Bool, order: FfiPostOrder, first: UInt32, after: String?) async throws -> FfiPostPage {
        if enablePagination && after == "resp-page-2" {
            var r2 = makeSamplePosts()[1]
            r2.id = "resp-2"
            r2.title = "South District Flood SOP Draft"
            return FfiPostPage(items: [r2], endCursor: nil, hasNextPage: false)
        }
        var r1 = makeSamplePosts()[1]
        r1.id = "resp-1"
        r1.title = "North District Flood SOP Draft"
        r1.tagline = "Alert threshold playbook for 48-hour river surge warnings."
        return FfiPostPage(
            items: [r1],
            endCursor: enablePagination ? "resp-page-2" : nil,
            hasNextPage: enablePagination
        )
    }
    override func votePoll(postUuid: String, optionUuids: [String]) async throws -> FfiPostItem {
        votedPolls.append((postUuid, optionUuids))
        return makeSamplePosts()[0]
    }
    override func listSpaceMembers(spaceUuid: String, terms: String?, first: UInt32, after: String?) async throws -> FfiSpaceMemberPage {
        FfiSpaceMemberPage(items: [], endCursor: nil, hasNextPage: false)
    }
    override func joinSpace(spaceUuid: String) async throws {}
    override func respondToMembershipRequest(requestUuid: String, event: String) async throws {
        membershipResponses.append((requestUuid, event))
    }
    override func pinSpace(spaceUuid: String, pinned: Bool) throws {
        pinnedCalls.append((spaceUuid, pinned))
    }
    override func listContinueWorking(limit: UInt32) async throws -> [FfiContinueWorkingItem] {
        [
            FfiContinueWorkingItem(
                objectId: "post-poll",
                kind: .post,
                title: "Q3 Priority Poll: Watershed Pilot Sites",
                spaceId: "space-1",
                spaceTitle: "Climate Resilience Lab",
                isLocalDraft: false,
                touchedAtMs: 1_760_000_000_000
            ),
            FfiContinueWorkingItem(
                objectId: "doc-office-1",
                kind: .officeDoc,
                title: "Watershed Proposal.docx",
                spaceId: "space-1",
                spaceTitle: "Climate Resilience Lab",
                isLocalDraft: true,
                touchedAtMs: 1_759_990_000_000
            ),
        ]
    }
    override func getSpaceLensState(spaceUuid: String) throws -> FfiSpaceLensState? { lensStates[spaceUuid] }
    override func setSpaceLensState(state: FfiSpaceLensState) throws { lensStates[state.spaceId] = state }
    override func openWopiDocument(documentUuid: String) async throws -> FfiWopiDocumentSession {
        wopiOpenCallCount += 1
        if shouldFailWopiOpen {
            throw FfiError.Network(message: "503 Service Unavailable")
        }
        return FfiWopiDocumentSession(
            documentId: documentUuid,
            docType: .officeText,
            title: "Watershed Proposal.docx",
            editorUrl: "https://office.alkem.io/browser/dist/cool.html?WOPISrc=doc-office-1",
            token: "tok-1",
            expiresAt: "2026-12-25T18:00:00Z",
            expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000.0) + 3_600_000,
            editDeniedReason: "Read-only permission in this Space",
            canEdit: false
        )
    }
    override func cachedTimeline(roomUuid: String, beforeTsMs: Int64?, limit: UInt32) throws -> [FfiTimelineItem] {
        roomUuid == "room-comments-1" ? (sampleMessages + extraLiveMessages) : []
    }
}
