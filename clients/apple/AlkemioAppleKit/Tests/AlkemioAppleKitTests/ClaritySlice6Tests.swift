import AVFoundation
import AlkemioFFI
import Foundation
import XCTest

@testable import AlkemioAppleKit

private final class Slice6SecureStore: FfiSecureStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    func set(key: String, value: String) throws { values[key] = value }
    func get(key: String) throws -> String? { values[key] }
    func delete(key: String) throws { values.removeValue(forKey: key) }
    func writerScopeId() -> String? { nil }
}

private final class Slice6OAuthAuthorizer: OAuthAuthorizer {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        OAuthCallbackPayload(code: "test", state: expectedState)
    }
}

@MainActor
final class ClaritySlice6Tests: XCTestCase {

    private func makeStore() -> MessengerStore {
        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("alkemio-slice6-\(UUID().uuidString)")
                .path,
            secureStore: Slice6SecureStore(),
            oauthAuthorizer: Slice6OAuthAuthorizer()
        )
        store.sessionState = .signedIn
        return store
    }

    func testSingleCallSurfaceModeResolution() {
        let store = makeStore()
        XCTAssertEqual(store.callSurfaceMode, .hidden)

        store.activeCall = ActiveCallSession(
            roomId: "room-1",
            roomTitle: "Product Design",
            callId: "call-1",
            joinToken: "tok-1",
            isVideoInitial: true
        )
        store.showCallStage = true
        XCTAssertEqual(store.callSurfaceMode, .stage)

        store.showCallStage = false
        XCTAssertEqual(store.callSurfaceMode, .minimizedCard)

        store.activeCall = nil
        store.showCallStage = true
        XCTAssertEqual(store.callSurfaceMode, .hidden)
    }

    func testCallParticipantNameNormalizationAndGridColumns() {
        XCTAssertEqual(normalizeCallParticipantName(rawName: "You", isLocal: true), "You")
        XCTAssertEqual(normalizeCallParticipantName(rawName: "Elena Vance", isLocal: true), "You")
        XCTAssertEqual(normalizeCallParticipantName(rawName: "Marcus Chen", isLocal: false), "Marcus Chen")

        XCTAssertEqual(computeCallGridColumns(participantCount: 1, layoutMode: .grid), 1)
        XCTAssertEqual(computeCallGridColumns(participantCount: 2, layoutMode: .grid), 2)
        XCTAssertEqual(computeCallGridColumns(participantCount: 4, layoutMode: .grid), 2)
        XCTAssertGreaterThanOrEqual(computeCallGridColumns(participantCount: 6, layoutMode: .grid), 3)

        XCTAssertEqual(formatCallElapsedDuration(elapsedSecs: 65), "01:05")
        XCTAssertEqual(formatCallElapsedDuration(elapsedSecs: 3661), "1:01:01")
    }

    func testAiChatCallGatingAndScreenShareCapabilities() {
        XCTAssertFalse(canStartCallInRoom(roomKind: .direct, peerIsAi: true))
        XCTAssertTrue(canStartCallInRoom(roomKind: .direct, peerIsAi: false))
        XCTAssertTrue(canStartCallInRoom(roomKind: .group, peerIsAi: false))

        let textFps = screenShareTargetFps(optimization: .sharpText)
        let motionFps = screenShareTargetFps(optimization: .smoothVideo)
        XCTAssertGreaterThan(motionFps, textFps)

        let caps = ScreenSharePickerSheet.platformCapabilities
        #if os(macOS)
        XCTAssertTrue(caps.canEnumerateDisplays)
        XCTAssertTrue(caps.canEnumerateWindows)
        XCTAssertTrue(caps.canCaptureSystemAudio)
        XCTAssertTrue(caps.canToggleCursor)
        XCTAssertFalse(caps.usesSystemPickerPortal)
        #else
        XCTAssertTrue(caps.usesSystemPickerPortal)
        #endif
    }

    func testRustBackedEmojiCatalogAndShortcodeDetection() {
        let catalog = EmojiCatalog.shared
        XCTAssertGreaterThan(catalog.all.count, 500)

        let rocketHits = catalog.search(query: "rocket", limit: 10)
        XCTAssertTrue(rocketHits.contains(where: { $0.emoji == "🚀" }))

        let match = EmojiCatalog.trailingShortcodeQuery(in: "Ship it :roc")
        XCTAssertEqual(match?.query, "roc")

        XCTAssertNil(EmojiCatalog.trailingShortcodeQuery(in: "Check https://alkem.io"))
    }

    func testRustBackedMentionParserAndReplacementText() {
        let query = MentionParser.trailingMentionQuery(in: "Hello @Mar")
        XCTAssertEqual(query?.query, "Mar")
        XCTAssertNil(MentionParser.trailingMentionQuery(in: "email test@example.com"))

        let members = [
            FfiRoomMember(
                actorId: "actor-me",
                matrixUserId: "@me:alkem.io",
                displayName: "Elena Vance",
                avatarMxc: nil,
                avatarMonogram: "EV",
                avatarColorIndex: 0,
                role: .admin,
                presence: .online
            ),
            FfiRoomMember(
                actorId: "actor-marcus",
                matrixUserId: "@marcus:alkem.io",
                displayName: "Marcus Chen",
                avatarMxc: nil,
                avatarMonogram: "MC",
                avatarColorIndex: 1,
                role: .member,
                presence: .online
            ),
        ]
        let hits = MentionParser.candidates(
            for: "Mar",
            members: members,
            myActorId: "actor-me",
            allowRoomMention: true
        )
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.insertLabel, "Marcus Chen")

        if let boldQuery = MentionParser.trailingMentionQuery(in: "**@Mar"),
           let first = hits.first
        {
            XCTAssertEqual(
                MentionParser.replacementText(for: first, in: "**@Mar", query: boldQuery),
                "@Marcus Chen"
            )
        } else {
            XCTFail("Expected bold mention query to match")
        }
    }

    func testRichThreadSubtitleAndSharedMediaHelpers() {
        XCTAssertEqual(
            InspectorView.threadSubtitle(chatTitle: "Product Design", replyCount: 1),
            "in Product Design · 1 reply"
        )
        XCTAssertEqual(
            InspectorView.threadSubtitle(chatTitle: "Product Design", replyCount: 3),
            "in Product Design · 3 replies"
        )
        XCTAssertEqual(inferMimeTypeFromFilename(filename: "diagram.png"), "image/png")
        XCTAssertEqual(mediaKindForMime(mime: "image/png"), .image)
        XCTAssertFalse(formatFileSizeLabel(bytes: 2_400_000).isEmpty)
    }

    func testMentionParserCandidatesHandlesDuplicateActorIdsWithoutCrashing() {
        let duplicatedMembers = [
            FfiRoomMember(
                actorId: "actor-dup",
                matrixUserId: "@marcus:alkem.io",
                displayName: "Marcus Old",
                avatarMxc: nil,
                avatarMonogram: "MO",
                avatarColorIndex: 1,
                role: .member,
                presence: .offline
            ),
            FfiRoomMember(
                actorId: "actor-dup",
                matrixUserId: "@marcus:alkem.io",
                displayName: "Marcus Chen",
                avatarMxc: nil,
                avatarMonogram: "MC",
                avatarColorIndex: 1,
                role: .member,
                presence: .online
            ),
        ]
        let hits = MentionParser.candidates(
            for: "Mar",
            members: duplicatedMembers,
            myActorId: "actor-me",
            allowRoomMention: false
        )
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits.first?.insertLabel, "Marcus Chen")
    }

    func testLiveKitRemoteRawNameFallsBackWhenEmptyOrWhitespace() {
        let identity = "@550e8400-e29b-41d4-a716-446655440000:alkem.io:dev1"
        XCTAssertEqual(
            LiveKitCallTransport.resolveRemoteRawName(name: "", fallbackIdentity: identity),
            identity
        )
        XCTAssertEqual(
            LiveKitCallTransport.resolveRemoteRawName(name: "   \n ", fallbackIdentity: identity),
            identity
        )
        XCTAssertEqual(
            LiveKitCallTransport.resolveRemoteRawName(name: nil, fallbackIdentity: identity),
            identity
        )
        XCTAssertEqual(
            LiveKitCallTransport.resolveRemoteRawName(name: "  Marcus Chen  ", fallbackIdentity: identity),
            "Marcus Chen"
        )
    }

    func testExtractActorIdFromCallIdentityFormats() {
        XCTAssertEqual(
            MessengerStore.extractActorId(
                fromCallIdentity: "@550E8400-e29b-41d4-a716-446655440000:alkem.io:DEVICE123"
            ),
            "550e8400-e29b-41d4-a716-446655440000"
        )
        XCTAssertEqual(
            MessengerStore.extractActorId(
                fromCallIdentity: "@550e8400-e29b-41d4-a716-446655440000:alkem.io"
            ),
            "550e8400-e29b-41d4-a716-446655440000"
        )
        XCTAssertEqual(
            MessengerStore.extractActorId(
                fromCallIdentity: "550e8400-e29b-41d4-a716-446655440000"
            ),
            "550e8400-e29b-41d4-a716-446655440000"
        )
        XCTAssertNil(MessengerStore.extractActorId(fromCallIdentity: "   "))
    }

    func testEnrichCallParticipantsResolvesMemberDisplayNameAndDmTitleFallback() {
        let store = makeStore()
        let actorUuid = "550e8400-e29b-41d4-a716-446655440000"
        let liveKitId = "@\(actorUuid):alkem.io:WEBDEV01"

        // Case 1: Room member cached -> resolves `@<uuid>:alkem.io:<device>` & empty name to real member name + avatar.
        store.cachedMembersByRoom["group-1"] = [
            FfiRoomMember(
                actorId: actorUuid,
                matrixUserId: "@\(actorUuid):alkem.io",
                displayName: "Elena Vance",
                avatarMxc: "mxc://alkem.io/elena-avatar",
                avatarMonogram: "EV",
                avatarColorIndex: 3,
                role: .member,
                presence: .online
            )
        ]
        let rawParticipants = [
            CallParticipantState(
                id: liveKitId,
                name: "",
                isLocal: false,
                isSpeaking: false,
                isMuted: false,
                hasCamera: true,
                hasScreenShare: false
            ),
            CallParticipantState(
                id: liveKitId,
                name: liveKitId,
                isLocal: false,
                isSpeaking: true,
                isMuted: false,
                hasCamera: false,
                hasScreenShare: false
            ),
        ]
        let enrichedFromMember = store.enrichCallParticipants(rawParticipants, roomId: "group-1")
        XCTAssertEqual(enrichedFromMember.map(\.name), ["Elena Vance", "Elena Vance"])
        XCTAssertEqual(enrichedFromMember.first?.avatarMxc, "mxc://alkem.io/elena-avatar")
        XCTAssertEqual(
            normalizeCallParticipantName(rawName: enrichedFromMember[0].name, isLocal: false),
            "Elena Vance"
        )

        // Case 2: Members not yet loaded in a 1:1 DM -> falls back to DM room title & avatar instead of "Unknown person".
        store.cachedMembersByRoom = [:]
        store.rooms = [
            FfiRoomSummary(
                id: "dm-1",
                matrixRoomId: "!dm1:alkem.io",
                kind: .direct,
                title: "Marcus Chen",
                topic: nil,
                avatarMxc: "mxc://alkem.io/marcus-dm",
                avatarMonogram: "MC",
                avatarColorIndex: 2,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: nil,
                typingActorIds: [],
                typingNames: [],
                isPinned: false,
                isMuted: false,
                isArchived: false,
                isMarkedUnread: false,
                draftText: nil,
                peerPresence: .online,
                fullyReadEventId: nil,
                fullyReadUpToTsMs: nil,
                peerReadEventId: nil,
                peerReadUpToTsMs: nil,
                directPeerId: actorUuid,
                isVirtualContributor: false,
                canEditInfo: false,
                canInvite: false,
                canKickBan: false,
                canManageRoles: false,
                canResetConversation: false,
                activeCallId: nil,
                activeCallParticipants: [],
                activeCallMemberships: [],
                folderIds: []
            )
        ]
        let enrichedFromDm = store.enrichCallParticipants([rawParticipants[0]], roomId: "dm-1")
        XCTAssertEqual(enrichedFromDm.first?.name, "Marcus Chen")
        XCTAssertEqual(enrichedFromDm.first?.avatarMxc, "mxc://alkem.io/marcus-dm")
    }

    func testEnsureMediaPermissionPromptsAndThrowsOnDenied() async {
        // Authorized passes immediately without prompting.
        var prompted = false
        do {
            try await LiveKitCallTransport.ensureMediaPermission(
                for: .video,
                statusProvider: { _ in .authorized },
                requestAccess: { _ in
                    prompted = true
                    return true
                }
            )
            XCTAssertFalse(prompted)
        } catch {
            XCTFail("Expected .authorized to succeed, got \(error)")
        }

        // Denied throws CallMediaPermissionError.cameraDenied.
        do {
            try await LiveKitCallTransport.ensureMediaPermission(
                for: .video,
                statusProvider: { _ in .denied },
                requestAccess: { _ in true }
            )
            XCTFail("Expected .denied to throw CallMediaPermissionError.cameraDenied")
        } catch let err as CallMediaPermissionError {
            XCTAssertEqual(err, .cameraDenied)
            XCTAssertTrue(err.localizedDescription.contains("Camera"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Not determined prompts and throws .microphoneDenied when user declines.
        prompted = false
        do {
            try await LiveKitCallTransport.ensureMediaPermission(
                for: .audio,
                statusProvider: { _ in .notDetermined },
                requestAccess: { mediaType in
                    prompted = (mediaType == .audio)
                    return false
                }
            )
            XCTFail("Expected declined .notDetermined to throw .microphoneDenied")
        } catch let err as CallMediaPermissionError {
            XCTAssertTrue(prompted)
            XCTAssertEqual(err, .microphoneDenied)
            XCTAssertTrue(err.localizedDescription.contains("Microphone"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Not determined prompts and succeeds when user grants access.
        prompted = false
        do {
            try await LiveKitCallTransport.ensureMediaPermission(
                for: .video,
                statusProvider: { _ in .notDetermined },
                requestAccess: { mediaType in
                    prompted = (mediaType == .video)
                    return true
                }
            )
            XCTAssertTrue(prompted)
        } catch {
            XCTFail("Expected granted .notDetermined to succeed, got \(error)")
        }
    }

    func testVideoInputDeviceSnapshotHydrationAndSelection() async {
        @MainActor
        final class MockVideoCallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            var selectedVideoIds: [String] = []
            var devices: [CallVideoDevice] = [
                CallVideoDevice(id: "cam-builtin", name: "FaceTime HD Camera", isDefault: true),
                CallVideoDevice(id: "cam-usb", name: "Logitech Brio 4K", isDefault: false),
            ]
            var activeId: String? = "cam-builtin"

            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
            func selectVideoInput(deviceId: String) async throws {
                selectedVideoIds.append(deviceId)
                activeId = deviceId
                emit()
            }

            func emit() {
                onSnapshotChanged?(
                    CallTransportSnapshot(
                        connectionState: .connected,
                        isMicEnabled: true,
                        isCameraEnabled: true,
                        videoInputDevices: devices,
                        selectedVideoInputId: activeId
                    )
                )
            }
        }

        let transport = MockVideoCallTransport()
        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("alkemio-slice6-cam-\(UUID().uuidString)")
                .path,
            secureStore: Slice6SecureStore(),
            oauthAuthorizer: Slice6OAuthAuthorizer(),
            callTransport: transport
        )
        store.sessionState = .signedIn

        transport.emit()
        XCTAssertEqual(store.callVideoInputDevices.map(\.id), ["cam-builtin", "cam-usb"])
        XCTAssertEqual(store.selectedCallVideoInputId, "cam-builtin")

        await store.selectCallVideoInput("cam-usb")
        XCTAssertEqual(transport.selectedVideoIds, ["cam-usb"])
        XCTAssertEqual(store.selectedCallVideoInputId, "cam-usb")
    }

    func testReconcileAudioSelectionFollowsDefaultAndFallsBackOnDisconnect() {
        // Following System Default stays pinned to defaultId on OS changes.
        let follow = LiveKitCallTransport.reconcileAudioSelection(
            currentId: "default",
            availableIds: ["default", "airpods", "builtin"],
            defaultId: "default",
            followDefault: true
        )
        XCTAssertEqual(follow.selectedId, "default")
        XCTAssertTrue(follow.followDefault)
        XCTAssertFalse(follow.switchedToDefault)

        // Manual device stays selected while still connected.
        let keepManual = LiveKitCallTransport.reconcileAudioSelection(
            currentId: "airpods",
            availableIds: ["default", "airpods", "builtin"],
            defaultId: "default",
            followDefault: false
        )
        XCTAssertEqual(keepManual.selectedId, "airpods")
        XCTAssertFalse(keepManual.followDefault)
        XCTAssertFalse(keepManual.switchedToDefault)

        // Disconnected manual device falls back cleanly to System Default.
        let fallback = LiveKitCallTransport.reconcileAudioSelection(
            currentId: "airpods",
            availableIds: ["default", "builtin"],
            defaultId: "default",
            followDefault: false
        )
        XCTAssertEqual(fallback.selectedId, "default")
        XCTAssertTrue(fallback.followDefault)
        XCTAssertTrue(fallback.switchedToDefault)
    }

    func testMediaPermissionStatusMapping() {
        XCTAssertEqual(
            LiveKitCallTransport.mediaPermissionStatus(for: .video, statusProvider: { _ in .authorized }),
            .authorized
        )
        XCTAssertEqual(
            LiveKitCallTransport.mediaPermissionStatus(for: .audio, statusProvider: { _ in .notDetermined }),
            .notDetermined
        )
        XCTAssertEqual(
            LiveKitCallTransport.mediaPermissionStatus(for: .video, statusProvider: { _ in .denied }),
            .denied
        )
        XCTAssertEqual(
            LiveKitCallTransport.mediaPermissionStatus(for: .audio, statusProvider: { _ in .restricted }),
            .denied
        )
    }

    func testCameraMirrorModeMirrorsLocalMacSelfViewAndNeverMirrorsRemote() {
        XCTAssertEqual(CallStageView.cameraMirrorMode(isLocal: false), .off)
        #if os(macOS)
        XCTAssertEqual(CallStageView.cameraMirrorMode(isLocal: true), .mirror)
        #else
        XCTAssertEqual(CallStageView.cameraMirrorMode(isLocal: true), .auto)
        #endif
    }

    func testGapFillAtBottomStaysPinnedWhileExplicitOlderPaginationAndScrolledUpPreserveAnchor() {
        // 1. Gap-fill `[M1..M60, M80] -> [M1..M80]` while reader is already at bottom (`wasAtBottom = true`)
        //    and update is NOT explicit older-history pagination (`isOlderHistoryPrepend = false`):
        //    MUST NOT preserve old top anchor, MUST stay pinned at bottom!
        XCTAssertFalse(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 0,
                didPrepend: true,
                isOlderHistoryPrepend: false,
                wasAtBottom: true,
                layoutMutated: true
            )
        )
        XCTAssertTrue(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: true,
                isOlderHistoryPrepend: false,
                wasAtBottom: true,
                programmaticAnimationCount: 0,
                isAnimatingTailFollow: false
            )
        )

        // 2. Explicit older-history pagination (`paginateOlder: true` -> `isOlderHistoryPrepend = true`)
        //    MUST preserve top-edge anchor even when `wasAtBottom == true` (e.g. short <1-screen chat).
        XCTAssertTrue(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 0,
                didPrepend: true,
                isOlderHistoryPrepend: true,
                wasAtBottom: true,
                layoutMutated: true
            )
        )
        XCTAssertFalse(
            TimelineViewportPlanner.shouldFollowTailOnUpdate(
                didPrepend: true,
                isOlderHistoryPrepend: true,
                wasAtBottom: true,
                programmaticAnimationCount: 0,
                isAnimatingTailFollow: false
            )
        )

        // 3. Scrolled-up reader (`wasAtBottom == false`) receiving a gap-fill MUST still preserve anchor.
        XCTAssertTrue(
            TimelineViewportPlanner.shouldPreserveScrollAnchor(
                programmaticAnimationCount: 0,
                didPrepend: true,
                isOlderHistoryPrepend: false,
                wasAtBottom: false,
                layoutMutated: true
            )
        )
    }

    func testConfirmedOwnMessageWithLocalEchoIdIsEditableAndDeletable() {
        let makeItem: (String, String?, FfiSendState, String?, Bool) -> FfiTimelineItem = {
            senderId, mediaMxc, sendState, localEchoId, isRedacted in
            FfiTimelineItem(
                id: "ev-1",
                matrixEventId: "$ev-1",
                roomId: "room-1",
                senderId: senderId,
                senderName: "Elena",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "EL",
                senderAvatarColorIndex: 1,
                timestampMs: 1_700_000_000_000,
                bodyPlain: "Just sent from iPhone",
                bodyHtml: nil,
                richBlocks: [],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: mediaMxc,
                mediaMimeType: mediaMxc == nil ? nil : "image/png",
                mediaFilename: mediaMxc == nil ? nil : "photo.png",
                isVoiceNote: false,
                isRedacted: isRedacted,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: sendState,
                localEchoId: localEchoId,
                serverTsObserved: true
            )
        }

        // Confirmed own text message carrying SQLite `localEchoId` MUST be editable AND deletable.
        let ownSentTextWithEcho = makeItem("actor-me", nil, .sent, "local-echo-123", false)
        XCTAssertTrue(MessengerStore.canEditMessage(ownSentTextWithEcho, myActorId: "actor-me"))
        XCTAssertTrue(MessengerStore.canDeleteMessage(ownSentTextWithEcho, myActorId: "actor-me"))

        // Confirmed own media message with `localEchoId` is deletable, NOT text-editable.
        let ownSentMediaWithEcho = makeItem("actor-me", "mxc://alkem.io/img1", .sent, "local-echo-456", false)
        XCTAssertFalse(MessengerStore.canEditMessage(ownSentMediaWithEcho, myActorId: "actor-me"))
        XCTAssertTrue(MessengerStore.canDeleteMessage(ownSentMediaWithEcho, myActorId: "actor-me"))

        // Unconfirmed local-echo / failed / redacted / other-sender messages are neither editable nor deletable.
        let ownLocalEcho = makeItem("actor-me", nil, .localEcho, "local-echo-789", false)
        XCTAssertFalse(MessengerStore.canEditMessage(ownLocalEcho, myActorId: "actor-me"))
        XCTAssertFalse(MessengerStore.canDeleteMessage(ownLocalEcho, myActorId: "actor-me"))

        let ownFailed = makeItem("actor-me", nil, .failed, "local-echo-999", false)
        XCTAssertFalse(MessengerStore.canEditMessage(ownFailed, myActorId: "actor-me"))
        XCTAssertFalse(MessengerStore.canDeleteMessage(ownFailed, myActorId: "actor-me"))

        let otherSent = makeItem("actor-other", nil, .sent, nil, false)
        XCTAssertFalse(MessengerStore.canEditMessage(otherSent, myActorId: "actor-me"))
        XCTAssertFalse(MessengerStore.canDeleteMessage(otherSent, myActorId: "actor-me"))
    }

    func testMobileVerticalResizeOffsetShiftsTimelineOnKeyboardAndPreservesScrolledUpOnDismiss() {
        // 1. Keyboard opens while pinned at bottom -> stays glued to new maxOffsetY.
        let shrinkPinned = TimelineViewportPlanner.verticalResizeTargetOffsetY(
            wasPinnedToBottom: true,
            previousOffsetY: 1200,
            previousViewportHeight: 700,
            newViewportHeight: 400,
            minOffsetY: 0,
            maxOffsetY: 1500
        )
        XCTAssertEqual(shrinkPinned, 1500)

        // 2. Keyboard opens while scrolled up -> shifts up by deltaH (300) so message above composer stays visible.
        let shrinkScrolledUp = TimelineViewportPlanner.verticalResizeTargetOffsetY(
            wasPinnedToBottom: false,
            previousOffsetY: 600,
            previousViewportHeight: 700,
            newViewportHeight: 400,
            minOffsetY: 0,
            maxOffsetY: 1500
        )
        XCTAssertEqual(shrinkScrolledUp, 900)

        // 3. Short conversation (contentHeight < newViewportHeight -> maxOffsetY == minOffsetY == 0) stays at minOffsetY.
        let shrinkShort = TimelineViewportPlanner.verticalResizeTargetOffsetY(
            wasPinnedToBottom: true,
            previousOffsetY: 0,
            previousViewportHeight: 700,
            newViewportHeight: 400,
            minOffsetY: 0,
            maxOffsetY: 0
        )
        XCTAssertEqual(shrinkShort, 0)

        // 4. Keyboard dismisses while scrolled up -> returns nil so reading position is NEVER yanked upward.
        let growScrolledUp = TimelineViewportPlanner.verticalResizeTargetOffsetY(
            wasPinnedToBottom: false,
            previousOffsetY: 600,
            previousViewportHeight: 400,
            newViewportHeight: 700,
            minOffsetY: 0,
            maxOffsetY: 1200
        )
        XCTAssertNil(growScrolledUp)

        // 5. Keyboard dismisses while pinned at bottom -> rides cleanly back down to maxOffsetY.
        let growPinned = TimelineViewportPlanner.verticalResizeTargetOffsetY(
            wasPinnedToBottom: true,
            previousOffsetY: 1500,
            previousViewportHeight: 400,
            newViewportHeight: 700,
            minOffsetY: 0,
            maxOffsetY: 1200
        )
        XCTAssertEqual(growPinned, 1200)
    }

    func testUpwardScrollDismissesKeyboardOnDistanceOrFastFlickOnlyOnce() {
        // 1. Upward scroll >= 64 pt dismisses keyboard.
        XCTAssertTrue(
            TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: 1000,
                currentOffsetY: 936,
                velocityY: nil,
                isUserDragging: true,
                hasAlreadyDismissed: false
            )
        )

        // 2. Latch blocks duplicate dismissal within the same drag.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: 1000,
                currentOffsetY: 800,
                velocityY: -1.2,
                isUserDragging: true,
                hasAlreadyDismissed: true
            )
        )

        // 3. Fast upward flick (velocityY <= -0.6 pt/ms with > 8 pt upward travel) dismisses.
        XCTAssertTrue(
            TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: 1000,
                currentOffsetY: 985,
                velocityY: -0.75,
                isUserDragging: true,
                hasAlreadyDismissed: false
            )
        )

        // 4. Small slow nudge (< 64 pt, slow velocity) does NOT dismiss.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: 1000,
                currentOffsetY: 960,
                velocityY: -0.2,
                isUserDragging: true,
                hasAlreadyDismissed: false
            )
        )

        // 5. Downward scroll toward newer messages does NOT dismiss.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: 1000,
                currentOffsetY: 1120,
                velocityY: 1.0,
                isUserDragging: true,
                hasAlreadyDismissed: false
            )
        )

        // 6. Programmatic scroll (`isUserDragging == false`) does NOT dismiss.
        XCTAssertFalse(
            TimelineViewportPlanner.shouldDismissKeyboardOnUpwardScroll(
                dragStartOffsetY: 1000,
                currentOffsetY: 700,
                velocityY: -2.0,
                isUserDragging: false,
                hasAlreadyDismissed: false
            )
        )
    }
}
