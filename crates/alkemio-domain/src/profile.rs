use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

use crate::{
    ActorId, InlineSpan, MediaKind, MessageBody, MessageId, RichBlock, RoomId, parse_message_blocks,
};

/// High-level Alkemio actor kind resolved via GraphQL (`node(id: UUID!)` / `updateActor`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ActorKind {
    User,
    Agent,
    Organization,
    Generic(String),
}

/// Alkemio AI agent specialization matching `server-go`'s `enum AgentKind`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum AgentKind {
    Vc,
    Assistant,
    Service,
    Bot,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActorLink {
    pub id: Uuid,
    pub role: String,
    pub uri: String,
    pub title: Option<String>,
    pub description: Option<String>,
    pub sort_order: i32,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ActorLocation {
    pub city: Option<String>,
    pub country: Option<String>,
    pub raw_text: Option<String>,
}

impl ActorLocation {
    pub fn display_string(&self) -> Option<String> {
        let parts: Vec<&str> = [self.city.as_deref(), self.country.as_deref()]
            .into_iter()
            .flatten()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .collect();
        if !parts.is_empty() {
            return Some(parts.join(", "));
        }
        self.raw_text
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ActorCapabilities {
    pub read: bool,
    pub update: bool,
    pub delete: bool,
    pub message: bool,
    pub invite: bool,
}

/// Lightweight Matrix/GraphQL profile observation cached in `alkemio-store` to hydrate
/// timeline senders, reply previews, and reaction tooltips without repeated network calls.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ObservedActorProfile {
    pub actor_id: ActorId,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
}

/// Rich Alkemio actor profile returned via native Alkemio GraphQL (ADR-0007).
///
/// Matrix Sliding Sync (`m.room.member`) stays lightweight (`displayName`, `avatarMxc`) for fast
/// list/timeline rendering, while full profile viewing and own-profile editing use GraphQL.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActorProfile {
    pub id: ActorId,
    /// `true` when this profile belongs to the currently signed-in actor.
    pub is_self: bool,
    pub actor_type: String,
    pub kind: ActorKind,
    pub handle: Option<String>,
    pub display_name: Option<String>,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub avatar_file_id: Option<Uuid>,
    /// Server-issued Matrix `avatar_url` (`mxc://<server_name>/<avatar_locator_id>`) fetched
    /// from `/_matrix/client/v3/profile/{userId}` so native shells download avatars by the exact
    /// media locator ID `server-go` resolves (which may differ from GraphQL `avatar_file_id`).
    pub avatar_mxc_uri: Option<String>,
    #[serde(default)]
    pub avatar_monogram: String,
    #[serde(default)]
    pub avatar_color_index: u8,
    pub location: Option<ActorLocation>,
    // User fields (`email` and `phone` are PII-gated by server-go `READ_USER_PII`)
    pub first_name: Option<String>,
    pub last_name: Option<String>,
    pub email: Option<String>,
    pub phone: Option<String>,
    pub skills: Vec<String>,
    pub keywords: Vec<String>,
    // Agent fields
    pub agent_kind: Option<AgentKind>,
    pub knowledge_description: Option<String>,
    // Organization fields
    pub legal_name: Option<String>,
    pub domain: Option<String>,
    pub website: Option<String>,
    pub contact_email: Option<String>,
    pub links: Vec<ActorLink>,
    pub can: ActorCapabilities,
}

/// Patch input for `Mutation.updateActor` (ADR-0007).
///
/// Only `Some(...)` fields are sent on the wire; `None` fields are omitted so untouched
/// attributes remain unchanged. Location editing is intentionally omitted because `server-go`
/// currently replaces the entire `location` JSON column (`COALESCE($5, location)`), which
/// would clobber extra fields such as address, postal code, or coordinates.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct UpdateActorProfileInput {
    pub display_name: Option<String>,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub handle: Option<String>,
    pub first_name: Option<String>,
    pub last_name: Option<String>,
    pub phone: Option<String>,
}

impl UpdateActorProfileInput {
    pub fn is_empty(&self) -> bool {
        self.display_name.is_none()
            && self.tagline.is_none()
            && self.description.is_none()
            && self.handle.is_none()
            && self.first_name.is_none()
            && self.last_name.is_none()
            && self.phone.is_none()
    }
}

/// Who can start a direct chat with this user on Alkemio (`core.user_contact` in `server-go`).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum UserContactPolicy {
    #[default]
    AnyRegistered,
    Nobody,
}

impl UserContactPolicy {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            Self::AnyRegistered => "any_registered",
            Self::Nobody => "nobody",
        }
    }

    pub fn from_wire_str(raw: &str) -> Option<Self> {
        match raw.trim() {
            "any_registered" => Some(Self::AnyRegistered),
            "nobody" => Some(Self::Nobody),
            _ => None,
        }
    }
}

/// Alkemio user profile visibility (`profile_visibility` inside `core.user_settings`).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum ProfileVisibility {
    Public,
    #[default]
    Registered,
    Members,
}

impl ProfileVisibility {
    pub fn as_wire_str(self) -> &'static str {
        match self {
            Self::Public => "public",
            Self::Registered => "registered",
            Self::Members => "members",
        }
    }

    pub fn from_wire_str(raw: &str) -> Option<Self> {
        match raw.trim() {
            "public" => Some(Self::Public),
            "registered" => Some(Self::Registered),
            "members" => Some(Self::Members),
            _ => None,
        }
    }
}

/// Server-backed Alkemio account contactability & privacy settings (`core.user_contact`,
/// `core.email_contact`, and visibility fields inside `core.user_settings`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct AccountPrivacySettings {
    /// Who can start a chat with you (`core.user_contact`: `"any_registered"` | `"nobody"`).
    pub chat_contact: UserContactPolicy,
    /// Whether others can reach you via Alkemio's email contact form (`core.email_contact`).
    pub allow_email_contact: bool,
    /// Who can view your Alkemio profile (`core.user_settings.profile_visibility`).
    pub profile_visibility: ProfileVisibility,
    /// Whether your contribution roles are shown publicly (`core.user_settings.contribution_roles_publicly_visible`).
    pub show_contribution_roles_publicly: bool,
}

impl Default for AccountPrivacySettings {
    fn default() -> Self {
        Self {
            chat_contact: UserContactPolicy::AnyRegistered,
            allow_email_contact: false,
            profile_visibility: ProfileVisibility::Registered,
            show_contribution_roles_publicly: true,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SharedContentKind {
    Media,
    Files,
    Links,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SharedContentCounts {
    pub media_count: u32,
    pub files_count: u32,
    pub links_count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SharedContentItem {
    pub message_id: MessageId,
    pub room_id: RoomId,
    pub sender_id: ActorId,
    pub sender_name: Option<String>,
    pub timestamp_ms: i64,
    pub kind: SharedContentKind,
    pub media_kind: MediaKind,
    pub mxc_uri: Option<String>,
    pub mime_type: Option<String>,
    pub filename: Option<String>,
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub size_bytes: Option<u64>,
    pub duration_ms: Option<u64>,
    pub is_voice_note: bool,
    pub url: Option<String>,
    pub url_domain: Option<String>,
    pub text_snippet: Option<String>,
}

/// Extracts deduplicated external `http://` / `https://` links from a message body (excluding
/// `matrix.to` mention pills), returning `(url, host_domain)` pairs in appearance order.
pub fn extract_shared_links(body: &MessageBody) -> Vec<(String, String)> {
    fn collect_spans(spans: &[InlineSpan], out: &mut Vec<(String, String)>) {
        for span in spans {
            let raw_url = match span {
                InlineSpan::Link { url, .. } | InlineSpan::StyledLink { url, .. } => url.as_str(),
                _ => continue,
            };
            let Ok(parsed) = Url::parse(raw_url.trim()) else {
                continue;
            };
            if !matches!(parsed.scheme(), "https" | "http") {
                continue;
            }
            let Some(host) = parsed.host_str() else {
                continue;
            };
            if host.eq_ignore_ascii_case("matrix.to") {
                continue;
            }
            let normalized = parsed.to_string();
            if !out.iter().any(|(existing, _)| existing == &normalized) {
                out.push((normalized, host.to_ascii_lowercase()));
            }
        }
    }

    let mut links = Vec::new();
    for block in parse_message_blocks(body) {
        match block {
            RichBlock::Paragraph { spans } | RichBlock::Quote { spans } => {
                collect_spans(&spans, &mut links);
            }
            RichBlock::BulletList { items } | RichBlock::OrderedList { items, .. } => {
                for spans in items {
                    collect_spans(&spans, &mut links);
                }
            }
            RichBlock::CodeBlock { .. } => {}
        }
    }
    links
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extract_shared_links_filters_matrix_mentions_and_deduplicates() {
        let body = MessageBody {
            plain: "See https://alkem.io/hub/climate and https://alkem.io/hub/climate plus https://example.org/docs".into(),
            html: Some(
                r#"<a href="https://matrix.to/#/@00000000-0000-0000-0000-000000000001:alkem.io">@Maya</a> check <a href="https://alkem.io/hub/climate">Climate</a> and <a href="https://example.org/docs">Docs</a>"#.into(),
            ),
            mentions: Default::default(),
        };
        let links = extract_shared_links(&body);
        assert_eq!(
            links,
            vec![
                (
                    "https://alkem.io/hub/climate".to_string(),
                    "alkem.io".to_string()
                ),
                (
                    "https://example.org/docs".to_string(),
                    "example.org".to_string()
                ),
            ]
        );
    }
}
