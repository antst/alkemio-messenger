pub mod avatar;
pub mod calls;
pub mod emoji;
pub mod error;
pub mod folders;
pub mod formatting;
pub mod hierarchy;
pub mod ids;
pub mod media;
pub mod mentions;
pub mod message;
pub mod ops;
pub mod profile;
pub mod room;
pub mod session;
pub mod settings;
pub mod spaces;
pub mod url_preview;

pub use avatar::{
    AVATAR_PALETTE_SIZE, compute_avatar_color_index, compute_avatar_monogram,
    compute_group_avatar_monogram,
};
pub use calls::{
    CallConnectionState, CallLayoutMode, CallLayoutTransition, CallParticipantView,
    CallSessionView, CallSurfaceMode, ScreenShareCapabilities, ScreenShareOptimization,
    ScreenShareOptions, can_start_call_in_room, compute_call_grid_columns,
    format_call_elapsed_duration, normalize_call_participant_name,
    reconcile_call_layout_for_screen_share, resolve_call_surface,
};
pub use emoji::{
    EmojiEntry, EmojiShortcodeQuery, emoji_categories, emojis_in_category, search_emojis,
    trailing_emoji_shortcode_query,
};
pub use error::{DomainError, DomainResult};
pub use folders::{
    BUILTIN_FOLDER_ALL, BUILTIN_FOLDER_GROUPS, BUILTIN_FOLDER_PEOPLE, BUILTIN_FOLDER_UNREAD,
    BadgeSummary, ChatFolder, ChatFolderId, ChatFolderKind, ChatFolderSummary,
    MATRIX_CHAT_FOLDERS_ACCOUNT_DATA_TYPE, MATRIX_FOLDER_TAG_PREFIX, MediaKind, QuickSwitcherItem,
    QuickSwitcherKind, TIMELINE_GROUPING_WINDOW_MS, TimelinePresentation, compute_badge_summary,
    compute_timeline_presentation, folder_id_from_tag, folder_tag_for_id,
    is_human_custom_folder_title, rank_quick_switcher_items,
};
pub use formatting::{
    InlineSpan, MentionRangeTarget, RichBlock, check_markdown_link_ranges,
    check_markdown_prose_ranges, extract_reply_quote_excerpt, format_message_markdown,
    format_message_markdown_with_mention_ranges, format_preview_text, parse_message_blocks,
    parse_message_blocks_for_edit, strip_leading_reply_quote_blocks,
    strip_leading_reply_quote_plain,
};
pub use hierarchy::{
    BreadcrumbItem, ChatFilter, ContainerKind, HierarchyNode, NavSection, RoomContext,
};
pub use ids::{ActorId, DeviceId, MatrixIdCodec, MediaId, MessageId, RoomId};
pub use media::{format_file_size_label, infer_mime_type_from_filename, media_kind_for_mime};
pub use mentions::{
    MentionCandidate, MentionQuery, mention_replacement_text, rank_mention_candidates,
    trailing_mention_query,
};
pub use message::{
    CallSummary, MediaAttachment, MentionSpan, Mentions, MessageBody, MessageContent,
    MessageReader, ObservedPeerRead, ObservedReactionSender, PreservedLinkSpan, ReactionGroup,
    ReactionSender, ReplyPreview, SearchHit, SearchResults, SendState, ThreadSummary, TimelineItem,
    TimelinePage,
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
    ActivityBriefingGroup, ActivityBriefingSection, ActivityBriefingSummary, ActivityFeedTapAction,
    ActivityFeedTapInput, ActivityGroupReasonKind, ActivityOpenTargetAction,
    ActivityOpenTargetInput, AlkemioNotificationItem, AlkemioNotificationsPage, AppBadgeMode,
    AppPreferences, AppearancePreference, InvitationAction, NotificationDecision,
    NotificationDocumentTarget, NotificationPolicyInput, NotificationScope, NotificationSound,
    PushRouteTarget, SendKeyBehavior, classify_activity_briefing_section, classify_push_url,
    compute_effective_badge_count, evaluate_message_notification, group_activity_briefing_items,
    is_personal_mention_notification, resolve_activity_feed_tap, resolve_activity_open_target,
    resolve_invitation_verbs_from_events, resolve_same_origin_url, summarize_activity_briefing,
};
pub use spaces::{
    AlkemioSearchBucket, AlkemioSearchHit, AlkemioSearchQuery, AlkemioSearchResultType,
    ContinueWorkingItem, CreateStandaloneDocumentRequest, CreatedPostResult, DockedMemoLayoutMode,
    EventContentView, ForumCategoryView, ForumView, GalleryImageView, JoiningSpacePreview,
    LinkContentView, PlatformConfigPointers, PollChoiceHintKind, PollContentView, PollOptionItem,
    PollResultsVisibility, PollSelectionEvaluation, PollStatus, PostCan, PostContentKind,
    PostDraftKind, PostDraftPublishState, PostItem, PostOrder, PostPage, PostReactionSummary,
    PostRoomRef, PostStatus, RoomMessageContextPage, SpaceActivityItem, SpaceActivityPage,
    SpaceActorSummary, SpaceApplicationAnswer, SpaceApplicationForm, SpaceApplicationQuestion,
    SpaceApplicationResult, SpaceAudience, SpaceCan, SpaceDetail, SpaceDocumentSummary, SpaceKind,
    SpaceLensState, SpaceLiveContext, SpaceLiveEvent, SpaceMemberItem, SpaceMemberPage,
    SpaceMembershipStatus, SpaceMembershipSummary, SpacePostDraft, SpaceStage, SpaceStatus,
    SpaceSummary, UpdatePostRequest, WatchedSpaceRoom, WopiDocumentSession, WopiNavigationDecision,
    WorkObjectKind, compute_wopi_refresh_delay_ms, compute_wopi_retry_delay_ms,
    evaluate_poll_selection, evaluate_wopi_navigation, merge_continue_working_items,
    post_needs_user_attention, resolve_docked_memo_layout, safe_wopi_browser_url,
    should_show_poll_results, should_show_poll_total,
};
pub use url_preview::{
    extract_html_url_preview, is_public_unicast_ip, sanitize_external_preview_url,
};

mod board;
pub use board::*;
mod document;
pub use document::*;
