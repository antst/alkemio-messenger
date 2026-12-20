import AVFoundation
import AlkemioFFI
import XCTest
@testable import AlkemioAppleKit

@MainActor
final class ClaritySlice2Tests: XCTestCase {
    func testReactionPopoverHeightClampsBetweenMin3AndMax8Rows() {
        let minExpected = ClarityTokens.Layout.reactionPopoverTabHeight + 1 + 12 + 3 * ClarityTokens.Layout.reactionPopoverRowHeight
        let midExpected = ClarityTokens.Layout.reactionPopoverTabHeight + 1 + 12 + 6 * ClarityTokens.Layout.reactionPopoverRowHeight
        let maxExpected = ClarityTokens.Layout.reactionPopoverTabHeight + 1 + 12 + 8 * ClarityTokens.Layout.reactionPopoverRowHeight

        XCTAssertEqual(ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 0), minExpected)
        XCTAssertEqual(ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 1), minExpected)
        XCTAssertEqual(ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 3), minExpected)
        XCTAssertEqual(ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 6), midExpected)
        XCTAssertEqual(ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 8), maxExpected)
        XCTAssertEqual(ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 25), maxExpected)
    }

    func testPopoverOriginAnchorsAboveBottomMessagePillWithoutClipping() {
        let container = CGSize(width: 900, height: 700)
        let popoverSize = CGSize(
            width: ClarityTokens.Layout.reactionPopoverWidth,
            height: ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 6)
        )
        // Pill near bottom-left of timeline (the old broken case that squeezed to 1.2 rows)
        let bottomPill = CGRect(x: 64, y: 650, width: 48, height: 26)
        let origin = ClarityAnchoredPlacement.popoverOrigin(
            anchor: bottomPill,
            contentSize: popoverSize,
            containerSize: container,
            margin: 8,
            gap: 6
        )

        // Must open ABOVE the pill, fully inside viewport with >= 8pt margin
        XCTAssertLessThanOrEqual(origin.y + popoverSize.height, bottomPill.minY - 6 + 0.5)
        XCTAssertGreaterThanOrEqual(origin.y, 8)
        XCTAssertGreaterThanOrEqual(origin.x, 8)
        XCTAssertLessThanOrEqual(origin.x + popoverSize.width, container.width - 8)
    }

    func testPopoverOriginFlipsBelowWhenNearTopAndClampsRightEdge() {
        let container = CGSize(width: 900, height: 700)
        let popoverSize = CGSize(width: 300, height: 260)
        let topRightPill = CGRect(x: 820, y: 30, width: 52, height: 26)

        let origin = ClarityAnchoredPlacement.popoverOrigin(
            anchor: topRightPill,
            contentSize: popoverSize,
            containerSize: container,
            margin: 8,
            gap: 6
        )

        // Not enough room above -> flips below the pill
        XCTAssertEqual(origin.y, topRightPill.maxY + 6, accuracy: 0.5)
        // Clamped >= 8pt from right edge
        XCTAssertEqual(origin.x, container.width - popoverSize.width - 8, accuracy: 0.5)
    }

    func testHoverToolbarOriginFloatsAboveTopRightWithoutOverlappingShortMessage() {
        let container = CGSize(width: 900, height: 700)
        let toolbarSize = CGSize(
            width: ClarityTokens.Layout.hoverToolbarWidth,
            height: ClarityTokens.Layout.hoverToolbarHeight
        )
        let midRow = CGRect(x: 16, y: 240, width: 868, height: 48)
        let origin = ClarityAnchoredPlacement.hoverToolbarOrigin(
            rowRect: midRow,
            toolbarSize: toolbarSize,
            containerSize: container
        )

        // Positioned strictly INSIDE the row (never protruding into the row above)
        XCTAssertGreaterThanOrEqual(origin.y, midRow.minY)
        XCTAssertLessThanOrEqual(origin.y + toolbarSize.height, midRow.maxY)
        XCTAssertGreaterThanOrEqual(origin.x, 8)
        XCTAssertLessThanOrEqual(origin.x + toolbarSize.width, container.width - 8)

        // Wide desktop window (1600 pt): toolbar stays ergonomically near the reading column
        // (<= rowRect.minX + 760) instead of stranded at the far-right edge
        let wideContainer = CGSize(width: 1600, height: 900)
        let wideRow = CGRect(x: 20, y: 260, width: 1560, height: 48)
        let wideOrigin = ClarityAnchoredPlacement.hoverToolbarOrigin(
            rowRect: wideRow,
            toolbarSize: toolbarSize,
            containerSize: wideContainer
        )
        XCTAssertLessThanOrEqual(
            wideOrigin.x + toolbarSize.width,
            wideRow.minX + ClarityAnchoredPlacement.hoverToolbarErgonomicMaxTrailingOffset + 0.5
        )
        XCTAssertGreaterThanOrEqual(wideOrigin.y, wideRow.minY)

        // Near the very top of the viewport -> stays clamped inside viewport margin
        let topRow = CGRect(x: 16, y: 10, width: 868, height: 44)
        let topOrigin = ClarityAnchoredPlacement.hoverToolbarOrigin(
            rowRect: topRow,
            toolbarSize: toolbarSize,
            containerSize: container
        )
        XCTAssertGreaterThanOrEqual(topOrigin.y, 8)
        XCTAssertLessThanOrEqual(topOrigin.y + toolbarSize.height, container.height - 8)
    }

    func testReactionTooltipFormatting() {
        XCTAssertEqual(
            ClarityAnchoredPlacement.reactionTooltipText(previewSenders: [], totalCount: 1),
            "1 reaction"
        )
        XCTAssertEqual(
            ClarityAnchoredPlacement.reactionTooltipText(previewSenders: [], totalCount: 4),
            "4 reactions"
        )
        XCTAssertEqual(
            ClarityAnchoredPlacement.reactionTooltipText(previewSenders: ["Alice"], totalCount: 1),
            "Alice"
        )
        XCTAssertEqual(
            ClarityAnchoredPlacement.reactionTooltipText(previewSenders: ["Alice", "Bob"], totalCount: 2),
            "Alice and Bob"
        )
        XCTAssertEqual(
            ClarityAnchoredPlacement.reactionTooltipText(previewSenders: ["Alice", "Bob", "Carol"], totalCount: 3),
            "Alice, Bob and Carol"
        )
        XCTAssertEqual(
            ClarityAnchoredPlacement.reactionTooltipText(previewSenders: ["Alice", "Bob", "Carol"], totalCount: 6),
            "Alice, Bob and 4 others"
        )
    }

    func testFitToWindowScaleFitsLargeImagesAndNeverUpscalesSmallImages() {
        let viewport = CGSize(width: 1200, height: 800)

        // Large 2400x1600 landscape image -> fits cleanly inside viewport with padding
        let largeScale = ClarityAnchoredPlacement.fitToWindowScale(
            imageSize: CGSize(width: 2400, height: 1600),
            viewportSize: viewport,
            padding: 48
        )
        XCTAssertLessThan(largeScale, 1.0)
        XCTAssertLessThanOrEqual(2400 * largeScale, viewport.width - 96 + 0.5)
        XCTAssertLessThanOrEqual(1600 * largeScale, viewport.height - 96 + 0.5)

        // Small 200x150 image -> NEVER upscaled past 1.0 (100%)
        let smallScale = ClarityAnchoredPlacement.fitToWindowScale(
            imageSize: CGSize(width: 200, height: 150),
            viewportSize: viewport,
            padding: 48
        )
        XCTAssertEqual(smallScale, 1.0, accuracy: 0.0001)
    }

    func testMediaPlaybackCoordinatorPausesPreviousPlayer() {
        let coordinator = MediaPlaybackCoordinator.shared
        let idA = UUID()
        let idB = UUID()
        var pausedA = false
        var pausedB = false

        coordinator.activate(id: idA) { pausedA = true }
        XCTAssertFalse(pausedA)

        coordinator.activate(id: idB) { pausedB = true }
        XCTAssertTrue(pausedA, "Activating player B must pause player A")
        XCTAssertFalse(pausedB)

        coordinator.deactivate(id: idB)
    }

    func testReactionsSignatureReflectsRemoteChanges() {
        let initial = [
            FfiReactionGroup(key: "👍", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Alice", "Bob"])
        ]
        let added = [
            FfiReactionGroup(key: "👍", count: 3, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Alice", "Bob", "Carol"])
        ]
        let swappedSender = [
            FfiReactionGroup(key: "👍", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Alice", "Dave"])
        ]
        XCTAssertNotEqual(
            MessengerStore.reactionsSignature(for: initial),
            MessengerStore.reactionsSignature(for: added)
        )
        XCTAssertNotEqual(
            MessengerStore.reactionsSignature(for: initial),
            MessengerStore.reactionsSignature(for: swappedSender)
        )
    }

    func testPopoverOriginRecalculatesWithinViewportWhenGrowingFromSingleTabToAllTab() {
        let container = CGSize(width: 900, height: 700)
        let bottomPill = CGRect(x: 64, y: 650, width: 48, height: 26)

        let smallSize = CGSize(
            width: ClarityTokens.Layout.reactionPopoverWidth,
            height: ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 1)
        )
        let expandedSize = CGSize(
            width: ClarityTokens.Layout.reactionPopoverWidth,
            height: ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: 9)
        )

        let smallOrigin = ClarityAnchoredPlacement.popoverOrigin(
            anchor: bottomPill,
            contentSize: smallSize,
            containerSize: container
        )
        let expandedOrigin = ClarityAnchoredPlacement.popoverOrigin(
            anchor: bottomPill,
            contentSize: expandedSize,
            containerSize: container
        )

        XCTAssertGreaterThan(expandedSize.height, smallSize.height)
        XCTAssertLessThan(expandedOrigin.y, smallOrigin.y)
        XCTAssertGreaterThanOrEqual(expandedOrigin.y, 8)
        XCTAssertLessThanOrEqual(expandedOrigin.y + expandedSize.height, bottomPill.minY - 6 + 0.5)
    }

    func testLightboxVideoPlayerLoadsAndReachesReadyToPlay() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-ready-to-play-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let width = 1280
        let height = 720
        let writer = try AVAssetWriter(outputURL: tempURL, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
            ]
        )
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            [
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ] as CFDictionary,
            &pixelBuffer
        )
        let buffer = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) {
            ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.44, blue: 0.52, alpha: 1.0))
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        for frame in 0..<15 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
        }
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting { continuation.resume() }
        }

        // 1. Verify MediaLightboxView.extractVideoPosterAndSize decodes a non-black 1280x720 CGImage
        let extracted = await MediaLightboxView.extractVideoPosterAndSize(from: tempURL)
        XCTAssertEqual(extracted.naturalSize, CGSize(width: 1280, height: 720))
        let cgImage = try XCTUnwrap(extracted.image)
        XCTAssertEqual(cgImage.width, 1280)
        XCTAssertEqual(cgImage.height, 720)
        // Sample RGB channels (ignoring alpha byte) to verify non-black decoded frame
        let dataProvider = try XCTUnwrap(cgImage.dataProvider)
        let pixelData = try XCTUnwrap(dataProvider.data as Data?)
        let bytesPerPixel = max(3, cgImage.bitsPerPixel / 8)
        var foundNonBlackRGB = false
        var idx = 0
        while idx + 2 < pixelData.count {
            if pixelData[idx] > 20 || pixelData[idx + 1] > 20 || pixelData[idx + 2] > 20 {
                foundNonBlackRGB = true
                break
            }
            idx += bytesPerPixel
        }
        XCTAssertTrue(foundNonBlackRGB, "Decoded video poster frame must have non-black RGB pixels")

        // 2. Attach to AVPlayerItem / AVPlayer and await status == .readyToPlay
        let item = AVPlayerItem(url: tempURL)
        let player = AVPlayer(playerItem: item)
        defer { player.replaceCurrentItem(with: nil) }

        let deadline = Date().addingTimeInterval(5.0)
        while item.status == .unknown && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(item.status, .readyToPlay)
        XCTAssertEqual(item.presentationSize, CGSize(width: 1280, height: 720))
        XCTAssertGreaterThan(item.duration.seconds, 0.0)
    }
}
