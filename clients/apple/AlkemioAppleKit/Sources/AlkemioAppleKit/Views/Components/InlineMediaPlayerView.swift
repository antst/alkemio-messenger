import AVFoundation
import AVKit
import CryptoKit
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Ensures an `AVPlayer`-compatible file extension on Rust-cached media files (which may be stored
/// by content hash without an extension) by symlinking into a dedicated temp directory.
public enum AVPlayableFileResolver {
    private static let knownPlayableExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "3gp",
        "m4a", "mp3", "aac", "wav", "ogg", "opus", "flac", "caf", "aiff", "aif"
    ]

    public static func playableURL(
        for cachedURL: URL,
        filename: String?,
        mimeType: String?
    ) -> URL {
        let existingExt = cachedURL.pathExtension.lowercased()
        if knownPlayableExtensions.contains(existingExt) {
            return cachedURL
        }
        let ext = inferredExtension(filename: filename, mimeType: mimeType)
        guard !ext.isEmpty else { return cachedURL }

        let fullPath = cachedURL.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(fullPath.utf8))
        let pathHash = digest.prefix(16).map { String(format: "%02x", $0) }.joined()

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-av-cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let linkURL = dir.appendingPathComponent("\(pathHash).\(ext)")
        let fm = FileManager.default
        if fm.fileExists(atPath: linkURL.path) {
            if let existingDest = try? fm.destinationOfSymbolicLink(atPath: linkURL.path),
               URL(fileURLWithPath: existingDest).standardizedFileURL.path == fullPath
            {
                return linkURL
            }
            try? fm.removeItem(at: linkURL)
        }
        do {
            try fm.createSymbolicLink(at: linkURL, withDestinationURL: URL(fileURLWithPath: fullPath))
            return linkURL
        } catch {
            return cachedURL
        }
    }

    static func inferredExtension(filename: String?, mimeType: String?) -> String {
        if let filename, !filename.isEmpty {
            let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
            if knownPlayableExtensions.contains(ext) {
                return ext
            }
        }
        let mime = (mimeType ?? "").lowercased().split(separator: ";").first.map(String.init) ?? ""
        switch mime {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-m4v": return "m4v"
        case "video/webm": return "webm"
        case "audio/mp4", "audio/x-m4a", "audio/m4a": return "m4a"
        case "audio/aac": return "aac"
        case "audio/mpeg", "audio/mp3": return "mp3"
        case "audio/wav", "audio/x-wav": return "wav"
        case "audio/ogg", "audio/opus": return "ogg"
        case "audio/flac": return "flac"
        default: return ""
        }
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

/// Inline `AVKit` video player card for `video/*` message attachments.
public struct InlineVideoPlayerView: View {
    public let mxcUri: String
    public let filename: String?
    public let mimeType: String?
    public let store: MessengerStore

    @State private var player: AVPlayer?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0
    @State private var isViewActive: Bool = true
    @State private var isLoading: Bool = false
    @State private var loadFailed: Bool = false
    @State private var resolvedLocalURL: URL?

    public init(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        store: MessengerStore
    ) {
        self.mxcUri = mxcUri
        self.filename = filename
        self.mimeType = mimeType
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let player {
                VideoPlayer(player: player)
                    .frame(width: 360, height: 210)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                    )
            } else {
                Button {
                    startLoadAndPlay()
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 320, height: 180)
                        VStack(spacing: 8) {
                            if isLoading {
                                let progress = store.activeDownloadProgress(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil)
                                if let fraction = progress?.fractionCompleted {
                                    ProgressView(value: fraction)
                                        .progressViewStyle(.linear)
                                        .frame(width: 140)
                                    Text("Downloading \(Int((fraction * 100).rounded()))%")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    ProgressView()
                                        .controlSize(.regular)
                                    Text("Loading video…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Button("Cancel") {
                                    cancelLoading()
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            } else {
                                Image(systemName: loadFailed ? "exclamationmark.triangle.fill" : "play.circle.fill")
                                    .font(.system(size: 40))
                                    .foregroundStyle(loadFailed ? Color.orange : Color.accentColor)
                                Text(loadFailed ? "Failed to load — Click to retry" : (filename ?? "Play Video"))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 12)
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            if let filename, !filename.isEmpty, player != nil {
                HStack(spacing: 6) {
                    Image(systemName: "film")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(filename)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .onAppear {
            isViewActive = true
        }
        .onDisappear {
            isViewActive = false
            teardownPlayer()
        }
        .onChange(of: mxcUri) { _, _ in
            teardownPlayer()
        }
        .onChange(of: store.sessionEpoch) { _, _ in
            teardownPlayer()
        }
    }

    private func startLoadAndPlay() {
        guard !isLoading else { return }
        loadTask?.cancel()
        loadGeneration &+= 1
        let myGen = loadGeneration
        let targetUri = mxcUri
        let capturedEpoch = store.sessionEpoch
        isLoading = true
        loadFailed = false
        loadTask = Task { @MainActor in
            defer {
                if self.loadGeneration == myGen {
                    self.isLoading = false
                    self.loadTask = nil
                }
            }
            let cached = store.cachedMediaURL(mxcUri: targetUri, thumbWidth: nil, thumbHeight: nil)
            let url: URL?
            if let cached {
                url = cached
            } else {
                url = await store.resolveMediaURL(mxcUri: targetUri, thumbWidth: nil, thumbHeight: nil)
            }
            guard !Task.isCancelled,
                  self.isViewActive,
                  self.loadGeneration == myGen,
                  self.mxcUri == targetUri,
                  self.store.sessionEpoch == capturedEpoch
            else {
                return
            }
            guard let url else {
                loadFailed = true
                return
            }
            resolvedLocalURL = url
            let playable = AVPlayableFileResolver.playableURL(
                for: url,
                filename: filename,
                mimeType: mimeType
            )
            let newPlayer = AVPlayer(url: playable)
            player = newPlayer
            newPlayer.play()
        }
    }

    private func cancelLoading() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        let uri = mxcUri
        Task {
            await store.cancelMediaDownload(mxcUri: uri, thumbWidth: nil, thumbHeight: nil)
        }
    }

    private func teardownPlayer() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isLoading = false
    }
}

/// Inline Telegram-style audio / voice-note player with play/pause, scrubber, and duration.
public struct InlineAudioPlayerView: View {
    public let mxcUri: String
    public let filename: String?
    public let mimeType: String?
    public let isVoiceNote: Bool
    public let store: MessengerStore

    @State private var player: AVPlayer?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0
    @State private var isViewActive: Bool = true
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var isLoading: Bool = false
    @State private var loadFailed: Bool = false
    @State private var isPlaying: Bool = false
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing: Bool = false

    public init(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        isVoiceNote: Bool,
        store: MessengerStore
    ) {
        self.mxcUri = mxcUri
        self.filename = filename
        self.mimeType = mimeType
        self.isVoiceNote = isVoiceNote
        self.store = store
    }

    public var body: some View {
        HStack(spacing: 10) {
            Button {
                if isLoading {
                    cancelLoading()
                } else {
                    startTogglePlayback()
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 34, height: 34)
                    if isLoading {
                        let progress = store.activeDownloadProgress(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil)
                        if let fraction = progress?.fractionCompleted {
                            Circle()
                                .trim(from: 0, to: fraction)
                                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 26, height: 26)
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                    } else {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(x: isPlaying ? 0 : 1)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(isLoading ? "Cancel download" : (isPlaying ? "Pause" : "Play"))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: isVoiceNote ? "waveform" : "music.note")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(loadFailed ? "Failed to load audio" : (filename ?? (isVoiceNote ? "Voice Note" : "Audio")))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(loadFailed ? .red : .primary)
                        .lineLimit(1)
                }

                Slider(
                    value: Binding(
                        get: { duration > 0 ? min(currentTime, duration) : 0 },
                        set: { newVal in
                            currentTime = newVal
                            if let player {
                                let cmTime = CMTime(seconds: newVal, preferredTimescale: 600)
                                player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
                            }
                        }
                    ),
                    in: 0...max(duration, 1),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                    }
                )
                .controlSize(.mini)
                .disabled(player == nil || duration <= 0)

                HStack {
                    Text(AVPlayableFileResolver.formatDuration(currentTime))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if duration > 0 {
                        Text(AVPlayableFileResolver.formatDuration(duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    } else if let mimeType, !mimeType.isEmpty {
                        Text(mimeType)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(width: 220)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onAppear {
            isViewActive = true
        }
        .onDisappear {
            isViewActive = false
            teardownPlayer()
        }
        .onChange(of: mxcUri) { _, _ in
            teardownPlayer()
        }
        .onChange(of: store.sessionEpoch) { _, _ in
            teardownPlayer()
        }
    }

    private func cancelLoading() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        let uri = mxcUri
        Task {
            await store.cancelMediaDownload(mxcUri: uri, thumbWidth: nil, thumbHeight: nil)
        }
    }

    private func startTogglePlayback() {
        if let player {
            if isPlaying {
                player.pause()
                isPlaying = false
            } else {
                Task { @MainActor in
                    if duration > 0 && currentTime >= duration - 0.05 {
                        await player.seek(to: .zero)
                        currentTime = 0
                    }
                    guard self.player === player, self.isViewActive else { return }
                    player.play()
                    isPlaying = true
                }
            }
            return
        }

        guard !isLoading else { return }
        loadTask?.cancel()
        loadGeneration &+= 1
        let myGen = loadGeneration
        let targetUri = mxcUri
        let capturedEpoch = store.sessionEpoch
        isLoading = true
        loadFailed = false
        loadTask = Task { @MainActor in
            defer {
                if self.loadGeneration == myGen {
                    self.isLoading = false
                    self.loadTask = nil
                }
            }
            let cached = store.cachedMediaURL(mxcUri: targetUri, thumbWidth: nil, thumbHeight: nil)
            let url: URL?
            if let cached {
                url = cached
            } else {
                url = await store.resolveMediaURL(mxcUri: targetUri, thumbWidth: nil, thumbHeight: nil)
            }
            guard !Task.isCancelled,
                  self.isViewActive,
                  self.loadGeneration == myGen,
                  self.mxcUri == targetUri,
                  self.store.sessionEpoch == capturedEpoch
            else {
                return
            }
            guard let url else {
                loadFailed = true
                return
            }
            let playable = AVPlayableFileResolver.playableURL(
                for: url,
                filename: filename,
                mimeType: mimeType
            )
            let asset = AVURLAsset(url: playable)
            let loadedDuration = try? await asset.load(.duration)
            guard !Task.isCancelled,
                  self.isViewActive,
                  self.loadGeneration == myGen,
                  self.mxcUri == targetUri,
                  self.store.sessionEpoch == capturedEpoch
            else {
                return
            }
            if let loadedDuration, loadedDuration.seconds.isFinite && loadedDuration.seconds > 0 {
                duration = loadedDuration.seconds
            }
            let item = AVPlayerItem(asset: asset)
            let newPlayer = AVPlayer(playerItem: item)
            let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
            timeObserverToken = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
                Task { @MainActor in
                    guard self.player === newPlayer, self.loadGeneration == myGen else { return }
                    if !isScrubbing && time.seconds.isFinite {
                        currentTime = time.seconds
                    }
                    if duration <= 0,
                       let itemDur = newPlayer.currentItem?.duration.seconds,
                       itemDur.isFinite && itemDur > 0
                    {
                        duration = itemDur
                    }
                }
            }
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    guard self.player === newPlayer, self.loadGeneration == myGen else { return }
                    isPlaying = false
                    currentTime = duration
                }
            }
            player = newPlayer
            newPlayer.play()
            isPlaying = true
        }
    }

    private func teardownPlayer() {
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        if let token = timeObserverToken, let player {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        isLoading = false
        currentTime = 0
        duration = 0
    }
}
