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
/// - Loads `PDFDocument(url:)` off the main actor (`Task.detached`) and renders natively via `PDFView`
///   (`autoScales = true`, zoom in/out/fit, `Page X of Y`), showing a calm inline error state if parsing fails.
/// - Supports Save As (`NSSavePanel` on macOS) / Share Sheet (`ShareLink`), canonical `"Open in browser"`
///   validated via Rust `safeWopiBrowserUrl` (hidden when absent, bypassing `handleInAppURL`), and
///   toggleable attached independent Discussion drawer (`pdfDiscussionsByDocId[docId]`, using Rust
///   named `RoomInterest` slot `"pdf:\(docId)"`).
public struct PdfDocumentWindowView: View {
    @Bindable var store: MessengerStore
    public let documentId: String
    private let isCompactPhone: Bool
    private let onClose: (() -> Void)?

    @State private var showMobileDiscussionSheet: Bool = false
    @State private var windowInstanceToken: UUID?
    @State private var currentPage: Int = 1
    @State private var totalPages: Int = 0
    @State private var zoomCommand: PdfZoomCommand?
    @State private var saveToastMessage: String?
    @State private var saveToastTask: Task<Void, Never>?
    @State private var loadedPdfDocument: PDFDocument?
    @State private var loadedPdfPath: String?
    @State private var loadedReloadGeneration: Int = -1
    @State private var pdfParseFailed: Bool = false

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

    private var reloadGeneration: Int {
        store.pdfReloadGenerationByDocId[documentId] ?? 0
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
        guard let safe = safeWopiBrowserUrl(
            canonicalWebUrl: cachedPdf?.url ?? store.pdfWebUrlByDocId[documentId],
            editorUrl: ""
        ) else {
            return nil
        }
        return URL(string: safe)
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

                if let err = errorMessage, cachedPdf != nil {
                    HStack(spacing: 8) {
                        ClarityIconView(.statusAlert, size: 13.5, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.warning)
                        Text(err)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(2)
                        Spacer(minLength: 6)
                        Button(ClarityStrings.officeReload) {
                            Task { await store.reloadPdfDocument(documentId: documentId) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        Button {
                            store.pdfErrorByDocId[documentId] = nil
                        } label: {
                            ClarityIconView(.actionClose, size: 11, lineWidth: 1.9)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ClarityStrings.inspectorClose)
                    }
                    .padding(.horizontal, ClarityTokens.Space.s16)
                    .padding(.vertical, 6)
                    .background(ClarityTokens.Colors.warning.opacity(0.14))
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                }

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
        .task(id: "\(documentId):\(cachedPdf?.localPath ?? ""):\(reloadGeneration)") {
            await loadPdfDocumentOffMainActor()
        }
        .onDisappear {
            saveToastTask?.cancel()
            saveToastTask = nil
            store.closePdfDocument(documentId: documentId, instanceToken: windowInstanceToken)
        }
    }

    private func loadPdfDocumentOffMainActor() async {
        guard let path = cachedPdf?.localPath, !path.isEmpty else {
            loadedPdfDocument = nil
            loadedPdfPath = nil
            loadedReloadGeneration = -1
            pdfParseFailed = false
            return
        }
        let targetGen = reloadGeneration
        if loadedPdfPath == path && loadedReloadGeneration == targetGen && loadedPdfDocument != nil {
            return
        }
        pdfParseFailed = false
        let fileUrl = URL(fileURLWithPath: path)
        let parsed: PDFDocument? = await Task.detached(priority: .userInitiated) {
            PDFDocument(url: fileUrl)
        }.value
        guard !Task.isCancelled, cachedPdf?.localPath == path, reloadGeneration == targetGen else { return }
        if let parsed {
            loadedPdfDocument = parsed
            loadedPdfPath = path
            loadedReloadGeneration = targetGen
            pdfParseFailed = false
        } else {
            loadedPdfDocument = nil
            loadedPdfPath = path
            loadedReloadGeneration = targetGen
            pdfParseFailed = true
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
                .accessibilityLabel(ClarityStrings.inspectorClose)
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
                            .foregroundStyle(ClarityTokens.Colors.textSecondary)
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

            if loadedPdfDocument != nil && !isCompactPhone {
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
                    .help(ClarityStrings.mediaZoomOut)
                    .accessibilityLabel(ClarityStrings.mediaZoomOut)

                    Button {
                        zoomCommand = PdfZoomCommand(action: .fit)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .help(ClarityStrings.boardZoomFit)
                    .accessibilityLabel(ClarityStrings.boardZoomFit)

                    Button {
                        zoomCommand = PdfZoomCommand(action: .zoomIn)
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .help(ClarityStrings.mediaZoomIn)
                    .accessibilityLabel(ClarityStrings.mediaZoomIn)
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

            // Secondary `⋯` menu: manual Reload + Open in browser (`SPACES-UX-CONCEPT.md §3.5`)
            Menu {
                Button {
                    Task { await store.reloadPdfDocument(documentId: documentId) }
                } label: {
                    Label(ClarityStrings.officeReload, systemImage: "arrow.clockwise")
                }
                if let webUrl = canonicalWebUrl {
                    Button {
                        MessengerStore.openExternalURLInOS(webUrl)
                    } label: {
                        Label(ClarityStrings.officeOpenInBrowser, systemImage: "arrow.up.right.square")
                    }
                }
            } label: {
                ClarityIconView(.actionMore, size: 15, lineWidth: 1.85)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
            .accessibilityLabel("More actions")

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
                        isDiscussionOpen ? ClarityTokens.Colors.accentText : ClarityTokens.Colors.textSecondary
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
            pdfErrorState(detail: err)
        } else if pdfParseFailed {
            pdfErrorState(detail: nil)
        } else if let doc = loadedPdfDocument {
            NativePdfKitView(
                document: doc,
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

    private func pdfErrorState(detail: String?) -> some View {
        VStack(spacing: 10) {
            ClarityIconView(.statusAlert, size: 26, lineWidth: 1.75)
                .foregroundStyle(ClarityTokens.Colors.warning)
            Text(ClarityStrings.pdfLoadFailed)
                .font(ClarityTokens.Typography.rowTitle.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            Button(ClarityStrings.officeReload) {
                pdfParseFailed = false
                loadedPdfDocument = nil
                loadedPdfPath = nil
                loadedReloadGeneration = -1
                Task { await store.reloadPdfDocument(documentId: documentId) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func showTransientSaveToast(_ message: String) {
        saveToastTask?.cancel()
        saveToastMessage = message
        saveToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            saveToastMessage = nil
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
            showTransientSaveToast(
                ClarityStrings.format(ClarityStrings.pdfSavedTo, ["filename": destUrl.lastPathComponent])
            )
        } catch {
            showTransientSaveToast(UserFacingError.message(for: error))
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
    let document: PDFDocument
    let zoomCommand: PdfZoomCommand?
    let onPageMetricsChanged: (Int, Int) -> Void

    final class Coordinator: NSObject {
        weak var loadedDocument: PDFDocument?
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

        func applyIfNeeded(to pdfView: PDFView, document: PDFDocument, zoomCommand: PdfZoomCommand?) {
            if loadedDocument !== document {
                loadedDocument = document
                pdfView.document = document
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
        coordinator.applyIfNeeded(to: pdfView, document: document, zoomCommand: zoomCommand)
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
        context.coordinator.applyIfNeeded(to: nsView, document: document, zoomCommand: zoomCommand)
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
        context.coordinator.applyIfNeeded(to: uiView, document: document, zoomCommand: zoomCommand)
    }
}
#endif
