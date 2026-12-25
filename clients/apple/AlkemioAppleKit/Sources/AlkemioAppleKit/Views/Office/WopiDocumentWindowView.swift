import AlkemioFFI
import SwiftUI
import WebKit

/// Isolated Collabora Office (`WOPI`) Document Environment (`ADR-0018`, `WP-M7-1b`).
///
/// Security invariants:
/// - Always uses an ephemeral `WKWebsiteDataStore.nonPersistent()` (zero persistent cookies/cache).
/// - Strict `WKNavigationDelegate` + `WKUIDelegate` delegating to Rust `evaluateWopiNavigation`:
///   - Only the exact `editorUrl` origin (`scheme + host + port`) or `about:blank` loads in-WebView.
///   - Rejects credentialed URLs (`user:pass@`), `file:`, `javascript:`, `data:` outright.
///   - Routes cross-origin `https:` URLs to the OS browser ONLY on main-frame `.linkActivated` clicks;
///     silently cancels redirects, script navigations, and cross-origin subframes/iframes.
/// - `"Open in browser"` uses Rust `safeWopiBrowserUrl(canonicalWebUrl:editorUrl:)` and NEVER exposes
///   `session.editorUrl` (which embeds the WOPI access token).
public struct WopiDocumentWindowView: View {
    @Bindable var store: MessengerStore
    public let documentId: String
    private let isCompactPhone: Bool
    private let previewHtml: String?
    private let onClose: (() -> Void)?

    @State private var showMobileDiscussionSheet: Bool = false
    @State private var windowInstanceToken: UUID?

    public init(
        store: MessengerStore,
        documentId: String,
        isCompactPhone: Bool = false,
        previewHtml: String? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.documentId = documentId
        self.isCompactPhone = isCompactPhone
        self.previewHtml = previewHtml
        self.onClose = onClose
    }

    private var session: FfiWopiDocumentSession? {
        store.wopiSessionsByDocId[documentId]
    }

    private var isLoading: Bool {
        store.wopiLoadingDocIds.contains(documentId)
    }

    private var errorMessage: String? {
        store.wopiErrorByDocId[documentId]
    }

    private var refreshWarning: String? {
        store.wopiRefreshWarningByDocId[documentId]
    }

    private var canonicalWebUrl: URL? {
        guard let safe = safeWopiBrowserUrl(
            canonicalWebUrl: store.wopiWebUrlByDocId[documentId],
            editorUrl: session?.editorUrl ?? ""
        ) else {
            return nil
        }
        return URL(string: safe)
    }

    private var discussionMeta: (roomId: String, title: String)? {
        store.wopiDiscussionMetaByDocId[documentId]
    }

    private var wopiDiscussion: SpaceDiscussionContext? {
        store.wopiDiscussionsByDocId[documentId]
    }

    private var isDiscussionOpen: Bool {
        store.wopiDiscussionVisibleByDocId[documentId] == true && wopiDiscussion != nil
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                headerBar
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

                if let warning = refreshWarning {
                    HStack(spacing: 8) {
                        ClarityIconView(.statusAlert, size: 13.5, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.warning)
                        Text(warning)
                            .font(ClarityTokens.Typography.caption.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        Spacer()
                        Button(ClarityStrings.officeReload) {
                            Task { await store.openWopiDocument(documentId: documentId, forceReload: true) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .padding(.horizontal, ClarityTokens.Space.s16)
                    .padding(.vertical, 6)
                    .background(ClarityTokens.Colors.warning.opacity(0.12))
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                }

                documentContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceCanvas)

            if !isCompactPhone, isDiscussionOpen, let discussion = wopiDiscussion {
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                SpaceDiscussionDrawerView(
                    store: store,
                    discussion: discussion,
                    slot: .wopi(documentId)
                )
                .frame(width: 320)
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .sheet(isPresented: $showMobileDiscussionSheet, onDismiss: {
            Task { await store.closeWopiDiscussion(documentId: documentId) }
        }) {
            if let discussion = wopiDiscussion {
                SpaceDiscussionDrawerView(
                    store: store,
                    discussion: discussion,
                    slot: .wopi(documentId)
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        }
        .onAppear {
            windowInstanceToken = store.registerWopiWindowInstance(documentId: documentId)
        }
        .task(id: documentId) {
            if session == nil && !isLoading && errorMessage == nil {
                await store.openWopiDocument(documentId: documentId)
            }
        }
        .onDisappear {
            store.closeWopiDocument(documentId: documentId, instanceToken: windowInstanceToken)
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

            ClarityIconView(
                SpaceDocumentPresentation.icon(for: session?.docType ?? .officeText),
                size: 18,
                lineWidth: 1.75
            )
            .foregroundStyle(ClarityTokens.Colors.accent)

            VStack(alignment: .leading, spacing: 1) {
                Text(session?.title ?? ClarityStrings.officeOpenDocument)
                    .font(ClarityTokens.Typography.rowTitle.font.weight(.semibold))
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .lineLimit(1)
                Text(SpaceDocumentPresentation.label(for: session?.docType ?? .officeText))
                    .font(.system(size: 11))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }

            if let session, !session.canEdit {
                Text(ClarityStrings.officeViewOnly)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(ClarityTokens.Colors.surfaceRaised, in: Capsule(style: .circular))
                    .overlay(
                        Capsule(style: .circular)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                    .help(session.editDeniedReason ?? ClarityStrings.officeViewOnly)
            }

            Spacer(minLength: 8)

            // Secondary `⋯` menu: manual Reload + Open in browser (`SPACES-UX-CONCEPT.md §3.5`)
            Menu {
                Button {
                    Task { await store.openWopiDocument(documentId: documentId, forceReload: true) }
                } label: {
                    Label(ClarityStrings.officeReload, systemImage: "arrow.clockwise")
                }
                // NEVER pass `session.editorUrl` (which embeds the WOPI token) to the OS browser!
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
                        Task { await store.closeWopiDiscussion(documentId: documentId) }
                    } else {
                        Task {
                            await store.openWopiDiscussion(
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
    private var documentContent: some View {
        if let err = errorMessage, session == nil {
            VStack(spacing: 10) {
                ClarityIconView(.statusAlert, size: 26, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.warning)
                Text(ClarityStrings.officeLoadFailed)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(ClarityStrings.officeFallbackUnavailable)
                    .font(ClarityTokens.Typography.secondary.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                if !err.isEmpty {
                    Text(err)
                        .font(ClarityTokens.Typography.caption.font)
                        .foregroundStyle(ClarityTokens.Colors.textTertiary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                HStack(spacing: 10) {
                    if let webUrl = canonicalWebUrl {
                        Button(ClarityStrings.officeOpenInBrowser) {
                            MessengerStore.openExternalURLInOS(webUrl)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Button(ClarityStrings.officeReload) {
                        Task { await store.openWopiDocument(documentId: documentId, forceReload: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let session {
            IsolatedWopiWebView(
                editorUrlString: session.editorUrl,
                previewHtml: previewHtml,
                onExternalUrl: { url in MessengerStore.openExternalURLInOS(url) },
                onCollaboraClose: {
                    if let onClose {
                        onClose()
                    } else {
                        store.onCloseWopiWindow?(documentId)
                    }
                    store.closeWopiDocument(documentId: documentId, instanceToken: windowInstanceToken)
                }
            )
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text(ClarityStrings.officeConnecting)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Cross-platform ephemeral `WKWebView` enforcing Rust `evaluateWopiNavigation` + Collabora PostMessage bridge.
private struct IsolatedWopiWebView {
    let editorUrlString: String
    let previewHtml: String?
    let onExternalUrl: (URL) -> Void
    let onCollaboraClose: () -> Void

    /// Lightweight JS bridge forwarding Collabora `postMessage` events (`App_LoadingStatus`,
    /// `UI_Close`, `Action_Save_Resp`) to native Swift.
    private static let postMessageBridgeScript = """
    window.addEventListener('message', function(event) {
        try {
            var payload = typeof event.data === 'string' ? JSON.parse(event.data) : event.data;
            if (payload && payload.MessageId && window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.alkemioWopi) {
                window.webkit.messageHandlers.alkemioWopi.postMessage({
                    messageId: String(payload.MessageId),
                    values: payload.Values || {}
                });
            }
        } catch (e) {}
    }, false);
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        var editorUrlString: String = ""
        var lastLoadedKey: String = ""
        let onExternalUrl: (URL) -> Void
        let onCollaboraClose: () -> Void

        init(
            onExternalUrl: @escaping (URL) -> Void,
            onCollaboraClose: @escaping () -> Void
        ) {
            self.onExternalUrl = onExternalUrl
            self.onCollaboraClose = onCollaboraClose
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetUrl = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let isLinkActivated = (navigationAction.navigationType == .linkActivated)
            switch evaluateWopiNavigation(
                editorUrl: editorUrlString,
                targetUrl: targetUrl.absoluteString,
                isMainFrame: isMainFrame,
                isUserInitiated: isLinkActivated
            ) {
            case .allowInFrame:
                decisionHandler(.allow)
            case .openExternalBrowser:
                onExternalUrl(targetUrl)
                decisionHandler(.cancel)
            case .block:
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let targetUrl = navigationAction.request.url else {
                return nil
            }
            let isLinkActivated = (navigationAction.navigationType == .linkActivated)
            switch evaluateWopiNavigation(
                editorUrl: editorUrlString,
                targetUrl: targetUrl.absoluteString,
                isMainFrame: true,
                isUserInitiated: isLinkActivated
            ) {
            case .allowInFrame:
                // Same-origin / about:blank popup: return nil WITHOUT navigating the live editor WebView away!
                break
            case .openExternalBrowser:
                onExternalUrl(targetUrl)
            case .block:
                break
            }
            return nil
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let dict = message.body as? [String: Any],
                  let messageId = dict["messageId"] as? String
            else { return }
            if messageId == "UI_Close" {
                DispatchQueue.main.async { [weak self] in
                    self?.onCollaboraClose()
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onExternalUrl: onExternalUrl, onCollaboraClose: onCollaboraClose)
    }

    private func makeConfiguredWebView(coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let userContentController = WKUserContentController()
        userContentController.addUserScript(
            WKUserScript(
                source: Self.postMessageBridgeScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        userContentController.add(coordinator, name: "alkemioWopi")
        config.userContentController = userContentController
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        return webView
    }

    private func loadIfNeeded(webView: WKWebView, coordinator: Coordinator) {
        let loadKey = previewHtml ?? editorUrlString
        guard coordinator.lastLoadedKey != loadKey else { return }
        coordinator.editorUrlString = editorUrlString
        coordinator.lastLoadedKey = loadKey
        if let html = previewHtml {
            webView.loadHTMLString(html, baseURL: URL(string: editorUrlString))
        } else if let url = URL(string: editorUrlString) {
            webView.load(URLRequest(url: url))
        }
    }
}

#if os(macOS)
extension IsolatedWopiWebView: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let webView = makeConfiguredWebView(coordinator: context.coordinator)
        loadIfNeeded(webView: webView, coordinator: context.coordinator)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        loadIfNeeded(webView: nsView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "alkemioWopi")
        nsView.navigationDelegate = nil
        nsView.uiDelegate = nil
    }
}
#else
extension IsolatedWopiWebView: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let webView = makeConfiguredWebView(coordinator: context.coordinator)
        loadIfNeeded(webView: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        loadIfNeeded(webView: uiView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "alkemioWopi")
        uiView.navigationDelegate = nil
        uiView.uiDelegate = nil
    }
}
#endif
