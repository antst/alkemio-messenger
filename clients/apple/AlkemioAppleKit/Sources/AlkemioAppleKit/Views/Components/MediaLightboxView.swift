import AVFoundation
import AVKit
import AlkemioFFI
import Foundation
import OSLog
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Full-window lightbox payload for inspecting images and videos in the active room.
public struct LightboxMediaItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let mxcUri: String
    public let filename: String
    public let mimeType: String?
    public let isVideo: Bool
    public let messageId: String?
    public let senderName: String?
    public let senderAvatarMxc: String?
    public let senderAvatarMonogram: String
    public let senderAvatarColorIndex: UInt8
    public let timestampMs: Int64?

    public init(
        mxcUri: String,
        filename: String?,
        mimeType: String? = nil,
        isVideo: Bool = false,
        messageId: String? = nil,
        senderName: String? = nil,
        senderAvatarMxc: String? = nil,
        senderAvatarMonogram: String = "",
        senderAvatarColorIndex: UInt8 = 0,
        timestampMs: Int64? = nil
    ) {
        self.id = messageId.map { "\($0):\(mxcUri)" } ?? mxcUri
        self.mxcUri = mxcUri
        let defaultName = isVideo ? "video.mp4" : "image.png"
        self.filename = (filename?.isEmpty == false ? filename! : defaultName)
        self.mimeType = mimeType
        self.isVideo = isVideo || (mimeType?.lowercased().hasPrefix("video/") == true)
        self.messageId = messageId
        self.senderName = senderName
        self.senderAvatarMxc = senderAvatarMxc
        self.senderAvatarMonogram = senderAvatarMonogram
        self.senderAvatarColorIndex = senderAvatarColorIndex
        self.timestampMs = timestampMs
    }

    public static func from(item: FfiTimelineItem) -> LightboxMediaItem? {
        guard !item.isRedacted, let mxc = item.mediaMxcUri, !mxc.isEmpty else { return nil }
        let mime = item.mediaMimeType?.lowercased() ?? ""
        let isImage = mime.hasPrefix("image/")
        let isVideo = mime.hasPrefix("video/")
        guard isImage || isVideo else { return nil }
        return LightboxMediaItem(
            mxcUri: mxc,
            filename: item.mediaFilename,
            mimeType: item.mediaMimeType,
            isVideo: isVideo,
            messageId: item.id,
            senderName: item.senderName ?? item.senderId,
            senderAvatarMxc: item.senderAvatarMxc,
            senderAvatarMonogram: item.senderAvatarMonogram,
            senderAvatarColorIndex: item.senderAvatarColorIndex,
            timestampMs: item.timestampMs
        )
    }
}

/// Full-window fit-to-window media lightbox for images and videos (§3.7).
public struct MediaLightboxView: View {
    public let initialMedia: LightboxMediaItem
    public let store: MessengerStore
    public let galleryOverride: [LightboxMediaItem]?
    public let previewImageOverride: Image?
    public let previewImageSizeOverride: CGSize?
    public let previewLocalURLOverride: URL?
    public let previewVideoPosterOverride: Image?
    public let previewVideoSizeOverride: CGSize?
    public let onDismiss: () -> Void

    @State private var currentItem: LightboxMediaItem
    @State private var localURL: URL?
    @State private var loadedImage: Image?
    @State private var loadedImageSize: CGSize = .zero
    @State private var videoPlayer: AVPlayer?
    @State private var videoAudioLease = AudioSessionPlaybackLease()
    @State private var videoPosterImage: Image?
    @State private var videoNaturalSize: CGSize = CGSize(width: 16, height: 9)
    @State private var loadFailed: Bool = false
    @State private var retryNonce: UInt64 = 0
    @State private var videoPlaybackId = UUID()
    @State private var videoPlaybackObserver: NSKeyValueObservation?
    @State private var videoItemStatusObserver: NSKeyValueObservation?

    /// `nil` means Fit-to-Window; non-nil is an explicit zoom scale (`1.0` = 100%, up to `8.0` = 800%).
    @State private var explicitZoomScale: CGFloat? = nil
    @State private var pinchScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero

    @State private var hudVisible: Bool = true
    @State private var hudHideTask: Task<Void, Never>?
    @State private var isHoveringHud: Bool = false
    @State private var isHoveringLeftEdge: Bool = false
    @State private var isHoveringRightEdge: Bool = false
    @State private var copied: Bool = false
    @State private var saveError: String?
    @State private var latestFitScale: CGFloat = 1.0
    #if os(macOS)
    @State private var keyMonitor: Any?
    #endif

    public init(
        media: LightboxMediaItem,
        store: MessengerStore,
        galleryOverride: [LightboxMediaItem]? = nil,
        previewImageOverride: Image? = nil,
        previewImageSizeOverride: CGSize? = nil,
        previewLocalURLOverride: URL? = nil,
        previewVideoPosterOverride: Image? = nil,
        previewVideoSizeOverride: CGSize? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.initialMedia = media
        self.store = store
        self.galleryOverride = galleryOverride
        self.previewImageOverride = previewImageOverride
        self.previewImageSizeOverride = previewImageSizeOverride
        self.previewLocalURLOverride = previewLocalURLOverride
        self.previewVideoPosterOverride = previewVideoPosterOverride
        self.previewVideoSizeOverride = previewVideoSizeOverride
        self.onDismiss = onDismiss
        _currentItem = State(initialValue: media)
        _localURL = State(initialValue: previewLocalURLOverride)
        _loadedImage = State(initialValue: previewImageOverride)
        _loadedImageSize = State(initialValue: previewImageSizeOverride ?? .zero)
        _videoPosterImage = State(initialValue: previewVideoPosterOverride)
        if let previewVideoSizeOverride, previewVideoSizeOverride.width > 0, previewVideoSizeOverride.height > 0 {
            _videoNaturalSize = State(initialValue: previewVideoSizeOverride)
        }
        if media.isVideo, let previewLocalURLOverride {
            _videoPlayer = State(initialValue: AVPlayer(url: previewLocalURLOverride))
        }
    }

    /// Extracts the first decoded video frame (`AVAssetImageGenerator`) and orientation-corrected
    /// natural pixel dimensions from a local video file.
    public nonisolated static func extractVideoPosterAndSize(
        from url: URL
    ) async -> (image: CGImage?, naturalSize: CGSize?) {
        let asset = AVURLAsset(url: url)
        var resolvedSize: CGSize?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let rawSize = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform)
        {
            let transformed = rawSize.applying(transform)
            let w = abs(transformed.width)
            let h = abs(transformed.height)
            if w > 0, h > 0 {
                resolvedSize = CGSize(width: w, height: h)
            }
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1920)
        let cgImage = try? await generator.image(at: .zero).image
        if resolvedSize == nil, let cgImage {
            resolvedSize = CGSize(width: cgImage.width, height: cgImage.height)
        }
        return (cgImage, resolvedSize)
    }

    private var galleryItems: [LightboxMediaItem] {
        if let galleryOverride, !galleryOverride.isEmpty {
            return galleryOverride
        }
        let fromTimeline = store.timeline.compactMap(LightboxMediaItem.from(item:))
        if fromTimeline.contains(where: { $0.id == currentItem.id || $0.mxcUri == currentItem.mxcUri }) {
            return fromTimeline
        }
        return [currentItem]
    }

    private var currentIndex: Int? {
        galleryItems.firstIndex(where: { $0.id == currentItem.id })
            ?? galleryItems.firstIndex(where: { $0.mxcUri == currentItem.mxcUri })
    }

    private var canGoPrevious: Bool {
        guard let idx = currentIndex else { return false }
        return idx > 0
    }

    private var canGoNext: Bool {
        guard let idx = currentIndex else { return false }
        return idx + 1 < galleryItems.count
    }

    private func navigate(delta: Int) {
        guard let idx = currentIndex else { return }
        let nextIdx = idx + delta
        guard galleryItems.indices.contains(nextIdx) else { return }
        teardownVideoPlayer()
        resetTransform()
        currentItem = galleryItems[nextIdx]
        revealHudTemporarily()
    }

    private func resetTransform() {
        explicitZoomScale = nil
        pinchScale = 1.0
        panOffset = .zero
        dragStartOffset = .zero
    }

    private func effectiveScale(fitScale: CGFloat) -> CGFloat {
        let base = explicitZoomScale ?? fitScale
        return min(max(base * pinchScale, min(fitScale, 0.25)), 8.0)
    }

    #if os(macOS)
    private func installMacKeyMonitor() {
        removeMacKeyMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window,
                  window == NSApp.keyWindow,
                  window.attachedSheet == nil
            else {
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // Esc (53) -> dismiss reliably regardless of composer/table focus
            if event.keyCode == 53 && flags.isEmpty {
                onDismiss()
                return nil
            }
            // Left / Right arrows (123 / 124)
            if event.keyCode == 123 && flags.isEmpty {
                navigate(delta: -1)
                return nil
            }
            if event.keyCode == 124 && flags.isEmpty {
                navigate(delta: 1)
                return nil
            }
            // Space (49) for images -> dismiss
            if event.keyCode == 49 && flags.isEmpty && !currentItem.isVideo {
                onDismiss()
                return nil
            }
            if flags == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "+" where !currentItem.isVideo, "=" where !currentItem.isVideo:
                    zoomStep(delta: 0.25, fitScale: latestFitScale)
                    return nil
                case "-" where !currentItem.isVideo:
                    zoomStep(delta: -0.25, fitScale: latestFitScale)
                    return nil
                case "0" where !currentItem.isVideo:
                    withAnimation(.easeOut(duration: 0.18)) { resetTransform() }
                    return nil
                case "1" where !currentItem.isVideo:
                    withAnimation(.easeOut(duration: 0.18)) {
                        explicitZoomScale = 1.0
                        panOffset = .zero
                        dragStartOffset = .zero
                    }
                    return nil
                case "c" where !currentItem.isVideo:
                    copyImageToClipboard()
                    return nil
                case "s":
                    saveMediaAs()
                    return nil
                default:
                    break
                }
            }
            return event
        }
    }

    private func removeMacKeyMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }
    #endif

    private func revealHudTemporarily() {
        hudVisible = true
        hudHideTask?.cancel()
        guard !isHoveringHud else { return }
        hudHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, !isHoveringHud else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                hudVisible = false
            }
        }
    }

    public var body: some View {
        GeometryReader { geo in
            let viewportSize = geo.size
            let mediaBounds = CGSize(
                width: max(viewportSize.width - 72, 120),
                height: max(viewportSize.height - 120, 120)
            )
            let fitScale = ClarityAnchoredPlacement.fitToWindowScale(
                imageSize: loadedImageSize,
                viewportSize: mediaBounds
            )
            let currentScale = effectiveScale(fitScale: fitScale)
            let isZoomed = !currentItem.isVideo && currentScale > fitScale + 0.01

            ZStack {
                // Full-window dark backdrop over blur
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(ClarityTokens.Colors.surfaceStage.opacity(0.92))
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onDismiss()
                    }

                // Active media stage (clipped to viewport so 100%..800% zoom never expands the ZStack or pushes HUD off-screen)
                Group {
                    if currentItem.isVideo {
                        videoStage(in: mediaBounds)
                    } else {
                        imageStage(
                            fitScale: fitScale,
                            currentScale: currentScale,
                            isZoomed: isZoomed,
                            mediaBounds: mediaBounds
                        )
                    }
                }
                .frame(width: viewportSize.width, height: viewportSize.height)
                .clipped()

                // Left / Right gallery chevrons
                if galleryItems.count > 1 {
                    HStack {
                        galleryChevron(direction: -1, enabled: canGoPrevious, visible: hudVisible || isHoveringLeftEdge)
                            .onHover { isHoveringLeftEdge = $0; if $0 { revealHudTemporarily() } }
                        Spacer()
                        galleryChevron(direction: 1, enabled: canGoNext, visible: hudVisible || isHoveringRightEdge)
                            .onHover { isHoveringRightEdge = $0; if $0 { revealHudTemporarily() } }
                    }
                    .padding(.horizontal, 18)
                }

                // Floating top & bottom HUD
                VStack(spacing: 0) {
                    topHud(fitScale: fitScale, currentScale: currentScale)
                        .opacity(hudVisible ? 1 : 0)
                        .allowsHitTesting(hudVisible)
                        .onHover { hovering in
                            isHoveringHud = hovering
                            if hovering {
                                hudHideTask?.cancel()
                                hudVisible = true
                            } else {
                                revealHudTemporarily()
                            }
                        }

                    if let saveError {
                        Text(saveError)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(ClarityTokens.Colors.danger.opacity(0.92), in: Capsule(style: .continuous))
                            .padding(.top, 8)
                    }

                    Spacer()

                    if let idx = currentIndex, galleryItems.count > 1 {
                        Text(
                            ClarityStrings.format(
                                ClarityStrings.mediaPositionCounter,
                                ["index": "\(idx + 1)", "total": "\(galleryItems.count)"]
                            )
                        )
                        .font(ClarityTokens.Typography.rowTitle.font.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                        .overlay(
                            Capsule(style: .circular)
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .padding(.bottom, 18)
                        .opacity(hudVisible ? 1 : 0)
                    }
                }
                .padding(.top, 16)
                .padding(.horizontal, 18)
            }
            .frame(width: viewportSize.width, height: viewportSize.height)
            .clipped()
            .onChange(of: fitScale, initial: true) { _, newValue in
                latestFitScale = newValue
            }
            .onContinuousHover { phase in
                if case .active = phase {
                    revealHudTemporarily()
                }
            }
            #if !os(macOS)
            .onKeyPress(.escape) {
                onDismiss()
                return .handled
            }
            #endif
            // Keyboard shortcuts fallback (macOS also uses scoped NSEvent local monitor so Esc works regardless of first responder)
            .background(
                Group {
                    Button("") { onDismiss() }.keyboardShortcut(.escape, modifiers: [])
                    if !currentItem.isVideo {
                        Button("") { onDismiss() }.keyboardShortcut(.space, modifiers: [])
                        Button("") { zoomStep(delta: 0.25, fitScale: fitScale) }.keyboardShortcut("+", modifiers: .command)
                        Button("") { zoomStep(delta: 0.25, fitScale: fitScale) }.keyboardShortcut("=", modifiers: .command)
                        Button("") { zoomStep(delta: -0.25, fitScale: fitScale) }.keyboardShortcut("-", modifiers: .command)
                        Button("") { withAnimation(.easeOut(duration: 0.18)) { resetTransform() } }.keyboardShortcut("0", modifiers: .command)
                        Button("") { withAnimation(.easeOut(duration: 0.18)) { explicitZoomScale = 1.0; panOffset = .zero; dragStartOffset = .zero } }.keyboardShortcut("1", modifiers: .command)
                        #if os(macOS)
                        Button("") { copyImageToClipboard() }.keyboardShortcut("c", modifiers: .command)
                        #endif
                    }
                    #if os(macOS)
                    Button("") { saveMediaAs() }.keyboardShortcut("s", modifiers: .command)
                    #endif
                    Button("") { navigate(delta: -1) }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("") { navigate(delta: 1) }.keyboardShortcut(.rightArrow, modifiers: [])
                }
                .opacity(0)
                .frame(width: 0, height: 0)
            )
        }
        .onAppear {
            revealHudTemporarily()
            #if os(macOS)
            installMacKeyMonitor()
            #endif
        }
        .onDisappear {
            hudHideTask?.cancel()
            teardownVideoPlayer()
            #if os(macOS)
            removeMacKeyMonitor()
            #endif
        }
        .task(id: "\(currentItem.id)#\(retryNonce)") {
            await loadCurrentMedia()
        }
    }

    @ViewBuilder
    private func imageStage(
        fitScale: CGFloat,
        currentScale: CGFloat,
        isZoomed: Bool,
        mediaBounds: CGSize
    ) -> some View {
        if let image = loadedImage {
            let renderedW = loadedImageSize.width > 0 ? loadedImageSize.width * currentScale : mediaBounds.width
            let renderedH = loadedImageSize.height > 0 ? loadedImageSize.height * currentScale : mediaBounds.height
            image
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: renderedW, height: renderedH)
                .offset(isZoomed ? panOffset : .zero)
                .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        if explicitZoomScale == nil {
                            explicitZoomScale = 1.0
                        } else {
                            resetTransform()
                        }
                    }
                    revealHudTemporarily()
                }
                .onTapGesture(count: 1) {
                    revealHudTemporarily()
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            pinchScale = value
                            revealHudTemporarily()
                        }
                        .onEnded { value in
                            let next = min(max((explicitZoomScale ?? fitScale) * value, min(fitScale, 0.25)), 8.0)
                            pinchScale = 1.0
                            if abs(next - fitScale) < 0.04 {
                                resetTransform()
                            } else {
                                explicitZoomScale = next
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            guard isZoomed else { return }
                            panOffset = CGSize(
                                width: dragStartOffset.width + value.translation.width,
                                height: dragStartOffset.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            dragStartOffset = panOffset
                        }
                )
        } else if loadFailed {
            loadErrorPlaceholder(label: ClarityStrings.mediaLoadError)
        } else {
            loadingPlaceholder(label: "Loading original image…")
        }
    }

    @ViewBuilder
    private func videoStage(in mediaBounds: CGSize) -> some View {
        if let videoPlayer {
            let natural = (videoNaturalSize.width > 0 && videoNaturalSize.height > 0)
                ? videoNaturalSize
                : CGSize(width: 16, height: 9)
            let fitScale = ClarityAnchoredPlacement.fitToWindowScale(
                imageSize: natural,
                viewportSize: mediaBounds,
                padding: 24
            )
            let targetW = min(mediaBounds.width, natural.width * fitScale)
            let targetH = min(mediaBounds.height, natural.height * fitScale)

            ZStack {
                if let poster = videoPosterImage {
                    poster
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                }
                VideoPlayer(player: videoPlayer)
                    .opacity(previewVideoPosterOverride != nil ? 0.01 : 1.0)
            }
            .frame(width: max(targetW, 240), height: max(targetH, 135))
            .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
        } else if loadFailed {
            loadErrorPlaceholder(label: "Couldn't load this video")
        } else {
            loadingPlaceholder(label: "Loading video…")
        }
    }

    private func loadErrorPlaceholder(label: String) -> some View {
        VStack(spacing: 12) {
            ClarityIconView(.statusAlert, size: 28, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.warning)
            Text(label)
                .font(ClarityTokens.Typography.bodySmall.font)
                .foregroundStyle(.white.opacity(0.9))
            Button(ClarityStrings.timelineRetry) {
                loadFailed = false
                retryNonce &+= 1
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(24)
        .background(ClarityTokens.Colors.surfaceHud, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
    }

    private func loadingPlaceholder(label: String) -> some View {
        VStack(spacing: 12) {
            let progress = store.activeDownloadProgress(
                mxcUri: currentItem.mxcUri,
                thumbWidth: nil,
                thumbHeight: nil
            )
            if let fraction = progress?.fractionCompleted {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 220)
                    .tint(.white)
                Text("\(label) \(Int((fraction * 100).rounded()))%")
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(.white.opacity(0.85))
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text(label)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(.white.opacity(0.8))
            }
            Button(ClarityStrings.signinCancel) {
                let uri = currentItem.mxcUri
                Task {
                    await store.cancelMediaDownload(mxcUri: uri, thumbWidth: nil, thumbHeight: nil)
                    onDismiss()
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(24)
        .background(ClarityTokens.Colors.surfaceHud, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
    }

    private func topHud(fitScale: CGFloat, currentScale: CGFloat) -> some View {
        HStack(spacing: 12) {
            // Top-left: sender avatar, name, date/filename
            HStack(spacing: 10) {
                AvatarView(
                    monogram: currentItem.senderAvatarMonogram.isEmpty
                        ? String((currentItem.senderName ?? "?").prefix(1)).uppercased()
                        : currentItem.senderAvatarMonogram,
                    colorIndex: currentItem.senderAvatarColorIndex,
                    avatarMxc: currentItem.senderAvatarMxc,
                    size: 30,
                    store: store
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text(currentItem.senderName ?? currentItem.filename)
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(.white.opacity(0.95))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(currentItem.filename)
                            .lineLimit(1)
                        if let ts = currentItem.timestampMs {
                            Text("·")
                            Text(formattedTimestamp(ts))
                        }
                    }
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(.white.opacity(0.68))
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .frame(height: 40)
            .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )

            Spacer(minLength: 16)

            // Top-right: zoom / Fit|100% / actions / Close
            HStack(spacing: 4) {
                if !currentItem.isVideo {
                    hudIconButton(.mediaZoomOut, help: "Zoom Out (⌘−)") {
                        zoomStep(delta: -0.25, fitScale: fitScale)
                    }
                    .disabled(currentScale <= min(fitScale, 0.25) + 0.01)

                    fitActualToggle(currentScale: currentScale)

                    hudIconButton(.mediaZoomIn, help: "Zoom In (⌘+)") {
                        zoomStep(delta: 0.25, fitScale: fitScale)
                    }
                    .disabled(currentScale >= 8.0 - 0.01)

                    Divider()
                        .frame(height: 16)
                        .overlay(Color.white.opacity(0.18))
                        .padding(.horizontal, 4)
                }

                #if os(macOS)
                if !currentItem.isVideo {
                    hudIconButton(copied ? .actionCheck : .messageCopy, help: copied ? "Copied" : "Copy Image (⌘C)") {
                        copyImageToClipboard()
                    }
                    .disabled(localURL == nil)
                }

                hudIconButton(.mediaDownload, help: "\(ClarityStrings.mediaSaveAs) (⌘S)") {
                    saveMediaAs()
                }
                .disabled(localURL == nil)

                hudIconButton(.mediaShare, help: ClarityStrings.mediaShare) {
                    shareCurrentMedia()
                }
                .disabled(localURL == nil)
                #else
                if let localURL {
                    ShareLink(item: localURL) {
                        ClarityIconView(.mediaShare, size: 15, lineWidth: 1.75)
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 30, height: 30)
                    }
                }
                #endif

                if let messageId = currentItem.messageId {
                    hudIconButton(.navChats, help: ClarityStrings.mediaShowInChat) {
                        onDismiss()
                        store.jumpToMessage(id: messageId)
                    }
                }

                Divider()
                    .frame(height: 16)
                    .overlay(Color.white.opacity(0.18))
                    .padding(.horizontal, 4)

                hudIconButton(.actionClose, help: "\(ClarityStrings.inspectorClose) (Esc)") {
                    onDismiss()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
            .overlay(
                Capsule(style: .circular)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
        }
    }

    private func hudIconButton(_ icon: ClarityIcon, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ClarityIconView(icon, size: 15, lineWidth: 1.75)
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 30, height: 30)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func fitActualToggle(currentScale: CGFloat) -> some View {
        let isFit = explicitZoomScale == nil
        let actualLabel = isFit ? ClarityStrings.mediaActualSize : "\(Int((currentScale * 100).rounded()))%"
        return HStack(spacing: 2) {
            Button(ClarityStrings.mediaFit) {
                withAnimation(.easeOut(duration: 0.18)) {
                    resetTransform()
                }
            }
            .buttonStyle(.plain)
            .font(ClarityTokens.Typography.caption.font)
            .foregroundStyle(isFit ? Color.black : Color.white.opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                isFit ? Color.white : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )

            Button(actualLabel) {
                withAnimation(.easeOut(duration: 0.18)) {
                    explicitZoomScale = 1.0
                    panOffset = .zero
                    dragStartOffset = .zero
                }
            }
            .buttonStyle(.plain)
            .font(ClarityTokens.Typography.caption.font)
            .foregroundStyle(!isFit ? Color.black : Color.white.opacity(0.88))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                !isFit ? Color.white : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
        }
        .padding(2)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func galleryChevron(direction: Int, enabled: Bool, visible: Bool) -> some View {
        Button {
            navigate(delta: direction)
        } label: {
            ClarityIconView(direction < 0 ? .actionChevronLeft : .actionChevronRight, size: 20, lineWidth: 2)
                .foregroundStyle(.white.opacity(enabled ? 0.92 : 0.3))
                .frame(width: 40, height: 40)
                .background(ClarityTokens.Colors.surfaceHud, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(visible && enabled ? 1 : 0)
        .animation(.easeOut(duration: 0.18), value: visible)
    }

    private func zoomStep(delta: CGFloat, fitScale: CGFloat) {
        let base = explicitZoomScale ?? fitScale
        let next = min(max(base + delta, min(fitScale, 0.25)), 8.0)
        withAnimation(.easeOut(duration: 0.15)) {
            if abs(next - fitScale) < 0.04 {
                resetTransform()
            } else {
                explicitZoomScale = next
            }
        }
        revealHudTemporarily()
    }

    private func formattedTimestamp(_ timestampMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    private func loadCurrentMedia() async {
        loadFailed = false
        if currentItem.id == initialMedia.id {
            if previewImageOverride != nil {
                localURL = previewLocalURLOverride
                loadedImage = previewImageOverride
                loadedImageSize = previewImageSizeOverride ?? .zero
                return
            }
            if currentItem.isVideo, let previewLocalURLOverride {
                localURL = previewLocalURLOverride
                if videoPlayer == nil {
                    videoPlayer = AVPlayer(url: previewLocalURLOverride)
                }
                if let previewVideoPosterOverride {
                    videoPosterImage = previewVideoPosterOverride
                }
                if let previewVideoSizeOverride, previewVideoSizeOverride.width > 0, previewVideoSizeOverride.height > 0 {
                    videoNaturalSize = previewVideoSizeOverride
                }
                return
            }
        }
        localURL = nil
        loadedImage = nil
        loadedImageSize = .zero
        videoPosterImage = nil
        teardownVideoPlayer()

        let targetMxc = currentItem.mxcUri
        let resolved: URL?
        if let cached = store.cachedMediaURL(mxcUri: targetMxc, thumbWidth: nil, thumbHeight: nil) {
            resolved = cached
        } else {
            resolved = await store.resolveMediaURL(
                mxcUri: targetMxc,
                thumbWidth: nil,
                thumbHeight: nil,
                cancelOnTaskCancellation: true
            )
        }
        guard !Task.isCancelled, currentItem.mxcUri == targetMxc else { return }
        guard let resolved else {
            loadFailed = true
            return
        }
        localURL = resolved

        if currentItem.isVideo {
            let playable = AVPlayableFileResolver.playableURL(
                for: resolved,
                filename: currentItem.filename,
                mimeType: currentItem.mimeType
            )
            let extracted = await Self.extractVideoPosterAndSize(from: playable)
            guard !Task.isCancelled, currentItem.mxcUri == targetMxc else { return }
            if let naturalSize = extracted.naturalSize {
                videoNaturalSize = naturalSize
            }
            if let cgImage = extracted.image {
                #if os(macOS)
                videoPosterImage = Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
                #elseif canImport(UIKit)
                videoPosterImage = Image(uiImage: UIImage(cgImage: cgImage))
                #endif
            }
            let item = AVPlayerItem(url: playable)
            let player = AVPlayer(playerItem: item)
            videoPlayer = player
            videoItemStatusObserver = item.observe(\.status, options: [.new]) { observedItem, _ in
                if observedItem.status == .failed {
                    let errDesc = observedItem.error.map {
                        let ns = $0 as NSError
                        return "\(ns.domain)(\(ns.code)): \(ns.localizedDescription)"
                    } ?? "unknown AVPlayerItem error"
                    Logger(subsystem: "io.alkem.messenger", category: "media")
                        .error("MediaLightboxView item failed (\(playable.lastPathComponent, privacy: .public)): \(errDesc, privacy: .public)")
                    Task { @MainActor in
                        if videoPlayer?.currentItem === observedItem {
                            teardownVideoPlayer()
                            loadFailed = true
                        }
                    }
                }
            }
            videoPlaybackObserver = MediaPlaybackCoordinator.shared.observe(
                player: player,
                id: videoPlaybackId
            ) {
                player.pause()
            }
            MediaPlaybackCoordinator.shared.activate(id: videoPlaybackId) {
                player.pause()
            }
            acquireIOSPlaybackAudioSession(lease: &videoAudioLease, isVideo: true, isCallActive: store.activeCall != nil)
            player.play()
        } else {
            #if os(macOS)
            if let nsImage = NSImage(contentsOf: resolved) {
                loadedImage = Image(nsImage: nsImage)
                if let rep = nsImage.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
                    loadedImageSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
                } else {
                    loadedImageSize = nsImage.size
                }
            } else {
                loadFailed = true
            }
            #elseif canImport(UIKit)
            if let uiImage = UIImage(contentsOfFile: resolved.path) {
                loadedImage = Image(uiImage: uiImage)
                loadedImageSize = CGSize(
                    width: uiImage.size.width * uiImage.scale,
                    height: uiImage.size.height * uiImage.scale
                )
            } else {
                loadFailed = true
            }
            #endif
        }
    }

    private func teardownVideoPlayer() {
        videoItemStatusObserver?.invalidate()
        videoItemStatusObserver = nil
        videoPlaybackObserver?.invalidate()
        videoPlaybackObserver = nil
        MediaPlaybackCoordinator.shared.deactivate(id: videoPlaybackId)
        videoPlayer?.pause()
        videoPlayer?.replaceCurrentItem(with: nil)
        videoPlayer = nil
        releaseIOSPlaybackAudioSessionAsync(lease: &videoAudioLease, isCallActive: store.activeCall != nil)
    }

    /// Captures the exact filesystem target approved by the user in `NSSavePanel` at validation
    /// time so an unrelated file created or swapped in afterward is never silently overwritten.
    public enum ApprovedSaveTarget: Sendable, Equatable {
        case overwriteAny
        case mustNotExist
        case replaceExisting(dev: dev_t, ino: ino_t)

        public static func capture(at url: URL) -> ApprovedSaveTarget {
            var st = stat()
            if lstat(url.path, &st) == 0 {
                return .replaceExisting(dev: st.st_dev, ino: st.st_ino)
            }
            return .mustNotExist
        }
    }

    #if os(macOS)
    /// `NSOpenSavePanelDelegate` that captures `lstat(url.path)` at the exact moment `NSSavePanel`
    /// validates the user's chosen destination URL.
    public final class SavePanelTargetDelegate: NSObject, NSOpenSavePanelDelegate {
        public private(set) var approvedTarget: ApprovedSaveTarget?

        public override init() {
            super.init()
        }

        public func panel(_ sender: Any, validate url: URL) throws {
            approvedTarget = ApprovedSaveTarget.capture(at: url)
        }
    }
    #endif

    /// Atomically saves `sourceURL` to `destinationURL` by copying to a sibling temp file first
    /// and committing according to `target`:
    /// - `.overwriteAny`: atomic `replaceItemAt` (or `moveItem` if absent).
    /// - `.mustNotExist`: exclusive `renamex_np(..., RENAME_EXCL)` (throws `EEXIST` if a file appeared).
    /// - `.replaceExisting(dev, ino)`: re-`lstat`s `destinationURL` and refuses with `EEXIST` if an
    ///   unrelated file with a different `(dev, ino)` was swapped in before commit.
    public nonisolated static func saveImageAtomically(
        from sourceURL: URL,
        to destinationURL: URL,
        target: ApprovedSaveTarget = .overwriteAny
    ) throws {
        let fm = FileManager()
        let parentDir = destinationURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(".alkemio-save-\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: sourceURL, to: tempURL)
            switch target {
            case .overwriteAny:
                if fm.fileExists(atPath: destinationURL.path) {
                    _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: destinationURL)
                }
            case .mustNotExist:
                if Darwin.renamex_np(tempURL.path, destinationURL.path, UInt32(RENAME_EXCL)) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EEXIST)
                }
            case .replaceExisting(let expectedDev, let expectedIno):
                var st = stat()
                if lstat(destinationURL.path, &st) == 0 {
                    guard st.st_dev == expectedDev && st.st_ino == expectedIno else {
                        throw POSIXError(.EEXIST)
                    }
                    _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
                } else if errno == ENOENT {
                    if Darwin.renamex_np(tempURL.path, destinationURL.path, UInt32(RENAME_EXCL)) != 0 {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EEXIST)
                    }
                } else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }

    private actor DestinationExportQueue {
        static let shared = DestinationExportQueue()
        private var tail: Task<Void, Never>?

        func run(
            operation: @escaping @Sendable () async throws -> Void
        ) async throws {
            let previous = tail
            let work = Task.detached(priority: .utility) { () -> Result<Void, Error> in
                _ = await previous?.value
                do {
                    try await operation()
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            let completion = Task.detached(priority: .utility) {
                _ = await work.value
            }
            tail = completion
            let result = await work.value
            if tail == completion {
                tail = nil
            }
            try result.get()
        }
    }

    public nonisolated static func saveImageAtomicallyAsync(
        from sourceURL: URL,
        to destinationURL: URL,
        target: ApprovedSaveTarget = .overwriteAny,
        beforeCopy: (@Sendable () async -> Void)? = nil
    ) async throws {
        try await DestinationExportQueue.shared.run {
            if let beforeCopy {
                await beforeCopy()
            }
            try saveImageAtomically(from: sourceURL, to: destinationURL, target: target)
        }
    }

    #if os(macOS)
    private func copyImageToClipboard() {
        guard let localURL, let nsImage = NSImage(contentsOf: localURL) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])
        copied = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            copied = false
        }
    }

    private func saveMediaAs() {
        guard let localURL else { return }
        let panel = NSSavePanel()
        let targetDelegate = SavePanelTargetDelegate()
        panel.delegate = targetDelegate
        panel.nameFieldStringValue = currentItem.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let approvedTarget = targetDelegate.approvedTarget ?? .mustNotExist
        Task { @MainActor in
            do {
                try await Self.saveImageAtomicallyAsync(
                    from: localURL,
                    to: dest,
                    target: approvedTarget
                )
                saveError = nil
            } catch {
                saveError = "Couldn't save file. \(UserFacingError.message(for: error))"
            }
        }
    }

    private func shareCurrentMedia() {
        guard let localURL, let contentView = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: [localURL])
        let anchorRect = NSRect(x: contentView.bounds.maxX - 120, y: contentView.bounds.maxY - 60, width: 1, height: 1)
        picker.show(relativeTo: anchorRect, of: contentView, preferredEdge: .minY)
    }
    #endif
}
