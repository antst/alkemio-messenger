import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import AlkemioAppleKit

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
        let camGen1 = coordinator.beginVideoInputSwitch(deviceId: "cam-1")
        let camGen2 = coordinator.beginVideoInputSwitch(deviceId: "cam-2")

        XCTAssertTrue(coordinator.finishAudioOutputSwitch(outGen1))
        XCTAssertNil(coordinator.pendingAudioOutputId)
        XCTAssertFalse(coordinator.finishVideoInputSwitch(camGen1))
        XCTAssertEqual(coordinator.pendingVideoInputId, "cam-2")
        XCTAssertTrue(coordinator.finishVideoInputSwitch(camGen2))
        XCTAssertNil(coordinator.pendingVideoInputId)
    }
}
