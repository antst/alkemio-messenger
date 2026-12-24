import AlkemioFFI
import Foundation

/// Scope filter pills inside a Space Lens Working List (`WP-M7-1b`).
public enum SpaceWorkingScope: String, CaseIterable, Identifiable, Sendable {
    case all
    case needsYou
    case posts
    case docs
    case updates

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return ClarityStrings.spacesScopeAll
        case .needsYou: return ClarityStrings.spacesScopeNeedsYou
        case .posts: return ClarityStrings.spacesScopePosts
        case .docs: return ClarityStrings.spacesScopeDocs
        case .updates: return ClarityStrings.spacesScopeUpdates
        }
    }
}

/// Compact single-line Return Strip target when drilled deep from a conversation or post.
public struct SpaceReturnTarget: Equatable, Sendable {
    public let title: String
    public let spaceId: String?
    public let postId: String?
    public let roomId: String?

    public init(
        title: String,
        spaceId: String? = nil,
        postId: String? = nil,
        roomId: String? = nil
    ) {
        self.title = title
        self.spaceId = spaceId
        self.postId = postId
        self.roomId = roomId
    }
}

/// Attached Discussion / Comments / Updates room context bound to the active Space object
/// (Post, Response, Updates scope, or popped-out Document window).
public struct SpaceDiscussionContext: Equatable, Sendable {
    public let roomId: String
    public let roomKind: FfiRoomKind
    public let title: String
    public var leaseId: UInt64?
    public var items: [FfiTimelineItem]
    public var highlightedMessageId: String?
    public var draftText: String
    public var canSend: Bool
    public var isLoading: Bool
    public var errorMessage: String?

    public init(
        roomId: String,
        roomKind: FfiRoomKind,
        title: String,
        leaseId: UInt64? = nil,
        items: [FfiTimelineItem] = [],
        highlightedMessageId: String? = nil,
        draftText: String = "",
        canSend: Bool = true,
        isLoading: Bool = false,
        errorMessage: String? = nil
    ) {
        self.roomId = roomId
        self.roomKind = roomKind
        self.title = title
        self.leaseId = leaseId
        self.items = items
        self.highlightedMessageId = highlightedMessageId
        self.draftText = draftText
        self.canSend = canSend
        self.isLoading = isLoading
        self.errorMessage = errorMessage
    }
}

/// Pure, unit-testable poll choice selection enforcing `minChoices`, `maxChoices`, and
/// `allowsMultiple` with an explicit `Submit` button (NEVER auto-votes on tap).
public struct SpacePollSelectionState: Equatable, Sendable {
    public var selectedOptionIds: [String]

    public init(selectedOptionIds: [String] = []) {
        self.selectedOptionIds = selectedOptionIds
    }

    public mutating func toggleOption(_ optionId: String, poll: FfiPollContentView) {
        guard poll.status == .open else { return }
        let maxAllowed = max(1, Int(poll.maxChoices))
        if !poll.allowsMultiple || maxAllowed <= 1 {
            if selectedOptionIds == [optionId] && poll.minChoices == 0 {
                selectedOptionIds = []
            } else {
                selectedOptionIds = [optionId]
            }
            return
        }
        if let idx = selectedOptionIds.firstIndex(of: optionId) {
            selectedOptionIds.remove(at: idx)
        } else if selectedOptionIds.count < maxAllowed {
            selectedOptionIds.append(optionId)
        }
    }

    public func canSubmit(poll: FfiPollContentView) -> Bool {
        guard poll.status == .open else { return false }
        let minRequired = max(1, Int(poll.minChoices))
        let maxAllowed = max(minRequired, Int(poll.maxChoices))
        guard selectedOptionIds.count >= minRequired,
              selectedOptionIds.count <= maxAllowed
        else {
            return false
        }
        return Set(selectedOptionIds) != Set(poll.myVotes)
    }
}

/// Pure, unit-testable Collabora Office (`WOPI`) origin allowlist & expiry helper (`ADR-0018`).
public struct WopiOriginPolicy: Equatable, Sendable {
    public enum NavigationDecision: Equatable, Sendable {
        case allowInWebView
        case openExternalInBrowser
        case block
    }

    public let allowedOrigin: String

    public init?(editorUrl: String) {
        guard let url = URL(string: editorUrl),
              let origin = Self.normalizedOrigin(for: url)
        else {
            return nil
        }
        self.allowedOrigin = origin
    }

    public static func normalizedOrigin(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        if let port = url.port {
            let isDefaultPort = (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
            return isDefaultPort ? "\(scheme)://\(host)" : "\(scheme)://\(host):\(port)"
        }
        return "\(scheme)://\(host)"
    }

    public func decide(for url: URL?) -> NavigationDecision {
        guard let url else { return .block }
        if url.absoluteString == "about:blank" {
            return .allowInWebView
        }
        guard let scheme = url.scheme?.lowercased() else {
            return .block
        }
        if scheme == "file" || scheme == "javascript" || scheme == "data" {
            return .block
        }
        if scheme == "https" || scheme == "http" {
            if let origin = Self.normalizedOrigin(for: url), origin == allowedOrigin {
                return .allowInWebView
            }
            return .openExternalInBrowser
        }
        return .block
    }

    /// Computes how many seconds until we should proactively re-mint the WOPI session before
    /// `expiresAtMs`, clamped to at least `5` seconds so we never spin in a tight loop.
    public static func refreshDelaySeconds(
        expiresAtMs: Int64,
        nowMs: Int64,
        leadSeconds: Double = 60
    ) -> Double? {
        guard expiresAtMs > 0 else { return nil }
        let remainingSec = Double(expiresAtMs - nowMs) / 1000.0
        let target = remainingSec - leadSeconds
        return max(5.0, target)
    }
}

/// Finite Activity Briefing buckets (`WP-M7-1b`).
public enum ActivityBriefingBucket: String, CaseIterable, Sendable {
    case needsYou
    case moved
    case stillOpen
    case earlier
}

/// Pure, unit-testable sectioning & Queue Reader helper for the Actionable Finite Activity Briefing.
public struct ActivityBriefingSectioning: Equatable, Sendable {
    public let needsYou: [FfiAlkemioNotificationItem]
    public let moved: [FfiAlkemioNotificationItem]
    public let stillOpen: [FfiAlkemioNotificationItem]
    public let earlier: [FfiAlkemioNotificationItem]

    public init(items: [FfiAlkemioNotificationItem]) {
        var needsYou: [FfiAlkemioNotificationItem] = []
        var moved: [FfiAlkemioNotificationItem] = []
        var stillOpen: [FfiAlkemioNotificationItem] = []
        var earlier: [FfiAlkemioNotificationItem] = []

        for item in items {
            let actionable = Self.isActionable(item)
            if !item.isRead {
                if actionable {
                    needsYou.append(item)
                } else {
                    moved.append(item)
                }
            } else if item.targetRequestId != nil {
                stillOpen.append(item)
            } else {
                earlier.append(item)
            }
        }
        self.needsYou = needsYou
        self.moved = moved
        self.stillOpen = stillOpen
        self.earlier = earlier
    }

    public static func isActionable(_ item: FfiAlkemioNotificationItem) -> Bool {
        if item.targetRequestId != nil { return true }
        let upper = "\(item.category) \(item.kind)".uppercased()
        return upper.contains("MENTION")
            || upper.contains("REPLY")
            || upper.contains("INVIT")
            || upper.contains("POLL")
            || upper.contains("REQUEST")
    }

    /// Returns `(1-based index, total)` if `notificationId` is in the `Needs you` queue.
    public func queuePosition(for notificationId: String) -> (index: Int, total: Int)? {
        guard let idx = needsYou.firstIndex(where: { $0.id == notificationId }) else {
            return nil
        }
        return (index: idx + 1, total: needsYou.count)
    }

    /// Returns the next `Needs you` notification ID after `currentId`, or `nil` when finished.
    public func nextNeedsYouId(after currentId: String) -> String? {
        guard let idx = needsYou.firstIndex(where: { $0.id == currentId }) else {
            return needsYou.first?.id
        }
        let nextIdx = idx + 1
        return nextIdx < needsYou.count ? needsYou[nextIdx].id : nil
    }
}

/// Pure, unit-testable tracker guaranteeing symmetric `acquireRoomInterest` / `releaseRoomInterest`
/// calls with zero duplicate or leaked leases across room switches, closes, and sign-outs.
public struct RoomInterestLeaseTracker: Equatable, Sendable {
    public private(set) var leasesByRoomId: [String: UInt64] = [:]

    public init() {}

    public func existingLease(for roomId: String) -> UInt64? {
        leasesByRoomId[roomId]
    }

    public mutating func recordAcquire(roomId: String, leaseId: UInt64) -> UInt64? {
        let replaced = leasesByRoomId.updateValue(leaseId, forKey: roomId)
        return replaced == leaseId ? nil : replaced
    }

    public mutating func takeRelease(for roomId: String) -> UInt64? {
        leasesByRoomId.removeValue(forKey: roomId)
    }

    public mutating func takeAllForRelease() -> [UInt64] {
        let all = Array(leasesByRoomId.values)
        leasesByRoomId.removeAll()
        return all
    }
}
