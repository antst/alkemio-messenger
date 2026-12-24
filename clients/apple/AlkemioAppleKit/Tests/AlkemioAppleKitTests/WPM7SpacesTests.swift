import AlkemioFFI
import Foundation
import SwiftUI
import XCTest
@testable import AlkemioAppleKit

#if os(macOS)
import AppKit
#endif

/// Unit & Visual QA tests for `WP-M7-1b` (Spaces Switcher, Scoped Space Lens, Polls & Review Mode,
/// On-Demand `RoomInterest`, Actionable Activity Briefing, and Isolated Collabora Office WOPI).
final class WPM7SpacesTests: XCTestCase {

    // MARK: - Pure Policy & State Unit Tests

    func testPollSelectionEnforcesSingleAndMultiChoiceMinMaxWithoutAutoSubmit() {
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

        let multiPoll = FfiPollContentView(
            question: "Multi?",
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
        multi.toggleOption("opt-1", poll: multiPoll)
        XCTAssertFalse(multi.canSubmit(poll: multiPoll), "Requires at least minChoices (2)")
        multi.toggleOption("opt-2", poll: multiPoll)
        XCTAssertTrue(multi.canSubmit(poll: multiPoll))
        // Third option should be ignored because maxChoices == 2.
        multi.toggleOption("opt-3", poll: multiPoll)
        XCTAssertEqual(multi.selectedOptionIds, ["opt-1", "opt-2"])
        // Deselecting drops back below minChoices.
        multi.toggleOption("opt-1", poll: multiPoll)
        XCTAssertEqual(multi.selectedOptionIds, ["opt-2"])
        XCTAssertFalse(multi.canSubmit(poll: multiPoll))
    }

    func testWopiOriginPolicyStrictlyAllowlistsOriginAndBlocksDangerousSchemes() throws {
        let policy = try XCTUnwrap(WopiOriginPolicy(editorUrl: "https://office.alkem.io:8443/browser/dist/cool.html?WOPISrc=abc"))

        // Same origin allowed in WebView
        let sameOrigin = try XCTUnwrap(URL(string: "https://office.alkem.io:8443/cool/ws/session"))
        XCTAssertEqual(policy.decide(for: sameOrigin), .allowInWebView)

        // about:blank allowed
        let blank = try XCTUnwrap(URL(string: "about:blank"))
        XCTAssertEqual(policy.decide(for: blank), .allowInWebView)

        // Different port or host opens externally in OS browser
        let differentPort = try XCTUnwrap(URL(string: "https://office.alkem.io/other"))
        XCTAssertEqual(policy.decide(for: differentPort), .openExternalInBrowser)
        let externalSite = try XCTUnwrap(URL(string: "https://example.org/docs"))
        XCTAssertEqual(policy.decide(for: externalSite), .openExternalInBrowser)

        // Dangerous schemes blocked outright
        let fileUrl = try XCTUnwrap(URL(string: "file:///etc/passwd"))
        XCTAssertEqual(policy.decide(for: fileUrl), .block)
        let jsUrl = try XCTUnwrap(URL(string: "javascript:alert(1)"))
        XCTAssertEqual(policy.decide(for: jsUrl), .block)
        let dataUrl = try XCTUnwrap(URL(string: "data:text/html,<h1>hi</h1>"))
        XCTAssertEqual(policy.decide(for: dataUrl), .block)

        // Refresh delay triggers 60s before expiry (clamped to >= 5s)
        let nowMs: Int64 = 1_000_000
        let delay = WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: nowMs + 180_000, nowMs: nowMs)
        XCTAssertEqual(delay ?? -1, 120.0, accuracy: 0.01)
        let nearExpiry = WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: nowMs + 10_000, nowMs: nowMs)
        XCTAssertEqual(nearExpiry ?? -1, 5.0, accuracy: 0.01)
        XCTAssertNil(WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: 0, nowMs: nowMs))
    }

    func testRoomInterestLeaseTrackerSymmetricAcquireAndRelease() {
        var tracker = RoomInterestLeaseTracker()
        XCTAssertNil(tracker.recordAcquire(roomId: "room-a", leaseId: 101))
        XCTAssertEqual(tracker.existingLease(for: "room-a"), 101)
        // Re-acquiring for same room returns the superseded lease so caller can release it.
        XCTAssertEqual(tracker.recordAcquire(roomId: "room-a", leaseId: 102), 101)
        XCTAssertNil(tracker.recordAcquire(roomId: "room-b", leaseId: 201))
        XCTAssertEqual(tracker.leasesByRoomId.count, 2)

        XCTAssertEqual(tracker.takeRelease(for: "room-a"), 102)
        XCTAssertNil(tracker.takeRelease(for: "room-a"))
        XCTAssertEqual(tracker.leasesByRoomId.count, 1)

        let remaining = tracker.takeAllForRelease()
        XCTAssertEqual(remaining, [201])
        XCTAssertEqual(tracker.leasesByRoomId.count, 0)
    }

    func testActivityBriefingBucketingAndQueueReader() {
        let items: [FfiAlkemioNotificationItem] = [
            makeNotification(id: "n-invite", category: "INVITATION", kind: "SPACE_INVITATION", isRead: false, requestId: "req-1"),
            makeNotification(id: "n-mention", category: "MENTION", kind: "COMMENT_MENTION", isRead: false),
            makeNotification(id: "n-moved", category: "SPACE", kind: "POST_PUBLISHED", isRead: false),
            makeNotification(id: "n-read-open", category: "INVITATION", kind: "SPACE_INVITATION", isRead: true, requestId: "req-2"),
            makeNotification(id: "n-read-old", category: "SPACE", kind: "POST_PUBLISHED", isRead: true),
        ]

        let briefing = ActivityBriefingSectioning(items: items)
        XCTAssertEqual(briefing.needsYou.map(\.id), ["n-invite", "n-mention"])
        XCTAssertEqual(briefing.moved.map(\.id), ["n-moved"])
        XCTAssertEqual(briefing.stillOpen.map(\.id), ["n-read-open"])
        XCTAssertEqual(briefing.earlier.map(\.id), ["n-read-old"])

        XCTAssertEqual(briefing.nextNeedsYouId(after: "n-invite"), "n-mention")
        XCTAssertNil(briefing.nextNeedsYouId(after: "n-mention"))
    }

    // MARK: - Store Integration Tests (Spaces, RoomInterest, Activity, WOPI)

    @MainActor
    func testSpacesSwitcherPinningLensWelcomeAndRoomInterestSymmetry() async {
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
        XCTAssertEqual(store.continueWorkingItems.count, 2)

        // Pin space-2 locally (NEVER acquires any RoomInterest lease)
        store.togglePinSpace("space-2")
        XCTAssertEqual(mock.pinnedCalls.last?.spaceId, "space-2")
        XCTAssertEqual(mock.pinnedCalls.last?.pinned, true)
        XCTAssertEqual(store.pinnedSpaces.count, 2)
        XCTAssertTrue(mock.acquiredLeases.isEmpty)

        // Select space-1 -> triggers one-time Welcome sheet (welcomedAtMs == nil)
        await store.selectSpaceLens("space-1")
        XCTAssertEqual(store.activeSpaceLensId, "space-1")
        XCTAssertTrue(store.showSpaceWelcomeSheet)
        XCTAssertEqual(store.visibleActiveSpaceStages.map(\.id), ["stage-1", "stage-2"], "Hidden stages must be skipped")
        XCTAssertEqual(store.activeSpacePosts.count, 2)

        // Dismiss Welcome -> persisted via setSpaceLensState
        store.dismissSpaceWelcome(spaceId: "space-1")
        XCTAssertFalse(store.showSpaceWelcomeSheet)
        XCTAssertNotNil(mock.lensStates["space-1"]?.welcomedAtMs)

        // Open discussion drawer -> acquires RoomInterest lease
        await store.openSpaceDiscussion(roomId: "room-comments-1", kind: .comments, title: "Q3 Poll")
        XCTAssertEqual(mock.acquiredLeases.count, 1)
        XCTAssertEqual(store.spaceDiscussion?.roomId, "room-comments-1")

        // Switch to another room -> releases first lease and acquires second
        await store.openSpaceDiscussion(roomId: "room-comments-2", kind: .comments, title: "Roadmap")
        XCTAssertEqual(mock.acquiredLeases.count, 2)
        XCTAssertEqual(mock.releasedLeaseIds, [1])

        // Close discussion -> releases second lease symmetrically
        await store.closeSpaceDiscussion()
        XCTAssertEqual(mock.releasedLeaseIds, [1, 2])
        XCTAssertNil(store.spaceDiscussion)

        // Explicit poll vote updates activeSpacePosts
        await store.voteSpacePoll(postId: "post-poll", optionIds: ["opt-a"])
        XCTAssertEqual(mock.votedPolls.last?.postId, "post-poll")
        XCTAssertEqual(mock.votedPolls.last?.optionIds, ["opt-a"])
    }

    @MainActor
    func testNotificationInvitationAcceptAndCommentContextDeepLink() async {
        let mock = SpacesMockClient()
        let store = MessengerStore(
            connectionConfig: AppConnectionConfig(),
            dataDir: NSTemporaryDirectory(),
            secureStore: InMemoryTestSecureStore(),
            oauthAuthorizer: NoopTestOAuth(),
            clientFactory: { _, _ in mock }
        )
        store.injectClientForTesting(mock)

        await store.respondToActivityInvitation(
            notificationId: "notif-inv",
            requestId: "req-42",
            eventVerb: "accept"
        )
        XCTAssertEqual(mock.membershipResponses.last?.requestId, "req-42")
        XCTAssertEqual(mock.membershipResponses.last?.event, "accept")

        let commentNotif = makeNotification(
            id: "notif-comment",
            category: "MENTION",
            kind: "COMMENT_MENTION",
            isRead: false,
            roomId: "room-comments-1",
            messageId: "msg-target-7",
            spaceId: "space-1",
            postId: "post-poll"
        )
        await store.openNotificationCommentDeepLink(commentNotif)
        XCTAssertEqual(mock.contextFetches.last?.roomId, "room-comments-1")
        XCTAssertEqual(mock.contextFetches.last?.eventId, "msg-target-7")
        XCTAssertEqual(store.spaceDiscussion?.highlightedMessageId, "msg-target-7")
        XCTAssertEqual(store.spaceReturnTarget?.title, ClarityStrings.navActivity)
    }

    @MainActor
    func testWopiOpenAndCloseLifecycleReleasesAttachedDiscussion() async {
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
        store.onOpenWopiWindow = { openedWindowIds.append($0) }

        await store.openWopiDocument(
            documentId: "doc-office-1",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Watershed Proposal"
        )
        XCTAssertEqual(openedWindowIds, ["doc-office-1"])
        XCTAssertEqual(store.wopiSessionsByDocId["doc-office-1"]?.title, "Watershed Proposal.docx")
        XCTAssertEqual(store.wopiSessionsByDocId["doc-office-1"]?.canEdit, false)

        await store.openSpaceDiscussion(roomId: "room-comments-1", kind: .comments, title: "Watershed Proposal")
        XCTAssertEqual(mock.acquiredLeases.count, 1)

        store.closeWopiDocument(documentId: "doc-office-1")
        XCTAssertNil(store.wopiSessionsByDocId["doc-office-1"])
        // Allow detached closeSpaceDiscussion Task to release lease
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(mock.releasedLeaseIds, [1])
    }

    // MARK: - Env-Gated Real NSWindow Visual QA Capture (`ALKEMIO_CAPTURE_WPM7_QA=1`)

    #if os(macOS)
    @MainActor
    func testCaptureWPM7VisualQAScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPM7_QA"] == "1" else {
            return
        }
        let outDir = URL(fileURLWithPath: "/tmp/alkemio-wpm7-apple-qa", isDirectory: true)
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
        store.alkemioNotifications = [
            makeNotification(
                id: "qa-inv",
                category: "INVITATION",
                kind: "SPACE_INVITATION",
                title: "Maya Lin invited you to Climate Resilience Lab",
                body: "Join the Q3 watershed working group to review open proposals.",
                actorName: "Maya Lin",
                isRead: false,
                requestId: "req-qa-1"
            ),
            makeNotification(
                id: "qa-mention",
                category: "MENTION",
                kind: "COMMENT_MENTION",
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
                kind: "POST_PUBLISHED",
                title: "Nora Chen published Watershed Playbook v2",
                body: "Updated timeline milestones and attached the Collabora working draft.",
                actorName: "Nora Chen",
                isRead: false,
                spaceId: "space-1",
                postId: "post-doc"
            ),
            makeNotification(
                id: "qa-earlier",
                category: "SPACE",
                kind: "POST_PUBLISHED",
                title: "Alex Mercer archived Stage 1 notes",
                body: "Summary archived after sign-off.",
                actorName: "Alex Mercer",
                isRead: true
            ),
        ]
        store.alkemioNotificationsUnreadCount = 3

        func captureWindowPNG<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name,
            filename: String
        ) throws {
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
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                XCTFail("Failed to allocate bitmapImageRep for \(filename)")
                return
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else {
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
        try captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "01-spaces-switcher-light.png")
        try captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "01-spaces-switcher-dark.png")

        // 2. Active Space Lens + Poll Reader + Attached Comments Drawer (Light & Dark)
        await store.selectSpaceLens("space-1", initialPostId: "post-poll")
        store.showSpaceWelcomeSheet = false
        await store.openSpaceDiscussion(
            roomId: "room-comments-1",
            kind: .comments,
            title: "Q3 Priority Poll",
            highlightMessageId: "msg-target-7"
        )
        try captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "02-space-lens-poll-comments-light.png")
        try captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "02-space-lens-poll-comments-dark.png")

        // 3. Actionable Activity Briefing + Queue Reader (Light & Dark)
        await store.closeSpaceDiscussion()
        store.selectNavSection(.activity)
        store.selectNotification("qa-inv", startDwellTimer: false)
        try captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "03-activity-briefing-light.png")
        try captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "03-activity-briefing-dark.png")

        // 4. Isolated Collabora Office Pop-Out Window + Attached Discussion Drawer (Light & Dark)
        await store.openWopiDocument(
            documentId: "doc-office-1",
            discussionRoomId: "room-comments-1",
            discussionTitle: "Watershed Proposal"
        )
        store.wopiDiscussionVisibleByDocId["doc-office-1"] = true
        await store.openSpaceDiscussion(
            roomId: "room-comments-1",
            kind: .comments,
            title: "Watershed Proposal",
            highlightMessageId: "msg-target-7"
        )
        let wopiSize = CGSize(width: 1120, height: 760)
        try captureWindowPNG(
            WopiDocumentWindowView(store: store, documentId: "doc-office-1", fixturePreviewMode: true),
            size: wopiSize,
            appearance: .aqua,
            filename: "04-wopi-office-window-light.png"
        )
        try captureWindowPNG(
            WopiDocumentWindowView(store: store, documentId: "doc-office-1", fixturePreviewMode: true),
            size: wopiSize,
            appearance: .darkAqua,
            filename: "04-wopi-office-window-dark.png"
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
        isRead: Bool,
        roomId: String? = nil,
        messageId: String? = nil,
        spaceId: String? = nil,
        postId: String? = nil,
        requestId: String? = nil
    ) -> FfiAlkemioNotificationItem {
        FfiAlkemioNotificationItem(
            id: id,
            category: category,
            kind: kind,
            title: title,
            body: body,
            actorName: actorName,
            actorAvatarMxc: nil,
            actorAvatarMonogram: String(actorName.prefix(2)).uppercased(),
            actorAvatarColorIndex: 2,
            isRead: isRead,
            createdAtMs: 1_760_000_000_000,
            browserUrl: "https://alkem.io/hub/climate-lab",
            documentTarget: nil,
            targetRoomId: roomId,
            targetMessageId: messageId,
            targetSpaceId: spaceId,
            targetPostId: postId,
            targetRequestId: requestId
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
    var votedPolls: [(postId: String, optionIds: [String])] = []
    var membershipResponses: [(requestId: String, event: String)] = []
    var contextFetches: [(roomId: String, eventId: String)] = []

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

    private let samplePosts: [FfiPostItem] = [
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
                id: "actor-maya",
                displayName: "Maya Lin",
                handle: "mayalin",
                actorType: "USER",
                avatarMxc: nil,
                avatarMonogram: "ML",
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
                url: "https://alkem.io/docs/doc-office-1",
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
            handle: "callout-playbooks",
            url: "https://alkem.io/hub/climate-lab/posts/callout-playbooks",
            title: "Callout: Municipal Flood Response Playbooks",
            tagline: "Submit local SOPs for peer review before October.",
            description: "Share existing response checklists so partner teams can harmonize alert thresholds.",
            tags: ["callout", "playbooks"],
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

    private let sampleMessages: [FfiTimelineItem] = [
        FfiTimelineItem(
            id: "msg-1",
            matrixEventId: "$msg-1",
            roomId: "room-comments-1",
            senderId: "@maya:alkem.io",
            senderName: "Maya Lin",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "ML",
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

    // MARK: - WP-M7-1a Methods
    override func acquireRoomInterest(roomUuid: String, kind: FfiRoomKind) async throws -> UInt64 {
        let id = nextLeaseId
        nextLeaseId += 1
        acquiredLeases.append((roomUuid, kind, id))
        return id
    }
    override func releaseRoomInterest(leaseId: UInt64) async throws { releasedLeaseIds.append(leaseId) }
    override func fetchRoomMessageContext(roomUuid: String, eventUuid: String, limit: UInt32) async throws -> FfiRoomMessageContextPage {
        contextFetches.append((roomUuid, eventUuid))
        return FfiRoomMessageContextPage(
            items: sampleMessages,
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
                FfiSpaceStage(id: "stage-1", name: "Stage 1 · Discovery", description: nil, sortOrder: 1, isCurrent: false, isHidden: false),
                FfiSpaceStage(id: "stage-2", name: "Stage 2 · Proposals", description: nil, sortOrder: 2, isCurrent: true, isHidden: false),
                FfiSpaceStage(id: "stage-hidden", name: "Hidden Drafts", description: nil, sortOrder: 3, isCurrent: false, isHidden: true),
            ],
            currentStageId: "stage-2",
            subspaces: [sampleSpaces[1]],
            leads: [
                FfiSpaceActorSummary(
                    id: "actor-maya",
                    displayName: "Maya Lin",
                    handle: "mayalin",
                    actorType: "USER",
                    avatarMxc: nil,
                    avatarMonogram: "ML",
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
        FfiPostPage(items: samplePosts, endCursor: nil, hasNextPage: false)
    }
    override func listPostResponses(postUuid: String, mineOnly: Bool, order: FfiPostOrder, first: UInt32, after: String?) async throws -> FfiPostPage {
        FfiPostPage(items: [samplePosts[1]], endCursor: nil, hasNextPage: false)
    }
    override func votePoll(postUuid: String, optionUuids: [String]) async throws -> FfiPostItem {
        votedPolls.append((postUuid, optionUuids))
        return samplePosts[0]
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
        FfiWopiDocumentSession(
            documentId: documentUuid,
            docType: .officeText,
            title: "Watershed Proposal.docx",
            editorUrl: "https://office.alkem.io/browser/dist/cool.html?WOPISrc=doc-office-1",
            token: "tok-1",
            expiresAt: "2026-12-25T18:00:00Z",
            expiresAtMs: Int64(Date().timeIntervalSince1970 * 1000.0) + 600_000,
            editDeniedReason: "Read-only permission in this Space",
            canEdit: false
        )
    }
    override func cachedTimeline(roomUuid: String, beforeTsMs: Int64?, limit: UInt32) throws -> [FfiTimelineItem] {
        roomUuid == "room-comments-1" ? sampleMessages : []
    }
}
