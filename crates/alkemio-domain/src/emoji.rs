use std::sync::OnceLock;

use serde::{Deserialize, Serialize};

const RAW_EMOJI_CATALOG_JSON: &str = include_str!("../data/emoji-catalog.json");

#[derive(Debug, Deserialize)]
struct RawEmojiRecord {
    e: String,
    c: String,
    n: String,
    k: Vec<String>,
}

/// A single Unicode CLDR emoji entry shared across all Alkemio client shells.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EmojiEntry {
    pub emoji: String,
    pub category: String,
    pub name: String,
    pub shortcode: String,
    pub keywords: Vec<String>,
}

#[derive(Debug, Clone)]
struct IndexedEmoji {
    entry: EmojiEntry,
    name_lower: String,
    keywords_lower: Vec<String>,
    search_index: String,
}

/// Active trailing `:shortcode` query detected in a composer string.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EmojiShortcodeQuery {
    pub query: String,
    pub start_byte: u32,
    pub end_byte: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
}

struct CompiledCatalog {
    entries: Vec<IndexedEmoji>,
    categories: Vec<String>,
}

static CATALOG: OnceLock<CompiledCatalog> = OnceLock::new();

fn build_shortcode(name: &str, fallback_emoji: &str) -> String {
    let slug: String = name
        .to_lowercase()
        .replace(' ', "_")
        .chars()
        .filter(|c| c.is_alphanumeric() || *c == '_')
        .collect();
    if slug.is_empty() {
        fallback_emoji.to_owned()
    } else {
        slug
    }
}

fn catalog() -> &'static CompiledCatalog {
    CATALOG.get_or_init(|| {
        let raw: Vec<RawEmojiRecord> = serde_json::from_str(RAW_EMOJI_CATALOG_JSON)
            .expect("valid embedded emoji-catalog.json");
        let mut entries = Vec::with_capacity(raw.len());
        let mut categories: Vec<String> = Vec::new();

        for rec in raw {
            if !categories.iter().any(|c| c == &rec.c) {
                categories.push(rec.c.clone());
            }
            let shortcode = build_shortcode(&rec.n, &rec.e);
            let name_lower = rec.n.to_lowercase();
            let keywords_lower: Vec<String> = rec.k.iter().map(|k| k.to_lowercase()).collect();
            let mut search_index = String::with_capacity(name_lower.len() + shortcode.len() + 32);
            search_index.push_str(&name_lower);
            search_index.push(' ');
            search_index.push_str(&shortcode);
            for kw in &keywords_lower {
                search_index.push(' ');
                search_index.push_str(kw);
            }
            entries.push(IndexedEmoji {
                entry: EmojiEntry {
                    emoji: rec.e,
                    category: rec.c,
                    name: rec.n,
                    shortcode,
                    keywords: rec.k,
                },
                name_lower,
                keywords_lower,
                search_index,
            });
        }

        CompiledCatalog {
            entries,
            categories,
        }
    })
}

/// Ordered Unicode emoji categories present in the shared catalog.
pub fn emoji_categories() -> Vec<String> {
    catalog().categories.clone()
}

/// All emoji entries belonging to `category` (in catalog order).
pub fn emojis_in_category(category: &str) -> Vec<EmojiEntry> {
    catalog()
        .entries
        .iter()
        .filter(|item| item.entry.category == category)
        .map(|item| item.entry.clone())
        .collect()
}

/// Searches the shared Unicode emoji catalog by shortcode, name, or keyword.
///
/// Exact matches rank ahead of prefix matches, which rank ahead of substring matches.
/// Leading/trailing whitespace and `:` characters are stripped from `query`.
/// Passing `limit == 0` uses the default limit of 80 results.
pub fn search_emojis(query: &str, limit: usize) -> Vec<EmojiEntry> {
    let normalized = query.trim().to_lowercase().replace(':', "");
    if normalized.is_empty() {
        return Vec::new();
    }
    let cap = if limit == 0 { 80 } else { limit };
    let mut exact: Vec<&EmojiEntry> = Vec::new();
    let mut prefix: Vec<&EmojiEntry> = Vec::new();
    let mut contains: Vec<&EmojiEntry> = Vec::new();

    for item in &catalog().entries {
        if item.entry.shortcode == normalized
            || item.name_lower == normalized
            || item.keywords_lower.iter().any(|k| k == &normalized)
        {
            exact.push(&item.entry);
        } else if item.entry.shortcode.starts_with(&normalized)
            || item.name_lower.starts_with(&normalized)
            || item
                .keywords_lower
                .iter()
                .any(|k| k.starts_with(&normalized))
        {
            prefix.push(&item.entry);
        } else if item.search_index.contains(&normalized) {
            contains.push(&item.entry);
        }
    }

    let mut out = Vec::with_capacity(cap.min(exact.len() + prefix.len() + contains.len()));
    for bucket in [exact, prefix, contains] {
        for entry in bucket {
            out.push(entry.clone());
            if out.len() >= cap {
                return out;
            }
        }
    }
    out
}

/// Detects a trailing `:shortcode` query at the end of `text`.
///
/// Requires at least 2 characters (and at most 32) after `:`, preceded by start-of-string
/// or whitespace so URLs like `https://example.com` never trigger shortcode completion.
pub fn trailing_emoji_shortcode_query(text: &str) -> Option<EmojiShortcodeQuery> {
    if text.is_empty() {
        return None;
    }
    let colon_byte = text.rfind(':')?;
    if colon_byte > 0 {
        let prev = text[..colon_byte].chars().next_back()?;
        if !prev.is_whitespace() {
            return None;
        }
    }
    let after_colon = &text[colon_byte + 1..];
    let char_count = after_colon.chars().count();
    if !(2..=32).contains(&char_count) {
        return None;
    }
    if !after_colon
        .chars()
        .all(|c| c.is_alphanumeric() || matches!(c, '_' | '+' | '-'))
    {
        return None;
    }
    let start_utf16 = text[..colon_byte].encode_utf16().count() as u32;
    let end_utf16 = text.encode_utf16().count() as u32;
    Some(EmojiShortcodeQuery {
        query: after_colon.to_owned(),
        start_byte: colon_byte as u32,
        end_byte: text.len() as u32,
        start_utf16,
        end_utf16,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn embedded_catalog_loads_categories_and_entries() {
        let cats = emoji_categories();
        assert_eq!(cats.len(), 9);
        assert_eq!(cats[0], "Smileys & Emotion");
        assert!(cats.iter().any(|c| c == "Flags"));
        let smileys = emojis_in_category("Smileys & Emotion");
        assert!(smileys.len() > 50);
    }

    #[test]
    fn search_ranks_exact_before_prefix_and_handles_colons() {
        let hits = search_emojis(":joy", 10);
        assert!(!hits.is_empty());
        assert_eq!(hits[0].emoji, "😂");

        let thumbs = search_emojis("thumbs_up", 5);
        assert!(!thumbs.is_empty());
        assert_eq!(thumbs[0].emoji, "👍");

        assert!(search_emojis("   :::  ", 10).is_empty());
    }

    #[test]
    fn trailing_shortcode_ignores_urls_and_computes_utf16_offsets() {
        assert!(trailing_emoji_shortcode_query("https://alkem.io").is_none());
        assert!(trailing_emoji_shortcode_query("hi :a").is_none());
        assert!(trailing_emoji_shortcode_query("hi :space here").is_none());

        // "👋 :roc" -> "👋" is 4 UTF-8 bytes and 2 UTF-16 code units, space is 1.
        let text = "👋 :roc";
        let q = trailing_emoji_shortcode_query(text).expect("shortcode query");
        assert_eq!(q.query, "roc");
        assert_eq!(q.start_byte, 5);
        assert_eq!(q.end_byte, text.len() as u32);
        assert_eq!(q.start_utf16, 3);
        assert_eq!(q.end_utf16, 7);
    }
}
