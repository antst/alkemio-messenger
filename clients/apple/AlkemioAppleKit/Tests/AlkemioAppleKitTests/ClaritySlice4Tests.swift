import AlkemioFFI
import XCTest
@testable import AlkemioAppleKit

@MainActor
final class ClaritySlice4Tests: XCTestCase {
    func testAppPreferencesUpdateSyncsLegacyPrefsAndDockBadgeModes() async {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice4-prefs-\(UUID().uuidString)",
            secureStore: Slice4SecureStore(),
            oauthAuthorizer: Slice4OAuthAuthorizer()
        )
        store.badgeSummary = FfiBadgeSummary(
            unreadChats: 3,
            unreadMessages: 14,
            mentions: 1
        )
        XCTAssertEqual(store.effectiveBadgeCount, 14)
        XCTAssertEqual(store.dockBadgeLabel, "14")

        var prefs = store.appPreferences
        prefs.badgeMode = .unreadChats
        prefs.sendKey = .modifierEnter
        prefs.showLinkPreviews = false
        prefs.showArchivedChats = true
        await store.updateAppPreferences(prefs)

        XCTAssertEqual(store.effectiveBadgeCount, 3)
        XCTAssertEqual(store.dockBadgeLabel, "3")
        XCTAssertEqual(store.sendKeyBehavior, .commandOrControlEnter)
        XCTAssertFalse(store.linkPreviewsEnabled)
        XCTAssertTrue(store.showArchivedRooms)

        prefs.badgeMode = .off
        store.handleCoreEvent(.appPreferencesChanged(preferences: prefs))
        XCTAssertEqual(store.effectiveBadgeCount, 0)
        XCTAssertNil(store.dockBadgeLabel)
    }

    func testEvaluateDesktopNotificationRespectsScopePreviewAndCallMute() {
        var prefs = FfiAppPreferences.defaultPreferences
        prefs.showMessagePreview = false
        let hiddenPreview = evaluateDesktopNotification(
            prefs: prefs,
            roomKind: .direct,
            roomTitle: "Sofia Lind",
            roomIsMuted: false,
            roomIsArchived: false,
            senderName: "Sofia Lind",
            messagePreview: "Secret project details",
            mentionsMe: false,
            isSelf: false,
            isOpenFocusedRoom: false,
            isInActiveCall: false
        )
        XCTAssertTrue(hiddenPreview.showBanner)
        XCTAssertTrue(hiddenPreview.playSound)
        XCTAssertFalse(hiddenPreview.bannerBody.contains("Secret project details"))

        // Mute sounds during active call
        let inCall = evaluateDesktopNotification(
            prefs: prefs,
            roomKind: .direct,
            roomTitle: "Sofia Lind",
            roomIsMuted: false,
            roomIsArchived: false,
            senderName: "Sofia Lind",
            messagePreview: "Hello",
            mentionsMe: false,
            isSelf: false,
            isOpenFocusedRoom: false,
            isInActiveCall: true
        )
        XCTAssertFalse(inCall.playSound)

        // Mentions-only scope suppresses non-mention group messages
        prefs.notificationScope = .mentionsAndPeople
        let groupNonMention = evaluateDesktopNotification(
            prefs: prefs,
            roomKind: .group,
            roomTitle: "Product Design",
            roomIsMuted: false,
            roomIsArchived: false,
            senderName: "Marcus",
            messagePreview: "Status update",
            mentionsMe: false,
            isSelf: false,
            isOpenFocusedRoom: false,
            isInActiveCall: false
        )
        XCTAssertFalse(groupNonMention.showBanner)
        XCTAssertFalse(groupNonMention.playSound)
    }

    func testAlkemioNotificationsFeedLoadFilterAndMarkRead() async {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice4-feed-\(UUID().uuidString)",
            secureStore: Slice4SecureStore(),
            oauthAuthorizer: Slice4OAuthAuthorizer()
        )
        let unreadItem = FfiAlkemioNotificationItem(
            id: "notif-1",
            category: "CHALLENGE",
            kind: "POST_CREATED",
            title: "New post in Circular Economy",
            body: "Elena published Q1 milestone outcomes.",
            actorName: "Elena Vance",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "EV",
            actorAvatarColorIndex: 0,
            isRead: false,
            createdAtMs: 1_766_150_000_000,
            browserUrl: "https://alkem.io/hub/circular-economy/posts/1",
            briefingSection: .moved
        )
        let readItem = FfiAlkemioNotificationItem(
            id: "notif-2",
            category: "SPACE",
            kind: "MEMBER_JOINED",
            title: "Marcus joined Product Design",
            body: "Welcome to the space!",
            actorName: "Marcus Chen",
            actorAvatarMxc: nil,
            actorAvatarMonogram: "MC",
            actorAvatarColorIndex: 1,
            isRead: true,
            createdAtMs: 1_766_140_000_000,
            browserUrl: "https://alkem.io/hub/product-design",
            briefingSection: .earlier
        )

        var markedIds: [[String]] = []
        store.alkemioNotificationsLoaderOverride = { _, _ in
            FfiAlkemioNotificationsPage(
                items: [unreadItem, readItem],
                unreadCount: 1,
                endCursor: "cursor-1",
                hasNextPage: true
            )
        }
        store.alkemioNotificationsMarkReadOverride = { ids in
            markedIds.append(ids)
            return 0
        }

        await store.loadAlkemioNotifications(reset: true)
        XCTAssertEqual(store.alkemioNotifications.count, 2)
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 1)
        XCTAssertTrue(store.alkemioNotificationsHasMore)
        XCTAssertEqual(
            AlkemioNotificationsFeedView.filteredItems(store.alkemioNotifications, filter: .unread).map(\.id),
            ["notif-1"]
        )

        await store.markAlkemioNotificationRead(id: "notif-1")
        XCTAssertEqual(store.alkemioNotificationsUnreadCount, 0)
        XCTAssertTrue(store.alkemioNotifications[0].isRead)
        XCTAssertEqual(markedIds, [["notif-1"]])
    }

    func testRouteAlkemioPushUrlRoutesChatAndExternalUrls() {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice4-route-\(UUID().uuidString)",
            secureStore: Slice4SecureStore(),
            oauthAuthorizer: Slice4OAuthAuthorizer()
        )
        let external = store.handlePushDeepLink(rawUrl: "https://alkem.io/hub/circular-economy")
        if case .openExternalUrl(let url) = external {
            XCTAssertTrue(url.contains("circular-economy"))
        } else {
            XCTFail("Expected openExternalUrl, got \(external)")
        }

        let blocked = store.handlePushDeepLink(rawUrl: "javascript:alert(1)")
        XCTAssertEqual(blocked, .none)
    }

    func testInspectorDirectPeerProfileCoalescesDuplicateInFlightLoads() async {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice4-coalesce-\(UUID().uuidString)",
            secureStore: Slice4SecureStore(),
            oauthAuthorizer: Slice4OAuthAuthorizer()
        )
        let room = FfiRoomSummary(
            id: "00000000-0000-0000-0000-000000000401",
            matrixRoomId: "!r401:alkem.io", kind: .direct, title: "Sofia Lind",
            topic: nil, avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4,
            unreadCount: 0, highlightCount: 0, lastMessageId: nil, lastMessagePreview: "Hi",
            lastMessageTsMs: 1_000, typingActorIds: [], typingNames: [],
            isPinned: false, isMuted: false, isArchived: false, isMarkedUnread: false,
            draftText: nil, peerPresence: .online, fullyReadEventId: nil,
            fullyReadUpToTsMs: nil, peerReadEventId: nil, peerReadUpToTsMs: nil,
            directPeerId: "actor-sofia", isVirtualContributor: false, canEditInfo: false,
            canInvite: false, canKickBan: false, canManageRoles: false,
            canResetConversation: false, activeCallId: nil, activeCallParticipants: [],
            activeCallMemberships: [], folderIds: []
        )
        store.rooms = [room]
        store.allNonArchivedRooms = [room]
        store.selectedRoomId = room.id

        var callCount = 0
        var continuation: CheckedContinuation<FfiActorProfile, Error>?
        store.inspectorDirectPeerProfileLoaderOverride = { peerId in
            callCount += 1
            return try await withCheckedThrowingContinuation { cont in
                continuation = cont
            }
        }

        let t1 = Task { await store.loadInspectorDirectPeerProfile(for: room.id) }
        await Task.yield()
        let t2 = Task { await store.loadInspectorDirectPeerProfile(for: room.id) }
        await t2.value
        XCTAssertEqual(callCount, 1, "Duplicate in-flight load for same (roomId, peerId) must coalesce")

        continuation?.resume(returning: FfiActorProfile(
            id: "actor-sofia", isSelf: false, actorType: "USER", kind: .user,
            handle: "sofialind", displayName: "Sofia Lind", tagline: "Designer",
            description: nil, avatarFileId: nil, avatarMxcUri: nil,
            avatarMonogram: "SL", avatarColorIndex: 4, locationCity: nil,
            locationCountry: nil, locationDisplay: nil, firstName: nil, lastName: nil,
            email: nil, phone: nil, skills: [], keywords: [], agentKind: nil,
            knowledgeDescription: nil, legalName: nil, domain: nil, website: nil,
            contactEmail: nil, links: [],
            can: FfiActorCapabilities(read: true, update: false, delete: false, message: true, invite: false)
        ))
        await t1.value
        XCTAssertEqual(store.inspectorDirectPeerProfile?.id, "actor-sofia")
    }

    func testUpdateAppPreferencesCoalescesRapidWritesIgnoresStaleEchoAndRollsBackOnFailure() async {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-slice4-coalesce-prefs-\(UUID().uuidString)",
            secureStore: Slice4SecureStore(),
            oauthAuthorizer: Slice4OAuthAuthorizer()
        )
        var writtenSnapshots: [FfiAppPreferences] = []
        var firstContinuation: CheckedContinuation<FfiAppPreferences, Error>?
        var shouldFailNext = false

        store.appPreferencesWriterOverride = { prefs in
            writtenSnapshots.append(prefs)
            if writtenSnapshots.count == 1 {
                return try await withCheckedThrowingContinuation { cont in
                    firstContinuation = cont
                }
            }
            if shouldFailNext {
                throw NSError(domain: "Slice4Test", code: 500, userInfo: [NSLocalizedDescriptionKey: "Disk full"])
            }
            return prefs
        }

        var pref1 = FfiAppPreferences.defaultPreferences
        pref1.playSound = false
        var pref2 = pref1
        pref2.showMessagePreview = false
        var pref3 = pref2
        pref3.badgeMode = .unreadChats

        // Fire 3 rapid overlapping writes: #1 starts in flight; #2 and #3 coalesce so only #3 runs next.
        let t1 = Task { await store.updateAppPreferences(pref1) }
        await Task.yield()
        let t2 = Task { await store.updateAppPreferences(pref2) }
        let t3 = Task { await store.updateAppPreferences(pref3) }
        await t2.value
        await t3.value

        // Stale remote echo while write #1 is in flight must be ignored.
        var staleEcho = FfiAppPreferences.defaultPreferences
        staleEcho.playSound = true
        store.handleCoreEvent(.appPreferencesChanged(preferences: staleEcho))
        XCTAssertEqual(store.appPreferences.badgeMode, .unreadChats)
        XCTAssertFalse(store.appPreferences.playSound)

        // Release write #1 -> loop automatically drains coalesced write #3!
        firstContinuation?.resume(returning: pref1)
        await t1.value

        XCTAssertEqual(writtenSnapshots.count, 2, "Write #2 must coalesce into write #3")
        XCTAssertEqual(writtenSnapshots[0], pref1)
        XCTAssertEqual(writtenSnapshots[1], pref3)
        XCTAssertEqual(store.appPreferences, pref3)

        // Final write failure rolls back to lastCommittedAppPreferences (pref3).
        shouldFailNext = true
        var pref4 = pref3
        pref4.sendReadReceipts = false
        await store.updateAppPreferences(pref4)
        XCTAssertEqual(store.appPreferences, pref3)
        XCTAssertNotNil(store.errorBanner)
    }

    func testGroupNotificationBannerAndFocusedOpenRoomHonorPreferences() {
        // 1. Group message with empty senderName must NOT duplicate room title in bannerBody.
        let groupDecision = evaluateDesktopNotification(
            prefs: .defaultPreferences,
            roomKind: .group,
            roomTitle: "Product Design",
            roomIsMuted: false,
            roomIsArchived: false,
            senderName: "",
            messagePreview: "Deadline: Friday",
            mentionsMe: false,
            isSelf: false,
            isOpenFocusedRoom: false,
            isInActiveCall: false
        )
        XCTAssertTrue(groupDecision.showBanner)
        XCTAssertEqual(groupDecision.bannerTitle, "Product Design")
        XCTAssertEqual(groupDecision.bannerBody, "Deadline: Friday")

        // 2. Open focused room with playSoundInOpenChat == false (default) is completely silent.
        let focusedSilent = evaluateDesktopNotification(
            prefs: .defaultPreferences,
            roomKind: .direct,
            roomTitle: "Sofia Lind",
            roomIsMuted: false,
            roomIsArchived: false,
            senderName: "Sofia Lind",
            messagePreview: "Ping",
            mentionsMe: false,
            isSelf: false,
            isOpenFocusedRoom: true,
            isInActiveCall: false
        )
        XCTAssertFalse(focusedSilent.showBanner)
        XCTAssertFalse(focusedSilent.playSound)

        // 3. Open focused room with playSoundInOpenChat == true plays sound without banner.
        var soundInOpen = FfiAppPreferences.defaultPreferences
        soundInOpen.playSoundInOpenChat = true
        let focusedChime = evaluateDesktopNotification(
            prefs: soundInOpen,
            roomKind: .direct,
            roomTitle: "Sofia Lind",
            roomIsMuted: false,
            roomIsArchived: false,
            senderName: "Sofia Lind",
            messagePreview: "Ping",
            mentionsMe: false,
            isSelf: false,
            isOpenFocusedRoom: true,
            isInActiveCall: false
        )
        XCTAssertFalse(focusedChime.showBanner)
        XCTAssertTrue(focusedChime.playSound)
    }
}

private final class Slice4SecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "slice4-test" }
}

private final class Slice4OAuthAuthorizer: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(authorizeURL: URL, expectedRedirectURI: URL, expectedState: String) async throws -> OAuthCallbackPayload {
        throw NSError(domain: "Slice4Test", code: 1)
    }
}
