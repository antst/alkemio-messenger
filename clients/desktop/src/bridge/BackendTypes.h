#pragma once

#include <QByteArray>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>
#include <cstdint>
#include <functional>
#include <memory>
#include <optional>

namespace alkemio::bridge {

/// Mirrors `alkemio_ffi::FfiError` variants 1:1 (zero Matrix/Ruma/GQL leakage).
enum class ErrorKind {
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
};

struct BackendError {
    ErrorKind kind = ErrorKind::Internal;
    QString rawMessage;
    std::uint64_t retryAfterMs = 0;
};

enum class SyncStatusKind {
    Idle,
    Connecting,
    Syncing,
    Backoff,
    Disconnected,
};

struct SyncStatusDto {
    SyncStatusKind kind = SyncStatusKind::Idle;
    std::uint64_t retryInMs = 0;
};

enum class RoomKind {
    Direct,
    Group,
    Updates,
    Comments,
    Discussion,
};

enum class ChatFilterKind {
    All,
    Unread,
    People,
    Groups,
    Archived,
};

enum class ChatFolderKind {
    All,
    Unread,
    People,
    Groups,
    Custom,
};

enum class QuickSwitcherKind {
    Chat,
    Folder,
};

enum class PresenceState {
    Online,
    Unavailable,
    Offline,
};

inline QString presenceStateToString(PresenceState state) {
    switch (state) {
    case PresenceState::Online: return QStringLiteral("online");
    case PresenceState::Unavailable: return QStringLiteral("unavailable");
    case PresenceState::Offline: return QStringLiteral("offline");
    }
    return QStringLiteral("offline");
}

enum class SendState {
    LocalEcho,
    Sent,
    Failed,
};

enum class MemberRole {
    Admin,
    Moderator,
    Member,
    ReadOnly,
};

struct ReactionGroupDto {
    QString key;
    std::uint32_t count = 0;
    bool reactedByMe = false;
    QString myReactionEventId;
    QStringList sampleReactorNames;
};

struct RoomSummaryDto {
    QString id;
    RoomKind kind = RoomKind::Direct;
    QString title;
    QString topic;
    QString avatarMxc;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
    std::uint32_t unreadCount = 0;
    std::uint32_t highlightCount = 0;
    QString lastMessageId;
    QString lastMessagePreview;
    std::optional<std::int64_t> lastMessageTsMs;
    QStringList typingActorIds;
    QStringList typingNames;
    bool isPinned = false;
    bool isMuted = false;
    bool isArchived = false;
    bool isMarkedUnread = false;
    QString draftText;
    QString directPeerId;
    std::optional<PresenceState> peerPresence;
    bool isAiAssistant = false;
    QString activeCallId;
    QStringList activeCallParticipants;
    QStringList folderIds;
    bool canEditInfo = false;
    bool canInvite = false;
    bool canKickBan = false;
    bool canManageRoles = false;
    bool canResetConversation = false;
};

struct TimelineItemDto {
    QString id;
    QString roomId;
    QString senderId;
    QString senderName;
    QString senderAvatarMxc;
    QString senderAvatarMonogram;
    std::uint8_t senderAvatarColorIndex = 0;
    bool senderIsVirtualContributor = false;
    bool isSelf = false;
    std::int64_t timestampMs = 0;
    QString bodyPlain;
    QString displayBodyPlain;
    QString mediaMxcUri;
    QString mediaMimeType;
    QString mediaFilename;
    QString mediaKind; // "", "image", "video", "audio", "file"
    QString mediaPreviewSource; // local/qrc preview URL when available
    int mediaWidth = 0;
    int mediaHeight = 0;
    std::int64_t mediaSizeBytes = 0;
    std::int64_t mediaDurationMs = 0;
    bool isVoiceNote = false;
    bool isRedacted = false;
    bool isEdited = false;
    bool mentionsMe = false;
    QString replyToId;
    QString replyPreviewSender;
    QString replyPreviewSnippet;
    QString replyQuoteExcerpt;
    QString threadRootId;
    std::uint32_t threadReplyCount = 0;
    QVector<ReactionGroupDto> reactions;
    SendState sendState = SendState::Sent;
    bool isReadByPeer = false;
    bool isGroupedWithPrevious = false;
    bool startsNewDayUtc = false;
    bool hasServerGrouping = false;
};

struct RoomMemberDto {
    QString actorId;
    QString displayName;
    QString avatarMxc;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
    MemberRole role = MemberRole::Member;
    PresenceState presence = PresenceState::Offline;
    bool isVirtualContributor = false;
};

struct MessageReaderDto {
    QString actorId;
    QString displayName;
    QString avatarMxc;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
    std::optional<std::int64_t> readAtMs;
};

struct LoginRequestDto {
    QString authorizeUrl;
    QString state;
    QString deviceId;
};

struct BadgeSummary {
    int unreadMessages = 0;
    int unreadChats = 0;
    int mentions = 0;

    bool operator==(const BadgeSummary &other) const = default;
};

struct ChatFolderSummaryDto {
    QString id;
    ChatFolderKind kind = ChatFolderKind::Custom;
    QString title;
    QString iconEmoji;
    std::uint32_t position = 0;
    bool isHidden = false;
    bool showsUnreadCount = true;
    int chatCount = 0;
    int unreadChatCount = 0;
    int mutedUnreadChatCount = 0;
    int mentionCount = 0;
};

struct QuickSwitcherItemDto {
    QuickSwitcherKind kind = QuickSwitcherKind::Chat;
    QString id;
    QString title;
    QString subtitle;
    QString avatarMxc;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
    QString iconEmoji;
    int unreadCount = 0;
    bool isMuted = false;
    std::uint32_t matchScore = 0;
};

enum class SendKeyBehavior {
    Enter,
    ModifierEnter,
};

enum class AppearancePreference {
    System,
    Light,
    Dark,
};

enum class NotificationScope {
    AllMessages,
    MentionsAndPeople,
    Nothing,
};

enum class NotificationSound {
    Default,
    Pop,
    Bell,
    Soft,
    None,
};

enum class AppBadgeMode {
    UnreadMessages,
    UnreadChats,
    Off,
};

struct AppPreferencesDto {
    SendKeyBehavior sendKey = SendKeyBehavior::Enter;
    bool showLinkPreviews = true;
    bool showArchivedChats = false;
    AppearancePreference appearance = AppearancePreference::System;
    bool closeToTray = true;
    bool launchAtLogin = false;
    bool sendReadReceipts = true;
    bool sendTypingIndicators = true;
    bool notificationsEnabled = true;
    NotificationScope notificationScope = NotificationScope::AllMessages;
    bool showMessagePreview = true;
    bool playSound = true;
    NotificationSound sound = NotificationSound::Default;
    bool playSoundInOpenChat = false;
    bool muteSoundsInCall = true;
    AppBadgeMode badgeMode = AppBadgeMode::UnreadMessages;
    bool experimentalSpacesEnabled = false;

    bool operator==(const AppPreferencesDto &other) const = default;
};

struct NotificationDecisionDto {
    bool showBanner = false;
    bool playSound = false;
    NotificationSound sound = NotificationSound::None;
    QString bannerTitle;
    QString bannerBody;
};

struct AlkemioNotificationItemDto {
    QString id;
    QString category;
    QString kind;
    QString title;
    QString body;
    QString actorName;
    QString actorAvatarMxc;
    QString actorAvatarMonogram;
    std::uint8_t actorAvatarColorIndex = 0;
    bool isRead = false;
    std::int64_t createdAtMs = 0;
    QString browserUrl;
    bool hasDocumentTarget = false;
    QString documentId;
    QString documentKind; // "memo" | "whiteboard" | "office_text" | "office_sheet" | "office_slides" | "office_drawing" | "pdf" | "other"
    QString documentTitle;
    QString documentUrl;
    QString documentDiscussionRoomId;
    QString targetRoomId;
    QString targetMessageId;
    QString targetSpaceId;
    QString targetSpaceName;
    QString targetPostId;
    QString targetRequestId;
    bool hasInvitationAction = false;
    QString invitationRequestId;
    QString invitationSpaceId;
    QString invitationAcceptEvent;
    QString invitationRejectEvent;
    QString briefingSection; // "needs_you" | "moved" | "still_open" | "earlier"
};

struct PollSelectionEvaluationDto {
    bool canSubmit = false;
    std::uint32_t effectiveMin = 1;
    std::uint32_t effectiveMax = 1;
    QString hintKind = QStringLiteral("exact_one"); // "exact_one" | "exact_count" | "range" | "at_least"
};

struct CachedPdfDocumentDto {
    QString documentId;
    QString title;
    QString localPath;
    QString filename;
    std::uint64_t sizeBytes = 0;
    QString url;
    QString discussionRoomId;
};

struct ResolvedDocumentTargetDto {
    QString id;
    QString kind; // "memo" | "whiteboard" | "office_text" | "office_sheet" | "office_slides" | "office_drawing" | "pdf" | "other"
    QString title;
    QString url;
    QString previewUrl;
    QString context;
    QString discussionRoomId;
    bool canRead = false;
    bool canEdit = false;
    QString contentFileUrl;
    QString contentFileMime;
    std::uint64_t contentFileSize = 0;
};

struct AlkemioLinkTargetDto {
    QString kind; // "chat" | "document" | "post" | "space" | "external_url"
    QString roomId;
    QString spaceId;
    QString postId;
    QString title;
    QString url;
    ResolvedDocumentTargetDto documentTarget;
};

struct WopiDocumentSessionDto {
    QString documentId;
    QString docType; // "office_text" | "office_sheet" | "office_slides" | "office_drawing"
    QString title;
    QString editorUrl;
    QString token;
    QString expiresAt;
    std::int64_t expiresAtMs = 0;
    QString editDeniedReason;
    bool canEdit = false;
};

struct RoomMessageContextPageDto {
    QVector<TimelineItemDto> items;
    bool targetEventFound = false;
    QString startToken;
    QString endToken;
};

struct DocumentCanDto {
    bool read = false;
    bool edit = false;
    bool rename = false;
    bool canDelete = false;
    bool share = false;
    bool sign = false;
};

struct DocumentInfoDto {
    bool found = false;
    QString id;
    QString kind; // "memo" | "whiteboard"
    QString title;
    QString url;
    QString previewUrl;
    QString context;
    DocumentCanDto can;
    QString updatedAt;
    QString draftExpiresAt;
};

struct CollabStatusDto {
    QString phase = QStringLiteral("connecting"); // connecting|loading|live|reconnecting|offline|draining|ended|closed
    QString save = QStringLiteral("unconfirmed"); // unconfirmed|saving|saved|delayed
    QString banner; // "" or one of the 11 CollabBanner keys
    bool editable = false;
    bool viewOnly = false;
    bool hasUnsavedEdits = false;
    int users = 1;
};

struct BoardRectDto {
    double x = 0.0;
    double y = 0.0;
    double width = 0.0;
    double height = 0.0;

    bool isValid() const { return width > 0.0 && height > 0.0; }
};

struct BoardPointDto {
    double x = 0.0;
    double y = 0.0;
};

struct BoardDrawItemDto {
    QString id;
    quint64 epoch = 0;
    double x = 0.0;
    double y = 0.0;
    double width = 0.0;
    double height = 0.0;
    double angle = 0.0;
    BoardRectDto bounds;
    double opacity = 1.0;
    std::optional<BoardRectDto> clip;
    bool lifted = false;
    QByteArray ops;
};

struct BoardFrameInfoDto {
    QString id;
    QString name;
    double x = 0.0;
    double y = 0.0;
    double width = 0.0;
    double height = 0.0;
};

struct BoardCursorDto {
    quint64 clientId = 0;
    QString displayName;
    QString color;
    double x = 0.0;
    double y = 0.0;
    bool buttonDown = false;
    bool isLaser = false;
    std::optional<BoardRectDto> viewportBounds;
    bool isFollowed = false;
    QStringList selectedElementIds;
};

struct BoardLaserTrailDto {
    quint64 clientId = 0;
    QString color;
    QVector<BoardPointDto> points;
};

struct BoardTimerDto {
    QString startedBy;
    quint32 remainingSeconds = 0;
};

struct BoardHandleDto {
    QString kind; // "nw"|"n"|"ne"|"e"|"se"|"s"|"sw"|"w"|"rotate"|"start"|"end"
    BoardPointDto position;
};

struct BoardSelectionBoxDto {
    BoardRectDto bounds;
    double angle = 0.0;
    QVector<BoardHandleDto> handles;
};

struct BoardSnapGuideDto {
    BoardPointDto start;
    BoardPointDto end;
};

struct BoardStylePatchDto {
    std::optional<QString> strokeColor;
    std::optional<QString> backgroundColor;
    std::optional<double> strokeWidth;
    std::optional<QString> strokeStyle; // "solid"|"dashed"|"dotted"
    std::optional<QString> fillStyle;   // "solid"|"hachure"|"crossHatch"|"zigzag"
    std::optional<double> roughness;
    std::optional<bool> rounded;
    std::optional<double> opacity;
    std::optional<quint16> fontFamily;
    std::optional<double> fontSize;
    std::optional<QString> textAlign;   // "left"|"center"|"right"
    std::optional<QString> startArrowhead;
    std::optional<QString> endArrowhead;
    std::optional<QString> arrowType;   // "straight"|"curved"|"elbow"
};

struct BoardImageCropDto {
    double x = 0.0;
    double y = 0.0;
    double width = 0.0;
    double height = 0.0;
    double naturalWidth = 0.0;
    double naturalHeight = 0.0;
};

struct BoardStyleSummaryDto {
    BoardStylePatchDto values;
    QStringList mixedFields;
};

struct BoardUiStateDto {
    QString tool = QStringLiteral("select");
    bool toolLocked = false;
    quint64 selectionCount = 0;
    bool locked = false;
    bool grouped = false;
    BoardStyleSummaryDto style;
    bool canUndo = false;
    bool canRedo = false;
    bool gridEnabled = true;
    bool snapEnabled = true;
    QString cursorKind = QStringLiteral("default");
    QStringList selectedIds;
    std::optional<QString> selectedImageId;
    std::optional<BoardImageCropDto> selectedImageCrop;
    std::optional<QString> selectedElbowId;
    QVector<quint64> selectedElbowInteriorSegments;
    QVector<quint64> selectedElbowPinnedSegments;
};

struct BoardTextEditRequestDto {
    QString elementId;
    QString containerId;
    QString text;
    BoardRectDto bounds;
    double angle = 0.0;
    quint16 fontFamily = 2;
    double fontSize = 16.0;
};

struct BoardCameraDto {
    BoardPointDto origin;
    double zoom = 1.0;
};

struct BoardPointerSampleDto {
    BoardPointDto position;
    QString phase;  // "down"|"move"|"up"|"cancel"|"hover"
    QString device; // "mouse"|"touch"|"pen"
    bool shift = false;
    bool alt = false;
    bool control = false;
    double pressure = 0.5;
    bool predicted = false;
    quint8 clickCount = 1;
};

struct BoardMinimapItemDto {
    QString id;
    BoardRectDto bounds;
    std::optional<QString> fillColor;
    QString strokeColor;
    bool isFrame = false;
    bool isSelected = false;
};

struct BoardMinimapDto {
    std::optional<BoardRectDto> sceneBounds;
    std::optional<BoardRectDto> viewport;
    QVector<BoardMinimapItemDto> items;
};

struct BoardSearchHitDto {
    QString elementId;
    QString snippet;
    BoardRectDto bounds;
    bool isFrame = false;
};

struct BoardCommandDto {
    QString kind; // setTool|setToolLocked|selectAll|clearSelection|deleteSelection|duplicateSelection|groupSelection|ungroupSelection|bringForward|sendBackward|bringToFront|sendToBack|toggleLockSelection|toggleGrid|toggleSnap|setStyle|undo|redo|commitTextEdit|cancelTextEdit|insertImage|setImageCrop|pinElbowSegment
    QString tool;
    bool locked = false;
    BoardStylePatchDto patch;
    QString elementId;
    QString text;
    QString imageFileId;
    QString imageStorageId;
    double imageX = 0.0;
    double imageY = 0.0;
    double imageWidth = 0.0;
    double imageHeight = 0.0;
    bool hasCrop = false;
    BoardImageCropDto crop;
    quint64 segmentIndex = 0;
    bool pinned = false;
};

struct BoardImageUploadDto {
    QString filename;
    QString mimeType;
    QByteArray bytes;
    double x = 0.0;
    double y = 0.0;
    double width = 0.0;
    double height = 0.0;
};

struct BoardOverlayDto {
    QVector<BoardCursorDto> cursors;
    QVector<BoardLaserTrailDto> laserTrails;
    std::optional<BoardTimerDto> timer;
    QVector<BoardFrameInfoDto> frameLabels;
    std::optional<quint64> presenter;
    std::optional<BoardSelectionBoxDto> selectionBox;
    std::optional<BoardRectDto> marquee;
    QVector<BoardSnapGuideDto> snapGuides;
    std::optional<BoardRectDto> bindingHalo;
    QVector<BoardPointDto> eraserTrail;
    std::optional<double> gridSpacing;
};

struct BoardAssetRequestDto {
    QString fileId;
    QString storageId;
    QString size; // "card" | "screen" | "original"
};

struct BoardEffectDto {
    QString kind; // "reaction" | "timerChanged"
    QString emoji;
    double x = 0.0;
    double y = 0.0;
    QString senderName;
    QString color;
};

struct BoardFrameDto {
    quint64 rev = 0;
    bool full = false;
    QVector<BoardDrawItemDto> upserts;
    QStringList removes;
    bool hasOrder = false;
    QStringList order;
    QString backgroundColor;
    std::optional<BoardRectDto> sceneBounds;
    QVector<BoardFrameInfoDto> frames;
    std::optional<BoardOverlayDto> overlay;
    std::optional<BoardRectDto> cameraFitRect;
    QVector<BoardEffectDto> effects;
    QVector<BoardAssetRequestDto> assetRequests;
    std::optional<BoardUiStateDto> ui;
    std::optional<BoardTextEditRequestDto> textEdit;
};

struct AlkemioNotificationsPageDto {
    QVector<AlkemioNotificationItemDto> items;
    int unreadCount = 0;
    QString endCursor;
    bool hasNextPage = false;
};

enum class PushRouteKind {
    None,
    OpenChat,
    OpenExternalUrl,
};

struct PushRouteTargetDto {
    PushRouteKind kind = PushRouteKind::None;
    QString roomUuid;
    QString url;
};

enum class ActorKind {
    User,
    Agent,
    Organization,
    Generic,
};

struct ActorLinkDto {
    QString id;
    QString role;
    QString uri;
    QString title;
    QString description;
    int sortOrder = 0;
};

struct ActorProfileDto {
    QString id;
    bool isSelf = false;
    QString actorType;
    ActorKind kind = ActorKind::User;
    QString handle;
    QString displayName;
    QString tagline;
    QString description;
    QString avatarMxcUri;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
    QString locationDisplay;
    QString email;
    QString phone;
    QString website;
    QStringList skills;
    QStringList keywords;
    QVector<ActorLinkDto> links;
};

struct UpdateActorProfileInputDto {
    std::optional<QString> displayName;
    std::optional<QString> tagline;
    std::optional<QString> description;
    std::optional<QString> handle;
    std::optional<QString> firstName;
    std::optional<QString> lastName;
    std::optional<QString> phone;
};

enum class UserContactPolicy {
    AnyRegistered,
    Nobody,
};

enum class ProfileVisibility {
    Public,
    Registered,
    Members,
};

struct AccountPrivacySettingsDto {
    UserContactPolicy chatContact = UserContactPolicy::AnyRegistered;
    bool allowEmailContact = true;
    ProfileVisibility profileVisibility = ProfileVisibility::Registered;
    bool showContributionRolesPublicly = true;

    bool operator==(const AccountPrivacySettingsDto &other) const = default;
};

enum class SharedContentKind {
    Media,
    Files,
    Links,
};

struct SharedContentCountsDto {
    int mediaCount = 0;
    int filesCount = 0;
    int linksCount = 0;

    bool operator==(const SharedContentCountsDto &other) const = default;
};

struct SharedContentItemDto {
    QString messageId;
    QString roomId;
    QString senderId;
    QString senderName;
    std::int64_t timestampMs = 0;
    SharedContentKind kind = SharedContentKind::Media;
    QString mediaKind;
    QString mxcUri;
    QString mimeType;
    QString filename;
    int width = 0;
    int height = 0;
    std::uint64_t sizeBytes = 0;
    std::uint64_t durationMs = 0;
    bool isVoiceNote = false;
    QString url;
    QString urlDomain;
    QString textSnippet;
};

// Slice 6: Shared Rust Emoji Catalog, Mention Ranker, and Clarity Calls / Screen Share DTOs
struct EmojiEntryDto {
    QString emoji;
    QString category;
    QString name;
    QString shortcode;
    QStringList keywords;
};

struct EmojiShortcodeQueryDto {
    bool hasQuery = false;
    QString query;
    std::uint32_t startByte = 0;
    std::uint32_t endByte = 0;
    std::uint32_t startUtf16 = 0;
    std::uint32_t endUtf16 = 0;
};

struct MentionQueryDto {
    bool hasQuery = false;
    QString query;
    std::uint32_t startByte = 0;
    std::uint32_t endByte = 0;
    std::uint32_t startUtf16 = 0;
    std::uint32_t endUtf16 = 0;
};

struct MentionCandidateDto {
    bool isRoom = false;
    QString actorId;
    QString matrixUserId;
    QString displayName;
    QString insertLabel;
    QString avatarMxc;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
};

enum class CallConnectionState {
    Disconnected,
    Connecting,
    Connected,
    Reconnecting,
    Failed,
};

enum class CallSurfaceMode {
    Hidden,
    Stage,
    MinimizedCard,
};

enum class CallLayoutMode {
    Grid,
    Speaker,
    ShareFocus,
};

enum class ScreenShareOptimization {
    SharpText,
    SmoothVideo,
};

struct ScreenShareCapabilitiesDto {
    bool canEnumerateDisplays = true;
    bool canEnumerateWindows = true;
    bool canCaptureSystemAudio = true;
    bool canToggleCursor = true;
    bool usesSystemPickerPortal = false;
};

struct ScreenShareOptionsDto {
    bool includeSystemAudio = false;
    bool showCursor = true;
    ScreenShareOptimization optimization = ScreenShareOptimization::SharpText;
};

struct ScreenShareSourceDto {
    QString id;
    QString title;
    QString kind; // "screen" | "window"
    QString subtitle;
    int accentIndex = 0;
    int width = 0;
    int height = 0;
    bool isPrimary = false;
};

struct CallParticipantDto {
    QString id;
    QString displayName;
    QString avatarMxc;
    QString avatarMonogram;
    std::uint8_t avatarColorIndex = 0;
    bool isLocal = false;
    bool isSpeaking = false;
    bool isMuted = false;
    bool hasCamera = false;
    bool hasScreenShare = false;
};

struct IncomingCallDto {
    bool active = false;
    QString roomId;
    QString roomTitle;
    QString callId;
    QString notificationEventId;
    QString memberEventId;
    QString callerId;
    QString callerName;
    QString callerAvatarMxc;
    QString callerMonogram;
    std::uint8_t callerColorIndex = 0;
    bool isVideo = false;
    std::int64_t expiresAtMs = 0;
};

struct LiveKitJoinDto {
    QString roomId;
    QString callId;
    QString livekitUrl;
    QString jwt;
    QString memberEventId;
    QString joinToken;
};

struct CallAudioDeviceDto {
    QString id;
    QString name;
    bool isDefault = false;
};

struct CallAudioDevicesDto {
    QVector<CallAudioDeviceDto> inputs;
    QVector<CallAudioDeviceDto> outputs;
};

struct CallMediaSnapshotDto {
    CallConnectionState connectionState = CallConnectionState::Disconnected;
    QString errorMessage;
    bool isMicEnabled = true;
    bool isCameraEnabled = false;
    bool isScreenSharing = false;
    QVector<CallParticipantDto> participants;
};

struct CallVideoFrameDto {
    QString participantId;
    bool isScreenShare = false;
    int width = 0;
    int height = 0;
    int stride = 0;
    QByteArray rgba;
};

struct CallSessionDto {
    bool active = false;
    QString roomId;
    QString roomTitle;
    QString callId;
    CallConnectionState connectionState = CallConnectionState::Disconnected;
    QString errorMessage;
    CallSurfaceMode surfaceMode = CallSurfaceMode::Hidden;
    CallLayoutMode layoutMode = CallLayoutMode::Grid;
    bool stageExpanded = false;
    std::int64_t startedAtMs = 0;
    std::uint64_t elapsedSecs = 0;
    bool isMicEnabled = true;
    bool isCameraEnabled = false;
    bool isScreenSharing = false;
    QString sharingSourceTitle;
    ScreenShareOptionsDto shareOptions;
    QVector<CallParticipantDto> participants;
    ScreenShareCapabilitiesDto capabilities;
};

struct ActivityBriefingSummaryDto {
    int needsYouBadgeCount = 0;
    int movedCount = 0;
    int stillOpenCount = 0;
    int earlierCount = 0;
    int distinctSpaceCount = 0;
    bool stillOpenExpandedByDefault = false;
};

struct ActivityBriefingGroupDto {
    QString groupId;
    QString section; // "needs_you" | "moved" | "still_open" | "earlier"
    QString primaryItemId;
    QStringList itemIds;
    QString targetSpaceId;
    QString targetSpaceName;
    QString targetPostId;
    QString targetTitle;
    QStringList actorNames;
    QString reasonKind; // "mention" | "reply" | "comments_on_response" | "latest_update"
    QString reasonActor;
    QString reasonExcerpt;
    int totalCount = 0;
    int unreadCount = 0;
    std::int64_t latestCreatedAtMs = 0;
    bool isGrouped = false;
};

enum class ActivityFeedTapAction {
    SelectOrPushDetail,
    OpenDocument,
    OpenChatRoom,
    OpenBrowser,
};

enum class ActivityOpenTargetAction {
    OpenDocument,
    OpenChatRoom,
    OpenCommentDeepLink,
    OpenSpace,
    OpenBrowser,
    None,
};

struct ActivityFeedTapInputDto {
    bool hasNativeDocumentTarget = false;
    bool hasMatchedChatRoom = false;
    bool hasHttpUrl = false;
    bool isCompactPhone = false;
    bool forceBrowser = false;
};

struct ActivityOpenTargetInputDto {
    bool hasNativeDocumentTarget = false;
    bool hasMatchedChatRoom = false;
    bool hasCommentDeepLink = false;
    bool hasSpaceTarget = false;
    bool hasHttpUrl = false;
    bool experimentalSpacesEnabled = false;
    bool supportsStandaloneCommentSheet = false;
    bool forceBrowser = false;
};

} // namespace alkemio::bridge
