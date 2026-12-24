import AVFoundation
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

    func testCaptureSlice2VisualQAScreenshots() async throws {
        guard let outputDirPath = ProcessInfo.processInfo.environment[Self.envKey],
              !outputDirPath.isEmpty
        else {
            throw XCTSkip("Set \(Self.envKey)=/path/to/dir to capture Visual QA PNGs.")
        }

        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let tempAssetsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-visual-qa-assets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempAssetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempAssetsDir) }

        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-visual-qa-\(UUID().uuidString)",
            secureStore: VisualQAInMemorySecureStore(),
            oauthAuthorizer: VisualQANoopOAuthAuthorizer()
        )

        // 1. Reaction popover anchored directly to the real measured bottom-message pill (Light & Dark)
        try capture(
            MeasuredReactionPopoverFixture(store: store, canvasSize: Self.canvasSize),
            name: "01-reaction-popover-bottom-msg-light.png",
            appearance: .aqua,
            to: outputDir
        )
        try capture(
            MeasuredReactionPopoverFixture(store: store, canvasSize: Self.canvasSize),
            name: "01-reaction-popover-bottom-msg-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 2. Non-colliding Floating Hover Toolbar centered on real measured short-message row (Light & Dark)
        try capture(
            MeasuredHoverToolbarFixture(store: store, canvasSize: Self.canvasSize),
            name: "02-hover-toolbar-short-msg-light.png",
            appearance: .aqua,
            to: outputDir
        )
        try capture(
            MeasuredHoverToolbarFixture(store: store, canvasSize: Self.canvasSize),
            name: "02-hover-toolbar-short-msg-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 3. Full-window Fit-to-Window Image Lightbox with real local file URL (Copy/Save/Share active!)
        let syntheticLargeImage = makeSyntheticLandscapeImage(width: 2400, height: 1600)
        let imageFileURL = tempAssetsDir.appendingPathComponent("alkemio-clarity-architecture-2400x1600.png")
        if let tiff = syntheticLargeImage.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:])
        {
            try png.write(to: imageFileURL)
        }
        try capture(
            lightboxImageFixture(store: store, image: syntheticLargeImage, localURL: imageFileURL),
            name: "03-lightbox-image-fit-light.png",
            appearance: .aqua,
            to: outputDir
        )
        try capture(
            lightboxImageFixture(store: store, image: syntheticLargeImage, localURL: imageFileURL),
            name: "03-lightbox-image-fit-dark.png",
            appearance: .darkAqua,
            to: outputDir
        )

        // 4. Full-window Video Lightbox with a real generated 1s 1280x720 MP4 + decoded poster frame
        let videoFileURL = tempAssetsDir.appendingPathComponent("clarity-slice2-walkthrough.mp4")
        try await generateSyntheticMP4(to: videoFileURL, width: 1280, height: 720)
        let extractedVideo = await MediaLightboxView.extractVideoPosterAndSize(from: videoFileURL)
        let videoPoster: Image? = extractedVideo.image.map { cg in
            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
        }
        try capture(
            lightboxVideoFixture(
                store: store,
                localURL: videoFileURL,
                poster: videoPoster,
                naturalSize: extractedVideo.naturalSize ?? CGSize(width: 1280, height: 720)
            ),
            name: "04-lightbox-video-player-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.15
        )

        // 5. Inline Audio (sleek Clarity progress bar + 1× speed pill) + Inline Video cards (Light)
        try capture(
            inlineMediaCardsFixture(store: store),
            name: "05-inline-audio-video-cards-light.png",
            appearance: .aqua,
            to: outputDir
        )

        // 6. Multi-line reaction pill wrapping (14 pills cleanly wrapped via ClarityFlowLayout)
        try capture(
            multiLineReactionWrappingFixture(store: store),
            name: "06-reaction-pills-wrapping-light.png",
            appearance: .aqua,
            to: outputDir
        )

        // 7. REAL Product 3-Column MessengerShellView (Light & Dark) — Rail + FolderStrip + 60pt Rows + REAL TimelineView + REAL ComposerBar
        let shellStore = makeFullShellSyntheticStore(cachedVideoURL: videoFileURL)
        try capture(
            MessengerShellView(store: shellStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "07-clarity-shell-full-light.png",
            appearance: .aqua,
            to: outputDir,
            settleSeconds: 0.25
        )
        try capture(
            MessengerShellView(store: shellStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "07-clarity-shell-full-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.25
        )

        // 8. Elevated in-window ⌘K Quick Switcher over real MessengerShellView scrim (Light & Dark)
        shellStore.showQuickSwitcher = true
        try capture(
            MessengerShellView(store: shellStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "08-folder-editor-and-quick-switcher-light.png",
            appearance: .aqua,
            to: outputDir,
            settleSeconds: 0.15
        )
        try capture(
            MessengerShellView(store: shellStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "08-folder-editor-and-quick-switcher-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.15
        )
        shellStore.showQuickSwitcher = false

        // 9. Custom Folder Editor Sheet (440 pt)
        try capture(
            folderEditorSheetFixture(store: shellStore),
            name: "09-folder-editor-sheet-light.png",
            appearance: .aqua,
            to: outputDir
        )

        // 10. Custom Folder ("🚀 Launch") Selected & Auto-Scrolled into FolderStripView (Light & Dark)
        let launchStore = makeFullShellSyntheticStore(cachedVideoURL: videoFileURL)
        launchStore.selectedFolderId = "f-launch"
        launchStore.rooms = launchStore.allNonArchivedRooms.filter { $0.folderIds.contains("f-launch") }
        try capture(
            MessengerShellView(store: launchStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "10-custom-folder-selected-light.png",
            appearance: .aqua,
            to: outputDir,
            settleSeconds: 0.25
        )
        try capture(
            MessengerShellView(store: launchStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "10-custom-folder-selected-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.25
        )

        // 11. Wide-window (1800×900) fluid full-width scalability check (Light & Dark)
        let wideSize = CGSize(width: 1800, height: 900)
        try capture(
            MessengerShellView(store: shellStore)
                .frame(width: wideSize.width, height: wideSize.height),
            name: "11-clarity-shell-wide-1800-light.png",
            appearance: .aqua,
            to: outputDir,
            size: wideSize,
            settleSeconds: 0.25
        )
        try capture(
            MessengerShellView(store: shellStore)
                .frame(width: wideSize.width, height: wideSize.height),
            name: "11-clarity-shell-wide-1800-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            size: wideSize,
            settleSeconds: 0.25
        )

        // 12a. Direct 1-on-1 Contact Info Inspector (Light) — inline Alkemio profile, 4-button quick action bar, Folders, Shared Media, ZERO Members section
        let contactStore = makeFullShellSyntheticStore(cachedVideoURL: videoFileURL)
        if let sofiaRoom = contactStore.allNonArchivedRooms.first(where: { $0.kind == .direct }) {
            let sofiaProfile = FfiActorProfile(
                id: sofiaRoom.directPeerId ?? "actor-sofia",
                isSelf: false,
                actorType: "USER",
                kind: .user,
                handle: "sofialind",
                displayName: "Sofia Lind",
                tagline: "Staff Product Designer · Design Systems & Native UX",
                description: "Crafting calm, high-craft collaboration tools across macOS, iOS, and Linux. Always happy to pair on typography and motion.",
                avatarFileId: nil,
                avatarMxcUri: nil,
                avatarMonogram: "SL",
                avatarColorIndex: 4,
                locationCity: "Stockholm",
                locationCountry: "Sweden",
                locationDisplay: "Stockholm, Sweden",
                firstName: "Sofia",
                lastName: "Lind",
                email: nil,
                phone: nil,
                skills: ["Design Systems", "SwiftUI", "Typography"],
                keywords: ["Clarity", "Accessibility"],
                agentKind: nil,
                knowledgeDescription: nil,
                legalName: nil,
                domain: nil,
                website: nil,
                contactEmail: nil,
                links: [
                    FfiActorLink(id: "lnk-1", role: "WEBSITE", uri: "https://alkem.io/sofia", title: "alkem.io/sofia", description: nil, sortOrder: 0),
                    FfiActorLink(id: "lnk-2", role: "GITHUB", uri: "https://github.com/sofialind", title: "github.com/sofialind", description: nil, sortOrder: 1),
                ],
                can: FfiActorCapabilities(read: true, update: false, delete: false, message: true, invite: false)
            )
            contactStore.selectedRoomId = sofiaRoom.id
            contactStore.inspectorMode = .roomInfo
            contactStore.inspectorDirectPeerProfileRoomId = sofiaRoom.id
            contactStore.inspectorDirectPeerProfile = sofiaProfile
            contactStore.inspectorDirectPeerProfileLoaderOverride = { _ in sofiaProfile }
        }
        try capture(
            MessengerShellView(store: contactStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "12-inspector-direct-contact-light.png",
            appearance: .aqua,
            to: outputDir,
            settleSeconds: 0.25
        )

        // 12b. Group Info Inspector (Dark) — People (N) with subtle Admin pill only, Folders, Shared Media, Leave Group
        let groupInfoStore = makeFullShellSyntheticStore(cachedVideoURL: videoFileURL)
        groupInfoStore.inspectorMode = .roomInfo
        groupInfoStore.roomMembers = [
            FfiRoomMember(actorId: "actor-priya", matrixUserId: "@priya:alkem.io", displayName: "Priya Patel", avatarMxc: nil, avatarMonogram: "PP", avatarColorIndex: 2, role: .admin, presence: .online),
            FfiRoomMember(actorId: "actor-marcus", matrixUserId: "@marcus:alkem.io", displayName: "Marcus Chen", avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1, role: .moderator, presence: .online),
            FfiRoomMember(actorId: "actor-sofia", matrixUserId: "@sofia:alkem.io", displayName: "Sofia Lind", avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4, role: .member, presence: .unavailable),
            FfiRoomMember(actorId: "actor-liam", matrixUserId: "@liam:alkem.io", displayName: "Liam O'Connor", avatarMxc: nil, avatarMonogram: "LO", avatarColorIndex: 3, role: .member, presence: .offline),
        ]
        try capture(
            MessengerShellView(store: groupInfoStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "12-inspector-group-info-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.25
        )

        // 13a. Dedicated Clarity Settings Window — General tab (Light)
        let settingsSize = CGSize(width: 780, height: 640)
        try capture(
            SettingsSheetView(store: shellStore, initialTab: .general, isEmbeddedWindow: true)
                .frame(width: settingsSize.width, height: settingsSize.height),
            name: "13-settings-general-light.png",
            appearance: .aqua,
            to: outputDir,
            size: settingsSize
        )

        // 13b. Dedicated Clarity Settings Window — Notifications & Sounds tab (Dark, with OS disabled warning banner)
        try capture(
            SettingsSheetView(
                store: shellStore,
                initialTab: .notifications,
                isEmbeddedWindow: true,
                initialOsNotificationsDisabled: true
            )
            .frame(width: settingsSize.width, height: settingsSize.height),
            name: "13-settings-notifications-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            size: settingsSize
        )

        // 14. Alkemio In-App Notifications Feed inside real MessengerShellView (Light & Dark)
        let feedStore = makeFullShellSyntheticStore(cachedVideoURL: videoFileURL)
        feedStore.showAlkemioNotificationsFeed = true
        feedStore.alkemioNotificationsUnreadCount = 2
        feedStore.alkemioNotificationsHasMore = true
        feedStore.alkemioNotifications = [
            FfiAlkemioNotificationItem(
                id: "fn-1",
                category: "CHALLENGE",
                kind: "POST_CREATED",
                title: "New milestone in Circular Cities",
                body: "Elena Vance posted the Q1 pilot findings and asked for feedback before Friday.",
                actorName: "Elena Vance",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "EV",
                actorAvatarColorIndex: 0,
                isRead: false,
                createdAtMs: 1_766_150_400_000,
                browserUrl: "https://alkem.io/hub/circular-cities/posts/1",
                briefingSection: .moved
            ),
            FfiAlkemioNotificationItem(
                id: "fn-2",
                category: "SPACE",
                kind: "OPPORTUNITY_CREATED",
                title: "Design Review Call for Contributors",
                body: "Sofia Lind shared a new collaboration opportunity in Clarity Design System.",
                actorName: "Sofia Lind",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "SL",
                actorAvatarColorIndex: 4,
                isRead: false,
                createdAtMs: 1_766_146_800_000,
                browserUrl: "https://alkem.io/hub/clarity-design/opportunities/2",
                briefingSection: .moved
            ),
            FfiAlkemioNotificationItem(
                id: "fn-3",
                category: "SPACE",
                kind: "MEMBER_JOINED",
                title: "Marcus Chen joined Sustainability Hub",
                body: "Say hello or browse the shared workspace.",
                actorName: "Marcus Chen",
                actorAvatarMxc: nil,
                actorAvatarMonogram: "MC",
                actorAvatarColorIndex: 1,
                isRead: true,
                createdAtMs: 1_766_120_000_000,
                browserUrl: "https://alkem.io/hub/sustainability",
                briefingSection: .earlier
            ),
        ]
        try capture(
            MessengerShellView(store: feedStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "14-alkemio-notifications-feed-light.png",
            appearance: .aqua,
            to: outputDir,
            settleSeconds: 0.25
        )
        try capture(
            MessengerShellView(store: feedStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "14-alkemio-notifications-feed-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.25
        )

        // 15. Dark Contact Info & Light Group Info (completing light/dark matrix)
        try capture(
            MessengerShellView(store: contactStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "15-inspector-direct-contact-dark.png",
            appearance: .darkAqua,
            to: outputDir,
            settleSeconds: 0.25
        )
        try capture(
            MessengerShellView(store: groupInfoStore)
                .frame(width: Self.canvasSize.width, height: Self.canvasSize.height),
            name: "15-inspector-group-info-light.png",
            appearance: .aqua,
            to: outputDir,
            settleSeconds: 0.25
        )
    }

    // MARK: - Lightbox & Inline Fixtures

    private func lightboxImageFixture(store: MessengerStore, image: NSImage, localURL: URL) -> some View {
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
            previewLocalURLOverride: localURL,
            onDismiss: {}
        )
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func lightboxVideoFixture(
        store: MessengerStore,
        localURL: URL,
        poster: Image?,
        naturalSize: CGSize
    ) -> some View {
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
            previewLocalURLOverride: localURL,
            previewVideoPosterOverride: poster,
            previewVideoSizeOverride: naturalSize,
            onDismiss: {}
        )
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func inlineMediaCardsFixture(store: MessengerStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VisualQAChrome.header(title: "Media & Voice Notes", subtitle: "3 people")
            Divider()
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Voice Message (Clarity progress track + 1× / 1.5× / 2× speed toggle)")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    InlineAudioPlayerView(
                        mxcUri: "mxc://example.org/voice-note",
                        filename: "standup-summary.m4a",
                        mimeType: "audio/mp4",
                        isVoiceNote: true,
                        store: store,
                        initialCurrentTime: 14,
                        initialDuration: 42
                    )
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Inline Video Card (centered Play + Expand-to-Lightbox button)")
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

    private func multiLineReactionWrappingFixture(store: MessengerStore) -> some View {
        let manyReactions: [FfiReactionGroup] = [
            FfiReactionGroup(key: "👍", count: 12, reactedByMe: true, myReactionEventId: "r1", previewSenders: ["Elena Vance", "Marcus Chen"]),
            FfiReactionGroup(key: "❤️", count: 8, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Priya Patel"]),
            FfiReactionGroup(key: "🎉", count: 6, reactedByMe: true, myReactionEventId: "r2", previewSenders: ["Elena Vance"]),
            FfiReactionGroup(key: "🔥", count: 5, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Lucas Meyer"]),
            FfiReactionGroup(key: "🚀", count: 4, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Sofia Lind"]),
            FfiReactionGroup(key: "👏", count: 4, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Noah Brooks"]),
            FfiReactionGroup(key: "🙌", count: 3, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Hannah Kim"]),
            FfiReactionGroup(key: "✨", count: 3, reactedByMe: true, myReactionEventId: "r3", previewSenders: ["Elena Vance"]),
            FfiReactionGroup(key: "💡", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Marcus Chen"]),
            FfiReactionGroup(key: "🎯", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Priya Patel"]),
            FfiReactionGroup(key: "🤝", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Lucas Meyer"]),
            FfiReactionGroup(key: "😍", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Sofia Lind"]),
            FfiReactionGroup(key: "🥳", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Noah Brooks"]),
            FfiReactionGroup(key: "💯", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Hannah Kim"]),
        ]
        let item = VisualQAChrome.makeItem(
            id: "msg-wrap",
            senderName: "Elena Vance",
            monogram: "EV",
            colorIndex: 0,
            body: "Alkemio Clarity Slice 2 is live for internal dogfooding — try the pill-anchored reaction popover, hover toolbar, and full-window lightbox!",
            reactions: manyReactions
        )
        return VStack(alignment: .leading, spacing: 0) {
            VisualQAChrome.header(title: "Design Announcements", subtitle: "24 people")
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                VisualQAChrome.messageBlock(
                    name: "Elena Vance",
                    monogram: "EV",
                    colorIndex: 0,
                    time: "15:02",
                    text: item.bodyPlain
                )
                ReactionPillsBarView(
                    item: item,
                    isRowHovered: true,
                    coordinateSpaceName: "qa-wrap",
                    store: store,
                    onToggleReaction: { _ in },
                    onInspectReactions: { _, _ in },
                    onOpenEmojiPicker: { _ in }
                )
                .frame(maxWidth: 460, alignment: .leading)
                .padding(.leading, 52)
            }
            .padding(28)
            Spacer()
            VisualQAChrome.composerBar(placeholder: "Message Design Announcements")
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    // MARK: - Slice 3 & 3b Full-Shell Fixtures (Real Product MessengerShellView)

    private func makeFullShellSyntheticStore(cachedVideoURL: URL) -> MessengerStore {
        let store = MessengerStore(
            dataDir: NSTemporaryDirectory() + "alkemio-shell-qa-\(UUID().uuidString)",
            secureStore: VisualQAInMemorySecureStore(),
            oauthAuthorizer: VisualQANoopOAuthAuthorizer()
        )
        store.sessionState = .signedIn
        store.myProfile = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "User",
            kind: .user,
            handle: "elena",
            displayName: "Elena Vance",
            tagline: "Design Systems Lead",
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            avatarMonogram: "EV",
            avatarColorIndex: 0,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: "Elena",
            lastName: "Vance",
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: true)
        )
        store.syncStatus = .syncing
        // Unmuted unread sum: Sofia (2) + Release Sync (4) = 6 (matches rail badge 1:1!)
        store.badgeSummary = FfiBadgeSummary(unreadChats: 2, unreadMessages: 6, mentions: 1)
        store.chatFolders = [
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "all", kind: .all, title: "All", iconEmoji: nil, position: 0, isHidden: false, showsUnreadCount: false),
                chatCount: 6, unreadChatCount: 2, mutedUnreadChatCount: 1, mentionCount: 1
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "unread", kind: .unread, title: "Unread", iconEmoji: nil, position: 1, isHidden: false, showsUnreadCount: true),
                chatCount: 2, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 1
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "f-launch", kind: .custom, title: "Launch", iconEmoji: "🚀", position: 2, isHidden: false, showsUnreadCount: true),
                chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 1
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "people", kind: .people, title: "People", iconEmoji: nil, position: 3, isHidden: false, showsUnreadCount: true),
                chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "groups", kind: .groups, title: "Groups", iconEmoji: nil, position: 4, isHidden: false, showsUnreadCount: true),
                chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 1, mentionCount: 1
            ),
            FfiChatFolderSummary(
                folder: FfiChatFolder(id: "f-design", kind: .custom, title: "Design", iconEmoji: "🎨", position: 5, isHidden: false, showsUnreadCount: true),
                chatCount: 2, unreadChatCount: 0, mutedUnreadChatCount: 0, mentionCount: 0
            ),
        ]

        let nowMs: Int64 = 1_766_145_600_000
        let rooms = [
            makeSyntheticRoom(
                id: "room-selected", kind: .group, title: "Product Design",
                topic: "Clarity design system & 2026 shell", monogram: "PD", colorIndex: 0,
                isPinned: true, lastMessagePreview: "Shipped the Clarity design tokens and video poster!",
                lastMessageTsMs: nowMs - 60_000, folderIds: ["f-launch", "f-design"]
            ),
            makeSyntheticRoom(
                id: "room-typing", kind: .direct, title: "Sofia Lind",
                monogram: "SL", colorIndex: 4, unreadCount: 2, isPinned: true,
                lastMessagePreview: "Can we review the new folder strip?",
                lastMessageTsMs: nowMs - 180_000, typingNames: ["Sofia"],
                peerPresence: .online, folderIds: ["f-design"]
            ),
            makeSyntheticRoom(
                id: "room-call", kind: .group, title: "Release Sync",
                monogram: "RS", colorIndex: 2, unreadCount: 4, highlightCount: 1,
                lastMessagePreview: "Started a video call",
                lastMessageTsMs: nowMs - 420_000, activeCallParticipants: ["actor-1", "actor-2"],
                folderIds: ["f-launch"]
            ),
            makeSyntheticRoom(
                id: "room-draft", kind: .direct, title: "Marcus Chen",
                monogram: "MC", colorIndex: 1,
                lastMessagePreview: "Sounds good, talk tomorrow",
                lastMessageTsMs: nowMs - 1_800_000, draftText: "Let's finalize the rollout checklist",
                peerPresence: .unavailable, folderIds: ["f-launch"]
            ),
            makeSyntheticRoom(
                id: "room-muted", kind: .group, title: "CI & Alerts",
                monogram: "CI", colorIndex: 3, unreadCount: 12, isMuted: true,
                lastMessagePreview: "Build #412 passed on macOS & Linux",
                lastMessageTsMs: nowMs - 3_600_000
            ),
            makeSyntheticRoom(
                id: "room-ai", kind: .direct, title: "Alkemio Guidance",
                monogram: "AG", colorIndex: 6,
                lastMessagePreview: "Here's a summary of the Clarity spacing tokens.",
                lastMessageTsMs: nowMs - 7_200_000, isVirtualContributor: true
            ),
        ]
        store.rooms = rooms
        store.allNonArchivedRooms = rooms
        store.selectedRoomId = "room-selected"

        // Populate REAL timeline items so real MessengerShellView + real TimelineView + real ComposerBar render!
        let reactions: [FfiReactionGroup] = [
            FfiReactionGroup(key: "👍", count: 4, reactedByMe: true, myReactionEventId: "r1", previewSenders: ["Elena Vance", "Marcus Chen"]),
            FfiReactionGroup(key: "🚀", count: 3, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Sofia Lind"]),
        ]
        store.timeline = [
            FfiTimelineItem(
                id: "shell-m1",
                matrixEventId: "$shell-m1",
                roomId: "room-selected",
                senderId: "actor-priya",
                senderName: "Priya Patel",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "PP",
                senderAvatarColorIndex: 2,
                timestampMs: nowMs - 480_000,
                bodyPlain: "Morning team! Here's the quick walkthrough clip of the new Lightbox & Folder Strip.",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Morning team! Here's the quick walkthrough clip of the new Lightbox & Folder Strip.")])],
                mentionedUserIds: [],
                mentionsRoom: false,
                mediaMxcUri: "mxc://example.org/walkthrough",
                mediaMimeType: "video/mp4",
                mediaFilename: "clarity-walkthrough.mp4",
                mediaKind: .video,
                mediaWidth: 1280,
                mediaHeight: 720,
                mediaSizeBytes: 2_400_000,
                mediaDurationMs: 42_000,
                isVoiceNote: false,
                isRedacted: false,
                isEdited: false,
                replyToId: nil,
                threadRootId: nil,
                threadReplyCount: 0,
                reactions: [],
                sendState: .sent,
                localEchoId: nil,
                serverTsObserved: true,
                isGroupedWithPrevious: false,
                startsNewDayUtc: true
            ),
            FfiTimelineItem(
                id: "shell-m2",
                matrixEventId: "$shell-m2",
                roomId: "room-selected",
                senderId: "actor-marcus",
                senderName: "Marcus Chen",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "MC",
                senderAvatarColorIndex: 1,
                timestampMs: nowMs - 120_000,
                bodyPlain: "Updated the 60 pt chat rows, subtle surfaceSelected highlight, and custom folders strip — zero 2000s boxed chrome!",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Updated the 60 pt chat rows, subtle surfaceSelected highlight, and custom folders strip — zero 2000s boxed chrome!")])],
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
                threadReplyCount: 2,
                reactions: reactions,
                sendState: .sent,
                localEchoId: nil,
                serverTsObserved: true,
                isGroupedWithPrevious: false,
                startsNewDayUtc: false
            ),
            FfiTimelineItem(
                id: "shell-m3",
                matrixEventId: "$shell-m3",
                roomId: "room-selected",
                senderId: "actor-marcus",
                senderName: "Marcus Chen",
                senderAvatarMxc: nil,
                senderAvatarMonogram: "MC",
                senderAvatarColorIndex: 1,
                timestampMs: nowMs - 60_000,
                bodyPlain: "Also wired ⌘K Quick Switcher to rank both Chats and Custom Folders.",
                bodyHtml: nil,
                richBlocks: [.paragraph(spans: [.text(text: "Also wired ⌘K Quick Switcher to rank both Chats and Custom Folders.")])],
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
                serverTsObserved: true,
                isGroupedWithPrevious: true,
                startsNewDayUtc: false
            ),
        ]
        _ = cachedVideoURL
        return store
    }

    private func folderEditorSheetFixture(store: MessengerStore) -> some View {
        let editSummary = store.chatFolders.first(where: { $0.folder.id == "f-launch" })
            ?? FfiChatFolderSummary(
                folder: FfiChatFolder(id: "f-launch", kind: .custom, title: "Launch", iconEmoji: "🚀", position: 2, isHidden: false, showsUnreadCount: true),
                chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 1
            )

        return ZStack {
            ClarityTokens.Colors.surfaceSidebar
            FolderEditorSheet(target: .edit(editSummary), store: store) {}
                .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
                .shadow(
                    color: ClarityTokens.Elevation.e2.color,
                    radius: ClarityTokens.Elevation.e2.radius,
                    x: ClarityTokens.Elevation.e2.x,
                    y: ClarityTokens.Elevation.e2.y
                )
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func makeSyntheticRoom(
        id: String,
        kind: FfiRoomKind,
        title: String,
        topic: String? = nil,
        monogram: String,
        colorIndex: UInt8,
        unreadCount: UInt32 = 0,
        highlightCount: UInt32 = 0,
        isPinned: Bool = false,
        isMuted: Bool = false,
        lastMessagePreview: String? = nil,
        lastMessageTsMs: Int64? = nil,
        typingNames: [String] = [],
        draftText: String? = nil,
        peerPresence: FfiPresenceState? = nil,
        isVirtualContributor: Bool = false,
        activeCallParticipants: [String] = [],
        folderIds: [String] = []
    ) -> FfiRoomSummary {
        FfiRoomSummary(
            id: id,
            matrixRoomId: "!\(id):alkem.io",
            kind: kind,
            title: title,
            topic: topic,
            avatarMxc: nil,
            avatarMonogram: monogram,
            avatarColorIndex: colorIndex,
            unreadCount: unreadCount,
            highlightCount: highlightCount,
            lastMessageId: nil,
            lastMessagePreview: lastMessagePreview,
            lastMessageTsMs: lastMessageTsMs,
            typingActorIds: [],
            typingNames: typingNames,
            isPinned: isPinned,
            isMuted: isMuted,
            isArchived: false,
            isMarkedUnread: false,
            draftText: draftText,
            peerPresence: peerPresence,
            fullyReadEventId: nil,
            fullyReadUpToTsMs: nil,
            peerReadEventId: nil,
            peerReadUpToTsMs: nil,
            directPeerId: kind == .direct ? "actor-\(id)" : nil,
            isVirtualContributor: isVirtualContributor,
            canEditInfo: true,
            canInvite: true,
            canKickBan: false,
            canManageRoles: false,
            canResetConversation: isVirtualContributor,
            activeCallId: activeCallParticipants.isEmpty ? nil : "call-1",
            activeCallParticipants: activeCallParticipants,
            activeCallMemberships: [],
            folderIds: folderIds
        )
    }

    private func fullClarityShellFixture(store: MessengerStore, videoPoster: Image?) -> some View {
        let reactions: [FfiReactionGroup] = [
            FfiReactionGroup(key: "👍", count: 4, reactedByMe: true, myReactionEventId: "r1", previewSenders: ["Elena Vance", "Marcus Chen"]),
            FfiReactionGroup(key: "🚀", count: 3, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Sofia Lind"]),
        ]
        let reactedMsg = VisualQAChrome.makeItem(
            id: "shell-m2",
            senderName: "Marcus Chen",
            monogram: "MC",
            colorIndex: 1,
            body: "Updated the 60 pt chat rows, subtle surfaceSelected highlight, and custom folders strip — zero 2000s boxed chrome!",
            reactions: reactions
        )

        return HStack(spacing: 0) {
            NavigationRailView(store: store)
            Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

            ChatListView(store: store)
                .frame(width: 288)
            Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

            VStack(spacing: 0) {
                // 56 pt Clarity header
                HStack(spacing: 12) {
                    AvatarView(monogram: "PD", colorIndex: 0, avatarMxc: nil, size: 34, store: nil)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Product Design")
                            .font(ClarityTokens.Typography.title.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        Text("Clarity design system & 2026 shell")
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                    Spacer()
                    HStack(spacing: 4) {
                        ClarityIconButton(icon: .callPhone, size: 16, buttonSize: 32, helpText: ClarityStrings.headerVoiceCall) {}
                        ClarityIconButton(icon: .callVideo, size: 16, buttonSize: 32, helpText: ClarityStrings.headerVideoCall) {}
                        ClarityIconButton(icon: .actionSearch, size: 16, buttonSize: 32, helpText: ClarityStrings.headerSearchInChat) {}
                        ClarityIconButton(icon: .messageInfo, size: 16, buttonSize: 32, helpText: ClarityStrings.headerChatInfo) {}
                    }
                }
                .padding(.horizontal, 20)
                .frame(height: 56)
                .background(ClarityTokens.Colors.surfaceCanvas)

                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

                // Flat 680 pt centered timeline stream
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Spacer()
                            Text("Today")
                                .font(ClarityTokens.Typography.caption.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 4)
                                .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
                            Spacer()
                        }
                        .padding(.top, 10)

                        VisualQAChrome.messageBlock(
                            name: "Priya Patel",
                            monogram: "PP",
                            colorIndex: 2,
                            time: "14:10",
                            text: "Morning team! Here's the quick walkthrough clip of the new Lightbox & Folder Strip."
                        )

                        InlineVideoPlayerView(
                            mxcUri: "mxc://example.org/walkthrough",
                            filename: "clarity-walkthrough.mp4",
                            mimeType: "video/mp4",
                            durationMs: 42_000,
                            mediaWidth: 1280,
                            mediaHeight: 720,
                            previewPosterOverride: videoPoster,
                            store: store,
                            onOpenLightbox: {}
                        )
                        .padding(.leading, 52)

                        VStack(alignment: .leading, spacing: 6) {
                            VisualQAChrome.messageBlock(
                                name: "Marcus Chen",
                                monogram: "MC",
                                colorIndex: 1,
                                time: "14:16",
                                text: reactedMsg.bodyPlain
                            )
                            Text("Also wired ⌘K Quick Switcher to rank both Chats and Custom Folders.")
                                .font(ClarityTokens.Typography.body.font)
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .padding(.leading, 52)
                            ReactionPillsBarView(
                                item: reactedMsg,
                                isRowHovered: false,
                                coordinateSpaceName: "qa-shell",
                                store: store,
                                onToggleReaction: { _ in },
                                onInspectReactions: { _, _ in },
                                onOpenEmojiPicker: { _ in }
                            )
                            .padding(.leading, 52)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ClarityTokens.Space.s20)
                    .padding(.bottom, 20)
                }

                // Unified single-pill Clarity ComposerBar
                VisualQAChrome.composerBar(placeholder: "Message Product Design")
            }
            .background(ClarityTokens.Colors.surfaceCanvas)
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    private func quickSwitcherAndFolderEditorFixture(store: MessengerStore) -> some View {
        let editSummary = store.chatFolders.first(where: { $0.folder.id == "f-launch" })
            ?? FfiChatFolderSummary(
                folder: FfiChatFolder(id: "f-launch", kind: .custom, title: "Launch", iconEmoji: "🚀", position: 3, isHidden: false, showsUnreadCount: true),
                chatCount: 3, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 1
            )

        return ZStack {
            ClarityTokens.Colors.surfaceSidebar
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("⌘K Quick Switcher (Chats + Folders)")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    QuickSwitcherView(store: store) {}
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Custom Folder Editor")
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    FolderEditorSheet(target: .edit(editSummary), store: store) {}
                        .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r14, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                        .shadow(
                            color: ClarityTokens.Elevation.e2.color,
                            radius: ClarityTokens.Elevation.e2.radius,
                            x: ClarityTokens.Elevation.e2.x,
                            y: ClarityTokens.Elevation.e2.y
                        )
                }
            }
            .padding(32)
        }
        .frame(width: Self.canvasSize.width, height: Self.canvasSize.height)
    }

    // MARK: - Slice 5 Visual QA Capture (`ALKEMIO_CAPTURE_SLICE5_QA=1`)

    func testCaptureSlice5VisualQABundle() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_SLICE5_QA"] == "1" else {
            return
        }

        let outputDir = URL(fileURLWithPath: "/tmp/alkemio-slice5-visual-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("alkemio-slice5-qa-\(UUID().uuidString)")
                .path,
            secureStore: VisualQAInMemorySecureStore(),
            oauthAuthorizer: VisualQANoopOAuthAuthorizer()
        )

        // Synthetic local thumbnails for avatar & 6 shared media tiles (zero prod data).
        let palette: [(NSColor, NSColor, String)] = [
            (NSColor(srgbRed: 0.08, green: 0.44, blue: 0.54, alpha: 1), NSColor(srgbRed: 0.14, green: 0.66, blue: 0.72, alpha: 1), "EV"),
            (NSColor(srgbRed: 0.12, green: 0.36, blue: 0.58, alpha: 1), NSColor(srgbRed: 0.24, green: 0.58, blue: 0.80, alpha: 1), "01"),
            (NSColor(srgbRed: 0.10, green: 0.46, blue: 0.38, alpha: 1), NSColor(srgbRed: 0.22, green: 0.68, blue: 0.52, alpha: 1), "02"),
            (NSColor(srgbRed: 0.46, green: 0.26, blue: 0.56, alpha: 1), NSColor(srgbRed: 0.68, green: 0.40, blue: 0.78, alpha: 1), "03"),
            (NSColor(srgbRed: 0.58, green: 0.34, blue: 0.14, alpha: 1), NSColor(srgbRed: 0.82, green: 0.56, blue: 0.24, alpha: 1), "04"),
            (NSColor(srgbRed: 0.22, green: 0.28, blue: 0.44, alpha: 1), NSColor(srgbRed: 0.38, green: 0.46, blue: 0.68, alpha: 1), "05"),
            (NSColor(srgbRed: 0.16, green: 0.40, blue: 0.48, alpha: 1), NSColor(srgbRed: 0.30, green: 0.64, blue: 0.70, alpha: 1), "06"),
        ]

        let assetDir = outputDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)

        func writeTilePNG(index: Int, filename: String) throws -> URL {
            let (c1, c2, label) = palette[index]
            let size = NSSize(width: 320, height: 320)
            let img = NSImage(size: size)
            img.lockFocus()
            NSGradient(starting: c1, ending: c2)?.draw(in: NSRect(origin: .zero, size: size), angle: -40)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 72, weight: .bold),
                .foregroundColor: NSColor.white.withAlphaComponent(0.9),
            ]
            let text = NSAttributedString(string: label, attributes: attrs)
            let textSize = text.size()
            text.draw(at: NSPoint(x: (size.width - textSize.width) / 2, y: (size.height - textSize.height) / 2))
            img.unlockFocus()
            let url = assetDir.appendingPathComponent(filename)
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:])
            {
                try png.write(to: url)
            }
            return url
        }

        func writePortraitAvatarPNG(filename: String) throws -> URL {
            let size = NSSize(width: 320, height: 320)
            let img = NSImage(size: size)
            img.lockFocus()
            // Warm studio backdrop gradient (synthetic portrait photo, zero real PII)
            NSGradient(
                starting: NSColor(srgbRed: 0.94, green: 0.78, blue: 0.64, alpha: 1),
                ending: NSColor(srgbRed: 0.22, green: 0.52, blue: 0.62, alpha: 1)
            )?.draw(in: NSRect(origin: .zero, size: size), angle: -55)
            // Soft bokeh highlight
            NSColor.white.withAlphaComponent(0.22).setFill()
            NSBezierPath(ovalIn: NSRect(x: 200, y: 205, width: 88, height: 88)).fill()
            // Stylized shoulders & head silhouette
            NSColor(srgbRed: 0.14, green: 0.24, blue: 0.30, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 52, y: -56, width: 216, height: 170)).fill()
            NSColor(srgbRed: 0.95, green: 0.80, blue: 0.70, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 112, y: 126, width: 96, height: 106)).fill()
            // Hair arc
            NSColor(srgbRed: 0.20, green: 0.14, blue: 0.12, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 104, y: 162, width: 112, height: 82)).fill()
            NSColor(srgbRed: 0.95, green: 0.80, blue: 0.70, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 116, y: 128, width: 88, height: 90)).fill()
            img.unlockFocus()
            let url = assetDir.appendingPathComponent(filename)
            if let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:])
            {
                try png.write(to: url)
            }
            return url
        }

        let avatarMxc = "mxc://alkem.io/qa-elena-avatar"
        let avatarURL = try writePortraitAvatarPNG(filename: "avatar.png")
        store.cachedMediaPaths["\(avatarMxc)|160x160"] = avatarURL
        store.cachedMediaPaths["\(avatarMxc)|128x128"] = avatarURL
        store.cachedMediaPaths["\(avatarMxc)|96x96"] = avatarURL
        store.cachedMediaPaths["\(avatarMxc)|0x0"] = avatarURL

        let selfProfile = FfiActorProfile(
            id: "actor-elena",
            isSelf: true,
            actorType: "User",
            kind: .user,
            handle: "elena",
            displayName: "Elena Vance",
            tagline: "Design Systems Lead · Alkemio Clarity",
            description: "Crafting calm, native collaboration tools across macOS, iOS, Android, and Linux.",
            avatarFileId: "file-elena-avatar",
            avatarMxcUri: avatarMxc,
            avatarMonogram: "EV",
            avatarColorIndex: 0,
            locationCity: "Amsterdam",
            locationCountry: "Netherlands",
            locationDisplay: "Amsterdam, Netherlands",
            firstName: "Elena",
            lastName: "Vance",
            email: "elena@alkem.io",
            phone: "+31 20 555 0148",
            skills: ["Design Systems", "SwiftUI", "Accessibility"],
            keywords: ["Clarity", "Typography"],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: true)
        )
        store.myProfile = selfProfile
        store.inspectedProfile = selfProfile
        store.accountPrivacySettings = FfiAccountPrivacySettings(
            chatContact: .anyRegistered,
            allowEmailContact: true,
            profileVisibility: .registered,
            showContributionRolesPublicly: true
        )

        // 16: Own Profile Edit with Avatar Choose/Remove (Light & Dark)
        let profileEditView = ActorProfileSheet(store: store, initialIsEditing: true)
        try capture(profileEditView, name: "16-profile-edit-avatar-light.png", appearance: .aqua, to: outputDir, size: CGSize(width: 480, height: 630))
        try capture(profileEditView, name: "16-profile-edit-avatar-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 480, height: 630))

        // 17: Settings -> Privacy & Account (Own Profile at Top + This App + Alkemio Account Privacy)
        let settingsPrivacyView = SettingsSheetView(
            store: store,
            initialTab: .privacy,
            isEmbeddedWindow: true
        )
        try capture(settingsPrivacyView, name: "17-settings-privacy-account-light.png", appearance: .aqua, to: outputDir, size: CGSize(width: 780, height: 700))
        try capture(settingsPrivacyView, name: "17-settings-privacy-account-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 780, height: 700))

        // 18: Inspector Shared Content (Media Grid Light + Links List Dark)
        let roomId = "room-clarity-design"
        store.selectedRoomId = roomId
        store.rooms = [
            FfiRoomSummary(
                id: roomId,
                matrixRoomId: "!\(roomId):alkem.io",
                kind: .group,
                title: "Product Design",
                topic: "Clarity design system",
                avatarMxc: nil,
                avatarMonogram: "PD",
                avatarColorIndex: 2,
                unreadCount: 0,
                highlightCount: 0,
                lastMessageId: nil,
                lastMessagePreview: nil,
                lastMessageTsMs: 1_766_200_000_000,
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
                canResetConversation: false,
                activeCallId: nil,
                activeCallParticipants: [],
                activeCallMemberships: [],
                folderIds: []
            )
        ]
        store.sharedContentCounts = FfiSharedContentCounts(mediaCount: 6, filesCount: 3, linksCount: 4)
        store.inspectorMode = .sharedMedia

        var mediaItems: [FfiSharedContentItem] = []
        for idx in 1...6 {
            let mxc = "mxc://alkem.io/qa-shared-\(idx)"
            let tileURL = try writeTilePNG(index: idx, filename: "tile-\(idx).png")
            store.cachedMediaPaths["\(mxc)|240x240"] = tileURL
            store.cachedMediaPaths["\(mxc)|0x0"] = tileURL
            let isVid = (idx == 3)
            mediaItems.append(
                FfiSharedContentItem(
                    messageId: "msg-media-\(idx)",
                    roomId: roomId,
                    senderId: "actor-\(idx)",
                    senderName: idx.isMultiple(of: 2) ? "Marcus Chen" : "Sofia Lind",
                    timestampMs: Int64(1_766_200_000_000 - idx * 3_600_000),
                    kind: .media,
                    mediaKind: isVid ? .video : .image,
                    mxcUri: mxc,
                    mimeType: isVid ? "video/mp4" : "image/png",
                    filename: isVid ? "clarity-walkthrough.mp4" : "mockup-0\(idx).png",
                    width: 1200,
                    height: 900,
                    sizeBytes: isVid ? 4_200_000 : 380_000,
                    durationMs: isVid ? 42_000 : nil,
                    isVoiceNote: false,
                    url: nil,
                    urlDomain: nil,
                    textSnippet: nil
                )
            )
        }
        store.sharedContentTab = .media
        store.sharedContentItems = mediaItems
        store.sharedContentHasMore = true

        let inspectorView = InspectorView(store: store)
        try capture(inspectorView, name: "18-inspector-shared-media-light.png", appearance: .aqua, to: outputDir, size: CGSize(width: 340, height: 760))

        store.sharedContentTab = .links
        store.sharedContentHasMore = false
        store.sharedContentItems = [
            FfiSharedContentItem(
                messageId: "msg-link-1",
                roomId: roomId,
                senderId: "actor-2",
                senderName: "Sofia Lind",
                timestampMs: 1_766_198_000_000,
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
                url: "https://alkem.io/hubs/clarity-design/tokens",
                urlDomain: "alkem.io",
                textSnippet: "Updated spacing & surface tokens for Slice 5 across macOS and Qt."
            ),
            FfiSharedContentItem(
                messageId: "msg-link-2",
                roomId: roomId,
                senderId: "actor-3",
                senderName: "Marcus Chen",
                timestampMs: 1_766_180_000_000,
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
                url: "https://developer.apple.com/design/human-interface-guidelines/settings",
                urlDomain: "developer.apple.com",
                textSnippet: "Reference for macOS grouped Settings layout & account privacy toggles."
            ),
            FfiSharedContentItem(
                messageId: "msg-link-3",
                roomId: roomId,
                senderId: "actor-4",
                senderName: "Priya Patel",
                timestampMs: 1_766_150_000_000,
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
                url: "https://figma.com/file/clarity-inspector-v5",
                urlDomain: "figma.com",
                textSnippet: "Final 3-column Shared Media grid & Links list specs."
            ),
            FfiSharedContentItem(
                messageId: "msg-link-4",
                roomId: roomId,
                senderId: "actor-5",
                senderName: "Lucas Meyer",
                timestampMs: 1_766_110_000_000,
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
                url: "https://alkem.io/challenges/open-collaboration",
                urlDomain: "alkem.io",
                textSnippet: "Public challenge hub preview for testing contactability rules."
            ),
        ]
        try capture(inspectorView, name: "18-inspector-shared-links-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 340, height: 760))
    }

    // MARK: - Slice 6 Visual QA Capture (`ALKEMIO_CAPTURE_SLICE6_QA=1`)

    func testCaptureSlice6VisualQABundle() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_SLICE6_QA"] == "1" else {
            return
        }

        let outputDir = URL(fileURLWithPath: "/tmp/alkemio-slice6-visual-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let assetDir = outputDir.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetDir, withIntermediateDirectories: true)

        let store = MessengerStore(
            dataDir: FileManager.default.temporaryDirectory
                .appendingPathComponent("alkemio-slice6-qa-\(UUID().uuidString)")
                .path,
            secureStore: VisualQAInMemorySecureStore(),
            oauthAuthorizer: VisualQANoopOAuthAuthorizer()
        )
        store.sessionState = .signedIn
        store.myProfile = FfiActorProfile(
            id: "actor-me",
            isSelf: true,
            actorType: "User",
            kind: .user,
            handle: "elena",
            displayName: "Elena Vance",
            tagline: "Design Systems Lead",
            description: nil,
            avatarFileId: nil,
            avatarMxcUri: nil,
            avatarMonogram: "EV",
            avatarColorIndex: 0,
            locationCity: nil,
            locationCountry: nil,
            locationDisplay: nil,
            firstName: "Elena",
            lastName: "Vance",
            email: nil,
            phone: nil,
            skills: [],
            keywords: [],
            agentKind: nil,
            knowledgeDescription: nil,
            legalName: nil,
            domain: nil,
            website: nil,
            contactEmail: nil,
            links: [],
            can: FfiActorCapabilities(read: true, update: true, delete: false, message: true, invite: true)
        )

        // 19: Full Clarity Calls Stage (Grid & Share Focus, Dark)
        let callRoom = FfiRoomSummary(
            id: "room-design",
            matrixRoomId: "!room-design:alkem.io",
            kind: .group,
            title: "Product Design",
            topic: "Alkemio Clarity",
            avatarMxc: nil,
            avatarMonogram: "PD",
            avatarColorIndex: 2,
            unreadCount: 0,
            highlightCount: 0,
            lastMessageId: nil,
            lastMessagePreview: "Joining the design review now!",
            lastMessageTsMs: 1_766_200_000_000,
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
            canResetConversation: false,
            activeCallId: "call-1",
            activeCallParticipants: ["actor-me", "actor-marcus", "actor-sofia", "actor-priya"],
            activeCallMemberships: [],
            folderIds: []
        )
        let dmRoom = FfiRoomSummary(
            id: "room-sofia",
            matrixRoomId: "!room-sofia:alkem.io",
            kind: .direct,
            title: "Sofia Lind",
            topic: nil,
            avatarMxc: nil,
            avatarMonogram: "SL",
            avatarColorIndex: 4,
            unreadCount: 2,
            highlightCount: 0,
            lastMessageId: nil,
            lastMessagePreview: "Sent over the updated icon set",
            lastMessageTsMs: 1_766_199_000_000,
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
            directPeerId: "actor-sofia",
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
        store.rooms = [callRoom, dmRoom]
        store.selectedRoomId = callRoom.id
        store.activeCall = ActiveCallSession(
            roomId: callRoom.id,
            roomTitle: callRoom.title,
            callId: "call-1",
            joinToken: "tok-1",
            isVideoInitial: true
        )
        store.callConnectionState = .connected
        store.isCallMicEnabled = true
        store.isCallCameraEnabled = false
        store.showCallStage = true
        store.callLayoutMode = .grid
        store.callParticipants = [
            CallParticipantState(id: "actor-me", name: "You", isLocal: true, isSpeaking: false, isMuted: false, hasCamera: false, hasScreenShare: false),
            CallParticipantState(id: "actor-marcus", name: "Marcus Chen", isLocal: false, isSpeaking: true, isMuted: false, hasCamera: false, hasScreenShare: false),
            CallParticipantState(id: "actor-sofia", name: "Sofia Lind", isLocal: false, isSpeaking: false, isMuted: true, hasCamera: false, hasScreenShare: false),
            CallParticipantState(id: "actor-priya", name: "Priya Patel", isLocal: false, isSpeaking: false, isMuted: false, hasCamera: false, hasScreenShare: false),
        ]

        let stageView = CallStageView(store: store, fixedElapsedSeconds: 754)
        try capture(stageView, name: "19-call-stage-grid-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 1280, height: 800))

        // Share focus mode
        store.activeScreenShareSource = ScreenShareSourceDescriptor(
            id: "win-figma",
            kind: .window,
            title: "Alkemio Clarity — Figma",
            subtitle: "Figma",
            appName: "Figma"
        )
        store.callLayoutMode = .shareFocus
        try capture(stageView, name: "19-call-stage-share-focus-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 1280, height: 800))

        // 20: Minimized Sidebar Call Card + Floating Top-Right Incoming Call Card (Light & Dark)
        store.activeScreenShareSource = nil
        store.showCallStage = false
        store.incomingCall = IncomingCallRing(
            roomId: dmRoom.id,
            roomTitle: dmRoom.title,
            callerId: "actor-sofia",
            callerName: "Sofia Lind",
            callId: "call-incoming-2",
            eventId: "evt-ring-2",
            isVideo: true,
            timestampMs: 1_766_200_000_000,
            expiresAtMs: 1_766_200_060_000
        )
        let minimizedAndIncomingFixture = ZStack(alignment: .topTrailing) {
            HStack(spacing: 0) {
                NavigationRailView(store: store)
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                ChatListView(store: store)
                    .frame(width: 280)
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                VStack {
                    Spacer()
                    Text("Product Design")
                        .font(ClarityTokens.Typography.title.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ClarityTokens.Colors.surfaceCanvas)
            }
            if let ring = store.incomingCall {
                IncomingCallOverlayCard(ring: ring, store: store)
                    .padding(.top, 16)
                    .padding(.trailing, 18)
            }
        }
        try capture(minimizedAndIncomingFixture, name: "20-call-minimized-incoming-light.png", appearance: .aqua, to: outputDir, size: CGSize(width: 1280, height: 800))
        try capture(minimizedAndIncomingFixture, name: "20-call-minimized-incoming-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 1280, height: 800))

        // 21: Rich Thread Replies Inspector (Light & Dark, 340 pt)
        store.incomingCall = nil
        store.activeCall = nil

        // Synthetic image thumbnail for thread reply
        let thumbMxc = "mxc://alkem.io/qa-thread-preview"
        let thumbSize = NSSize(width: 440, height: 280)
        let thumbImg = NSImage(size: thumbSize)
        thumbImg.lockFocus()
        NSGradient(
            starting: NSColor(srgbRed: 0.08, green: 0.42, blue: 0.52, alpha: 1),
            ending: NSColor(srgbRed: 0.16, green: 0.64, blue: 0.72, alpha: 1)
        )?.draw(in: NSRect(origin: .zero, size: thumbSize), angle: -30)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 28, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        NSAttributedString(string: "Clarity Call HUD v6", attributes: titleAttrs)
            .draw(at: NSPoint(x: 92, y: 122))
        thumbImg.unlockFocus()
        let thumbURL = assetDir.appendingPathComponent("thread-preview.png")
        if let tiff = thumbImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:])
        {
            try png.write(to: thumbURL)
        }
        store.cachedMediaPaths["\(thumbMxc)|440x300"] = thumbURL
        store.cachedMediaPaths["\(thumbMxc)|0x0"] = thumbURL

        let rootMsg = VisualQAChrome.makeItem(
            id: "msg-root",
            senderName: "Elena Vance",
            monogram: "EV",
            colorIndex: 0,
            body: "Can we review the single floating HUD capsule for Slice 6 calls before freeze?",
            reactions: [
                FfiReactionGroup(key: "👍", count: 3, reactedByMe: true, myReactionEventId: "r-root", previewSenders: ["Elena Vance", "Marcus Chen", "Sofia Lind"])
            ]
        )
        let reply1 = FfiTimelineItem(
            id: "msg-reply-1",
            matrixEventId: "$msg-reply-1",
            roomId: callRoom.id,
            senderId: "actor-marcus",
            senderName: "Marcus Chen",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "MC",
            senderAvatarColorIndex: 1,
            timestampMs: 1_766_200_120_000,
            bodyPlain: "Here is the final dark-surface stage mockup:",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Here is the final dark-surface stage mockup:")])],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: thumbMxc,
            mediaMimeType: "image/png",
            mediaFilename: "clarity-call-hud-v6.png",
            mediaKind: .image,
            mediaWidth: 440,
            mediaHeight: 280,
            mediaSizeBytes: 248_000,
            mediaDurationMs: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            threadRootId: rootMsg.id,
            threadReplyCount: 0,
            reactions: [
                FfiReactionGroup(key: "🔥", count: 2, reactedByMe: true, myReactionEventId: "r-1", previewSenders: ["Elena Vance", "Sofia Lind"]),
                FfiReactionGroup(key: "🎉", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Priya Patel"]),
            ],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true
        )
        let reply2 = FfiTimelineItem(
            id: "msg-reply-2",
            matrixEventId: "$msg-reply-2",
            roomId: callRoom.id,
            senderId: "actor-sofia",
            senderName: "Sofia Lind",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "SL",
            senderAvatarColorIndex: 4,
            timestampMs: 1_766_200_240_000,
            bodyPlain: "Attached the full accessibility & keyboard checklist PDF.",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Attached the full accessibility & keyboard checklist PDF.")])],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: "mxc://alkem.io/qa-a11y-checklist",
            mediaMimeType: "application/pdf",
            mediaFilename: "Clarity-A11y-Checklist.pdf",
            mediaKind: .file,
            mediaWidth: nil,
            mediaHeight: nil,
            mediaSizeBytes: 1_450_000,
            mediaDurationMs: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: true,
            replyToId: nil,
            threadRootId: rootMsg.id,
            threadReplyCount: 0,
            reactions: [
                FfiReactionGroup(key: "✅", count: 2, reactedByMe: true, myReactionEventId: "r-2", previewSenders: ["Elena Vance", "Marcus Chen"])
            ],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true
        )
        let reply3 = VisualQAChrome.makeItem(
            id: "msg-reply-3",
            senderName: "Priya Patel",
            monogram: "PP",
            colorIndex: 2,
            body: "Looks super clean — zero duplicate headers and great contrast in both modes!",
            reactions: []
        )

        store.timeline = [rootMsg]
        store.threadItems = [rootMsg, reply1, reply2, reply3]
        store.inspectorMode = .thread(rootMessageId: rootMsg.id)

        let threadInspectorView = InspectorView(store: store)
        try capture(threadInspectorView, name: "21-inspector-rich-thread-light.png", appearance: .aqua, to: outputDir, size: CGSize(width: 340, height: 760))
        try capture(threadInspectorView, name: "21-inspector-rich-thread-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 340, height: 760))
    }

    // MARK: - Synthetic Asset Generators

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

    private func generateSyntheticMP4(to outputURL: URL, width: Int, height: Int) async throws {
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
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
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer)
        if let buffer = pixelBuffer {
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
                let colors = [
                    CGColor(srgbRed: 0.05, green: 0.20, blue: 0.27, alpha: 1.0),
                    CGColor(srgbRed: 0.09, green: 0.44, blue: 0.52, alpha: 1.0),
                ] as CFArray
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: 0, y: 0),
                        end: CGPoint(x: width, y: height),
                        options: []
                    )
                }
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22))
                ctx.setLineWidth(4)
                ctx.stroke(CGRect(x: 32, y: 32, width: width - 64, height: height - 64))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])

            for frame in 0..<15 {
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(for: .milliseconds(5))
                }
                adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
            }
        }
        input.markAsFinished()
        await withCheckedContinuation { continuation in
            writer.finishWriting {
                continuation.resume()
            }
        }
    }

    func testCaptureWPM4aVisualQABundle() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_WPM4A_QA"] == "1" else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_WPM4A_QA=1 to capture WP-M4a iOS & iPadOS Visual QA PNGs.")
        }

        let outputDir = URL(fileURLWithPath: "/tmp/alkemio-wpm4a-visual-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let phoneSize = CGSize(width: 393, height: 852)
        let iPadSize = CGSize(width: 1194, height: 834)

        let dummyVideoURL = outputDir.appendingPathComponent("tmp-unused.mp4")

        // 1 & 2: iPhone Compact Chats list (2-tab bottom bar: Chats + Settings, folder strip, bell badge)
        let phoneStore = makeFullShellSyntheticStore(cachedVideoURL: dummyVideoURL)
        phoneStore.selectedRoomId = nil
        phoneStore.alkemioNotificationsUnreadCount = 3
        let phoneShell = AdaptiveMessengerShellView(store: phoneStore, overrideWidth: phoneSize.width)
        try capture(phoneShell, name: "ios-phone-chats-light.png", appearance: .aqua, to: outputDir, size: phoneSize)
        try capture(phoneShell, name: "ios-phone-chats-dark.png", appearance: .darkAqua, to: outputDir, size: phoneSize)

        // 3 & 4: iPhone Chat Timeline + Telegram Long-Press Overlay (6 quick emojis + action list)
        let longPressStore = makeFullShellSyntheticStore(cachedVideoURL: dummyVideoURL)
        longPressStore.selectedRoomId = "room-selected"
        let longPressFixture = AdaptiveMessengerShellView(
            store: longPressStore,
            overrideWidth: phoneSize.width,
            initialLongPressItemId: "shell-m2"
        )
        try capture(longPressFixture, name: "ios-phone-timeline-longpress-light.png", appearance: .aqua, to: outputDir, size: phoneSize)
        try capture(longPressFixture, name: "ios-phone-timeline-longpress-dark.png", appearance: .darkAqua, to: outputDir, size: phoneSize)

        // 5: iPhone Real Timeline + Composer with staged attachment chip & draft text
        let composerStore = makeFullShellSyntheticStore(cachedVideoURL: dummyVideoURL)
        composerStore.selectedRoomId = "room-selected"
        composerStore.composerText = "Uploading the updated Clarity icon pack for @Marcus"
        let tempImageURL = outputDir.appendingPathComponent("tmp-clarity-preview.png")
        let sampleImg = makeSyntheticLandscapeImage(width: 480, height: 320)
        if let tiff = sampleImg.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try png.write(to: tempImageURL)
        }
        defer { try? FileManager.default.removeItem(at: tempImageURL) }
        composerStore.stageAttachments(urls: [tempImageURL])

        let composerFixture = AdaptiveMessengerShellView(store: composerStore, overrideWidth: phoneSize.width)
        try capture(composerFixture, name: "ios-phone-composer-attachments-light.png", appearance: .aqua, to: outputDir, size: phoneSize)

        // 6: iPhone Mobile Call Stage (2-person full remote tile + local corner PiP + mobile HUD)
        let callStore = makeFullShellSyntheticStore(cachedVideoURL: dummyVideoURL)
        callStore.activeCall = ActiveCallSession(
            roomId: "room-selected",
            roomTitle: "Sofia Lind",
            callId: "call-mobile-1",
            joinToken: "tok-mobile",
            isVideoInitial: true
        )
        callStore.callConnectionState = .connected
        callStore.isCallMicEnabled = true
        callStore.isCallCameraEnabled = true
        callStore.callParticipants = [
            CallParticipantState(id: "actor-sofia", name: "Sofia Lind", isLocal: false, isSpeaking: true, isMuted: false, hasCamera: false, hasScreenShare: false),
            CallParticipantState(id: "actor-me", name: "You", isLocal: true, isSpeaking: false, isMuted: false, hasCamera: true, hasScreenShare: false),
        ]
        let callFixture = MobileCallStageView(store: callStore, fixedElapsedSeconds: 265)
        try capture(callFixture, name: "ios-phone-call-stage-dark.png", appearance: .darkAqua, to: outputDir, size: phoneSize)

        // 7 & 8: iPad Expanded/Wide Shell (1194×834: 64 pt rail + chat list + timeline + 3rd-column Inspector)
        let iPadStore = makeFullShellSyntheticStore(cachedVideoURL: dummyVideoURL)
        iPadStore.selectedRoomId = "room-selected"
        iPadStore.inspectorMode = .roomInfo
        iPadStore.alkemioNotificationsUnreadCount = 2
        iPadStore.roomMembers = [
            FfiRoomMember(actorId: "actor-elena", matrixUserId: "@elena:alkem.io", displayName: "Elena Vance", avatarMxc: nil, avatarMonogram: "EV", avatarColorIndex: 0, role: .admin, presence: .online),
            FfiRoomMember(actorId: "actor-marcus", matrixUserId: "@marcus:alkem.io", displayName: "Marcus Chen", avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1, role: .moderator, presence: .online),
            FfiRoomMember(actorId: "actor-priya", matrixUserId: "@priya:alkem.io", displayName: "Priya Patel", avatarMxc: nil, avatarMonogram: "PP", avatarColorIndex: 2, role: .member, presence: .unavailable),
            FfiRoomMember(actorId: "actor-sofia", matrixUserId: "@sofia:alkem.io", displayName: "Sofia Lind", avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4, role: .member, presence: .online),
        ]
        let iPadShell = AdaptiveMessengerShellView(store: iPadStore, overrideWidth: iPadSize.width)
        try capture(iPadShell, name: "ipad-expanded-shell-light.png", appearance: .aqua, to: outputDir, size: iPadSize)
        try capture(iPadShell, name: "ipad-expanded-shell-dark.png", appearance: .darkAqua, to: outputDir, size: iPadSize)
    }

    func testCaptureUXPolishVisualQABundle() async throws {
        guard ProcessInfo.processInfo.environment["ALKEMIO_CAPTURE_UX_POLISH_QA"] == "1" else {
            throw XCTSkip("Set ALKEMIO_CAPTURE_UX_POLISH_QA=1 to capture UX Polish Pack Visual QA PNGs.")
        }

        let outputDir = URL(fileURLWithPath: "/tmp/alkemio-ux-polish-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let dummyVideoURL = outputDir.appendingPathComponent("tmp-unused.mp4")
        let store = makeFullShellSyntheticStore(cachedVideoURL: dummyVideoURL)
        // Reordered folder strip: custom "Launch" dragged ahead of built-in "All"!
        store.chatFolders = [
            FfiChatFolderSummary(folder: FfiChatFolder(id: "f-launch", kind: .custom, title: "Launch", iconEmoji: "🚀", position: 0, isHidden: false, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 1),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "all", kind: .all, title: "All", iconEmoji: nil, position: 1, isHidden: false, showsUnreadCount: false), chatCount: 6, unreadChatCount: 2, mutedUnreadChatCount: 1, mentionCount: 1),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "people", kind: .people, title: "People", iconEmoji: nil, position: 2, isHidden: false, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 0, mentionCount: 0),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "groups", kind: .groups, title: "Groups", iconEmoji: nil, position: 3, isHidden: false, showsUnreadCount: true), chatCount: 3, unreadChatCount: 1, mutedUnreadChatCount: 1, mentionCount: 1),
            FfiChatFolderSummary(folder: FfiChatFolder(id: "unread", kind: .unread, title: "Unread", iconEmoji: nil, position: 4, isHidden: false, showsUnreadCount: true), chatCount: 2, unreadChatCount: 2, mutedUnreadChatCount: 0, mentionCount: 1),
        ]

        let nowMs: Int64 = 1_766_200_000_000
        let msgTsMs = nowMs - 240_000 // 4:02
        let readers: [FfiMessageReader] = [
            FfiMessageReader(actorId: "actor-marcus", displayName: "Marcus Chen", avatarMxc: nil, avatarMonogram: "MC", avatarColorIndex: 1, readAtMs: msgTsMs + 180_000), // 4:05
            FfiMessageReader(actorId: "actor-sofia", displayName: "Sofia Lind", avatarMxc: nil, avatarMonogram: "SL", avatarColorIndex: 4, readAtMs: msgTsMs + 120_000), // 4:04
            FfiMessageReader(actorId: "actor-priya", displayName: "Priya Patel", avatarMxc: nil, avatarMonogram: "PP", avatarColorIndex: 2, readAtMs: msgTsMs + 60_000), // 4:03
        ]
        store.messageReadersOverride["ux-m2"] = readers
        store.messageReadersOverride["ux-m4"] = readers
        if let idx = store.rooms.firstIndex(where: { $0.id == "room-design" }) {
            store.rooms[idx].peerReadUpToTsMs = msgTsMs + 180_000
        }

        // Unified Quote & Reply message: `displayRichBlocks` has redundant leading quote stripped!
        let quotedMsg = FfiTimelineItem(
            id: "ux-m2",
            matrixEventId: "$ux-m2",
            roomId: "room-selected",
            senderId: "actor-me",
            senderName: "Elena Vance",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "EV",
            senderAvatarColorIndex: 0,
            timestampMs: msgTsMs,
            bodyPlain: "> Updated the 60 pt chat rows and custom folders strip\n\nAgreed! Shipped the single unified quote-reply card with zero double-quoting.",
            bodyHtml: nil,
            richBlocks: [
                .quote(spans: [.text(text: "Updated the 60 pt chat rows and custom folders strip")]),
                .paragraph(spans: [.text(text: "Agreed! Shipped the single unified quote-reply card with zero double-quoting.")]),
            ],
            displayRichBlocks: [
                .paragraph(spans: [.text(text: "Agreed! Shipped the single unified quote-reply card with zero double-quoting.")]),
            ],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: "shell-m2",
            replySenderName: "Marcus Chen",
            replyPreviewSnippet: "Updated the 60 pt chat rows, subtle surfaceSelected highlight, and custom folders strip — zero 2000s boxed chrome!",
            replyQuoteExcerpt: "Updated the 60 pt chat rows and custom folders strip",
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true,
            isGroupedWithPrevious: false,
            startsNewDayUtc: false
        )
        store.timeline.append(quotedMsg)

        // Second message in Elena's own burst with a fenced code block (verifies seamless
        // surfaceOwn interior stitching, 8 pt burst rhythm, and surfaceCanvas code card fill)
        let codeBurstMsg = FfiTimelineItem(
            id: "ux-m3",
            matrixEventId: "$ux-m3",
            roomId: "room-design",
            senderId: "actor-me",
            senderName: "Elena Vance",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "EV",
            senderAvatarColorIndex: 0,
            timestampMs: msgTsMs + 15_000,
            bodyPlain: "Here is the spacing token helper:\n```swift\nlet gap = ClarityTokens.Layout.timelineBurstGapDesktop // 8 pt\n```",
            bodyHtml: nil,
            richBlocks: [
                .paragraph(spans: [.text(text: "Here is the spacing token helper:")]),
                .codeBlock(language: "swift", code: "let gap = ClarityTokens.Layout.timelineBurstGapDesktop // 8 pt"),
            ],
            displayRichBlocks: [
                .paragraph(spans: [.text(text: "Here is the spacing token helper:")]),
                .codeBlock(language: "swift", code: "let gap = ClarityTokens.Layout.timelineBurstGapDesktop // 8 pt"),
            ],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            replySenderName: nil,
            replyPreviewSnippet: nil,
            replyQuoteExcerpt: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true,
            isGroupedWithPrevious: true,
            startsNewDayUtc: false
        )
        let tailBurstMsg = FfiTimelineItem(
            id: "ux-m4",
            matrixEventId: "$ux-m4",
            roomId: "room-design",
            senderId: "actor-me",
            senderName: "Elena Vance",
            senderAvatarMxc: nil,
            senderAvatarMonogram: "EV",
            senderAvatarColorIndex: 0,
            timestampMs: msgTsMs + 25_000,
            bodyPlain: "Ready for final Visual QA pass across Light & Dark!",
            bodyHtml: nil,
            richBlocks: [.paragraph(spans: [.text(text: "Ready for final Visual QA pass across Light & Dark!")])],
            displayRichBlocks: [.paragraph(spans: [.text(text: "Ready for final Visual QA pass across Light & Dark!")])],
            mentionedUserIds: [],
            mentionsRoom: false,
            mediaMxcUri: nil,
            mediaMimeType: nil,
            mediaFilename: nil,
            isVoiceNote: false,
            isRedacted: false,
            isEdited: false,
            replyToId: nil,
            replySenderName: nil,
            replyPreviewSnippet: nil,
            replyQuoteExcerpt: nil,
            threadRootId: nil,
            threadReplyCount: 0,
            reactions: [],
            sendState: .sent,
            localEchoId: nil,
            serverTsObserved: true,
            isGroupedWithPrevious: true,
            startsNewDayUtc: false
        )
        store.timeline.append(codeBurstMsg)
        store.timeline.append(tailBurstMsg)

        // Anchored directly above Elena's ✓✓ checkmark on the timeline
        let showcase = ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                NavigationRailView(store: store)
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                ChatListView(store: store)
                    .frame(width: 288)
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                TimelineView(store: store)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(ClarityTokens.Colors.surfaceCanvas)
            }

            ReadByPopoverView(readers: readers, store: store)
                .offset(x: 520, y: 332)
        }

        let size = CGSize(width: 1280, height: 800)
        try capture(showcase, name: "ux-polish-quote-reply-and-readby-light.png", appearance: .aqua, to: outputDir, size: size)
        try capture(showcase, name: "ux-polish-quote-reply-and-readby-dark.png", appearance: .darkAqua, to: outputDir, size: size)

        // Real TelegramLongPressOverlay showing the unclipped "✓✓ 3 Seen" mini-avatars row in context
        let overlayShowcase = AdaptiveMessengerShellView(
            store: store,
            overrideWidth: 393,
            initialLongPressItemId: "ux-m2"
        )
        try capture(overlayShowcase, name: "ux-polish-seen-row-overlay-dark.png", appearance: .darkAqua, to: outputDir, size: CGSize(width: 393, height: 852))
    }

    private func capture<V: View>(
        _ view: V,
        name: String,
        appearance: NSAppearance.Name,
        to directory: URL,
        size: CGSize? = nil,
        settleSeconds: TimeInterval = 0.08
    ) throws {
        let renderSize = size ?? Self.canvasSize
        let wrapped = view
            .tint(ClarityTokens.Colors.accent)
            .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light)

        let hosting = NSHostingView(rootView: wrapped)
        hosting.appearance = NSAppearance(named: appearance)
        hosting.frame = NSRect(origin: .zero, size: renderSize)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: renderSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(settleSeconds))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))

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

// MARK: - Self-Measuring Interactive Fixtures (Zero Hardcoded Coordinates)

private struct MeasuredReactionPopoverFixture: View {
    let store: MessengerStore
    let canvasSize: CGSize

    @State private var measuredPillRect: CGRect = .zero

    private let reactions: [FfiReactionGroup] = [
        FfiReactionGroup(key: "👍", count: 4, reactedByMe: true, myReactionEventId: "r1", previewSenders: ["Elena Vance", "Marcus Chen", "Priya Patel"]),
        FfiReactionGroup(key: "❤️", count: 2, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Lucas Meyer", "Sofia Lind"]),
        FfiReactionGroup(key: "🎉", count: 2, reactedByMe: true, myReactionEventId: "r2", previewSenders: ["Elena Vance", "Noah Brooks"]),
        FfiReactionGroup(key: "🔥", count: 1, reactedByMe: false, myReactionEventId: nil, previewSenders: ["Hannah Kim"]),
    ]

    private let senders: [FfiReactionSender] = [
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

    var body: some View {
        let bottomMsg = VisualQAChrome.makeItem(
            id: "msg-bottom",
            senderName: "Marcus Chen",
            monogram: "MC",
            colorIndex: 1,
            body: "Shipped the Clarity design tokens and updated the media lightbox spec — let me know how it feels!",
            reactions: reactions
        )
        let popoverSize = CGSize(
            width: ClarityTokens.Layout.reactionPopoverWidth,
            height: ClarityAnchoredPlacement.reactionPopoverHeight(rowCount: senders.count)
        )
        let anchor = measuredPillRect.isEmpty ? CGRect(x: 80, y: 710, width: 52, height: 26) : measuredPillRect
        let popoverOrigin = ClarityAnchoredPlacement.popoverOrigin(
            anchor: anchor,
            contentSize: popoverSize,
            containerSize: canvasSize
        )

        ZStack(alignment: .topLeading) {
            ClarityTokens.Colors.surfaceCanvas
            VStack(alignment: .leading, spacing: 0) {
                VisualQAChrome.header(title: "Product Design", subtitle: "7 people")
                Divider()
                Spacer()
                VStack(alignment: .leading, spacing: 14) {
                    VisualQAChrome.messageBlock(name: "Priya Patel", monogram: "PP", colorIndex: 2, time: "14:12", text: "Just reviewed the dark mode contrast tokens — all primary text passes WCAG AA cleanly.")
                    VisualQAChrome.messageBlock(name: "Lucas Meyer", monogram: "LM", colorIndex: 3, time: "14:15", text: "Awesome! Also verified the reaction pill wrapping at narrow widths.")
                    VStack(alignment: .leading, spacing: 6) {
                        VisualQAChrome.messageBlock(name: "Marcus Chen", monogram: "MC", colorIndex: 1, time: "14:18", text: bottomMsg.bodyPlain)
                        ReactionPillsBarView(
                            item: bottomMsg,
                            isRowHovered: true,
                            coordinateSpaceName: "qa-popover",
                            store: store,
                            onToggleReaction: { _ in },
                            onInspectReactions: { _, _ in },
                            onOpenEmojiPicker: { _ in }
                        )
                        .background(
                            GeometryReader { geo in
                                Color.clear
                                    .onAppear {
                                        let bar = geo.frame(in: .named("qa-popover"))
                                        measuredPillRect = CGRect(x: bar.minX, y: bar.minY, width: 52, height: ClarityTokens.Layout.reactionPillHeight)
                                    }
                            }
                        )
                        .padding(.leading, 52)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
                VisualQAChrome.composerBar(placeholder: "Message Product Design")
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
        .coordinateSpace(name: "qa-popover")
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

private struct MeasuredHoverToolbarFixture: View {
    let store: MessengerStore
    let canvasSize: CGSize

    @State private var measuredRowRect: CGRect = .zero

    var body: some View {
        let shortItem = VisualQAChrome.makeItem(
            id: "msg-short",
            senderName: "Sofia Lind",
            monogram: "SL",
            colorIndex: 4,
            body: "go )",
            reactions: []
        )
        let rowRect = measuredRowRect.isEmpty ? CGRect(x: 28, y: 244, width: canvasSize.width - 56, height: 54) : measuredRowRect
        let toolbarOrigin = ClarityAnchoredPlacement.hoverToolbarOrigin(
            rowRect: rowRect,
            containerSize: canvasSize
        )

        ZStack(alignment: .topLeading) {
            ClarityTokens.Colors.surfaceCanvas
            VStack(alignment: .leading, spacing: 0) {
                VisualQAChrome.header(title: "Sofia Lind", subtitle: "Online")
                Divider()
                VStack(alignment: .leading, spacing: 14) {
                    VisualQAChrome.messageBlock(name: "Elena Vance", monogram: "EV", colorIndex: 0, time: "11:54", text: "Can chat in 5 min — does that work for you?")
                    VisualQAChrome.messageBlock(name: "Sofia Lind", monogram: "SL", colorIndex: 4, time: "11:54", text: "go )", highlightedHover: true)
                        .background(
                            GeometryReader { geo in
                                Color.clear.onAppear {
                                    measuredRowRect = geo.frame(in: .named("qa-hover"))
                                }
                            }
                        )
                    VisualQAChrome.messageBlock(name: "Elena Vance", monogram: "EV", colorIndex: 0, time: "11:56", text: "Starting a call now!")
                }
                .padding(.horizontal, 28)
                .padding(.top, 120)
                Spacer()
                VisualQAChrome.composerBar(placeholder: "Message Sofia Lind")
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
        .coordinateSpace(name: "qa-hover")
        .frame(width: canvasSize.width, height: canvasSize.height)
    }
}

private enum VisualQAChrome {
    @MainActor
    static func header(title: String, subtitle: String) -> some View {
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

    @MainActor
    static func composerBar(placeholder: String) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                ClarityIconView(.composerAttach, size: 16)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Text(placeholder)
                    .font(ClarityTokens.Typography.body.font)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Spacer()
                ClarityIconView(.composerEmoji, size: 16)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(ClarityTokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    @MainActor
    static func messageBlock(name: String, monogram: String, colorIndex: UInt8, time: String, text: String, highlightedHover: Bool = false) -> some View {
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

    static func makeItem(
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
