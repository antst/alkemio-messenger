import AlkemioFFI
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Native in-app `PDFKit` document viewer (`WP-M7-1c`, zero web-client fallback for PDFs).
///
/// - Fetches the authenticated PDF bytes via Rust `fetchDocumentPdf(documentUuid:)` -> `FfiCachedPdfDocument`.
/// - Renders natively via `PDFView` (`autoScales = true`, zoom in/out/fit, `Page X of Y`).
/// - Supports Save As (`NSSavePanel` on macOS) / Share Sheet (`ShareLink`), canonical `"Open in browser"`
///   (hidden when absent), and toggleable attached independent Discussion drawer (`pdfDiscussionsByDocId[docId]`,
///   using Rust named `RoomInterest` slot `"pdf:\(docId)"`).
public struct PdfDocumentWindowView: View {
    @Bindable var store: MessengerStore
    public let documentId: String
    private let isCompactPhone: Bool
    private let onClose: (() -> Void)?

    @Environment(\.openURL) private var openURL
    @State private var showMobileDiscussionSheet: Bool = false
    @State private var windowInstanceToken: UUID?
    @State private var currentPage: Int = 1
    @State private var totalPages: Int = 0
    @State private var zoomCommand: PdfZoomCommand?
    @State private var saveToastMessage: String?

    public init(
        store: MessengerStore,
        documentId: String,
        isCompactPhone: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.documentId = documentId
        self.isCompactPhone = isCompactPhone
        self.onClose = onClose
    }

    private var cachedPdf: FfiCachedPdfDocument? {
        store.pdfDocumentsByDocId[documentId]
    }

    private var isLoading: Bool {
        store.pdfLoadingDocIds.contains(documentId)
    }

    private var errorMessage: String? {
        store.pdfErrorByDocId[documentId]
    }

    private var canonicalWebUrl: URL? {
        guard let raw = cachedPdf?.url ?? store.pdfWebUrlByDocId[documentId],
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    private var discussionMeta: (roomId: String, title: String)? {
        if let meta = store.pdfDiscussionMetaByDocId[documentId] {
            return meta
        }
        if let roomId = cachedPdf?.discussionRoomId, !roomId.isEmpty {
            return (roomId: roomId, title: cachedPdf?.title ?? ClarityStrings.spacesDiscussion)
        }
        return nil
    }

    private var pdfDiscussion: SpaceDiscussionContext? {
        store.pdfDiscussionsByDocId[documentId]
    }

    private var isDiscussionOpen: Bool {
        store.pdfDiscussionVisibleByDocId[documentId] == true && pdfDiscussion != nil
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                headerBar
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

                if let toast = saveToastMessage {
                    HStack(spacing: 8) {
                        ClarityIconView(.actionCheck, size: 13.5, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.accent)
                        Text(toast)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, ClarityTokens.Space.s16)
                    .padding(.vertical, 6)
                    .background(ClarityTokens.Colors.surfaceRaised)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                }

                pdfContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceCanvas)

            if !isCompactPhone, isDiscussionOpen, let discussion = pdfDiscussion {
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                SpaceDiscussionDrawerView(
                    store: store,
                    discussion: discussion,
                    slot: .pdf(documentId)
                )
                .frame(width: 320)
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .sheet(isPresented: $showMobileDiscussionSheet, onDismiss: {
            Task { await store.closePdfDiscussion(documentId: documentId) }
        }) {
            if let discussion = pdfDiscussion {
                SpaceDiscussionDrawerView(
                    store: store,
                    discussion: discussion,
                    slot: .pdf(documentId)
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .onAppear {
            windowInstanceToken = store.registerPdfWindowInstance(documentId: documentId)
        }
        .task(id: documentId) {
            if cachedPdf == nil && !isLoading && errorMessage == nil {
                await store.openPdfDocument(documentId: documentId)
            }
        }
        .onDisappear {
            store.closePdfDocument(documentId: documentId, instanceToken: windowInstanceToken)
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            if let onClose {
                Button(action: onClose) {
                    ClarityIconView(.actionChevronLeft, size: 16, lineWidth: 2.0)
                        .foregroundStyle(ClarityTokens.Colors.accent)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }

            ClarityIconView(.docMemo, size: 18, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.accent)

            VStack(alignment: .leading, spacing: 1) {
                Text(cachedPdf?.title.isEmpty == false ? (cachedPdf?.title ?? "") : ClarityStrings.pdfOpenDocument)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(ClarityStrings.pdfKindLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    if totalPages > 0 {
                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        Text(
                            ClarityStrings.format(
                                ClarityStrings.pdfPageOf,
                                ["current": "\(currentPage)", "total": "\(totalPages)"]
                            )
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    }
                }
            }

            Spacer(minLength: 8)

            if cachedPdf != nil && !isCompactPhone {
                HStack(spacing: 4) {
                    Button {
                        zoomCommand = PdfZoomCommand(action: .zoomOut)
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .help("Zoom out")

                    Button {
                        zoomCommand = PdfZoomCommand(action: .fit)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .help("Zoom to fit")

                    Button {
                        zoomCommand = PdfZoomCommand(action: .zoomIn)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .help("Zoom in")
                }
                .padding(.horizontal, 4)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
            }

            if let cachedPdf {
                let fileUrl = URL(fileURLWithPath: cachedPdf.localPath)
                #if os(macOS)
                Button {
                    savePdfOnMac(sourceUrl: fileUrl, suggestedFilename: cachedPdf.filename)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(ClarityStrings.pdfDownload)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                    }
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                #else
                ShareLink(item: fileUrl) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel(ClarityStrings.pdfShare)
                #endif
            }

            if let webUrl = canonicalWebUrl {
                ClarityIconButton(
                    icon: .messageExternalLink,
                    size: 14,
                    buttonSize: 28,
                    helpText: ClarityStrings.officeOpenInBrowser
                ) {
                    openURL(webUrl)
                }
            }

            if let meta = discussionMeta {
                Button {
                    if isDiscussionOpen {
                        showMobileDiscussionSheet = false
                        Task { await store.closePdfDiscussion(documentId: documentId) }
                    } else {
                        Task {
                            await store.openPdfDiscussion(
                                documentId: documentId,
                                roomId: meta.roomId,
                                title: meta.title
                            )
                            if isCompactPhone {
                                showMobileDiscussionSheet = true
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        ClarityIconView(.navChats, size: 13.5, lineWidth: 1.75)
                        if !isCompactPhone {
                            Text(ClarityStrings.spacesDiscussion)
                                .font(ClarityTokens.Typography.caption.font.weight(.medium))
                        }
                    }
                    .foregroundStyle(
                        isDiscussionOpen ? ClarityTokens.Colors.accent : ClarityTokens.Colors.textSecondary
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        isDiscussionOpen ? ClarityTokens.Colors.surfaceSelected : ClarityTokens.Colors.surfaceRaised,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(
                                isDiscussionOpen ? ClarityTokens.Colors.accent.opacity(0.45) : ClarityTokens.Colors.separator,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, ClarityTokens.Space.s16)
        .frame(height: ClarityTokens.Layout.headerHeight)
        .background(ClarityTokens.Colors.surfaceCanvas)
    }

    @ViewBuilder
    private var pdfContent: some View {
        if let err = errorMessage, cachedPdf == nil {
            VStack(spacing: 10) {
                ClarityIconView(.statusAlert, size: 26, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.warning)
                Text(ClarityStrings.pdfLoadFailed)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(err)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button(ClarityStrings.officeReload) {
                    Task { await store.openPdfDocument(documentId: documentId, forceReload: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let cachedPdf {
            NativePdfKitView(
                fileURL: URL(fileURLWithPath: cachedPdf.localPath),
                zoomCommand: zoomCommand,
                onPageMetricsChanged: { current, total in
                    if currentPage != current {
                        currentPage = current
                    }
                    if totalPages != total {
                        totalPages = total
                    }
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text(ClarityStrings.pdfLoading)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    #if os(macOS)
    private func savePdfOnMac(sourceUrl: URL, suggestedFilename: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = suggestedFilename.isEmpty ? "document.pdf" : suggestedFilename
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destUrl = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: destUrl.path) {
                try FileManager.default.removeItem(at: destUrl)
            }
            try FileManager.default.copyItem(at: sourceUrl, to: destUrl)
            saveToastMessage = "Saved to \(destUrl.lastPathComponent)"
        } catch {
            saveToastMessage = UserFacingError.message(for: error)
        }
    }
    #endif
}

private struct PdfZoomCommand: Equatable {
    enum Action: Equatable {
        case zoomIn
        case zoomOut
        case fit
    }

    let id = UUID()
    let action: Action
}

private struct NativePdfKitView {
    let fileURL: URL
    let zoomCommand: PdfZoomCommand?
    let onPageMetricsChanged: (Int, Int) -> Void

    final class Coordinator: NSObject {
        var loadedPath: String?
        var lastZoomCommandId: UUID?
        let onPageMetricsChanged: (Int, Int) -> Void
        weak var pdfView: PDFView?

        init(onPageMetricsChanged: @escaping (Int, Int) -> Void) {
            self.onPageMetricsChanged = onPageMetricsChanged
        }

        @objc func handlePageChanged(_ notification: Notification) {
            reportMetrics()
        }

        func reportMetrics() {
            guard let pdfView, let doc = pdfView.document else {
                DispatchQueue.main.async { [weak self] in
                    self?.onPageMetricsChanged(1, 0)
                }
                return
            }
            let total = doc.pageCount
            let current: Int
            if let page = pdfView.currentPage {
                current = doc.index(for: page) + 1
            } else {
                current = total > 0 ? 1 : 0
            }
            DispatchQueue.main.async { [weak self] in
                self?.onPageMetricsChanged(current, total)
            }
        }

        func applyIfNeeded(to pdfView: PDFView, fileURL: URL, zoomCommand: PdfZoomCommand?) {
            if loadedPath != fileURL.path {
                loadedPath = fileURL.path
                pdfView.document = PDFDocument(url: fileURL)
                pdfView.autoScales = true
                reportMetrics()
            }
            if let cmd = zoomCommand, cmd.id != lastZoomCommandId {
                lastZoomCommandId = cmd.id
                switch cmd.action {
                case .zoomIn:
                    pdfView.autoScales = false
                    pdfView.zoomIn(nil)
                case .zoomOut:
                    pdfView.autoScales = false
                    pdfView.zoomOut(nil)
                case .fit:
                    pdfView.autoScales = true
                    pdfView.scaleFactor = pdfView.scaleFactorForSizeToFit
                }
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPageMetricsChanged: onPageMetricsChanged)
    }

    private func configure(_ pdfView: PDFView, coordinator: Coordinator) {
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        coordinator.pdfView = pdfView
        NotificationCenter.default.addObserver(
            coordinator,
            selector: #selector(Coordinator.handlePageChanged(_:)),
            name: Notification.Name.PDFViewPageChanged,
            object: pdfView
        )
        coordinator.applyIfNeeded(to: pdfView, fileURL: fileURL, zoomCommand: zoomCommand)
    }
}

#if os(macOS)
extension NativePdfKitView: NSViewRepresentable {
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = NSColor.windowBackgroundColor
        configure(view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        context.coordinator.applyIfNeeded(to: nsView, fileURL: fileURL, zoomCommand: zoomCommand)
    }
}
#else
extension NativePdfKitView: UIViewRepresentable {
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = UIColor.systemBackground
        configure(view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        context.coordinator.applyIfNeeded(to: uiView, fileURL: fileURL, zoomCommand: zoomCommand)
    }
}
#endif
