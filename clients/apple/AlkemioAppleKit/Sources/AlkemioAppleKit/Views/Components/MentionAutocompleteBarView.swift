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
        /// Multi-occurrence `matrix.to` user links (or a lone Markdown `[label](matrix.to…)` link)
        /// for a mentioned actor reconstructed on edit: keeps `actorId` in `userIds` ONLY while all
        /// `requiredCount` occurrences remain intact and live in prose (`checkMarkdownProseRanges`),
        /// emitting `mentionSpans` only for non-Markdown occurrences; if any occurrence is deleted
        /// or moved into code/spoilers, surviving non-Markdown occurrences fall back to
        /// `preservedLinks` so their hyperlink survives without re-triggering the deleted mention.
        case preservedActor(
            actorId: String,
            url: String,
            groupId: UUID,
            requiredCount: Int,
            isMarkdownSyntax: Bool = false
        )
        case room
        /// Unanchored multi-`@room` group reconstructed on edit: preserves `mentionRoom = true`
        /// only while all `requiredCount` reconstructed occurrences remain intact and in prose.
        case preservedRoom(groupId: UUID, requiredCount: Int)
        /// Non-mention link reconstructed on edit so its `<a href="...">label</a>` survives
        /// unrelated edits via `preservedLinks` without being promoted into a mention.
        case preservedLink(url: String)
        /// Non-mention literal span (e.g. an unsafe-scheme link) reconstructed on edit so
        /// hand-typed fallback cannot promote it into a mention.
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
            guard prev.isWhitespace || prev == "(" || prev == "[" || prev == "*" || prev == "~" || prev == ">" else {
                return nil
            }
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

    /// Returns the active trailing `@query` for autocomplete, suppressing re-triggering when the
    /// trailing `@...` token is already an accepted `SelectedMention` ending at `text.count`
    /// (e.g. `**@Alex` right after accepting autocomplete inside bold delimiters).
    public static func activeMentionQuery(
        in text: String,
        selections: [SelectedMention]
    ) -> MentionQuery? {
        guard let query = trailingMentionQuery(in: text) else { return nil }
        let queryStartOffset = text.distance(from: text.startIndex, to: query.range.lowerBound)
        if selections.contains(where: { $0.location == queryStartOffset && $0.endLocation == text.count }) {
            return nil
        }
        return query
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

    /// Returns the replacement string for inserting `candidate` at `query.range` in `text`.
    /// Omits the trailing space when `@` immediately follows a Markdown/HTML style opener
    /// (`*`, `~`, `>`) so the user can immediately type the closing delimiter (`**@Alex**`,
    /// `*@Alex*`, `~~@Alex~~`, `<u>@Alex</u>`) without an invalid trailing space before closing.
    public static func replacementText(
        for candidate: MentionCandidate,
        in text: String,
        query: MentionQuery
    ) -> String {
        if query.range.lowerBound > text.startIndex {
            let prev = text[text.index(before: query.range.lowerBound)]
            if prev == "*" || prev == "~" || prev == ">" {
                return "@\(candidate.insertLabel)"
            }
        }
        return "@\(candidate.insertLabel) "
    }

    /// Replaces the trailing `@query` token with `@DisplayName ` (or `@DisplayName` inside style
    /// delimiters like `**@Al`, `*@Al`, `~~@Al`, `<u>@Al`).
    public static func applyingMention(
        _ candidate: MentionCandidate,
        to text: String,
        query: MentionQuery
    ) -> String {
        var updated = text
        updated.replaceSubrange(
            query.range,
            with: replacementText(for: candidate, in: text, query: query)
        )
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

        let openStyleMask = Self.computeOpenStyleMask(in: newChars)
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
            if isValidSelectionOccurrence(sel, at: newLocation, in: newChars, openStyleMask: openStyleMask) {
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
        let openStyleMask = Self.computeOpenStyleMask(in: trimmedChars)
        var translated: [SelectedMention] = []
        translated.reserveCapacity(selections.count)
        for sel in selections {
            let newLoc = sel.location - leadingTrim
            if newLoc >= 0,
               newLoc + sel.length <= trimmedChars.count,
               isValidSelectionOccurrence(sel, at: newLoc, in: trimmedChars, openStyleMask: openStyleMask)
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
            guard prev.isWhitespace || prev == "(" || prev == "[" || prev == "*" || prev == "~" || prev == ">" else {
                return false
            }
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

    /// Single O(N) pass recording which inline Markdown style delimiters are currently open
    /// (odd parity) before each character index: bit 0 = `**`, bit 1 = `~~`, bit 2 = single `*`
    /// on the current line (reset at newlines).
    private static func computeOpenStyleMask(in chars: [Character]) -> [UInt8] {
        var masks = Array(repeating: UInt8(0), count: chars.count)
        var boldOpen = false
        var strikeOpen = false
        var italicOpen = false
        var i = 0
        while i < chars.count {
            let mask: UInt8 = (boldOpen ? 1 : 0) | (strikeOpen ? 2 : 0) | (italicOpen ? 4 : 0)
            masks[i] = mask
            let c = chars[i]
            if c == "\n" || c == "\r" || c == "\r\n" {
                italicOpen = false
                i += 1
            } else if c == "*", i + 1 < chars.count, chars[i + 1] == "*" {
                masks[i + 1] = mask
                boldOpen.toggle()
                i += 2
            } else if c == "~", i + 1 < chars.count, chars[i + 1] == "~" {
                masks[i + 1] = mask
                strikeOpen.toggle()
                i += 2
            } else if c == "*" {
                italicOpen.toggle()
                i += 1
            } else {
                i += 1
            }
        }
        return masks
    }

    private static func isValidSelectionOccurrence(
        _ sel: SelectedMention,
        at location: Int,
        in chars: [Character],
        openStyleMask: [UInt8]
    ) -> Bool {
        let isMarkdownLiteral: Bool = {
            if case .preservedActor(_, _, _, _, isMarkdownSyntax: true) = sel.target {
                return true
            }
            if case .literal = sel.target,
               sel.token.hasPrefix("["),
               sel.token.hasSuffix(")")
            {
                return true
            }
            return false
        }()
        if isMarkdownLiteral {
            let tokenChars = Array(sel.token)
            guard location >= 0, !tokenChars.isEmpty, location + tokenChars.count <= chars.count else {
                return false
            }
            for i in 0..<tokenChars.count where chars[location + i] != tokenChars[i] {
                return false
            }
            return true
        }
        if sel.token.hasPrefix("@") {
            return isValidOccurrence(token: sel.token, at: location, in: chars)
        }
        guard isValidWordBoundedOccurrence(
            token: sel.token,
            at: location,
            in: chars,
            caseInsensitive: false
        ) else {
            return false
        }
        // For single-token URL-shaped `.preservedLink` tokens (`http://`, `https://`, `mailto:`
        // with no whitespace), mirror Rust's `trim_trailing_url_punctuation` identically:
        // scan `rawEnd` until whitespace, `<`, `>`, `"`, `'`, OR a matching closing Markdown
        // style delimiter (`**`, `~~`, `*`) when open at `location`, trim trailing `. , ! ? ; :`
        // and unbalanced `)` / `]` to get `trimmedEnd`, and require `end >= trimmedEnd && end <= rawEnd`.
        if case .preservedLink = sel.target,
           isSafeLinkURL(sel.token),
           !sel.token.contains(where: \.isWhitespace)
        {
            let end = location + sel.token.count
            let styleBits = location < openStyleMask.count ? openStyleMask[location] : 0
            let urlDelimiters: Set<Character> = ["<", ">", "\"", "'"]
            var rawEnd = location
            while rawEnd < chars.count {
                let c = chars[rawEnd]
                if c.isWhitespace || urlDelimiters.contains(c) {
                    break
                }
                if rawEnd >= end {
                    if (styleBits & 1) != 0,
                       c == "*", rawEnd + 1 < chars.count, chars[rawEnd + 1] == "*"
                    {
                        break
                    }
                    if (styleBits & 2) != 0,
                       c == "~", rawEnd + 1 < chars.count, chars[rawEnd + 1] == "~"
                    {
                        break
                    }
                    if (styleBits & 4) != 0, c == "*" {
                        break
                    }
                }
                rawEnd += 1
            }
            var openParen = 0
            var closeParen = 0
            var openBracket = 0
            var closeBracket = 0
            for c in chars[location..<rawEnd] {
                switch c {
                case "(": openParen += 1
                case ")": closeParen += 1
                case "[": openBracket += 1
                case "]": closeBracket += 1
                default: break
                }
            }
            var trimmedEnd = rawEnd
            let simplePunct: Set<Character> = [".", ",", "!", "?", ";", ":"]
            while trimmedEnd > location {
                let last = chars[trimmedEnd - 1]
                if simplePunct.contains(last) {
                    trimmedEnd -= 1
                } else if last == ")" {
                    if closeParen > openParen {
                        closeParen -= 1
                        trimmedEnd -= 1
                    } else {
                        break
                    }
                } else if last == "]" {
                    if closeBracket > openBracket {
                        closeBracket -= 1
                        trimmedEnd -= 1
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            guard end >= trimmedEnd && end <= rawEnd else {
                return false
            }
        }
        return true
    }

    /// O(1) check whether `chars[start...]` begins with `http://`, `https://`, or `mailto:`
    /// (ASCII case-insensitive).
    private static func startsWithSafeLinkScheme(at start: Int, in chars: [Character]) -> Bool {
        func matches(_ prefix: [Character]) -> Bool {
            guard start + prefix.count <= chars.count else { return false }
            for i in 0..<prefix.count {
                let c = chars[start + i]
                guard let ascii = c.asciiValue else { return false }
                let lower = (ascii >= 65 && ascii <= 90) ? Character(UnicodeScalar(ascii + 32)) : c
                if lower != prefix[i] { return false }
            }
            return true
        }
        return matches(["h", "t", "t", "p", "s", ":", "/", "/"])
            || matches(["h", "t", "t", "p", ":", "/", "/"])
            || matches(["m", "a", "i", "l", "t", "o", ":"])
    }

    /// Strict O(N) scan for Markdown `[label](url)` syntax ranges (non-empty `label` with no
    /// newline or nested `[`, followed by `](` + safe `http://`/`https://`/`mailto:` destination
    /// supporting bracketed IPv6 literals and balanced parentheses, no whitespace/control chars + `)`).
    private static func markdownLinkRanges(in chars: [Character]) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        let n = chars.count
        var i = 0
        while i < n {
            guard chars[i] == "[" else {
                i += 1
                continue
            }
            var j = i + 1
            var labelClosedAt: Int?
            while j < n {
                let c = chars[j]
                if c == "[" || c == "\n" || c == "\r" || c == "\r\n" {
                    break
                }
                if c == "]" {
                    if j > i + 1 {
                        labelClosedAt = j
                    }
                    break
                }
                j += 1
            }
            guard let closeBracket = labelClosedAt else {
                // Jump `i` directly past the failed prefix (or onto the nested `[`) for strict O(N).
                i = (j < n && chars[j] == "[") ? j : (j + 1)
                continue
            }
            guard closeBracket + 1 < n, chars[closeBracket + 1] == "(" else {
                i = closeBracket + 1
                continue
            }
            let urlStart = closeBracket + 2
            guard startsWithSafeLinkScheme(at: urlStart, in: chars) else {
                // Non-URL `(bad[@Bob](https://b.com)` must not skip over `[@Bob]`.
                i = urlStart
                continue
            }
            var k = urlStart
            var parenDepth = 0
            var firstCloseParen: Int?
            var urlClosedAt: Int?
            while k < n {
                let c = chars[k]
                if c == "(" {
                    parenDepth += 1
                    k += 1
                    continue
                }
                if c == ")" {
                    if firstCloseParen == nil && k > urlStart {
                        firstCloseParen = k
                    }
                    if parenDepth > 0 {
                        parenDepth -= 1
                        k += 1
                        continue
                    } else {
                        if k > urlStart {
                            urlClosedAt = k
                        }
                        break
                    }
                }
                if c.isWhitespace {
                    break
                }
                if c.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                    break
                }
                k += 1
            }
            if let closeParen = urlClosedAt {
                ranges.append(i..<(closeParen + 1))
                i = closeParen + 1
            } else {
                if let fallbackClose = firstCloseParen {
                    ranges.append(i..<(fallbackClose + 1))
                }
                // Never move `i` backward so total scan stays strictly O(N).
                i = k + 1
            }
        }
        return ranges
    }

    private static func isValidWordBoundedOccurrence(
        token: String,
        at location: Int,
        in chars: [Character],
        caseInsensitive: Bool
    ) -> Bool {
        let tokenChars = Array(token)
        guard location >= 0, !tokenChars.isEmpty, location + tokenChars.count <= chars.count else {
            return false
        }
        if location > 0 {
            let prev = chars[location - 1]
            guard !prev.isLetter && !prev.isNumber else { return false }
        }
        let end = location + tokenChars.count
        if end < chars.count {
            let next = chars[end]
            guard !next.isLetter && !next.isNumber else { return false }
        }
        for i in 0..<tokenChars.count {
            if caseInsensitive {
                if String(chars[location + i]).lowercased() != String(tokenChars[i]).lowercased() {
                    return false
                }
            } else if chars[location + i] != tokenChars[i] {
                return false
            }
        }
        return true
    }

    private static func isSafeLinkURL(_ urlString: String) -> Bool {
        let lower = urlString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:")
    }

    /// Extracts deduplicated mentioned actor UUIDs, exact UTF-8 byte spans for HTML mention pills,
    /// preserved non-mention links for edit fidelity, and `mentionRoom` flag from the final message
    /// text. All candidate spans are validated against Rust's CommonMark §6.1 / ADR-0010 Markdown
    /// parser via `checkMarkdownProseRanges` so tokens inside fenced code blocks, inline backticks,
    /// `||spoilers||`, Markdown `[label](url)` links, or bare URLs are never promoted.
    public static func extractMentions(
        in text: String,
        members: [FfiRoomMember],
        selections: [SelectedMention],
        allowRoomMention: Bool
    ) -> (
        userIds: [String],
        mentionSpans: [FfiMentionSpan],
        preservedLinks: [FfiLinkSpan],
        mentionRoom: Bool
    ) {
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
        var preservedLinks: [FfiLinkSpan] = []
        var mentionRoom = false
        var claimed = Array(repeating: false, count: chars.count)

        func isClaimed(_ range: Range<Int>) -> Bool {
            for pos in range where claimed[pos] {
                return true
            }
            return false
        }
        func claim(_ range: Range<Int>) {
            for pos in range {
                claimed[pos] = true
            }
        }

        // 1. Collect valid occurrence-bound selections and validate eligibility via Rust:
        //    - Normal prose selections -> `checkMarkdownProseRanges`
        //    - Exact Markdown `[label](url)` syntax selections -> `checkMarkdownLinkRanges`
        let openStyleMask = Self.computeOpenStyleMask(in: chars)
        let sortedSelections = selections.sorted {
            if $0.length != $1.length { return $0.length > $1.length }
            return $0.location < $1.location
        }
        let validSelections = sortedSelections.filter {
            isValidSelectionOccurrence($0, at: $0.location, in: chars, openStyleMask: openStyleMask)
        }
        var selectionEligibilityFlags = Array(repeating: false, count: validSelections.count)
        var proseIndices: [Int] = []
        var proseRanges: [FfiByteRange] = []
        var markdownLinkIndices: [Int] = []
        var markdownLinkRanges: [FfiByteRange] = []
        for (idx, sel) in validSelections.enumerated() {
            let byteRange = FfiByteRange(
                startUtf8: utf8Offsets[sel.location],
                endUtf8: utf8Offsets[sel.endLocation]
            )
            if case .preservedActor(_, _, _, _, isMarkdownSyntax: true) = sel.target {
                markdownLinkIndices.append(idx)
                markdownLinkRanges.append(byteRange)
            } else {
                proseIndices.append(idx)
                proseRanges.append(byteRange)
            }
        }
        if !proseRanges.isEmpty {
            let flags = checkMarkdownProseRanges(plain: text, ranges: proseRanges)
            for (i, selIdx) in proseIndices.enumerated() where i < flags.count {
                selectionEligibilityFlags[selIdx] = flags[i]
            }
        }
        if !markdownLinkRanges.isEmpty {
            let flags = checkMarkdownLinkRanges(plain: text, ranges: markdownLinkRanges)
            for (i, selIdx) in markdownLinkIndices.enumerated() where i < flags.count {
                selectionEligibilityFlags[selIdx] = flags[i]
            }
        }

        var preservedRoomGroups: [UUID: (count: Int, required: Int)] = [:]
        var preservedActorGroups: [UUID: (actorId: String, required: Int, items: [(span: Range<Int>, url: String, isMarkdownSyntax: Bool)])] = [:]
        var preservedActorGroupOrder: [UUID] = []
        for (idx, sel) in validSelections.enumerated() {
            let span = sel.location..<sel.endLocation
            guard idx < selectionEligibilityFlags.count, selectionEligibilityFlags[idx] else {
                // Even when a Markdown-syntax link or `.literal` binding becomes ineligible
                // (e.g. wrapped in `**[@Alex](...)**`), still claim its span so step 2
                // hand-typed fallback cannot re-promote `@Alex` into a mention!
                switch sel.target {
                case .preservedActor(_, _, _, _, isMarkdownSyntax: true), .literal:
                    if !isClaimed(span) {
                        claim(span)
                    }
                default:
                    break
                }
                continue
            }
            guard !isClaimed(span) else { continue }
            switch sel.target {
            case .actor(let actorId):
                claim(span)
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
            case .preservedActor(let actorId, let url, let groupId, let requiredCount, let isMarkdownSyntax):
                claim(span)
                if preservedActorGroups[groupId] == nil {
                    preservedActorGroupOrder.append(groupId)
                    preservedActorGroups[groupId] = (
                        actorId: actorId,
                        required: requiredCount,
                        items: [(span, url, isMarkdownSyntax)]
                    )
                } else {
                    preservedActorGroups[groupId]?.items.append((span, url, isMarkdownSyntax))
                }
            case .room:
                if allowRoomMention {
                    claim(span)
                    mentionRoom = true
                }
            case .preservedRoom(let groupId, let requiredCount):
                if allowRoomMention {
                    claim(span)
                    let prev = preservedRoomGroups[groupId] ?? (count: 0, required: requiredCount)
                    preservedRoomGroups[groupId] = (count: prev.count + 1, required: requiredCount)
                }
            case .preservedLink(let url):
                claim(span)
                preservedLinks.append(
                    FfiLinkSpan(
                        startUtf8: utf8Offsets[span.lowerBound],
                        endUtf8: utf8Offsets[span.upperBound],
                        url: url
                    )
                )
            case .literal:
                claim(span)
            }
        }
        for groupId in preservedActorGroupOrder {
            guard let group = preservedActorGroups[groupId] else { continue }
            if group.items.count >= group.required {
                if seen.insert(group.actorId).inserted {
                    userIds.append(group.actorId)
                }
                for item in group.items where !item.isMarkdownSyntax {
                    mentionSpans.append(
                        FfiMentionSpan(
                            startUtf8: utf8Offsets[item.span.lowerBound],
                            endUtf8: utf8Offsets[item.span.upperBound],
                            actorUuid: group.actorId
                        )
                    )
                }
            } else {
                for item in group.items where !item.isMarkdownSyntax && isSafeLinkURL(item.url) {
                    preservedLinks.append(
                        FfiLinkSpan(
                            startUtf8: utf8Offsets[item.span.lowerBound],
                            endUtf8: utf8Offsets[item.span.upperBound],
                            url: item.url
                        )
                    )
                }
            }
        }
        if allowRoomMention,
           preservedRoomGroups.values.contains(where: { $0.count >= $0.required })
        {
            mentionRoom = true
        }

        // 2. Fallback for hand-typed `@DisplayName` tokens on unclaimed prose spans, longest-first.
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

        // Gather all candidate hand-typed spans once and batch-check prose eligibility via Rust.
        // Skip any candidate overlapping literal Markdown `[label](url)` syntax (even when wrapped
        // in bold like `**[@Alex](https://other.com)**`) so hand-typed fallback never fires inside it.
        let mdSyntaxRanges = Self.markdownLinkRanges(in: chars)
        var candidateSpansByLabel: [String: [Range<Int>]] = [:]
        var uniqueCandidateSpans: [Range<Int>] = []
        var uniqueCandidateSet = Set<Range<Int>>()
        for entry in sortedMembers {
            let key = entry.label.lowercased()
            guard candidateSpansByLabel[key] == nil else { continue }
            let token = "@\(entry.label)"
            let tokenLen = token.count
            guard tokenLen <= chars.count else {
                candidateSpansByLabel[key] = []
                continue
            }
            var spans: [Range<Int>] = []
            var idx = 0
            var mdCursor = 0
            while idx + tokenLen <= chars.count {
                while mdCursor < mdSyntaxRanges.count && mdSyntaxRanges[mdCursor].upperBound <= idx {
                    mdCursor += 1
                }
                if isValidOccurrence(token: token, at: idx, in: chars) {
                    let span = idx..<(idx + tokenLen)
                    let overlapsMd = mdCursor < mdSyntaxRanges.count && mdSyntaxRanges[mdCursor].lowerBound < span.upperBound
                    if !overlapsMd, !isClaimed(span) {
                        spans.append(span)
                        if uniqueCandidateSet.insert(span).inserted {
                            uniqueCandidateSpans.append(span)
                        }
                        idx += tokenLen
                        continue
                    }
                }
                idx += 1
            }
            candidateSpansByLabel[key] = spans
        }

        var proseCandidateSpans = Set<Range<Int>>()
        if !uniqueCandidateSpans.isEmpty {
            let byteRanges = uniqueCandidateSpans.map { span in
                FfiByteRange(
                    startUtf8: utf8Offsets[span.lowerBound],
                    endUtf8: utf8Offsets[span.upperBound]
                )
            }
            let flags = checkMarkdownProseRanges(plain: text, ranges: byteRanges)
            for (i, span) in uniqueCandidateSpans.enumerated() where i < flags.count && flags[i] {
                proseCandidateSpans.insert(span)
            }
        }

        for entry in sortedMembers {
            let key = entry.label.lowercased()
            guard let candidates = candidateSpansByLabel[key], !candidates.isEmpty else { continue }
            var matchedSpans: [Range<Int>] = []
            for span in candidates where proseCandidateSpans.contains(span) && !isClaimed(span) {
                claim(span)
                matchedSpans.append(span)
            }
            // Always claim matched prose spans longest-first even for ambiguous duplicate display
            // names so a shorter prefix (e.g. `@Anna`) can never steal the prefix of an ambiguous
            // longer name (e.g. two `@Anna Smith` members).
            guard !matchedSpans.isEmpty, labelCounts[key] == 1 else { continue }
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
        preservedLinks.sort { $0.startUtf8 < $1.startUtf8 }
        return (userIds, mentionSpans, preservedLinks, mentionRoom)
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
        var claimed = Array(repeating: false, count: chars.count)
        var excludedRanges: [Range<Int>] = []
        var searchCursor = 0
        var mentionedActorLinksByKey: [String: [(actorId: String, url: String, token: String, location: Int, isMarkdownSyntax: Bool)]] = [:]
        var mentionedActorKeyOrder: [String] = []

        func isClaimed(_ range: Range<Int>) -> Bool {
            for pos in range where claimed[pos] {
                return true
            }
            return false
        }
        func claim(_ range: Range<Int>) {
            for pos in range {
                claimed[pos] = true
            }
        }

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

        func findLinkOccurrence(
            token: String,
            from startIdx: Int,
            caseInsensitive: Bool
        ) -> Range<Int>? {
            let tokenLen = token.count
            guard tokenLen > 0, startIdx + tokenLen <= chars.count else { return nil }
            var idx = startIdx
            while idx + tokenLen <= chars.count {
                let candidate = idx..<(idx + tokenLen)
                if !isClaimed(candidate) {
                    let valid = token.hasPrefix("@")
                        ? isValidOccurrence(token: token, at: idx, in: chars)
                        : isValidWordBoundedOccurrence(
                            token: token,
                            at: idx,
                            in: chars,
                            caseInsensitive: caseInsensitive
                        )
                    if valid {
                        return candidate
                    }
                }
                idx += 1
            }
            return nil
        }

        func markdownLinkRange(wrapping labelRange: Range<Int>, url: String) -> Range<Int>? {
            guard labelRange.lowerBound > 0,
                  chars[labelRange.lowerBound - 1] == "[",
                  labelRange.upperBound + 1 < chars.count,
                  chars[labelRange.upperBound] == "]",
                  chars[labelRange.upperBound + 1] == "("
            else {
                return nil
            }
            let urlStart = labelRange.upperBound + 2
            var scan = urlStart
            while scan < chars.count {
                if chars[scan] == ")" {
                    let candidateUrl = String(chars[urlStart..<scan])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if candidateUrl == url.trimmingCharacters(in: .whitespacesAndNewlines) {
                        return (labelRange.lowerBound - 1)..<(scan + 1)
                    }
                    return nil
                }
                scan += 1
            }
            return nil
        }

        func linkSpanInfo(
            _ span: FfiInlineSpan
        ) -> (label: String, url: String, style: (Bool, Bool, Bool, Bool))? {
            switch span {
            case .link(let label, let urlString):
                return (label, urlString, (false, false, false, false))
            case .styledLink(let label, let urlString, let b, let i, let u, let s):
                return (label, urlString, (b, i, u, s))
            default:
                return nil
            }
        }

        func walk(spans: [FfiInlineSpan]) {
            var spanIdx = 0
            // Cache the maximal consecutive same-URL alternating-style run `[cachedRunStart..<cachedRunEnd)`
            // ONCE per run so subsequent spans in the same run slice directly into `cachedRunChars`
            // with zero Θ(K²) suffix re-copying!
            var cachedRunStart = 0
            var cachedRunEnd = 0
            var cachedRunChars: [Character] = []
            var cachedRunSpanStarts: [Int] = [] // length = (cachedRunEnd - cachedRunStart) + 1

            while spanIdx < spans.count {
                let currentSpanIdx = spanIdx
                let span = spans[spanIdx]
                spanIdx += 1
                switch span {
                case .text(let s), .bold(let s), .italic(let s), .underline(let s),
                     .strikethrough(let s):
                    advanceCursor(past: s)
                case .code(let s):
                    advanceCursorPastInlineCode(s)
                case .spoiler(let s):
                    advanceCursor(past: s, excludeFromRoomMention: true)
                case .link, .styledLink:
                    guard let firstInfo = linkSpanInfo(span) else { continue }
                    let urlString = firstInfo.url
                    // Coalesce immediately consecutive `.link`/`.styledLink` spans ONLY when:
                    // 1. The first span is NOT already an exact Markdown `[label](url)` link at
                    //    `searchCursor` (so adjacent `[@Alex](…)[@Alex](…)` stay separate), AND
                    // 2. Adjacent spans share the exact same `urlString` AND have DIFFERENT style
                    //    tuples `(bold, italic, underline, strikethrough)` (since Rust's
                    //    `ActiveLink::push_text` already merges identical-style runs within a
                    //    single `<a>`, two adjacent identical-style spans must be separate links).
                    var label = firstInfo.label
                    let firstTrimmed = firstInfo.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isMatrixUserForCoalesce = URL(string: urlString)
                        .flatMap { MessengerStore.parseMatrixLink($0) }
                        .map { if case .user = $0 { return true }; return false } ?? false
                    let firstStandaloneRange: Range<Int>? = firstTrimmed.isEmpty
                        ? nil
                        : findLinkOccurrence(
                            token: firstTrimmed,
                            from: searchCursor,
                            caseInsensitive: isMatrixUserForCoalesce
                        )
                    let firstIsMarkdownLink = firstStandaloneRange.flatMap {
                        markdownLinkRange(wrapping: $0, url: urlString)
                    } != nil
                    if !firstIsMarkdownLink {
                        if currentSpanIdx >= cachedRunEnd {
                            // Entering a new maximal same-URL alternating-style run: build ONCE.
                            cachedRunStart = currentSpanIdx
                            cachedRunChars = Array(firstInfo.label)
                            cachedRunSpanStarts = [0, cachedRunChars.count]
                            var runEnd = spanIdx
                            var lastStyle = firstInfo.style
                            while runEnd < spans.count,
                                  let nextInfo = linkSpanInfo(spans[runEnd]),
                                  nextInfo.url == urlString,
                                  nextInfo.style != lastStyle
                            {
                                cachedRunChars.append(contentsOf: nextInfo.label)
                                cachedRunSpanStarts.append(cachedRunChars.count)
                                lastStyle = nextInfo.style
                                runEnd += 1
                            }
                            cachedRunEnd = runEnd
                        }

                        let remainingSpansInRun = cachedRunEnd - currentSpanIdx
                        if remainingSpansInRun >= 2 {
                            let localStartOffset = currentSpanIdx - cachedRunStart
                            let runCharStart = cachedRunSpanStarts[localStartOffset]
                            let maxStart = firstStandaloneRange?.lowerBound ?? chars.count

                            func trimmedSliceBounds(charEnd: Int) -> Range<Int> {
                                var sliceStart = runCharStart
                                while sliceStart < charEnd,
                                      cachedRunChars[sliceStart].isWhitespace || cachedRunChars[sliceStart].isNewline
                                {
                                    sliceStart += 1
                                }
                                var sliceEnd = charEnd
                                while sliceEnd > sliceStart,
                                      cachedRunChars[sliceEnd - 1].isWhitespace || cachedRunChars[sliceEnd - 1].isNewline
                                {
                                    sliceEnd -= 1
                                }
                                return sliceStart..<sliceEnd
                            }
                            func findSliceMatch(charEnd: Int, requireRightBoundary: Bool) -> Range<Int>? {
                                let slice = trimmedSliceBounds(charEnd: charEnd)
                                let len = slice.count
                                guard len > 0, searchCursor + len <= chars.count else { return nil }
                                let upperStart = min(maxStart, chars.count - len)
                                guard searchCursor <= upperStart else { return nil }
                                let firstCharIsAt = cachedRunChars[slice.lowerBound] == "@"
                                var pos = searchCursor
                                while pos <= upperStart {
                                    let candidateRange = pos..<(pos + len)
                                    let leftOk: Bool
                                    if pos == 0 {
                                        leftOk = true
                                    } else {
                                        let prev = chars[pos - 1]
                                        leftOk = firstCharIsAt
                                            ? (prev.isWhitespace || prev == "(" || prev == "[" || prev == "*" || prev == "~" || prev == ">")
                                            : (!prev.isLetter && !prev.isNumber)
                                    }
                                    if leftOk {
                                        let rightOk: Bool
                                        if !requireRightBoundary || pos + len == chars.count {
                                            rightOk = true
                                        } else {
                                            let next = chars[pos + len]
                                            rightOk = !next.isLetter && !next.isNumber
                                        }
                                        if rightOk,
                                           (!requireRightBoundary || !isClaimed(candidateRange))
                                        {
                                            var matched = true
                                            for offset in 0..<len {
                                                let a = chars[pos + offset]
                                                let b = cachedRunChars[slice.lowerBound + offset]
                                                if isMatrixUserForCoalesce {
                                                    if String(a).lowercased() != String(b).lowercased() {
                                                        matched = false
                                                        break
                                                    }
                                                } else if a != b {
                                                    matched = false
                                                    break
                                                }
                                            }
                                            if matched { return candidateRange }
                                        }
                                    }
                                    pos += 1
                                }
                                return nil
                            }

                            let fullCharEnd = cachedRunSpanStarts[cachedRunEnd - cachedRunStart]
                            if findSliceMatch(charEnd: fullCharEnd, requireRightBoundary: true) != nil {
                                label = String(cachedRunChars[runCharStart..<fullCharEnd])
                                spanIdx = cachedRunEnd
                            } else if remainingSpansInRun > 2 {
                                // Quick O(1)-prefix gate: if even the first 2 spans (`currentSpanIdx..<(currentSpanIdx+2)`)
                                // do not match left-bounded in `bodyPlain`, skip binary search immediately!
                                let pairCharEnd = cachedRunSpanStarts[localStartOffset + 2]
                                if findSliceMatch(charEnd: pairCharEnd, requireRightBoundary: false) != nil {
                                    // Binary search `spanCount` in `2...(remainingSpansInRun - 1)`.
                                    var lo = 2
                                    var hi = remainingSpansInRun - 1
                                    var bestSpanCount = 2
                                    while lo <= hi {
                                        let mid = lo + (hi - lo) / 2
                                        let midCharEnd = cachedRunSpanStarts[localStartOffset + mid]
                                        if findSliceMatch(charEnd: midCharEnd, requireRightBoundary: false) != nil {
                                            bestSpanCount = mid
                                            lo = mid + 1
                                        } else {
                                            hi = mid - 1
                                        }
                                    }
                                    var walkCount = bestSpanCount
                                    while walkCount >= 2 {
                                        let endChar = cachedRunSpanStarts[localStartOffset + walkCount]
                                        if findSliceMatch(charEnd: endChar, requireRightBoundary: true) != nil {
                                            label = String(cachedRunChars[runCharStart..<endChar])
                                            spanIdx = currentSpanIdx + walkCount
                                            break
                                        }
                                        walkCount -= 1
                                    }
                                }
                            }
                        }
                    }
                    let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let trimmedUrl = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parsedMatrix = URL(string: urlString).flatMap { MessengerStore.parseMatrixLink($0) }
                    let isMatrixUserLink: Bool
                    let mentionedActorId: String?
                    if case .user(let actorId) = parsedMatrix {
                        isMatrixUserLink = true
                        mentionedActorId = originalMentionedSet.contains(actorId.lowercased()) ? actorId : nil
                    } else {
                        isMatrixUserLink = false
                        mentionedActorId = nil
                    }

                    // Match the link label in `bodyPlain` without skipping ahead over an earlier
                    // non-`@` profile link to consume a later `@Name` mention.
                    var matchedRange: Range<Int>?
                    var effectiveTrimmed = trimmed
                    if !trimmed.hasPrefix("@") {
                        if let range = findLinkOccurrence(
                            token: trimmed,
                            from: searchCursor,
                            caseInsensitive: isMatrixUserLink
                        ) {
                            if isMatrixUserLink,
                               range.lowerBound > searchCursor,
                               chars[range.lowerBound - 1] == "@"
                            {
                                let extended = (range.lowerBound - 1)..<range.upperBound
                                let atToken = "@\(trimmed)"
                                if !isClaimed(extended),
                                   isValidOccurrence(token: atToken, at: extended.lowerBound, in: chars)
                                {
                                    matchedRange = extended
                                } else {
                                    matchedRange = range
                                }
                            } else {
                                matchedRange = range
                            }
                        }
                    } else if isMatrixUserLink {
                        let withAt = findLinkOccurrence(
                            token: trimmed,
                            from: searchCursor,
                            caseInsensitive: true
                        )
                        let stripped = String(trimmed.dropFirst())
                        let withoutAt = stripped.isEmpty
                            ? nil
                            : findLinkOccurrence(
                                token: stripped,
                                from: searchCursor,
                                caseInsensitive: true
                            )
                        switch (withAt, withoutAt) {
                        case let (a?, b?):
                            matchedRange = a.lowerBound <= b.lowerBound ? a : b
                        case let (a?, nil):
                            matchedRange = a
                        case let (nil, b?):
                            matchedRange = b
                        case (nil, nil):
                            matchedRange = nil
                        }
                    } else {
                        matchedRange = findLinkOccurrence(
                            token: trimmed,
                            from: searchCursor,
                            caseInsensitive: false
                        )
                    }

                    // Check Rust's anti-spoof `" (\(url))"` suffix: compute BOTH the expanded
                    // match and the raw-label match, and pick the raw label whenever it starts
                    // strictly EARLIER in `bodyPlain` (or when `matchedRange == nil`), so a later
                    // literal `"label (url)"` can never steal an earlier real link.
                    let antiSpoofSuffix = " (\(trimmedUrl))"
                    if trimmed.hasSuffix(antiSpoofSuffix) {
                        let rawLabel = String(trimmed.dropLast(antiSpoofSuffix.count))
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if !rawLabel.isEmpty,
                           let rawRange = findLinkOccurrence(
                               token: rawLabel,
                               from: searchCursor,
                               caseInsensitive: false
                           ),
                           matchedRange == nil || rawRange.lowerBound < matchedRange!.lowerBound
                        {
                            matchedRange = rawRange
                            effectiveTrimmed = rawLabel
                        }
                    }

                    guard let range = matchedRange else {
                        advanceCursor(past: label, excludeFromRoomMention: true)
                        continue
                    }

                    if let mdRange = markdownLinkRange(wrapping: range, url: urlString) {
                        if let actorId = mentionedActorId {
                            let key = actorId.lowercased()
                            if mentionedActorLinksByKey[key] == nil {
                                mentionedActorKeyOrder.append(key)
                            }
                            mentionedActorLinksByKey[key, default: []].append(
                                (
                                    actorId: actorId,
                                    url: trimmedUrl,
                                    token: String(chars[mdRange]),
                                    location: mdRange.lowerBound,
                                    isMarkdownSyntax: true
                                )
                            )
                        } else {
                            selections.append(
                                SelectedMention(
                                    target: .literal,
                                    token: String(chars[mdRange]),
                                    location: mdRange.lowerBound
                                )
                            )
                        }
                        excludedRanges.append(mdRange)
                        claim(mdRange)
                        searchCursor = mdRange.upperBound
                        continue
                    }

                    excludedRanges.append(range)
                    searchCursor = range.upperBound

                    if let actorId = mentionedActorId {
                        claim(range)
                        let key = actorId.lowercased()
                        if mentionedActorLinksByKey[key] == nil {
                            mentionedActorKeyOrder.append(key)
                        }
                        mentionedActorLinksByKey[key, default: []].append(
                            (
                                actorId: actorId,
                                url: trimmedUrl,
                                token: String(chars[range]),
                                location: range.lowerBound,
                                isMarkdownSyntax: false
                            )
                        )
                    } else {
                        // Rust's bare-URL auto-linker only auto-links exact lowercase `http://`
                        // and `https://` URLs that do not end with punctuation `trim_trailing_url_punctuation`
                        // would strip (`.`, `,`, `!`, `?`, `;`, `:`, `)`, `]`) and contain no
                        // delimiter/whitespace characters. Otherwise preserve the exact anchor via
                        // `.preservedLink` so edits never truncate `https://example.com/story!`.
                        let trailingTrimChars: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]"]
                        let invalidBareChars: Set<Character> = ["<", ">", "\"", "'"]
                        let hasTrimmedTail = trimmedUrl.last.map { trailingTrimChars.contains($0) } ?? false
                        let hasForbiddenBareChar = trimmedUrl.contains { $0.isWhitespace || invalidBareChars.contains($0) }
                        let isBareAutoLinkedHttpUrl = (effectiveTrimmed == trimmedUrl)
                            && (trimmedUrl.hasPrefix("https://") || trimmedUrl.hasPrefix("http://"))
                            && !hasTrimmedTail
                            && !hasForbiddenBareChar
                        if !isBareAutoLinkedHttpUrl {
                            claim(range)
                            let target: SelectedMention.Target = isSafeLinkURL(trimmedUrl)
                                ? .preservedLink(url: trimmedUrl)
                                : .literal
                            selections.append(
                                SelectedMention(
                                    target: target,
                                    token: String(chars[range]),
                                    location: range.lowerBound
                                )
                            )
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

        // Resolve per-actor `matrix.to` links for actors present in `item.mentionedUserIds`:
        // - Single non-Markdown link -> `.actor` (unambiguous mention).
        // - Multiple links (including Markdown `[label](matrix.to…)` links) OR a lone Markdown
        //   link -> `.preservedActor` group requiring ALL occurrences intact and live in prose
        //   (`checkMarkdownProseRanges`), so unrelated edits preserve the mention while deleting
        //   or code-wrapping any occurrence drops `actorId` from `m.mentions.user_ids` and keeps
        //   surviving non-Markdown links in `preservedLinks`.
        for key in mentionedActorKeyOrder {
            guard let links = mentionedActorLinksByKey[key], !links.isEmpty else { continue }
            if links.count == 1, !links[0].isMarkdownSyntax {
                let single = links[0]
                selections.append(
                    SelectedMention(
                        target: .actor(single.actorId),
                        token: single.token,
                        location: single.location
                    )
                )
            } else {
                let groupId = UUID()
                let requiredCount = links.count
                for link in links {
                    selections.append(
                        SelectedMention(
                            target: .preservedActor(
                                actorId: link.actorId,
                                url: link.url,
                                groupId: groupId,
                                requiredCount: requiredCount,
                                isMarkdownSyntax: link.isMarkdownSyntax
                            ),
                            token: link.token,
                            location: link.location
                        )
                    )
                }
            }
        }

        if item.mentionsRoom {
            let roomToken = "@room"
            let tokenLen = roomToken.count
            var eligibleRoomLocations: [Int] = []
            var idx = 0
            while idx + tokenLen <= chars.count {
                let candidateSpan = idx..<(idx + tokenLen)
                if !isClaimed(candidateSpan),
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
                claim(loc..<(loc + tokenLen))
                selections.append(
                    SelectedMention(target: .room, token: roomToken, location: loc)
                )
            } else if eligibleRoomLocations.count > 1 {
                let groupId = UUID()
                let requiredCount = eligibleRoomLocations.count
                for loc in eligibleRoomLocations {
                    claim(loc..<(loc + tokenLen))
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
