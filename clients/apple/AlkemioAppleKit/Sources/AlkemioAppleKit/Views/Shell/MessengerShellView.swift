import AlkemioFFI
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Root Alkemio Clarity 3-Column Desktop & iPadOS Shell (Slice 3):
/// - Crisp `56 pt` Left Navigation Rail (`surfaceRail`)
/// - Resizable Contextual Sidebar (`240–360 pt`, default `288 pt`, `surfaceSidebar`)
/// - Flat Unified Active Canvas (`surfaceCanvas`, 680 pt centered measure)
/// - Resizable Right Inspector (`280–400 pt`, default `320 pt`, `surfaceSidebar`)
/// - In-window elevated `⌘K` Quick Switcher & Full-Window Media Lightbox overlays
public struct MessengerShellView: View {
    @Bindable var store: MessengerStore

    @Environment(\.openURL) private var openURL
    @AppStorage("alkemio.clarity.sidebarWidth")
    private var persistedSidebarWidth: Double = Double(ClarityTokens.Layout.sidebarDefaultWidth)
    @State private var sidebarWidth: CGFloat = ClarityTokens.Layout.sidebarDefaultWidth
    @State private var inspectorWidth: CGFloat = ClarityTokens.Layout.inspectorDefaultWidth

    public static func clampedSidebarWidth(_ raw: CGFloat) -> CGFloat {
        guard raw.isFinite else { return ClarityTokens.Layout.sidebarDefaultWidth }
        return min(
            max(raw, ClarityTokens.Layout.sidebarMinWidth),
            ClarityTokens.Layout.sidebarMaxWidth
        )
    }

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        Group {
            switch store.sessionState {
            case .restoring:
                VStack(spacing: 14) {
                    AlkemioAppMarkView(size: 56, cornerRadius: 14)
                        .shadow(color: AlkemioBrand.slate.opacity(0.14), radius: 8, y: 3)
                    ProgressView()
                        .controlSize(.small)
                    Text(ClarityStrings.signinRestoring)
                        .font(ClarityTokens.Typography.bodySmall.font)
                        .foregroundStyle(ClarityTokens.Colors.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ClarityTokens.Colors.surfaceCanvas)
            case .signedOut, .signingIn:
                SignInView(store: store)
            case .signedIn:
                workspaceLayout
            }
        }
        .onAppear {
            let clamped = Self.clampedSidebarWidth(CGFloat(persistedSidebarWidth))
            sidebarWidth = clamped
            if Double(clamped) != persistedSidebarWidth {
                persistedSidebarWidth = Double(clamped)
            }
        }
        .onChange(of: sidebarWidth) { _, newValue in
            let clamped = Self.clampedSidebarWidth(newValue)
            if clamped != newValue {
                sidebarWidth = clamped
            }
            if abs(persistedSidebarWidth - Double(clamped)) > 0.5 {
                persistedSidebarWidth = Double(clamped)
            }
        }
        .sheet(isPresented: $store.showNewChatSheet) {
            NewChatSheet(store: store)
        }
        .sheet(isPresented: $store.showSettingsSheet) {
            SettingsSheetView(store: store)
        }
        .sheet(isPresented: $store.showActorProfileSheet) {
            ActorProfileSheet(store: store)
        }
        .sheet(item: $store.folderEditorTarget) { target in
            FolderEditorSheet(target: target, store: store) {
                store.folderEditorTarget = nil
            }
        }
        .sheet(isPresented: $store.showScreenSharePicker) {
            ScreenSharePickerSheet(
                isSwitching: store.activeScreenShareSource != nil,
                initialOptions: store.lastScreenShareOptions,
                onSelect: { source, options in
                    Task { await store.startScreenShare(source: source, options: options) }
                },
                onCancel: {
                    store.showScreenSharePicker = false
                }
            )
        }
        .overlay {
            if store.showQuickSwitcher {
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .onTapGesture {
                            store.showQuickSwitcher = false
                        }
                    VStack {
                        QuickSwitcherView(store: store) {
                            store.showQuickSwitcher = false
                        }
                        .padding(.top, 72)
                        Spacer()
                    }
                }
                .transition(.opacity)
                .zIndex(90)
            }
        }
        .overlay {
            if let media = store.lightboxMedia {
                MediaLightboxView(media: media, store: store) {
                    store.lightboxMedia = nil
                }
                .transition(.opacity)
                .zIndex(100)
            }
        }
        .tint(ClarityTokens.Colors.accent)
        .task(id: store.sessionState) {
            if store.sessionState == .signedIn {
                store.refreshAppPreferences()
                store.refreshTopReactionEmojis()
                if store.myProfile == nil {
                    await store.loadMyProfile(silent: true)
                }
                await store.syncChatFoldersFromServer()
                await store.loadAlkemioNotifications(reset: true)
            }
        }
    }

    private var workspaceLayout: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 0) {
                if let banner = store.errorBanner {
                    HStack(spacing: 8) {
                        ClarityIconView(.statusAlert, size: 14, lineWidth: 1.75)
                            .foregroundStyle(ClarityTokens.Colors.warning)
                        Text(banner)
                            .font(ClarityTokens.Typography.secondary.font)
                            .foregroundStyle(ClarityTokens.Colors.textPrimary)
                            .lineLimit(2)
                        Spacer()
                        Button {
                            store.errorBanner = nil
                        } label: {
                            ClarityIconView(.actionClose, size: 12, lineWidth: 2)
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ClarityStrings.inspectorClose)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(ClarityTokens.Colors.warning.opacity(0.14))
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(height: 1)
                }

                // Single Call Surface invariant (`resolveCallSurface`):
                // - `.stage`: full `CallStageView` overlay (zero shell banner, zero duplicate header)
                // - `.minimizedCard`: compact `MinimizedCallSidebarCard` pinned at bottom of `ChatListView`
                // - `.hidden`: normal workspace (plus optional floating top-right `IncomingCallOverlayCard`)
                HStack(spacing: 0) {
                    NavigationRailView(store: store)
                    Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

                    if store.callSurfaceMode == .stage {
                        CallStageView(store: store)
                            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                    } else if store.isActivitySectionActive {
                        // ADR-0016: Activity owns both Column 2 (feed) and Column 3 (detail canvas) —
                        // switching from Chats to Activity never leaves a stale chat timeline visible.
                        AlkemioNotificationsFeedView(
                            store: store,
                            showCloseButton: false,
                            isCompactPhone: false
                        )
                        .frame(width: sidebarWidth)

                        ClarityPaneResizeHandle(
                            width: $sidebarWidth,
                            range: 240...360,
                            direction: 1
                        )

                        ActivityDetailCanvasView(store: store)
                            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                            .background(ClarityTokens.Colors.surfaceCanvas)
                    } else {
                        sidebarForCurrentSection
                            .frame(width: sidebarWidth)

                        ClarityPaneResizeHandle(
                            width: $sidebarWidth,
                            range: 240...360,
                            direction: 1
                        )

                        TimelineView(store: store)
                            .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                            .background(ClarityTokens.Colors.surfaceCanvas)

                        if store.inspectorMode != .none {
                            ClarityPaneResizeHandle(
                                width: $inspectorWidth,
                                range: 280...400,
                                direction: -1
                            )
                            InspectorView(store: store)
                                .frame(width: inspectorWidth)
                                .background(ClarityTokens.Colors.surfaceSidebar)
                        }
                    }
                }
            }

            if let ring = store.incomingCall {
                IncomingCallOverlayCard(ring: ring, store: store)
                    .padding(.top, 14)
                    .padding(.trailing, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(ClarityTokens.Colors.surfaceCanvas)
        .background {
            if store.isActivitySectionActive {
                activityKeyboardTriageTriggers
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            store.handleInAppURL(url) ? .handled : .systemAction
        })
    }

    /// `scope: "activity"` keyboard triage shortcuts (`ADR-0016` / `AlkemioCommands.swift`).
    /// Guarded on macOS so typing in any active text field is never intercepted.
    private var activityKeyboardTriageTriggers: some View {
        Group {
            Button("") {
                guard !isTextInputFocused else { return }
                store.selectNextNotification()
            }
            .keyboardShortcut(.downArrow, modifiers: [])

            Button("") {
                guard !isTextInputFocused else { return }
                store.selectNextNotification()
            }
            .keyboardShortcut("j", modifiers: [])

            Button("") {
                guard !isTextInputFocused else { return }
                store.selectPreviousNotification()
            }
            .keyboardShortcut(.upArrow, modifiers: [])

            Button("") {
                guard !isTextInputFocused else { return }
                store.selectPreviousNotification()
            }
            .keyboardShortcut("k", modifiers: [])

            Button("") {
                guard !isTextInputFocused else { return }
                store.openSelectedNotification(openInBrowser: { openURL($0) }, forceBrowser: false)
            }
            .keyboardShortcut(.return, modifiers: [])

            Button("") {
                guard !isTextInputFocused else { return }
                store.openSelectedNotification(openInBrowser: { openURL($0) }, forceBrowser: true)
            }
            .keyboardShortcut(.return, modifiers: .command)

            Button("") {
                guard !isTextInputFocused else { return }
                store.toggleSelectedNotificationRead()
            }
            .keyboardShortcut("m", modifiers: [])

            Button("") {
                guard !isTextInputFocused else { return }
                Task { await store.markAllAlkemioNotificationsRead() }
            }
            .keyboardShortcut("m", modifiers: .shift)

            Button("") {
                guard !isTextInputFocused else { return }
                store.clearSelectedNotification()
            }
            .keyboardShortcut(.escape, modifiers: [])
        }
        .opacity(0)
        .allowsHitTesting(false)
    }

    private var isTextInputFocused: Bool {
        #if os(macOS)
        return NSApp.keyWindow?.firstResponder is NSTextView
        #else
        return false
        #endif
    }

    @ViewBuilder
    private var sidebarForCurrentSection: some View {
        switch store.selectedNavSection {
        case .chats:
            ChatListView(store: store)
        case .spaces:
            HierarchySidebarView(store: store)
        case .activity:
            VStack(spacing: 8) {
                Spacer()
                ClarityIconView(.navActivity, size: 24, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Text(ClarityStrings.navActivity)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceSidebar)
        case .calendar:
            VStack(spacing: 8) {
                Spacer()
                ClarityIconView(.navCalendar, size: 24, lineWidth: 1.5)
                    .foregroundStyle(ClarityTokens.Colors.textTertiary)
                Text(ClarityStrings.navCalendar)
                    .font(ClarityTokens.Typography.bodySmall.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ClarityTokens.Colors.surfaceSidebar)
        }
    }
}

/// Sleek 1 px Clarity hairline pane splitter with an invisible 6 pt drag target (zero 2000s chrome).
private struct ClarityPaneResizeHandle: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    /// `+1` when dragging right widens the pane (sidebar), `-1` when dragging left widens it (inspector).
    let direction: CGFloat

    @State private var dragStartWidth: CGFloat?
    @State private var isHovered: Bool = false
    @State private var didPushCursor: Bool = false

    var body: some View {
        Color.clear
            .frame(width: 1)
            .overlay {
                Rectangle()
                    .fill(isHovered ? ClarityTokens.Colors.accent.opacity(0.45) : ClarityTokens.Colors.separator)
                    .frame(width: isHovered ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                Color.clear
                    .frame(width: 6)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        isHovered = hovering
                        #if os(macOS)
                        if hovering && !didPushCursor {
                            NSCursor.resizeLeftRight.push()
                            didPushCursor = true
                        } else if !hovering && didPushCursor {
                            NSCursor.pop()
                            didPushCursor = false
                        }
                        #endif
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let base = dragStartWidth ?? width
                                if dragStartWidth == nil {
                                    dragStartWidth = base
                                }
                                let proposed = base + value.translation.width * direction
                                width = min(max(proposed, range.lowerBound), range.upperBound)
                            }
                            .onEnded { _ in
                                dragStartWidth = nil
                            }
                    )
            }
            .onDisappear {
                #if os(macOS)
                if didPushCursor {
                    NSCursor.pop()
                    didPushCursor = false
                }
                #endif
            }
    }
}
