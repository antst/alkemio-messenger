use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{ChatFolderId, RoomId};

/// Multi-level Alkemio container types projected above rooms.
/// Present in the domain model from Day 1 so UI navigation trees and breadcrumbs
/// support `Space -> Subspace -> Forum / ForumCategory -> Room` without refactoring.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum ContainerKind {
    Space,
    Subspace,
    Forum,
    ForumCategory,
    KnowledgeBase,
}

/// A single entry in the breadcrumb path for a room nested inside Alkemio's entity tree.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct BreadcrumbItem {
    pub entity_id: Uuid,
    pub kind: ContainerKind,
    pub title: String,
}

/// Context linking a room back to its owning Alkemio Space / Forum hierarchy
/// (populated from `io.alkemio.room_context` + `m.space.parent` + GraphQL enrichment).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoomContext {
    pub owning_space_id: Uuid,
    pub breadcrumb: Vec<BreadcrumbItem>,
}

/// Tree node powering multi-level sidebar navigation (Spaces -> Subspaces -> Forums -> Rooms).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HierarchyNode {
    pub id: Uuid,
    pub parent_id: Option<Uuid>,
    pub kind: ContainerKind,
    pub title: String,
    pub avatar_mxc: Option<String>,
    pub unread_count: u32,
    pub mention_count: u32,
    pub child_container_ids: Vec<Uuid>,
    pub child_room_ids: Vec<RoomId>,
}

/// Telegram-style chat filters for the Chats navigation section.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ChatFilter {
    All,
    Unread,
    Direct,
    Groups,
    Folder { id: ChatFolderId },
}

/// Top-level navigation rail / tab-bar sections.
/// MVP enables `Chats`; `Spaces` (multi-level Space/Forum hierarchy), `Activity`
/// (separate activity log), `Calls`, and `Calendar` plug into the same rail.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum NavSection {
    Chats(ChatFilter),
    Spaces,
    Space { root_space_id: Uuid },
    Activity,
    Calls,
    Calendar,
}
