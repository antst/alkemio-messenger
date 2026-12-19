#pragma once

#include <QString>
#include <QStringList>
#include <QVector>
#include <cstdint>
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
    PresenceState peerPresence = PresenceState::Offline;
    bool isAiAssistant = false;
    QString activeCallId;
    QStringList activeCallParticipants;
    QStringList folderIds;
    bool canEditInfo = false;
    bool canInvite = false;
    bool canKickBan = false;
    bool canManageRoles = false;
};

struct TimelineItemDto {
    QString id;
    QString roomId;
    QString senderId;
    QString senderName;
    QString senderAvatarMxc;
    QString senderAvatarMonogram;
    std::uint8_t senderAvatarColorIndex = 0;
    bool isSelf = false;
    std::int64_t timestampMs = 0;
    QString bodyPlain;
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
    QString threadRootId;
    std::uint32_t threadReplyCount = 0;
    QVector<ReactionGroupDto> reactions;
    SendState sendState = SendState::Sent;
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

} // namespace alkemio::bridge
