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
    #if !os(macOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif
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

    private let fixedCallElapsedSeconds: UInt64?
    private let initialExpandedActivityGroupIds: Set<String>

    public init(
        store: MessengerStore,
        fixedCallElapsedSeconds: UInt64? = nil,
        initialExpandedActivityGroupIds: Set<String> = []
    ) {
        self.store = store
        self.fixedCallElapsedSeconds = fixedCallElapsedSeconds
        self.initialExpandedActivityGroupIds = initialExpandedActivityGroupIds
    }

    #if os(macOS)
    private func syncMacForegroundActive() {
        let isAppActive = NSApp?.isActive ?? false
        let hasVisibleWindow = (NSApp?.keyWindow?.isVisible ?? false)
            || (NSApp?.mainWindow?.isVisible ?? false)
        store.setForegroundActive(isAppActive && hasVisibleWindow)
    }
    #endif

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
            #if os(macOS)
            syncMacForegroundActive()
            #endif
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            syncMacForegroundActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            store.setForegroundActive(false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            syncMacForegroundActive()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            syncMacForegroundActive()
        }
        #else
        .onChange(of: scenePhase, initial: true) { _, newPhase in
            store.setForegroundActive(newPhase == .active)
        }
        #endif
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
        .sheet(isPresented: $store.showPostComposerSheet) {
            SpacePostComposerView(store: store)
        }
        .sheet(isPresented: $store.showStandaloneDocSheet) {
            SpaceStandaloneDocumentSheet(store: store)
        }
        .sheet(isPresented: $store.showSpaceSearchSheet) {
            SpaceSearchSheetView(store: store)
        }
        .sheet(isPresented: $store.showSpaceApplicationSheet) {
            SpaceApplicationSheetView(store: store)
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
                store.hydrateOpenedActivityItemIds()
                await store.loadAlkemioNotifications(reset: true)
                await store.startSpaceLiveEventsSubscription()
                if store.experimentalSpacesEnabled {
                    store.bootstrapExperimentalSpaces()
                }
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
                GeometryReader { windowGeo in
                    let windowWidthLogical = UInt32(max(320, Int(windowGeo.size.width.rounded())))
                    let dockedMemoMode: FfiDockedMemoLayoutMode? = store.dockedSpaceMemoId != nil
                        ? resolveDockedMemoLayout(windowWidthLogical: windowWidthLogical)
                        : nil
                    let hideSpacesSidebarForDockedMemo = (dockedMemoMode != nil && dockedMemoMode != .fullWorkbench)

                    HStack(spacing: 0) {
                        NavigationRailView(store: store)
                        Rectangle().fill(ClarityTokens.Colors.separator).frame(width: 1)

                        if store.callSurfaceMode == .stage {
                            // Docked Call: Col 1 (Chat List sidebar) stays visible beside Col 2 (CallStageView)
                            // plus toggleable Col 3 (In-Call Chat pane for `activeCall.roomId`).
                            sidebarForCurrentSection
                                .frame(width: sidebarWidth)

                            ClarityPaneResizeHandle(
                                width: $sidebarWidth,
                                range: 240...360,
                                direction: 1
                            )

                            CallStageView(
                                store: store,
                                isUndocked: false,
                                fixedElapsedSeconds: fixedCallElapsedSeconds
                            )
                                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)

                            if store.isCallChatVisible {
                                ClarityPaneResizeHandle(
                                    width: $inspectorWidth,
                                    range: 280...400,
                                    direction: -1
                                )
                                InCallChatPane(store: store)
                                    .frame(width: inspectorWidth)
                            }
                        } else {
                            let isChatsVisible = !store.isActivitySectionActive && !store.isSpacesSectionActive
                            ZStack(alignment: .topLeading) {
                                // Keep the Chats workspace mounted while switching to Activity/Spaces so
                                // returning to Chats is instantaneous (<16ms, zero NSTableView teardown or
                                // synchronous row-height remeasurement). Hidden AppKit scroll/text views
                                // are explicitly marked `isHidden`, resign first responder, and block
                                // auto read-receipt acknowledgement via `isSurfaceVisible: false`.
                                HStack(spacing: 0) {
                                    Group {
                                        if store.selectedNavSection == .calendar {
                                            sidebarForCurrentSection
                                        } else {
                                            ChatListView(store: store)
                                        }
                                    }
                                    .frame(width: sidebarWidth)

                                    ClarityPaneResizeHandle(
                                        width: $sidebarWidth,
                                        range: 240...360,
                                        direction: 1
                                    )

                                    TimelineView(store: store, isSurfaceVisible: isChatsVisible)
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
                                .opacity(isChatsVisible ? 1 : 0)
                                .allowsHitTesting(isChatsVisible)
                                .disabled(!isChatsVisible)
                                .accessibilityHidden(!isChatsVisible)
                                .environment(\.alkemioSurfaceVisible, isChatsVisible)

                                if store.isActivitySectionActive {
                                    // ADR-0016: Activity owns both Column 2 (feed) and Column 3 (detail canvas) —
                                    // switching from Chats to Activity never leaves a stale chat timeline visible.
                                    HStack(spacing: 0) {
                                        AlkemioNotificationsFeedView(
                                            store: store,
                                            showCloseButton: false,
                                            isCompactPhone: false,
                                            initialExpandedGroupIds: initialExpandedActivityGroupIds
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
                                    }
                                    .background(ClarityTokens.Colors.surfaceCanvas)
                                } else if store.isSpacesSectionActive {
                                    // WP-M7-1e: Spaces Switcher & Scoped Space Lens own Column 2 + Column 3.
                                    // Auto-hides sidebar at `<1640 pt` when a Memo is docked (`§2`).
                                    HStack(spacing: 0) {
                                        if !hideSpacesSidebarForDockedMemo {
                                            Group {
                                                if store.isPlatformForumActive && !store.showSpaceSwitcherSidebar {
                                                    PlatformForumListView(store: store, isCompactPhone: false)
                                                } else if store.activeSpaceLensId == nil || store.showSpaceSwitcherSidebar {
                                                    SpacesSwitcherView(store: store, isCompactPhone: false)
                                                } else {
                                                    SpaceWorkingListView(store: store, isCompactPhone: false)
                                                }
                                            }
                                            .frame(width: sidebarWidth)

                                            ClarityPaneResizeHandle(
                                                width: $sidebarWidth,
                                                range: 240...360,
                                                direction: 1
                                            )
                                        }

                                        SpaceDetailReaderView(
                                            store: store,
                                            isCompactPhone: false,
                                            windowWidthLogical: windowWidthLogical
                                        )
                                        .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                                        .background(ClarityTokens.Colors.surfaceCanvas)
                                    }
                                    .background(ClarityTokens.Colors.surfaceCanvas)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        #if os(macOS)
        .background(
            ActivityKeyboardTriageMonitor(
                isEnabled: {
                    store.isActivitySectionActive
                        && store.callSurfaceMode != .stage
                        && !store.showQuickSwitcher
                        && !store.showNewChatSheet
                        && !store.showSettingsSheet
                        && !store.showActorProfileSheet
                        && store.lightboxMedia == nil
                        && store.folderEditorTarget == nil
                },
                onNext: { store.selectNextNotification() },
                onPrevious: { store.selectPreviousNotification() },
                onOpen: { forceBrowser in
                    store.openSelectedNotification(
                        openInBrowser: { MessengerStore.openExternalURLInOS($0) },
                        forceBrowser: forceBrowser
                    )
                },
                onToggleRead: { store.toggleSelectedNotificationRead() },
                onMarkAllRead: { Task { await store.markAllAlkemioNotificationsRead() } },
                onClearSelection: { store.clearSelectedNotification() }
            )
        )
        .background(
            SpacesKeyboardShortcutMonitor(
                isEnabled: {
                    store.sessionState == .signedIn
                        && store.callSurfaceMode != .stage
                        && !store.showQuickSwitcher
                        && !store.showNewChatSheet
                        && !store.showSettingsSheet
                        && !store.showActorProfileSheet
                        && store.lightboxMedia == nil
                        && store.folderEditorTarget == nil
                },
                onControlTab: {
                    if store.experimentalSpacesEnabled && store.triggerSpaceReturnStrip() {
                        return true
                    }
                    // Context-routed Ctrl+Tab: cycle Chat folders when no Return strip is active.
                    if store.selectedNavSection == .chats && !store.chatFolders.isEmpty {
                        let currentIdx = store.chatFolders.firstIndex(where: { $0.folder.id == store.selectedFolderId }) ?? -1
                        let nextIdx = (currentIdx + 1) % store.chatFolders.count
                        store.selectFolder(store.chatFolders[nextIdx])
                        return true
                    }
                    return false
                },
                onEscape: {
                    if store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.reviewModePostId != nil {
                        store.exitReviewMode()
                        return true
                    }
                    return false
                },
                onReviewStep: { delta in
                    guard store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.reviewModePostId != nil else { return false }
                    return store.stepReviewResponse(delta: delta)
                },
                onRefreshActivity: {
                    guard store.isActivitySectionActive else { return false }
                    Task { await store.loadAlkemioNotifications(reset: true) }
                    return true
                }
            )
        )
        #endif
        .environment(\.openURL, OpenURLAction { url in
            store.handleInAppURL(url) ? .handled : .systemAction
        })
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
struct ClarityPaneResizeHandle: View {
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

#if os(macOS)
/// Local `NSEvent` keyDown monitor for `scope: "activity"` triage shortcuts (`ADR-0016`).
///
/// Unlike hidden SwiftUI `.keyboardShortcut` buttons (which AppKit evaluates as key equivalents
/// BEFORE focused text fields and therefore steal `j`, `k`, `m`, `↑`, `↓`, `Return`, `Esc` from
/// `⌘K` Quick Switcher and modal search fields), this monitor returns `event` untouched whenever
/// a text input (`NSTextView`) is focused or an overlay/sheet/call stage is active.
private struct ActivityKeyboardTriageMonitor: NSViewRepresentable {
    let isEnabled: () -> Bool
    let onNext: () -> Void
    let onPrevious: () -> Void
    let onOpen: (Bool) -> Void
    let onToggleRead: () -> Void
    let onMarkAllRead: () -> Void
    let onClearSelection: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onNext: onNext,
            onPrevious: onPrevious,
            onOpen: onOpen,
            onToggleRead: onToggleRead,
            onMarkAllRead: onMarkAllRead,
            onClearSelection: onClearSelection
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install(hostView: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onNext = onNext
        context.coordinator.onPrevious = onPrevious
        context.coordinator.onOpen = onOpen
        context.coordinator.onToggleRead = onToggleRead
        context.coordinator.onMarkAllRead = onMarkAllRead
        context.coordinator.onClearSelection = onClearSelection
        context.coordinator.hostView = nsView
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    @MainActor
    final class Coordinator {
        var isEnabled: () -> Bool
        var onNext: () -> Void
        var onPrevious: () -> Void
        var onOpen: (Bool) -> Void
        var onToggleRead: () -> Void
        var onMarkAllRead: () -> Void
        var onClearSelection: () -> Void
        weak var hostView: NSView?
        private var monitor: Any?

        init(
            isEnabled: @escaping () -> Bool,
            onNext: @escaping () -> Void,
            onPrevious: @escaping () -> Void,
            onOpen: @escaping (Bool) -> Void,
            onToggleRead: @escaping () -> Void,
            onMarkAllRead: @escaping () -> Void,
            onClearSelection: @escaping () -> Void
        ) {
            self.isEnabled = isEnabled
            self.onNext = onNext
            self.onPrevious = onPrevious
            self.onOpen = onOpen
            self.onToggleRead = onToggleRead
            self.onMarkAllRead = onMarkAllRead
            self.onClearSelection = onClearSelection
        }

        func install(hostView: NSView) {
            self.hostView = hostView
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard isEnabled() else { return event }
            // Only handle keys targeted at this window (never steal from pop-out Memo windows or sheets)
            guard let hostWindow = hostView?.window, event.window === hostWindow else { return event }
            if hostWindow.firstResponder is NSTextView {
                return event
            }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

            switch event.keyCode {
            case 125: // Down Arrow
                guard flags.isEmpty else { return event }
                onNext()
                return nil
            case 126: // Up Arrow
                guard flags.isEmpty else { return event }
                onPrevious()
                return nil
            case 36, 76: // Return / Enter
                if flags.isEmpty {
                    onOpen(false)
                    return nil
                } else if flags == .command {
                    onOpen(true)
                    return nil
                }
                return event
            case 53: // Escape
                guard flags.isEmpty else { return event }
                onClearSelection()
                return nil
            default:
                break
            }

            if chars == "j" && flags.isEmpty {
                onNext()
                return nil
            }
            if chars == "k" && flags.isEmpty {
                onPrevious()
                return nil
            }
            if chars == "m" && flags.isEmpty {
                onToggleRead()
                return nil
            }
            if chars == "m" && flags == .shift {
                onMarkAllRead()
                return nil
            }
            return event
        }
    }
}

/// Main-window monitor for context-routed Spaces shortcuts (`⌃Tab` Return strip vs Chat folder
/// cycling, `Esc` to exit Callout Review Mode) without clashing with text inputs or pop-out windows.
private struct SpacesKeyboardShortcutMonitor: NSViewRepresentable {
    let isEnabled: () -> Bool
    let onControlTab: () -> Bool
    let onEscape: () -> Bool
    let onReviewStep: (Int) -> Bool
    let onRefreshActivity: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isEnabled: isEnabled,
            onControlTab: onControlTab,
            onEscape: onEscape,
            onReviewStep: onReviewStep,
            onRefreshActivity: onRefreshActivity
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install(hostView: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onControlTab = onControlTab
        context.coordinator.onEscape = onEscape
        context.coordinator.onReviewStep = onReviewStep
        context.coordinator.onRefreshActivity = onRefreshActivity
        context.coordinator.install(hostView: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        var isEnabled: () -> Bool
        var onControlTab: () -> Bool
        var onEscape: () -> Bool
        var onReviewStep: (Int) -> Bool
        var onRefreshActivity: () -> Bool
        private weak var hostView: NSView?
        private var monitor: Any?

        init(
            isEnabled: @escaping () -> Bool,
            onControlTab: @escaping () -> Bool,
            onEscape: @escaping () -> Bool,
            onReviewStep: @escaping (Int) -> Bool,
            onRefreshActivity: @escaping () -> Bool
        ) {
            self.isEnabled = isEnabled
            self.onControlTab = onControlTab
            self.onEscape = onEscape
            self.onReviewStep = onReviewStep
            self.onRefreshActivity = onRefreshActivity
        }

        func install(hostView: NSView) {
            self.hostView = hostView
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handleKeyDown(event)
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard isEnabled() else { return event }
            guard let hostWindow = hostView?.window, event.window === hostWindow else { return event }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

            if event.keyCode == 48 && flags == .control { // Ctrl+Tab
                return onControlTab() ? nil : event
            }
            if flags == .command && event.charactersIgnoringModifiers?.lowercased() == "r" {
                return onRefreshActivity() ? nil : event
            }
            if hostWindow.firstResponder is NSTextView {
                return event
            }
            if event.keyCode == 53 && flags.isEmpty { // Escape
                return onEscape() ? nil : event
            }
            if flags.isEmpty, let chars = event.charactersIgnoringModifiers?.lowercased() {
                if chars == "j" {
                    return onReviewStep(1) ? nil : event
                }
                if chars == "k" {
                    return onReviewStep(-1) ? nil : event
                }
            }
            return event
        }
    }
}
#endif
