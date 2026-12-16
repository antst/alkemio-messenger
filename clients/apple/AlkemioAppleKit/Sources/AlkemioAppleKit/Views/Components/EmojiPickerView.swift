import Foundation
import SwiftUI

/// Single Unicode emoji entry loaded from the bundled CLDR catalog (`emoji-catalog.json`),
/// providing full parity with `client-web`'s `emoji-picker-react` set for both composer
/// insertion and message reactions.
public struct EmojiEntry: Identifiable, Hashable, Sendable {
    public let emoji: String
    public let category: EmojiCategory
    public let name: String
    public let keywords: [String]
    public let shortcode: String
    fileprivate let searchIndex: String

    public var id: String { emoji }

    public init(emoji: String, category: EmojiCategory, name: String, keywords: [String]) {
        self.emoji = emoji
        self.category = category
        self.name = name
        self.keywords = keywords
        let slug = name
            .lowercased()
            .replacingOccurrences(of: " ", with: "_")
            .filter { $0.isLetter || $0.isNumber || $0 == "_" }
        self.shortcode = slug.isEmpty ? emoji : slug
        self.searchIndex = ([name.lowercased(), self.shortcode] + keywords.map { $0.lowercased() })
            .joined(separator: " ")
    }
}

public enum EmojiCategory: String, CaseIterable, Identifiable, Sendable {
    case recent = "Recently Used"
    case smileys = "Smileys & Emotion"
    case people = "People & Body"
    case animals = "Animals & Nature"
    case food = "Food & Drink"
    case travel = "Travel & Places"
    case activities = "Activities"
    case objects = "Objects"
    case symbols = "Symbols"
    case flags = "Flags"

    public var id: String { rawValue }

    public var symbolName: String {
        switch self {
        case .recent: return "clock"
        case .smileys: return "face.smiling"
        case .people: return "hand.wave"
        case .animals: return "pawprint"
        case .food: return "fork.knife"
        case .travel: return "airplane"
        case .activities: return "sportscourt"
        case .objects: return "lightbulb"
        case .symbols: return "heart"
        case .flags: return "flag"
        }
    }

    public static let catalogCategories: [EmojiCategory] = allCases.filter { $0 != .recent }
}

private struct RawEmojiRecord: Decodable {
    let e: String
    let c: String
    let n: String
    let k: [String]
}

/// Active `:shortcode` token detected at the end of composer text.
public struct EmojiShortcodeQuery: Equatable, Sendable {
    public let range: Range<String.Index>
    public let query: String
}

/// Thread-safe full Unicode CLDR emoji catalog (~2,295 base emojis across 9 categories).
public final class EmojiCatalog: Sendable {
    public static let shared = EmojiCatalog()

    public let all: [EmojiEntry]
    public let byCategory: [EmojiCategory: [EmojiEntry]]
    public let byEmoji: [String: EmojiEntry]

    public static let defaultQuickEmojis: [String] = [
        "👍", "❤️", "🔥", "😂", "🎉", "👀",
    ]

    public init(bundle: Bundle = AlkemioBrand.resourceBundle) {
        var loaded: [EmojiEntry] = []
        if let url = bundle.url(forResource: "emoji-catalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let records = try? JSONDecoder().decode([RawEmojiRecord].self, from: data)
        {
            loaded.reserveCapacity(records.count)
            for rec in records {
                guard let cat = EmojiCategory(rawValue: rec.c) else { continue }
                loaded.append(EmojiEntry(emoji: rec.e, category: cat, name: rec.n, keywords: rec.k))
            }
        }
        if loaded.isEmpty {
            // Minimal defensive fallback if resource bundle is unavailable in an exotic test host.
            loaded = [
                EmojiEntry(emoji: "😀", category: .smileys, name: "grinning face", keywords: ["smile", "happy"]),
                EmojiEntry(emoji: "😂", category: .smileys, name: "face with tears of joy", keywords: ["laugh", "joy", "lol"]),
                EmojiEntry(emoji: "👍", category: .people, name: "thumbs up", keywords: ["thumbsup", "+1", "like", "ok"]),
                EmojiEntry(emoji: "❤️", category: .smileys, name: "red heart", keywords: ["heart", "love"]),
                EmojiEntry(emoji: "🔥", category: .travel, name: "fire", keywords: ["fire", "lit", "hot"]),
                EmojiEntry(emoji: "🎉", category: .activities, name: "party popper", keywords: ["tada", "party"]),
                EmojiEntry(emoji: "👀", category: .people, name: "eyes", keywords: ["eyes", "look"]),
                EmojiEntry(emoji: "🚀", category: .travel, name: "rocket", keywords: ["rocket", "ship"]),
            ]
        }

        self.all = loaded
        var grouped: [EmojiCategory: [EmojiEntry]] = [:]
        var lookup: [String: EmojiEntry] = [:]
        for entry in loaded {
            grouped[entry.category, default: []].append(entry)
            lookup[entry.emoji] = entry
        }
        self.byCategory = grouped
        self.byEmoji = lookup
    }

    public func search(query: String, limit: Int = 80) -> [EmojiEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        let normalizedNeedle = needle.replacingOccurrences(of: ":", with: "")
        guard !normalizedNeedle.isEmpty else { return [] }

        var exact: [EmojiEntry] = []
        var prefix: [EmojiEntry] = []
        var contains: [EmojiEntry] = []

        for entry in all {
            if entry.shortcode == normalizedNeedle
                || entry.name.lowercased() == normalizedNeedle
                || entry.keywords.contains(where: { $0 == normalizedNeedle })
            {
                exact.append(entry)
            } else if entry.shortcode.hasPrefix(normalizedNeedle)
                || entry.name.lowercased().hasPrefix(normalizedNeedle)
                || entry.keywords.contains(where: { $0.hasPrefix(normalizedNeedle) })
            {
                prefix.append(entry)
            } else if entry.searchIndex.contains(normalizedNeedle) {
                contains.append(entry)
            }
        }

        var combined: [EmojiEntry] = []
        combined.reserveCapacity(min(limit, exact.count + prefix.count + contains.count))
        for bucket in [exact, prefix, contains] {
            for item in bucket {
                combined.append(item)
                if combined.count >= limit {
                    return combined
                }
            }
        }
        return combined
    }

    /// Detects a trailing `:shortcode` query at the end of `text` (at least 2 chars after `:`,
    /// preceded by start-of-string or whitespace so URLs like `https://` never trigger it).
    public static func trailingShortcodeQuery(in text: String) -> EmojiShortcodeQuery? {
        guard !text.isEmpty else { return nil }
        guard let colonIndex = text.lastIndex(of: ":") else { return nil }
        if colonIndex > text.startIndex {
            let before = text[text.index(before: colonIndex)]
            if !before.isWhitespace && !before.isNewline {
                return nil
            }
        }
        let queryStart = text.index(after: colonIndex)
        guard queryStart < text.endIndex else { return nil }
        let query = String(text[queryStart...])
        guard query.count >= 2, query.count <= 32 else { return nil }
        guard query.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "+" || $0 == "-" }) else {
            return nil
        }
        return EmojiShortcodeQuery(range: colonIndex..<text.endIndex, query: query)
    }

    /// Replaces a detected trailing `:shortcode` token with the chosen emoji + trailing space.
    public static func applyingShortcode(
        _ emoji: String,
        to text: String,
        query: EmojiShortcodeQuery
    ) -> String {
        var updated = text
        updated.replaceSubrange(query.range, with: "\(emoji) ")
        return updated
    }
}

/// Persists recently used emojis in `UserDefaults` shared across composer and reactions.
@MainActor
@Observable
public final class RecentEmojiStore {
    public static let shared = RecentEmojiStore()
    private static let defaultsKey = "alkemio.recentEmojis"
    private static let maxRecents = 32

    public private(set) var recents: [String]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.stringArray(forKey: Self.defaultsKey), !saved.isEmpty {
            self.recents = saved
        } else {
            self.recents = [
                "👍", "❤️", "🔥", "😂", "🎉", "👀", "🚀", "🙏",
                "👏", "🤔", "😅", "😊", "😎", "🥳", "✅", "💯",
            ]
        }
    }

    private let defaults: UserDefaults

    public func record(_ emoji: String) {
        recents.removeAll { $0 == emoji }
        recents.insert(emoji, at: 0)
        if recents.count > Self.maxRecents {
            recents = Array(recents.prefix(Self.maxRecents))
        }
        defaults.set(recents, forKey: Self.defaultsKey)
    }
}

/// Full searchable, categorized Unicode emoji picker popover shared by both the message
/// composer (`😀` button) and message reactions (`+` button).
public struct EmojiPickerView: View {
    let onSelect: (String) -> Void
    @State private var searchText: String = ""
    @State private var selectedCategory: EmojiCategory = .smileys
    @State private var recentStore = RecentEmojiStore.shared

    private let catalog = EmojiCatalog.shared
    private let columns = Array(repeating: GridItem(.fixed(36), spacing: 4), count: 8)

    public init(onSelect: @escaping (String) -> Void) {
        self.onSelect = onSelect
    }

    private var displayedEntries: [EmojiEntry] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return catalog.search(query: trimmed, limit: 120)
        }
        if selectedCategory == .recent {
            return recentStore.recents.map { emoji in
                catalog.byEmoji[emoji]
                    ?? EmojiEntry(emoji: emoji, category: .recent, name: emoji, keywords: [])
            }
        }
        return catalog.byCategory[selectedCategory] ?? []
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Search field
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search emoji…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 6)

            // Category bar
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(EmojiCategory.allCases) { category in
                            Button {
                                selectedCategory = category
                            } label: {
                                Image(systemName: category.symbolName)
                                    .font(.system(size: 13))
                                    .foregroundStyle(
                                        selectedCategory == category ? Color.accentColor : Color.secondary
                                    )
                                    .frame(width: 28, height: 26)
                                    .background(
                                        selectedCategory == category
                                            ? Color.accentColor.opacity(0.14)
                                            : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(category.rawValue)
                        }
                    }
                    .padding(.horizontal, 10)
                }
                .padding(.bottom, 6)
            }

            Divider()

            // Section header + emoji grid
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? selectedCategory.rawValue
                            : "Results (\(displayedEntries.count))"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)

                    if displayedEntries.isEmpty {
                        Text("No matching emoji")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 24)
                    } else {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(displayedEntries) { entry in
                                EmojiCellButton(entry: entry) {
                                    recentStore.record(entry.emoji)
                                    onSelect(entry.emoji)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.bottom, 10)
                    }
                }
            }
        }
        .frame(width: 344, height: 370)
    }
}

private struct EmojiCellButton: View {
    let entry: EmojiEntry
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(entry.emoji)
                .font(.system(size: 22))
                .frame(width: 36, height: 34)
                .background(
                    isHovered ? Color.primary.opacity(0.10) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6)
                )
        }
        .buttonStyle(.plain)
        .help("\(entry.name) (:\(entry.shortcode):)")
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

/// Inline `:shortcode` autocomplete bar rendered above the composer when typing `:smi` / `:thu` etc.
public struct EmojiShortcodeBarView: View {
    let suggestions: [EmojiEntry]
    let onSelect: (EmojiEntry) -> Void

    public init(suggestions: [EmojiEntry], onSelect: @escaping (EmojiEntry) -> Void) {
        self.suggestions = suggestions
        self.onSelect = onSelect
    }

    public var body: some View {
        if !suggestions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(suggestions) { entry in
                        Button {
                            RecentEmojiStore.shared.record(entry.emoji)
                            onSelect(entry)
                        } label: {
                            HStack(spacing: 4) {
                                Text(entry.emoji)
                                    .font(.system(size: 16))
                                Text(":\(entry.shortcode):")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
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
            .background(.bar)
            Divider()
        }
    }
}
