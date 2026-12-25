mod board;
pub use board::FfiBoardSession;
mod collab;
pub use collab::{FfiDocumentCard, FfiDocumentEventListener, FfiDocumentInfo, FfiMemoSession};
mod spaces;
pub use spaces::{
    FfiAlkemioLinkTarget, FfiAlkemioSearchBucket, FfiAlkemioSearchHit, FfiAlkemioSearchQuery,
    FfiAlkemioSearchResultType, FfiCachedPdfDocument, FfiContinueWorkingItem,
    FfiCreateStandaloneDocumentRequest, FfiCreatedPostResult, FfiEventContentView,
    FfiForumCategoryView, FfiForumView, FfiGalleryImageView, FfiJoiningSpacePreview,
    FfiLinkContentView, FfiPollChoiceHintKind, FfiPollContentView, FfiPollOptionItem,
    FfiPollSelectionEvaluation, FfiPollStatus, FfiPostCan, FfiPostContentKind, FfiPostDraftKind,
    FfiPostDraftPublishState, FfiPostItem, FfiPostOrder, FfiPostPage, FfiPostReactionSummary,
    FfiPostRoomRef, FfiPostStatus, FfiResolvedDocumentTarget, FfiSpaceActivityItem,
    FfiSpaceActivityPage, FfiSpaceActorSummary, FfiSpaceApplicationResult, FfiSpaceAudience,
    FfiSpaceCan, FfiSpaceDetail, FfiSpaceDocumentSummary, FfiSpaceKind, FfiSpaceLensState,
    FfiSpaceLiveContext, FfiSpaceLiveEvent, FfiSpaceMemberItem, FfiSpaceMemberPage,
    FfiSpaceMembershipStatus, FfiSpaceMembershipSummary, FfiSpacePostDraft, FfiSpaceStage,
    FfiSpaceStatus, FfiSpaceSummary, FfiUpdatePostRequest, FfiWatchedSpaceRoom,
    FfiWopiDocumentSession, FfiWopiNavigationDecision, FfiWorkObjectKind,
};

use std::path::PathBuf;
use std::sync::{Arc, Once};
use std::time::{SystemTime, UNIX_EPOCH};

use alkemio_auth::{OidcConfig, SecureStore};
use alkemio_core::{CoreEvent, EngineConfig, EnqueueMediaRequest, MessengerEngine};
use alkemio_domain::{
    AccountPrivacySettings, ActivityBriefingSection, ActorCapabilities, ActorId, ActorKind,
    ActorLink, ActorProfile, AgentKind, AlkemioNotificationItem, AlkemioNotificationsPage,
    AppBadgeMode, AppPreferences, AppearancePreference, BadgeSummary, BreadcrumbItem,
    CallConnectionState, CallLayoutMode, CallLayoutTransition, CallParticipantView,
    CallSessionView, CallSurfaceMode, ChatFilter, ChatFolder, ChatFolderId, ChatFolderKind,
    ChatFolderSummary, ContainerKind, DocumentKind, DomainError, DomainResult, Draft, EmojiEntry,
    EmojiShortcodeQuery, HierarchyNode, HierarchyScope, InlineSpan, InvitationAction,
    LiveKitJoinCredentials, MediaKind, MediaVariant, MentionCandidate, MentionQuery, MentionSpan,
    Mentions, MessageBody, MessageContent, MessageId, MessageReader, NotificationDecision,
    NotificationDocumentTarget, NotificationPolicyInput, NotificationScope, NotificationSound,
    OutboxItem, PresenceState, PreservedLinkSpan, ProfileVisibility, PushRouteTarget,
    PushTransport, QuickSwitcherItem, QuickSwitcherKind, ReactionGroup, ReactionSender, RichBlock,
    RoomId, RoomKind, RoomMember, RoomMemberRole, RoomSummary, ScreenShareCapabilities,
    ScreenShareOptimization, ScreenShareOptions, SearchHit, SendKeyBehavior, SendState,
    SharedContentCounts, SharedContentItem, SharedContentKind, SyncStatus, TimelineItem,
    UpdateActorProfileInput, UrlPreview, UserContactPolicy, UserDirectoryEntry,
    can_start_call_in_room as domain_can_start_call_in_room,
    check_markdown_link_ranges as domain_check_link_ranges,
    check_markdown_prose_ranges as domain_check_prose_ranges, classify_push_url,
    compute_avatar_color_index as domain_compute_avatar_color_index,
    compute_call_grid_columns as domain_compute_call_grid_columns, compute_effective_badge_count,
    compute_timeline_presentation, emoji_categories as domain_emoji_categories,
    emojis_in_category as domain_emojis_in_category, evaluate_message_notification,
    format_call_elapsed_duration as domain_format_call_elapsed_duration,
    format_file_size_label as domain_format_file_size_label,
    infer_mime_type_from_filename as domain_infer_mime_type,
    media_kind_for_mime as domain_media_kind_for_mime,
    mention_replacement_text as domain_mention_replacement_text,
    normalize_call_participant_name as domain_normalize_call_participant_name,
    parse_message_blocks, parse_message_blocks_for_edit as domain_parse_blocks_for_edit,
    rank_mention_candidates as domain_rank_mention_candidates,
    reconcile_call_layout_for_screen_share as domain_reconcile_call_layout_for_screen_share,
    resolve_call_surface as domain_resolve_call_surface, search_emojis as domain_search_emojis,
    strip_leading_reply_quote_blocks,
    trailing_emoji_shortcode_query as domain_trailing_emoji_shortcode_query,
    trailing_mention_query as domain_trailing_mention_query,
};
use tokio::sync::broadcast::error::RecvError;
use tokio::sync::watch;
use url::Url;
use uuid::Uuid;

uniffi::setup_scaffolding!();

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

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("invalid argument: {message}")]
    InvalidArgument { message: String },
    #[error("unauthenticated: {message}")]
    Unauthenticated { message: String },
    #[error("second factor required")]
    SecondFactorRequired,
    #[error("permission denied: {message}")]
    Forbidden { message: String },
    #[error("not found: {message}")]
    NotFound { message: String },
    #[error("network error: {message}")]
    Network { message: String },
    #[error("service temporarily unavailable: {message}")]
    Unavailable { message: String },
    #[error("storage error: {message}")]
    Storage { message: String },
    #[error("rate limited: retry after {retry_after_ms}ms")]
    RateLimited { retry_after_ms: u64 },
    #[error("internal error: {message}")]
    Internal { message: String },
}

impl From<DomainError> for FfiError {
    fn from(err: DomainError) -> Self {
        match err {
            DomainError::InvalidId(message) | DomainError::InvalidConfig(message) => {
                Self::InvalidArgument { message }
            }
            DomainError::MemoPdfTooLarge => Self::InvalidArgument {
                message: err.to_string(),
            },
            DomainError::Unauthenticated(message) => Self::Unauthenticated { message },
            DomainError::SecondFactorRequired => Self::SecondFactorRequired,
            DomainError::Forbidden(message) => Self::Forbidden { message },
            DomainError::NotFound(message) => Self::NotFound { message },
            DomainError::Network(message) => Self::Network { message },
            DomainError::Unavailable(message) => Self::Unavailable { message },
            DomainError::Storage(message) => Self::Storage { message },
            DomainError::RateLimited { retry_after_ms } => Self::RateLimited { retry_after_ms },
            other => Self::Internal {
                message: other.to_string(),
            },
        }
    }
}

/// Platform-implemented encrypted key-value store (Apple Keychain on macOS/iOS,
/// Android Keystore on Android, Credential Manager on Windows, Secret Service on Linux).
#[uniffi::export(callback_interface)]
pub trait FfiSecureStore: Send + Sync {
    fn get(&self, key: String) -> Result<Option<String>, FfiError>;
    fn set(&self, key: String, value: String) -> Result<(), FfiError>;
    fn delete(&self, key: String) -> Result<(), FfiError>;
    /// Stable identifier of the backing credential namespace (e.g.
    /// `"keychain:<service>:<accessGroup>"`), used by `TokenManager` to enforce
    /// single active writer ownership across instances.
    fn writer_scope_id(&self) -> Option<String>;
}

/// Reactive callback interface implemented by SwiftUI (`@Observable`) / Jetpack Compose (`StateFlow`)
/// shells to receive instant core updates.
#[uniffi::export(callback_interface)]
pub trait FfiEventListener: Send + Sync {
    fn on_event(&self, event: FfiCoreEvent);
}

struct SecureStoreBridge(Box<dyn FfiSecureStore>);

impl SecureStore for SecureStoreBridge {
    fn get(&self, key: &str) -> DomainResult<Option<String>> {
        self.0
            .get(key.to_string())
            .map_err(|e| DomainError::Storage(e.to_string()))
    }

    fn set(&self, key: &str, value: &str) -> DomainResult<()> {
        self.0
            .set(key.to_string(), value.to_string())
            .map_err(|e| DomainError::Storage(e.to_string()))
    }

    fn delete(&self, key: &str) -> DomainResult<()> {
        self.0
            .delete(key.to_string())
            .map_err(|e| DomainError::Storage(e.to_string()))
    }

    fn writer_scope_id(&self) -> Option<String> {
        self.0.writer_scope_id()
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiEngineConfig {
    pub homeserver_url: String,
    pub graphql_url: String,
    pub server_name: String,
    pub data_dir: String,
    pub oauth_client_id: String,
    pub oauth_redirect_uri: String,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLoginRequest {
    pub authorize_url: String,
    pub state: String,
    pub device_id: String,
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiSyncStatus {
    Idle,
    Connecting,
    Syncing,
    Backoff { retry_in_ms: u64 },
    Disconnected,
}

impl From<SyncStatus> for FfiSyncStatus {
    fn from(s: SyncStatus) -> Self {
        match s {
            SyncStatus::Idle => Self::Idle,
            SyncStatus::Connecting => Self::Connecting,
            SyncStatus::Syncing => Self::Syncing,
            SyncStatus::Backoff { retry_in_ms } => Self::Backoff { retry_in_ms },
            SyncStatus::Disconnected => Self::Disconnected,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
#[allow(clippy::large_enum_variant)]
pub enum FfiCoreEvent {
    SessionChanged {
        authenticated: bool,
    },
    SyncStatusChanged {
        status: FfiSyncStatus,
    },
    RoomsUpdated {
        rooms: Vec<FfiRoomSummary>,
    },
    ChatFoldersChanged,
    PresenceUpdated,
    AppPreferencesChanged {
        preferences: FfiAppPreferences,
    },
    TimelineUpdated {
        room_id: String,
    },
    OutboxUpdated {
        room_id: String,
    },
    CallStateChanged {
        room_id: String,
        active: bool,
    },
    IncomingCall {
        room_id: String,
        caller_id: String,
        caller_name: Option<String>,
        call_id: String,
        is_video: bool,
        event_id: String,
        timestamp_ms: i64,
        expires_at_ms: i64,
        member_event_id: Option<String>,
    },
    CallDeclined {
        room_id: String,
        decliner_id: String,
        notification_event_id: Option<String>,
        call_id: String,
    },
    MediaTransferProgress {
        transfer_id: String,
        room_id: Option<String>,
        mxc_uri: Option<String>,
        is_upload: bool,
        bytes_transferred: u64,
        total_bytes: Option<u64>,
        done: bool,
    },
    Error {
        message: String,
    },
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiChatFilter {
    All,
    Unread,
    Direct,
    Groups,
    Folder { id: String },
}

impl From<FfiChatFilter> for ChatFilter {
    fn from(f: FfiChatFilter) -> Self {
        match f {
            FfiChatFilter::All => Self::All,
            FfiChatFilter::Unread => Self::Unread,
            FfiChatFilter::Direct => Self::Direct,
            FfiChatFilter::Groups => Self::Groups,
            FfiChatFilter::Folder { id } => Self::Folder {
                id: ChatFolderId(id),
            },
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiChatFolderKind {
    All,
    Unread,
    People,
    Groups,
    Custom,
}

impl From<ChatFolderKind> for FfiChatFolderKind {
    fn from(k: ChatFolderKind) -> Self {
        match k {
            ChatFolderKind::All => Self::All,
            ChatFolderKind::Unread => Self::Unread,
            ChatFolderKind::People => Self::People,
            ChatFolderKind::Groups => Self::Groups,
            ChatFolderKind::Custom => Self::Custom,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiChatFolder {
    pub id: String,
    pub kind: FfiChatFolderKind,
    pub title: Option<String>,
    pub icon_emoji: Option<String>,
    pub position: u32,
    pub is_hidden: bool,
    pub shows_unread_count: bool,
}

impl From<ChatFolder> for FfiChatFolder {
    fn from(f: ChatFolder) -> Self {
        Self {
            id: f.id.0,
            kind: f.kind.into(),
            title: f.title,
            icon_emoji: f.icon_emoji,
            position: f.position,
            is_hidden: f.is_hidden,
            shows_unread_count: f.shows_unread_count,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiChatFolderSummary {
    pub folder: FfiChatFolder,
    pub chat_count: u32,
    pub unread_chat_count: u32,
    pub muted_unread_chat_count: u32,
    pub mention_count: u32,
}

impl From<ChatFolderSummary> for FfiChatFolderSummary {
    fn from(s: ChatFolderSummary) -> Self {
        Self {
            folder: s.folder.into(),
            chat_count: s.chat_count,
            unread_chat_count: s.unread_chat_count,
            muted_unread_chat_count: s.muted_unread_chat_count,
            mention_count: s.mention_count,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiBadgeSummary {
    pub unread_chats: u32,
    pub unread_messages: u32,
    pub mentions: u32,
}

impl From<BadgeSummary> for FfiBadgeSummary {
    fn from(b: BadgeSummary) -> Self {
        Self {
            unread_chats: b.unread_chats,
            unread_messages: b.unread_messages,
            mentions: b.mentions,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSendKeyBehavior {
    Enter,
    ModifierEnter,
}

impl From<SendKeyBehavior> for FfiSendKeyBehavior {
    fn from(v: SendKeyBehavior) -> Self {
        match v {
            SendKeyBehavior::Enter => Self::Enter,
            SendKeyBehavior::ModifierEnter => Self::ModifierEnter,
        }
    }
}

impl From<FfiSendKeyBehavior> for SendKeyBehavior {
    fn from(v: FfiSendKeyBehavior) -> Self {
        match v {
            FfiSendKeyBehavior::Enter => Self::Enter,
            FfiSendKeyBehavior::ModifierEnter => Self::ModifierEnter,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAppearancePreference {
    System,
    Light,
    Dark,
}

impl From<AppearancePreference> for FfiAppearancePreference {
    fn from(v: AppearancePreference) -> Self {
        match v {
            AppearancePreference::System => Self::System,
            AppearancePreference::Light => Self::Light,
            AppearancePreference::Dark => Self::Dark,
        }
    }
}

impl From<FfiAppearancePreference> for AppearancePreference {
    fn from(v: FfiAppearancePreference) -> Self {
        match v {
            FfiAppearancePreference::System => Self::System,
            FfiAppearancePreference::Light => Self::Light,
            FfiAppearancePreference::Dark => Self::Dark,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiNotificationScope {
    AllMessages,
    MentionsAndPeople,
    Nothing,
}

impl From<NotificationScope> for FfiNotificationScope {
    fn from(v: NotificationScope) -> Self {
        match v {
            NotificationScope::AllMessages => Self::AllMessages,
            NotificationScope::MentionsAndPeople => Self::MentionsAndPeople,
            NotificationScope::Nothing => Self::Nothing,
        }
    }
}

impl From<FfiNotificationScope> for NotificationScope {
    fn from(v: FfiNotificationScope) -> Self {
        match v {
            FfiNotificationScope::AllMessages => Self::AllMessages,
            FfiNotificationScope::MentionsAndPeople => Self::MentionsAndPeople,
            FfiNotificationScope::Nothing => Self::Nothing,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiNotificationSound {
    Default,
    Pop,
    Bell,
    Soft,
    None,
}

impl From<NotificationSound> for FfiNotificationSound {
    fn from(v: NotificationSound) -> Self {
        match v {
            NotificationSound::Default => Self::Default,
            NotificationSound::Pop => Self::Pop,
            NotificationSound::Bell => Self::Bell,
            NotificationSound::Soft => Self::Soft,
            NotificationSound::None => Self::None,
        }
    }
}

impl From<FfiNotificationSound> for NotificationSound {
    fn from(v: FfiNotificationSound) -> Self {
        match v {
            FfiNotificationSound::Default => Self::Default,
            FfiNotificationSound::Pop => Self::Pop,
            FfiNotificationSound::Bell => Self::Bell,
            FfiNotificationSound::Soft => Self::Soft,
            FfiNotificationSound::None => Self::None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiAppBadgeMode {
    UnreadMessages,
    UnreadChats,
    Off,
}

impl From<AppBadgeMode> for FfiAppBadgeMode {
    fn from(v: AppBadgeMode) -> Self {
        match v {
            AppBadgeMode::UnreadMessages => Self::UnreadMessages,
            AppBadgeMode::UnreadChats => Self::UnreadChats,
            AppBadgeMode::Off => Self::Off,
        }
    }
}

impl From<FfiAppBadgeMode> for AppBadgeMode {
    fn from(v: FfiAppBadgeMode) -> Self {
        match v {
            FfiAppBadgeMode::UnreadMessages => Self::UnreadMessages,
            FfiAppBadgeMode::UnreadChats => Self::UnreadChats,
            FfiAppBadgeMode::Off => Self::Off,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAppPreferences {
    pub send_key: FfiSendKeyBehavior,
    pub show_link_previews: bool,
    pub show_archived_chats: bool,
    pub appearance: FfiAppearancePreference,
    pub close_to_tray: bool,
    pub launch_at_login: bool,
    pub send_read_receipts: bool,
    pub send_typing_indicators: bool,
    pub notifications_enabled: bool,
    pub notification_scope: FfiNotificationScope,
    pub show_message_preview: bool,
    pub play_sound: bool,
    pub sound: FfiNotificationSound,
    pub play_sound_in_open_chat: bool,
    pub mute_sounds_in_call: bool,
    pub badge_mode: FfiAppBadgeMode,
    #[uniffi(default = false)]
    pub experimental_spaces_enabled: bool,
}

impl From<AppPreferences> for FfiAppPreferences {
    fn from(p: AppPreferences) -> Self {
        Self {
            send_key: p.send_key.into(),
            show_link_previews: p.show_link_previews,
            show_archived_chats: p.show_archived_chats,
            appearance: p.appearance.into(),
            close_to_tray: p.close_to_tray,
            launch_at_login: p.launch_at_login,
            send_read_receipts: p.send_read_receipts,
            send_typing_indicators: p.send_typing_indicators,
            notifications_enabled: p.notifications_enabled,
            notification_scope: p.notification_scope.into(),
            show_message_preview: p.show_message_preview,
            play_sound: p.play_sound,
            sound: p.sound.into(),
            play_sound_in_open_chat: p.play_sound_in_open_chat,
            mute_sounds_in_call: p.mute_sounds_in_call,
            badge_mode: p.badge_mode.into(),
            experimental_spaces_enabled: p.experimental_spaces_enabled,
        }
    }
}

impl From<FfiAppPreferences> for AppPreferences {
    fn from(p: FfiAppPreferences) -> Self {
        Self {
            send_key: p.send_key.into(),
            show_link_previews: p.show_link_previews,
            show_archived_chats: p.show_archived_chats,
            appearance: p.appearance.into(),
            close_to_tray: p.close_to_tray,
            launch_at_login: p.launch_at_login,
            send_read_receipts: p.send_read_receipts,
            send_typing_indicators: p.send_typing_indicators,
            notifications_enabled: p.notifications_enabled,
            notification_scope: p.notification_scope.into(),
            show_message_preview: p.show_message_preview,
            play_sound: p.play_sound,
            sound: p.sound.into(),
            play_sound_in_open_chat: p.play_sound_in_open_chat,
            mute_sounds_in_call: p.mute_sounds_in_call,
            badge_mode: p.badge_mode.into(),
            experimental_spaces_enabled: p.experimental_spaces_enabled,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiNotificationDecision {
    pub show_banner: bool,
    pub play_sound: bool,
    pub sound: FfiNotificationSound,
    pub banner_title: String,
    pub banner_body: String,
}

impl From<NotificationDecision> for FfiNotificationDecision {
    fn from(d: NotificationDecision) -> Self {
        Self {
            show_banner: d.show_banner,
            play_sound: d.play_sound,
            sound: d.sound.into(),
            banner_title: d.banner_title,
            banner_body: d.banner_body,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiNotificationDocumentTarget {
    pub id: String,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
    #[uniffi(default = None)]
    pub discussion_room_id: Option<String>,
}

impl From<NotificationDocumentTarget> for FfiNotificationDocumentTarget {
    fn from(t: NotificationDocumentTarget) -> Self {
        Self {
            id: t.id.0.to_string(),
            kind: t.kind,
            title: t.title,
            url: t.url,
            discussion_room_id: t.discussion_room_id.map(|r| r.0.to_string()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiInvitationAction {
    pub request_id: String,
    pub space_id: Option<String>,
    pub accept_event: String,
    pub reject_event: String,
}

impl From<InvitationAction> for FfiInvitationAction {
    fn from(a: InvitationAction) -> Self {
        Self {
            request_id: a.request_id.to_string(),
            space_id: a.space_id.map(|id| id.to_string()),
            accept_event: a.accept_event,
            reject_event: a.reject_event,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiActivityBriefingSection {
    NeedsYou,
    Moved,
    StillOpen,
    Earlier,
}

impl From<ActivityBriefingSection> for FfiActivityBriefingSection {
    fn from(s: ActivityBriefingSection) -> Self {
        match s {
            ActivityBriefingSection::NeedsYou => Self::NeedsYou,
            ActivityBriefingSection::Moved => Self::Moved,
            ActivityBriefingSection::StillOpen => Self::StillOpen,
            ActivityBriefingSection::Earlier => Self::Earlier,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAlkemioNotificationItem {
    pub id: String,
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
    pub browser_url: Option<String>,
    #[uniffi(default = None)]
    pub document_target: Option<FfiNotificationDocumentTarget>,
    #[uniffi(default = None)]
    pub target_room_id: Option<String>,
    #[uniffi(default = None)]
    pub target_message_id: Option<String>,
    #[uniffi(default = None)]
    pub target_space_id: Option<String>,
    #[uniffi(default = None)]
    pub target_space_name: Option<String>,
    #[uniffi(default = None)]
    pub target_post_id: Option<String>,
    #[uniffi(default = None)]
    pub target_request_id: Option<String>,
    #[uniffi(default = None)]
    pub invitation_action: Option<FfiInvitationAction>,
    pub briefing_section: FfiActivityBriefingSection,
}

impl From<AlkemioNotificationItem> for FfiAlkemioNotificationItem {
    fn from(n: AlkemioNotificationItem) -> Self {
        Self {
            id: n.id.to_string(),
            category: n.category,
            kind: n.kind,
            title: n.title,
            body: n.body,
            actor_name: n.actor_name,
            actor_avatar_mxc: n.actor_avatar_mxc,
            actor_avatar_monogram: n.actor_avatar_monogram,
            actor_avatar_color_index: n.actor_avatar_color_index,
            is_read: n.is_read,
            created_at_ms: n.created_at_ms,
            browser_url: n.browser_url,
            document_target: n.document_target.map(Into::into),
            target_room_id: n.referenced_room_ids.first().map(|r| r.0.to_string()),
            target_message_id: n.target_message_id.map(|m| m.0.to_string()),
            target_space_id: n.target_space_id.map(|id| id.to_string()),
            target_space_name: n.target_space_name,
            target_post_id: n.target_post_id.map(|id| id.to_string()),
            target_request_id: n.target_request_id.map(|id| id.to_string()),
            invitation_action: n.invitation_action.map(Into::into),
            briefing_section: n.briefing_section.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAlkemioNotificationsPage {
    pub items: Vec<FfiAlkemioNotificationItem>,
    pub unread_count: u32,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

impl From<AlkemioNotificationsPage> for FfiAlkemioNotificationsPage {
    fn from(p: AlkemioNotificationsPage) -> Self {
        Self {
            items: p.items.into_iter().map(Into::into).collect(),
            unread_count: p.unread_count,
            end_cursor: p.end_cursor,
            has_next_page: p.has_next_page,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum FfiPushRouteTarget {
    OpenChat { room_uuid: String },
    OpenExternalUrl { url: String },
    None,
}

impl From<PushRouteTarget> for FfiPushRouteTarget {
    fn from(r: PushRouteTarget) -> Self {
        match r {
            PushRouteTarget::OpenChat { room_id } => Self::OpenChat {
                room_uuid: room_id.0.to_string(),
            },
            PushRouteTarget::OpenExternalUrl { url } => Self::OpenExternalUrl { url },
            PushRouteTarget::None => Self::None,
        }
    }
}

#[uniffi::export]
#[allow(clippy::too_many_arguments)]
pub fn evaluate_desktop_notification(
    prefs: FfiAppPreferences,
    room_kind: FfiRoomKind,
    room_title: String,
    room_is_muted: bool,
    room_is_archived: bool,
    sender_name: String,
    message_preview: String,
    mentions_me: bool,
    is_self: bool,
    is_open_focused_room: bool,
    is_in_active_call: bool,
) -> FfiNotificationDecision {
    let domain_prefs: AppPreferences = prefs.into();
    let domain_kind = match room_kind {
        FfiRoomKind::Direct => RoomKind::Direct,
        FfiRoomKind::Group => RoomKind::Group,
        FfiRoomKind::Updates => RoomKind::Updates,
        FfiRoomKind::Comments => RoomKind::Comments,
        FfiRoomKind::Discussion => RoomKind::Discussion,
    };
    evaluate_message_notification(&NotificationPolicyInput {
        prefs: &domain_prefs,
        room_kind: domain_kind,
        room_title: &room_title,
        room_is_muted,
        room_is_archived,
        sender_name: &sender_name,
        message_preview: &message_preview,
        mentions_me,
        is_self,
        is_open_focused_room,
        is_in_active_call,
    })
    .into()
}

#[uniffi::export]
pub fn compute_badge_count_for_mode(summary: FfiBadgeSummary, mode: FfiAppBadgeMode) -> u32 {
    compute_effective_badge_count(
        BadgeSummary {
            unread_chats: summary.unread_chats,
            unread_messages: summary.unread_messages,
            mentions: summary.mentions,
        },
        mode.into(),
    )
}

#[uniffi::export]
pub fn route_alkemio_push_url(raw_url: String, homeserver_url: String) -> FfiPushRouteTarget {
    classify_push_url(&raw_url, &homeserver_url).into()
}

// ---------------------------------------------------------------------------
// Slice 6 (`WP-UI6`): Shared Emoji Catalog, Mention Parser, Call State & Media
// ---------------------------------------------------------------------------

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiEmojiEntry {
    pub emoji: String,
    pub category: String,
    pub name: String,
    pub shortcode: String,
    pub keywords: Vec<String>,
}

impl From<EmojiEntry> for FfiEmojiEntry {
    fn from(e: EmojiEntry) -> Self {
        Self {
            emoji: e.emoji,
            category: e.category,
            name: e.name,
            shortcode: e.shortcode,
            keywords: e.keywords,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiEmojiShortcodeQuery {
    pub query: String,
    pub start_byte: u32,
    pub end_byte: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
}

impl From<EmojiShortcodeQuery> for FfiEmojiShortcodeQuery {
    fn from(q: EmojiShortcodeQuery) -> Self {
        Self {
            query: q.query,
            start_byte: q.start_byte,
            end_byte: q.end_byte,
            start_utf16: q.start_utf16,
            end_utf16: q.end_utf16,
        }
    }
}

#[uniffi::export]
pub fn emoji_categories() -> Vec<String> {
    domain_emoji_categories()
}

#[uniffi::export]
pub fn emojis_in_category(category: String) -> Vec<FfiEmojiEntry> {
    domain_emojis_in_category(&category)
        .into_iter()
        .map(FfiEmojiEntry::from)
        .collect()
}

#[uniffi::export]
pub fn search_emojis(query: String, limit: u32) -> Vec<FfiEmojiEntry> {
    domain_search_emojis(&query, limit as usize)
        .into_iter()
        .map(FfiEmojiEntry::from)
        .collect()
}

#[uniffi::export]
pub fn trailing_emoji_shortcode_query(text: String) -> Option<FfiEmojiShortcodeQuery> {
    domain_trailing_emoji_shortcode_query(&text).map(FfiEmojiShortcodeQuery::from)
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMentionQuery {
    pub query: String,
    pub start_byte: u32,
    pub end_byte: u32,
    pub start_utf16: u32,
    pub end_utf16: u32,
}

impl From<MentionQuery> for FfiMentionQuery {
    fn from(q: MentionQuery) -> Self {
        Self {
            query: q.query,
            start_byte: q.start_byte,
            end_byte: q.end_byte,
            start_utf16: q.start_utf16,
            end_utf16: q.end_utf16,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMentionCandidate {
    pub is_room: bool,
    pub actor_id: Option<String>,
    pub matrix_user_id: Option<String>,
    pub display_name: String,
    pub insert_label: String,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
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

#[uniffi::export]
pub fn trailing_mention_query(text: String) -> Option<FfiMentionQuery> {
    domain_trailing_mention_query(&text).map(FfiMentionQuery::from)
}

#[uniffi::export]
pub fn rank_mention_candidates(
    query: String,
    members: Vec<FfiRoomMember>,
    my_actor_id: Option<String>,
    allow_room_mention: bool,
    limit: u32,
) -> Vec<FfiMentionCandidate> {
    let mut raw_ids = std::collections::HashMap::with_capacity(members.len());
    let domain_members: Vec<RoomMember> = members
        .into_iter()
        .map(|m| {
            let aid = stable_actor_id_from_str(&m.actor_id);
            raw_ids.insert(aid, m.actor_id);
            RoomMember {
                actor_id: aid,
                matrix_user_id: m.matrix_user_id,
                display_name: m.display_name,
                avatar_mxc: m.avatar_mxc,
                avatar_monogram: m.avatar_monogram,
                avatar_color_index: m.avatar_color_index,
                role: match m.role {
                    FfiMemberRole::Admin => RoomMemberRole::Admin,
                    FfiMemberRole::Moderator => RoomMemberRole::Moderator,
                    FfiMemberRole::Member => RoomMemberRole::Member,
                    FfiMemberRole::ReadOnly => RoomMemberRole::ReadOnly,
                },
                presence: match m.presence {
                    FfiPresenceState::Online => PresenceState::Online,
                    FfiPresenceState::Unavailable => PresenceState::Unavailable,
                    FfiPresenceState::Offline => PresenceState::Offline,
                },
                is_virtual_contributor: m.is_virtual_contributor,
            }
        })
        .collect();
    let me = my_actor_id.as_deref().map(stable_actor_id_from_str);
    domain_rank_mention_candidates(
        &query,
        &domain_members,
        me,
        allow_room_mention,
        limit as usize,
    )
    .into_iter()
    .map(|c: MentionCandidate| FfiMentionCandidate {
        is_room: c.is_room,
        actor_id: c.actor_id.map(|id| {
            raw_ids
                .get(&id)
                .cloned()
                .unwrap_or_else(|| id.0.to_string())
        }),
        matrix_user_id: c.matrix_user_id,
        display_name: c.display_name,
        insert_label: c.insert_label,
        avatar_mxc: c.avatar_mxc,
        avatar_monogram: c.avatar_monogram,
        avatar_color_index: c.avatar_color_index,
    })
    .collect()
}

#[uniffi::export]
pub fn mention_replacement_text(insert_label: String, text: String, start_byte: u32) -> String {
    domain_mention_replacement_text(&insert_label, &text, start_byte as usize)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCallConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Reconnecting,
    Failed,
}

impl From<CallConnectionState> for FfiCallConnectionState {
    fn from(s: CallConnectionState) -> Self {
        match s {
            CallConnectionState::Disconnected => Self::Disconnected,
            CallConnectionState::Connecting => Self::Connecting,
            CallConnectionState::Connected => Self::Connected,
            CallConnectionState::Reconnecting => Self::Reconnecting,
            CallConnectionState::Failed => Self::Failed,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCallSurfaceMode {
    Hidden,
    Stage,
    MinimizedCard,
}

impl From<CallSurfaceMode> for FfiCallSurfaceMode {
    fn from(m: CallSurfaceMode) -> Self {
        match m {
            CallSurfaceMode::Hidden => Self::Hidden,
            CallSurfaceMode::Stage => Self::Stage,
            CallSurfaceMode::MinimizedCard => Self::MinimizedCard,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiCallLayoutMode {
    Grid,
    Speaker,
    ShareFocus,
}

impl From<FfiCallLayoutMode> for CallLayoutMode {
    fn from(m: FfiCallLayoutMode) -> Self {
        match m {
            FfiCallLayoutMode::Grid => Self::Grid,
            FfiCallLayoutMode::Speaker => Self::Speaker,
            FfiCallLayoutMode::ShareFocus => Self::ShareFocus,
        }
    }
}

impl From<CallLayoutMode> for FfiCallLayoutMode {
    fn from(m: CallLayoutMode) -> Self {
        match m {
            CallLayoutMode::Grid => Self::Grid,
            CallLayoutMode::Speaker => Self::Speaker,
            CallLayoutMode::ShareFocus => Self::ShareFocus,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiScreenShareOptimization {
    SharpText,
    SmoothVideo,
}

impl From<FfiScreenShareOptimization> for ScreenShareOptimization {
    fn from(o: FfiScreenShareOptimization) -> Self {
        match o {
            FfiScreenShareOptimization::SharpText => Self::SharpText,
            FfiScreenShareOptimization::SmoothVideo => Self::SmoothVideo,
        }
    }
}

impl From<ScreenShareOptimization> for FfiScreenShareOptimization {
    fn from(o: ScreenShareOptimization) -> Self {
        match o {
            ScreenShareOptimization::SharpText => Self::SharpText,
            ScreenShareOptimization::SmoothVideo => Self::SmoothVideo,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiScreenShareCapabilities {
    pub can_enumerate_displays: bool,
    pub can_enumerate_windows: bool,
    pub can_capture_system_audio: bool,
    pub can_toggle_cursor: bool,
    pub uses_system_picker_portal: bool,
}

impl From<ScreenShareCapabilities> for FfiScreenShareCapabilities {
    fn from(c: ScreenShareCapabilities) -> Self {
        Self {
            can_enumerate_displays: c.can_enumerate_displays,
            can_enumerate_windows: c.can_enumerate_windows,
            can_capture_system_audio: c.can_capture_system_audio,
            can_toggle_cursor: c.can_toggle_cursor,
            uses_system_picker_portal: c.uses_system_picker_portal,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiScreenShareOptions {
    pub include_system_audio: bool,
    pub show_cursor: bool,
    pub optimization: FfiScreenShareOptimization,
}

impl From<ScreenShareOptions> for FfiScreenShareOptions {
    fn from(o: ScreenShareOptions) -> Self {
        Self {
            include_system_audio: o.include_system_audio,
            show_cursor: o.show_cursor,
            optimization: o.optimization.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCallParticipantView {
    pub id: String,
    pub display_name: String,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub is_local: bool,
    pub is_speaking: bool,
    pub is_muted: bool,
    pub has_camera: bool,
    pub has_screen_share: bool,
}

impl From<CallParticipantView> for FfiCallParticipantView {
    fn from(p: CallParticipantView) -> Self {
        Self {
            id: p.id,
            display_name: p.display_name,
            avatar_mxc: p.avatar_mxc,
            avatar_monogram: p.avatar_monogram,
            avatar_color_index: p.avatar_color_index,
            is_local: p.is_local,
            is_speaking: p.is_speaking,
            is_muted: p.is_muted,
            has_camera: p.has_camera,
            has_screen_share: p.has_screen_share,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiCallSessionView {
    pub room_id: String,
    pub room_title: String,
    pub call_id: String,
    pub connection_state: FfiCallConnectionState,
    pub error_message: Option<String>,
    pub surface_mode: FfiCallSurfaceMode,
    pub layout_mode: FfiCallLayoutMode,
    pub started_at_ms: i64,
    pub is_mic_enabled: bool,
    pub is_camera_enabled: bool,
    pub is_screen_sharing: bool,
    pub sharing_source_title: Option<String>,
    pub participants: Vec<FfiCallParticipantView>,
    pub capabilities: FfiScreenShareCapabilities,
}

impl From<CallSessionView> for FfiCallSessionView {
    fn from(s: CallSessionView) -> Self {
        Self {
            room_id: s.room_id.0.to_string(),
            room_title: s.room_title,
            call_id: s.call_id,
            connection_state: s.connection_state.into(),
            error_message: s.error_message,
            surface_mode: s.surface_mode.into(),
            layout_mode: s.layout_mode.into(),
            started_at_ms: s.started_at_ms,
            is_mic_enabled: s.is_mic_enabled,
            is_camera_enabled: s.is_camera_enabled,
            is_screen_sharing: s.is_screen_sharing,
            sharing_source_title: s.sharing_source_title,
            participants: s.participants.into_iter().map(Into::into).collect(),
            capabilities: s.capabilities.into(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Record)]
pub struct FfiCallLayoutTransition {
    pub layout_mode: FfiCallLayoutMode,
    pub pre_share_layout: Option<FfiCallLayoutMode>,
}

impl From<CallLayoutTransition> for FfiCallLayoutTransition {
    fn from(t: CallLayoutTransition) -> Self {
        Self {
            layout_mode: t.layout_mode.into(),
            pre_share_layout: t.pre_share_layout.map(Into::into),
        }
    }
}

#[uniffi::export]
pub fn reconcile_call_layout_for_screen_share(
    current_layout: FfiCallLayoutMode,
    pre_share_layout: Option<FfiCallLayoutMode>,
    had_active_share: bool,
    has_active_share: bool,
    presenter_changed: bool,
) -> FfiCallLayoutTransition {
    domain_reconcile_call_layout_for_screen_share(
        current_layout.into(),
        pre_share_layout.map(Into::into),
        had_active_share,
        has_active_share,
        presenter_changed,
    )
    .into()
}

#[uniffi::export]
pub fn resolve_call_surface(has_active_call: bool, stage_expanded: bool) -> FfiCallSurfaceMode {
    domain_resolve_call_surface(has_active_call, stage_expanded).into()
}

#[uniffi::export]
pub fn normalize_call_participant_name(raw_name: String, is_local: bool) -> String {
    domain_normalize_call_participant_name(&raw_name, is_local)
}

#[uniffi::export]
pub fn compute_call_grid_columns(participant_count: u32, layout_mode: FfiCallLayoutMode) -> u32 {
    domain_compute_call_grid_columns(participant_count as usize, layout_mode.into())
}

#[uniffi::export]
pub fn can_start_call_in_room(room_kind: FfiRoomKind, peer_is_ai: bool) -> bool {
    let domain_kind = match room_kind {
        FfiRoomKind::Direct => RoomKind::Direct,
        FfiRoomKind::Group => RoomKind::Group,
        FfiRoomKind::Updates => RoomKind::Updates,
        FfiRoomKind::Comments => RoomKind::Comments,
        FfiRoomKind::Discussion => RoomKind::Discussion,
    };
    domain_can_start_call_in_room(domain_kind, peer_is_ai)
}

#[uniffi::export]
pub fn format_call_elapsed_duration(elapsed_secs: u64) -> String {
    domain_format_call_elapsed_duration(elapsed_secs)
}

#[uniffi::export]
pub fn screen_share_target_fps(optimization: FfiScreenShareOptimization) -> u32 {
    ScreenShareOptimization::from(optimization).target_fps()
}

#[uniffi::export]
pub fn infer_mime_type_from_filename(filename: String) -> String {
    domain_infer_mime_type(&filename).to_owned()
}

#[uniffi::export]
pub fn media_kind_for_mime(mime: String) -> FfiMediaKind {
    FfiMediaKind::from_domain(domain_media_kind_for_mime(&mime)).unwrap_or(FfiMediaKind::File)
}

#[uniffi::export]
pub fn format_file_size_label(bytes: u64) -> String {
    domain_format_file_size_label(bytes)
}

#[uniffi::export]
pub fn compute_avatar_color_index(seed: String) -> u8 {
    domain_compute_avatar_color_index(&seed)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiMediaKind {
    Image,
    Video,
    Audio,
    VoiceNote,
    File,
}

impl FfiMediaKind {
    fn from_domain(kind: MediaKind) -> Option<Self> {
        match kind {
            MediaKind::None => None,
            MediaKind::Image => Some(Self::Image),
            MediaKind::Video => Some(Self::Video),
            MediaKind::Audio => Some(Self::Audio),
            MediaKind::VoiceNote => Some(Self::VoiceNote),
            MediaKind::File => Some(Self::File),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiQuickSwitcherKind {
    Chat,
    Folder,
}

impl From<QuickSwitcherKind> for FfiQuickSwitcherKind {
    fn from(k: QuickSwitcherKind) -> Self {
        match k {
            QuickSwitcherKind::Chat => Self::Chat,
            QuickSwitcherKind::Folder => Self::Folder,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiQuickSwitcherItem {
    pub kind: FfiQuickSwitcherKind,
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub icon_emoji: Option<String>,
    pub unread_count: u32,
    pub is_muted: bool,
    pub match_score: u32,
}

impl From<QuickSwitcherItem> for FfiQuickSwitcherItem {
    fn from(i: QuickSwitcherItem) -> Self {
        Self {
            kind: i.kind.into(),
            id: i.id,
            title: i.title,
            subtitle: i.subtitle,
            avatar_mxc: i.avatar_mxc,
            avatar_monogram: i.avatar_monogram,
            avatar_color_index: i.avatar_color_index,
            icon_emoji: i.icon_emoji,
            unread_count: i.unread_count,
            is_muted: i.is_muted,
            match_score: i.match_score,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiRoomKind {
    Direct,
    Group,
    Updates,
    Comments,
    Discussion,
}

impl From<RoomKind> for FfiRoomKind {
    fn from(kind: RoomKind) -> Self {
        match kind {
            RoomKind::Direct => Self::Direct,
            RoomKind::Group => Self::Group,
            RoomKind::Updates => Self::Updates,
            RoomKind::Comments => Self::Comments,
            RoomKind::Discussion => Self::Discussion,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiContainerKind {
    Space,
    Subspace,
    Forum,
    ForumCategory,
    KnowledgeBase,
}

impl From<ContainerKind> for FfiContainerKind {
    fn from(k: ContainerKind) -> Self {
        match k {
            ContainerKind::Space => Self::Space,
            ContainerKind::Subspace => Self::Subspace,
            ContainerKind::Forum => Self::Forum,
            ContainerKind::ForumCategory => Self::ForumCategory,
            ContainerKind::KnowledgeBase => Self::KnowledgeBase,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiPresenceState {
    Online,
    Unavailable,
    Offline,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiActorPresence {
    pub actor_id: String,
    pub presence: FfiPresenceState,
}

impl From<FfiPresenceState> for PresenceState {
    fn from(p: FfiPresenceState) -> Self {
        match p {
            FfiPresenceState::Online => Self::Online,
            FfiPresenceState::Unavailable => Self::Unavailable,
            FfiPresenceState::Offline => Self::Offline,
        }
    }
}

impl From<PresenceState> for FfiPresenceState {
    fn from(p: PresenceState) -> Self {
        match p {
            PresenceState::Online => Self::Online,
            PresenceState::Unavailable => Self::Unavailable,
            PresenceState::Offline => Self::Offline,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiMemberRole {
    Admin,
    Moderator,
    Member,
    ReadOnly,
}

impl From<FfiMemberRole> for RoomMemberRole {
    fn from(r: FfiMemberRole) -> Self {
        match r {
            FfiMemberRole::Admin => Self::Admin,
            FfiMemberRole::Moderator => Self::Moderator,
            FfiMemberRole::Member => Self::Member,
            FfiMemberRole::ReadOnly => Self::ReadOnly,
        }
    }
}

impl From<RoomMemberRole> for FfiMemberRole {
    fn from(r: RoomMemberRole) -> Self {
        match r {
            RoomMemberRole::Admin => Self::Admin,
            RoomMemberRole::Moderator => Self::Moderator,
            RoomMemberRole::Member => Self::Member,
            RoomMemberRole::ReadOnly => Self::ReadOnly,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiPushTransport {
    Apns,
    Fcm,
    WebPush,
}

impl From<FfiPushTransport> for PushTransport {
    fn from(t: FfiPushTransport) -> Self {
        match t {
            FfiPushTransport::Apns => Self::Apns,
            FfiPushTransport::Fcm => Self::Fcm,
            FfiPushTransport::WebPush => Self::WebPush,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiSendState {
    LocalEcho,
    Sent,
    Failed,
}

impl From<SendState> for FfiSendState {
    fn from(s: SendState) -> Self {
        match s {
            SendState::LocalEcho => Self::LocalEcho,
            SendState::Sent => Self::Sent,
            SendState::Failed => Self::Failed,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiReactionGroup {
    pub key: String,
    pub count: u32,
    pub reacted_by_me: bool,
    pub my_reaction_event_id: Option<String>,
    /// Up to 3 display names (e.g. `"You"`, `"Maya Lin"`) hydrated from cached reaction senders.
    #[uniffi(default = [])]
    pub preview_senders: Vec<String>,
}

impl From<ReactionGroup> for FfiReactionGroup {
    fn from(r: ReactionGroup) -> Self {
        Self {
            key: r.key,
            count: r.count,
            reacted_by_me: r.reacted_by_me,
            my_reaction_event_id: r.my_reaction_event_id.map(|id| id.0.to_string()),
            preview_senders: r.preview_senders,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiReactionSender {
    pub emoji_key: String,
    pub actor_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub event_id: String,
    pub timestamp_ms: i64,
}

impl From<ReactionSender> for FfiReactionSender {
    fn from(r: ReactionSender) -> Self {
        Self {
            emoji_key: r.emoji_key,
            actor_id: r.actor_id.0.to_string(),
            display_name: r.display_name,
            avatar_mxc: r.avatar_mxc,
            avatar_monogram: r.avatar_monogram,
            avatar_color_index: r.avatar_color_index,
            event_id: r.event_id.0.to_string(),
            timestamp_ms: r.timestamp_ms,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiMessageReader {
    pub actor_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub read_at_ms: Option<i64>,
}

impl From<MessageReader> for FfiMessageReader {
    fn from(r: MessageReader) -> Self {
        Self {
            actor_id: r.actor_id.0.to_string(),
            display_name: r.display_name,
            avatar_mxc: r.avatar_mxc,
            avatar_monogram: r.avatar_monogram,
            avatar_color_index: r.avatar_color_index,
            read_at_ms: r.read_at_ms,
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiInlineSpan {
    Text {
        text: String,
    },
    Bold {
        text: String,
    },
    Italic {
        text: String,
    },
    Underline {
        text: String,
    },
    Strikethrough {
        text: String,
    },
    Code {
        code: String,
    },
    Spoiler {
        text: String,
    },
    Link {
        label: String,
        url: String,
    },
    StyledLink {
        label: String,
        url: String,
        bold: bool,
        italic: bool,
        underline: bool,
        strikethrough: bool,
    },
}

impl From<InlineSpan> for FfiInlineSpan {
    fn from(s: InlineSpan) -> Self {
        match s {
            InlineSpan::Text(text) => Self::Text { text },
            InlineSpan::Bold(text) => Self::Bold { text },
            InlineSpan::Italic(text) => Self::Italic { text },
            InlineSpan::Underline(text) => Self::Underline { text },
            InlineSpan::Strikethrough(text) => Self::Strikethrough { text },
            InlineSpan::Code(code) => Self::Code { code },
            InlineSpan::Spoiler(text) => Self::Spoiler { text },
            InlineSpan::Link { label, url } => Self::Link { label, url },
            InlineSpan::StyledLink {
                label,
                url,
                bold,
                italic,
                underline,
                strikethrough,
            } => Self::StyledLink {
                label,
                url,
                bold,
                italic,
                underline,
                strikethrough,
            },
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiRichBlock {
    Paragraph {
        spans: Vec<FfiInlineSpan>,
    },
    Quote {
        spans: Vec<FfiInlineSpan>,
    },
    BulletList {
        items: Vec<Vec<FfiInlineSpan>>,
    },
    OrderedList {
        start: u32,
        items: Vec<Vec<FfiInlineSpan>>,
    },
    CodeBlock {
        language: Option<String>,
        code: String,
    },
}

impl From<RichBlock> for FfiRichBlock {
    fn from(b: RichBlock) -> Self {
        match b {
            RichBlock::Paragraph { spans } => Self::Paragraph {
                spans: spans.into_iter().map(Into::into).collect(),
            },
            RichBlock::Quote { spans } => Self::Quote {
                spans: spans.into_iter().map(Into::into).collect(),
            },
            RichBlock::BulletList { items } => Self::BulletList {
                items: items
                    .into_iter()
                    .map(|row| row.into_iter().map(Into::into).collect())
                    .collect(),
            },
            RichBlock::OrderedList { start, items } => Self::OrderedList {
                start,
                items: items
                    .into_iter()
                    .map(|row| row.into_iter().map(Into::into).collect())
                    .collect(),
            },
            RichBlock::CodeBlock { language, code } => Self::CodeBlock { language, code },
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiActorKind {
    User,
    Agent,
    Organization,
    Generic { actor_type: String },
}

impl From<ActorKind> for FfiActorKind {
    fn from(k: ActorKind) -> Self {
        match k {
            ActorKind::User => Self::User,
            ActorKind::Agent => Self::Agent,
            ActorKind::Organization => Self::Organization,
            ActorKind::Generic(actor_type) => Self::Generic { actor_type },
        }
    }
}

#[derive(Debug, Clone, uniffi::Enum)]
pub enum FfiAgentKind {
    Vc,
    Assistant,
    Service,
    Bot,
}

impl From<AgentKind> for FfiAgentKind {
    fn from(k: AgentKind) -> Self {
        match k {
            AgentKind::Vc => Self::Vc,
            AgentKind::Assistant => Self::Assistant,
            AgentKind::Service => Self::Service,
            AgentKind::Bot => Self::Bot,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiActorLink {
    pub id: String,
    pub role: String,
    pub uri: String,
    pub title: Option<String>,
    pub description: Option<String>,
    pub sort_order: i32,
}

impl From<ActorLink> for FfiActorLink {
    fn from(l: ActorLink) -> Self {
        Self {
            id: l.id.to_string(),
            role: l.role,
            uri: l.uri,
            title: l.title,
            description: l.description,
            sort_order: l.sort_order,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiActorCapabilities {
    pub read: bool,
    pub update: bool,
    pub delete: bool,
    pub message: bool,
    pub invite: bool,
}

impl From<ActorCapabilities> for FfiActorCapabilities {
    fn from(c: ActorCapabilities) -> Self {
        Self {
            read: c.read,
            update: c.update,
            delete: c.delete,
            message: c.message,
            invite: c.invite,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiUserContactPolicy {
    AnyRegistered,
    Nobody,
}

impl From<UserContactPolicy> for FfiUserContactPolicy {
    fn from(v: UserContactPolicy) -> Self {
        match v {
            UserContactPolicy::AnyRegistered => Self::AnyRegistered,
            UserContactPolicy::Nobody => Self::Nobody,
        }
    }
}

impl From<FfiUserContactPolicy> for UserContactPolicy {
    fn from(v: FfiUserContactPolicy) -> Self {
        match v {
            FfiUserContactPolicy::AnyRegistered => Self::AnyRegistered,
            FfiUserContactPolicy::Nobody => Self::Nobody,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiProfileVisibility {
    Public,
    Registered,
    Members,
}

impl From<ProfileVisibility> for FfiProfileVisibility {
    fn from(v: ProfileVisibility) -> Self {
        match v {
            ProfileVisibility::Public => Self::Public,
            ProfileVisibility::Registered => Self::Registered,
            ProfileVisibility::Members => Self::Members,
        }
    }
}

impl From<FfiProfileVisibility> for ProfileVisibility {
    fn from(v: FfiProfileVisibility) -> Self {
        match v {
            FfiProfileVisibility::Public => Self::Public,
            FfiProfileVisibility::Registered => Self::Registered,
            FfiProfileVisibility::Members => Self::Members,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiAccountPrivacySettings {
    pub chat_contact: FfiUserContactPolicy,
    pub allow_email_contact: bool,
    pub profile_visibility: FfiProfileVisibility,
    pub show_contribution_roles_publicly: bool,
}

impl From<AccountPrivacySettings> for FfiAccountPrivacySettings {
    fn from(s: AccountPrivacySettings) -> Self {
        Self {
            chat_contact: s.chat_contact.into(),
            allow_email_contact: s.allow_email_contact,
            profile_visibility: s.profile_visibility.into(),
            show_contribution_roles_publicly: s.show_contribution_roles_publicly,
        }
    }
}

impl From<FfiAccountPrivacySettings> for AccountPrivacySettings {
    fn from(s: FfiAccountPrivacySettings) -> Self {
        Self {
            chat_contact: s.chat_contact.into(),
            allow_email_contact: s.allow_email_contact,
            profile_visibility: s.profile_visibility.into(),
            show_contribution_roles_publicly: s.show_contribution_roles_publicly,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FfiSharedContentKind {
    Media,
    Files,
    Links,
}

impl From<SharedContentKind> for FfiSharedContentKind {
    fn from(k: SharedContentKind) -> Self {
        match k {
            SharedContentKind::Media => Self::Media,
            SharedContentKind::Files => Self::Files,
            SharedContentKind::Links => Self::Links,
        }
    }
}

impl From<FfiSharedContentKind> for SharedContentKind {
    fn from(k: FfiSharedContentKind) -> Self {
        match k {
            FfiSharedContentKind::Media => Self::Media,
            FfiSharedContentKind::Files => Self::Files,
            FfiSharedContentKind::Links => Self::Links,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSharedContentCounts {
    pub media_count: u32,
    pub files_count: u32,
    pub links_count: u32,
}

impl From<SharedContentCounts> for FfiSharedContentCounts {
    fn from(c: SharedContentCounts) -> Self {
        Self {
            media_count: c.media_count,
            files_count: c.files_count,
            links_count: c.links_count,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiSharedContentItem {
    pub message_id: String,
    pub room_id: String,
    pub sender_id: String,
    pub sender_name: Option<String>,
    pub timestamp_ms: i64,
    pub kind: FfiSharedContentKind,
    pub media_kind: Option<FfiMediaKind>,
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

impl From<SharedContentItem> for FfiSharedContentItem {
    fn from(i: SharedContentItem) -> Self {
        Self {
            message_id: i.message_id.0.to_string(),
            room_id: i.room_id.0.to_string(),
            sender_id: i.sender_id.0.to_string(),
            sender_name: i.sender_name,
            timestamp_ms: i.timestamp_ms,
            kind: i.kind.into(),
            media_kind: FfiMediaKind::from_domain(i.media_kind),
            mxc_uri: i.mxc_uri,
            mime_type: i.mime_type,
            filename: i.filename,
            width: i.width,
            height: i.height,
            size_bytes: i.size_bytes,
            duration_ms: i.duration_ms,
            is_voice_note: i.is_voice_note,
            url: i.url,
            url_domain: i.url_domain,
            text_snippet: i.text_snippet,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiActorProfile {
    pub id: String,
    pub is_self: bool,
    pub actor_type: String,
    pub kind: FfiActorKind,
    pub handle: Option<String>,
    pub display_name: Option<String>,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub avatar_file_id: Option<String>,
    pub avatar_mxc_uri: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub location_city: Option<String>,
    pub location_country: Option<String>,
    pub location_display: Option<String>,
    pub first_name: Option<String>,
    pub last_name: Option<String>,
    pub email: Option<String>,
    pub phone: Option<String>,
    pub skills: Vec<String>,
    pub keywords: Vec<String>,
    pub agent_kind: Option<FfiAgentKind>,
    pub knowledge_description: Option<String>,
    pub legal_name: Option<String>,
    pub domain: Option<String>,
    pub website: Option<String>,
    pub contact_email: Option<String>,
    pub links: Vec<FfiActorLink>,
    pub can: FfiActorCapabilities,
}

impl From<ActorProfile> for FfiActorProfile {
    fn from(p: ActorProfile) -> Self {
        let location_display = p.location.as_ref().and_then(|l| l.display_string());
        let (location_city, location_country) = match p.location {
            Some(l) => (l.city, l.country),
            None => (None, None),
        };
        Self {
            id: p.id.0.to_string(),
            is_self: p.is_self,
            actor_type: p.actor_type,
            kind: p.kind.into(),
            handle: p.handle,
            display_name: p.display_name,
            tagline: p.tagline,
            description: p.description,
            avatar_file_id: p.avatar_file_id.map(|id| id.to_string()),
            avatar_mxc_uri: p.avatar_mxc_uri,
            avatar_monogram: p.avatar_monogram,
            avatar_color_index: p.avatar_color_index,
            location_city,
            location_country,
            location_display,
            first_name: p.first_name,
            last_name: p.last_name,
            email: p.email,
            phone: p.phone,
            skills: p.skills,
            keywords: p.keywords,
            agent_kind: p.agent_kind.map(Into::into),
            knowledge_description: p.knowledge_description,
            legal_name: p.legal_name,
            domain: p.domain,
            website: p.website,
            contact_email: p.contact_email,
            links: p.links.into_iter().map(Into::into).collect(),
            can: p.can.into(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiUpdateActorProfileInput {
    pub display_name: Option<String>,
    pub tagline: Option<String>,
    pub description: Option<String>,
    pub handle: Option<String>,
    pub first_name: Option<String>,
    pub last_name: Option<String>,
    pub phone: Option<String>,
}

impl From<FfiUpdateActorProfileInput> for UpdateActorProfileInput {
    fn from(i: FfiUpdateActorProfileInput) -> Self {
        Self {
            display_name: i.display_name,
            tagline: i.tagline,
            description: i.description,
            handle: i.handle,
            first_name: i.first_name,
            last_name: i.last_name,
            phone: i.phone,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTimelineItem {
    pub id: String,
    pub matrix_event_id: String,
    pub room_id: String,
    pub sender_id: String,
    pub sender_name: Option<String>,
    pub sender_avatar_mxc: Option<String>,
    pub sender_avatar_monogram: String,
    pub sender_avatar_color_index: u8,
    #[uniffi(default = false)]
    pub sender_is_virtual_contributor: bool,
    pub timestamp_ms: i64,
    pub body_plain: String,
    pub body_html: Option<String>,
    pub rich_blocks: Vec<FfiRichBlock>,
    /// Display-ready rich blocks with any redundant leading partial-quote block stripped when
    /// `reply_quote_excerpt` is present (while `rich_blocks` and `body_plain` stay unstripped
    /// for backward compatibility, Edit, and Copy).
    #[uniffi(default = [])]
    pub display_rich_blocks: Vec<FfiRichBlock>,
    pub mentioned_user_ids: Vec<String>,
    pub mentions_room: bool,
    pub media_mxc_uri: Option<String>,
    pub media_mime_type: Option<String>,
    pub media_filename: Option<String>,
    #[uniffi(default = None)]
    pub media_kind: Option<FfiMediaKind>,
    #[uniffi(default = None)]
    pub media_width: Option<u32>,
    #[uniffi(default = None)]
    pub media_height: Option<u32>,
    #[uniffi(default = None)]
    pub media_size_bytes: Option<u64>,
    #[uniffi(default = None)]
    pub media_duration_ms: Option<u64>,
    pub is_voice_note: bool,
    pub is_redacted: bool,
    pub is_edited: bool,
    pub reply_to_id: Option<String>,
    #[uniffi(default = None)]
    pub reply_sender_name: Option<String>,
    #[uniffi(default = None)]
    pub reply_preview_snippet: Option<String>,
    #[uniffi(default = None)]
    pub reply_quote_excerpt: Option<String>,
    pub thread_root_id: Option<String>,
    pub thread_reply_count: u32,
    pub reactions: Vec<FfiReactionGroup>,
    pub send_state: FfiSendState,
    pub local_echo_id: Option<String>,
    pub server_ts_observed: bool,
    #[uniffi(default = false)]
    pub is_grouped_with_previous: bool,
    #[uniffi(default = false)]
    pub starts_new_day_utc: bool,
}

impl From<TimelineItem> for FfiTimelineItem {
    fn from(t: TimelineItem) -> Self {
        let media_kind = FfiMediaKind::from_domain(MediaKind::from_content(&t.content));
        let (media_width, media_height, media_size_bytes, media_duration_ms) = match &t.content {
            MessageContent::Image { media, .. }
            | MessageContent::Video { media, .. }
            | MessageContent::Audio { media, .. }
            | MessageContent::File { media, .. } => (
                media.width,
                media.height,
                media.size_bytes,
                media.duration_ms,
            ),
            MessageContent::Text(_) | MessageContent::Call(_) | MessageContent::Redacted => {
                (None, None, None, None)
            }
        };
        let has_reply_quote_excerpt = t
            .reply_to
            .as_ref()
            .and_then(|r| r.quoted_excerpt.as_ref())
            .is_some();
        let (
            body_plain,
            body_html,
            rich_blocks,
            display_rich_blocks,
            mentioned_user_ids,
            mentions_room,
            media_mxc_uri,
            media_mime_type,
            media_filename,
            is_voice_note,
            is_redacted,
        ) = match t.content {
            MessageContent::Text(b) => {
                let raw_blocks = parse_message_blocks(&b);
                let display_blocks = if has_reply_quote_excerpt {
                    strip_leading_reply_quote_blocks(raw_blocks.clone())
                } else {
                    raw_blocks.clone()
                };
                let blocks: Vec<FfiRichBlock> = raw_blocks.into_iter().map(Into::into).collect();
                let display_blocks: Vec<FfiRichBlock> =
                    display_blocks.into_iter().map(Into::into).collect();
                let mentioned_user_ids = b
                    .mentions
                    .user_ids
                    .into_iter()
                    .map(|id| id.0.to_string())
                    .collect();
                (
                    b.plain,
                    b.html,
                    blocks,
                    display_blocks,
                    mentioned_user_ids,
                    b.mentions.room,
                    None,
                    None,
                    None,
                    false,
                    false,
                )
            }
            MessageContent::Image { caption, media }
            | MessageContent::File { caption, media }
            | MessageContent::Video { caption, media } => {
                let blocks: Vec<FfiRichBlock> = caption
                    .as_ref()
                    .map(|c| {
                        parse_message_blocks(c)
                            .into_iter()
                            .map(Into::into)
                            .collect()
                    })
                    .unwrap_or_default();
                let (plain, html, mentioned_user_ids, mentions_room) = match caption {
                    Some(c) => (
                        c.plain,
                        c.html,
                        c.mentions
                            .user_ids
                            .into_iter()
                            .map(|id| id.0.to_string())
                            .collect(),
                        c.mentions.room,
                    ),
                    None => (String::new(), None, Vec::new(), false),
                };
                (
                    plain,
                    html,
                    blocks.clone(),
                    blocks,
                    mentioned_user_ids,
                    mentions_room,
                    Some(media.mxc_uri),
                    media.mime_type,
                    media.filename,
                    false,
                    false,
                )
            }
            MessageContent::Audio {
                caption,
                media,
                is_voice_note,
            } => {
                let blocks: Vec<FfiRichBlock> = caption
                    .as_ref()
                    .map(|c| {
                        parse_message_blocks(c)
                            .into_iter()
                            .map(Into::into)
                            .collect()
                    })
                    .unwrap_or_default();
                let (plain, html, mentioned_user_ids, mentions_room) = match caption {
                    Some(c) => (
                        c.plain,
                        c.html,
                        c.mentions
                            .user_ids
                            .into_iter()
                            .map(|id| id.0.to_string())
                            .collect(),
                        c.mentions.room,
                    ),
                    None => (String::new(), None, Vec::new(), false),
                };
                (
                    plain,
                    html,
                    blocks.clone(),
                    blocks,
                    mentioned_user_ids,
                    mentions_room,
                    Some(media.mxc_uri),
                    media.mime_type,
                    media.filename,
                    is_voice_note,
                    false,
                )
            }
            MessageContent::Call(c) => (
                c.display_text().to_string(),
                None,
                Vec::new(),
                Vec::new(),
                Vec::new(),
                false,
                None,
                None,
                None,
                false,
                false,
            ),
            MessageContent::Redacted => (
                String::new(),
                None,
                Vec::new(),
                Vec::new(),
                Vec::new(),
                false,
                None,
                None,
                None,
                false,
                true,
            ),
        };

        let (reply_to_id, reply_sender_name, reply_preview_snippet, reply_quote_excerpt) =
            match t.reply_to {
                Some(r) => (
                    Some(r.target_message_id.0.to_string()),
                    r.sender_name,
                    if r.snippet.is_empty() {
                        None
                    } else {
                        Some(r.snippet)
                    },
                    r.quoted_excerpt,
                ),
                None => (None, None, None, None),
            };

        Self {
            id: t.id.0.to_string(),
            matrix_event_id: t.matrix_event_id,
            room_id: t.room_id.0.to_string(),
            sender_id: t.sender_id.0.to_string(),
            sender_name: t.sender_name,
            sender_avatar_mxc: t.sender_avatar_mxc,
            sender_avatar_monogram: t.sender_avatar_monogram,
            sender_avatar_color_index: t.sender_avatar_color_index,
            sender_is_virtual_contributor: t.sender_is_virtual_contributor,
            timestamp_ms: t.timestamp_ms,
            body_plain,
            body_html,
            rich_blocks,
            display_rich_blocks,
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
            is_edited: t.is_edited,
            reply_to_id,
            reply_sender_name,
            reply_preview_snippet,
            reply_quote_excerpt,
            thread_root_id: t.thread_root_id.map(|id| id.0.to_string()),
            thread_reply_count: t.thread_summary.map(|s| s.reply_count).unwrap_or(0),
            reactions: t.reactions.into_iter().map(Into::into).collect(),
            send_state: t.send_state.into(),
            local_echo_id: t.local_echo_id.map(|id| id.0.to_string()),
            server_ts_observed: t.server_ts_observed,
            is_grouped_with_previous: false,
            starts_new_day_utc: false,
        }
    }
}

fn map_timeline_items_with_presentation(items: Vec<TimelineItem>) -> Vec<FfiTimelineItem> {
    let presentations = compute_timeline_presentation(&items);
    items
        .into_iter()
        .zip(presentations)
        .map(|(item, pres)| {
            let mut ffi_item = FfiTimelineItem::from(item);
            ffi_item.is_grouped_with_previous = pres.is_grouped_with_previous;
            ffi_item.starts_new_day_utc = pres.starts_new_day_utc;
            ffi_item
        })
        .collect()
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiTimelinePage {
    pub items: Vec<FfiTimelineItem>,
    pub next_batch: Option<String>,
    pub persisted_main_item_ids: Vec<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSearchHit {
    pub room_id: String,
    pub message: FfiTimelineItem,
    pub rank: f32,
    pub events_before: Vec<FfiTimelineItem>,
    pub events_after: Vec<FfiTimelineItem>,
}

impl From<SearchHit> for FfiSearchHit {
    fn from(h: SearchHit) -> Self {
        Self {
            room_id: h.room_id.0.to_string(),
            message: h.message.into(),
            rank: h.rank,
            events_before: h.events_before.into_iter().map(Into::into).collect(),
            events_after: h.events_after.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSearchResults {
    pub hits: Vec<FfiSearchHit>,
    pub approximate_count: u64,
    pub next_batch: Option<String>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiActiveCallMembership {
    pub actor_id: String,
    pub event_id: Option<String>,
    pub call_id: String,
}

impl From<alkemio_domain::ActiveCallMembership> for FfiActiveCallMembership {
    fn from(m: alkemio_domain::ActiveCallMembership) -> Self {
        Self {
            actor_id: m.actor_id.0.to_string(),
            event_id: m.event_id,
            call_id: m.call_id,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRoomSummary {
    pub id: String,
    pub matrix_room_id: String,
    pub kind: FfiRoomKind,
    pub title: String,
    pub topic: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub unread_count: u32,
    pub highlight_count: u32,
    pub last_message_id: Option<String>,
    pub last_message_preview: Option<String>,
    pub last_message_ts_ms: Option<i64>,
    pub typing_actor_ids: Vec<String>,
    #[uniffi(default = [])]
    pub typing_names: Vec<String>,
    pub is_pinned: bool,
    pub is_muted: bool,
    pub is_archived: bool,
    pub is_marked_unread: bool,
    pub draft_text: Option<String>,
    #[uniffi(default = None)]
    pub peer_presence: Option<FfiPresenceState>,
    pub fully_read_event_id: Option<String>,
    pub fully_read_up_to_ts_ms: Option<i64>,
    pub peer_read_event_id: Option<String>,
    pub peer_read_up_to_ts_ms: Option<i64>,
    pub direct_peer_id: Option<String>,
    pub is_virtual_contributor: bool,
    pub can_edit_info: bool,
    pub can_invite: bool,
    pub can_kick_ban: bool,
    pub can_manage_roles: bool,
    pub can_reset_conversation: bool,
    pub active_call_id: Option<String>,
    pub active_call_participants: Vec<String>,
    pub active_call_memberships: Vec<FfiActiveCallMembership>,
    #[uniffi(default = [])]
    pub folder_ids: Vec<String>,
}

impl From<RoomSummary> for FfiRoomSummary {
    fn from(r: RoomSummary) -> Self {
        Self {
            id: r.id.0.to_string(),
            matrix_room_id: r.matrix_room_id,
            kind: r.kind.into(),
            title: r.title,
            topic: r.topic,
            avatar_mxc: r.avatar_mxc,
            avatar_monogram: r.avatar_monogram,
            avatar_color_index: r.avatar_color_index,
            unread_count: r.unread_count,
            highlight_count: r.highlight_count,
            last_message_id: r.last_message_id.map(|id| id.0.to_string()),
            last_message_preview: r.last_message_preview,
            last_message_ts_ms: r.last_message_ts_ms,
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
            draft_text: r.draft_text,
            peer_presence: r.peer_presence.map(Into::into),
            fully_read_event_id: r.fully_read_event_id.map(|id| id.0.to_string()),
            fully_read_up_to_ts_ms: r.fully_read_up_to_ts_ms,
            peer_read_event_id: r.peer_read_event_id.map(|id| id.0.to_string()),
            peer_read_up_to_ts_ms: r.peer_read_up_to_ts_ms,
            direct_peer_id: r.direct_peer_id.map(|id| id.0.to_string()),
            is_virtual_contributor: r.is_virtual_contributor,
            can_edit_info: r.capabilities.can_edit_info,
            can_invite: r.capabilities.can_invite,
            can_kick_ban: r.capabilities.can_kick_ban,
            can_manage_roles: r.capabilities.can_manage_roles,
            can_reset_conversation: r.capabilities.can_reset_conversation,
            active_call_id: r.active_call_id,
            active_call_participants: r
                .active_call_participants
                .into_iter()
                .map(|a| a.0.to_string())
                .collect(),
            active_call_memberships: r
                .active_call_memberships
                .into_iter()
                .map(Into::into)
                .collect(),
            folder_ids: r.folder_ids.into_iter().map(|id| id.0).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiUrlPreview {
    pub url: String,
    pub canonical_url: String,
    pub site_name: Option<String>,
    pub title: Option<String>,
    pub description: Option<String>,
    /// Local cached thumbnail file path downloaded through Rust's pinned, redirect-checked
    /// SSRF-safe fetcher (`media_cache`); never a raw unpinned remote URL.
    pub image_local_path: Option<String>,
}

impl From<UrlPreview> for FfiUrlPreview {
    fn from(p: UrlPreview) -> Self {
        Self {
            url: p.url,
            canonical_url: p.canonical_url,
            site_name: p.site_name,
            title: p.title,
            description: p.description,
            image_local_path: p.image_local_path,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiBreadcrumbItem {
    pub entity_id: String,
    pub kind: FfiContainerKind,
    pub title: String,
}

impl From<BreadcrumbItem> for FfiBreadcrumbItem {
    fn from(b: BreadcrumbItem) -> Self {
        Self {
            entity_id: b.entity_id.to_string(),
            kind: b.kind.into(),
            title: b.title,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiHierarchyNode {
    pub id: String,
    pub parent_id: Option<String>,
    pub kind: FfiContainerKind,
    pub title: String,
    pub avatar_mxc: Option<String>,
    pub unread_count: u32,
    pub mention_count: u32,
}

impl From<HierarchyNode> for FfiHierarchyNode {
    fn from(n: HierarchyNode) -> Self {
        Self {
            id: n.id.to_string(),
            parent_id: n.parent_id.map(|id| id.to_string()),
            kind: n.kind.into(),
            title: n.title,
            avatar_mxc: n.avatar_mxc,
            unread_count: n.unread_count,
            mention_count: n.mention_count,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiHierarchyScope {
    pub current: Option<FfiHierarchyNode>,
    pub breadcrumb: Vec<FfiBreadcrumbItem>,
    pub direct_rooms: Vec<FfiRoomSummary>,
    pub child_subspaces: Vec<FfiHierarchyNode>,
    pub child_forums: Vec<FfiHierarchyNode>,
}

impl From<HierarchyScope> for FfiHierarchyScope {
    fn from(s: HierarchyScope) -> Self {
        Self {
            current: s.current.map(Into::into),
            breadcrumb: s.breadcrumb.into_iter().map(Into::into).collect(),
            direct_rooms: s.direct_rooms.into_iter().map(Into::into).collect(),
            child_subspaces: s.child_subspaces.into_iter().map(Into::into).collect(),
            child_forums: s.child_forums.into_iter().map(Into::into).collect(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiRoomMember {
    pub actor_id: String,
    pub matrix_user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
    pub role: FfiMemberRole,
    pub presence: FfiPresenceState,
    #[uniffi(default = false)]
    pub is_virtual_contributor: bool,
}

impl From<RoomMember> for FfiRoomMember {
    fn from(m: RoomMember) -> Self {
        Self {
            actor_id: m.actor_id.0.to_string(),
            matrix_user_id: m.matrix_user_id,
            display_name: m.display_name,
            avatar_mxc: m.avatar_mxc,
            avatar_monogram: m.avatar_monogram,
            avatar_color_index: m.avatar_color_index,
            role: m.role.into(),
            presence: m.presence.into(),
            is_virtual_contributor: m.is_virtual_contributor,
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiUserDirectoryEntry {
    pub actor_id: String,
    pub matrix_user_id: String,
    pub display_name: Option<String>,
    pub avatar_mxc: Option<String>,
    pub avatar_monogram: String,
    pub avatar_color_index: u8,
}

impl From<UserDirectoryEntry> for FfiUserDirectoryEntry {
    fn from(u: UserDirectoryEntry) -> Self {
        Self {
            actor_id: u.actor_id.0.to_string(),
            matrix_user_id: u.matrix_user_id,
            display_name: u.display_name,
            avatar_mxc: u.avatar_mxc,
            avatar_monogram: u.avatar_monogram,
            avatar_color_index: u.avatar_color_index,
        }
    }
}

/// Exact UTF-8 byte range `[start_utf8..end_utf8)` in `plain`.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiByteRange {
    pub start_utf8: u32,
    pub end_utf8: u32,
}

/// Exact UTF-8 byte range `[start_utf8..end_utf8)` in `plain` bound to a mentioned actor.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiMentionSpan {
    pub start_utf8: u32,
    pub end_utf8: u32,
    pub actor_uuid: String,
}

/// Exact UTF-8 byte range `[start_utf8..end_utf8)` in `plain` bound to a preserved non-mention
/// hyperlink URL (e.g. a `matrix.to` profile link not in `m.mentions`).
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FfiLinkSpan {
    pub start_utf8: u32,
    pub end_utf8: u32,
    pub url: String,
}

/// Checks each UTF-8 byte range in `plain` against the authoritative Rust Markdown parser and
/// returns `true` iff that range lies strictly inside visible prose (outside fenced code blocks,
/// inline backtick code spans, spoilers, Markdown links, and substrings of bare URLs).
#[uniffi::export]
pub fn check_markdown_prose_ranges(plain: String, ranges: Vec<FfiByteRange>) -> Vec<bool> {
    let byte_ranges: Vec<(usize, usize)> = ranges
        .iter()
        .map(|r| (r.start_utf8 as usize, r.end_utf8 as usize))
        .collect();
    domain_check_prose_ranges(&plain, &byte_ranges)
}

/// Checks each UTF-8 byte range in `plain` against the authoritative Rust Markdown parser and
/// returns `true` iff that range matches an exact live Markdown `[label](url)` link (strictly
/// outside fenced code blocks, inline code, spoilers, and flat styled spans like `**[label](url)**`).
#[uniffi::export]
pub fn check_markdown_link_ranges(plain: String, ranges: Vec<FfiByteRange>) -> Vec<bool> {
    let byte_ranges: Vec<(usize, usize)> = ranges
        .iter()
        .map(|r| (r.start_utf8 as usize, r.end_utf8 as usize))
        .collect();
    domain_check_link_ranges(&plain, &byte_ranges)
}

/// Parses a message's plain/HTML body for edit reconstruction, collapsing any inner styling runs
/// within each single HTML `<a>...</a>` element into one `FfiInlineSpan::Link` while keeping
/// separate adjacent `<a>` elements distinct.
#[uniffi::export]
pub fn parse_message_blocks_for_edit(plain: String, html: Option<String>) -> Vec<FfiRichBlock> {
    domain_parse_blocks_for_edit(&plain, html.as_deref())
        .into_iter()
        .map(FfiRichBlock::from)
        .collect()
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiSendMediaRequest {
    pub room_uuid: String,
    pub local_path: String,
    pub filename: String,
    pub mime_type: String,
    pub caption_plain: Option<String>,
    pub is_voice_note: bool,
    pub reply_to_uuid: Option<String>,
    pub thread_root_uuid: Option<String>,
    pub mention_user_ids: Vec<String>,
    pub mention_room: bool,
    pub clear_draft_rev: Option<u64>,
    pub expected_membership_gen: Option<i64>,
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiOutboxReceipt {
    pub txn_id: String,
    pub local_echo_id: String,
}

impl From<OutboxItem> for FfiOutboxReceipt {
    fn from(o: OutboxItem) -> Self {
        Self {
            txn_id: o.txn_id.to_string(),
            local_echo_id: o.local_echo_id.0.to_string(),
        }
    }
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct FfiLiveKitJoin {
    pub room_id: String,
    pub call_id: String,
    pub livekit_url: String,
    pub jwt: String,
    pub member_event_id: Option<String>,
    pub join_token: String,
}

impl From<LiveKitJoinCredentials> for FfiLiveKitJoin {
    fn from(c: LiveKitJoinCredentials) -> Self {
        Self {
            room_id: c.room_id.0.to_string(),
            call_id: c.call_id,
            livekit_url: c.livekit_url,
            jwt: c.jwt,
            member_event_id: c.member_event_id,
            join_token: c.join_token,
        }
    }
}

/// Cancellable event subscription handle returned to native UI shells.
/// Calling `cancel()` or dropping the handle signals the forwarding task asynchronously;
/// a native `on_event` callback already executing may finish before the listener is dropped.
#[derive(uniffi::Object)]
pub struct FfiSubscription {
    stop_tx: watch::Sender<bool>,
}

#[uniffi::export]
impl FfiSubscription {
    /// Signals asynchronous cancellation of the event forwarding task.
    pub fn cancel(&self) {
        let _ = self.stop_tx.send(true);
    }
}

impl Drop for FfiSubscription {
    fn drop(&mut self) {
        let _ = self.stop_tx.send(true);
    }
}

#[derive(uniffi::Object)]
pub struct AlkemioClient {
    engine: Arc<MessengerEngine>,
}

#[uniffi::export(async_runtime = "tokio")]
impl AlkemioClient {
    #[uniffi::constructor]
    pub fn new(
        config: FfiEngineConfig,
        secure_store: Box<dyn FfiSecureStore>,
    ) -> Result<Arc<Self>, FfiError> {
        init_tracing();
        let homeserver_url =
            Url::parse(&config.homeserver_url).map_err(|e| FfiError::InvalidArgument {
                message: format!("invalid homeserver_url: {e}"),
            })?;
        let graphql_url =
            Url::parse(&config.graphql_url).map_err(|e| FfiError::InvalidArgument {
                message: format!("invalid graphql_url: {e}"),
            })?;
        let redirect_uri =
            Url::parse(&config.oauth_redirect_uri).map_err(|e| FfiError::InvalidArgument {
                message: format!("invalid oauth_redirect_uri: {e}"),
            })?;

        let engine_config = EngineConfig::new(
            homeserver_url,
            graphql_url,
            config.server_name,
            PathBuf::from(config.data_dir),
            OidcConfig {
                client_id: config.oauth_client_id,
                redirect_uri,
                ..OidcConfig::default()
            },
        );

        let store: Arc<dyn SecureStore> = Arc::new(SecureStoreBridge(secure_store));
        let engine = MessengerEngine::new(engine_config, store)?;
        Ok(Arc::new(Self {
            engine: Arc::new(engine),
        }))
    }

    /// Subscribes a native UI listener (`@Observable` / `StateFlow`) to the engine's reactive
    /// stream and returns a cancellable `FfiSubscription` handle.
    pub async fn subscribe_events(
        &self,
        listener: Box<dyn FfiEventListener>,
    ) -> Result<Arc<FfiSubscription>, FfiError> {
        self.subscribe_core_events(move |event| {
            if let Some(mapped) = event.and_then(map_core_event) {
                listener.on_event(mapped);
            }
        })
    }

    // ---- Auth & Sync ----

    pub async fn begin_login(&self) -> Result<FfiLoginRequest, FfiError> {
        let req = self.engine.begin_login().await?;
        Ok(FfiLoginRequest {
            authorize_url: req.authorize_url.to_string(),
            state: req.state,
            device_id: req.device_id.0,
        })
    }

    /// Completes OAuth 2.0 PKCE login and resolves the verified Matrix user & device via
    /// `GET /_matrix/client/v3/account/whoami`.
    pub async fn complete_login(&self, code: String, state: String) -> Result<(), FfiError> {
        self.engine.complete_login(&code, &state).await?;
        Ok(())
    }

    pub async fn restore_session(&self) -> Result<bool, FfiError> {
        Ok(self.engine.restore_session().await?.is_some())
    }

    pub async fn start_sync(&self) -> Result<(), FfiError> {
        self.engine.start_sync().await?;
        Ok(())
    }

    pub async fn stop_sync(&self) {
        self.engine.stop_sync().await;
    }

    /// Reversible admission-fenced shutdown: drains in-flight login exchanges/revocations and
    /// OAuth token rotations and retries dirty credential persistence before stopping workers.
    /// Pass `timeout_ms` from OS termination hooks so a stalled OAuth request times out cleanly
    /// and prompts the user (`Retry` / `Cancel` / `Quit Anyway`) while workers stay live.
    pub async fn shutdown(&self, timeout_ms: Option<u64>) -> Result<(), FfiError> {
        let timeout = timeout_ms.map(std::time::Duration::from_millis);
        self.engine.shutdown_with_timeout(timeout).await?;
        Ok(())
    }

    /// Explicit forced terminal shutdown ("Quit Anyway"): never waits on stalled network OAuth
    /// calls or workers; closes immediately with best-effort synchronous credential flush.
    pub async fn force_shutdown(&self) {
        self.engine.force_shutdown().await;
    }

    // ---- Instant Local-First Reads ----

    pub fn cached_conversations(
        &self,
        filter: FfiChatFilter,
        include_archived: bool,
    ) -> Result<Vec<FfiRoomSummary>, FfiError> {
        let rooms = self
            .engine
            .cached_conversations(&filter.into(), include_archived)?;
        Ok(rooms.into_iter().map(Into::into).collect())
    }

    pub fn badge_summary(&self) -> Result<FfiBadgeSummary, FfiError> {
        Ok(self.engine.badge_summary()?.into())
    }

    pub fn app_preferences(&self) -> Result<FfiAppPreferences, FfiError> {
        Ok(self.engine.app_preferences()?.into())
    }

    pub async fn update_app_preferences(
        &self,
        preferences: FfiAppPreferences,
    ) -> Result<FfiAppPreferences, FfiError> {
        Ok(self
            .engine
            .update_app_preferences(preferences.into())
            .await?
            .into())
    }

    pub fn effective_badge_count(&self) -> Result<u32, FfiError> {
        Ok(self.engine.effective_badge_count()?)
    }

    pub fn top_reaction_emojis(&self, limit: u32) -> Result<Vec<String>, FfiError> {
        Ok(self.engine.top_reaction_emojis(limit)?)
    }

    pub async fn list_alkemio_notifications(
        &self,
        first: u32,
        after: Option<String>,
    ) -> Result<FfiAlkemioNotificationsPage, FfiError> {
        Ok(self
            .engine
            .list_alkemio_notifications(first, after.as_deref())
            .await?
            .into())
    }

    pub async fn mark_alkemio_notifications_read(
        &self,
        notification_uuids: Vec<String>,
    ) -> Result<u32, FfiError> {
        let ids = notification_uuids
            .iter()
            .map(|raw| parse_uuid(raw, "notification_uuid"))
            .collect::<Result<Vec<_>, _>>()?;
        Ok(self.engine.mark_alkemio_notifications_read(&ids).await?)
    }

    pub async fn mark_alkemio_notifications_unread(
        &self,
        notification_uuids: Vec<String>,
    ) -> Result<u32, FfiError> {
        let ids = notification_uuids
            .iter()
            .map(|raw| parse_uuid(raw, "notification_uuid"))
            .collect::<Result<Vec<_>, _>>()?;
        Ok(self.engine.mark_alkemio_notifications_unread(&ids).await?)
    }

    pub fn list_chat_folders(&self) -> Result<Vec<FfiChatFolderSummary>, FfiError> {
        Ok(self
            .engine
            .list_chat_folders()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn quick_switcher_search(
        &self,
        query: String,
        limit: u32,
    ) -> Result<Vec<FfiQuickSwitcherItem>, FfiError> {
        Ok(self
            .engine
            .quick_switcher_search(&query, limit as usize)?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub async fn create_chat_folder(
        &self,
        title: String,
        icon_emoji: Option<String>,
        room_uuids: Vec<String>,
    ) -> Result<FfiChatFolder, FfiError> {
        let room_ids = room_uuids
            .iter()
            .map(|raw| parse_uuid(raw, "room_uuid").map(RoomId))
            .collect::<Result<Vec<_>, _>>()?;
        Ok(self
            .engine
            .create_chat_folder(title, icon_emoji, room_ids)
            .await?
            .into())
    }

    pub async fn update_chat_folder(
        &self,
        folder_id: String,
        title: Option<String>,
        icon_emoji: Option<String>,
        clear_icon: bool,
        is_hidden: Option<bool>,
        shows_unread_count: Option<bool>,
    ) -> Result<FfiChatFolder, FfiError> {
        let icon_patch = if clear_icon {
            Some(None)
        } else {
            icon_emoji.map(Some)
        };
        Ok(self
            .engine
            .update_chat_folder(
                ChatFolderId(folder_id),
                title,
                icon_patch,
                is_hidden,
                shows_unread_count,
            )
            .await?
            .into())
    }

    pub async fn delete_chat_folder(&self, folder_id: String) -> Result<(), FfiError> {
        self.engine
            .delete_chat_folder(ChatFolderId(folder_id))
            .await?;
        Ok(())
    }

    pub async fn reorder_chat_folders(
        &self,
        ordered_folder_ids: Vec<String>,
    ) -> Result<(), FfiError> {
        let ids = ordered_folder_ids.into_iter().map(ChatFolderId).collect();
        self.engine.reorder_chat_folders(ids).await?;
        Ok(())
    }

    pub async fn set_chat_folder_membership(
        &self,
        folder_id: String,
        room_uuid: String,
        is_member: bool,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine
            .set_chat_folder_membership(ChatFolderId(folder_id), room_id, is_member)
            .await?;
        Ok(())
    }

    pub async fn mark_folder_read(&self, folder_id: String) -> Result<u32, FfiError> {
        Ok(self
            .engine
            .mark_folder_read(ChatFolderId(folder_id))
            .await?)
    }

    pub async fn sync_chat_folders_from_server(&self) -> Result<bool, FfiError> {
        Ok(self.engine.sync_chat_folders_from_server().await?)
    }

    pub fn cached_timeline(
        &self,
        room_uuid: String,
        before_ts_ms: Option<i64>,
        limit: u32,
    ) -> Result<Vec<FfiTimelineItem>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let items = self
            .engine
            .cached_timeline(room_id, before_ts_ms, limit as usize)?;
        Ok(map_timeline_items_with_presentation(items))
    }

    pub fn cached_message(
        &self,
        room_uuid: String,
        event_uuid: String,
    ) -> Result<Option<FfiTimelineItem>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let event_id = MessageId(parse_uuid(&event_uuid, "event_uuid")?);
        Ok(self
            .engine
            .cached_message(room_id, event_id)?
            .map(Into::into))
    }

    pub fn cached_thread(
        &self,
        room_uuid: String,
        thread_root_uuid: String,
        limit: u32,
    ) -> Result<Vec<FfiTimelineItem>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let root_id = MessageId(parse_uuid(&thread_root_uuid, "thread_root_uuid")?);
        let items = self
            .engine
            .cached_thread(room_id, root_id, limit as usize)?;
        Ok(items.into_iter().map(Into::into).collect())
    }

    pub fn load_hierarchy_scope(
        &self,
        scope_uuid: Option<String>,
    ) -> Result<FfiHierarchyScope, FfiError> {
        let id = scope_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "scope_uuid"))
            .transpose()?;
        Ok(self.engine.load_hierarchy_scope(id)?.into())
    }

    pub fn room_membership_gen(&self, room_uuid: String) -> Result<Option<i64>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        Ok(self.engine.room_membership_gen(room_id)?)
    }

    pub fn save_draft(
        &self,
        room_uuid: String,
        text: String,
        reply_to_uuid: Option<String>,
        thread_root_uuid: Option<String>,
        editing_uuid: Option<String>,
    ) -> Result<u64, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let reply_to_message_id = reply_to_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "reply_to_uuid").map(MessageId))
            .transpose()?;
        let thread_root_id = thread_root_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "thread_root_uuid").map(MessageId))
            .transpose()?;
        let editing_message_id = editing_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "editing_uuid").map(MessageId))
            .transpose()?;

        let rev = self.engine.save_draft(&Draft {
            room_id,
            text,
            reply_to_message_id,
            thread_root_id,
            editing_message_id,
            updated_at_ms: now_ms(),
        })?;
        Ok(rev)
    }

    pub fn get_thread_draft(
        &self,
        room_uuid: String,
        thread_root_uuid: String,
    ) -> Result<Option<String>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let thread_root_id = MessageId(parse_uuid(&thread_root_uuid, "thread_root_uuid")?);
        Ok(self.engine.get_thread_draft(room_id, thread_root_id)?)
    }

    pub fn save_thread_draft(
        &self,
        room_uuid: String,
        thread_root_uuid: String,
        text: String,
    ) -> Result<u64, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let thread_root_id = MessageId(parse_uuid(&thread_root_uuid, "thread_root_uuid")?);
        Ok(self
            .engine
            .save_thread_draft(room_id, thread_root_id, &text)?)
    }

    pub fn clear_thread_draft(
        &self,
        room_uuid: String,
        thread_root_uuid: String,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let thread_root_id = MessageId(parse_uuid(&thread_root_uuid, "thread_root_uuid")?);
        self.engine.clear_thread_draft(room_id, thread_root_id)?;
        Ok(())
    }

    // ---- Messaging, Threads, Outbox & Ephemeral State ----

    #[allow(clippy::too_many_arguments)]
    pub async fn send_text_message(
        &self,
        room_uuid: String,
        plain: String,
        html: Option<String>,
        reply_to_uuid: Option<String>,
        thread_root_uuid: Option<String>,
        mention_user_ids: Vec<String>,
        mention_spans: Vec<FfiMentionSpan>,
        mention_room: bool,
    ) -> Result<FfiOutboxReceipt, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let reply_to = reply_to_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "reply_to_uuid").map(MessageId))
            .transpose()?;
        let thread_root = thread_root_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "thread_root_uuid").map(MessageId))
            .transpose()?;
        let mentions = parse_mentions(&mention_user_ids, mention_room)?;
        let parsed_spans = parse_mention_spans(&mention_spans)?;

        let body = MessageBody {
            plain,
            html,
            mentions,
        };
        let item = self
            .engine
            .enqueue_text_message_with_mention_spans(
                room_id,
                body,
                &parsed_spans,
                reply_to,
                thread_root,
            )
            .await?;
        Ok(item.into())
    }

    pub async fn send_media_file(
        &self,
        req: FfiSendMediaRequest,
    ) -> Result<FfiOutboxReceipt, FfiError> {
        let room_id = RoomId(parse_uuid(&req.room_uuid, "room_uuid")?);
        let reply_to = req
            .reply_to_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "reply_to_uuid").map(MessageId))
            .transpose()?;
        let thread_root = req
            .thread_root_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "thread_root_uuid").map(MessageId))
            .transpose()?;
        let mentions = parse_mentions(&req.mention_user_ids, req.mention_room)?;
        let caption = req.caption_plain.map(|plain| MessageBody {
            plain,
            html: None,
            mentions,
        });

        let item = self
            .engine
            .enqueue_media_message(EnqueueMediaRequest {
                room_id,
                local_path: req.local_path,
                filename: req.filename,
                mime_type: req.mime_type,
                caption,
                is_voice_note: req.is_voice_note,
                reply_to,
                thread_root,
                clear_draft_rev: req.clear_draft_rev,
                expected_membership_gen: req.expected_membership_gen,
            })
            .await?;
        Ok(item.into())
    }

    pub async fn retry_outbox_item(&self, txn_uuid: String) -> Result<(), FfiError> {
        let txn_id = parse_uuid(&txn_uuid, "txn_uuid")?;
        self.engine.retry_outbox_item(txn_id).await?;
        Ok(())
    }

    pub async fn cancel_outbox_item(&self, txn_uuid: String) -> Result<(), FfiError> {
        let txn_id = parse_uuid(&txn_uuid, "txn_uuid")?;
        self.engine.cancel_outbox_item(txn_id).await?;
        Ok(())
    }

    pub async fn forward_message(
        &self,
        source_room_uuid: String,
        message_uuid: String,
        target_room_uuid: String,
    ) -> Result<FfiOutboxReceipt, FfiError> {
        let source_room_id = RoomId(parse_uuid(&source_room_uuid, "source_room_uuid")?);
        let message_id = MessageId(parse_uuid(&message_uuid, "message_uuid")?);
        let target_room_id = RoomId(parse_uuid(&target_room_uuid, "target_room_uuid")?);
        let item = self
            .engine
            .forward_message(source_room_id, message_id, target_room_id)
            .await?;
        Ok(item.into())
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn edit_message(
        &self,
        room_uuid: String,
        target_uuid: String,
        plain: String,
        html: Option<String>,
        mention_user_ids: Vec<String>,
        mention_spans: Vec<FfiMentionSpan>,
        preserved_links: Vec<FfiLinkSpan>,
        mention_room: bool,
    ) -> Result<String, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let target = MessageId(parse_uuid(&target_uuid, "target_uuid")?);
        let mentions = parse_mentions(&mention_user_ids, mention_room)?;
        let parsed_spans = parse_mention_spans(&mention_spans)?;
        let parsed_links = parse_preserved_link_spans(&preserved_links);
        let id = self
            .engine
            .edit_message_with_rich_spans(
                room_id,
                target,
                MessageBody {
                    plain,
                    html,
                    mentions,
                },
                &parsed_spans,
                &parsed_links,
            )
            .await?;
        Ok(id.0.to_string())
    }

    /// Lists every non-redacted reaction on `target_uuid` with reactor profile metadata
    /// (`display_name`, `avatar_mxc`, `avatar_monogram`, `avatar_color_index`).
    pub async fn list_message_reactions(
        &self,
        room_uuid: String,
        target_uuid: String,
    ) -> Result<Vec<FfiReactionSender>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let target = MessageId(parse_uuid(&target_uuid, "target_uuid")?);
        let reactions = self.engine.list_message_reactions(room_id, target).await?;
        Ok(reactions.into_iter().map(Into::into).collect())
    }

    /// Lists all group/DM peers who have read up to or past `message_uuid` from local SQLite
    /// (instantaneous, zero backend network calls).
    pub fn list_message_readers(
        &self,
        room_uuid: String,
        message_uuid: String,
    ) -> Result<Vec<FfiMessageReader>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let message_id = MessageId(parse_uuid(&message_uuid, "message_uuid")?);
        let readers = self.engine.list_message_readers(room_id, message_id)?;
        Ok(readers.into_iter().map(Into::into).collect())
    }

    pub async fn send_reaction(
        &self,
        room_uuid: String,
        target_uuid: String,
        emoji_key: String,
    ) -> Result<String, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let target = MessageId(parse_uuid(&target_uuid, "target_uuid")?);
        let id = self
            .engine
            .send_reaction(room_id, target, &emoji_key)
            .await?;
        Ok(id.0.to_string())
    }

    /// Authoritatively toggles `emoji_key` reaction for the current user on `target_uuid`.
    /// Returns `true` if added, `false` if removed.
    pub async fn toggle_reaction(
        &self,
        room_uuid: String,
        target_uuid: String,
        emoji_key: String,
    ) -> Result<bool, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let target = MessageId(parse_uuid(&target_uuid, "target_uuid")?);
        let added = self
            .engine
            .toggle_reaction(room_id, target, &emoji_key)
            .await?;
        Ok(added)
    }

    pub async fn redact_message(
        &self,
        room_uuid: String,
        target_uuid: String,
        reason: Option<String>,
    ) -> Result<String, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let target = MessageId(parse_uuid(&target_uuid, "target_uuid")?);
        let id = self
            .engine
            .redact_message(room_id, target, reason.as_deref())
            .await?;
        Ok(id.0.to_string())
    }

    pub async fn fetch_room_history(
        &self,
        room_uuid: String,
        from_token: Option<String>,
        limit: u32,
    ) -> Result<FfiTimelinePage, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let page = self
            .engine
            .fetch_room_history(room_id, from_token.as_deref(), limit)
            .await?;
        Ok(FfiTimelinePage {
            items: page.items.into_iter().map(Into::into).collect(),
            next_batch: page.next_batch,
            persisted_main_item_ids: page
                .persisted_main_item_ids
                .into_iter()
                .map(|id| id.0.to_string())
                .collect(),
        })
    }

    pub async fn fetch_thread_replies(
        &self,
        room_uuid: String,
        root_uuid: String,
        from_token: Option<String>,
        limit: u32,
    ) -> Result<FfiTimelinePage, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let root_id = MessageId(parse_uuid(&root_uuid, "root_uuid")?);
        let page = self
            .engine
            .fetch_thread_replies(room_id, root_id, from_token.as_deref(), limit)
            .await?;
        Ok(FfiTimelinePage {
            items: page.items.into_iter().map(Into::into).collect(),
            next_batch: page.next_batch,
            persisted_main_item_ids: page
                .persisted_main_item_ids
                .into_iter()
                .map(|id| id.0.to_string())
                .collect(),
        })
    }

    pub async fn set_typing(&self, room_uuid: String, typing: bool) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.set_typing(room_id, typing).await?;
        Ok(())
    }

    pub async fn mark_read(
        &self,
        room_uuid: String,
        event_uuid: String,
        private: bool,
        thread_root_uuid: Option<String>,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let event_id = MessageId(parse_uuid(&event_uuid, "event_uuid")?);
        let thread_root = thread_root_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "thread_root_uuid").map(MessageId))
            .transpose()?;
        self.engine
            .mark_read(room_id, event_id, private, thread_root)
            .await?;
        Ok(())
    }

    pub async fn set_room_muted(&self, room_uuid: String, muted: bool) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.set_room_muted(room_id, muted).await?;
        Ok(())
    }

    pub async fn set_room_marked_unread(
        &self,
        room_uuid: String,
        marked_unread: bool,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine
            .set_room_marked_unread(room_id, marked_unread)
            .await?;
        Ok(())
    }

    pub async fn mark_room_as_read(&self, room_uuid: String) -> Result<bool, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        Ok(self.engine.mark_room_as_read(room_id).await?)
    }

    pub async fn fetch_url_preview(&self, url: String) -> Result<Option<FfiUrlPreview>, FfiError> {
        let preview = self.engine.fetch_url_preview(&url).await?;
        Ok(preview.map(Into::into))
    }

    pub fn cached_actor_presence(&self) -> Result<Vec<FfiActorPresence>, FfiError> {
        let mut entries: Vec<FfiActorPresence> = self
            .engine
            .cached_actor_presence()?
            .into_iter()
            .map(|(actor_id, presence)| FfiActorPresence {
                actor_id: actor_id.0.to_string(),
                presence: presence.into(),
            })
            .collect();
        entries.sort_by(|a, b| a.actor_id.cmp(&b.actor_id));
        Ok(entries)
    }

    pub async fn refresh_actor_presence(
        &self,
        actor_uuid: String,
    ) -> Result<Option<FfiPresenceState>, FfiError> {
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        Ok(self
            .engine
            .refresh_actor_presence(actor_id)
            .await?
            .map(Into::into))
    }

    pub async fn set_presence(
        &self,
        presence: FfiPresenceState,
        status_msg: Option<String>,
    ) -> Result<(), FfiError> {
        self.engine
            .set_presence(presence.into(), status_msg.as_deref())
            .await?;
        Ok(())
    }

    // ---- Media Cache & Search ----

    pub async fn fetch_media_path(
        &self,
        mxc_uri: String,
        thumb_width: Option<u32>,
        thumb_height: Option<u32>,
    ) -> Result<String, FfiError> {
        let variant = match (thumb_width, thumb_height) {
            (Some(width), Some(height)) => MediaVariant::Thumbnail { width, height },
            _ => MediaVariant::Original,
        };
        let path = self.engine.fetch_media_path(&mxc_uri, variant).await?;
        Ok(path.to_string_lossy().to_string())
    }

    pub async fn fetch_media_path_tracked(
        &self,
        mxc_uri: String,
        thumb_width: Option<u32>,
        thumb_height: Option<u32>,
        transfer_id: String,
        room_uuid: Option<String>,
    ) -> Result<String, FfiError> {
        let variant = match (thumb_width, thumb_height) {
            (Some(width), Some(height)) => MediaVariant::Thumbnail { width, height },
            _ => MediaVariant::Original,
        };
        let room_id = room_uuid
            .as_deref()
            .map(|s| parse_uuid(s, "room_uuid").map(RoomId))
            .transpose()?;
        let path = self
            .engine
            .fetch_media_path_tracked(&mxc_uri, variant, Some(transfer_id), room_id)
            .await?;
        Ok(path.to_string_lossy().to_string())
    }

    pub async fn cancel_media_transfer(&self, transfer_id: String) -> Result<bool, FfiError> {
        Ok(self.engine.cancel_media_transfer(&transfer_id).await?)
    }

    pub async fn search_messages(
        &self,
        term: String,
        room_uuids: Option<Vec<String>>,
        limit: u32,
        next_batch: Option<String>,
    ) -> Result<FfiSearchResults, FfiError> {
        let parsed_rooms = room_uuids
            .map(|list| {
                list.iter()
                    .map(|s| parse_uuid(s, "room_uuid").map(RoomId))
                    .collect::<Result<Vec<_>, _>>()
            })
            .transpose()?;
        let res = self
            .engine
            .search_messages(&term, parsed_rooms.as_deref(), limit, next_batch.as_deref())
            .await?;
        Ok(FfiSearchResults {
            hits: res.hits.into_iter().map(Into::into).collect(),
            approximate_count: res.approximate_count,
            next_batch: res.next_batch,
        })
    }

    // ---- DM & Group Management ----

    pub async fn search_users(
        &self,
        term: String,
        limit: u32,
    ) -> Result<Vec<FfiUserDirectoryEntry>, FfiError> {
        let rows = self.engine.search_users(&term, limit).await?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    /// Idempotently opens an existing 1-on-1 chat with `peer_actor_uuid` (unarchiving if
    /// archived) or creates a new one if none exists yet.
    pub async fn open_or_create_direct(&self, peer_actor_uuid: String) -> Result<String, FfiError> {
        let peer = ActorId(parse_uuid(&peer_actor_uuid, "peer_actor_uuid")?);
        let id = self.engine.open_or_create_direct(peer).await?;
        Ok(id.0.to_string())
    }

    pub async fn create_direct(&self, peer_actor_uuid: String) -> Result<String, FfiError> {
        self.open_or_create_direct(peer_actor_uuid).await
    }

    pub async fn create_group(
        &self,
        name: Option<String>,
        topic: Option<String>,
        invitee_uuids: Vec<String>,
        avatar_mxc: Option<String>,
    ) -> Result<String, FfiError> {
        let invitees: Vec<ActorId> = invitee_uuids
            .iter()
            .map(|s| parse_uuid(s, "invitee_uuid").map(ActorId))
            .collect::<Result<Vec<_>, _>>()?;
        let id = self
            .engine
            .create_group(
                name.as_deref(),
                topic.as_deref(),
                &invitees,
                avatar_mxc.as_deref(),
            )
            .await?;
        Ok(id.0.to_string())
    }

    pub async fn list_members(&self, room_uuid: String) -> Result<Vec<FfiRoomMember>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let members = self.engine.list_members(room_id).await?;
        Ok(members.into_iter().map(Into::into).collect())
    }

    pub async fn invite_member(
        &self,
        room_uuid: String,
        actor_uuid: String,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        self.engine.invite_member(room_id, actor_id).await?;
        Ok(())
    }

    pub async fn kick_member(
        &self,
        room_uuid: String,
        actor_uuid: String,
        reason: Option<String>,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        self.engine
            .kick_member(room_id, actor_id, reason.as_deref())
            .await?;
        Ok(())
    }

    pub async fn ban_member(
        &self,
        room_uuid: String,
        actor_uuid: String,
        reason: Option<String>,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        self.engine
            .ban_member(room_id, actor_id, reason.as_deref())
            .await?;
        Ok(())
    }

    pub async fn unban_member(
        &self,
        room_uuid: String,
        actor_uuid: String,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        self.engine.unban_member(room_id, actor_id).await?;
        Ok(())
    }

    pub async fn list_banned_members(
        &self,
        room_uuid: String,
    ) -> Result<Vec<FfiUserDirectoryEntry>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let rows = self.engine.list_banned_members(room_id).await?;
        Ok(rows.into_iter().map(Into::into).collect())
    }

    pub async fn leave_room(&self, room_uuid: String) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.leave_room(room_id).await?;
        Ok(())
    }

    pub async fn set_room_name(&self, room_uuid: String, name: String) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.set_room_name(room_id, &name).await?;
        Ok(())
    }

    pub async fn set_room_avatar(
        &self,
        room_uuid: String,
        mxc_uri: Option<String>,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine
            .set_room_avatar(room_id, mxc_uri.as_deref())
            .await?;
        Ok(())
    }

    pub async fn set_room_avatar_from_file(
        &self,
        room_uuid: String,
        local_path: String,
        filename: String,
        mime_type: String,
    ) -> Result<String, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let mxc = self
            .engine
            .set_room_avatar_from_file(room_id, &local_path, &filename, &mime_type)
            .await?;
        Ok(mxc)
    }

    pub async fn set_member_role(
        &self,
        room_uuid: String,
        actor_uuid: String,
        role: FfiMemberRole,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        self.engine
            .set_member_role(room_id, actor_id, role.into())
            .await?;
        Ok(())
    }

    pub async fn set_room_pinned(&self, room_uuid: String, pinned: bool) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.set_room_pinned(room_id, pinned).await?;
        Ok(())
    }

    pub async fn set_room_archived(
        &self,
        room_uuid: String,
        archived: bool,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.set_room_archived(room_id, archived).await?;
        Ok(())
    }

    pub async fn reset_virtual_contributor_conversation(
        &self,
        room_uuid: String,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine
            .reset_virtual_contributor_conversation(room_id)
            .await?;
        Ok(())
    }

    pub async fn refresh_direct_peer_kind(&self, room_uuid: String) -> Result<bool, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let is_vc = self.engine.refresh_direct_peer_kind(room_id).await?;
        Ok(is_vc)
    }

    // ---- Rich Actor Profiles (ADR-0007) ----

    pub async fn get_actor_profile(&self, actor_uuid: String) -> Result<FfiActorProfile, FfiError> {
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        let profile = self.engine.actor_profile(actor_id).await?;
        Ok(profile.into())
    }

    pub async fn get_my_profile(&self) -> Result<FfiActorProfile, FfiError> {
        let profile = self.engine.my_profile().await?;
        Ok(profile.into())
    }

    pub async fn update_my_profile(
        &self,
        input: FfiUpdateActorProfileInput,
    ) -> Result<FfiActorProfile, FfiError> {
        let profile = self.engine.update_my_profile(input.into()).await?;
        Ok(profile.into())
    }

    pub async fn get_actor_avatar_mxc(
        &self,
        actor_uuid: String,
    ) -> Result<Option<String>, FfiError> {
        let actor_id = ActorId(parse_uuid(&actor_uuid, "actor_uuid")?);
        let mxc = self.engine.actor_avatar_mxc(actor_id).await?;
        Ok(mxc)
    }

    pub async fn upload_my_avatar(
        &self,
        bytes: Vec<u8>,
        mime_type: String,
        filename: String,
        aspect_ratio: Option<f64>,
    ) -> Result<FfiActorProfile, FfiError> {
        let profile = self
            .engine
            .upload_my_avatar(bytes, &mime_type, &filename, aspect_ratio)
            .await?;
        Ok(profile.into())
    }

    pub async fn remove_my_avatar(&self) -> Result<FfiActorProfile, FfiError> {
        let profile = self.engine.remove_my_avatar().await?;
        Ok(profile.into())
    }

    pub async fn get_account_privacy_settings(
        &self,
    ) -> Result<FfiAccountPrivacySettings, FfiError> {
        Ok(self.engine.account_privacy_settings().await?.into())
    }

    pub async fn update_account_privacy_settings(
        &self,
        settings: FfiAccountPrivacySettings,
    ) -> Result<FfiAccountPrivacySettings, FfiError> {
        Ok(self
            .engine
            .update_account_privacy_settings(settings.into())
            .await?
            .into())
    }

    pub fn room_shared_content_counts(
        &self,
        room_uuid: String,
    ) -> Result<FfiSharedContentCounts, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        Ok(self.engine.room_shared_content_counts(room_id)?.into())
    }

    pub fn list_room_shared_content(
        &self,
        room_uuid: String,
        kind: FfiSharedContentKind,
        before_ts_ms: Option<i64>,
        limit: u32,
    ) -> Result<Vec<FfiSharedContentItem>, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let items = self.engine.list_room_shared_content(
            room_id,
            kind.into(),
            before_ts_ms,
            limit as usize,
        )?;
        Ok(items.into_iter().map(Into::into).collect())
    }

    // ---- Calls & Push ----

    pub async fn join_call(
        &self,
        room_uuid: String,
        call_id: String,
    ) -> Result<FfiLiveKitJoin, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let creds = self.engine.join_call(room_id, &call_id).await?;
        Ok(creds.into())
    }

    pub async fn leave_call(&self, room_uuid: String) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.leave_call(room_id).await?;
        Ok(())
    }

    pub async fn leave_call_attempt(
        &self,
        room_uuid: String,
        join_token: String,
    ) -> Result<(), FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        self.engine.leave_call_attempt(room_id, &join_token).await?;
        Ok(())
    }

    pub async fn send_call_notify(
        &self,
        room_uuid: String,
        call_id: String,
        join_token: String,
        is_video: bool,
    ) -> Result<String, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let id = self
            .engine
            .send_call_notify(room_id, &call_id, &join_token, is_video)
            .await?;
        Ok(id.0.to_string())
    }

    pub async fn decline_call(
        &self,
        room_uuid: String,
        notification_event_uuid: String,
        call_id: Option<String>,
    ) -> Result<String, FfiError> {
        let room_id = RoomId(parse_uuid(&room_uuid, "room_uuid")?);
        let notification_event_id = MessageId(parse_uuid(
            &notification_event_uuid,
            "notification_event_uuid",
        )?);
        let id = self
            .engine
            .decline_call(room_id, notification_event_id, call_id.as_deref())
            .await?;
        Ok(id.0.to_string())
    }

    pub async fn register_push_token(
        &self,
        transport: FfiPushTransport,
        device_token: String,
        user_agent: Option<String>,
    ) -> Result<String, FfiError> {
        let info = self
            .engine
            .register_push_token(transport.into(), &device_token, user_agent.as_deref())
            .await?;
        Ok(info.id)
    }

    pub async fn reset_push_badge(&self) -> Result<(), FfiError> {
        self.engine.reset_push_badge().await?;
        Ok(())
    }

    pub async fn logout(&self) -> Result<(), FfiError> {
        self.engine.logout().await?;
        Ok(())
    }
}

impl AlkemioClient {
    fn subscribe_core_events(
        &self,
        mut callback: impl FnMut(Option<CoreEvent>) + Send + 'static,
    ) -> Result<Arc<FfiSubscription>, FfiError> {
        let mut rx = self.engine.try_subscribe()?;
        let (stop_tx, mut stop_rx) = watch::channel(false);
        tokio::spawn(async move {
            loop {
                tokio::select! {
                    changed = stop_rx.changed() => {
                        if changed.is_err() || *stop_rx.borrow() {
                            break;
                        }
                    }
                    msg = rx.recv() => {
                        match msg {
                            Ok(ev) => callback(Some(ev)),
                            Err(RecvError::Lagged(_)) => callback(None),
                            Err(RecvError::Closed) => break,
                        }
                    }
                }
            }
        });
        Ok(Arc::new(FfiSubscription { stop_tx }))
    }
}

fn map_core_event(ev: CoreEvent) -> Option<FfiCoreEvent> {
    match ev {
        CoreEvent::SessionChanged { authenticated } => {
            Some(FfiCoreEvent::SessionChanged { authenticated })
        }
        CoreEvent::SyncStatusChanged(status) => Some(FfiCoreEvent::SyncStatusChanged {
            status: status.into(),
        }),
        CoreEvent::RoomsUpdated(rooms) => Some(FfiCoreEvent::RoomsUpdated {
            rooms: rooms.into_iter().map(Into::into).collect(),
        }),
        CoreEvent::ChatFoldersChanged => Some(FfiCoreEvent::ChatFoldersChanged),
        CoreEvent::PresenceUpdated => Some(FfiCoreEvent::PresenceUpdated),
        CoreEvent::AppPreferencesChanged(prefs) => Some(FfiCoreEvent::AppPreferencesChanged {
            preferences: prefs.into(),
        }),
        CoreEvent::TimelineUpdated { room_id } => Some(FfiCoreEvent::TimelineUpdated {
            room_id: room_id.0.to_string(),
        }),
        CoreEvent::PeerReadsUpdated { .. } => None,
        CoreEvent::OutboxUpdated { room_id } => Some(FfiCoreEvent::OutboxUpdated {
            room_id: room_id.0.to_string(),
        }),
        CoreEvent::CallStateChanged { room_id, active } => Some(FfiCoreEvent::CallStateChanged {
            room_id: room_id.0.to_string(),
            active,
        }),
        CoreEvent::IncomingCall(c) => Some(FfiCoreEvent::IncomingCall {
            room_id: c.room_id.0.to_string(),
            caller_id: c.caller_id.0.to_string(),
            caller_name: c.caller_name,
            call_id: c.call_id,
            is_video: c.is_video,
            event_id: c.event_id.0.to_string(),
            timestamp_ms: c.timestamp_ms,
            expires_at_ms: c.expires_at_ms,
            member_event_id: c.member_event_id,
        }),
        CoreEvent::CallDeclined {
            room_id,
            decliner_id,
            notification_event_id,
            call_id,
        } => Some(FfiCoreEvent::CallDeclined {
            room_id: room_id.0.to_string(),
            decliner_id: decliner_id.0.to_string(),
            notification_event_id: notification_event_id.map(|id| id.0.to_string()),
            call_id,
        }),
        CoreEvent::MediaTransferProgress {
            transfer_id,
            room_id,
            mxc_uri,
            is_upload,
            bytes_transferred,
            total_bytes,
            done,
        } => Some(FfiCoreEvent::MediaTransferProgress {
            transfer_id,
            room_id: room_id.map(|id| id.0.to_string()),
            mxc_uri,
            is_upload,
            bytes_transferred,
            total_bytes,
            done,
        }),
        CoreEvent::Error { message } => Some(FfiCoreEvent::Error { message }),
        CoreEvent::DocumentChanged { .. } => None,
        CoreEvent::SpaceLiveUpdate(_) => None,
        CoreEvent::HierarchyUpdated(_) => None,
    }
}

fn parse_mentions(user_ids: &[String], room: bool) -> Result<Mentions, FfiError> {
    let parsed_users = user_ids
        .iter()
        .map(|s| parse_uuid(s, "mention_user_id").map(ActorId))
        .collect::<Result<Vec<_>, _>>()?;
    Ok(Mentions {
        user_ids: parsed_users,
        room,
    })
}

fn parse_mention_spans(spans: &[FfiMentionSpan]) -> Result<Vec<MentionSpan>, FfiError> {
    spans
        .iter()
        .map(|span| {
            Ok(MentionSpan {
                start_byte: span.start_utf8 as usize,
                end_byte: span.end_utf8 as usize,
                actor_id: ActorId(parse_uuid(&span.actor_uuid, "mention_span.actor_uuid")?),
            })
        })
        .collect()
}

fn parse_preserved_link_spans(spans: &[FfiLinkSpan]) -> Vec<PreservedLinkSpan> {
    spans
        .iter()
        .map(|span| PreservedLinkSpan {
            start_byte: span.start_utf8 as usize,
            end_byte: span.end_utf8 as usize,
            url: span.url.clone(),
        })
        .collect()
}

fn parse_uuid(raw: &str, field: &str) -> Result<Uuid, FfiError> {
    Uuid::parse_str(raw).map_err(|e| FfiError::InvalidArgument {
        message: format!("invalid {field}: {e}"),
    })
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_domain::{CallSummary, MessageContent, SendState, TimelineItem};

    #[test]
    fn ffi_timeline_item_uses_human_readable_call_copy() {
        let room_id = RoomId(Uuid::new_v4());
        let sender_id = ActorId(Uuid::new_v4());
        for (is_video, expected) in [
            (Some(true), "Started a video call"),
            (Some(false), "Started a voice call"),
            (None, "Started a call"),
        ] {
            let id = MessageId(Uuid::new_v4());
            let ffi = FfiTimelineItem::from(TimelineItem {
                id,
                matrix_event_id: format!("${}", id.0),
                room_id,
                sender_id,
                sender_name: Some("Alice".into()),
                sender_avatar_mxc: None,
                sender_avatar_monogram: "A".into(),
                sender_avatar_color_index: 0,
                sender_is_virtual_contributor: false,
                timestamp_ms: 1_000,
                content: MessageContent::Call(CallSummary {
                    call_id: "550e8400-e29b-41d4-a716-446655440000".into(),
                    active_participants: vec![sender_id],
                    is_video,
                }),
                is_edited: false,
                reply_to: None,
                thread_root_id: None,
                thread_summary: None,
                reactions: Vec::new(),
                send_state: SendState::Sent,
                local_echo_id: None,
                server_ts_observed: true,
            });
            assert_eq!(ffi.body_plain, expected);
            assert!(!ffi.body_plain.contains("550e8400"));
        }
    }
}
