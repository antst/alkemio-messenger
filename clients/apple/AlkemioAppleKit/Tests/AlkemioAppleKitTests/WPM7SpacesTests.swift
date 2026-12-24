import AlkemioFFI
import Foundation
import SwiftUI
import WebKit
import XCTest
@testable import AlkemioAppleKit

#if os(macOS)
import AppKit
#endif

/// Unit & Visual QA tests for `WP-M7-1b` (Spaces Switcher, Scoped Space Lens, Polls & Review Mode,
/// On-Demand `RoomInterest`, Actionable Activity Briefing, and Isolated Collabora Office WOPI).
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

        // Opus #7: maxChoices == 0 means UNLIMITED choices!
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
        XCTAssertEqual(SpacePollSelectionState.choiceHint(for: unlimitedMin1Poll), "Choose one or more")
    }

    func testWopiOriginPolicyStrictlyAllowlistsOriginBlocksCredentialsRedirectsAndSubframes() throws {
        // Credentialed editor URL rejected at init
        XCTAssertNil(WopiOriginPolicy(editorUrl: "https://user:pass@office.alkem.io/cool.html"))

        let policy = try XCTUnwrap(WopiOriginPolicy(editorUrl: "https://office.alkem.io:8443/browser/dist/cool.html?WOPISrc=abc"))

        // Same origin allowed in WebView
        let sameOrigin = try XCTUnwrap(URL(string: "https://office.alkem.io:8443/cool/ws/session"))
        XCTAssertEqual(policy.decide(for: sameOrigin, isMainFrame: true, isLinkActivated: false), .allowInWebView)

        // about:blank allowed
        let blank = try XCTUnwrap(URL(string: "about:blank"))
        XCTAssertEqual(policy.decide(for: blank, isMainFrame: true, isLinkActivated: false), .allowInWebView)

        // Opus #6: Credentialed URLs NEVER allowed or forwarded
        let credentialedSame = try XCTUnwrap(URL(string: "https://user:pass@office.alkem.io:8443/cool.html"))
        XCTAssertEqual(policy.decide(for: credentialedSame, isMainFrame: true, isLinkActivated: true), .block)
        let credentialedExt = try XCTUnwrap(URL(string: "https://user:pass@example.org/phish"))
        XCTAssertEqual(policy.decide(for: credentialedExt, isMainFrame: true, isLinkActivated: true), .block)

        // Cross-origin ONLY opens externally on main-frame user link clicks
        let externalSite = try XCTUnwrap(URL(string: "https://example.org/docs"))
        XCTAssertEqual(policy.decide(for: externalSite, isMainFrame: true, isLinkActivated: true), .openExternalInBrowser)
        // Non-linkActivated redirect or script navigation -> blocked!
        XCTAssertEqual(policy.decide(for: externalSite, isMainFrame: true, isLinkActivated: false), .block)
        // Cross-origin subframe/iframe -> blocked even if linkActivated!
        XCTAssertEqual(policy.decide(for: externalSite, isMainFrame: false, isLinkActivated: true), .block)

        // Dangerous schemes blocked outright
        for raw in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,<h1>hi</h1>"] {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertEqual(policy.decide(for: url, isMainFrame: true, isLinkActivated: true), .block)
        }

        // Opus #9: 20-minute lead with >= 60s backoff
        let nowMs: Int64 = 1_000_000
        let delay = WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: nowMs + 3_600_000, nowMs: nowMs)
        XCTAssertEqual(delay ?? -1, 2400.0, accuracy: 0.01)
        let nearExpiry = WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: nowMs + 300_000, nowMs: nowMs)
        XCTAssertEqual(nearExpiry ?? -1, 60.0, accuracy: 0.01, "Must enforce >= 60s minimum backoff")
        XCTAssertNil(WopiOriginPolicy.refreshDelaySeconds(expiresAtMs: 0, nowMs: nowMs))
    }

    func testSpaceInvitationVerbsAndActivityBriefingRespondedGating() {
        // Default server-go verbs are ACCEPT / REJECT (NEVER "decline")
        let fallback = SpaceInvitationVerbs.resolve(from: [])
        XCTAssertEqual(fallback.accept, "ACCEPT")
        XCTAssertEqual(fallback.reject, "REJECT")

        let custom = SpaceInvitationVerbs.resolve(from: ["ACCEPT_INVITE", "REJECT_INVITE"])
        XCTAssertEqual(custom.accept, "ACCEPT_INVITE")
        XCTAssertEqual(custom.reject, "REJECT_INVITE")

        let spaceInvite = makeNotification(id: "n-inv", category: "INVITATION", kind: "SPACE_INVITATION", isRead: false, requestId: "req-1")
        let application = makeNotification(id: "n-app", category: "APPLICATION", kind: "MEMBERSHIP_APPLICATION", isRead: false, requestId: "req-app")
        let platformInvite = makeNotification(id: "n-plat", category: "INVITATION", kind: "PLATFORM_INVITATION", isRead: false, requestId: "req-plat")
        let readOpenInvite = makeNotification(id: "n-still-open", category: "INVITATION", kind: "SPACE_INVITATION", isRead: true, requestId: "req-2")
        let mention = makeNotification(id: "n-mention", category: "MENTION", kind: "COMMENT_MENTION", isRead: false)
        let moved = makeNotification(id: "n-moved", category: "SPACE", kind: "POST_PUBLISHED", isRead: false)

        XCTAssertTrue(SpaceInvitationVerbs.isSpaceInvitation(spaceInvite))
        XCTAssertFalse(SpaceInvitationVerbs.isSpaceInvitation(application))
        XCTAssertFalse(SpaceInvitationVerbs.isSpaceInvitation(platformInvite))

        let beforeResponse = ActivityBriefingSectioning(items: [spaceInvite, application, mention, moved, readOpenInvite])
        XCTAssertEqual(beforeResponse.needsYou.map(\.id), ["n-inv", "n-mention"])
        XCTAssertEqual(beforeResponse.moved.map(\.id), ["n-app", "n-moved"])
        XCTAssertEqual(beforeResponse.stillOpen.map(\.id), ["n-still-open"])

        // Once responded, requestId moves cleanly out of Needs you & Still open into Earlier!
        let afterResponse = ActivityBriefingSectioning(
            items: [spaceInvite, readOpenInvite],
            respondedRequestIds: ["req-1", "req-2"]
        )
        XCTAssertTrue(afterResponse.needsYou.isEmpty)
        XCTAssertTrue(afterResponse.stillOpen.isEmpty)
        XCTAssertEqual(afterResponse.earlier.map(\.id), ["n-inv", "n-still-open"])
    }

    func testRoomInterestLeaseTrackerSymmetricAcquireAndRelease() {
        var tracker = RoomInterestLeaseTracker()
        XCTAssertNil(tracker.recordAcquire(roomId: "room-a", leaseId: 101))
        XCTAssertEqual(tracker.existingLease(for: "room-a"), 101)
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

    // MARK: - Store Integration Tests (Spaces, Leases, Pagination, Activity, WOPI)

    @MainActor
    func testSpacesSwitcherPinningPostSwitchAndSectionSwitchReleaseLeases() async {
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

        // Pin toggle updates activeSpaceSummary immediately
        store.togglePinSpace("space-1")
        XCTAssertEqual(store.activeSpaceSummary?.isPinnedLocal, false)
        store.togglePinSpace("space-1")
        XCTAssertEqual(store.activeSpaceSummary?.isPinnedLocal, true)

        // Open discussion lease on post 1 -> switching to post 2 releases lease immediately (Opus #2)
        await store.openSpaceDiscussion(roomId: "room-comments-1", kind: .comments, title: "Q3 Poll")
        XCTAssertEqual(mock.acquiredLeases.count, 1)
        store.selectSpacePost("post-doc")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(store.spaceDiscussion)
        XCTAssertEqual(mock.releasedLeaseIds, [1])

        // Open discussion again -> switching to Chats section releases lease immediately (Opus #2)
        await store.openSpaceDiscussion(roomId: "room-comments-2", kind: .comments, title: "Playbooks")
        XCTAssertEqual(mock.acquiredLeases.count, 2)
        store.selectNavSection(.chats)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(store.spaceDiscussion)
        XCTAssertEqual(mock.releasedLeaseIds, [1, 2])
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

        await store.respondToActivityInvitation(
            notificationId: "notif-inv",
            requestId: "req-42",
            accept: false,
            spaceId: "space-1"
        )
        XCTAssertEqual(mock.membershipResponses.last?.requestId, "req-42")
        XCTAssertEqual(mock.membershipResponses.last?.event, "REJECT", "Must send REJECT (never decline)")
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

        // Opus #9: background refresh MUST NOT re-open/focus window, and on failure keeps live session + shows warning
        mock.shouldFailWopiOpen = true
        await store.openWopiDocument(documentId: "doc-office-1", isBackgroundRefresh: true)
        XCTAssertEqual(openedWindowIds.count, 1, "Background refresh must not call onOpenWopiWindow")
        XCTAssertNotNil(store.wopiSessionsByDocId["doc-office-1"], "Live WebView session must remain open")
        XCTAssertNotNil(store.wopiRefreshWarningByDocId["doc-office-1"])

        // Opus #3: signOut closes WOPI window & clears state
        await store.signOut()
        XCTAssertEqual(closedWindowIds, ["doc-office-1"])
        XCTAssertTrue(store.wopiSessionsByDocId.isEmpty)
    }

    // MARK: - Env-Gated Real NSWindow Visual QA Capture (`ALKEMIO_CAPTURE_WPM7_QA=1`)

    #if os(macOS)
    @MainActor
    func testCaptureWPM7VisualQAScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPM7_QA"] == "1" else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPM7_QA=1 to capture WP-M7-1b Visual QA PNGs.")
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
                body: "Updated timeline milestones and attached the working draft.",
                actorName: "Nora Chen",
                isRead: false,
                spaceId: "space-1",
                postId: "post-doc"
            ),
            makeNotification(
                id: "qa-still-open",
                category: "INVITATION",
                kind: "SPACE_INVITATION",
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
                kind: "POST_PUBLISHED",
                title: "Alex Mercer archived Stage 1 notes",
                body: "Summary archived after sign-off.",
                actorName: "Alex Mercer",
                isRead: true,
                spaceId: "space-1"
            ),
        ]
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
            settleSeconds: TimeInterval = 0.12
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

        // 2. Active Space Lens + Poll Reader (selected option with enabled Submit + "Choose 1–2") + Attached Comments Drawer (Light & Dark)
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
        try await captureWindowPNG(SpaceOutlineSheet(store: store), size: CGSize(width: 480, height: 620), appearance: .aqua, filename: "03-space-outline-sheet-light.png")
        try await captureWindowPNG(SpaceOutlineSheet(store: store), size: CGSize(width: 480, height: 620), appearance: .darkAqua, filename: "03-space-outline-sheet-dark.png")

        // 4. Actionable Activity Briefing + Still open + Queue Reader (Light & Dark)
        await store.closeSpaceDiscussion()
        store.selectNavSection(.activity)
        store.selectNotification("qa-mention", startDwellTimer: false)
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .aqua, filename: "04-activity-briefing-light.png")
        try await captureWindowPNG(MessengerShellView(store: store), size: desktopSize, appearance: .darkAqua, filename: "04-activity-briefing-dark.png")

        // 5. Real WKWebView Collabora Office Pop-Out Window + Attached Discussion Drawer (Light & Dark)
        await store.openWopiDocument(
            documentId: "doc-office-1",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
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
        try await captureWindowPNG(
            WopiDocumentWindowView(store: store, documentId: "doc-office-1", previewHtml: lightHtml),
            size: wopiSize,
            appearance: .aqua,
            filename: "05-wopi-office-window-light.png",
            settleSeconds: 0.65
        )
        // Re-open session after Light window's `.onDisappear` cleanup so Dark window renders live too.
        await store.openWopiDocument(
            documentId: "doc-office-1",
            webUrl: "https://alkem.io/hub/climate-lab/docs/doc-office-1",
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
        try await captureWindowPNG(
            WopiDocumentWindowView(store: store, documentId: "doc-office-1", previewHtml: darkHtml),
            size: wopiSize,
            appearance: .darkAqua,
            filename: "05-wopi-office-window-dark.png",
            settleSeconds: 0.65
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
    var enablePagination: Bool = false
    var shouldFailWopiOpen: Bool = false
    var samplePollPreselected: [String] = []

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
                        FfiPollOptionItem(id: "opt-a", value: "North River Basin", sortOrder: 1, votes: 9, percentage: 56, mine: samplePollPreselected.contains("opt-a")),
                        FfiPollOptionItem(id: "opt-b", value: "East Estuary Delta", sortOrder: 2, votes: 5, percentage: 31, mine: false),
                        FfiPollOptionItem(id: "opt-c", value: "Highland Reservoir", sortOrder: 3, votes: 2, percentage: 13, mine: false),
                    ],
                    totalVotes: 16,
                    myVotes: samplePollPreselected,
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
                description: "Share existing response checklists so partner teams can harmonize alert thresholds.",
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
        if enablePagination && after == "cursor-page-2" {
            var p = makeSamplePosts()[1]
            p.id = "post-page-2"
            p.title = "Page 2 Hydrological Archive"
            return FfiPostPage(items: [p], endCursor: nil, hasNextPage: false)
        }
        return FfiPostPage(
            items: makeSamplePosts(),
            endCursor: enablePagination ? "cursor-page-2" : nil,
            hasNextPage: enablePagination
        )
    }
    override func listPostResponses(postUuid: String, mineOnly: Bool, order: FfiPostOrder, first: UInt32, after: String?) async throws -> FfiPostPage {
        if enablePagination && after == "resp-page-2" {
            var p = makeSamplePosts()[1]
            p.id = "resp-2"
            p.title = "Second Municipality Response"
            return FfiPostPage(items: [p], endCursor: nil, hasNextPage: false)
        }
        return FfiPostPage(
            items: [makeSamplePosts()[1]],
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
        roomUuid == "room-comments-1" ? sampleMessages : []
    }
}
