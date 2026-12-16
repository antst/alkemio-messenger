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
    private var isTerminating: Bool = false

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
            "Your sign-in or credential update could not be finalized (\(error.localizedDescription)). Quitting now may leave an active device or require you to sign in again."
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
    @State private var store: MessengerStore

    init() {
        let dataDir = Self.resolveAppDataDir()
        let savedConfig = Self.loadSavedConfig()
        let savedSendKeyBehavior = Self.loadSavedSendKeyBehavior()
        let store = MessengerStore(
            connectionConfig: savedConfig,
            dataDir: dataDir,
            secureStore: KeychainSecureStore(service: "io.alkem.messenger"),
            oauthAuthorizer: SystemBrowserOAuthAuthorizer(callbackScheme: "io.alkem.messenger"),
            featureFlags: .mvp,
            sendKeyBehavior: savedSendKeyBehavior
        )
        store.onConfigCommitted = Self.persistConfig
        store.onSendKeyBehaviorChanged = Self.persistSendKeyBehavior
        AlkemioMacAppDelegate.sharedStore = store
        self._store = State(initialValue: store)
    }

    var body: some Scene {
        Window("Alkemio", id: "main") {
            MessengerShellView(store: store)
                .frame(minWidth: 820, minHeight: 540)
                .task {
                    await store.bootstrap()
                }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandMenu("Alkemio") {
                Button("Quick Switcher…") {
                    store.showQuickSwitcher = true
                }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(store.sessionState != .signedIn)

                Button("New Chat or Group…") {
                    store.showNewChatSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.sessionState != .signedIn)

                Divider()

                Button("Search in Conversation") {
                    store.toggleInspector(.search)
                }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(store.selectedRoomId == nil)

                Button("Toggle Room Info") {
                    store.toggleInspector(.roomInfo)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(store.selectedRoomId == nil)
            }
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
}
