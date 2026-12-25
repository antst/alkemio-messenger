import Foundation
#if os(iOS)
import UIKit
@preconcurrency import UserNotifications

/// Native iOS/iPadOS notification & APNs token coordinator (`WP-M4a`).
///
/// Wires `UNUserNotificationCenter` permissions (requested in context after sign-in),
/// local notifications, active-room suppression in `willPresent`, badge sync, and APNs
/// hex token capture ready for `alkem-io/server-go#264` push registration.
@MainActor
public final class IOSNotificationCoordinator: NSObject {
    public static let shared = IOSNotificationCoordinator()

    public private(set) var apnsTokenHex: String?
    private var hasRequestedAuthorization = false
    private var latestBadgeCount: Int = 0
    private var onOpenRoom: ((String) -> Void)?
    private var isRoomActivelyFocused: ((String) -> Bool)?

    public func configure(
        onOpenRoom: @escaping (String) -> Void,
        isRoomActivelyFocused: @escaping (String) -> Bool
    ) {
        self.onOpenRoom = onOpenRoom
        self.isRoomActivelyFocused = isRoomActivelyFocused
        UNUserNotificationCenter.current().delegate = self
    }

    /// Requests notification authorization after the user signs in (never on cold launch before sign-in).
    public func requestAuthorizationAfterSignIn() {
        guard !hasRequestedAuthorization else { return }
        hasRequestedAuthorization = true
        let center = UNUserNotificationCenter.current()
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
            if granted {
                UIApplication.shared.registerForRemoteNotifications()
            }
            applyCurrentAppIconBadge()
        }
    }

    public func updateAppIconBadge(count: Int) {
        latestBadgeCount = max(0, count)
        applyCurrentAppIconBadge()
    }

    private func applyCurrentAppIconBadge() {
        let countToApply = latestBadgeCount
        UNUserNotificationCenter.current().setBadgeCount(countToApply) { _ in }
    }

    public func didRegisterAPNsToken(_ deviceToken: Data) {
        apnsTokenHex = deviceToken.map { String(format: "%02x", $0) }.joined()
    }

    public func didFailAPNsRegistration(_ error: Error) {
        NSLog("AlkemioIOS: APNs registration failed: %@", error.localizedDescription)
    }

    public func postLocalNotification(_ payload: IncomingMessageNotification) {
        guard payload.showBanner || payload.playSound else { return }
        let content = UNMutableNotificationContent()
        content.title = payload.roomTitle
        content.body = payload.body
        content.threadIdentifier = payload.roomId
        content.userInfo = ["room_id": payload.roomId]
        if payload.playSound {
            content.sound = .default
        }
        let req = UNNotificationRequest(
            identifier: "alkemio-msg-\(payload.roomId)-\(payload.timestampMs ?? 0)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(req)
    }

    public func clearNotifications(forRoomId roomId: String) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { delivered in
            let ids = delivered
                .filter { ($0.request.content.userInfo["room_id"] as? String) == roomId }
                .map(\.request.identifier)
            if !ids.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    public func clearAllNotifications() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }
}

extension IOSNotificationCoordinator: UNUserNotificationCenterDelegate {
    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let roomId = response.notification.request.content.userInfo["room_id"] as? String
        Task { @MainActor in
            if let roomId, !roomId.isEmpty {
                self.onOpenRoom?(roomId)
            }
            completionHandler()
        }
    }

    nonisolated public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let roomId = notification.request.content.userInfo["room_id"] as? String
        Task { @MainActor in
            if let roomId, !roomId.isEmpty, self.isRoomActivelyFocused?(roomId) == true {
                completionHandler([])
            } else {
                completionHandler([.banner, .sound, .badge])
            }
        }
    }
}
#endif
