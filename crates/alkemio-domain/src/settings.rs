use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

use crate::{BadgeSummary, DocumentId, DocumentKind, RoomId, RoomKind};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum SendKeyBehavior {
    #[default]
    Enter,
    ModifierEnter,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum AppearancePreference {
    #[default]
    System,
    Light,
    Dark,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum NotificationScope {
    #[default]
    AllMessages,
    MentionsAndPeople,
    Nothing,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum NotificationSound {
    #[default]
    Default,
    Pop,
    Bell,
    Soft,
    None,
}

impl NotificationSound {
    pub fn asset_key(self) -> Option<&'static str> {
        match self {
            Self::Default => Some("clarity-chime"),
            Self::Pop => Some("clarity-pop"),
            Self::Bell => Some("clarity-bell"),
            Self::Soft => Some("clarity-soft"),
            Self::None => None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum AppBadgeMode {
    #[default]
    UnreadMessages,
    UnreadChats,
    Off,
}

fn default_true() -> bool {
    true
}

/// Device-local messenger preferences persisted in `alkemio-store`.
/// Distinct from Alkemio web-client / server-wide account notification settings.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppPreferences {
    #[serde(default)]
    pub send_key: SendKeyBehavior,
    #[serde(default = "default_true")]
    pub show_link_previews: bool,
    #[serde(default)]
    pub show_archived_chats: bool,
    #[serde(default)]
    pub appearance: AppearancePreference,
    #[serde(default = "default_true")]
    pub close_to_tray: bool,
    #[serde(default)]
    pub launch_at_login: bool,
    #[serde(default = "default_true")]
    pub send_read_receipts: bool,
    #[serde(default = "default_true")]
    pub send_typing_indicators: bool,
    #[serde(default = "default_true")]
    pub notifications_enabled: bool,
    #[serde(default)]
    pub notification_scope: NotificationScope,
    #[serde(default = "default_true")]
    pub show_message_preview: bool,
    #[serde(default = "default_true")]
    pub play_sound: bool,
    #[serde(default)]
    pub sound: NotificationSound,
    #[serde(default)]
    pub play_sound_in_open_chat: bool,
    #[serde(default = "default_true")]
    pub mute_sounds_in_call: bool,
    #[serde(default)]
    pub badge_mode: AppBadgeMode,
    /// Opt-in gate for the experimental native Spaces workspace (Spaces tab, pinned rail chips,
    /// in-app Space/Post navigation, and background Spaces sync/live updates). Defaults to `false`.
    #[serde(default)]
    pub experimental_spaces_enabled: bool,
}

impl Default for AppPreferences {
    fn default() -> Self {
        Self {
            send_key: SendKeyBehavior::Enter,
            show_link_previews: true,
            show_archived_chats: false,
            appearance: AppearancePreference::System,
            close_to_tray: true,
            launch_at_login: false,
            send_read_receipts: true,
            send_typing_indicators: true,
            notifications_enabled: true,
            notification_scope: NotificationScope::AllMessages,
            show_message_preview: true,
            play_sound: true,
            sound: NotificationSound::Default,
            play_sound_in_open_chat: false,
            mute_sounds_in_call: true,
            badge_mode: AppBadgeMode::UnreadMessages,
            experimental_spaces_enabled: false,
        }
    }
}

/// Computes the exact numeric Dock/taskbar badge count for the user's chosen `AppBadgeMode`.
pub fn compute_effective_badge_count(summary: BadgeSummary, mode: AppBadgeMode) -> u32 {
    match mode {
        AppBadgeMode::UnreadMessages => summary.unread_messages,
        AppBadgeMode::UnreadChats => summary.unread_chats,
        AppBadgeMode::Off => 0,
    }
}

#[derive(Debug, Clone)]
pub struct NotificationPolicyInput<'a> {
    pub prefs: &'a AppPreferences,
    pub room_kind: RoomKind,
    pub room_title: &'a str,
    pub room_is_muted: bool,
    pub room_is_archived: bool,
    pub sender_name: &'a str,
    pub message_preview: &'a str,
    pub mentions_me: bool,
    pub is_self: bool,
    pub is_open_focused_room: bool,
    pub is_in_active_call: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NotificationDecision {
    pub show_banner: bool,
    pub play_sound: bool,
    pub sound: NotificationSound,
    pub banner_title: String,
    pub banner_body: String,
}

/// Pure, cross-platform desktop/mobile notification policy shared by macOS, Qt, iOS, and Android.
pub fn evaluate_message_notification(input: &NotificationPolicyInput<'_>) -> NotificationDecision {
    let silent = NotificationDecision {
        show_banner: false,
        play_sound: false,
        sound: NotificationSound::None,
        banner_title: String::new(),
        banner_body: String::new(),
    };

    if input.is_self || input.room_is_muted || input.room_is_archived {
        return silent;
    }

    let prefs = input.prefs;
    if !prefs.notifications_enabled || prefs.notification_scope == NotificationScope::Nothing {
        return silent;
    }

    let scope_matches = match prefs.notification_scope {
        NotificationScope::AllMessages => true,
        NotificationScope::MentionsAndPeople => {
            input.room_kind == RoomKind::Direct || input.mentions_me
        }
        NotificationScope::Nothing => false,
    };
    if !scope_matches {
        return silent;
    }

    let sound_allowed_by_call = !(input.is_in_active_call && prefs.mute_sounds_in_call);
    let sound_enabled =
        prefs.play_sound && prefs.sound != NotificationSound::None && sound_allowed_by_call;

    if input.is_open_focused_room {
        let play_open_sound = sound_enabled && prefs.play_sound_in_open_chat;
        return NotificationDecision {
            show_banner: false,
            play_sound: play_open_sound,
            sound: if play_open_sound {
                prefs.sound
            } else {
                NotificationSound::None
            },
            banner_title: String::new(),
            banner_body: String::new(),
        };
    }

    let trimmed_title = input.room_title.trim();
    let banner_title = if trimmed_title.is_empty() {
        "Alkemio".to_string()
    } else {
        trimmed_title.to_string()
    };

    let banner_body = if !prefs.show_message_preview {
        "New message".to_string()
    } else {
        let preview = input.message_preview.trim();
        let preview_or_fallback = if preview.is_empty() {
            "New message"
        } else {
            preview
        };
        if input.room_kind == RoomKind::Direct {
            preview_or_fallback.to_string()
        } else {
            let sender = input.sender_name.trim();
            if sender.is_empty() {
                preview_or_fallback.to_string()
            } else {
                format!("{sender}: {preview_or_fallback}")
            }
        }
    };

    NotificationDecision {
        show_banner: true,
        play_sound: sound_enabled,
        sound: if sound_enabled {
            prefs.sound
        } else {
            NotificationSound::None
        },
        banner_title,
        banner_body,
    }
}

/// Native Alkemio document (Memo, Whiteboard, Collabora Office, or PDF) resolved from a
/// notification's `payload.refs` (`Document` or `Post.content` `DocumentContent`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NotificationDocumentTarget {
    pub id: DocumentId,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
    #[serde(default)]
    pub discussion_room_id: Option<RoomId>,
}

/// Server-authoritative actionable Space invitation resolved from `viewer.pendingInvitations`.
/// UI clients render Accept/Decline buttons strictly when `Some(...)`, eliminating per-client
/// kind heuristics, verb guessing, and N+1 `getSpaceDetail` probing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct InvitationAction {
    pub request_id: Uuid,
    pub space_id: Option<Uuid>,
    pub accept_event: String,
    pub reject_event: String,
}

/// Finite Activity briefing section (`ADR-0018`), classified once in Rust across all 5 clients.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum ActivityBriefingSection {
    NeedsYou,
    Moved,
    StillOpen,
    #[default]
    Earlier,
}

/// Resolves canonical `(accept_event, reject_event)` strictly from `MembershipRequest.availableEvents`.
/// Matches only `"accept"` and `"reject"` (case-insensitive) — NEVER maps Decline to `"cancel"`.
/// Returns `None` unless BOTH an accept and reject verb are available for this viewer.
pub fn resolve_invitation_verbs_from_events(
    available_events: &[String],
) -> Option<(String, String)> {
    let accept = available_events
        .iter()
        .find(|e| e.trim().eq_ignore_ascii_case("accept"))?
        .trim()
        .to_ascii_uppercase();
    let reject = available_events
        .iter()
        .find(|e| e.trim().eq_ignore_ascii_case("reject"))?
        .trim()
        .to_ascii_uppercase();
    Some((accept, reject))
}

/// Canonical routing decision when a user performs a primary tap/click on ANY Activity briefing
/// card — non-stacked row, collapsed stacked group card (using `primary_item`), OR expanded
/// stacked child row.
///
/// Guarantees 100% parity between stacked and non-stacked Activity items across Apple, Android,
/// and Qt Desktop, and guarantees primary taps NEVER unexpectedly bounce straight to an external
/// browser unless `force_browser` is explicitly requested (e.g. `Cmd+Click`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActivityFeedTapAction {
    /// Select the notification in Column 3 (Desktop/Tablet) or push Activity Detail (Compact Phone).
    SelectOrPushDetail,
    /// Open the notification's native Document (Memo, Whiteboard, Office, PDF) directly.
    OpenDocument,
    /// Switch directly to the notification's matched native Matrix Chat room.
    OpenChatRoom,
    /// Open the notification's external web URL in the OS browser (only when `force_browser`).
    OpenBrowser,
}

/// Inputs for [`resolve_activity_feed_tap`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ActivityFeedTapInput {
    /// `true` iff the item has a native in-app `document_target` (`kind != DocumentKind::Other`).
    pub has_native_document_target: bool,
    /// `true` iff the item resolves to an already-known native Matrix Chat room in `Chats`.
    pub has_matched_chat_room: bool,
    /// `true` iff a safe HTTP(S) fallback URL is available (required when `force_browser` is set).
    pub has_http_url: bool,
    /// `true` on single-column compact phones (iPhone, Android phone); `false` on split layouts.
    pub is_compact_phone: bool,
    /// `true` when the user explicitly requested external browser open (e.g. `Cmd+Click`).
    pub force_browser: bool,
}

/// Canonical routing decision when explicitly opening an Activity notification's target
/// (from Detail CTA, double-click / Enter, `+N more in Discussion`, or direct open).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActivityOpenTargetAction {
    /// Open the notification's native Document (Memo, Whiteboard, Office, PDF).
    OpenDocument,
    /// Switch to the notification's matched native Matrix Chat room.
    OpenChatRoom,
    /// Deep-link into the in-app Comments / Discussion room (only when `experimental_spaces_enabled`
    /// OR `supports_standalone_comment_sheet` is true).
    OpenCommentDeepLink,
    /// Open the target Space (and optional Post) in Space Lens (only when `experimental_spaces_enabled`).
    OpenSpace,
    /// Fall back to opening the notification's HTTP(S) URL in the OS browser.
    OpenBrowser,
    /// No actionable target available.
    None,
}

/// Inputs for [`resolve_activity_open_target`].
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ActivityOpenTargetInput {
    /// `true` iff the item has a native in-app `document_target` (`kind != DocumentKind::Other`).
    pub has_native_document_target: bool,
    /// `true` iff the item resolves to an already-known native Matrix Chat room in `Chats`.
    pub has_matched_chat_room: bool,
    /// `true` iff both `target_room_id` and `target_message_id` are present.
    pub has_comment_deep_link: bool,
    /// `true` iff `target_space_id` is present.
    pub has_space_target: bool,
    /// `true` iff a safe HTTP(S) fallback URL is available.
    pub has_http_url: bool,
    /// Current `AppPreferences::experimental_spaces_enabled` flag.
    pub experimental_spaces_enabled: bool,
    /// `true` on clients whose in-app Comments sheet can open over Activity without Space Lens
    /// (e.g. Android's standalone Discussion sheet); `false` when Comments lives inside Space Lens.
    pub supports_standalone_comment_sheet: bool,
    /// `true` when the user explicitly requested external browser open.
    pub force_browser: bool,
}

/// Resolves the canonical primary tap/click action for ANY Activity feed card (non-stacked row,
/// collapsed stacked group card, or expanded stacked child row).
pub fn resolve_activity_feed_tap(input: ActivityFeedTapInput) -> ActivityFeedTapAction {
    if input.force_browser {
        return if input.has_http_url {
            ActivityFeedTapAction::OpenBrowser
        } else {
            ActivityFeedTapAction::SelectOrPushDetail
        };
    }
    if input.is_compact_phone {
        if input.has_native_document_target {
            return ActivityFeedTapAction::OpenDocument;
        }
        if input.has_matched_chat_room {
            return ActivityFeedTapAction::OpenChatRoom;
        }
    }
    ActivityFeedTapAction::SelectOrPushDetail
}

/// Resolves the canonical explicit open-target action for an Activity notification.
pub fn resolve_activity_open_target(input: ActivityOpenTargetInput) -> ActivityOpenTargetAction {
    if input.force_browser {
        return if input.has_http_url {
            ActivityOpenTargetAction::OpenBrowser
        } else {
            ActivityOpenTargetAction::None
        };
    }
    if input.has_native_document_target {
        return ActivityOpenTargetAction::OpenDocument;
    }
    if input.has_matched_chat_room {
        return ActivityOpenTargetAction::OpenChatRoom;
    }
    if input.has_comment_deep_link
        && (input.experimental_spaces_enabled || input.supports_standalone_comment_sheet)
    {
        return ActivityOpenTargetAction::OpenCommentDeepLink;
    }
    if input.has_space_target && input.experimental_spaces_enabled {
        return ActivityOpenTargetAction::OpenSpace;
    }
    if input.has_http_url {
        return ActivityOpenTargetAction::OpenBrowser;
    }
    ActivityOpenTargetAction::None
}

/// Returns `true` for a personal `@mention` notification targeting the viewer directly
/// (excluding organization-level and admin-group mention kinds).
/// Shared across all clients so mention attention-clearing rules never drift (`WP-M7-2a`).
pub fn is_personal_mention_notification(kind: &str) -> bool {
    let kind_lc = kind.trim().to_ascii_lowercase();
    kind_lc.contains("mention")
        && !kind_lc.contains("organization")
        && !kind_lc.contains("org_")
        && !kind_lc.contains("adminmentioned")
}

/// Classifies an `AlkemioNotificationItem` into its finite Activity briefing section once in Rust.
/// Matches shipped Activity Briefing semantics (`ADR-0018`, `docs/SPACES-UX-CONCEPT.md` §3.4):
/// - Actionable = open `invitation_action` (not in `answered_request_ids`), OR mention / reply /
///   comment / callout / assign, OR open poll (excluding `poll_vote_cast_on_own_poll` / `poll_closed`
///   and posts in `voted_poll_post_ids`).
/// - Bulk "Mark all as read" flips `is_read` ONLY without clearing attention (so unread mentions
///   move to `StillOpen` until explicitly opened/completed via `completed_queue_item_ids`, which
///   persists across restarts in `opened_activity_items`).
/// - `!is_read && actionable && !completed` -> `NeedsYou`
/// - `!is_read` -> `Moved`
/// - `is_read && actionable && !completed` -> `StillOpen`
/// - otherwise -> `Earlier`
pub fn classify_activity_briefing_section(
    item: &AlkemioNotificationItem,
    answered_request_ids: &std::collections::HashSet<Uuid>,
    voted_poll_post_ids: &std::collections::HashSet<Uuid>,
    completed_queue_item_ids: &std::collections::HashSet<Uuid>,
) -> ActivityBriefingSection {
    let is_completed = completed_queue_item_ids.contains(&item.id);
    let has_open_invitation = item
        .invitation_action
        .as_ref()
        .is_some_and(|act| !answered_request_ids.contains(&act.request_id));
    let kind_lc = item.kind.trim().to_ascii_lowercase();
    let cat_lc = item.category.trim().to_ascii_lowercase();
    let is_actionable_interaction = kind_lc.contains("mention")
        || kind_lc.contains("reply")
        || kind_lc.contains("comment")
        || kind_lc.contains("callout")
        || kind_lc.contains("assign")
        || cat_lc.contains("mention");
    let is_open_poll = kind_lc.contains("poll")
        && !kind_lc.contains("poll_vote_cast_on_own_poll")
        && !kind_lc.contains("poll_closed")
        && item
            .target_post_id
            .is_none_or(|pid| !voted_poll_post_ids.contains(&pid));
    let actionable = has_open_invitation || is_actionable_interaction || is_open_poll;

    if !item.is_read {
        if actionable && !is_completed {
            ActivityBriefingSection::NeedsYou
        } else {
            ActivityBriefingSection::Moved
        }
    } else if actionable && !is_completed {
        ActivityBriefingSection::StillOpen
    } else {
        ActivityBriefingSection::Earlier
    }
}

/// Priority-ordered reason for Line 2 of a collapsed Activity briefing card (`docs/SPACES-UX-CONCEPT.md` §3.4).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "snake_case")]
pub enum ActivityGroupReasonKind {
    Mention,
    Reply,
    CommentsOnResponse,
    #[default]
    LatestUpdate,
}

/// Summary counters and default disclosure state for the finite Activity briefing (`WP-M7-1e`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct ActivityBriefingSummary {
    /// Total items in `NeedsYou` (counting each item once, even inside collapsed groups).
    pub needs_you_badge_count: u32,
    pub moved_count: u32,
    pub still_open_count: u32,
    pub earlier_count: u32,
    /// Distinct Spaces represented in items above the finish line (`NeedsYou` + `Moved`).
    pub distinct_space_count: u32,
    /// `true` when nothing new sits above `✓ That's everything` and `StillOpen` has items.
    pub still_open_expanded_by_default: bool,
}

/// Grouped card representation for the finite Activity briefing (`WP-M7-1d` / `WP-M7-1e`).
/// Multiple comment/reply/mention notifications on the same Post within the same briefing
/// section collapse into one expandable group (`is_grouped == true`), while invitations,
/// polls, and single items remain standalone (`is_grouped == false`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ActivityBriefingGroup {
    pub group_id: String,
    pub section: ActivityBriefingSection,
    /// Item opened when tapping the collapsed card: newest mention if present, else newest child.
    pub primary_item_id: Uuid,
    pub item_ids: Vec<Uuid>,
    pub target_space_id: Option<Uuid>,
    pub target_space_name: Option<String>,
    pub target_post_id: Option<Uuid>,
    pub target_title: Option<String>,
    pub actor_names: Vec<String>,
    pub reason_kind: ActivityGroupReasonKind,
    pub reason_actor: Option<String>,
    pub reason_excerpt: Option<String>,
    pub total_count: u32,
    pub unread_count: u32,
    pub latest_created_at_ms: i64,
    pub is_grouped: bool,
}

fn is_groupable_reply_notification(item: &AlkemioNotificationItem) -> bool {
    if item.invitation_action.is_some() || item.target_post_id.is_none() {
        return false;
    }
    let kind_lc = item.kind.trim().to_ascii_lowercase();
    if kind_lc.contains("poll") {
        return false;
    }
    kind_lc.contains("comment") || kind_lc.contains("reply") || kind_lc.contains("mention")
}

fn item_reason_priority(item: &AlkemioNotificationItem) -> u8 {
    let kind_lc = item.kind.trim().to_ascii_lowercase();
    if kind_lc.contains("mention")
        && !kind_lc.contains("organization")
        && !kind_lc.contains("adminmentioned")
    {
        3
    } else if kind_lc.contains("reply") {
        2
    } else {
        1
    }
}

fn clean_excerpt(item: &AlkemioNotificationItem) -> Option<String> {
    let trimmed = item.body.trim();
    (!trimmed.is_empty()).then(|| trimmed.to_string())
}

fn clean_actor(item: &AlkemioNotificationItem) -> Option<String> {
    item.actor_name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
}

fn clean_space_name(item: &AlkemioNotificationItem) -> Option<String> {
    item.target_space_name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("spaces"))
        .map(str::to_string)
}

/// Computes the header counters, `Needs you` badge count, distinct Space count above the finish
/// line, and `Still open` default expansion state for the finite Activity briefing (`WP-M7-1e`).
pub fn summarize_activity_briefing(
    items: &[AlkemioNotificationItem],
    answered_request_ids: &std::collections::HashSet<Uuid>,
    voted_poll_post_ids: &std::collections::HashSet<Uuid>,
    completed_queue_item_ids: &std::collections::HashSet<Uuid>,
) -> ActivityBriefingSummary {
    let mut summary = ActivityBriefingSummary::default();
    let mut active_spaces = std::collections::HashSet::new();

    for item in items {
        match classify_activity_briefing_section(
            item,
            answered_request_ids,
            voted_poll_post_ids,
            completed_queue_item_ids,
        ) {
            ActivityBriefingSection::NeedsYou => {
                summary.needs_you_badge_count = summary.needs_you_badge_count.saturating_add(1);
                if let Some(sid) = item.target_space_id {
                    active_spaces.insert(sid);
                }
            }
            ActivityBriefingSection::Moved => {
                summary.moved_count = summary.moved_count.saturating_add(1);
                if let Some(sid) = item.target_space_id {
                    active_spaces.insert(sid);
                }
            }
            ActivityBriefingSection::StillOpen => {
                summary.still_open_count = summary.still_open_count.saturating_add(1);
            }
            ActivityBriefingSection::Earlier => {
                summary.earlier_count = summary.earlier_count.saturating_add(1);
            }
        }
    }

    summary.distinct_space_count = u32::try_from(active_spaces.len()).unwrap_or(u32::MAX);
    summary.still_open_expanded_by_default = summary.needs_you_badge_count == 0
        && summary.moved_count == 0
        && summary.still_open_count > 0;
    summary
}

/// Classifies and collapses same-post reply/comment/mention notifications within each briefing
/// section into expandable [`ActivityBriefingGroup`] entries (preserving newest-first ordering
/// and selecting mention-first `primary_item_id` + line-2 reason per `docs/SPACES-UX-CONCEPT.md` §3.4).
pub fn group_activity_briefing_items(
    items: &[AlkemioNotificationItem],
    answered_request_ids: &std::collections::HashSet<Uuid>,
    voted_poll_post_ids: &std::collections::HashSet<Uuid>,
    completed_queue_item_ids: &std::collections::HashSet<Uuid>,
) -> Vec<ActivityBriefingGroup> {
    use std::collections::HashMap;

    struct GroupMeta {
        group: ActivityBriefingGroup,
        newest_mention_ts: Option<i64>,
        best_reason_prio: u8,
        best_reason_ts: i64,
        has_response_comment: bool,
    }

    let mut groups: Vec<GroupMeta> = Vec::with_capacity(items.len());
    let mut index_by_key: HashMap<(ActivityBriefingSection, Uuid), usize> = HashMap::new();

    for item in items {
        let section = classify_activity_briefing_section(
            item,
            answered_request_ids,
            voted_poll_post_ids,
            completed_queue_item_ids,
        );
        let prio = item_reason_priority(item);
        let is_mention = prio == 3;
        let kind_lc = item.kind.trim().to_ascii_lowercase();
        let is_response_comment = kind_lc.contains("contribution") || kind_lc.contains("response");
        let item_reason_kind = match prio {
            3 => ActivityGroupReasonKind::Mention,
            2 => ActivityGroupReasonKind::Reply,
            _ => ActivityGroupReasonKind::LatestUpdate,
        };

        if is_groupable_reply_notification(item)
            && let Some(post_id) = item.target_post_id
        {
            let key = (section, post_id);
            if let Some(&idx) = index_by_key.get(&key) {
                let meta = &mut groups[idx];
                let g = &mut meta.group;
                g.item_ids.push(item.id);
                g.total_count = g.total_count.saturating_add(1);
                if !item.is_read {
                    g.unread_count = g.unread_count.saturating_add(1);
                }
                if g.target_space_id.is_none() {
                    g.target_space_id = item.target_space_id;
                }
                if g.target_space_name.is_none() {
                    g.target_space_name = clean_space_name(item);
                }
                if item.created_at_ms > g.latest_created_at_ms {
                    g.latest_created_at_ms = item.created_at_ms;
                    if meta.newest_mention_ts.is_none() {
                        g.primary_item_id = item.id;
                    }
                }
                if is_mention
                    && meta
                        .newest_mention_ts
                        .is_none_or(|prev| item.created_at_ms > prev)
                {
                    meta.newest_mention_ts = Some(item.created_at_ms);
                    g.primary_item_id = item.id;
                }
                meta.has_response_comment |= is_response_comment;
                if prio > meta.best_reason_prio
                    || (prio == meta.best_reason_prio && item.created_at_ms > meta.best_reason_ts)
                {
                    meta.best_reason_prio = prio;
                    meta.best_reason_ts = item.created_at_ms;
                    g.reason_kind = item_reason_kind;
                    g.reason_actor = clean_actor(item);
                    g.reason_excerpt = clean_excerpt(item);
                }
                if let Some(actor) = clean_actor(item)
                    && !g.actor_names.iter().any(|a| a.eq_ignore_ascii_case(&actor))
                {
                    g.actor_names.push(actor);
                }
                g.is_grouped = g.item_ids.len() > 1;
                continue;
            }
            let actor_names: Vec<String> = clean_actor(item).into_iter().collect();
            let target_title = item
                .document_target
                .as_ref()
                .map(|d| d.title.clone())
                .filter(|t| !t.trim().is_empty())
                .or_else(|| (!item.title.trim().is_empty()).then(|| item.title.clone()));
            let idx = groups.len();
            index_by_key.insert(key, idx);
            groups.push(GroupMeta {
                group: ActivityBriefingGroup {
                    group_id: format!("{:?}:{post_id}", section).to_ascii_lowercase(),
                    section,
                    primary_item_id: item.id,
                    item_ids: vec![item.id],
                    target_space_id: item.target_space_id,
                    target_space_name: clean_space_name(item),
                    target_post_id: Some(post_id),
                    target_title,
                    actor_names,
                    reason_kind: item_reason_kind,
                    reason_actor: clean_actor(item),
                    reason_excerpt: clean_excerpt(item),
                    total_count: 1,
                    unread_count: u32::from(!item.is_read),
                    latest_created_at_ms: item.created_at_ms,
                    is_grouped: false,
                },
                newest_mention_ts: is_mention.then_some(item.created_at_ms),
                best_reason_prio: prio,
                best_reason_ts: item.created_at_ms,
                has_response_comment: is_response_comment,
            });
            continue;
        }

        let actor_names: Vec<String> = clean_actor(item).into_iter().collect();
        groups.push(GroupMeta {
            group: ActivityBriefingGroup {
                group_id: item.id.to_string(),
                section,
                primary_item_id: item.id,
                item_ids: vec![item.id],
                target_space_id: item.target_space_id,
                target_space_name: clean_space_name(item),
                target_post_id: item.target_post_id,
                target_title: (!item.title.trim().is_empty()).then(|| item.title.clone()),
                actor_names,
                reason_kind: item_reason_kind,
                reason_actor: clean_actor(item),
                reason_excerpt: clean_excerpt(item),
                total_count: 1,
                unread_count: u32::from(!item.is_read),
                latest_created_at_ms: item.created_at_ms,
                is_grouped: false,
            },
            newest_mention_ts: is_mention.then_some(item.created_at_ms),
            best_reason_prio: prio,
            best_reason_ts: item.created_at_ms,
            has_response_comment: is_response_comment,
        });
    }

    groups
        .into_iter()
        .map(|mut meta| {
            // Priority #3 (`docs/SPACES-UX-CONCEPT.md` §3.4): when no mention or reply exists and
            // multiple comments landed on a response, surface `CommentsOnResponse`.
            if meta.best_reason_prio < 2 && meta.group.total_count > 1 && meta.has_response_comment
            {
                meta.group.reason_kind = ActivityGroupReasonKind::CommentsOnResponse;
            }
            meta.group
        })
        .collect()
}

/// Non-chat Alkemio in-app notification item resolved from GraphQL `Notification.payload.refs`
/// (with any notification tied to a locally synced Matrix room deduplicated out).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AlkemioNotificationItem {
    pub id: Uuid,
    pub category: String,
    pub kind: String,
    pub title: String,
    pub body: String,
    pub actor_name: Option<String>,
    pub actor_avatar_mxc: Option<String>,
    pub actor_avatar_monogram: String,
    pub actor_avatar_color_index: u8,
    pub is_read: bool,
    pub created_at_ms: i64,
    /// Validated `https://` (or local `http://`) Alkemio web URL opened in the default browser.
    pub browser_url: Option<String>,
    /// Native document target (Memo, Whiteboard, Collabora Office, or PDF) when this notification
    /// references a readable Alkemio document.
    #[serde(default)]
    pub document_target: Option<NotificationDocumentTarget>,
    /// Referenced Matrix room UUIDs (used to deduplicate notifications already shown in Chats).
    #[serde(default)]
    pub referenced_room_ids: Vec<RoomId>,
    /// Exact referenced Matrix message UUID (`payload.refs.messages`) for direct `/context/{eventId}`
    /// deep-linking without backfilling from the newest message (`ADR-0018`).
    #[serde(default)]
    pub target_message_id: Option<crate::MessageId>,
    /// Referenced Space UUID (`payload.refs.spaces`) for 1-tap breadcrumb/lens jump.
    #[serde(default)]
    pub target_space_id: Option<Uuid>,
    /// Resolved display name of the referenced Space (never generic `"Spaces"`).
    #[serde(default)]
    pub target_space_name: Option<String>,
    /// Referenced Post UUID (`payload.refs.posts`) for native Post/Response reader landing.
    #[serde(default)]
    pub target_post_id: Option<Uuid>,
    /// Referenced MembershipRequest UUID (`payload.refs.requests`) for inline accept/decline.
    #[serde(default)]
    pub target_request_id: Option<Uuid>,
    /// Server-authoritative open invitation action populated from `viewer.pendingInvitations`.
    #[serde(default)]
    pub invitation_action: Option<InvitationAction>,
    /// Finite Activity briefing bucket computed by Rust (`NeedsYou` / `Moved` / `StillOpen` / `Earlier`).
    #[serde(default)]
    pub briefing_section: ActivityBriefingSection,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AlkemioNotificationsPage {
    pub items: Vec<AlkemioNotificationItem>,
    pub unread_count: u32,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

/// Unified push & deep-link routing target (`/?chat=<uuid>` -> in-app chat, other Alkemio paths -> browser).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PushRouteTarget {
    OpenChat { room_id: RoomId },
    OpenExternalUrl { url: String },
    None,
}

fn is_loopback_host(url: &Url) -> bool {
    match url.host() {
        Some(url::Host::Domain(domain)) => domain.eq_ignore_ascii_case("localhost"),
        Some(url::Host::Ipv4(ip)) => ip.is_loopback(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback(),
        None => false,
    }
}

/// Validates and resolves `raw_url` strictly against `homeserver_url`:
/// - Rejects empty strings, protocol-relative URLs (`//evil.example/...`), and non-HTTP(S) schemes.
/// - Joins single-leading-slash relative paths (`/hub/...`, `/?chat=...`) onto `homeserver_url`.
/// - Requires exact same origin (`parsed.origin() == base.origin()`).
/// - Allows `http://` ONLY for loopback hosts (`localhost`, `127.0.0.1`, `::1`).
pub fn resolve_same_origin_url(raw_url: &str, homeserver_url: &str) -> Option<String> {
    let trimmed = raw_url.trim();
    if trimmed.is_empty() || trimmed.starts_with("//") {
        return None;
    }
    let base = Url::parse(homeserver_url.trim()).ok()?;
    let base_scheme_ok = match base.scheme() {
        "https" => true,
        "http" => is_loopback_host(&base),
        _ => false,
    };
    if !base_scheme_ok {
        return None;
    }

    let parsed = if trimmed.starts_with('/') {
        base.join(trimmed).ok()?
    } else {
        Url::parse(trimmed).ok()?
    };

    let parsed_scheme_ok = match parsed.scheme() {
        "https" => true,
        "http" => is_loopback_host(&parsed),
        _ => false,
    };
    if !parsed_scheme_ok || parsed.origin() != base.origin() {
        return None;
    }

    Some(parsed.to_string())
}

/// Routes a push notification or Alkemio link URL cleanly:
/// - `/?chat=<uuid>` (relative or same-origin on `homeserver_url`) -> `PushRouteTarget::OpenChat`
/// - Any other valid same-origin `https://` (or loopback `http://`) path on `homeserver_url`
///   -> `PushRouteTarget::OpenExternalUrl`
/// - Rejects cross-origin hosts, protocol-relative URLs, non-loopback `http://`, and non-HTTP(S) schemes.
pub fn classify_push_url(raw_url: &str, homeserver_url: &str) -> PushRouteTarget {
    let Some(resolved) = resolve_same_origin_url(raw_url, homeserver_url) else {
        return PushRouteTarget::None;
    };
    let Ok(origin) = Url::parse(homeserver_url.trim()) else {
        return PushRouteTarget::None;
    };
    match crate::classify_local_alkemio_url(&origin, &resolved) {
        crate::LocalUrlClassification::Chat(room_id) => PushRouteTarget::OpenChat { room_id },
        crate::LocalUrlClassification::SameOriginPath { canonical_url, .. }
        | crate::LocalUrlClassification::External(canonical_url) => {
            PushRouteTarget::OpenExternalUrl { url: canonical_url }
        }
        crate::LocalUrlClassification::Invalid => PushRouteTarget::None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notification_policy_honors_preview_scope_sound_and_in_call_mute() {
        let mut prefs = AppPreferences::default();

        // 1. Default: group message in background shows sender + preview + chime sound.
        let d = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Group,
            room_title: "Product Design",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ship it!",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(d.show_banner);
        assert!(d.play_sound);
        assert_eq!(d.sound, NotificationSound::Default);
        assert_eq!(d.banner_title, "Product Design");
        assert_eq!(d.banner_body, "Maya: Ship it!");

        // 2. Preview off hides message text.
        prefs.show_message_preview = false;
        let d = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Group,
            room_title: "Product Design",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Secret text",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(d.show_banner);
        assert_eq!(d.banner_body, "New message");

        // 3. MentionsAndPeople suppresses unmentioned group chatter, allows DMs & mentions.
        prefs.notification_scope = NotificationScope::MentionsAndPeople;
        let suppressed = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Group,
            room_title: "Product Design",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Chatter",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(!suppressed.show_banner);
        assert!(!suppressed.play_sound);

        let dm_allowed = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Direct,
            room_title: "Maya",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ping",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(dm_allowed.show_banner);

        // 4. Mute sounds while in a call silences sound while still allowing banner.
        let in_call = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Direct,
            room_title: "Maya",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ping",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: true,
        });
        assert!(in_call.show_banner);
        assert!(!in_call.play_sound);
        assert_eq!(in_call.sound, NotificationSound::None);

        // 5. Open focused chat suppresses banner and only plays sound if enabled.
        let open_silent = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Direct,
            room_title: "Maya",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ping",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: true,
            is_in_active_call: false,
        });
        assert!(!open_silent.show_banner);
        assert!(!open_silent.play_sound);
    }

    #[test]
    fn badge_mode_and_push_url_routing_work_deterministically() {
        let summary = BadgeSummary {
            unread_chats: 3,
            unread_messages: 11,
            mentions: 2,
        };
        assert_eq!(
            compute_effective_badge_count(summary, AppBadgeMode::UnreadMessages),
            11
        );
        assert_eq!(
            compute_effective_badge_count(summary, AppBadgeMode::UnreadChats),
            3
        );
        assert_eq!(compute_effective_badge_count(summary, AppBadgeMode::Off), 0);

        let room_uuid = Uuid::new_v4();
        assert_eq!(
            classify_push_url(&format!("/?chat={room_uuid}"), "https://alkem.io"),
            PushRouteTarget::OpenChat {
                room_id: RoomId(room_uuid)
            }
        );
        assert_eq!(
            classify_push_url("/hub/climate-lab/callout/123", "https://alkem.io"),
            PushRouteTarget::OpenExternalUrl {
                url: "https://alkem.io/hub/climate-lab/callout/123".into()
            }
        );
        assert_eq!(
            classify_push_url("javascript:alert(1)", "https://alkem.io"),
            PushRouteTarget::None
        );
        // Same-origin & security rejections:
        assert_eq!(
            classify_push_url(
                &format!("https://evil.example/?chat={room_uuid}"),
                "https://alkem.io"
            ),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("https://evil.example/hub/x", "https://alkem.io"),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("//evil.example/hub/x", "https://alkem.io"),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("http://alkem.io/hub/x", "https://alkem.io"),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("/hub/x", "http://alkem.io"),
            PushRouteTarget::None
        );
        // Loopback HTTP dev server is explicitly allowed when matching origin:
        assert_eq!(
            classify_push_url("/hub/dev-space", "http://127.0.0.1:8080"),
            PushRouteTarget::OpenExternalUrl {
                url: "http://127.0.0.1:8080/hub/dev-space".into()
            }
        );
        assert_eq!(
            classify_push_url("http://localhost:3000/hub/dev", "http://localhost:3000"),
            PushRouteTarget::OpenExternalUrl {
                url: "http://localhost:3000/hub/dev".into()
            }
        );
    }

    #[test]
    fn classify_activity_briefing_section_matches_shipped_semantics() {
        use std::collections::HashSet;

        let make_item = |kind: &str, is_read: bool| AlkemioNotificationItem {
            id: Uuid::new_v4(),
            category: "SPACES".into(),
            kind: kind.into(),
            title: "T".into(),
            body: "B".into(),
            actor_name: None,
            actor_avatar_mxc: None,
            actor_avatar_monogram: "A".into(),
            actor_avatar_color_index: 0,
            is_read,
            created_at_ms: 1000,
            browser_url: None,
            document_target: None,
            referenced_room_ids: Vec::new(),
            target_message_id: None,
            target_space_id: None,
            target_space_name: None,
            target_post_id: None,
            target_request_id: None,
            invitation_action: None,
            briefing_section: ActivityBriefingSection::Earlier,
        };
        let empty = HashSet::new();

        // Read comment/callout/assign stays in StillOpen until completed.
        let read_callout = make_item("callout_opened", true);
        assert_eq!(
            classify_activity_briefing_section(&read_callout, &empty, &empty, &empty),
            ActivityBriefingSection::StillOpen
        );
        let mut completed = HashSet::new();
        completed.insert(read_callout.id);
        assert_eq!(
            classify_activity_briefing_section(&read_callout, &empty, &empty, &completed),
            ActivityBriefingSection::Earlier
        );

        // Unread comment/assign -> NeedsYou unless completed in queue -> Moved.
        let unread_comment = make_item("comment_created", false);
        assert_eq!(
            classify_activity_briefing_section(&unread_comment, &empty, &empty, &empty),
            ActivityBriefingSection::NeedsYou
        );
        let mut done_unread = HashSet::new();
        done_unread.insert(unread_comment.id);
        assert_eq!(
            classify_activity_briefing_section(&unread_comment, &empty, &empty, &done_unread),
            ActivityBriefingSection::Moved
        );

        // Passive poll notifications (poll_vote_cast_on_own_poll / poll_closed) are NOT actionable.
        let own_vote = make_item("poll_vote_cast_on_own_poll", false);
        assert_eq!(
            classify_activity_briefing_section(&own_vote, &empty, &empty, &empty),
            ActivityBriefingSection::Moved
        );
        let closed_poll = make_item("poll_closed", true);
        assert_eq!(
            classify_activity_briefing_section(&closed_poll, &empty, &empty, &empty),
            ActivityBriefingSection::Earlier
        );

        // Open poll -> NeedsYou (unread) / StillOpen (read), moves out once voted.
        let poll_post = Uuid::new_v4();
        let mut open_poll = make_item("poll_opened", true);
        open_poll.target_post_id = Some(poll_post);
        assert_eq!(
            classify_activity_briefing_section(&open_poll, &empty, &empty, &empty),
            ActivityBriefingSection::StillOpen
        );
        let mut voted = HashSet::new();
        voted.insert(poll_post);
        assert_eq!(
            classify_activity_briefing_section(&open_poll, &empty, &voted, &empty),
            ActivityBriefingSection::Earlier
        );

        // Personal mention helper excludes org/admin mentions.
        // Per ADR-0018 §1 & §3.4, bulk `is_read` alone keeps a mention in `StillOpen` until
        // explicitly opened/completed via `completed_queue_item_ids` (persisted in SQLite).
        assert!(is_personal_mention_notification("user_mentioned"));
        assert!(!is_personal_mention_notification("organization_mention"));
        assert!(!is_personal_mention_notification("org_mention"));
        assert!(!is_personal_mention_notification("space_adminmentioned"));
        let unread_mention = make_item("user_mentioned", false);
        assert_eq!(
            classify_activity_briefing_section(&unread_mention, &empty, &empty, &empty),
            ActivityBriefingSection::NeedsYou
        );
        let read_mention = make_item("user_mentioned", true);
        assert_eq!(
            classify_activity_briefing_section(&read_mention, &empty, &empty, &empty),
            ActivityBriefingSection::StillOpen
        );
        let mut opened = HashSet::new();
        opened.insert(read_mention.id);
        assert_eq!(
            classify_activity_briefing_section(&read_mention, &empty, &empty, &opened),
            ActivityBriefingSection::Earlier
        );

        // Invitation moves out once answered.
        let req_id = Uuid::new_v4();
        let mut invite = make_item("invitation_received", false);
        invite.invitation_action = Some(InvitationAction {
            request_id: req_id,
            space_id: None,
            accept_event: "ACCEPT".into(),
            reject_event: "REJECT".into(),
        });
        assert_eq!(
            classify_activity_briefing_section(&invite, &empty, &empty, &empty),
            ActivityBriefingSection::NeedsYou
        );
        let mut answered = HashSet::new();
        answered.insert(req_id);
        assert_eq!(
            classify_activity_briefing_section(&invite, &answered, &empty, &empty),
            ActivityBriefingSection::Moved
        );
    }

    #[test]
    fn group_activity_briefing_items_collapses_same_post_replies_within_section() {
        use std::collections::HashSet;

        let post_a = Uuid::new_v4();
        let post_b = Uuid::new_v4();
        let make = |kind: &str, actor: &str, post: Option<Uuid>, is_read: bool, ts: i64| {
            AlkemioNotificationItem {
                id: Uuid::new_v4(),
                category: "SPACES".into(),
                kind: kind.into(),
                title: "Coastal Proposal".into(),
                body: "Comment body".into(),
                actor_name: Some(actor.into()),
                actor_avatar_mxc: None,
                actor_avatar_monogram: "A".into(),
                actor_avatar_color_index: 0,
                is_read,
                created_at_ms: ts,
                browser_url: None,
                document_target: None,
                referenced_room_ids: Vec::new(),
                target_message_id: None,
                target_space_id: None,
                target_space_name: None,
                target_post_id: post,
                target_request_id: None,
                invitation_action: None,
                briefing_section: ActivityBriefingSection::Earlier,
            }
        };

        let c1 = make("comment_created", "Maya Lin", Some(post_a), false, 3000);
        let c2 = make("reply_created", "Alex Mercer", Some(post_a), false, 2000);
        let c3 = make("comment_created", "maya lin", Some(post_a), false, 1500);
        // Same post but already read -> StillOpen (separate section, NOT merged with NeedsYou).
        let c_read = make("comment_created", "Liam Patel", Some(post_a), true, 1000);
        // Poll on same post -> NEVER merged with comments.
        let poll = make("poll_opened", "Nora Chen", Some(post_a), false, 2500);
        // Single comment on another post -> stays ungrouped.
        let single = make("comment_created", "Samira", Some(post_b), false, 1200);

        let empty = HashSet::new();
        let groups = group_activity_briefing_items(
            &[
                c1.clone(),
                c2.clone(),
                c3.clone(),
                c_read.clone(),
                poll.clone(),
                single.clone(),
            ],
            &empty,
            &empty,
            &empty,
        );
        assert_eq!(groups.len(), 4);

        let g0 = &groups[0];
        assert!(g0.is_grouped);
        assert_eq!(g0.section, ActivityBriefingSection::NeedsYou);
        assert_eq!(g0.primary_item_id, c1.id);
        assert_eq!(g0.item_ids, vec![c1.id, c2.id, c3.id]);
        assert_eq!(g0.total_count, 3);
        assert_eq!(g0.unread_count, 3);
        assert_eq!(g0.actor_names, vec!["Maya Lin", "Alex Mercer"]);

        assert!(!groups[1].is_grouped);
        assert_eq!(groups[1].section, ActivityBriefingSection::StillOpen);
        assert_eq!(groups[1].primary_item_id, c_read.id);

        assert!(!groups[2].is_grouped);
        assert_eq!(groups[2].primary_item_id, poll.id);

        assert!(!groups[3].is_grouped);
        assert_eq!(groups[3].primary_item_id, single.id);
    }

    #[test]
    fn activity_briefing_groups_prioritize_mentions_space_names_and_summary_counts() {
        use std::collections::HashSet;

        let space_a = Uuid::new_v4();
        let space_b = Uuid::new_v4();
        let post_a = Uuid::new_v4();
        let post_b = Uuid::new_v4();

        let mk = |kind: &str,
                  actor: &str,
                  body: &str,
                  space: Option<(Uuid, &str)>,
                  post: Option<Uuid>,
                  is_read: bool,
                  ts: i64| AlkemioNotificationItem {
            id: Uuid::new_v4(),
            category: "SPACES".into(),
            kind: kind.into(),
            title: "Municipal Mobility Proposals".into(),
            body: body.into(),
            actor_name: Some(actor.into()),
            actor_avatar_mxc: None,
            actor_avatar_monogram: "M".into(),
            actor_avatar_color_index: 0,
            is_read,
            created_at_ms: ts,
            browser_url: None,
            document_target: None,
            referenced_room_ids: Vec::new(),
            target_message_id: None,
            target_space_id: space.map(|(id, _)| id),
            target_space_name: space.map(|(_, n)| n.to_string()),
            target_post_id: post,
            target_request_id: None,
            invitation_action: None,
            briefing_section: ActivityBriefingSection::Earlier,
        };

        // Newer ordinary comment + slightly older mention: mention wins `primary_item_id` & reason!
        let latest_comment = mk(
            "comment_created",
            "Sofia Lind",
            "Looks great overall",
            Some((space_a, "Climate Lab")),
            Some(post_a),
            false,
            5000,
        );
        let mention = mk(
            "user_mentioned",
            "Marcus Chen",
            "Can we lock the benchmarks?",
            Some((space_a, "Climate Lab")),
            Some(post_a),
            false,
            4000,
        );
        let moved_item = mk(
            "space_update",
            "Nora Chen",
            "Workshop moved to Friday",
            Some((space_b, "Coastal Hub")),
            Some(post_b),
            false,
            3000,
        );
        let still_open = mk(
            "poll_opened",
            "Noah Becker",
            "Vote before Friday",
            Some((space_a, "Climate Lab")),
            Some(Uuid::new_v4()),
            true,
            2000,
        );

        let empty = HashSet::new();
        let all = [
            latest_comment.clone(),
            mention.clone(),
            moved_item.clone(),
            still_open.clone(),
        ];
        let groups = group_activity_briefing_items(&all, &empty, &empty, &empty);
        assert_eq!(groups[0].primary_item_id, mention.id);
        assert_eq!(groups[0].reason_kind, ActivityGroupReasonKind::Mention);
        assert_eq!(groups[0].reason_actor.as_deref(), Some("Marcus Chen"));
        assert_eq!(
            groups[0].reason_excerpt.as_deref(),
            Some("Can we lock the benchmarks?")
        );
        assert_eq!(groups[0].target_space_name.as_deref(), Some("Climate Lab"));
        assert_eq!(groups[0].latest_created_at_ms, 5000);

        let summary = summarize_activity_briefing(&all, &empty, &empty, &empty);
        assert_eq!(summary.needs_you_badge_count, 2);
        assert_eq!(summary.moved_count, 1);
        assert_eq!(summary.still_open_count, 1);
        assert_eq!(summary.distinct_space_count, 2);
        assert!(!summary.still_open_expanded_by_default);

        // When nothing new sits above `✓ That's everything`, `Still open` expands by default.
        let caught_up = summarize_activity_briefing(&[still_open], &empty, &empty, &empty);
        assert_eq!(caught_up.needs_you_badge_count, 0);
        assert_eq!(caught_up.moved_count, 0);
        assert_eq!(caught_up.still_open_count, 1);
        assert_eq!(caught_up.distinct_space_count, 0);
        assert!(caught_up.still_open_expanded_by_default);

        // `CommentsOnResponse` matches `server-go`'s `contribution` comment kind, and
        // `organization_mention` does NOT trigger personal `Mention` priority.
        let resp_post = Uuid::new_v4();
        let rc1 = mk(
            "core.space_collaboration_callout_post_contribution_comment",
            "Elena Novak",
            "Great point on baseline",
            Some((space_a, "Climate Lab")),
            Some(resp_post),
            false,
            6000,
        );
        let rc2 = mk(
            "core.organization_mention",
            "Liam Brooks",
            "Tagged org in thread",
            Some((space_a, "Climate Lab")),
            Some(resp_post),
            false,
            5500,
        );
        let resp_groups =
            group_activity_briefing_items(&[rc1.clone(), rc2], &empty, &empty, &empty);
        assert_eq!(resp_groups.len(), 1);
        assert_eq!(resp_groups[0].primary_item_id, rc1.id);
        assert_eq!(
            resp_groups[0].reason_kind,
            ActivityGroupReasonKind::CommentsOnResponse
        );
    }

    #[test]
    fn app_preferences_experimental_spaces_defaults_off_for_new_and_legacy_json() {
        let defaults = AppPreferences::default();
        assert!(!defaults.experimental_spaces_enabled);

        // Legacy JSON missing `experimental_spaces_enabled` MUST deserialize to `false`.
        let legacy: AppPreferences = serde_json::from_str("{}").unwrap();
        assert!(!legacy.experimental_spaces_enabled);

        let mut enabled = defaults;
        enabled.experimental_spaces_enabled = true;
        let roundtripped: AppPreferences =
            serde_json::from_str(&serde_json::to_string(&enabled).unwrap()).unwrap();
        assert!(roundtripped.experimental_spaces_enabled);
    }

    #[test]
    fn resolve_activity_feed_tap_keeps_stacked_and_non_stacked_in_app() {
        // Compact phone: native Document & matched Chat open directly; everything else pushes Detail
        // (NEVER bounces straight to external browser!).
        assert_eq!(
            resolve_activity_feed_tap(ActivityFeedTapInput {
                has_native_document_target: true,
                has_matched_chat_room: false,
                has_http_url: true,
                is_compact_phone: true,
                force_browser: false,
            }),
            ActivityFeedTapAction::OpenDocument
        );
        assert_eq!(
            resolve_activity_feed_tap(ActivityFeedTapInput {
                has_native_document_target: false,
                has_matched_chat_room: true,
                has_http_url: true,
                is_compact_phone: true,
                force_browser: false,
            }),
            ActivityFeedTapAction::OpenChatRoom
        );
        // Comment/reply/mention on a Space post (no doc, no chat) -> pushes Detail on phone.
        assert_eq!(
            resolve_activity_feed_tap(ActivityFeedTapInput {
                has_native_document_target: false,
                has_matched_chat_room: false,
                has_http_url: true,
                is_compact_phone: true,
                force_browser: false,
            }),
            ActivityFeedTapAction::SelectOrPushDetail
        );
        // Desktop / iPad / Tablet: single tap ALWAYS selects in Column 3 unless force_browser.
        assert_eq!(
            resolve_activity_feed_tap(ActivityFeedTapInput {
                has_native_document_target: true,
                has_matched_chat_room: true,
                has_http_url: true,
                is_compact_phone: false,
                force_browser: false,
            }),
            ActivityFeedTapAction::SelectOrPushDetail
        );
        // Explicit Cmd+Click opens browser only when an HTTP(S) URL exists; otherwise falls back to Detail.
        assert_eq!(
            resolve_activity_feed_tap(ActivityFeedTapInput {
                has_native_document_target: true,
                has_matched_chat_room: false,
                has_http_url: true,
                is_compact_phone: false,
                force_browser: true,
            }),
            ActivityFeedTapAction::OpenBrowser
        );
        assert_eq!(
            resolve_activity_feed_tap(ActivityFeedTapInput {
                has_native_document_target: true,
                has_matched_chat_room: false,
                has_http_url: false,
                is_compact_phone: false,
                force_browser: true,
            }),
            ActivityFeedTapAction::SelectOrPushDetail
        );
    }

    #[test]
    fn resolve_activity_open_target_respects_native_priority_and_experimental_spaces_gate() {
        // Native Document beats comment deep-link even when Spaces is OFF (e.g. Memo/Whiteboard comment).
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: true,
                has_matched_chat_room: false,
                has_comment_deep_link: true,
                has_space_target: true,
                has_http_url: true,
                experimental_spaces_enabled: false,
                supports_standalone_comment_sheet: false,
                force_browser: false,
            }),
            ActivityOpenTargetAction::OpenDocument
        );
        // Matched Chat room beats comment deep-link even when Spaces is OFF.
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: false,
                has_matched_chat_room: true,
                has_comment_deep_link: true,
                has_space_target: false,
                has_http_url: true,
                experimental_spaces_enabled: false,
                supports_standalone_comment_sheet: true,
                force_browser: false,
            }),
            ActivityOpenTargetAction::OpenChatRoom
        );
        // Space comment when Spaces is OFF & no standalone comment sheet -> OpenBrowser (no duplicate Comments CTA).
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: false,
                has_matched_chat_room: false,
                has_comment_deep_link: true,
                has_space_target: true,
                has_http_url: true,
                experimental_spaces_enabled: false,
                supports_standalone_comment_sheet: false,
                force_browser: false,
            }),
            ActivityOpenTargetAction::OpenBrowser
        );
        // Space comment when Spaces is OFF & standalone comment sheet IS supported (Android) -> OpenCommentDeepLink.
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: false,
                has_matched_chat_room: false,
                has_comment_deep_link: true,
                has_space_target: true,
                has_http_url: true,
                experimental_spaces_enabled: false,
                supports_standalone_comment_sheet: true,
                force_browser: false,
            }),
            ActivityOpenTargetAction::OpenCommentDeepLink
        );
        // Space comment when Spaces is ON -> OpenCommentDeepLink everywhere.
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: false,
                has_matched_chat_room: false,
                has_comment_deep_link: true,
                has_space_target: true,
                has_http_url: true,
                experimental_spaces_enabled: true,
                supports_standalone_comment_sheet: false,
                force_browser: false,
            }),
            ActivityOpenTargetAction::OpenCommentDeepLink
        );
        // Space target only: OpenSpace when Spaces ON, OpenBrowser when Spaces OFF.
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_space_target: true,
                has_http_url: true,
                experimental_spaces_enabled: true,
                ..Default::default()
            }),
            ActivityOpenTargetAction::OpenSpace
        );
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_space_target: true,
                has_http_url: true,
                experimental_spaces_enabled: false,
                ..Default::default()
            }),
            ActivityOpenTargetAction::OpenBrowser
        );
        // force_browser overrides native targets when URL exists, else None.
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: true,
                has_http_url: true,
                force_browser: true,
                ..Default::default()
            }),
            ActivityOpenTargetAction::OpenBrowser
        );
        assert_eq!(
            resolve_activity_open_target(ActivityOpenTargetInput {
                has_native_document_target: true,
                has_http_url: false,
                force_browser: true,
                ..Default::default()
            }),
            ActivityOpenTargetAction::None
        );
    }
}
