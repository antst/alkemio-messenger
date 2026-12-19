import AlkemioFFI
import SwiftUI
import XCTest
@testable import AlkemioAppleKit
#if os(macOS)
import AppKit

/// Permanent gated Visual QA Screenshot Suite for Alkemio Clarity.
///
/// Skipped during normal `swift test` runs. Enable explicitly with:
/// `ALKEMIO_CAPTURE_VISUAL_QA=/tmp/alkemio-slice2-visual-qa swift test --filter VisualQAScreenshotTests`
///
/// Privacy invariant: 100% synthetic fixture data — never reads prod accounts or messages.
@MainActor
final class VisualQAScreenshotTests: XCTestCase {
    private static let envKey = "ALKEMIO_CAPTURE_VISUAL_QA"
    private static let canvasSize = CGSize(width: 1280, height: 820)

    func testCaptureSlice2VisualQAScreenshots() throws {
        guard let outputDirPath = ProcessInfo.processInfo.environment[Self.envKey],
              !outputDirPath.isEmpty
        else {
            throw XCTSkip("Set \(Self.envKey)=/path/to/dir to capture Visual QA PNGs.")
        }

        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-visual-qa-\(UUID().uuidString)",
            secureStore: VisualQAInMemorySecureStore(),
            oauthAuthorizer: VisualQANoopOAuthAuthorizer()
        )

        // 1. Reaction popover anchored on bottom message (Light & Dark)
        try capture(
            reactionPopoverBottomMessageFixture(store: store),
            name: "01-reaction-popover-bottom-msg-light.png",
            appearance: .aqua,
            to: outputDir
        )
        try capture(
            reactionPopoverBottomMessageFixture(store: store),
            name: "01-reaction-popover-bottom-msg-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 2. Non-colliding Floating Hover Toolbar over short message (Light & Dark)
        try capture(
            hoverToolbarShortMessageFixture(store: store),
            name: "02-hover-toolbar-short-msg-light.png",
            appearance: .aqua,
            to: outputDir
        )
        try capture(
            hoverToolbarShortMessageFixture(store: store),
            name: "02-hover-toolbar-short-msg-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 3. Full-window Fit-to-Window Image Lightbox on large 2400x1600 synthetic image (Light & Dark)
        let syntheticLargeImage = makeSyntheticLandscapeImage(width: 2400, height: 1600)
        try capture(
            lightboxImageFixture(store: store, image: syntheticLargeImage),
            name: "03-lightbox-image-fit-light.png",
            appearance: .aqua,
            to: outputDir
        )
        try capture(
            lightboxImageFixture(store: store, image: syntheticLargeImage),
            name: "03-lightbox-image-fit-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 4. Full-window Video Lightbox stage (Dark)
        try capture(
            lightboxVideoFixture(store: store),
            name: "04-lightbox-video-player-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 5. Inline Audio (with 1×/1.5×/2× speed pill) + Inline Video (with lightbox expand button) cards (Light)
        try capture(
            inlineMediaCardsFixture(store: store),
            name: "05-inline-audio-video-cards-light.png",
            appearance: .aqua,
            to: outputDir
        )
    }

    // MARK: - Synthetic Fixtures

    private func reactionPopoverBottomMessageFixture(store: MessengerStore) -> some View {
        let reactions: [FfiReactionGroup] = [
            FfiReactionGroup(key: "👍", count: 4, reactedByMe: true, myReactionEventId: "r1", previewSenders: ["Elena Vance", "Marcus Chen", "Priya Patel"]),
            FfiReactionGroup(key: "❤️", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Lucas Meyer", "Sofia Lind"]),
            FfiReactionGroup(key: "🎉", count: 2, reactedByMe: true, myReactionEventId: "r2", previewSenders: ["Elena Vance", "Noah Brooks"]),
            FfiReactionGroup(key: "🔥", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Hannah Kim"]),
        ]
        let senders: [FfiReactionSender] = [
            FfiReactionSender(emojiKey: "👍", actorId: "actor-me", displayName: "Elena Vance", avatarMxc: nil, avatarMonogram: "EV", avatarColorIndex: 0, eventId: "e1", timestampMs: 1_766_145_610_000),
            FfiReactionSender(emojiKey: "👍", actorId: "actor-2", displayName: "Marcus Chen", avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1, eventId: "e2", timestampMs: 1_766_145_620_000),
            FfiReactionSender(emojiKey: "👍", actorId: "actor-3", displayName: "Priya Patel", avatarMxc: nil, avatarMonogram: "PP", avatarColorIndex: 2, eventId: "e3", timestampMs: 1_766_145_630_000),
            FfiReactionSender(emojiKey: "👍", actorId: "actor-4", displayName: "Lucas Meyer", avatarMxc: nil, avatarMonogram: "LM", avatarColorIndex: 3, eventId: "e4", timestampMs: 1_766_145_640_000),
            FfiReactionSender(emojiKey: "❤️", actorId: "actor-4", displayName: "Lucas Meyer", avatarMxc: nil, avatarMonogram: "LM", avatarColorIndex: 3, eventId: "e5", timestampMs: 1_766_145_650_000),
            FfiReactionSender(emojiKey: "❤️", actorId: "actor-5", displayName: "Sofia Lind", avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4, eventId: "e6", timestampMs: 1_766_145_660_000),
            FfiReactionSender(emojiKey: "🎉", actorId: "actor-me", displayName: "Elena Vance", avatarMxc: nil, avatarMonogram: "EV", avatarColorIndex: 0, eventId: "e7", timestampMs: 1_766_145_670_000),
            FfiReactionSender(emojiKey: "🎉", actorId: "actor-6", displayName: "Noah Brooks", avatarMxc: nil, avatarMonogram: "NB", avatarColorIndex: 5, eventId: "e8", timestampMs: 1_766_145_680_000),
            FfiReactionSender(emojiKey: "🔥", actorId: "actor-7", displayName: "Hannah Kim", avatarMxc: nil, avatarMonogram: "HK", avatarColorIndex: 6, eventId: "e9", timestampMs: 1_766_145_690_000),
        ]
        let bottomMsg = makeSyntheticItem(
            id: "msg-bottom",
            senderName: "Marcus Chen",
            monogram: "MC",
            colorIndex: 1,
            body: "Shipped the Clarity design tokens and updated the media lightbox spec — let me know how it feels!",
            reactions: reactions
        )
        let pillAnchor = CGRect(x: 84, y: 740, width: 52, height: 26)
        let popoverSize = CGSize(
            width: ClarityTokens.Layout.reactionPopoverWidth,
            height: ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: senders.count)
        )
        let popoverOrigin = ClarityAnchoredPlacement.popoverOrigin(
            anchor: pillAnchor,
            contentSize: popoverSize,
            containerSize: Self.canvasSize
        )

        return ZStack(alignment: .topLeading) {
            ClarityTokens.Colors.surfaceCanvas
            VStack(alignment: .leading, spacing: 0) {
                mockHeader(title: "Product Design", subtitle: "7 people")
                Divider()
                Spacer()
                VStack(alignment: .leading, spacing: 14) {
                    mockMessageBlock(name: "Priya Patel", monogram: "PP", colorIndex: 2, time: "14:12", text: "Just reviewed the dark mode contrast tokens — all primary text passes WCAG AA cleanly.")
                    mockMessageBlock(name: "Lucas Meyer", monogram: "LM", colorIndex: 3, time: "14:15", text: "Awesome! Also verified the reaction pill wrapping at narrow widths.")
                    VStack(alignment: .leading, spacing: 6) {
                        mockMessageBlock(name: "Marcus Chen", monogram: "MC", colorIndex: 1, time: "14:18", text: bottomMsg.bodyPlain)
                        ReactionPillsBarView(
                            item: bottomMsg,
                            isRowHovered: true,
                            coordinateSpaceName: "qa",
                            store: store,
                            onToggleReaction: { _ in },
                            onInspectReactions: { _, _ in },
                            onOpenEmojiPicker: { _ in }
                        )
                        .padding(.leading, 44)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 24)
            }

            ReactionPopoverView(
                reactions: reactions,
                senders: senders,
                isLoading: false,
                loadError: nil,
                currentActorId: "actor-me",
                store: store,
                initialFilterEmoji: nil,
                onRetry: {},
                onSelectActor: { _ in }
            )
            .offset(x: popoverOrigin.x, y: popoverOrigin.y)
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func hoverToolbarShortMessageFixture(store: MessengerStore) -> some View {
        let shortItem = makeSyntheticItem(
            id: "msg-short",
            senderName: "Sofia Lind",
            monogram: "SL",
            colorIndex: 4,
            body: "go )",
            reactions: []
        )
        let rowRect = CGRect(x: 28, y: 244, width: Self.canvasSize.width - 56, height: 54)
        let toolbarOrigin = ClarityAnchoredPlacement.hoverToolbarOrigin(
            rowRect: rowRect,
            containerSize: Self.canvasSize
        )

        return ZStack(alignment: .topLeading) {
            ClarityTokens.Colors.surfaceCanvas
            VStack(alignment: .leading, spacing: 0) {
                mockHeader(title: "Sofia Lind", subtitle: "Online")
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    mockMessageBlock(name: "Elena Vance", monogram: "EV", colorIndex: 0, time: "11:54", text: "Can chat in 5 min — does that work for you?")
                    mockMessageBlock(name: "Sofia Lind", monogram: "SL", colorIndex: 4, time: "11:54", text: "go )", highlightedHover: true)
                    mockMessageBlock(name: "Elena Vance", monogram: "EV", colorIndex: 0, time: "11:56", text: "Starting a call now!")
                }
                .padding(.horizontal, 28)
                .padding(.top, 120)
                Spacer()
            }

            FloatingHoverToolbarView(
                item: shortItem,
                isOutgoing: false,
                onQuickReact: { _ in },
                onOpenEmojiPicker: {},
                onReply: {},
                onOpenThread: {},
                onForward: {},
                onCopy: {},
                onInspectReactions: {},
                onEdit: {},
                onDelete: {}
            )
            .offset(x: toolbarOrigin.x, y: toolbarOrigin.y)
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func lightboxImageFixture(store: MessengerStore, image: NSImage) -> some View {
        let item = LightboxMediaItem(
            mxcUri: "mxc://example.org/architecture-diagram",
            filename: "alkemio-clarity-architecture-2400x1600.png",
            mimeType: "image/png",
            isVideo: false,
            messageId: "evt-img-3",
            senderName: "Priya Patel",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "PP",
            senderAvatarColorIndex: 2,
            timestampMs: 1_766_145_600_000
        )
        let gallery = [
            LightboxMediaItem(mxcUri: "mxc://example.org/1", filename: "sketch-1.png", mimeType: "image/png", messageId: "evt-img-1"),
            LightboxMediaItem(mxcUri: "mxc://example.org/2", filename: "sketch-2.png", mimeType: "image/png", messageId: "evt-img-2"),
            item,
            LightboxMediaItem(mxcUri: "mxc://example.org/4", filename: "demo-clip.mp4", mimeType: "video/mp4", isVideo: true, messageId: "evt-vid-4"),
        ]
        return MediaLightboxView(
            media: item,
            store: store,
            galleryOverride: gallery,
            previewImageOverride: Image(nsImage: image),
            previewImageSizeOverride: CGSize(width: 2400, height: 1600),
            onDismiss: {}
        )
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func lightboxVideoFixture(store: MessengerStore) -> some View {
        let item = LightboxMediaItem(
            mxcUri: "mxc://example.org/release-walkthrough",
            filename: "clarity-slice2-walkthrough.mp4",
            mimeType: "video/mp4",
            isVideo: true,
            messageId: "evt-vid-4",
            senderName: "Marcus Chen",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "MC",
            senderAvatarColorIndex: 1,
            timestampMs: 1_766_149_200_000
        )
        let gallery = [
            LightboxMediaItem(mxcUri: "mxc://example.org/1", filename: "sketch-1.png", mimeType: "image/png", messageId: "evt-img-1"),
            item,
        ]
        return MediaLightboxView(
            media: item,
            store: store,
            galleryOverride: gallery,
            onDismiss: {}
        )
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func inlineMediaCardsFixture(store: MessengerStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            mockHeader(title: "Media & Voice Notes", subtitle: "3 people")
            Divider()
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Voice Note & Audio Player (1× / 1.5× / 2× speed toggle)")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    InlineAudioPlayerView(
                        mxcUri: "mxc://example.org/voice-note",
                        filename: "standup-summary.m4a",
                        mimeType: "audio/mp4",
                        isVoiceNote: true,
                        store: store
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Inline Video Card (with Expand-to-Lightbox button)")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    InlineVideoPlayerView(
                        mxcUri: "mxc://example.org/video-clip",
                        filename: "prototype-interaction-demo.mp4",
                        mimeType: "video/mp4",
                        store: store,
                        onOpenLightbox: {}
                    )
                }
            }
            .padding(32)
            Spacer()
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    // MARK: - Helpers

    private func mockHeader(title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            AvatarView(monogram: String(title.prefix(2)).uppercased(), colorIndex: 0, avatarMxc: nil, size: 32, store: nil)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(ClarityTokens.Typography.title.font).foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(subtitle).font(ClarityTokens.Typography.caption.font).foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: ClarityTokens.Layout.headerHeight)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    private func mockMessageBlock(name: String, monogram: String, colorIndex: UInt8, time: String, text: String, highlightedHover: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(monogram: monogram, colorIndex: colorIndex, avatarMxc: nil, size: 32, store: nil)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name).font(ClarityTokens.Typography.rowTitle.font).foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Text(time).font(ClarityTokens.Typography.caption.font).foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                Text(text).font(ClarityTokens.Typography.body.font).foregroundStyle(ClarityTokens.Colors.textPrimary)
            }
            Spacer()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            highlightedHover ? ClarityTokens.Colors.surfaceHover : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private func makeSyntheticItem(
        id: String,
        senderName: String,
        monogram: String,
        colorIndex: UInt8,
        body: String,
        reactions: [FfiReactionGroup]
    ) -> FfiTimelineItem {
        FfiTimelineItem(
            id: id,
            matrixEventId: "$\(id)",
            roomId: "room-qa",
            senderId: "actor-\(id)",
            senderName: senderName,
            senderAvatarMxc: nil,
            senderAvatarMonogram: monogram,
            senderAvatarColorIndex: colorIndex,
            timestampMs: 1_766_145_600_000,
            bodyPlain: body,
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: body)])],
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
            reactions: reactions,
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true
        )
    }

    private func makeSyntheticLandscapeImage(width: Int, height: Int) -> NSImage {
        let size = NSSize(width: width, height: height)
        let image = NSImage(size: size)
        image.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        let gradient = NSGradient(
            starting: NSColor(srgbRed: 0.04, green: 0.28, blue: 0.36, alpha: 1.0),
            ending: NSColor(srgbRed: 0.12, green: 0.54, blue: 0.62, alpha: 1.0)
        )
        gradient?.draw(in: rect, angle: -35)

        // Draw crisp frame border & centered synthetic architecture cards so fit-to-window framing is unmistakable
        NSColor.white.withAlphaComponent(0.25).setStroke()
        let borderPath = NSBezierPath(roundedRect: rect.insetBy(dx: 40, dy: 40), xRadius: 32, yRadius: 32)
        borderPath.lineWidth = 8
        borderPath.stroke()

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 96, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let subtitleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 44, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85),
        ]
        NSAttributedString(string: "Alkemio Clarity", attributes: titleAttrs)
            .draw(at: NSPoint(x: 820, y: 860))
        NSAttributedString(string: "2400 × 1600 Fit-to-Window Test Frame", attributes: subtitleAttrs)
            .draw(at: NSPoint(x: 690, y: 760))
        image.unlockFocus()
        return image
    }

    private func capture<V: View>(
        _ view: V,
        name: String,
        appearance: NSAppearance.Name,
        to directory: URL
    ) throws {
        let wrapped = view
            .tint(ClarityTokens.Colors.accent)
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)

        let hosting = NSHostingView(rootView: wrapped)
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame = NSRect(origin: .zero, size: Self.canvasSize)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.canvasSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        hosting.layoutSubtreeIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            XCTFail("Failed to allocate bitmapImageRep for \(name)")
            return
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            XCTFail("Failed to encode PNG for \(name)")
            return
        }
        try pngData.write(to: directory.appendingPathComponent(name))
    }
}

private final class VisualQAInMemorySecureStore: FfiSecureStore, @unchecked Sendable {
    func get(key: String) throws -> String? { nil }
    func set(key: String, value: String) throws {}
    func delete(key: String) throws {}
    func writerScopeId() -> String? { "visual-qa" }
}

private final class VisualQANoopOAuthAuthorizer: OAuthAuthorizer, @unchecked Sendable {
    @MainActor
    func authorize(
        authorizeURL: URL,
        expectedRedirectURI: URL,
        expectedState: String
    ) async throws -> OAuthCallbackPayload {
        throw NSError(domain: "VisualQA", code: 1)
    }
}
#endif
