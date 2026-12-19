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

public enum AttachmentSaveError: LocalizedError, Sendable {
    case downloadFailed

    public var errorDescription: String? {
        switch self {
        case .downloadFailed:
            return "Failed to download attachment"
        }
    }
}

/// Pure, unit-testable helper for opening and saving cached Matrix file attachments with their
/// real filename and extension (since Rust's media cache stores files under opaque UUID keys).
public enum AttachmentFileActions {
    /// Sanitizes an untrusted attachment filename so it is safe as a single path component.
    public static func sanitizedFilename(_ raw: String?, fallbackMimeType: String? = nil) -> String {
        let trimmed = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        let cleaned = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if !cleaned.isEmpty {
            return trimmed
        }
        let ext = fallbackExtension(forMimeType: fallbackMimeType)
        return ext.isEmpty ? "attachment" : "attachment.\(ext)"
    }

    private static func fallbackExtension(forMimeType mimeType: String?) -> String {
        switch (mimeType ?? "").lowercased().split(separator: ";").first.map(String.init) ?? "" {
        case "application/pdf": return "pdf"
        case "application/vnd.openxmlformats-officedocument.presentationml.presentation": return "pptx"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": return "docx"
        case "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": return "xlsx"
        case "application/zip": return "zip"
        case "text/plain": return "txt"
        case "text/csv": return "csv"
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/webp": return "webp"
        default: return ""
        }
    }

    /// Root temp directory for deterministic macOS `openAttachment` staged copies, scoped per
    /// `MessengerStore` instance so signing out of one running client never deletes another
    /// client's staged files.
    public static func stagedOpenRootDirectory(scopeId: String = "default") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-open-\(scopeId)", isDirectory: true)
    }

    /// Root temp directory for ephemeral Save As / iOS share-sheet copies, scoped per instance.
    private static func ephemeralOpenRootDirectory(scopeId: String = "default") -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-open-ephemeral-\(scopeId)", isDirectory: true)
    }

    private static let originalDigestSidecarName = ".alkemio-sha256"

    private static func sha256Hex(of fileURL: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 65_536)) ?? nil
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Removes unmodified staged copies under `root` while preserving any file whose current
    /// SHA-256 differs from its `.alkemio-sha256` sidecar (i.e. externally edited by the user).
    private static func sweepStagedRootPreservingEdits(_ root: URL, fm: FileManager) {
        guard fm.fileExists(atPath: root.path) else { return }
        guard let subdirs = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }
        for subdir in subdirs {
            let isDir = (try? subdir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else {
                try? fm.removeItem(at: subdir)
                continue
            }
            let sidecarURL = subdir.appendingPathComponent(originalDigestSidecarName)
            let expectedDigest = (try? String(contentsOf: sidecarURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let files = try? fm.contentsOfDirectory(
                at: subdir,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            var preservedEditedFile = false
            for file in files {
                if let expectedDigest, !expectedDigest.isEmpty,
                   let currentDigest = sha256Hex(of: file),
                   currentDigest != expectedDigest
                {
                    preservedEditedFile = true
                    continue
                }
                try? fm.removeItem(at: file)
            }
            if !preservedEditedFile {
                try? fm.removeItem(at: subdir)
            }
        }
        if let remaining = try? fm.contentsOfDirectory(atPath: root.path), remaining.isEmpty {
            try? fm.removeItem(at: root)
        }
    }

    /// Sweeps unmodified staged attachment copies for a single `MessengerStore` instance on
    /// session teardown / sign-out / quit while preserving any copy the user externally modified
    /// in place (whose SHA-256 differs from `.alkemio-sha256`), never touching other live clients.
    public static func cleanupStagedOpenFiles(scopeId: String) {
        let fm = FileManager()
        sweepStagedRootPreservingEdits(stagedOpenRootDirectory(scopeId: scopeId), fm: fm)
        try? fm.removeItem(at: ephemeralOpenRootDirectory(scopeId: scopeId))
    }

    /// Sweeps orphaned `alkemio-open-pid<pid>-*` / `alkemio-open-ephemeral-pid<pid>-*` staging
    /// directories left behind by dead processes (`kill(pid, 0) != 0 && errno == ESRCH`), as well
    /// as legacy pre-PID directories (`alkemio-open`, `alkemio-open-ephemeral`, and UUID-only
    /// `alkemio-open-<UUID>` / `alkemio-open-ephemeral-<UUID>`), preserving any externally edited
    /// files and never touching live peer processes.
    public static func cleanupOrphanedDeadProcessStagingDirs(
        in baseDirectory: URL = FileManager.default.temporaryDirectory,
        isProcessAlive: (pid_t) -> Bool = { pid in
            kill(pid, 0) == 0 || errno != ESRCH
        }
    ) {
        let fm = FileManager()
        guard let entries = try? fm.contentsOfDirectory(
            at: baseDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            if name == "alkemio-open" {
                sweepStagedRootPreservingEdits(entry, fm: fm)
                continue
            }
            if name == "alkemio-open-ephemeral" {
                try? fm.removeItem(at: entry)
                continue
            }
            let isEphemeral: Bool
            let suffix: Substring
            if name.hasPrefix("alkemio-open-ephemeral-") {
                isEphemeral = true
                suffix = name.dropFirst("alkemio-open-ephemeral-".count)
            } else if name.hasPrefix("alkemio-open-") {
                isEphemeral = false
                suffix = name.dropFirst("alkemio-open-".count)
            } else {
                continue
            }

            let shouldSweep: Bool
            if suffix.hasPrefix("pid") {
                let pidPart = suffix.dropFirst("pid".count)
                if let dashIdx = pidPart.firstIndex(of: "-"),
                   let pid = pid_t(pidPart[..<dashIdx]),
                   pid > 0
                {
                    shouldSweep = !isProcessAlive(pid)
                } else {
                    shouldSweep = false
                }
            } else if UUID(uuidString: String(suffix)) != nil {
                // Legacy pre-PID UUID-scoped staging directory from an earlier build.
                shouldSweep = true
            } else {
                shouldSweep = false
            }

            guard shouldSweep else { continue }
            if isEphemeral {
                try? fm.removeItem(at: entry)
            } else {
                sweepStagedRootPreservingEdits(entry, fm: fm)
            }
        }
    }

    private static func copyReadOnly(from cachedURL: URL, to dest: URL, in dir: URL) throws {
        let fm = FileManager.default
        let originalDigest = sha256Hex(of: cachedURL)
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: cachedURL, to: tmp)
            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o444))], ofItemAtPath: tmp.path)
            try fm.moveItem(at: tmp, to: dest)
            if let originalDigest {
                let sidecarURL = dir.appendingPathComponent(originalDigestSidecarName)
                try? originalDigest.write(to: sidecarURL, atomically: true, encoding: .utf8)
            }
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Stages an isolated read-only (`0o444`) copy in a dedicated temp directory with the
    /// attachment's real filename so external apps (Preview, PowerPoint, Keynote, etc.) open it
    /// with the proper title and in-place edits in external apps can never mutate Messenger's
    /// cached original.
    ///
    /// When `contentKey` is provided (e.g. `mxcUri` for macOS open), stages into a deterministic
    /// per-content-key subdirectory under `stagedOpenRootDirectory(scopeId:)` and reuses an
    /// existing regular file (at `<hash>/<safeName>` or any `<hash>-*/<safeName>` fallback) ONLY
    /// when its bytes match `cachedURL` (`contentsEqual`). If the deterministic copy was modified
    /// externally and no matching fallback exists yet, preserves the edited file untouched and
    /// stages the original into a fresh non-colliding sibling directory.
    public static func stageOpenableCopy(
        cachedURL: URL,
        filename: String?,
        mimeType: String?,
        contentKey: String? = nil,
        scopeId: String = "default"
    ) throws -> URL {
        let fm = FileManager.default
        let safeName = sanitizedFilename(filename, fallbackMimeType: mimeType)
        if let contentKey, !contentKey.isEmpty {
            let digest = SHA256.hash(data: Data("\(contentKey)|\(safeName)".utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            let root = stagedOpenRootDirectory(scopeId: scopeId)
            let dir = root.appendingPathComponent(hex, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent(safeName)
            if fm.fileExists(atPath: dest.path) {
                if let existingAttrs = try? fm.attributesOfItem(atPath: dest.path),
                   (existingAttrs[.type] as? FileAttributeType) == .typeRegular,
                   fm.contentsEqual(atPath: dest.path, andPath: cachedURL.path)
                {
                    return dest
                }
                // Check existing `<hash>-*` fallback directories before allocating a new UUID dir.
                let fallbackPrefix = "\(hex)-"
                if let siblings = try? fm.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) {
                    for sibling in siblings
                        where sibling.lastPathComponent.hasPrefix(fallbackPrefix)
                    {
                        let candidate = root
                            .appendingPathComponent(sibling.lastPathComponent, isDirectory: true)
                            .appendingPathComponent(safeName)
                        if fm.fileExists(atPath: candidate.path),
                           let candAttrs = try? fm.attributesOfItem(atPath: candidate.path),
                           (candAttrs[.type] as? FileAttributeType) == .typeRegular,
                           fm.contentsEqual(atPath: candidate.path, andPath: cachedURL.path)
                        {
                            return candidate
                        }
                    }
                }
                // External modification or non-regular entry at deterministic path with no matching
                // fallback yet: preserve it untouched and stage original bytes into a fresh dir.
                let fallbackDir = root.appendingPathComponent("\(hex)-\(UUID().uuidString)", isDirectory: true)
                try fm.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
                let fallbackDest = fallbackDir.appendingPathComponent(safeName)
                try copyReadOnly(from: cachedURL, to: fallbackDest, in: fallbackDir)
                return fallbackDest
            }
            try copyReadOnly(from: cachedURL, to: dest, in: dir)
            return dest
        }
        let dir = ephemeralOpenRootDirectory(scopeId: scopeId)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(safeName)
        try fm.copyItem(at: cachedURL, to: dest)
        return dest
    }

    #if os(macOS)
    /// Opens a staged attachment copy on macOS, immediately removing its staged directory if
    /// `opener` returns `false` so failed launches never leave copies behind on disk.
    @discardableResult
    public static func openStagedFileOnMac(
        _ fileURL: URL,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) -> Bool {
        if opener(fileURL) {
            return true
        }
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
        return false
    }
    #endif

    /// Returns true if an error represents a missing source file (`ENOENT`), e.g. when LRU cache
    /// eviction unlinked a cached media file right before staging.
    public static func isFileMissingError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileReadNoSuchFileError {
            return true
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT) {
            return true
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFileMissingError(underlying)
        }
        return false
    }

    /// Resolves `mxcUri` and stages an isolated temp copy, retrying `resolveMediaURL` once if
    /// concurrent LRU cache eviction unlinked the cached file before the copy completed.
    @MainActor
    public static func resolveAndStageCopy(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        store: MessengerStore,
        reuseByContentKey: Bool = true
    ) async throws -> URL? {
        let capturedEpoch = store.sessionEpoch
        var forceResolve = false
        for attempt in 0..<2 {
            let localURL: URL?
            if !forceResolve,
               let cached = store.cachedMediaURL(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil)
            {
                localURL = cached
            } else {
                localURL = await store.resolveMediaURL(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil)
            }
            guard store.sessionEpoch == capturedEpoch else { return nil }
            guard let localURL else { return nil }
            do {
                return try stageOpenableCopy(
                    cachedURL: localURL,
                    filename: filename,
                    mimeType: mimeType,
                    contentKey: reuseByContentKey ? mxcUri : nil,
                    scopeId: store.stagingScopeId
                )
            } catch {
                if attempt == 0 && isFileMissingError(error) {
                    forceResolve = true
                    continue
                }
                throw error
            }
        }
        return nil
    }

    #if os(macOS)
    @MainActor
    public static func saveAttachmentWithPanel(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        store: MessengerStore
    ) async throws -> Bool {
        let capturedEpoch = store.sessionEpoch
        guard let stagedURL = try await resolveAndStageCopy(
            mxcUri: mxcUri,
            filename: filename,
            mimeType: mimeType,
            store: store,
            reuseByContentKey: false
        ) else {
            guard store.sessionEpoch == capturedEpoch else { return false }
            throw AttachmentSaveError.downloadFailed
        }
        defer {
            try? FileManager.default.removeItem(at: stagedURL.deletingLastPathComponent())
        }
        guard store.sessionEpoch == capturedEpoch else { return false }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = sanitizedFilename(filename, fallbackMimeType: mimeType)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else {
            return false
        }
        try MediaLightboxView.saveImageAtomically(from: stagedURL, to: dest)
        return true
    }
    #elseif canImport(UIKit)
    @MainActor
    public static func presentFileOnIOS(_ fileURL: URL) -> Bool {
        let stagedDir = fileURL.deletingLastPathComponent()
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
              let rootVC = scene.windows.first(where: \.isKeyWindow)?.rootViewController
                ?? scene.windows.first?.rootViewController,
              rootVC.viewIfLoaded?.window != nil,
              !rootVC.isBeingDismissed,
              rootVC.presentedViewController == nil
        else {
            try? FileManager.default.removeItem(at: stagedDir)
            return false
        }
        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        activityVC.completionWithItemsHandler = { _, _, _, _ in
            try? FileManager.default.removeItem(at: stagedDir)
        }
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = rootVC.view
            popover.sourceRect = CGRect(
                x: rootVC.view.bounds.midX,
                y: rootVC.view.bounds.midY,
                width: 1,
                height: 1
            )
            popover.permittedArrowDirections = []
        }
        rootVC.present(activityVC, animated: true)
        return true
    }
    #endif
}

/// Interactive file attachment card (`.pptx`, `.pdf`, `.docx`, `.zip`, etc.):
/// click to download and open with the system default app, or click **Save As…** to save to disk.
public struct FileAttachmentCardView: View {
    public let mxcUri: String
    public let filename: String?
    public let mimeType: String?
    public let store: MessengerStore

    @State private var isOpening: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusError: String?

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

    private var displayName: String {
        let trimmed = (filename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Attachment" : trimmed
    }

    private var subtitle: String {
        if let statusError { return statusError }
        if isOpening { return "Opening…" }
        if isSaving { return "Saving…" }
        let ext = (displayName as NSString).pathExtension.uppercased()
        if !ext.isEmpty {
            return "\(ext) file · Click to open"
        }
        let mime = (mimeType ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return mime.isEmpty ? "Click to open" : mime
    }

    public var body: some View {
        HStack(spacing: 10) {
            Button {
                openAttachment()
            } label: {
                HStack(spacing: 8) {
                    ZStack {
                        if isOpening {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "doc.fill")
                                .font(.title3)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(width: 24, height: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(statusError == nil ? Color.secondary : Color.red)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isOpening || isSaving)
            .help("Download and open \(displayName)")

            #if os(macOS)
            Button {
                saveAttachmentAs()
            } label: {
                if isSaving {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 24, height: 24)
                } else {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
            }
            .buttonStyle(.plain)
            .disabled(isOpening || isSaving)
            .help("Save As…")
            #endif
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func openAttachment() {
        guard !isOpening, !isSaving else { return }
        statusError = nil
        isOpening = true
        let capturedEpoch = store.sessionEpoch
        let targetUri = mxcUri
        Task { @MainActor in
            defer { isOpening = false }
            do {
                #if os(macOS)
                guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                    mxcUri: targetUri,
                    filename: filename,
                    mimeType: mimeType,
                    store: store,
                    reuseByContentKey: true
                ) else {
                    if store.sessionEpoch == capturedEpoch {
                        statusError = "Download failed"
                    }
                    return
                }
                if !AttachmentFileActions.openStagedFileOnMac(openURL) {
                    statusError = "Unable to open file"
                }
                #elseif canImport(UIKit)
                guard let openURL = try await AttachmentFileActions.resolveAndStageCopy(
                    mxcUri: targetUri,
                    filename: filename,
                    mimeType: mimeType,
                    store: store,
                    reuseByContentKey: false
                ) else {
                    if store.sessionEpoch == capturedEpoch {
                        statusError = "Download failed"
                    }
                    return
                }
                if !AttachmentFileActions.presentFileOnIOS(openURL) {
                    statusError = "Unable to open file"
                }
                #endif
            } catch {
                if store.sessionEpoch == capturedEpoch {
                    statusError = "Unable to open file"
                }
            }
        }
    }

    #if os(macOS)
    private func saveAttachmentAs() {
        guard !isOpening, !isSaving else { return }
        statusError = nil
        isSaving = true
        let capturedEpoch = store.sessionEpoch
        let targetUri = mxcUri
        Task { @MainActor in
            defer { isSaving = false }
            do {
                _ = try await AttachmentFileActions.saveAttachmentWithPanel(
                    mxcUri: targetUri,
                    filename: filename,
                    mimeType: mimeType,
                    store: store
                )
            } catch {
                if store.sessionEpoch == capturedEpoch {
                    statusError = "Save failed: \(error.localizedDescription)"
                }
            }
        }
    }
    #endif
}
