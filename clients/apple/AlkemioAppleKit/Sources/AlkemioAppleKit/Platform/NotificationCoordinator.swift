import AlkemioFFI
import Foundation

#if os(macOS)
import AppKit
@preconcurrency import UserNotifications

/// Coordinates macOS native `UNUserNotificationCenter` banners, app-local sounds, and Dock badge updates.
///
/// Guards every `UNUserNotificationCenter.current()` access behind an `.app` bundle check so
/// `swift test` (which executes inside an unbundled `xctest` runner) never crashes with
/// `NSInternalInconsistencyException: bundleProxyForCurrentProcess is nil`.
@MainActor
public final class MacNotificationCoordinator: NSObject {
    public static let shared = MacNotificationCoordinator()

    public var isRoomActivelyVisible: ((String) -> Bool)?
    public var activeAccountId: (() -> String?)?
    public var onSelectRoom: ((String, String?) -> Void)?

    private var isConfigured = false
    private var latestBadgeCount: Int = 0
    private var latestBadgeLabel: String?

    private static var isRunningInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public func configureIfSupported() {
        guard !isConfigured, Self.isRunningInsideAppBundle else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
            Task { @MainActor in
                MacNotificationCoordinator.shared.applyCurrentDockBadge()
            }
        }
    }

    public func isSystemNotificationAuthorized() async -> Bool {
        guard Self.isRunningInsideAppBundle else { return true }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral, .notDetermined:
            return true
        case .denied:
            return false
        @unknown default:
            return true
        }
    }

    public func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Plays the selected app-local notification sound (used both for incoming alerts and
    /// the Settings "Preview" button).
    public func playNotificationSound(_ sound: FfiNotificationSound) {
        let name: NSSound.Name?
        switch sound {
        case .default:
            name = NSSound.Name("Glass")
        case .pop:
            name = NSSound.Name("Pop")
        case .bell:
            name = NSSound.Name("Tink")
        case .soft:
            name = NSSound.Name("Submarine")
        case .none:
            name = nil
        }
        guard let name else { return }
        if let nsSound = NSSound(named: name) ?? NSSound(named: NSSound.Name("Ping")) {
            nsSound.stop()
            nsSound.play()
        }
    }

    public func updateDockBadge(_ label: String?) {
        let parsedCount: Int
        if let label, !label.isEmpty {
            parsedCount = Int(label.replacingOccurrences(of: "+", with: "")) ?? 1
        } else {
            parsedCount = 0
        }
        updateDockBadge(count: parsedCount, label: label)
    }

    public func updateDockBadge(count: Int, label: String?) {
        latestBadgeCount = max(0, count)
        latestBadgeLabel = label
        applyCurrentDockBadge()
    }

    private func applyCurrentDockBadge() {
        guard Self.isRunningInsideAppBundle else { return }
        let dockTile = NSApplication.shared.dockTile
        dockTile.badgeLabel = latestBadgeLabel
        dockTile.display()
        let countToApply = latestBadgeCount
        UNUserNotificationCenter.current().setBadgeCount(countToApply) { _ in }
    }

    public func postIncomingMessage(_ notification: IncomingMessageNotification) {
        guard Self.isRunningInsideAppBundle else { return }
        let isVisible = isRoomActivelyVisible?(notification.roomId) == true
        if isVisible {
            if notification.playSound && notification.sound != .none {
                playNotificationSound(notification.sound)
            }
            return
        }
        guard notification.showBanner else {
            if notification.playSound && notification.sound != .none {
                playNotificationSound(notification.sound)
            }
            return
        }
        let content = UNMutableNotificationContent()
        content.title = notification.roomTitle
        content.body = notification.body
        if notification.playSound && notification.sound == .default {
            content.sound = .default
        } else {
            content.sound = nil
            if notification.playSound && notification.sound != .none {
                playNotificationSound(notification.sound)
            }
        }
        content.threadIdentifier = notification.roomId
        content.userInfo = [
            "roomId": notification.roomId,
            "accountId": notification.accountId,
        ]

        let sanitizedAccount = notification.accountId
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let requestId = "alkemio-\(sanitizedAccount)-msg-\(notification.roomId)-\(notification.timestampMs ?? 0)-\(UUID().uuidString.prefix(6))"
        let request = UNNotificationRequest(identifier: requestId, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    public func clearAllNotifications() {
        guard Self.isRunningInsideAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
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
        let userInfo = response.notification.request.content.userInfo
        guard let roomId = userInfo["roomId"] as? String else { return }
        let notifAccountId = userInfo["accountId"] as? String
        guard let currentAccountId = activeAccountId?(),
              notifAccountId == currentAccountId
        else {
            return
        }
        onSelectRoom?(roomId, notifAccountId)
    }
}
#endif
