use serde::{Deserialize, Serialize};

use crate::{MessageContent, RoomSummary, TimelineItem};

pub const BUILTIN_FOLDER_ALL: &str = "all";
pub const BUILTIN_FOLDER_UNREAD: &str = "unread";
pub const BUILTIN_FOLDER_PEOPLE: &str = "people";
pub const BUILTIN_FOLDER_GROUPS: &str = "groups";

/// Private Matrix room tag prefix for custom chat folder membership (`u.alkemio.folder.<id>`).
pub const MATRIX_FOLDER_TAG_PREFIX: &str = "u.alkemio.folder.";

/// User-level Matrix account data type for cross-device custom folder definitions (`server-go#348`).
pub const MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE: &str = "io.alkemio.chat_folders";

/// Maximum gap (5 minutes) between consecutive messages by the same sender to visually group them.
pub const TIMELINE_GROUPING_WINDOW_MS: i64 = 5 * 60 * 1000;

/// Stable identifier for a built-in or custom chat folder (never changes when renamed).
#[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(transparent)]
pub struct ChatFolderId(pub String);

impl ChatFolderId {
    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn is_builtin(&self) -> bool {
        matches!(
            self.0.as_str(),
            BUILTIN_FOLDER_ALL
                | BUILTIN_FOLDER_UNREAD
                | BUILTIN_FOLDER_PEOPLE
                | BUILTIN_FOLDER_GROUPS
        )
    }

    pub fn is_valid_custom_id(raw: &str) -> bool {
        !raw.is_empty()
            && raw
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
    }
}

/// Converts a custom `ChatFolderId` into its private Matrix room tag (`u.alkemio.folder.<id>`).
/// Returns `None` for built-in or invalid folder IDs.
pub fn folder_tag_for_id(id: &ChatFolderId) -> Option<String> {
    if id.is_builtin() || !ChatFolderId::is_valid_custom_id(&id.0) {
        return None;
    }
    Some(format!("{MATRIX_FOLDER_TAG_PREFIX}{}", id.0))
}

/// Parses a private Matrix room tag (`u.alkemio.folder.<id>`) back into a custom `ChatFolderId`.
pub fn folder_id_from_tag(tag: &str) -> Option<ChatFolderId> {
    let raw = tag.strip_prefix(MATRIX_FOLDER_TAG_PREFIX)?;
    if !ChatFolderId::is_valid_custom_id(raw) {
        return None;
    }
    let id = ChatFolderId(raw.to_string());
    if id.is_builtin() {
        return None;
    }
    Some(id)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ChatFolderKind {
    All,
    Unread,
    People,
    Groups,
    Custom,
}

impl ChatFolderKind {
    pub fn as_db_str(self) -> &'static str {
        match self {
            Self::All => "all",
            Self::Unread => "unread",
            Self::People => "people",
            Self::Groups => "groups",
            Self::Custom => "custom",
        }
    }

    pub fn from_db_str(raw: &str) -> Self {
        match raw {
            "all" => Self::All,
            "unread" => Self::Unread,
            "people" => Self::People,
            "groups" => Self::Groups,
            _ => Self::Custom,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatFolder {
    pub id: ChatFolderId,
    pub kind: ChatFolderKind,
    /// `None` for built-in folders (`All`, `Unread`, `People`, `Groups`) so shells localize
    /// via `design/strings.json`; `Some(...)` for user-created custom folders.
    pub title: Option<String>,
    pub icon_emoji: Option<String>,
    pub position: u32,
    pub is_hidden: bool,
    pub shows_unread_count: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ChatFolderSummary {
    pub folder: ChatFolder,
    pub chat_count: u32,
    /// Unmuted non-archived chats with `unread_count > 0 || is_marked_unread`.
    pub unread_chat_count: u32,
    /// Muted non-archived chats with `unread_count > 0 || is_marked_unread`.
    pub muted_unread_chat_count: u32,
    /// Sum of `highlight_count` across unmuted non-archived chats in this folder.
    pub mention_count: u32,
}

/// Shared unread badge counts used identically by the rail badge, Dock/taskbar badge, and tray.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct BadgeSummary {
    pub unread_chats: u32,
    pub unread_messages: u32,
    pub mentions: u32,
}

/// Computes `BadgeSummary` from a list of cached conversations (excluding archived and muted
/// rooms, counting `is_marked_unread` as at least 1 unread chat and 1 unread message).
pub fn compute_badge_summary(rooms: &[RoomSummary]) -> BadgeSummary {
    let mut summary = BadgeSummary::default();
    for room in rooms {
        if room.is_archived || room.is_muted {
            continue;
        }
        let has_unread = room.unread_count > 0 || room.is_marked_unread;
        if has_unread {
            summary.unread_chats = summary.unread_chats.saturating_add(1);
            let msg_delta = if room.unread_count > 0 {
                room.unread_count
            } else {
                1
            };
            summary.unread_messages = summary.unread_messages.saturating_add(msg_delta);
        }
        summary.mentions = summary.mentions.saturating_add(room.highlight_count);
    }
    summary
}

/// Canonical media kind for a timeline item (eliminating per-shell MIME-prefix dispatch).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum MediaKind {
    None,
    Image,
    Video,
    Audio,
    VoiceNote,
    File,
}

impl MediaKind {
    pub fn from_content(content: &MessageContent) -> Self {
        match content {
            MessageContent::Image { .. } => Self::Image,
            MessageContent::Video { .. } => Self::Video,
            MessageContent::Audio {
                is_voice_note: true,
                ..
            } => Self::VoiceNote,
            MessageContent::Audio {
                is_voice_note: false,
                ..
            } => Self::Audio,
            MessageContent::File { .. } => Self::File,
            MessageContent::Text(_) | MessageContent::Call(_) | MessageContent::Redacted => {
                Self::None
            }
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::None => "",
            Self::Image => "image",
            Self::Video => "video",
            Self::Audio => "audio",
            Self::VoiceNote => "voice_note",
            Self::File => "file",
        }
    }
}

/// Shared timeline presentation flags computed in Rust so macOS, Qt, iOS, and Android
/// group consecutive messages identically.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct TimelinePresentation {
    pub is_grouped_with_previous: bool,
    pub starts_new_day_utc: bool,
}

/// Computes per-item grouping and UTC day-boundary flags for a chronologically ordered timeline.
pub fn compute_timeline_presentation(items: &[TimelineItem]) -> Vec<TimelinePresentation> {
    const MS_PER_DAY: i64 = 86_400_000;
    let mut out = Vec::with_capacity(items.len());
    for (idx, item) in items.iter().enumerate() {
        let day = item.timestamp_ms.div_euclid(MS_PER_DAY);
        if idx == 0 {
            out.push(TimelinePresentation {
                is_grouped_with_previous: false,
                starts_new_day_utc: true,
            });
            continue;
        }
        let prev = &items[idx - 1];
        let prev_day = prev.timestamp_ms.div_euclid(MS_PER_DAY);
        let starts_new_day_utc = day != prev_day;
        let within_window = item.timestamp_ms >= prev.timestamp_ms
            && (item.timestamp_ms - prev.timestamp_ms) <= TIMELINE_GROUPING_WINDOW_MS;
        let same_sender = prev.sender_id == item.sender_id;
        let neither_call = !matches!(prev.content, MessageContent::Call(_))
            && !matches!(item.content, MessageContent::Call(_));
        let no_reply_break = item.reply_to.is_none();
        let is_grouped_with_previous =
            !starts_new_day_utc && same_sender && within_window && neither_call && no_reply_break;
        out.push(TimelinePresentation {
            is_grouped_with_previous,
            starts_new_day_utc,
        });
    }
    out
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum QuickSwitcherKind {
    Chat,
    Folder,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QuickSwitcherItem {
    pub kind: QuickSwitcherKind,
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub icon_emoji: Option<String>,
    pub unread_count: u32,
    pub is_muted: bool,
    pub match_score: u32,
}

/// Pure, deterministic Quick Switcher (`⌘K` / `Ctrl+K`) ranking over cached rooms and folders.
pub fn rank_quick_switcher_items(
    query: &str,
    rooms: &[RoomSummary],
    folders: &[ChatFolderSummary],
    limit: usize,
) -> Vec<QuickSwitcherItem> {
    if limit == 0 {
        return Vec::new();
    }
    let needle = query.trim().to_lowercase();
    let mut scored: Vec<(u32, i64, QuickSwitcherItem)> = Vec::new();

    for room in rooms {
        if room.is_archived && needle.is_empty() {
            continue;
        }
        let title_lower = room.title.to_lowercase();
        let topic_lower = room.topic.as_deref().unwrap_or("").to_lowercase();
        let base_score = if needle.is_empty() {
            100
        } else if title_lower == needle {
            1_000
        } else if title_lower.starts_with(&needle) {
            800
        } else if title_lower
            .split_whitespace()
            .any(|word| word.starts_with(&needle))
        {
            650
        } else if title_lower.contains(&needle) {
            500
        } else if !topic_lower.is_empty() && topic_lower.contains(&needle) {
            300
        } else {
            continue;
        };

        let mut score: u32 = base_score;
        if room.is_pinned {
            score = score.saturating_add(40);
        }
        if !room.is_muted && (room.unread_count > 0 || room.is_marked_unread) {
            score = score.saturating_add(30);
        }
        if room.is_archived {
            score = score.saturating_sub(150);
        }

        scored.push((
            score,
            room.last_message_ts_ms.unwrap_or(0),
            QuickSwitcherItem {
                kind: QuickSwitcherKind::Chat,
                id: room.id.0.to_string(),
                title: room.title.clone(),
                subtitle: room.last_message_preview.clone(),
                avatar_mxc: room.avatar_mxc.clone(),
                avatar_monogram: room.avatar_monogram.clone(),
                avatar_color_index: room.avatar_color_index,
                icon_emoji: None,
                unread_count: room.unread_count,
                is_muted: room.is_muted,
                match_score: score,
            },
        ));
    }

    if !needle.is_empty() {
        for summary in folders {
            if summary.folder.is_hidden {
                continue;
            }
            let display_title =
                summary
                    .folder
                    .title
                    .clone()
                    .unwrap_or_else(|| match summary.folder.kind {
                        ChatFolderKind::All => "All".to_string(),
                        ChatFolderKind::Unread => "Unread".to_string(),
                        ChatFolderKind::People => "People".to_string(),
                        ChatFolderKind::Groups => "Groups".to_string(),
                        ChatFolderKind::Custom => summary.folder.id.0.clone(),
                    });
            let title_lower = display_title.to_lowercase();
            let base_score = if title_lower == needle {
                950
            } else if title_lower.starts_with(&needle) {
                750
            } else if title_lower.contains(&needle) {
                450
            } else {
                continue;
            };
            scored.push((
                base_score,
                i64::from(u32::MAX.saturating_sub(summary.folder.position)),
                QuickSwitcherItem {
                    kind: QuickSwitcherKind::Folder,
                    id: summary.folder.id.0.clone(),
                    title: display_title,
                    subtitle: Some(format!("{} chats", summary.chat_count)),
                    avatar_mxc: None,
                    avatar_monogram: String::new(),
                    avatar_color_index: 0,
                    icon_emoji: summary.folder.icon_emoji.clone(),
                    unread_count: summary.unread_chat_count,
                    is_muted: false,
                    match_score: base_score,
                },
            ));
        }
    }

    scored.sort_by(|a, b| {
        b.0.cmp(&a.0)
            .then_with(|| b.1.cmp(&a.1))
            .then_with(|| a.2.title.to_lowercase().cmp(&b.2.title.to_lowercase()))
    });
    scored
        .into_iter()
        .take(limit)
        .map(|(_, _, item)| item)
        .collect()
}

/// Returns `true` only when `title` is a genuine human-authored custom folder name — never empty,
/// never a raw UUID (dashed or 32-hex), and never an auto-generated `f_<uuid>` / `"F <uuid>"`
/// placeholder synthesized from a Matrix room tag by `fallback_folder_title_from_id`.
/// Human slug-named folders such as `id = "clients", title = "Clients"` return `true`.
pub fn is_human_custom_folder_title(id: &str, title: Option<&str>) -> bool {
    let Some(trimmed) = title.map(str::trim).filter(|s| !s.is_empty()) else {
        return false;
    };
    let looks_like_opaque_uuid = |s: &str| -> bool {
        let stripped = s
            .strip_prefix("f_")
            .or_else(|| s.strip_prefix("F_"))
            .or_else(|| s.strip_prefix("f "))
            .or_else(|| s.strip_prefix("F "))
            .or_else(|| s.strip_prefix("folder_"))
            .or_else(|| s.strip_prefix("Folder "))
            .unwrap_or(s);
        uuid::Uuid::parse_str(stripped).is_ok()
    };
    if looks_like_opaque_uuid(trimmed) {
        return false;
    }
    if looks_like_opaque_uuid(id.trim()) {
        let norm_id = id.trim().replace(['-', '_'], " ");
        if trimmed.eq_ignore_ascii_case(id.trim()) || trimmed.eq_ignore_ascii_case(&norm_id) {
            return false;
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{ActorId, MessageBody, MessageId, RoomCapabilities, RoomId, RoomKind, SendState};
    use uuid::Uuid;

    fn sample_room(title: &str, unread: u32, muted: bool, archived: bool) -> RoomSummary {
        RoomSummary {
            id: RoomId(Uuid::new_v4()),
            matrix_room_id: "!r:alkem.io".into(),
            kind: RoomKind::Direct,
            title: title.into(),
            topic: None,
            avatar_mxc: None,
            avatar_monogram: "TE".into(),
            avatar_color_index: 0,
            unread_count: unread,
            highlight_count: if unread > 0 { 1 } else { 0 },
            last_message_id: None,
            last_message_preview: Some("hello".into()),
            last_message_ts_ms: Some(1_000),
            typing_actors: Vec::new(),
            typing_names: Vec::new(),
            is_pinned: false,
            is_muted: muted,
            is_archived: archived,
            is_marked_unread: false,
            draft_text: None,
            peer_presence: None,
            fully_read_event_id: None,
            fully_read_up_to_ts_ms: None,
            peer_read_event_id: None,
            peer_read_up_to_ts_ms: None,
            direct_peer_id: None,
            is_virtual_contributor: false,
            active_call_id: None,
            active_call_participants: Vec::new(),
            active_call_memberships: Vec::new(),
            folder_ids: Vec::new(),
            context: None,
            capabilities: RoomCapabilities::default(),
        }
    }

    #[test]
    fn folder_tag_roundtrip_and_validation() {
        let custom = ChatFolderId("clients_2026".into());
        let tag = folder_tag_for_id(&custom).expect("valid custom folder tag");
        assert_eq!(tag, "u.alkemio.folder.clients_2026");
        assert_eq!(folder_id_from_tag(&tag), Some(custom));

        let mixed_and_long = ChatFolderId(format!("Clients_VIP-{}", "a".repeat(80)));
        assert!(ChatFolderId::is_valid_custom_id(&mixed_and_long.0));
        let long_tag = folder_tag_for_id(&mixed_and_long).expect("valid long/mixed custom id");
        assert_eq!(folder_id_from_tag(&long_tag), Some(mixed_and_long));

        assert!(folder_tag_for_id(&ChatFolderId("all".into())).is_none());
        assert!(folder_tag_for_id(&ChatFolderId("Bad Space!".into())).is_none());
        assert!(folder_id_from_tag("m.favourite").is_none());
        assert!(folder_id_from_tag("u.alkemio.folder.all").is_none());
    }

    #[test]
    fn badge_summary_excludes_muted_and_archived_and_counts_marked_unread() {
        let mut marked = sample_room("Marked", 0, false, false);
        marked.is_marked_unread = true;
        let rooms = vec![
            sample_room("Active", 3, false, false),
            sample_room("Muted", 5, true, false),
            sample_room("Archived", 4, false, true),
            marked,
        ];
        let badge = compute_badge_summary(&rooms);
        assert_eq!(
            badge,
            BadgeSummary {
                unread_chats: 2,
                unread_messages: 4,
                mentions: 1,
            }
        );
    }

    #[test]
    fn timeline_presentation_groups_within_five_minutes_and_breaks_across_days() {
        let sender = ActorId(Uuid::new_v4());
        let other = ActorId(Uuid::new_v4());
        let room = RoomId(Uuid::new_v4());
        let mk = |sender_id: ActorId, ts: i64| TimelineItem {
            id: MessageId(Uuid::new_v4()),
            matrix_event_id: "$e".into(),
            room_id: room,
            sender_id,
            sender_name: None,
            sender_avatar_mxc: None,
            sender_avatar_monogram: "A".into(),
            sender_avatar_color_index: 0,
            sender_is_virtual_contributor: false,
            timestamp_ms: ts,
            content: MessageContent::Text(MessageBody::plain("hi")),
            is_edited: false,
            reply_to: None,
            thread_root_id: None,
            thread_summary: None,
            reactions: Vec::new(),
            send_state: SendState::Sent,
            local_echo_id: None,
            server_ts_observed: true,
        };

        let day1 = 86_400_000 * 10;
        let items = vec![
            mk(sender, day1 + 1_000),
            mk(sender, day1 + 60_000),    // grouped
            mk(sender, day1 + 400_000),   // > 5 min gap
            mk(other, day1 + 405_000),    // different sender
            mk(other, day1 + 86_400_000), // next UTC day
        ];
        let pres = compute_timeline_presentation(&items);
        assert_eq!(
            pres[0],
            TimelinePresentation {
                is_grouped_with_previous: false,
                starts_new_day_utc: true
            }
        );
        assert_eq!(
            pres[1],
            TimelinePresentation {
                is_grouped_with_previous: true,
                starts_new_day_utc: false
            }
        );
        assert_eq!(
            pres[2],
            TimelinePresentation {
                is_grouped_with_previous: false,
                starts_new_day_utc: false
            }
        );
        assert_eq!(
            pres[3],
            TimelinePresentation {
                is_grouped_with_previous: false,
                starts_new_day_utc: false
            }
        );
        assert_eq!(
            pres[4],
            TimelinePresentation {
                is_grouped_with_previous: false,
                starts_new_day_utc: true
            }
        );
    }

    #[test]
    fn quick_switcher_ranks_exact_and_prefix_chats_and_folders() {
        let rooms = vec![
            sample_room("Design Team", 2, false, false),
            sample_room("Clients — Q1", 0, false, false),
        ];
        let folders = vec![ChatFolderSummary {
            folder: ChatFolder {
                id: ChatFolderId("clients".into()),
                kind: ChatFolderKind::Custom,
                title: Some("Clients".into()),
                icon_emoji: Some("💼".into()),
                position: 4,
                is_hidden: false,
                shows_unread_count: true,
            },
            chat_count: 3,
            unread_chat_count: 1,
            muted_unread_chat_count: 0,
            mention_count: 0,
        }];
        let results = rank_quick_switcher_items("clients", &rooms, &folders, 10);
        assert_eq!(results.len(), 2);
        assert_eq!(results[0].kind, QuickSwitcherKind::Folder);
        assert_eq!(results[0].title, "Clients");
        assert_eq!(results[1].kind, QuickSwitcherKind::Chat);
        assert_eq!(results[1].title, "Clients — Q1");
    }
}
