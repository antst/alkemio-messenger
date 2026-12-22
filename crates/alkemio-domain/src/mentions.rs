use serde::{Deserialize, Serialize};

use crate::{ActorId, RoomMember};

/// Active trailing `@query` token detected at the end of a composer string.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MentionQuery {
    pub query: String,
    pub start_byte: u32,
    pub end_byte: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
}

/// Ranked `@` mention autocomplete candidate shared across all Alkemio client shells.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MentionCandidate {
    pub is_room: bool,
    pub actor_id: Option<ActorId>,
    pub matrix_user_id: Option<String>,
    pub display_name: String,
    pub insert_label: String,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
}

/// Detects a trailing `@query` at the end of `text` when `@` starts the string or follows
/// whitespace or a Markdown/HTML opener (`(`, `[`, `*`, `~`, `>`), ignoring email addresses.
pub fn trailing_mention_query(text: &str) -> Option<MentionQuery> {
    if text.is_empty() {
        return None;
    }
    let at_byte = text.rfind('@')?;
    if at_byte > 0 {
        let prev = text[..at_byte].chars().next_back()?;
        if !(prev.is_whitespace() || matches!(prev, '(' | '[' | '*' | '~' | '>')) {
            return None;
        }
    }
    let query = &text[at_byte + 1..];
    if query.contains('\n') || query.contains('\t') || query.starts_with(' ') {
        return None;
    }
    let space_count = query.chars().filter(|&c| c == ' ').count();
    if space_count > 1 {
        return None;
    }
    let start_utf16 = text[..at_byte].encode_utf16().count() as u32;
    let end_utf16 = text.encode_utf16().count() as u32;
    Some(MentionQuery {
        query: query.to_owned(),
        start_byte: at_byte as u32,
        end_byte: text.len() as u32,
        start_utf16,
        end_utf16,
    })
}

/// Filters and ranks room members (excluding `my_actor_id`) and optional `@room` for `query`.
///
/// Prefix matches on display name rank ahead of substring matches, then alphabetical order.
/// Passing `limit == 0` uses the default limit of 8 candidates.
pub fn rank_mention_candidates(
    query: &str,
    members: &[RoomMember],
    my_actor_id: Option<ActorId>,
    allow_room_mention: bool,
    limit: usize,
) -> Vec<MentionCandidate> {
    let needle = query.trim().to_lowercase();
    let cap = if limit == 0 { 8 } else { limit };
    let mut results: Vec<MentionCandidate> = Vec::with_capacity(cap);

    if allow_room_mention && (needle.is_empty() || "room".starts_with(&needle)) {
        results.push(MentionCandidate {
            is_room: true,
            actor_id: None,
            matrix_user_id: None,
            display_name: "Everyone in this chat".to_owned(),
            insert_label: "room".to_owned(),
            avatar_mxc: None,
            avatar_monogram: "@".to_owned(),
            avatar_color_index: 0,
        });
    }

    if results.len() >= cap {
        return results;
    }

    let mut filtered: Vec<&RoomMember> = members
        .iter()
        .filter(|member| {
            if my_actor_id.is_some_and(|me| member.actor_id == me) {
                return false;
            }
            if needle.is_empty() {
                return true;
            }
            let name = member.display_name.as_deref().unwrap_or("").to_lowercase();
            let mxid = member.matrix_user_id.to_lowercase();
            name.contains(&needle) || mxid.contains(&needle)
        })
        .collect();

    filtered.sort_by(|a, b| {
        let a_name = a
            .display_name
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .map(str::to_lowercase)
            .unwrap_or_else(|| a.actor_id.0.to_string());
        let b_name = b
            .display_name
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .map(str::to_lowercase)
            .unwrap_or_else(|| b.actor_id.0.to_string());
        let a_prefix = !needle.is_empty() && a_name.starts_with(&needle);
        let b_prefix = !needle.is_empty() && b_name.starts_with(&needle);
        b_prefix
            .cmp(&a_prefix)
            .then_with(|| a_name.cmp(&b_name))
            .then_with(|| a.actor_id.0.cmp(&b.actor_id.0))
    });

    for member in filtered {
        if results.len() >= cap {
            break;
        }
        let label = member
            .display_name
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("Unknown person")
            .to_owned();
        results.push(MentionCandidate {
            is_room: false,
            actor_id: Some(member.actor_id),
            matrix_user_id: Some(member.matrix_user_id.clone()),
            display_name: label.clone(),
            insert_label: label,
            avatar_mxc: member.avatar_mxc.clone(),
            avatar_monogram: member.avatar_monogram.clone(),
            avatar_color_index: member.avatar_color_index,
        });
    }

    results
}

/// Returns the replacement string for inserting a mention with `insert_label` at `start_byte`
/// in `text`. Omits the trailing space when `@` immediately follows `*`, `~`, or `>` so the
/// user can close Markdown/HTML delimiters cleanly (`**@Alex**`, `~~@Alex~~`, `<u>@Alex</u>`).
pub fn mention_replacement_text(insert_label: &str, text: &str, start_byte: usize) -> String {
    let inside_style = text
        .get(..start_byte)
        .and_then(|prefix| prefix.chars().next_back())
        .is_some_and(|prev| matches!(prev, '*' | '~' | '>'));
    if inside_style {
        format!("@{insert_label}")
    } else {
        format!("@{insert_label} ")
    }
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;
    use crate::{PresenceState, RoomMemberRole};

    fn member(name: &str, mxid: &str) -> RoomMember {
        RoomMember {
            actor_id: ActorId(Uuid::new_v4()),
            matrix_user_id: mxid.to_owned(),
            display_name: Some(name.to_owned()),
            avatar_mxc: None,
            avatar_monogram: "M".to_owned(),
            avatar_color_index: 1,
            role: RoomMemberRole::Member,
            presence: PresenceState::Offline,
            is_virtual_contributor: false,
        }
    }

    #[test]
    fn trailing_mention_ignores_emails_and_handles_unicode_offsets() {
        assert!(trailing_mention_query("contact user@alkem.io").is_none());
        assert!(trailing_mention_query("hello @ one two").is_none());
        assert!(trailing_mention_query("hello @a\nb").is_none());

        let q = trailing_mention_query("Hi 👋 **@Polina Bo").expect("mention query");
        assert_eq!(q.query, "Polina Bo");
        assert_eq!(q.start_byte, 10);
        assert_eq!(q.start_utf16, 8);
    }

    #[test]
    fn rank_candidates_excludes_self_prioritizes_prefix_and_room() {
        let me = member("Alex Mercer", "@alex:alkem.io");
        let maya = member("Maya Lin", "@maya:alkem.io");
        let amaya = member("Amaya Patel", "@amaya:alkem.io");
        let members = vec![me.clone(), amaya.clone(), maya.clone()];

        let hits = rank_mention_candidates("ma", &members, Some(me.actor_id), true, 8);
        assert_eq!(hits.len(), 2);
        assert_eq!(hits[0].display_name, "Maya Lin");
        assert_eq!(hits[1].display_name, "Amaya Patel");

        let room_hits = rank_mention_candidates("ro", &members, Some(me.actor_id), true, 8);
        assert_eq!(room_hits.len(), 1);
        assert!(room_hits[0].is_room);
        assert_eq!(room_hits[0].insert_label, "room");
    }

    #[test]
    fn replacement_text_omits_space_inside_style_openers() {
        assert_eq!(mention_replacement_text("Maya", "Hello @Ma", 6), "@Maya ");
        assert_eq!(mention_replacement_text("Maya", "**@Ma", 2), "@Maya");
        assert_eq!(mention_replacement_text("Maya", "<u>@Ma", 3), "@Maya");
    }
}
