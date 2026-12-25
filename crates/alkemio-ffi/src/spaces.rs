// SPDX-License-Identifier: EUPL-1.2

use std::collections::HashSet;
use std::sync::Arc;

use alkemio_core::CoreEvent;
use alkemio_domain::{
    ActivityBriefingGroup, ActivityBriefingSummary, ActivityFeedTapAction, ActivityFeedTapInput,
    ActivityGroupReasonKind, ActivityOpenTargetAction, ActivityOpenTargetInput, AlkemioLinkTarget,
    AlkemioNotificationItem, AlkemioSearchBucket, AlkemioSearchHit, AlkemioSearchQuery,
    AlkemioSearchResultType, CachedPdfDocument, ContinueWorkingItem,
    CreateStandaloneDocumentRequest, CreatedPostResult, DockedMemoLayoutMode, DocumentId,
    DocumentKind, EventContentView, ForumCategoryView, ForumView, GalleryImageView,
    InvitationAction, JoiningSpacePreview, LinkContentView, MessageId, NotificationDocumentTarget,
    PollChoiceHintKind, PollContentView, PollOptionItem, PollResultsVisibility,
    PollSelectionEvaluation, PollStatus, PostCan, PostContentKind, PostDraftKind,
    PostDraftPublishState, PostItem, PostOrder, PostPage, PostReactionSummary, PostRoomRef,
    PostStatus, ResolvedDocumentTarget, RoomId, RoomKind, RoomMessageContextPage,
    SpaceActivityItem, SpaceActivityPage, SpaceActorSummary, SpaceApplicationAnswer,
    SpaceApplicationForm, SpaceApplicationQuestion, SpaceApplicationResult, SpaceAudience,
    SpaceCan, SpaceDetail, SpaceDocumentSummary, SpaceKind, SpaceLensState, SpaceLiveContext,
    SpaceLiveEvent, SpaceMemberItem, SpaceMemberPage, SpaceMembershipStatus,
    SpaceMembershipSummary, SpacePostDraft, SpaceStage, SpaceStatus, SpaceSummary,
    UpdatePostRequest, WatchedSpaceRoom, WopiDocumentSession, WopiNavigationDecision,
    WorkObjectKind,
    classify_activity_briefing_section as domain_classify_activity_briefing_section,
    compute_wopi_refresh_delay_ms as domain_compute_wopi_refresh_delay_ms,
    compute_wopi_retry_delay_ms as domain_compute_wopi_retry_delay_ms,
    evaluate_poll_selection as domain_evaluate_poll_selection,
    evaluate_wopi_navigation as domain_evaluate_wopi_navigation,
    group_activity_briefing_items as domain_group_activity_briefing_items,
    is_personal_mention_notification as domain_is_personal_mention_notification,
    post_needs_user_attention as domain_post_needs_user_attention,
    resolve_activity_feed_tap as domain_resolve_activity_feed_tap,
    resolve_activity_open_target as domain_resolve_activity_open_target,
    resolve_docked_memo_layout as domain_resolve_docked_memo_layout,
    safe_wopi_browser_url as domain_safe_wopi_browser_url,
    should_show_poll_results as domain_should_show_poll_results,
    should_show_poll_total as domain_should_show_poll_total,
    summarize_activity_briefing as domain_summarize_activity_briefing,
};
use uuid::Uuid;

use crate::{
    AlkemioClient, FfiActivityBriefingSection, FfiAlkemioNotificationItem, FfiError, FfiRoomKind,
    FfiSubscription, FfiTimelineItem, parse_uuid,
};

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

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSpaceApplicationQuestion {
    pub question: String,
    pub required: bool,
    pub max_length: u32,
    pub sort_order: f64,
    #[uniffi(default = None)]
    pub explanation: Option<String>,
}

impl From<SpaceApplicationQuestion> for FfiSpaceApplicationQuestion {
    fn from(q: SpaceApplicationQuestion) -> Self {
        Self {
            question: q.question,
            required: q.required,
            max_length: q.max_length,
            sort_order: q.sort_order,
            explanation: q.explanation,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSpaceApplicationForm {
    pub message_max_length: u32,
    pub questions: Vec<FfiSpaceApplicationQuestion>,
    #[uniffi(default = None)]
    pub description: Option<String>,
}

impl From<SpaceApplicationForm> for FfiSpaceApplicationForm {
    fn from(f: SpaceApplicationForm) -> Self {
        Self {
            message_max_length: f.message_max_length,
            questions: f.questions.into_iter().map(Into::into).collect(),
            description: f.description,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiSpaceApplicationAnswer {
    pub question: String,
    pub value: String,
    pub sort_order: f64,
}

impl From<FfiSpaceApplicationAnswer> for SpaceApplicationAnswer {
    fn from(a: FfiSpaceApplicationAnswer) -> Self {
        Self {
            question: a.question,
            value: a.value,
            sort_order: a.sort_order,
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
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
    #[uniffi(default = None)]
    pub application_form: Option<FfiSpaceApplicationForm>,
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
            application_form: d.application_form.map(Into::into),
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

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceDocumentSummary {
    pub id: String,
    pub doc_type: DocumentKind,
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
            doc_type: d.doc_type,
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
    pub doc_type: DocumentKind,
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
            doc_type: s.doc_type,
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

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPollResultsVisibility {
    Visible,
    TotalOnly,
    Hidden,
}

impl From<PollResultsVisibility> for FfiPollResultsVisibility {
    fn from(v: PollResultsVisibility) -> Self {
        match v {
            PollResultsVisibility::Visible => Self::Visible,
            PollResultsVisibility::TotalOnly => Self::TotalOnly,
            PollResultsVisibility::Hidden => Self::Hidden,
        }
    }
}

impl From<FfiPollResultsVisibility> for PollResultsVisibility {
    fn from(v: FfiPollResultsVisibility) -> Self {
        match v {
            FfiPollResultsVisibility::Visible => Self::Visible,
            FfiPollResultsVisibility::TotalOnly => Self::TotalOnly,
            FfiPollResultsVisibility::Hidden => Self::Hidden,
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
    #[uniffi(default = None)]
    pub results_visibility: Option<FfiPollResultsVisibility>,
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
            results_visibility: Some(p.results_visibility.into()),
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
    #[uniffi(default = false)]
    pub publish: bool,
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
            publish: c.publish,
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
    #[uniffi(default = [])]
    pub reaction_emojis: Vec<String>,
    #[uniffi(default = [])]
    pub allowed_reaction_emojis: Vec<String>,
    #[uniffi(default = [])]
    pub available_events: Vec<String>,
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
            reaction_emojis: p.reaction_emojis,
            allowed_reaction_emojis: p.allowed_reaction_emojis,
            available_events: p.available_events,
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
    pub subject_doc_type: Option<DocumentKind>,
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
            subject_doc_type: a.subject_doc_type,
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
    Pdf,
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
            WorkObjectKind::Pdf => Self::Pdf,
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
            FfiWorkObjectKind::Pdf => Self::Pdf,
            FfiWorkObjectKind::Space => Self::Space,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiResolvedDocumentTarget {
    pub id: String,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
    pub preview_url: Option<String>,
    pub context: Option<String>,
    pub discussion_room_id: Option<String>,
    pub can_read: bool,
    pub can_edit: bool,
    pub content_file_url: Option<String>,
    pub content_file_mime: Option<String>,
    pub content_file_size: Option<u64>,
}

impl From<ResolvedDocumentTarget> for FfiResolvedDocumentTarget {
    fn from(t: ResolvedDocumentTarget) -> Self {
        Self {
            id: t.id.0.to_string(),
            kind: t.kind,
            title: t.title,
            url: t.url,
            preview_url: t.preview_url,
            context: t.context,
            discussion_room_id: t.discussion_room_id.map(|r| r.0.to_string()),
            can_read: t.can_read,
            can_edit: t.can_edit,
            content_file_url: t.content_file_url,
            content_file_mime: t.content_file_mime,
            content_file_size: t.content_file_size,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCachedPdfDocument {
    pub document_id: String,
    pub title: String,
    pub local_path: String,
    pub filename: String,
    pub size_bytes: u64,
    pub url: Option<String>,
    pub discussion_room_id: Option<String>,
}

impl From<CachedPdfDocument> for FfiCachedPdfDocument {
    fn from(p: CachedPdfDocument) -> Self {
        Self {
            document_id: p.document_id.0.to_string(),
            title: p.title,
            local_path: p.local_path,
            filename: p.filename,
            size_bytes: p.size_bytes,
            url: p.url,
            discussion_room_id: p.discussion_room_id.map(|r| r.0.to_string()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAlkemioLinkTarget {
    Chat {
        room_id: String,
    },
    Document {
        target: FfiResolvedDocumentTarget,
    },
    Post {
        space_id: Option<String>,
        post_id: String,
        title: Option<String>,
        url: Option<String>,
    },
    Space {
        space_id: String,
        title: Option<String>,
        url: Option<String>,
    },
    ExternalUrl {
        url: String,
    },
}

impl From<AlkemioLinkTarget> for FfiAlkemioLinkTarget {
    fn from(t: AlkemioLinkTarget) -> Self {
        match t {
            AlkemioLinkTarget::Chat { room_id } => Self::Chat {
                room_id: room_id.0.to_string(),
            },
            AlkemioLinkTarget::Document { target } => Self::Document {
                target: target.into(),
            },
            AlkemioLinkTarget::Post {
                space_id,
                post_id,
                title,
                url,
            } => Self::Post {
                space_id: space_id.map(|id| id.to_string()),
                post_id: post_id.to_string(),
                title,
                url,
            },
            AlkemioLinkTarget::Space {
                space_id,
                title,
                url,
            } => Self::Space {
                space_id: space_id.to_string(),
                title,
                url,
            },
            AlkemioLinkTarget::ExternalUrl { url } => Self::ExternalUrl { url },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPollChoiceHintKind {
    ExactOne,
    ExactCount,
    Range,
    AtLeast,
}

impl From<PollChoiceHintKind> for FfiPollChoiceHintKind {
    fn from(k: PollChoiceHintKind) -> Self {
        match k {
            PollChoiceHintKind::ExactOne => Self::ExactOne,
            PollChoiceHintKind::ExactCount => Self::ExactCount,
            PollChoiceHintKind::Range => Self::Range,
            PollChoiceHintKind::AtLeast => Self::AtLeast,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiPollSelectionEvaluation {
    pub can_submit: bool,
    pub effective_min: u32,
    pub effective_max: u32,
    pub hint_kind: FfiPollChoiceHintKind,
}

impl From<PollSelectionEvaluation> for FfiPollSelectionEvaluation {
    fn from(e: PollSelectionEvaluation) -> Self {
        Self {
            can_submit: e.can_submit,
            effective_min: e.effective_min,
            effective_max: e.effective_max,
            hint_kind: e.hint_kind.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiWopiNavigationDecision {
    AllowInFrame,
    OpenExternalBrowser,
    Block,
}

impl From<WopiNavigationDecision> for FfiWopiNavigationDecision {
    fn from(d: WopiNavigationDecision) -> Self {
        match d {
            WopiNavigationDecision::AllowInFrame => Self::AllowInFrame,
            WopiNavigationDecision::OpenExternalBrowser => Self::OpenExternalBrowser,
            WopiNavigationDecision::Block => Self::Block,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiActivityGroupReasonKind {
    Mention,
    Reply,
    CommentsOnResponse,
    LatestUpdate,
}

impl From<ActivityGroupReasonKind> for FfiActivityGroupReasonKind {
    fn from(k: ActivityGroupReasonKind) -> Self {
        match k {
            ActivityGroupReasonKind::Mention => Self::Mention,
            ActivityGroupReasonKind::Reply => Self::Reply,
            ActivityGroupReasonKind::CommentsOnResponse => Self::CommentsOnResponse,
            ActivityGroupReasonKind::LatestUpdate => Self::LatestUpdate,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiActivityBriefingSummary {
    pub needs_you_badge_count: u32,
    pub moved_count: u32,
    pub still_open_count: u32,
    pub earlier_count: u32,
    pub distinct_space_count: u32,
    pub still_open_expanded_by_default: bool,
}

impl From<ActivityBriefingSummary> for FfiActivityBriefingSummary {
    fn from(s: ActivityBriefingSummary) -> Self {
        Self {
            needs_you_badge_count: s.needs_you_badge_count,
            moved_count: s.moved_count,
            still_open_count: s.still_open_count,
            earlier_count: s.earlier_count,
            distinct_space_count: s.distinct_space_count,
            still_open_expanded_by_default: s.still_open_expanded_by_default,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiDockedMemoLayoutMode {
    FullWorkbench,
    AutoHideSidebar,
    ReferenceStripSideDiscussion,
    ReferenceStripOverlayDrawer,
}

impl From<DockedMemoLayoutMode> for FfiDockedMemoLayoutMode {
    fn from(m: DockedMemoLayoutMode) -> Self {
        match m {
            DockedMemoLayoutMode::FullWorkbench => Self::FullWorkbench,
            DockedMemoLayoutMode::AutoHideSidebar => Self::AutoHideSidebar,
            DockedMemoLayoutMode::ReferenceStripSideDiscussion => {
                Self::ReferenceStripSideDiscussion
            }
            DockedMemoLayoutMode::ReferenceStripOverlayDrawer => Self::ReferenceStripOverlayDrawer,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiActivityBriefingGroup {
    pub group_id: String,
    pub section: FfiActivityBriefingSection,
    pub primary_item_id: String,
    pub item_ids: Vec<String>,
    pub target_post_id: Option<String>,
    pub target_title: Option<String>,
    pub actor_names: Vec<String>,
    pub total_count: u32,
    pub unread_count: u32,
    pub latest_created_at_ms: i64,
    pub is_grouped: bool,
    #[uniffi(default = None)]
    pub target_space_id: Option<String>,
    #[uniffi(default = None)]
    pub target_space_name: Option<String>,
    #[uniffi(default = None)]
    pub reason_kind: Option<FfiActivityGroupReasonKind>,
    #[uniffi(default = None)]
    pub reason_actor: Option<String>,
    #[uniffi(default = None)]
    pub reason_excerpt: Option<String>,
}

impl From<ActivityBriefingGroup> for FfiActivityBriefingGroup {
    fn from(g: ActivityBriefingGroup) -> Self {
        Self {
            group_id: g.group_id,
            section: g.section.into(),
            primary_item_id: g.primary_item_id.to_string(),
            item_ids: g.item_ids.into_iter().map(|id| id.to_string()).collect(),
            target_post_id: g.target_post_id.map(|id| id.to_string()),
            target_title: g.target_title,
            actor_names: g.actor_names,
            total_count: g.total_count,
            unread_count: g.unread_count,
            latest_created_at_ms: g.latest_created_at_ms,
            is_grouped: g.is_grouped,
            target_space_id: g.target_space_id.map(|id| id.to_string()),
            target_space_name: g.target_space_name,
            reason_kind: Some(g.reason_kind.into()),
            reason_actor: g.reason_actor,
            reason_excerpt: g.reason_excerpt,
        }
    }
}

fn ffi_notification_to_domain(item: FfiAlkemioNotificationItem) -> AlkemioNotificationItem {
    let document_target = item.document_target.map(|d| NotificationDocumentTarget {
        id: DocumentId(Uuid::parse_str(d.id.trim()).unwrap_or_else(|_| Uuid::nil())),
        kind: d.kind,
        title: d.title,
        url: d.url,
        discussion_room_id: d
            .discussion_room_id
            .as_deref()
            .and_then(|s| Uuid::parse_str(s.trim()).ok())
            .map(RoomId),
    });
    AlkemioNotificationItem {
        id: Uuid::parse_str(item.id.trim()).unwrap_or_else(|_| Uuid::nil()),
        category: item.category,
        kind: item.kind,
        title: item.title,
        body: item.body,
        actor_name: item.actor_name,
        actor_avatar_mxc: item.actor_avatar_mxc,
        actor_avatar_monogram: item.actor_avatar_monogram,
        actor_avatar_color_index: item.actor_avatar_color_index,
        is_read: item.is_read,
        created_at_ms: item.created_at_ms,
        browser_url: item.browser_url,
        document_target,
        referenced_room_ids: Vec::new(),
        target_message_id: None,
        target_space_id: item
            .target_space_id
            .as_deref()
            .and_then(|s| Uuid::parse_str(s.trim()).ok()),
        target_space_name: item.target_space_name,
        target_post_id: item
            .target_post_id
            .as_deref()
            .and_then(|s| Uuid::parse_str(s.trim()).ok()),
        target_request_id: item
            .target_request_id
            .as_deref()
            .and_then(|s| Uuid::parse_str(s.trim()).ok()),
        invitation_action: item.invitation_action.and_then(|a| {
            let request_id = Uuid::parse_str(a.request_id.trim()).ok()?;
            Some(InvitationAction {
                request_id,
                space_id: a
                    .space_id
                    .as_deref()
                    .and_then(|s| Uuid::parse_str(s.trim()).ok()),
                accept_event: a.accept_event,
                reject_event: a.reject_event,
            })
        }),
        briefing_section: alkemio_domain::ActivityBriefingSection::Earlier,
    }
}

#[uniffi::export]
pub fn summarize_activity_briefing(
    items: Vec<FfiAlkemioNotificationItem>,
    answered_request_ids: Vec<String>,
    voted_poll_post_ids: Vec<String>,
    completed_queue_item_ids: Vec<String>,
) -> FfiActivityBriefingSummary {
    let answered: HashSet<Uuid> = answered_request_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let voted: HashSet<Uuid> = voted_poll_post_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let completed: HashSet<Uuid> = completed_queue_item_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let domain_items: Vec<AlkemioNotificationItem> =
        items.into_iter().map(ffi_notification_to_domain).collect();
    domain_summarize_activity_briefing(&domain_items, &answered, &voted, &completed).into()
}

#[uniffi::export]
pub fn should_show_poll_results(
    has_voted: bool,
    results_visibility: FfiPollResultsVisibility,
    has_option_counts: bool,
) -> bool {
    domain_should_show_poll_results(has_voted, results_visibility.into(), has_option_counts)
}

#[uniffi::export]
pub fn should_show_poll_total(
    has_voted: bool,
    results_visibility: FfiPollResultsVisibility,
    has_total: bool,
) -> bool {
    domain_should_show_poll_total(has_voted, results_visibility.into(), has_total)
}

#[uniffi::export]
pub fn resolve_docked_memo_layout(window_width_logical: u32) -> FfiDockedMemoLayoutMode {
    domain_resolve_docked_memo_layout(window_width_logical).into()
}

#[uniffi::export]
pub fn classify_activity_briefing_section(
    item: FfiAlkemioNotificationItem,
    answered_request_ids: Vec<String>,
    voted_poll_post_ids: Vec<String>,
    completed_queue_item_ids: Vec<String>,
) -> FfiActivityBriefingSection {
    let answered: HashSet<Uuid> = answered_request_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let voted: HashSet<Uuid> = voted_poll_post_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let completed: HashSet<Uuid> = completed_queue_item_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let domain_item = ffi_notification_to_domain(item);
    domain_classify_activity_briefing_section(&domain_item, &answered, &voted, &completed).into()
}

#[uniffi::export]
pub fn group_activity_briefing_items(
    items: Vec<FfiAlkemioNotificationItem>,
    answered_request_ids: Vec<String>,
    voted_poll_post_ids: Vec<String>,
    completed_queue_item_ids: Vec<String>,
) -> Vec<FfiActivityBriefingGroup> {
    let answered: HashSet<Uuid> = answered_request_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let voted: HashSet<Uuid> = voted_poll_post_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let completed: HashSet<Uuid> = completed_queue_item_ids
        .iter()
        .filter_map(|s| Uuid::parse_str(s.trim()).ok())
        .collect();
    let domain_items: Vec<AlkemioNotificationItem> =
        items.into_iter().map(ffi_notification_to_domain).collect();
    domain_group_activity_briefing_items(&domain_items, &answered, &voted, &completed)
        .into_iter()
        .map(Into::into)
        .collect()
}

#[uniffi::export]
pub fn evaluate_poll_selection(
    min_choices: u32,
    max_choices: u32,
    allows_multiple: bool,
    selected_count: u32,
) -> FfiPollSelectionEvaluation {
    domain_evaluate_poll_selection(min_choices, max_choices, allows_multiple, selected_count).into()
}

#[uniffi::export]
pub fn evaluate_wopi_navigation(
    editor_url: String,
    target_url: String,
    is_main_frame: bool,
    is_user_initiated: bool,
) -> FfiWopiNavigationDecision {
    domain_evaluate_wopi_navigation(&editor_url, &target_url, is_main_frame, is_user_initiated)
        .into()
}

#[uniffi::export]
pub fn compute_wopi_refresh_delay_ms(expires_at_ms: i64, now_ms: i64) -> Option<u64> {
    domain_compute_wopi_refresh_delay_ms(expires_at_ms, now_ms)
}

#[uniffi::export]
pub fn compute_wopi_retry_delay_ms(expires_at_ms: i64, now_ms: i64) -> Option<u64> {
    domain_compute_wopi_retry_delay_ms(expires_at_ms, now_ms)
}

#[uniffi::export]
pub fn safe_wopi_browser_url(
    canonical_web_url: Option<String>,
    editor_url: String,
) -> Option<String> {
    domain_safe_wopi_browser_url(canonical_web_url.as_deref(), &editor_url)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiActivityFeedTapAction {
    SelectOrPushDetail,
    OpenDocument,
    OpenChatRoom,
    OpenBrowser,
}

impl From<ActivityFeedTapAction> for FfiActivityFeedTapAction {
    fn from(a: ActivityFeedTapAction) -> Self {
        match a {
            ActivityFeedTapAction::SelectOrPushDetail => Self::SelectOrPushDetail,
            ActivityFeedTapAction::OpenDocument => Self::OpenDocument,
            ActivityFeedTapAction::OpenChatRoom => Self::OpenChatRoom,
            ActivityFeedTapAction::OpenBrowser => Self::OpenBrowser,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiActivityFeedTapInput {
    pub has_native_document_target: bool,
    pub has_matched_chat_room: bool,
    pub has_http_url: bool,
    pub is_compact_phone: bool,
    pub force_browser: bool,
}

impl From<FfiActivityFeedTapInput> for ActivityFeedTapInput {
    fn from(v: FfiActivityFeedTapInput) -> Self {
        Self {
            has_native_document_target: v.has_native_document_target,
            has_matched_chat_room: v.has_matched_chat_room,
            has_http_url: v.has_http_url,
            is_compact_phone: v.is_compact_phone,
            force_browser: v.force_browser,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiActivityOpenTargetAction {
    OpenDocument,
    OpenChatRoom,
    OpenCommentDeepLink,
    OpenSpace,
    OpenBrowser,
    None,
}

impl From<ActivityOpenTargetAction> for FfiActivityOpenTargetAction {
    fn from(a: ActivityOpenTargetAction) -> Self {
        match a {
            ActivityOpenTargetAction::OpenDocument => Self::OpenDocument,
            ActivityOpenTargetAction::OpenChatRoom => Self::OpenChatRoom,
            ActivityOpenTargetAction::OpenCommentDeepLink => Self::OpenCommentDeepLink,
            ActivityOpenTargetAction::OpenSpace => Self::OpenSpace,
            ActivityOpenTargetAction::OpenBrowser => Self::OpenBrowser,
            ActivityOpenTargetAction::None => Self::None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiActivityOpenTargetInput {
    pub has_native_document_target: bool,
    pub has_matched_chat_room: bool,
    pub has_comment_deep_link: bool,
    pub has_space_target: bool,
    pub has_http_url: bool,
    pub experimental_spaces_enabled: bool,
    pub supports_standalone_comment_sheet: bool,
    pub force_browser: bool,
}

impl From<FfiActivityOpenTargetInput> for ActivityOpenTargetInput {
    fn from(v: FfiActivityOpenTargetInput) -> Self {
        Self {
            has_native_document_target: v.has_native_document_target,
            has_matched_chat_room: v.has_matched_chat_room,
            has_comment_deep_link: v.has_comment_deep_link,
            has_space_target: v.has_space_target,
            has_http_url: v.has_http_url,
            experimental_spaces_enabled: v.experimental_spaces_enabled,
            supports_standalone_comment_sheet: v.supports_standalone_comment_sheet,
            force_browser: v.force_browser,
        }
    }
}

#[uniffi::export]
pub fn resolve_activity_feed_tap(input: FfiActivityFeedTapInput) -> FfiActivityFeedTapAction {
    domain_resolve_activity_feed_tap(input.into()).into()
}

#[uniffi::export]
pub fn resolve_activity_open_target(
    input: FfiActivityOpenTargetInput,
) -> FfiActivityOpenTargetAction {
    domain_resolve_activity_open_target(input.into()).into()
}

#[uniffi::export]
pub fn is_personal_mention_notification(kind: String) -> bool {
    domain_is_personal_mention_notification(&kind)
}

#[uniffi::export]
pub fn post_needs_user_attention(has_open_unvoted_poll: bool, can_vote: bool) -> bool {
    let poll = has_open_unvoted_poll.then(|| PollContentView {
        question: String::new(),
        status: PollStatus::Open,
        deadline_ms: None,
        options: Vec::new(),
        total_votes: None,
        my_votes: Vec::new(),
        allows_multiple: false,
        min_choices: 1,
        max_choices: 1,
        results_visibility: PollResultsVisibility::Visible,
    });
    let synthetic = PostItem {
        id: Uuid::nil(),
        space_id: None,
        space_title: None,
        parent_post_id: None,
        stage_id: None,
        stage_name: None,
        handle: String::new(),
        url: None,
        title: String::new(),
        tagline: None,
        description: None,
        tags: Vec::new(),
        sort_order: 0,
        status: PostStatus::Published,
        content_kind: PostContentKind::Text,
        response_kind: None,
        response_count: 0,
        comments_enabled: false,
        author: None,
        created_at_ms: 0,
        updated_at_ms: 0,
        reaction_total: 0,
        my_reaction_emoji: None,
        reaction_emojis: Vec::new(),
        allowed_reaction_emojis: Vec::new(),
        available_events: Vec::new(),
        room: None,
        can: PostCan {
            vote: can_vote,
            ..PostCan::default()
        },
        document: None,
        poll,
        event: None,
        link: None,
        gallery: Vec::new(),
        curated_contributors: Vec::new(),
        curated_spaces: Vec::new(),
    };
    domain_post_needs_user_attention(&synthetic)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPostDraftKind {
    Text,
    Link,
    Memo,
    Whiteboard,
    OfficeText,
    OfficeSheet,
    OfficeSlides,
    OfficeDrawing,
}

impl From<PostDraftKind> for FfiPostDraftKind {
    fn from(k: PostDraftKind) -> Self {
        match k {
            PostDraftKind::Text => Self::Text,
            PostDraftKind::Link => Self::Link,
            PostDraftKind::Memo => Self::Memo,
            PostDraftKind::Whiteboard => Self::Whiteboard,
            PostDraftKind::OfficeText => Self::OfficeText,
            PostDraftKind::OfficeSheet => Self::OfficeSheet,
            PostDraftKind::OfficeSlides => Self::OfficeSlides,
            PostDraftKind::OfficeDrawing => Self::OfficeDrawing,
        }
    }
}

impl From<FfiPostDraftKind> for PostDraftKind {
    fn from(k: FfiPostDraftKind) -> Self {
        match k {
            FfiPostDraftKind::Text => Self::Text,
            FfiPostDraftKind::Link => Self::Link,
            FfiPostDraftKind::Memo => Self::Memo,
            FfiPostDraftKind::Whiteboard => Self::Whiteboard,
            FfiPostDraftKind::OfficeText => Self::OfficeText,
            FfiPostDraftKind::OfficeSheet => Self::OfficeSheet,
            FfiPostDraftKind::OfficeSlides => Self::OfficeSlides,
            FfiPostDraftKind::OfficeDrawing => Self::OfficeDrawing,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPostDraftPublishState {
    Draft,
    Publishing,
    Failed,
}

impl From<PostDraftPublishState> for FfiPostDraftPublishState {
    fn from(s: PostDraftPublishState) -> Self {
        match s {
            PostDraftPublishState::Draft => Self::Draft,
            PostDraftPublishState::Publishing => Self::Publishing,
            PostDraftPublishState::Failed => Self::Failed,
        }
    }
}

impl From<FfiPostDraftPublishState> for PostDraftPublishState {
    fn from(s: FfiPostDraftPublishState) -> Self {
        match s {
            FfiPostDraftPublishState::Draft => Self::Draft,
            FfiPostDraftPublishState::Publishing => Self::Publishing,
            FfiPostDraftPublishState::Failed => Self::Failed,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpacePostDraft {
    pub id: String,
    pub space_id: String,
    pub parent_id: String,
    pub parent_is_post: bool,
    pub stage_id: Option<String>,
    pub kind: FfiPostDraftKind,
    pub title: String,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub link_url: Option<String>,
    pub initial_markdown: Option<String>,
    pub tags: Vec<String>,
    pub comments_enabled: bool,
    pub publish_immediately: bool,
    pub notify_members: bool,
    pub publish_state: FfiPostDraftPublishState,
    pub last_error: Option<String>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
}

impl From<SpacePostDraft> for FfiSpacePostDraft {
    fn from(d: SpacePostDraft) -> Self {
        Self {
            id: d.id.to_string(),
            space_id: d.space_id.to_string(),
            parent_id: d.parent_id.to_string(),
            parent_is_post: d.parent_is_post,
            stage_id: d.stage_id.map(|id| id.to_string()),
            kind: d.kind.into(),
            title: d.title,
            tagline: d.tagline,
            description: d.description,
            link_url: d.link_url,
            initial_markdown: d.initial_markdown,
            tags: d.tags,
            comments_enabled: d.comments_enabled,
            publish_immediately: d.publish_immediately,
            notify_members: d.notify_members,
            publish_state: d.publish_state.into(),
            last_error: d.last_error,
            created_at_ms: d.created_at_ms,
            updated_at_ms: d.updated_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiUpdatePostRequest {
    pub post_id: String,
    pub display_name: Option<String>,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub tags: Option<Vec<String>>,
    pub comments_enabled: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCreateStandaloneDocumentRequest {
    pub parent_id: String,
    pub display_name: String,
    pub doc_type: DocumentKind,
    pub initial_markdown: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCreatedPostResult {
    pub post: FfiPostItem,
    pub created_document_id: Option<String>,
    pub omissions: Vec<String>,
}

impl From<CreatedPostResult> for FfiCreatedPostResult {
    fn from(r: CreatedPostResult) -> Self {
        Self {
            post: r.post.into(),
            created_document_id: r.created_document_id.map(|id| id.0.to_string()),
            omissions: r.omissions,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiPostReactionSummary {
    pub post_id: String,
    pub total: u32,
    pub emojis: Vec<String>,
    pub my_reaction_emoji: Option<String>,
    pub allowed: Vec<String>,
}

impl From<PostReactionSummary> for FfiPostReactionSummary {
    fn from(r: PostReactionSummary) -> Self {
        Self {
            post_id: r.post_id.to_string(),
            total: r.total,
            emojis: r.emojis,
            my_reaction_emoji: r.my_reaction_emoji,
            allowed: r.allowed,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAlkemioSearchResultType {
    Space,
    Subspace,
    Callout,
    Post,
    Whiteboard,
    Memo,
    CollaboraDocument,
    User,
    Organization,
}

impl From<FfiAlkemioSearchResultType> for AlkemioSearchResultType {
    fn from(t: FfiAlkemioSearchResultType) -> Self {
        match t {
            FfiAlkemioSearchResultType::Space => Self::Space,
            FfiAlkemioSearchResultType::Subspace => Self::Subspace,
            FfiAlkemioSearchResultType::Callout => Self::Callout,
            FfiAlkemioSearchResultType::Post => Self::Post,
            FfiAlkemioSearchResultType::Whiteboard => Self::Whiteboard,
            FfiAlkemioSearchResultType::Memo => Self::Memo,
            FfiAlkemioSearchResultType::CollaboraDocument => Self::CollaboraDocument,
            FfiAlkemioSearchResultType::User => Self::User,
            FfiAlkemioSearchResultType::Organization => Self::Organization,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAlkemioSearchQuery {
    pub terms: Vec<String>,
    pub scope_id: Option<String>,
    pub stage_id: Option<String>,
    pub types: Vec<FfiAlkemioSearchResultType>,
    pub size: u32,
    pub cursors_json: Option<String>,
    #[uniffi(default = [])]
    pub categories: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAlkemioSearchHit {
    pub id: String,
    pub entity_type: String,
    pub title: String,
    pub snippet: Option<String>,
    pub url: Option<String>,
    pub score_millis: u32,
    pub matched_fields: Vec<String>,
    pub space_id: Option<String>,
    pub space_title: Option<String>,
    pub parent_post_id: Option<String>,
    pub parent_post_title: Option<String>,
    pub document_kind: Option<DocumentKind>,
    pub room_id: Option<String>,
}

impl From<AlkemioSearchHit> for FfiAlkemioSearchHit {
    fn from(h: AlkemioSearchHit) -> Self {
        Self {
            id: h.id.to_string(),
            entity_type: h.entity_type,
            title: h.title,
            snippet: h.snippet,
            url: h.url,
            score_millis: h.score_millis,
            matched_fields: h.matched_fields,
            space_id: h.space_id.map(|id| id.to_string()),
            space_title: h.space_title,
            parent_post_id: h.parent_post_id.map(|id| id.to_string()),
            parent_post_title: h.parent_post_title,
            document_kind: h.document_kind,
            room_id: h.room_id.map(|r| r.0.to_string()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAlkemioSearchBucket {
    pub category: String,
    pub total: Option<u32>,
    pub cursor: Option<String>,
    pub hits: Vec<FfiAlkemioSearchHit>,
}

impl From<AlkemioSearchBucket> for FfiAlkemioSearchBucket {
    fn from(b: AlkemioSearchBucket) -> Self {
        Self {
            category: b.category,
            total: b.total,
            cursor: b.cursor,
            hits: b.hits.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiForumCategoryView {
    pub id: String,
    pub handle: String,
    pub title: String,
    pub archived: bool,
    pub can_create_post: bool,
    pub posts: Vec<FfiPostItem>,
}

impl From<ForumCategoryView> for FfiForumCategoryView {
    fn from(c: ForumCategoryView) -> Self {
        Self {
            id: c.id.to_string(),
            handle: c.handle,
            title: c.title,
            archived: c.archived,
            can_create_post: c.can_create_post,
            posts: c.posts.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiForumView {
    pub id: String,
    pub can_read: bool,
    pub categories: Vec<FfiForumCategoryView>,
}

impl From<ForumView> for FfiForumView {
    fn from(f: ForumView) -> Self {
        Self {
            id: f.id.to_string(),
            can_read: f.can_read,
            categories: f.categories.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceApplicationResult {
    pub space_id: String,
    pub status: FfiSpaceMembershipStatus,
    pub request_id: Option<String>,
}

impl From<SpaceApplicationResult> for FfiSpaceApplicationResult {
    fn from(r: SpaceApplicationResult) -> Self {
        Self {
            space_id: r.space_id.to_string(),
            status: r.status.into(),
            request_id: r.request_id.map(|id| id.to_string()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiWatchedSpaceRoom {
    pub room_id: String,
    pub space_id: String,
    pub kind: FfiRoomKind,
    pub title: String,
    pub watched_at_ms: i64,
}

impl From<WatchedSpaceRoom> for FfiWatchedSpaceRoom {
    fn from(w: WatchedSpaceRoom) -> Self {
        Self {
            room_id: w.room_id.0.to_string(),
            space_id: w.space_id.to_string(),
            kind: w.kind.into(),
            title: w.title,
            watched_at_ms: w.watched_at_ms,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSpaceLiveContext {
    pub space_id: Option<String>,
    pub post_id: Option<String>,
    pub forum_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
#[allow(clippy::large_enum_variant)]
pub enum FfiSpaceLiveEvent {
    NotificationsUnreadCountChanged {
        count: u32,
    },
    SpaceActivityCreated {
        space_id: String,
        activity: FfiSpaceActivityItem,
    },
    PostChanged {
        post: FfiPostItem,
    },
    ResponseCreated {
        parent_post_id: String,
        response: FfiPostItem,
    },
    ForumDiscussionCreated {
        forum_id: String,
        post: FfiPostItem,
    },
}

impl From<SpaceLiveEvent> for FfiSpaceLiveEvent {
    fn from(e: SpaceLiveEvent) -> Self {
        match e {
            SpaceLiveEvent::NotificationsUnreadCountChanged { count } => {
                Self::NotificationsUnreadCountChanged { count }
            }
            SpaceLiveEvent::SpaceActivityCreated { space_id, activity } => {
                Self::SpaceActivityCreated {
                    space_id: space_id.to_string(),
                    activity: activity.into(),
                }
            }
            SpaceLiveEvent::PostChanged { post } => Self::PostChanged { post: post.into() },
            SpaceLiveEvent::ResponseCreated {
                parent_post_id,
                response,
            } => Self::ResponseCreated {
                parent_post_id: parent_post_id.to_string(),
                response: response.into(),
            },
            SpaceLiveEvent::ForumDiscussionCreated { forum_id, post } => {
                Self::ForumDiscussionCreated {
                    forum_id: forum_id.to_string(),
                    post: post.into(),
                }
            }
        }
    }
}

#[uniffi::export(callback_interface)]
pub trait FfiSpaceLiveEventListener: Send + Sync {
    /// A `None` event indicates lagged delivery; the shell should refresh its active Space/Activity views.
    fn on_space_live_event(&self, event: Option<FfiSpaceLiveEvent>);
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

    pub async fn set_room_interest_slot(
        &self,
        slot: String,
        room_uuid: Option<String>,
        kind: FfiRoomKind,
    ) -> Result<(), FfiError> {
        let rid = room_uuid
            .as_deref()
            .map(|raw| parse_uuid(raw, "room_uuid").map(RoomId))
            .transpose()?;
        Ok(self
            .engine
            .set_room_interest_slot(&slot, rid, ffi_room_kind_to_domain(kind))
            .await?)
    }

    pub async fn clear_all_room_interest_slots(&self) -> Result<(), FfiError> {
        Ok(self.engine.clear_all_room_interest_slots().await?)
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

    pub async fn resolve_alkemio_link(
        &self,
        url: String,
    ) -> Result<FfiAlkemioLinkTarget, FfiError> {
        Ok(self.engine.resolve_alkemio_link(&url).await?.into())
    }

    pub async fn resolve_document_target(
        &self,
        document_uuid: String,
    ) -> Result<Option<FfiResolvedDocumentTarget>, FfiError> {
        let did = DocumentId(parse_uuid(&document_uuid, "document_uuid")?);
        Ok(self
            .engine
            .resolve_document_target(did)
            .await?
            .map(Into::into))
    }

    pub async fn fetch_document_pdf(
        &self,
        document_uuid: String,
    ) -> Result<FfiCachedPdfDocument, FfiError> {
        let did = DocumentId(parse_uuid(&document_uuid, "document_uuid")?);
        Ok(self.engine.fetch_document_pdf(did).await?.into())
    }

    pub async fn reload_document_pdf(
        &self,
        document_uuid: String,
    ) -> Result<FfiCachedPdfDocument, FfiError> {
        let did = DocumentId(parse_uuid(&document_uuid, "document_uuid")?);
        Ok(self.engine.reload_document_pdf(did).await?.into())
    }

    pub async fn evict_space_local_state(
        &self,
        space_uuid: String,
        space_room_uuids: Vec<String>,
    ) -> Result<(), FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        let mut rooms = Vec::with_capacity(space_room_uuids.len());
        for raw in space_room_uuids {
            rooms.push(RoomId(parse_uuid(&raw, "space_room_uuid")?));
        }
        Ok(self.engine.evict_space_local_state(sid, &rooms).await?)
    }

    pub fn save_post_draft(&self, draft: FfiSpacePostDraft) -> Result<FfiSpacePostDraft, FfiError> {
        let id = if draft.id.trim().is_empty() {
            Uuid::nil()
        } else {
            parse_uuid(&draft.id, "draft.id")?
        };
        let space_id = parse_uuid(&draft.space_id, "draft.space_id")?;
        let parent_id = parse_uuid(&draft.parent_id, "draft.parent_id")?;
        let stage_id = draft
            .stage_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "draft.stage_id"))
            .transpose()?;
        let saved = self.engine.save_post_draft(SpacePostDraft {
            id,
            space_id,
            parent_id,
            parent_is_post: draft.parent_is_post,
            stage_id,
            kind: draft.kind.into(),
            title: draft.title,
            tagline: draft.tagline,
            description: draft.description,
            link_url: draft.link_url,
            initial_markdown: draft.initial_markdown,
            tags: draft.tags,
            comments_enabled: draft.comments_enabled,
            publish_immediately: draft.publish_immediately,
            notify_members: draft.notify_members,
            publish_state: draft.publish_state.into(),
            last_error: draft.last_error,
            created_at_ms: draft.created_at_ms,
            updated_at_ms: draft.updated_at_ms,
        })?;
        Ok(saved.into())
    }

    pub fn list_post_drafts(
        &self,
        space_uuid: Option<String>,
    ) -> Result<Vec<FfiSpacePostDraft>, FfiError> {
        let sid = space_uuid
            .as_deref()
            .map(|raw| parse_uuid(raw, "space_uuid"))
            .transpose()?;
        Ok(self
            .engine
            .list_post_drafts(sid)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn delete_post_draft(&self, draft_uuid: String) -> Result<bool, FfiError> {
        let id = parse_uuid(&draft_uuid, "draft_uuid")?;
        Ok(self.engine.delete_post_draft(id)?)
    }

    pub async fn publish_post_draft(
        &self,
        draft_uuid: String,
    ) -> Result<FfiCreatedPostResult, FfiError> {
        let id = parse_uuid(&draft_uuid, "draft_uuid")?;
        Ok(self.engine.publish_post_draft(id).await?.into())
    }

    pub async fn create_standalone_document(
        &self,
        req: FfiCreateStandaloneDocumentRequest,
    ) -> Result<FfiSpaceDocumentSummary, FfiError> {
        let parent_id = parse_uuid(&req.parent_id, "parent_id")?;
        Ok(self
            .engine
            .create_standalone_document(CreateStandaloneDocumentRequest {
                parent_id,
                display_name: req.display_name,
                doc_type: req.doc_type,
                initial_markdown: req.initial_markdown,
            })
            .await?
            .into())
    }

    pub async fn update_post(&self, req: FfiUpdatePostRequest) -> Result<FfiPostItem, FfiError> {
        let post_id = parse_uuid(&req.post_id, "post_id")?;
        Ok(self
            .engine
            .update_post(UpdatePostRequest {
                post_id,
                display_name: req.display_name,
                tagline: req.tagline,
                description: req.description,
                tags: req.tags,
                comments_enabled: req.comments_enabled,
            })
            .await?
            .into())
    }

    pub async fn delete_post(&self, post_uuid: String) -> Result<String, FfiError> {
        let pid = parse_uuid(&post_uuid, "post_uuid")?;
        Ok(self.engine.delete_post(pid).await?.to_string())
    }

    pub async fn set_post_status(
        &self,
        post_uuid: String,
        event: String,
        notify: Option<bool>,
    ) -> Result<FfiPostItem, FfiError> {
        let pid = parse_uuid(&post_uuid, "post_uuid")?;
        Ok(self
            .engine
            .set_post_status(pid, &event, notify)
            .await?
            .into())
    }

    pub async fn react_to_post(
        &self,
        post_uuid: String,
        emoji: Option<String>,
    ) -> Result<FfiPostReactionSummary, FfiError> {
        let pid = parse_uuid(&post_uuid, "post_uuid")?;
        Ok(self
            .engine
            .react_to_post(pid, emoji.as_deref())
            .await?
            .into())
    }

    pub async fn search_alkemio(
        &self,
        query: FfiAlkemioSearchQuery,
    ) -> Result<Vec<FfiAlkemioSearchBucket>, FfiError> {
        let scope_id = query
            .scope_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "scope_id"))
            .transpose()?;
        let stage_id = query
            .stage_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "stage_id"))
            .transpose()?;
        Ok(self
            .engine
            .search_alkemio(AlkemioSearchQuery {
                terms: query.terms,
                scope_id,
                stage_id,
                categories: query.categories,
                types: query.types.into_iter().map(Into::into).collect(),
                size: query.size,
                cursors_json: query.cursors_json,
            })
            .await?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub async fn apply_to_space(
        &self,
        space_uuid: String,
        answers: Vec<FfiSpaceApplicationAnswer>,
    ) -> Result<FfiSpaceApplicationResult, FfiError> {
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        let domain_answers: Vec<SpaceApplicationAnswer> =
            answers.into_iter().map(Into::into).collect();
        Ok(self
            .engine
            .apply_to_space(sid, domain_answers)
            .await?
            .into())
    }

    pub fn mark_activity_item_opened(
        &self,
        notification_uuid: String,
        opened: bool,
    ) -> Result<(), FfiError> {
        let nid = parse_uuid(&notification_uuid, "notification_uuid")?;
        Ok(self.engine.mark_activity_item_opened(nid, opened)?)
    }

    pub fn list_opened_activity_item_ids(&self) -> Result<Vec<String>, FfiError> {
        Ok(self
            .engine
            .list_opened_activity_item_ids()?
            .into_iter()
            .map(|id| id.to_string())
            .collect())
    }

    pub async fn subscribe_space_live_events(
        &self,
        listener: Box<dyn FfiSpaceLiveEventListener>,
    ) -> Result<Arc<FfiSubscription>, FfiError> {
        self.subscribe_core_events(move |event| match event {
            Some(CoreEvent::SpaceLiveUpdate(live)) => {
                listener.on_space_live_event(Some((*live).into()));
            }
            None => listener.on_space_live_event(None),
            _ => {}
        })
    }

    pub async fn get_platform_forum(&self) -> Result<Option<FfiForumView>, FfiError> {
        Ok(self.engine.get_platform_forum().await?.map(Into::into))
    }

    pub async fn set_room_watched(
        &self,
        room_uuid: String,
        space_uuid: String,
        kind: FfiRoomKind,
        title: String,
        watched: bool,
    ) -> Result<(), FfiError> {
        let rid = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let sid = parse_uuid(&space_uuid, "space_uuid")?;
        Ok(self
            .engine
            .set_room_watched(rid, sid, ffi_room_kind_to_domain(kind), &title, watched)
            .await?)
    }

    pub fn is_room_watched(&self, room_uuid: String) -> Result<bool, FfiError> {
        let rid = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        Ok(self.engine.is_room_watched(rid)?)
    }

    pub fn list_watched_space_rooms(
        &self,
        space_uuid: Option<String>,
    ) -> Result<Vec<FfiWatchedSpaceRoom>, FfiError> {
        let sid = space_uuid
            .as_deref()
            .map(|raw| parse_uuid(raw, "space_uuid"))
            .transpose()?;
        Ok(self
            .engine
            .list_watched_space_rooms(sid)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub async fn set_live_context(&self, context: FfiSpaceLiveContext) -> Result<(), FfiError> {
        let space_id = context
            .space_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "space_id"))
            .transpose()?;
        let post_id = context
            .post_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "post_id"))
            .transpose()?;
        let forum_id = context
            .forum_id
            .as_deref()
            .map(|raw| parse_uuid(raw, "forum_id"))
            .transpose()?;
        Ok(self
            .engine
            .set_live_context(SpaceLiveContext {
                space_id,
                post_id,
                forum_id,
            })
            .await?)
    }
}
