import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native Clarity Pop-Out Whiteboard Window (macOS) & Full-Screen Viewer (iOS/iPadOS) (`WP-COLLAB-2b`).
///
/// Layout invariants:
/// - Single 52 pt Clarity header (Back on iOS, Whiteboard icon + title/context, `"View only"` pill,
///   Presence avatars with Follow Presenter, Frames jumper popover, `⋯` Export/Actions menu).
/// - Full-bleed Core Graphics AKDL v1/v2 canvas with local smooth pan/zoom camera.
/// - Floating Zoom HUD (`-`, `100%`, `+`, `Zoom to Fit`, and `"Scroll back to content"` when offscreen).
/// - `scope: "board"` viewer keyboard shortcuts (`⌘+`, `⌘-`, `⌘0`, `⇧1`, `PageDown`/`PageUp` frames).
public struct WhiteboardWindowView: View {
    @Bindable public var session: WhiteboardDocumentSession
    public let onClose: (() -> Void)?
    private let isCompactPhone: Bool

    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPresencePopover: Bool = false
    @State private var showFramesPopover: Bool = false
    @State private var showOverflowMenu: Bool = false
    @State private var isExportingPdf: Bool = false
    @State private var canvasSize: CGSize = CGSize(width: 900, height: 640)

    public init(
        session: WhiteboardDocumentSession,
        isCompactPhone: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.session = session
        self.isCompactPhone = isCompactPhone
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            boardHeader
            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(height: 1)

            if isCompactPhone {
                HStack(spacing: ClarityTokens.Space.s8) {
                    ClarityIconView(.docViewOnly, size: 13.5, lineWidth: 1.75)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                    Text(ClarityStrings.boardViewOnlyPhone)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, ClarityTokens.Space.s12)
                .padding(.vertical, 6)
                .background(ClarityTokens.Colors.surfaceSidebar)
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
            }

            if let banner = session.activeBanner {
                inlineBanner(banner)
                Rectangle()
                    .fill(ClarityTokens.Colors.separator)
                    .frame(height: 1)
            }

            GeometryReader { geo in
                ZStack {
                    WhiteboardCanvasView(session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if session.isOpening && session.itemOrder.isEmpty {
                        HStack(spacing: ClarityTokens.Space.s8) {
                            ProgressView().controlSize(.small)
                            Text(ClarityStrings.docOpening)
                                .font(ClarityTokens.Typography.secondary.font)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                        .overlay(Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1))
                    }

                    // Top-center Following pill
                    if let followedName = session.followedCollaboratorName {
                        VStack {
                            HStack(spacing: ClarityTokens.Space.s8) {
                                ClarityIconView(.docFollow, size: 13.5, lineWidth: 1.75)
                                    .foregroundStyle(ClarityTokens.Colors.accent)
                                Text(ClarityStrings.boardFollowing.replacingOccurrences(of: "{name}", with: followedName))
                                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                Button(ClarityStrings.boardStopFollowing) {
                                    session.stopFollowing()
                                }
                                .buttonStyle(.plain)
                                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                .foregroundStyle(ClarityTokens.Colors.accent)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                            .overlay(Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1))
                            .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                            .padding(.top, 12)
                            Spacer()
                        }
                    }

                    // Bottom floating HUD: "Scroll back to content" + Zoom controls
                    VStack {
                        Spacer()
                        HStack(alignment: .bottom, spacing: ClarityTokens.Space.s12) {
                            if session.isContentOffscreen(viewportSize: geo.size) {
                                Button {
                                    session.fitToScene(viewportSize: geo.size)
                                } label: {
                                    HStack(spacing: 6) {
                                        ClarityIconView(.mediaMaximize, size: 14, lineWidth: 1.8)
                                        Text(ClarityStrings.boardScrollToContent)
                                            .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                                    }
                                    .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(ClarityTokens.Colors.accent, in: Capsule(style: .circular))
                                    .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer()

                            zoomHud(viewportSize: geo.size)
                        }
                        .padding(ClarityTokens.Space.s16)
                    }

                    if let toast = session.toastMessage {
                        VStack {
                            Spacer()
                            Text(toast)
                                .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
                                .overlay(Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1))
                                .padding(.bottom, 64)
                                .onTapGesture { session.toastMessage = nil }
                        }
                    }
                }
                .onAppear { canvasSize = geo.size }
                .onChange(of: geo.size) { _, next in canvasSize = next }
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        #if os(macOS)
        .background(
            WhiteboardWindowHelper(
                onWillClose: {
                    session.closeWindowNow()
                    onClose?()
                },
                onZoomIn: { session.zoomBy(factor: 1.25, viewportSize: canvasSize) },
                onZoomOut: { session.zoomBy(factor: 0.8, viewportSize: canvasSize) },
                onResetZoom: { session.resetZoom(viewportSize: canvasSize) },
                onZoomFit: { session.fitToScene(viewportSize: canvasSize) },
                onNextFrame: { session.nextFrame(viewportSize: canvasSize) },
                onPrevFrame: { session.previousFrame(viewportSize: canvasSize) }
            )
        )
        #endif
        .task(id: session.documentId) {
            session.ensureOpened()
        }
        .onDisappear {
            if !session.isClosed {
                session.closeWindowNow()
                onClose?()
            }
        }
    }

    // MARK: - 52 pt Clarity Header

    private var boardHeader: some View {
        HStack(spacing: ClarityTokens.Space.s12) {
            #if os(iOS)
            Button {
                session.closeWindowNow()
                onClose?()
                dismiss()
            } label: {
                ClarityIconView(.actionClose, size: 17, lineWidth: 1.9)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            #endif

            ClarityIconView(.docWhiteboard, size: 18, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.accent)

            VStack(alignment: .leading, spacing: 1) {
                Text(session.displayTitle)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                Text(session.contextLine)
                    .font(ClarityTokens.Typography.badge.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            // Presence stack + Follow Presenter popover
            let cursors = session.overlay?.cursors ?? []
            if !cursors.isEmpty {
                Button {
                    showPresencePopover.toggle()
                } label: {
                    HStack(spacing: -6) {
                        ForEach(Array(cursors.prefix(4)), id: \.clientId) { cursor in
                            Circle()
                                .fill(MemoFlowRenderer.color(fromHex: cursor.color, isDark: colorScheme == .dark))
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Text(Self.initials(for: cursor.displayName))
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(
                                            WhiteboardCanvasView.contrastingInk(
                                                forHex: cursor.color,
                                                isDark: colorScheme == .dark
                                            )
                                        )
                                )
                                .overlay(
                                    Circle().stroke(ClarityTokens.Colors.surfaceCanvas, lineWidth: 1.5)
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showPresencePopover) {
                    presencePopover(cursors: cursors)
                }
                .accessibilityLabel(
                    ClarityStrings.docPeopleHere.replacingOccurrences(of: "{count}", with: "\(cursors.count)")
                )
            }

            // View-only pill (compact single-line)
            if !isCompactPhone {
                HStack(spacing: 5) {
                    ClarityIconView(.docViewOnly, size: 13, lineWidth: 1.75)
                    Text(ClarityStrings.boardViewOnly)
                        .font(ClarityTokens.Typography.badge.font.weight(.medium))
                        .lineLimit(1)
                }
                .fixedSize()
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
            }

            // Frames jumper button
            Button {
                showFramesPopover.toggle()
            } label: {
                HStack(spacing: 5) {
                    ClarityIconView(.boardFrames, size: 14, lineWidth: 1.75)
                    if !isCompactPhone {
                        Text(ClarityStrings.boardFrames)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(
                    showFramesPopover ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                )
                .padding(.horizontal, isCompactPhone ? 8 : 10)
                .padding(.vertical, 5)
                .background(
                    showFramesPopover ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showFramesPopover, arrowEdge: .bottom) {
                framesPopover
            }
            .accessibilityLabel(ClarityStrings.boardFrames)

            // Crisp overflow / Export menu
            Button {
                showOverflowMenu.toggle()
            } label: {
                ClarityIconView(.actionMore, size: 16, lineWidth: 1.85)
                    .foregroundStyle(
                        showOverflowMenu ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                    )
                    .frame(width: isCompactPhone ? 36 : 28, height: isCompactPhone ? 36 : 28)
                    .background(
                        showOverflowMenu ? ClarityTokens.Colors.surfaceSelected : Color.clear,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showOverflowMenu, arrowEdge: .bottom) {
                overflowMenuPopover
            }
            .accessibilityLabel("More actions")
        }
        .padding(.horizontal, isCompactPhone ? ClarityTokens.Space.s12 : ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    // MARK: - Floating Zoom HUD

    private func zoomHud(viewportSize: CGSize) -> some View {
        HStack(spacing: 2) {
            hudButton(.actionMinus, help: ClarityStrings.boardZoomOut) {
                session.zoomBy(factor: 0.8, viewportSize: viewportSize)
            }
            Button {
                session.resetZoom(viewportSize: viewportSize)
            } label: {
                Text("\(Int(round(session.camera.zoom * 100)))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .frame(minWidth: 46, minHeight: 28)
            }
            .buttonStyle(.plain)
            .help(ClarityStrings.boardZoomReset)

            hudButton(.actionPlus, help: ClarityStrings.boardZoomIn) {
                session.zoomBy(factor: 1.25, viewportSize: viewportSize)
            }

            Rectangle()
                .fill(ClarityTokens.Colors.separator)
                .frame(width: 1, height: 16)
                .padding(.horizontal, 2)

            hudButton(.mediaMaximize, help: ClarityStrings.boardZoomFit) {
                session.fitToScene(viewportSize: viewportSize)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(ClarityTokens.Colors.surfaceOverlay, in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1))
        .shadow(color: ClarityTokens.Elevation.e1.color, radius: ClarityTokens.Elevation.e1.radius, x: 0, y: 2)
    }

    private func hudButton(_ icon: ClarityIcon, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ClarityIconView(icon, size: 14, lineWidth: 1.8)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: - Popovers (Presence/Follow, Frames, Overflow Export)

    private func presencePopover(cursors: [BoardCursor]) -> some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            Text(ClarityStrings.docPeopleHere.replacingOccurrences(of: "{count}", with: "\(cursors.count)"))
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)

            ForEach(cursors, id: \.clientId) { cursor in
                let isFollowing = session.followedClientId == cursor.clientId
                HStack(spacing: ClarityTokens.Space.s8) {
                    Circle()
                        .fill(MemoFlowRenderer.color(fromHex: cursor.color, isDark: colorScheme == .dark))
                        .frame(width: 10, height: 10)
                    Text(cursor.displayName.isEmpty ? "Collaborator" : cursor.displayName)
                        .font(ClarityTokens.Typography.secondary.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Spacer()
                    Button(
                        isFollowing
                            ? ClarityStrings.boardStopFollowing
                            : ClarityStrings.boardFollow.replacingOccurrences(of: "{name}", with: cursor.displayName)
                    ) {
                        session.follow(clientId: isFollowing ? nil : cursor.clientId)
                        showPresencePopover = false
                    }
                    .buttonStyle(.plain)
                    .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.accent)
                }
            }
        }
        .padding(ClarityTokens.Space.s12)
        .frame(minWidth: 250)
    }

    private var framesPopover: some View {
        VStack(alignment: .leading, spacing: ClarityTokens.Space.s8) {
            Text(ClarityStrings.boardFrames)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)

            if session.frames.isEmpty {
                Text(ClarityStrings.boardFramesEmpty)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(session.frames, id: \.id) { frame in
                            HStack(spacing: ClarityTokens.Space.s8) {
                                Button {
                                    session.fitToFrame(frame, viewportSize: canvasSize)
                                    showFramesPopover = false
                                } label: {
                                    HStack(spacing: 6) {
                                        ClarityIconView(.boardFrames, size: 13.5, lineWidth: 1.75)
                                            .foregroundStyle(ClarityTokens.Colors.accent)
                                        Text(frame.name.isEmpty ? "Frame" : frame.name)
                                            .font(ClarityTokens.Typography.secondary.font)
                                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    showFramesPopover = false
                                    exportPdfFile(frameId: frame.id, frameName: frame.name)
                                } label: {
                                    ClarityIconView(.docExport, size: 13, lineWidth: 1.75)
                                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                                        .frame(width: 24, height: 24)
                                }
                                .buttonStyle(.plain)
                                .help(ClarityStrings.boardExportFramePdf)
                                .accessibilityLabel(ClarityStrings.boardExportFramePdf)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 5)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
        .padding(ClarityTokens.Space.s12)
        .frame(width: 260)
    }

    private var overflowMenuPopover: some View {
        VStack(alignment: .leading, spacing: 2) {
            overflowRow(title: ClarityStrings.docExportPdf, icon: .docExport, disabled: isExportingPdf) {
                showOverflowMenu = false
                exportPdfFile(frameId: nil, frameName: nil)
            }
            overflowRow(title: ClarityStrings.boardExportSvg, icon: .docWhiteboard) {
                showOverflowMenu = false
                exportSvgFile()
            }
            if let url = session.browserUrl {
                Divider().padding(.vertical, 4)
                overflowRow(title: ClarityStrings.docCopyLink, icon: .messageLink) {
                    showOverflowMenu = false
                    copyToPasteboard(url.absoluteString)
                }
                overflowRow(title: ClarityStrings.docOpenInBrowser, icon: .messageExternalLink) {
                    showOverflowMenu = false
                    openURL(url)
                }
            }
        }
        .padding(ClarityTokens.Space.s8)
        .frame(minWidth: 210)
    }

    private func overflowRow(
        title: String,
        icon: ClarityIcon,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: ClarityTokens.Space.s8) {
                ClarityIconView(icon, size: 14, lineWidth: 1.75)
                    .foregroundStyle(disabled ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.textSecondary)
                Text(title)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(disabled ? ClarityTokens.Colors.textTertiary : ClarityTokens.Colors.textPrimary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func inlineBanner(_ banner: MemoBannerPresentation) -> some View {
        let tint: Color = {
            switch banner.severity {
            case .info: return ClarityTokens.Colors.accent
            case .warning: return ClarityTokens.Colors.warning
            case .danger: return ClarityTokens.Colors.danger
            }
        }()
        return HStack(spacing: ClarityTokens.Space.s8) {
            ClarityIconView(.statusAlert, size: 14, lineWidth: 1.75)
                .foregroundStyle(tint)
            Text(banner.message)
                .font(ClarityTokens.Typography.caption.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 8)
            if banner.primaryAction == .retryNow || banner.primaryAction == .tryAgain {
                Button(banner.primaryAction?.label ?? ClarityStrings.docActionRetryNow) {
                    session.retry()
                }
                .buttonStyle(.plain)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.accent)
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(minHeight: ClarityTokens.Layout.docBannerHeight)
        .background(tint.opacity(0.10))
    }

    // MARK: - Exports & Helpers

    private func exportSvgFile() {
        guard let svg = session.exportSvg(frameId: nil) else { return }
        saveExportedData(Data(svg.utf8), filename: sanitizedFilename(session.displayTitle, ext: "svg"), contentType: .svg)
    }

    private func exportPdfFile(frameId: String?, frameName: String?) {
        guard !isExportingPdf else { return }
        isExportingPdf = true
        Task { @MainActor in
            defer { isExportingPdf = false }
            guard let data = await session.exportPdf(frameId: frameId) else { return }
            let stem = (frameName?.isEmpty == false) ? "\(session.displayTitle) - \(frameName!)" : session.displayTitle
            saveExportedData(data, filename: sanitizedFilename(stem, ext: "pdf"), contentType: .pdf)
        }
    }

    private func sanitizedFilename(_ title: String, ext: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = title.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let stem = String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(stem.isEmpty ? "Whiteboard" : stem).\(ext)"
    }

    private func saveExportedData(_ data: Data, filename: String, contentType: UTType) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [contentType]
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                session.toastMessage = ClarityStrings.docExportFailed
            }
        }
        #else
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try data.write(to: tmp, options: .atomic)
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let root = scene.windows.first(where: \.isKeyWindow)?.rootViewController
            {
                var presenter = root
                while let presented = presenter.presentedViewController { presenter = presented }
                let activity = UIActivityViewController(activityItems: [tmp], applicationActivities: nil)
                activity.popoverPresentationController?.sourceView = presenter.view
                presenter.present(activity, animated: true)
            }
        } catch {
            session.toastMessage = ClarityStrings.docExportFailed
        }
        #endif
    }

    private func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    private static func initials(for name: String) -> String {
        let parts = name.split(whereSeparator: { $0.isWhitespace }).map(String.init).filter { !$0.isEmpty }
        if parts.count >= 2 { return String((parts[0].prefix(1) + parts[1].prefix(1))).uppercased() }
        if let first = parts.first { return String(first.prefix(2)).uppercased() }
        return "?"
    }
}

#if os(macOS)
/// Forwarding `NSWindowDelegate` + local `NSEvent` keyDown monitor for `scope: "board"` viewer
/// shortcuts (`Cmd++`, `Cmd+-`, `Cmd+0`, `Shift+1`, `PageDown`/`PageUp` frames).
private struct WhiteboardWindowHelper: NSViewRepresentable {
    let onWillClose: () -> Void
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onResetZoom: () -> Void
    let onZoomFit: () -> Void
    let onNextFrame: () -> Void
    let onPrevFrame: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onWillClose: onWillClose,
            onZoomIn: onZoomIn,
            onZoomOut: onZoomOut,
            onResetZoom: onResetZoom,
            onZoomFit: onZoomFit,
            onNextFrame: onNextFrame,
            onPrevFrame: onPrevFrame
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install(hostView: view)
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onWillClose = onWillClose
        context.coordinator.onZoomIn = onZoomIn
        context.coordinator.onZoomOut = onZoomOut
        context.coordinator.onResetZoom = onResetZoom
        context.coordinator.onZoomFit = onZoomFit
        context.coordinator.onNextFrame = onNextFrame
        context.coordinator.onPrevFrame = onPrevFrame
        context.coordinator.hostView = nsView
        if let window = nsView.window {
            context.coordinator.attach(to: window)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        var onWillClose: () -> Void
        var onZoomIn: () -> Void
        var onZoomOut: () -> Void
        var onResetZoom: () -> Void
        var onZoomFit: () -> Void
        var onNextFrame: () -> Void
        var onPrevFrame: () -> Void
        weak var hostView: NSView?
        private weak var attachedWindow: NSWindow?
        private weak var previousDelegate: (any NSWindowDelegate)?
        private var monitor: Any?
        private var didClose = false

        init(
            onWillClose: @escaping () -> Void,
            onZoomIn: @escaping () -> Void,
            onZoomOut: @escaping () -> Void,
            onResetZoom: @escaping () -> Void,
            onZoomFit: @escaping () -> Void,
            onNextFrame: @escaping () -> Void,
            onPrevFrame: @escaping () -> Void
        ) {
            self.onWillClose = onWillClose
            self.onZoomIn = onZoomIn
            self.onZoomOut = onZoomOut
            self.onResetZoom = onResetZoom
            self.onZoomFit = onZoomFit
            self.onNextFrame = onNextFrame
            self.onPrevFrame = onPrevFrame
        }

        func install(hostView: NSView) {
            self.hostView = hostView
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        func attach(to window: NSWindow?) {
            guard let window, attachedWindow !== window else { return }
            if window.delegate !== self {
                previousDelegate = window.delegate
                window.delegate = self
            }
            attachedWindow = window
            didClose = false
        }

        func teardown() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            if let window = attachedWindow, window.delegate === self {
                window.delegate = previousDelegate
            }
            attachedWindow = nil
            previousDelegate = nil
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard let hostWindow = hostView?.window, event.window === hostWindow else { return event }
            if hostWindow.firstResponder is NSTextView { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let chars = event.charactersIgnoringModifiers ?? ""

            if flags == .command && (chars == "+" || chars == "=") {
                onZoomIn()
                return nil
            }
            if flags == .command && chars == "-" {
                onZoomOut()
                return nil
            }
            if flags == .command && chars == "0" {
                onResetZoom()
                return nil
            }
            if flags == .shift && (chars == "1" || chars == "!") {
                onZoomFit()
                return nil
            }
            if event.keyCode == 121 && flags.isEmpty { // Page Down
                onNextFrame()
                return nil
            }
            if event.keyCode == 116 && flags.isEmpty { // Page Up
                onPrevFrame()
                return nil
            }
            return event
        }

        func windowWillClose(_ notification: Notification) {
            if !didClose {
                didClose = true
                onWillClose()
            }
            previousDelegate?.windowWillClose?(notification)
        }

        override func responds(to aSelector: Selector!) -> Bool {
            if super.responds(to: aSelector) { return true }
            return previousDelegate?.responds(to: aSelector) ?? false
        }

        override func forwardingTarget(for aSelector: Selector!) -> Any? {
            if let previousDelegate, previousDelegate.responds(to: aSelector) {
                return previousDelegate
            }
            return super.forwardingTarget(for: aSelector)
        }
    }
}
#endif
