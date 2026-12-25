import AlkemioFFI
import SwiftUI
import XCTest
@testable import AlkemioAppleKit

#if os(macOS)
import AppKit
#endif

/// Comprehensive unit tests + Light/Dark Visual QA capture for `WP-M7-2b` (Spaces Phase 2)
/// and the iOS `"Edit message"` visibility addendum.
final class WPM7Phase2Tests: XCTestCase {
    // MARK: - 1. Space Application Form Verbatim Question Keys & SortOrder

    @MainActor
    func testSpaceApplicationAnswersPreserveVerbatimQuestionStringsAndExactSortOrder() {
        let q1 = FfiSpaceApplicationQuestion(
            question: "  Why do you want to join?  ",
            required: true,
            maxLength: 300,
            sortOrder: 2.5,
            explanation: "Keep spaces verbatim"
        )
        let q2 = FfiSpaceApplicationQuestion(
            question: "What region do you monitor?",
            required: false,
            maxLength: 120,
            sortOrder: 1.0,
            explanation: nil
        )
        let rawValues: [String: String] = [
            "2.5::  Why do you want to join?  ": "  Sharing hydrology telemetry.  ",
            "1.0::What region do you monitor?": "North River Basin",
        ]
        let answers = SpaceApplicationSheetView.buildSubmissionAnswers(
            questions: [q1, q2],
            rawValuesByKey: rawValues
        )
        XCTAssertEqual(answers.count, 2)
        // Sorted by sortOrder ascending: 1.0 then 2.5
        XCTAssertEqual(answers[0].sortOrder, 1.0)
        XCTAssertEqual(answers[0].question, "What region do you monitor?")
        XCTAssertEqual(answers[0].value, "North River Basin")

        // CRITICAL: question key MUST remain verbatim (untrimmed!), while value is trimmed cleanly.
        XCTAssertEqual(answers[1].sortOrder, 2.5)
        XCTAssertEqual(answers[1].question, "  Why do you want to join?  ")
        XCTAssertEqual(answers[1].value, "Sharing hydrology telemetry.")
    }

    // MARK: - 2. Durable Post Draft Lifecycle (Save, Discard, Publish Guard)

    @MainActor
    func testDurablePostDraftSaveAndDiscardLocallyWithoutAutoPublish() {
        let store = MessengerStore(dataDir: NSTemporaryDirectory())
        store.activeSpaceLensId = "space-1"

        store.beginNewPostDraft(
            spaceId: "space-1",
            parentId: "space-1",
            parentIsPost: false,
            stageId: "stage-1",
            kind: .memo
        )
        XCTAssertTrue(store.showPostComposerSheet)
        guard var draft = store.activePostComposerDraft else {
            return XCTFail("Expected activePostComposerDraft")
        }
        XCTAssertEqual(draft.kind, .memo)
        XCTAssertEqual(draft.publishState, .draft)

        draft.title = "Watershed Calibration Notes"
        draft.initialMarkdown = "# Calibration"
        let saved = store.savePostDraftLocally(draft)
        XCTAssertNotNil(saved)
        XCTAssertEqual(store.draftsForActiveSpace().count, 1)
        XCTAssertEqual(store.draftsForActiveSpace().first?.title, "Watershed Calibration Notes")

        // Saving while publishing must be ignored (publishState owned by Rust core).
        var publishingDraft = draft
        publishingDraft.publishState = .publishing
        publishingDraft.title = "Should Not Overwrite"
        _ = store.savePostDraftLocally(publishingDraft)
        XCTAssertEqual(store.draftsForActiveSpace().first?.title, "Watershed Calibration Notes")

        // Discard clears draft and closes composer.
        store.discardPostDraft(draftId: draft.id)
        XCTAssertTrue(store.draftsForActiveSpace().isEmpty)
        XCTAssertNil(store.activePostComposerDraft)
        XCTAssertFalse(store.showPostComposerSheet)
    }

    // MARK: - 3. Room Watch Toggle & Rollback

    @MainActor
    func testRoomWatchToggleUpdatesWatchedSet() async {
        let store = MessengerStore(dataDir: NSTemporaryDirectory())
        XCTAssertFalse(store.isSpaceRoomWatched("room-updates-1"))

        await store.toggleWatchSpaceRoom(
            roomId: "room-updates-1",
            spaceId: "space-1",
            kind: .updates,
            title: "Climate Resilience Lab"
        )
        XCTAssertTrue(store.isSpaceRoomWatched("room-updates-1"))

        await store.toggleWatchSpaceRoom(
            roomId: "room-updates-1",
            spaceId: "space-1",
            kind: .updates,
            title: "Climate Resilience Lab"
        )
        XCTAssertFalse(store.isSpaceRoomWatched("room-updates-1"))
    }

    // MARK: - 4. Scoped Search Hit Routing

    @MainActor
    func testSearchHitRoutesDocumentSpaceAndChatInApp() async {
        let store = MessengerStore(dataDir: NSTemporaryDirectory())
        var openedDocIds: [String] = []
        store.onOpenDocumentWindow = { openedDocIds.append($0) }

        let memoHit = FfiAlkemioSearchHit(
            id: "doc-memo-hit",
            entityType: "COLLABORATION_TOOL",
            title: "Hydrology Spec",
            snippet: "Latest telemetry thresholds",
            url: "https://alkem.io/memo/doc-memo-hit",
            scoreMillis: 980,
            matchedFields: ["title"],
            spaceId: "space-1",
            spaceTitle: "Climate Resilience Lab",
            parentPostId: nil,
            parentPostTitle: nil,
            documentKind: .memo,
            roomId: nil
        )
        await store.openSearchHit(memoHit)
        XCTAssertEqual(openedDocIds, ["doc-memo-hit"])
        XCTAssertFalse(store.showSpaceSearchSheet)

        let chatHit = FfiAlkemioSearchHit(
            id: "msg-hit",
            entityType: "MESSAGE",
            title: "Telemetry Team",
            snippet: "Calibration check",
            url: nil,
            scoreMillis: 850,
            matchedFields: ["body"],
            spaceId: nil,
            spaceTitle: nil,
            parentPostId: nil,
            parentPostTitle: nil,
            documentKind: nil,
            roomId: "room-dm-1"
        )
        await store.openSearchHit(chatHit)
        XCTAssertEqual(store.selectedNavSection, .chats)
        XCTAssertEqual(store.selectedRoomId, "room-dm-1")
    }

    // MARK: - 5. Platform Forum State & Live Event Handling

    @MainActor
    func testPlatformForumNavigationAndAllLiveEventVariants() async {
        let store = MessengerStore(dataDir: NSTemporaryDirectory())
        store.appPreferences.experimentalSpacesEnabled = true
        let forumPost = makePhase2Post(id: "forum-post-1", title: "Open Sensor Standards 2026", spaceId: "forum-1")
        let cat = FfiForumCategoryView(
            id: "cat-general",
            handle: "general",
            title: "General Discussions",
            archived: false,
            canCreatePost: true,
            posts: [forumPost]
        )
        store.platformForum = FfiForumView(id: "forum-1", canRead: true, categories: [cat])
        await store.openPlatformForum()
        XCTAssertTrue(store.isPlatformForumActive)
        XCTAssertEqual(store.activeForumCategory?.id, "cat-general")
        XCTAssertEqual(store.selectedForumPost?.id, "forum-post-1")

        // Variant 1: notificationsUnreadCountChanged
        await store.handleSpaceLiveEvent(.notificationsUnreadCountChanged(count: 7))
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 7)

        // Variant 2: forumDiscussionCreated
        let newForumPost = makePhase2Post(id: "forum-post-2", title: "Winter Buoy Deployment", spaceId: "forum-1", stageId: "cat-general")
        await store.handleSpaceLiveEvent(.forumDiscussionCreated(forumId: "forum-1", post: newForumPost))
        XCTAssertEqual(store.activeForumCategory?.posts.first?.id, "forum-post-2")
        XCTAssertEqual(store.spaceLiveToastMessage, ClarityStrings.spacesLiveUpdated)

        // Variant 3: postChanged
        let updatedPost = makePhase2Post(id: "forum-post-2", title: "Winter Buoy Deployment (Updated)", spaceId: "forum-1", stageId: "cat-general")
        await store.handleSpaceLiveEvent(.postChanged(post: updatedPost))
        XCTAssertEqual(store.activeForumCategory?.posts.first?.title, "Winter Buoy Deployment (Updated)")

        // Variant 4: responseCreated
        store.reviewModePostId = "callout-99"
        let newResp = makePhase2Post(id: "resp-new", title: "Estuary Response", spaceId: "space-1")
        await store.handleSpaceLiveEvent(.responseCreated(parentPostId: "callout-99", response: newResp))
        XCTAssertEqual(store.reviewResponses.first?.id, "resp-new")

        // Variant 5: nil (lagged refresh) does not crash
        await store.handleSpaceLiveEvent(nil)
    }

    // MARK: - 6. Rust `postNeedsUserAttention` + Case-Insensitive iOS Edit Message Check

    @MainActor
    func testPostNeedsUserAttentionAndCaseInsensitiveCanEditMessage() {
        XCTAssertTrue(postNeedsUserAttention(hasOpenUnvotedPoll: true, canVote: true))
        XCTAssertFalse(postNeedsUserAttention(hasOpenUnvotedPoll: true, canVote: false))
        XCTAssertFalse(postNeedsUserAttention(hasOpenUnvotedPoll: false, canVote: true))

        let ownMessage = FfiTimelineItem(
            id: "evt-1",
            matrixEventId: "$evt-1",
            roomId: "room-1",
            senderId: "@AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE:alkem.io",
            senderName: "Elena Novak",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "EN",
            senderAvatarColorIndex: 2,
            timestampMs: 1_760_000_000_000,
            bodyPlain: "Editable message",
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
        XCTAssertTrue(
            MessengerStore.canEditMessage(
                ownMessage,
                myActorId: "@aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee:alkem.io"
            )
        )
        XCTAssertTrue(
            MessengerStore.canDeleteMessage(
                ownMessage,
                myActorId: "@aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee:alkem.io"
            )
        )
        // Exact status verb matching (never mislabel UNPUBLISH as Publish now; hide unknown verbs)
        XCTAssertEqual(SpaceDetailReaderView.localizedStatusEventLabel("PUBLISH"), ClarityStrings.spacesPostPublish)
        XCTAssertEqual(SpaceDetailReaderView.localizedStatusEventLabel("UNPUBLISH"), "Unpublish")
        XCTAssertEqual(SpaceDetailReaderView.localizedStatusEventLabel("ARCHIVE"), ClarityStrings.spacesPostArchive)
        XCTAssertNil(SpaceDetailReaderView.localizedStatusEventLabel("INTERNAL_TRANSITION_X"))
    }

    @MainActor
    private func makeMockStore() -> (MessengerStore, MockAlkemioClient) {
        let mock = MockAlkemioClient()
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemorySecureStore(),
            clientFactory: { _, _ in mock }
        )
        store.client = mock
        return (store, mock)
    }

    @MainActor
    func testPublishDraftPreservesCoreLastErrorAndFencesSessionEpoch() async {
        let (store, mock) = makeMockStore()
        store.activeSpaceLensId = "space-1"
        store.activeSpaceStageId = "stage-2"

        store.beginNewPostDraft(spaceId: "space-1", parentId: "space-1", parentIsPost: false, stageId: "stage-2", kind: .text)
        guard var draft = store.activePostComposerDraft else {
            return XCTFail("Expected active draft")
        }
        draft.title = "Proposal"
        _ = store.savePostDraftLocally(draft)

        // 1. Failure preserves Rust core's durable `lastError` ("check the Space before retrying")
        mock.publishPostDraftHandler = { draftId in
            if let idx = mock.mockedPostDrafts.firstIndex(where: { $0.id == draftId }) {
                mock.mockedPostDrafts[idx].publishState = .failed
                mock.mockedPostDrafts[idx].lastError = "Network timed out — check the Space before retrying."
            }
            throw FfiError.Network(message: "transport timeout")
        }
        let failedResult = await store.publishPostDraft(draftId: draft.id)
        XCTAssertNil(failedResult)
        XCTAssertEqual(
            store.spacePostDrafts.first(where: { $0.id == draft.id })?.lastError,
            "Network timed out — check the Space before retrying."
        )
        XCTAssertEqual(
            store.activePostComposerDraft?.lastError,
            "Network timed out — check the Space before retrying."
        )

        // 2. Session epoch fencing: signing out mid-flight discards stale publish result
        let publishedPost = makePhase2Post(id: "post-pub-1", title: "Proposal", spaceId: "space-1", stageId: "stage-2")
        mock.publishPostDraftHandler = { _ in
            await store.signOut()
            return FfiCreatedPostResult(post: publishedPost, createdDocumentId: nil, omissions: [])
        }
        let fencedResult = await store.publishPostDraft(draftId: draft.id)
        XCTAssertNil(fencedResult)
        XCTAssertFalse(store.activeSpacePosts.contains(where: { $0.id == "post-pub-1" }))

        // 3. Successful publish inserts matching top-level post
        store.client = mock
        store.activeSpaceLensId = "space-1"
        store.activeSpaceStageId = "stage-2"
        mock.publishPostDraftHandler = { draftId in
            mock.mockedPostDrafts.removeAll { $0.id == draftId }
            return FfiCreatedPostResult(post: publishedPost, createdDocumentId: nil, omissions: [])
        }
        let okResult = await store.publishPostDraft(draftId: draft.id)
        XCTAssertEqual(okResult?.post.id, "post-pub-1")
        XCTAssertTrue(store.activeSpacePosts.contains(where: { $0.id == "post-pub-1" }))
    }

    @MainActor
    func testSessionEpochFencesReactApplyAndStaleSearch() async {
        let (store, mock) = makeMockStore()
        let post = makePhase2Post(id: "post-r1", title: "React target", spaceId: "space-1", reactionTotal: 0)
        store.activeSpacePosts = [post]

        // 1. React fenced by sessionEpoch (sign-out mid-flight)
        mock.reactToPostHandler = { postUuid, emoji in
            await store.signOut()
            return FfiPostReactionSummary(postId: postUuid, total: 1, emojis: [emoji ?? "👍"], myReactionEmoji: emoji, allowed: ["👍"])
        }
        let fencedReact = await store.reactToSpacePost(postId: "post-r1", emoji: "👍")
        XCTAssertNil(fencedReact)
        XCTAssertTrue(store.activeSpacePosts.isEmpty)
        store.client = mock

        // 2. Apply conflict marks Space applied & closes sheet cleanly
        store.showSpaceApplicationSheet = true
        mock.applyToSpaceHandler = { _, _ in
            throw FfiError.InvalidArgument(message: "User has already applied to this space")
        }
        let conflictOk = await store.submitSpaceApplication(spaceId: "space-apply-1", answers: [])
        XCTAssertTrue(conflictOk)
        XCTAssertTrue(store.appliedSpaceIds.contains("space-apply-1"))
        XCTAssertFalse(store.showSpaceApplicationSheet)

        // 3. Stale search fenced by `clearSpaceSearch()` epoch bump
        store.spaceSearchQuery = "watershed"
        mock.searchAlkemioHandler = { _ in
            await MainActor.run { store.clearSpaceSearch() }
            return [FfiAlkemioSearchBucket(category: "FRAMINGS", total: 1, cursor: nil, hits: [])]
        }
        await store.runSpaceSearch(loadMore: false)
        XCTAssertTrue(store.spaceSearchBuckets.isEmpty)
        XCTAssertFalse(store.isSearchingSpaces)
    }

    @MainActor
    func testLiveEventsPostChangedFilteringAndPersistedOpenedMentionsOnNext() async {
        let (store, mock) = makeMockStore()
        store.appPreferences.experimentalSpacesEnabled = true
        store.activeSpaceLensId = "space-1"
        store.activeSpaceStageId = "stage-2"

        // `.postChanged` ignores responses (`parentPostId != nil`) and other-stage posts
        let responsePost = makePhase2Post(
            id: "resp-1", title: "Response", spaceId: "space-1", parentPostId: "callout-1", stageId: "stage-2"
        )
        let otherStagePost = makePhase2Post(
            id: "other-stage-1", title: "Other stage", spaceId: "space-1", parentPostId: nil, stageId: "stage-1"
        )
        let matchingPost = makePhase2Post(
            id: "match-1", title: "Matching stage", spaceId: "space-1", parentPostId: nil, stageId: "stage-2"
        )
        await store.handleSpaceLiveEvent(.postChanged(post: responsePost))
        await store.handleSpaceLiveEvent(.postChanged(post: otherStagePost))
        await store.handleSpaceLiveEvent(.postChanged(post: matchingPost))
        XCTAssertEqual(store.activeSpacePosts.map(\.id), ["match-1"])

        // Live subscription lifecycle cancels cleanly on stop
        await store.startSpaceLiveEventsSubscription()
        XCTAssertNotNil(store.spaceLiveSubscription)
        store.stopSpaceLiveEventsSubscription()
        XCTAssertNil(store.spaceLiveSubscription)

        // Persisted opened mentions via `completeActivityAttention` survive mark-read rollback
        let mention = FfiAlkemioNotificationItem(
            id: "11111111-1111-4111-8111-111111111111",
            category: "COMMENT",
            kind: "MENTION",
            title: "Mentioned you",
            body: "Check this out",
            actorName: "Elena Novak",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EN",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_760_000_000_000,
            browserUrl: nil,
            documentTarget: nil,
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: "space-1",
            targetSpaceName: "Climate Resilience Lab",
            targetPostId: "match-1",
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )
        store.alkemioNotifications = [mention]
        store.completeActivityAttention(notificationId: mention.id)
        XCTAssertTrue(mock.mockedOpenedActivityItemIds.contains(mention.id))
        XCTAssertTrue(store.persistedOpenedActivityItemIds.contains(mention.id))
        // Simulate mark-read failure rollback -> persisted opened mention must stay completed!
        store.alkemioNotificationsMarkReadOverride = { (_: [String]) async throws -> UInt32 in
            throw FfiError.Network(message: "offline")
        }
        let ok = await store.markAlkemioNotificationRead(id: mention.id)
        XCTAssertFalse(ok)
        XCTAssertTrue(store.completedActivityQueueItemIds.contains(mention.id))
    }

    func testTimelineViewportReadReceiptBlockedWhenSurfaceHidden() {
        XCTAssertFalse(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: true,
                isWindowVisible: true,
                isSurfaceVisible: false
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: false,
                isWindowVisible: true,
                isSurfaceVisible: true
            )
        )
        XCTAssertTrue(
            TimelineViewportPlanner.canAcknowledgeViewportReadReceipt(
                isAppActive: true,
                isWindowVisible: true,
                isSurfaceVisible: true
            )
        )
    }

    @MainActor
    func testCachedActivityNeedsYouBadgeCountStaysConsistentAcrossMutationsAndSignOut() async {
        let (store, _) = makeMockStore()
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 0)

        let spaceUuid = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        let reqUuid = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        let pollPostUuid = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"

        let mentionItem = FfiAlkemioNotificationItem(
            id: "11111111-1111-4111-8111-111111111111",
            category: "MENTION",
            kind: "comment_mention",
            title: "Watershed Mention",
            body: "Please review sensor thresholds",
            actorName: "Elena Novak",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EN",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_760_000_000_000,
            browserUrl: nil,
            documentTarget: nil,
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: spaceUuid,
            targetSpaceName: "Climate Resilience Lab",
            targetPostId: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )
        let inviteItem = FfiAlkemioNotificationItem(
            id: "22222222-2222-4222-8222-222222222222",
            category: "INVITATION",
            kind: "invitation_received",
            title: "Space Invitation",
            body: "Invited you to Climate Resilience Lab",
            actorName: "Elena Novak",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EN",
            actorAvatarColorIndex: 2,
            isRead: false,
            createdAtMs: 1_760_000_001_000,
            browserUrl: nil,
            documentTarget: nil,
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: spaceUuid,
            targetSpaceName: "Climate Resilience Lab",
            targetPostId: nil,
            targetRequestId: reqUuid,
            invitationAction: FfiInvitationAction(
                requestId: reqUuid,
                spaceId: spaceUuid,
                acceptEvent: "ACCEPT",
                rejectEvent: "REJECT"
            ),
            briefingSection: .needsYou
        )
        let pollItem = FfiAlkemioNotificationItem(
            id: "33333333-3333-4333-8333-333333333333",
            category: "POLL",
            kind: "poll_created",
            title: "Vote on pilot site",
            body: "Poll closes Friday",
            actorName: "Elena Novak",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EN",
            actorAvatarColorIndex: 3,
            isRead: false,
            createdAtMs: 1_760_000_002_000,
            browserUrl: nil,
            documentTarget: nil,
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: spaceUuid,
            targetSpaceName: "Climate Resilience Lab",
            targetPostId: pollPostUuid,
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )

        // 1. Load notifications -> cached badge reflects all 3 Needs You items
        store.alkemioNotifications = [mentionItem, inviteItem, pollItem]
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 3)

        // 2. Complete personal mention attention -> drops to 2
        store.completeActivityAttention(notificationId: mentionItem.id)
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 2)

        // 3. Respond to invitation -> drops to 1
        store.respondedRequestIds.insert(reqUuid)
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 1)

        // 4. Vote on poll -> drops to 0
        store.votedPollPostIds.insert(pollPostUuid)
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 0)

        // 5. Fresh unread mention -> count is 1, then sign out resets cleanly to 0
        let freshMention = FfiAlkemioNotificationItem(
            id: "44444444-4444-4444-8444-444444444444",
            category: "MENTION",
            kind: "comment_mention",
            title: "Fresh Mention",
            body: "Follow-up question",
            actorName: "Elena Novak",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EN",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_760_000_003_000,
            browserUrl: nil,
            documentTarget: nil,
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: spaceUuid,
            targetSpaceName: "Climate Resilience Lab",
            targetPostId: nil,
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )
        store.alkemioNotifications = [freshMention]
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 1)
        await store.signOut()
        XCTAssertEqual(store.activityNeedsYouBadgeCount, 0)
    }

    @MainActor
    func testSpacesNavSwitchRespectsStalenessWindow() async {
        let (store, mock) = makeMockStore()
        store.appPreferences.experimentalSpacesEnabled = true
        let space = FfiSpaceSummary(
            id: "11111111-1111-4111-8111-111111111111",
            parentId: nil,
            parentTitle: nil,
            handle: "climate-lab",
            displayName: "Climate Resilience Lab",
            tagline: nil,
            url: nil,
            kind: .space,
            status: .active,
            depth: 0,
            audience: .public,
            memberCount: 12,
            currentStageName: nil,
            avatarMonogram: "CR",
            avatarColorIndex: 1,
            isPinnedLocal: false,
            lastParticipatedAtMs: nil
        )
        mock.mockedSpaces = [space]
        store.spacesRefreshStalenessInterval = 60

        // 1. First switch to Spaces hydrates cachedSpaces synchronously & fires remote refresh
        store.selectNavSection(.spaces)
        XCTAssertEqual(store.spaces.count, 1)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mock.listMySpacesCallCount, 1)
        XCTAssertNotNil(store.lastSpacesRefreshAt)

        // 2. Switching back to Chats and returning within 60s does NOT fire redundant listMySpaces
        store.selectNavSection(.chats)
        store.selectNavSection(.spaces)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mock.listMySpacesCallCount, 1)

        // 3. Once stale (>60s), switching to Spaces refreshes again
        store.lastSpacesRefreshAt = Date().addingTimeInterval(-120)
        store.selectNavSection(.chats)
        store.selectNavSection(.spaces)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mock.listMySpacesCallCount, 2)
    }

    @MainActor
    func testExperimentalSpacesDefaultOffToggleOnBootstrapsAndToggleOffTearsDown() async {
        XCTAssertFalse(FfiAppPreferences.defaultPreferences.experimentalSpacesEnabled)
        let (store, mock) = makeMockStore()
        XCTAssertFalse(store.experimentalSpacesEnabled)

        // When OFF: Spaces navigation entrypoints are cleanly gated
        store.selectNavSection(.spaces)
        XCTAssertFalse(store.isSpacesSectionActive)
        store.handleSpacesRailTap()
        XCTAssertFalse(store.isSpacesSectionActive)
        await store.selectSpaceLens("11111111-1111-4111-8111-111111111111")
        XCTAssertNil(store.activeSpaceLensId)
        await store.openPlatformForum()
        XCTAssertFalse(store.isPlatformForumActive)
        XCTAssertEqual(mock.listMySpacesCallCount, 0)

        // When OFF: live `.notificationsUnreadCountChanged` still updates Activity unread count,
        // while Space-specific live events are ignored
        await store.handleSpaceLiveEvent(.notificationsUnreadCountChanged(count: 4))
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 4)
        let ignoredPost = makePhase2Post(id: "post-ignored-off", title: "Ignored", spaceId: "space-1")
        store.activeSpaceLensId = "space-1"
        await store.handleSpaceLiveEvent(.postChanged(post: ignoredPost))
        XCTAssertTrue(store.activeSpacePosts.isEmpty)
        store.activeSpaceLensId = nil

        // When OFF: Space notification in `openNotificationTarget` falls back to external browser
        let spaceNotif = FfiAlkemioNotificationItem(
            id: "55555555-5555-4555-8555-555555555555",
            category: "POST",
            kind: "post_created",
            title: "New Proposal",
            body: "Check out the new proposal",
            actorName: "Elena Novak",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EN",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_760_000_000_000,
            browserUrl: "https://alkem.io/hub/climate-lab/posts/post-1",
            documentTarget: nil,
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: "11111111-1111-4111-8111-111111111111",
            targetSpaceName: "Climate Resilience Lab",
            targetPostId: "post-1",
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .moved
        )
        var openedExternalUrls: [URL] = []
        store.openNotificationTarget(spaceNotif, openInBrowser: { openedExternalUrls.append($0) }, forceBrowser: false)
        XCTAssertEqual(openedExternalUrls.map(\.absoluteString), ["https://alkem.io/hub/climate-lab/posts/post-1"])
        XCTAssertNil(store.activeSpaceLensId)

        // Toggle OFF -> ON via updateAppPreferences triggers Spaces bootstrap
        var enabledPrefs = FfiAppPreferences.defaultPreferences
        enabledPrefs.experimentalSpacesEnabled = true
        await store.updateAppPreferences(enabledPrefs)
        XCTAssertTrue(store.experimentalSpacesEnabled)
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertGreaterThanOrEqual(mock.listMySpacesCallCount, 1)
        XCTAssertNotNil(store.spaceLiveSubscription)

        // Navigate into Spaces while ON
        store.selectNavSection(.spaces)
        XCTAssertTrue(store.isSpacesSectionActive)
        store.activeSpaceLensId = "11111111-1111-4111-8111-111111111111"

        // Toggle ON -> OFF tears down Spaces runtime state and returns cleanly to `.chats`,
        // while keeping `spaceLiveSubscription` alive for `.notificationsUnreadCountChanged`!
        var disabledPrefs = enabledPrefs
        disabledPrefs.experimentalSpacesEnabled = false
        await store.updateAppPreferences(disabledPrefs)
        XCTAssertFalse(store.experimentalSpacesEnabled)
        XCTAssertEqual(store.selectedNavSection, .chats)
        XCTAssertFalse(store.isSpacesSectionActive)
        XCTAssertNil(store.activeSpaceLensId)
        XCTAssertFalse(store.isPlatformForumActive)
        XCTAssertNotNil(store.spaceLiveSubscription)
    }

    func testFolderDragTargetIndexAndReorderAcrossBuiltInAndCustomFolders() {
        let orderedIds = ["all", "unread", "people", "groups", "custom-1", "custom-2"]
        let frames: [String: CGRect] = [
            "all": CGRect(x: 12, y: 2, width: 42, height: 26),
            "unread": CGRect(x: 59, y: 2, width: 64, height: 26),
            "people": CGRect(x: 128, y: 2, width: 62, height: 26),
            "groups": CGRect(x: 195, y: 2, width: 64, height: 26),
            "custom-1": CGRect(x: 264, y: 2, width: 70, height: 26),
            "custom-2": CGRect(x: 339, y: 2, width: 70, height: 26),
        ]

        // Leading clamp, direct hit, inter-chip gap snap, and trailing clamp
        XCTAssertEqual(FolderStripView.targetFolderId(forDragX: 0, orderedIds: orderedIds, framesById: frames), "all")
        XCTAssertEqual(FolderStripView.targetFolderId(forDragX: 150, orderedIds: orderedIds, framesById: frames), "people")
        XCTAssertEqual(FolderStripView.targetFolderId(forDragX: 262, orderedIds: orderedIds, framesById: frames), "custom-1")
        XCTAssertEqual(FolderStripView.targetFolderId(forDragX: 500, orderedIds: orderedIds, framesById: frames), "custom-2")

        // Moving built-in `groups` to the very front (before `all`)
        let builtInMoved = FolderStripView.reorderedFolderIds(
            allFolderIds: orderedIds,
            movingId: "groups",
            targetId: "all"
        )
        XCTAssertEqual(builtInMoved, ["groups", "all", "unread", "people", "custom-1", "custom-2"])

        // Moving `custom-2` between `all` and `people` (onto `unread`)
        let customMoved = FolderStripView.reorderedFolderIds(
            allFolderIds: orderedIds,
            movingId: "custom-2",
            targetId: "unread"
        )
        XCTAssertEqual(customMoved, ["all", "custom-2", "unread", "people", "groups", "custom-1"])

        // Dropping onto self is a no-op
        XCTAssertNil(FolderStripView.reorderedFolderIds(allFolderIds: orderedIds, movingId: "all", targetId: "all"))
    }

    @MainActor
    func testBadgeModeTransitionsAndSignOutEmitOnUnreadBadgeChanged() async {
        let (store, _) = makeMockStore()
        var emittedLabels: [String?] = []
        store.onUnreadBadgeChanged = { label in
            emittedLabels.append(label)
        }

        // Seed 2 unread chats with 5 total unread messages
        store.badgeSummary = FfiBadgeSummary(unreadChats: 2, unreadMessages: 5, mentions: 1)

        // 1. unreadMessages -> emits "5"
        var prefs = FfiAppPreferences.defaultPreferences
        prefs.badgeMode = .unreadMessages
        await store.updateAppPreferences(prefs)
        XCTAssertEqual(store.effectiveBadgeCount, 5)
        XCTAssertEqual(emittedLabels.last ?? nil, "5")

        // 2. unreadChats -> emits "2"
        prefs.badgeMode = .unreadChats
        await store.updateAppPreferences(prefs)
        XCTAssertEqual(store.effectiveBadgeCount, 2)
        XCTAssertEqual(emittedLabels.last ?? nil, "2")

        // 3. off -> emits nil (0)
        prefs.badgeMode = .off
        await store.updateAppPreferences(prefs)
        XCTAssertEqual(store.effectiveBadgeCount, 0)
        XCTAssertNil(emittedLabels.last ?? "unexpected")

        // 4. Re-enable unreadMessages then sign out -> clears badge to nil
        prefs.badgeMode = .unreadMessages
        await store.updateAppPreferences(prefs)
        XCTAssertEqual(emittedLabels.last ?? nil, "5")
        await store.signOut()
        XCTAssertEqual(store.effectiveBadgeCount, 0)
        XCTAssertNil(emittedLabels.last ?? "unexpected")
    }

    @MainActor
    func testBadgeUpdatesAbove99EmitEveryCountTransition() async {
        let (store, _) = makeMockStore()
        var emittedEvents: [(count: UInt32, label: String?)] = []
        store.onUnreadBadgeChanged = { [weak store] label in
            emittedEvents.append((count: store?.effectiveBadgeCount ?? 0, label: label))
        }

        var prefs = FfiAppPreferences.defaultPreferences
        prefs.badgeMode = .unreadMessages

        // 100 -> 250 -> 140 -> 140 (no-op) -> 0
        store.badgeSummary = FfiBadgeSummary(unreadChats: 5, unreadMessages: 100, mentions: 0)
        await store.updateAppPreferences(prefs)

        store.badgeSummary = FfiBadgeSummary(unreadChats: 8, unreadMessages: 250, mentions: 0)
        await store.updateAppPreferences(prefs)

        store.badgeSummary = FfiBadgeSummary(unreadChats: 6, unreadMessages: 140, mentions: 0)
        await store.updateAppPreferences(prefs)

        // Same count (140 -> 140) must NOT emit a duplicate callback.
        await store.updateAppPreferences(prefs)

        store.badgeSummary = FfiBadgeSummary(unreadChats: 0, unreadMessages: 0, mentions: 0)
        await store.updateAppPreferences(prefs)

        XCTAssertEqual(emittedEvents.map(\.count), [100, 250, 140, 0])
        XCTAssertEqual(emittedEvents.map(\.label), ["99+", "99+", "99+", nil])
    }

    @MainActor
    func testUnifiedRustActivityRoutingForStackedItemsAndSpacesFlag() async {
        let (store, _) = makeMockStore()
        XCTAssertFalse(store.experimentalSpacesEnabled)

        let stackedCommentItem = FfiAlkemioNotificationItem(
            id: "notif-comment-1",
            category: "COMMENT",
            kind: "COMMENT_ADDED",
            title: "Roadmap discussion",
            body: "Added a comment",
            actorName: "Sam",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "SA",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_700_000_000_000,
            browserUrl: "https://alkem.io/hub/space-1/post-1",
            documentTarget: nil,
            targetRoomId: "!room-comments:alkem.io",
            targetMessageId: "$evt-1",
            targetSpaceId: "space-1",
            targetSpaceName: "Product",
            targetPostId: "post-1",
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )

        // 1. Compact phone with Spaces OFF: stacked comment item MUST push detail, NEVER open browser.
        XCTAssertEqual(
            store.activityFeedTapAction(for: stackedCommentItem, isCompactPhone: true, forceBrowser: false),
            .selectOrPushDetail
        )
        // Explicit open target with Spaces OFF & supportsStandaloneCommentSheet == false falls back to browser (not comment deep-link).
        XCTAssertEqual(
            store.activityOpenTargetAction(for: stackedCommentItem, forceBrowser: false),
            .openBrowser
        )

        // 2. Stacked Memo/Whiteboard comment item MUST resolve to `.openDocument` even when Spaces is OFF.
        let stackedMemoItem = FfiAlkemioNotificationItem(
            id: "notif-memo-1",
            category: "COMMENT",
            kind: "COMMENT_ADDED",
            title: "Design Doc",
            body: "Commented on doc",
            actorName: "Sam",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "SA",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_700_000_000_000,
            browserUrl: "https://alkem.io/doc/memo-1",
            documentTarget: FfiNotificationDocumentTarget(
                id: "memo-1",
                kind: .memo,
                title: "Design Doc",
                url: "https://alkem.io/doc/memo-1",
                discussionRoomId: "!room-memo:alkem.io"
            ),
            targetRoomId: "!room-memo:alkem.io",
            targetMessageId: "$evt-2",
            targetSpaceId: "space-1",
            targetSpaceName: "Product",
            targetPostId: "post-1",
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )
        XCTAssertEqual(
            store.activityFeedTapAction(for: stackedMemoItem, isCompactPhone: true, forceBrowser: false),
            .openDocument
        )
        XCTAssertEqual(
            store.activityOpenTargetAction(for: stackedMemoItem, forceBrowser: false),
            .openDocument
        )

        // 3. `DocumentKind.other` is NOT a native document target -> pushes detail on phone.
        let otherDocItem = FfiAlkemioNotificationItem(
            id: "notif-other-1",
            category: "DOCUMENTS",
            kind: "DOCUMENT_UPDATED",
            title: "External Deck",
            body: "Updated link",
            actorName: "Sam",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "SA",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_700_000_000_000,
            browserUrl: "https://alkem.io/other/1",
            documentTarget: FfiNotificationDocumentTarget(
                id: "other-1",
                kind: .other,
                title: "External Deck",
                url: "https://alkem.io/other/1"
            ),
            targetRoomId: nil,
            targetMessageId: nil,
            targetSpaceId: nil,
            targetSpaceName: nil,
            targetPostId: nil,
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )
        XCTAssertEqual(
            store.activityFeedTapAction(for: otherDocItem, isCompactPhone: true, forceBrowser: false),
            .selectOrPushDetail
        )
        XCTAssertEqual(
            store.activityOpenTargetAction(for: otherDocItem, forceBrowser: false),
            .openBrowser
        )

        // 4. Matched Chat room beats comment deep-links even when Spaces is OFF.
        let chatRoomId = "11111111-2222-3333-4444-555555555555"
        store.rooms = [
            FfiRoomSummary(
                id: chatRoomId,
                matrixRoomId: "!\(chatRoomId):alkem.io",
                kind: .group,
                title: "Team Chat",
                topic: nil,
                avatarMxc: nil,
                avatarMonogram: "TC",
                avatarColorIndex: 0,
                unreadCount: 1,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: "Hi",
                lastMessageTsMs: 1_700_000_000_000,
                typingActorIds: [],
                isPinned: false,
                isMuted: false,
                isArchived: false,
                isMarkedUnread: false,
                draftText: nil,
                fullyReadEventId: nil,
                fullyReadUpToTsMs: nil,
                peerReadEventId: nil,
                peerReadUpToTsMs: nil,
                directPeerId: nil,
                isVirtualContributor: false,
                canEditInfo: false,
                canInvite: false,
                canKickBan: false,
                canManageRoles: false,
                canResetConversation: false,
                activeCallId: nil,
                activeCallParticipants: [],
                activeCallMemberships: []
            )
        ]
        let chatNotifItem = FfiAlkemioNotificationItem(
            id: "notif-chat-1",
            category: "CHAT",
            kind: "MESSAGE_RECEIVED",
            title: "Team Chat",
            body: "New message",
            actorName: "Sam",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "SA",
            actorAvatarColorIndex: 1,
            isRead: false,
            createdAtMs: 1_700_000_000_000,
            browserUrl: "\(store.connectionConfig.homeserverURL)/?chat=\(chatRoomId)",
            documentTarget: nil,
            targetRoomId: "!room-comments:alkem.io",
            targetMessageId: "$evt-3",
            targetSpaceId: "space-1",
            targetSpaceName: "Product",
            targetPostId: nil,
            targetRequestId: nil,
            invitationAction: nil,
            briefingSection: .needsYou
        )
        XCTAssertEqual(store.matchedChatRoomId(for: chatNotifItem), chatRoomId)
        XCTAssertEqual(
            store.activityFeedTapAction(for: chatNotifItem, isCompactPhone: true, forceBrowser: false),
            .openChatRoom
        )
        XCTAssertEqual(
            store.activityOpenTargetAction(for: chatNotifItem, forceBrowser: false),
            .openChatRoom
        )
    }

    // MARK: - Env-Gated Light & Dark Visual QA Capture (`ALKEMIO_CAPTURE_WPM72B_QA=1`)

    #if os(macOS)
    @MainActor
    func testCaptureWPM72bVisualQAScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPM72B_QA"] == "1" else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPM72B_QA=1 to capture WP-M7-2b Visual QA PNGs.")
        }
        let outDir = URL(fileURLWithPath: "/tmp/alkemio-wpm72b-apple-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func capturePNG<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name,
            filename: String
        ) async throws {
            let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            hosting.frame = CGRect(origin: .zero, size: size)
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: appearance)
            window.contentView = hosting
            window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
            window.orderFront(nil)
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 140_000_000)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds),
                  let png = rep.representation(using: .png, properties: [:])
            else {
                window.orderOut(nil)
                XCTFail("Failed to capture \(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            if let freshPng = rep.representation(using: .png, properties: [:]) {
                try freshPng.write(to: outDir.appendingPathComponent(filename))
            } else {
                try png.write(to: outDir.appendingPathComponent(filename))
            }
            window.orderOut(nil)
        }

        let store = MessengerStore(dataDir: NSTemporaryDirectory())
        store.sessionState = .signedIn
        store.syncStatus = .syncing

        let spaceSummary = FfiSpaceSummary(
            id: "11111111-1111-4111-8111-111111111111",
            parentId: nil,
            parentTitle: nil,
            handle: "climate-lab",
            displayName: "Climate Resilience Lab",
            tagline: "Watershed telemetry and coastal resilience pilots",
            url: "https://alkem.io/hub/climate-lab",
            kind: .space,
            status: .active,
            depth: 0,
            audience: .public,
            memberCount: 42,
            currentStageName: "Proposals",
            avatarMonogram: "CR",
            avatarColorIndex: 1,
            isPinnedLocal: true,
            lastParticipatedAtMs: 1_760_000_000_000
        )
        let appForm = FfiSpaceApplicationForm(
            messageMaxLength: 500,
            questions: [
                FfiSpaceApplicationQuestion(
                    question: "What watershed or coastal initiative are you contributing to?",
                    required: true,
                    maxLength: 240,
                    sortOrder: 1.0,
                    explanation: "Helps Space leads connect you with the right working group."
                ),
                FfiSpaceApplicationQuestion(
                    question: "How would you like to collaborate?",
                    required: false,
                    maxLength: 200,
                    sortOrder: 2.0,
                    explanation: "Optional — e.g. field data, hydrology review, or local coordination."
                ),
            ],
            description: "Climate Resilience Lab welcomes researchers, municipal planners, and community monitors working on flood resilience."
        )
        let detail = FfiSpaceDetail(
            summary: spaceSummary,
            description: "Collaborative workspace for watershed telemetry.",
            tags: ["watershed", "telemetry"],
            stages: [
                FfiSpaceStage(id: "stage-1", name: "Discovery", description: "Gather baselines", sortOrder: 1, isCurrent: false, isHidden: false),
                FfiSpaceStage(id: "stage-2", name: "Proposals", description: "Evaluate pilots", sortOrder: 2, isCurrent: true, isHidden: false),
            ],
            currentStageId: "stage-2",
            subspaces: [],
            leads: [],
            host: nil,
            videoCallUrl: nil,
            updatesRoomId: "room-updates-1",
            membership: FfiSpaceMembershipSummary(status: .member, roles: ["MEMBER"], requestId: nil, requestAvailableEvents: [], wouldJoin: []),
            can: FfiSpaceCan(read: true, update: false, createPost: true, createEvent: true, createDocument: true, invite: false, readActivity: true, join: false, apply: true),
            applicationForm: appForm
        )
        store.spaces = [spaceSummary]
        store.activeSpaceLensId = spaceSummary.id
        store.activeSpaceDetail = detail

        // 1. Post Composer (Light & Dark)
        store.beginNewPostDraft(
            spaceId: spaceSummary.id,
            parentId: spaceSummary.id,
            parentIsPost: false,
            stageId: "stage-2",
            kind: .memo
        )
        if var draft = store.activePostComposerDraft {
            draft.title = "North River Telemetry Proposal"
            draft.tagline = "Proposed gauge placements for autumn rollout"
            draft.description = "Initial draft outlining sensor spacing and municipal calibration windows."
            _ = store.savePostDraftLocally(draft)
        }
        try await capturePNG(
            SpacePostComposerView(store: store),
            size: CGSize(width: 620, height: 600),
            appearance: .aqua,
            filename: "01-post-composer-light.png"
        )
        try await capturePNG(
            SpacePostComposerView(store: store),
            size: CGSize(width: 620, height: 600),
            appearance: .darkAqua,
            filename: "02-post-composer-dark.png"
        )

        // 2. Space Lens + Post Detail with Reactions, Add Response, Watch toggle & Local Draft (Light & Dark)
        let postRoom = FfiPostRoomRef(id: "room-comments-1", kind: .comments, messageCount: 2, lastMessageAtMs: 1_760_000_200_000, canCreateMessage: true, canReact: true)
        let reactedPost = makePhase2Post(
            id: "post-callout-1",
            title: "Municipal Flood Response Playbooks",
            spaceId: spaceSummary.id,
            stageId: "stage-2",
            responseKind: "PLAYBOOK",
            responseCount: 3,
            room: postRoom,
            reactionTotal: 5,
            myReactionEmoji: "👍",
            reactionEmojis: ["👍", "💡", "🎉"],
            allowedReactionEmojis: ["👍", "❤️", "🎉", "💡", "🙏"],
            availableEvents: ["ARCHIVE"]
        )
        store.activeSpacePosts = [reactedPost]
        store.selectedSpacePostId = reactedPost.id
        store.selectNavSection(.spaces)
        store.watchedSpaceRoomIds.insert("room-comments-1")
        store.spaceDiscussion = SpaceDiscussionContext(
            roomId: "room-comments-1",
            roomKind: .comments,
            title: reactedPost.title,
            items: [
                FfiTimelineItem(
                    id: "evt-c1", matrixEventId: "$evt-c1", roomId: "room-comments-1",
                    senderId: "@elena:alkem.io", senderName: "Elena Novak",
                    senderAvatarMxc: nil, senderAvatarMonogram: "EN", senderAvatarColorIndex: 2,
                    timestampMs: 1_760_000_200_000,
                    bodyPlain: "Added flood-gate trigger thresholds for North River.",
                    bodyHtml: nil, richBlocks: [], mentionedUserIds: [], mentionsRoom: false,
                    mediaMxcUri: nil, mediaMimeType: nil, mediaFilename: nil,
                    isVoiceNote: false, isRedacted: false, isEdited: false,
                    replyToId: nil, threadRootId: nil, threadReplyCount: 0,
                    reactions: [], sendState: .sent, localEchoId: nil, serverTsObserved: true
                )
            ],
            canSend: true,
            isLoading: false
        )
        try await capturePNG(
            MessengerShellView(store: store),
            size: CGSize(width: 1280, height: 760),
            appearance: .aqua,
            filename: "03-post-reactions-watch-light.png"
        )
        try await capturePNG(
            MessengerShellView(store: store),
            size: CGSize(width: 1280, height: 760),
            appearance: .darkAqua,
            filename: "04-post-reactions-watch-dark.png"
        )

        // 3. Scoped Search Sheet (Light & Dark)
        // 3. Server-Backed Scoped Search with `This stage` scope chip (Light & Dark)
        store.activeSpaceStageId = "stage-2"
        store.spaceSearchQuery = "watershed"
        store.spaceSearchScope = .currentSpace
        store.spaceSearchBuckets = [
            FfiAlkemioSearchBucket(
                category: "COLLABORATION_TOOLS",
                total: 2,
                cursor: "cur-2",
                hits: [
                    FfiAlkemioSearchHit(
                        id: "doc-memo-1", entityType: "COLLABORATION_TOOL",
                        title: "Q3 Watershed Field Notes",
                        snippet: "Confirm North River telemetry thresholds with municipal leads.",
                        url: "https://alkem.io/memo/doc-memo-1",
                        scoreMillis: 960, matchedFields: ["title"],
                        spaceId: spaceSummary.id, spaceTitle: "Climate Resilience Lab",
                        parentPostId: nil, parentPostTitle: nil, documentKind: .memo, roomId: nil
                    ),
                ]
            ),
            FfiAlkemioSearchBucket(
                category: "FRAMINGS",
                total: 1,
                cursor: nil,
                hits: [
                    FfiAlkemioSearchHit(
                        id: reactedPost.id, entityType: "FRAMING",
                        title: "Municipal Flood Response Playbooks",
                        snippet: "Share local SOPs for 48-hour river surge warnings.",
                        url: "https://alkem.io/hub/climate-lab/posts/post-callout-1",
                        scoreMillis: 890, matchedFields: ["title"],
                        spaceId: spaceSummary.id, spaceTitle: "Climate Resilience Lab",
                        parentPostId: nil, parentPostTitle: nil, documentKind: nil, roomId: nil
                    ),
                ]
            ),
        ]
        try await capturePNG(
            SpaceSearchSheetView(store: store),
            size: CGSize(width: 620, height: 540),
            appearance: .aqua,
            filename: "05-scoped-search-light.png"
        )
        try await capturePNG(
            SpaceSearchSheetView(store: store),
            size: CGSize(width: 620, height: 540),
            appearance: .darkAqua,
            filename: "06-scoped-search-dark.png"
        )

        // 4. Space Membership Application Form (Light & Dark)
        try await capturePNG(
            SpaceApplicationSheetView(store: store),
            size: CGSize(width: 560, height: 520),
            appearance: .aqua,
            filename: "07-space-application-light.png"
        )
        try await capturePNG(
            SpaceApplicationSheetView(store: store),
            size: CGSize(width: 560, height: 520),
            appearance: .darkAqua,
            filename: "08-space-application-dark.png"
        )

        // 5. Platform Forum View with realistic distinct posts & category pill (Light & Dark)
        let fPost1 = makePhase2Post(
            id: "forum-post-1",
            title: "Open Sensor Calibration Standards 2026",
            spaceId: "forum-1",
            stageId: "cat-standards",
            stageName: nil,
            tagline: "Draft specification for drift tolerances across low-cost river gauges",
            description: "Proposing a shared 30-day calibration checklist and reference dataset format so regional teams can compare hydrological readings reliably.",
            tags: ["calibration", "sensors", "standards"],
            reactionTotal: 8,
            myReactionEmoji: "💡",
            reactionEmojis: ["💡", "👍"],
            allowedReactionEmojis: ["👍", "❤️", "🎉", "💡", "🙏"]
        )
        let fPost2 = makePhase2Post(
            id: "forum-post-2",
            title: "Winter Buoy Maintenance Schedule",
            spaceId: "forum-1",
            stageId: "cat-standards",
            stageName: nil,
            tagline: "Battery swap windows and ice-clear retrieval checklist for northern stations",
            description: "Coordinating field crews ahead of November freeze dates.",
            tags: ["field-ops", "winter"],
            reactionTotal: 3
        )
        store.platformForum = FfiForumView(
            id: "forum-1",
            canRead: true,
            categories: [
                FfiForumCategoryView(id: "cat-standards", handle: "standards", title: "Open Standards", archived: false, canCreatePost: true, posts: [fPost1, fPost2]),
                FfiForumCategoryView(id: "cat-field", handle: "field-notes", title: "Field Notes", archived: false, canCreatePost: true, posts: []),
            ]
        )
        await store.openPlatformForum(categoryId: "cat-standards")
        try await capturePNG(
            MessengerShellView(store: store),
            size: CGSize(width: 1280, height: 760),
            appearance: .aqua,
            filename: "09-platform-forum-light.png"
        )
        try await capturePNG(
            MessengerShellView(store: store),
            size: CGSize(width: 1280, height: 760),
            appearance: .darkAqua,
            filename: "10-platform-forum-dark.png"
        )

        // 6. Add Response Composer State (Light & Dark)
        store.beginNewPostDraft(
            spaceId: spaceSummary.id,
            parentId: reactedPost.id,
            parentIsPost: true,
            stageId: "stage-2",
            kind: .text
        )
        if var responseDraft = store.activePostComposerDraft {
            responseDraft.title = "Estuary Surge Protocol — East Basin"
            responseDraft.tagline = "Updated 48-hour evacuation trigger thresholds"
            responseDraft.description = "Validated against last autumn's tidal records with municipal emergency leads."
            _ = store.savePostDraftLocally(responseDraft)
        }
        try await capturePNG(
            SpacePostComposerView(store: store),
            size: CGSize(width: 620, height: 600),
            appearance: .aqua,
            filename: "11-add-response-composer-light.png"
        )
        try await capturePNG(
            SpacePostComposerView(store: store),
            size: CGSize(width: 620, height: 600),
            appearance: .darkAqua,
            filename: "12-add-response-composer-dark.png"
        )
    }
    #endif

    // MARK: - Helper

    private func makePhase2Post(
        id: String,
        title: String,
        spaceId: String,
        parentPostId: String? = nil,
        stageId: String? = "stage-2",
        stageName: String? = "Proposals",
        tagline: String? = "Collaborative guidelines for regional monitoring teams",
        description: String? = "Share field observations, sensor specs, and calibration milestones for peer review.",
        tags: [String] = ["watershed", "standards"],
        responseKind: String? = nil,
        responseCount: UInt32 = 0,
        room: FfiPostRoomRef? = nil,
        reactionTotal: UInt32 = 0,
        myReactionEmoji: String? = nil,
        reactionEmojis: [String] = [],
        allowedReactionEmojis: [String] = [],
        availableEvents: [String] = []
    ) -> FfiPostItem {
        FfiPostItem(
            id: id,
            spaceId: spaceId,
            spaceTitle: "Climate Resilience Lab",
            parentPostId: parentPostId,
            stageId: stageId,
            stageName: stageName,
            handle: id,
            url: "https://alkem.io/hub/climate-lab/posts/\(id)",
            title: title,
            tagline: tagline,
            description: description,
            tags: tags,
            sortOrder: 0,
            status: .published,
            contentKind: .text,
            responseKind: responseKind,
            responseCount: responseCount,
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
            reactionTotal: reactionTotal,
            myReactionEmoji: myReactionEmoji,
            room: room,
            can: FfiPostCan(
                read: true,
                update: true,
                delete: true,
                respond: responseKind != nil,
                readAllResponses: true,
                comment: true,
                react: true,
                vote: true,
                publish: true
            ),
            document: nil,
            poll: nil,
            event: nil,
            link: nil,
            gallery: [],
            curatedContributors: [],
            curatedSpaces: [],
            reactionEmojis: reactionEmojis,
            allowedReactionEmojis: allowedReactionEmojis,
            availableEvents: availableEvents
        )
    }
}
