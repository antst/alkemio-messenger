import Foundation
#if os(iOS)
import ReplayKit
import SwiftUI
import UIKit
#endif

/// Parameterized ReplayKit broadcast configuration resolved strictly from `Info.plist`
/// (`AlkemioBroadcastAppGroup` / `RTCAppGroupIdentifier` and `AlkemioBroadcastExtensionBundleID` /
/// `RTCScreenSharingExtension`), falling back to `group.<CFBundleIdentifier>` and
/// `<CFBundleIdentifier>.broadcast` so zero private bundle IDs or team IDs are hardcoded.
public struct IOSBroadcastConfig: Equatable, Sendable {
    public let appGroupIdentifier: String
    public let extensionBundleIdentifier: String

    public init(appGroupIdentifier: String, extensionBundleIdentifier: String) {
        self.appGroupIdentifier = appGroupIdentifier
        self.extensionBundleIdentifier = extensionBundleIdentifier
    }

    public static func resolve(
        from infoDictionary: [String: Any]? = Bundle.main.infoDictionary
    ) -> IOSBroadcastConfig {
        let bundleId = ((infoDictionary?["CFBundleIdentifier"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? "io.alkem.messenger"

        let appGroup = firstNonEmpty(
            infoDictionary?["AlkemioBroadcastAppGroup"] as? String,
            infoDictionary?["RTCAppGroupIdentifier"] as? String
        ) ?? "group.\(bundleId)"

        let extensionId = firstNonEmpty(
            infoDictionary?["AlkemioBroadcastExtensionBundleID"] as? String,
            infoDictionary?["RTCScreenSharingExtension"] as? String
        ) ?? "\(bundleId).broadcast"

        return IOSBroadcastConfig(
            appGroupIdentifier: appGroup,
            extensionBundleIdentifier: extensionId
        )
    }

    private static func firstNonEmpty(_ candidates: String?...) -> String? {
        for candidate in candidates {
            if let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !trimmed.isEmpty,
               !trimmed.contains("$(")
            {
                return trimmed
            }
        }
        return nil
    }
}

#if os(iOS)
/// Invisible `RPSystemBroadcastPickerView` host that triggers iOS's native ReplayKit broadcast
/// picker sheet for the configured `AlkemioBroadcastExtension`.
@MainActor
public enum IOSReplayKitPickerLauncher {
    public static func presentBroadcastPicker(
        config: IOSBroadcastConfig = .resolve()
    ) {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        picker.preferredExtension = config.extensionBundleIdentifier
        picker.showsMicrophoneButton = false
        for subview in picker.subviews {
            if let button = subview as? UIButton {
                button.sendActions(for: .touchUpInside)
                return
            }
        }
    }
}
#endif
