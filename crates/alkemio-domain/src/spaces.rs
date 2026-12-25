// SPDX-License-Identifier: EUPL-1.2

use std::collections::HashSet;
use std::fmt;

use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{DocumentId, DocumentKind, RoomId, RoomKind, TimelineItem};

/// Alkemio Space entity kind (`boot.graphql` `enum SpaceKind`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpaceKind {
    Space,
    KnowledgeBase,
    Pack,
    Homepage,
    Forum,
}

/// Lifecycle status of a Space (`boot.graphql` `enum SpaceStatus`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpaceStatus {
    Active,
    Demo,
    Archived,
    Inactive,
}

/// Visibility audience of a Space (`boot.graphql` `enum Audience`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpaceAudience {
    Public,
    Registered,
    Restricted,
}

/// Viewer's membership state on a Space (`membership_invite.graphql` `enum MembershipStatus`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SpaceMembershipStatus {
    None,
    Member,
    Invited,
    Applied,
}

/// Viewer capabilities on a Space (`boot.graphql` `type SpaceCan`).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceCan {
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

/// Authored stage inside a Space (`boot.graphql` `type Stage`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceStage {
    pub id: Uuid,
    pub name: String,
    pub description: Option<String>,
    pub sort_order: i32,
    pub is_current: bool,
    pub is_hidden: bool,
}

/// Ancestor or target Space joined as a consequence of joining/accepting (`JoiningSpace`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct JoiningSpacePreview {
    pub display_name: String,
    pub url: String,
}

/// Viewer membership summary & pre-join consequences for a Space.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceMembershipSummary {
    pub status: Option<SpaceMembershipStatus>,
    pub roles: Vec<String>,
    pub request_id: Option<Uuid>,
    pub request_available_events: Vec<String>,
    pub would_join: Vec<JoiningSpacePreview>,
}

/// Lightweight person/actor reference embedded in Space leads, Post authors, or Members.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceActorSummary {
    pub id: Uuid,
    pub display_name: String,
    pub handle: Option<String>,
    pub actor_type: String,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
}

/// Compact Space summary cached in SQLite for fast Spaces switcher, lens rail, and `⌘K`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct SpaceSummary {
    pub id: Uuid,
    pub parent_id: Option<Uuid>,
    pub parent_title: Option<String>,
    pub handle: String,
    pub display_name: String,
    pub tagline: Option<String>,
    pub url: Option<String>,
    pub kind: SpaceKind,
    pub status: SpaceStatus,
    pub depth: u32,
    pub audience: Option<SpaceAudience>,
    pub member_count: Option<u32>,
    pub current_stage_name: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub is_pinned_local: bool,
    pub last_participated_at_ms: Option<i64>,
}

impl Default for SpaceSummary {
    fn default() -> Self {
        Self {
            id: Uuid::nil(),
            parent_id: None,
            parent_title: None,
            handle: String::new(),
            display_name: String::new(),
            tagline: None,
            url: None,
            kind: SpaceKind::Space,
            status: SpaceStatus::Active,
            depth: 0,
            audience: None,
            member_count: None,
            current_stage_name: None,
            avatar_monogram: String::new(),
            avatar_color_index: 0,
            is_pinned_local: false,
            last_participated_at_ms: None,
        }
    }
}

/// Full Space orientation & capability payload (`Outline` sheet + one-time `Welcome` sheet + lens header).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceDetail {
    pub summary: SpaceSummary,
    pub description: Option<String>,
    pub tags: Vec<String>,
    pub stages: Vec<SpaceStage>,
    pub current_stage_id: Option<Uuid>,
    pub subspaces: Vec<SpaceSummary>,
    pub leads: Vec<SpaceActorSummary>,
    pub host: Option<SpaceActorSummary>,
    /// External video meeting URL (e.g. Jitsi) — NEVER disguised as an in-app LiveKit call.
    pub video_call_url: Option<String>,
    /// Optional Matrix Updates room discovered via `subtree(kinds: ["updates"])`.
    pub updates_room_id: Option<RoomId>,
    pub membership: SpaceMembershipSummary,
    pub can: SpaceCan,
}

/// Post lifecycle status (`posts.graphql` `enum PostStatus`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PostStatus {
    Draft,
    Published,
    Archived,
}

/// Post ordering (`posts.graphql` `enum PostOrder`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PostOrder {
    Manual,
    Newest,
    Oldest,
    MostActive,
}

/// Viewer capabilities on a Post (`posts.graphql` `type PostCan`).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostCan {
    pub read: bool,
    pub update: bool,
    pub delete: bool,
    pub respond: bool,
    pub read_all_responses: bool,
    pub comment: bool,
    pub react: bool,
    pub vote: bool,
}

/// Typed `Post.contentKind` (`posts.graphql`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PostContentKind {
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

impl PostContentKind {
    pub fn from_wire(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "text" => Self::Text,
            "document" => Self::Document,
            "cta" => Self::Cta,
            "gallery" => Self::Gallery,
            "poll" => Self::Poll,
            "event" => Self::Event,
            "contributors" => Self::Contributors,
            "spaces" => Self::Spaces,
            "form" => Self::Form,
            "form_response" => Self::FormResponse,
            "task_board" => Self::TaskBoard,
            _ => Self::Unknown,
        }
    }
}

/// Document summary attached to a `DocumentContent` Post.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceDocumentSummary {
    pub id: DocumentId,
    pub doc_type: DocumentKind,
    pub engine: String,
    pub title: String,
    pub url: Option<String>,
    pub preview_url: Option<String>,
    pub can_read: bool,
    pub can_edit: bool,
    pub updated_at_ms: i64,
}

/// Authenticated Collabora Online WOPI session minted via `Mutation.openDocument(id)` (`ADR-0018`).
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct WopiDocumentSession {
    pub document_id: DocumentId,
    pub doc_type: DocumentKind,
    pub title: String,
    /// Validated HTTPS (or loopback HTTP for local dev) Collabora WOPI editor URL.
    pub editor_url: String,
    /// Short-lived WOPI `access_token` (redacted in `Debug` output).
    pub token: String,
    /// ISO-8601 expiry timestamp from `DocumentSession.expiresAt`.
    pub expires_at: String,
    /// Parsed absolute expiry in Unix milliseconds for deterministic client reconnect timers.
    pub expires_at_ms: i64,
    pub edit_denied_reason: Option<String>,
    pub can_edit: bool,
}

impl fmt::Debug for WopiDocumentSession {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("WopiDocumentSession")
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

/// Surrounding timeline slice returned by Matrix `/rooms/{roomId}/context/{eventId}` (`ADR-0018`).
/// Returned directly without mutating the contiguous SQLite timeline cache so historical slices
/// never create silent gaps or overwrite local edits/redactions.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoomMessageContextPage {
    pub items: Vec<TimelineItem>,
    pub target_event_found: bool,
    pub start_token: Option<String>,
    pub end_token: Option<String>,
}

/// Poll status (`posts.graphql` `enum PollStatus`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PollStatus {
    Open,
    Closed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PollOptionItem {
    pub id: Uuid,
    pub value: String,
    pub sort_order: i32,
    pub votes: Option<u32>,
    pub percentage: Option<u32>,
    pub mine: bool,
}

/// Mirrors `server-go`'s `PollDocument.ResultsVisible` (`internal/app/post_content.go:73,131`):
/// missing/unspecified defaults to `Visible`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum PollResultsVisibility {
    #[default]
    Visible,
    TotalOnly,
    Hidden,
}

impl PollResultsVisibility {
    pub fn from_wire(raw: Option<&str>) -> Self {
        match raw
            .map(str::trim)
            .unwrap_or_default()
            .to_ascii_lowercase()
            .as_str()
        {
            "hidden" => Self::Hidden,
            "total-only" | "total_only" => Self::TotalOnly,
            _ => Self::Visible,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PollContentView {
    pub question: String,
    pub status: PollStatus,
    pub deadline_ms: Option<i64>,
    pub options: Vec<PollOptionItem>,
    pub total_votes: Option<u32>,
    pub my_votes: Vec<Uuid>,
    pub allows_multiple: bool,
    pub min_choices: u32,
    /// Maximum selectable options (`0` means unlimited).
    pub max_choices: u32,
    /// Mirrors `server-go`'s `PollDocument.ResultsVisible` (`Visible` by default when omitted).
    #[serde(default)]
    pub results_visibility: PollResultsVisibility,
}

/// Returns `true` when per-option poll counts/percentages should be displayed, matching
/// `server-go`'s `PollResults` (`internal/app/post_content.go:98-126`): requires the server to
/// have supplied option counts (`has_option_counts`) AND either `Visible` or `has_voted`.
pub fn should_show_poll_results(
    has_voted: bool,
    results_visibility: PollResultsVisibility,
    has_option_counts: bool,
) -> bool {
    has_option_counts && (results_visibility == PollResultsVisibility::Visible || has_voted)
}

/// Returns `true` when the poll's total voter count should be displayed, matching `server-go`'s
/// `PollResults`: shown whenever the server sent a total and visibility is not `Hidden` (or the
/// user has voted).
pub fn should_show_poll_total(
    has_voted: bool,
    results_visibility: PollResultsVisibility,
    has_total: bool,
) -> bool {
    has_total && (results_visibility != PollResultsVisibility::Hidden || has_voted)
}

/// Responsive 4-tier layout mode for a docked Memo alongside its owning object and Discussion
/// (`docs/SPACES-UX-CONCEPT.md` §2, measured in logical window content width before subtracting
/// the rail and sidebar).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DockedMemoLayoutMode {
    /// `>= 1640`: Rail + working-list sidebar + full reference + Memo + side-by-side Discussion.
    FullWorkbench,
    /// `1340..=1639`: Rail + full reference + Memo + side-by-side Discussion (sidebar auto-hidden).
    AutoHideSidebar,
    /// `1000..=1339`: Rail + 1-line reference strip + Memo + side-by-side Discussion (sidebar hidden).
    ReferenceStripSideDiscussion,
    /// `< 1000`: Rail + 1-line reference strip + Memo + attached Discussion overlay drawer.
    ReferenceStripOverlayDrawer,
}

/// Resolves the canonical 4-tier docked Memo layout mode from logical window content width.
pub fn resolve_docked_memo_layout(window_width_logical: u32) -> DockedMemoLayoutMode {
    if window_width_logical >= 1640 {
        DockedMemoLayoutMode::FullWorkbench
    } else if window_width_logical >= 1340 {
        DockedMemoLayoutMode::AutoHideSidebar
    } else if window_width_logical >= 1000 {
        DockedMemoLayoutMode::ReferenceStripSideDiscussion
    } else {
        DockedMemoLayoutMode::ReferenceStripOverlayDrawer
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct EventContentView {
    pub starts_at: Option<String>,
    pub ends_at: Option<String>,
    pub starts_on: Option<String>,
    pub ends_on: Option<String>,
    pub all_day: bool,
    pub timezone: Option<String>,
    pub location: Option<String>,
    pub event_type: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinkContentView {
    pub url: String,
    pub title: Option<String>,
    pub description: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GalleryImageView {
    pub url: String,
    pub mime: String,
    pub alt: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostRoomRef {
    pub id: RoomId,
    pub kind: RoomKind,
    pub message_count: u32,
    pub last_message_at_ms: Option<i64>,
    pub can_create_message: bool,
    pub can_react: bool,
}

/// Unified Space Post / Callout / Structured Response DTO (`posts.graphql`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostItem {
    pub id: Uuid,
    pub space_id: Option<Uuid>,
    pub space_title: Option<String>,
    pub parent_post_id: Option<Uuid>,
    pub stage_id: Option<Uuid>,
    pub stage_name: Option<String>,
    pub handle: String,
    pub url: Option<String>,
    pub title: String,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub tags: Vec<String>,
    pub sort_order: i32,
    pub status: PostStatus,
    pub content_kind: PostContentKind,
    pub response_kind: Option<String>,
    pub response_count: u32,
    pub comments_enabled: bool,
    pub author: Option<SpaceActorSummary>,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub reaction_total: u32,
    pub my_reaction_emoji: Option<String>,
    pub room: Option<PostRoomRef>,
    pub can: PostCan,
    pub document: Option<SpaceDocumentSummary>,
    pub poll: Option<PollContentView>,
    pub event: Option<EventContentView>,
    pub link: Option<LinkContentView>,
    pub gallery: Vec<GalleryImageView>,
    pub curated_contributors: Vec<SpaceActorSummary>,
    pub curated_spaces: Vec<SpaceSummary>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PostPage {
    pub items: Vec<PostItem>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

/// Activity entry returned by `activity(mine: true)` or `spaceActivity(space)`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceActivityItem {
    pub id: Uuid,
    pub kind: String,
    pub actor: Option<SpaceActorSummary>,
    pub space_id: Option<Uuid>,
    pub space_title: Option<String>,
    pub subject_id: Option<Uuid>,
    pub subject_type: Option<String>,
    pub subject_doc_type: Option<DocumentKind>,
    pub subject_title: Option<String>,
    pub created_at_ms: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceActivityPage {
    pub items: Vec<SpaceActivityItem>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceMemberItem {
    pub id: Uuid,
    pub actor: SpaceActorSummary,
    pub roles: Vec<String>,
    pub joined_at_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SpaceMemberPage {
    pub items: Vec<SpaceMemberItem>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

/// Kind of object surfaced in the automatic "Continue working" shelf (`ADR-0018`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WorkObjectKind {
    Post,
    Response,
    Memo,
    Whiteboard,
    OfficeDoc,
    Pdf,
    Space,
}

/// Choice-bound display hint mode for inline & detail Polls (shared across all 5 clients).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PollChoiceHintKind {
    ExactOne,
    ExactCount,
    Range,
    AtLeast,
}

/// Pure Rust evaluation of poll selection bounds (`max_choices == 0` with `allows_multiple` = unlimited).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PollSelectionEvaluation {
    pub can_submit: bool,
    pub effective_min: u32,
    /// `0` means unlimited multi-select.
    pub effective_max: u32,
    pub hint_kind: PollChoiceHintKind,
}

pub fn evaluate_poll_selection(
    min_choices: u32,
    max_choices: u32,
    allows_multiple: bool,
    selected_count: u32,
) -> PollSelectionEvaluation {
    let effective_min = if !allows_multiple {
        1
    } else {
        min_choices.max(1)
    };
    let effective_max = if !allows_multiple {
        1
    } else if max_choices == 0 {
        0
    } else {
        max_choices.max(effective_min)
    };
    let can_submit =
        selected_count >= effective_min && (effective_max == 0 || selected_count <= effective_max);
    let hint_kind = if effective_max == 1 && effective_min == 1 {
        PollChoiceHintKind::ExactOne
    } else if effective_max == 0 {
        PollChoiceHintKind::AtLeast
    } else if effective_min == effective_max {
        PollChoiceHintKind::ExactCount
    } else {
        PollChoiceHintKind::Range
    };
    PollSelectionEvaluation {
        can_submit,
        effective_min,
        effective_max,
        hint_kind,
    }
}

/// Navigation decision for an isolated Collabora Online (`WOPI`) WebView (`ADR-0018`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WopiNavigationDecision {
    AllowInFrame,
    OpenExternalBrowser,
    Block,
}

fn is_loopback_host(host: &str) -> bool {
    let h = host.trim().to_ascii_lowercase();
    matches!(h.as_str(), "localhost" | "127.0.0.1" | "::1" | "[::1]")
}

/// Single security-audited WOPI navigation policy shared across WKWebView, Android WebView, and QtWebEngine.
/// - Rejects any URL carrying embedded credentials (`user:pass@`).
/// - Allows exact same-origin (`scheme`, `host`, `port`) navigations and `about:blank` / same-origin `blob:` inside the frame.
/// - Blocks all cross-origin subframe loads and non-user-initiated redirects.
/// - Opens cross-origin `https:` links externally ONLY when `is_main_frame && is_user_initiated`
///   (and loopback `http:` links ONLY when `editor_url` itself is loopback `http:`).
pub fn evaluate_wopi_navigation(
    editor_url: &str,
    target_url: &str,
    is_main_frame: bool,
    is_user_initiated: bool,
) -> WopiNavigationDecision {
    let Ok(editor) = url::Url::parse(editor_url.trim()) else {
        return WopiNavigationDecision::Block;
    };
    if !editor.username().is_empty() || editor.password().is_some() {
        return WopiNavigationDecision::Block;
    }
    let editor_is_loopback_http =
        editor.scheme() == "http" && editor.host_str().is_some_and(is_loopback_host);
    if editor.scheme() != "https" && !editor_is_loopback_http {
        return WopiNavigationDecision::Block;
    }

    let trimmed_target = target_url.trim();
    if trimmed_target.eq_ignore_ascii_case("about:blank") {
        return WopiNavigationDecision::AllowInFrame;
    }
    let Ok(target) = url::Url::parse(trimmed_target) else {
        return WopiNavigationDecision::Block;
    };
    if !target.username().is_empty() || target.password().is_some() {
        return WopiNavigationDecision::Block;
    }
    if target.scheme() == "blob" {
        return if trimmed_target
            .strip_prefix("blob:")
            .and_then(|inner| url::Url::parse(inner).ok())
            .is_some_and(|inner| {
                inner.username().is_empty()
                    && inner.password().is_none()
                    && inner.origin() == editor.origin()
            }) {
            WopiNavigationDecision::AllowInFrame
        } else {
            WopiNavigationDecision::Block
        };
    }
    if !matches!(target.scheme(), "https" | "http") {
        return WopiNavigationDecision::Block;
    }
    if target.origin() == editor.origin() {
        return WopiNavigationDecision::AllowInFrame;
    }
    if !is_main_frame || !is_user_initiated {
        return WopiNavigationDecision::Block;
    }
    if target.scheme() == "https" {
        return WopiNavigationDecision::OpenExternalBrowser;
    }
    if editor_is_loopback_http && target.host_str().is_some_and(is_loopback_host) {
        return WopiNavigationDecision::OpenExternalBrowser;
    }
    WopiNavigationDecision::Block
}

/// Proactive WOPI token refresh delay in milliseconds (20-minute lead before expiry).
/// Returns `None` when the token is missing, expired, or has `<= 120s` remaining (preventing spin loops);
/// for short-lived tokens (`2..20 min` remaining), schedules one refresh at half the remaining lifetime.
pub fn compute_wopi_refresh_delay_ms(expires_at_ms: i64, now_ms: i64) -> Option<u64> {
    const LEAD_MS: i64 = 20 * 60 * 1000;
    const MIN_SAFE_REMAINING_MS: i64 = 2 * 60 * 1000;
    if expires_at_ms <= now_ms {
        return None;
    }
    let remaining = expires_at_ms.saturating_sub(now_ms);
    if remaining <= MIN_SAFE_REMAINING_MS {
        return None;
    }
    if remaining <= LEAD_MS {
        return Some((remaining / 2) as u64);
    }
    Some((remaining - LEAD_MS) as u64)
}

/// Natural token-lifetime-bounded retry delay (60s) when a background WOPI refresh fails.
/// Returns `None` once the current token has expired (no arbitrary retry count cap).
pub fn compute_wopi_retry_delay_ms(expires_at_ms: i64, now_ms: i64) -> Option<u64> {
    if expires_at_ms > now_ms {
        Some(60_000)
    } else {
        None
    }
}

/// Validates a canonical Alkemio web URL for the WOPI `"Open in browser"` button.
/// NEVER returns `editor_url` or any URL carrying `access_token=` / `WOPISrc=` / credentials.
pub fn safe_wopi_browser_url(canonical_web_url: Option<&str>, editor_url: &str) -> Option<String> {
    let raw = canonical_web_url?.trim();
    if raw.is_empty() || raw == editor_url.trim() {
        return None;
    }
    let parsed = url::Url::parse(raw).ok()?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    let is_loopback_http =
        parsed.scheme() == "http" && parsed.host_str().is_some_and(is_loopback_host);
    if parsed.scheme() != "https" && !is_loopback_http {
        return None;
    }
    if parsed
        .query_pairs()
        .any(|(k, _)| k.eq_ignore_ascii_case("access_token") || k.eq_ignore_ascii_case("wopisrc"))
    {
        return None;
    }
    Some(parsed.to_string())
}

/// Single entry in the "Continue working" shelf merged from local drafts, local recents,
/// and cross-device `activity(mine: true)`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct ContinueWorkingItem {
    pub object_id: Uuid,
    pub kind: WorkObjectKind,
    pub title: String,
    pub space_id: Option<Uuid>,
    pub space_title: Option<String>,
    pub is_local_draft: bool,
    pub touched_at_ms: i64,
}

impl Default for ContinueWorkingItem {
    fn default() -> Self {
        Self {
            object_id: Uuid::nil(),
            kind: WorkObjectKind::Post,
            title: String::new(),
            space_id: None,
            space_title: None,
            is_local_draft: false,
            touched_at_ms: 0,
        }
    }
}

/// Per-lens saved navigation & first-visit welcome state persisted locally in SQLite.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct SpaceLensState {
    pub space_id: Uuid,
    pub active_stage_id: Option<Uuid>,
    pub active_post_id: Option<Uuid>,
    pub active_response_id: Option<Uuid>,
    pub welcomed_at_ms: Option<i64>,
    pub updated_at_ms: i64,
}

/// Deterministically merges local unfinished drafts, local recently-opened work objects,
/// and cross-device personal activity (`activity(mine: true)`):
/// - Deduplicates by `(kind, object_id)` keeping the highest `touched_at_ms` and preserving
///   `is_local_draft = true` if a local draft exists.
/// - Places local unfinished drafts first, then sorts strictly by `touched_at_ms DESC`.
pub fn merge_continue_working_items(
    local_drafts: Vec<ContinueWorkingItem>,
    local_recents: Vec<ContinueWorkingItem>,
    remote_activity: Vec<ContinueWorkingItem>,
    limit: usize,
) -> Vec<ContinueWorkingItem> {
    if limit == 0 {
        return Vec::new();
    }
    let mut merged: Vec<ContinueWorkingItem> = Vec::new();
    let mut index_by_key: HashSet<(WorkObjectKind, Uuid)> = HashSet::new();

    for mut item in local_drafts
        .into_iter()
        .chain(local_recents)
        .chain(remote_activity)
    {
        if item.title.trim().is_empty() {
            continue;
        }
        let key = (item.kind, item.object_id);
        if index_by_key.insert(key) {
            merged.push(item);
        } else if let Some(existing) = merged
            .iter_mut()
            .find(|e| e.kind == item.kind && e.object_id == item.object_id)
        {
            if item.touched_at_ms > existing.touched_at_ms {
                let keep_draft = existing.is_local_draft || item.is_local_draft;
                if item.space_title.is_none() {
                    item.space_title = existing.space_title.clone();
                }
                if item.space_id.is_none() {
                    item.space_id = existing.space_id;
                }
                item.is_local_draft = keep_draft;
                *existing = item;
            } else {
                existing.is_local_draft |= item.is_local_draft;
                if existing.space_title.is_none() {
                    existing.space_title = item.space_title;
                }
                if existing.space_id.is_none() {
                    existing.space_id = item.space_id;
                }
            }
        }
    }

    merged.sort_by(|a, b| {
        b.is_local_draft
            .cmp(&a.is_local_draft)
            .then_with(|| b.touched_at_ms.cmp(&a.touched_at_ms))
            .then_with(|| a.object_id.cmp(&b.object_id))
    });
    merged.truncate(limit);
    merged
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn post_and_document_wire_kind_mapping_is_complete() {
        assert_eq!(PostContentKind::from_wire("poll"), PostContentKind::Poll);
        assert_eq!(
            PostContentKind::from_wire("TASK_BOARD"),
            PostContentKind::TaskBoard
        );
        assert_eq!(
            PostContentKind::from_wire("unknown_future"),
            PostContentKind::Unknown
        );

        assert!(DocumentKind::from_wire("OFFICE_SHEET").is_office_wopi());
        assert!(DocumentKind::from_wire("OFFICE_TEXT").is_office_wopi());
        assert!(DocumentKind::from_wire("PDF").is_pdf());
        assert!(!DocumentKind::from_wire("RICHTEXT").is_office_wopi());
        assert!(!DocumentKind::from_wire("EXCALIDRAW").is_office_wopi());
        assert_eq!(
            DocumentKind::from_engine_and_type("yjs", "RICHTEXT"),
            Some(DocumentKind::Memo)
        );
        assert_eq!(
            DocumentKind::from_engine_and_type("wopi", "OFFICE_SHEET"),
            Some(DocumentKind::OfficeSheet)
        );
        assert_eq!(
            DocumentKind::from_engine_and_type("file", "PDF"),
            Some(DocumentKind::Pdf)
        );
    }

    #[test]
    fn poll_selection_and_wopi_policy_helpers_match_contracts() {
        let s1 = evaluate_poll_selection(1, 1, false, 1);
        assert!(s1.can_submit);
        assert_eq!(s1.hint_kind, PollChoiceHintKind::ExactOne);

        let u0 = evaluate_poll_selection(2, 0, true, 1);
        assert!(!u0.can_submit);
        assert_eq!(u0.hint_kind, PollChoiceHintKind::AtLeast);
        assert_eq!(u0.effective_max, 0);
        assert!(evaluate_poll_selection(2, 0, true, 5).can_submit);

        let r = evaluate_poll_selection(1, 3, true, 2);
        assert!(r.can_submit);
        assert_eq!(r.hint_kind, PollChoiceHintKind::Range);
        assert!(!evaluate_poll_selection(1, 3, true, 4).can_submit);

        let editor = "https://office.alkem.io/browser/dist/cool.html?WOPISrc=abc&access_token=tok";
        assert_eq!(
            evaluate_wopi_navigation(
                editor,
                "https://office.alkem.io/loleaflet/next",
                true,
                false
            ),
            WopiNavigationDecision::AllowInFrame
        );
        assert_eq!(
            evaluate_wopi_navigation(editor, "https://user:pass@office.alkem.io/cool", true, true),
            WopiNavigationDecision::Block
        );
        assert_eq!(
            evaluate_wopi_navigation(editor, "https://example.org/docs", true, false),
            WopiNavigationDecision::Block
        );
        assert_eq!(
            evaluate_wopi_navigation(editor, "https://example.org/docs", false, true),
            WopiNavigationDecision::Block
        );
        assert_eq!(
            evaluate_wopi_navigation(editor, "https://example.org/docs", true, true),
            WopiNavigationDecision::OpenExternalBrowser
        );
        assert_eq!(
            evaluate_wopi_navigation(editor, "http://127.0.0.1:8080/local", true, true),
            WopiNavigationDecision::Block
        );
        assert_eq!(
            evaluate_wopi_navigation(
                "http://127.0.0.1:9980/cool.html",
                "http://127.0.0.1:3000/a",
                true,
                true
            ),
            WopiNavigationDecision::OpenExternalBrowser
        );

        let now = 1_000_000_000i64;
        assert_eq!(
            compute_wopi_refresh_delay_ms(now + 3_600_000, now),
            Some(2_400_000)
        );
        assert_eq!(
            compute_wopi_refresh_delay_ms(now + 600_000, now),
            Some(300_000)
        );
        assert_eq!(compute_wopi_refresh_delay_ms(now + 60_000, now), None);
        assert_eq!(compute_wopi_retry_delay_ms(now + 60_000, now), Some(60_000));
        assert_eq!(compute_wopi_retry_delay_ms(now - 1, now), None);
        assert_eq!(safe_wopi_browser_url(Some(editor), editor), None);
        assert_eq!(
            safe_wopi_browser_url(Some("https://alkem.io/s/doc?access_token=secret"), editor),
            None
        );
        assert_eq!(
            safe_wopi_browser_url(Some("https://alkem.io/coastal/docs/budget"), editor).as_deref(),
            Some("https://alkem.io/coastal/docs/budget")
        );
    }

    #[test]
    fn continue_working_merge_prioritizes_drafts_deduplicates_and_merges_newest_ts() {
        let memo_id = Uuid::new_v4();
        let board_id = Uuid::new_v4();
        let post_id = Uuid::new_v4();
        let space_id = Uuid::new_v4();

        let drafts = vec![ContinueWorkingItem {
            object_id: post_id,
            kind: WorkObjectKind::Post,
            title: "Rotterdam pilot draft".into(),
            space_id: Some(space_id),
            space_title: Some("Coastal".into()),
            is_local_draft: true,
            touched_at_ms: 100,
        }];
        let local = vec![ContinueWorkingItem {
            object_id: memo_id,
            kind: WorkObjectKind::Memo,
            title: "Funding Memo".into(),
            space_id: Some(space_id),
            space_title: Some("Coastal".into()),
            is_local_draft: false,
            touched_at_ms: 200,
        }];
        let remote = vec![
            ContinueWorkingItem {
                object_id: memo_id,
                kind: WorkObjectKind::Memo,
                title: "Funding Memo (updated on laptop)".into(),
                space_id: None,
                space_title: None,
                is_local_draft: false,
                touched_at_ms: 500,
            },
            ContinueWorkingItem {
                object_id: board_id,
                kind: WorkObjectKind::Whiteboard,
                title: "Workshop Synthesis".into(),
                space_id: Some(space_id),
                space_title: Some("Coastal".into()),
                is_local_draft: false,
                touched_at_ms: 300,
            },
        ];

        let out = merge_continue_working_items(drafts, local, remote, 5);
        assert_eq!(out.len(), 3);
        // Draft comes first even with lower timestamp
        assert_eq!(out[0].object_id, post_id);
        assert!(out[0].is_local_draft);
        // Memo deduplicated, takes newer title/ts while preserving space context
        assert_eq!(out[1].object_id, memo_id);
        assert_eq!(out[1].touched_at_ms, 500);
        assert_eq!(out[1].space_title.as_deref(), Some("Coastal"));
        // Whiteboard follows by timestamp
        assert_eq!(out[2].object_id, board_id);
    }

    #[test]
    fn docked_memo_breakpoints_and_poll_result_visibility_match_spec() {
        assert_eq!(
            resolve_docked_memo_layout(1640),
            DockedMemoLayoutMode::FullWorkbench
        );
        assert_eq!(
            resolve_docked_memo_layout(1639),
            DockedMemoLayoutMode::AutoHideSidebar
        );
        assert_eq!(
            resolve_docked_memo_layout(1340),
            DockedMemoLayoutMode::AutoHideSidebar
        );
        assert_eq!(
            resolve_docked_memo_layout(1339),
            DockedMemoLayoutMode::ReferenceStripSideDiscussion
        );
        assert_eq!(
            resolve_docked_memo_layout(1000),
            DockedMemoLayoutMode::ReferenceStripSideDiscussion
        );
        assert_eq!(
            resolve_docked_memo_layout(999),
            DockedMemoLayoutMode::ReferenceStripOverlayDrawer
        );

        assert_eq!(
            PollResultsVisibility::from_wire(None),
            PollResultsVisibility::Visible
        );
        assert_eq!(
            PollResultsVisibility::from_wire(Some("total-only")),
            PollResultsVisibility::TotalOnly
        );
        assert_eq!(
            PollResultsVisibility::from_wire(Some("hidden")),
            PollResultsVisibility::Hidden
        );

        // Matches server-go PollResults: Visible shows counts when present; TotalOnly shows total
        // before vote & option counts after vote; Hidden hides both until vote (never draws empty
        // counts when server omits them).
        assert!(should_show_poll_results(
            false,
            PollResultsVisibility::Visible,
            true
        ));
        assert!(!should_show_poll_results(
            false,
            PollResultsVisibility::Visible,
            false
        ));
        assert!(!should_show_poll_results(
            false,
            PollResultsVisibility::TotalOnly,
            true
        ));
        assert!(should_show_poll_results(
            true,
            PollResultsVisibility::TotalOnly,
            true
        ));
        assert!(!should_show_poll_results(
            false,
            PollResultsVisibility::Hidden,
            true
        ));
        assert!(!should_show_poll_results(
            true,
            PollResultsVisibility::Hidden,
            false
        ));
        assert!(should_show_poll_results(
            true,
            PollResultsVisibility::Hidden,
            true
        ));

        assert!(should_show_poll_total(
            false,
            PollResultsVisibility::Visible,
            true
        ));
        assert!(should_show_poll_total(
            false,
            PollResultsVisibility::TotalOnly,
            true
        ));
        assert!(!should_show_poll_total(
            false,
            PollResultsVisibility::Hidden,
            true
        ));
        assert!(should_show_poll_total(
            true,
            PollResultsVisibility::Hidden,
            true
        ));
    }
}
