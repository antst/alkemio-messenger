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

        final class StaticQACallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
        }

        let store = MessengerStore(dataDir: tmpDir.path, callTransport: StaticQACallTransport())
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

        final class StaticQACallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
        }

        let store = MessengerStore(dataDir: tmpDir.path, callTransport: StaticQACallTransport())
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

        final class StaticQACallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
        }

        let store = MessengerStore(dataDir: tmpDir.path, callTransport: StaticQACallTransport())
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

        final class StaticQACallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
        }

        let store = MessengerStore(dataDir: tmpDir.path, callTransport: StaticQACallTransport())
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

    func testPlaybackAudioSessionRefCounterDeactivatesOnlyWhenLastPlayerStops() {
        let counter = PlaybackAudioSessionRefCounter()
        let ambient = "AVAudioSessionCategoryAmbient"

        // 1. Voice-note pause & resume stays balanced (never leaks count >= 1)
        var voiceNote = AudioSessionPlaybackLease()
        XCTAssertTrue(voiceNote.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertTrue(voiceNote.holdsRetain)
        // Re-acquiring while already held is a no-op
        XCTAssertFalse(voiceNote.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        // Pause releases cleanly -> count drops to 0
        XCTAssertTrue(voiceNote.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertFalse(voiceNote.holdsRetain)
        // Resume re-acquires cleanly, teardown releases cleanly
        XCTAssertTrue(voiceNote.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertTrue(voiceNote.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))

        // 2. Video-B pause -> Voice-Note-A play -> Video-B scroll-away teardown NEVER cuts off Voice-Note-A
        var videoB = AudioSessionPlaybackLease()
        var voiceNoteA = AudioSessionPlaybackLease()
        XCTAssertTrue(videoB.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertTrue(videoB.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter)) // Video B paused
        XCTAssertTrue(voiceNoteA.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter)) // Voice note A playing
        // Video B scrolls away & tears down -> already released, MUST be a no-op (returns false)!
        XCTAssertFalse(videoB.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        // Voice note A stops -> drops from 1 to 0 -> NOW deactivates!
        XCTAssertTrue(voiceNoteA.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertTrue(counter.shouldDeactivateNow())

        // 3. A -> B handoff race: A releases (queues bg deactivate), B acquires before bg block runs
        //    -> `shouldDeactivateNow()` MUST return false so bg block skips deactivating B's session!
        var playerA = AudioSessionPlaybackLease()
        var playerB = AudioSessionPlaybackLease()
        XCTAssertTrue(playerA.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertTrue(playerA.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        // Before player A's queued deactivation executes on the serial queue, player B acquires:
        XCTAssertTrue(playerB.acquire(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertFalse(counter.shouldDeactivateNow())
        XCTAssertEqual(counter.currentActiveCount, 1)
        // Only once player B releases does `shouldDeactivateNow()` become true:
        XCTAssertTrue(playerB.release(isCallActive: false, currentCategoryRawValue: ambient, counter: counter))
        XCTAssertTrue(counter.shouldDeactivateNow())
    }

    @MainActor
    func testCallAuxiliaryStateResetsOnCallEndSignOutAndUnreadCountsWhenMinimized() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-aux-reset-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        final class StaticQACallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
        }

        let store = MessengerStore(dataDir: tmpDir.path, callTransport: StaticQACallTransport())
        var closeCount = 0
        store.onCloseCallWindow = { closeCount += 1 }

        store.activeCall = ActiveCallSession(
            roomId: "!call-a:alkem.io",
            roomTitle: "Design Sync",
            callId: "call-a",
            isVideoInitial: true
        )
        store.showCallStage = true
        store.isCallChatVisible = true
        XCTAssertTrue(store.isCallChatActuallyOnScreen)

        // Minimizing the docked stage means chat is NOT on screen even though isCallChatVisible == true
        store.showCallStage = false
        XCTAssertFalse(store.isCallChatActuallyOnScreen)

        // Undocking brings the call window (and its chat pane) back on screen
        store.undockCallWindow()
        XCTAssertTrue(store.isCallChatActuallyOnScreen)

        // Draft and unread state clear on leaveActiveCall + pop-out window closes
        store.callRoomDraftText = "Draft from call A"
        store.callRoomUnreadCount = 5
        await store.leaveActiveCall()
        XCTAssertNil(store.activeCall)
        XCTAssertFalse(store.isCallUndocked)
        XCTAssertFalse(store.isCallChatVisible)
        XCTAssertTrue(store.callRoomDraftText.isEmpty)
        XCTAssertEqual(store.callRoomUnreadCount, 0)
        XCTAssertEqual(closeCount, 1)

        // Local alias `__local__` -> real local participant ID does NOT count as presenter change
        store.callLayoutMode = .speaker
        store.activeScreenShareSource = ScreenShareSourceDescriptor(id: "disp-1", kind: .display, title: "Screen")
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.activeScreenSharePresenterId, "__local__")
        XCTAssertEqual(store.callLayoutMode, .shareFocus)

        // User switches manually to Grid, then local participant arrives with real ID -> stays Grid!
        store.callLayoutMode = .grid
        store.callParticipants = [
            CallParticipantState(
                id: "local-real-id",
                name: "Alex Mercer",
                isLocal: true,
                isSpeaking: false,
                isMuted: false,
                hasCamera: false,
                hasScreenShare: true,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: nil,
                avatarMonogram: "AM",
                avatarColorIndex: 1
            )
        ]
        store.reconcileScreenShareLayout()
        XCTAssertEqual(store.activeScreenSharePresenterId, "local-real-id")
        XCTAssertEqual(store.callLayoutMode, .grid)

        // Sign-out clears any lingering call auxiliary state cleanly
        store.activeCall = ActiveCallSession(
            roomId: "!call-b:alkem.io",
            roomTitle: "Engineering",
            callId: "call-b",
            isVideoInitial: false
        )
        store.isCallUndocked = true
        store.callRoomDraftText = "Pending draft"
        await store.signOut()
        XCTAssertNil(store.activeCall)
        XCTAssertFalse(store.isCallUndocked)
        XCTAssertTrue(store.callRoomDraftText.isEmpty)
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

        final class StaticQACallTransport: CallTransport {
            var onSnapshotChanged: ((CallTransportSnapshot) -> Void)?
            func connect(url: String, token: String, enableMic: Bool, enableVideo: Bool) async throws {}
            func disconnect() async {}
            func setMicrophone(enabled: Bool) async throws {}
            func setCamera(enabled: Bool) async throws {}
            func startScreenShare(source: ScreenShareSourceDescriptor?, options: ScreenShareOptions) async throws {}
            func stopScreenShare() async throws {}
            func selectAudioInput(deviceId: String) async {}
            func selectAudioOutput(deviceId: String) async {}
        }

        let store = MessengerStore(dataDir: tmpDir.path, callTransport: StaticQACallTransport())
        store.sessionState = .signedIn
        let callRoomId = "design-sync"
        store.selectedRoomId = callRoomId
        store.rooms = [
            FfiRoomSummary(
                id: callRoomId,
                matrixRoomId: "!design-sync:alkem.io",
                kind: .group,
                title: "Design Sync",
                topic: "Weekly product & design review",
                avatarMxc: nil,
                avatarMonogram: "DS",
                avatarColorIndex: 2,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: "$m3",
                lastMessagePreview: "Sharing the Q1 roadmap board now",
                lastMessageTsMs: 1_735_000_120_000,
                typingActorIds: [],
                typingNames: [],
                isPinned: true,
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
                activeCallParticipants: ["Maya Lin", "Alex Mercer", "Liam Brooks"],
                activeCallMemberships: []
            ),
            FfiRoomSummary(
                id: "dm-maya",
                matrixRoomId: "!dm-maya:alkem.io",
                kind: .direct,
                title: "Maya Lin",
                topic: nil,
                avatarMxc: nil,
                avatarMonogram: "ML",
                avatarColorIndex: 4,
                unreadCount: 2,
                highlightCount: 0,
                lastMessageId: "$dm1",
                lastMessagePreview: "Uploaded the revised mobile mockups",
                lastMessageTsMs: 1_735_000_050_000,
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
                directPeerId: "@maya:alkem.io",
                isVirtualContributor: false,
                canEditInfo: false,
                canInvite: false,
                canKickBan: false,
                canManageRoles: false,
                canResetConversation: false,
                activeCallId: nil,
                activeCallParticipants: [],
                activeCallMemberships: []
            ),
            FfiRoomSummary(
                id: "eng-core",
                matrixRoomId: "!eng-core:alkem.io",
                kind: .group,
                title: "Core Platform",
                topic: nil,
                avatarMxc: nil,
                avatarMonogram: "CP",
                avatarColorIndex: 5,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: "$ec1",
                lastMessagePreview: "All 5 CI jobs green on v0.0.4",
                lastMessageTsMs: 1_734_999_500_000,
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
                activeCallId: nil,
                activeCallParticipants: [],
                activeCallMemberships: []
            ),
        ]
        store.activeCallRoomIds = [callRoomId]
        store.activeCall = ActiveCallSession(
            roomId: callRoomId,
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
                name: "Alex Mercer",
                isLocal: true,
                isSpeaking: false,
                isMuted: false,
                hasCamera: false,
                hasScreenShare: false,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: nil,
                avatarMonogram: "AM",
                avatarColorIndex: 1
            ),
            CallParticipantState(
                id: "remote-maya",
                name: "Maya Lin",
                isLocal: false,
                isSpeaking: true,
                isMuted: false,
                hasCamera: false,
                hasScreenShare: true,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: nil,
                avatarMonogram: "ML",
                avatarColorIndex: 4
            ),
            CallParticipantState(
                id: "remote-liam",
                name: "Liam Brooks",
                isLocal: false,
                isSpeaking: false,
                isMuted: true,
                hasCamera: false,
                hasScreenShare: false,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: nil,
                avatarMonogram: "LB",
                avatarColorIndex: 3
            ),
        ]
        store.callRoomTimelineItems = [
            FfiTimelineItem(
                id: "m1",
                matrixEventId: "$m1",
                roomId: callRoomId,
                senderId: "@maya:alkem.io",
                senderName: "Maya Lin",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "ML",
                senderAvatarColorIndex: 4,
                timestampMs: 1_735_000_000_000,
                bodyPlain: "Sharing the Q1 roadmap board — can everyone read the milestones?",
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
                roomId: callRoomId,
                senderId: "@liam:alkem.io",
                senderName: "Liam Brooks",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "LB",
                senderAvatarColorIndex: 3,
                timestampMs: 1_735_000_045_000,
                bodyPlain: "Crystal clear! Switching to Grid keeps your screen tile visible too.",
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
                id: "m3",
                matrixEventId: "$m3",
                roomId: callRoomId,
                senderId: "@alex:alkem.io",
                senderName: "Alex Mercer",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "AM",
                senderAvatarColorIndex: 1,
                timestampMs: 1_735_000_120_000,
                bodyPlain: "Looks great — let's undock the call window while we review the memo.",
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

        // Render via real NSWindow + NSHostingView (never ImageRenderer) so native Menu/TextField/Divider
        // controls render crisply with zero yellow/red prohibited placeholders.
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

        // Synthetic remote screen-share slide preview ("Maya Lin's screen")
        let syntheticShareNSImage = NSImage(size: NSSize(width: 1280, height: 720), flipped: false) { rect in
            NSColor(calibratedRed: 0.09, green: 0.11, blue: 0.15, alpha: 1.0).setFill()
            rect.fill()
            NSColor(calibratedRed: 0.14, green: 0.17, blue: 0.22, alpha: 1.0).setFill()
            NSBezierPath(roundedRect: NSRect(x: 48, y: 48, width: 1184, height: 624), xRadius: 16, yRadius: 16).fill()
            NSColor(calibratedRed: 0.05, green: 0.65, blue: 0.72, alpha: 0.9).setFill()
            NSBezierPath(roundedRect: NSRect(x: 96, y: 540, width: 320, height: 72), xRadius: 12, yRadius: 12).fill()
            NSColor(calibratedRed: 0.24, green: 0.52, blue: 0.96, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: 460, y: 540, width: 320, height: 72), xRadius: 12, yRadius: 12).fill()
            NSColor(calibratedRed: 0.20, green: 0.75, blue: 0.55, alpha: 0.85).setFill()
            NSBezierPath(roundedRect: NSRect(x: 824, y: 540, width: 320, height: 72), xRadius: 12, yRadius: 12).fill()
            NSColor(calibratedRed: 0.22, green: 0.26, blue: 0.34, alpha: 1.0).setFill()
            NSBezierPath(roundedRect: NSRect(x: 96, y: 120, width: 1048, height: 370), xRadius: 12, yRadius: 12).fill()
            return true
        }
        let remoteSharePreview = Image(nsImage: syntheticShareNSImage)

        // 1. Remote Screen Share — ShareFocus (Maya Lin's screen)
        store.showCallStage = true
        store.isCallUndocked = false
        store.isCallChatVisible = false
        store.callLayoutMode = .shareFocus
        try captureWindowPNG(
            CallStageView(
                store: store,
                isUndocked: false,
                fixedElapsedSeconds: 125,
                previewRemoteScreenShareImage: remoteSharePreview
            ),
            size: CGSize(width: 1080, height: 680),
            appearance: .darkAqua,
            filename: "01-screen-share-focus-dark.png"
        )

        // 2. Remote Screen Share — Grid Mode with dedicated "Maya Lin's screen" tile
        store.callLayoutMode = .grid
        try captureWindowPNG(
            CallStageView(
                store: store,
                isUndocked: false,
                fixedElapsedSeconds: 125,
                previewRemoteScreenShareImage: remoteSharePreview
            ),
            size: CGSize(width: 1080, height: 680),
            appearance: .darkAqua,
            filename: "02-screen-share-grid-tile-dark.png"
        )

        // 3 & 4. Docked Call + Populated Col 1 Rooms + Col 3 In-Call Chat (Light & Dark, 02:05)
        store.callParticipants = store.callParticipants.map {
            CallParticipantState(
                id: $0.id,
                name: $0.name,
                isLocal: $0.isLocal,
                isSpeaking: $0.isSpeaking,
                isMuted: $0.isMuted,
                hasCamera: $0.hasCamera,
                hasScreenShare: false,
                cameraVideoTrack: nil,
                screenShareVideoTrack: nil,
                avatarMxc: $0.avatarMxc,
                avatarMonogram: $0.avatarMonogram,
                avatarColorIndex: $0.avatarColorIndex
            )
        }
        store.callLayoutMode = .grid
        store.isCallChatVisible = true
        try captureWindowPNG(
            MessengerShellView(store: store, fixedCallElapsedSeconds: 125),
            size: CGSize(width: 1280, height: 760),
            appearance: .aqua,
            filename: "03-docked-call-col3-chat-light.png"
        )
        try captureWindowPNG(
            MessengerShellView(store: store, fixedCallElapsedSeconds: 125),
            size: CGSize(width: 1280, height: 760),
            appearance: .darkAqua,
            filename: "04-docked-call-col3-chat-dark.png"
        )

        // 5 & 6. Undocked Call Window + Col 2 In-Call Chat (Light & Dark, 02:05)
        store.isCallUndocked = true
        store.showCallStage = false
        try captureWindowPNG(
            UndockedCallWindowView(store: store, fixedElapsedSeconds: 125),
            size: CGSize(width: 1040, height: 680),
            appearance: .aqua,
            filename: "05-undocked-call-col2-chat-light.png"
        )
        try captureWindowPNG(
            UndockedCallWindowView(store: store, fixedElapsedSeconds: 125),
            size: CGSize(width: 1040, height: 680),
            appearance: .darkAqua,
            filename: "06-undocked-call-col2-chat-dark.png"
        )
    }
    #endif
}
