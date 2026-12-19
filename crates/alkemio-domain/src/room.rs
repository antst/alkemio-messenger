use serde::{Deserialize, Serialize};

use crate::{ActorId, ChatFolderId, MessageId, RoomContext, RoomId};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum RoomKind {
    Direct,
    Group,
    Updates,
    Comments,
    Discussion,
}

impl RoomKind {
    /// MVP scope includes Direct and Group conversations; content rooms are
    /// modeled now and surfaced when the Spaces/Forums hierarchy UI is enabled.
    pub fn is_conversation(self) -> bool {
        matches!(self, Self::Direct | Self::Group)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum PresenceState {
    Online,
    Unavailable,
    Offline,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct RoomCapabilities {
    pub can_send_message: bool,
    pub can_react: bool,
    pub can_delete_any: bool,
    pub can_invite: bool,
    pub can_kick_ban: bool,
    pub can_edit_info: bool,
    #[serde(default)]
    pub can_manage_roles: bool,
    pub can_reset_conversation: bool,
}

/// One active `org.matrix.msc3401.call.member` entry in a room, tying the participating actor,
/// the state event's Matrix `event_id` (`$...`), and its `call_id` together so incoming rings
/// validate all three atomically against a single membership record.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActiveCallMembership {
    pub actor_id: ActorId,
    pub event_id: Option<String>,
    pub call_id: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoomSummary {
    pub id: RoomId,
    pub matrix_room_id: String,
    pub kind: RoomKind,
    pub title: String,
    pub topic: Option<String>,
    pub avatar_mxc: Option<String>,
    /// Rust-computed fallback monogram when `avatar_mxc` is absent (1–2 letters for DMs/named
    /// rooms; up to 3 letters from hero first names for unnamed dynamic groups).
    #[serde(default)]
    pub avatar_monogram: String,
    /// Deterministic palette slot (`0..AVATAR_PALETTE_SIZE`) derived from `id`.
    #[serde(default)]
    pub avatar_color_index: u8,
    pub unread_count: u32,
    pub highlight_count: u32,
    pub last_message_id: Option<MessageId>,
    pub last_message_preview: Option<String>,
    pub last_message_ts_ms: Option<i64>,
    pub typing_actors: Vec<ActorId>,
    /// Resolved display names for `typing_actors` hydrated from `actor_profiles` so UI shells
    /// render `"Maya is typing…"` without per-shell actor lookups.
    #[serde(default)]
    pub typing_names: Vec<String>,
    pub is_pinned: bool,
    pub is_muted: bool,
    pub is_archived: bool,
    /// Local user-initiated "Mark as Unread" badge (persisted in `alkemio-store` until
    /// `alkem-io/server-go` supports room-scoped `m.marked_unread` account data).
    #[serde(default)]
    pub is_marked_unread: bool,
    pub draft_text: Option<String>,
    pub peer_presence: Option<PresenceState>,
    /// My own `m.fully_read` marker event ID (drives Telegram-exact "Unread Messages" divider
    /// and instant upper-third chat-open positioning).
    #[serde(default)]
    pub fully_read_event_id: Option<MessageId>,
    /// Resolved timestamp (ms) of `fully_read_event_id` (from cached `messages` or
    /// `room_event_timestamps`, so even redacted or unwindowed read markers position the
    /// "Unread Messages" divider deterministically).
    #[serde(default)]
    pub fully_read_up_to_ts_ms: Option<i64>,
    /// Latest main-timeline event ID with a public `m.read` receipt from any peer
    /// (`user_id != my_actor_id`), driving Telegram `✓✓` read checkmarks on outgoing messages.
    #[serde(default)]
    pub peer_read_event_id: Option<MessageId>,
    /// Timestamp (ms) of the latest cached main-timeline message read by any peer
    /// (`<= peer_read_up_to_ts_ms` on sent outgoing messages -> `✓✓` Read).
    #[serde(default)]
    pub peer_read_up_to_ts_ms: Option<i64>,
    /// For `RoomKind::Direct`, the counterpart participant's `ActorId` (populated from
    /// Sliding Sync `heroes` so clients can open profiles and identify Virtual Contributors
    /// without waiting for a separate `/joined_members` round trip).
    #[serde(default)]
    pub direct_peer_id: Option<ActorId>,
    /// True when this is a direct conversation with a Virtual Contributor AI agent.
    #[serde(default)]
    pub is_virtual_contributor: bool,
    /// Active MatrixRTC (`org.matrix.msc3401.call.member`) call identifier in this room, if any.
    #[serde(default)]
    pub active_call_id: Option<String>,
    /// Deduplicated actor IDs currently joined to an active call in this room.
    #[serde(default)]
    pub active_call_participants: Vec<ActorId>,
    /// Active `org.matrix.msc3401.call.member` records in this room, each binding its
    /// `actor_id`, state `event_id`, and `call_id` together for strict incoming-ring validation.
    #[serde(default)]
    pub active_call_memberships: Vec<ActiveCallMembership>,
    /// Custom chat folder IDs this room currently belongs to (`u.alkemio.folder.<id>` tags +
    /// local pending membership operations).
    #[serde(default)]
    pub folder_ids: Vec<ChatFolderId>,
    pub context: Option<RoomContext>,
    pub capabilities: RoomCapabilities,
}
