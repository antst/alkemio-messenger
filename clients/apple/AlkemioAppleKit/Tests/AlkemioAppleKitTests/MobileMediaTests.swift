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

    func testAVPlayableFileResolverCreatesMovSymlinkForExtensionlessCache() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-av-mov-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cachedFile = tmpDir.appendingPathComponent("abcdef0123456789")
        try Data("mov".utf8).write(to: cachedFile)

        let playable = AVPlayableFileResolver.playableURL(
            for: cachedFile,
            filename: "tree.MOV",
            mimeType: "video/quicktime"
        )
        XCTAssertEqual(playable.pathExtension.lowercased(), "mov")
        XCTAssertTrue(FileManager.default.fileExists(atPath: playable.path))
    }
}
