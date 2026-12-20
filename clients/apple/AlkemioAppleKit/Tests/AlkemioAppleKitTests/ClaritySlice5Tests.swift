import AlkemioFFI
import Foundation
import XCTest

@testable import AlkemioAppleKit

private final class Slice5SecureStore: FfiSecureStore, @unchecked Sendable {
    private var values: [String: String] = [:]
    func set(key: String, value: String) throws { values[key] = value }
    func get(key: String) throws -> String? { values[key] }
    func delete(key: String) throws { values.removeValue(forKey: key) }
    func writerScopeId() -> String? { nil }
}

private final class Slice5OAuthAuthorizer: OAuthAuthorizer {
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
final class ClaritySlice5Tests: XCTestCase {

    private func makeSignedInStore() -> MessengerStore {
        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("alkemio-slice5-\(UUID().uuidString)")
                .path,
            secureStore: Slice5SecureStore(),
            oauthAuthorizer: Slice5OAuthAuthorizer()
        )
        store.sessionState = .signedIn
        return store
    }

    private func makeSelfProfile(avatarMxc: String? = nil, avatarFileId: String? = nil) -> FfiActorProfile {
        FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "User",
            kind: .user,
            handle: "elena",
            displayName: "Elena Vance",
            tagline: "Design Systems Lead",
            description: "Building Alkemio Clarity.",
            avatarFileId: avatarFileId,
            avatarMxcUri: avatarMxc,
            avatarMonogram: "EV",
            avatarColorIndex: 0,
            locationCity: "Amsterdam",
            locationCountry: "Netherlands",
            locationDisplay: "Amsterdam, NL",
            firstName: "Elena",
            lastName: "Vance",
            email: "elena@alkem.io",
            phone: nil,
            skills: ["Design Systems"],
            keywords: ["Clarity"],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: true)
        )
    }

    func testUploadAndRemoveMyAvatarUpdatesSelfAndInspectedProfile() async {
        let store = makeSignedInStore()
        let initial = makeSelfProfile(avatarMxc: nil, avatarFileId: nil)
        store.myProfile = initial
        store.inspectedProfile = initial

        var capturedMime: String?
        var capturedFilename: String?
        var capturedAspect: Double?
        store.uploadMyAvatarOverride = { _, mime, filename, aspect in
            capturedMime = mime
            capturedFilename = filename
            capturedAspect = aspect
            return self.makeSelfProfile(avatarMxc: "mxc://alkem.io/new-avatar", avatarFileId: "file-123")
        }
        store.removeMyAvatarOverride = {
            self.makeSelfProfile(avatarMxc: nil, avatarFileId: nil)
        }

        let uploaded = await store.uploadMyAvatar(
            bytes: Data([0x89, 0x50, 0x4E, 0x47]),
            mimeType: "image/png",
            filename: "portrait.png",
            aspectRatio: 1.0
        )
        XCTAssertTrue(uploaded)
        XCTAssertFalse(store.isUploadingMyAvatar)
        XCTAssertEqual(capturedMime, "image/png")
        XCTAssertEqual(capturedFilename, "portrait.png")
        XCTAssertEqual(capturedAspect, 1.0)
        XCTAssertEqual(store.myProfile?.avatarMxcUri, "mxc://alkem.io/new-avatar")
        XCTAssertEqual(store.inspectedProfile?.avatarFileId, "file-123")

        let removed = await store.removeMyAvatar()
        XCTAssertTrue(removed)
        XCTAssertFalse(store.isUploadingMyAvatar)
        XCTAssertNil(store.myProfile?.avatarMxcUri)
        XCTAssertNil(store.myProfile?.avatarFileId)
        XCTAssertNil(store.inspectedProfile?.avatarMxcUri)
    }

    func testUploadMyAvatarFencedAcrossSessionSignOut() async {
        let store = makeSignedInStore()
        store.myProfile = makeSelfProfile()

        var releaseUpload: CheckedContinuation<FfiActorProfile, Error>?
        store.uploadMyAvatarOverride = { _, _, _, _ in
            try await withCheckedThrowingContinuation { cont in
                releaseUpload = cont
            }
        }

        let uploadTask = Task {
            await store.uploadMyAvatar(
                bytes: Data([1, 2, 3]),
                mimeType: "image/png",
                filename: "stale.png",
                aspectRatio: 1.0
            )
        }

        for _ in 0..<20 where releaseUpload == nil {
            await Task.yield()
        }
        XCTAssertNotNil(releaseUpload)

        let signOutTask = Task {
            await store.signOut()
        }
        await Task.yield()

        releaseUpload?.resume(returning: makeSelfProfile(avatarMxc: "mxc://alkem.io/stale"))
        let result = await uploadTask.value
        await signOutTask.value

        XCTAssertFalse(result)
        XCTAssertNil(store.myProfile)
        XCTAssertFalse(store.isUploadingMyAvatar)
    }

    func testAccountPrivacyCoalescesConcurrentWritesAndRefreshesOnError() async {
        let store = makeSignedInStore()
        let initial = FfiAccountPrivacySettings(
            chatContact: .anyRegistered,
            allowEmailContact: true,
            profileVisibility: .registered,
            showContributionRolesPublicly: true
        )
        store.accountPrivacyLoaderOverride = { initial }
        await store.loadAccountPrivacySettings()
        XCTAssertEqual(store.accountPrivacySettings, initial)

        var firstWriteStarted = false
        var releaseFirstWrite: CheckedContinuation<FfiAccountPrivacySettings, Error>?
        var writtenSnapshots: [FfiAccountPrivacySettings] = []

        store.accountPrivacyWriterOverride = { next in
            writtenSnapshots.append(next)
            if !firstWriteStarted {
                firstWriteStarted = true
                return try await withCheckedThrowingContinuation { cont in
                    releaseFirstWrite = cont
                }
            }
            return next
        }

        var v1 = initial
        v1.allowEmailContact = false
        var v2 = v1
        v2.chatContact = .nobody
        var v3 = v2
        v3.profileVisibility = .members

        let t1 = Task { await store.updateAccountPrivacySettings(v1) }
        for _ in 0..<20 where releaseFirstWrite == nil {
            await Task.yield()
        }
        let t2 = Task { await store.updateAccountPrivacySettings(v2) }
        let t3 = Task { await store.updateAccountPrivacySettings(v3) }
        await t2.value
        await t3.value

        releaseFirstWrite?.resume(returning: v1)
        await t1.value

        XCTAssertEqual(writtenSnapshots, [v1, v3])
        XCTAssertEqual(store.accountPrivacySettings, v3)
        XCTAssertNil(store.accountPrivacyError)

        // Error path refreshes authoritative server state to prevent partial-commit drift.
        let serverPartialState = FfiAccountPrivacySettings(
            chatContact: .anyRegistered,
            allowEmailContact: false,
            profileVisibility: .members,
            showContributionRolesPublicly: true
        )
        store.accountPrivacyWriterOverride = { _ in
            throw NSError(domain: "AlkemioTest", code: 500, userInfo: [NSLocalizedDescriptionKey: "Partial failure"])
        }
        store.accountPrivacyLoaderOverride = { serverPartialState }

        var failingNext = v3
        failingNext.chatContact = .anyRegistered
        failingNext.showContributionRolesPublicly = false
        await store.updateAccountPrivacySettings(failingNext)

        XCTAssertNotNil(store.accountPrivacyError)
        XCTAssertEqual(store.accountPrivacySettings, serverPartialState)
    }

    func testSharedContentCountsAndPaginationAcrossTabs() {
        let store = makeSignedInStore()
        let roomId = "room-shared-1"
        store.selectedRoomId = roomId

        store.sharedContentCountsOverride = { requestedRoom in
            XCTAssertEqual(requestedRoom, roomId)
            return FfiSharedContentCounts(mediaCount: 32, filesCount: 4, linksCount: 7)
        }

        var recordedCursors: [Int64?] = []
        store.sharedContentListOverride = { _, kind, beforeTsMs, limit in
            recordedCursors.append(beforeTsMs)
            switch kind {
            case .media:
                if beforeTsMs == nil {
                    return (0..<Int(limit)).map { idx in
                        FfiSharedContentItem(
                            messageId: "m-\(idx)",
                            roomId: roomId,
                            senderId: "actor-1",
                            senderName: "Marcus Chen",
                            timestampMs: Int64(2_000_000 - idx * 1000),
                            kind: .media,
                            mediaKind: .image,
                            mxcUri: "mxc://alkem.io/img-\(idx)",
                            mimeType: "image/png",
                            filename: "shot-\(idx).png",
                            width: 800,
                            height: 600,
                            sizeBytes: 120_000,
                            durationMs: nil,
                            isVoiceNote: false,
                            url: nil,
                            urlDomain: nil,
                            textSnippet: nil
                        )
                    }
                } else {
                    return [
                        FfiSharedContentItem(
                            messageId: "m-30",
                            roomId: roomId,
                            senderId: "actor-2",
                            senderName: "Sofia Lind",
                            timestampMs: 1_900_000,
                            kind: .media,
                            mediaKind: .video,
                            mxcUri: "mxc://alkem.io/vid-30",
                            mimeType: "video/mp4",
                            filename: "demo.mp4",
                            width: 1280,
                            height: 720,
                            sizeBytes: 2_400_000,
                            durationMs: 18_000,
                            isVoiceNote: false,
                            url: nil,
                            urlDomain: nil,
                            textSnippet: nil
                        )
                    ]
                }
            case .links:
                return [
                    FfiSharedContentItem(
                        messageId: "l-1",
                        roomId: roomId,
                        senderId: "actor-2",
                        senderName: "Sofia Lind",
                        timestampMs: 1_999_000,
                        kind: .links,
                        mediaKind: nil,
                        mxcUri: nil,
                        mimeType: nil,
                        filename: nil,
                        width: nil,
                        height: nil,
                        sizeBytes: nil,
                        durationMs: nil,
                        isVoiceNote: false,
                        url: "https://alkem.io/hubs/clarity",
                        urlDomain: "alkem.io",
                        textSnippet: "Updated Clarity roadmap"
                    )
                ]
            case .files:
                return []
            }
        }

        store.openSharedContent(tab: .media)
        XCTAssertEqual(store.inspectorMode, .sharedMedia)
        XCTAssertEqual(store.sharedContentCounts.mediaCount, 32)
        XCTAssertEqual(store.sharedContentCounts.filesCount, 4)
        XCTAssertEqual(store.sharedContentCounts.linksCount, 7)
        XCTAssertEqual(store.sharedContentItems.count, 30)
        XCTAssertTrue(store.sharedContentHasMore)

        store.loadSharedContent(for: roomId, kind: .media, reset: false)
        XCTAssertEqual(recordedCursors.last ?? nil, 2_000_000 - 29 * 1000)
        XCTAssertEqual(store.sharedContentItems.count, 31)
        XCTAssertFalse(store.sharedContentHasMore)

        store.loadSharedContent(for: roomId, kind: .links, reset: true)
        XCTAssertEqual(store.sharedContentTab, .links)
        XCTAssertEqual(store.sharedContentItems.count, 1)
        XCTAssertEqual(store.sharedContentItems.first?.urlDomain, "alkem.io")
    }

    func testTimelineUpdatedPreservesLoadedSharedContentPaginationPages() {
        let store = makeSignedInStore()
        let roomId = "room-shared-live"
        store.selectedRoomId = roomId

        var includeNewestItem = false
        store.sharedContentCountsOverride = { _ in
            FfiSharedContentCounts(mediaCount: includeNewestItem ? 32 : 31, filesCount: 0, linksCount: 0)
        }
        store.sharedContentListOverride = { _, _, beforeTsMs, limit in
            if beforeTsMs == nil {
                var items: [FfiSharedContentItem] = []
                if includeNewestItem {
                    items.append(
                        FfiSharedContentItem(
                            messageId: "m-new",
                            roomId: roomId,
                            senderId: "actor-3",
                            senderName: "Priya Patel",
                            timestampMs: 3_000_000,
                            kind: .media,
                            mediaKind: .image,
                            mxcUri: "mxc://alkem.io/img-new",
                            mimeType: "image/png",
                            filename: "new.png",
                            width: 800,
                            height: 600,
                            sizeBytes: 90_000,
                            durationMs: nil,
                            isVoiceNote: false,
                            url: nil,
                            urlDomain: nil,
                            textSnippet: nil
                        )
                    )
                }
                let remaining = Int(limit) - items.count
                items.append(contentsOf: (0..<remaining).map { idx in
                    FfiSharedContentItem(
                        messageId: "m-\(idx)",
                        roomId: roomId,
                        senderId: "actor-1",
                        senderName: "Marcus Chen",
                        timestampMs: Int64(2_000_000 - idx * 1000),
                        kind: .media,
                        mediaKind: .image,
                        mxcUri: "mxc://alkem.io/img-\(idx)",
                        mimeType: "image/png",
                        filename: "shot-\(idx).png",
                        width: 800,
                        height: 600,
                        sizeBytes: 120_000,
                        durationMs: nil,
                        isVoiceNote: false,
                        url: nil,
                        urlDomain: nil,
                        textSnippet: nil
                    )
                })
                return items
            }
            return [
                FfiSharedContentItem(
                    messageId: "m-page2",
                    roomId: roomId,
                    senderId: "actor-2",
                    senderName: "Sofia Lind",
                    timestampMs: 1_500_000,
                    kind: .media,
                    mediaKind: .image,
                    mxcUri: "mxc://alkem.io/img-page2",
                    mimeType: "image/png",
                    filename: "page2.png",
                    width: 800,
                    height: 600,
                    sizeBytes: 110_000,
                    durationMs: nil,
                    isVoiceNote: false,
                    url: nil,
                    urlDomain: nil,
                    textSnippet: nil
                )
            ]
        }

        store.openSharedContent(tab: .media)
        store.loadSharedContent(for: roomId, kind: .media, reset: false)
        XCTAssertEqual(store.sharedContentItems.count, 31)
        XCTAssertEqual(store.sharedContentItems.last?.messageId, "m-page2")

        // Incoming live timeline update must prepend the new item WITHOUT wiping page 2.
        includeNewestItem = true
        store.handleCoreEvent(.timelineUpdated(roomId: roomId))

        XCTAssertEqual(store.sharedContentCounts.mediaCount, 32)
        XCTAssertEqual(store.sharedContentItems.first?.messageId, "m-new")
        XCTAssertTrue(store.sharedContentItems.contains(where: { $0.messageId == "m-page2" }))
        XCTAssertEqual(store.sharedContentItems.count, 32)
    }

    func testAttachmentFileActionsQuarantineAndRiskyExtensionRevealOnly() throws {
        // Risky executable/script/installer/location extensions MUST be reveal-only.
        let riskyFilenames = [
            "payload.terminal",
            "installer.pkg",
            "runme.command",
            "fake.app",
            "phish.webloc",
            "link.inetloc",
            "local.fileloc",
            "script.sh",
            "bundle.dmg",
            "win.exe",
        ]
        for name in riskyFilenames {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            XCTAssertTrue(
                AttachmentFileActions.shouldRevealInsteadOfOpen(url),
                "Expected \(name) to be classified as reveal-only"
            )
            #if os(macOS)
            var didOpen = false
            var didReveal = false
            let ok = AttachmentFileActions.openStagedFileOnMac(
                url,
                opener: { _ in didOpen = true; return true },
                revealer: { _ in didReveal = true }
            )
            XCTAssertTrue(ok)
            XCTAssertFalse(didOpen, "\(name) must never be auto-opened")
            XCTAssertTrue(didReveal, "\(name) must be revealed in Finder instead")
            #endif
        }

        // Safe document types are opened normally AND carry macOS quarantine metadata on staged copies.
        let srcDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-quarantine-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: srcDir) }

        let srcFile = srcDir.appendingPathComponent("source.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: srcFile)

        let scopeId = "slice5-quarantine-\(UUID().uuidString)"
        let staged = try AttachmentFileActions.stageOpenableCopy(
            cachedURL: srcFile,
            filename: "report.pdf",
            mimeType: "application/pdf",
            contentKey: nil,
            scopeId: scopeId
        )
        defer {
            let parentDir = staged.deletingLastPathComponent()
            _ = Darwin.chmod(parentDir.path, 0o700)
            try? FileManager.default.removeItem(at: parentDir)
        }

        XCTAssertFalse(AttachmentFileActions.shouldRevealInsteadOfOpen(staged))
        #if os(macOS)
        let values = try staged.resourceValues(forKeys: [.quarantinePropertiesKey])
        let quarantine = values.quarantineProperties
        XCTAssertNotNil(quarantine, "Staged attachment copies must carry macOS quarantine properties")
        XCTAssertEqual(quarantine?[kLSQuarantineAgentNameKey as String] as? String, "Alkemio")

        var openedURL: URL?
        var revealedURL: URL?
        let ok = AttachmentFileActions.openStagedFileOnMac(
            staged,
            opener: { openedURL = $0; return true },
            revealer: { revealedURL = $0 }
        )
        XCTAssertTrue(ok)
        XCTAssertEqual(openedURL, staged)
        XCTAssertNil(revealedURL)
        #endif
    }

    func testAccountPrivacyDefaultMatchesRustAllowEmailContactFalse() {
        XCTAssertFalse(FfiAccountPrivacySettings.defaultSettings.allowEmailContact)
    }
}
