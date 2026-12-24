import AVFoundation
import AVKit
import CryptoKit
import Foundation
import OSLog
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

private let mediaPlaybackLogger = Logger(subsystem: "io.alkem.messenger", category: "media")

/// Pure, unit-testable policy gating iOS `AVAudioSession` playback category changes so playing a
/// video or voice clip mid-call never tears down LiveKit's `.playAndRecord` voice processing.
public enum AudioSessionPlaybackPolicy {
    public static let playAndRecordCategoryRawValue: String = {
        #if os(iOS)
        return AVAudioSession.Category.playAndRecord.rawValue
        #else
        return "AVAudioSessionCategoryPlayAndRecord"
        #endif
    }()

    public static func shouldConfigurePlaybackSession(
        isCallActive: Bool,
        currentCategoryRawValue: String?
    ) -> Bool {
        if isCallActive { return false }
        if currentCategoryRawValue == playAndRecordCategoryRawValue { return false }
        return true
    }

    public static func shouldDeactivatePlaybackSession(
        isCallActive: Bool,
        currentCategoryRawValue: String?
    ) -> Bool {
        shouldConfigurePlaybackSession(
            isCallActive: isCallActive,
            currentCategoryRawValue: currentCategoryRawValue
        )
    }
}

/// Thread-safe reference counter for active inline/lightbox playback sessions so a scrolling-away
/// paused video cell never deactivates `AVAudioSession` while another voice note or video plays.
public final class PlaybackAudioSessionRefCounter: @unchecked Sendable {
    public static let shared = PlaybackAudioSessionRefCounter()
    private let lock = NSLock()
    private var activeCount: Int = 0

    public init() {}

    @discardableResult
    public func retainPlayback() -> Int {
        lock.lock()
        defer { lock.unlock() }
        activeCount += 1
        return activeCount
    }

    /// Decrements the active playback count and returns `true` ONLY when it transitions to `0`.
    public func releasePlayback() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeCount > 0 else { return false }
        activeCount -= 1
        return activeCount == 0
    }

    /// Re-checks whether no playback lease is currently held (used inside the serialized
    /// audio-session queue before calling `setActive(false)` so an A->B handoff never deactivates
    /// the session out from under player B).
    public func shouldDeactivateNow() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeCount == 0
    }

    public var currentActiveCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeCount
    }
}

private let playbackAudioSessionQueue = DispatchQueue(
    label: "io.alkem.messenger.playback-audio-session",
    qos: .userInitiated
)

/// Per-player balanced audio-session lease so pause/resume and scroll-away teardown can never
/// leak a retain count or double-release another active player's playback session.
public struct AudioSessionPlaybackLease: Equatable, Sendable {
    public private(set) var holdsRetain: Bool = false

    public init() {}

    @discardableResult
    public mutating func acquire(
        isCallActive: Bool,
        currentCategoryRawValue: String?,
        counter: PlaybackAudioSessionRefCounter = .shared
    ) -> Bool {
        guard !holdsRetain,
              AudioSessionPlaybackPolicy.shouldConfigurePlaybackSession(
                  isCallActive: isCallActive,
                  currentCategoryRawValue: currentCategoryRawValue
              )
        else { return false }
        _ = counter.retainPlayback()
        holdsRetain = true
        return true
    }

    @discardableResult
    public mutating func release(
        isCallActive: Bool,
        currentCategoryRawValue: String?,
        counter: PlaybackAudioSessionRefCounter = .shared
    ) -> Bool {
        guard holdsRetain else { return false }
        holdsRetain = false
        let droppedToZero = counter.releasePlayback()
        guard droppedToZero,
              AudioSessionPlaybackPolicy.shouldDeactivatePlaybackSession(
                  isCallActive: isCallActive,
                  currentCategoryRawValue: currentCategoryRawValue
              )
        else { return false }
        return true
    }
}

/// Configures the iOS `AVAudioSession` for `.playback` using a balanced per-player lease,
/// serialized on `playbackAudioSessionQueue` so rapid A->B player handoffs never race.
func acquireIOSPlaybackAudioSession(
    lease: inout AudioSessionPlaybackLease,
    isVideo: Bool,
    isCallActive: Bool = false
) {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    guard lease.acquire(
        isCallActive: isCallActive,
        currentCategoryRawValue: session.category.rawValue
    ) else { return }
    playbackAudioSessionQueue.async {
        guard PlaybackAudioSessionRefCounter.shared.currentActiveCount > 0 else { return }
        let bgSession = AVAudioSession.sharedInstance()
        guard AudioSessionPlaybackPolicy.shouldConfigurePlaybackSession(
            isCallActive: false,
            currentCategoryRawValue: bgSession.category.rawValue
        ) else { return }
        do {
            try bgSession.setCategory(.playback, mode: isVideo ? .moviePlayback : .default)
            try bgSession.setActive(true)
        } catch {
            mediaPlaybackLogger.error("AVAudioSession playback activation failed: \(error.localizedDescription, privacy: .public)")
        }
    }
    #endif
}

/// Releases the per-player playback lease and deactivates `AVAudioSession` on the same serial queue
/// ONLY if the count is STILL `0` when the block executes and no call is active.
func releaseIOSPlaybackAudioSessionAsync(
    lease: inout AudioSessionPlaybackLease,
    isCallActive: Bool = false
) {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    let droppedToZero = lease.release(
        isCallActive: isCallActive,
        currentCategoryRawValue: session.category.rawValue
    )
    guard droppedToZero else { return }
    playbackAudioSessionQueue.async {
        guard PlaybackAudioSessionRefCounter.shared.shouldDeactivateNow() else { return }
        let bgSession = AVAudioSession.sharedInstance()
        guard AudioSessionPlaybackPolicy.shouldDeactivatePlaybackSession(
            isCallActive: false,
            currentCategoryRawValue: bgSession.category.rawValue
        ) else { return }
        try? bgSession.setActive(false, options: .notifyOthersOnDeactivation)
    }
    #endif
}

/// Pure, unit-testable state machine for inline video playback controls (time, scrubbing,
/// end-of-playback restart, and mute state).
public struct InlineVideoPlaybackState: Equatable, Sendable {
    public var currentTime: Double
    public var duration: Double
    public var isPlaying: Bool
    public var isMuted: Bool
    public var didReachEnd: Bool

    public init(
        currentTime: Double = 0,
        duration: Double = 0,
        isPlaying: Bool = false,
        isMuted: Bool = false,
        didReachEnd: Bool = false
    ) {
        self.currentTime = max(0, currentTime.isFinite ? currentTime : 0)
        self.duration = max(0, duration.isFinite ? duration : 0)
        self.isPlaying = isPlaying
        self.isMuted = isMuted
        self.didReachEnd = didReachEnd
    }

    public var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(currentTime / duration, 0), 1)
    }

    public mutating func updateTime(_ seconds: Double, duration newDuration: Double? = nil) {
        if let newDuration, newDuration.isFinite && newDuration > 0 {
            duration = newDuration
        }
        if seconds.isFinite && seconds >= 0 {
            currentTime = duration > 0 ? min(seconds, duration) : seconds
        }
        if duration > 0 && currentTime < duration - 0.2 {
            didReachEnd = false
        }
    }

    public mutating func markReachedEnd() {
        isPlaying = false
        didReachEnd = true
        if duration > 0 {
            currentTime = duration
        }
    }

    /// Returns the target seek time (in seconds) if playback should restart from the beginning
    /// before resuming, or `nil` for an ordinary resume/pause toggle.
    public mutating func togglePlayPause() -> Double? {
        if isPlaying {
            isPlaying = false
            return nil
        }
        isPlaying = true
        if didReachEnd || (duration > 0 && currentTime >= duration - 0.1) {
            didReachEnd = false
            currentTime = 0
            return 0
        }
        return nil
    }

    public mutating func seek(toFraction fraction: Double) -> Double {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        let target = duration > 0 ? clamped * duration : 0
        currentTime = target
        didReachEnd = duration > 0 && target >= duration - 0.05
        return target
    }

    public var formattedTimeLabel: String {
        let cur = AVPlayableFileResolver.formatDuration(currentTime)
        if duration > 0 {
            return "\(cur) / \(AVPlayableFileResolver.formatDuration(duration))"
        }
        return cur
    }
}

/// Ensures an `AVPlayer`-compatible file extension on Rust-cached media files (which may be stored
/// by content hash without an extension) by materializing a real non-symlink path via O(1) APFS
/// hard link (with atomic copy fallback) so iOS `mediaserverd` preserves the extension and sandbox
/// access.
public enum AVPlayableFileResolver {
    private static let knownPlayableExtensions: Set<String> = [
        "mp4", "mov", "m4v", "webm", "mkv", "avi", "3gp",
        "m4a", "mp3", "aac", "wav", "ogg", "opus", "flac", "caf", "aiff", "aif"
    ]
    private static let orphanPruneQueue = DispatchQueue(label: "io.alkem.messenger.av-cache-prune", qos: .utility)
    private nonisolated(unsafe) static var didScheduleInitialOrphanPrune = false

    /// Prunes orphaned hard links in `alkemio-av-cache` whose POSIX link count (`st_nlink`) has
    /// dropped to `1` (meaning the original source file in Rust's LRU cache was evicted), as well
    /// as any stale `.part` temp files or symlinks.
    @discardableResult
    public static func pruneOrphanedHardLinks(in directory: URL? = nil) -> Int {
        let fm = FileManager.default
        let dir = directory ?? fm.temporaryDirectory
            .appendingPathComponent("alkemio-av-cache", isDirectory: true)
        guard let entries = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return 0
        }
        var removed = 0
        let nowSecs = Int(Date().timeIntervalSince1970)
        for entry in entries {
            var st = stat()
            guard lstat(entry.path, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                if (try? fm.removeItem(at: entry)) != nil {
                    removed += 1
                }
                continue
            }
            if entry.pathExtension == "part" {
                // Skip fresh `.part` files (< 60 s old) so an in-flight atomic copy is never deleted.
                if nowSecs - Int(st.st_mtimespec.tv_sec) >= 60,
                   (try? fm.removeItem(at: entry)) != nil
                {
                    removed += 1
                }
                continue
            }
            if mode == S_IFREG && st.st_nlink <= 1 {
                if (try? fm.removeItem(at: entry)) != nil {
                    removed += 1
                }
            }
        }
        return removed
    }

    private static func scheduleInitialOrphanPruneIfNeeded() {
        orphanPruneQueue.async {
            guard !didScheduleInitialOrphanPrune else { return }
            didScheduleInitialOrphanPrune = true
            _ = pruneOrphanedHardLinks()
        }
    }

    /// Inspects the first 16 magic bytes of `url` to identify the actual container format.
    /// Useful when cached files lack an extension or when a QuickTime `.mov` (`ftypqt  `) is
    /// mislabeled as `video/mp4` (iOS `AVURLAsset` is stricter than macOS about extension/container
    /// mismatches).
    public static func sniffedExtension(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16), data.count >= 4 else { return nil }
        let bytes = [UInt8](data)

        // EBML header (WebM / Matroska)
        if bytes[0] == 0x1A && bytes[1] == 0x45 && bytes[2] == 0xDF && bytes[3] == 0xA3 {
            return "webm"
        }

        // ISO-BMFF `ftyp` box at bytes 4..<8 with major brand at bytes 8..<12
        if bytes.count >= 12,
           bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70
        {
            let brand = String(bytes: bytes[8..<12], encoding: .ascii) ?? ""
            switch brand {
            case "qt  ":
                return "mov"
            case "M4V ":
                return "m4v"
            case "M4A ":
                return "m4a"
            case "isom", "mp41", "mp42", "avc1", "iso2", "mp71", "dash":
                return "mp4"
            default:
                if brand.lowercased().hasPrefix("3gp") {
                    return "3gp"
                }
            }
        }

        return nil
    }

    public static func playableURL(
        for cachedURL: URL,
        filename: String?,
        mimeType: String?
    ) -> URL {
        let fm = FileManager.default
        let srcURL = cachedURL.standardizedFileURL
        let fullPath = srcURL.path
        let sniffed = sniffedExtension(at: srcURL)
        let existingExt = srcURL.pathExtension.lowercased()
        let srcAttrs = try? fm.attributesOfItem(atPath: fullPath)
        let isSourceSymlink = (srcAttrs?[.type] as? FileAttributeType) == .typeSymbolicLink

        if !isSourceSymlink,
           knownPlayableExtensions.contains(existingExt),
           (sniffed == nil || sniffed == existingExt)
        {
            return srcURL
        }

        let ext = sniffed ?? inferredExtension(filename: filename, mimeType: mimeType)
        guard !ext.isEmpty else { return srcURL }

        let digest = SHA256.hash(data: Data(fullPath.utf8))
        let pathHash = digest.prefix(16).map { String(format: "%02x", $0) }.joined()

        let dir = fm.temporaryDirectory
            .appendingPathComponent("alkemio-av-cache", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        scheduleInitialOrphanPruneIfNeeded()
        let destURL = dir.appendingPathComponent("\(pathHash).\(ext)")

        let srcInode = srcAttrs?[.systemFileNumber] as? NSNumber
        let srcSize = srcAttrs?[.size] as? NSNumber
        let srcMtime = srcAttrs?[.modificationDate] as? Date

        func isValidExistingDestination() -> Bool {
            guard let destAttrs = try? fm.attributesOfItem(atPath: destURL.path) else {
                return false
            }
            let destType = destAttrs[.type] as? FileAttributeType
            guard destType != .typeSymbolicLink else { return false }
            let destInode = destAttrs[.systemFileNumber] as? NSNumber
            let destSize = destAttrs[.size] as? NSNumber
            let destMtime = destAttrs[.modificationDate] as? Date
            let sameInode = (srcInode != nil && destInode != nil && srcInode == destInode)
            let sameCopy = (srcSize != nil && destSize != nil && srcSize == destSize)
                && (srcMtime == nil || destMtime == nil || destMtime! >= srcMtime!)
            return sameInode || sameCopy
        }

        // Inspect with `attributesOfItem` (lstat) so leftover symlinks (including broken ones)
        // are always detected and replaced with a real non-symlink file.
        if (try? fm.attributesOfItem(atPath: destURL.path)) != nil {
            if isValidExistingDestination() {
                return destURL
            }
            try? fm.removeItem(at: destURL)
        }

        // Primary path: O(1) zero-copy APFS hard link (preserves `.mov` across `realpath()`).
        do {
            try fm.linkItem(at: srcURL, to: destURL)
            return destURL
        } catch let linkError as NSError {
            // Concurrent caller may have just materialized the exact hard link.
            if linkError.domain == NSCocoaErrorDomain && linkError.code == NSFileWriteFileExistsError,
               isValidExistingDestination()
            {
                return destURL
            }
            // Fallback (e.g., cross-volume): atomic copy via unique `.part` file + replaceItemAt / rename.
            let partURL = dir.appendingPathComponent(".\(pathHash)-\(UUID().uuidString).part")
            do {
                try fm.copyItem(at: srcURL, to: partURL)
                if (try? fm.attributesOfItem(atPath: destURL.path)) != nil {
                    _ = try fm.replaceItemAt(destURL, withItemAt: partURL)
                } else if rename(partURL.path, destURL.path) != 0 {
                    try fm.moveItem(at: partURL, to: destURL)
                }
                return destURL
            } catch {
                try? fm.removeItem(at: partURL)
                mediaPlaybackLogger.error("Failed to materialize playable media copy: \(error.localizedDescription, privacy: .public)")
                return srcURL
            }
        }
    }

    static func inferredExtension(filename: String?, mimeType: String?) -> String {
        if let filename, !filename.isEmpty {
            let ext = URL(fileURLWithPath: filename).pathExtension.lowercased()
            if knownPlayableExtensions.contains(ext) {
                return ext
            }
        }
        let mime = (mimeType ?? "")
            .lowercased()
            .split(separator: ";")
            .first
            .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
        switch mime {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-m4v": return "m4v"
        case "video/webm": return "webm"
        case "video/3gpp": return "3gp"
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

/// Coordinates one-at-a-time media playback across inline audio, voice notes, and video players.
@MainActor
public final class MediaPlaybackCoordinator {
    public static let shared = MediaPlaybackCoordinator()

    private var activeId: UUID?
    private var pauseActive: (() -> Void)?

    private init() {}

    public func activate(id: UUID, onPause: @escaping () -> Void) {
        if let existing = activeId, existing != id {
            pauseActive?()
        }
        activeId = id
        pauseActive = onPause
    }

    public func deactivate(id: UUID) {
        guard activeId == id else { return }
        activeId = nil
        pauseActive = nil
    }

    /// Observes `AVPlayer.timeControlStatus` so even native `AVPlayerView` / `VideoPlayer`
    /// Play controls automatically claim exclusive playback and pause any other active player.
    public func observe(
        player: AVPlayer,
        id: UUID,
        onPause: @escaping @MainActor () -> Void
    ) -> NSKeyValueObservation {
        player.observe(\.timeControlStatus, options: [.new]) { _, change in
            guard let status = change.newValue else { return }
            if status == .playing || status == .waitingToPlayAtSpecifiedRate {
                Task { @MainActor in
                    MediaPlaybackCoordinator.shared.activate(id: id, onPause: onPause)
                }
            }
        }
    }
}

/// Inline `AVKit` video player card for `video/*` message attachments.
public struct InlineVideoPlayerView: View {
    public let mxcUri: String
    public let filename: String?
    public let mimeType: String?
    public let durationMs: UInt64?
    public let mediaWidth: UInt32?
    public let mediaHeight: UInt32?
    public let previewPosterOverride: Image?
    public let store: MessengerStore
    public let onOpenLightbox: (() -> Void)?

    @State private var playbackId = UUID()
    @State private var player: AVPlayer?
    @State private var playbackStatusObserver: NSKeyValueObservation?
    @State private var itemStatusObserver: NSKeyValueObservation?
    @State private var posterImage: Image?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0
    @State private var isViewActive: Bool = true
    @State private var isLoading: Bool = false
    @State private var loadFailed: Bool = false
    @State private var resolvedLocalURL: URL?
    @State private var audioLease = AudioSessionPlaybackLease()

    public init(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        durationMs: UInt64? = nil,
        mediaWidth: UInt32? = nil,
        mediaHeight: UInt32? = nil,
        previewPosterOverride: Image? = nil,
        store: MessengerStore,
        onOpenLightbox: (() -> Void)? = nil
    ) {
        self.mxcUri = mxcUri
        self.filename = filename
        self.mimeType = mimeType
        self.durationMs = durationMs
        self.mediaWidth = mediaWidth
        self.mediaHeight = mediaHeight
        self.previewPosterOverride = previewPosterOverride
        self.store = store
        self.onOpenLightbox = onOpenLightbox
        _posterImage = State(initialValue: previewPosterOverride)
    }

    private var cardSize: CGSize {
        let maxW: CGFloat = 340
        let maxH: CGFloat = 240
        if let w = mediaWidth, let h = mediaHeight, w > 0, h > 0 {
            let ratio = min(maxW / CGFloat(w), maxH / CGFloat(h), 1.0)
            return CGSize(
                width: max(180, CGFloat(w) * ratio),
                height: max(120, CGFloat(h) * ratio)
            )
        }
        return CGSize(width: 340, height: 191)
    }

    private var formattedDurationLabel: String? {
        guard let durationMs, durationMs > 0 else { return nil }
        return AVPlayableFileResolver.formatDuration(Double(durationMs) / 1000.0)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                if let player {
                    #if os(iOS)
                    InlineIOSVideoPlayerView(
                        player: player,
                        durationMs: durationMs,
                        isCallActive: store.activeCall != nil,
                        audioLease: $audioLease
                    )
                    .frame(maxWidth: 360)
                    .frame(height: 210)
                    .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                            .stroke(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                    #else
                    VideoPlayer(player: player)
                        .frame(width: 360, height: 210)
                        .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                .stroke(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    #endif
                } else {
                    Button {
                        startLoadAndPlay()
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                .fill(ClarityTokens.Colors.surfaceRaised)
                                .frame(width: cardSize.width, height: cardSize.height)

                            if let poster = posterImage {
                                poster
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: cardSize.width, height: cardSize.height)
                                    .clipShape(RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
                            }

                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                                .frame(width: cardSize.width, height: cardSize.height)

                            if isLoading {
                                VStack(spacing: 10) {
                                    let progress = store.activeDownloadProgress(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil)
                                    if let fraction = progress?.fractionCompleted {
                                        ProgressView(value: fraction)
                                            .progressViewStyle(.linear)
                                            .frame(width: 140)
                                        Text("Downloading \(Int((fraction * 100).rounded()))%")
                                            .font(ClarityTokens.Typography.caption.font)
                                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    } else {
                                        ProgressView()
                                            .controlSize(.regular)
                                        Text("Loading video…")
                                            .font(ClarityTokens.Typography.caption.font)
                                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                    }
                                    Button(ClarityStrings.signinCancel) {
                                        cancelLoading()
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            } else {
                                // Dead-center circular Play button (0 pt vertical offset)
                                ZStack {
                                    Circle()
                                        .fill(loadFailed ? ClarityTokens.Colors.warning.opacity(0.18) : ClarityTokens.Colors.accent)
                                        .frame(width: 52, height: 52)
                                        .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
                                    if loadFailed {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .font(.system(size: 20, weight: .semibold))
                                            .foregroundStyle(ClarityTokens.Colors.warning)
                                    } else {
                                        ClarityIconView(.mediaPlay, size: 22, lineWidth: 2)
                                            .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                            .offset(x: 1.5)
                                    }
                                }

                                // Subtle bottom filename & duration chip keeping Play dead-center
                                VStack {
                                    Spacer()
                                    HStack(spacing: 6) {
                                        if loadFailed {
                                            Text("Failed to load — Click to retry")
                                                .font(ClarityTokens.Typography.caption.font)
                                                .foregroundStyle(posterImage != nil ? Color.white : ClarityTokens.Colors.textSecondary)
                                                .lineLimit(1)
                                        } else if let filename, !filename.isEmpty {
                                            Text(filename)
                                                .font(ClarityTokens.Typography.caption.font)
                                                .foregroundStyle(posterImage != nil ? Color.white.opacity(0.92) : ClarityTokens.Colors.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        if let durationLabel = formattedDurationLabel {
                                            Text(durationLabel)
                                                .font(ClarityTokens.Typography.badge.font)
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(ClarityTokens.Colors.surfaceHud, in: Capsule(style: .circular))
                                        }
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.bottom, 8)
                                }
                                .frame(width: cardSize.width, height: cardSize.height)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .task(id: mxcUri) {
                        await loadPosterIfCached()
                    }
                }

                if let onOpenLightbox {
                    Button {
                        player?.pause()
                        MediaPlaybackCoordinator.shared.deactivate(id: playbackId)
                        onOpenLightbox()
                    } label: {
                        ClarityIconView(.mediaMaximize, size: 13, lineWidth: 1.8)
                            .foregroundStyle(Color.white)
                            .frame(width: 28, height: 28)
                            .background(ClarityTokens.Colors.surfaceHud, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help("Open in lightbox")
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
            let item = AVPlayerItem(url: playable)
            let newPlayer = AVPlayer(playerItem: item)
            player = newPlayer
            itemStatusObserver = item.observe(\.status, options: [.new]) { observedItem, _ in
                if observedItem.status == .failed {
                    let errDesc = observedItem.error.map {
                        let ns = $0 as NSError
                        return "\(ns.domain)(\(ns.code)): \(ns.localizedDescription)"
                    } ?? "unknown AVPlayerItem error"
                    mediaPlaybackLogger.error("InlineVideoPlayerView item failed (\(playable.lastPathComponent, privacy: .public)): \(errDesc, privacy: .public)")
                    Task { @MainActor in
                        if player?.currentItem === observedItem {
                            teardownPlayer()
                            loadFailed = true
                        }
                    }
                }
            }
            playbackStatusObserver = MediaPlaybackCoordinator.shared.observe(
                player: newPlayer,
                id: playbackId
            ) {
                newPlayer.pause()
            }
            MediaPlaybackCoordinator.shared.activate(id: playbackId) {
                newPlayer.pause()
            }
            acquireIOSPlaybackAudioSession(lease: &audioLease, isVideo: true, isCallActive: store.activeCall != nil)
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

    private func loadPosterIfCached() async {
        guard previewPosterOverride == nil, posterImage == nil else { return }
        guard let cached = store.cachedMediaURL(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil) else { return }
        let playable = AVPlayableFileResolver.playableURL(for: cached, filename: filename, mimeType: mimeType)
        let asset = AVURLAsset(url: playable)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        guard let cgImage = try? await generator.image(at: .zero).image, !Task.isCancelled else { return }
        #if os(macOS)
        posterImage = Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
        #elseif canImport(UIKit)
        posterImage = Image(uiImage: UIImage(cgImage: cgImage))
        #endif
    }

    private func teardownPlayer() {
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        playbackStatusObserver?.invalidate()
        playbackStatusObserver = nil
        MediaPlaybackCoordinator.shared.deactivate(id: playbackId)
        loadGeneration &+= 1
        loadTask?.cancel()
        loadTask = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isLoading = false
        releaseIOSPlaybackAudioSessionAsync(lease: &audioLease, isCallActive: store.activeCall != nil)
    }
}

#if os(iOS)
/// `AVPlayerLayer`-backed `UIView` safe to host inside `UIHostingConfiguration` /
/// `UICollectionViewCell` (unlike `AVKit.VideoPlayer`, which is a `UIViewControllerRepresentable`
/// and triggers SwiftUI's yellow/red prohibited placeholder inside collection cells).
private final class AVPlayerLayerContainerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // Safe because `layerClass` is `AVPlayerLayer.self`.
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private struct AVPlayerLayerRepresentable: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> AVPlayerLayerContainerView {
        let view = AVPlayerLayerContainerView()
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: AVPlayerLayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    static func dismantleUIView(_ uiView: AVPlayerLayerContainerView, coordinator: ()) {
        uiView.playerLayer.player = nil
    }
}

/// Native iOS inline video surface using `AVPlayerLayer` with crisp tap-to-toggle play/pause,
/// mute, and scrub controls, and clean observer teardown on disappear / cell reuse.
private struct InlineIOSVideoPlayerView: View {
    let player: AVPlayer
    let durationMs: UInt64?
    let isCallActive: Bool
    @Binding var audioLease: AudioSessionPlaybackLease

    @State private var playbackState: InlineVideoPlaybackState
    @State private var showControls: Bool = true
    @State private var isScrubbing: Bool = false
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var statusObserver: NSKeyValueObservation?
    @State private var controlsHideTask: Task<Void, Never>?

    init(
        player: AVPlayer,
        durationMs: UInt64?,
        isCallActive: Bool,
        audioLease: Binding<AudioSessionPlaybackLease>
    ) {
        self.player = player
        self.durationMs = durationMs
        self.isCallActive = isCallActive
        self._audioLease = audioLease
        let initialDuration = durationMs.map { Double($0) / 1000.0 } ?? 0
        _playbackState = State(initialValue: InlineVideoPlaybackState(
            currentTime: 0,
            duration: initialDuration,
            isPlaying: player.timeControlStatus == .playing || player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
            isMuted: player.isMuted
        ))
    }

    var body: some View {
        ZStack {
            AVPlayerLayerRepresentable(player: player)
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showControls.toggle()
                    }
                    if showControls && playbackState.isPlaying {
                        scheduleControlsAutoHide()
                    } else {
                        controlsHideTask?.cancel()
                    }
                }

            if showControls || !playbackState.isPlaying {
                Color.black.opacity(0.22)
                    .allowsHitTesting(false)

                Button {
                    togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.black.opacity(0.55))
                            .frame(width: 48, height: 48)
                        Image(systemName: playbackState.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(x: playbackState.isPlaying ? 0 : 1.5)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playbackState.isPlaying ? "Pause video" : "Play video")

                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Text(playbackState.formattedTimeLabel)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Slider(
                            value: Binding(
                                get: { playbackState.progress },
                                set: { fraction in
                                    let target = playbackState.seek(toFraction: fraction)
                                    let cm = CMTime(seconds: target, preferredTimescale: 600)
                                    player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
                                }
                            ),
                            in: 0...1,
                            onEditingChanged: { editing in
                                isScrubbing = editing
                                if editing {
                                    controlsHideTask?.cancel()
                                } else if playbackState.isPlaying {
                                    scheduleControlsAutoHide()
                                }
                            }
                        )
                        .tint(.white)

                        Button {
                            playbackState.isMuted.toggle()
                            player.isMuted = playbackState.isMuted
                            if playbackState.isPlaying {
                                scheduleControlsAutoHide()
                            }
                        } label: {
                            Image(systemName: playbackState.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(playbackState.isMuted ? "Unmute video" : "Mute video")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        LinearGradient(
                            colors: [.clear, Color.black.opacity(0.68)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
            }
        }
        .onAppear {
            attachObservers()
            if playbackState.isPlaying {
                scheduleControlsAutoHide()
            }
        }
        .onDisappear {
            detachObservers()
        }
    }

    private func togglePlayPause() {
        let seekTarget = playbackState.togglePlayPause()
        if let seekTarget {
            let cm = CMTime(seconds: seekTarget, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if playbackState.isPlaying {
            acquireIOSPlaybackAudioSession(lease: &audioLease, isVideo: true, isCallActive: isCallActive)
            player.play()
            scheduleControlsAutoHide()
        } else {
            controlsHideTask?.cancel()
            player.pause()
            releaseIOSPlaybackAudioSessionAsync(lease: &audioLease, isCallActive: isCallActive)
            showControls = true
        }
    }

    private func scheduleControlsAutoHide() {
        controlsHideTask?.cancel()
        controlsHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled, playbackState.isPlaying, !isScrubbing else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                showControls = false
            }
        }
    }

    private func attachObservers() {
        detachObservers()
        let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { time in
            Task { @MainActor in
                guard !isScrubbing else { return }
                let secs = CMTimeGetSeconds(time)
                let dur = player.currentItem.map { CMTimeGetSeconds($0.duration) }
                let validDur = (dur != nil && dur!.isFinite && dur! > 0) ? dur : nil
                playbackState.updateTime(secs, duration: validDur)
            }
        }
        statusObserver = player.observe(\.timeControlStatus, options: [.initial, .new]) { observed, _ in
            let playing = observed.timeControlStatus == .playing || observed.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in
                playbackState.isPlaying = playing
                if !playing {
                    showControls = true
                    controlsHideTask?.cancel()
                }
            }
        }
        if let item = player.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    playbackState.markReachedEnd()
                    showControls = true
                    controlsHideTask?.cancel()
                }
            }
        }
    }

    private func detachObservers() {
        controlsHideTask?.cancel()
        controlsHideTask = nil
        if let token = timeObserverToken {
            player.removeTimeObserver(token)
            timeObserverToken = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObserver?.invalidate()
        statusObserver = nil
    }
}
#endif

/// Inline audio / voice-note player with Clarity styling, one-at-a-time playback, scrubber, and 1×/1.5×/2× speed toggle.
public struct InlineAudioPlayerView: View {
    public let mxcUri: String
    public let filename: String?
    public let mimeType: String?
    public let isVoiceNote: Bool
    public let store: MessengerStore

    @State private var playbackId = UUID()
    @State private var player: AVPlayer?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration: UInt64 = 0
    @State private var isViewActive: Bool = true
    @State private var timeObserverToken: Any?
    @State private var endObserver: NSObjectProtocol?
    @State private var isLoading: Bool = false
    @State private var loadFailed: Bool = false
    @State private var isPlaying: Bool = false
    @State private var playbackRate: Float = 1.0
    @State private var currentTime: Double = 0
    @State private var duration: Double = 0
    @State private var isScrubbing: Bool = false
    @State private var audioLease = AudioSessionPlaybackLease()

    public init(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        isVoiceNote: Bool,
        store: MessengerStore,
        initialCurrentTime: Double = 0,
        initialDuration: Double = 0
    ) {
        self.mxcUri = mxcUri
        self.filename = filename
        self.mimeType = mimeType
        self.isVoiceNote = isVoiceNote
        self.store = store
        _currentTime = State(initialValue: initialCurrentTime)
        _duration = State(initialValue: initialDuration)
    }

    private var speedLabel: String {
        if playbackRate == 1.5 { return "1.5×" }
        if playbackRate >= 2.0 { return "2×" }
        return "1×"
    }

    private func cyclePlaybackRate() {
        if playbackRate < 1.25 {
            playbackRate = 1.5
        } else if playbackRate < 1.75 {
            playbackRate = 2.0
        } else {
            playbackRate = 1.0
        }
        if isPlaying, let player {
            player.rate = playbackRate
        }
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
                        .fill(ClarityTokens.Colors.accent)
                        .frame(width: 36, height: 36)
                    if isLoading {
                        let progress = store.activeDownloadProgress(mxcUri: mxcUri, thumbWidth: nil, thumbHeight: nil)
                        if let fraction = progress?.fractionCompleted {
                            Circle()
                                .trim(from: 0, to: fraction)
                                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .frame(width: 28, height: 28)
                            ClarityIconView(.actionClose, size: 10, lineWidth: 2.2)
                                .foregroundStyle(.white)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                    } else {
                        ClarityIconView(isPlaying ? .mediaPause : .mediaPlay, size: 14, lineWidth: 2)
                            .foregroundStyle(.white)
                            .offset(x: isPlaying ? 0 : 1)
                    }
                }
            }
            .buttonStyle(.plain)
            .help(isLoading ? "Cancel download" : (isPlaying ? "Pause" : "Play"))

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ClarityIconView(.composerAudio, size: 12, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    Text(loadFailed ? "Failed to load audio" : (isVoiceNote ? ClarityStrings.mediaVoiceMessage : (filename ?? ClarityStrings.mediaAudioMessage)))
                        .font(ClarityTokens.Typography.rowTitle.font)
                        .foregroundStyle(loadFailed ? ClarityTokens.Colors.danger : ClarityTokens.Colors.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        cyclePlaybackRate()
                    } label: {
                        Text(speedLabel)
                            .font(ClarityTokens.Typography.badge.font)
                            .foregroundStyle(playbackRate > 1.0 ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary)
                            .frame(minWidth: 34, minHeight: 24)
                            .padding(.horizontal, 4)
                            .background(
                                Capsule(style: .circular)
                                    .fill(playbackRate > 1.0 ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceCanvas)
                            )
                            .overlay(
                                Capsule(style: .circular)
                                    .strokeBorder(playbackRate > 1.0 ? ClarityTokens.Colors.accent.opacity(0.45) : ClarityTokens.Colors.separator, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Playback speed (\(speedLabel))")
                }

                // Sleek custom Clarity progress track (replaces dated macOS white-knob Slider)
                GeometryReader { barGeo in
                    let fraction = duration > 0 ? min(max(currentTime / duration, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule(style: .circular)
                            .fill(ClarityTokens.Colors.separator)
                            .frame(height: 4)
                        Capsule(style: .circular)
                            .fill(ClarityTokens.Colors.accent)
                            .frame(width: max(fraction > 0 ? 6 : 0, barGeo.size.width * fraction), height: 4)
                    }
                    .frame(height: 12)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                guard player != nil, duration > 0, barGeo.size.width > 0 else { return }
                                isScrubbing = true
                                let ratio = min(max(value.location.x / barGeo.size.width, 0), 1)
                                let target = Double(ratio) * duration
                                currentTime = target
                                let cmTime = CMTime(seconds: target, preferredTimescale: 600)
                                player?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
                            }
                            .onEnded { _ in
                                isScrubbing = false
                            }
                    )
                }
                .frame(height: 12)

                HStack {
                    Text(AVPlayableFileResolver.formatDuration(currentTime))
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Spacer()
                    if duration > 0 {
                        Text(AVPlayableFileResolver.formatDuration(duration))
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    } else if let mimeType, !mimeType.isEmpty {
                        Text(UserFacingError.friendlyMimeLabel(mimeType: mimeType, isVoiceNote: isVoiceNote))
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 300)
        .background(ClarityTokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                .stroke(ClarityTokens.Colors.separator, lineWidth: 1)
        )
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
                MediaPlaybackCoordinator.shared.deactivate(id: playbackId)
                releaseIOSPlaybackAudioSessionAsync(lease: &audioLease, isCallActive: store.activeCall != nil)
            } else {
                Task { @MainActor in
                    if duration > 0 && currentTime >= duration - 0.05 {
                        await player.seek(to: .zero)
                        currentTime = 0
                    }
                    guard self.player === player, self.isViewActive else { return }
                    MediaPlaybackCoordinator.shared.activate(id: playbackId) {
                        player.pause()
                        self.isPlaying = false
                        releaseIOSPlaybackAudioSessionAsync(lease: &self.audioLease, isCallActive: self.store.activeCall != nil)
                    }
                    acquireIOSPlaybackAudioSession(lease: &audioLease, isVideo: false, isCallActive: store.activeCall != nil)
                    player.playImmediately(atRate: playbackRate)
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
                    MediaPlaybackCoordinator.shared.deactivate(id: playbackId)
                    releaseIOSPlaybackAudioSessionAsync(lease: &audioLease, isCallActive: store.activeCall != nil)
                }
            }
            player = newPlayer
            MediaPlaybackCoordinator.shared.activate(id: playbackId) {
                newPlayer.pause()
                self.isPlaying = false
                releaseIOSPlaybackAudioSessionAsync(lease: &self.audioLease, isCallActive: self.store.activeCall != nil)
            }
            acquireIOSPlaybackAudioSession(lease: &audioLease, isVideo: false, isCallActive: store.activeCall != nil)
            newPlayer.playImmediately(atRate: playbackRate)
            isPlaying = true
        }
    }

    private func teardownPlayer() {
        MediaPlaybackCoordinator.shared.deactivate(id: playbackId)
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
        releaseIOSPlaybackAudioSessionAsync(lease: &audioLease, isCallActive: store.activeCall != nil)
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

    private static let legacySidecarName = ".alkemio-sha256"

    private static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidSHA256Hex(_ value: Substring) -> Bool {
        value.count == 64 && value.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    private static func parseContentDigestPrefix(_ dirName: String) -> String? {
        guard dirName.count == 64 || (dirName.count > 65 && dirName[dirName.index(dirName.startIndex, offsetBy: 64)] == "-") else {
            return nil
        }
        let prefix = dirName.prefix(64)
        guard isValidSHA256Hex(prefix) else { return nil }
        return String(prefix)
    }

    private static func isNonWritableDirectory(fd: Int32) -> Bool {
        var st = stat()
        guard fstat(fd, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR && (st.st_mode & 0o222) == 0
    }

    private static func readDirectoryEntryNames(dirFd: Int32) -> [String]? {
        let dupFd = Darwin.dup(dirFd)
        guard dupFd >= 0 else { return nil }
        guard let dirPtr = fdopendir(dupFd) else {
            _ = close(dupFd)
            return nil
        }
        defer { closedir(dirPtr) }
        var names: [String] = []
        while let ent = readdir(dirPtr) {
            let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }

    /// Opens `name` relative to `dirFd` with `O_RDONLY | O_NOFOLLOW`, verifies via `fstat(fd)`
    /// that it is a regular file (and when `requireReadOnly == true`, `(st_mode & 0o222) == 0`),
    /// and computes its streaming SHA-256 directly from `fd` with zero path TOCTOU.
    private static func verifyRegularFileAt(
        dirFd: Int32,
        name: String,
        requireReadOnly: Bool = true
    ) -> (ok: Bool, digest: String?) {
        let fd = Darwin.openat(dirFd, name, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return (false, nil) }
        defer { _ = close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              (!requireReadOnly || (st.st_mode & 0o222) == 0)
        else {
            return (false, nil)
        }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base, raw.count)
            }
            if n > 0 {
                hasher.update(data: buffer[0..<n])
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return (false, nil)
            }
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (true, hex)
    }

    private static func readSmallRegularFileAt(dirFd: Int32, name: String, maxBytes: Int = 256) -> String? {
        let fd = Darwin.openat(dirFd, name, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= maxBytes
        else { return nil }
        var buf = [UInt8](repeating: 0, count: Int(st.st_size))
        var offset = 0
        while offset < buf.count {
            let n = buf.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(fd, base.advanced(by: offset), raw.count - offset)
            }
            if n > 0 {
                offset += n
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return String(bytes: buf[0..<offset], encoding: .utf8)
    }

    private static func removeEphemeralStagedDir(_ stagedDir: URL) {
        let dirFd = Darwin.open(stagedDir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFd >= 0 else { return }
        _ = Darwin.fchmod(dirFd, 0o700)
        if let names = readDirectoryEntryNames(dirFd: dirFd) {
            for name in names {
                _ = Darwin.unlinkat(dirFd, name, 0)
            }
        }
        _ = close(dirFd)
        _ = Darwin.rmdir(stagedDir.path)
    }

    /// Per-scope off-main-actor FIFO serializer ensuring concurrent opens (including fallback
    /// creation when the primary directory holds an edited copy) and teardown sweeps on the same
    /// `scopeId` never race or allocate duplicate fallback directories.
    private actor StagingScopeQueue {
        static let shared = StagingScopeQueue()
        private var tailByScope: [String: Task<Void, Never>] = [:]

        func run<T: Sendable>(
            scopeId: String,
            operation: @escaping @Sendable () throws -> T
        ) async throws -> T {
            let previous = tailByScope[scopeId]
            let work = Task.detached(priority: .utility) { () -> Result<T, Error> in
                _ = await previous?.value
                return Result { try operation() }
            }
            let completion = Task.detached(priority: .utility) {
                _ = await work.value
            }
            tailByScope[scopeId] = completion
            let result = await work.value
            if tailByScope[scopeId] == completion {
                tailByScope.removeValue(forKey: scopeId)
            }
            return try result.get()
        }
    }

    private static let reclaimPrefix = ".reclaim-"
    private static let reclaimSeparator = "__"
    private static let deletePrefix = ".delete-"
    private static let stagePrefix = ".stage-"

    private static func isValidStageDirName(_ name: String) -> Bool {
        guard name.hasPrefix(stagePrefix) else { return false }
        let uuidStr = String(name.dropFirst(stagePrefix.count))
        return uuidStr.count == 36 && UUID(uuidString: uuidStr) != nil
    }

    private static func parseDeleteDigest(_ name: String) -> String? {
        guard name.hasPrefix(deletePrefix) else { return nil }
        let afterPrefix = name.dropFirst(deletePrefix.count)
        guard let sepRange = afterPrefix.range(of: reclaimSeparator) else { return nil }
        let uuidStr = String(afterPrefix[..<sepRange.lowerBound])
        let digest = afterPrefix[sepRange.upperBound...]
        guard uuidStr.count == 36, UUID(uuidString: uuidStr) != nil, isValidSHA256Hex(digest) else {
            return nil
        }
        return String(digest)
    }

    private static func parseReclaimOriginalName(_ name: String) -> String? {
        guard name.hasPrefix(reclaimPrefix) else { return nil }
        let afterPrefix = name.dropFirst(reclaimPrefix.count)
        guard let sepRange = afterPrefix.range(of: reclaimSeparator) else { return nil }
        let uuidStr = String(afterPrefix[..<sepRange.lowerBound])
        let orig = String(afterPrefix[sepRange.upperBound...])
        guard uuidStr.count == 36, UUID(uuidString: uuidStr) != nil, !orig.isEmpty else {
            return nil
        }
        return orig
    }

    /// Verifies every file inside an isolated directory fd (`O_RDONLY | O_DIRECTORY | O_NOFOLLOW`)
    /// and returns `(verifiedDigest, hadLegacySidecar)` on success, or `nil` if any file is
    /// edited, writable, non-regular, or unreadable.
    private static func verifyIsolatedSubdir(
        dirFd: Int32,
        originalName: String
    ) -> (digest: String, hadLegacySidecar: Bool)? {
        guard let names = readDirectoryEntryNames(dirFd: dirFd) else { return nil }
        // 1. Check locked 0o555 content-addressed `<64-hex>[-<nonce>]` directory FIRST so a
        //    single-file directory containing an attachment literally named `.alkemio-sha256`
        //    (even if its contents are a valid 64-hex string!) is NEVER mistaken for metadata.
        if let expectedDigest = parseContentDigestPrefix(originalName),
           isNonWritableDirectory(fd: dirFd)
        {
            let allMatch = names.allSatisfy { fileName in
                let check = verifyRegularFileAt(dirFd: dirFd, name: fileName, requireReadOnly: true)
                return check.ok && check.digest == expectedDigest
            }
            return allMatch ? (expectedDigest, false) : nil
        }
        // 2. Intermediate `545ace7` `.alkemio-sha256` sidecar directory: require at least one
        //    non-sidecar regular file (`!otherFiles.isEmpty`) matching the sidecar digest so a
        //    lone `.alkemio-sha256` attachment can never be deleted as metadata.
        if let rawSidecar = readSmallRegularFileAt(dirFd: dirFd, name: legacySidecarName) {
            let sidecarStr = rawSidecar.trimmingCharacters(in: .whitespacesAndNewlines)
            if isValidSHA256Hex(Substring(sidecarStr)) {
                let otherFiles = names.filter { $0 != legacySidecarName }
                guard !otherFiles.isEmpty else { return nil }
                let allMatch = otherFiles.allSatisfy { fileName in
                    let check = verifyRegularFileAt(dirFd: dirFd, name: fileName, requireReadOnly: true)
                    return check.ok && check.digest == sidecarStr
                }
                return allMatch ? (sidecarStr, true) : nil
            }
        }
        return nil
    }

    /// Pure fd-anchored deletion of a `.delete-<UUID>__<64-hex>` directory: verifies every file
    /// inside via `openat(dirFd, ..., O_RDONLY | O_NOFOLLOW)` + `sha256(fd) == expectedDigest`
    /// before `fchmod(dirFd, 0o700)` + `unlinkat(dirFd, name, 0)` + `unlinkat(rootFd, dirName, AT_REMOVEDIR)`.
    private static func verifyAndUnlinkDeleteDir(
        rootFd: Int32,
        dirName: String,
        expectedDigest: String,
        allowLegacySidecar: Bool
    ) {
        let dirFd = Darwin.openat(rootFd, dirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFd >= 0 else { return }
        defer { _ = close(dirFd) }
        guard let names = readDirectoryEntryNames(dirFd: dirFd) else { return }
        var verifiedToUnlink: [String] = []
        var sawLegacySidecar = false
        for fileName in names {
            if allowLegacySidecar && fileName == legacySidecarName {
                sawLegacySidecar = true
                continue
            }
            let check = verifyRegularFileAt(dirFd: dirFd, name: fileName, requireReadOnly: false)
            guard check.ok && check.digest == expectedDigest else {
                // Fail-closed: preserve any unverified file untouched.
                return
            }
            verifiedToUnlink.append(fileName)
        }
        if sawLegacySidecar {
            verifiedToUnlink.append(legacySidecarName)
        }
        _ = Darwin.fchmod(dirFd, 0o700)
        for fileName in verifiedToUnlink {
            _ = Darwin.unlinkat(dirFd, fileName, 0)
        }
        _ = Darwin.unlinkat(rootFd, dirName, AT_REMOVEDIR)
    }

    private static func commitDeleteIsolatedDir(
        rootFd: Int32,
        isolatedName: String,
        verifiedDigest: String,
        hadLegacySidecar: Bool
    ) {
        // Two-phase commit: atomically rename verified directory to `.delete-<UUID>__<64-hex>`
        // BEFORE unlocking `fchmod(0o700)` so a crash mid-deletion is resumed strictly by digest.
        let deleteName = "\(deletePrefix)\(UUID().uuidString)\(reclaimSeparator)\(verifiedDigest)"
        guard Darwin.renameat(rootFd, isolatedName, rootFd, deleteName) == 0 else { return }
        verifyAndUnlinkDeleteDir(
            rootFd: rootFd,
            dirName: deleteName,
            expectedDigest: verifiedDigest,
            allowLegacySidecar: hadLegacySidecar
        )
    }

    private static func restoreIsolatedSubdir(
        rootFd: Int32,
        isolatedName: String,
        to origName: String
    ) {
        if Darwin.renameatx_np(rootFd, isolatedName, rootFd, origName, UInt32(RENAME_EXCL)) == 0 {
            return
        }
        // `<origName>` is already occupied: move to a visible non-hidden sibling so edited user
        // files are never stranded inside a hidden `.reclaim-*` directory.
        let shortId = String(UUID().uuidString.prefix(8))
        let visibleFallback = "\(origName)-recovered-\(shortId)"
        _ = Darwin.renameatx_np(rootFd, isolatedName, rootFd, visibleFallback, UInt32(RENAME_EXCL))
    }

    /// Mathematically zero-TOCTOU, pure fd-anchored, resumable, fail-closed sweep of a staged root:
    /// - Opens `root` with `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` (rejecting symlinked roots).
    /// - Uses ONLY `openat(..., O_NOFOLLOW)`, `fstat`, `fchmod`, `renameat`/`renameatx_np`, and
    ///   `unlinkat` anchored to `rootFd` (zero path-based `chmod` or symlink traversal anywhere).
    /// - Resumes `.delete-<UUID>__<64-hex>` (re-verifying every file against `<64-hex>` before
    ///   unlinking, ignoring bogus `.delete-*` dirs) and `.reclaim-<UUID>__<origName>` directories.
    /// - Sweeps `.stage-<UUID>` only during confirmed dead-process sweeps (`isDeadProcessSweep`).
    private static func sweepStagedRootPreservingEdits(
        _ root: URL,
        isDeadProcessSweep: Bool = false
    ) {
        let rootFd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard rootFd >= 0 else { return }
        defer {
            _ = close(rootFd)
            _ = Darwin.rmdir(root.path)
        }
        guard let subdirs = readDirectoryEntryNames(dirFd: rootFd) else { return }

        for name in subdirs {
            // 1. Resume `.delete-<UUID>__<64-hex>` (strictly requiring valid UUID + 64-hex digest).
            if name.hasPrefix(deletePrefix) {
                if let expectedDigest = parseDeleteDigest(name) {
                    verifyAndUnlinkDeleteDir(
                        rootFd: rootFd,
                        dirName: name,
                        expectedDigest: expectedDigest,
                        allowLegacySidecar: true
                    )
                }
                continue
            }

            // 2. Dead-process `.stage-<UUID>` cleanup (pure fd-anchored `openat` + `fchmod` + `unlinkat`).
            if name.hasPrefix(stagePrefix) {
                if isDeadProcessSweep && isValidStageDirName(name) {
                    let stageFd = Darwin.openat(rootFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                    if stageFd >= 0 {
                        _ = Darwin.fchmod(stageFd, 0o700)
                        if let files = readDirectoryEntryNames(dirFd: stageFd) {
                            for fileName in files {
                                _ = Darwin.unlinkat(stageFd, fileName, 0)
                            }
                        }
                        _ = close(stageFd)
                        _ = Darwin.unlinkat(rootFd, name, AT_REMOVEDIR)
                    }
                }
                continue
            }

            // 3. Resume interrupted `.reclaim-<UUID>__<origName>` directory from a prior crash.
            if name.hasPrefix(reclaimPrefix) {
                guard let origName = parseReclaimOriginalName(name) else { continue }
                let reclaimFd = Darwin.openat(rootFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
                guard reclaimFd >= 0 else { continue }
                let verified = verifyIsolatedSubdir(dirFd: reclaimFd, originalName: origName)
                _ = close(reclaimFd)
                if let verified {
                    commitDeleteIsolatedDir(
                        rootFd: rootFd,
                        isolatedName: name,
                        verifiedDigest: verified.digest,
                        hadLegacySidecar: verified.hadLegacySidecar
                    )
                } else {
                    restoreIsolatedSubdir(rootFd: rootFd, isolatedName: name, to: origName)
                }
                continue
            }

            // 4. Normal candidate directory pre-check via `openat(..., O_DIRECTORY | O_NOFOLLOW)`.
            let candFd = Darwin.openat(rootFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard candFd >= 0 else { continue }
            let isLockedDir = isNonWritableDirectory(fd: candFd)
            let hasSidecar = readSmallRegularFileAt(dirFd: candFd, name: legacySidecarName) != nil
            _ = close(candFd)
            let contentDigestFromName = parseContentDigestPrefix(name)
            guard hasSidecar || (contentDigestFromName != nil && isLockedDir) else {
                continue
            }

            // Step 1: Atomically isolate `name` -> `.reclaim-<UUID>__<name>` BEFORE reading/hashing.
            let reclaimName = "\(reclaimPrefix)\(UUID().uuidString)\(reclaimSeparator)\(name)"
            guard Darwin.renameat(rootFd, name, rootFd, reclaimName) == 0 else { continue }

            // Step 2: Verify every entry inside the isolated `.reclaim-*` fd, then two-phase
            // commit `.reclaim-*` -> `.delete-<UUID>__<64-hex>` before `fchmod 0o700` + `unlinkat`.
            let reclaimFd = Darwin.openat(rootFd, reclaimName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            let verified: (digest: String, hadLegacySidecar: Bool)?
            if reclaimFd >= 0 {
                verified = verifyIsolatedSubdir(dirFd: reclaimFd, originalName: name)
                _ = close(reclaimFd)
            } else {
                verified = nil
            }
            if let verified {
                commitDeleteIsolatedDir(
                    rootFd: rootFd,
                    isolatedName: reclaimName,
                    verifiedDigest: verified.digest,
                    hadLegacySidecar: verified.hadLegacySidecar
                )
            } else {
                restoreIsolatedSubdir(rootFd: rootFd, isolatedName: reclaimName, to: name)
            }
        }
    }

    /// Sweeps unmodified staged attachment copies for a single `MessengerStore` instance on
    /// session teardown / sign-out / quit while preserving any externally modified or unreadable
    /// copy untouched, never touching other live clients.
    public static func cleanupStagedOpenFiles(scopeId: String) {
        sweepStagedRootPreservingEdits(stagedOpenRootDirectory(scopeId: scopeId))
        sweepStagedRootPreservingEdits(ephemeralOpenRootDirectory(scopeId: scopeId))
    }

    /// Off-main-actor async wrapper around `cleanupStagedOpenFiles(scopeId:)` serialized per
    /// `scopeId` so quit/sign-out never performs filesystem I/O on `@MainActor` or races staging.
    public static func cleanupStagedOpenFilesAsync(scopeId: String) async {
        _ = try? await StagingScopeQueue.shared.run(scopeId: scopeId) {
            cleanupStagedOpenFiles(scopeId: scopeId)
        }
    }

    /// Sweeps ONLY orphaned `alkemio-open-pid<pid>-*` and `alkemio-open-ephemeral-pid<pid>-*`
    /// staging directories left behind by dead processes (`kill(pid, 0) != 0 && errno == ESRCH`),
    /// using pure fd-anchored zero-TOCTOU verification and never touching live or non-PID dirs.
    public static func cleanupOrphanedDeadProcessStagingDirs(
        in baseDirectory: URL = FileManager.default.temporaryDirectory,
        isProcessAlive: (pid_t) -> Bool = { pid in
            kill(pid, 0) == 0 || errno != ESRCH
        }
    ) {
        let baseFd = Darwin.open(baseDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard baseFd >= 0 else { return }
        defer { _ = close(baseFd) }
        guard let names = readDirectoryEntryNames(dirFd: baseFd) else { return }
        let prefixes = ["alkemio-open-pid", "alkemio-open-ephemeral-pid"]
        for name in names {
            guard let prefix = prefixes.first(where: { name.hasPrefix($0) }) else { continue }
            let remainder = name.dropFirst(prefix.count)
            guard let dashIdx = remainder.firstIndex(of: "-"),
                  let pid = pid_t(remainder[..<dashIdx]),
                  pid > 0,
                  !isProcessAlive(pid)
            else { continue }
            let entryURL = baseDirectory.appendingPathComponent(name, isDirectory: true)
            sweepStagedRootPreservingEdits(entryURL, isDeadProcessSweep: true)
        }
    }

    private static let riskyOpenExtensions: Set<String> = [
        "terminal", "command", "webloc", "inetloc", "fileloc",
        "dmg", "pkg", "mpkg", "app", "action", "workflow",
        "scpt", "scptd", "applescript", "jar", "osa",
        "sh", "zsh", "bash", "csh", "tcsh", "ksh", "fish",
        "py", "rb", "pl", "js", "mjs", "cjs", "vbs",
        "bat", "cmd", "ps1", "exe", "msi", "lnk", "desktop",
        "tool", "out", "run", "bin", "xpc", "kext", "dylib",
        "so", "bundle", "plugin", "prefpane", "qlgenerator",
        "mdimporter", "saver", "service", "appex", "mobileconfig"
    ]

    /// Returns `true` for executables, scripts, installers, bundles, and internet-location files
    /// that must NEVER be auto-launched via `NSWorkspace.shared.open` from an untrusted sender;
    /// callers should reveal them in Finder instead.
    public static func shouldRevealInsteadOfOpen(_ fileURL: URL) -> Bool {
        let ext = fileURL.pathExtension.lowercased()
        if !ext.isEmpty && riskyOpenExtensions.contains(ext) {
            return true
        }
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            let riskyTypes: [UTType] = [
                .executable,
                .unixExecutable,
                .script,
                .shellScript,
                .appleScript,
                .osaScript,
                .javaScript,
                .pythonScript,
                .rubyScript,
                .perlScript,
                .phpScript,
                .application,
                .applicationBundle,
                .package,
                .diskImage,
            ]
            if riskyTypes.contains(where: { utType.conforms(to: $0) }) {
                return true
            }
            let extraIdentifiers = [
                "com.apple.installer-package-archive",
                "com.apple.terminal.shell-script",
                "com.apple.web-internet-location",
                "com.apple.internet-location",
            ]
            for identifier in extraIdentifiers {
                if let extra = UTType(identifier), utType.conforms(to: extra) {
                    return true
                }
            }
        }
        return false
    }

    #if os(macOS)
    /// Marks a staged attachment copy with macOS LaunchServices quarantine metadata so Gatekeeper
    /// and LaunchServices treat every downloaded file as untrusted external content.
    /// Fails closed (returns `false`) if quarantine metadata cannot be written.
    @discardableResult
    private static func applyQuarantineAttributes(to fileURL: URL) -> Bool {
        var mutableURL = fileURL
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "Alkemio",
            kLSQuarantineTimeStampKey as String: Date(),
        ]
        do {
            try mutableURL.setResourceValues(values)
            return true
        } catch {
            NSLog("Alkemio: Failed to apply quarantine attributes to staged file %@: %@", fileURL.lastPathComponent, error.localizedDescription)
            return false
        }
    }
    #endif

    private static func copyReadOnlyAndLockDir(from cachedURL: URL, to dest: URL, in dir: URL) throws {
        let fm = FileManager()
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: cachedURL, to: tmp)
            #if os(macOS)
            guard applyQuarantineAttributes(to: tmp) else {
                throw NSError(
                    domain: "AlkemioAttachmentQuarantine",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Couldn't quarantine downloaded attachment."]
                )
            }
            #endif
            try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o444))], ofItemAtPath: tmp.path)
            try fm.moveItem(at: tmp, to: dest)
            _ = Darwin.chmod(dir.path, 0o555)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    /// Stages an isolated read-only (`0o444`) copy inside a read-only (`0o555`) content-addressed
    /// directory encoding the original file's streaming 64-hex SHA-256 (`<contentSHA256>[-<nonce>]/<safeName>`)
    /// published atomically via `.stage-<UUID>` -> `rename` so concurrent opens never race,
    /// external apps cannot overwrite in place, and fail-closed cleanup preserves any edited file.
    public static func stageOpenableCopy(
        cachedURL: URL,
        filename: String?,
        mimeType: String?,
        contentKey: String? = nil,
        scopeId: String = "default"
    ) throws -> URL {
        let fm = FileManager()
        let safeName = sanitizedFilename(filename, fallbackMimeType: mimeType)
        let contentDigest = try sha256Hex(of: cachedURL)
        if let contentKey, !contentKey.isEmpty {
            let root = stagedOpenRootDirectory(scopeId: scopeId)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            let primaryDir = root.appendingPathComponent(contentDigest, isDirectory: true)
            let primaryDest = primaryDir.appendingPathComponent(safeName)

            func findExistingMatch() -> URL? {
                if fm.fileExists(atPath: primaryDest.path),
                   let attrs = try? fm.attributesOfItem(atPath: primaryDest.path),
                   (attrs[.type] as? FileAttributeType) == .typeRegular,
                   fm.contentsEqual(atPath: primaryDest.path, andPath: cachedURL.path)
                {
                    return primaryDest
                }
                let fallbackPrefix = "\(contentDigest)-"
                if let siblings = try? fm.contentsOfDirectory(
                    at: root,
                    includingPropertiesForKeys: nil,
                    options: []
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
                return nil
            }

            if let existing = findExistingMatch() {
                return existing
            }

            // Stage privately into `.stage-<UUID>`, lock to 0o555, then publish atomically via rename.
            let stageDir = root.appendingPathComponent(".stage-\(UUID().uuidString)", isDirectory: true)
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let stagedDest = stageDir.appendingPathComponent(safeName)
            do {
                try copyReadOnlyAndLockDir(from: cachedURL, to: stagedDest, in: stageDir)
            } catch {
                removeEphemeralStagedDir(stageDir)
                throw error
            }

            if Darwin.rename(stageDir.path, primaryDir.path) == 0 {
                return primaryDest
            }
            // Concurrent open published `primaryDir` first (or `primaryDir` holds a modified copy
            // / different filename with identical bytes): reuse if byte-equal, else publish fallback.
            if let existing = findExistingMatch() {
                removeEphemeralStagedDir(stageDir)
                return existing
            }
            let fallbackDir = root.appendingPathComponent("\(contentDigest)-\(UUID().uuidString)", isDirectory: true)
            if Darwin.rename(stageDir.path, fallbackDir.path) == 0 {
                return fallbackDir.appendingPathComponent(safeName)
            }
            let renameErr = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            removeEphemeralStagedDir(stageDir)
            throw renameErr
        }
        let dir = ephemeralOpenRootDirectory(scopeId: scopeId)
            .appendingPathComponent("\(contentDigest)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(safeName)
        try copyReadOnlyAndLockDir(from: cachedURL, to: dest, in: dir)
        return dest
    }

    /// Off-main-actor async wrapper around `stageOpenableCopy(...)` serialized per `scopeId` so
    /// large attachments never block `@MainActor` and concurrent opens (even when creating a
    /// fallback directory because the primary copy was edited) never duplicate fallback dirs.
    public static func stageOpenableCopyAsync(
        cachedURL: URL,
        filename: String?,
        mimeType: String?,
        contentKey: String? = nil,
        scopeId: String = "default"
    ) async throws -> URL {
        try await StagingScopeQueue.shared.run(scopeId: scopeId) {
            try stageOpenableCopy(
                cachedURL: cachedURL,
                filename: filename,
                mimeType: mimeType,
                contentKey: contentKey,
                scopeId: scopeId
            )
        }
    }

    #if os(macOS)
    /// Opens a quarantined staged attachment copy on macOS, or reveals risky executable/script/
    /// installer/location files in Finder instead of launching them. Immediately removes the
    /// staged file (and its parent directory if empty) if `opener` returns `false`.
    @discardableResult
    public static func openStagedFileOnMac(
        _ fileURL: URL,
        opener: (URL) -> Bool = { NSWorkspace.shared.open($0) },
        revealer: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        onBlockedExecutable: (() -> Void)? = nil
    ) -> Bool {
        if shouldRevealInsteadOfOpen(fileURL) {
            revealer(fileURL)
            onBlockedExecutable?()
            return true
        }
        // Fail-closed: verify quarantine attribute exists before auto-opening.
        let quarantine = (try? fileURL.resourceValues(forKeys: [.quarantinePropertiesKey]))?.quarantineProperties
        if quarantine == nil {
            NSLog("Alkemio: Refusing to auto-open unquarantined file %@; revealing in Finder instead.", fileURL.lastPathComponent)
            revealer(fileURL)
            onBlockedExecutable?()
            return true
        }
        if opener(fileURL) {
            return true
        }
        let fm = FileManager()
        let parentDir = fileURL.deletingLastPathComponent()
        _ = Darwin.chmod(parentDir.path, 0o700)
        try? fm.removeItem(at: fileURL)
        if let remaining = try? fm.contentsOfDirectory(
            at: parentDir,
            includingPropertiesForKeys: nil,
            options: []
        ), remaining.isEmpty {
            try? fm.removeItem(at: parentDir)
        } else {
            _ = Darwin.chmod(parentDir.path, 0o555)
        }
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
        reuseByContentKey: Bool = true,
        beforeStageHook: (@MainActor () async -> Void)? = nil,
        afterStageHook: (@MainActor () async -> Void)? = nil
    ) async throws -> URL? {
        let capturedEpoch = store.sessionEpoch
        let capturedScopeId = store.stagingScopeId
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
                if let beforeStageHook {
                    await beforeStageHook()
                }
                let stagedURL = try await stageOpenableCopyAsync(
                    cachedURL: localURL,
                    filename: filename,
                    mimeType: mimeType,
                    contentKey: reuseByContentKey ? mxcUri : nil,
                    scopeId: capturedScopeId
                )
                if let afterStageHook {
                    await afterStageHook()
                }
                guard store.sessionEpoch == capturedEpoch else {
                    if !reuseByContentKey {
                        removeEphemeralStagedDir(stagedURL.deletingLastPathComponent())
                    } else {
                        await cleanupStagedOpenFilesAsync(scopeId: capturedScopeId)
                    }
                    return nil
                }
                return stagedURL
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
            removeEphemeralStagedDir(stagedURL.deletingLastPathComponent())
        }
        guard store.sessionEpoch == capturedEpoch else { return false }
        let panel = NSSavePanel()
        let targetDelegate = MediaLightboxView.SavePanelTargetDelegate()
        panel.delegate = targetDelegate
        panel.nameFieldStringValue = sanitizedFilename(filename, fallbackMimeType: mimeType)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else {
            return false
        }
        // Fail-closed: if panel validation did not record an explicit target, refuse overwrites.
        let approvedTarget = targetDelegate.approvedTarget ?? .mustNotExist
        try await MediaLightboxView.saveImageAtomicallyAsync(
            from: stagedURL,
            to: dest,
            target: approvedTarget
        )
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
            removeEphemeralStagedDir(stagedDir)
            return false
        }
        let activityVC = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
        activityVC.completionWithItemsHandler = { _, _, _, _ in
            removeEphemeralStagedDir(stagedDir)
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
    public let isInOwnSurface: Bool

    @State private var isOpening: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusError: String?

    public init(
        mxcUri: String,
        filename: String?,
        mimeType: String?,
        store: MessengerStore,
        isInOwnSurface: Bool = false
    ) {
        self.mxcUri = mxcUri
        self.filename = filename
        self.mimeType = mimeType
        self.store = store
        self.isInOwnSurface = isInOwnSurface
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
        let friendly = UserFacingError.friendlyMimeLabel(mimeType: mimeType)
        return "\(friendly) · Click to open"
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
        .background(
            isInOwnSurface ? ClarityTokens.Colors.surfaceCanvas : Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 10)
        )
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
                    statusError = "Couldn't save file. \(UserFacingError.message(for: error))"
                }
            }
        }
    }
    #endif
}
