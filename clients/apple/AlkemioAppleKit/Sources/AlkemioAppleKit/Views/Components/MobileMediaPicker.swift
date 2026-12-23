import Foundation
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import SwiftUI
#endif

/// Result of staging a media item picked from the system photo/video library into an isolated
/// temporary file ready for `MessengerStore.stageAlreadyCopiedFile(...)`.
public struct StagedPickedMedia: Equatable, Sendable {
    public let fileURL: URL
    public let filename: String
    public let mimeType: String

    public init(fileURL: URL, filename: String, mimeType: String) {
        self.fileURL = fileURL
        self.filename = filename
        self.mimeType = mimeType
    }
}

/// Pure, cross-platform helper for staging picked photos and videos on disk without loading
/// potentially large video files into memory.
public enum PickedMediaStaging {
    /// Infers a clean lowercase file extension from supported `UTType`s and/or a fallback filename.
    public static func preferredExtension(
        contentTypes: [UTType],
        fallbackFilename: String? = nil
    ) -> String {
        if let fallbackFilename, !fallbackFilename.isEmpty {
            let ext = URL(fileURLWithPath: fallbackFilename).pathExtension.lowercased()
            if !ext.isEmpty {
                return ext
            }
        }
        for type in contentTypes {
            if type.conforms(to: .quickTimeMovie) { return "mov" }
            if type.conforms(to: .mpeg4Movie) { return "mp4" }
            if type == .heic { return "heic" }
            if type == .jpeg { return "jpg" }
            if type == .png { return "png" }
            if type == .gif { return "gif" }
            if type == .webP { return "webp" }
            if let ext = type.preferredFilenameExtension?.lowercased(), !ext.isEmpty {
                return ext
            }
        }
        return ""
    }

    /// Maps a lowercase file extension to the canonical Matrix / MIME type string.
    public static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "mov": return "video/quicktime"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "3gp": return "video/3gpp"
        case "heic", "heif": return "image/heic"
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "m4a": return "audio/mp4"
        case "mp3": return "audio/mpeg"
        case "ogg", "oga": return "audio/ogg"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        default: return "application/octet-stream"
        }
    }

    /// Sanitizes an incoming filename (or generates a sensible default like `video.mov` / `photo.jpg`)
    /// so it is always a safe single path component with an extension when known.
    public static func resolvedFilename(
        from sourceFilename: String?,
        preferredExtension: String,
        isVideo: Bool
    ) -> String {
        let raw = (sourceFilename ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = raw.isEmpty ? "" : URL(fileURLWithPath: raw).lastPathComponent
        let sanitized = leaf
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "\0", with: "")
        let cleanExt = preferredExtension.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))

        if !sanitized.isEmpty && sanitized != "." && sanitized != ".." {
            let existingExt = URL(fileURLWithPath: sanitized).pathExtension.lowercased()
            if !existingExt.isEmpty || cleanExt.isEmpty {
                return sanitized
            }
            return "\(sanitized).\(cleanExt)"
        }

        let base = isVideo ? "video" : "photo"
        return cleanExt.isEmpty ? base : "\(base).\(cleanExt)"
    }

    /// Copies a picked file on disk into `alkemio-staged/<UUID>-<filename>` without reading its
    /// contents into RAM.
    public static func stageCopiedFile(
        from sourceURL: URL,
        preferredExtension: String? = nil,
        isVideo: Bool,
        stagingDirectory: URL? = nil
    ) throws -> StagedPickedMedia {
        let sourceExt = sourceURL.pathExtension.lowercased()
        let resolvedExt = !sourceExt.isEmpty
            ? sourceExt
            : (preferredExtension?.lowercased() ?? (isVideo ? "mov" : "jpg"))
        let filename = resolvedFilename(
            from: sourceURL.lastPathComponent,
            preferredExtension: resolvedExt,
            isVideo: isVideo
        )
        let extForMime = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let mime = mimeType(forExtension: extForMime.isEmpty ? resolvedExt : extForMime)

        let dir = stagingDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("alkemio-staged", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stagedURL = dir.appendingPathComponent("\(UUID().uuidString)-\(filename)")

        do {
            try FileManager.default.copyItem(at: sourceURL, to: stagedURL)
        } catch {
            try? FileManager.default.removeItem(at: stagedURL)
            throw error
        }

        return StagedPickedMedia(fileURL: stagedURL, filename: filename, mimeType: mime)
    }
}

#if os(iOS)
/// File-backed `Transferable` for `PhotosPickerItem` that copies picked videos and photos directly
/// on disk inside `FileRepresentation`'s `importing` callback so large `.mov`/`.mp4` files never
/// load into memory.
struct PickedMediaFileTransferable: Transferable, Sendable {
    let staged: StagedPickedMedia

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let staged = try PickedMediaStaging.stageCopiedFile(
                from: received.file,
                preferredExtension: received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension,
                isVideo: true
            )
            return Self(staged: staged)
        }
        FileRepresentation(importedContentType: .image) { received in
            let staged = try PickedMediaStaging.stageCopiedFile(
                from: received.file,
                preferredExtension: received.file.pathExtension.isEmpty ? "jpg" : received.file.pathExtension,
                isVideo: false
            )
            return Self(staged: staged)
        }
        FileRepresentation(importedContentType: .data) { received in
            let ext = received.file.pathExtension.lowercased()
            let isVideo = PickedMediaStaging.mimeType(forExtension: ext).hasPrefix("video/")
            let staged = try PickedMediaStaging.stageCopiedFile(
                from: received.file,
                preferredExtension: ext.isEmpty ? nil : ext,
                isVideo: isVideo
            )
            return Self(staged: staged)
        }
    }
}

/// Imports an array of `PhotosPickerItem`s sequentially on disk and stages each into `MessengerStore`.
@MainActor
func importSelectedPhotosPickerItems(
    _ items: [PhotosPickerItem],
    store: MessengerStore,
    targetRoomId: String,
    expectedSessionEpoch: UInt64,
    threadRootId: String? = nil
) async {
    guard !items.isEmpty else { return }
    var failedCount = 0
    for item in items {
        guard store.sessionEpoch == expectedSessionEpoch else { return }
        do {
            if let transferred = try await item.loadTransferable(type: PickedMediaFileTransferable.self) {
                let staged = transferred.staged
                store.stageAlreadyCopiedFile(
                    stagedURL: staged.fileURL,
                    filename: staged.filename,
                    mimeType: staged.mimeType,
                    targetRoomId: targetRoomId,
                    expectedSessionEpoch: expectedSessionEpoch,
                    threadRootId: threadRootId
                )
            } else {
                failedCount += 1
            }
        } catch {
            failedCount += 1
        }
    }
    if failedCount > 0 && store.sessionEpoch == expectedSessionEpoch {
        store.errorBanner = failedCount == 1
            ? "Couldn't attach selected photo or video."
            : "Couldn't attach \(failedCount) selected items."
    }
}
#endif
