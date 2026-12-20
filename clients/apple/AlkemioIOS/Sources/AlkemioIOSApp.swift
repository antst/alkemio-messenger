import AlkemioAppleKit
import AlkemioFFI
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

#if os(iOS)
@MainActor
final class AlkemioIOSAppDelegate: NSObject, UIApplicationDelegate {
    static var sharedStore: MessengerStore?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        IOSNotificationCoordinator.shared.configure { roomId in
            Task { @MainActor in
                Self.sharedStore?.selectRoom(roomId)
            }
        }
        IOSCallKitCoordinator.shared.configure(
            onAnswer: { _, isVideo in
                Task { @MainActor in
                    await Self.sharedStore?.acceptIncomingCall(asVideo: isVideo)
                }
            },
            onEnd: { _ in
                Task { @MainActor in
                    if Self.sharedStore?.incomingCall != nil {
                        await Self.sharedStore?.declineIncomingCall()
                    } else {
                        await Self.sharedStore?.leaveActiveCall()
                    }
                }
            },
            onMuteChanged: { _, muted in
                Task { @MainActor in
                    if let store = Self.sharedStore, store.isCallMicEnabled == muted {
                        await store.toggleCallMic()
                    }
                }
            }
        )
        Task { @MainActor in
            await Self.sharedStore?.bootstrap()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        IOSNotificationCoordinator.shared.didRegisterAPNsToken(deviceToken)
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        IOSNotificationCoordinator.shared.didFailAPNsRegistration(error)
    }
}

@main
struct AlkemioIOSApp: App {
    @UIApplicationDelegateAdaptor(AlkemioIOSAppDelegate.self) private var appDelegate
    @State private var store: MessengerStore

    init() {
        let initialStore = MessengerStore(
            dataDir: Self.defaultDataDirectory(),
            secureStore: KeychainSecureStore(),
            oauthAuthorizer: SystemBrowserOAuthAuthorizer()
        )
        initialStore.onIncomingUnreadNotification = { payload in
            IOSNotificationCoordinator.shared.postLocalNotification(payload)
        }
        initialStore.onRoomMarkedRead = { roomId in
            IOSNotificationCoordinator.shared.clearNotifications(forRoomId: roomId)
        }
        initialStore.onClearAllNotifications = {
            IOSNotificationCoordinator.shared.clearAllNotifications()
        }
        AlkemioIOSAppDelegate.sharedStore = initialStore
        _store = State(initialValue: initialStore)
    }

    var body: some Scene {
        WindowGroup {
            AdaptiveMessengerShellView(store: store)
                .tint(ClarityTokens.Colors.accent)
                .preferredColorScheme(preferredColorScheme)
                .onOpenURL { url in
                    _ = store.handlePushDeepLink(rawUrl: url.absoluteString)
                }
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch store.appPreferences.appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private static func defaultDataDirectory() -> String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Alkemio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }
}
#endif
