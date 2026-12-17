import AlkemioFFI
import SwiftUI

/// Active trailing `@query` token at the end of a composer string.
public struct MentionQuery: Equatable, Sendable {
    public let query: String
    public let range: Range<String.Index>
}

/// Candidate shown in the `@` mention autocomplete bar.
public enum MentionCandidate: Identifiable, Equatable, Sendable {
    case room
    case member(FfiRoomMember)

    public var id: String {
        switch self {
        case .room: return "__alkemio_mention_room__"
        case .member(let m): return m.actorId
        }
    }

    public var insertLabel: String {
        switch self {
        case .room:
            return "room"
        case .member(let m):
            let trimmed = m.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? String(m.actorId.prefix(8)) : trimmed
        }
    }
}

/// Pure, unit-testable `@` mention parser and resolver for Matrix `m.mentions` (`alkem-io/server-go#232`).
public enum MentionParser {
    /// Detects a trailing `@query` at the end of `text` when `@` starts the string or follows
    /// whitespace (ignoring email addresses like `user@example.com`).
    public static func trailingMentionQuery(in text: String) -> MentionQuery? {
        guard !text.isEmpty, let atIdx = text.lastIndex(of: "@") else { return nil }
        if atIdx > text.startIndex {
            let prev = text[text.index(before: atIdx)]
            guard prev.isWhitespace || prev == "(" || prev == "[" else { return nil }
        }
        let afterAt = text.index(after: atIdx)
        let query = String(text[afterAt...])
        // Stop matching once the user inserts a newline or finishes with whitespace after a token.
        if query.contains("\n") || query.contains("\t") {
            return nil
        }
        // Allow up to one space inside a full-name query (e.g. `@Polina Bo`), but not trailing spaces after 2+ words.
        let spaceCount = query.filter { $0 == " " }.count
        if spaceCount > 1 || query.hasPrefix(" ") {
            return nil
        }
        return MentionQuery(query: query, range: atIdx..<text.endIndex)
    }

    /// Filters room members (excluding self) and optional `@room` for the current `@query`.
    public static func candidates(
        for query: String,
        members: [FfiRoomMember],
        myActorId: String?,
        allowRoomMention: Bool,
        limit: Int = 8
    ) -> [MentionCandidate] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var results: [MentionCandidate] = []

        if allowRoomMention && (needle.isEmpty || "room".hasPrefix(needle)) {
            results.append(.room)
        }

        let filtered = members.filter { member in
            if let myActorId, member.actorId == myActorId {
                return false
            }
            if needle.isEmpty { return true }
            let name = (member.displayName ?? "").lowercased()
            let mxid = member.matrixUserId.lowercased()
            return name.contains(needle) || mxid.contains(needle)
        }
        .sorted { a, b in
            let aName = (a.displayName ?? a.actorId).lowercased()
            let bName = (b.displayName ?? b.actorId).lowercased()
            let aPrefix = !needle.isEmpty && aName.hasPrefix(needle)
            let bPrefix = !needle.isEmpty && bName.hasPrefix(needle)
            if aPrefix != bPrefix { return aPrefix }
            return aName < bName
        }

        for member in filtered {
            if results.count >= limit { break }
            results.append(.member(member))
        }
        return results
    }

    /// Replaces the trailing `@query` token with `@DisplayName ` (or `@room `).
    public static func applyingMention(
        _ candidate: MentionCandidate,
        to text: String,
        query: MentionQuery
    ) -> String {
        var updated = text
        updated.replaceSubrange(query.range, with: "@\(candidate.insertLabel) ")
        return updated
    }

    /// Extracts deduplicated mentioned actor UUIDs and `mentionRoom` flag from the final message
    /// text by claiming matched spans longest-first (`recorded` picks first, then known room
    /// members) so `@Anna Smith` never double-matches `@Anna` and `@Room Service` never triggers
    /// `@room`. Room-wide mentions require an explicit `@room` selection (`recordedRoomMention`).
    public static func extractMentions(
        in text: String,
        members: [FfiRoomMember],
        recorded: [String: String],
        allowRoomMention: Bool,
        recordedRoomMention: Bool = false
    ) -> (userIds: [String], mentionRoom: Bool) {
        var seen = Set<String>()
        var userIds: [String] = []
        var claimedRanges: [Range<String.Index>] = []

        func isClaimed(_ range: Range<String.Index>) -> Bool {
            claimedRanges.contains { $0.overlaps(range) }
        }

        func claimMentionTokens(_ label: String) -> Bool {
            guard !label.isEmpty else { return false }
            let token = "@\(label)"
            var searchRange = text.startIndex..<text.endIndex
            var matched = false
            while let found = text.range(of: token, options: .caseInsensitive, range: searchRange) {
                let validLeading: Bool
                if found.lowerBound == text.startIndex {
                    validLeading = true
                } else {
                    let prev = text[text.index(before: found.lowerBound)]
                    validLeading = prev.isWhitespace || prev == "(" || prev == "["
                }
                let validTrailing: Bool
                if found.upperBound == text.endIndex {
                    validTrailing = true
                } else {
                    let next = text[found.upperBound]
                    validTrailing = !next.isLetter && !next.isNumber
                }
                if validLeading && validTrailing && !isClaimed(found) {
                    claimedRanges.append(found)
                    matched = true
                }
                searchRange = found.upperBound..<text.endIndex
            }
            return matched
        }

        // 1. Explicitly picked autocomplete mentions take precedence and claim their exact text
        // spans longest-first, preserving the selected actor's identity for that span.
        for (label, actorId) in recorded.sorted(by: {
            if $0.key.count != $1.key.count { return $0.key.count > $1.key.count }
            return $0.key < $1.key
        }) {
            if claimMentionTokens(label), seen.insert(actorId).inserted {
                userIds.append(actorId)
            }
        }

        // 2. Fallback for hand-typed `@DisplayName` tokens, also longest-first on unclaimed spans.
        let sortedMembers = members.compactMap { member -> (label: String, actorId: String)? in
            let label = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return label.isEmpty ? nil : (label, member.actorId)
        }
        .sorted {
            if $0.label.count != $1.label.count { return $0.label.count > $1.label.count }
            return $0.actorId < $1.actorId
        }
        for entry in sortedMembers {
            if claimMentionTokens(entry.label), seen.insert(entry.actorId).inserted {
                userIds.append(entry.actorId)
            }
        }

        // 3. Room-wide mentions require an explicit `@room` selection AND an unclaimed `@room`
        // token still present in the final message body.
        let mentionRoom = allowRoomMention && recordedRoomMention && claimMentionTokens("room")
        return (userIds, mentionRoom)
    }
}

/// Inline autocomplete strip above the composer when typing `@name` or `@room`.
public struct MentionAutocompleteBarView: View {
    public let suggestions: [MentionCandidate]
    public let store: MessengerStore
    public let onSelect: (MentionCandidate) -> Void

    public init(
        suggestions: [MentionCandidate],
        store: MessengerStore,
        onSelect: @escaping (MentionCandidate) -> Void
    ) {
        self.suggestions = suggestions
        self.store = store
        self.onSelect = onSelect
    }

    public var body: some View {
        if !suggestions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(suggestions) { candidate in
                        Button {
                            onSelect(candidate)
                        } label: {
                            HStack(spacing: 6) {
                                switch candidate {
                                case .room:
                                    Image(systemName: "person.3.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 20, height: 20)
                                        .background(Color.accentColor.opacity(0.14), in: Circle())
                                    Text("@room")
                                        .font(.caption.weight(.semibold))
                                    Text("Notify everyone")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                case .member(let member):
                                    AvatarView(
                                        monogram: member.avatarMonogram,
                                        colorIndex: member.avatarColorIndex,
                                        avatarMxc: member.avatarMxc,
                                        size: 20,
                                        store: store
                                    )
                                    Text(candidate.insertLabel)
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
            .background(Color.primary.opacity(0.02))
            Divider()
        }
    }
}
