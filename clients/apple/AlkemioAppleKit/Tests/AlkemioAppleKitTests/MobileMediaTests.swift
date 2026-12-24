import AlkemioFFI
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import AlkemioAppleKit
#if os(macOS)
import AppKit
#endif

final class MobileMediaTests: XCTestCase {
    func testPickedMediaStagingPreferredExtensionAndMime() {
        XCTAssertEqual(
            PickedMediaStaging.preferredExtension(contentTypes: [.quickTimeMovie]),
            "mov"
        )
        XCTAssertEqual(
            PickedMediaStaging.preferredExtension(contentTypes: [.mpeg4Movie]),
            "mp4"
        )
        XCTAssertEqual(
            PickedMediaStaging.preferredExtension(contentTypes: [.heic]),
            "heic"
        )
        XCTAssertEqual(
            PickedMediaStaging.preferredExtension(contentTypes: [.jpeg]),
            "jpg"
        )
        XCTAssertEqual(
            PickedMediaStaging.preferredExtension(contentTypes: [.png]),
            "png"
        )
        XCTAssertEqual(
            PickedMediaStaging.preferredExtension(contentTypes: [.item], fallbackFilename: "IMG_0042.MOV"),
            "mov"
        )

        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "mov"), "video/quicktime")
        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "MOV"), "video/quicktime")
        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "mp4"), "video/mp4")
        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "heic"), "image/heic")
        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "jpg"), "image/jpeg")
        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "png"), "image/png")
        XCTAssertEqual(PickedMediaStaging.mimeType(forExtension: "unknown"), "application/octet-stream")
    }

    func testPickedMediaStagingResolvedFilename() {
        XCTAssertEqual(
            PickedMediaStaging.resolvedFilename(from: "IMG_1234.MOV", preferredExtension: "mov", isVideo: true),
            "IMG_1234.MOV"
        )
        XCTAssertEqual(
            PickedMediaStaging.resolvedFilename(from: "clip", preferredExtension: "mov", isVideo: true),
            "clip.mov"
        )
        XCTAssertEqual(
            PickedMediaStaging.resolvedFilename(from: nil, preferredExtension: "mov", isVideo: true),
            "video.mov"
        )
        XCTAssertEqual(
            PickedMediaStaging.resolvedFilename(from: "", preferredExtension: "heic", isVideo: false),
            "photo.heic"
        )
        XCTAssertEqual(
            PickedMediaStaging.resolvedFilename(from: "../../evil.mov", preferredExtension: "mov", isVideo: true),
            "evil.mov"
        )
    }

    func testPickedMediaStagingCopiesOnDiskWithQuickTimeMime() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-mobile-media-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let sourceURL = tmpDir.appendingPathComponent("holiday.MOV")
        let payload = Data("fake-quicktime-mov-bytes".utf8)
        try payload.write(to: sourceURL)

        let stagedDir = tmpDir.appendingPathComponent("staged", isDirectory: true)
        let staged = try PickedMediaStaging.stageCopiedFile(
            from: sourceURL,
            preferredExtension: "mov",
            isVideo: true,
            stagingDirectory: stagedDir
        )

        XCTAssertEqual(staged.filename, "holiday.MOV")
        XCTAssertEqual(staged.mimeType, "video/quicktime")
        XCTAssertTrue(FileManager.default.fileExists(atPath: staged.fileURL.path))
        XCTAssertEqual(try Data(contentsOf: staged.fileURL), payload)
        XCTAssertNotEqual(staged.fileURL.standardizedFileURL, sourceURL.standardizedFileURL)
    }

    @MainActor
    func testStageAlreadyCopiedFileStagesAndCleansUpTempFile() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-store-stage-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = MessengerStore(dataDir: tmpDir.path)
        let roomId = "!room:alkem.io"
        store.selectedRoomId = roomId

        let fileURL = tmpDir.appendingPathComponent("clip.mov")
        try Data("mov".utf8).write(to: fileURL)

        store.stageAlreadyCopiedFile(
            stagedURL: fileURL,
            filename: "clip.mov",
            mimeType: "video/quicktime",
            targetRoomId: roomId,
            expectedSessionEpoch: store.sessionEpoch
        )

        let staged = store.stagedAttachments(roomId: roomId)
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(staged.first?.filename, "clip.mov")
        XCTAssertEqual(staged.first?.mimeType, "video/quicktime")
        XCTAssertTrue(staged.first?.isTemporaryClipboardFile == true)

        if let id = staged.first?.id {
            store.removeStagedAttachment(id: id, targetRoomId: roomId)
        }
        XCTAssertTrue(store.stagedAttachments(roomId: roomId).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    @MainActor
    func testStageAlreadyCopiedFileDeletesTempOnStaleSessionEpoch() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-store-stale-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = MessengerStore(dataDir: tmpDir.path)
        let roomId = "!room:alkem.io"
        store.selectedRoomId = roomId

        let fileURL = tmpDir.appendingPathComponent("stale.mov")
        try Data("mov".utf8).write(to: fileURL)

        store.stageAlreadyCopiedFile(
            stagedURL: fileURL,
            filename: "stale.mov",
            mimeType: "video/quicktime",
            targetRoomId: roomId,
            expectedSessionEpoch: store.sessionEpoch &+ 1
        )

        XCTAssertTrue(store.stagedAttachments(roomId: roomId).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    func testInlineVideoPlaybackStateTransitions() {
        var state = InlineVideoPlaybackState(currentTime: 0, duration: 20, isPlaying: true)
        XCTAssertEqual(state.progress, 0, accuracy: 0.0001)
        XCTAssertEqual(state.formattedTimeLabel, "0:00 / 0:20")

        state.updateTime(5)
        XCTAssertEqual(state.progress, 0.25, accuracy: 0.0001)
        XCTAssertEqual(state.formattedTimeLabel, "0:05 / 0:20")

        // Pause mid-stream does not request seek
        XCTAssertNil(state.togglePlayPause())
        XCTAssertFalse(state.isPlaying)

        // Resume mid-stream does not request seek
        XCTAssertNil(state.togglePlayPause())
        XCTAssertTrue(state.isPlaying)

        // Reaching end sets didReachEnd and pauses; next play requests seek(0)
        state.markReachedEnd()
        XCTAssertFalse(state.isPlaying)
        XCTAssertTrue(state.didReachEnd)
        XCTAssertEqual(state.currentTime, 20, accuracy: 0.0001)

        XCTAssertEqual(state.togglePlayPause(), 0)
        XCTAssertTrue(state.isPlaying)
        XCTAssertFalse(state.didReachEnd)
        XCTAssertEqual(state.currentTime, 0, accuracy: 0.0001)

        // Seeking clamps out-of-range fractions
        XCTAssertEqual(state.seek(toFraction: 1.5), 20, accuracy: 0.0001)
        XCTAssertEqual(state.seek(toFraction: -0.5), 0, accuracy: 0.0001)
        XCTAssertEqual(state.seek(toFraction: 0.5), 10, accuracy: 0.0001)
    }

    func testAVPlayableFileResolverMaterializesRealFileAndReplacesStaleSymlink() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory
            .appendingPathComponent("alkemio-av-mov-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let cachedFile = tmpDir.appendingPathComponent("abcdef0123456789")
        let payload = Data([0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20, 0x00, 0x00, 0x00, 0x00])
        try payload.write(to: cachedFile)

        // First call produces a real non-symlink .mov file sharing the inode & bytes.
        let playable = AVPlayableFileResolver.playableURL(
            for: cachedFile,
            filename: "tree.MOV",
            mimeType: "video/quicktime"
        )
        defer { try? fm.removeItem(at: playable) }

        XCTAssertEqual(playable.pathExtension.lowercased(), "mov")
        let attrs = try fm.attributesOfItem(atPath: playable.path)
        XCTAssertEqual(attrs[.type] as? FileAttributeType, .typeRegular)
        XCTAssertEqual(try Data(contentsOf: playable), payload)

        let srcAttrs = try fm.attributesOfItem(atPath: cachedFile.path)
        XCTAssertEqual(
            attrs[.systemFileNumber] as? NSNumber,
            srcAttrs[.systemFileNumber] as? NSNumber,
            "Expected APFS hard link sharing the same inode"
        )

        // Simulate a leftover symlink from an older build at the exact same cache path and
        // verify AVPlayableFileResolver replaces it with a real regular file.
        try fm.removeItem(at: playable)
        try fm.createSymbolicLink(at: playable, withDestinationURL: cachedFile)
        XCTAssertEqual(
            try fm.attributesOfItem(atPath: playable.path)[.type] as? FileAttributeType,
            .typeSymbolicLink
        )

        let replaced = AVPlayableFileResolver.playableURL(
            for: cachedFile,
            filename: "tree.MOV",
            mimeType: "video/quicktime"
        )
        XCTAssertEqual(replaced, playable)
        XCTAssertEqual(
            try fm.attributesOfItem(atPath: replaced.path)[.type] as? FileAttributeType,
            .typeRegular
        )
        XCTAssertEqual(try Data(contentsOf: replaced), payload)
    }

    func testAVPlayableFileResolverSniffsMagicBytesForQuickTimeAndMp4() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory
            .appendingPathComponent("alkemio-av-sniff-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        // QuickTime ftypqt   header (even if mislabeled as video/mp4 or nil) -> .mov
        let qtFile = tmpDir.appendingPathComponent("hash-qt")
        let qtHeader = Data([0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x71, 0x74, 0x20, 0x20, 0x20, 0x05, 0x03, 0x00])
        try qtHeader.write(to: qtFile)
        XCTAssertEqual(AVPlayableFileResolver.sniffedExtension(at: qtFile), "mov")
        let qtPlayable = AVPlayableFileResolver.playableURL(
            for: qtFile,
            filename: "clip.mp4",
            mimeType: "video/mp4"
        )
        defer { try? fm.removeItem(at: qtPlayable) }
        XCTAssertEqual(qtPlayable.pathExtension.lowercased(), "mov")

        // ISO-BMFF ftypisom header -> .mp4
        let mp4File = tmpDir.appendingPathComponent("hash-mp4")
        let mp4Header = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D, 0x00, 0x00, 0x02, 0x00])
        try mp4Header.write(to: mp4File)
        XCTAssertEqual(AVPlayableFileResolver.sniffedExtension(at: mp4File), "mp4")
        let mp4Playable = AVPlayableFileResolver.playableURL(
            for: mp4File,
            filename: nil,
            mimeType: nil
        )
        defer { try? fm.removeItem(at: mp4Playable) }
        XCTAssertEqual(mp4Playable.pathExtension.lowercased(), "mp4")
    }

    func testCallDeviceSwitchCoordinatorOptimisticSelectionAndCoalescing() {
        var coordinator = CallDeviceSwitchCoordinator()

        // Rapid audio input switches coalesce so stale completions are ignored.
        let micGen1 = coordinator.beginAudioInputSwitch(deviceId: "mic-a")
        XCTAssertEqual(coordinator.pendingAudioInputId, "mic-a")
        XCTAssertTrue(coordinator.isLatestAudioInputSwitch(micGen1))

        let micGen2 = coordinator.beginAudioInputSwitch(deviceId: "mic-b")
        XCTAssertEqual(coordinator.pendingAudioInputId, "mic-b")
        XCTAssertFalse(coordinator.isLatestAudioInputSwitch(micGen1))
        XCTAssertFalse(coordinator.finishAudioInputSwitch(micGen1))
        XCTAssertEqual(coordinator.pendingAudioInputId, "mic-b")

        XCTAssertTrue(coordinator.finishAudioInputSwitch(micGen2))
        XCTAssertNil(coordinator.pendingAudioInputId)

        // Output and video input fences are independent.
        let outGen1 = coordinator.beginAudioOutputSwitch(deviceId: "spk-1")
        let camGen1 = coordinator.beginVideoInputSwitch()
        let camGen2 = coordinator.beginVideoInputSwitch()

        XCTAssertTrue(coordinator.finishAudioOutputSwitch(outGen1))
        XCTAssertNil(coordinator.pendingAudioOutputId)
        XCTAssertFalse(coordinator.finishVideoInputSwitch(camGen1))
        XCTAssertTrue(coordinator.finishVideoInputSwitch(camGen2))
    }

    func testAudioSessionPlaybackPolicySkipsActiveCallAndPlayAndRecord() {
        let playAndRecord = AudioSessionPlaybackPolicy.playAndRecordCategoryRawValue
        XCTAssertFalse(
            AudioSessionPlaybackPolicy.shouldConfigurePlaybackSession(
                isCallActive: true,
                currentCategoryRawValue: "AVAudioSessionCategoryAmbient"
            )
        )
        XCTAssertFalse(
            AudioSessionPlaybackPolicy.shouldConfigurePlaybackSession(
                isCallActive: false,
                currentCategoryRawValue: playAndRecord
            )
        )
        XCTAssertFalse(
            AudioSessionPlaybackPolicy.shouldDeactivatePlaybackSession(
                isCallActive: false,
                currentCategoryRawValue: playAndRecord
            )
        )
        XCTAssertTrue(
            AudioSessionPlaybackPolicy.shouldConfigurePlaybackSession(
                isCallActive: false,
                currentCategoryRawValue: "AVAudioSessionCategoryAmbient"
            )
        )
        XCTAssertTrue(
            AudioSessionPlaybackPolicy.shouldDeactivatePlaybackSession(
                isCallActive: false,
                currentCategoryRawValue: "AVAudioSessionCategoryPlayback"
            )
        )
    }

    func testPruneOrphanedHardLinksRemovesOrphansAndKeepsLiveLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory
            .appendingPathComponent("alkemio-prune-test-\(UUID().uuidString)", isDirectory: true)
        let cacheDir = root.appendingPathComponent("av-cache", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Live source + hard link (st_nlink == 2) -> must survive prune
        let liveSource = root.appendingPathComponent("live-src")
        try Data("live".utf8).write(to: liveSource)
        let liveLink = cacheDir.appendingPathComponent("live.mov")
        try fm.linkItem(at: liveSource, to: liveLink)

        // Evicted source + orphaned hard link (st_nlink drops to 1) -> must be pruned
        let evictedSource = root.appendingPathComponent("evicted-src")
        try Data("evicted".utf8).write(to: evictedSource)
        let orphanLink = cacheDir.appendingPathComponent("orphan.mov")
        try fm.linkItem(at: evictedSource, to: orphanLink)
        try fm.removeItem(at: evictedSource)

        // Leftover symlink -> must be pruned
        let staleSymlink = cacheDir.appendingPathComponent("stale.mov")
        try fm.createSymbolicLink(at: staleSymlink, withDestinationURL: liveSource)

        let removed = AVPlayableFileResolver.pruneOrphanedHardLinks(in: cacheDir)
        XCTAssertEqual(removed, 2)
        XCTAssertTrue(fm.fileExists(atPath: liveLink.path))
        XCTAssertFalse(fm.fileExists(atPath: orphanLink.path))
        XCTAssertNil(try? fm.attributesOfItem(atPath: staleSymlink.path))
    }

    @MainActor
    func testRemoteScreenShareAutoShareFocusManualGridAndRestore() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-share-layout-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = MessengerStore(dataDir: tmpDir.path)
        store.callLayoutMode = .speaker

        // 1. Local/remote share starts -> auto-switches to .shareFocus and remembers .speaker
        store.activeScreenShareSource = ScreenShareSourceDescriptor(id: "disp-1", kind: .display, title: "Main Display")
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.callLayoutMode, .shareFocus)
        XCTAssertEqual(store.preShareCallLayoutMode, .speaker)
        XCTAssertNotNil(store.activeScreenSharePresenterId)

        // 2. Screen share ends while still in .shareFocus -> restores pre-share .speaker layout
        store.activeScreenShareSource = nil
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.callLayoutMode, .speaker)
        XCTAssertNil(store.preShareCallLayoutMode)
        XCTAssertNil(store.activeScreenSharePresenterId)

        // 3. New share starts -> auto-switches to .shareFocus; user manually switches to .grid
        //    for the SAME presenter -> honored (not snapped back to .shareFocus)
        store.activeScreenShareSource = ScreenShareSourceDescriptor(id: "disp-1", kind: .display, title: "Main Display")
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.callLayoutMode, .shareFocus)

        store.callLayoutMode = .grid
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.callLayoutMode, .grid)

        // 4. Share ends after manual .grid choice -> stays on user's chosen .grid layout
        store.activeScreenShareSource = nil
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.callLayoutMode, .grid)
        XCTAssertNil(store.preShareCallLayoutMode)
        XCTAssertNil(store.activeScreenSharePresenterId)
    }

    @MainActor
    func testUndockDockWindowAndIndependentCallChatState() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-undock-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = MessengerStore(dataDir: tmpDir.path)
        var openCount = 0
        var closeCount = 0
        var focusCount = 0
        store.onOpenCallWindow = { openCount += 1 }
        store.onCloseCallWindow = { closeCount += 1 }
        store.onFocusCallWindow = { focusCount += 1 }

        store.selectedRoomId = "!call-room:alkem.io"
        store.activeCall = ActiveCallSession(
            roomId: "!call-room:alkem.io",
            roomTitle: "Design Sync",
            callId: "call-1",
            isVideoInitial: true,
            startedAt: Date()
        )
        store.showCallStage = true
        XCTAssertEqual(store.callSurfaceMode, .stage)

        // Undock -> main window drops to .minimizedCard, call stays active, window opens
        store.undockCallWindow()
        XCTAssertTrue(store.isCallUndocked)
        XCTAssertFalse(store.showCallStage)
        XCTAssertEqual(store.callSurfaceMode, .minimizedCard)
        XCTAssertNotNil(store.activeCall)
        XCTAssertEqual(openCount, 1)

        // Focus undocked window
        store.focusCallWindow()
        XCTAssertEqual(focusCount, 1)

        // Browsing another chat in the main window does NOT disturb undocked call chat state
        store.callRoomDraftText = "Sharing deck now"
        store.selectRoom("!other-room:alkem.io")
        XCTAssertEqual(store.selectedRoomId, "!other-room:alkem.io")
        XCTAssertEqual(store.callRoomDraftText, "Sharing deck now")
        XCTAssertTrue(store.isCallUndocked)

        // Toggle call chat clears unread count
        store.callRoomUnreadCount = 3
        store.toggleCallChat()
        XCTAssertTrue(store.isCallChatVisible)
        XCTAssertEqual(store.callRoomUnreadCount, 0)

        // Dock -> closes pop-out window, restores docked stage, NEVER hangs up
        store.dockCallWindow()
        XCTAssertFalse(store.isCallUndocked)
        XCTAssertTrue(store.showCallStage)
        XCTAssertEqual(store.callSurfaceMode, .stage)
        XCTAssertNotNil(store.activeCall)
        XCTAssertEqual(closeCount, 1)

        // Clicking a different chat while docked minimizes call to sidebar card
        store.selectRoom("!third-room:alkem.io")
        XCTAssertFalse(store.showCallStage)
        XCTAssertEqual(store.callSurfaceMode, .minimizedCard)
    }

    func testIOSBroadcastConfigResolvesFromInfoPlistAndFallsBackCleanly() {
        let explicit = IOSBroadcastConfig.resolve(from: [
            "CFBundleIdentifier": "org.example.app",
            "AlkemioBroadcastAppGroup": "group.org.example.app",
            "AlkemioBroadcastExtensionBundleID": "org.example.app.broadcast",
        ])
        XCTAssertEqual(explicit.appGroupIdentifier, "group.org.example.app")
        XCTAssertEqual(explicit.extensionBundleIdentifier, "org.example.app.broadcast")

        let rtcFallback = IOSBroadcastConfig.resolve(from: [
            "CFBundleIdentifier": "org.example.rtc",
            "RTCAppGroupIdentifier": "group.org.example.rtc",
            "RTCScreenSharingExtension": "org.example.rtc.broadcast",
        ])
        XCTAssertEqual(rtcFallback.appGroupIdentifier, "group.org.example.rtc")
        XCTAssertEqual(rtcFallback.extensionBundleIdentifier, "org.example.rtc.broadcast")

        // Unexpanded build-setting placeholders fall back to bundle-derived values
        let derived = IOSBroadcastConfig.resolve(from: [
            "CFBundleIdentifier": "io.alkem.messenger.dev",
            "AlkemioBroadcastAppGroup": "group.$(APP_BUNDLE_ID)",
            "AlkemioBroadcastExtensionBundleID": "$(APP_BUNDLE_ID).broadcast",
        ])
        XCTAssertEqual(derived.appGroupIdentifier, "group.io.alkem.messenger.dev")
        XCTAssertEqual(derived.extensionBundleIdentifier, "io.alkem.messenger.dev.broadcast")
    }

    #if os(macOS)
    @MainActor
    func testCaptureV004CallsVisualQABundle() throws {
        guard let outPath = ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_V004_CALLS_QA"],
              !outPath.isEmpty
        else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_V004_CALLS_QA=/path/to/dir to capture v0.0.4 Calls Visual QA PNGs.")
        }

        let outDir = URL(fileURLWithPath: outPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-v004-qa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let store = MessengerStore(dataDir: tmpDir.path)
        store.sessionState = .signedIn
        let roomId = "design-sync"
        store.selectedRoomId = roomId
        store.rooms = [
            FfiRoomSummary(
                id: roomId,
                matrixRoomId: "!design-sync:alkem.io",
                kind: .group,
                title: "Design Sync",
                topic: nil,
                avatarMxc: nil,
                avatarMonogram: "DS",
                avatarColorIndex: 2,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: "$m2",
                lastMessagePreview: "Sharing the updated board now",
                lastMessageTsMs: 1_735_000_060_000,
                typingActorIds: [],
                typingNames: [],
                isPinned: false,
                isMuted: false,
                isArchived: false,
                isMarkedUnread: false,
                draftText: nil,
                peerPresence: nil,
                fullyReadEventId: nil,
                fullyReadUpToTsMs: nil,
                peerReadEventId: nil,
                peerReadUpToTsMs: nil,
                directPeerId: nil,
                isVirtualContributor: false,
                canEditInfo: true,
                canInvite: true,
                canKickBan: true,
                canManageRoles: true,
                canResetConversation: true,
                activeCallId: "call-1",
                activeCallParticipants: ["Alice", "Anton"],
                activeCallMemberships: []
            )
        ]
        store.activeCall = ActiveCallSession(
            roomId: roomId,
            roomTitle: "Design Sync",
            callId: "call-1",
            isVideoInitial: true,
            startedAt: Date()
        )
        store.callConnectionState = .connected
        store.isCallMicEnabled = true
        store.isCallCameraEnabled = false
        store.callParticipants = [
            CallParticipantState(
                id: "local",
                name: "Anton Starikov",
                isLocal: true,
                isSpeaking: false,
                isMuted: false,
                hasCamera: false,
                hasScreenShare: true,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: nil,
                avatarMonogram: "AS",
                avatarColorIndex: 1
            ),
            CallParticipantState(
                id: "remote-1",
                name: "Alice Martin",
                isLocal: false,
                isSpeaking: true,
                isMuted: false,
                hasCamera: false,
                hasScreenShare: false,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: nil,
                avatarMonogram: "AM",
                avatarColorIndex: 4
            ),
        ]
        store.callRoomTimelineItems = [
            FfiTimelineItem(
                id: "m1",
                matrixEventId: "$m1",
                roomId: roomId,
                senderId: "@alice:alkem.io",
                senderName: "Alice Martin",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "AM",
                senderAvatarColorIndex: 4,
                timestampMs: 1_735_000_000_000,
                bodyPlain: "Can you share the roadmap window?",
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
                id: "m2",
                matrixEventId: "$m2",
                roomId: roomId,
                senderId: "@anton:alkem.io",
                senderName: "Anton Starikov",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "AS",
                senderAvatarColorIndex: 1,
                timestampMs: 1_735_000_060_000,
                bodyPlain: "Sharing now — let me know if you see the grid tile too!",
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

        func renderPNG<V: View>(_ view: V, size: CGSize, scheme: ColorScheme, filename: String) throws {
            let framed = view
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: framed)
            renderer.scale = 2.0
            guard let nsImage = renderer.nsImage,
                  let tiff = nsImage.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:])
            else {
                XCTFail("Failed to render \(filename)")
                return
            }
            try png.write(to: outDir.appendingPathComponent(filename))
        }

        // 1. Remote/Active Screen Share (ShareFocus + Grid Tile)
        store.showCallStage = true
        store.isCallUndocked = false
        store.isCallChatVisible = false
        store.activeScreenShareSource = ScreenShareSourceDescriptor(id: "disp-1", kind: .display, title: "Design Roadmap")
        store.callLayoutMode = .shareFocus
        try renderPNG(CallStageView(store: store, isUndocked: false, fixedElapsedSeconds: 125), size: CGSize(width: 1080, height: 680), scheme: .dark, filename: "01-screen-share-focus-dark.png")

        store.callLayoutMode = .grid
        try renderPNG(CallStageView(store: store, isUndocked: false, fixedElapsedSeconds: 125), size: CGSize(width: 1080, height: 680), scheme: .dark, filename: "02-screen-share-grid-tile-dark.png")

        // 2. Docked Call + Col 3 In-Call Chat (Light & Dark)
        store.activeScreenShareSource = nil
        store.callLayoutMode = .grid
        store.isCallChatVisible = true
        try renderPNG(MessengerShellView(store: store), size: CGSize(width: 1280, height: 760), scheme: .light, filename: "03-docked-call-col3-chat-light.png")
        try renderPNG(MessengerShellView(store: store), size: CGSize(width: 1280, height: 760), scheme: .dark, filename: "04-docked-call-col3-chat-dark.png")

        // 3. Undocked Call Window + Col 2 In-Call Chat (Light & Dark)
        store.isCallUndocked = true
        store.showCallStage = false
        try renderPNG(UndockedCallWindowView(store: store, fixedElapsedSeconds: 125), size: CGSize(width: 1040, height: 680), scheme: .light, filename: "05-undocked-call-col2-chat-light.png")
        try renderPNG(UndockedCallWindowView(store: store, fixedElapsedSeconds: 125), size: CGSize(width: 1040, height: 680), scheme: .dark, filename: "06-undocked-call-col2-chat-dark.png")
    }
    #endif
}
