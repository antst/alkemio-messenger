use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{ActorId, MessageBody, MessageId, RoomId};

/// Per-room composer draft persisted in local SQLite (Telegram-style red `Draft:` indicator).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Draft {
    pub room_id: RoomId,
    pub text: String,
    pub reply_to_message_id: Option<MessageId>,
    pub thread_root_id: Option<MessageId>,
    pub editing_message_id: Option<MessageId>,
    pub updated_at_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum OutboxState {
    Pending,
    Sending,
    Failed,
}

/// Payload variants queued in the persistent optimistic send outbox.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum OutboxPayload {
    Text {
        body: MessageBody,
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
    },
    Edit {
        target_message_id: MessageId,
        new_body: MessageBody,
    },
    Reaction {
        target_message_id: MessageId,
        key: String,
    },
    Redaction {
        target_message_id: MessageId,
        reason: Option<String>,
    },
    Media {
        local_path: String,
        filename: String,
        mime_type: String,
        caption: Option<MessageBody>,
        is_voice_note: bool,
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
        /// Populated once the upload completes so retries reuse the same MXC URI
        /// under the original Matrix `txn_id`.
        #[serde(default)]
        uploaded_mxc: Option<String>,
        #[serde(default)]
        uploaded_size: Option<u64>,
    },
}

/// Persistent outbox item keyed by `txn_id` (maps directly to `server-go`'s `dedupe_key`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct OutboxItem {
    pub txn_id: Uuid,
    pub room_id: RoomId,
    pub local_echo_id: MessageId,
    pub payload: OutboxPayload,
    pub state: OutboxState,
    pub attempts: u32,
    pub last_error: Option<String>,
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum RoomMemberRole {
    Admin,
    Moderator,
    Member,
    ReadOnly,
}

impl RoomMemberRole {
    /// Maps `alkem-io/server-go`'s computed Matrix power levels:
    /// 100 -> Admin (`GRANT`), 50 -> Moderator (`DELETE_MESSAGE`), 0 -> Member, -1 -> ReadOnly.
    pub fn from_power_level(level: i64) -> Self {
        if level >= 100 {
            Self::Admin
        } else if level >= 50 {
            Self::Moderator
        } else if level >= 0 {
            Self::Member
        } else {
            Self::ReadOnly
        }
    }

    pub fn to_power_level(self) -> i64 {
        match self {
            Self::Admin => 100,
            Self::Moderator => 50,
            Self::Member => 0,
            Self::ReadOnly => -1,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoomMember {
    pub actor_id: ActorId,
    pub matrix_user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    #[serde(default)]
    pub avatar_monogram: String,
    #[serde(default)]
    pub avatar_color_index: u8,
    pub role: RoomMemberRole,
    pub presence: crate::PresenceState,
    #[serde(default)]
    pub is_virtual_contributor: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UserDirectoryEntry {
    pub actor_id: ActorId,
    pub matrix_user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    #[serde(default)]
    pub avatar_monogram: String,
    #[serde(default)]
    pub avatar_color_index: u8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum MediaVariant {
    Original,
    Thumbnail { width: u32, height: u32 },
}

impl MediaVariant {
    pub fn cache_key_suffix(self) -> String {
        match self {
            Self::Original => "orig".to_string(),
            Self::Thumbnail { width, height } => format!("thumb_{width}x{height}"),
        }
    }
}

/// LiveKit join parameters produced by `alkemio-matrix` MatrixRTC (`MSC4143` + `lk-jwt-service`)
/// and handed to the native LiveKit SDK (Swift on Apple, Kotlin on Android).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LiveKitJoinCredentials {
    pub room_id: RoomId,
    pub call_id: String,
    pub livekit_url: String,
    pub jwt: String,
    pub delayed_leave_id: Option<String>,
    pub member_state_key: String,
    /// Server-assigned Matrix event ID of the published `org.matrix.msc3401.call.member`
    /// state event (`$...`), referenced via `m.relates_to` (`m.reference`) on outgoing
    /// MSC4075 call ring notifications for MatrixRTC interoperability.
    #[serde(default)]
    pub member_event_id: Option<String>,
    /// Unique token identifying this specific `join_call` attempt so stale join rollbacks
    /// can leave ONLY their own attempt without tearing down a newer replacement join.
    #[serde(default)]
    pub join_token: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CallParticipant {
    pub actor_id: ActorId,
    pub device_id: String,
    pub display_name: Option<String>,
    pub joined_at_ms: i64,
}

/// Live incoming call ring received via `org.matrix.msc4075.rtc.notification` /
/// `org.matrix.msc4075.call.notify` / `m.call.notify`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct IncomingCall {
    pub room_id: RoomId,
    pub caller_id: ActorId,
    pub caller_name: Option<String>,
    pub call_id: String,
    pub is_video: bool,
    pub event_id: MessageId,
    pub timestamp_ms: i64,
    /// Absolute Unix epoch timestamp (ms) at which this ring expires (`base_ts + lifetime`).
    pub expires_at_ms: i64,
    /// Matrix event ID (`$...`) referenced by `m.relates_to` (`rel_type: "m.reference"`)
    /// pointing to the caller's `org.matrix.msc3401.call.member` state event, when present.
    #[serde(default)]
    pub member_event_id: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SyncStatus {
    Idle,
    Connecting,
    Syncing,
    Backoff { retry_in_ms: u64 },
    Disconnected,
}

/// Safe OpenGraph / HTML metadata preview unfurled client-side for an HTTP(S) URL.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct UrlPreview {
    pub url: String,
    pub canonical_url: String,
    pub site_name: Option<String>,
    pub title: Option<String>,
    pub description: Option<String>,
    /// Source `og:image` / `twitter:image` URL extracted from HTML for pinned Rust download;
    /// NEVER exposed directly to native UI loaders across FFI.
    pub image_url: Option<String>,
    /// Local cached thumbnail file path downloaded through Rust's pinned, redirect-checked
    /// SSRF-safe fetcher into `media_cache` (exposed across FFI).
    #[serde(default)]
    pub image_local_path: Option<String>,
    pub fetched_at_ms: i64,
}

/// Scoped view of a multi-level Alkemio Space/Subspace/Forum hierarchy node,
/// powering the zero-clutter drill-down sidebar described in `docs/UI-CONCEPT.md`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HierarchyScope {
    pub current: Option<crate::HierarchyNode>,
    pub breadcrumb: Vec<crate::BreadcrumbItem>,
    pub direct_rooms: Vec<crate::RoomSummary>,
    pub child_subspaces: Vec<crate::HierarchyNode>,
    pub child_forums: Vec<crate::HierarchyNode>,
}
