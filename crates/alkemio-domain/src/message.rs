use serde::{Deserialize, Serialize};

use crate::{ActorId, MessageId, RoomId};

/// Structured mentions placeholder aligned with `alkem-io/server-go#232`.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct Mentions {
    pub user_ids: Vec<ActorId>,
    pub room: bool,
}

/// Exact UTF-8 byte range `[start_byte..end_byte)` in a message's plain text bound to a specific
/// mentioned actor (captured from the composer's occurrence bindings).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MentionSpan {
    pub start_byte: usize,
    pub end_byte: usize,
    pub actor_id: ActorId,
}

/// Exact UTF-8 byte range `[start_byte..end_byte)` in a message's plain text bound to a preserved
/// non-mention hyperlink URL (e.g. a `matrix.to` profile link not in `m.mentions.user_ids`, or an
/// existing HTML `<a href>` preserved across an edit without promoting it into a mention).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PreservedLinkSpan {
    pub start_byte: usize,
    pub end_byte: usize,
    pub url: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageBody {
    pub plain: String,
    pub html: Option<String>,
    pub mentions: Mentions,
}

impl MessageBody {
    pub fn plain(text: impl Into<String>) -> Self {
        Self {
            plain: text.into(),
            html: None,
            mentions: Mentions::default(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MediaAttachment {
    pub mxc_uri: String,
    pub filename: Option<String>,
    pub mime_type: Option<String>,
    pub size_bytes: Option<u64>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub duration_ms: Option<u64>,
    pub thumbnail_mxc_uri: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum MessageContent {
    Text(MessageBody),
    Image {
        caption: Option<MessageBody>,
        media: MediaAttachment,
    },
    File {
        caption: Option<MessageBody>,
        media: MediaAttachment,
    },
    Audio {
        caption: Option<MessageBody>,
        media: MediaAttachment,
        is_voice_note: bool,
    },
    Video {
        caption: Option<MessageBody>,
        media: MediaAttachment,
    },
    Call(CallSummary),
    Redacted,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CallSummary {
    pub call_id: String,
    pub active_participants: Vec<ActorId>,
    #[serde(default)]
    pub is_video: Option<bool>,
}

impl CallSummary {
    pub fn display_text(&self) -> &'static str {
        match self.is_video {
            Some(true) => "Started a video call",
            Some(false) => "Started a voice call",
            None => "Started a call",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReplyPreview {
    pub target_message_id: MessageId,
    pub sender_id: ActorId,
    pub sender_name: Option<String>,
    pub snippet: String,
    /// When the reply starts with a Markdown blockquote (`> ...`) quoting an excerpt of the
    /// replied-to message, holds that excerpt so UI shells render ONE unified Telegram-style
    /// quote-reply card instead of duplicating the full message AND a second quote card.
    #[serde(default)]
    pub quoted_excerpt: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ThreadSummary {
    pub reply_count: u32,
    pub latest_reply_id: Option<MessageId>,
    pub latest_reply_ts_ms: Option<i64>,
    pub has_unread: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReactionGroup {
    pub key: String,
    pub count: u32,
    pub reacted_by_me: bool,
    pub my_reaction_event_id: Option<MessageId>,
    /// Up to 3 display names (e.g. `"You"`, `"Maya Lin"`, `"Liam Patel"`) hydrated from
    /// cached reaction sender observations so hover tooltips render instantly without a fetch.
    #[serde(default)]
    pub preview_senders: Vec<String>,
}

/// Observed reaction sender metadata persisted locally so `ReactionGroup.preview_senders`
/// can hydrate instant hover tooltips from live sync, `toggle_reaction`, and `/relations`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObservedReactionSender {
    pub room_id: RoomId,
    pub target_event_id: MessageId,
    pub emoji_key: String,
    pub reaction_event_id: MessageId,
    pub sender_id: ActorId,
    pub timestamp_ms: i64,
}

/// Individual reaction event returned by `GET /relations/{event}/m.annotation/m.reaction`
/// enriched with cached actor profile metadata so native UI shells can render "who reacted".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ReactionSender {
    pub emoji_key: String,
    pub actor_id: ActorId,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    #[serde(default)]
    pub avatar_monogram: String,
    #[serde(default)]
    pub avatar_color_index: u8,
    pub event_id: MessageId,
    pub timestamp_ms: i64,
}

/// Per-peer main-timeline `m.read` receipt observed via Sliding Sync `extensions.receipts`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObservedPeerRead {
    pub actor_id: ActorId,
    pub event_id: MessageId,
    /// Matrix receipt timestamp (`receipt.ts`, epoch ms) when the peer read the message, if provided.
    pub read_at_ms: Option<i64>,
}

/// Individual group/DM reader returned by `list_message_readers(room_id, message_id)`
/// from local SQLite (zero network calls), enriched with cached `ActorProfile` metadata.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MessageReader {
    pub actor_id: ActorId,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    #[serde(default)]
    pub avatar_monogram: String,
    #[serde(default)]
    pub avatar_color_index: u8,
    /// Matrix receipt timestamp (`m.read` `ts`, epoch ms) when this member read up to or past
    /// the target message, if supplied by the server.
    pub read_at_ms: Option<i64>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SendState {
    LocalEcho,
    Sent,
    Failed,
}

fn default_server_ts_observed() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TimelineItem {
    pub id: MessageId,
    pub matrix_event_id: String,
    pub room_id: RoomId,
    pub sender_id: ActorId,
    pub sender_name: Option<String>,
    pub sender_avatar_mxc: Option<String>,
    #[serde(default)]
    pub sender_avatar_monogram: String,
    #[serde(default)]
    pub sender_avatar_color_index: u8,
    #[serde(default)]
    pub sender_is_virtual_contributor: bool,
    pub timestamp_ms: i64,
    pub content: MessageContent,
    pub is_edited: bool,
    pub reply_to: Option<ReplyPreview>,
    pub thread_root_id: Option<MessageId>,
    pub thread_summary: Option<ThreadSummary>,
    pub reactions: Vec<ReactionGroup>,
    pub send_state: SendState,
    /// Original local-echo `MessageId` replaced when an outbox send was confirmed by the server.
    /// Preserved across subsequent server syncs/edits so thin UI shells can match confirmed rows
    /// to their local echo by exact identity rather than position/count heuristics.
    #[serde(default)]
    pub local_echo_id: Option<MessageId>,
    /// True iff `timestamp_ms` came from an authoritative server `origin_server_ts` (false for
    /// local echoes, failed echoes, and outbox-promoted rows awaiting server sync confirmation).
    #[serde(default = "default_server_ts_observed")]
    pub server_ts_observed: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SearchHit {
    pub room_id: RoomId,
    pub message: TimelineItem,
    pub rank: f32,
    pub events_before: Vec<TimelineItem>,
    pub events_after: Vec<TimelineItem>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TimelinePage {
    pub items: Vec<TimelineItem>,
    pub next_batch: Option<String>,
    /// Main-timeline (non-thread-reply) message IDs persisted into local storage by this page
    /// fetch, including cross-page edit targets resolved out-of-band even when `items` is empty.
    #[serde(default)]
    pub persisted_main_item_ids: Vec<MessageId>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SearchResults {
    pub hits: Vec<SearchHit>,
    pub approximate_count: u64,
    pub next_batch: Option<String>,
}
