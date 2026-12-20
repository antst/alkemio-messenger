import AlkemioFFI
import Foundation
import SwiftUI

/// Single Unicode emoji entry backed by the shared Rust `alkemio-domain` CLDR catalog (`WP-UI6`),
/// providing identical emoji ordering, categories, and `:shortcode:` search across Apple & Qt.
public struct EmojiEntry: Identifiable, Hashable, Sendable {
    public let emoji: String
    public let category: EmojiCategory
    public let name: String
    public let keywords: [String]
    public let shortcode: String

    public var id: String { emoji }

    public init(emoji: String, category: EmojiCategory, name: String, keywords: [String], shortcode: String? = nil) {
        self.emoji = emoji
        self.category = category
        self.name = name
        self.keywords = keywords
        if let shortcode, !shortcode.isEmpty {
            self.shortcode = shortcode
        } else {
            let slug = name
                .lowercased()
                .replacingOccurrences(of: " ", with: "_")
                .filter { $0.isLetter || $0.isNumber || $0 == "_" }
            self.shortcode = slug.isEmpty ? emoji : slug
        }
    }

    init?(ffi: FfiEmojiEntry) {
        guard let cat = EmojiCategory(rawValue: ffi.category) else { return nil }
        self.init(
            emoji: ffi.emoji,
            category: cat,
            name: ffi.name,
            keywords: ffi.keywords,
            shortcode: ffi.shortcode
        )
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

/// Active `:shortcode` token detected at the end of composer text.
public struct EmojiShortcodeQuery: Equatable, Sendable {
    public let range: Range<String.Index>
    public let query: String
}

/// Thread-safe full Unicode CLDR emoji catalog backed by Rust `alkemio-domain` (`WP-UI6`).
public final class EmojiCatalog: Sendable {
    public static let shared = EmojiCatalog()

    public let all: [EmojiEntry]
    public let byCategory: [EmojiCategory: [EmojiEntry]]
    public let byEmoji: [String: EmojiEntry]

    public static let defaultQuickEmojis: [String] = [
        "👍", "❤️", "🔥", "😂", "🎉", "👀",
    ]

    public init(bundle: Bundle = AlkemioBrand.resourceBundle) {
        _ = bundle
        var loaded: [EmojiEntry] = []
        var grouped: [EmojiCategory: [EmojiEntry]] = [:]
        var lookup: [String: EmojiEntry] = [:]

        for catName in emojiCategories() {
            guard let cat = EmojiCategory(rawValue: catName) else { continue }
            let entries = emojisInCategory(category: catName).compactMap { EmojiEntry(ffi: $0) }
            grouped[cat] = entries
            loaded.append(contentsOf: entries)
            for entry in entries {
                lookup[entry.emoji] = entry
            }
        }

        self.all = loaded
        self.byCategory = grouped
        self.byEmoji = lookup
    }

    public func search(query: String, limit: Int = 80) -> [EmojiEntry] {
        guard limit > 0 else { return [] }
        return searchEmojis(query: query, limit: UInt32(limit)).compactMap { EmojiEntry(ffi: $0) }
    }

    /// Detects a trailing `:shortcode` query at the end of `text` via shared Rust logic.
    public static func trailingShortcodeQuery(in text: String) -> EmojiShortcodeQuery? {
        guard let match = trailingEmojiShortcodeQuery(text: text) else { return nil }
        let utf8 = text.utf8
        guard let startUtf8 = utf8.index(utf8.startIndex, offsetBy: Int(match.startByte), limitedBy: utf8.endIndex),
              let endUtf8 = utf8.index(utf8.startIndex, offsetBy: Int(match.endByte), limitedBy: utf8.endIndex),
              let startIdx = startUtf8.samePosition(in: text),
              let endIdx = endUtf8.samePosition(in: text)
        else {
            return nil
        }
        return EmojiShortcodeQuery(range: startIdx..<endIdx, query: match.query)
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
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(width: 344, height: 370)
        #endif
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
