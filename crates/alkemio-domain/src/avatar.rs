//! Deterministic platform-independent avatar monogram & palette color calculation.
//!
//! All native UI shells (macOS, iOS, Android, Linux, Windows) render the exact monogram and
//! deterministic color index computed here in Rust core so avatars never drift across platforms.

/// Number of deterministic avatar palette slots (`0..AVATAR_PALETTE_SIZE`).
pub const AVATAR_PALETTE_SIZE: u8 = 8;

/// Computes a 1–2 character uppercase monogram for a user, DM, or named room.
///
/// Examples:
/// - `"Daniel Carter"` -> `"DC"`
/// - `"Borislav"` -> `"B"`
/// - `"@alice:alkem.io"` -> `"A"`
/// - `""` -> `"?"`
pub fn compute_avatar_monogram(display_name: &str) -> String {
    let trimmed = display_name.trim();
    if trimmed.is_empty() {
        return "?".to_string();
    }

    let words: Vec<char> = trimmed
        .split_whitespace()
        .filter_map(first_alphanumeric_or_char)
        .collect();

    match words.as_slice() {
        [] => "?".to_string(),
        [only] => only.to_uppercase().collect(),
        [first, second, ..] => {
            let mut out = String::with_capacity(4);
            out.extend(first.to_uppercase());
            out.extend(second.to_uppercase());
            out
        }
    }
}

/// Computes a 1–3 character uppercase monogram for an unnamed dynamic Matrix group from its
/// participant hero display names (taking the first letter of each hero's first name up to 3
/// letters, e.g. `["Evgeni Dimitrov", "Polina Boneva"]` -> `"EP"`,
/// `["Alice", "Sam", "Bob", "Dan"]` -> `"ASB"`).
///
/// Falls back to comma-separated title parsing (for pre-upgrade cached room rows) and then
/// [`compute_avatar_monogram`] when `hero_names` yields no usable letters.
pub fn compute_group_avatar_monogram(hero_names: &[&str], fallback_title: &str) -> String {
    let mut letters: Vec<char> = Vec::with_capacity(3);
    for name in hero_names {
        let trimmed = name.trim();
        if let Some(ch) = first_alphanumeric_or_char(trimmed) {
            letters.push(ch);
            if letters.len() == 3 {
                break;
            }
        }
    }

    if !letters.is_empty() {
        let mut out = String::with_capacity(6);
        for ch in letters {
            out.extend(ch.to_uppercase());
        }
        return out;
    }

    // Fallback for pre-upgrade cached unnamed group titles formatted by Matrix SDK
    // (e.g. `"Evgeni Dimitrov, Polina Boneva"` or `"Alice, Bob and 2 others"`).
    if fallback_title.contains(',') {
        let mut parsed_letters: Vec<char> = Vec::with_capacity(3);
        for raw_segment in fallback_title.split(',') {
            let trimmed = raw_segment.trim();
            let sub_segments: Vec<&str> = if let Some(idx) = find_ascii_and_separator(trimmed) {
                vec![trimmed[..idx].trim(), trimmed[idx + 5..].trim()]
            } else {
                vec![trimmed]
            };
            for sub in sub_segments {
                let cleaned = strip_leading_and(sub);
                // Skip Matrix summary tails like "2 others" / "3 other"
                if cleaned.chars().next().is_some_and(|c| c.is_ascii_digit()) {
                    continue;
                }
                if let Some(ch) = cleaned.chars().find(|c| c.is_alphanumeric()) {
                    parsed_letters.push(ch);
                    if parsed_letters.len() == 3 {
                        break;
                    }
                }
            }
            if parsed_letters.len() == 3 {
                break;
            }
        }
        if !parsed_letters.is_empty() {
            let mut out = String::with_capacity(6);
            for ch in parsed_letters {
                out.extend(ch.to_uppercase());
            }
            return out;
        }
    }

    compute_avatar_monogram(fallback_title)
}

/// Computes a deterministic palette index in `0..AVATAR_PALETTE_SIZE` using 64-bit FNV-1a
/// so the same actor or room UUID always gets the exact same color across every platform
/// and Rust version.
pub fn compute_avatar_color_index(seed: &str) -> u8 {
    const FNV_OFFSET_BASIS: u64 = 0xcbf2_9ce4_8422_2325;
    const FNV_PRIME: u64 = 0x0100_0000_01b3;
    let mut hash = FNV_OFFSET_BASIS;
    for byte in seed.as_bytes() {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(FNV_PRIME);
    }
    (hash % u64::from(AVATAR_PALETTE_SIZE)) as u8
}

fn first_alphanumeric_or_char(word: &str) -> Option<char> {
    word.chars()
        .find(|c| c.is_alphanumeric())
        .or_else(|| word.chars().next())
}

fn find_ascii_and_separator(s: &str) -> Option<usize> {
    let lower = s.to_ascii_lowercase();
    lower.find(" and ")
}

fn strip_leading_and(s: &str) -> &str {
    let trimmed = s.trim();
    if trimmed
        .as_bytes()
        .get(..4)
        .is_some_and(|b| b.eq_ignore_ascii_case(b"and "))
    {
        trimmed[4..].trim()
    } else {
        trimmed
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn computes_standard_monograms() {
        assert_eq!(compute_avatar_monogram("Daniel Carter"), "DC");
        assert_eq!(compute_avatar_monogram("  Borislav  "), "B");
        assert_eq!(compute_avatar_monogram("Elena Maria Petrova"), "EM");
        assert_eq!(compute_avatar_monogram("@alice:alkem.io"), "A");
        assert_eq!(compute_avatar_monogram(""), "?");
        assert_eq!(compute_avatar_monogram("   "), "?");
    }

    #[test]
    fn computes_dynamic_group_monograms() {
        assert_eq!(
            compute_group_avatar_monogram(&["Evgeni Dimitrov", "Polina Boneva"], "ignored"),
            "EP"
        );
        assert_eq!(
            compute_group_avatar_monogram(&["Alice", "Sam", "Bob", "Dan"], "ignored"),
            "ASB"
        );
        assert_eq!(
            compute_group_avatar_monogram(&[], "Evgeni Dimitrov, Polina Boneva"),
            "EP"
        );
        assert_eq!(
            compute_group_avatar_monogram(&[], "Alice, Sam, Bob and 2 others"),
            "ASB"
        );
        assert_eq!(compute_group_avatar_monogram(&[], "张伟, 李娜"), "张李");
        assert_eq!(compute_group_avatar_monogram(&[], "Иван, Мария"), "ИМ");
        assert_eq!(compute_group_avatar_monogram(&[], "Alice, and Bob"), "AB");
        assert_eq!(compute_group_avatar_monogram(&[], "Design Team"), "DT");
    }

    #[test]
    fn color_index_is_deterministic_and_bounded() {
        let idx1 = compute_avatar_color_index("550e8400-e29b-41d4-a716-446655440000");
        let idx2 = compute_avatar_color_index("550e8400-e29b-41d4-a716-446655440000");
        assert_eq!(idx1, idx2);
        assert!(idx1 < AVATAR_PALETTE_SIZE);
    }
}
