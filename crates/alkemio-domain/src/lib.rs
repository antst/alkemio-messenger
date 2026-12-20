pub mod avatar;
pub mod error;
pub mod folders;
pub mod formatting;
pub mod hierarchy;
pub mod ids;
pub mod message;
pub mod ops;
pub mod profile;
pub mod room;
pub mod session;
pub mod settings;
pub mod url_preview;

pub use avatar::{
    AVATAR_PALETTE_SIZE, compute_avatar_color_index, compute_avatar_monogram,
    compute_group_avatar_monogram,
};
pub use error::{DomainError, DomainResult};
pub use folders::{
    BUILTIN_FOLDER_ALL, BUILTIN_FOLDER_GROUPS, BUILTIN_FOLDER_PEOPLE, BUILTIN_FOLDER_UNREAD,
    BadgeSummary, ChatFolder, ChatFolderId, ChatFolderKind, ChatFolderSummary,
    MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE, MATRIX_FOLDER_TAG_PREFIX, MediaKind, QuickSwitcherItem,
    QuickSwitcherKind, TIMELINE_GROUPING_WINDOW_MS, TimelinePresentation, compute_badge_summary,
    compute_timeline_presentation, folder_id_from_tag, folder_tag_for_id,
    rank_quick_switcher_items,
};
pub use formatting::{
    InlineSpan, MentionRangeTarget, RichBlock, check_markdown_link_ranges,
    check_markdown_prose_ranges, format_message_markdown,
    format_message_markdown_with_mention_ranges, format_preview_text, parse_message_blocks,
    parse_message_blocks_for_edit,
};
pub use hierarchy::{
    BreadcrumbItem, ChatFilter, ContainerKind, HierarchyNode, NavSection, RoomContext,
};
pub use ids::{ActorId, DeviceId, MatrixIdCodec, MediaId, MessageId, RoomId};
pub use message::{
    CallSummary, MediaAttachment, MentionSpan, Mentions, MessageBody, MessageContent,
    ObservedReactionSender, PreservedLinkSpan, ReactionGroup, ReactionSender, ReplyPreview,
    SearchHit, SearchResults, SendState, ThreadSummary, TimelineItem, TimelinePage,
};
pub use ops::{
    CallParticipant, Draft, HierarchyScope, IncomingCall, LiveKitJoinCredentials, MediaVariant,
    OutboxItem, OutboxPayload, OutboxState, RoomMember, RoomMemberRole, SyncStatus, UrlPreview,
    UserDirectoryEntry,
};
pub use profile::{
    AccountPrivacySettings, ActorCapabilities, ActorKind, ActorLink, ActorLocation, ActorProfile,
    AgentKind, ObservedActorProfile, ProfileVisibility, SharedContentCounts, SharedContentItem,
    SharedContentKind, UpdateActorProfileInput, UserContactPolicy, extract_shared_links,
};
pub use room::{ActiveCallMembership, PresenceState, RoomCapabilities, RoomKind, RoomSummary};
pub use session::{AuthSession, PushSubscriptionInfo, PushTransport, ViewerProfile};
pub use settings::{
    AlkemioNotificationItem, AlkemioNotificationsPage, AppBadgeMode, AppPreferences,
    AppearancePreference, NotificationDecision, NotificationPolicyInput, NotificationScope,
    NotificationSound, PushRouteTarget, SendKeyBehavior, classify_push_url,
    compute_effective_badge_count, evaluate_message_notification, resolve_same_origin_url,
};
pub use url_preview::{
    extract_html_url_preview, is_public_unicast_ip, sanitize_external_preview_url,
};
