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
                // Note: XNU has no kernel-atomic inode-conditional rename syscall; pre-commit
                // `lstat` `(dev, ino)` verification + `replaceItemAt` is Apple's canonical
                // crash-safe replacement path once the user explicitly approved Replace in NSSavePanel.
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

    /// Global serial FIFO export queue so overlapping Save As operations always complete in strict
    /// approval order regardless of case-insensitive APFS aliases, Unicode normalization, symlinks,
    /// or hardlinks.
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

    /// Off-main-actor globally FIFO-serialized async wrapper around `saveImageAtomically(from:to:target:)`
    /// so large exports never block `@MainActor` and overlapping exports always finish in strict
    /// approval order.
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

    private func saveImageAs() {
        guard let localURL else { return }
        let panel = NSSavePanel()
        let targetDelegate = SavePanelTargetDelegate()
        panel.delegate = targetDelegate
        panel.nameFieldStringValue = media.filename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        // Fail-closed: if panel validation did not record an explicit target, refuse overwrites.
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
                saveError = "Couldn't save image. \(UserFacingError.message(for: error))"
            }
        }
    }
    #endif
}
