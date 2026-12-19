import AlkemioFFI
import SwiftUI

/// Active trailing `@query` token at the end of a composer string.
public struct MentionQuery: Equatable, Sendable {
    public let query: String
    public let range: Range<String.Index>
}

/// Exact character-offset edit reported by the text editor (`NSTextViewDelegate`), allowing
/// mention selection reconciliation to distinguish deleting an identical occurrence from editing
/// a neighboring one (e.g. deleting the selected first `@room ` in `@room @room`).
public struct TextEditRange: Equatable, Sendable {
    public let replacedRange: Range<Int>
    public let replacementLength: Int

    public init(replacedRange: Range<Int>, replacementLength: Int) {
        self.replacedRange = replacedRange
        self.replacementLength = replacementLength
    }
}

/// A single mention explicitly picked from autocomplete, bound to its exact character offset
/// in the composer text so unrelated edits shift its span while edits overlapping or removing
/// that occurrence invalidate it.
public struct SelectedMention: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case actor(String)
        case room
    }

    public let target: Target
    /// Exact inserted mention token including leading `@` (e.g. `@Anna Smith` or `@room`).
    public let token: String
    /// Character offset (`0...text.count`) of `@` in the composer string.
    public let location: Int

    public init(target: Target, token: String, location: Int) {
        self.target = target
        self.token = token
        self.location = location
    }

    public var length: Int { token.count }
    public var endLocation: Int { location + length }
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

    /// Reconciles occurrence-bound mention selections across a composer text edit (`oldText` -> `newText`).
    ///
    /// When `edit` (the editor's actual replaced character range and replacement length) is supplied,
    /// reconciliation uses that exact edit span so deleting a selected `@room ` in `@room @room`
    /// invalidates the deleted occurrence instead of transferring it to the surviving literal.
    public static func reconcileSelections(
        _ selections: [SelectedMention],
        from oldText: String,
        to newText: String,
        edit: TextEditRange? = nil
    ) -> [SelectedMention] {
        guard !selections.isEmpty else { return [] }
        if oldText == newText && edit == nil { return selections }
        guard !newText.isEmpty else { return [] }

        let oldChars = Array(oldText)
        let newChars = Array(newText)

        guard let edit,
              edit.replacedRange.lowerBound >= 0,
              edit.replacedRange.upperBound <= oldChars.count,
              edit.replacementLength >= 0,
              oldChars.count - (edit.replacedRange.upperBound - edit.replacedRange.lowerBound) + edit.replacementLength == newChars.count
        else {
            // Without an exact editor replacement range, we cannot prove which occurrence was
            // edited (e.g., Select All -> Paste of `@room replacement` over `@room original`),
            // so conservatively invalidate all selections rather than risking a false mention.
            return []
        }

        let oldEditStart = edit.replacedRange.lowerBound
        let oldEditEnd = edit.replacedRange.upperBound
        let delta = edit.replacementLength - (oldEditEnd - oldEditStart)

        var reconciled: [SelectedMention] = []
        reconciled.reserveCapacity(selections.count)
        for sel in selections {
            let newLocation: Int
            if sel.endLocation <= oldEditStart {
                newLocation = sel.location
            } else if sel.location >= oldEditEnd {
                newLocation = sel.location + delta
            } else {
                // Edit touched or deleted this mention occurrence -> invalidate.
                continue
            }
            if isValidOccurrence(token: sel.token, at: newLocation, in: newChars) {
                reconciled.append(
                    SelectedMention(target: sel.target, token: sel.token, location: newLocation)
                )
            }
        }
        return reconciled
    }

    /// Translates occurrence-bound selections across leading/trailing whitespace trimming using
    /// the retained trim range (so trimming both ends of `"  @room "` preserves `@room` at offset 0).
    public static func translateSelectionsForTrim(
        _ selections: [SelectedMention],
        in rawText: String
    ) -> (trimmedText: String, selections: [SelectedMention]) {
        let rawChars = Array(rawText)
        let leadingTrim = rawChars.prefix(while: { $0.isWhitespace || $0.isNewline }).count
        guard leadingTrim < rawChars.count else {
            return ("", [])
        }
        let trailingTrim = rawChars.reversed().prefix(while: { $0.isWhitespace || $0.isNewline }).count
        let trimmedEnd = rawChars.count - trailingTrim
        guard leadingTrim < trimmedEnd else {
            return ("", [])
        }
        let trimmedChars = Array(rawChars[leadingTrim..<trimmedEnd])
        let trimmedText = String(trimmedChars)
        guard !selections.isEmpty else {
            return (trimmedText, [])
        }
        var translated: [SelectedMention] = []
        translated.reserveCapacity(selections.count)
        for sel in selections {
            let newLoc = sel.location - leadingTrim
            if newLoc >= 0,
               newLoc + sel.length <= trimmedChars.count,
               isValidOccurrence(token: sel.token, at: newLoc, in: trimmedChars)
            {
                translated.append(
                    SelectedMention(target: sel.target, token: sel.token, location: newLoc)
                )
            }
        }
        return (trimmedText, translated)
    }

    private static func isValidOccurrence(
        token: String,
        at location: Int,
        in chars: [Character]
    ) -> Bool {
        let tokenChars = Array(token)
        guard location >= 0, !tokenChars.isEmpty, location + tokenChars.count <= chars.count else {
            return false
        }
        if location > 0 {
            let prev = chars[location - 1]
            guard prev.isWhitespace || prev == "(" || prev == "[" else { return false }
        }
        let end = location + tokenChars.count
        if end < chars.count {
            let next = chars[end]
            guard !next.isLetter && !next.isNumber else { return false }
        }
        for i in 0..<tokenChars.count {
            if String(chars[location + i]).lowercased() != String(tokenChars[i]).lowercased() {
                return false
            }
        }
        return true
    }

    /// Extracts deduplicated mentioned actor UUIDs and `mentionRoom` flag from the final message
    /// text.
    ///
    /// 1. Explicitly picked `selections` claim ONLY their own bound character occurrence (never
    ///    other occurrences in the string), preserving the selected actor's identity for that span
    ///    and requiring an active, unedited `.room` selection for `mentionRoom`.
    /// 2. Known room `members` then match unclaimed spans longest-first for hand-typed `@Name`
    ///    mentions, so `@Anna Smith` never double-matches `@Anna` and picking `@Anna` once never
    ///    suppresses a separate hand-typed `@Anna Smith`.
    public static func extractMentions(
        in text: String,
        members: [FfiRoomMember],
        selections: [SelectedMention],
        allowRoomMention: Bool
    ) -> (userIds: [String], mentionRoom: Bool) {
        let chars = Array(text)
        var seen = Set<String>()
        var userIds: [String] = []
        var mentionRoom = false
        var claimedRanges: [Range<Int>] = []

        func isClaimed(_ range: Range<Int>) -> Bool {
            claimedRanges.contains { $0.overlaps(range) }
        }

        // 1. Apply occurrence-bound autocomplete selections (longest first in case of ties).
        let sortedSelections = selections.sorted {
            if $0.length != $1.length { return $0.length > $1.length }
            return $0.location < $1.location
        }
        for sel in sortedSelections {
            guard isValidOccurrence(token: sel.token, at: sel.location, in: chars) else {
                continue
            }
            let span = sel.location..<sel.endLocation
            guard !isClaimed(span) else { continue }
            switch sel.target {
            case .actor(let actorId):
                claimedRanges.append(span)
                if seen.insert(actorId).inserted {
                    userIds.append(actorId)
                }
            case .room:
                if allowRoomMention {
                    claimedRanges.append(span)
                    mentionRoom = true
                }
            }
        }

        // 2. Fallback for hand-typed `@DisplayName` tokens on unclaimed spans, longest-first.
        func claimMemberTokens(_ label: String) -> Bool {
            guard !label.isEmpty else { return false }
            let token = "@\(label)"
            let tokenChars = Array(token)
            let tokenLen = tokenChars.count
            guard tokenLen <= chars.count else { return false }
            var matched = false
            var idx = 0
            while idx + tokenLen <= chars.count {
                if isValidOccurrence(token: token, at: idx, in: chars) {
                    let span = idx..<(idx + tokenLen)
                    if !isClaimed(span) {
                        claimedRanges.append(span)
                        matched = true
                        idx += tokenLen
                        continue
                    }
                }
                idx += 1
            }
            return matched
        }

        let sortedMembers = members.compactMap { member -> (label: String, actorId: String)? in
            let label = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return label.isEmpty ? nil : (label, member.actorId)
        }
        .sorted {
            if $0.label.count != $1.label.count { return $0.label.count > $1.label.count }
            return $0.actorId < $1.actorId
        }
        for entry in sortedMembers {
            if claimMemberTokens(entry.label), seen.insert(entry.actorId).inserted {
                userIds.append(entry.actorId)
            }
        }

        return (userIds, mentionRoom)
    }
}

/// Inline autocomplete strip above the composer when typing `@name` or `@room`.
public struct MentionAutocompleteBarView: View {
    public let suggestions: [MentionCandidate]
    public let selectedIndex: Int
    public let store: MessengerStore
    public let onSelect: (MentionCandidate) -> Void

    public init(
        suggestions: [MentionCandidate],
        selectedIndex: Int = 0,
        store: MessengerStore,
        onSelect: @escaping (MentionCandidate) -> Void
    ) {
        self.suggestions = suggestions
        self.selectedIndex = selectedIndex
        self.store = store
        self.onSelect = onSelect
    }

    private var clampedSelectedIndex: Int {
        guard !suggestions.isEmpty else { return 0 }
        return min(max(selectedIndex, 0), suggestions.count - 1)
    }

    public var body: some View {
        if !suggestions.isEmpty {
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(suggestions.enumerated()), id: \.element.id) { idx, candidate in
                                let isSelected = idx == clampedSelectedIndex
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
                                                .font(.caption.weight(isSelected ? .semibold : .medium))
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.06),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isSelected ? Color.accentColor.opacity(0.55) : Color.clear,
                                                lineWidth: 1
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .id(candidate.id)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    }
                    .onChange(of: clampedSelectedIndex) { _, newIdx in
                        if suggestions.indices.contains(newIdx) {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(suggestions[newIdx].id, anchor: .center)
                            }
                        }
                    }
                }
                #if os(macOS)
                Text("↑↓ · Tab/↵")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, 12)
                #endif
            }
            .background(Color.primary.opacity(0.02))
            Divider()
        }
    }
}
