import AlkemioFFI
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Adaptive Clarity layout breakpoints (§8.4).
public enum ClarityBreakpoint: Equatable, Sendable {
    /// Compact phone (`width < 600 pt`): 2-tab bottom bar (`Chats` + `Settings`), pushed `NavigationStack`.
    case compact
    /// Medium iPad Split View / mini (`600 <= width < 840 pt`): rail + list + chat, slide-over Inspector.
    case medium
    /// Expanded iPad (`840 <= width < 1100 pt`): rail + list + chat, overlay Inspector.
    case expanded
    /// Wide iPad / desktop (`width >= 1100 pt`): rail + list + chat + inline 3rd-column Inspector.
    case wide

    public static func forWidth(_ width: CGFloat) -> ClarityBreakpoint {
        if width < 600 {
            return .compact
        } else if width < 840 {
            return .medium
        } else if width < 1100 {
            return .expanded
        } else {
            return .wide
        }
    }

    public var railWidth: CGFloat {
        switch self {
        case .compact: return 0
        case .medium, .expanded, .wide: return 64
        }
    }

    public var sidebarWidth: CGFloat {
        switch self {
        case .compact: return 0
        case .medium: return 300
        case .expanded: return 320
        case .wide: return 320
        }
    }

    public var usesSlideOverInspector: Bool {
        self == .medium || self == .expanded
    }
}

/// Mobile chat-list horizontal swipe preference (§8.5, user-locked default: `.chatActions`).
public enum ChatListSwipeMode: String, CaseIterable, Identifiable, Sendable {
    case chatActions
    case switchFolders

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chatActions: return "Chat actions"
        case .switchFolders: return "Switch folders"
        }
    }

    public static let defaultsKey = "alkemio.mobile.chatListSwipeMode"

    public static func load(from defaults: UserDefaults = .standard) -> ChatListSwipeMode {
        guard let raw = defaults.string(forKey: defaultsKey),
              let mode = ChatListSwipeMode(rawValue: raw)
        else {
            return .chatActions
        }
        return mode
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Deterministic avatar palette index backed by Rust `AlkemioFFI.computeAvatarColorIndex(seed:)`,
/// guaranteeing identical avatar colors across macOS, iOS, Qt, Android, and Web.
public enum ClarityAvatarPalette {
    public static func colorIndex(for key: String) -> UInt8 {
        AlkemioFFI.computeAvatarColorIndex(seed: key)
    }
}

/// Cross-platform haptic feedback helper (active on iOS/iPadOS, no-op on macOS).
@MainActor
public enum MobileHaptics {
    public static func light() {
        #if os(iOS)
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
        #endif
    }

    public static func medium() {
        #if os(iOS)
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.impactOccurred()
        #endif
    }

    public static func selection() {
        #if os(iOS)
        let gen = UISelectionFeedbackGenerator()
        gen.selectionChanged()
        #endif
    }
}
