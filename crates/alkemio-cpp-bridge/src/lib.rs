use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, Once};
use std::time::Duration;

mod board;
mod call_media;
use board::CppBoardSession;
mod collab;
use collab::{CppDocumentEvents, CppMemoSession};

use alkemio_auth::{LoopbackCallbackServer, OidcConfig, SecureStore};
use alkemio_core::{CoreEvent, CoreEventReceiver, EngineConfig, MessengerEngine};
use alkemio_domain::{
    AccountPrivacySettings, ActivityBriefingSection, ActivityGroupReasonKind, ActorId, ActorKind,
    ActorLink, ActorProfile, AlkemioNotificationItem, AlkemioNotificationsPage, AppBadgeMode,
    AppPreferences, AppearancePreference, BadgeSummary, CallConnectionState, CallLayoutMode,
    CallSurfaceMode, ChatFilter, ChatFolder, ChatFolderId, ChatFolderKind, ChatFolderSummary,
    ContinueWorkingItem, DockedMemoLayoutMode, DocumentId, DocumentKind, DomainError, DomainResult,
    Draft, InvitationAction, MediaKind, MediaVariant, MessageBody, MessageContent, MessageId,
    MessageReader, NotificationDecision, NotificationDocumentTarget, NotificationPolicyInput,
    NotificationScope, NotificationSound, PollChoiceHintKind, PollResultsVisibility, PostOrder,
    PresenceState, ProfileVisibility, PushRouteTarget, QuickSwitcherItem, QuickSwitcherKind,
    ReactionGroup, ReactionSender, RoomId, RoomKind, RoomMember, RoomMemberRole, RoomSummary,
    ScreenShareOptimization, SendKeyBehavior, SendState, SharedContentCounts, SharedContentItem,
    SharedContentKind, SpaceLensState, SyncStatus, TimelineItem, UpdateActorProfileInput,
    UserContactPolicy, UserDirectoryEntry, WopiDocumentSession, WopiNavigationDecision,
    can_start_call_in_room as domain_can_start_call_in_room,
    classify_activity_briefing_section as domain_classify_activity_briefing_section,
    classify_push_url, compute_call_grid_columns as domain_compute_call_grid_columns,
    compute_effective_badge_count, compute_timeline_presentation,
    compute_wopi_refresh_delay_ms as domain_compute_wopi_refresh_delay_ms,
    compute_wopi_retry_delay_ms as domain_compute_wopi_retry_delay_ms,
    emoji_categories as domain_emoji_categories, emojis_in_category as domain_emojis_in_category,
    evaluate_message_notification, evaluate_poll_selection as domain_evaluate_poll_selection,
    evaluate_wopi_navigation as domain_evaluate_wopi_navigation,
    format_call_elapsed_duration as domain_format_call_elapsed_duration,
    format_file_size_label as domain_format_file_size_label,
    group_activity_briefing_items as domain_group_activity_briefing_items,
    infer_mime_type_from_filename as domain_infer_mime_type,
    media_kind_for_mime as domain_media_kind_for_mime,
    mention_replacement_text as domain_mention_replacement_text,
    normalize_call_participant_name as domain_normalize_call_participant_name,
    rank_mention_candidates as domain_rank_mention_candidates,
    reconcile_call_layout_for_screen_share as domain_reconcile_call_layout_for_screen_share,
    resolve_call_surface as domain_resolve_call_surface,
    resolve_docked_memo_layout as domain_resolve_docked_memo_layout,
    safe_wopi_browser_url as domain_safe_wopi_browser_url, search_emojis as domain_search_emojis,
    should_show_poll_results as domain_should_show_poll_results,
    should_show_poll_total as domain_should_show_poll_total, strip_leading_reply_quote_plain,
    summarize_activity_briefing as domain_summarize_activity_briefing,
    trailing_emoji_shortcode_query as domain_trailing_emoji_shortcode_query,
    trailing_mention_query as domain_trailing_mention_query,
};
use call_media::{BridgeCallError, CallMediaBackend};
use cxx::UniquePtr;
use tokio::sync::broadcast::error::{RecvError, TryRecvError};
use tokio::sync::watch;
use url::Url;
use uuid::Uuid;

static TRACING_INIT: Once = Once::new();

fn init_tracing() {
    TRACING_INIT.call_once(|| {
        let filter = tracing_subscriber::EnvFilter::try_from_env("ALKEMIO_LOG")
            .or_else(|_| tracing_subscriber::EnvFilter::try_from_default_env())
            .unwrap_or_else(|_| {
                tracing_subscriber::EnvFilter::new("alkemio_matrix=info,alkemio_core=info,warn")
            });
        let _ = tracing_subscriber::fmt()
            .with_env_filter(filter)
            .with_target(true)
            .try_init();
    });
}

#[allow(clippy::too_many_arguments)]
#[cxx::bridge(namespace = "alkemio::cpp_bridge")]
pub mod ffi {
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppErrorKind {
        None,
        InvalidArgument,
        Unauthenticated,
        SecondFactorRequired,
        Forbidden,
        NotFound,
        Network,
        Unavailable,
        Storage,
        RateLimited,
        Internal,
    }

    #[derive(Debug, Clone)]
    pub struct CppError {
        pub has_error: bool,
        pub kind: CppErrorKind,
        pub message: String,
        pub retry_after_ms: u64,
    }

    #[derive(Debug, Clone)]
    pub struct CppSecureStoreOpResult {
        pub ok: bool,
        pub found: bool,
        pub value: String,
        pub error_message: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppEngineConfig {
        pub homeserver_url: String,
        pub graphql_url: String,
        pub server_name: String,
        pub data_dir: String,
        pub oauth_client_id: String,
        pub oauth_redirect_uri: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppLoginRequest {
        pub authorize_url: String,
        pub state: String,
        pub device_id: String,
        pub redirect_uri: String,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppSyncStatusKind {
        Idle,
        Connecting,
        Syncing,
        Backoff,
        Disconnected,
    }

    #[derive(Debug, Clone)]
    pub struct CppSyncStatus {
        pub kind: CppSyncStatusKind,
        pub retry_in_ms: u64,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppRoomKind {
        Direct,
        Group,
        Updates,
        Comments,
        Discussion,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppChatFilterKind {
        All,
        Unread,
        People,
        Groups,
        Archived,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppPresenceState {
        Online,
        Unavailable,
        Offline,
    }

    #[derive(Debug, Clone)]
    pub struct CppActorPresence {
        pub actor_id: String,
        pub presence: CppPresenceState,
    }

    #[derive(Debug, Clone)]
    pub struct CppActorPresenceListResult {
        pub entries: Vec<CppActorPresence>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalPresenceResult {
        pub has_value: bool,
        pub value: CppPresenceState,
        pub error: CppError,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppSendState {
        LocalEcho,
        Sent,
        Failed,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppMemberRole {
        Admin,
        Moderator,
        Member,
        ReadOnly,
    }

    #[derive(Debug, Clone)]
    pub struct CppReactionGroup {
        pub key: String,
        pub count: u32,
        pub reacted_by_me: bool,
        pub my_reaction_event_id: String,
        pub preview_senders: Vec<String>,
    }

    #[derive(Debug, Clone)]
    pub struct CppReactionSender {
        pub emoji_key: String,
        pub actor_id: String,
        pub display_name: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub event_id: String,
        pub timestamp_ms: i64,
    }

    #[derive(Debug, Clone)]
    pub struct CppMessageReader {
        pub actor_id: String,
        pub display_name: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub has_read_at_ms: bool,
        pub read_at_ms: i64,
    }

    #[derive(Debug, Clone)]
    pub struct CppRoomSummary {
        pub id: String,
        pub matrix_room_id: String,
        pub kind: CppRoomKind,
        pub title: String,
        pub topic: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub unread_count: u32,
        pub highlight_count: u32,
        pub last_message_id: String,
        pub last_message_preview: String,
        pub has_last_message_ts: bool,
        pub last_message_ts_ms: i64,
        pub typing_actor_ids: Vec<String>,
        pub typing_names: Vec<String>,
        pub is_pinned: bool,
        pub is_muted: bool,
        pub is_archived: bool,
        pub is_marked_unread: bool,
        pub draft_text: String,
        pub direct_peer_id: String,
        pub peer_presence: CppPresenceState,
        pub is_virtual_contributor: bool,
        pub active_call_id: String,
        pub active_call_participants: Vec<String>,
        pub folder_ids: Vec<String>,
        pub can_edit_info: bool,
        pub can_invite: bool,
        pub can_kick_ban: bool,
        pub can_manage_roles: bool,
        pub can_reset_conversation: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppTimelineItem {
        pub id: String,
        pub matrix_event_id: String,
        pub room_id: String,
        pub sender_id: String,
        pub sender_name: String,
        pub sender_avatar_mxc: String,
        pub sender_avatar_monogram: String,
        pub sender_avatar_color_index: u8,
        pub sender_is_virtual_contributor: bool,
        pub timestamp_ms: i64,
        pub body_plain: String,
        pub display_body_plain: String,
        pub media_mxc_uri: String,
        pub media_mime_type: String,
        pub media_filename: String,
        pub media_kind: String,
        pub media_width: u32,
        pub media_height: u32,
        pub media_size_bytes: u64,
        pub media_duration_ms: u64,
        pub is_voice_note: bool,
        pub is_redacted: bool,
        pub is_edited: bool,
        pub mentioned_user_ids: Vec<String>,
        pub mentions_room: bool,
        pub reply_to_id: String,
        pub reply_preview_sender: String,
        pub reply_preview_snippet: String,
        pub reply_quote_excerpt: String,
        pub thread_root_id: String,
        pub thread_reply_count: u32,
        pub reactions: Vec<CppReactionGroup>,
        pub send_state: CppSendState,
        pub is_grouped_with_previous: bool,
        pub starts_new_day_utc: bool,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppChatFolderKind {
        All,
        Unread,
        People,
        Groups,
        Custom,
    }

    #[derive(Debug, Clone)]
    pub struct CppChatFolder {
        pub id: String,
        pub kind: CppChatFolderKind,
        pub title: String,
        pub icon_emoji: String,
        pub position: u32,
        pub is_hidden: bool,
        pub shows_unread_count: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppChatFolderSummary {
        pub folder: CppChatFolder,
        pub chat_count: u32,
        pub unread_chat_count: u32,
        pub muted_unread_chat_count: u32,
        pub mention_count: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppBadgeSummary {
        pub unread_chats: u32,
        pub unread_messages: u32,
        pub mentions: u32,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppQuickSwitcherKind {
        Chat,
        Folder,
    }

    #[derive(Debug, Clone)]
    pub struct CppQuickSwitcherItem {
        pub kind: CppQuickSwitcherKind,
        pub id: String,
        pub title: String,
        pub subtitle: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub icon_emoji: String,
        pub unread_count: u32,
        pub is_muted: bool,
        pub match_score: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppRoomMember {
        pub actor_id: String,
        pub matrix_user_id: String,
        pub display_name: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub role: CppMemberRole,
        pub presence: CppPresenceState,
        pub is_virtual_contributor: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppUserDirectoryEntry {
        pub actor_id: String,
        pub matrix_user_id: String,
        pub display_name: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppSendKeyBehavior {
        Enter,
        ModifierEnter,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppAppearancePreference {
        System,
        Light,
        Dark,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppNotificationScope {
        AllMessages,
        MentionsAndPeople,
        Nothing,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppNotificationSound {
        Default,
        Pop,
        Bell,
        Soft,
        None,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppAppBadgeMode {
        UnreadMessages,
        UnreadChats,
        Off,
    }

    #[derive(Debug, Clone)]
    pub struct CppAppPreferences {
        pub send_key: CppSendKeyBehavior,
        pub show_link_previews: bool,
        pub show_archived_chats: bool,
        pub appearance: CppAppearancePreference,
        pub close_to_tray: bool,
        pub launch_at_login: bool,
        pub send_read_receipts: bool,
        pub send_typing_indicators: bool,
        pub notifications_enabled: bool,
        pub notification_scope: CppNotificationScope,
        pub show_message_preview: bool,
        pub play_sound: bool,
        pub sound: CppNotificationSound,
        pub play_sound_in_open_chat: bool,
        pub mute_sounds_in_call: bool,
        pub badge_mode: CppAppBadgeMode,
        pub experimental_spaces_enabled: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppNotificationDecision {
        pub show_banner: bool,
        pub play_sound: bool,
        pub sound: CppNotificationSound,
        pub banner_title: String,
        pub banner_body: String,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppActivityBriefingSection {
        NeedsYou,
        Moved,
        StillOpen,
        Earlier,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppPollChoiceHintKind {
        ExactOne,
        ExactCount,
        Range,
        AtLeast,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct CppPollSelectionEvaluation {
        pub can_submit: bool,
        pub effective_min: u32,
        pub effective_max: u32,
        pub hint_kind: CppPollChoiceHintKind,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppWopiNavigationDecision {
        AllowInFrame,
        OpenExternalBrowser,
        Block,
    }

    #[derive(Debug, Clone)]
    pub struct CppAlkemioNotificationItem {
        pub id: String,
        pub category: String,
        pub kind: String,
        pub title: String,
        pub body: String,
        pub actor_name: String,
        pub actor_avatar_mxc: String,
        pub actor_avatar_monogram: String,
        pub actor_avatar_color_index: u8,
        pub is_read: bool,
        pub created_at_ms: i64,
        pub browser_url: String,
        pub has_document_target: bool,
        pub document_id: String,
        /// Only meaningful when `has_document_target` is `true` (defaults to `Memo` otherwise).
        pub document_kind: CppDocumentKind,
        pub document_title: String,
        pub document_url: String,
        pub document_discussion_room_id: String,
        pub target_room_id: String,
        pub target_message_id: String,
        pub target_space_id: String,
        pub target_space_name: String,
        pub target_post_id: String,
        pub target_request_id: String,
        pub has_invitation_action: bool,
        pub invitation_request_id: String,
        pub invitation_space_id: String,
        pub invitation_accept_event: String,
        pub invitation_reject_event: String,
        pub briefing_section: CppActivityBriefingSection,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppActivityGroupReasonKind {
        Mention,
        Reply,
        CommentsOnResponse,
        LatestUpdate,
    }

    #[derive(Debug, Clone)]
    pub struct CppActivityBriefingSummary {
        pub needs_you_badge_count: u32,
        pub moved_count: u32,
        pub still_open_count: u32,
        pub earlier_count: u32,
        pub distinct_space_count: u32,
        pub still_open_expanded_by_default: bool,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppPollResultsVisibility {
        Visible,
        TotalOnly,
        Hidden,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppDockedMemoLayoutMode {
        FullWorkbench,
        AutoHideSidebar,
        ReferenceStripSideDiscussion,
        ReferenceStripOverlayDrawer,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppActivityFeedTapAction {
        SelectOrPushDetail,
        OpenDocument,
        OpenChatRoom,
        OpenBrowser,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct CppActivityFeedTapInput {
        pub has_native_document_target: bool,
        pub has_matched_chat_room: bool,
        pub has_http_url: bool,
        pub is_compact_phone: bool,
        pub force_browser: bool,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppActivityOpenTargetAction {
        OpenDocument,
        OpenChatRoom,
        OpenCommentDeepLink,
        OpenSpace,
        OpenBrowser,
        None,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct CppActivityOpenTargetInput {
        pub has_native_document_target: bool,
        pub has_matched_chat_room: bool,
        pub has_comment_deep_link: bool,
        pub has_space_target: bool,
        pub has_http_url: bool,
        pub experimental_spaces_enabled: bool,
        pub supports_standalone_comment_sheet: bool,
        pub force_browser: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppActivityBriefingGroup {
        pub group_id: String,
        pub section: CppActivityBriefingSection,
        pub primary_item_id: String,
        pub item_ids: Vec<String>,
        pub target_space_id: String,
        pub target_space_name: String,
        pub target_post_id: String,
        pub target_title: String,
        pub actor_names: Vec<String>,
        pub reason_kind: CppActivityGroupReasonKind,
        pub reason_actor: String,
        pub reason_excerpt: String,
        pub total_count: u32,
        pub unread_count: u32,
        pub latest_created_at_ms: i64,
        pub is_grouped: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppAlkemioNotificationsPage {
        pub items: Vec<CppAlkemioNotificationItem>,
        pub unread_count: u32,
        pub end_cursor: String,
        pub has_next_page: bool,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppPushRouteKind {
        None,
        OpenChat,
        OpenExternalUrl,
    }

    #[derive(Debug, Clone)]
    pub struct CppPushRouteTarget {
        pub kind: CppPushRouteKind,
        pub room_uuid: String,
        pub url: String,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppActorKind {
        User,
        Agent,
        Organization,
        Generic,
    }

    #[derive(Debug, Clone)]
    pub struct CppActorLink {
        pub id: String,
        pub role: String,
        pub uri: String,
        pub title: String,
        pub description: String,
        pub sort_order: i32,
    }

    #[derive(Debug, Clone)]
    pub struct CppActorProfile {
        pub id: String,
        pub is_self: bool,
        pub actor_type: String,
        pub kind: CppActorKind,
        pub handle: String,
        pub display_name: String,
        pub tagline: String,
        pub description: String,
        pub avatar_mxc_uri: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub location_display: String,
        pub email: String,
        pub phone: String,
        pub website: String,
        pub skills: Vec<String>,
        pub keywords: Vec<String>,
        pub links: Vec<CppActorLink>,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCoreEventKind {
        SessionChanged,
        SyncStatusChanged,
        RoomsUpdated,
        ChatFoldersChanged,
        PresenceUpdated,
        AppPreferencesChanged,
        TimelineUpdated,
        OutboxUpdated,
        CallStateChanged,
        IncomingCall,
        CallDeclined,
        CallMediaChanged,
        Error,
    }

    #[derive(Debug, Clone)]
    pub struct CppCoreEvent {
        pub kind: CppCoreEventKind,
        pub authenticated: bool,
        pub sync_status: CppSyncStatus,
        pub rooms: Vec<CppRoomSummary>,
        pub room_id: String,
        pub call_active: bool,
        pub call_id: String,
        pub caller_id: String,
        pub caller_name: String,
        pub decliner_id: String,
        pub event_id: String,
        pub member_event_id: String,
        pub call_is_video: bool,
        pub timestamp_ms: i64,
        pub expires_at_ms: i64,
        pub message: String,
        pub preferences: CppAppPreferences,
    }

    #[derive(Debug, Clone)]
    pub struct CppUnitResult {
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoolResult {
        pub value: bool,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppStringResult {
        pub value: String,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppLoginRequestResult {
        pub request: CppLoginRequest,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppRoomsResult {
        pub rooms: Vec<CppRoomSummary>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppTimelineResult {
        pub items: Vec<CppTimelineItem>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppHistoryPageResult {
        pub items: Vec<CppTimelineItem>,
        pub next_batch: String,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppMembersResult {
        pub members: Vec<CppRoomMember>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppReactionSendersResult {
        pub senders: Vec<CppReactionSender>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppMessageReadersResult {
        pub readers: Vec<CppMessageReader>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppUsersResult {
        pub users: Vec<CppUserDirectoryEntry>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppBadgeSummaryResult {
        pub badge: CppBadgeSummary,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppUpdateChatFolderPatch {
        pub folder_id: String,
        pub title: String,
        pub update_title: bool,
        pub icon_emoji: String,
        pub update_icon: bool,
        pub is_hidden: bool,
        pub update_hidden: bool,
        pub shows_unread_count: bool,
        pub update_shows_unread: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppChatFolderResult {
        pub folder: CppChatFolder,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppChatFoldersResult {
        pub folders: Vec<CppChatFolderSummary>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppQuickSwitcherResult {
        pub items: Vec<CppQuickSwitcherItem>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppU32Result {
        pub value: u32,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppU64Result {
        pub value: u64,
        pub error: CppError,
    }

    #[derive(Clone)]
    pub struct CppWopiDocumentSession {
        pub document_id: String,
        pub doc_type: String,
        pub title: String,
        pub editor_url: String,
        pub token: String,
        pub expires_at: String,
        pub expires_at_ms: i64,
        pub edit_denied_reason: String,
        pub can_edit: bool,
    }

    #[derive(Clone)]
    pub struct CppWopiDocumentSessionResult {
        pub session: CppWopiDocumentSession,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppRoomMessageContextPageResult {
        pub items: Vec<CppTimelineItem>,
        pub target_event_found: bool,
        pub start_token: String,
        pub end_token: String,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppStringListResult {
        pub values: Vec<String>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppAppPreferencesResult {
        pub preferences: CppAppPreferences,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppAlkemioNotificationsPageResult {
        pub page: CppAlkemioNotificationsPage,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppActorProfileResult {
        pub profile: CppActorProfile,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppUpdateActorProfileInput {
        pub update_display_name: bool,
        pub display_name: String,
        pub update_tagline: bool,
        pub tagline: String,
        pub update_description: bool,
        pub description: String,
        pub update_handle: bool,
        pub handle: String,
        pub update_first_name: bool,
        pub first_name: String,
        pub update_last_name: bool,
        pub last_name: String,
        pub update_phone: bool,
        pub phone: String,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppUserContactPolicy {
        AnyRegistered,
        Nobody,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppProfileVisibility {
        Public,
        Registered,
        Members,
    }

    #[derive(Debug, Clone)]
    pub struct CppAccountPrivacySettings {
        pub chat_contact: CppUserContactPolicy,
        pub allow_email_contact: bool,
        pub profile_visibility: CppProfileVisibility,
        pub show_contribution_roles_publicly: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppAccountPrivacySettingsResult {
        pub settings: CppAccountPrivacySettings,
        pub error: CppError,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppSharedContentKind {
        Media,
        Files,
        Links,
    }

    #[derive(Debug, Clone)]
    pub struct CppSharedContentCounts {
        pub media_count: u32,
        pub files_count: u32,
        pub links_count: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppSharedContentCountsResult {
        pub counts: CppSharedContentCounts,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppSharedContentItem {
        pub message_id: String,
        pub room_id: String,
        pub sender_id: String,
        pub sender_name: String,
        pub timestamp_ms: i64,
        pub kind: CppSharedContentKind,
        pub media_kind: String,
        pub mxc_uri: String,
        pub mime_type: String,
        pub filename: String,
        pub width: u32,
        pub height: u32,
        pub size_bytes: u64,
        pub duration_ms: u64,
        pub is_voice_note: bool,
        pub url: String,
        pub url_domain: String,
        pub text_snippet: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppSharedContentResult {
        pub items: Vec<CppSharedContentItem>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppEmojiEntry {
        pub emoji: String,
        pub category: String,
        pub name: String,
        pub shortcode: String,
        pub keywords: Vec<String>,
    }

    #[derive(Debug, Clone)]
    pub struct CppEmojiShortcodeQuery {
        pub has_query: bool,
        pub query: String,
        pub start_byte: u32,
        pub end_byte: u32,
        pub start_utf16: u32,
        pub end_utf16: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppMentionQuery {
        pub has_query: bool,
        pub query: String,
        pub start_byte: u32,
        pub end_byte: u32,
        pub start_utf16: u32,
        pub end_utf16: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppMentionCandidate {
        pub is_room: bool,
        pub actor_id: String,
        pub matrix_user_id: String,
        pub display_name: String,
        pub insert_label: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCallConnectionState {
        Disconnected,
        Connecting,
        Connected,
        Reconnecting,
        Failed,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCallSurfaceMode {
        Hidden,
        Stage,
        MinimizedCard,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCallLayoutMode {
        Grid,
        Speaker,
        ShareFocus,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub struct CppCallLayoutTransition {
        pub layout_mode: CppCallLayoutMode,
        pub has_pre_share_layout: bool,
        pub pre_share_layout: CppCallLayoutMode,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppScreenShareOptimization {
        SharpText,
        SmoothVideo,
    }

    #[derive(Debug, Clone, Copy)]
    pub struct CppScreenShareCapabilities {
        pub can_enumerate_displays: bool,
        pub can_enumerate_windows: bool,
        pub can_capture_system_audio: bool,
        pub can_toggle_cursor: bool,
        pub uses_system_picker_portal: bool,
    }

    #[derive(Debug, Clone, Copy)]
    pub struct CppScreenShareOptions {
        pub include_system_audio: bool,
        pub show_cursor: bool,
        pub optimization: CppScreenShareOptimization,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallParticipantView {
        pub id: String,
        pub display_name: String,
        pub avatar_mxc: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub is_local: bool,
        pub is_speaking: bool,
        pub is_muted: bool,
        pub has_camera: bool,
        pub has_screen_share: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallSessionView {
        pub room_id: String,
        pub room_title: String,
        pub call_id: String,
        pub connection_state: CppCallConnectionState,
        pub error_message: String,
        pub surface_mode: CppCallSurfaceMode,
        pub layout_mode: CppCallLayoutMode,
        pub started_at_ms: i64,
        pub is_mic_enabled: bool,
        pub is_camera_enabled: bool,
        pub is_screen_sharing: bool,
        pub sharing_source_title: String,
        pub participants: Vec<CppCallParticipantView>,
        pub capabilities: CppScreenShareCapabilities,
    }

    #[derive(Debug, Clone)]
    pub struct CppLiveKitJoin {
        pub room_id: String,
        pub call_id: String,
        pub livekit_url: String,
        pub jwt: String,
        pub member_event_id: String,
        pub join_token: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppLiveKitJoinResult {
        pub join: CppLiveKitJoin,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallAudioDevice {
        pub id: String,
        pub name: String,
        pub is_default: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallAudioDevicesResult {
        pub inputs: Vec<CppCallAudioDevice>,
        pub outputs: Vec<CppCallAudioDevice>,
        pub error: CppError,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallMediaParticipant {
        pub id: String,
        pub identity: String,
        pub display_name: String,
        pub avatar_monogram: String,
        pub avatar_color_index: u8,
        pub is_local: bool,
        pub is_speaking: bool,
        pub is_muted: bool,
        pub has_camera: bool,
        pub has_screen_share: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallMediaSnapshot {
        pub connection_state: CppCallConnectionState,
        pub error_message: String,
        pub is_mic_enabled: bool,
        pub is_camera_enabled: bool,
        pub is_screen_sharing: bool,
        pub participants: Vec<CppCallMediaParticipant>,
    }

    #[derive(Debug, Clone)]
    pub struct CppCallVideoFrame {
        pub participant_id: String,
        pub is_screen_share: bool,
        pub width: u32,
        pub height: u32,
        pub stride: u32,
        pub rgba: Vec<u8>,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppDocumentKind {
        Memo,
        Whiteboard,
        OfficeText,
        OfficeSheet,
        OfficeSlides,
        OfficeDrawing,
        Pdf,
        Other,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppDocumentIntent {
        Edit,
        View,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCollabPhase {
        Connecting,
        Loading,
        Live,
        Reconnecting,
        Offline,
        Draining,
        Ended,
        Closed,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCollabSaveState {
        Unconfirmed,
        Saving,
        Saved,
        Delayed,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppCollabBanner {
        DocumentDeleted,
        Unavailable,
        EditsNotSaved,
        SizeLimit,
        ContentRefused,
        AccessChangedWithLocalEdits,
        SingleEditor,
        NoEditPermission,
        RoomFull,
        Offline,
        JournalRestored,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppMemoNodeKind {
        Paragraph,
        Heading,
        CodeBlock,
        Blockquote,
        BulletList,
        OrderedList,
        ListItem,
        TaskList,
        TaskItem,
        Divider,
        Table,
        TableRow,
        TableCell,
        TableHeader,
        Image,
        HardBreak,
        Embed,
        Text,
        Unsupported,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppMemoMarkKind {
        Bold,
        Italic,
        Underline,
        Strike,
        Code,
        Highlight,
        Link,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalU32 {
        pub has_value: bool,
        pub value: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalI32 {
        pub has_value: bool,
        pub value: i32,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalBool {
        pub has_value: bool,
        pub value: bool,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalString {
        pub has_value: bool,
        pub value: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalCollabBanner {
        pub has_value: bool,
        pub value: CppCollabBanner,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalMemoNodeKind {
        pub has_value: bool,
        pub value: CppMemoNodeKind,
    }

    #[derive(Debug, Clone)]
    pub struct CppOptionalMemoSelection {
        pub has_value: bool,
        pub value: CppMemoSelection,
    }

    #[derive(Debug, Clone)]
    pub struct CppDocumentCan {
        pub read: bool,
        pub edit: bool,
        pub rename: bool,
        pub can_delete: bool,
        pub share: bool,
        pub sign: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppCollabIdentity {
        pub name: String,
        pub color: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppCollabStatus {
        pub phase: CppCollabPhase,
        pub save: CppCollabSaveState,
        pub banner: CppOptionalCollabBanner,
        pub editable: bool,
        pub view_only: bool,
        pub has_unsaved_edits: bool,
        pub users: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoPoint {
        pub segment: u32,
        pub cell: CppOptionalU32,
        pub offset: u32,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoSelection {
        pub anchor: CppMemoPoint,
        pub head: CppMemoPoint,
    }

    #[derive(Debug, Clone)]
    pub struct CppCollaborator {
        pub client_id: u64,
        pub name: String,
        pub color: String,
        pub selection: CppOptionalMemoSelection,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoMark {
        pub kind: CppMemoMarkKind,
        pub href: CppOptionalString,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoAttributes {
        pub level: CppOptionalU32,
        pub start: CppOptionalI32,
        pub checked: CppOptionalBool,
        pub language: CppOptionalString,
        pub src: CppOptionalString,
        pub alt: CppOptionalString,
        pub title: CppOptionalString,
        pub width: CppOptionalU32,
        pub height: CppOptionalU32,
        pub colspan: CppOptionalU32,
        pub rowspan: CppOptionalU32,
        pub colwidth: Vec<u32>,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoRun {
        pub text: String,
        pub marks: Vec<CppMemoMark>,
        pub attachment: CppOptionalMemoNodeKind,
        pub attributes: CppMemoAttributes,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoListLevel {
        pub kind: CppMemoNodeKind,
        pub index: u32,
        pub start: i32,
        pub checked: CppOptionalBool,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoParagraph {
        pub path: Vec<u32>,
        pub kind: CppMemoNodeKind,
        pub attributes: CppMemoAttributes,
        pub start: u32,
        pub end: u32,
        pub list: Vec<CppMemoListLevel>,
        pub show_marker: bool,
        pub quote_depth: u32,
        pub runs: Vec<CppMemoRun>,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoFlow {
        pub text: String,
        pub paragraphs: Vec<CppMemoParagraph>,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoCell {
        pub path: Vec<u32>,
        pub row: u32,
        pub column: u32,
        pub header: bool,
        pub attributes: CppMemoAttributes,
        pub flow: CppMemoFlow,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoSnapshot {
        pub revision: u64,
        pub segments: Vec<CppMemoSegment>,
        pub collaborators: Vec<CppCollaborator>,
        pub can_undo: bool,
        pub can_redo: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoChanges {
        pub revision: u64,
        pub patches: Vec<CppMemoPatch>,
        pub can_undo: bool,
        pub can_redo: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoNode {
        pub depth: u32,
        pub kind: CppMemoNodeKind,
        pub attributes: CppMemoAttributes,
        pub runs: Vec<CppMemoRun>,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppMemoSegmentKind {
        Flow,
        Table,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoSegment {
        pub kind: CppMemoSegmentKind,
        pub flow: CppMemoFlow,
        pub path: Vec<u32>,
        pub cells: Vec<CppMemoCell>,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppMemoPatchKind {
        ReplaceSegments,
        ReplaceParagraph,
        Collaborators,
    }

    #[derive(Debug, Clone)]
    pub struct CppMemoPatch {
        pub kind: CppMemoPatchKind,
        pub start: u32,
        pub delete_count: u32,
        pub segments: Vec<CppMemoSegment>,
        pub cell: CppOptionalU32,
        pub paragraph_index: u32,
        pub paragraph: Vec<CppMemoParagraph>,
        pub collaborators: Vec<CppCollaborator>,
    }

    #[derive(Debug, Clone)]
    pub struct CppDocumentChange {
        pub session: CppOptionalString,
        pub refresh_all: bool,
        pub closed: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppSpaceLiveEvent {
        pub event_json: CppOptionalString,
        pub refresh_all: bool,
        pub closed: bool,
    }

    #[derive(Debug, Clone)]
    pub struct CppDocumentInfo {
        pub found: bool,
        pub id: String,
        pub kind: CppDocumentKind,
        pub title: String,
        pub url: CppOptionalString,
        pub preview_url: CppOptionalString,
        pub context: CppOptionalString,
        pub can: CppDocumentCan,
        pub updated_at: String,
        pub draft_expires_at: CppOptionalString,
    }

    pub struct CppDocumentEventsResult {
        pub events: Box<CppDocumentEvents>,
        pub error: CppError,
    }

    pub struct CppSpaceLiveEventsResult {
        pub events: Box<CppSpaceLiveEvents>,
        pub error: CppError,
    }

    pub struct CppMemoOpenResult {
        pub memo: Box<CppMemoSession>,
        pub error: CppError,
    }

    pub struct CppDocumentInfoResult {
        pub value: CppDocumentInfo,
        pub error: CppError,
    }

    pub struct CppCollabStatusResult {
        pub value: CppCollabStatus,
        pub error: CppError,
    }

    pub struct CppMemoSnapshotResult {
        pub value: CppMemoSnapshot,
        pub error: CppError,
    }

    pub struct CppMemoChangesResult {
        pub value: CppMemoChanges,
        pub error: CppError,
    }

    pub struct CppMemoPdfResult {
        pub value: Vec<u8>,
        pub error: CppError,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppBoardRect {
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppOptionalBoardRect {
        pub has_value: bool,
        pub value: CppBoardRect,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppBoardPoint {
        pub x: f64,
        pub y: f64,
    }

    #[derive(Debug, Clone, Copy)]
    pub struct CppOptionalBoardPoint {
        pub has_value: bool,
        pub value: CppBoardPoint,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppOptionalU64 {
        pub has_value: bool,
        pub value: u64,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardLayer {
        Base,
        Lifted,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardPointerButton {
        Up,
        Down,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardPointerTool {
        Pointer,
        Laser,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardImageSize {
        Card,
        Screen,
        Original,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardEffectKind {
        Reaction,
        TimerChanged,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardEffect {
        pub kind: CppBoardEffectKind,
        pub emoji: String,
        pub x: f64,
        pub y: f64,
        pub sender_name: String,
        pub color: String,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardDrawItem {
        pub id: String,
        pub epoch: u64,
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
        pub angle: f64,
        pub bounds: CppBoardRect,
        pub opacity: f64,
        pub clip: CppOptionalBoardRect,
        pub layer: CppBoardLayer,
        pub ops: Vec<u8>,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardFrameInfo {
        pub id: String,
        pub name: String,
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardCursor {
        pub client_id: u64,
        pub display_name: String,
        pub color: String,
        pub x: f64,
        pub y: f64,
        pub button: CppBoardPointerButton,
        pub tool: CppBoardPointerTool,
        pub viewport_bounds: CppOptionalBoardRect,
        pub is_followed: bool,
        pub selected_element_ids: Vec<String>,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardLaserTrail {
        pub client_id: u64,
        pub color: String,
        pub points: Vec<CppBoardPoint>,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardTimer {
        pub started_by: String,
        pub remaining_seconds: u32,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardTool {
        Select,
        Hand,
        Rectangle,
        Diamond,
        Ellipse,
        Arrow,
        Line,
        Draw,
        Text,
        Frame,
        Eraser,
        Laser,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardPointerPhase {
        Down,
        Move,
        Up,
        Cancel,
        Hover,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardPointerDevice {
        Mouse,
        Touch,
        Pen,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardHandleKind {
        NorthWest,
        North,
        NorthEast,
        East,
        SouthEast,
        South,
        SouthWest,
        West,
        Rotate,
        Start,
        End,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardStrokeStyle {
        Solid,
        Dashed,
        Dotted,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardFillStyle {
        Solid,
        Hachure,
        CrossHatch,
        Zigzag,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardTextAlign {
        Left,
        Center,
        Right,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardArrowType {
        Straight,
        Curved,
        Elbow,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardArrowhead {
        None,
        Arrow,
        Bar,
        Dot,
        Circle,
        CircleOutline,
        Triangle,
        TriangleOutline,
        Diamond,
        DiamondOutline,
        CardinalityOne,
        CardinalityMany,
        CardinalityOneOrMany,
        CardinalityExactlyOne,
        CardinalityZeroOrOne,
        CardinalityZeroOrMany,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardStyleField {
        StrokeColor,
        BackgroundColor,
        StrokeWidth,
        StrokeStyle,
        FillStyle,
        Roughness,
        Rounded,
        Opacity,
        FontFamily,
        FontSize,
        TextAlign,
        StartArrowhead,
        EndArrowhead,
        ArrowType,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardCursorKind {
        Default,
        Crosshair,
        Grab,
        Grabbing,
        Text,
        Eraser,
        Resize,
        Rotate,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardCamera {
        pub origin: CppBoardPoint,
        pub zoom: f64,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardModifiers {
        pub shift: bool,
        pub alt: bool,
        pub control: bool,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardPointerSample {
        pub position: CppBoardPoint,
        pub phase: CppBoardPointerPhase,
        pub device: CppBoardPointerDevice,
        pub modifiers: CppBoardModifiers,
        pub pressure: f64,
        pub predicted: bool,
        pub click_count: u8,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardHandle {
        pub kind: CppBoardHandleKind,
        pub position: CppBoardPoint,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardSelectionBox {
        pub bounds: CppBoardRect,
        pub angle: f64,
        pub handles: Vec<CppBoardHandle>,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardSnapGuide {
        pub start: CppBoardPoint,
        pub end: CppBoardPoint,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardUiState {
        pub tool: CppBoardTool,
        pub tool_locked: bool,
        pub selection_count: u64,
        pub locked: bool,
        pub grouped: bool,
        pub style: CppBoardStyleSummary,
        pub can_undo: bool,
        pub can_redo: bool,
        pub grid_enabled: bool,
        pub snap_enabled: bool,
        pub cursor_kind: CppBoardCursorKind,
        pub selected_ids: Vec<String>,
        pub selected_image_id: CppOptionalString,
        pub selected_image_crop: CppOptionalBoardImageCrop,
        pub selected_elbow_id: CppOptionalString,
        pub selected_elbow_interior_segments: Vec<u64>,
        pub selected_elbow_pinned_segments: Vec<u64>,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardTextEditRequest {
        pub element_id: String,
        pub container_id: CppOptionalString,
        pub text: String,
        pub bounds: CppBoardRect,
        pub angle: f64,
        pub font_family: u16,
        pub font_size: f64,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardImageUpload {
        pub filename: String,
        pub mime_type: String,
        pub bytes: Vec<u8>,
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardF64 {
        pub has_value: bool,
        pub value: f64,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardBool {
        pub has_value: bool,
        pub value: bool,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardU16 {
        pub has_value: bool,
        pub value: u16,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardStrokeStyle {
        pub has_value: bool,
        pub value: CppBoardStrokeStyle,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardFillStyle {
        pub has_value: bool,
        pub value: CppBoardFillStyle,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardTextAlign {
        pub has_value: bool,
        pub value: CppBoardTextAlign,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardArrowhead {
        pub has_value: bool,
        pub value: CppBoardArrowhead,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppOptionalBoardArrowType {
        pub has_value: bool,
        pub value: CppBoardArrowType,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardStylePatch {
        pub stroke_color: CppOptionalString,
        pub background_color: CppOptionalString,
        pub stroke_width: CppOptionalBoardF64,
        pub stroke_style: CppOptionalBoardStrokeStyle,
        pub fill_style: CppOptionalBoardFillStyle,
        pub roughness: CppOptionalBoardF64,
        pub rounded: CppOptionalBoardBool,
        pub opacity: CppOptionalBoardF64,
        pub font_family: CppOptionalBoardU16,
        pub font_size: CppOptionalBoardF64,
        pub text_align: CppOptionalBoardTextAlign,
        pub start_arrowhead: CppOptionalBoardArrowhead,
        pub end_arrowhead: CppOptionalBoardArrowhead,
        pub arrow_type: CppOptionalBoardArrowType,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardStyleSummary {
        pub values: CppBoardStylePatch,
        pub mixed: Vec<CppBoardStyleField>,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardImagePlacement {
        pub file_id: String,
        pub storage_id: String,
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppBoardImageCrop {
        pub x: f64,
        pub y: f64,
        pub width: f64,
        pub height: f64,
        pub natural_width: f64,
        pub natural_height: f64,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppOptionalBoardImageCrop {
        pub has_value: bool,
        pub value: CppBoardImageCrop,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardMinimapItem {
        pub id: String,
        pub bounds: CppBoardRect,
        pub fill_color: CppOptionalString,
        pub stroke_color: String,
        pub is_frame: bool,
        pub is_selected: bool,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardMinimap {
        pub scene_bounds: CppOptionalBoardRect,
        pub viewport: CppOptionalBoardRect,
        pub items: Vec<CppBoardMinimapItem>,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardSearchHit {
        pub element_id: String,
        pub snippet: String,
        pub bounds: CppBoardRect,
        pub is_frame: bool,
    }

    pub struct CppBoardMinimapResult {
        pub value: CppBoardMinimap,
        pub error: CppError,
    }

    pub struct CppBoardSearchResult {
        pub value: Vec<CppBoardSearchHit>,
        pub error: CppError,
    }

    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub enum CppBoardCommandKind {
        SetTool,
        SetToolLocked,
        SelectAll,
        ClearSelection,
        DeleteSelection,
        DuplicateSelection,
        GroupSelection,
        UngroupSelection,
        BringForward,
        SendBackward,
        BringToFront,
        SendToBack,
        ToggleLockSelection,
        ToggleGrid,
        ToggleSnap,
        SetStyle,
        Undo,
        Redo,
        CommitTextEdit,
        CancelTextEdit,
        InsertImage,
        SetImageCrop,
        PinElbowSegment,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardCommand {
        pub kind: CppBoardCommandKind,
        pub tool: CppBoardTool,
        pub locked: bool,
        pub patch: CppBoardStylePatch,
        pub element_id: String,
        pub text: String,
        pub image: CppBoardImagePlacement,
        pub has_crop: bool,
        pub crop: CppBoardImageCrop,
        pub segment_index: u64,
        pub pinned: bool,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardOverlay {
        pub cursors: Vec<CppBoardCursor>,
        pub laser_trails: Vec<CppBoardLaserTrail>,
        pub has_timer: bool,
        pub timer: CppBoardTimer,
        pub frame_labels: Vec<CppBoardFrameInfo>,
        pub presenter: CppOptionalU64,
        pub has_selection_box: bool,
        pub selection_box: CppBoardSelectionBox,
        pub marquee: CppOptionalBoardRect,
        pub snap_guides: Vec<CppBoardSnapGuide>,
        pub binding_halo: CppOptionalBoardRect,
        pub eraser_trail: Vec<CppBoardPoint>,
        pub grid_spacing: CppOptionalBoardF64,
    }

    #[derive(Debug, Clone)]
    pub struct CppBoardAssetRequest {
        pub file_id: String,
        pub storage_id: String,
        pub size: CppBoardImageSize,
    }

    #[derive(Debug, Clone, Copy, Default)]
    pub struct CppBoardCameraRequest {
        pub has_value: bool,
        pub fit_rect: CppBoardRect,
    }

    #[derive(Debug, Clone, Default)]
    pub struct CppBoardFrame {
        pub rev: u64,
        pub full: bool,
        pub upserts: Vec<CppBoardDrawItem>,
        pub removes: Vec<String>,
        pub has_order: bool,
        pub order: Vec<String>,
        pub background_color: String,
        pub scene_bounds: CppOptionalBoardRect,
        pub frames: Vec<CppBoardFrameInfo>,
        pub has_overlay: bool,
        pub overlay: CppBoardOverlay,
        pub camera_request: CppBoardCameraRequest,
        pub effects: Vec<CppBoardEffect>,
        pub asset_requests: Vec<CppBoardAssetRequest>,
        pub has_ui: bool,
        pub ui: CppBoardUiState,
        pub has_text_edit: bool,
        pub text_edit: CppBoardTextEditRequest,
    }

    pub struct CppBoardOpenResult {
        pub board: Box<CppBoardSession>,
        pub error: CppError,
    }
    pub struct CppBoardFrameResult {
        pub value: CppBoardFrame,
        pub error: CppError,
    }
    pub struct CppBoardPdfResult {
        pub value: Vec<u8>,
        pub error: CppError,
    }

    unsafe extern "C++" {
        include!("alkemio_cpp_bridge_host.h");

        type CppSecureStoreHost;

        fn cpp_secure_store_get(host: &CppSecureStoreHost, key: &str) -> CppSecureStoreOpResult;
        fn cpp_secure_store_set(
            host: &CppSecureStoreHost,
            key: &str,
            value: &str,
        ) -> CppSecureStoreOpResult;
        fn cpp_secure_store_remove(host: &CppSecureStoreHost, key: &str) -> CppSecureStoreOpResult;
        fn cpp_secure_store_writer_scope_id(host: &CppSecureStoreHost) -> String;
        fn new_in_memory_secure_store() -> UniquePtr<CppSecureStoreHost>;
    }

    extern "Rust" {
        type CppAlkemioClient;

        type CppDocumentEvents;
        fn subscribe_document_events(self: &CppAlkemioClient) -> CppDocumentEventsResult;
        fn wait_document_change(
            self: &CppAlkemioClient,
            events: &CppDocumentEvents,
            timeout_ms: u32,
        ) -> CppDocumentChange;
        type CppBoardSession;
        fn open_whiteboard(
            self: &CppAlkemioClient,
            id: &str,
            intent: CppDocumentIntent,
        ) -> CppBoardOpenResult;
        fn open_whiteboard_with_identity(
            self: &CppAlkemioClient,
            id: &str,
            intent: CppDocumentIntent,
            identity: CppCollabIdentity,
        ) -> CppBoardOpenResult;
        fn session_id(self: &CppBoardSession) -> String;
        fn document_id(self: &CppBoardSession) -> String;
        fn status(self: &CppBoardSession) -> CppCollabStatusResult;
        fn take_frame(self: &CppBoardSession, since_rev: CppOptionalU64) -> CppBoardFrameResult;
        fn pointer_batch(
            self: &CppBoardSession,
            samples: &[CppBoardPointerSample],
            camera: CppBoardCamera,
        ) -> CppUnitResult;
        fn command(self: &CppBoardSession, command: CppBoardCommand) -> CppUnitResult;
        fn send_reaction(self: &CppBoardSession, emoji: &str, x: f64, y: f64) -> CppUnitResult;
        fn start_timer(self: &CppBoardSession, duration_secs: u32) -> CppUnitResult;
        fn cancel_timer(self: &CppBoardSession) -> CppUnitResult;
        fn upload_board_image(
            self: &CppBoardSession,
            input: CppBoardImageUpload,
        ) -> CppStringResult;
        fn export_excalidraw_json(self: &CppBoardSession) -> CppStringResult;
        fn set_viewport(self: &CppBoardSession, rect: CppBoardRect) -> CppUnitResult;
        fn set_pointer(
            self: &CppBoardSession,
            point: CppOptionalBoardPoint,
            button: CppBoardPointerButton,
            tool: CppBoardPointerTool,
        ) -> CppUnitResult;
        fn follow(self: &CppBoardSession, client_id: CppOptionalU64) -> CppUnitResult;
        fn minimap(self: &CppBoardSession) -> CppBoardMinimapResult;
        fn find_text(self: &CppBoardSession, query: &str) -> CppBoardSearchResult;
        fn fit_element(self: &CppBoardSession, id: &str) -> CppUnitResult;
        fn fit_scene(self: &CppBoardSession) -> CppUnitResult;
        fn fit_frame(self: &CppBoardSession, id: &str) -> CppUnitResult;
        fn export_svg(self: &CppBoardSession, id: CppOptionalString) -> CppStringResult;
        fn export_pdf(self: &CppBoardSession, id: CppOptionalString) -> CppBoardPdfResult;
        fn resolve_asset(
            self: &CppBoardSession,
            storage_id: &str,
            size: CppBoardImageSize,
        ) -> CppStringResult;
        fn park(self: &CppBoardSession) -> CppUnitResult;
        fn discard_local_edits(self: &CppBoardSession) -> CppUnitResult;
        fn reload_saved(self: &CppBoardSession) -> CppUnitResult;
        fn retry(self: &CppBoardSession) -> CppUnitResult;
        fn close(self: &CppBoardSession) -> CppUnitResult;

        type CppMemoSession;
        fn document_info(self: &CppAlkemioClient, id: &str) -> CppDocumentInfoResult;
        fn resolve_document_link(self: &CppAlkemioClient, url: &str) -> CppDocumentInfoResult;
        fn rename_document(self: &CppAlkemioClient, id: &str, title: &str) -> CppUnitResult;
        fn delete_document(self: &CppAlkemioClient, id: &str) -> CppUnitResult;
        fn open_memo(
            self: &CppAlkemioClient,
            id: &str,
            intent: CppDocumentIntent,
            identity: CppCollabIdentity,
        ) -> CppMemoOpenResult;
        fn persist_memo(self: &CppAlkemioClient, memo: &CppMemoSession) -> CppUnitResult;
        fn export_memo_pdf(self: &CppAlkemioClient, memo: &CppMemoSession) -> CppMemoPdfResult;

        fn session_id(self: &CppMemoSession) -> String;
        fn document_id(self: &CppMemoSession) -> String;
        fn status(self: &CppMemoSession) -> CppCollabStatusResult;
        fn snapshot(self: &CppMemoSession) -> CppMemoSnapshotResult;
        fn take_changes(self: &CppMemoSession) -> CppMemoChangesResult;
        fn replace(
            self: &CppMemoSession,
            revision: u64,
            selection: CppMemoSelection,
            text: String,
        ) -> CppUnitResult;
        fn format(
            self: &CppMemoSession,
            revision: u64,
            selection: CppMemoSelection,
            mark: CppMemoMark,
            enabled: bool,
        ) -> CppUnitResult;
        fn split(self: &CppMemoSession, revision: u64, point: CppMemoPoint) -> CppUnitResult;
        fn splice(
            self: &CppMemoSession,
            revision: u64,
            parent: Vec<u32>,
            index: u32,
            delete_count: u32,
            nodes: Vec<CppMemoNode>,
        ) -> CppUnitResult;
        fn undo(self: &CppMemoSession, revision: u64) -> CppUnitResult;
        fn redo(self: &CppMemoSession, revision: u64) -> CppUnitResult;
        fn set_selection(
            self: &CppMemoSession,
            revision: u64,
            selection: CppOptionalMemoSelection,
        ) -> CppUnitResult;
        fn retry(self: &CppMemoSession) -> CppUnitResult;
        fn reload_saved(self: &CppMemoSession) -> CppUnitResult;
        fn export_markdown(self: &CppMemoSession) -> CppStringResult;
        fn park(self: &CppMemoSession) -> CppUnitResult;
        fn close(self: &CppMemoSession) -> CppUnitResult;

        fn create_client(
            config: &CppEngineConfig,
            secure_store: UniquePtr<CppSecureStoreHost>,
        ) -> Result<Box<CppAlkemioClient>>;

        fn restore_session(self: &CppAlkemioClient) -> CppBoolResult;
        fn begin_login(self: &CppAlkemioClient) -> CppLoginRequestResult;
        fn begin_loopback_login(self: &CppAlkemioClient) -> CppLoginRequestResult;
        fn wait_and_complete_loopback_login(
            self: &CppAlkemioClient,
            timeout_ms: u64,
        ) -> CppUnitResult;
        fn cancel_login(self: &CppAlkemioClient);
        fn complete_login(self: &CppAlkemioClient, code: &str, state: &str) -> CppUnitResult;
        fn logout(self: &CppAlkemioClient) -> CppUnitResult;
        fn shutdown(self: &CppAlkemioClient) -> CppUnitResult;
        fn start_sync(self: &CppAlkemioClient) -> CppUnitResult;
        fn stop_sync(self: &CppAlkemioClient);
        fn wait_next_events(self: &CppAlkemioClient, timeout_ms: u32) -> Vec<CppCoreEvent>;

        fn cached_conversations(
            self: &CppAlkemioClient,
            filter: CppChatFilterKind,
            include_archived: bool,
        ) -> CppRoomsResult;
        fn cached_conversations_in_folder(
            self: &CppAlkemioClient,
            folder_id: &str,
            include_archived: bool,
        ) -> CppRoomsResult;
        fn badge_summary(self: &CppAlkemioClient) -> CppBadgeSummaryResult;
        fn list_chat_folders(self: &CppAlkemioClient) -> CppChatFoldersResult;
        fn quick_switcher_search(
            self: &CppAlkemioClient,
            query: &str,
            limit: u32,
        ) -> CppQuickSwitcherResult;
        fn create_chat_folder(
            self: &CppAlkemioClient,
            title: &str,
            icon_emoji: &str,
            room_ids: &[String],
        ) -> CppChatFolderResult;
        fn update_chat_folder(
            self: &CppAlkemioClient,
            patch: &CppUpdateChatFolderPatch,
        ) -> CppChatFolderResult;
        fn delete_chat_folder(self: &CppAlkemioClient, folder_id: &str) -> CppUnitResult;
        fn reorder_chat_folders(self: &CppAlkemioClient, ordered_ids: &[String]) -> CppUnitResult;
        fn set_chat_folder_membership(
            self: &CppAlkemioClient,
            folder_id: &str,
            room_id: &str,
            is_member: bool,
        ) -> CppUnitResult;
        fn mark_folder_read(self: &CppAlkemioClient, folder_id: &str) -> CppU32Result;
        fn cached_actor_presence(self: &CppAlkemioClient) -> CppActorPresenceListResult;
        fn refresh_actor_presence(
            self: &CppAlkemioClient,
            actor_id: &str,
        ) -> CppOptionalPresenceResult;
        fn set_presence(
            self: &CppAlkemioClient,
            state: CppPresenceState,
            status_msg: &str,
        ) -> CppUnitResult;
        fn cached_timeline(self: &CppAlkemioClient, room_id: &str, limit: u32)
        -> CppTimelineResult;
        fn cached_thread(
            self: &CppAlkemioClient,
            room_id: &str,
            thread_root_id: &str,
            limit: u32,
        ) -> CppTimelineResult;
        fn fetch_thread_replies(
            self: &CppAlkemioClient,
            room_id: &str,
            thread_root_id: &str,
            from_token: &str,
            limit: u32,
        ) -> CppHistoryPageResult;
        fn list_members(self: &CppAlkemioClient, room_id: &str) -> CppMembersResult;
        fn list_message_reactions(
            self: &CppAlkemioClient,
            room_id: &str,
            target_event_id: &str,
        ) -> CppReactionSendersResult;
        fn list_message_readers(
            self: &CppAlkemioClient,
            room_id: &str,
            message_id: &str,
        ) -> CppMessageReadersResult;

        fn send_text_message(
            self: &CppAlkemioClient,
            room_id: &str,
            body_plain: &str,
            reply_to_id: &str,
            thread_root_id: &str,
        ) -> CppStringResult;
        fn edit_message(
            self: &CppAlkemioClient,
            room_id: &str,
            target_event_id: &str,
            new_body_plain: &str,
        ) -> CppUnitResult;
        fn redact_message(
            self: &CppAlkemioClient,
            room_id: &str,
            target_event_id: &str,
            reason: &str,
        ) -> CppUnitResult;
        fn toggle_reaction(
            self: &CppAlkemioClient,
            room_id: &str,
            target_event_id: &str,
            emoji_key: &str,
        ) -> CppBoolResult;
        fn fetch_room_history(
            self: &CppAlkemioClient,
            room_id: &str,
            from_token: &str,
            limit: u32,
        ) -> CppHistoryPageResult;
        fn mark_room_as_read(self: &CppAlkemioClient, room_id: &str) -> CppBoolResult;
        fn mark_read(
            self: &CppAlkemioClient,
            room_id: &str,
            event_id: &str,
            is_private: bool,
            thread_root_id: CppOptionalString,
        ) -> CppUnitResult;
        fn set_room_muted(self: &CppAlkemioClient, room_id: &str, muted: bool) -> CppUnitResult;
        fn set_room_pinned(self: &CppAlkemioClient, room_id: &str, pinned: bool) -> CppUnitResult;
        fn set_room_archived(
            self: &CppAlkemioClient,
            room_id: &str,
            archived: bool,
        ) -> CppUnitResult;
        fn set_room_marked_unread(
            self: &CppAlkemioClient,
            room_id: &str,
            marked_unread: bool,
        ) -> CppUnitResult;
        fn open_or_create_direct(self: &CppAlkemioClient, peer_actor_id: &str) -> CppStringResult;
        fn create_group(
            self: &CppAlkemioClient,
            title: &str,
            topic: &str,
            invite_actor_ids: &[String],
        ) -> CppStringResult;
        fn search_users(self: &CppAlkemioClient, query: &str, limit: u32) -> CppUsersResult;
        fn fetch_media_path(self: &CppAlkemioClient, mxc_uri: &str) -> CppStringResult;
        fn save_draft(
            self: &CppAlkemioClient,
            room_id: &str,
            body_plain: &str,
            reply_to_id: &str,
        ) -> CppUnitResult;
        fn clear_draft(self: &CppAlkemioClient, room_id: &str) -> CppUnitResult;
        fn set_typing(self: &CppAlkemioClient, room_id: &str, typing: bool) -> CppUnitResult;

        fn app_preferences(self: &CppAlkemioClient) -> CppAppPreferencesResult;
        fn update_app_preferences(
            self: &CppAlkemioClient,
            preferences: &CppAppPreferences,
        ) -> CppAppPreferencesResult;
        fn effective_badge_count(self: &CppAlkemioClient) -> CppU32Result;
        fn top_reaction_emojis(self: &CppAlkemioClient, limit: u32) -> CppStringListResult;
        fn list_alkemio_notifications(
            self: &CppAlkemioClient,
            first: u32,
            after: &str,
        ) -> CppAlkemioNotificationsPageResult;
        fn mark_alkemio_notifications_read(self: &CppAlkemioClient, ids: &[String])
        -> CppU32Result;
        fn mark_alkemio_notifications_unread(
            self: &CppAlkemioClient,
            ids: &[String],
        ) -> CppU32Result;
        fn get_actor_profile(self: &CppAlkemioClient, actor_id: &str) -> CppActorProfileResult;
        fn get_my_profile(self: &CppAlkemioClient) -> CppActorProfileResult;
        fn update_my_profile(
            self: &CppAlkemioClient,
            input: &CppUpdateActorProfileInput,
        ) -> CppActorProfileResult;
        fn upload_my_avatar(
            self: &CppAlkemioClient,
            bytes: &[u8],
            mime_type: &str,
            filename: &str,
            aspect_ratio: f64,
        ) -> CppActorProfileResult;
        fn remove_my_avatar(self: &CppAlkemioClient) -> CppActorProfileResult;
        fn get_account_privacy_settings(self: &CppAlkemioClient)
        -> CppAccountPrivacySettingsResult;
        fn update_account_privacy_settings(
            self: &CppAlkemioClient,
            settings: &CppAccountPrivacySettings,
        ) -> CppAccountPrivacySettingsResult;
        fn room_shared_content_counts(
            self: &CppAlkemioClient,
            room_id: &str,
        ) -> CppSharedContentCountsResult;
        fn list_room_shared_content(
            self: &CppAlkemioClient,
            room_id: &str,
            kind: CppSharedContentKind,
            has_before_ts: bool,
            before_ts_ms: i64,
            limit: u32,
        ) -> CppSharedContentResult;

        // WP-M7: Spaces Lens, on-demand RoomInterest, comment deep-link & Collabora WOPI
        fn acquire_room_interest(
            self: &CppAlkemioClient,
            room_id: &str,
            kind: CppRoomKind,
        ) -> CppU64Result;
        fn release_room_interest(self: &CppAlkemioClient, lease_id: u64) -> CppUnitResult;
        fn set_room_interest_slot(
            self: &CppAlkemioClient,
            slot: &str,
            room_id: &str,
            kind: CppRoomKind,
        ) -> CppUnitResult;
        fn clear_all_room_interest_slots(self: &CppAlkemioClient) -> CppUnitResult;
        fn fetch_room_message_context(
            self: &CppAlkemioClient,
            room_id: &str,
            event_id: &str,
            limit: u32,
        ) -> CppRoomMessageContextPageResult;
        fn cached_spaces_json(self: &CppAlkemioClient) -> CppStringResult;
        fn list_my_spaces_json(self: &CppAlkemioClient) -> CppStringResult;
        fn get_space_detail_json(self: &CppAlkemioClient, space_id: &str) -> CppStringResult;
        fn list_space_posts_json(
            self: &CppAlkemioClient,
            space_id: &str,
            stage_id: &str,
            kinds: &[String],
            order: &str,
            first: u32,
            after: &str,
        ) -> CppStringResult;
        fn get_post_detail_json(self: &CppAlkemioClient, post_id: &str) -> CppStringResult;
        fn list_post_responses_json(
            self: &CppAlkemioClient,
            post_id: &str,
            mine_only: bool,
            order: &str,
            first: u32,
            after: &str,
        ) -> CppStringResult;
        fn vote_poll_json(
            self: &CppAlkemioClient,
            post_id: &str,
            option_ids: &[String],
        ) -> CppStringResult;
        fn list_space_activity_json(
            self: &CppAlkemioClient,
            space_id: &str,
            mine_only: bool,
            first: u32,
            after: &str,
        ) -> CppStringResult;
        fn list_space_members_json(
            self: &CppAlkemioClient,
            space_id: &str,
            terms: &str,
            first: u32,
            after: &str,
        ) -> CppStringResult;
        fn join_space(self: &CppAlkemioClient, space_id: &str) -> CppUnitResult;
        fn respond_to_membership_request(
            self: &CppAlkemioClient,
            request_id: &str,
            event: &str,
        ) -> CppUnitResult;
        fn pin_space(self: &CppAlkemioClient, space_id: &str, pinned: bool) -> CppUnitResult;
        fn record_recent_work_item_json(self: &CppAlkemioClient, item_json: &str) -> CppUnitResult;
        fn list_continue_working_json(self: &CppAlkemioClient, limit: u32) -> CppStringResult;
        fn get_space_lens_state_json(self: &CppAlkemioClient, space_id: &str) -> CppStringResult;
        fn set_space_lens_state_json(self: &CppAlkemioClient, state_json: &str) -> CppUnitResult;
        fn open_wopi_document(
            self: &CppAlkemioClient,
            document_id: &str,
        ) -> CppWopiDocumentSessionResult;
        fn resolve_alkemio_link_json(self: &CppAlkemioClient, url: &str) -> CppStringResult;
        fn resolve_document_target_json(
            self: &CppAlkemioClient,
            document_id: &str,
        ) -> CppStringResult;
        fn fetch_document_pdf_json(self: &CppAlkemioClient, document_id: &str) -> CppStringResult;
        fn reload_document_pdf_json(self: &CppAlkemioClient, document_id: &str) -> CppStringResult;
        fn evict_space_local_state(
            self: &CppAlkemioClient,
            space_id: &str,
            space_room_ids: &[String],
        ) -> CppUnitResult;
        // WP-M7-2: Spaces Phase 2 — Contribute, React, Watch, Search, Apply, Forum, Live Context
        fn save_post_draft_json(self: &CppAlkemioClient, draft_json: &str) -> CppStringResult;
        fn list_post_drafts_json(self: &CppAlkemioClient, space_id: &str) -> CppStringResult;
        fn delete_post_draft(self: &CppAlkemioClient, draft_id: &str) -> CppBoolResult;
        fn publish_post_draft_json(self: &CppAlkemioClient, draft_id: &str) -> CppStringResult;
        fn create_standalone_document_json(
            self: &CppAlkemioClient,
            req_json: &str,
        ) -> CppStringResult;
        fn update_post_json(self: &CppAlkemioClient, req_json: &str) -> CppStringResult;
        fn delete_post(self: &CppAlkemioClient, post_id: &str) -> CppStringResult;
        fn set_post_status_json(
            self: &CppAlkemioClient,
            post_id: &str,
            event: &str,
            notify_mode: i32,
        ) -> CppStringResult;
        fn react_to_post_json(
            self: &CppAlkemioClient,
            post_id: &str,
            emoji: &str,
        ) -> CppStringResult;
        fn search_alkemio_json(self: &CppAlkemioClient, query_json: &str) -> CppStringResult;
        fn apply_to_space_json(
            self: &CppAlkemioClient,
            space_id: &str,
            answers_json: &str,
        ) -> CppStringResult;
        fn mark_activity_item_opened(
            self: &CppAlkemioClient,
            notification_id: &str,
            opened: bool,
        ) -> CppUnitResult;
        fn list_opened_activity_item_ids_json(self: &CppAlkemioClient) -> CppStringResult;
        type CppSpaceLiveEvents;
        fn subscribe_space_live_events(self: &CppAlkemioClient) -> CppSpaceLiveEventsResult;
        fn wait_space_live_event(
            self: &CppAlkemioClient,
            events: &CppSpaceLiveEvents,
            timeout_ms: u32,
        ) -> CppSpaceLiveEvent;
        fn get_platform_forum_json(self: &CppAlkemioClient) -> CppStringResult;
        fn set_room_watched(
            self: &CppAlkemioClient,
            room_id: &str,
            space_id: &str,
            kind: CppRoomKind,
            title: &str,
            watched: bool,
        ) -> CppUnitResult;
        fn is_room_watched(self: &CppAlkemioClient, room_id: &str) -> CppBoolResult;
        fn list_watched_space_rooms_json(
            self: &CppAlkemioClient,
            space_id: &str,
        ) -> CppStringResult;
        fn set_live_context(
            self: &CppAlkemioClient,
            space_id: &str,
            post_id: &str,
            forum_id: &str,
        ) -> CppUnitResult;

        // WP-M6: MatrixRTC call signaling
        fn join_call(self: &CppAlkemioClient, room_id: &str, call_id: &str)
        -> CppLiveKitJoinResult;
        fn leave_call(self: &CppAlkemioClient, room_id: &str) -> CppUnitResult;
        fn leave_call_attempt(
            self: &CppAlkemioClient,
            room_id: &str,
            join_token: &str,
        ) -> CppUnitResult;
        fn send_call_notify(
            self: &CppAlkemioClient,
            room_id: &str,
            call_id: &str,
            join_token: &str,
            is_video: bool,
        ) -> CppStringResult;
        fn decline_call(
            self: &CppAlkemioClient,
            room_id: &str,
            notification_event_id: &str,
            call_id: &str,
        ) -> CppStringResult;

        // WP-M6: LiveKit WebRTC media transport (alkemio-calls)
        fn call_media_connect(
            self: &CppAlkemioClient,
            livekit_url: &str,
            jwt: &str,
            own_display_name: &str,
            enable_mic: bool,
            enable_camera: bool,
        ) -> CppUnitResult;
        fn call_media_disconnect(self: &CppAlkemioClient) -> CppUnitResult;
        fn call_media_set_mic_enabled(self: &CppAlkemioClient, enabled: bool) -> CppUnitResult;
        fn call_media_set_camera_enabled(self: &CppAlkemioClient, enabled: bool) -> CppUnitResult;
        fn call_media_push_camera_frame_rgba(
            self: &CppAlkemioClient,
            width: u32,
            height: u32,
            stride: u32,
            rgba: &[u8],
        ) -> CppUnitResult;
        fn call_media_start_screen_share(
            self: &CppAlkemioClient,
            width: u32,
            height: u32,
            target_fps: u32,
        ) -> CppUnitResult;
        fn call_media_push_screen_frame_rgba(
            self: &CppAlkemioClient,
            width: u32,
            height: u32,
            stride: u32,
            rgba: &[u8],
        ) -> CppUnitResult;
        fn call_media_stop_screen_share(self: &CppAlkemioClient) -> CppUnitResult;
        fn call_media_audio_devices(self: &CppAlkemioClient) -> CppCallAudioDevicesResult;
        fn call_media_set_audio_input(self: &CppAlkemioClient, device_id: &str) -> CppUnitResult;
        fn call_media_set_audio_output(self: &CppAlkemioClient, device_id: &str) -> CppUnitResult;
        fn call_media_snapshot(self: &CppAlkemioClient) -> CppCallMediaSnapshot;
        fn call_media_poll_video_frames(self: &CppAlkemioClient) -> Vec<CppCallVideoFrame>;

        fn evaluate_desktop_notification(
            prefs: &CppAppPreferences,
            room_kind: CppRoomKind,
            room_title: &str,
            room_is_muted: bool,
            room_is_archived: bool,
            sender_name: &str,
            message_preview: &str,
            mentions_me: bool,
            is_self: bool,
            is_open_focused_room: bool,
            is_in_active_call: bool,
        ) -> CppNotificationDecision;
        fn compute_badge_count_for_mode(summary: &CppBadgeSummary, mode: CppAppBadgeMode) -> u32;
        fn route_alkemio_push_url(raw_url: &str, homeserver_url: &str) -> CppPushRouteTarget;

        fn emoji_categories() -> Vec<String>;
        fn emojis_in_category(category: &str) -> Vec<CppEmojiEntry>;
        fn search_emojis(query: &str, limit: u32) -> Vec<CppEmojiEntry>;
        fn trailing_emoji_shortcode_query(text: &str) -> CppEmojiShortcodeQuery;

        fn trailing_mention_query(text: &str) -> CppMentionQuery;
        fn rank_mention_candidates(
            query: &str,
            members: &[CppRoomMember],
            my_actor_id: &str,
            allow_room_mention: bool,
            limit: u32,
        ) -> Vec<CppMentionCandidate>;
        fn mention_replacement_text(insert_label: &str, text: &str, start_byte: u32) -> String;

        fn resolve_call_surface(has_active_call: bool, stage_expanded: bool) -> CppCallSurfaceMode;
        fn reconcile_call_layout_for_screen_share(
            current_layout: CppCallLayoutMode,
            has_pre_share_layout: bool,
            pre_share_layout: CppCallLayoutMode,
            had_active_share: bool,
            has_active_share: bool,
            presenter_changed: bool,
        ) -> CppCallLayoutTransition;
        fn normalize_call_participant_name(raw_name: &str, is_local: bool) -> String;
        fn compute_call_grid_columns(participant_count: u32, layout_mode: CppCallLayoutMode)
        -> u32;
        fn can_start_call_in_room(room_kind: CppRoomKind, peer_is_ai: bool) -> bool;
        fn format_call_elapsed_duration(elapsed_secs: u64) -> String;
        fn screen_share_target_fps(optimization: CppScreenShareOptimization) -> u32;

        fn infer_mime_type_from_filename(filename: &str) -> String;
        fn media_kind_for_mime(mime: &str) -> String;
        fn format_file_size_label(bytes: u64) -> String;

        fn classify_activity_briefing_section(
            item: &CppAlkemioNotificationItem,
            answered_request_ids: &[String],
            voted_poll_post_ids: &[String],
            completed_queue_item_ids: &[String],
        ) -> CppActivityBriefingSection;
        fn group_activity_briefing_items(
            items: &[CppAlkemioNotificationItem],
            answered_request_ids: &[String],
            voted_poll_post_ids: &[String],
            completed_queue_item_ids: &[String],
        ) -> Vec<CppActivityBriefingGroup>;
        fn summarize_activity_briefing(
            items: &[CppAlkemioNotificationItem],
            answered_request_ids: &[String],
            voted_poll_post_ids: &[String],
            completed_queue_item_ids: &[String],
        ) -> CppActivityBriefingSummary;
        fn should_show_poll_results(
            has_voted: bool,
            results_visibility: CppPollResultsVisibility,
            has_option_counts: bool,
        ) -> bool;
        fn should_show_poll_total(
            has_voted: bool,
            results_visibility: CppPollResultsVisibility,
            has_total: bool,
        ) -> bool;
        fn resolve_docked_memo_layout(window_width_logical: u32) -> CppDockedMemoLayoutMode;
        fn evaluate_poll_selection(
            min_choices: u32,
            max_choices: u32,
            allows_multiple: bool,
            selected_count: u32,
        ) -> CppPollSelectionEvaluation;
        fn evaluate_wopi_navigation(
            editor_url: &str,
            target_url: &str,
            is_main_frame: bool,
            is_user_initiated: bool,
        ) -> CppWopiNavigationDecision;
        fn compute_wopi_refresh_delay_ms(expires_at_ms: i64, now_ms: i64) -> i64;
        fn compute_wopi_retry_delay_ms(expires_at_ms: i64, now_ms: i64) -> i64;
        fn safe_wopi_browser_url(canonical_web_url: &str, editor_url: &str) -> String;
        fn is_personal_mention_notification(kind: &str) -> bool;
        fn post_needs_user_attention_json(post_json: &str) -> bool;
        fn resolve_activity_feed_tap(input: CppActivityFeedTapInput) -> CppActivityFeedTapAction;
        fn resolve_activity_open_target(
            input: CppActivityOpenTargetInput,
        ) -> CppActivityOpenTargetAction;
    }
}

/// Thread-safe Rust adapter owning a C++ `CppSecureStoreHost` via `UniquePtr`.
///
/// SAFETY: All calls into the underlying C++ host are serialized under `self.host`
/// (`std::sync::Mutex`), and ownership is uniquely held by `UniquePtr` so it is
/// destroyed exactly once when the last `Arc<CppSecureStoreBridge>` drops.
struct CppSecureStoreBridge {
    host: Mutex<UniquePtr<ffi::CppSecureStoreHost>>,
}

unsafe impl Send for CppSecureStoreBridge {}
unsafe impl Sync for CppSecureStoreBridge {}

impl CppSecureStoreBridge {
    fn new(host: UniquePtr<ffi::CppSecureStoreHost>) -> DomainResult<Self> {
        if host.is_null() {
            return Err(DomainError::InvalidConfig(
                "CppSecureStoreHost pointer must not be null".into(),
            ));
        }
        Ok(Self {
            host: Mutex::new(host),
        })
    }
}

impl SecureStore for CppSecureStoreBridge {
    fn get(&self, key: &str) -> DomainResult<Option<String>> {
        let guard = self
            .host
            .lock()
            .map_err(|_| DomainError::Storage("secure store lock poisoned".into()))?;
        let host = guard
            .as_ref()
            .ok_or_else(|| DomainError::Storage("secure store host is null".into()))?;
        let res = ffi::cpp_secure_store_get(host, key);
        if !res.ok {
            return Err(DomainError::Storage(res.error_message));
        }
        Ok(if res.found { Some(res.value) } else { None })
    }

    fn set(&self, key: &str, value: &str) -> DomainResult<()> {
        let guard = self
            .host
            .lock()
            .map_err(|_| DomainError::Storage("secure store lock poisoned".into()))?;
        let host = guard
            .as_ref()
            .ok_or_else(|| DomainError::Storage("secure store host is null".into()))?;
        let res = ffi::cpp_secure_store_set(host, key, value);
        if !res.ok {
            return Err(DomainError::Storage(res.error_message));
        }
        Ok(())
    }

    fn delete(&self, key: &str) -> DomainResult<()> {
        let guard = self
            .host
            .lock()
            .map_err(|_| DomainError::Storage("secure store lock poisoned".into()))?;
        let host = guard
            .as_ref()
            .ok_or_else(|| DomainError::Storage("secure store host is null".into()))?;
        let res = ffi::cpp_secure_store_remove(host, key);
        if !res.ok {
            return Err(DomainError::Storage(res.error_message));
        }
        Ok(())
    }

    fn writer_scope_id(&self) -> Option<String> {
        let guard = self.host.lock().ok()?;
        let host = guard.as_ref()?;
        let id = ffi::cpp_secure_store_writer_scope_id(host);
        if id.trim().is_empty() { None } else { Some(id) }
    }
}

struct PendingLoopbackLogin {
    attempt_id: u64,
    server: LoopbackCallbackServer,
    expected_state: String,
    cancel_rx: watch::Receiver<bool>,
}

pub struct CppSpaceLiveEvents(Option<tokio::sync::Mutex<CoreEventReceiver>>);

pub struct CppAlkemioClient {
    // Declare `engine`, `call_media`, and async channels BEFORE `rt` so Rust's declaration drop
    // order tears down live call/engine state before shutting down the Tokio runtime even if C++
    // drops the handle without calling `shutdown()`.
    events_rx: tokio::sync::Mutex<CoreEventReceiver>,
    call_media_rx: tokio::sync::Mutex<watch::Receiver<u64>>,
    _call_media_tx: watch::Sender<u64>,
    pending_loopback: Mutex<Option<PendingLoopbackLogin>>,
    active_loopback_cancel: Mutex<Option<(u64, watch::Sender<bool>)>>,
    shutdown_tx: watch::Sender<bool>,
    _shutdown_rx: watch::Receiver<bool>,
    next_loopback_id: AtomicU64,
    call_media: Arc<CallMediaBackend>,
    engine: Arc<MessengerEngine>,
    rt: tokio::runtime::Runtime,
}

impl Drop for CppAlkemioClient {
    fn drop(&mut self) {
        self.cancel_active_loopback_locked();
        let _ = self.shutdown_tx.send_replace(true);
        self.call_media.set_change_listener(None);
        let call_media = Arc::clone(&self.call_media);
        call_media.disconnect(&self.rt);
    }
}

fn no_error() -> ffi::CppError {
    ffi::CppError {
        has_error: false,
        kind: ffi::CppErrorKind::None,
        message: String::new(),
        retry_after_ms: 0,
    }
}

fn map_error(err: DomainError) -> ffi::CppError {
    match err {
        DomainError::InvalidId(message) | DomainError::InvalidConfig(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::InvalidArgument,
            message,
            retry_after_ms: 0,
        },
        DomainError::MemoPdfTooLarge => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::InvalidArgument,
            message: err.to_string(),
            retry_after_ms: 0,
        },
        DomainError::Unauthenticated(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Unauthenticated,
            message,
            retry_after_ms: 0,
        },
        DomainError::SecondFactorRequired => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::SecondFactorRequired,
            message: "second factor required".into(),
            retry_after_ms: 0,
        },
        DomainError::Forbidden(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Forbidden,
            message,
            retry_after_ms: 0,
        },
        DomainError::NotFound(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::NotFound,
            message,
            retry_after_ms: 0,
        },
        DomainError::Network(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Network,
            message,
            retry_after_ms: 0,
        },
        DomainError::Unavailable(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Unavailable,
            message,
            retry_after_ms: 0,
        },
        DomainError::Storage(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Storage,
            message,
            retry_after_ms: 0,
        },
        DomainError::RateLimited { retry_after_ms } => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::RateLimited,
            message: format!("rate limited: retry after {retry_after_ms}ms"),
            retry_after_ms,
        },
        other => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Internal,
            message: other.to_string(),
            retry_after_ms: 0,
        },
    }
}

fn empty_login_request() -> ffi::CppLoginRequest {
    ffi::CppLoginRequest {
        authorize_url: String::new(),
        state: String::new(),
        device_id: String::new(),
        redirect_uri: String::new(),
    }
}

fn plain_message_body(plain: &str) -> MessageBody {
    MessageBody::plain(plain)
}

fn empty_chat_folder() -> ffi::CppChatFolder {
    ffi::CppChatFolder {
        id: String::new(),
        kind: ffi::CppChatFolderKind::Custom,
        title: String::new(),
        icon_emoji: String::new(),
        position: 0,
        is_hidden: false,
        shows_unread_count: true,
    }
}

fn map_folder_kind(kind: ChatFolderKind) -> ffi::CppChatFolderKind {
    match kind {
        ChatFolderKind::All => ffi::CppChatFolderKind::All,
        ChatFolderKind::Unread => ffi::CppChatFolderKind::Unread,
        ChatFolderKind::People => ffi::CppChatFolderKind::People,
        ChatFolderKind::Groups => ffi::CppChatFolderKind::Groups,
        ChatFolderKind::Custom => ffi::CppChatFolderKind::Custom,
    }
}

fn map_chat_folder(f: ChatFolder) -> ffi::CppChatFolder {
    ffi::CppChatFolder {
        id: f.id.0,
        kind: map_folder_kind(f.kind),
        title: f.title.unwrap_or_default(),
        icon_emoji: f.icon_emoji.unwrap_or_default(),
        position: f.position,
        is_hidden: f.is_hidden,
        shows_unread_count: f.shows_unread_count,
    }
}

fn map_chat_folder_summary(s: ChatFolderSummary) -> ffi::CppChatFolderSummary {
    ffi::CppChatFolderSummary {
        folder: map_chat_folder(s.folder),
        chat_count: s.chat_count,
        unread_chat_count: s.unread_chat_count,
        muted_unread_chat_count: s.muted_unread_chat_count,
        mention_count: s.mention_count,
    }
}

fn map_badge_summary(b: BadgeSummary) -> ffi::CppBadgeSummary {
    ffi::CppBadgeSummary {
        unread_chats: b.unread_chats,
        unread_messages: b.unread_messages,
        mentions: b.mentions,
    }
}

fn map_quick_switcher_item(i: QuickSwitcherItem) -> ffi::CppQuickSwitcherItem {
    ffi::CppQuickSwitcherItem {
        kind: match i.kind {
            QuickSwitcherKind::Chat => ffi::CppQuickSwitcherKind::Chat,
            QuickSwitcherKind::Folder => ffi::CppQuickSwitcherKind::Folder,
        },
        id: i.id,
        title: i.title,
        subtitle: i.subtitle.unwrap_or_default(),
        avatar_mxc: i.avatar_mxc.unwrap_or_default(),
        avatar_monogram: i.avatar_monogram,
        avatar_color_index: i.avatar_color_index,
        icon_emoji: i.icon_emoji.unwrap_or_default(),
        unread_count: i.unread_count,
        is_muted: i.is_muted,
        match_score: i.match_score,
    }
}

fn unmap_presence(state: ffi::CppPresenceState) -> PresenceState {
    match state {
        ffi::CppPresenceState::Online => PresenceState::Online,
        ffi::CppPresenceState::Unavailable => PresenceState::Unavailable,
        _ => PresenceState::Offline,
    }
}

fn parse_uuid(raw: &str, label: &str) -> DomainResult<Uuid> {
    Uuid::parse_str(raw.trim()).map_err(|e| DomainError::InvalidId(format!("invalid {label}: {e}")))
}

fn parse_optional_message_id(raw: &str, label: &str) -> DomainResult<Option<MessageId>> {
    if raw.trim().is_empty() {
        Ok(None)
    } else {
        Ok(Some(MessageId(parse_uuid(raw, label)?)))
    }
}

fn map_sync_status(status: SyncStatus) -> ffi::CppSyncStatus {
    match status {
        SyncStatus::Idle => ffi::CppSyncStatus {
            kind: ffi::CppSyncStatusKind::Idle,
            retry_in_ms: 0,
        },
        SyncStatus::Connecting => ffi::CppSyncStatus {
            kind: ffi::CppSyncStatusKind::Connecting,
            retry_in_ms: 0,
        },
        SyncStatus::Syncing => ffi::CppSyncStatus {
            kind: ffi::CppSyncStatusKind::Syncing,
            retry_in_ms: 0,
        },
        SyncStatus::Backoff { retry_in_ms } => ffi::CppSyncStatus {
            kind: ffi::CppSyncStatusKind::Backoff,
            retry_in_ms,
        },
        SyncStatus::Disconnected => ffi::CppSyncStatus {
            kind: ffi::CppSyncStatusKind::Disconnected,
            retry_in_ms: 0,
        },
    }
}

fn map_room_kind(kind: RoomKind) -> ffi::CppRoomKind {
    match kind {
        RoomKind::Direct => ffi::CppRoomKind::Direct,
        RoomKind::Group => ffi::CppRoomKind::Group,
        RoomKind::Updates => ffi::CppRoomKind::Updates,
        RoomKind::Comments => ffi::CppRoomKind::Comments,
        RoomKind::Discussion => ffi::CppRoomKind::Discussion,
    }
}

fn try_unmap_room_kind(kind: ffi::CppRoomKind) -> DomainResult<RoomKind> {
    match kind {
        ffi::CppRoomKind::Direct => Ok(RoomKind::Direct),
        ffi::CppRoomKind::Group => Ok(RoomKind::Group),
        ffi::CppRoomKind::Updates => Ok(RoomKind::Updates),
        ffi::CppRoomKind::Comments => Ok(RoomKind::Comments),
        ffi::CppRoomKind::Discussion => Ok(RoomKind::Discussion),
        _ => Err(DomainError::InvalidConfig(
            "unknown room kind enum value".into(),
        )),
    }
}

fn try_parse_post_order(raw: &str) -> DomainResult<PostOrder> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "" | "newest" => Ok(PostOrder::Newest),
        "manual" => Ok(PostOrder::Manual),
        "oldest" => Ok(PostOrder::Oldest),
        "most_active" | "mostactive" => Ok(PostOrder::MostActive),
        other => Err(DomainError::InvalidConfig(format!(
            "invalid post order: {other}"
        ))),
    }
}

fn empty_wopi_session() -> ffi::CppWopiDocumentSession {
    ffi::CppWopiDocumentSession {
        document_id: String::new(),
        doc_type: String::new(),
        title: String::new(),
        editor_url: String::new(),
        token: String::new(),
        expires_at: String::new(),
        expires_at_ms: 0,
        edit_denied_reason: String::new(),
        can_edit: false,
    }
}

fn map_wopi_session(s: WopiDocumentSession) -> ffi::CppWopiDocumentSession {
    ffi::CppWopiDocumentSession {
        document_id: s.document_id.0.to_string(),
        doc_type: s.doc_type.as_wire_str().to_string(),
        title: s.title,
        editor_url: s.editor_url,
        token: s.token,
        expires_at: s.expires_at,
        expires_at_ms: s.expires_at_ms,
        edit_denied_reason: s.edit_denied_reason.unwrap_or_default(),
        can_edit: s.can_edit,
    }
}

impl std::fmt::Debug for ffi::CppWopiDocumentSession {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CppWopiDocumentSession")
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

impl std::fmt::Debug for ffi::CppWopiDocumentSessionResult {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("CppWopiDocumentSessionResult")
            .field("session", &self.session)
            .field("error", &self.error)
            .finish()
    }
}

fn json_string_result<T: serde::Serialize>(res: DomainResult<T>) -> ffi::CppStringResult {
    match res {
        Ok(value) => match serde_json::to_string(&value) {
            Ok(json) => ffi::CppStringResult {
                value: json,
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: ffi::CppError {
                    has_error: true,
                    kind: ffi::CppErrorKind::Internal,
                    message: format!("serialize domain payload: {err}"),
                    retry_after_ms: 0,
                },
            },
        },
        Err(err) => ffi::CppStringResult {
            value: String::new(),
            error: map_error(err),
        },
    }
}

fn map_presence(state: PresenceState) -> ffi::CppPresenceState {
    match state {
        PresenceState::Online => ffi::CppPresenceState::Online,
        PresenceState::Unavailable => ffi::CppPresenceState::Unavailable,
        PresenceState::Offline => ffi::CppPresenceState::Offline,
    }
}

fn map_send_state(state: SendState) -> ffi::CppSendState {
    match state {
        SendState::LocalEcho => ffi::CppSendState::LocalEcho,
        SendState::Sent => ffi::CppSendState::Sent,
        SendState::Failed => ffi::CppSendState::Failed,
    }
}

fn map_member_role(role: RoomMemberRole) -> ffi::CppMemberRole {
    match role {
        RoomMemberRole::Admin => ffi::CppMemberRole::Admin,
        RoomMemberRole::Moderator => ffi::CppMemberRole::Moderator,
        RoomMemberRole::Member => ffi::CppMemberRole::Member,
        RoomMemberRole::ReadOnly => ffi::CppMemberRole::ReadOnly,
    }
}

fn map_chat_filter(filter: ffi::CppChatFilterKind) -> (ChatFilter, bool) {
    match filter {
        ffi::CppChatFilterKind::All => (ChatFilter::All, false),
        ffi::CppChatFilterKind::Unread => (ChatFilter::Unread, false),
        ffi::CppChatFilterKind::People => (ChatFilter::Direct, false),
        ffi::CppChatFilterKind::Groups => (ChatFilter::Groups, false),
        ffi::CppChatFilterKind::Archived => (ChatFilter::All, true),
        _ => (ChatFilter::All, false),
    }
}

fn map_reaction_group(g: ReactionGroup) -> ffi::CppReactionGroup {
    ffi::CppReactionGroup {
        key: g.key,
        count: g.count,
        reacted_by_me: g.reacted_by_me,
        my_reaction_event_id: g
            .my_reaction_event_id
            .map(|id| id.0.to_string())
            .unwrap_or_default(),
        preview_senders: g.preview_senders,
    }
}

fn map_reaction_sender(s: ReactionSender) -> ffi::CppReactionSender {
    ffi::CppReactionSender {
        emoji_key: s.emoji_key,
        actor_id: s.actor_id.0.to_string(),
        display_name: s.display_name.unwrap_or_default(),
        avatar_mxc: s.avatar_mxc.unwrap_or_default(),
        avatar_monogram: s.avatar_monogram,
        avatar_color_index: s.avatar_color_index,
        event_id: s.event_id.0.to_string(),
        timestamp_ms: s.timestamp_ms,
    }
}

fn map_message_reader(r: MessageReader) -> ffi::CppMessageReader {
    ffi::CppMessageReader {
        actor_id: r.actor_id.0.to_string(),
        display_name: r.display_name.unwrap_or_default(),
        avatar_mxc: r.avatar_mxc.unwrap_or_default(),
        avatar_monogram: r.avatar_monogram,
        avatar_color_index: r.avatar_color_index,
        has_read_at_ms: r.read_at_ms.is_some(),
        read_at_ms: r.read_at_ms.unwrap_or(0),
    }
}

fn map_room_summary(r: RoomSummary) -> ffi::CppRoomSummary {
    ffi::CppRoomSummary {
        id: r.id.0.to_string(),
        matrix_room_id: r.matrix_room_id,
        kind: map_room_kind(r.kind),
        title: r.title,
        topic: r.topic.unwrap_or_default(),
        avatar_mxc: r.avatar_mxc.unwrap_or_default(),
        avatar_monogram: r.avatar_monogram,
        avatar_color_index: r.avatar_color_index,
        unread_count: r.unread_count,
        highlight_count: r.highlight_count,
        last_message_id: r
            .last_message_id
            .map(|id| id.0.to_string())
            .unwrap_or_default(),
        last_message_preview: r.last_message_preview.unwrap_or_default(),
        has_last_message_ts: r.last_message_ts_ms.is_some(),
        last_message_ts_ms: r.last_message_ts_ms.unwrap_or(0),
        typing_actor_ids: r
            .typing_actors
            .into_iter()
            .map(|a| a.0.to_string())
            .collect(),
        typing_names: r.typing_names,
        is_pinned: r.is_pinned,
        is_muted: r.is_muted,
        is_archived: r.is_archived,
        is_marked_unread: r.is_marked_unread,
        draft_text: r.draft_text.unwrap_or_default(),
        direct_peer_id: r
            .direct_peer_id
            .map(|id| id.0.to_string())
            .unwrap_or_default(),
        peer_presence: r
            .peer_presence
            .map(map_presence)
            .unwrap_or(ffi::CppPresenceState::Offline),
        is_virtual_contributor: r.is_virtual_contributor,
        active_call_id: r.active_call_id.unwrap_or_default(),
        active_call_participants: r
            .active_call_participants
            .into_iter()
            .map(|a| a.0.to_string())
            .collect(),
        folder_ids: r.folder_ids.into_iter().map(|id| id.0).collect(),
        can_edit_info: r.capabilities.can_edit_info,
        can_invite: r.capabilities.can_invite,
        can_kick_ban: r.capabilities.can_kick_ban,
        can_manage_roles: r.capabilities.can_manage_roles,
        can_reset_conversation: r.capabilities.can_reset_conversation,
    }
}

fn map_timeline_item(t: TimelineItem) -> ffi::CppTimelineItem {
    let (
        body_plain,
        mentioned_user_ids,
        mentions_room,
        media_mxc_uri,
        media_mime_type,
        media_filename,
        media_kind,
        media_width,
        media_height,
        media_size_bytes,
        media_duration_ms,
        is_voice_note,
        is_redacted,
    ) = match t.content {
        MessageContent::Text(b) => (
            b.plain,
            b.mentions
                .user_ids
                .into_iter()
                .map(|id| id.0.to_string())
                .collect(),
            b.mentions.room,
            String::new(),
            String::new(),
            String::new(),
            String::new(),
            0,
            0,
            0,
            0,
            false,
            false,
        ),
        MessageContent::Image { caption, media } => {
            let (plain, users, room) = extract_caption(caption);
            (
                plain,
                users,
                room,
                media.mxc_uri,
                media.mime_type.unwrap_or_default(),
                media.filename.unwrap_or_default(),
                "image".to_string(),
                media.width.unwrap_or(0),
                media.height.unwrap_or(0),
                media.size_bytes.unwrap_or(0),
                0,
                false,
                false,
            )
        }
        MessageContent::Video { caption, media } => {
            let (plain, users, room) = extract_caption(caption);
            (
                plain,
                users,
                room,
                media.mxc_uri,
                media.mime_type.unwrap_or_default(),
                media.filename.unwrap_or_default(),
                "video".to_string(),
                media.width.unwrap_or(0),
                media.height.unwrap_or(0),
                media.size_bytes.unwrap_or(0),
                media.duration_ms.unwrap_or(0),
                false,
                false,
            )
        }
        MessageContent::Audio {
            caption,
            media,
            is_voice_note,
        } => {
            let (plain, users, room) = extract_caption(caption);
            (
                plain,
                users,
                room,
                media.mxc_uri,
                media.mime_type.unwrap_or_default(),
                media.filename.unwrap_or_default(),
                "audio".to_string(),
                0,
                0,
                media.size_bytes.unwrap_or(0),
                media.duration_ms.unwrap_or(0),
                is_voice_note,
                false,
            )
        }
        MessageContent::File { caption, media } => {
            let (plain, users, room) = extract_caption(caption);
            (
                plain,
                users,
                room,
                media.mxc_uri,
                media.mime_type.unwrap_or_default(),
                media.filename.unwrap_or_default(),
                "file".to_string(),
                0,
                0,
                media.size_bytes.unwrap_or(0),
                0,
                false,
                false,
            )
        }
        MessageContent::Call(c) => (
            c.display_text().to_string(),
            Vec::new(),
            false,
            String::new(),
            String::new(),
            String::new(),
            String::new(),
            0,
            0,
            0,
            0,
            false,
            false,
        ),
        MessageContent::Redacted => (
            String::new(),
            Vec::new(),
            false,
            String::new(),
            String::new(),
            String::new(),
            String::new(),
            0,
            0,
            0,
            0,
            false,
            true,
        ),
    };

    let reply_quote_excerpt = t
        .reply_to
        .as_ref()
        .and_then(|r| r.quoted_excerpt.clone())
        .unwrap_or_default();
    let display_body_plain = if !reply_quote_excerpt.is_empty() {
        strip_leading_reply_quote_plain(&body_plain)
    } else {
        body_plain.clone()
    };

    ffi::CppTimelineItem {
        id: t.id.0.to_string(),
        matrix_event_id: t.matrix_event_id,
        room_id: t.room_id.0.to_string(),
        sender_id: t.sender_id.0.to_string(),
        sender_name: t.sender_name.unwrap_or_default(),
        sender_avatar_mxc: t.sender_avatar_mxc.unwrap_or_default(),
        sender_avatar_monogram: t.sender_avatar_monogram,
        sender_avatar_color_index: t.sender_avatar_color_index,
        sender_is_virtual_contributor: t.sender_is_virtual_contributor,
        timestamp_ms: t.timestamp_ms,
        body_plain,
        display_body_plain,
        media_mxc_uri,
        media_mime_type,
        media_filename,
        media_kind,
        media_width,
        media_height,
        media_size_bytes,
        media_duration_ms,
        is_voice_note,
        is_redacted,
        is_edited: t.is_edited,
        mentioned_user_ids,
        mentions_room,
        reply_to_id: t
            .reply_to
            .as_ref()
            .map(|r| r.target_message_id.0.to_string())
            .unwrap_or_default(),
        reply_preview_sender: t
            .reply_to
            .as_ref()
            .and_then(|r| r.sender_name.clone())
            .unwrap_or_default(),
        reply_preview_snippet: t
            .reply_to
            .as_ref()
            .map(|r| r.snippet.clone())
            .unwrap_or_default(),
        reply_quote_excerpt,
        thread_root_id: t
            .thread_root_id
            .map(|id| id.0.to_string())
            .unwrap_or_default(),
        thread_reply_count: t.thread_summary.map(|s| s.reply_count).unwrap_or(0),
        reactions: t.reactions.into_iter().map(map_reaction_group).collect(),
        send_state: map_send_state(t.send_state),
        is_grouped_with_previous: false,
        starts_new_day_utc: false,
    }
}

fn map_timeline_items_with_presentation(items: Vec<TimelineItem>) -> Vec<ffi::CppTimelineItem> {
    let presentations = compute_timeline_presentation(&items);
    items
        .into_iter()
        .zip(presentations)
        .map(|(item, pres)| {
            let mut mapped = map_timeline_item(item);
            mapped.is_grouped_with_previous = pres.is_grouped_with_previous;
            mapped.starts_new_day_utc = pres.starts_new_day_utc;
            mapped
        })
        .collect()
}

fn extract_caption(caption: Option<MessageBody>) -> (String, Vec<String>, bool) {
    match caption {
        Some(c) => (
            c.plain,
            c.mentions
                .user_ids
                .into_iter()
                .map(|id| id.0.to_string())
                .collect(),
            c.mentions.room,
        ),
        None => (String::new(), Vec::new(), false),
    }
}

fn map_room_member(m: RoomMember) -> ffi::CppRoomMember {
    ffi::CppRoomMember {
        actor_id: m.actor_id.0.to_string(),
        matrix_user_id: m.matrix_user_id,
        display_name: m.display_name.unwrap_or_default(),
        avatar_mxc: m.avatar_mxc.unwrap_or_default(),
        avatar_monogram: m.avatar_monogram,
        avatar_color_index: m.avatar_color_index,
        role: map_member_role(m.role),
        presence: map_presence(m.presence),
        is_virtual_contributor: m.is_virtual_contributor,
    }
}

fn map_user_entry(u: UserDirectoryEntry) -> ffi::CppUserDirectoryEntry {
    ffi::CppUserDirectoryEntry {
        actor_id: u.actor_id.0.to_string(),
        matrix_user_id: u.matrix_user_id,
        display_name: u.display_name.unwrap_or_default(),
        avatar_mxc: u.avatar_mxc.unwrap_or_default(),
        avatar_monogram: u.avatar_monogram,
        avatar_color_index: u.avatar_color_index,
    }
}

fn map_app_preferences(p: AppPreferences) -> ffi::CppAppPreferences {
    ffi::CppAppPreferences {
        send_key: match p.send_key {
            SendKeyBehavior::Enter => ffi::CppSendKeyBehavior::Enter,
            SendKeyBehavior::ModifierEnter => ffi::CppSendKeyBehavior::ModifierEnter,
        },
        show_link_previews: p.show_link_previews,
        show_archived_chats: p.show_archived_chats,
        appearance: match p.appearance {
            AppearancePreference::System => ffi::CppAppearancePreference::System,
            AppearancePreference::Light => ffi::CppAppearancePreference::Light,
            AppearancePreference::Dark => ffi::CppAppearancePreference::Dark,
        },
        close_to_tray: p.close_to_tray,
        launch_at_login: p.launch_at_login,
        send_read_receipts: p.send_read_receipts,
        send_typing_indicators: p.send_typing_indicators,
        notifications_enabled: p.notifications_enabled,
        notification_scope: match p.notification_scope {
            NotificationScope::AllMessages => ffi::CppNotificationScope::AllMessages,
            NotificationScope::MentionsAndPeople => ffi::CppNotificationScope::MentionsAndPeople,
            NotificationScope::Nothing => ffi::CppNotificationScope::Nothing,
        },
        show_message_preview: p.show_message_preview,
        play_sound: p.play_sound,
        sound: map_notification_sound(p.sound),
        play_sound_in_open_chat: p.play_sound_in_open_chat,
        mute_sounds_in_call: p.mute_sounds_in_call,
        badge_mode: match p.badge_mode {
            AppBadgeMode::UnreadMessages => ffi::CppAppBadgeMode::UnreadMessages,
            AppBadgeMode::UnreadChats => ffi::CppAppBadgeMode::UnreadChats,
            AppBadgeMode::Off => ffi::CppAppBadgeMode::Off,
        },
        experimental_spaces_enabled: p.experimental_spaces_enabled,
    }
}

fn unmap_app_preferences(p: &ffi::CppAppPreferences) -> AppPreferences {
    AppPreferences {
        send_key: match p.send_key {
            ffi::CppSendKeyBehavior::ModifierEnter => SendKeyBehavior::ModifierEnter,
            _ => SendKeyBehavior::Enter,
        },
        show_link_previews: p.show_link_previews,
        show_archived_chats: p.show_archived_chats,
        appearance: match p.appearance {
            ffi::CppAppearancePreference::Light => AppearancePreference::Light,
            ffi::CppAppearancePreference::Dark => AppearancePreference::Dark,
            _ => AppearancePreference::System,
        },
        close_to_tray: p.close_to_tray,
        launch_at_login: p.launch_at_login,
        send_read_receipts: p.send_read_receipts,
        send_typing_indicators: p.send_typing_indicators,
        notifications_enabled: p.notifications_enabled,
        notification_scope: match p.notification_scope {
            ffi::CppNotificationScope::MentionsAndPeople => NotificationScope::MentionsAndPeople,
            ffi::CppNotificationScope::Nothing => NotificationScope::Nothing,
            _ => NotificationScope::AllMessages,
        },
        show_message_preview: p.show_message_preview,
        play_sound: p.play_sound,
        sound: match p.sound {
            ffi::CppNotificationSound::Pop => NotificationSound::Pop,
            ffi::CppNotificationSound::Bell => NotificationSound::Bell,
            ffi::CppNotificationSound::Soft => NotificationSound::Soft,
            ffi::CppNotificationSound::None => NotificationSound::None,
            _ => NotificationSound::Default,
        },
        play_sound_in_open_chat: p.play_sound_in_open_chat,
        mute_sounds_in_call: p.mute_sounds_in_call,
        badge_mode: unmap_badge_mode(p.badge_mode),
        experimental_spaces_enabled: p.experimental_spaces_enabled,
    }
}

fn map_notification_sound(s: NotificationSound) -> ffi::CppNotificationSound {
    match s {
        NotificationSound::Default => ffi::CppNotificationSound::Default,
        NotificationSound::Pop => ffi::CppNotificationSound::Pop,
        NotificationSound::Bell => ffi::CppNotificationSound::Bell,
        NotificationSound::Soft => ffi::CppNotificationSound::Soft,
        NotificationSound::None => ffi::CppNotificationSound::None,
    }
}

fn unmap_badge_mode(m: ffi::CppAppBadgeMode) -> AppBadgeMode {
    match m {
        ffi::CppAppBadgeMode::UnreadMessages => AppBadgeMode::UnreadMessages,
        ffi::CppAppBadgeMode::Off => AppBadgeMode::Off,
        _ => AppBadgeMode::UnreadChats,
    }
}

fn map_notification_decision(d: NotificationDecision) -> ffi::CppNotificationDecision {
    ffi::CppNotificationDecision {
        show_banner: d.show_banner,
        play_sound: d.play_sound,
        sound: map_notification_sound(d.sound),
        banner_title: d.banner_title,
        banner_body: d.banner_body,
    }
}

fn map_briefing_section(s: ActivityBriefingSection) -> ffi::CppActivityBriefingSection {
    match s {
        ActivityBriefingSection::NeedsYou => ffi::CppActivityBriefingSection::NeedsYou,
        ActivityBriefingSection::Moved => ffi::CppActivityBriefingSection::Moved,
        ActivityBriefingSection::StillOpen => ffi::CppActivityBriefingSection::StillOpen,
        ActivityBriefingSection::Earlier => ffi::CppActivityBriefingSection::Earlier,
    }
}

fn map_alkemio_notification_item(n: AlkemioNotificationItem) -> ffi::CppAlkemioNotificationItem {
    let (
        has_document_target,
        document_id,
        document_kind,
        document_title,
        document_url,
        document_discussion_room_id,
    ) = match n.document_target {
        Some(target) => (
            true,
            target.id.0.to_string(),
            target.kind.into(),
            target.title,
            target.url.unwrap_or_default(),
            target
                .discussion_room_id
                .map(|r| r.0.to_string())
                .unwrap_or_default(),
        ),
        None => (
            false,
            String::new(),
            ffi::CppDocumentKind::Memo,
            String::new(),
            String::new(),
            String::new(),
        ),
    };
    let (
        has_invitation_action,
        invitation_request_id,
        invitation_space_id,
        invitation_accept_event,
        invitation_reject_event,
    ) = match n.invitation_action {
        Some(act) => (
            true,
            act.request_id.to_string(),
            act.space_id.map(|id| id.to_string()).unwrap_or_default(),
            act.accept_event,
            act.reject_event,
        ),
        None => (
            false,
            String::new(),
            String::new(),
            String::new(),
            String::new(),
        ),
    };
    ffi::CppAlkemioNotificationItem {
        id: n.id.to_string(),
        category: n.category,
        kind: n.kind,
        title: n.title,
        body: n.body,
        actor_name: n.actor_name.unwrap_or_default(),
        actor_avatar_mxc: n.actor_avatar_mxc.unwrap_or_default(),
        actor_avatar_monogram: n.actor_avatar_monogram,
        actor_avatar_color_index: n.actor_avatar_color_index,
        is_read: n.is_read,
        created_at_ms: n.created_at_ms,
        browser_url: n.browser_url.unwrap_or_default(),
        has_document_target,
        document_id,
        document_kind,
        document_title,
        document_url,
        document_discussion_room_id,
        target_room_id: n
            .referenced_room_ids
            .first()
            .map(|r| r.0.to_string())
            .unwrap_or_default(),
        target_message_id: n
            .target_message_id
            .map(|m| m.0.to_string())
            .unwrap_or_default(),
        target_space_id: n
            .target_space_id
            .map(|id| id.to_string())
            .unwrap_or_default(),
        target_space_name: n.target_space_name.unwrap_or_default(),
        target_post_id: n
            .target_post_id
            .map(|id| id.to_string())
            .unwrap_or_default(),
        target_request_id: n
            .target_request_id
            .map(|id| id.to_string())
            .unwrap_or_default(),
        has_invitation_action,
        invitation_request_id,
        invitation_space_id,
        invitation_accept_event,
        invitation_reject_event,
        briefing_section: map_briefing_section(n.briefing_section),
    }
}

fn map_alkemio_notifications_page(p: AlkemioNotificationsPage) -> ffi::CppAlkemioNotificationsPage {
    ffi::CppAlkemioNotificationsPage {
        items: p
            .items
            .into_iter()
            .map(map_alkemio_notification_item)
            .collect(),
        unread_count: p.unread_count,
        end_cursor: p.end_cursor.unwrap_or_default(),
        has_next_page: p.has_next_page,
    }
}

fn empty_notifications_page() -> ffi::CppAlkemioNotificationsPage {
    ffi::CppAlkemioNotificationsPage {
        items: Vec::new(),
        unread_count: 0,
        end_cursor: String::new(),
        has_next_page: false,
    }
}

fn map_actor_link(l: ActorLink) -> ffi::CppActorLink {
    ffi::CppActorLink {
        id: l.id.to_string(),
        role: l.role,
        uri: l.uri,
        title: l.title.unwrap_or_default(),
        description: l.description.unwrap_or_default(),
        sort_order: l.sort_order,
    }
}

fn map_actor_profile(p: ActorProfile) -> ffi::CppActorProfile {
    let location_display = p
        .location
        .as_ref()
        .and_then(|l| l.display_string())
        .unwrap_or_default();
    ffi::CppActorProfile {
        id: p.id.0.to_string(),
        is_self: p.is_self,
        actor_type: p.actor_type,
        kind: match p.kind {
            ActorKind::User => ffi::CppActorKind::User,
            ActorKind::Agent => ffi::CppActorKind::Agent,
            ActorKind::Organization => ffi::CppActorKind::Organization,
            ActorKind::Generic(_) => ffi::CppActorKind::Generic,
        },
        handle: p.handle.unwrap_or_default(),
        display_name: p.display_name.unwrap_or_default(),
        tagline: p.tagline.unwrap_or_default(),
        description: p.description.unwrap_or_default(),
        avatar_mxc_uri: p.avatar_mxc_uri.unwrap_or_default(),
        avatar_monogram: p.avatar_monogram,
        avatar_color_index: p.avatar_color_index,
        location_display,
        email: p.email.unwrap_or_default(),
        phone: p.phone.unwrap_or_default(),
        website: p.website.unwrap_or_default(),
        skills: p.skills,
        keywords: p.keywords,
        links: p.links.into_iter().map(map_actor_link).collect(),
    }
}

fn empty_actor_profile() -> ffi::CppActorProfile {
    ffi::CppActorProfile {
        id: String::new(),
        is_self: false,
        actor_type: String::new(),
        kind: ffi::CppActorKind::Generic,
        handle: String::new(),
        display_name: String::new(),
        tagline: String::new(),
        description: String::new(),
        avatar_mxc_uri: String::new(),
        avatar_monogram: String::new(),
        avatar_color_index: 0,
        location_display: String::new(),
        email: String::new(),
        phone: String::new(),
        website: String::new(),
        skills: Vec::new(),
        keywords: Vec::new(),
        links: Vec::new(),
    }
}

fn map_account_privacy_settings(s: AccountPrivacySettings) -> ffi::CppAccountPrivacySettings {
    ffi::CppAccountPrivacySettings {
        chat_contact: match s.chat_contact {
            UserContactPolicy::AnyRegistered => ffi::CppUserContactPolicy::AnyRegistered,
            UserContactPolicy::Nobody => ffi::CppUserContactPolicy::Nobody,
        },
        allow_email_contact: s.allow_email_contact,
        profile_visibility: match s.profile_visibility {
            ProfileVisibility::Public => ffi::CppProfileVisibility::Public,
            ProfileVisibility::Registered => ffi::CppProfileVisibility::Registered,
            ProfileVisibility::Members => ffi::CppProfileVisibility::Members,
        },
        show_contribution_roles_publicly: s.show_contribution_roles_publicly,
    }
}

fn unmap_account_privacy_settings(s: &ffi::CppAccountPrivacySettings) -> AccountPrivacySettings {
    AccountPrivacySettings {
        chat_contact: match s.chat_contact {
            ffi::CppUserContactPolicy::Nobody => UserContactPolicy::Nobody,
            _ => UserContactPolicy::AnyRegistered,
        },
        allow_email_contact: s.allow_email_contact,
        profile_visibility: match s.profile_visibility {
            ffi::CppProfileVisibility::Public => ProfileVisibility::Public,
            ffi::CppProfileVisibility::Members => ProfileVisibility::Members,
            _ => ProfileVisibility::Registered,
        },
        show_contribution_roles_publicly: s.show_contribution_roles_publicly,
    }
}

fn map_shared_content_counts(c: SharedContentCounts) -> ffi::CppSharedContentCounts {
    ffi::CppSharedContentCounts {
        media_count: c.media_count,
        files_count: c.files_count,
        links_count: c.links_count,
    }
}

fn map_shared_content_item(i: SharedContentItem) -> ffi::CppSharedContentItem {
    ffi::CppSharedContentItem {
        message_id: i.message_id.0.to_string(),
        room_id: i.room_id.0.to_string(),
        sender_id: i.sender_id.0.to_string(),
        sender_name: i.sender_name.unwrap_or_default(),
        timestamp_ms: i.timestamp_ms,
        kind: match i.kind {
            SharedContentKind::Media => ffi::CppSharedContentKind::Media,
            SharedContentKind::Files => ffi::CppSharedContentKind::Files,
            SharedContentKind::Links => ffi::CppSharedContentKind::Links,
        },
        media_kind: match i.media_kind {
            MediaKind::Image => "image".into(),
            MediaKind::Video => "video".into(),
            MediaKind::Audio => "audio".into(),
            MediaKind::VoiceNote => "voice_note".into(),
            MediaKind::File => "file".into(),
            MediaKind::None => String::new(),
        },
        mxc_uri: i.mxc_uri.unwrap_or_default(),
        mime_type: i.mime_type.unwrap_or_default(),
        filename: i.filename.unwrap_or_default(),
        width: i.width.unwrap_or(0),
        height: i.height.unwrap_or(0),
        size_bytes: i.size_bytes.unwrap_or(0),
        duration_ms: i.duration_ms.unwrap_or(0),
        is_voice_note: i.is_voice_note,
        url: i.url.unwrap_or_default(),
        url_domain: i.url_domain.unwrap_or_default(),
        text_snippet: i.text_snippet.unwrap_or_default(),
    }
}

#[allow(clippy::too_many_arguments)]
pub fn evaluate_desktop_notification(
    prefs: &ffi::CppAppPreferences,
    room_kind: ffi::CppRoomKind,
    room_title: &str,
    room_is_muted: bool,
    room_is_archived: bool,
    sender_name: &str,
    message_preview: &str,
    mentions_me: bool,
    is_self: bool,
    is_open_focused_room: bool,
    is_in_active_call: bool,
) -> ffi::CppNotificationDecision {
    let domain_prefs = unmap_app_preferences(prefs);
    let domain_kind = match room_kind {
        ffi::CppRoomKind::Direct => RoomKind::Direct,
        ffi::CppRoomKind::Group => RoomKind::Group,
        ffi::CppRoomKind::Updates => RoomKind::Updates,
        ffi::CppRoomKind::Comments => RoomKind::Comments,
        _ => RoomKind::Discussion,
    };
    map_notification_decision(evaluate_message_notification(&NotificationPolicyInput {
        prefs: &domain_prefs,
        room_kind: domain_kind,
        room_title,
        room_is_muted,
        room_is_archived,
        sender_name,
        message_preview,
        mentions_me,
        is_self,
        is_open_focused_room,
        is_in_active_call,
    }))
}

pub fn compute_badge_count_for_mode(
    summary: &ffi::CppBadgeSummary,
    mode: ffi::CppAppBadgeMode,
) -> u32 {
    compute_effective_badge_count(
        BadgeSummary {
            unread_chats: summary.unread_chats,
            unread_messages: summary.unread_messages,
            mentions: summary.mentions,
        },
        unmap_badge_mode(mode),
    )
}

pub fn route_alkemio_push_url(raw_url: &str, homeserver_url: &str) -> ffi::CppPushRouteTarget {
    match classify_push_url(raw_url, homeserver_url) {
        PushRouteTarget::OpenChat { room_id } => ffi::CppPushRouteTarget {
            kind: ffi::CppPushRouteKind::OpenChat,
            room_uuid: room_id.0.to_string(),
            url: String::new(),
        },
        PushRouteTarget::OpenExternalUrl { url } => ffi::CppPushRouteTarget {
            kind: ffi::CppPushRouteKind::OpenExternalUrl,
            room_uuid: String::new(),
            url,
        },
        PushRouteTarget::None => ffi::CppPushRouteTarget {
            kind: ffi::CppPushRouteKind::None,
            room_uuid: String::new(),
            url: String::new(),
        },
    }
}

pub fn emoji_categories() -> Vec<String> {
    domain_emoji_categories()
}

pub fn emojis_in_category(category: &str) -> Vec<ffi::CppEmojiEntry> {
    domain_emojis_in_category(category)
        .into_iter()
        .map(|e| ffi::CppEmojiEntry {
            emoji: e.emoji,
            category: e.category,
            name: e.name,
            shortcode: e.shortcode,
            keywords: e.keywords,
        })
        .collect()
}

pub fn search_emojis(query: &str, limit: u32) -> Vec<ffi::CppEmojiEntry> {
    domain_search_emojis(query, limit as usize)
        .into_iter()
        .map(|e| ffi::CppEmojiEntry {
            emoji: e.emoji,
            category: e.category,
            name: e.name,
            shortcode: e.shortcode,
            keywords: e.keywords,
        })
        .collect()
}

pub fn trailing_emoji_shortcode_query(text: &str) -> ffi::CppEmojiShortcodeQuery {
    match domain_trailing_emoji_shortcode_query(text) {
        Some(q) => ffi::CppEmojiShortcodeQuery {
            has_query: true,
            query: q.query,
            start_byte: q.start_byte,
            end_byte: q.end_byte,
            start_utf16: q.start_utf16,
            end_utf16: q.end_utf16,
        },
        None => ffi::CppEmojiShortcodeQuery {
            has_query: false,
            query: String::new(),
            start_byte: 0,
            end_byte: 0,
            start_utf16: 0,
            end_utf16: 0,
        },
    }
}

pub fn trailing_mention_query(text: &str) -> ffi::CppMentionQuery {
    match domain_trailing_mention_query(text) {
        Some(q) => ffi::CppMentionQuery {
            has_query: true,
            query: q.query,
            start_byte: q.start_byte,
            end_byte: q.end_byte,
            start_utf16: q.start_utf16,
            end_utf16: q.end_utf16,
        },
        None => ffi::CppMentionQuery {
            has_query: false,
            query: String::new(),
            start_byte: 0,
            end_byte: 0,
            start_utf16: 0,
            end_utf16: 0,
        },
    }
}

fn stable_actor_id_from_str(raw: &str) -> ActorId {
    if let Ok(uuid) = Uuid::parse_str(raw) {
        return ActorId(uuid);
    }
    let mut h1: u64 = 0xcbf29ce484222325;
    let mut h2: u64 = 0x84222325cbf29ce4;
    for &b in raw.as_bytes() {
        h1 ^= u64::from(b);
        h1 = h1.wrapping_mul(0x100000001b3);
        h2 = h2.wrapping_mul(0x100000001b3);
        h2 ^= u64::from(b);
    }
    let mut bytes = [0u8; 16];
    bytes[..8].copy_from_slice(&h1.to_be_bytes());
    bytes[8..].copy_from_slice(&h2.to_be_bytes());
    ActorId(Uuid::from_bytes(bytes))
}

pub fn rank_mention_candidates(
    query: &str,
    members: &[ffi::CppRoomMember],
    my_actor_id: &str,
    allow_room_mention: bool,
    limit: u32,
) -> Vec<ffi::CppMentionCandidate> {
    let mut raw_ids = std::collections::HashMap::with_capacity(members.len());
    let domain_members: Vec<RoomMember> = members
        .iter()
        .map(|m| {
            let aid = stable_actor_id_from_str(&m.actor_id);
            raw_ids.insert(aid, m.actor_id.clone());
            RoomMember {
                actor_id: aid,
                matrix_user_id: m.matrix_user_id.clone(),
                display_name: (!m.display_name.is_empty()).then(|| m.display_name.clone()),
                avatar_mxc: (!m.avatar_mxc.is_empty()).then(|| m.avatar_mxc.clone()),
                avatar_monogram: m.avatar_monogram.clone(),
                avatar_color_index: m.avatar_color_index,
                role: match m.role {
                    ffi::CppMemberRole::Admin => RoomMemberRole::Admin,
                    ffi::CppMemberRole::Moderator => RoomMemberRole::Moderator,
                    ffi::CppMemberRole::ReadOnly => RoomMemberRole::ReadOnly,
                    _ => RoomMemberRole::Member,
                },
                presence: match m.presence {
                    ffi::CppPresenceState::Online => PresenceState::Online,
                    ffi::CppPresenceState::Unavailable => PresenceState::Unavailable,
                    _ => PresenceState::Offline,
                },
                is_virtual_contributor: m.is_virtual_contributor,
            }
        })
        .collect();
    let me = (!my_actor_id.trim().is_empty()).then(|| stable_actor_id_from_str(my_actor_id));
    domain_rank_mention_candidates(
        query,
        &domain_members,
        me,
        allow_room_mention,
        limit as usize,
    )
    .into_iter()
    .map(|c| ffi::CppMentionCandidate {
        is_room: c.is_room,
        actor_id: c
            .actor_id
            .map(|id| {
                raw_ids
                    .get(&id)
                    .cloned()
                    .unwrap_or_else(|| id.0.to_string())
            })
            .unwrap_or_default(),
        matrix_user_id: c.matrix_user_id.unwrap_or_default(),
        display_name: c.display_name,
        insert_label: c.insert_label,
        avatar_mxc: c.avatar_mxc.unwrap_or_default(),
        avatar_monogram: c.avatar_monogram,
        avatar_color_index: c.avatar_color_index,
    })
    .collect()
}

pub fn mention_replacement_text(insert_label: &str, text: &str, start_byte: u32) -> String {
    domain_mention_replacement_text(insert_label, text, start_byte as usize)
}

pub fn resolve_call_surface(
    has_active_call: bool,
    stage_expanded: bool,
) -> ffi::CppCallSurfaceMode {
    match domain_resolve_call_surface(has_active_call, stage_expanded) {
        CallSurfaceMode::Hidden => ffi::CppCallSurfaceMode::Hidden,
        CallSurfaceMode::Stage => ffi::CppCallSurfaceMode::Stage,
        CallSurfaceMode::MinimizedCard => ffi::CppCallSurfaceMode::MinimizedCard,
    }
}

fn cpp_to_domain_call_layout(mode: ffi::CppCallLayoutMode) -> CallLayoutMode {
    match mode {
        ffi::CppCallLayoutMode::Speaker => CallLayoutMode::Speaker,
        ffi::CppCallLayoutMode::ShareFocus => CallLayoutMode::ShareFocus,
        _ => CallLayoutMode::Grid,
    }
}

fn domain_to_cpp_call_layout(mode: CallLayoutMode) -> ffi::CppCallLayoutMode {
    match mode {
        CallLayoutMode::Grid => ffi::CppCallLayoutMode::Grid,
        CallLayoutMode::Speaker => ffi::CppCallLayoutMode::Speaker,
        CallLayoutMode::ShareFocus => ffi::CppCallLayoutMode::ShareFocus,
    }
}

pub fn reconcile_call_layout_for_screen_share(
    current_layout: ffi::CppCallLayoutMode,
    has_pre_share_layout: bool,
    pre_share_layout: ffi::CppCallLayoutMode,
    had_active_share: bool,
    has_active_share: bool,
    presenter_changed: bool,
) -> ffi::CppCallLayoutTransition {
    let pre = if has_pre_share_layout {
        Some(cpp_to_domain_call_layout(pre_share_layout))
    } else {
        None
    };
    let result = domain_reconcile_call_layout_for_screen_share(
        cpp_to_domain_call_layout(current_layout),
        pre,
        had_active_share,
        has_active_share,
        presenter_changed,
    );
    match result.pre_share_layout {
        Some(saved) => ffi::CppCallLayoutTransition {
            layout_mode: domain_to_cpp_call_layout(result.layout_mode),
            has_pre_share_layout: true,
            pre_share_layout: domain_to_cpp_call_layout(saved),
        },
        None => ffi::CppCallLayoutTransition {
            layout_mode: domain_to_cpp_call_layout(result.layout_mode),
            has_pre_share_layout: false,
            pre_share_layout: ffi::CppCallLayoutMode::Grid,
        },
    }
}

pub fn normalize_call_participant_name(raw_name: &str, is_local: bool) -> String {
    domain_normalize_call_participant_name(raw_name, is_local)
}

pub fn compute_call_grid_columns(
    participant_count: u32,
    layout_mode: ffi::CppCallLayoutMode,
) -> u32 {
    let mode = match layout_mode {
        ffi::CppCallLayoutMode::Speaker => CallLayoutMode::Speaker,
        ffi::CppCallLayoutMode::ShareFocus => CallLayoutMode::ShareFocus,
        _ => CallLayoutMode::Grid,
    };
    domain_compute_call_grid_columns(participant_count as usize, mode)
}

pub fn can_start_call_in_room(room_kind: ffi::CppRoomKind, peer_is_ai: bool) -> bool {
    let kind = match room_kind {
        ffi::CppRoomKind::Direct => RoomKind::Direct,
        ffi::CppRoomKind::Updates => RoomKind::Updates,
        ffi::CppRoomKind::Comments => RoomKind::Comments,
        ffi::CppRoomKind::Discussion => RoomKind::Discussion,
        _ => RoomKind::Group,
    };
    domain_can_start_call_in_room(kind, peer_is_ai)
}

pub fn format_call_elapsed_duration(elapsed_secs: u64) -> String {
    domain_format_call_elapsed_duration(elapsed_secs)
}

pub fn screen_share_target_fps(optimization: ffi::CppScreenShareOptimization) -> u32 {
    match optimization {
        ffi::CppScreenShareOptimization::SmoothVideo => {
            ScreenShareOptimization::SmoothVideo.target_fps()
        }
        _ => ScreenShareOptimization::SharpText.target_fps(),
    }
}

pub fn infer_mime_type_from_filename(filename: &str) -> String {
    domain_infer_mime_type(filename).to_owned()
}

pub fn media_kind_for_mime(mime: &str) -> String {
    match domain_media_kind_for_mime(mime) {
        MediaKind::Image => "image".into(),
        MediaKind::Video => "video".into(),
        MediaKind::Audio => "audio".into(),
        MediaKind::VoiceNote => "voice_note".into(),
        MediaKind::File => "file".into(),
        MediaKind::None => String::new(),
    }
}

pub fn format_file_size_label(bytes: u64) -> String {
    domain_format_file_size_label(bytes)
}

fn cpp_notification_to_domain(item: &ffi::CppAlkemioNotificationItem) -> AlkemioNotificationItem {
    let invitation_action = if item.has_invitation_action {
        Uuid::parse_str(item.invitation_request_id.trim())
            .ok()
            .map(|request_id| InvitationAction {
                request_id,
                space_id: Uuid::parse_str(item.invitation_space_id.trim()).ok(),
                accept_event: item.invitation_accept_event.clone(),
                reject_event: item.invitation_reject_event.clone(),
            })
    } else {
        None
    };
    let document_target = item
        .has_document_target
        .then(|| NotificationDocumentTarget {
            id: DocumentId(
                Uuid::parse_str(item.document_id.trim()).unwrap_or_else(|_| Uuid::nil()),
            ),
            kind: match item.document_kind {
                ffi::CppDocumentKind::Memo => DocumentKind::Memo,
                ffi::CppDocumentKind::Whiteboard => DocumentKind::Whiteboard,
                ffi::CppDocumentKind::OfficeText => DocumentKind::OfficeText,
                ffi::CppDocumentKind::OfficeSheet => DocumentKind::OfficeSheet,
                ffi::CppDocumentKind::OfficeSlides => DocumentKind::OfficeSlides,
                ffi::CppDocumentKind::OfficeDrawing => DocumentKind::OfficeDrawing,
                ffi::CppDocumentKind::Pdf => DocumentKind::Pdf,
                _ => DocumentKind::Other,
            },
            title: item.document_title.clone(),
            url: (!item.document_url.is_empty()).then(|| item.document_url.clone()),
            discussion_room_id: Uuid::parse_str(item.document_discussion_room_id.trim())
                .ok()
                .map(RoomId),
        });
    AlkemioNotificationItem {
        id: Uuid::parse_str(item.id.trim()).unwrap_or_else(|_| Uuid::nil()),
        category: item.category.clone(),
        kind: item.kind.clone(),
        title: item.title.clone(),
        body: item.body.clone(),
        actor_name: (!item.actor_name.is_empty()).then(|| item.actor_name.clone()),
        actor_avatar_mxc: (!item.actor_avatar_mxc.is_empty())
            .then(|| item.actor_avatar_mxc.clone()),
        actor_avatar_monogram: item.actor_avatar_monogram.clone(),
        actor_avatar_color_index: item.actor_avatar_color_index,
        is_read: item.is_read,
        created_at_ms: item.created_at_ms,
        browser_url: (!item.browser_url.is_empty()).then(|| item.browser_url.clone()),
        document_target,
        referenced_room_ids: Vec::new(),
        target_message_id: None,
        target_space_id: Uuid::parse_str(item.target_space_id.trim()).ok(),
        target_space_name: (!item.target_space_name.trim().is_empty())
            .then(|| item.target_space_name.clone()),
        target_post_id: Uuid::parse_str(item.target_post_id.trim()).ok(),
        target_request_id: Uuid::parse_str(item.target_request_id.trim()).ok(),
        invitation_action,
        briefing_section: ActivityBriefingSection::Earlier,
    }
}

fn map_reason_kind(k: ActivityGroupReasonKind) -> ffi::CppActivityGroupReasonKind {
    match k {
        ActivityGroupReasonKind::Mention => ffi::CppActivityGroupReasonKind::Mention,
        ActivityGroupReasonKind::Reply => ffi::CppActivityGroupReasonKind::Reply,
        ActivityGroupReasonKind::CommentsOnResponse => {
            ffi::CppActivityGroupReasonKind::CommentsOnResponse
        }
        ActivityGroupReasonKind::LatestUpdate => ffi::CppActivityGroupReasonKind::LatestUpdate,
    }
}

pub fn classify_activity_briefing_section(
    item: &ffi::CppAlkemioNotificationItem,
    answered_request_ids: &[String],
    voted_poll_post_ids: &[String],
    completed_queue_item_ids: &[String],
) -> ffi::CppActivityBriefingSection {
    let parse_set = |ids: &[String]| -> std::collections::HashSet<Uuid> {
        ids.iter()
            .filter_map(|s| Uuid::parse_str(s.trim()).ok())
            .collect()
    };
    let answered = parse_set(answered_request_ids);
    let voted = parse_set(voted_poll_post_ids);
    let completed = parse_set(completed_queue_item_ids);
    let domain_item = cpp_notification_to_domain(item);
    map_briefing_section(domain_classify_activity_briefing_section(
        &domain_item,
        &answered,
        &voted,
        &completed,
    ))
}

pub fn group_activity_briefing_items(
    items: &[ffi::CppAlkemioNotificationItem],
    answered_request_ids: &[String],
    voted_poll_post_ids: &[String],
    completed_queue_item_ids: &[String],
) -> Vec<ffi::CppActivityBriefingGroup> {
    let parse_set = |ids: &[String]| -> std::collections::HashSet<Uuid> {
        ids.iter()
            .filter_map(|s| Uuid::parse_str(s.trim()).ok())
            .collect()
    };
    let answered = parse_set(answered_request_ids);
    let voted = parse_set(voted_poll_post_ids);
    let completed = parse_set(completed_queue_item_ids);
    let domain_items: Vec<AlkemioNotificationItem> =
        items.iter().map(cpp_notification_to_domain).collect();
    domain_group_activity_briefing_items(&domain_items, &answered, &voted, &completed)
        .into_iter()
        .map(|g| ffi::CppActivityBriefingGroup {
            group_id: g.group_id,
            section: map_briefing_section(g.section),
            primary_item_id: g.primary_item_id.to_string(),
            item_ids: g.item_ids.into_iter().map(|id| id.to_string()).collect(),
            target_space_id: g
                .target_space_id
                .map(|id| id.to_string())
                .unwrap_or_default(),
            target_space_name: g.target_space_name.unwrap_or_default(),
            target_post_id: g
                .target_post_id
                .map(|id| id.to_string())
                .unwrap_or_default(),
            target_title: g.target_title.unwrap_or_default(),
            actor_names: g.actor_names,
            reason_kind: map_reason_kind(g.reason_kind),
            reason_actor: g.reason_actor.unwrap_or_default(),
            reason_excerpt: g.reason_excerpt.unwrap_or_default(),
            total_count: g.total_count,
            unread_count: g.unread_count,
            latest_created_at_ms: g.latest_created_at_ms,
            is_grouped: g.is_grouped,
        })
        .collect()
}

pub fn summarize_activity_briefing(
    items: &[ffi::CppAlkemioNotificationItem],
    answered_request_ids: &[String],
    voted_poll_post_ids: &[String],
    completed_queue_item_ids: &[String],
) -> ffi::CppActivityBriefingSummary {
    let parse_set = |ids: &[String]| -> std::collections::HashSet<Uuid> {
        ids.iter()
            .filter_map(|s| Uuid::parse_str(s.trim()).ok())
            .collect()
    };
    let answered = parse_set(answered_request_ids);
    let voted = parse_set(voted_poll_post_ids);
    let completed = parse_set(completed_queue_item_ids);
    let domain_items: Vec<AlkemioNotificationItem> =
        items.iter().map(cpp_notification_to_domain).collect();
    let s = domain_summarize_activity_briefing(&domain_items, &answered, &voted, &completed);
    ffi::CppActivityBriefingSummary {
        needs_you_badge_count: s.needs_you_badge_count,
        moved_count: s.moved_count,
        still_open_count: s.still_open_count,
        earlier_count: s.earlier_count,
        distinct_space_count: s.distinct_space_count,
        still_open_expanded_by_default: s.still_open_expanded_by_default,
    }
}

fn map_poll_results_visibility(v: ffi::CppPollResultsVisibility) -> PollResultsVisibility {
    match v {
        ffi::CppPollResultsVisibility::TotalOnly => PollResultsVisibility::TotalOnly,
        ffi::CppPollResultsVisibility::Hidden => PollResultsVisibility::Hidden,
        _ => PollResultsVisibility::Visible,
    }
}

pub fn should_show_poll_results(
    has_voted: bool,
    results_visibility: ffi::CppPollResultsVisibility,
    has_option_counts: bool,
) -> bool {
    domain_should_show_poll_results(
        has_voted,
        map_poll_results_visibility(results_visibility),
        has_option_counts,
    )
}

pub fn should_show_poll_total(
    has_voted: bool,
    results_visibility: ffi::CppPollResultsVisibility,
    has_total: bool,
) -> bool {
    domain_should_show_poll_total(
        has_voted,
        map_poll_results_visibility(results_visibility),
        has_total,
    )
}

pub fn resolve_docked_memo_layout(window_width_logical: u32) -> ffi::CppDockedMemoLayoutMode {
    match domain_resolve_docked_memo_layout(window_width_logical) {
        DockedMemoLayoutMode::FullWorkbench => ffi::CppDockedMemoLayoutMode::FullWorkbench,
        DockedMemoLayoutMode::AutoHideSidebar => ffi::CppDockedMemoLayoutMode::AutoHideSidebar,
        DockedMemoLayoutMode::ReferenceStripSideDiscussion => {
            ffi::CppDockedMemoLayoutMode::ReferenceStripSideDiscussion
        }
        DockedMemoLayoutMode::ReferenceStripOverlayDrawer => {
            ffi::CppDockedMemoLayoutMode::ReferenceStripOverlayDrawer
        }
    }
}

pub fn evaluate_poll_selection(
    min_choices: u32,
    max_choices: u32,
    allows_multiple: bool,
    selected_count: u32,
) -> ffi::CppPollSelectionEvaluation {
    let e =
        domain_evaluate_poll_selection(min_choices, max_choices, allows_multiple, selected_count);
    let hint_kind = match e.hint_kind {
        PollChoiceHintKind::ExactOne => ffi::CppPollChoiceHintKind::ExactOne,
        PollChoiceHintKind::ExactCount => ffi::CppPollChoiceHintKind::ExactCount,
        PollChoiceHintKind::Range => ffi::CppPollChoiceHintKind::Range,
        PollChoiceHintKind::AtLeast => ffi::CppPollChoiceHintKind::AtLeast,
    };
    ffi::CppPollSelectionEvaluation {
        can_submit: e.can_submit,
        effective_min: e.effective_min,
        effective_max: e.effective_max,
        hint_kind,
    }
}

pub fn evaluate_wopi_navigation(
    editor_url: &str,
    target_url: &str,
    is_main_frame: bool,
    is_user_initiated: bool,
) -> ffi::CppWopiNavigationDecision {
    match domain_evaluate_wopi_navigation(editor_url, target_url, is_main_frame, is_user_initiated)
    {
        WopiNavigationDecision::AllowInFrame => ffi::CppWopiNavigationDecision::AllowInFrame,
        WopiNavigationDecision::OpenExternalBrowser => {
            ffi::CppWopiNavigationDecision::OpenExternalBrowser
        }
        WopiNavigationDecision::Block => ffi::CppWopiNavigationDecision::Block,
    }
}

pub fn compute_wopi_refresh_delay_ms(expires_at_ms: i64, now_ms: i64) -> i64 {
    domain_compute_wopi_refresh_delay_ms(expires_at_ms, now_ms)
        .and_then(|v| i64::try_from(v).ok())
        .unwrap_or(-1)
}

pub fn compute_wopi_retry_delay_ms(expires_at_ms: i64, now_ms: i64) -> i64 {
    domain_compute_wopi_retry_delay_ms(expires_at_ms, now_ms)
        .and_then(|v| i64::try_from(v).ok())
        .unwrap_or(-1)
}

pub fn safe_wopi_browser_url(canonical_web_url: &str, editor_url: &str) -> String {
    let opt = (!canonical_web_url.trim().is_empty()).then_some(canonical_web_url);
    domain_safe_wopi_browser_url(opt, editor_url).unwrap_or_default()
}

pub fn is_personal_mention_notification(kind: &str) -> bool {
    alkemio_domain::is_personal_mention_notification(kind)
}

pub fn post_needs_user_attention_json(post_json: &str) -> bool {
    serde_json::from_str::<alkemio_domain::PostItem>(post_json)
        .map(|p| alkemio_domain::post_needs_user_attention(&p))
        .unwrap_or(false)
}

pub fn resolve_activity_feed_tap(
    input: ffi::CppActivityFeedTapInput,
) -> ffi::CppActivityFeedTapAction {
    match alkemio_domain::resolve_activity_feed_tap(alkemio_domain::ActivityFeedTapInput {
        has_native_document_target: input.has_native_document_target,
        has_matched_chat_room: input.has_matched_chat_room,
        has_http_url: input.has_http_url,
        is_compact_phone: input.is_compact_phone,
        force_browser: input.force_browser,
    }) {
        alkemio_domain::ActivityFeedTapAction::SelectOrPushDetail => {
            ffi::CppActivityFeedTapAction::SelectOrPushDetail
        }
        alkemio_domain::ActivityFeedTapAction::OpenDocument => {
            ffi::CppActivityFeedTapAction::OpenDocument
        }
        alkemio_domain::ActivityFeedTapAction::OpenChatRoom => {
            ffi::CppActivityFeedTapAction::OpenChatRoom
        }
        alkemio_domain::ActivityFeedTapAction::OpenBrowser => {
            ffi::CppActivityFeedTapAction::OpenBrowser
        }
    }
}

pub fn resolve_activity_open_target(
    input: ffi::CppActivityOpenTargetInput,
) -> ffi::CppActivityOpenTargetAction {
    match alkemio_domain::resolve_activity_open_target(alkemio_domain::ActivityOpenTargetInput {
        has_native_document_target: input.has_native_document_target,
        has_matched_chat_room: input.has_matched_chat_room,
        has_comment_deep_link: input.has_comment_deep_link,
        has_space_target: input.has_space_target,
        has_http_url: input.has_http_url,
        experimental_spaces_enabled: input.experimental_spaces_enabled,
        supports_standalone_comment_sheet: input.supports_standalone_comment_sheet,
        force_browser: input.force_browser,
    }) {
        alkemio_domain::ActivityOpenTargetAction::OpenDocument => {
            ffi::CppActivityOpenTargetAction::OpenDocument
        }
        alkemio_domain::ActivityOpenTargetAction::OpenChatRoom => {
            ffi::CppActivityOpenTargetAction::OpenChatRoom
        }
        alkemio_domain::ActivityOpenTargetAction::OpenCommentDeepLink => {
            ffi::CppActivityOpenTargetAction::OpenCommentDeepLink
        }
        alkemio_domain::ActivityOpenTargetAction::OpenSpace => {
            ffi::CppActivityOpenTargetAction::OpenSpace
        }
        alkemio_domain::ActivityOpenTargetAction::OpenBrowser => {
            ffi::CppActivityOpenTargetAction::OpenBrowser
        }
        alkemio_domain::ActivityOpenTargetAction::None => ffi::CppActivityOpenTargetAction::None,
    }
}

fn base_cpp_core_event(kind: ffi::CppCoreEventKind) -> ffi::CppCoreEvent {
    ffi::CppCoreEvent {
        kind,
        authenticated: false,
        sync_status: ffi::CppSyncStatus {
            kind: ffi::CppSyncStatusKind::Idle,
            retry_in_ms: 0,
        },
        rooms: Vec::new(),
        room_id: String::new(),
        call_active: false,
        call_id: String::new(),
        caller_id: String::new(),
        caller_name: String::new(),
        decliner_id: String::new(),
        event_id: String::new(),
        member_event_id: String::new(),
        call_is_video: false,
        timestamp_ms: 0,
        expires_at_ms: 0,
        message: String::new(),
        preferences: map_app_preferences(AppPreferences::default()),
    }
}

fn map_core_event(ev: CoreEvent) -> Option<ffi::CppCoreEvent> {
    let base = base_cpp_core_event(ffi::CppCoreEventKind::Error);
    match ev {
        CoreEvent::SessionChanged { authenticated } => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::SessionChanged,
            authenticated,
            ..base
        }),
        CoreEvent::SyncStatusChanged(status) => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::SyncStatusChanged,
            sync_status: map_sync_status(status),
            ..base
        }),
        CoreEvent::RoomsUpdated(rooms) => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::RoomsUpdated,
            rooms: rooms.into_iter().map(map_room_summary).collect(),
            ..base
        }),
        CoreEvent::ChatFoldersChanged => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::ChatFoldersChanged,
            ..base
        }),
        CoreEvent::PresenceUpdated => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::PresenceUpdated,
            ..base
        }),
        CoreEvent::AppPreferencesChanged(prefs) => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::AppPreferencesChanged,
            preferences: map_app_preferences(prefs),
            ..base
        }),
        CoreEvent::TimelineUpdated { room_id } => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::TimelineUpdated,
            room_id: room_id.0.to_string(),
            ..base
        }),
        CoreEvent::PeerReadsUpdated { .. } => None,
        CoreEvent::OutboxUpdated { room_id } => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::OutboxUpdated,
            room_id: room_id.0.to_string(),
            ..base
        }),
        CoreEvent::CallStateChanged { room_id, active } => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::CallStateChanged,
            room_id: room_id.0.to_string(),
            call_active: active,
            ..base
        }),
        CoreEvent::IncomingCall(call) => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::IncomingCall,
            room_id: call.room_id.0.to_string(),
            call_id: call.call_id,
            caller_id: call.caller_id.0.to_string(),
            caller_name: call.caller_name.unwrap_or_default(),
            event_id: call.event_id.0.to_string(),
            member_event_id: call.member_event_id.unwrap_or_default(),
            call_is_video: call.is_video,
            timestamp_ms: call.timestamp_ms,
            expires_at_ms: call.expires_at_ms,
            ..base
        }),
        CoreEvent::CallDeclined {
            room_id,
            call_id,
            notification_event_id,
            decliner_id,
            ..
        } => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::CallDeclined,
            room_id: room_id.0.to_string(),
            call_id,
            decliner_id: decliner_id.0.to_string(),
            event_id: notification_event_id
                .map(|id| id.0.to_string())
                .unwrap_or_default(),
            ..base
        }),
        CoreEvent::DocumentChanged { .. } => None,
        CoreEvent::SpaceLiveUpdate(_) => None,
        CoreEvent::Error { message } => Some(ffi::CppCoreEvent {
            kind: ffi::CppCoreEventKind::Error,
            message,
            ..base
        }),
        CoreEvent::HierarchyUpdated(_) | CoreEvent::MediaTransferProgress { .. } => None,
    }
}

fn map_call_media_error(err: BridgeCallError) -> ffi::CppError {
    match err {
        BridgeCallError::InvalidArgument(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::InvalidArgument,
            message,
            retry_after_ms: 0,
        },
        BridgeCallError::NotConnected => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Unavailable,
            message: "not connected to a call".into(),
            retry_after_ms: 0,
        },
        BridgeCallError::Cancelled => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Unavailable,
            message: "call connection cancelled".into(),
            retry_after_ms: 0,
        },
        BridgeCallError::Room(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Network,
            message,
            retry_after_ms: 0,
        },
        BridgeCallError::Audio(message) => ffi::CppError {
            has_error: true,
            kind: ffi::CppErrorKind::Unavailable,
            message,
            retry_after_ms: 0,
        },
    }
}

fn map_call_connection_state(state: CallConnectionState) -> ffi::CppCallConnectionState {
    match state {
        CallConnectionState::Disconnected => ffi::CppCallConnectionState::Disconnected,
        CallConnectionState::Connecting => ffi::CppCallConnectionState::Connecting,
        CallConnectionState::Connected => ffi::CppCallConnectionState::Connected,
        CallConnectionState::Reconnecting => ffi::CppCallConnectionState::Reconnecting,
        CallConnectionState::Failed => ffi::CppCallConnectionState::Failed,
    }
}

pub fn create_client(
    config: &ffi::CppEngineConfig,
    secure_store: UniquePtr<ffi::CppSecureStoreHost>,
) -> Result<Box<CppAlkemioClient>, DomainError> {
    init_tracing();

    let homeserver_url = Url::parse(config.homeserver_url.trim())
        .map_err(|e| DomainError::InvalidConfig(format!("invalid homeserver_url: {e}")))?;
    let graphql_url = Url::parse(config.graphql_url.trim())
        .map_err(|e| DomainError::InvalidConfig(format!("invalid graphql_url: {e}")))?;
    let oauth_redirect_uri = if config.oauth_redirect_uri.trim().is_empty() {
        Url::parse("http://127.0.0.1/callback")
            .map_err(|e| DomainError::InvalidConfig(format!("invalid default redirect_uri: {e}")))?
    } else {
        Url::parse(config.oauth_redirect_uri.trim())
            .map_err(|e| DomainError::InvalidConfig(format!("invalid oauth_redirect_uri: {e}")))?
    };

    let oidc = OidcConfig {
        client_id: config.oauth_client_id.clone(),
        redirect_uri: oauth_redirect_uri,
        ..OidcConfig::default()
    };

    let engine_config = EngineConfig::new(
        homeserver_url,
        graphql_url,
        config.server_name.clone(),
        PathBuf::from(&config.data_dir),
        oidc,
    );

    let store_bridge: Arc<dyn SecureStore> = Arc::new(CppSecureStoreBridge::new(secure_store)?);
    let rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .thread_name("alkemio-cpp-bridge")
        .build()
        .map_err(|e| DomainError::Protocol(format!("build tokio runtime: {e}")))?;

    let engine = Arc::new(MessengerEngine::new(engine_config, store_bridge)?);
    let events_rx = tokio::sync::Mutex::new(engine.subscribe());
    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let (call_media_tx, call_media_rx) = watch::channel(0u64);
    let call_media = Arc::new(CallMediaBackend::new());
    let media_tx_cb = call_media_tx.clone();
    call_media.set_change_listener(Some(Arc::new(move || {
        media_tx_cb.send_modify(|seq| *seq = seq.wrapping_add(1));
    })));

    Ok(Box::new(CppAlkemioClient {
        rt,
        engine,
        call_media,
        events_rx,
        call_media_rx: tokio::sync::Mutex::new(call_media_rx),
        _call_media_tx: call_media_tx,
        shutdown_tx,
        _shutdown_rx: shutdown_rx,
        next_loopback_id: AtomicU64::new(1),
        pending_loopback: Mutex::new(None),
        active_loopback_cancel: Mutex::new(None),
    }))
}

impl CppAlkemioClient {
    fn cancel_active_loopback_locked(&self) {
        if let Ok(mut pending) = self.pending_loopback.lock() {
            *pending = None;
        }
        if let Ok(mut cancel_guard) = self.active_loopback_cancel.lock()
            && let Some((_, tx)) = cancel_guard.take()
        {
            let _ = tx.send_replace(true);
        }
    }

    pub fn restore_session(&self) -> ffi::CppBoolResult {
        match self.rt.block_on(self.engine.restore_session()) {
            Ok(session) => ffi::CppBoolResult {
                value: session.is_some(),
                error: no_error(),
            },
            Err(err) => ffi::CppBoolResult {
                value: false,
                error: map_error(err),
            },
        }
    }

    pub fn begin_login(&self) -> ffi::CppLoginRequestResult {
        self.cancel_active_loopback_locked();
        match self.rt.block_on(self.engine.begin_login()) {
            Ok(req) => ffi::CppLoginRequestResult {
                request: ffi::CppLoginRequest {
                    authorize_url: req.authorize_url.to_string(),
                    state: req.state,
                    device_id: req.device_id.0,
                    redirect_uri: String::new(),
                },
                error: no_error(),
            },
            Err(err) => ffi::CppLoginRequestResult {
                request: empty_login_request(),
                error: map_error(err),
            },
        }
    }

    pub fn begin_loopback_login(&self) -> ffi::CppLoginRequestResult {
        self.cancel_active_loopback_locked();
        let res: DomainResult<(LoopbackCallbackServer, alkemio_auth::AuthorizationRequest)> =
            self.rt.block_on(async {
                let server = LoopbackCallbackServer::bind().await?;
                let redirect_uri = server.redirect_uri().clone();
                let req = self.engine.begin_login_with_redirect(redirect_uri).await?;
                Ok((server, req))
            });

        match res {
            Ok((server, req)) => {
                let redirect_uri = server.redirect_uri().to_string();
                let expected_state = req.state.clone();
                let attempt_id = self.next_loopback_id.fetch_add(1, Ordering::AcqRel);
                let (cancel_tx, cancel_rx) = watch::channel(false);
                if let Ok(mut guard) = self.active_loopback_cancel.lock() {
                    *guard = Some((attempt_id, cancel_tx));
                }
                if let Ok(mut guard) = self.pending_loopback.lock() {
                    *guard = Some(PendingLoopbackLogin {
                        attempt_id,
                        server,
                        expected_state,
                        cancel_rx,
                    });
                }
                ffi::CppLoginRequestResult {
                    request: ffi::CppLoginRequest {
                        authorize_url: req.authorize_url.to_string(),
                        state: req.state,
                        device_id: req.device_id.0,
                        redirect_uri,
                    },
                    error: no_error(),
                }
            }
            Err(err) => ffi::CppLoginRequestResult {
                request: empty_login_request(),
                error: map_error(err),
            },
        }
    }

    pub fn wait_and_complete_loopback_login(&self, timeout_ms: u64) -> ffi::CppUnitResult {
        let pending = match self.pending_loopback.lock() {
            Ok(mut guard) => guard.take(),
            Err(_) => {
                return ffi::CppUnitResult {
                    error: map_error(DomainError::Protocol("loopback lock poisoned".into())),
                };
            }
        };

        let Some(PendingLoopbackLogin {
            attempt_id,
            server,
            expected_state,
            cancel_rx,
        }) = pending
        else {
            return ffi::CppUnitResult {
                error: map_error(DomainError::Unauthenticated(
                    "no pending loopback login flow".into(),
                )),
            };
        };

        let timeout = Duration::from_millis(timeout_ms.max(1_000));
        let res: DomainResult<()> = self.rt.block_on(async {
            let cb = server
                .wait_for_callback_cancellable(&expected_state, timeout, cancel_rx)
                .await?;
            self.engine.complete_login(&cb.code, &cb.state).await?;
            Ok(())
        });

        if let Ok(mut cancel_guard) = self.active_loopback_cancel.lock()
            && cancel_guard
                .as_ref()
                .is_some_and(|(active_id, _)| *active_id == attempt_id)
        {
            *cancel_guard = None;
        }

        match res {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn cancel_login(&self) {
        self.cancel_active_loopback_locked();
        self.rt.block_on(self.engine.cancel_login());
    }

    pub fn complete_login(&self, code: &str, state: &str) -> ffi::CppUnitResult {
        match self.rt.block_on(self.engine.complete_login(code, state)) {
            Ok(_) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn logout(&self) -> ffi::CppUnitResult {
        self.cancel_active_loopback_locked();
        self.call_media.disconnect(&self.rt);
        match self.rt.block_on(self.engine.logout()) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn shutdown(&self) -> ffi::CppUnitResult {
        self.cancel_active_loopback_locked();
        let _ = self.shutdown_tx.send_replace(true);
        self.call_media.set_change_listener(None);
        self.call_media.disconnect(&self.rt);
        match self.rt.block_on(self.engine.shutdown()) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn start_sync(&self) -> ffi::CppUnitResult {
        match self.rt.block_on(self.engine.start_sync()) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn stop_sync(&self) {
        self.rt.block_on(self.engine.stop_sync());
    }

    /// Blocks up to `timeout_ms` waiting for the next `CoreEvent` burst (or immediate wakeup on
    /// `shutdown()`), then drains any additional immediately queued events up to 64 items.
    pub fn wait_next_events(&self, timeout_ms: u32) -> Vec<ffi::CppCoreEvent> {
        let mut shutdown_rx = self.shutdown_tx.subscribe();
        if *shutdown_rx.borrow() {
            return Vec::new();
        }
        let timeout = Duration::from_millis(u64::from(timeout_ms.max(1)));
        self.rt.block_on(async {
            let mut rx = self.events_rx.lock().await;
            let mut media_rx = self.call_media_rx.lock().await;
            let mut batch = Vec::new();

            if media_rx.has_changed().unwrap_or(false) {
                let _ = media_rx.borrow_and_update();
                batch.push(base_cpp_core_event(ffi::CppCoreEventKind::CallMediaChanged));
            }

            if batch.is_empty() {
                enum Wakeup {
                    Shutdown,
                    Core(Result<CoreEvent, RecvError>),
                    CallMedia,
                    TimedOut,
                }
                let wake = tokio::select! {
                    biased;
                    _ = async {
                        loop {
                            if *shutdown_rx.borrow() {
                                break;
                            }
                            if shutdown_rx.changed().await.is_err() {
                                break;
                            }
                        }
                    } => Wakeup::Shutdown,
                    res = media_rx.changed() => {
                        if res.is_ok() {
                            Wakeup::CallMedia
                        } else {
                            Wakeup::Shutdown
                        }
                    }
                    res = tokio::time::timeout(timeout, rx.recv()) => match res {
                        Ok(core_res) => Wakeup::Core(core_res),
                        Err(_) => Wakeup::TimedOut,
                    },
                };

                match wake {
                    Wakeup::Shutdown | Wakeup::TimedOut => return batch,
                    Wakeup::CallMedia => {
                        batch.push(base_cpp_core_event(ffi::CppCoreEventKind::CallMediaChanged));
                    }
                    Wakeup::Core(Ok(ev)) => {
                        if let Some(mapped) = map_core_event(ev) {
                            batch.push(mapped);
                        }
                    }
                    Wakeup::Core(Err(RecvError::Lagged(_))) => {}
                    Wakeup::Core(Err(RecvError::Closed)) => return batch,
                }
            }

            while batch.len() < 64 {
                match rx.try_recv() {
                    Ok(ev) => {
                        if let Some(mapped) = map_core_event(ev) {
                            batch.push(mapped);
                        }
                    }
                    Err(TryRecvError::Lagged(_)) => continue,
                    Err(TryRecvError::Empty) | Err(TryRecvError::Closed) => break,
                }
            }
            if batch.len() < 64 && media_rx.has_changed().unwrap_or(false) {
                let _ = media_rx.borrow_and_update();
                batch.push(base_cpp_core_event(ffi::CppCoreEventKind::CallMediaChanged));
            }
            batch
        })
    }

    pub fn cached_conversations(
        &self,
        filter: ffi::CppChatFilterKind,
        include_archived: bool,
    ) -> ffi::CppRoomsResult {
        let (domain_filter, filter_only_archived) = map_chat_filter(filter);
        let include = include_archived || filter_only_archived;
        match self.engine.cached_conversations(&domain_filter, include) {
            Ok(rooms) => {
                let filtered = if filter_only_archived {
                    rooms
                        .into_iter()
                        .filter(|r| r.is_archived)
                        .map(map_room_summary)
                        .collect()
                } else {
                    rooms.into_iter().map(map_room_summary).collect()
                };
                ffi::CppRoomsResult {
                    rooms: filtered,
                    error: no_error(),
                }
            }
            Err(err) => ffi::CppRoomsResult {
                rooms: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn cached_conversations_in_folder(
        &self,
        folder_id: &str,
        include_archived: bool,
    ) -> ffi::CppRoomsResult {
        let filter = ChatFilter::Folder {
            id: ChatFolderId(folder_id.trim().to_string()),
        };
        match self.engine.cached_conversations(&filter, include_archived) {
            Ok(rooms) => ffi::CppRoomsResult {
                rooms: rooms.into_iter().map(map_room_summary).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppRoomsResult {
                rooms: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn badge_summary(&self) -> ffi::CppBadgeSummaryResult {
        match self.engine.badge_summary() {
            Ok(badge) => ffi::CppBadgeSummaryResult {
                badge: map_badge_summary(badge),
                error: no_error(),
            },
            Err(err) => ffi::CppBadgeSummaryResult {
                badge: ffi::CppBadgeSummary {
                    unread_chats: 0,
                    unread_messages: 0,
                    mentions: 0,
                },
                error: map_error(err),
            },
        }
    }

    pub fn list_chat_folders(&self) -> ffi::CppChatFoldersResult {
        match self.engine.list_chat_folders() {
            Ok(folders) => ffi::CppChatFoldersResult {
                folders: folders.into_iter().map(map_chat_folder_summary).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppChatFoldersResult {
                folders: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn quick_switcher_search(&self, query: &str, limit: u32) -> ffi::CppQuickSwitcherResult {
        match self.engine.quick_switcher_search(query, limit as usize) {
            Ok(items) => ffi::CppQuickSwitcherResult {
                items: items.into_iter().map(map_quick_switcher_item).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppQuickSwitcherResult {
                items: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn create_chat_folder(
        &self,
        title: &str,
        icon_emoji: &str,
        room_ids: &[String],
    ) -> ffi::CppChatFolderResult {
        let mut parsed_rooms = Vec::with_capacity(room_ids.len());
        for raw in room_ids {
            match parse_uuid(raw, "room_id") {
                Ok(u) => parsed_rooms.push(RoomId(u)),
                Err(err) => {
                    return ffi::CppChatFolderResult {
                        folder: empty_chat_folder(),
                        error: map_error(err),
                    };
                }
            }
        }
        let icon_opt = if icon_emoji.trim().is_empty() {
            None
        } else {
            Some(icon_emoji.trim().to_string())
        };
        match self.rt.block_on(self.engine.create_chat_folder(
            title.to_string(),
            icon_opt,
            parsed_rooms,
        )) {
            Ok(folder) => ffi::CppChatFolderResult {
                folder: map_chat_folder(folder),
                error: no_error(),
            },
            Err(err) => ffi::CppChatFolderResult {
                folder: empty_chat_folder(),
                error: map_error(err),
            },
        }
    }

    pub fn update_chat_folder(
        &self,
        patch: &ffi::CppUpdateChatFolderPatch,
    ) -> ffi::CppChatFolderResult {
        let title_patch = if patch.update_title {
            Some(patch.title.clone())
        } else {
            None
        };
        let icon_patch = if patch.update_icon {
            let trimmed = patch.icon_emoji.trim();
            Some(if trimmed.is_empty() {
                None
            } else {
                Some(trimmed.to_string())
            })
        } else {
            None
        };
        let hidden_patch = if patch.update_hidden {
            Some(patch.is_hidden)
        } else {
            None
        };
        let unread_patch = if patch.update_shows_unread {
            Some(patch.shows_unread_count)
        } else {
            None
        };
        match self.rt.block_on(self.engine.update_chat_folder(
            ChatFolderId(patch.folder_id.trim().to_string()),
            title_patch,
            icon_patch,
            hidden_patch,
            unread_patch,
        )) {
            Ok(folder) => ffi::CppChatFolderResult {
                folder: map_chat_folder(folder),
                error: no_error(),
            },
            Err(err) => ffi::CppChatFolderResult {
                folder: empty_chat_folder(),
                error: map_error(err),
            },
        }
    }

    pub fn delete_chat_folder(&self, folder_id: &str) -> ffi::CppUnitResult {
        match self.rt.block_on(
            self.engine
                .delete_chat_folder(ChatFolderId(folder_id.trim().to_string())),
        ) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn reorder_chat_folders(&self, ordered_ids: &[String]) -> ffi::CppUnitResult {
        let ids = ordered_ids
            .iter()
            .map(|s| ChatFolderId(s.trim().to_string()))
            .collect();
        match self.rt.block_on(self.engine.reorder_chat_folders(ids)) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_chat_folder_membership(
        &self,
        folder_id: &str,
        room_id: &str,
        is_member: bool,
    ) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.set_chat_folder_membership(
            ChatFolderId(folder_id.trim().to_string()),
            room_uuid,
            is_member,
        )) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn mark_folder_read(&self, folder_id: &str) -> ffi::CppU32Result {
        match self.rt.block_on(
            self.engine
                .mark_folder_read(ChatFolderId(folder_id.trim().to_string())),
        ) {
            Ok(count) => ffi::CppU32Result {
                value: count,
                error: no_error(),
            },
            Err(err) => ffi::CppU32Result {
                value: 0,
                error: map_error(err),
            },
        }
    }

    pub fn cached_actor_presence(&self) -> ffi::CppActorPresenceListResult {
        match self.engine.cached_actor_presence() {
            Ok(map) => {
                let mut entries: Vec<ffi::CppActorPresence> = map
                    .into_iter()
                    .map(|(actor_id, presence)| ffi::CppActorPresence {
                        actor_id: actor_id.0.to_string(),
                        presence: map_presence(presence),
                    })
                    .collect();
                entries.sort_by(|a, b| a.actor_id.cmp(&b.actor_id));
                ffi::CppActorPresenceListResult {
                    entries,
                    error: no_error(),
                }
            }
            Err(err) => ffi::CppActorPresenceListResult {
                entries: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn refresh_actor_presence(&self, actor_id: &str) -> ffi::CppOptionalPresenceResult {
        let actor_uuid = match parse_uuid(actor_id, "actor_id") {
            Ok(u) => ActorId(u),
            Err(err) => {
                return ffi::CppOptionalPresenceResult {
                    has_value: false,
                    value: ffi::CppPresenceState::Offline,
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.refresh_actor_presence(actor_uuid))
        {
            Ok(Some(state)) => ffi::CppOptionalPresenceResult {
                has_value: true,
                value: map_presence(state),
                error: no_error(),
            },
            Ok(None) => ffi::CppOptionalPresenceResult {
                has_value: false,
                value: ffi::CppPresenceState::Offline,
                error: no_error(),
            },
            Err(err) => ffi::CppOptionalPresenceResult {
                has_value: false,
                value: ffi::CppPresenceState::Offline,
                error: map_error(err),
            },
        }
    }

    pub fn set_presence(
        &self,
        state: ffi::CppPresenceState,
        status_msg: &str,
    ) -> ffi::CppUnitResult {
        let msg = if status_msg.trim().is_empty() {
            None
        } else {
            Some(status_msg.trim())
        };
        match self
            .rt
            .block_on(self.engine.set_presence(unmap_presence(state), msg))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn cached_timeline(&self, room_id: &str, limit: u32) -> ffi::CppTimelineResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppTimelineResult {
                    items: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        match self.engine.cached_timeline(room_uuid, None, limit as usize) {
            Ok(items) => ffi::CppTimelineResult {
                items: map_timeline_items_with_presentation(items),
                error: no_error(),
            },
            Err(err) => ffi::CppTimelineResult {
                items: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn cached_thread(
        &self,
        room_id: &str,
        thread_root_id: &str,
        limit: u32,
    ) -> ffi::CppTimelineResult {
        let parsed = (|| -> DomainResult<(RoomId, MessageId)> {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                MessageId(parse_uuid(thread_root_id, "thread_root_id")?),
            ))
        })();
        let (room_uuid, root_uuid) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppTimelineResult {
                    items: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        match self
            .engine
            .cached_thread(room_uuid, root_uuid, limit as usize)
        {
            Ok(items) => ffi::CppTimelineResult {
                items: map_timeline_items_with_presentation(items),
                error: no_error(),
            },
            Err(err) => ffi::CppTimelineResult {
                items: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn fetch_thread_replies(
        &self,
        room_id: &str,
        thread_root_id: &str,
        from_token: &str,
        limit: u32,
    ) -> ffi::CppHistoryPageResult {
        let parsed = (|| -> DomainResult<(RoomId, MessageId)> {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                MessageId(parse_uuid(thread_root_id, "thread_root_id")?),
            ))
        })();
        let (room_uuid, root_uuid) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppHistoryPageResult {
                    items: Vec::new(),
                    next_batch: String::new(),
                    error: map_error(err),
                };
            }
        };
        let token = (!from_token.trim().is_empty()).then_some(from_token);
        match self.rt.block_on(
            self.engine
                .fetch_thread_replies(room_uuid, root_uuid, token, limit),
        ) {
            Ok(page) => ffi::CppHistoryPageResult {
                items: map_timeline_items_with_presentation(page.items),
                next_batch: page.next_batch.unwrap_or_default(),
                error: no_error(),
            },
            Err(err) => ffi::CppHistoryPageResult {
                items: Vec::new(),
                next_batch: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn list_members(&self, room_id: &str) -> ffi::CppMembersResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppMembersResult {
                    members: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.list_members(room_uuid)) {
            Ok(members) => ffi::CppMembersResult {
                members: members.into_iter().map(map_room_member).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppMembersResult {
                members: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn list_message_reactions(
        &self,
        room_id: &str,
        target_event_id: &str,
    ) -> ffi::CppReactionSendersResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppReactionSendersResult {
                    senders: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        let target_uuid = match parse_uuid(target_event_id, "target_event_id") {
            Ok(u) => MessageId(u),
            Err(err) => {
                return ffi::CppReactionSendersResult {
                    senders: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.list_message_reactions(room_uuid, target_uuid))
        {
            Ok(senders) => ffi::CppReactionSendersResult {
                senders: senders.into_iter().map(map_reaction_sender).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppReactionSendersResult {
                senders: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn list_message_readers(
        &self,
        room_id: &str,
        message_id: &str,
    ) -> ffi::CppMessageReadersResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppMessageReadersResult {
                    readers: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        let msg_uuid = match parse_uuid(message_id, "message_id") {
            Ok(u) => MessageId(u),
            Err(err) => {
                return ffi::CppMessageReadersResult {
                    readers: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        match self.engine.list_message_readers(room_uuid, msg_uuid) {
            Ok(readers) => ffi::CppMessageReadersResult {
                readers: readers.into_iter().map(map_message_reader).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppMessageReadersResult {
                readers: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn send_text_message(
        &self,
        room_id: &str,
        body_plain: &str,
        reply_to_id: &str,
        thread_root_id: &str,
    ) -> ffi::CppStringResult {
        let parsed: DomainResult<(RoomId, Option<MessageId>, Option<MessageId>)> = (|| {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                parse_optional_message_id(reply_to_id, "reply_to_id")?,
                parse_optional_message_id(thread_root_id, "thread_root_id")?,
            ))
        })();
        let (room_uuid, reply_to, thread_root) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };

        match self.rt.block_on(self.engine.enqueue_text_message(
            room_uuid,
            plain_message_body(body_plain),
            reply_to,
            thread_root,
        )) {
            Ok(outbox_item) => ffi::CppStringResult {
                value: outbox_item.txn_id.to_string(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn edit_message(
        &self,
        room_id: &str,
        target_event_id: &str,
        new_body_plain: &str,
    ) -> ffi::CppUnitResult {
        let parsed: DomainResult<(RoomId, MessageId)> = (|| {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                MessageId(parse_uuid(target_event_id, "target_event_id")?),
            ))
        })();
        let (room_uuid, target_uuid) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.edit_message(
            room_uuid,
            target_uuid,
            plain_message_body(new_body_plain),
        )) {
            Ok(_) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn redact_message(
        &self,
        room_id: &str,
        target_event_id: &str,
        reason: &str,
    ) -> ffi::CppUnitResult {
        let parsed: DomainResult<(RoomId, MessageId)> = (|| {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                MessageId(parse_uuid(target_event_id, "target_event_id")?),
            ))
        })();
        let (room_uuid, target_uuid) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let reason_opt = if reason.trim().is_empty() {
            None
        } else {
            Some(reason.trim())
        };
        match self.rt.block_on(
            self.engine
                .redact_message(room_uuid, target_uuid, reason_opt),
        ) {
            Ok(_) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn toggle_reaction(
        &self,
        room_id: &str,
        target_event_id: &str,
        emoji_key: &str,
    ) -> ffi::CppBoolResult {
        let parsed: DomainResult<(RoomId, MessageId)> = (|| {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                MessageId(parse_uuid(target_event_id, "target_event_id")?),
            ))
        })();
        let (room_uuid, target_uuid) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppBoolResult {
                    value: false,
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(
            self.engine
                .toggle_reaction(room_uuid, target_uuid, emoji_key),
        ) {
            Ok(added) => ffi::CppBoolResult {
                value: added,
                error: no_error(),
            },
            Err(err) => ffi::CppBoolResult {
                value: false,
                error: map_error(err),
            },
        }
    }

    pub fn fetch_room_history(
        &self,
        room_id: &str,
        from_token: &str,
        limit: u32,
    ) -> ffi::CppHistoryPageResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppHistoryPageResult {
                    items: Vec::new(),
                    next_batch: String::new(),
                    error: map_error(err),
                };
            }
        };
        let from_opt = if from_token.trim().is_empty() {
            None
        } else {
            Some(from_token.trim())
        };
        match self
            .rt
            .block_on(self.engine.fetch_room_history(room_uuid, from_opt, limit))
        {
            Ok(page) => ffi::CppHistoryPageResult {
                items: page.items.into_iter().map(map_timeline_item).collect(),
                next_batch: page.next_batch.unwrap_or_default(),
                error: no_error(),
            },
            Err(err) => ffi::CppHistoryPageResult {
                items: Vec::new(),
                next_batch: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn mark_room_as_read(&self, room_id: &str) -> ffi::CppBoolResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppBoolResult {
                    value: false,
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.mark_room_as_read(room_uuid)) {
            Ok(marked) => ffi::CppBoolResult {
                value: marked,
                error: no_error(),
            },
            Err(err) => ffi::CppBoolResult {
                value: false,
                error: map_error(err),
            },
        }
    }

    pub fn mark_read(
        &self,
        room_id: &str,
        event_id: &str,
        is_private: bool,
        thread_root_id: ffi::CppOptionalString,
    ) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let event_uuid = match parse_uuid(event_id, "event_id") {
            Ok(u) => MessageId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let thread_root = if thread_root_id.has_value {
            match parse_uuid(&thread_root_id.value, "thread_root_id") {
                Ok(u) => Some(MessageId(u)),
                Err(err) => {
                    return ffi::CppUnitResult {
                        error: map_error(err),
                    };
                }
            }
        } else {
            None
        };
        match self.rt.block_on(self.engine.mark_read(
            room_uuid,
            event_uuid,
            is_private,
            thread_root,
        )) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_room_muted(&self, room_id: &str, muted: bool) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.set_room_muted(room_uuid, muted))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_room_pinned(&self, room_id: &str, pinned: bool) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.set_room_pinned(room_uuid, pinned))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_room_archived(&self, room_id: &str, archived: bool) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.set_room_archived(room_uuid, archived))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_room_marked_unread(&self, room_id: &str, marked_unread: bool) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.set_room_marked_unread(room_uuid, marked_unread))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn open_or_create_direct(&self, peer_actor_id: &str) -> ffi::CppStringResult {
        let peer_uuid = match parse_uuid(peer_actor_id, "peer_actor_id") {
            Ok(u) => ActorId(u),
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.open_or_create_direct(peer_uuid))
        {
            Ok(room_id) => ffi::CppStringResult {
                value: room_id.0.to_string(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn create_group(
        &self,
        title: &str,
        topic: &str,
        invite_actor_ids: &[String],
    ) -> ffi::CppStringResult {
        let mut invites = Vec::with_capacity(invite_actor_ids.len());
        for raw in invite_actor_ids {
            match parse_uuid(raw, "invite_actor_id") {
                Ok(u) => invites.push(ActorId(u)),
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(err),
                    };
                }
            }
        }
        let title_opt = if title.trim().is_empty() {
            None
        } else {
            Some(title.trim())
        };
        let topic_opt = if topic.trim().is_empty() {
            None
        } else {
            Some(topic.trim())
        };
        match self.rt.block_on(
            self.engine
                .create_group(title_opt, topic_opt, &invites, None),
        ) {
            Ok(room_id) => ffi::CppStringResult {
                value: room_id.0.to_string(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn search_users(&self, query: &str, limit: u32) -> ffi::CppUsersResult {
        match self.rt.block_on(self.engine.search_users(query, limit)) {
            Ok(users) => ffi::CppUsersResult {
                users: users.into_iter().map(map_user_entry).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppUsersResult {
                users: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn fetch_media_path(&self, mxc_uri: &str) -> ffi::CppStringResult {
        match self.rt.block_on(
            self.engine
                .fetch_media_path(mxc_uri, MediaVariant::Original),
        ) {
            Ok(path) => ffi::CppStringResult {
                value: path.to_string_lossy().into_owned(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn save_draft(
        &self,
        room_id: &str,
        body_plain: &str,
        reply_to_id: &str,
    ) -> ffi::CppUnitResult {
        let parsed: DomainResult<(RoomId, Option<MessageId>)> = (|| {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                parse_optional_message_id(reply_to_id, "reply_to_id")?,
            ))
        })();
        let (room_uuid, reply_to) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let draft = Draft {
            room_id: room_uuid,
            text: body_plain.to_string(),
            reply_to_message_id: reply_to,
            thread_root_id: None,
            editing_message_id: None,
            updated_at_ms: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map(|d| d.as_millis() as i64)
                .unwrap_or(0),
        };
        match self.engine.save_draft(&draft) {
            Ok(_) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn clear_draft(&self, room_id: &str) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.engine.clear_draft(room_uuid) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_typing(&self, room_id: &str, typing: bool) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.set_typing(room_uuid, typing)) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn app_preferences(&self) -> ffi::CppAppPreferencesResult {
        match self.engine.app_preferences() {
            Ok(prefs) => ffi::CppAppPreferencesResult {
                preferences: map_app_preferences(prefs),
                error: no_error(),
            },
            Err(err) => ffi::CppAppPreferencesResult {
                preferences: map_app_preferences(AppPreferences::default()),
                error: map_error(err),
            },
        }
    }

    pub fn update_app_preferences(
        &self,
        preferences: &ffi::CppAppPreferences,
    ) -> ffi::CppAppPreferencesResult {
        let domain_prefs = unmap_app_preferences(preferences);
        match self
            .rt
            .block_on(self.engine.update_app_preferences(domain_prefs))
        {
            Ok(saved) => ffi::CppAppPreferencesResult {
                preferences: map_app_preferences(saved),
                error: no_error(),
            },
            Err(err) => ffi::CppAppPreferencesResult {
                preferences: map_app_preferences(AppPreferences::default()),
                error: map_error(err),
            },
        }
    }

    pub fn effective_badge_count(&self) -> ffi::CppU32Result {
        match self.engine.effective_badge_count() {
            Ok(count) => ffi::CppU32Result {
                value: count,
                error: no_error(),
            },
            Err(err) => ffi::CppU32Result {
                value: 0,
                error: map_error(err),
            },
        }
    }

    pub fn top_reaction_emojis(&self, limit: u32) -> ffi::CppStringListResult {
        match self.engine.top_reaction_emojis(limit) {
            Ok(values) => ffi::CppStringListResult {
                values,
                error: no_error(),
            },
            Err(err) => ffi::CppStringListResult {
                values: Vec::new(),
                error: map_error(err),
            },
        }
    }

    pub fn list_alkemio_notifications(
        &self,
        first: u32,
        after: &str,
    ) -> ffi::CppAlkemioNotificationsPageResult {
        let after_opt = if after.trim().is_empty() {
            None
        } else {
            Some(after.trim())
        };
        match self
            .rt
            .block_on(self.engine.list_alkemio_notifications(first, after_opt))
        {
            Ok(page) => ffi::CppAlkemioNotificationsPageResult {
                page: map_alkemio_notifications_page(page),
                error: no_error(),
            },
            Err(err) => ffi::CppAlkemioNotificationsPageResult {
                page: empty_notifications_page(),
                error: map_error(err),
            },
        }
    }

    pub fn mark_alkemio_notifications_read(&self, ids: &[String]) -> ffi::CppU32Result {
        self.mark_alkemio_notifications_state(ids, true)
    }

    pub fn mark_alkemio_notifications_unread(&self, ids: &[String]) -> ffi::CppU32Result {
        self.mark_alkemio_notifications_state(ids, false)
    }

    fn mark_alkemio_notifications_state(&self, ids: &[String], read: bool) -> ffi::CppU32Result {
        let mut parsed = Vec::with_capacity(ids.len());
        for raw in ids {
            match parse_uuid(raw, "notification_id") {
                Ok(u) => parsed.push(u),
                Err(err) => {
                    return ffi::CppU32Result {
                        value: 0,
                        error: map_error(err),
                    };
                }
            }
        }
        let outcome = if read {
            self.rt
                .block_on(self.engine.mark_alkemio_notifications_read(&parsed))
        } else {
            self.rt
                .block_on(self.engine.mark_alkemio_notifications_unread(&parsed))
        };
        match outcome {
            Ok(unread_remaining) => ffi::CppU32Result {
                value: unread_remaining,
                error: no_error(),
            },
            Err(err) => ffi::CppU32Result {
                value: 0,
                error: map_error(err),
            },
        }
    }

    pub fn get_actor_profile(&self, actor_id: &str) -> ffi::CppActorProfileResult {
        let actor_uuid = match parse_uuid(actor_id, "actor_id") {
            Ok(u) => ActorId(u),
            Err(err) => {
                return ffi::CppActorProfileResult {
                    profile: empty_actor_profile(),
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.actor_profile(actor_uuid)) {
            Ok(profile) => ffi::CppActorProfileResult {
                profile: map_actor_profile(profile),
                error: no_error(),
            },
            Err(err) => ffi::CppActorProfileResult {
                profile: empty_actor_profile(),
                error: map_error(err),
            },
        }
    }

    pub fn get_my_profile(&self) -> ffi::CppActorProfileResult {
        match self.rt.block_on(self.engine.my_profile()) {
            Ok(profile) => ffi::CppActorProfileResult {
                profile: map_actor_profile(profile),
                error: no_error(),
            },
            Err(err) => ffi::CppActorProfileResult {
                profile: empty_actor_profile(),
                error: map_error(err),
            },
        }
    }

    pub fn update_my_profile(
        &self,
        input: &ffi::CppUpdateActorProfileInput,
    ) -> ffi::CppActorProfileResult {
        let domain_input = UpdateActorProfileInput {
            display_name: input
                .update_display_name
                .then(|| input.display_name.clone()),
            tagline: input.update_tagline.then(|| input.tagline.clone()),
            description: input.update_description.then(|| input.description.clone()),
            handle: input.update_handle.then(|| input.handle.clone()),
            first_name: input.update_first_name.then(|| input.first_name.clone()),
            last_name: input.update_last_name.then(|| input.last_name.clone()),
            phone: input.update_phone.then(|| input.phone.clone()),
        };
        match self
            .rt
            .block_on(self.engine.update_my_profile(domain_input))
        {
            Ok(profile) => ffi::CppActorProfileResult {
                profile: map_actor_profile(profile),
                error: no_error(),
            },
            Err(err) => ffi::CppActorProfileResult {
                profile: empty_actor_profile(),
                error: map_error(err),
            },
        }
    }

    pub fn upload_my_avatar(
        &self,
        bytes: &[u8],
        mime_type: &str,
        filename: &str,
        aspect_ratio: f64,
    ) -> ffi::CppActorProfileResult {
        let aspect = (aspect_ratio.is_finite() && aspect_ratio > 0.0).then_some(aspect_ratio);
        match self.rt.block_on(self.engine.upload_my_avatar(
            bytes.to_vec(),
            mime_type,
            filename,
            aspect,
        )) {
            Ok(profile) => ffi::CppActorProfileResult {
                profile: map_actor_profile(profile),
                error: no_error(),
            },
            Err(err) => ffi::CppActorProfileResult {
                profile: empty_actor_profile(),
                error: map_error(err),
            },
        }
    }

    pub fn remove_my_avatar(&self) -> ffi::CppActorProfileResult {
        match self.rt.block_on(self.engine.remove_my_avatar()) {
            Ok(profile) => ffi::CppActorProfileResult {
                profile: map_actor_profile(profile),
                error: no_error(),
            },
            Err(err) => ffi::CppActorProfileResult {
                profile: empty_actor_profile(),
                error: map_error(err),
            },
        }
    }

    pub fn get_account_privacy_settings(&self) -> ffi::CppAccountPrivacySettingsResult {
        match self.rt.block_on(self.engine.account_privacy_settings()) {
            Ok(settings) => ffi::CppAccountPrivacySettingsResult {
                settings: map_account_privacy_settings(settings),
                error: no_error(),
            },
            Err(err) => ffi::CppAccountPrivacySettingsResult {
                settings: map_account_privacy_settings(AccountPrivacySettings::default()),
                error: map_error(err),
            },
        }
    }

    pub fn update_account_privacy_settings(
        &self,
        settings: &ffi::CppAccountPrivacySettings,
    ) -> ffi::CppAccountPrivacySettingsResult {
        let domain_settings = unmap_account_privacy_settings(settings);
        match self
            .rt
            .block_on(self.engine.update_account_privacy_settings(domain_settings))
        {
            Ok(saved) => ffi::CppAccountPrivacySettingsResult {
                settings: map_account_privacy_settings(saved),
                error: no_error(),
            },
            Err(err) => ffi::CppAccountPrivacySettingsResult {
                settings: map_account_privacy_settings(AccountPrivacySettings::default()),
                error: map_error(err),
            },
        }
    }

    pub fn room_shared_content_counts(&self, room_id: &str) -> ffi::CppSharedContentCountsResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppSharedContentCountsResult {
                    counts: map_shared_content_counts(SharedContentCounts::default()),
                    error: map_error(err),
                };
            }
        };
        match self.engine.room_shared_content_counts(room_uuid) {
            Ok(counts) => ffi::CppSharedContentCountsResult {
                counts: map_shared_content_counts(counts),
                error: no_error(),
            },
            Err(err) => ffi::CppSharedContentCountsResult {
                counts: map_shared_content_counts(SharedContentCounts::default()),
                error: map_error(err),
            },
        }
    }

    pub fn list_room_shared_content(
        &self,
        room_id: &str,
        kind: ffi::CppSharedContentKind,
        has_before_ts: bool,
        before_ts_ms: i64,
        limit: u32,
    ) -> ffi::CppSharedContentResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppSharedContentResult {
                    items: Vec::new(),
                    error: map_error(err),
                };
            }
        };
        let domain_kind = match kind {
            ffi::CppSharedContentKind::Files => SharedContentKind::Files,
            ffi::CppSharedContentKind::Links => SharedContentKind::Links,
            _ => SharedContentKind::Media,
        };
        let before = has_before_ts.then_some(before_ts_ms);
        match self
            .engine
            .list_room_shared_content(room_uuid, domain_kind, before, limit as usize)
        {
            Ok(items) => ffi::CppSharedContentResult {
                items: items.into_iter().map(map_shared_content_item).collect(),
                error: no_error(),
            },
            Err(err) => ffi::CppSharedContentResult {
                items: Vec::new(),
                error: map_error(err),
            },
        }
    }

    // ---- WP-M6: MatrixRTC Call Signaling ----

    pub fn join_call(&self, room_id: &str, call_id: &str) -> ffi::CppLiveKitJoinResult {
        let empty = ffi::CppLiveKitJoin {
            room_id: String::new(),
            call_id: String::new(),
            livekit_url: String::new(),
            jwt: String::new(),
            member_event_id: String::new(),
            join_token: String::new(),
        };
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppLiveKitJoinResult {
                    join: empty,
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.join_call(room_uuid, call_id)) {
            Ok(creds) => ffi::CppLiveKitJoinResult {
                join: ffi::CppLiveKitJoin {
                    room_id: creds.room_id.0.to_string(),
                    call_id: creds.call_id,
                    livekit_url: creds.livekit_url,
                    jwt: creds.jwt,
                    member_event_id: creds.member_event_id.unwrap_or_default(),
                    join_token: creds.join_token,
                },
                error: no_error(),
            },
            Err(err) => ffi::CppLiveKitJoinResult {
                join: empty,
                error: map_error(err),
            },
        }
    }

    pub fn leave_call(&self, room_id: &str) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.leave_call(room_uuid)) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn leave_call_attempt(&self, room_id: &str, join_token: &str) -> ffi::CppUnitResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.leave_call_attempt(room_uuid, join_token))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn send_call_notify(
        &self,
        room_id: &str,
        call_id: &str,
        join_token: &str,
        is_video: bool,
    ) -> ffi::CppStringResult {
        let room_uuid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(
            self.engine
                .send_call_notify(room_uuid, call_id, join_token, is_video),
        ) {
            Ok(msg_id) => ffi::CppStringResult {
                value: msg_id.0.to_string(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn decline_call(
        &self,
        room_id: &str,
        notification_event_id: &str,
        call_id: &str,
    ) -> ffi::CppStringResult {
        let parsed = (|| -> DomainResult<(RoomId, MessageId)> {
            Ok((
                RoomId(parse_uuid(room_id, "room_id")?),
                MessageId(parse_uuid(notification_event_id, "notification_event_id")?),
            ))
        })();
        let (room_uuid, notif_uuid) = match parsed {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let call_opt = (!call_id.trim().is_empty()).then_some(call_id.trim());
        match self
            .rt
            .block_on(self.engine.decline_call(room_uuid, notif_uuid, call_opt))
        {
            Ok(msg_id) => ffi::CppStringResult {
                value: msg_id.0.to_string(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    // ---- WP-M6: LiveKit WebRTC Media Transport (`alkemio-calls`) ----

    pub fn call_media_connect(
        &self,
        livekit_url: &str,
        jwt: &str,
        own_display_name: &str,
        enable_mic: bool,
        enable_camera: bool,
    ) -> ffi::CppUnitResult {
        match self.call_media.connect(
            &self.rt,
            livekit_url,
            jwt,
            own_display_name,
            enable_mic,
            enable_camera,
        ) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_disconnect(&self) -> ffi::CppUnitResult {
        self.call_media.disconnect(&self.rt);
        ffi::CppUnitResult { error: no_error() }
    }

    pub fn call_media_set_mic_enabled(&self, enabled: bool) -> ffi::CppUnitResult {
        match self.call_media.set_mic_enabled(&self.rt, enabled) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_set_camera_enabled(&self, enabled: bool) -> ffi::CppUnitResult {
        match self.call_media.set_camera_enabled(&self.rt, enabled) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_push_camera_frame_rgba(
        &self,
        width: u32,
        height: u32,
        stride: u32,
        rgba: &[u8],
    ) -> ffi::CppUnitResult {
        match self
            .call_media
            .push_camera_frame_rgba(&self.rt, width, height, stride, rgba)
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_start_screen_share(
        &self,
        width: u32,
        height: u32,
        target_fps: u32,
    ) -> ffi::CppUnitResult {
        match self
            .call_media
            .start_screen_share(&self.rt, width, height, target_fps)
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_push_screen_frame_rgba(
        &self,
        width: u32,
        height: u32,
        stride: u32,
        rgba: &[u8],
    ) -> ffi::CppUnitResult {
        match self
            .call_media
            .push_screen_frame_rgba(&self.rt, width, height, stride, rgba)
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_stop_screen_share(&self) -> ffi::CppUnitResult {
        match self.call_media.stop_screen_share(&self.rt) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_audio_devices(&self) -> ffi::CppCallAudioDevicesResult {
        let (inputs, outputs) = self.call_media.list_audio_devices(&self.rt);
        ffi::CppCallAudioDevicesResult {
            inputs: inputs
                .into_iter()
                .map(|d| ffi::CppCallAudioDevice {
                    id: d.id,
                    name: d.name,
                    is_default: d.is_default,
                })
                .collect(),
            outputs: outputs
                .into_iter()
                .map(|d| ffi::CppCallAudioDevice {
                    id: d.id,
                    name: d.name,
                    is_default: d.is_default,
                })
                .collect(),
            error: no_error(),
        }
    }

    pub fn call_media_set_audio_input(&self, device_id: &str) -> ffi::CppUnitResult {
        match self.call_media.set_audio_input(&self.rt, device_id) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_set_audio_output(&self, device_id: &str) -> ffi::CppUnitResult {
        match self.call_media.set_audio_output(&self.rt, device_id) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_call_media_error(err),
            },
        }
    }

    pub fn call_media_snapshot(&self) -> ffi::CppCallMediaSnapshot {
        let snap = self.call_media.snapshot();
        ffi::CppCallMediaSnapshot {
            connection_state: map_call_connection_state(snap.connection_state),
            error_message: snap.error_message.unwrap_or_default(),
            is_mic_enabled: snap.is_mic_enabled,
            is_camera_enabled: snap.is_camera_enabled,
            is_screen_sharing: snap.is_screen_sharing,
            participants: snap
                .participants
                .into_iter()
                .map(|p| ffi::CppCallMediaParticipant {
                    id: p.id,
                    identity: p.identity,
                    display_name: p.display_name,
                    avatar_monogram: p.avatar_monogram,
                    avatar_color_index: p.avatar_color_index,
                    is_local: p.is_local,
                    is_speaking: p.is_speaking,
                    is_muted: p.is_muted,
                    has_camera: p.has_camera,
                    has_screen_share: p.has_screen_share,
                })
                .collect(),
        }
    }

    pub fn call_media_poll_video_frames(&self) -> Vec<ffi::CppCallVideoFrame> {
        self.call_media
            .drain_video_frames()
            .into_iter()
            .map(|f| ffi::CppCallVideoFrame {
                participant_id: f.participant_id,
                is_screen_share: f.is_screen_share,
                width: f.width,
                height: f.height,
                stride: f.stride,
                rgba: f.rgba,
            })
            .collect()
    }

    // -------------------------------------------------------------------------
    // WP-M7: Spaces Lens, on-demand RoomInterest, comment deep-link & WOPI
    // -------------------------------------------------------------------------

    pub fn acquire_room_interest(
        &self,
        room_id: &str,
        kind: ffi::CppRoomKind,
    ) -> ffi::CppU64Result {
        let rid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppU64Result {
                    value: 0,
                    error: map_error(err),
                };
            }
        };
        let domain_kind = match try_unmap_room_kind(kind) {
            Ok(k) => k,
            Err(err) => {
                return ffi::CppU64Result {
                    value: 0,
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.acquire_room_interest(rid, domain_kind))
        {
            Ok(lease) => ffi::CppU64Result {
                value: lease,
                error: no_error(),
            },
            Err(err) => ffi::CppU64Result {
                value: 0,
                error: map_error(err),
            },
        }
    }

    pub fn release_room_interest(&self, lease_id: u64) -> ffi::CppUnitResult {
        match self
            .rt
            .block_on(self.engine.release_room_interest(lease_id))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn set_room_interest_slot(
        &self,
        slot: &str,
        room_id: &str,
        kind: ffi::CppRoomKind,
    ) -> ffi::CppUnitResult {
        let parsed_room = if room_id.trim().is_empty() {
            None
        } else {
            match parse_uuid(room_id, "room_id") {
                Ok(u) => Some(RoomId(u)),
                Err(err) => {
                    return ffi::CppUnitResult {
                        error: map_error(err),
                    };
                }
            }
        };
        let domain_kind = match try_unmap_room_kind(kind) {
            Ok(k) => k,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(
            self.engine
                .set_room_interest_slot(slot, parsed_room, domain_kind),
        ) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn clear_all_room_interest_slots(&self) -> ffi::CppUnitResult {
        match self
            .rt
            .block_on(self.engine.clear_all_room_interest_slots())
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn fetch_room_message_context(
        &self,
        room_id: &str,
        event_id: &str,
        limit: u32,
    ) -> ffi::CppRoomMessageContextPageResult {
        let rid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppRoomMessageContextPageResult {
                    items: Vec::new(),
                    target_event_found: false,
                    start_token: String::new(),
                    end_token: String::new(),
                    error: map_error(err),
                };
            }
        };
        let eid = match parse_uuid(event_id, "event_id") {
            Ok(u) => MessageId(u),
            Err(err) => {
                return ffi::CppRoomMessageContextPageResult {
                    items: Vec::new(),
                    target_event_found: false,
                    start_token: String::new(),
                    end_token: String::new(),
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.fetch_room_message_context(rid, eid, limit))
        {
            Ok(page) => ffi::CppRoomMessageContextPageResult {
                items: map_timeline_items_with_presentation(page.items),
                target_event_found: page.target_event_found,
                start_token: page.start_token.unwrap_or_default(),
                end_token: page.end_token.unwrap_or_default(),
                error: no_error(),
            },
            Err(err) => ffi::CppRoomMessageContextPageResult {
                items: Vec::new(),
                target_event_found: false,
                start_token: String::new(),
                end_token: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn cached_spaces_json(&self) -> ffi::CppStringResult {
        json_string_result(self.engine.cached_spaces())
    }

    pub fn list_my_spaces_json(&self) -> ffi::CppStringResult {
        json_string_result(self.rt.block_on(self.engine.list_my_spaces()))
    }

    pub fn get_space_detail_json(&self, space_id: &str) -> ffi::CppStringResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.get_space_detail(sid)))
    }

    pub fn list_space_posts_json(
        &self,
        space_id: &str,
        stage_id: &str,
        kinds: &[String],
        order: &str,
        first: u32,
        after: &str,
    ) -> ffi::CppStringResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let stage = if stage_id.trim().is_empty() {
            None
        } else {
            match parse_uuid(stage_id, "stage_id") {
                Ok(u) => Some(u),
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(err),
                    };
                }
            }
        };
        let kinds_opt = if kinds.is_empty() {
            None
        } else {
            Some(kinds.to_vec())
        };
        let after_opt = if after.trim().is_empty() {
            None
        } else {
            Some(after.trim().to_string())
        };
        let parsed_order = match try_parse_post_order(order) {
            Ok(o) => o,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.list_space_posts(
            sid,
            stage,
            kinds_opt,
            parsed_order,
            first,
            after_opt,
        )))
    }

    pub fn get_post_detail_json(&self, post_id: &str) -> ffi::CppStringResult {
        let pid = match parse_uuid(post_id, "post_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.get_post_detail(pid)))
    }

    pub fn list_post_responses_json(
        &self,
        post_id: &str,
        mine_only: bool,
        order: &str,
        first: u32,
        after: &str,
    ) -> ffi::CppStringResult {
        let pid = match parse_uuid(post_id, "post_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let after_opt = if after.trim().is_empty() {
            None
        } else {
            Some(after.trim().to_string())
        };
        let parsed_order = match try_parse_post_order(order) {
            Ok(o) => o,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.list_post_responses(
            pid,
            mine_only,
            parsed_order,
            first,
            after_opt,
        )))
    }

    pub fn vote_poll_json(&self, post_id: &str, option_ids: &[String]) -> ffi::CppStringResult {
        let pid = match parse_uuid(post_id, "post_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let mut parsed = Vec::with_capacity(option_ids.len());
        for raw in option_ids {
            match parse_uuid(raw, "option_id") {
                Ok(u) => parsed.push(u),
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(err),
                    };
                }
            }
        }
        json_string_result(self.rt.block_on(self.engine.vote_poll(pid, parsed)))
    }

    pub fn list_space_activity_json(
        &self,
        space_id: &str,
        mine_only: bool,
        first: u32,
        after: &str,
    ) -> ffi::CppStringResult {
        let sid = if space_id.trim().is_empty() {
            None
        } else {
            match parse_uuid(space_id, "space_id") {
                Ok(u) => Some(u),
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(err),
                    };
                }
            }
        };
        let after_opt = if after.trim().is_empty() {
            None
        } else {
            Some(after.trim().to_string())
        };
        json_string_result(
            self.rt.block_on(
                self.engine
                    .list_space_activity(sid, mine_only, first, after_opt),
            ),
        )
    }

    pub fn list_space_members_json(
        &self,
        space_id: &str,
        terms: &str,
        first: u32,
        after: &str,
    ) -> ffi::CppStringResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let terms_opt = if terms.trim().is_empty() {
            None
        } else {
            Some(terms.trim().to_string())
        };
        let after_opt = if after.trim().is_empty() {
            None
        } else {
            Some(after.trim().to_string())
        };
        json_string_result(
            self.rt.block_on(
                self.engine
                    .list_space_members(sid, terms_opt, first, after_opt),
            ),
        )
    }

    pub fn join_space(&self, space_id: &str) -> ffi::CppUnitResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.join_space(sid)) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn respond_to_membership_request(
        &self,
        request_id: &str,
        event: &str,
    ) -> ffi::CppUnitResult {
        let rid = match parse_uuid(request_id, "request_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self
            .rt
            .block_on(self.engine.respond_to_membership_request(rid, event))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn pin_space(&self, space_id: &str, pinned: bool) -> ffi::CppUnitResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.engine.pin_space(sid, pinned) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn record_recent_work_item_json(&self, item_json: &str) -> ffi::CppUnitResult {
        let item: ContinueWorkingItem = match serde_json::from_str(item_json) {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(DomainError::InvalidConfig(format!(
                        "invalid recent work item JSON: {err}"
                    ))),
                };
            }
        };
        match self.engine.record_recent_work_item(item) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn list_continue_working_json(&self, limit: u32) -> ffi::CppStringResult {
        json_string_result(
            self.rt
                .block_on(self.engine.list_continue_working(limit as usize)),
        )
    }

    pub fn get_space_lens_state_json(&self, space_id: &str) -> ffi::CppStringResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.engine.get_space_lens_state(sid))
    }

    pub fn set_space_lens_state_json(&self, state_json: &str) -> ffi::CppUnitResult {
        let state: SpaceLensState = match serde_json::from_str(state_json) {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(DomainError::InvalidConfig(format!(
                        "invalid space lens state JSON: {err}"
                    ))),
                };
            }
        };
        match self.engine.set_space_lens_state(state) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn open_wopi_document(&self, document_id: &str) -> ffi::CppWopiDocumentSessionResult {
        let doc_id = match parse_uuid(document_id, "document_id") {
            Ok(u) => DocumentId(u),
            Err(err) => {
                return ffi::CppWopiDocumentSessionResult {
                    session: empty_wopi_session(),
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.open_wopi_document(doc_id)) {
            Ok(session) => ffi::CppWopiDocumentSessionResult {
                session: map_wopi_session(session),
                error: no_error(),
            },
            Err(err) => ffi::CppWopiDocumentSessionResult {
                session: empty_wopi_session(),
                error: map_error(err),
            },
        }
    }

    pub fn resolve_alkemio_link_json(&self, url: &str) -> ffi::CppStringResult {
        json_string_result(self.rt.block_on(self.engine.resolve_alkemio_link(url)))
    }

    pub fn resolve_document_target_json(&self, document_id: &str) -> ffi::CppStringResult {
        let doc_id = match parse_uuid(document_id, "document_id") {
            Ok(u) => DocumentId(u),
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(
            self.rt
                .block_on(self.engine.resolve_document_target(doc_id)),
        )
    }

    pub fn fetch_document_pdf_json(&self, document_id: &str) -> ffi::CppStringResult {
        let doc_id = match parse_uuid(document_id, "document_id") {
            Ok(u) => DocumentId(u),
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.fetch_document_pdf(doc_id)))
    }

    pub fn reload_document_pdf_json(&self, document_id: &str) -> ffi::CppStringResult {
        let doc_id = match parse_uuid(document_id, "document_id") {
            Ok(u) => DocumentId(u),
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.reload_document_pdf(doc_id)))
    }

    pub fn evict_space_local_state(
        &self,
        space_id: &str,
        space_room_ids: &[String],
    ) -> ffi::CppUnitResult {
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let mut rooms = Vec::with_capacity(space_room_ids.len());
        for raw in space_room_ids {
            match parse_uuid(raw, "space_room_id") {
                Ok(u) => rooms.push(RoomId(u)),
                Err(err) => {
                    return ffi::CppUnitResult {
                        error: map_error(err),
                    };
                }
            }
        }
        match self
            .rt
            .block_on(self.engine.evict_space_local_state(sid, &rooms))
        {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn save_post_draft_json(&self, draft_json: &str) -> ffi::CppStringResult {
        let draft: alkemio_domain::SpacePostDraft = match serde_json::from_str(draft_json) {
            Ok(d) => d,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(DomainError::InvalidConfig(format!(
                        "invalid draft_json: {err}"
                    ))),
                };
            }
        };
        json_string_result(self.engine.save_post_draft(draft))
    }

    pub fn list_post_drafts_json(&self, space_id: &str) -> ffi::CppStringResult {
        let sid = if space_id.trim().is_empty() {
            None
        } else {
            match parse_uuid(space_id, "space_id") {
                Ok(u) => Some(u),
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(err),
                    };
                }
            }
        };
        json_string_result(self.engine.list_post_drafts(sid))
    }

    pub fn delete_post_draft(&self, draft_id: &str) -> ffi::CppBoolResult {
        let id = match parse_uuid(draft_id, "draft_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppBoolResult {
                    value: false,
                    error: map_error(err),
                };
            }
        };
        match self.engine.delete_post_draft(id) {
            Ok(v) => ffi::CppBoolResult {
                value: v,
                error: no_error(),
            },
            Err(err) => ffi::CppBoolResult {
                value: false,
                error: map_error(err),
            },
        }
    }

    pub fn publish_post_draft_json(&self, draft_id: &str) -> ffi::CppStringResult {
        let id = match parse_uuid(draft_id, "draft_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.publish_post_draft(id)))
    }

    pub fn create_standalone_document_json(&self, req_json: &str) -> ffi::CppStringResult {
        let req: alkemio_domain::CreateStandaloneDocumentRequest =
            match serde_json::from_str(req_json) {
                Ok(r) => r,
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(DomainError::InvalidConfig(format!(
                            "invalid create_standalone_document req_json: {err}"
                        ))),
                    };
                }
            };
        json_string_result(
            self.rt
                .block_on(self.engine.create_standalone_document(req)),
        )
    }

    pub fn update_post_json(&self, req_json: &str) -> ffi::CppStringResult {
        let req: alkemio_domain::UpdatePostRequest = match serde_json::from_str(req_json) {
            Ok(r) => r,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(DomainError::InvalidConfig(format!(
                        "invalid update_post req_json: {err}"
                    ))),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.update_post(req)))
    }

    pub fn delete_post(&self, post_id: &str) -> ffi::CppStringResult {
        let id = match parse_uuid(post_id, "post_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(self.engine.delete_post(id)) {
            Ok(deleted) => ffi::CppStringResult {
                value: deleted.to_string(),
                error: no_error(),
            },
            Err(err) => ffi::CppStringResult {
                value: String::new(),
                error: map_error(err),
            },
        }
    }

    pub fn set_post_status_json(
        &self,
        post_id: &str,
        event: &str,
        notify_mode: i32,
    ) -> ffi::CppStringResult {
        let id = match parse_uuid(post_id, "post_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let notify = if notify_mode < 0 {
            None
        } else {
            Some(notify_mode != 0)
        };
        json_string_result(
            self.rt
                .block_on(self.engine.set_post_status(id, event, notify)),
        )
    }

    pub fn react_to_post_json(&self, post_id: &str, emoji: &str) -> ffi::CppStringResult {
        let id = match parse_uuid(post_id, "post_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let opt = (!emoji.trim().is_empty()).then_some(emoji);
        json_string_result(self.rt.block_on(self.engine.react_to_post(id, opt)))
    }

    pub fn search_alkemio_json(&self, query_json: &str) -> ffi::CppStringResult {
        let query: alkemio_domain::AlkemioSearchQuery = match serde_json::from_str(query_json) {
            Ok(q) => q,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(DomainError::InvalidConfig(format!(
                        "invalid search_alkemio query_json: {err}"
                    ))),
                };
            }
        };
        json_string_result(self.rt.block_on(self.engine.search_alkemio(query)))
    }

    pub fn apply_to_space_json(&self, space_id: &str, answers_json: &str) -> ffi::CppStringResult {
        let id = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppStringResult {
                    value: String::new(),
                    error: map_error(err),
                };
            }
        };
        let answers: Vec<alkemio_domain::SpaceApplicationAnswer> = if answers_json.trim().is_empty()
        {
            Vec::new()
        } else {
            match serde_json::from_str(answers_json) {
                Ok(parsed) => parsed,
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(DomainError::InvalidConfig(format!(
                            "invalid apply_to_space answers_json: {err}"
                        ))),
                    };
                }
            }
        };
        json_string_result(self.rt.block_on(self.engine.apply_to_space(id, answers)))
    }

    pub fn mark_activity_item_opened(
        &self,
        notification_id: &str,
        opened: bool,
    ) -> ffi::CppUnitResult {
        let nid = match parse_uuid(notification_id, "notification_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.engine.mark_activity_item_opened(nid, opened) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn list_opened_activity_item_ids_json(&self) -> ffi::CppStringResult {
        json_string_result(self.engine.list_opened_activity_item_ids())
    }

    pub fn subscribe_space_live_events(&self) -> ffi::CppSpaceLiveEventsResult {
        let (receiver, error) = match self.engine.try_subscribe() {
            Ok(rx) => (Some(rx), no_error()),
            Err(err) => (None, map_error(err)),
        };
        ffi::CppSpaceLiveEventsResult {
            events: Box::new(CppSpaceLiveEvents(receiver.map(tokio::sync::Mutex::new))),
            error,
        }
    }

    pub fn wait_space_live_event(
        &self,
        events: &CppSpaceLiveEvents,
        timeout_ms: u32,
    ) -> ffi::CppSpaceLiveEvent {
        use tokio::sync::broadcast::error::RecvError;
        let closed = || ffi::CppSpaceLiveEvent {
            event_json: None.into(),
            refresh_all: false,
            closed: true,
        };
        let Some(events) = &events.0 else {
            return closed();
        };
        let mut shutdown = self.shutdown_tx.subscribe();
        self.rt.block_on(async {
            let read = async {
                let mut events = events.lock().await;
                loop {
                    match events.recv().await {
                        Ok(CoreEvent::SpaceLiveUpdate(ev)) => {
                            let serialized = serde_json::to_string(ev.as_ref()).ok();
                            return ffi::CppSpaceLiveEvent {
                                event_json: serialized.into(),
                                refresh_all: false,
                                closed: false,
                            };
                        }
                        Err(RecvError::Lagged(_)) => {
                            return ffi::CppSpaceLiveEvent {
                                event_json: None.into(),
                                refresh_all: true,
                                closed: false,
                            };
                        }
                        Err(RecvError::Closed) => return closed(),
                        _ => {}
                    }
                }
            };
            tokio::select! {
                biased;
                _ = shutdown.wait_for(|&stop| stop) => closed(),
                result = tokio::time::timeout(
                    std::time::Duration::from_millis(u64::from(timeout_ms)),
                    read,
                ) => result.unwrap_or_else(|_| ffi::CppSpaceLiveEvent {
                    event_json: None.into(),
                    refresh_all: false,
                    closed: false,
                }),
            }
        })
    }

    pub fn get_platform_forum_json(&self) -> ffi::CppStringResult {
        json_string_result(self.rt.block_on(self.engine.get_platform_forum()))
    }

    pub fn set_room_watched(
        &self,
        room_id: &str,
        space_id: &str,
        kind: ffi::CppRoomKind,
        title: &str,
        watched: bool,
    ) -> ffi::CppUnitResult {
        let rid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let sid = match parse_uuid(space_id, "space_id") {
            Ok(u) => u,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let domain_kind = match try_unmap_room_kind(kind) {
            Ok(k) => k,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(
            self.engine
                .set_room_watched(rid, sid, domain_kind, title, watched),
        ) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }

    pub fn is_room_watched(&self, room_id: &str) -> ffi::CppBoolResult {
        let rid = match parse_uuid(room_id, "room_id") {
            Ok(u) => RoomId(u),
            Err(err) => {
                return ffi::CppBoolResult {
                    value: false,
                    error: map_error(err),
                };
            }
        };
        match self.engine.is_room_watched(rid) {
            Ok(v) => ffi::CppBoolResult {
                value: v,
                error: no_error(),
            },
            Err(err) => ffi::CppBoolResult {
                value: false,
                error: map_error(err),
            },
        }
    }

    pub fn list_watched_space_rooms_json(&self, space_id: &str) -> ffi::CppStringResult {
        let sid = if space_id.trim().is_empty() {
            None
        } else {
            match parse_uuid(space_id, "space_id") {
                Ok(u) => Some(u),
                Err(err) => {
                    return ffi::CppStringResult {
                        value: String::new(),
                        error: map_error(err),
                    };
                }
            }
        };
        json_string_result(self.engine.list_watched_space_rooms(sid))
    }

    pub fn set_live_context(
        &self,
        space_id: &str,
        post_id: &str,
        forum_id: &str,
    ) -> ffi::CppUnitResult {
        let parse_opt = |raw: &str, field: &str| -> Result<Option<Uuid>, DomainError> {
            if raw.trim().is_empty() {
                Ok(None)
            } else {
                parse_uuid(raw, field).map(Some)
            }
        };
        let sid = match parse_opt(space_id, "space_id") {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let pid = match parse_opt(post_id, "post_id") {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        let fid = match parse_opt(forum_id, "forum_id") {
            Ok(v) => v,
            Err(err) => {
                return ffi::CppUnitResult {
                    error: map_error(err),
                };
            }
        };
        match self.rt.block_on(
            self.engine
                .set_live_context(alkemio_domain::SpaceLiveContext {
                    space_id: sid,
                    post_id: pid,
                    forum_id: fid,
                }),
        ) {
            Ok(()) => ffi::CppUnitResult { error: no_error() },
            Err(err) => ffi::CppUnitResult {
                error: map_error(err),
            },
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn cpp_bridge_client_creates_reads_cached_state_and_shuts_down_cleanly() {
        let dir = tempdir().unwrap();
        let cfg = ffi::CppEngineConfig {
            homeserver_url: "https://alkem.io".into(),
            graphql_url: "https://alkem.io/graphql".into(),
            server_name: "alkem.io".into(),
            data_dir: dir.path().to_string_lossy().into_owned(),
            oauth_client_id: "alkemio-messenger".into(),
            oauth_redirect_uri: "http://127.0.0.1/callback".into(),
        };

        let store = ffi::new_in_memory_secure_store();
        let client = create_client(&cfg, store).expect("create C++ bridge client");

        let restored = client.restore_session();
        assert!(!restored.error.has_error);
        assert!(!restored.value);

        let convs = client.cached_conversations(ffi::CppChatFilterKind::All, false);
        assert!(convs.error.has_error);
        assert_eq!(convs.error.kind, ffi::CppErrorKind::Unauthenticated);
        assert!(convs.rooms.is_empty());

        let invalid_room = client.cached_timeline("not-a-uuid", 50);
        assert!(invalid_room.error.has_error);
        assert_eq!(invalid_room.error.kind, ffi::CppErrorKind::InvalidArgument);

        let no_pending = client.wait_and_complete_loopback_login(1_000);
        assert!(no_pending.error.has_error);
        assert_eq!(no_pending.error.kind, ffi::CppErrorKind::Unauthenticated);

        let shutdown = client.shutdown();
        assert!(!shutdown.error.has_error);

        // After shutdown, wait_next_events returns immediately without waiting for timeout.
        let started = std::time::Instant::now();
        let events = client.wait_next_events(5_000);
        assert!(events.is_empty());
        assert!(
            started.elapsed() < Duration::from_millis(500),
            "wait_next_events after shutdown must return immediately, took {:?}",
            started.elapsed()
        );
    }
}
