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
        /// Unanchored multi-`@room` group reconstructed on edit: preserves `mentionRoom = true`
        /// only while all `requiredCount` reconstructed occurrences remain intact.
        case preservedRoom(groupId: UUID, requiredCount: Int)
        /// Non-mention span (e.g. a plain `matrix.to` profile link not in `mentionedUserIds`)
        /// reconstructed on edit so hand-typed fallback cannot promote it into a mention.
        case literal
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

    /// Extracts deduplicated mentioned actor UUIDs, exact UTF-8 byte spans for HTML mention pills,
    /// and `mentionRoom` flag from the final message text.
    ///
    /// 1. Explicitly picked `selections` claim ONLY their own bound character occurrence (never
    ///    other occurrences in the string), preserving the selected actor's identity and exact
    ///    UTF-8 byte span (even when two room members share a display name) and requiring an
    ///    active, unedited `.room` selection for `mentionRoom`.
    /// 2. Known room `members` then match unclaimed spans longest-first for hand-typed `@Name`
    ///    mentions, so `@Anna Smith` never double-matches `@Anna` and picking `@Anna` once never
    ///    suppresses a separate hand-typed `@Anna Smith`. Unambiguous display names also emit
    ///    exact UTF-8 byte spans.
    public static func extractMentions(
        in text: String,
        members: [FfiRoomMember],
        selections: [SelectedMention],
        allowRoomMention: Bool
    ) -> (userIds: [String], mentionSpans: [FfiMentionSpan], mentionRoom: Bool) {
        let chars = Array(text)
        var utf8Offsets: [UInt32] = []
        utf8Offsets.reserveCapacity(chars.count + 1)
        var byteCursor: UInt32 = 0
        var strIdx = text.startIndex
        while strIdx < text.endIndex {
            utf8Offsets.append(byteCursor)
            let nextIdx = text.index(after: strIdx)
            byteCursor &+= UInt32(text.utf8.distance(from: strIdx, to: nextIdx))
            strIdx = nextIdx
        }
        utf8Offsets.append(byteCursor)

        var seen = Set<String>()
        var userIds: [String] = []
        var mentionSpans: [FfiMentionSpan] = []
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
        var preservedRoomGroups: [UUID: (count: Int, required: Int)] = [:]
        for sel in sortedSelections {
            guard isValidOccurrence(token: sel.token, at: sel.location, in: chars) else {
                continue
            }
            let span = sel.location..<sel.endLocation
            guard !isClaimed(span) else { continue }
            switch sel.target {
            case .actor(let actorId):
                claimedRanges.append(span)
                mentionSpans.append(
                    FfiMentionSpan(
                        startUtf8: utf8Offsets[span.lowerBound],
                        endUtf8: utf8Offsets[span.upperBound],
                        actorUuid: actorId
                    )
                )
                if seen.insert(actorId).inserted {
                    userIds.append(actorId)
                }
            case .room:
                if allowRoomMention {
                    claimedRanges.append(span)
                    mentionRoom = true
                }
            case .preservedRoom(let groupId, let requiredCount):
                if allowRoomMention {
                    claimedRanges.append(span)
                    let prev = preservedRoomGroups[groupId] ?? (count: 0, required: requiredCount)
                    preservedRoomGroups[groupId] = (count: prev.count + 1, required: requiredCount)
                }
            case .literal:
                claimedRanges.append(span)
            }
        }
        if allowRoomMention,
           preservedRoomGroups.values.contains(where: { $0.count >= $0.required })
        {
            mentionRoom = true
        }

        // 2. Fallback for hand-typed `@DisplayName` tokens on unclaimed spans, longest-first.
        func claimMemberTokens(_ label: String) -> [Range<Int>] {
            guard !label.isEmpty else { return [] }
            let token = "@\(label)"
            let tokenChars = Array(token)
            let tokenLen = tokenChars.count
            guard tokenLen <= chars.count else { return [] }
            var matchedSpans: [Range<Int>] = []
            var idx = 0
            while idx + tokenLen <= chars.count {
                if isValidOccurrence(token: token, at: idx, in: chars) {
                    let span = idx..<(idx + tokenLen)
                    if !isClaimed(span) {
                        claimedRanges.append(span)
                        matchedSpans.append(span)
                        idx += tokenLen
                        continue
                    }
                }
                idx += 1
            }
            return matchedSpans
        }

        let sortedMembers = members.compactMap { member -> (label: String, actorId: String)? in
            let label = member.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return label.isEmpty ? nil : (label, member.actorId)
        }
        .sorted {
            if $0.label.count != $1.label.count { return $0.label.count > $1.label.count }
            return $0.actorId < $1.actorId
        }
        var labelCounts: [String: Int] = [:]
        for entry in sortedMembers {
            labelCounts[entry.label.lowercased(), default: 0] += 1
        }
        for entry in sortedMembers {
            // Always claim matched spans longest-first even for ambiguous duplicate display names
            // so a shorter prefix (e.g. `@Anna`) can never steal the prefix of an ambiguous
            // longer name (e.g. two `@Anna Smith` members).
            let matchedSpans = claimMemberTokens(entry.label)
            guard !matchedSpans.isEmpty, labelCounts[entry.label.lowercased()] == 1 else { continue }
            if seen.insert(entry.actorId).inserted {
                userIds.append(entry.actorId)
            }
            for span in matchedSpans {
                mentionSpans.append(
                    FfiMentionSpan(
                        startUtf8: utf8Offsets[span.lowerBound],
                        endUtf8: utf8Offsets[span.upperBound],
                        actorUuid: entry.actorId
                    )
                )
            }
        }

        mentionSpans.sort { $0.startUtf8 < $1.startUtf8 }
        return (userIds, mentionSpans, mentionRoom)
    }

    /// Reconstructs occurrence-bound `SelectedMention`s from an existing message's `richBlocks`
    /// and `bodyPlain` when entering edit mode, walking ALL blocks and spans in document order
    /// so preceding code/spoiler/text spans advance the cursor past literal `@Name` text before
    /// binding each real mention pill to its exact character offset.
    public static func reconstructSelections(from item: FfiTimelineItem) -> [SelectedMention] {
        let chars = Array(item.bodyPlain)
        guard !chars.isEmpty else { return [] }

        let originalMentionedSet = Set(item.mentionedUserIds.map { $0.lowercased() })
        var selections: [SelectedMention] = []
        var claimedRanges: [Range<Int>] = []
        var excludedRanges: [Range<Int>] = []
        var searchCursor = 0

        func isInlineCodeWhitespace(_ ch: Character) -> Bool {
            ch == " " || ch == "\n" || ch == "\r" || ch == "\r\n"
        }

        func normalizeInlineCodeSpan(_ slice: ArraySlice<Character>) -> String {
            var normalized = String(slice.map { isInlineCodeWhitespace($0) ? " " : $0 })
            if normalized.count >= 2,
               normalized.first == " ",
               normalized.last == " ",
               normalized.contains(where: { $0 != " " })
            {
                normalized.removeFirst()
                normalized.removeLast()
            }
            return normalized
        }

        @discardableResult
        func advanceCursor(past literal: String, excludeFromRoomMention: Bool = false) -> Range<Int>? {
            let needle = Array(literal)
            guard !needle.isEmpty, searchCursor + needle.count <= chars.count else { return nil }
            var idx = searchCursor
            while idx + needle.count <= chars.count {
                var matched = true
                for i in 0..<needle.count where chars[idx + i] != needle[i] {
                    matched = false
                    break
                }
                if matched {
                    let range = idx..<(idx + needle.count)
                    if excludeFromRoomMention {
                        excludedRanges.append(range)
                    }
                    searchCursor = range.upperBound
                    return range
                }
                idx += 1
            }
            return nil
        }

        func advanceCursorPastInlineCode(_ codeText: String) {
            // Find BOTH the earliest balanced backtick-delimited span AND the earliest
            // whitespace-flexible literal match from `searchCursor`, then pick whichever starts
            // EARLIER in `bodyPlain` so an earlier HTML `<code>foo</code>` cannot jump over a
            // middle mention to a later backtick `` `foo` ``.
            var backtickMatch: Range<Int>?
            var idx = searchCursor
            while idx < chars.count {
                if chars[idx] == "`" {
                    var tickCount = 0
                    while idx + tickCount < chars.count && chars[idx + tickCount] == "`" {
                        tickCount += 1
                    }
                    let contentStart = idx + tickCount
                    var scan = contentStart
                    while scan < chars.count {
                        if chars[scan] == "`" {
                            var closeCount = 0
                            while scan + closeCount < chars.count && chars[scan + closeCount] == "`" {
                                closeCount += 1
                            }
                            if closeCount == tickCount {
                                let contentEnd = scan
                                let spanEnd = scan + closeCount
                                if normalizeInlineCodeSpan(chars[contentStart..<contentEnd]) == codeText {
                                    backtickMatch = idx..<spanEnd
                                }
                                break
                            }
                            scan += closeCount
                        } else {
                            scan += 1
                        }
                    }
                    if backtickMatch != nil { break }
                    idx = contentStart
                } else {
                    idx += 1
                }
            }

            var wsMatch: Range<Int>?
            let needle = Array(codeText)
            if !needle.isEmpty, searchCursor + needle.count <= chars.count {
                var start = searchCursor
                while start + needle.count <= chars.count {
                    var matched = true
                    for i in 0..<needle.count {
                        let expected = needle[i]
                        let actual = chars[start + i]
                        if expected == " " {
                            if !isInlineCodeWhitespace(actual) {
                                matched = false
                                break
                            }
                        } else if actual != expected {
                            matched = false
                            break
                        }
                    }
                    if matched {
                        wsMatch = start..<(start + needle.count)
                        break
                    }
                    start += 1
                }
            }

            let chosen: Range<Int>?
            switch (backtickMatch, wsMatch) {
            case let (bt?, ws?):
                chosen = bt.lowerBound <= ws.lowerBound ? bt : ws
            case let (bt?, nil):
                chosen = bt
            case let (nil, ws?):
                chosen = ws
            case (nil, nil):
                chosen = nil
            }
            if let chosen {
                excludedRanges.append(chosen)
                searchCursor = chosen.upperBound
            }
        }

        func walk(spans: [FfiInlineSpan]) {
            for span in spans {
                switch span {
                case .text(let s), .bold(let s), .italic(let s), .underline(let s),
                     .strikethrough(let s):
                    advanceCursor(past: s)
                case .code(let s):
                    advanceCursorPastInlineCode(s)
                case .spoiler(let s):
                    advanceCursor(past: s, excludeFromRoomMention: true)
                case .link(let label, let urlString):
                    if let url = URL(string: urlString),
                       case .user(let actorId) = MessengerStore.parseMatrixLink(url),
                       originalMentionedSet.contains(actorId.lowercased())
                    {
                        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { continue }
                        let token = trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
                        let tokenLen = token.count
                        guard tokenLen > 0, tokenLen <= chars.count else { continue }
                        var idx = searchCursor
                        while idx + tokenLen <= chars.count {
                            let candidateSpan = idx..<(idx + tokenLen)
                            if !claimedRanges.contains(where: { $0.overlaps(candidateSpan) }),
                               isValidOccurrence(token: token, at: idx, in: chars)
                            {
                                claimedRanges.append(candidateSpan)
                                selections.append(
                                    SelectedMention(
                                        target: .actor(actorId),
                                        token: token,
                                        location: idx
                                    )
                                )
                                searchCursor = idx + tokenLen
                                break
                            }
                            idx += 1
                        }
                    } else {
                        // Advance past non-mention links (including plain `matrix.to` profile
                        // links not in `item.mentionedUserIds`) and emit a `.literal` selection so
                        // `extractMentions`'s hand-typed fallback cannot promote them into mentions
                        // during an unrelated edit.
                        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                        let matchedRange: Range<Int>?
                        if !trimmed.isEmpty,
                           let url = URL(string: urlString),
                           case .user = MessengerStore.parseMatrixLink(url)
                        {
                            let atToken = trimmed.hasPrefix("@") ? trimmed : "@\(trimmed)"
                            matchedRange = advanceCursor(past: atToken, excludeFromRoomMention: true)
                                ?? advanceCursor(past: label, excludeFromRoomMention: true)
                        } else {
                            matchedRange = advanceCursor(past: label, excludeFromRoomMention: true)
                        }
                        if let range = matchedRange, !claimedRanges.contains(where: { $0.overlaps(range) }) {
                            let literalToken = String(chars[range])
                            if isValidOccurrence(token: literalToken, at: range.lowerBound, in: chars) {
                                claimedRanges.append(range)
                                selections.append(
                                    SelectedMention(
                                        target: .literal,
                                        token: literalToken,
                                        location: range.lowerBound
                                    )
                                )
                            }
                        }
                    }
                }
            }
        }

        for block in item.richBlocks {
            switch block {
            case .paragraph(let spans), .quote(let spans):
                walk(spans: spans)
            case .bulletList(let items), .orderedList(_, let items):
                for itemSpans in items {
                    walk(spans: itemSpans)
                }
            case .codeBlock(_, let code):
                advanceCursor(past: code, excludeFromRoomMention: true)
            }
        }

        if item.mentionsRoom {
            let roomToken = "@room"
            let tokenLen = roomToken.count
            var eligibleRoomLocations: [Int] = []
            var idx = 0
            while idx + tokenLen <= chars.count {
                let candidateSpan = idx..<(idx + tokenLen)
                if !claimedRanges.contains(where: { $0.overlaps(candidateSpan) }),
                   !excludedRanges.contains(where: { $0.overlaps(candidateSpan) }),
                   isValidOccurrence(token: roomToken, at: idx, in: chars)
                {
                    eligibleRoomLocations.append(idx)
                    idx += tokenLen
                    continue
                }
                idx += 1
            }
            // Matrix's `m.mentions.room` is a single boolean with no per-occurrence wire anchor.
            // - Single prose `@room`: bind directly as `.room`.
            // - Multiple prose `@room`s: bind as a `.preservedRoom` group requiring ALL
            //   occurrences to remain intact — so unrelated edits preserve `mentionRoom = true`,
            //   while deleting ANY occurrence drops `mentionRoom` to `false`.
            if eligibleRoomLocations.count == 1 {
                let loc = eligibleRoomLocations[0]
                claimedRanges.append(loc..<(loc + tokenLen))
                selections.append(
                    SelectedMention(target: .room, token: roomToken, location: loc)
                )
            } else if eligibleRoomLocations.count > 1 {
                let groupId = UUID()
                let requiredCount = eligibleRoomLocations.count
                for loc in eligibleRoomLocations {
                    claimedRanges.append(loc..<(loc + tokenLen))
                    selections.append(
                        SelectedMention(
                            target: .preservedRoom(groupId: groupId, requiredCount: requiredCount),
                            token: roomToken,
                            location: loc
                        )
                    )
                }
            }
        }

        return selections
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
