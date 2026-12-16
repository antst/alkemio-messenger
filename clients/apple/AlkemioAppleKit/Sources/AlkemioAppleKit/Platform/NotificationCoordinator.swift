import Foundation

#if os(macOS)
import AppKit
@preconcurrency import UserNotifications

/// Coordinates macOS native `UNUserNotificationCenter` banners and Dock badge updates.
///
/// Guards every `UNUserNotificationCenter.current()` access behind an `.app` bundle check so
/// `swift test` (which executes inside an unbundled `xctest` runner) never crashes with
/// `NSInternalInconsistencyException: bundleProxyForCurrentProcess is nil`.
@MainActor
public final class MacNotificationCoordinator: NSObject {
    public static let shared = MacNotificationCoordinator()

    public var isRoomActivelyVisible: ((String) -> Bool)?
    public var onSelectRoom: ((String) -> Void)?

    private var isConfigured = false

    private static var isRunningInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public func configureIfSupported() {
        guard !isConfigured, Self.isRunningInsideAppBundle else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    public func updateDockBadge(_ label: String?) {
        guard Self.isRunningInsideAppBundle else { return }
        NSApplication.shared.dockTile.badgeLabel = label
    }

    public func postIncomingMessage(_ notification: IncomingMessageNotification) {
        guard Self.isRunningInsideAppBundle else { return }
        if isRoomActivelyVisible?(notification.roomId) == true {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notification.roomTitle
        content.body = notification.body
        content.sound = .default
        content.threadIdentifier = notification.roomId
        content.userInfo = ["roomId": notification.roomId]

        let requestId = "alkemio-msg-\(notification.roomId)-\(notification.timestampMs ?? 0)-\(UUID().uuidString.prefix(6))"
        let request = UNNotificationRequest(identifier: requestId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    public func clearDeliveredNotifications(for roomId: String) {
        guard Self.isRunningInsideAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered
                .filter { ($0.request.content.userInfo["roomId"] as? String) == roomId }
                .map { $0.request.identifier }
            if !ids.isEmpty {
                Task { @MainActor in
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
                }
            }
        }
    }
}

extension MacNotificationCoordinator: @preconcurrency UNUserNotificationCenterDelegate {
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if let roomId = notification.request.content.userInfo["roomId"] as? String,
           isRoomActivelyVisible?(roomId) == true
        {
            return []
        }
        return [.banner, .sound]
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if let roomId = response.notification.request.content.userInfo["roomId"] as? String {
            onSelectRoom?(roomId)
        }
    }
}
#endif
