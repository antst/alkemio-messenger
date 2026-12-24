import AlkemioFFI
import SwiftUI
import WebKit

/// Isolated Collabora Office (`WOPI`) Document Environment (`ADR-0018`, `WP-M7-1b`).
///
/// Security invariants:
/// - Always uses an ephemeral `WKWebsiteDataStore.nonPersistent()` (zero persistent cookies/cache).
/// - Strict `WKNavigationDelegate` enforcing `WopiOriginPolicy`: only the exact `editorUrl` origin
///   (`scheme + host + port`) is allowed inside the WebView; `file:`, `javascript:`, `data:` are
///   cancelled; external `https:` links open in the OS browser.
/// - Runs in its own macOS pop-out `WindowGroup(id: "wopi-document", for: String.self)` or
///   iOS/iPadOS `.fullScreenCover`, with an optional toggleable attached `SpaceDiscussionDrawerView`.
public struct WopiDocumentWindowView: View {
    @Bindable var store: MessengerStore
    public let documentId: String
    private let isCompactPhone: Bool
    private let fixturePreviewMode: Bool
    private let onClose: (() -> Void)?

    @Environment(\.openURL) private var openURL
    @State private var showMobileDiscussionSheet: Bool = false

    public init(
        store: MessengerStore,
        documentId: String,
        isCompactPhone: Bool = false,
        fixturePreviewMode: Bool = false,
        onClose: (() -> Void)? = nil
    ) {
        self.store = store
        self.documentId = documentId
        self.isCompactPhone = isCompactPhone
        self.fixturePreviewMode = fixturePreviewMode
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

    private var discussionMeta: (roomId: String, title: String)? {
        store.wopiDiscussionMetaByDocId[documentId]
    }

    private var isDiscussionOpen: Bool {
        guard let meta = discussionMeta else { return false }
        return store.wopiDiscussionVisibleByDocId[documentId] == true
            && store.spaceDiscussion?.roomId == meta.roomId
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                headerBar
                Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                documentContent
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceCanvas)

            if !isCompactPhone, isDiscussionOpen, let discussion = store.spaceDiscussion {
                Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)
                SpaceDiscussionDrawerView(store: store, discussion: discussion)
                    .frame(width: 320)
            }
        }
        .sheet(isPresented: $showMobileDiscussionSheet, onDismiss: {
            store.wopiDiscussionVisibleByDocId[documentId] = false
            Task { await store.closeSpaceDiscussion() }
        }) {
            if let discussion = store.spaceDiscussion {
                SpaceDiscussionDrawerView(store: store, discussion: discussion)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .task(id: documentId) {
            if session == nil && !isLoading && errorMessage == nil {
                await store.openWopiDocument(documentId: documentId)
            }
        }
        .onDisappear {
            store.closeWopiDocument(documentId: documentId)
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

            ClarityIconButton(
                icon: .statusRefresh,
                size: 14,
                buttonSize: 28,
                helpText: ClarityStrings.officeReload
            ) {
                Task { await store.openWopiDocument(documentId: documentId) }
            }

            if let editorRaw = session?.editorUrl, let url = URL(string: editorRaw) {
                ClarityIconButton(
                    icon: .messageExternalLink,
                    size: 14,
                    buttonSize: 28,
                    helpText: ClarityStrings.feedOpenInBrowser
                ) {
                    openURL(url)
                }
            }

            if let meta = discussionMeta {
                Button {
                    if isDiscussionOpen {
                        store.wopiDiscussionVisibleByDocId[documentId] = false
                        showMobileDiscussionSheet = false
                        Task { await store.closeSpaceDiscussion() }
                    } else {
                        store.wopiDiscussionVisibleByDocId[documentId] = true
                        Task {
                            await store.openSpaceDiscussion(
                                roomId: meta.roomId,
                                kind: .comments,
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
        if let err = errorMessage {
            VStack(spacing: 10) {
                ClarityIconView(.statusAlert, size: 26, lineWidth: 1.75)
                    .foregroundStyle(ClarityTokens.Colors.warning)
                Text(ClarityStrings.officeLoadFailed)
                    .font(ClarityTokens.Typography.rowTitle.font)
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                Text(err)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
                Button(ClarityStrings.officeReload) {
                    Task { await store.openWopiDocument(documentId: documentId) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let session {
            if fixturePreviewMode {
                fixtureOfficeCanvas(session: session)
            } else {
                IsolatedWopiWebView(
                    editorUrlString: session.editorUrl,
                    onExternalUrl: { url in openURL(url) }
                )
            }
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

    /// Deterministic offline preview canvas used exclusively by Visual QA captures when
    /// `fixturePreviewMode == true`.
    private func fixtureOfficeCanvas(session: FfiWopiDocumentSession) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("File").font(ClarityTokens.Typography.caption.font)
                Text("Edit").font(ClarityTokens.Typography.caption.font)
                Text("Insert").font(ClarityTokens.Typography.caption.font)
                Text("Format").font(ClarityTokens.Typography.caption.font)
                Spacer()
                Text("Collabora Online (Isolated WOPI)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
            }
            .foregroundStyle(ClarityTokens.Colors.textSecondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(ClarityTokens.Colors.surfaceSidebar)

            Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(session.title)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    Text("Q3 Climate Resilience Roadmap — Working Draft")
                        .font(ClarityTokens.Typography.body.font.weight(.medium))
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                    Text("1. Establish shared watershed telemetry baselines across partner municipalities.\n2. Publish open-data flood response playbooks before the October review milestone.\n3. Confirm joint funding commitments with regional infrastructure leads.")
                        .font(ClarityTokens.Typography.body.font)
                        .foregroundStyle(ClarityTokens.Colors.textPrimary)
                        .lineSpacing(6)
                }
                .padding(32)
                .frame(maxWidth: 620, alignment: .leading)
                .background(
                    ClarityTokens.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                )
                .padding(28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Cross-platform ephemeral `WKWebView` enforcing `WopiOriginPolicy`.
private struct IsolatedWopiWebView {
    let editorUrlString: String
    let onExternalUrl: (URL) -> Void

    final class Coordinator: NSObject, WKNavigationDelegate {
        var policy: WopiOriginPolicy?
        var lastLoadedUrlString: String = ""
        let onExternalUrl: (URL) -> Void

        init(onExternalUrl: @escaping (URL) -> Void) {
            self.onExternalUrl = onExternalUrl
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let targetUrl = navigationAction.request.url,
                  let policy
            else {
                decisionHandler(.cancel)
                return
            }
            switch policy.decide(for: targetUrl) {
            case .allowInWebView:
                decisionHandler(.allow)
            case .openExternalInBrowser:
                onExternalUrl(targetUrl)
                decisionHandler(.cancel)
            case .block:
                decisionHandler(.cancel)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onExternalUrl: onExternalUrl)
    }

    private func makeConfiguredWebView(coordinator: Coordinator) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = coordinator
        return webView
    }

    private func loadIfNeeded(webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.lastLoadedUrlString != editorUrlString,
              let url = URL(string: editorUrlString)
        else { return }
        coordinator.policy = WopiOriginPolicy(editorUrl: editorUrlString)
        coordinator.lastLoadedUrlString = editorUrlString
        webView.load(URLRequest(url: url))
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
}
#endif
