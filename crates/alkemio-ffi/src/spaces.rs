// SPDX-License-Identifier: EUPL-1.2

use alkemio_domain::{
    ContinueWorkingItem, DocumentId, EventContentView, GalleryImageView, JoiningSpacePreview,
    LinkContentView, MessageId, PollContentView, PollOptionItem, PollStatus, PostCan,
    PostContentKind, PostItem, PostOrder, PostPage, PostRoomRef, PostStatus, RoomId, RoomKind,
    RoomMessageContextPage, SpaceActivityItem, SpaceActivityPage, SpaceActorSummary, SpaceAudience,
    SpaceCan, SpaceDetail, SpaceDocumentSummary, SpaceDocumentType, SpaceKind, SpaceLensState,
    SpaceMemberItem, SpaceMemberPage, SpaceMembershipStatus, SpaceMembershipSummary, SpaceStage,
    SpaceStatus, SpaceSummary, WopiDocumentSession, WorkObjectKind,
};

use crate::{AlkemioClient, FfiError, FfiRoomKind, FfiTimelineItem, parse_uuid};

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpaceKind {
    Space,
    KnowledgeBase,
    Pack,
    Homepage,
    Forum,
}

impl From<SpaceKind> for FfiSpaceKind {
    fn from(k: SpaceKind) -> Self {
        match k {
            SpaceKind::Space => Self::Space,
            SpaceKind::KnowledgeBase => Self::KnowledgeBase,
            SpaceKind::Pack => Self::Pack,
            SpaceKind::Homepage => Self::Homepage,
            SpaceKind::Forum => Self::Forum,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpaceStatus {
    Active,
    Demo,
    Archived,
    Inactive,
}

impl From<SpaceStatus> for FfiSpaceStatus {
    fn from(s: SpaceStatus) -> Self {
        match s {
            SpaceStatus::Active => Self::Active,
            SpaceStatus::Demo => Self::Demo,
            SpaceStatus::Archived => Self::Archived,
            SpaceStatus::Inactive => Self::Inactive,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpaceAudience {
    Public,
    Registered,
    Restricted,
}

impl From<SpaceAudience> for FfiSpaceAudience {
    fn from(a: SpaceAudience) -> Self {
        match a {
            SpaceAudience::Public => Self::Public,
            SpaceAudience::Registered => Self::Registered,
            SpaceAudience::Restricted => Self::Restricted,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpaceMembershipStatus {
    None,
    Member,
    Invited,
    Applied,
}

impl From<SpaceMembershipStatus> for FfiSpaceMembershipStatus {
    fn from(s: SpaceMembershipStatus) -> Self {
        match s {
            SpaceMembershipStatus::None => Self::None,
            SpaceMembershipStatus::Member => Self::Member,
            SpaceMembershipStatus::Invited => Self::Invited,
            SpaceMembershipStatus::Applied => Self::Applied,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceCan {
    pub read: bool,
    pub update: bool,
    pub create_post: bool,
    pub create_event: bool,
    pub create_document: bool,
    pub invite: bool,
    pub read_activity: bool,
    pub join: bool,
    pub apply: bool,
}

impl From<SpaceCan> for FfiSpaceCan {
    fn from(c: SpaceCan) -> Self {
        Self {
            read: c.read,
            update: c.update,
            create_post: c.create_post,
            create_event: c.create_event,
            create_document: c.create_document,
            invite: c.invite,
            read_activity: c.read_activity,
            join: c.join,
            apply: c.apply,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceStage {
    pub id: String,
    pub name: String,
    pub description: Option<String>,
    pub sort_order: i32,
    pub is_current: bool,
    pub is_hidden: bool,
}

impl From<SpaceStage> for FfiSpaceStage {
    fn from(s: SpaceStage) -> Self {
        Self {
            id: s.id.to_string(),
            name: s.name,
            description: s.description,
            sort_order: s.sort_order,
            is_current: s.is_current,
            is_hidden: s.is_hidden,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiJoiningSpacePreview {
    pub display_name: String,
    pub url: String,
}

impl From<JoiningSpacePreview> for FfiJoiningSpacePreview {
    fn from(j: JoiningSpacePreview) -> Self {
        Self {
            display_name: j.display_name,
            url: j.url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceMembershipSummary {
    pub status: Option<FfiSpaceMembershipStatus>,
    pub roles: Vec<String>,
    pub request_id: Option<String>,
    pub request_available_events: Vec<String>,
    pub would_join: Vec<FfiJoiningSpacePreview>,
}

impl From<SpaceMembershipSummary> for FfiSpaceMembershipSummary {
    fn from(m: SpaceMembershipSummary) -> Self {
        Self {
            status: m.status.map(Into::into),
            roles: m.roles,
            request_id: m.request_id.map(|id| id.to_string()),
            request_available_events: m.request_available_events,
            would_join: m.would_join.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceActorSummary {
    pub id: String,
    pub display_name: String,
    pub handle: Option<String>,
    pub actor_type: String,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
}

impl From<SpaceActorSummary> for FfiSpaceActorSummary {
    fn from(a: SpaceActorSummary) -> Self {
        Self {
            id: a.id.to_string(),
            display_name: a.display_name,
            handle: a.handle,
            actor_type: a.actor_type,
            avatar_mxc: a.avatar_mxc,
            avatar_monogram: a.avatar_monogram,
            avatar_color_index: a.avatar_color_index,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceSummary {
    pub id: String,
    pub parent_id: Option<String>,
    pub parent_title: Option<String>,
    pub handle: String,
    pub display_name: String,
    pub tagline: Option<String>,
    pub url: Option<String>,
    pub kind: FfiSpaceKind,
    pub status: FfiSpaceStatus,
    pub depth: u32,
    pub audience: Option<FfiSpaceAudience>,
    pub member_count: Option<u32>,
    pub current_stage_name: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub is_pinned_local: bool,
    pub last_participated_at_ms: Option<i64>,
}

impl From<SpaceSummary> for FfiSpaceSummary {
    fn from(s: SpaceSummary) -> Self {
        Self {
            id: s.id.to_string(),
            parent_id: s.parent_id.map(|id| id.to_string()),
            parent_title: s.parent_title,
            handle: s.handle,
            display_name: s.display_name,
            tagline: s.tagline,
            url: s.url,
            kind: s.kind.into(),
            status: s.status.into(),
            depth: s.depth,
            audience: s.audience.map(Into::into),
            member_count: s.member_count,
            current_stage_name: s.current_stage_name,
            avatar_monogram: s.avatar_monogram,
            avatar_color_index: s.avatar_color_index,
            is_pinned_local: s.is_pinned_local,
            last_participated_at_ms: s.last_participated_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceDetail {
    pub summary: FfiSpaceSummary,
    pub description: Option<String>,
    pub tags: Vec<String>,
    pub stages: Vec<FfiSpaceStage>,
    pub current_stage_id: Option<String>,
    pub subspaces: Vec<FfiSpaceSummary>,
    pub leads: Vec<FfiSpaceActorSummary>,
    pub host: Option<FfiSpaceActorSummary>,
    pub video_call_url: Option<String>,
    pub updates_room_id: Option<String>,
    pub membership: FfiSpaceMembershipSummary,
    pub can: FfiSpaceCan,
}

impl From<SpaceDetail> for FfiSpaceDetail {
    fn from(d: SpaceDetail) -> Self {
        Self {
            summary: d.summary.into(),
            description: d.description,
            tags: d.tags,
            stages: d.stages.into_iter().map(Into::into).collect(),
            current_stage_id: d.current_stage_id.map(|id| id.to_string()),
            subspaces: d.subspaces.into_iter().map(Into::into).collect(),
            leads: d.leads.into_iter().map(Into::into).collect(),
            host: d.host.map(Into::into),
            video_call_url: d.video_call_url,
            updates_room_id: d.updates_room_id.map(|r| r.0.to_string()),
            membership: d.membership.into(),
            can: d.can.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPostStatus {
    Draft,
    Published,
    Archived,
}

impl From<PostStatus> for FfiPostStatus {
    fn from(s: PostStatus) -> Self {
        match s {
            PostStatus::Draft => Self::Draft,
            PostStatus::Published => Self::Published,
            PostStatus::Archived => Self::Archived,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPostOrder {
    Manual,
    Newest,
    Oldest,
    MostActive,
}

impl From<FfiPostOrder> for PostOrder {
    fn from(o: FfiPostOrder) -> Self {
        match o {
            FfiPostOrder::Manual => Self::Manual,
            FfiPostOrder::Newest => Self::Newest,
            FfiPostOrder::Oldest => Self::Oldest,
            FfiPostOrder::MostActive => Self::MostActive,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPostContentKind {
    Text,
    Document,
    Cta,
    Gallery,
    Poll,
    Event,
    Contributors,
    Spaces,
    Form,
    FormResponse,
    TaskBoard,
    Unknown,
}

impl From<PostContentKind> for FfiPostContentKind {
    fn from(k: PostContentKind) -> Self {
        match k {
            PostContentKind::Text => Self::Text,
            PostContentKind::Document => Self::Document,
            PostContentKind::Cta => Self::Cta,
            PostContentKind::Gallery => Self::Gallery,
            PostContentKind::Poll => Self::Poll,
            PostContentKind::Event => Self::Event,
            PostContentKind::Contributors => Self::Contributors,
            PostContentKind::Spaces => Self::Spaces,
            PostContentKind::Form => Self::Form,
            PostContentKind::FormResponse => Self::FormResponse,
            PostContentKind::TaskBoard => Self::TaskBoard,
            PostContentKind::Unknown => Self::Unknown,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSpaceDocumentType {
    Memo,
    Whiteboard,
    OfficeText,
    OfficeSheet,
    OfficeSlides,
    OfficeDrawing,
    Pdf,
    Other,
}

impl From<SpaceDocumentType> for FfiSpaceDocumentType {
    fn from(t: SpaceDocumentType) -> Self {
        match t {
            SpaceDocumentType::Memo => Self::Memo,
            SpaceDocumentType::Whiteboard => Self::Whiteboard,
            SpaceDocumentType::OfficeText => Self::OfficeText,
            SpaceDocumentType::OfficeSheet => Self::OfficeSheet,
            SpaceDocumentType::OfficeSlides => Self::OfficeSlides,
            SpaceDocumentType::OfficeDrawing => Self::OfficeDrawing,
            SpaceDocumentType::Pdf => Self::Pdf,
            SpaceDocumentType::Other => Self::Other,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceDocumentSummary {
    pub id: String,
    pub doc_type: FfiSpaceDocumentType,
    pub engine: String,
    pub title: String,
    pub url: Option<String>,
    pub preview_url: Option<String>,
    pub can_read: bool,
    pub can_edit: bool,
    pub updated_at_ms: i64,
}

impl From<SpaceDocumentSummary> for FfiSpaceDocumentSummary {
    fn from(d: SpaceDocumentSummary) -> Self {
        Self {
            id: d.id.0.to_string(),
            doc_type: d.doc_type.into(),
            engine: d.engine,
            title: d.title,
            url: d.url,
            preview_url: d.preview_url,
            can_read: d.can_read,
            can_edit: d.can_edit,
            updated_at_ms: d.updated_at_ms,
        }
    }
}

#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiWopiDocumentSession {
    pub document_id: String,
    pub doc_type: FfiSpaceDocumentType,
    pub title: String,
    pub editor_url: String,
    pub token: String,
    pub expires_at: String,
    pub expires_at_ms: i64,
    pub edit_denied_reason: Option<String>,
    pub can_edit: bool,
}

impl std::fmt::Debug for FfiWopiDocumentSession {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("FfiWopiDocumentSession")
            .field("document_id", &self.document_id)
            .field("doc_type", &self.doc_type)
            .field("title", &self.title)
            .field("editor_url", &"<redacted>")
            .field("token", &"<redacted>")
            .field("expires_at", &self.expires_at)
            .field("expires_at_ms", &self.expires_at_ms)
            .field("edit_denied_reason", &self.edit_denied_reason)
            .field("can_edit", &self.can_edit)
            .finish()
    }
}

impl From<WopiDocumentSession> for FfiWopiDocumentSession {
    fn from(s: WopiDocumentSession) -> Self {
        Self {
            document_id: s.document_id.0.to_string(),
            doc_type: s.doc_type.into(),
            title: s.title,
            editor_url: s.editor_url,
            token: s.token,
            expires_at: s.expires_at,
            expires_at_ms: s.expires_at_ms,
            edit_denied_reason: s.edit_denied_reason,
            can_edit: s.can_edit,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRoomMessageContextPage {
    pub items: Vec<FfiTimelineItem>,
    pub target_event_found: bool,
    pub start_token: Option<String>,
    pub end_token: Option<String>,
}

impl From<RoomMessageContextPage> for FfiRoomMessageContextPage {
    fn from(p: RoomMessageContextPage) -> Self {
        Self {
            items: p.items.into_iter().map(Into::into).collect(),
            target_event_found: p.target_event_found,
            start_token: p.start_token,
            end_token: p.end_token,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPollStatus {
    Open,
    Closed,
}

impl From<PollStatus> for FfiPollStatus {
    fn from(s: PollStatus) -> Self {
        match s {
            PollStatus::Open => Self::Open,
            PollStatus::Closed => Self::Closed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPollOptionItem {
    pub id: String,
    pub value: String,
    pub sort_order: i32,
    pub votes: Option<u32>,
    pub percentage: Option<u32>,
    pub mine: bool,
}

impl From<PollOptionItem> for FfiPollOptionItem {
    fn from(o: PollOptionItem) -> Self {
        Self {
            id: o.id.to_string(),
            value: o.value,
            sort_order: o.sort_order,
            votes: o.votes,
            percentage: o.percentage,
            mine: o.mine,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPollContentView {
    pub question: String,
    pub status: FfiPollStatus,
    pub deadline_ms: Option<i64>,
    pub options: Vec<FfiPollOptionItem>,
    pub total_votes: Option<u32>,
    pub my_votes: Vec<String>,
    pub allows_multiple: bool,
    pub min_choices: u32,
    pub max_choices: u32,
}

impl From<PollContentView> for FfiPollContentView {
    fn from(p: PollContentView) -> Self {
        Self {
            question: p.question,
            status: p.status.into(),
            deadline_ms: p.deadline_ms,
            options: p.options.into_iter().map(Into::into).collect(),
            total_votes: p.total_votes,
            my_votes: p.my_votes.into_iter().map(|id| id.to_string()).collect(),
            allows_multiple: p.allows_multiple,
            min_choices: p.min_choices,
            max_choices: p.max_choices,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiEventContentView {
    pub starts_at: Option<String>,
    pub ends_at: Option<String>,
    pub starts_on: Option<String>,
    pub ends_on: Option<String>,
    pub all_day: bool,
    pub timezone: Option<String>,
    pub location: Option<String>,
    pub event_type: Option<String>,
}

impl From<EventContentView> for FfiEventContentView {
    fn from(e: EventContentView) -> Self {
        Self {
            starts_at: e.starts_at,
            ends_at: e.ends_at,
            starts_on: e.starts_on,
            ends_on: e.ends_on,
            all_day: e.all_day,
            timezone: e.timezone,
            location: e.location,
            event_type: e.event_type,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLinkContentView {
    pub url: String,
    pub title: Option<String>,
    pub description: Option<String>,
}

impl From<LinkContentView> for FfiLinkContentView {
    fn from(l: LinkContentView) -> Self {
        Self {
            url: l.url,
            title: l.title,
            description: l.description,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiGalleryImageView {
    pub url: String,
    pub mime: String,
    pub alt: Option<String>,
}

impl From<GalleryImageView> for FfiGalleryImageView {
    fn from(g: GalleryImageView) -> Self {
        Self {
            url: g.url,
            mime: g.mime,
            alt: g.alt,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPostRoomRef {
    pub id: String,
    pub kind: FfiRoomKind,
    pub message_count: u32,
    pub last_message_at_ms: Option<i64>,
    pub can_create_message: bool,
    pub can_react: bool,
}

impl From<PostRoomRef> for FfiPostRoomRef {
    fn from(r: PostRoomRef) -> Self {
        Self {
            id: r.id.0.to_string(),
            kind: r.kind.into(),
            message_count: r.message_count,
            last_message_at_ms: r.last_message_at_ms,
            can_create_message: r.can_create_message,
            can_react: r.can_react,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPostCan {
    pub read: bool,
    pub update: bool,
    pub delete: bool,
    pub respond: bool,
    pub read_all_responses: bool,
    pub comment: bool,
    pub react: bool,
    pub vote: bool,
}

impl From<PostCan> for FfiPostCan {
    fn from(c: PostCan) -> Self {
        Self {
            read: c.read,
            update: c.update,
            delete: c.delete,
            respond: c.respond,
            read_all_responses: c.read_all_responses,
            comment: c.comment,
            react: c.react,
            vote: c.vote,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPostItem {
    pub id: String,
    pub space_id: Option<String>,
    pub space_title: Option<String>,
    pub parent_post_id: Option<String>,
    pub stage_id: Option<String>,
    pub stage_name: Option<String>,
    pub handle: String,
    pub url: Option<String>,
    pub title: String,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub tags: Vec<String>,
    pub sort_order: i32,
    pub status: FfiPostStatus,
    pub content_kind: FfiPostContentKind,
    pub response_kind: Option<String>,
    pub response_count: u32,
    pub comments_enabled: bool,
    pub author: Option<FfiSpaceActorSummary>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub reaction_total: u32,
    pub my_reaction_emoji: Option<String>,
    pub room: Option<FfiPostRoomRef>,
    pub can: FfiPostCan,
    pub document: Option<FfiSpaceDocumentSummary>,
    pub poll: Option<FfiPollContentView>,
    pub event: Option<FfiEventContentView>,
    pub link: Option<FfiLinkContentView>,
    pub gallery: Vec<FfiGalleryImageView>,
    pub curated_contributors: Vec<FfiSpaceActorSummary>,
    pub curated_spaces: Vec<FfiSpaceSummary>,
}

impl From<PostItem> for FfiPostItem {
    fn from(p: PostItem) -> Self {
        Self {
            id: p.id.to_string(),
            space_id: p.space_id.map(|id| id.to_string()),
            space_title: p.space_title,
            parent_post_id: p.parent_post_id.map(|id| id.to_string()),
            stage_id: p.stage_id.map(|id| id.to_string()),
            stage_name: p.stage_name,
            handle: p.handle,
            url: p.url,
            title: p.title,
            tagline: p.tagline,
            description: p.description,
            tags: p.tags,
            sort_order: p.sort_order,
            status: p.status.into(),
            content_kind: p.content_kind.into(),
            response_kind: p.response_kind,
            response_count: p.response_count,
            comments_enabled: p.comments_enabled,
            author: p.author.map(Into::into),
            created_at_ms: p.created_at_ms,
            updated_at_ms: p.updated_at_ms,
            reaction_total: p.reaction_total,
            my_reaction_emoji: p.my_reaction_emoji,
            room: p.room.map(Into::into),
            can: p.can.into(),
            document: p.document.map(Into::into),
            poll: p.poll.map(Into::into),
            event: p.event.map(Into::into),
            link: p.link.map(Into::into),
            gallery: p.gallery.into_iter().map(Into::into).collect(),
            curated_contributors: p.curated_contributors.into_iter().map(Into::into).collect(),
            curated_spaces: p.curated_spaces.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPostPage {
    pub items: Vec<FfiPostItem>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

impl From<PostPage> for FfiPostPage {
    fn from(p: PostPage) -> Self {
        Self {
            items: p.items.into_iter().map(Into::into).collect(),
            end_cursor: p.end_cursor,
            has_next_page: p.has_next_page,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceActivityItem {
    pub id: String,
    pub kind: String,
    pub actor: Option<FfiSpaceActorSummary>,
    pub space_id: Option<String>,
    pub space_title: Option<String>,
    pub subject_id: Option<String>,
    pub subject_type: Option<String>,
    pub subject_doc_type: Option<FfiSpaceDocumentType>,
    pub subject_title: Option<String>,
    pub created_at_ms: i64,
}

impl From<SpaceActivityItem> for FfiSpaceActivityItem {
    fn from(a: SpaceActivityItem) -> Self {
        Self {
            id: a.id.to_string(),
            kind: a.kind,
            actor: a.actor.map(Into::into),
            space_id: a.space_id.map(|id| id.to_string()),
            space_title: a.space_title,
            subject_id: a.subject_id.map(|id| id.to_string()),
            subject_type: a.subject_type,
            subject_doc_type: a.subject_doc_type.map(Into::into),
            subject_title: a.subject_title,
            created_at_ms: a.created_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceActivityPage {
    pub items: Vec<FfiSpaceActivityItem>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

impl From<SpaceActivityPage> for FfiSpaceActivityPage {
    fn from(p: SpaceActivityPage) -> Self {
        Self {
            items: p.items.into_iter().map(Into::into).collect(),
            end_cursor: p.end_cursor,
            has_next_page: p.has_next_page,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceMemberItem {
    pub id: String,
    pub actor: FfiSpaceActorSummary,
    pub roles: Vec<String>,
    pub joined_at_ms: Option<i64>,
}

impl From<SpaceMemberItem> for FfiSpaceMemberItem {
    fn from(m: SpaceMemberItem) -> Self {
        Self {
            id: m.id.to_string(),
            actor: m.actor.into(),
            roles: m.roles,
            joined_at_ms: m.joined_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceMemberPage {
    pub items: Vec<FfiSpaceMemberItem>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

impl From<SpaceMemberPage> for FfiSpaceMemberPage {
    fn from(p: SpaceMemberPage) -> Self {
        Self {
            items: p.items.into_iter().map(Into::into).collect(),
            end_cursor: p.end_cursor,
            has_next_page: p.has_next_page,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWorkObjectKind {
    Post,
    Response,
    Memo,
    Whiteboard,
    OfficeDoc,
    Space,
}

impl From<WorkObjectKind> for FfiWorkObjectKind {
    fn from(k: WorkObjectKind) -> Self {
        match k {
            WorkObjectKind::Post => Self::Post,
            WorkObjectKind::Response => Self::Response,
            WorkObjectKind::Memo => Self::Memo,
            WorkObjectKind::Whiteboard => Self::Whiteboard,
            WorkObjectKind::OfficeDoc => Self::OfficeDoc,
            WorkObjectKind::Space => Self::Space,
        }
    }
}

impl From<FfiWorkObjectKind> for WorkObjectKind {
    fn from(k: FfiWorkObjectKind) -> Self {
        match k {
            FfiWorkObjectKind::Post => Self::Post,
            FfiWorkObjectKind::Response => Self::Response,
            FfiWorkObjectKind::Memo => Self::Memo,
            FfiWorkObjectKind::Whiteboard => Self::Whiteboard,
            FfiWorkObjectKind::OfficeDoc => Self::OfficeDoc,
            FfiWorkObjectKind::Space => Self::Space,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiContinueWorkingItem {
    pub object_id: String,
    pub kind: FfiWorkObjectKind,
    pub title: String,
    pub space_id: Option<String>,
    pub space_title: Option<String>,
    pub is_local_draft: bool,
    pub touched_at_ms: i64,
}

impl From<ContinueWorkingItem> for FfiContinueWorkingItem {
    fn from(c: ContinueWorkingItem) -> Self {
        Self {
            object_id: c.object_id.to_string(),
            kind: c.kind.into(),
            title: c.title,
            space_id: c.space_id.map(|id| id.to_string()),
            space_title: c.space_title,
            is_local_draft: c.is_local_draft,
            touched_at_ms: c.touched_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceLensState {
    pub space_id: String,
    pub active_stage_id: Option<String>,
    pub active_post_id: Option<String>,
    pub active_response_id: Option<String>,
    pub welcomed_at_ms: Option<i64>,
    pub updated_at_ms: i64,
}

impl From<SpaceLensState> for FfiSpaceLensState {
    fn from(s: SpaceLensState) -> Self {
        Self {
            space_id: s.space_id.to_string(),
            active_stage_id: s.active_stage_id.map(|id| id.to_string()),
            active_post_id: s.active_post_id.map(|id| id.to_string()),
            active_response_id: s.active_response_id.map(|id| id.to_string()),
            welcomed_at_ms: s.welcomed_at_ms,
            updated_at_ms: s.updated_at_ms,
        }
    }
}

fn ffi_room_kind_to_domain(kind: FfiRoomKind) -> RoomKind {
    match kind {
        FfiRoomKind::Direct => RoomKind::Direct,
        FfiRoomKind::Group => RoomKind::Group,
        FfiRoomKind::Updates => RoomKind::Updates,
        FfiRoomKind::Comments => RoomKind::Comments,
        FfiRoomKind::Discussion => RoomKind::Discussion,
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl AlkemioClient {
    pub async fn acquire_room_interest(
        &self,
        room_uuid: String,
        kind: FfiRoomKind,
    ) -> Result<u64, FfiError> {
        let rid = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        Ok(self
            .engine
            .acquire_room_interest(rid, ffi_room_kind_to_domain(kind))
            .await?)
    }

    pub async fn release_room_interest(&self, lease_id: u64) -> Result<(), FfiError> {
        Ok(self.engine.release_room_interest(lease_id).await?)
    }

    pub async fn fetch_room_message_context(
        &self,
        room_uuid: String,
        event_uuid: String,
        limit: u32,
    ) -> Result<FfiRoomMessageContextPage, FfiError> {
        let rid = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let eid = MessageId(parse_uuid(&event_uuid, "event_uuid")?);
        Ok(self
            .engine
            .fetch_room_message_context(rid, eid, limit)
            .await?
            .into())
    }

    pub async fn list_my_spaces(&self) -> Result<Vec<FfiSpaceSummary>, FfiError> {
        Ok(self
            .engine
            .list_my_spaces()
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn cached_spaces(&self) -> Result<Vec<FfiSpaceSummary>, FfiError> {
        Ok(self
            .engine
            .cached_spaces()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub async fn get_space_detail(
        &self,
        space_uuid: String,
    ) -> Result<Option<FfiSpaceDetail>, FfiError> {
        let id = parse_uuid(&space_uuid, "space_uuid")?;
        Ok(self.engine.get_space_detail(id).await?.map(Into::into))
    }

    pub async fn list_space_posts(
        &self,
        space_uuid: String,
        stage_uuid: Option<String>,
        kinds: Option<Vec<String>>,
        order: FfiPostOrder,
        first: u32,
        after: Option<String>,
    ) -> Result<FfiPostPage, FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        let stid = stage_uuid
            .as_deref()
            .map(|raw| parse_uuid(raw, "stage_uuid"))
            .transpose()?;
        Ok(self
            .engine
            .list_space_posts(sid, stid, kinds, order.into(), first, after)
            .await?
            .into())
    }

    pub async fn get_post_detail(
        &self,
        post_uuid: String,
    ) -> Result<Option<FfiPostItem>, FfiError> {
        let pid = parse_uuid(&post_uuid, "post_uuid")?;
        Ok(self.engine.get_post_detail(pid).await?.map(Into::into))
    }

    pub async fn list_post_responses(
        &self,
        post_uuid: String,
        mine_only: bool,
        order: FfiPostOrder,
        first: u32,
        after: Option<String>,
    ) -> Result<FfiPostPage, FfiError> {
        let pid = parse_uuid(&post_uuid, "post_uuid")?;
        Ok(self
            .engine
            .list_post_responses(pid, mine_only, order.into(), first, after)
            .await?
            .into())
    }

    pub async fn vote_poll(
        &self,
        post_uuid: String,
        option_uuids: Vec<String>,
    ) -> Result<FfiPostItem, FfiError> {
        let pid = parse_uuid(&post_uuid, "post_uuid")?;
        let opts = option_uuids
            .iter()
            .map(|raw| parse_uuid(raw, "option_uuid"))
            .collect::<Result<Vec<_>, _>>()?;
        Ok(self.engine.vote_poll(pid, opts).await?.into())
    }

    pub async fn list_space_activity(
        &self,
        space_uuid: Option<String>,
        mine_only: bool,
        first: u32,
        after: Option<String>,
    ) -> Result<FfiSpaceActivityPage, FfiError> {
        let sid = space_uuid
            .as_deref()
            .map(|raw| parse_uuid(raw, "space_uuid"))
            .transpose()?;
        Ok(self
            .engine
            .list_space_activity(sid, mine_only, first, after)
            .await?
            .into())
    }

    pub async fn list_space_members(
        &self,
        space_uuid: String,
        terms: Option<String>,
        first: u32,
        after: Option<String>,
    ) -> Result<FfiSpaceMemberPage, FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        Ok(self
            .engine
            .list_space_members(sid, terms, first, after)
            .await?
            .into())
    }

    pub async fn join_space(&self, space_uuid: String) -> Result<(), FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        Ok(self.engine.join_space(sid).await?)
    }

    /// Responds to a Space membership invitation/request. Pass an exact event verb from
    /// `FfiSpaceMembershipSummary.request_available_events` (e.g. `"accept"` / `"decline"`).
    pub async fn respond_to_membership_request(
        &self,
        request_uuid: String,
        event: String,
    ) -> Result<(), FfiError> {
        let rid = parse_uuid(&request_uuid, "request_uuid")?;
        Ok(self
            .engine
            .respond_to_membership_request(rid, &event)
            .await?)
    }

    pub fn pin_space(&self, space_uuid: String, pinned: bool) -> Result<(), FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        Ok(self.engine.pin_space(sid, pinned)?)
    }

    pub fn record_recent_work_item(&self, item: FfiContinueWorkingItem) -> Result<(), FfiError> {
        let object_id = parse_uuid(&item.object_id, "object_id")?;
        let space_id = item
            .space_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "space_id"))
            .transpose()?;
        Ok(self.engine.record_recent_work_item(ContinueWorkingItem {
            object_id,
            kind: item.kind.into(),
            title: item.title,
            space_id,
            space_title: item.space_title,
            is_local_draft: item.is_local_draft,
            touched_at_ms: item.touched_at_ms,
        })?)
    }

    pub async fn list_continue_working(
        &self,
        limit: u32,
    ) -> Result<Vec<FfiContinueWorkingItem>, FfiError> {
        Ok(self
            .engine
            .list_continue_working(limit as usize)
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn get_space_lens_state(
        &self,
        space_uuid: String,
    ) -> Result<Option<FfiSpaceLensState>, FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        Ok(self.engine.get_space_lens_state(sid)?.map(Into::into))
    }

    pub fn set_space_lens_state(&self, state: FfiSpaceLensState) -> Result<(), FfiError> {
        let space_id = parse_uuid(&state.space_id, "space_id")?;
        let active_stage_id = state
            .active_stage_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "active_stage_id"))
            .transpose()?;
        let active_post_id = state
            .active_post_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "active_post_id"))
            .transpose()?;
        let active_response_id = state
            .active_response_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "active_response_id"))
            .transpose()?;
        Ok(self.engine.set_space_lens_state(SpaceLensState {
            space_id,
            active_stage_id,
            active_post_id,
            active_response_id,
            welcomed_at_ms: state.welcomed_at_ms,
            updated_at_ms: state.updated_at_ms,
        })?)
    }

    pub async fn open_wopi_document(
        &self,
        document_uuid: String,
    ) -> Result<FfiWopiDocumentSession, FfiError> {
        let did = DocumentId(parse_uuid(&document_uuid, "document_uuid")?);
        Ok(self.engine.open_wopi_document(did).await?.into())
    }
}
