import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Full-screen / modal lightbox payload for inspecting images in full resolution.
public struct LightboxMediaItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let mxcUri: String
    public let filename: String

    public init(mxcUri: String, filename: String?) {
        self.id = mxcUri
        self.mxcUri = mxcUri
        self.filename = (filename?.isEmpty == false ? filename! : "image.png")
    }
}

/// Telegram-style full-resolution image viewer with zoom, Copy Image, and Save As.
public struct MediaLightboxView: View {
    let media: LightboxMediaItem
    let store: MessengerStore
    let onDismiss: () -> Void

    @State private var localURL: URL?
    @State private var zoomScale: CGFloat = 1.0
    @State private var copied: Bool = false
    @State private var saveError: String?

    public init(
        media: LightboxMediaItem,
        store: MessengerStore,
        onDismiss: @escaping () -> Void
    ) {
        self.media = media
        self.store = store
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top toolbar
            HStack(spacing: 12) {
                Text(media.filename)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 4) {
                    Button {
                        zoomScale = max(0.5, zoomScale - 0.25)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(zoomScale <= 0.5)

                    Button("\(Int(zoomScale * 100))%") {
                        zoomScale = 1.0
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .monospacedDigit()

                    Button {
                        zoomScale = min(4.0, zoomScale + 0.25)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(zoomScale >= 4.0)
                }

                #if os(macOS)
                Button {
                    copyImageToClipboard()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(localURL == nil)

                Button {
                    saveImageAs()
                } label: {
                    Label("Save As…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(localURL == nil)
                #endif

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)

            if let saveError {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.vertical, 4)
            }

            Divider()

            // Image canvas
            ZStack {
                Color.black.opacity(0.88)
                if let localURL, let image = loadPlatformImage(from: localURL) {
                    ScrollView([.horizontal, .vertical]) {
                        image
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(zoomScale)
                            .frame(
                                minWidth: 680 * zoomScale,
                                minHeight: 480 * zoomScale
                            )
                            .padding(20)
                    }
                } else {
                    VStack(spacing: 10) {
                        let progress = store.activeDownloadProgress(
                            mxcUri: media.mxcUri,
                            thumbWidth: nil,
                            thumbHeight: nil
                        )
                        if let fraction = progress?.fractionCompleted {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .frame(width: 200)
                                .tint(.white)
                            Text("Downloading original image… \(Int((fraction * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.8))
                        } else {
                            ProgressView()
                                .controlSize(.large)
                            Text("Loading original image…")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        Button("Cancel") {
                            Task {
                                await store.cancelMediaDownload(
                                    mxcUri: media.mxcUri,
                                    thumbWidth: nil,
                                    thumbHeight: nil
                                )
                                onDismiss()
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .frame(minWidth: 740, minHeight: 560)
        .task(id: media.mxcUri) {
            localURL = await store.resolveMediaURL(
                mxcUri: media.mxcUri,
                thumbWidth: nil,
                thumbHeight: nil
            )
        }
    }

    /// Atomically saves `sourceURL` to `destinationURL` by copying to a sibling temp file first
    /// and swapping via `replaceItemAt` (when `allowOverwrite == true`) or exclusive
    /// `renamex_np(..., RENAME_EXCL)` (when `allowOverwrite == false`, refusing to overwrite an
    /// unapproved file created after `NSSavePanel` closed).
    public nonisolated static func saveImageAtomically(
        from sourceURL: URL,
        to destinationURL: URL,
        allowOverwrite: Bool = true
    ) throws {
        let fm = FileManager()
        let parentDir = destinationURL.deletingLastPathComponent()
        let tempURL = parentDir.appendingPathComponent(".alkemio-save-\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: sourceURL, to: tempURL)
            if allowOverwrite {
                if fm.fileExists(atPath: destinationURL.path) {
                    _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
                } else {
                    try fm.moveItem(at: tempURL, to: destinationURL)
                }
            } else {
                if Darwin.renamex_np(tempURL.path, destinationURL.path, UInt32(RENAME_EXCL)) != 0 {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EEXIST)
                }
            }
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
    }

    /// Per-destination FIFO export queue so overlapping Save As operations targeting the same
    /// file path (including via symlinked parent directories) always complete in strict approval
    /// order (newer export always wins).
    private actor DestinationExportQueue {
        static let shared = DestinationExportQueue()
        private var tailByPath: [String: Task<Void, Never>] = [:]

        func run(
            destinationURL: URL,
            operation: @escaping @Sendable () async throws -> Void
        ) async throws {
            let key = destinationURL
                .deletingLastPathComponent()
                .resolvingSymlinksInPath()
                .appendingPathComponent(destinationURL.lastPathComponent)
                .standardizedFileURL.path
            let previous = tailByPath[key]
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
            tailByPath[key] = completion
            let result = await work.value
            if tailByPath[key] == completion {
                tailByPath.removeValue(forKey: key)
            }
            try result.get()
        }
    }

    /// Off-main-actor FIFO-serialized async wrapper around `saveImageAtomically(from:to:allowOverwrite:)`
    /// so large exports never block `@MainActor` and overlapping exports to the same destination
    /// always finish in strict approval order.
    public nonisolated static func saveImageAtomicallyAsync(
        from sourceURL: URL,
        to destinationURL: URL,
        allowOverwrite: Bool = true,
        beforeCopy: (@Sendable () async -> Void)? = nil
    ) async throws {
        try await DestinationExportQueue.shared.run(destinationURL: destinationURL) {
            if let beforeCopy {
                await beforeCopy()
            }
            try saveImageAtomically(from: sourceURL, to: destinationURL, allowOverwrite: allowOverwrite)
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

    private func saveImageAs() {
        guard let localURL else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = media.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        let allowOverwrite = FileManager.default.fileExists(atPath: dest.path)
        Task { @MainActor in
            do {
                try await Self.saveImageAtomicallyAsync(
                    from: localURL,
                    to: dest,
                    allowOverwrite: allowOverwrite
                )
                saveError = nil
            } catch {
                saveError = "Save failed: \(error.localizedDescription)"
            }
        }
    }
    #endif
}
