use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::ActorId;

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
