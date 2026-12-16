import AlkemioFFI
import Foundation

/// Top-level workspace sections on the Left Navigation Rail (desktop) / Tab Bar (mobile).
///
/// Modeled from Day 1 per `docs/UI-CONCEPT.md` so multi-level Alkemio Spaces & Forums,
/// Activity Log, and Calendar snap in without refactoring. During MVP (`FeatureFlags.mvp`),
/// only `.chats` is rendered on the rail so the UI stays Telegram-clean with zero dead tabs.
public enum NavSection: String, CaseIterable, Identifiable, Sendable {
    case chats
    case spaces
    case activity
    case calendar

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chats: return "Chats"
        case .spaces: return "Spaces"
        case .activity: return "Activity"
        case .calendar: return "Calendar"
        }
    }

    public var systemImage: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .spaces: return "globe"
        case .activity: return "bell.fill"
        case .calendar: return "calendar"
        }
    }
}

public struct FeatureFlags: Equatable, Sendable {
    public var enableSpacesHierarchy: Bool
    public var enableActivityLog: Bool
    public var enableCalendar: Bool

    public init(
        enableSpacesHierarchy: Bool = false,
        enableActivityLog: Bool = false,
        enableCalendar: Bool = false
    ) {
        self.enableSpacesHierarchy = enableSpacesHierarchy
        self.enableActivityLog = enableActivityLog
        self.enableCalendar = enableCalendar
    }

    /// MVP ships complete DMs & Group chats without placeholder Spaces/Activity/Calendar chrome.
    public static let mvp = FeatureFlags()

    public var visibleSections: [NavSection] {
        var sections: [NavSection] = [.chats]
        if enableSpacesHierarchy { sections.append(.spaces) }
        if enableActivityLog { sections.append(.activity) }
        if enableCalendar { sections.append(.calendar) }
        return sections
    }
}

/// Telegram-style chat list filter pills mapping directly to `FfiChatFilter`.
public enum ChatFilterTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case direct
    case groups

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .unread: return "Unread"
        case .direct: return "DM"
        case .groups: return "Groups"
        }
    }

    public var ffiFilter: FfiChatFilter {
        switch self {
        case .all: return .all
        case .unread: return .unread
        case .direct: return .direct
        case .groups: return .groups
        }
    }
}

/// Collapsible 320px right inspector modes (closed by default per `docs/UI-CONCEPT.md`).
public enum InspectorMode: Equatable, Sendable {
    case none
    case thread(rootMessageId: String)
    case roomInfo
    case sharedMedia
    case search
}

/// Active message composer state (normal send, reply quote, or inline edit).
public enum ComposerMode: Equatable, Sendable {
    case normal
    case reply(target: FfiTimelineItem)
    case edit(target: FfiTimelineItem)
}

/// Configurable keyboard shortcut for sending messages from chat and thread composers.
///
/// - `enter`: `Enter` sends, `Shift+Enter` inserts a new line.
/// - `commandOrControlEnter`: `⌘+Enter` (macOS) / `Ctrl+Enter` (Win/Linux) sends,
///   while both `Enter` and `Shift+Enter` insert a new line.
public enum SendKeyBehavior: String, CaseIterable, Identifiable, Codable, Sendable {
    case enter
    case commandOrControlEnter

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .enter:
            return "Enter"
        case .commandOrControlEnter:
            #if os(macOS) || os(iOS)
            return "⌘ + Enter"
            #else
            return "Ctrl + Enter"
            #endif
        }
    }

    public var sendButtonTooltip: String {
        switch self {
        case .enter:
            return "Send message (Enter · Shift+Enter for new line)"
        case .commandOrControlEnter:
            #if os(macOS) || os(iOS)
            return "Send message (⌘+Enter · Enter for new line)"
            #else
            return "Send message (Ctrl+Enter · Enter for new line)"
            #endif
        }
    }
}

public enum SessionState: Equatable, Sendable {
    case restoring
    case signedOut
    case signingIn
    case signedIn
}

/// Persistent connection configuration used to initialize `AlkemioClient`.
public struct AppConnectionConfig: Equatable, Codable, Sendable {
    public var homeserverURL: String
    public var graphqlURL: String
    public var serverName: String
    public var oauthClientID: String
    public var oauthRedirectURI: String

    public init(
        homeserverURL: String = "https://alkem.io",
        graphqlURL: String? = nil,
        serverName: String? = nil,
        oauthClientID: String = "alkemio-messenger",
        oauthRedirectURI: String = "io.alkem.messenger:/callback"
    ) {
        let trimmed = homeserverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        self.homeserverURL = normalized
        self.graphqlURL = graphqlURL ?? "\(normalized)/graphql"
        self.serverName = serverName ?? Self.deriveServerName(from: normalized)
        self.oauthClientID = oauthClientID
        self.oauthRedirectURI = oauthRedirectURI
    }

    public static func deriveServerName(from homeserverURL: String) -> String {
        guard let url = URL(string: homeserverURL), let host = url.host else {
            return "alkem.io"
        }
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }

    public func ffiConfig(dataDir: String) -> FfiEngineConfig {
        FfiEngineConfig(
            homeserverUrl: homeserverURL,
            graphqlUrl: graphqlURL,
            serverName: serverName,
            dataDir: dataDir,
            oauthClientId: oauthClientID,
            oauthRedirectUri: oauthRedirectURI
        )
    }
}
