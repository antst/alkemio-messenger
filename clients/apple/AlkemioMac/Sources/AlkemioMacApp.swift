import AlkemioAppleKit
import AlkemioFFI
import AppKit
import Foundation
import SwiftUI

@MainActor
final class AlkemioMacAppDelegate: NSObject, NSApplicationDelegate {
    /// Bound synchronously in `AlkemioMacApp.init()` so even an early quit before any window
    /// `.task` runs still invokes the graceful Keychain-persistence shutdown flow.
    static var sharedStore: MessengerStore?
    /// Bound by `AlkemioMacApp` so clicking the Dock icon reopens the single `"main"` window
    /// after the user closes it (`⌘W` / red close button).
    static var reopenMainWindow: (() -> Void)?
    private var isTerminating: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        MacNotificationCoordinator.shared.configureIfSupported()
        // Kick off session bootstrap at app lifetime so closing the window early never cancels it.
        Task { @MainActor in
            await Self.sharedStore?.bootstrap()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MacNotificationCoordinator.shared.reapplyDockBadge()
    }

    static func bringMainWindowToFront() {
        let app = NSApplication.shared
        if let minimized = app.windows.first(where: { $0.isMiniaturized && !($0 is NSPanel) }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
        } else if let existing = app.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) {
            existing.makeKeyAndOrderFront(nil)
        } else {
            reopenMainWindow?()
        }
        app.activate(ignoringOtherApps: true)
    }

    static func isMainWindowActivelyShowing(roomId: String) -> Bool {
        let app = NSApplication.shared
        guard app.isActive, sharedStore?.selectedRoomId == roomId else {
            return false
        }
        return app.windows.contains { window in
            !(window is NSPanel) && window.isVisible && !window.isMiniaturized
        }
    }

    /// Respects user's `closeToTray` preference (default `true`: keep running in Dock with
    /// Sliding Sync connected until explicit `⌘Q`; if `false`, quit when last window closes).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        guard let store = Self.sharedStore else { return false }
        return !store.appPreferences.closeToTray
    }

    /// Reopens (or un-minimizes) the main window when the user clicks the Dock icon.
    /// Note: AppKit counts miniaturized windows as visible (`hasVisibleWindows == true`) while
    /// reporting `canBecomeMain == false` because `isVisible == false`, so check
    /// `isMiniaturized && !($0 is NSPanel)` directly before checking `!flag`.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if let minimized = sender.windows.first(where: { $0.isMiniaturized && !($0 is NSPanel) }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
            sender.activate()
            return false
        }
        if !flag {
            Self.reopenMainWindow?()
            sender.activate()
            return false
        }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating {
            return .terminateLater
        }
        guard let store = Self.sharedStore else { return .terminateNow }
        isTerminating = true
        Task { @MainActor in
            let shouldQuit = await store.handleTerminationRequest { error in
                Self.presentPersistenceFailureAlert(error: error)
            }
            if !shouldQuit {
                self.isTerminating = false
            }
            sender.reply(toApplicationShouldTerminate: shouldQuit)
        }
        return .terminateLater
    }

    private static func presentPersistenceFailureAlert(
        error: Error
    ) -> MessengerStore.TerminationDecision {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t finish saving your sign-in"
        alert.informativeText =
            "Your sign-in couldn't be finalized (\(UserFacingError.message(for: error))). Quitting now may require you to sign in again."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Anyway")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return .retry
        case .alertThirdButtonReturn:
            return .quitAnyway
        default:
            return .cancel
        }
    }
}

@main
struct AlkemioMacApp: App {
    @NSApplicationDelegateAdaptor(AlkemioMacAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusedValue(\.activeMemoSession) private var activeMemoSession
    @State private var store: MessengerStore

    init() {
        let dataDir = Self.resolveAppDataDir()
        let savedConfig = Self.loadSavedConfig()
        let savedSendKeyBehavior = Self.loadSavedSendKeyBehavior()
        let savedLinkPreviewsEnabled = Self.loadSavedLinkPreviewsEnabled()
        let savedShowArchivedRooms = Self.loadSavedShowArchivedRooms()
        let savedLastSelectedRoomId = Self.loadSavedLastSelectedRoomId(for: savedConfig.homeserverURL)
        let store = MessengerStore(
            connectionConfig: savedConfig,
            dataDir: dataDir,
            secureStore: KeychainSecureStore(service: "io.alkem.messenger"),
            oauthAuthorizer: SystemBrowserOAuthAuthorizer(callbackScheme: "io.alkem.messenger"),
            featureFlags: .mvp,
            sendKeyBehavior: savedSendKeyBehavior,
            linkPreviewsEnabled: savedLinkPreviewsEnabled,
            showArchivedRooms: savedShowArchivedRooms,
            initialSelectedRoomId: savedLastSelectedRoomId
        )
        store.onConfigCommitted = Self.persistConfig
        store.onSendKeyBehaviorChanged = Self.persistSendKeyBehavior
        store.onLinkPreviewsEnabledChanged = Self.persistLinkPreviewsEnabled
        store.onShowArchivedRoomsChanged = Self.persistShowArchivedRooms
        store.onSelectedRoomChanged = Self.persistLastSelectedRoomId
        store.onUnreadBadgeChanged = { [weak store] _ in
            let count = Int(store?.effectiveBadgeCount ?? 0)
            MacNotificationCoordinator.shared.updateDockBadge(count: count)
        }
        store.onIncomingUnreadNotification = { notification in
            MacNotificationCoordinator.shared.postIncomingMessage(notification)
        }
        store.onRoomMarkedRead = { roomId in
            MacNotificationCoordinator.shared.clearDeliveredNotifications(for: roomId)
        }
        store.onClearAllNotifications = {
            MacNotificationCoordinator.shared.clearAllNotifications()
        }
        store.isRoomActivelyFocused = { roomId in
            AlkemioMacAppDelegate.isMainWindowActivelyShowing(roomId: roomId)
        }
        MacNotificationCoordinator.shared.isRoomActivelyVisible = { roomId in
            AlkemioMacAppDelegate.isMainWindowActivelyShowing(roomId: roomId)
        }
        MacNotificationCoordinator.shared.activeAccountId = { [weak store] in
            store?.activeNotificationAccountId
        }
        MacNotificationCoordinator.shared.onSelectRoom = { [weak store] roomId, accountId in
            guard store?.handleNotificationTap(roomId: roomId, accountId: accountId) == true else {
                return
            }
            AlkemioMacAppDelegate.bringMainWindowToFront()
        }
        AlkemioMacAppDelegate.sharedStore = store
        self._store = State(initialValue: store)
    }

    var body: some Scene {
        Window("Alkemio", id: "main") {
            MessengerShellView(store: store)
                .frame(minWidth: 820, minHeight: 540)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
                .onAppear {
                    AlkemioMacAppDelegate.reopenMainWindow = {
                        openWindow(id: "main")
                    }
                    store.onOpenDocumentWindow = { docId in
                        openWindow(id: "document", value: docId)
                    }
                    store.onOpenWhiteboardWindow = { docId in
                        openWindow(id: "whiteboard", value: docId)
                    }
                    store.onOpenWopiWindow = { docId in
                        openWindow(id: "wopi-document", value: docId)
                    }
                    store.onCloseWopiWindow = { docId in
                        dismissWindow(id: "wopi-document", value: docId)
                    }
                    store.onOpenPdfWindow = { docId in
                        openWindow(id: "pdf-document", value: docId)
                    }
                    store.onClosePdfWindow = { docId in
                        dismissWindow(id: "pdf-document", value: docId)
                    }
                    store.onFocusMainWindow = {
                        openWindow(id: "main")
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    }
                    store.onOpenCallWindow = {
                        openWindow(id: "call")
                    }
                    store.onFocusCallWindow = {
                        if let callWindow = AlkemioCallWindowRegistry.shared.window {
                            if callWindow.isMiniaturized {
                                callWindow.deminiaturize(nil)
                            }
                            callWindow.makeKeyAndOrderFront(nil)
                            NSApplication.shared.activate(ignoringOtherApps: true)
                        } else {
                            openWindow(id: "call")
                        }
                    }
                    store.onCloseCallWindow = {
                        AlkemioCallWindowRegistry.shared.window?.close()
                    }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .keyboardShortcut("0", modifiers: .command)
        .commands {
            CommandMenu("Alkemio") {
                Button("Quick Switcher…") {
                    if let memo = activeMemoSession {
                        memo.linkDraftUrl = ""
                        memo.showLinkPopover = true
                    } else {
                        openWindow(id: "main")
                        store.showQuickSwitcher = true
                    }
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(activeMemoSession == nil && store.sessionState != .signedIn)

                Button("New Chat…") {
                    openWindow(id: "main")
                    store.showNewChatSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.sessionState != .signedIn)

                Divider()

                Button("Search in Chat") {
                    if let memo = activeMemoSession {
                        memo.showFindBar = true
                    } else {
                        openWindow(id: "main")
                        store.toggleInspector(.search)
                    }
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(activeMemoSession == nil && store.selectedRoomId == nil)

                Button(
                    store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil
                        ? ClarityStrings.spacesCmdOutline
                        : "Toggle Chat Info"
                ) {
                    openWindow(id: "main")
                    store.toggleContextOutlineOrChatInfo()
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(
                    !(store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil)
                        && store.selectedRoomId == nil
                )

                Button("Refresh Activity") {
                    openWindow(id: "main")
                    Task { await store.loadAlkemioNotifications(reset: true) }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!store.isActivitySectionActive)

                Divider()

                Button(ClarityStrings.spacesCmdDiscussion) {
                    openWindow(id: "main")
                    store.toggleActiveSpaceDiscussion()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!(store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil))

                Button(ClarityStrings.spacesCmdReviewMode) {
                    openWindow(id: "main")
                    store.toggleActiveSpaceReviewMode()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!(store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil))

                Button(ClarityStrings.spacesCmdDockedMemo) {
                    openWindow(id: "main")
                    store.toggleDockedSpaceMemo()
                }
                .keyboardShortcut("\\", modifiers: .command)
                .disabled(!(store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil))

                Button(ClarityStrings.spacesCmdJourneyBack) {
                    openWindow(id: "main")
                    store.navigateSpaceBack()
                }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(!(store.experimentalSpacesEnabled && store.isSpacesSectionActive))

                Button(ClarityStrings.spacesCmdNextStage) {
                    openWindow(id: "main")
                    Task { await store.stepSpaceStage(delta: 1) }
                }
                .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                .disabled(!(store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil))

                Button(ClarityStrings.spacesCmdPrevStage) {
                    openWindow(id: "main")
                    Task { await store.stepSpaceStage(delta: -1) }
                }
                .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                .disabled(!(store.experimentalSpacesEnabled && store.isSpacesSectionActive && store.activeSpaceLensId != nil))
            }
        }

        WindowGroup(id: "document", for: String.self) { $documentId in
            if let documentId, !documentId.isEmpty {
                MemoEditorWindowView(
                    session: store.memoSession(for: documentId),
                    onClose: { store.closePopoutMemo(documentId: documentId) }
                )
                .frame(minWidth: 520, minHeight: 420)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
                .environment(\.openURL, OpenURLAction { url in
                    store.handleInAppURL(url) ? .handled : .systemAction
                })
            }
        }
        .defaultSize(width: 820, height: 740)

        WindowGroup(id: "whiteboard", for: String.self) { $documentId in
            if let documentId, !documentId.isEmpty {
                WhiteboardWindowView(
                    session: store.whiteboardSession(for: documentId),
                    onClose: { store.closeWhiteboardSession(documentId: documentId) }
                )
                .frame(minWidth: 640, minHeight: 480)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
                .environment(\.openURL, OpenURLAction { url in
                    store.handleInAppURL(url) ? .handled : .systemAction
                })
            }
        }
        .defaultSize(width: 1080, height: 760)

        WindowGroup(id: "wopi-document", for: String.self) { $documentId in
            if let documentId, !documentId.isEmpty {
                WopiDocumentWindowView(
                    store: store,
                    documentId: documentId,
                    onClose: { store.onCloseWopiWindow?(documentId) }
                )
                .frame(minWidth: 720, minHeight: 540)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
                .environment(\.openURL, OpenURLAction { url in
                    store.handleInAppURL(url) ? .handled : .systemAction
                })
            }
        }
        .defaultSize(width: 1120, height: 780)

        WindowGroup(id: "pdf-document", for: String.self) { $documentId in
            if let documentId, !documentId.isEmpty {
                PdfDocumentWindowView(
                    store: store,
                    documentId: documentId,
                    onClose: { store.onClosePdfWindow?(documentId) }
                )
                .frame(minWidth: 640, minHeight: 500)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
                .environment(\.openURL, OpenURLAction { url in
                    store.handleInAppURL(url) ? .handled : .systemAction
                })
            }
        }
        .defaultSize(width: 960, height: 760)

        Window("Call", id: "call") {
            UndockedCallWindowView(store: store)
                .frame(minWidth: 640, minHeight: 440)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
        }
        .defaultSize(width: 960, height: 640)

        Settings {
            SettingsSheetView(store: store, isEmbeddedWindow: true)
                .preferredColorScheme(Self.colorScheme(for: store.appPreferences.appearance))
        }
    }

    private static func colorScheme(for pref: FfiAppearancePreference) -> ColorScheme? {
        switch pref {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private static func resolveAppDataDir() -> String {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("io.alkem.messenger", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    private static let configDefaultsKey = "io.alkem.messenger.connectionConfig"
    private static let sendKeyBehaviorDefaultsKey = "io.alkem.messenger.sendKeyBehavior"
    private static let linkPreviewsEnabledDefaultsKey = "io.alkem.messenger.linkPreviewsEnabled"
    private static let showArchivedRoomsDefaultsKey = "io.alkem.messenger.showArchivedRooms"
    private static let lastSelectedRoomDefaultsPrefix = "io.alkem.messenger.lastSelectedRoomId."

    private static func loadSavedConfig() -> AppConnectionConfig {
        guard let data = UserDefaults.standard.data(forKey: configDefaultsKey),
              let decoded = try? JSONDecoder().decode(AppConnectionConfig.self, from: data)
        else {
            return AppConnectionConfig()
        }
        return decoded
    }

    private static func persistConfig(_ config: AppConnectionConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: configDefaultsKey)
        }
    }

    private static func loadSavedSendKeyBehavior() -> SendKeyBehavior {
        guard let raw = UserDefaults.standard.string(forKey: sendKeyBehaviorDefaultsKey),
              let behavior = SendKeyBehavior(rawValue: raw)
        else {
            return .enter
        }
        return behavior
    }

    private static func persistSendKeyBehavior(_ behavior: SendKeyBehavior) {
        UserDefaults.standard.set(behavior.rawValue, forKey: sendKeyBehaviorDefaultsKey)
    }

    private static func loadSavedLinkPreviewsEnabled() -> Bool {
        guard let value = UserDefaults.standard.object(forKey: linkPreviewsEnabledDefaultsKey) as? Bool else {
            return true
        }
        return value
    }

    private static func persistLinkPreviewsEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: linkPreviewsEnabledDefaultsKey)
    }

    private static func loadSavedShowArchivedRooms() -> Bool {
        UserDefaults.standard.bool(forKey: showArchivedRoomsDefaultsKey)
    }

    private static func persistShowArchivedRooms(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: showArchivedRoomsDefaultsKey)
    }

    private static func loadSavedLastSelectedRoomId(for homeserverURL: String) -> String? {
        UserDefaults.standard.string(forKey: lastSelectedRoomDefaultsPrefix + homeserverURL)
    }

    private static func persistLastSelectedRoomId(_ roomId: String?, for homeserverURL: String) {
        let key = lastSelectedRoomDefaultsPrefix + homeserverURL
        if let roomId, !roomId.isEmpty {
            UserDefaults.standard.set(roomId, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}
