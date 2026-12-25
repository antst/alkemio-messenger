#include "bridge/LiveAlkemioBackend.h"
#include "bridge/RustCoreHelpers.h"

#ifdef ALKEMIO_HAS_CPP_BRIDGE

#include <QDir>
#include <QMetaObject>
#include <QPointer>
#include <QUrl>

namespace alkemio::bridge {

namespace {

namespace cb = alkemio::cpp_bridge;

class QtSecureStoreHost final : public cb::CppSecureStoreHost {
public:
    explicit QtSecureStoreHost(std::unique_ptr<alkemio::platform::SecureStoreShim> shim)
        : m_shim(std::move(shim)) {}

    bool get_value(const std::string &key,
                   bool &out_found,
                   std::string &out_value,
                   std::string &out_error) const override {
        if (!m_shim) {
            out_error = "secure store shim is null";
            return false;
        }
        const auto res = m_shim->get(QString::fromUtf8(key.data(), static_cast<qsizetype>(key.size())));
        if (!res.ok) {
            out_error = res.errorMessage.toStdString();
            return false;
        }
        out_found = res.value.has_value();
        out_value = out_found ? res.value->toStdString() : std::string();
        return true;
    }

    bool set_value(const std::string &key,
                   const std::string &value,
                   std::string &out_error) const override {
        if (!m_shim) {
            out_error = "secure store shim is null";
            return false;
        }
        const auto res = m_shim->set(
            QString::fromUtf8(key.data(), static_cast<qsizetype>(key.size())),
            QString::fromUtf8(value.data(), static_cast<qsizetype>(value.size())));
        if (!res.ok) {
            out_error = res.errorMessage.toStdString();
            return false;
        }
        return true;
    }

    bool remove_value(const std::string &key, std::string &out_error) const override {
        if (!m_shim) {
            out_error = "secure store shim is null";
            return false;
        }
        const auto res = m_shim->remove(QString::fromUtf8(key.data(), static_cast<qsizetype>(key.size())));
        if (!res.ok) {
            out_error = res.errorMessage.toStdString();
            return false;
        }
        return true;
    }

    std::string writer_scope_id() const override {
        return m_shim ? m_shim->writerScopeId().toStdString() : std::string();
    }

private:
    std::unique_ptr<alkemio::platform::SecureStoreShim> m_shim;
};

QString toQString(const rust::String &s) {
    return QString::fromUtf8(s.data(), static_cast<qsizetype>(s.size()));
}

QStringList toQStringList(const rust::Vec<rust::String> &vec) {
    QStringList out;
    out.reserve(static_cast<qsizetype>(vec.size()));
    for (const auto &item : vec) {
        out.append(toQString(item));
    }
    return out;
}

ErrorKind mapErrorKind(cb::CppErrorKind kind) {
    switch (kind) {
    case cb::CppErrorKind::None: return ErrorKind::Internal;
    case cb::CppErrorKind::InvalidArgument: return ErrorKind::InvalidArgument;
    case cb::CppErrorKind::Unauthenticated: return ErrorKind::Unauthenticated;
    case cb::CppErrorKind::SecondFactorRequired: return ErrorKind::SecondFactorRequired;
    case cb::CppErrorKind::Forbidden: return ErrorKind::Forbidden;
    case cb::CppErrorKind::NotFound: return ErrorKind::NotFound;
    case cb::CppErrorKind::Network: return ErrorKind::Network;
    case cb::CppErrorKind::Unavailable: return ErrorKind::Unavailable;
    case cb::CppErrorKind::Storage: return ErrorKind::Storage;
    case cb::CppErrorKind::RateLimited: return ErrorKind::RateLimited;
    case cb::CppErrorKind::Internal: return ErrorKind::Internal;
    }
    return ErrorKind::Internal;
}

BackendError mapError(const cb::CppError &err) {
    return BackendError{
        .kind = mapErrorKind(err.kind),
        .rawMessage = toQString(err.message),
        .retryAfterMs = err.retry_after_ms,
    };
}

SyncStatusDto mapSyncStatus(const cb::CppSyncStatus &status) {
    SyncStatusKind kind = SyncStatusKind::Idle;
    switch (status.kind) {
    case cb::CppSyncStatusKind::Idle: kind = SyncStatusKind::Idle; break;
    case cb::CppSyncStatusKind::Connecting: kind = SyncStatusKind::Connecting; break;
    case cb::CppSyncStatusKind::Syncing: kind = SyncStatusKind::Syncing; break;
    case cb::CppSyncStatusKind::Backoff: kind = SyncStatusKind::Backoff; break;
    case cb::CppSyncStatusKind::Disconnected: kind = SyncStatusKind::Disconnected; break;
    }
    return SyncStatusDto{kind, status.retry_in_ms};
}

RoomKind mapRoomKind(cb::CppRoomKind kind) {
    switch (kind) {
    case cb::CppRoomKind::Direct: return RoomKind::Direct;
    case cb::CppRoomKind::Group: return RoomKind::Group;
    case cb::CppRoomKind::Updates: return RoomKind::Updates;
    case cb::CppRoomKind::Comments: return RoomKind::Comments;
    case cb::CppRoomKind::Discussion: return RoomKind::Discussion;
    }
    return RoomKind::Group;
}

PresenceState mapPresence(cb::CppPresenceState p) {
    switch (p) {
    case cb::CppPresenceState::Online: return PresenceState::Online;
    case cb::CppPresenceState::Unavailable: return PresenceState::Unavailable;
    case cb::CppPresenceState::Offline: return PresenceState::Offline;
    }
    return PresenceState::Offline;
}

SendState mapSendState(cb::CppSendState s) {
    switch (s) {
    case cb::CppSendState::LocalEcho: return SendState::LocalEcho;
    case cb::CppSendState::Sent: return SendState::Sent;
    case cb::CppSendState::Failed: return SendState::Failed;
    }
    return SendState::Sent;
}

MemberRole mapMemberRole(cb::CppMemberRole r) {
    switch (r) {
    case cb::CppMemberRole::Admin: return MemberRole::Admin;
    case cb::CppMemberRole::Moderator: return MemberRole::Moderator;
    case cb::CppMemberRole::Member: return MemberRole::Member;
    case cb::CppMemberRole::ReadOnly: return MemberRole::ReadOnly;
    }
    return MemberRole::Member;
}

QHash<QString, PresenceState> mapActorPresenceList(const cb::CppActorPresenceListResult &res) {
    QHash<QString, PresenceState> out;
    if (res.error.has_error) {
        return out;
    }
    out.reserve(static_cast<qsizetype>(res.entries.size()));
    for (const auto &entry : res.entries) {
        out.insert(toQString(entry.actor_id), mapPresence(entry.presence));
    }
    return out;
}

RoomSummaryDto mapRoomSummary(const cb::CppRoomSummary &r,
                              const QHash<QString, PresenceState> &knownHumanPresence) {
    RoomSummaryDto out;
    out.id = toQString(r.id);
    out.kind = mapRoomKind(r.kind);
    out.title = toQString(r.title);
    out.topic = toQString(r.topic);
    out.avatarMxc = toQString(r.avatar_mxc);
    out.avatarMonogram = toQString(r.avatar_monogram);
    out.avatarColorIndex = r.avatar_color_index;
    out.unreadCount = r.unread_count;
    out.highlightCount = r.highlight_count;
    out.lastMessageId = toQString(r.last_message_id);
    out.lastMessagePreview = toQString(r.last_message_preview);
    if (r.has_last_message_ts) {
        out.lastMessageTsMs = r.last_message_ts_ms;
    }
    out.typingActorIds = toQStringList(r.typing_actor_ids);
    out.typingNames = toQStringList(r.typing_names);
    out.isPinned = r.is_pinned;
    out.isMuted = r.is_muted;
    out.isArchived = r.is_archived;
    out.isMarkedUnread = r.is_marked_unread;
    out.draftText = toQString(r.draft_text);
    out.directPeerId = toQString(r.direct_peer_id);
    out.isAiAssistant = r.is_virtual_contributor;
    // Derive optional DM peer presence authoritatively from Rust's known-human presence map
    // (omits groups, virtual contributors, agents, and unresolved cold-start peers).
    if (out.kind == RoomKind::Direct && !out.isAiAssistant && !out.directPeerId.isEmpty()) {
        const auto it = knownHumanPresence.constFind(out.directPeerId);
        if (it != knownHumanPresence.cend()) {
            out.peerPresence = it.value();
        }
    }
    out.activeCallId = toQString(r.active_call_id);
    out.activeCallParticipants = toQStringList(r.active_call_participants);
    out.folderIds = toQStringList(r.folder_ids);
    out.canEditInfo = r.can_edit_info;
    out.canInvite = r.can_invite;
    out.canKickBan = r.can_kick_ban;
    out.canManageRoles = r.can_manage_roles;
    out.canResetConversation = r.can_reset_conversation;
    return out;
}

QVector<RoomSummaryDto> mapRooms(const rust::Vec<cb::CppRoomSummary> &rooms,
                                 const QHash<QString, PresenceState> &knownHumanPresence) {
    QVector<RoomSummaryDto> out;
    out.reserve(static_cast<qsizetype>(rooms.size()));
    for (const auto &r : rooms) {
        out.append(mapRoomSummary(r, knownHumanPresence));
    }
    return out;
}

TimelineItemDto mapTimelineItem(const cb::CppTimelineItem &t) {
    TimelineItemDto out;
    out.id = toQString(t.id);
    out.roomId = toQString(t.room_id);
    out.senderId = toQString(t.sender_id);
    out.senderName = toQString(t.sender_name);
    out.senderAvatarMxc = toQString(t.sender_avatar_mxc);
    out.senderAvatarMonogram = toQString(t.sender_avatar_monogram);
    out.senderAvatarColorIndex = t.sender_avatar_color_index;
    out.senderIsVirtualContributor = t.sender_is_virtual_contributor;
    out.timestampMs = t.timestamp_ms;
    out.bodyPlain = toQString(t.body_plain);
    out.displayBodyPlain = toQString(t.display_body_plain);
    out.mediaMxcUri = toQString(t.media_mxc_uri);
    out.mediaMimeType = toQString(t.media_mime_type);
    out.mediaFilename = toQString(t.media_filename);
    out.mediaKind = toQString(t.media_kind);
    out.mediaWidth = static_cast<int>(t.media_width);
    out.mediaHeight = static_cast<int>(t.media_height);
    out.mediaSizeBytes = static_cast<std::int64_t>(t.media_size_bytes);
    out.mediaDurationMs = static_cast<std::int64_t>(t.media_duration_ms);
    out.isVoiceNote = t.is_voice_note;
    out.isRedacted = t.is_redacted;
    out.isEdited = t.is_edited;
    out.mentionsMe = t.mentions_room;
    out.replyToId = toQString(t.reply_to_id);
    out.replyPreviewSender = toQString(t.reply_preview_sender);
    out.replyPreviewSnippet = toQString(t.reply_preview_snippet);
    out.replyQuoteExcerpt = toQString(t.reply_quote_excerpt);
    out.threadRootId = toQString(t.thread_root_id);
    out.threadReplyCount = t.thread_reply_count;
    out.reactions.reserve(static_cast<qsizetype>(t.reactions.size()));
    for (const auto &rx : t.reactions) {
        out.reactions.append(ReactionGroupDto{
            .key = toQString(rx.key),
            .count = rx.count,
            .reactedByMe = rx.reacted_by_me,
            .myReactionEventId = toQString(rx.my_reaction_event_id),
            .sampleReactorNames = toQStringList(rx.preview_senders),
        });
    }
    out.sendState = mapSendState(t.send_state);
    out.isGroupedWithPrevious = t.is_grouped_with_previous;
    out.startsNewDayUtc = t.starts_new_day_utc;
    out.hasServerGrouping = true;
    return out;
}

ChatFolderKind mapFolderKind(cb::CppChatFolderKind k) {
    switch (k) {
    case cb::CppChatFolderKind::All: return ChatFolderKind::All;
    case cb::CppChatFolderKind::Unread: return ChatFolderKind::Unread;
    case cb::CppChatFolderKind::People: return ChatFolderKind::People;
    case cb::CppChatFolderKind::Groups: return ChatFolderKind::Groups;
    case cb::CppChatFolderKind::Custom: return ChatFolderKind::Custom;
    }
    return ChatFolderKind::Custom;
}

ChatFolderSummaryDto mapFolderSummary(const cb::CppChatFolderSummary &s) {
    return ChatFolderSummaryDto{
        .id = toQString(s.folder.id),
        .kind = mapFolderKind(s.folder.kind),
        .title = toQString(s.folder.title),
        .iconEmoji = toQString(s.folder.icon_emoji),
        .position = s.folder.position,
        .isHidden = s.folder.is_hidden,
        .showsUnreadCount = s.folder.shows_unread_count,
        .chatCount = static_cast<int>(s.chat_count),
        .unreadChatCount = static_cast<int>(s.unread_chat_count),
        .mutedUnreadChatCount = static_cast<int>(s.muted_unread_chat_count),
        .mentionCount = static_cast<int>(s.mention_count),
    };
}

QuickSwitcherItemDto mapQuickSwitcherItem(const cb::CppQuickSwitcherItem &it) {
    return QuickSwitcherItemDto{
        .kind = (it.kind == cb::CppQuickSwitcherKind::Folder) ? QuickSwitcherKind::Folder : QuickSwitcherKind::Chat,
        .id = toQString(it.id),
        .title = toQString(it.title),
        .subtitle = toQString(it.subtitle),
        .avatarMxc = toQString(it.avatar_mxc),
        .avatarMonogram = toQString(it.avatar_monogram),
        .avatarColorIndex = it.avatar_color_index,
        .iconEmoji = toQString(it.icon_emoji),
        .unreadCount = static_cast<int>(it.unread_count),
        .isMuted = it.is_muted,
        .matchScore = it.match_score,
    };
}

QVector<TimelineItemDto> mapTimelineItems(const rust::Vec<cb::CppTimelineItem> &items) {
    QVector<TimelineItemDto> out;
    out.reserve(static_cast<qsizetype>(items.size()));
    for (const auto &it : items) {
        out.append(mapTimelineItem(it));
    }
    return out;
}

RoomMemberDto mapRoomMember(const cb::CppRoomMember &m) {
    return RoomMemberDto{
        .actorId = toQString(m.actor_id),
        .displayName = toQString(m.display_name),
        .avatarMxc = toQString(m.avatar_mxc),
        .avatarMonogram = toQString(m.avatar_monogram),
        .avatarColorIndex = m.avatar_color_index,
        .role = mapMemberRole(m.role),
        .presence = mapPresence(m.presence),
        .isVirtualContributor = m.is_virtual_contributor,
    };
}

cb::CppRoomKind toCppRoomKind(RoomKind k) {
    switch (k) {
    case RoomKind::Direct: return cb::CppRoomKind::Direct;
    case RoomKind::Group: return cb::CppRoomKind::Group;
    case RoomKind::Updates: return cb::CppRoomKind::Updates;
    case RoomKind::Comments: return cb::CppRoomKind::Comments;
    case RoomKind::Discussion: return cb::CppRoomKind::Discussion;
    }
    return cb::CppRoomKind::Direct;
}

AppPreferencesDto mapPreferences(const cb::CppAppPreferences &p) {
    AppPreferencesDto out;
    out.sendKey = (p.send_key == cb::CppSendKeyBehavior::ModifierEnter)
                      ? SendKeyBehavior::ModifierEnter
                      : SendKeyBehavior::Enter;
    out.showLinkPreviews = p.show_link_previews;
    out.showArchivedChats = p.show_archived_chats;
    switch (p.appearance) {
    case cb::CppAppearancePreference::System: out.appearance = AppearancePreference::System; break;
    case cb::CppAppearancePreference::Light: out.appearance = AppearancePreference::Light; break;
    case cb::CppAppearancePreference::Dark: out.appearance = AppearancePreference::Dark; break;
    }
    out.closeToTray = p.close_to_tray;
    out.launchAtLogin = p.launch_at_login;
    out.sendReadReceipts = p.send_read_receipts;
    out.sendTypingIndicators = p.send_typing_indicators;
    out.notificationsEnabled = p.notifications_enabled;
    switch (p.notification_scope) {
    case cb::CppNotificationScope::AllMessages: out.notificationScope = NotificationScope::AllMessages; break;
    case cb::CppNotificationScope::MentionsAndPeople: out.notificationScope = NotificationScope::MentionsAndPeople; break;
    case cb::CppNotificationScope::Nothing: out.notificationScope = NotificationScope::Nothing; break;
    }
    out.showMessagePreview = p.show_message_preview;
    out.playSound = p.play_sound;
    switch (p.sound) {
    case cb::CppNotificationSound::Default: out.sound = NotificationSound::Default; break;
    case cb::CppNotificationSound::Pop: out.sound = NotificationSound::Pop; break;
    case cb::CppNotificationSound::Bell: out.sound = NotificationSound::Bell; break;
    case cb::CppNotificationSound::Soft: out.sound = NotificationSound::Soft; break;
    case cb::CppNotificationSound::None: out.sound = NotificationSound::None; break;
    }
    out.playSoundInOpenChat = p.play_sound_in_open_chat;
    out.muteSoundsInCall = p.mute_sounds_in_call;
    switch (p.badge_mode) {
    case cb::CppAppBadgeMode::UnreadMessages: out.badgeMode = AppBadgeMode::UnreadMessages; break;
    case cb::CppAppBadgeMode::UnreadChats: out.badgeMode = AppBadgeMode::UnreadChats; break;
    case cb::CppAppBadgeMode::Off: out.badgeMode = AppBadgeMode::Off; break;
    }
    out.experimentalSpacesEnabled = p.experimental_spaces_enabled;
    return out;
}

cb::CppAppPreferences toCppPreferences(const AppPreferencesDto &p) {
    cb::CppAppPreferences out{};
    out.send_key = (p.sendKey == SendKeyBehavior::ModifierEnter)
                       ? cb::CppSendKeyBehavior::ModifierEnter
                       : cb::CppSendKeyBehavior::Enter;
    out.show_link_previews = p.showLinkPreviews;
    out.show_archived_chats = p.showArchivedChats;
    switch (p.appearance) {
    case AppearancePreference::System: out.appearance = cb::CppAppearancePreference::System; break;
    case AppearancePreference::Light: out.appearance = cb::CppAppearancePreference::Light; break;
    case AppearancePreference::Dark: out.appearance = cb::CppAppearancePreference::Dark; break;
    }
    out.close_to_tray = p.closeToTray;
    out.launch_at_login = p.launchAtLogin;
    out.send_read_receipts = p.sendReadReceipts;
    out.send_typing_indicators = p.sendTypingIndicators;
    out.notifications_enabled = p.notificationsEnabled;
    switch (p.notificationScope) {
    case NotificationScope::AllMessages: out.notification_scope = cb::CppNotificationScope::AllMessages; break;
    case NotificationScope::MentionsAndPeople: out.notification_scope = cb::CppNotificationScope::MentionsAndPeople; break;
    case NotificationScope::Nothing: out.notification_scope = cb::CppNotificationScope::Nothing; break;
    }
    out.show_message_preview = p.showMessagePreview;
    out.play_sound = p.playSound;
    switch (p.sound) {
    case NotificationSound::Default: out.sound = cb::CppNotificationSound::Default; break;
    case NotificationSound::Pop: out.sound = cb::CppNotificationSound::Pop; break;
    case NotificationSound::Bell: out.sound = cb::CppNotificationSound::Bell; break;
    case NotificationSound::Soft: out.sound = cb::CppNotificationSound::Soft; break;
    case NotificationSound::None: out.sound = cb::CppNotificationSound::None; break;
    }
    out.play_sound_in_open_chat = p.playSoundInOpenChat;
    out.mute_sounds_in_call = p.muteSoundsInCall;
    switch (p.badgeMode) {
    case AppBadgeMode::UnreadMessages: out.badge_mode = cb::CppAppBadgeMode::UnreadMessages; break;
    case AppBadgeMode::UnreadChats: out.badge_mode = cb::CppAppBadgeMode::UnreadChats; break;
    case AppBadgeMode::Off: out.badge_mode = cb::CppAppBadgeMode::Off; break;
    }
    out.experimental_spaces_enabled = p.experimentalSpacesEnabled;
    return out;
}

NotificationSound mapSound(cb::CppNotificationSound s) {
    switch (s) {
    case cb::CppNotificationSound::Default: return NotificationSound::Default;
    case cb::CppNotificationSound::Pop: return NotificationSound::Pop;
    case cb::CppNotificationSound::Bell: return NotificationSound::Bell;
    case cb::CppNotificationSound::Soft: return NotificationSound::Soft;
    case cb::CppNotificationSound::None: return NotificationSound::None;
    }
    return NotificationSound::None;
}

QString mapDocumentKind(cb::CppDocumentKind k) {
    switch (k) {
    case cb::CppDocumentKind::Memo: return QStringLiteral("memo");
    case cb::CppDocumentKind::Whiteboard: return QStringLiteral("whiteboard");
    case cb::CppDocumentKind::OfficeText: return QStringLiteral("office_text");
    case cb::CppDocumentKind::OfficeSheet: return QStringLiteral("office_sheet");
    case cb::CppDocumentKind::OfficeSlides: return QStringLiteral("office_slides");
    case cb::CppDocumentKind::OfficeDrawing: return QStringLiteral("office_drawing");
    case cb::CppDocumentKind::Pdf: return QStringLiteral("pdf");
    case cb::CppDocumentKind::Other: return QStringLiteral("other");
    }
    return QStringLiteral("other");
}

QString mapBriefingSection(cb::CppActivityBriefingSection s) {
    switch (s) {
    case cb::CppActivityBriefingSection::NeedsYou: return QStringLiteral("needs_you");
    case cb::CppActivityBriefingSection::Moved: return QStringLiteral("moved");
    case cb::CppActivityBriefingSection::StillOpen: return QStringLiteral("still_open");
    case cb::CppActivityBriefingSection::Earlier: return QStringLiteral("earlier");
    }
    return QStringLiteral("earlier");
}

AlkemioNotificationsPageDto mapNotificationsPage(const cb::CppAlkemioNotificationsPage &page) {
    AlkemioNotificationsPageDto out;
    out.unreadCount = static_cast<int>(page.unread_count);
    out.endCursor = toQString(page.end_cursor);
    out.hasNextPage = page.has_next_page;
    out.items.reserve(static_cast<qsizetype>(page.items.size()));
    for (const auto &it : page.items) {
        const QString docKind = it.has_document_target ? mapDocumentKind(it.document_kind) : QString();
        out.items.append(AlkemioNotificationItemDto{
            .id = toQString(it.id),
            .category = toQString(it.category),
            .kind = toQString(it.kind),
            .title = toQString(it.title),
            .body = toQString(it.body),
            .actorName = toQString(it.actor_name),
            .actorAvatarMxc = toQString(it.actor_avatar_mxc),
            .actorAvatarMonogram = toQString(it.actor_avatar_monogram),
            .actorAvatarColorIndex = it.actor_avatar_color_index,
            .isRead = it.is_read,
            .createdAtMs = it.created_at_ms,
            .browserUrl = toQString(it.browser_url),
            .hasDocumentTarget = it.has_document_target,
            .documentId = it.has_document_target ? toQString(it.document_id) : QString(),
            .documentKind = docKind,
            .documentTitle = it.has_document_target ? toQString(it.document_title) : QString(),
            .documentUrl = it.has_document_target ? toQString(it.document_url) : QString(),
            .documentDiscussionRoomId = it.has_document_target ? toQString(it.document_discussion_room_id) : QString(),
            .targetRoomId = toQString(it.target_room_id),
            .targetMessageId = toQString(it.target_message_id),
            .targetSpaceId = toQString(it.target_space_id),
            .targetSpaceName = toQString(it.target_space_name),
            .targetPostId = toQString(it.target_post_id),
            .targetRequestId = toQString(it.target_request_id),
            .hasInvitationAction = it.has_invitation_action,
            .invitationRequestId = it.has_invitation_action ? toQString(it.invitation_request_id) : QString(),
            .invitationSpaceId = it.has_invitation_action ? toQString(it.invitation_space_id) : QString(),
            .invitationAcceptEvent = it.has_invitation_action ? toQString(it.invitation_accept_event) : QString(),
            .invitationRejectEvent = it.has_invitation_action ? toQString(it.invitation_reject_event) : QString(),
            .briefingSection = mapBriefingSection(it.briefing_section),
        });
    }
    return out;
}

ActorKind mapActorKind(cb::CppActorKind k) {
    switch (k) {
    case cb::CppActorKind::User: return ActorKind::User;
    case cb::CppActorKind::Agent: return ActorKind::Agent;
    case cb::CppActorKind::Organization: return ActorKind::Organization;
    case cb::CppActorKind::Generic: return ActorKind::Generic;
    }
    return ActorKind::User;
}

ActorProfileDto mapActorProfile(const cb::CppActorProfile &p) {
    ActorProfileDto out;
    out.id = toQString(p.id);
    out.isSelf = p.is_self;
    out.actorType = toQString(p.actor_type);
    out.kind = mapActorKind(p.kind);
    out.handle = toQString(p.handle);
    out.displayName = toQString(p.display_name);
    out.tagline = toQString(p.tagline);
    out.description = toQString(p.description);
    out.avatarMxcUri = toQString(p.avatar_mxc_uri);
    out.avatarMonogram = toQString(p.avatar_monogram);
    out.avatarColorIndex = p.avatar_color_index;
    out.locationDisplay = toQString(p.location_display);
    out.email = toQString(p.email);
    out.phone = toQString(p.phone);
    out.website = toQString(p.website);
    out.skills = toQStringList(p.skills);
    out.keywords = toQStringList(p.keywords);
    out.links.reserve(static_cast<qsizetype>(p.links.size()));
    for (const auto &l : p.links) {
        out.links.append(ActorLinkDto{
            .id = toQString(l.id),
            .role = toQString(l.role),
            .uri = toQString(l.uri),
            .title = toQString(l.title),
            .description = toQString(l.description),
            .sortOrder = l.sort_order,
        });
    }
    return out;
}

UserContactPolicy mapContactPolicy(cb::CppUserContactPolicy p) {
    switch (p) {
    case cb::CppUserContactPolicy::AnyRegistered: return UserContactPolicy::AnyRegistered;
    case cb::CppUserContactPolicy::Nobody: return UserContactPolicy::Nobody;
    }
    return UserContactPolicy::AnyRegistered;
}

cb::CppUserContactPolicy toCppContactPolicy(UserContactPolicy p) {
    switch (p) {
    case UserContactPolicy::AnyRegistered: return cb::CppUserContactPolicy::AnyRegistered;
    case UserContactPolicy::Nobody: return cb::CppUserContactPolicy::Nobody;
    }
    return cb::CppUserContactPolicy::AnyRegistered;
}

ProfileVisibility mapProfileVisibility(cb::CppProfileVisibility v) {
    switch (v) {
    case cb::CppProfileVisibility::Public: return ProfileVisibility::Public;
    case cb::CppProfileVisibility::Registered: return ProfileVisibility::Registered;
    case cb::CppProfileVisibility::Members: return ProfileVisibility::Members;
    }
    return ProfileVisibility::Registered;
}

cb::CppProfileVisibility toCppProfileVisibility(ProfileVisibility v) {
    switch (v) {
    case ProfileVisibility::Public: return cb::CppProfileVisibility::Public;
    case ProfileVisibility::Registered: return cb::CppProfileVisibility::Registered;
    case ProfileVisibility::Members: return cb::CppProfileVisibility::Members;
    }
    return cb::CppProfileVisibility::Registered;
}

AccountPrivacySettingsDto mapAccountPrivacy(const cb::CppAccountPrivacySettings &s) {
    return AccountPrivacySettingsDto{
        .chatContact = mapContactPolicy(s.chat_contact),
        .allowEmailContact = s.allow_email_contact,
        .profileVisibility = mapProfileVisibility(s.profile_visibility),
        .showContributionRolesPublicly = s.show_contribution_roles_publicly,
    };
}

cb::CppAccountPrivacySettings toCppAccountPrivacy(const AccountPrivacySettingsDto &s) {
    cb::CppAccountPrivacySettings out{};
    out.chat_contact = toCppContactPolicy(s.chatContact);
    out.allow_email_contact = s.allowEmailContact;
    out.profile_visibility = toCppProfileVisibility(s.profileVisibility);
    out.show_contribution_roles_publicly = s.showContributionRolesPublicly;
    return out;
}

SharedContentKind mapSharedContentKind(cb::CppSharedContentKind k) {
    switch (k) {
    case cb::CppSharedContentKind::Media: return SharedContentKind::Media;
    case cb::CppSharedContentKind::Files: return SharedContentKind::Files;
    case cb::CppSharedContentKind::Links: return SharedContentKind::Links;
    }
    return SharedContentKind::Media;
}

cb::CppSharedContentKind toCppSharedContentKind(SharedContentKind k) {
    switch (k) {
    case SharedContentKind::Media: return cb::CppSharedContentKind::Media;
    case SharedContentKind::Files: return cb::CppSharedContentKind::Files;
    case SharedContentKind::Links: return cb::CppSharedContentKind::Links;
    }
    return cb::CppSharedContentKind::Media;
}

SharedContentItemDto mapSharedContentItem(const cb::CppSharedContentItem &it) {
    return SharedContentItemDto{
        .messageId = toQString(it.message_id),
        .roomId = toQString(it.room_id),
        .senderId = toQString(it.sender_id),
        .senderName = toQString(it.sender_name),
        .timestampMs = it.timestamp_ms,
        .kind = mapSharedContentKind(it.kind),
        .mediaKind = toQString(it.media_kind),
        .mxcUri = toQString(it.mxc_uri),
        .mimeType = toQString(it.mime_type),
        .filename = toQString(it.filename),
        .width = static_cast<int>(it.width),
        .height = static_cast<int>(it.height),
        .sizeBytes = it.size_bytes,
        .durationMs = it.duration_ms,
        .isVoiceNote = it.is_voice_note,
        .url = toQString(it.url),
        .urlDomain = toQString(it.url_domain),
        .textSnippet = toQString(it.text_snippet),
    };
}

QString sanitizeHostForDir(const QString &serverUrl) {
    const QUrl url(serverUrl);
    QString host = url.host().toLower();
    if (host.isEmpty()) {
        host = QStringLiteral("default");
    }
    host.replace(QLatin1Char(':'), QLatin1Char('_'));
    host.replace(QLatin1Char('/'), QLatin1Char('_'));
    return host;
}

} // namespace

LiveAlkemioBackend::LiveAlkemioBackend(QString dataRootDir,
                                       SecureStoreFactory secureStoreFactory,
                                       QString initialServerUrl,
                                       QObject *parent)
    : AlkemioBackend(parent),
      m_dataRootDir(std::move(dataRootDir)),
      m_secureStoreFactory(std::move(secureStoreFactory)),
      m_activeServerUrl(std::move(initialServerUrl)) {
    m_workerPool.setMaxThreadCount(4);
    m_callMediaPool.setMaxThreadCount(1);
    m_roomInterestPool.setMaxThreadCount(1);
}

LiveAlkemioBackend::~LiveAlkemioBackend() {
    shutdownSync();
}

void LiveAlkemioBackend::shutdownSync() {
    m_shuttingDown.store(true, std::memory_order_release);
    m_loginGeneration.fetch_add(1, std::memory_order_acq_rel);
    {
        QMutexLocker lifecycleLock(&m_lifecycleMutex);
        stopActiveClientLocked();
    }
    m_callMediaPool.waitForDone();
    m_roomInterestPool.waitForDone();
    m_workerPool.waitForDone();
    {
        QMutexLocker lifecycleLock(&m_lifecycleMutex);
        stopActiveClientLocked();
    }
}

void LiveAlkemioBackend::stopActiveClientLocked() {
    std::shared_ptr<ClientInstance> oldClient;
    std::unique_ptr<QThread> oldThread;
    std::unique_ptr<QThread> oldDocThread;
    std::unique_ptr<QThread> oldSpaceLiveThread;
    {
        QMutexLocker locker(&m_clientMutex);
        m_stopEventPump.store(true, std::memory_order_release);
        m_stopSpaceLivePump.store(true, std::memory_order_release);
        oldClient = std::move(m_client);
        oldThread = std::move(m_eventThread);
        oldDocThread = std::move(m_docEventThread);
        oldSpaceLiveThread = std::move(m_spaceLiveEventThread);
    }

    if (oldClient) {
        oldClient->client->cancel_login();
        (void)oldClient->client->shutdown();
    }
    if (oldThread) {
        oldThread->quit();
        oldThread->wait();
    }
    if (oldDocThread) {
        oldDocThread->quit();
        oldDocThread->wait();
    }
    if (oldSpaceLiveThread) {
        oldSpaceLiveThread->quit();
        oldSpaceLiveThread->wait();
    }
}

std::shared_ptr<LiveAlkemioBackend::ClientInstance> LiveAlkemioBackend::ensureClientForServer(
    const QString &serverUrl,
    BackendError *outError) {
    QMutexLocker lifecycleLock(&m_lifecycleMutex);

    if (m_shuttingDown.load(std::memory_order_acquire)) {
        if (outError) {
            *outError = BackendError{ErrorKind::Unavailable, QStringLiteral("backend shutting down"), 0};
        }
        return nullptr;
    }

    QString normalized = serverUrl.trimmed();
    while (normalized.endsWith(QLatin1Char('/'))) {
        normalized.chop(1);
    }

    {
        QMutexLocker locker(&m_clientMutex);
        if (m_client && m_activeServerUrl == normalized) {
            return m_client;
        }
    }

    stopActiveClientLocked();

    if (m_shuttingDown.load(std::memory_order_acquire)) {
        if (outError) {
            *outError = BackendError{ErrorKind::Unavailable, QStringLiteral("backend shutting down"), 0};
        }
        return nullptr;
    }

    const QUrl parsed(normalized);
    if (!parsed.isValid() || parsed.host().isEmpty()) {
        if (outError) {
            *outError = BackendError{ErrorKind::InvalidArgument, QStringLiteral("invalid server URL"), 0};
        }
        return nullptr;
    }

    const QString serverDataDir = QDir(m_dataRootDir).filePath(sanitizeHostForDir(normalized));
    QDir().mkpath(serverDataDir);

    cb::CppEngineConfig cfg{};
    cfg.homeserver_url = normalized.toStdString();
    cfg.graphql_url = (normalized + QStringLiteral("/graphql")).toStdString();
    cfg.server_name = parsed.host().toStdString();
    cfg.data_dir = serverDataDir.toStdString();
    cfg.oauth_client_id = "alkemio-messenger";
    cfg.oauth_redirect_uri = "http://127.0.0.1/callback";

    std::unique_ptr<cb::CppSecureStoreHost> host;
    if (m_secureStoreFactory) {
        host = std::make_unique<QtSecureStoreHost>(m_secureStoreFactory());
    } else {
        host = cb::new_in_memory_secure_store();
    }

    try {
        auto rustClient = cb::create_client(cfg, std::move(host));
        auto instance = std::make_shared<ClientInstance>(ClientInstance{std::move(rustClient)});
        {
            QMutexLocker locker(&m_clientMutex);
            m_activeServerUrl = normalized;
            m_client = instance;
            m_stopEventPump.store(false, std::memory_order_release);
        }
        startEventPumpLocked(instance);
        return instance;
    } catch (const std::exception &ex) {
        if (outError) {
            *outError = BackendError{ErrorKind::Internal, QString::fromUtf8(ex.what()), 0};
        }
        return nullptr;
    }
}

void LiveAlkemioBackend::startEventPumpLocked(std::shared_ptr<ClientInstance> instance) {
    QPointer<LiveAlkemioBackend> self(this);
    auto *thread = QThread::create([this, self, instance]() {
        while (!m_stopEventPump.load(std::memory_order_acquire) &&
               !m_shuttingDown.load(std::memory_order_acquire)) {
            const auto events = instance->client->wait_next_events(500);
            if (m_stopEventPump.load(std::memory_order_acquire) ||
                m_shuttingDown.load(std::memory_order_acquire) || !self) {
                break;
            }
            for (const auto &ev : events) {
                const cb::CppCoreEvent copy = ev;
                QMetaObject::invokeMethod(
                    self,
                    [self, instance, copy]() {
                        if (self) {
                            self->dispatchCoreEvent(instance, copy);
                        }
                    },
                    Qt::QueuedConnection);
            }
        }
    });
    thread->setObjectName(QStringLiteral("AlkemioEventPump"));

    auto *docThread = QThread::create([this, self, instance]() {
        auto sub = instance->client->subscribe_document_events();
        if (sub.error.has_error) {
            return;
        }
        while (!m_stopEventPump.load(std::memory_order_acquire) &&
               !m_shuttingDown.load(std::memory_order_acquire)) {
            const auto change = instance->client->wait_document_change(*sub.events, 400);
            if (change.closed ||
                m_stopEventPump.load(std::memory_order_acquire) ||
                m_shuttingDown.load(std::memory_order_acquire) || !self) {
                break;
            }
            if (!change.refresh_all && !change.session.has_value) {
                continue;
            }
            const QString sessionId = change.session.has_value ? toQString(change.session.value) : QString();
            const bool refreshAll = change.refresh_all;
            QMetaObject::invokeMethod(
                self,
                [self, instance, sessionId, refreshAll]() {
                    if (!self) {
                        return;
                    }
                    {
                        QMutexLocker locker(&self->m_clientMutex);
                        if (self->m_client != instance) {
                            return;
                        }
                    }
                    emit self->documentChanged(sessionId, refreshAll);
                },
                Qt::QueuedConnection);
        }
    });
    docThread->setObjectName(QStringLiteral("AlkemioDocEventPump"));

    {
        QMutexLocker locker(&m_clientMutex);
        m_eventThread.reset(thread);
        m_docEventThread.reset(docThread);
    }
    thread->start();
    docThread->start();
}

void LiveAlkemioBackend::startSpaceLiveEvents() {
    QMutexLocker locker(&m_clientMutex);
    if (!m_client || m_shuttingDown.load(std::memory_order_acquire) ||
        m_stopEventPump.load(std::memory_order_acquire) || m_spaceLiveEventThread) {
        return;
    }
    m_stopSpaceLivePump.store(false, std::memory_order_release);
    std::shared_ptr<ClientInstance> instance = m_client;
    QPointer<LiveAlkemioBackend> self(this);
    auto *spaceLiveThread = QThread::create([this, self, instance = std::move(instance)]() {
        auto sub = instance->client->subscribe_space_live_events();
        if (sub.error.has_error) {
            return;
        }
        while (!m_stopSpaceLivePump.load(std::memory_order_acquire) &&
               !m_stopEventPump.load(std::memory_order_acquire) &&
               !m_shuttingDown.load(std::memory_order_acquire)) {
            const auto ev = instance->client->wait_space_live_event(*sub.events, 400);
            if (ev.closed ||
                m_stopSpaceLivePump.load(std::memory_order_acquire) ||
                m_stopEventPump.load(std::memory_order_acquire) ||
                m_shuttingDown.load(std::memory_order_acquire) || !self) {
                break;
            }
            if (!ev.refresh_all && !ev.event_json.has_value) {
                continue;
            }
            const QString eventJson = ev.event_json.has_value ? toQString(ev.event_json.value) : QString();
            const bool refreshAll = ev.refresh_all;
            QMetaObject::invokeMethod(
                self,
                [self, instance, eventJson, refreshAll]() {
                    if (!self) {
                        return;
                    }
                    {
                        QMutexLocker innerLock(&self->m_clientMutex);
                        if (self->m_client != instance ||
                            self->m_stopSpaceLivePump.load(std::memory_order_acquire)) {
                            return;
                        }
                    }
                    emit self->spaceLiveEventReceived(eventJson, refreshAll);
                },
                Qt::QueuedConnection);
        }
    });
    spaceLiveThread->setObjectName(QStringLiteral("AlkemioSpaceLivePump"));
    m_spaceLiveEventThread.reset(spaceLiveThread);
    spaceLiveThread->start();
}

void LiveAlkemioBackend::stopSpaceLiveEvents() {
    std::unique_ptr<QThread> oldSpaceLiveThread;
    {
        QMutexLocker locker(&m_clientMutex);
        m_stopSpaceLivePump.store(true, std::memory_order_release);
        oldSpaceLiveThread = std::move(m_spaceLiveEventThread);
    }
    if (oldSpaceLiveThread) {
        oldSpaceLiveThread->quit();
        oldSpaceLiveThread->wait();
    }
}

void LiveAlkemioBackend::dispatchCoreEvent(const std::shared_ptr<ClientInstance> &source,
                                           const cb::CppCoreEvent &ev) {
    {
        QMutexLocker locker(&m_clientMutex);
        if (m_client != source) {
            return;
        }
    }
    switch (ev.kind) {
    case cb::CppCoreEventKind::SessionChanged:
        if (ev.authenticated && m_suppressAuthUntilNextAttempt.load(std::memory_order_acquire)) {
            return;
        }
        emit sessionChanged(ev.authenticated);
        break;
    case cb::CppCoreEventKind::SyncStatusChanged:
        emit syncStatusChanged(mapSyncStatus(ev.sync_status));
        break;
    case cb::CppCoreEventKind::RoomsUpdated:
        emit roomsUpdated(mapRooms(ev.rooms, cachedActorPresence()));
        break;
    case cb::CppCoreEventKind::ChatFoldersChanged:
        emit chatFoldersChanged();
        break;
    case cb::CppCoreEventKind::PresenceUpdated:
        emit presenceUpdated();
        break;
    case cb::CppCoreEventKind::AppPreferencesChanged:
        emit appPreferencesChanged(mapPreferences(ev.preferences));
        break;
    case cb::CppCoreEventKind::TimelineUpdated:
    case cb::CppCoreEventKind::OutboxUpdated:
        emit timelineUpdated(toQString(ev.room_id));
        break;
    case cb::CppCoreEventKind::CallStateChanged:
        emit callStateChanged(toQString(ev.room_id), ev.call_active);
        break;
    case cb::CppCoreEventKind::IncomingCall: {
        const QString roomId = toQString(ev.room_id);
        const QString callerName = toQString(ev.caller_name);
        QString roomTitle = callerName;
        QString callerMonogram = callerName.isEmpty() ? QStringLiteral("?") : callerName.left(1).toUpper();
        std::uint8_t callerColor = 0;
        const auto rooms = cachedConversations();
        for (const auto &r : rooms) {
            if (r.id == roomId) {
                if (!r.title.isEmpty()) {
                    roomTitle = r.title;
                }
                if (!r.avatarMonogram.isEmpty()) {
                    callerMonogram = r.avatarMonogram;
                }
                callerColor = r.avatarColorIndex;
                break;
            }
        }
        IncomingCallDto incoming{
            .active = true,
            .roomId = roomId,
            .roomTitle = roomTitle,
            .callId = toQString(ev.call_id),
            .notificationEventId = toQString(ev.event_id),
            .memberEventId = toQString(ev.member_event_id),
            .callerId = toQString(ev.caller_id),
            .callerName = callerName.isEmpty() ? roomTitle : callerName,
            .callerAvatarMxc = QString(),
            .callerMonogram = callerMonogram,
            .callerColorIndex = callerColor,
            .isVideo = ev.call_is_video,
            .expiresAtMs = ev.expires_at_ms,
        };
        emit incomingCallReceived(incoming);
        break;
    }
    case cb::CppCoreEventKind::CallDeclined:
        emit callDeclinedReceived(toQString(ev.room_id), toQString(ev.call_id), toQString(ev.decliner_id));
        break;
    case cb::CppCoreEventKind::CallMediaChanged:
        emit callMediaChanged();
        break;
    case cb::CppCoreEventKind::Error:
        break;
    }
}

void LiveAlkemioBackend::restoreSession(std::function<void(BackendResult<bool>)> cbFn) {
    m_suppressAuthUntilNextAttempt.store(false, std::memory_order_release);
    const QString serverUrl = m_activeServerUrl;
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, self, serverUrl, cbFn = std::move(cbFn)]() mutable {
        BackendError initErr;
        auto inst = ensureClientForServer(serverUrl, &initErr);
        if (!inst) {
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), initErr]() { cbFn(BackendResult<bool>::err(initErr)); },
                Qt::QueuedConnection);
            return;
        }
        const auto res = inst->client->restore_session();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<bool>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        if (res.value) {
            (void)inst->client->start_sync();
        }
        const bool restored = res.value;
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), restored]() { cbFn(BackendResult<bool>::ok(restored)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::beginLogin(const QString &serverUrl,
                                    std::function<void(BackendResult<LoginRequestDto>)> cbFn) {
    m_suppressAuthUntilNextAttempt.store(false, std::memory_order_release);
    const auto gen = m_loginGeneration.fetch_add(1, std::memory_order_acq_rel) + 1;
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, self, serverUrl, gen, cbFn = std::move(cbFn)]() mutable {
        auto isStale = [this, gen]() {
            return m_shuttingDown.load(std::memory_order_acquire) ||
                   m_loginGeneration.load(std::memory_order_acquire) != gen;
        };

        if (isStale()) {
            return;
        }

        BackendError initErr;
        auto inst = ensureClientForServer(serverUrl, &initErr);
        if (isStale()) {
            if (inst) inst->client->cancel_login();
            return;
        }
        if (!inst) {
            QMetaObject::invokeMethod(
                self,
                [this, self, gen, cbFn = std::move(cbFn), initErr]() {
                    if (!self || m_loginGeneration.load(std::memory_order_acquire) != gen) return;
                    cbFn(BackendResult<LoginRequestDto>::err(initErr));
                },
                Qt::QueuedConnection);
            return;
        }

        const auto res = inst->client->begin_loopback_login();
        if (isStale()) {
            inst->client->cancel_login();
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self,
                [this, self, gen, cbFn = std::move(cbFn), err]() {
                    if (!self || m_loginGeneration.load(std::memory_order_acquire) != gen) return;
                    cbFn(BackendResult<LoginRequestDto>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }

        LoginRequestDto req{
            .authorizeUrl = toQString(res.request.authorize_url),
            .state = toQString(res.request.state),
            .deviceId = toQString(res.request.device_id),
        };
        QMetaObject::invokeMethod(
            self,
            [this, self, inst, gen, cbFn = std::move(cbFn), req = std::move(req)]() {
                if (!self || m_shuttingDown.load(std::memory_order_acquire) ||
                    m_loginGeneration.load(std::memory_order_acquire) != gen) {
                    inst->client->cancel_login();
                    return;
                }
                cbFn(BackendResult<LoginRequestDto>::ok(req));
            },
            Qt::QueuedConnection);

        if (isStale()) {
            inst->client->cancel_login();
            return;
        }

        // Background wait for the browser loopback callback; cancelled instantly by `cancelLogin()`.
        m_workerPool.start([this, self, inst, gen]() {
            if (m_shuttingDown.load(std::memory_order_acquire) ||
                m_loginGeneration.load(std::memory_order_acquire) != gen) {
                inst->client->cancel_login();
                return;
            }
            const auto done = inst->client->wait_and_complete_loopback_login(300'000);
            if (!self || m_shuttingDown.load(std::memory_order_acquire) ||
                m_loginGeneration.load(std::memory_order_acquire) != gen) {
                return;
            }
            if (!done.error.has_error) {
                (void)inst->client->start_sync();
                const auto rooms = inst->client->cached_conversations(cb::CppChatFilterKind::All, false);
                const auto knownPresence = mapActorPresenceList(inst->client->cached_actor_presence());
                QVector<RoomSummaryDto> mapped = rooms.error.has_error ? QVector<RoomSummaryDto>{} : mapRooms(rooms.rooms, knownPresence);
                QMetaObject::invokeMethod(
                    self,
                    [this, self, gen, mapped = std::move(mapped)]() {
                        if (!self || m_shuttingDown.load(std::memory_order_acquire) ||
                            m_loginGeneration.load(std::memory_order_acquire) != gen) {
                            return;
                        }
                        emit self->sessionChanged(true);
                        emit self->roomsUpdated(mapped);
                    },
                    Qt::QueuedConnection);
            } else {
                const auto err = mapError(done.error);
                QMetaObject::invokeMethod(
                    self,
                    [this, self, gen, err]() {
                        if (!self || m_shuttingDown.load(std::memory_order_acquire) ||
                            m_loginGeneration.load(std::memory_order_acquire) != gen) {
                            return;
                        }
                        emit self->loginFailed(err);
                    },
                    Qt::QueuedConnection);
            }
        });
    });
}

void LiveAlkemioBackend::cancelLogin() {
    m_suppressAuthUntilNextAttempt.store(true, std::memory_order_release);
    m_loginGeneration.fetch_add(1, std::memory_order_acq_rel);
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (inst) {
        inst->client->cancel_login();
    }
}

void LiveAlkemioBackend::completeLogin(const QString &code,
                                       const QString &state,
                                       std::function<void(BackendResult<Unit>)> cbFn) {
    m_suppressAuthUntilNextAttempt.store(false, std::memory_order_release);
    const auto gen = m_loginGeneration.load(std::memory_order_acquire);
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("no active login"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, self, inst, gen, code, state, cbFn = std::move(cbFn)]() mutable {
        if (m_shuttingDown.load(std::memory_order_acquire) ||
            m_loginGeneration.load(std::memory_order_acquire) != gen) {
            return;
        }
        const auto res = inst->client->complete_login(code.toStdString(), state.toStdString());
        if (m_shuttingDown.load(std::memory_order_acquire) ||
            m_loginGeneration.load(std::memory_order_acquire) != gen) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        (void)inst->client->start_sync();
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::logout(std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->logout();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

QVector<RoomSummaryDto> LiveAlkemioBackend::cachedConversations() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto res = inst->client->cached_conversations(cb::CppChatFilterKind::All, true);
    if (res.error.has_error) {
        return {};
    }
    return mapRooms(res.rooms, mapActorPresenceList(inst->client->cached_actor_presence()));
}

QVector<RoomSummaryDto> LiveAlkemioBackend::cachedConversationsInFolder(const QString &folderId,
                                                                        bool includeArchived) const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const std::string fid = folderId.isEmpty() ? std::string("all") : folderId.toStdString();
    const auto res = inst->client->cached_conversations_in_folder(fid, includeArchived);
    if (res.error.has_error) {
        return {};
    }
    return mapRooms(res.rooms, mapActorPresenceList(inst->client->cached_actor_presence()));
}

BadgeSummary LiveAlkemioBackend::badgeSummary() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto res = inst->client->badge_summary();
    if (res.error.has_error) {
        return {};
    }
    return BadgeSummary{
        .unreadMessages = static_cast<int>(res.badge.unread_messages),
        .unreadChats = static_cast<int>(res.badge.unread_chats),
        .mentions = static_cast<int>(res.badge.mentions),
    };
}

QVector<ChatFolderSummaryDto> LiveAlkemioBackend::listChatFolders() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto res = inst->client->list_chat_folders();
    if (res.error.has_error) {
        return {};
    }
    QVector<ChatFolderSummaryDto> out;
    out.reserve(static_cast<qsizetype>(res.folders.size()));
    for (const auto &f : res.folders) {
        out.append(mapFolderSummary(f));
    }
    return out;
}

QVector<QuickSwitcherItemDto> LiveAlkemioBackend::quickSwitcherSearch(const QString &query,
                                                                      int limit) const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto res = inst->client->quick_switcher_search(query.toStdString(), static_cast<std::uint32_t>(qMax(1, limit)));
    if (res.error.has_error) {
        return {};
    }
    QVector<QuickSwitcherItemDto> out;
    out.reserve(static_cast<qsizetype>(res.items.size()));
    for (const auto &it : res.items) {
        out.append(mapQuickSwitcherItem(it));
    }
    return out;
}

void LiveAlkemioBackend::createChatFolder(const QString &title,
                                          const QString &iconEmoji,
                                          const QStringList &roomIds,
                                          std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, title, iconEmoji, roomIds, cbFn = std::move(cbFn)]() mutable {
        rust::Vec<rust::String> ids;
        for (const auto &rid : roomIds) {
            ids.push_back(rid.toStdString());
        }
        const auto res = inst->client->create_chat_folder(
            title.toStdString(), iconEmoji.toStdString(), rust::Slice<const rust::String>(ids.data(), ids.size()));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString createdId = toQString(res.folder.id);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), createdId]() { cbFn(BackendResult<QString>::ok(createdId)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::updateChatFolder(const QString &folderId,
                                          const QString &title,
                                          const QString &iconEmoji,
                                          bool showsUnreadCount,
                                          std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, folderId, title, iconEmoji, showsUnreadCount, cbFn = std::move(cbFn)]() mutable {
        cb::CppUpdateChatFolderPatch patch{};
        patch.folder_id = folderId.toStdString();
        patch.title = title.toStdString();
        patch.update_title = !title.trimmed().isEmpty();
        patch.icon_emoji = iconEmoji.toStdString();
        patch.update_icon = true;
        patch.shows_unread_count = showsUnreadCount;
        patch.update_shows_unread = true;
        const auto res = inst->client->update_chat_folder(patch);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::deleteChatFolder(const QString &folderId,
                                          std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, folderId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->delete_chat_folder(folderId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setChatFolderMembership(const QString &folderId,
                                                 const QString &roomId,
                                                 bool isMember,
                                                 std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, folderId, roomId, isMember, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_chat_folder_membership(
            folderId.toStdString(), roomId.toStdString(), isMember);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::markFolderRead(const QString &folderId,
                                        std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, folderId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->mark_folder_read(folderId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::reorderChatFolders(const QStringList &orderedIds,
                                            std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, orderedIds, cbFn = std::move(cbFn)]() mutable {
        rust::Vec<rust::String> ids;
        ids.reserve(static_cast<std::size_t>(orderedIds.size()));
        for (const auto &id : orderedIds) {
            ids.push_back(id.toStdString());
        }
        const auto res = inst->client->reorder_chat_folders(rust::Slice<const rust::String>(ids.data(), ids.size()));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::editMessage(const QString &roomId,
                                     const QString &messageId,
                                     const QString &newBodyPlain,
                                     std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, messageId, newBodyPlain, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->edit_message(
            roomId.toStdString(), messageId.toStdString(), newBodyPlain.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::saveDraft(const QString &roomId,
                                   const QString &bodyPlain,
                                   const QString &replyToId) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty()) return;
    m_workerPool.start([inst, roomId, bodyPlain, replyToId]() {
        (void)inst->client->save_draft(roomId.toStdString(), bodyPlain.toStdString(), replyToId.toStdString());
    });
}

void LiveAlkemioBackend::clearDraft(const QString &roomId) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty()) return;
    m_workerPool.start([inst, roomId]() {
        (void)inst->client->clear_draft(roomId.toStdString());
    });
}

QVector<TimelineItemDto> LiveAlkemioBackend::cachedTimeline(const QString &roomId) const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty()) {
        return {};
    }
    const auto res = inst->client->cached_timeline(roomId.toStdString(), 80);
    if (res.error.has_error) {
        return {};
    }
    auto items = mapTimelineItems(res.items);
    // Mark own sent messages as read by at least one peer via 100% local SQLite receipt lookup.
    // Because read receipts advance monotonically along timeline order, once the newest read
    // message is found, all older own sent messages in the room are also read.
    const std::string roomStd = roomId.toStdString();
    bool peerReadWatermarkReached = false;
    for (auto it = items.rbegin(); it != items.rend(); ++it) {
        if (!it->isSelf || it->sendState != SendState::Sent) {
            continue;
        }
        if (peerReadWatermarkReached) {
            it->isReadByPeer = true;
            continue;
        }
        if (!it->id.isEmpty()) {
            const auto readersRes = inst->client->list_message_readers(roomStd, it->id.toStdString());
            if (!readersRes.error.has_error && !readersRes.readers.empty()) {
                it->isReadByPeer = true;
                peerReadWatermarkReached = true;
            }
        }
    }
    return items;
}

QVector<MessageReaderDto> LiveAlkemioBackend::listMessageReaders(const QString &roomId,
                                                                 const QString &messageId) const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty() || messageId.isEmpty()) {
        return {};
    }
    const auto res = inst->client->list_message_readers(roomId.toStdString(), messageId.toStdString());
    if (res.error.has_error) {
        return {};
    }
    QVector<MessageReaderDto> out;
    out.reserve(static_cast<qsizetype>(res.readers.size()));
    for (const auto &r : res.readers) {
        MessageReaderDto dto;
        dto.actorId = toQString(r.actor_id);
        dto.displayName = toQString(r.display_name);
        dto.avatarMxc = toQString(r.avatar_mxc);
        dto.avatarMonogram = toQString(r.avatar_monogram);
        dto.avatarColorIndex = r.avatar_color_index;
        if (r.has_read_at_ms) {
            dto.readAtMs = r.read_at_ms;
        }
        out.append(std::move(dto));
    }
    return out;
}

QVector<TimelineItemDto> LiveAlkemioBackend::cachedThreadReplies(const QString &roomId,
                                                                 const QString &rootMessageId) const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty() || rootMessageId.isEmpty()) {
        return {};
    }
    const auto res = inst->client->cached_thread(roomId.toStdString(), rootMessageId.toStdString(), 100);
    return res.error.has_error ? QVector<TimelineItemDto>{} : mapTimelineItems(res.items);
}

void LiveAlkemioBackend::fetchThreadReplies(const QString &roomId,
                                            const QString &rootMessageId,
                                            const QString &fromToken,
                                            int limit,
                                            std::function<void(BackendResult<QVector<TimelineItemDto>>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QVector<TimelineItemDto>>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    const auto clampedLimit = static_cast<std::uint32_t>(qMax(1, limit));
    m_workerPool.start([self, inst, roomId, rootMessageId, fromToken, clampedLimit,
                        cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->fetch_thread_replies(
            roomId.toStdString(), rootMessageId.toStdString(), fromToken.toStdString(), clampedLimit);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self,
                [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QVector<TimelineItemDto>>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto items = mapTimelineItems(res.items);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), items = std::move(items)]() {
                cbFn(BackendResult<QVector<TimelineItemDto>>::ok(items));
            },
            Qt::QueuedConnection);
    });
}

QVector<RoomMemberDto> LiveAlkemioBackend::cachedMembers(const QString &roomId) const {
    QMutexLocker locker(&m_cacheMutex);
    return m_cachedMembersByRoom.value(roomId);
}

void LiveAlkemioBackend::refreshMembers(const QString &roomId) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty()) {
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, self, inst, roomId]() {
        const auto res = inst->client->list_members(roomId.toStdString());
        if (res.error.has_error || !self) {
            return;
        }
        QVector<RoomMemberDto> mapped;
        mapped.reserve(static_cast<qsizetype>(res.members.size()));
        for (const auto &m : res.members) {
            mapped.append(mapRoomMember(m));
        }
        {
            QMutexLocker locker(&m_cacheMutex);
            m_cachedMembersByRoom.insert(roomId, std::move(mapped));
        }
        QMetaObject::invokeMethod(
            self, [self, roomId]() {
                if (self) emit self->membersUpdated(roomId);
            },
            Qt::QueuedConnection);
    });
}

QHash<QString, PresenceState> LiveAlkemioBackend::cachedActorPresence() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    return mapActorPresenceList(inst->client->cached_actor_presence());
}

void LiveAlkemioBackend::refreshActorPresence(
    const QString &actorId,
    std::function<void(BackendResult<std::optional<PresenceState>>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || actorId.isEmpty()) {
        cbFn(BackendResult<std::optional<PresenceState>>::ok(std::nullopt));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, actorId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->refresh_actor_presence(actorId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self,
                [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<std::optional<PresenceState>>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        std::optional<PresenceState> state;
        if (res.has_value) {
            state = mapPresence(res.value);
        }
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), state]() {
                cbFn(BackendResult<std::optional<PresenceState>>::ok(state));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::sendThreadReply(const QString &roomId,
                                         const QString &rootMessageId,
                                         const QString &plainText,
                                         std::function<void(BackendResult<TimelineItemDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<TimelineItemDto>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, rootMessageId, plainText, cbFn = std::move(cbFn)]() mutable {
        // Real Matrix thread relation: pass `thread_root_id = rootMessageId` (4th arg).
        const auto res = inst->client->send_text_message(
            roomId.toStdString(), plainText.toStdString(), std::string(), rootMessageId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<TimelineItemDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        TimelineItemDto receipt;
        receipt.id = toQString(res.value);
        receipt.roomId = roomId;
        receipt.bodyPlain = plainText;
        receipt.threadRootId = rootMessageId;
        receipt.isSelf = true;
        receipt.sendState = SendState::LocalEcho;
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), receipt = std::move(receipt)]() {
                cbFn(BackendResult<TimelineItemDto>::ok(receipt));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::sendTextMessage(const QString &roomId,
                                         const QString &plainText,
                                         const QString &replyToId,
                                         std::function<void(BackendResult<TimelineItemDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<TimelineItemDto>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, plainText, replyToId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->send_text_message(
            roomId.toStdString(), plainText.toStdString(), replyToId.toStdString(), std::string());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<TimelineItemDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        TimelineItemDto receipt;
        receipt.id = toQString(res.value);
        receipt.roomId = roomId;
        receipt.bodyPlain = plainText;
        receipt.replyToId = replyToId;
        receipt.sendState = SendState::LocalEcho;
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), receipt]() { cbFn(BackendResult<TimelineItemDto>::ok(receipt)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::toggleReaction(const QString &roomId,
                                        const QString &messageId,
                                        const QString &emojiKey,
                                        std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, messageId, emojiKey, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->toggle_reaction(
            roomId.toStdString(), messageId.toStdString(), emojiKey.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::fetchOlderHistory(const QString &roomId,
                                           std::function<void(BackendResult<QVector<TimelineItemDto>>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QVector<TimelineItemDto>>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QString fromToken;
    {
        QMutexLocker locker(&m_cacheMutex);
        fromToken = m_nextBatchByRoom.value(roomId);
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, self, inst, roomId, fromToken, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->fetch_room_history(roomId.toStdString(), fromToken.toStdString(), 50);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self,
                [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QVector<TimelineItemDto>>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        {
            QMutexLocker locker(&m_cacheMutex);
            m_nextBatchByRoom.insert(roomId, toQString(res.next_batch));
        }
        auto items = mapTimelineItems(res.items);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), items = std::move(items)]() { cbFn(BackendResult<QVector<TimelineItemDto>>::ok(items)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::markRoomRead(const QString &roomId,
                                      std::function<void(BackendResult<bool>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<bool>::ok(false));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->mark_room_as_read(roomId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<bool>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const bool marked = res.value;
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), marked]() { cbFn(BackendResult<bool>::ok(marked)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::markRead(const QString &roomId,
                                  const QString &eventId,
                                  bool isPrivate,
                                  const std::optional<QString> &threadRootId,
                                  std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start(
        [self, inst, roomId, eventId, isPrivate, threadRootId, cbFn = std::move(cbFn)]() mutable {
            const bool hasThreadRoot = threadRootId.has_value() && !threadRootId->isEmpty();
            cb::CppOptionalString optThreadRoot{
                hasThreadRoot,
                hasThreadRoot ? threadRootId->toStdString() : std::string{},
            };
            const auto res = inst->client->mark_read(
                roomId.toStdString(), eventId.toStdString(), isPrivate, std::move(optThreadRoot));
            if (res.error.has_error) {
                const auto err = mapError(res.error);
                QMetaObject::invokeMethod(
                    self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                    Qt::QueuedConnection);
                return;
            }
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
                Qt::QueuedConnection);
        });
}

void LiveAlkemioBackend::setRoomMuted(const QString &roomId,
                                      bool muted,
                                      std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, muted, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_room_muted(roomId.toStdString(), muted);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setRoomPinned(const QString &roomId,
                                       bool pinned,
                                       std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, pinned, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_room_pinned(roomId.toStdString(), pinned);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setRoomArchived(const QString &roomId,
                                         bool archived,
                                         std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, archived, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_room_archived(roomId.toStdString(), archived);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

AppPreferencesDto LiveAlkemioBackend::appPreferences() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto res = inst->client->app_preferences();
    if (res.error.has_error) {
        return {};
    }
    return mapPreferences(res.preferences);
}

void LiveAlkemioBackend::updateAppPreferences(const AppPreferencesDto &prefs,
                                              std::function<void(BackendResult<AppPreferencesDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<AppPreferencesDto>::ok(prefs));
        return;
    }
    const auto cppPrefs = toCppPreferences(prefs);
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cppPrefs, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->update_app_preferences(cppPrefs);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<AppPreferencesDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const auto mapped = mapPreferences(res.preferences);
        QMetaObject::invokeMethod(
            self,
            [self, cbFn = std::move(cbFn), mapped]() {
                if (self) emit self->appPreferencesChanged(mapped);
                cbFn(BackendResult<AppPreferencesDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

int LiveAlkemioBackend::effectiveBadgeCount() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return 0;
    }
    const auto res = inst->client->effective_badge_count();
    return res.error.has_error ? 0 : static_cast<int>(res.value);
}

QStringList LiveAlkemioBackend::topReactionEmojis(int limit) const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || limit <= 0) {
        return AlkemioBackend::topReactionEmojis(limit);
    }
    const auto res = inst->client->top_reaction_emojis(static_cast<std::uint32_t>(limit));
    if (res.error.has_error || res.values.empty()) {
        return AlkemioBackend::topReactionEmojis(limit);
    }
    QStringList out;
    out.reserve(static_cast<qsizetype>(res.values.size()));
    for (const auto &v : res.values) {
        out.append(toQString(v));
    }
    return out;
}

void LiveAlkemioBackend::listAlkemioNotifications(int first,
                                                  const QString &after,
                                                  std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<AlkemioNotificationsPageDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, first, after, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_alkemio_notifications(
            static_cast<std::uint32_t>(qMax(1, first)), after.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<AlkemioNotificationsPageDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto mapped = mapNotificationsPage(res.page);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), mapped = std::move(mapped)]() {
                cbFn(BackendResult<AlkemioNotificationsPageDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::markAlkemioNotificationsRead(const QStringList &ids,
                                                      std::function<void(BackendResult<int>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<int>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, ids, cbFn = std::move(cbFn)]() mutable {
        std::vector<rust::String> rustIds;
        rustIds.reserve(static_cast<std::size_t>(ids.size()));
        for (const auto &id : ids) {
            rustIds.emplace_back(id.toStdString());
        }
        const rust::Slice<const rust::String> slice(rustIds.data(), rustIds.size());
        const auto res = inst->client->mark_alkemio_notifications_read(slice);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<int>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const int count = static_cast<int>(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), count]() { cbFn(BackendResult<int>::ok(count)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::markAlkemioNotificationsUnread(const QStringList &ids,
                                                        std::function<void(BackendResult<int>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<int>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, ids, cbFn = std::move(cbFn)]() mutable {
        std::vector<rust::String> rustIds;
        rustIds.reserve(static_cast<std::size_t>(ids.size()));
        for (const auto &id : ids) {
            rustIds.emplace_back(id.toStdString());
        }
        const rust::Slice<const rust::String> slice(rustIds.data(), rustIds.size());
        const auto res = inst->client->mark_alkemio_notifications_unread(slice);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<int>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const int count = static_cast<int>(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), count]() { cbFn(BackendResult<int>::ok(count)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::getActorProfile(const QString &actorId,
                                         std::function<void(BackendResult<ActorProfileDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<ActorProfileDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, actorId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_actor_profile(actorId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<ActorProfileDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto mapped = mapActorProfile(res.profile);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), mapped = std::move(mapped)]() {
                cbFn(BackendResult<ActorProfileDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::getMyProfile(std::function<void(BackendResult<ActorProfileDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<ActorProfileDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_my_profile();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<ActorProfileDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto mapped = mapActorProfile(res.profile);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), mapped = std::move(mapped)]() {
                cbFn(BackendResult<ActorProfileDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::updateMyProfile(const UpdateActorProfileInputDto &input,
                                         std::function<void(BackendResult<ActorProfileDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<ActorProfileDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    cb::CppUpdateActorProfileInput cppIn{};
    cppIn.update_display_name = input.displayName.has_value();
    if (input.displayName) cppIn.display_name = input.displayName->toStdString();
    cppIn.update_tagline = input.tagline.has_value();
    if (input.tagline) cppIn.tagline = input.tagline->toStdString();
    cppIn.update_description = input.description.has_value();
    if (input.description) cppIn.description = input.description->toStdString();
    cppIn.update_handle = input.handle.has_value();
    if (input.handle) cppIn.handle = input.handle->toStdString();
    cppIn.update_first_name = input.firstName.has_value();
    if (input.firstName) cppIn.first_name = input.firstName->toStdString();
    cppIn.update_last_name = input.lastName.has_value();
    if (input.lastName) cppIn.last_name = input.lastName->toStdString();
    cppIn.update_phone = input.phone.has_value();
    if (input.phone) cppIn.phone = input.phone->toStdString();

    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cppIn, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->update_my_profile(cppIn);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<ActorProfileDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto mapped = mapActorProfile(res.profile);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), mapped = std::move(mapped)]() {
                cbFn(BackendResult<ActorProfileDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::uploadMyAvatar(const QByteArray &bytes,
                                        const QString &mimeType,
                                        const QString &filename,
                                        double aspectRatio,
                                        std::function<void(BackendResult<ActorProfileDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<ActorProfileDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, bytes, mimeType, filename, aspectRatio, cbFn = std::move(cbFn)]() mutable {
        const rust::Slice<const std::uint8_t> slice(
            reinterpret_cast<const std::uint8_t *>(bytes.constData()),
            static_cast<std::size_t>(bytes.size()));
        const auto res = inst->client->upload_my_avatar(
            slice, mimeType.toStdString(), filename.toStdString(), aspectRatio);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<ActorProfileDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto mapped = mapActorProfile(res.profile);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), mapped = std::move(mapped)]() {
                cbFn(BackendResult<ActorProfileDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::removeMyAvatar(std::function<void(BackendResult<ActorProfileDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<ActorProfileDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->remove_my_avatar();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<ActorProfileDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        auto mapped = mapActorProfile(res.profile);
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), mapped = std::move(mapped)]() {
                cbFn(BackendResult<ActorProfileDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::getAccountPrivacySettings(
    std::function<void(BackendResult<AccountPrivacySettingsDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<AccountPrivacySettingsDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_account_privacy_settings();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<AccountPrivacySettingsDto>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        const auto mapped = mapAccountPrivacy(res.settings);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), mapped]() {
                cbFn(BackendResult<AccountPrivacySettingsDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::updateAccountPrivacySettings(
    const AccountPrivacySettingsDto &settings,
    std::function<void(BackendResult<AccountPrivacySettingsDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<AccountPrivacySettingsDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    const auto cppSettings = toCppAccountPrivacy(settings);
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cppSettings, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->update_account_privacy_settings(cppSettings);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<AccountPrivacySettingsDto>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        const auto mapped = mapAccountPrivacy(res.settings);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), mapped]() {
                cbFn(BackendResult<AccountPrivacySettingsDto>::ok(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::roomSharedContentCounts(
    const QString &roomId,
    std::function<void(BackendResult<SharedContentCountsDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty()) {
        cbFn(BackendResult<SharedContentCountsDto>::ok(SharedContentCountsDto{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->room_shared_content_counts(roomId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<SharedContentCountsDto>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        const SharedContentCountsDto counts{
            .mediaCount = static_cast<int>(res.counts.media_count),
            .filesCount = static_cast<int>(res.counts.files_count),
            .linksCount = static_cast<int>(res.counts.links_count),
        };
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), counts]() {
                cbFn(BackendResult<SharedContentCountsDto>::ok(counts));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listRoomSharedContent(
    const QString &roomId,
    SharedContentKind kind,
    std::optional<std::int64_t> beforeTsMs,
    int limit,
    std::function<void(BackendResult<QVector<SharedContentItemDto>>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst || roomId.isEmpty()) {
        cbFn(BackendResult<QVector<SharedContentItemDto>>::ok({}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, kind, beforeTsMs, limit, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_room_shared_content(
            roomId.toStdString(),
            toCppSharedContentKind(kind),
            beforeTsMs.has_value(),
            beforeTsMs.value_or(0),
            static_cast<std::uint32_t>(qMax(1, limit)));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<QVector<SharedContentItemDto>>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        QVector<SharedContentItemDto> out;
        out.reserve(static_cast<qsizetype>(res.items.size()));
        for (const auto &it : res.items) {
            out.append(mapSharedContentItem(it));
        }
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), out = std::move(out)]() {
                cbFn(BackendResult<QVector<SharedContentItemDto>>::ok(out));
            },
            Qt::QueuedConnection);
    });
}

NotificationDecisionDto LiveAlkemioBackend::evaluateDesktopNotification(const AppPreferencesDto &prefs,
                                                                        RoomKind roomKind,
                                                                        const QString &roomTitle,
                                                                        bool roomIsMuted,
                                                                        bool roomIsArchived,
                                                                        const QString &senderName,
                                                                        const QString &messagePreview,
                                                                        bool mentionsMe,
                                                                        bool isSelf,
                                                                        bool isOpenFocusedRoom,
                                                                        bool isInActiveCall) const {
    const auto cppPrefs = toCppPreferences(prefs);
    const auto dec = cb::evaluate_desktop_notification(
        cppPrefs,
        toCppRoomKind(roomKind),
        roomTitle.toStdString(),
        roomIsMuted,
        roomIsArchived,
        senderName.toStdString(),
        messagePreview.toStdString(),
        mentionsMe,
        isSelf,
        isOpenFocusedRoom,
        isInActiveCall);
    return NotificationDecisionDto{
        .showBanner = dec.show_banner,
        .playSound = dec.play_sound,
        .sound = mapSound(dec.sound),
        .bannerTitle = toQString(dec.banner_title),
        .bannerBody = toQString(dec.banner_body),
    };
}

PushRouteTargetDto LiveAlkemioBackend::routePushUrl(const QString &rawUrl,
                                                    const QString &homeserverUrl) const {
    const auto res = cb::route_alkemio_push_url(rawUrl.toStdString(), homeserverUrl.toStdString());
    PushRouteKind k = PushRouteKind::None;
    switch (res.kind) {
    case cb::CppPushRouteKind::None: k = PushRouteKind::None; break;
    case cb::CppPushRouteKind::OpenChat: k = PushRouteKind::OpenChat; break;
    case cb::CppPushRouteKind::OpenExternalUrl: k = PushRouteKind::OpenExternalUrl; break;
    }
    return PushRouteTargetDto{
        .kind = k,
        .roomUuid = toQString(res.room_uuid),
        .url = toQString(res.url),
    };
}

void LiveAlkemioBackend::openOrCreateDirect(const QString &peerActorId,
                                            std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, peerActorId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->open_or_create_direct(peerActorId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString roomId = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), roomId]() { cbFn(BackendResult<QString>::ok(roomId)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::fetchMediaPath(const QString &mxcUri,
                                        std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, mxcUri, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->fetch_media_path(mxcUri.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString path = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), path]() { cbFn(BackendResult<QString>::ok(path)); },
            Qt::QueuedConnection);
    });
}

// =========================================================================
// WP-M6b: REAL MATRIX-RTC SIGNALING & LIVEKIT WEBRTC MEDIA (`alkemio-calls`)
// =========================================================================

bool LiveAlkemioBackend::supportsLiveCalls() const {
    return true;
}

void LiveAlkemioBackend::joinCallSignaling(const QString &roomId,
                                           const QString &callId,
                                           std::function<void(BackendResult<LiveKitJoinDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<LiveKitJoinDto>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, callId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->join_call(roomId.toStdString(), callId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<LiveKitJoinDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        LiveKitJoinDto dto{
            .roomId = toQString(res.join.room_id),
            .callId = toQString(res.join.call_id),
            .livekitUrl = toQString(res.join.livekit_url),
            .jwt = toQString(res.join.jwt),
            .memberEventId = toQString(res.join.member_event_id),
            .joinToken = toQString(res.join.join_token),
        };
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), dto = std::move(dto)]() { cbFn(BackendResult<LiveKitJoinDto>::ok(dto)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::leaveCallSignaling(const QString &roomId,
                                            std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->leave_call(roomId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::leaveCallAttempt(const QString &roomId,
                                          const QString &joinToken,
                                          std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, joinToken, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->leave_call_attempt(roomId.toStdString(), joinToken.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::sendCallNotify(const QString &roomId,
                                        const QString &callId,
                                        const QString &joinToken,
                                        bool isVideo,
                                        std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, callId, joinToken, isVideo, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->send_call_notify(
            roomId.toStdString(), callId.toStdString(), joinToken.toStdString(), isVideo);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString evId = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), evId]() { cbFn(BackendResult<QString>::ok(evId)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::declineCallSignaling(const QString &roomId,
                                              const QString &notificationEventId,
                                              const QString &callId,
                                              std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, notificationEventId, callId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->decline_call(
            roomId.toStdString(), notificationEventId.toStdString(), callId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString evId = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), evId]() { cbFn(BackendResult<QString>::ok(evId)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::connectCallMedia(const QString &livekitUrl,
                                          const QString &jwt,
                                          const QString &ownDisplayName,
                                          bool enableMic,
                                          bool enableCamera,
                                          std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, livekitUrl, jwt, ownDisplayName, enableMic, enableCamera,
                           cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_connect(
            livekitUrl.toStdString(), jwt.toStdString(), ownDisplayName.toStdString(), enableMic, enableCamera);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::disconnectCallMedia(std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    // Dispatch disconnect on `m_workerPool` (outside the 1-thread FIFO `m_callMediaPool`)
    // so hanging up during a slow Room::connect cancels immediately via Rust's generation fence.
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_disconnect();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setCallMediaMicEnabled(bool enabled, std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, enabled, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_set_mic_enabled(enabled);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setCallMediaCameraEnabled(bool enabled, std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, enabled, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_set_camera_enabled(enabled);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

bool LiveAlkemioBackend::pushCallCameraFrameRgba(int width,
                                                 int height,
                                                 int stride,
                                                 const std::uint8_t *rgba,
                                                 std::size_t byteLength) {
    if (!rgba || width < 2 || height < 2 || stride < width * 4 || byteLength == 0) {
        return false;
    }
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return false;
    }
    const auto res = inst->client->call_media_push_camera_frame_rgba(
        static_cast<std::uint32_t>(width),
        static_cast<std::uint32_t>(height),
        static_cast<std::uint32_t>(stride),
        rust::Slice<const std::uint8_t>(rgba, byteLength));
    return !res.error.has_error;
}

void LiveAlkemioBackend::startCallMediaScreenShare(int width,
                                                   int height,
                                                   int targetFps,
                                                   std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, width, height, targetFps, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_start_screen_share(
            static_cast<std::uint32_t>(qMax(320, width)),
            static_cast<std::uint32_t>(qMax(240, height)),
            static_cast<std::uint32_t>(qBound(5, targetFps, 60)));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

bool LiveAlkemioBackend::pushCallScreenFrameRgba(int width,
                                                 int height,
                                                 int stride,
                                                 const std::uint8_t *rgba,
                                                 std::size_t byteLength) {
    if (!rgba || width < 2 || height < 2 || stride < width * 4 || byteLength == 0) {
        return false;
    }
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return false;
    }
    const auto res = inst->client->call_media_push_screen_frame_rgba(
        static_cast<std::uint32_t>(width),
        static_cast<std::uint32_t>(height),
        static_cast<std::uint32_t>(stride),
        rust::Slice<const std::uint8_t>(rgba, byteLength));
    return !res.error.has_error;
}

void LiveAlkemioBackend::stopCallMediaScreenShare(std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_stop_screen_share();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listCallMediaAudioDevices(std::function<void(BackendResult<CallAudioDevicesDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<CallAudioDevicesDto>::ok(CallAudioDevicesDto{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_audio_devices();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<CallAudioDevicesDto>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        CallAudioDevicesDto out;
        out.inputs.reserve(static_cast<qsizetype>(res.inputs.size()));
        for (const auto &d : res.inputs) {
            out.inputs.append(CallAudioDeviceDto{toQString(d.id), toQString(d.name), d.is_default});
        }
        out.outputs.reserve(static_cast<qsizetype>(res.outputs.size()));
        for (const auto &d : res.outputs) {
            out.outputs.append(CallAudioDeviceDto{toQString(d.id), toQString(d.name), d.is_default});
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), out = std::move(out)]() { cbFn(BackendResult<CallAudioDevicesDto>::ok(out)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setCallMediaAudioInput(const QString &deviceId,
                                                std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, deviceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_set_audio_input(deviceId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setCallMediaAudioOutput(const QString &deviceId,
                                                 std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_callMediaPool.start([self, inst, deviceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->call_media_set_audio_output(deviceId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

CallMediaSnapshotDto LiveAlkemioBackend::callMediaSnapshot() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto snap = inst->client->call_media_snapshot();
    CallMediaSnapshotDto out;
    switch (snap.connection_state) {
    case cb::CppCallConnectionState::Disconnected: out.connectionState = CallConnectionState::Disconnected; break;
    case cb::CppCallConnectionState::Connecting: out.connectionState = CallConnectionState::Connecting; break;
    case cb::CppCallConnectionState::Connected: out.connectionState = CallConnectionState::Connected; break;
    case cb::CppCallConnectionState::Reconnecting: out.connectionState = CallConnectionState::Reconnecting; break;
    case cb::CppCallConnectionState::Failed: out.connectionState = CallConnectionState::Failed; break;
    }
    out.errorMessage = toQString(snap.error_message);
    out.isMicEnabled = snap.is_mic_enabled;
    out.isCameraEnabled = snap.is_camera_enabled;
    out.isScreenSharing = snap.is_screen_sharing;
    out.participants.reserve(static_cast<qsizetype>(snap.participants.size()));
    for (const auto &p : snap.participants) {
        out.participants.append(CallParticipantDto{
            .id = toQString(p.id),
            .displayName = RustCoreHelpers::normalizeCallParticipantName(toQString(p.display_name), p.is_local),
            .avatarMxc = QString(),
            .avatarMonogram = toQString(p.avatar_monogram),
            .avatarColorIndex = p.avatar_color_index,
            .isLocal = p.is_local,
            .isSpeaking = p.is_speaking,
            .isMuted = p.is_muted,
            .hasCamera = p.has_camera,
            .hasScreenShare = p.has_screen_share,
        });
    }
    return out;
}

QVector<CallVideoFrameDto> LiveAlkemioBackend::pollCallVideoFrames() {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return {};
    }
    const auto frames = inst->client->call_media_poll_video_frames();
    QVector<CallVideoFrameDto> out;
    out.reserve(static_cast<qsizetype>(frames.size()));
    for (const auto &f : frames) {
        if (f.rgba.empty() || f.width == 0 || f.height == 0) {
            continue;
        }
        CallVideoFrameDto dto;
        dto.participantId = toQString(f.participant_id);
        dto.isScreenShare = f.is_screen_share;
        dto.width = static_cast<int>(f.width);
        dto.height = static_cast<int>(f.height);
        dto.stride = static_cast<int>(f.stride);
        dto.rgba = QByteArray(reinterpret_cast<const char *>(f.rgba.data()), static_cast<qsizetype>(f.rgba.size()));
        out.append(std::move(dto));
    }
    return out;
}

namespace {

QString mapCollabPhase(cb::CppCollabPhase p) {
    switch (p) {
    case cb::CppCollabPhase::Connecting: return QStringLiteral("connecting");
    case cb::CppCollabPhase::Loading: return QStringLiteral("loading");
    case cb::CppCollabPhase::Live: return QStringLiteral("live");
    case cb::CppCollabPhase::Reconnecting: return QStringLiteral("reconnecting");
    case cb::CppCollabPhase::Offline: return QStringLiteral("offline");
    case cb::CppCollabPhase::Draining: return QStringLiteral("draining");
    case cb::CppCollabPhase::Ended: return QStringLiteral("ended");
    case cb::CppCollabPhase::Closed: return QStringLiteral("closed");
    }
    return QStringLiteral("connecting");
}

QString mapCollabSaveState(cb::CppCollabSaveState s) {
    switch (s) {
    case cb::CppCollabSaveState::Unconfirmed: return QStringLiteral("unconfirmed");
    case cb::CppCollabSaveState::Saving: return QStringLiteral("saving");
    case cb::CppCollabSaveState::Saved: return QStringLiteral("saved");
    case cb::CppCollabSaveState::Delayed: return QStringLiteral("delayed");
    }
    return QStringLiteral("unconfirmed");
}

QString mapCollabBanner(const cb::CppOptionalCollabBanner &opt) {
    if (!opt.has_value) {
        return {};
    }
    switch (opt.value) {
    case cb::CppCollabBanner::DocumentDeleted: return QStringLiteral("documentDeleted");
    case cb::CppCollabBanner::Unavailable: return QStringLiteral("unavailable");
    case cb::CppCollabBanner::EditsNotSaved: return QStringLiteral("editsNotSaved");
    case cb::CppCollabBanner::SizeLimit: return QStringLiteral("sizeLimit");
    case cb::CppCollabBanner::ContentRefused: return QStringLiteral("contentRefused");
    case cb::CppCollabBanner::AccessChangedWithLocalEdits: return QStringLiteral("accessChangedWithLocalEdits");
    case cb::CppCollabBanner::SingleEditor: return QStringLiteral("singleEditor");
    case cb::CppCollabBanner::NoEditPermission: return QStringLiteral("noEditPermission");
    case cb::CppCollabBanner::RoomFull: return QStringLiteral("roomFull");
    case cb::CppCollabBanner::Offline: return QStringLiteral("offline");
    case cb::CppCollabBanner::JournalRestored: return QStringLiteral("journalRestored");
    }
    return {};
}

QString mapMemoNodeKind(cb::CppMemoNodeKind k) {
    switch (k) {
    case cb::CppMemoNodeKind::Paragraph: return QStringLiteral("paragraph");
    case cb::CppMemoNodeKind::Heading: return QStringLiteral("heading");
    case cb::CppMemoNodeKind::CodeBlock: return QStringLiteral("codeBlock");
    case cb::CppMemoNodeKind::Blockquote: return QStringLiteral("blockquote");
    case cb::CppMemoNodeKind::BulletList: return QStringLiteral("bulletList");
    case cb::CppMemoNodeKind::OrderedList: return QStringLiteral("orderedList");
    case cb::CppMemoNodeKind::ListItem: return QStringLiteral("listItem");
    case cb::CppMemoNodeKind::TaskList: return QStringLiteral("taskList");
    case cb::CppMemoNodeKind::TaskItem: return QStringLiteral("taskItem");
    case cb::CppMemoNodeKind::Divider: return QStringLiteral("divider");
    case cb::CppMemoNodeKind::Table: return QStringLiteral("table");
    case cb::CppMemoNodeKind::TableRow: return QStringLiteral("tableRow");
    case cb::CppMemoNodeKind::TableCell: return QStringLiteral("tableCell");
    case cb::CppMemoNodeKind::TableHeader: return QStringLiteral("tableHeader");
    case cb::CppMemoNodeKind::Image: return QStringLiteral("image");
    case cb::CppMemoNodeKind::HardBreak: return QStringLiteral("hardBreak");
    case cb::CppMemoNodeKind::Embed: return QStringLiteral("embed");
    case cb::CppMemoNodeKind::Text: return QStringLiteral("text");
    case cb::CppMemoNodeKind::Unsupported: return QStringLiteral("unsupported");
    }
    return QStringLiteral("paragraph");
}

cb::CppMemoNodeKind parseMemoNodeKind(const QString &k) {
    if (k == QLatin1String("heading")) return cb::CppMemoNodeKind::Heading;
    if (k == QLatin1String("codeBlock")) return cb::CppMemoNodeKind::CodeBlock;
    if (k == QLatin1String("blockquote")) return cb::CppMemoNodeKind::Blockquote;
    if (k == QLatin1String("bulletList")) return cb::CppMemoNodeKind::BulletList;
    if (k == QLatin1String("orderedList")) return cb::CppMemoNodeKind::OrderedList;
    if (k == QLatin1String("listItem")) return cb::CppMemoNodeKind::ListItem;
    if (k == QLatin1String("taskList")) return cb::CppMemoNodeKind::TaskList;
    if (k == QLatin1String("taskItem")) return cb::CppMemoNodeKind::TaskItem;
    if (k == QLatin1String("divider")) return cb::CppMemoNodeKind::Divider;
    if (k == QLatin1String("table")) return cb::CppMemoNodeKind::Table;
    if (k == QLatin1String("tableRow")) return cb::CppMemoNodeKind::TableRow;
    if (k == QLatin1String("tableCell")) return cb::CppMemoNodeKind::TableCell;
    if (k == QLatin1String("tableHeader")) return cb::CppMemoNodeKind::TableHeader;
    if (k == QLatin1String("image")) return cb::CppMemoNodeKind::Image;
    if (k == QLatin1String("hardBreak")) return cb::CppMemoNodeKind::HardBreak;
    if (k == QLatin1String("embed")) return cb::CppMemoNodeKind::Embed;
    if (k == QLatin1String("text")) return cb::CppMemoNodeKind::Text;
    if (k == QLatin1String("unsupported")) return cb::CppMemoNodeKind::Unsupported;
    return cb::CppMemoNodeKind::Paragraph;
}

QString mapMemoMarkKind(cb::CppMemoMarkKind k) {
    switch (k) {
    case cb::CppMemoMarkKind::Bold: return QStringLiteral("bold");
    case cb::CppMemoMarkKind::Italic: return QStringLiteral("italic");
    case cb::CppMemoMarkKind::Underline: return QStringLiteral("underline");
    case cb::CppMemoMarkKind::Strike: return QStringLiteral("strike");
    case cb::CppMemoMarkKind::Code: return QStringLiteral("code");
    case cb::CppMemoMarkKind::Highlight: return QStringLiteral("highlight");
    case cb::CppMemoMarkKind::Link: return QStringLiteral("link");
    }
    return QStringLiteral("bold");
}

cb::CppMemoMarkKind parseMemoMarkKind(const QString &k) {
    if (k == QLatin1String("italic")) return cb::CppMemoMarkKind::Italic;
    if (k == QLatin1String("underline")) return cb::CppMemoMarkKind::Underline;
    if (k == QLatin1String("strike")) return cb::CppMemoMarkKind::Strike;
    if (k == QLatin1String("code")) return cb::CppMemoMarkKind::Code;
    if (k == QLatin1String("highlight")) return cb::CppMemoMarkKind::Highlight;
    if (k == QLatin1String("link")) return cb::CppMemoMarkKind::Link;
    return cb::CppMemoMarkKind::Bold;
}

DocumentInfoDto mapDocumentInfo(const cb::CppDocumentInfo &info) {
    DocumentInfoDto out;
    out.found = info.found;
    if (!info.found) {
        return out;
    }
    out.id = toQString(info.id);
    out.kind = mapDocumentKind(info.kind);
    out.title = toQString(info.title);
    out.url = info.url.has_value ? toQString(info.url.value) : QString();
    out.previewUrl = info.preview_url.has_value ? toQString(info.preview_url.value) : QString();
    out.context = info.context.has_value ? toQString(info.context.value) : QString();
    out.can = DocumentCanDto{
        .read = info.can.read,
        .edit = info.can.edit,
        .rename = info.can.rename,
        .canDelete = info.can.can_delete,
        .share = info.can.share,
        .sign = info.can.sign,
    };
    out.updatedAt = toQString(info.updated_at);
    out.draftExpiresAt = info.draft_expires_at.has_value ? toQString(info.draft_expires_at.value) : QString();
    return out;
}

QVariantMap mapMemoAttributes(const cb::CppMemoAttributes &a) {
    QVariantMap out;
    if (a.level.has_value) out.insert(QStringLiteral("level"), static_cast<int>(a.level.value));
    if (a.start.has_value) out.insert(QStringLiteral("start"), a.start.value);
    if (a.checked.has_value) out.insert(QStringLiteral("checked"), a.checked.value);
    if (a.language.has_value) out.insert(QStringLiteral("language"), toQString(a.language.value));
    if (a.src.has_value) out.insert(QStringLiteral("src"), toQString(a.src.value));
    if (a.alt.has_value) out.insert(QStringLiteral("alt"), toQString(a.alt.value));
    if (a.title.has_value) out.insert(QStringLiteral("title"), toQString(a.title.value));
    if (a.width.has_value) out.insert(QStringLiteral("width"), static_cast<int>(a.width.value));
    if (a.height.has_value) out.insert(QStringLiteral("height"), static_cast<int>(a.height.value));
    if (a.colspan.has_value) out.insert(QStringLiteral("colspan"), static_cast<int>(a.colspan.value));
    if (a.rowspan.has_value) out.insert(QStringLiteral("rowspan"), static_cast<int>(a.rowspan.value));
    return out;
}

QVariantMap mapMemoFlow(const cb::CppMemoFlow &flow) {
    QVariantList paragraphs;
    paragraphs.reserve(static_cast<qsizetype>(flow.paragraphs.size()));
    for (const auto &p : flow.paragraphs) {
        QVariantList path;
        for (const auto idx : p.path) {
            path.append(static_cast<int>(idx));
        }
        QVariantList listLevels;
        for (const auto &lvl : p.list) {
            QVariantMap lm;
            lm.insert(QStringLiteral("kind"), mapMemoNodeKind(lvl.kind));
            lm.insert(QStringLiteral("index"), static_cast<int>(lvl.index));
            lm.insert(QStringLiteral("start"), lvl.start);
            if (lvl.checked.has_value) {
                lm.insert(QStringLiteral("checked"), lvl.checked.value);
            }
            listLevels.append(lm);
        }
        QVariantList runs;
        for (const auto &r : p.runs) {
            QVariantList marks;
            for (const auto &m : r.marks) {
                QVariantMap mm;
                mm.insert(QStringLiteral("kind"), mapMemoMarkKind(m.kind));
                if (m.href.has_value) {
                    mm.insert(QStringLiteral("href"), toQString(m.href.value));
                }
                marks.append(mm);
            }
            QVariantMap rm;
            rm.insert(QStringLiteral("text"), toQString(r.text));
            rm.insert(QStringLiteral("marks"), marks);
            if (r.attachment.has_value) {
                rm.insert(QStringLiteral("attachment"), mapMemoNodeKind(r.attachment.value));
            }
            rm.insert(QStringLiteral("attributes"), mapMemoAttributes(r.attributes));
            runs.append(rm);
        }
        QVariantMap pm;
        pm.insert(QStringLiteral("path"), path);
        pm.insert(QStringLiteral("kind"), mapMemoNodeKind(p.kind));
        pm.insert(QStringLiteral("attributes"), mapMemoAttributes(p.attributes));
        pm.insert(QStringLiteral("start"), static_cast<int>(p.start));
        pm.insert(QStringLiteral("end"), static_cast<int>(p.end));
        pm.insert(QStringLiteral("list"), listLevels);
        pm.insert(QStringLiteral("showMarker"), p.show_marker);
        pm.insert(QStringLiteral("quoteDepth"), static_cast<int>(p.quote_depth));
        pm.insert(QStringLiteral("runs"), runs);
        paragraphs.append(pm);
    }
    QVariantMap out;
    out.insert(QStringLiteral("text"), toQString(flow.text));
    out.insert(QStringLiteral("paragraphs"), paragraphs);
    return out;
}

QVariantMap mapMemoPoint(const cb::CppMemoPoint &pt) {
    QVariantMap out;
    out.insert(QStringLiteral("segment"), static_cast<int>(pt.segment));
    out.insert(QStringLiteral("cell"), pt.cell.has_value ? static_cast<int>(pt.cell.value) : -1);
    out.insert(QStringLiteral("offset"), static_cast<int>(pt.offset));
    return out;
}

QVariantMap mapMemoSnapshot(const cb::CppMemoSnapshot &snap) {
    QVariantList segments;
    segments.reserve(static_cast<qsizetype>(snap.segments.size()));
    for (const auto &seg : snap.segments) {
        QVariantMap sm;
        switch (seg.kind) {
        case cb::CppMemoSegmentKind::Flow:
            sm.insert(QStringLiteral("kind"), QStringLiteral("flow"));
            sm.insert(QStringLiteral("flow"), mapMemoFlow(seg.flow));
            break;
        case cb::CppMemoSegmentKind::Table: {
            sm.insert(QStringLiteral("kind"), QStringLiteral("table"));
            QVariantList path;
            for (const auto idx : seg.path) {
                path.append(static_cast<int>(idx));
            }
            sm.insert(QStringLiteral("path"), path);
            QVariantList cells;
            for (const auto &c : seg.cells) {
                QVariantList cpath;
                for (const auto idx : c.path) {
                    cpath.append(static_cast<int>(idx));
                }
                QVariantMap cm;
                cm.insert(QStringLiteral("path"), cpath);
                cm.insert(QStringLiteral("row"), static_cast<int>(c.row));
                cm.insert(QStringLiteral("column"), static_cast<int>(c.column));
                cm.insert(QStringLiteral("header"), c.header);
                cm.insert(QStringLiteral("attributes"), mapMemoAttributes(c.attributes));
                cm.insert(QStringLiteral("flow"), mapMemoFlow(c.flow));
                cells.append(cm);
            }
            sm.insert(QStringLiteral("cells"), cells);
            break;
        }
        }
        segments.append(sm);
    }

    QVariantList collaborators;
    collaborators.reserve(static_cast<qsizetype>(snap.collaborators.size()));
    for (const auto &col : snap.collaborators) {
        QVariantMap cm;
        cm.insert(QStringLiteral("clientId"), QString::number(col.client_id));
        cm.insert(QStringLiteral("name"), toQString(col.name));
        cm.insert(QStringLiteral("color"), toQString(col.color));
        cm.insert(QStringLiteral("hasSelection"), col.selection.has_value);
        if (col.selection.has_value) {
            cm.insert(QStringLiteral("anchor"), mapMemoPoint(col.selection.value.anchor));
            cm.insert(QStringLiteral("head"), mapMemoPoint(col.selection.value.head));
        }
        collaborators.append(cm);
    }

    QVariantMap out;
    out.insert(QStringLiteral("revision"), static_cast<qulonglong>(snap.revision));
    out.insert(QStringLiteral("segments"), segments);
    out.insert(QStringLiteral("collaborators"), collaborators);
    out.insert(QStringLiteral("canUndo"), snap.can_undo);
    out.insert(QStringLiteral("canRedo"), snap.can_redo);
    return out;
}

cb::CppMemoPoint makeMemoPoint(int segment, int cell, int offset) {
    cb::CppMemoPoint pt{};
    pt.segment = static_cast<std::uint32_t>(qMax(0, segment));
    pt.cell = cb::CppOptionalU32{cell >= 0, static_cast<std::uint32_t>(qMax(0, cell))};
    pt.offset = static_cast<std::uint32_t>(qMax(0, offset));
    return pt;
}

cb::CppMemoSelection makeMemoSelection(int segment, int cell, int anchorOffset, int headOffset) {
    return cb::CppMemoSelection{
        makeMemoPoint(segment, cell, anchorOffset),
        makeMemoPoint(segment, cell, headOffset),
    };
}

} // namespace

class LiveMemoSessionBridge final : public MemoSessionBridge {
public:
    LiveMemoSessionBridge(std::shared_ptr<LiveAlkemioBackend::ClientInstance> client,
                          rust::Box<cb::CppMemoSession> memo,
                          QObject *callbackTarget,
                          QThreadPool *workerPool)
        : m_client(std::move(client)),
          m_memo(std::make_shared<rust::Box<cb::CppMemoSession>>(std::move(memo))),
          m_callbackTarget(callbackTarget),
          m_workerPool(workerPool) {}

    QString sessionId() const override { return toQString((*m_memo)->session_id()); }
    QString documentId() const override { return toQString((*m_memo)->document_id()); }

    BackendResult<CollabStatusDto> status() const override {
        const auto res = (*m_memo)->status();
        if (res.error.has_error) {
            return BackendResult<CollabStatusDto>::err(mapError(res.error));
        }
        return BackendResult<CollabStatusDto>::ok(CollabStatusDto{
            .phase = mapCollabPhase(res.value.phase),
            .save = mapCollabSaveState(res.value.save),
            .banner = mapCollabBanner(res.value.banner),
            .editable = res.value.editable,
            .viewOnly = res.value.view_only,
            .hasUnsavedEdits = res.value.has_unsaved_edits,
            .users = static_cast<int>(res.value.users),
        });
    }

    BackendResult<QVariantMap> snapshotVariant() const override {
        const auto res = (*m_memo)->snapshot();
        if (res.error.has_error) {
            return BackendResult<QVariantMap>::err(mapError(res.error));
        }
        return BackendResult<QVariantMap>::ok(mapMemoSnapshot(res.value));
    }

    BackendResult<Unit> replace(quint64 revision,
                                int segment,
                                int cell,
                                int anchorOffset,
                                int headOffset,
                                const QString &text) override {
        const auto res = (*m_memo)->replace(
            revision, makeMemoSelection(segment, cell, anchorOffset, headOffset), text.toStdString());
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> format(quint64 revision,
                               int segment,
                               int cell,
                               int anchorOffset,
                               int headOffset,
                               const QString &markKind,
                               const QString &href,
                               bool enabled) override {
        cb::CppMemoMark mark{};
        mark.kind = parseMemoMarkKind(markKind);
        mark.href = cb::CppOptionalString{!href.isEmpty(), href.toStdString()};
        const auto res = (*m_memo)->format(
            revision, makeMemoSelection(segment, cell, anchorOffset, headOffset), mark, enabled);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> split(quint64 revision, int segment, int cell, int offset) override {
        const auto res = (*m_memo)->split(revision, makeMemoPoint(segment, cell, offset));
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> splice(quint64 revision,
                               const QVector<quint32> &parent,
                               quint32 index,
                               quint32 deleteCount,
                               const QVariantList &nodes) override {
        rust::Vec<std::uint32_t> rustParent;
        for (const auto p : parent) {
            rustParent.push_back(p);
        }
        rust::Vec<cb::CppMemoNode> rustNodes;
        for (const auto &v : nodes) {
            const QVariantMap nm = v.toMap();
            cb::CppMemoNode node{};
            node.depth = static_cast<std::uint32_t>(nm.value(QStringLiteral("depth"), 0).toInt());
            node.kind = parseMemoNodeKind(nm.value(QStringLiteral("kind")).toString());
            const QVariantMap attrs = nm.value(QStringLiteral("attributes")).toMap();
            if (attrs.contains(QStringLiteral("level"))) {
                node.attributes.level = cb::CppOptionalU32{true, static_cast<std::uint32_t>(attrs.value(QStringLiteral("level")).toInt())};
            }
            if (attrs.contains(QStringLiteral("start"))) {
                node.attributes.start = cb::CppOptionalI32{true, attrs.value(QStringLiteral("start")).toInt()};
            }
            if (attrs.contains(QStringLiteral("language"))) {
                const QString lang = attrs.value(QStringLiteral("language")).toString();
                node.attributes.language = cb::CppOptionalString{!lang.isEmpty(), lang.toStdString()};
            }
            if (attrs.contains(QStringLiteral("colspan"))) {
                node.attributes.colspan = cb::CppOptionalU32{true, static_cast<std::uint32_t>(attrs.value(QStringLiteral("colspan")).toInt())};
            }
            if (attrs.contains(QStringLiteral("rowspan"))) {
                node.attributes.rowspan = cb::CppOptionalU32{true, static_cast<std::uint32_t>(attrs.value(QStringLiteral("rowspan")).toInt())};
            }
            for (const auto &rv : nm.value(QStringLiteral("runs")).toList()) {
                const QVariantMap rm = rv.toMap();
                cb::CppMemoRun run{};
                run.text = rm.value(QStringLiteral("text")).toString().toStdString();
                for (const auto &mv : rm.value(QStringLiteral("marks")).toList()) {
                    const QVariantMap mm = mv.toMap();
                    cb::CppMemoMark mark{};
                    mark.kind = parseMemoMarkKind(mm.value(QStringLiteral("kind")).toString());
                    const QString href = mm.value(QStringLiteral("href")).toString();
                    mark.href = cb::CppOptionalString{!href.isEmpty(), href.toStdString()};
                    run.marks.push_back(std::move(mark));
                }
                node.runs.push_back(std::move(run));
            }
            rustNodes.push_back(std::move(node));
        }
        const auto res = (*m_memo)->splice(revision, std::move(rustParent), index, deleteCount, std::move(rustNodes));
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> undo(quint64 revision) override {
        const auto res = (*m_memo)->undo(revision);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> redo(quint64 revision) override {
        const auto res = (*m_memo)->redo(revision);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> setSelection(quint64 revision,
                                     bool hasSelection,
                                     int segment,
                                     int cell,
                                     int anchorOffset,
                                     int headOffset) override {
        cb::CppOptionalMemoSelection opt{};
        opt.has_value = hasSelection;
        if (hasSelection) {
            opt.value = makeMemoSelection(segment, cell, anchorOffset, headOffset);
        }
        const auto res = (*m_memo)->set_selection(revision, opt);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> retry() override {
        const auto res = (*m_memo)->retry();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> reloadSaved() override {
        const auto res = (*m_memo)->reload_saved();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> closeWindow() override {
        const auto res = (*m_memo)->close();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    void park() override {
        if (m_memo) {
            (void)(*m_memo)->park();
        }
    }

    BackendResult<QString> exportMarkdown() const override {
        const auto res = (*m_memo)->export_markdown();
        return res.error.has_error ? BackendResult<QString>::err(mapError(res.error))
                                   : BackendResult<QString>::ok(toQString(res.value));
    }

    void persist(std::function<void(BackendResult<Unit>)> cbFn) override {
        if (!m_workerPool || !m_client || !m_memo) {
            cbFn(BackendResult<Unit>::ok(Unit{}));
            return;
        }
        auto client = m_client;
        auto memo = m_memo;
        QPointer<QObject> target = m_callbackTarget;
        m_workerPool->start([client, memo, target, cbFn = std::move(cbFn)]() mutable {
            const auto res = client->client->persist_memo(**memo);
            auto mapped = res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                              : BackendResult<Unit>::ok(Unit{});
            if (target) {
                QMetaObject::invokeMethod(
                    target, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                        cbFn(std::move(mapped));
                    },
                    Qt::QueuedConnection);
            }
        });
    }

    void exportPdf(std::function<void(BackendResult<QByteArray>)> cbFn) override {
        if (!m_workerPool || !m_client || !m_memo) {
            cbFn(BackendResult<QByteArray>::err(
                BackendError{ErrorKind::Unavailable, QStringLiteral("export unavailable"), 0}));
            return;
        }
        auto client = m_client;
        auto memo = m_memo;
        QPointer<QObject> target = m_callbackTarget;
        m_workerPool->start([client, memo, target, cbFn = std::move(cbFn)]() mutable {
            const auto res = client->client->export_memo_pdf(**memo);
            BackendResult<QByteArray> mapped = res.error.has_error
                ? BackendResult<QByteArray>::err(mapError(res.error))
                : BackendResult<QByteArray>::ok(QByteArray(
                      reinterpret_cast<const char *>(res.value.data()),
                      static_cast<qsizetype>(res.value.size())));
            if (target) {
                QMetaObject::invokeMethod(
                    target, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                        cbFn(std::move(mapped));
                    },
                    Qt::QueuedConnection);
            }
        });
    }

private:
    std::shared_ptr<LiveAlkemioBackend::ClientInstance> m_client;
    std::shared_ptr<rust::Box<cb::CppMemoSession>> m_memo;
    QPointer<QObject> m_callbackTarget;
    QThreadPool *m_workerPool = nullptr;
};

void LiveAlkemioBackend::documentInfo(const QString &id,
                                      std::function<void(BackendResult<DocumentInfoDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<DocumentInfoDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([inst, self, id, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->document_info(id.toStdString());
        auto mapped = res.error.has_error ? BackendResult<DocumentInfoDto>::err(mapError(res.error))
                                          : BackendResult<DocumentInfoDto>::ok(mapDocumentInfo(res.value));
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                cbFn(std::move(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::resolveDocumentLink(const QString &url,
                                             std::function<void(BackendResult<DocumentInfoDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<DocumentInfoDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([inst, self, url, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->resolve_document_link(url.toStdString());
        auto mapped = res.error.has_error ? BackendResult<DocumentInfoDto>::err(mapError(res.error))
                                          : BackendResult<DocumentInfoDto>::ok(mapDocumentInfo(res.value));
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                cbFn(std::move(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::renameDocument(const QString &id,
                                        const QString &title,
                                        std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([inst, self, id, title, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->rename_document(id.toStdString(), title.toStdString());
        auto mapped = res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                          : BackendResult<Unit>::ok(Unit{});
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                cbFn(std::move(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::deleteDocument(const QString &id,
                                        std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([inst, self, id, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->delete_document(id.toStdString());
        auto mapped = res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                          : BackendResult<Unit>::ok(Unit{});
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                cbFn(std::move(mapped));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::openMemo(
    const QString &id,
    const QString &intent,
    const QString &userName,
    const QString &userColor,
    std::function<void(BackendResult<std::shared_ptr<MemoSessionBridge>>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<std::shared_ptr<MemoSessionBridge>>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    const cb::CppDocumentIntent cppIntent =
        (intent == QLatin1String("view")) ? cb::CppDocumentIntent::View : cb::CppDocumentIntent::Edit;
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, inst, self, id, cppIntent, userName, userColor, cbFn = std::move(cbFn)]() mutable {
        cb::CppCollabIdentity identity{};
        identity.name = userName.toStdString();
        identity.color = userColor.toStdString();
        auto res = inst->client->open_memo(id.toStdString(), cppIntent, std::move(identity));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<std::shared_ptr<MemoSessionBridge>>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        auto handle = std::make_shared<LiveMemoSessionBridge>(
            inst, std::move(res.memo), self.data(), &m_workerPool);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), handle = std::move(handle)]() mutable {
                cbFn(BackendResult<std::shared_ptr<MemoSessionBridge>>::ok(std::move(handle)));
            },
            Qt::QueuedConnection);
    });
}

namespace {

BoardRectDto mapBoardRect(const cb::CppBoardRect &r) {
    return BoardRectDto{r.x, r.y, r.width, r.height};
}

std::optional<BoardRectDto> mapOptionalBoardRect(const cb::CppOptionalBoardRect &r) {
    if (!r.has_value) {
        return std::nullopt;
    }
    return mapBoardRect(r.value);
}

BoardFrameInfoDto mapBoardFrameInfo(const cb::CppBoardFrameInfo &f) {
    return BoardFrameInfoDto{toQString(f.id), toQString(f.name), f.x, f.y, f.width, f.height};
}

QString mapBoardTool(cb::CppBoardTool t) {
    switch (t) {
    case cb::CppBoardTool::Select: return QStringLiteral("select");
    case cb::CppBoardTool::Hand: return QStringLiteral("hand");
    case cb::CppBoardTool::Rectangle: return QStringLiteral("rectangle");
    case cb::CppBoardTool::Diamond: return QStringLiteral("diamond");
    case cb::CppBoardTool::Ellipse: return QStringLiteral("ellipse");
    case cb::CppBoardTool::Arrow: return QStringLiteral("arrow");
    case cb::CppBoardTool::Line: return QStringLiteral("line");
    case cb::CppBoardTool::Draw: return QStringLiteral("draw");
    case cb::CppBoardTool::Text: return QStringLiteral("text");
    case cb::CppBoardTool::Frame: return QStringLiteral("frame");
    case cb::CppBoardTool::Eraser: return QStringLiteral("eraser");
    case cb::CppBoardTool::Laser: return QStringLiteral("laser");
    }
    return QStringLiteral("select");
}

cb::CppBoardTool toCppBoardTool(const QString &t) {
    if (t == QLatin1String("hand")) return cb::CppBoardTool::Hand;
    if (t == QLatin1String("rectangle")) return cb::CppBoardTool::Rectangle;
    if (t == QLatin1String("diamond")) return cb::CppBoardTool::Diamond;
    if (t == QLatin1String("ellipse")) return cb::CppBoardTool::Ellipse;
    if (t == QLatin1String("arrow")) return cb::CppBoardTool::Arrow;
    if (t == QLatin1String("line")) return cb::CppBoardTool::Line;
    if (t == QLatin1String("draw")) return cb::CppBoardTool::Draw;
    if (t == QLatin1String("text")) return cb::CppBoardTool::Text;
    if (t == QLatin1String("frame")) return cb::CppBoardTool::Frame;
    if (t == QLatin1String("eraser")) return cb::CppBoardTool::Eraser;
    if (t == QLatin1String("laser")) return cb::CppBoardTool::Laser;
    return cb::CppBoardTool::Select;
}

QString mapBoardHandleKind(cb::CppBoardHandleKind k) {
    switch (k) {
    case cb::CppBoardHandleKind::NorthWest: return QStringLiteral("nw");
    case cb::CppBoardHandleKind::North: return QStringLiteral("n");
    case cb::CppBoardHandleKind::NorthEast: return QStringLiteral("ne");
    case cb::CppBoardHandleKind::East: return QStringLiteral("e");
    case cb::CppBoardHandleKind::SouthEast: return QStringLiteral("se");
    case cb::CppBoardHandleKind::South: return QStringLiteral("s");
    case cb::CppBoardHandleKind::SouthWest: return QStringLiteral("sw");
    case cb::CppBoardHandleKind::West: return QStringLiteral("w");
    case cb::CppBoardHandleKind::Rotate: return QStringLiteral("rotate");
    case cb::CppBoardHandleKind::Start: return QStringLiteral("start");
    case cb::CppBoardHandleKind::End: return QStringLiteral("end");
    }
    return QStringLiteral("nw");
}

QString mapBoardCursorKind(cb::CppBoardCursorKind k) {
    switch (k) {
    case cb::CppBoardCursorKind::Default: return QStringLiteral("default");
    case cb::CppBoardCursorKind::Crosshair: return QStringLiteral("crosshair");
    case cb::CppBoardCursorKind::Grab: return QStringLiteral("grab");
    case cb::CppBoardCursorKind::Grabbing: return QStringLiteral("grabbing");
    case cb::CppBoardCursorKind::Text: return QStringLiteral("text");
    case cb::CppBoardCursorKind::Eraser: return QStringLiteral("eraser");
    case cb::CppBoardCursorKind::Resize: return QStringLiteral("resize");
    case cb::CppBoardCursorKind::Rotate: return QStringLiteral("rotate");
    }
    return QStringLiteral("default");
}

QString mapStrokeStyle(cb::CppBoardStrokeStyle s) {
    switch (s) {
    case cb::CppBoardStrokeStyle::Solid: return QStringLiteral("solid");
    case cb::CppBoardStrokeStyle::Dashed: return QStringLiteral("dashed");
    case cb::CppBoardStrokeStyle::Dotted: return QStringLiteral("dotted");
    }
    return QStringLiteral("solid");
}

cb::CppBoardStrokeStyle toCppStrokeStyle(const QString &s) {
    if (s == QLatin1String("dashed")) return cb::CppBoardStrokeStyle::Dashed;
    if (s == QLatin1String("dotted")) return cb::CppBoardStrokeStyle::Dotted;
    return cb::CppBoardStrokeStyle::Solid;
}

QString mapFillStyle(cb::CppBoardFillStyle s) {
    switch (s) {
    case cb::CppBoardFillStyle::Solid: return QStringLiteral("solid");
    case cb::CppBoardFillStyle::Hachure: return QStringLiteral("hachure");
    case cb::CppBoardFillStyle::CrossHatch: return QStringLiteral("crossHatch");
    case cb::CppBoardFillStyle::Zigzag: return QStringLiteral("zigzag");
    }
    return QStringLiteral("solid");
}

cb::CppBoardFillStyle toCppFillStyle(const QString &s) {
    if (s == QLatin1String("hachure")) return cb::CppBoardFillStyle::Hachure;
    if (s == QLatin1String("crossHatch")) return cb::CppBoardFillStyle::CrossHatch;
    if (s == QLatin1String("zigzag")) return cb::CppBoardFillStyle::Zigzag;
    return cb::CppBoardFillStyle::Solid;
}

QString mapTextAlign(cb::CppBoardTextAlign a) {
    switch (a) {
    case cb::CppBoardTextAlign::Left: return QStringLiteral("left");
    case cb::CppBoardTextAlign::Center: return QStringLiteral("center");
    case cb::CppBoardTextAlign::Right: return QStringLiteral("right");
    }
    return QStringLiteral("left");
}

cb::CppBoardTextAlign toCppTextAlign(const QString &a) {
    if (a == QLatin1String("center")) return cb::CppBoardTextAlign::Center;
    if (a == QLatin1String("right")) return cb::CppBoardTextAlign::Right;
    return cb::CppBoardTextAlign::Left;
}

QString mapArrowType(cb::CppBoardArrowType t) {
    switch (t) {
    case cb::CppBoardArrowType::Straight: return QStringLiteral("straight");
    case cb::CppBoardArrowType::Curved: return QStringLiteral("curved");
    case cb::CppBoardArrowType::Elbow: return QStringLiteral("elbow");
    }
    return QStringLiteral("straight");
}

cb::CppBoardArrowType toCppArrowType(const QString &t) {
    if (t == QLatin1String("curved")) return cb::CppBoardArrowType::Curved;
    if (t == QLatin1String("elbow")) return cb::CppBoardArrowType::Elbow;
    return cb::CppBoardArrowType::Straight;
}

QString mapArrowhead(cb::CppBoardArrowhead a) {
    switch (a) {
    case cb::CppBoardArrowhead::None: return QStringLiteral("none");
    case cb::CppBoardArrowhead::Arrow: return QStringLiteral("arrow");
    case cb::CppBoardArrowhead::Bar: return QStringLiteral("bar");
    case cb::CppBoardArrowhead::Dot: return QStringLiteral("dot");
    case cb::CppBoardArrowhead::Circle: return QStringLiteral("circle");
    case cb::CppBoardArrowhead::CircleOutline: return QStringLiteral("circleOutline");
    case cb::CppBoardArrowhead::Triangle: return QStringLiteral("triangle");
    case cb::CppBoardArrowhead::TriangleOutline: return QStringLiteral("triangleOutline");
    case cb::CppBoardArrowhead::Diamond: return QStringLiteral("diamond");
    case cb::CppBoardArrowhead::DiamondOutline: return QStringLiteral("diamondOutline");
    case cb::CppBoardArrowhead::CardinalityOne: return QStringLiteral("cardinalityOne");
    case cb::CppBoardArrowhead::CardinalityMany: return QStringLiteral("cardinalityMany");
    case cb::CppBoardArrowhead::CardinalityOneOrMany: return QStringLiteral("cardinalityOneOrMany");
    case cb::CppBoardArrowhead::CardinalityExactlyOne: return QStringLiteral("cardinalityExactlyOne");
    case cb::CppBoardArrowhead::CardinalityZeroOrOne: return QStringLiteral("cardinalityZeroOrOne");
    case cb::CppBoardArrowhead::CardinalityZeroOrMany: return QStringLiteral("cardinalityZeroOrMany");
    }
    return QStringLiteral("none");
}

cb::CppBoardArrowhead toCppArrowhead(const QString &a) {
    if (a == QLatin1String("arrow")) return cb::CppBoardArrowhead::Arrow;
    if (a == QLatin1String("bar")) return cb::CppBoardArrowhead::Bar;
    if (a == QLatin1String("dot")) return cb::CppBoardArrowhead::Dot;
    if (a == QLatin1String("circle")) return cb::CppBoardArrowhead::Circle;
    if (a == QLatin1String("circleOutline")) return cb::CppBoardArrowhead::CircleOutline;
    if (a == QLatin1String("triangle")) return cb::CppBoardArrowhead::Triangle;
    if (a == QLatin1String("triangleOutline")) return cb::CppBoardArrowhead::TriangleOutline;
    if (a == QLatin1String("diamond")) return cb::CppBoardArrowhead::Diamond;
    if (a == QLatin1String("diamondOutline")) return cb::CppBoardArrowhead::DiamondOutline;
    if (a == QLatin1String("cardinalityOne")) return cb::CppBoardArrowhead::CardinalityOne;
    if (a == QLatin1String("cardinalityMany")) return cb::CppBoardArrowhead::CardinalityMany;
    if (a == QLatin1String("cardinalityOneOrMany")) return cb::CppBoardArrowhead::CardinalityOneOrMany;
    if (a == QLatin1String("cardinalityExactlyOne")) return cb::CppBoardArrowhead::CardinalityExactlyOne;
    if (a == QLatin1String("cardinalityZeroOrOne")) return cb::CppBoardArrowhead::CardinalityZeroOrOne;
    if (a == QLatin1String("cardinalityZeroOrMany")) return cb::CppBoardArrowhead::CardinalityZeroOrMany;
    return cb::CppBoardArrowhead::None;
}

QString mapStyleField(cb::CppBoardStyleField f) {
    switch (f) {
    case cb::CppBoardStyleField::StrokeColor: return QStringLiteral("strokeColor");
    case cb::CppBoardStyleField::BackgroundColor: return QStringLiteral("backgroundColor");
    case cb::CppBoardStyleField::StrokeWidth: return QStringLiteral("strokeWidth");
    case cb::CppBoardStyleField::StrokeStyle: return QStringLiteral("strokeStyle");
    case cb::CppBoardStyleField::FillStyle: return QStringLiteral("fillStyle");
    case cb::CppBoardStyleField::Roughness: return QStringLiteral("roughness");
    case cb::CppBoardStyleField::Rounded: return QStringLiteral("rounded");
    case cb::CppBoardStyleField::Opacity: return QStringLiteral("opacity");
    case cb::CppBoardStyleField::FontFamily: return QStringLiteral("fontFamily");
    case cb::CppBoardStyleField::FontSize: return QStringLiteral("fontSize");
    case cb::CppBoardStyleField::TextAlign: return QStringLiteral("textAlign");
    case cb::CppBoardStyleField::StartArrowhead: return QStringLiteral("startArrowhead");
    case cb::CppBoardStyleField::EndArrowhead: return QStringLiteral("endArrowhead");
    case cb::CppBoardStyleField::ArrowType: return QStringLiteral("arrowType");
    }
    return {};
}

BoardStylePatchDto mapStylePatch(const cb::CppBoardStylePatch &p) {
    BoardStylePatchDto out;
    if (p.stroke_color.has_value) out.strokeColor = toQString(p.stroke_color.value);
    if (p.background_color.has_value) out.backgroundColor = toQString(p.background_color.value);
    if (p.stroke_width.has_value) out.strokeWidth = p.stroke_width.value;
    if (p.stroke_style.has_value) out.strokeStyle = mapStrokeStyle(p.stroke_style.value);
    if (p.fill_style.has_value) out.fillStyle = mapFillStyle(p.fill_style.value);
    if (p.roughness.has_value) out.roughness = p.roughness.value;
    if (p.rounded.has_value) out.rounded = p.rounded.value;
    if (p.opacity.has_value) out.opacity = p.opacity.value;
    if (p.font_family.has_value) out.fontFamily = p.font_family.value;
    if (p.font_size.has_value) out.fontSize = p.font_size.value;
    if (p.text_align.has_value) out.textAlign = mapTextAlign(p.text_align.value);
    if (p.start_arrowhead.has_value) out.startArrowhead = mapArrowhead(p.start_arrowhead.value);
    if (p.end_arrowhead.has_value) out.endArrowhead = mapArrowhead(p.end_arrowhead.value);
    if (p.arrow_type.has_value) out.arrowType = mapArrowType(p.arrow_type.value);
    return out;
}

cb::CppBoardStylePatch toCppStylePatch(const BoardStylePatchDto &p) {
    cb::CppBoardStylePatch out{};
    if (p.strokeColor) {
        out.stroke_color.has_value = true;
        out.stroke_color.value = p.strokeColor->toStdString();
    }
    if (p.backgroundColor) {
        out.background_color.has_value = true;
        out.background_color.value = p.backgroundColor->toStdString();
    }
    if (p.strokeWidth) {
        out.stroke_width.has_value = true;
        out.stroke_width.value = *p.strokeWidth;
    }
    if (p.strokeStyle) {
        out.stroke_style.has_value = true;
        out.stroke_style.value = toCppStrokeStyle(*p.strokeStyle);
    }
    if (p.fillStyle) {
        out.fill_style.has_value = true;
        out.fill_style.value = toCppFillStyle(*p.fillStyle);
    }
    if (p.roughness) {
        out.roughness.has_value = true;
        out.roughness.value = *p.roughness;
    }
    if (p.rounded) {
        out.rounded.has_value = true;
        out.rounded.value = *p.rounded;
    }
    if (p.opacity) {
        out.opacity.has_value = true;
        out.opacity.value = *p.opacity;
    }
    if (p.fontFamily) {
        out.font_family.has_value = true;
        out.font_family.value = *p.fontFamily;
    }
    if (p.fontSize) {
        out.font_size.has_value = true;
        out.font_size.value = *p.fontSize;
    }
    if (p.textAlign) {
        out.text_align.has_value = true;
        out.text_align.value = toCppTextAlign(*p.textAlign);
    }
    if (p.startArrowhead) {
        out.start_arrowhead.has_value = true;
        out.start_arrowhead.value = toCppArrowhead(*p.startArrowhead);
    }
    if (p.endArrowhead) {
        out.end_arrowhead.has_value = true;
        out.end_arrowhead.value = toCppArrowhead(*p.endArrowhead);
    }
    if (p.arrowType) {
        out.arrow_type.has_value = true;
        out.arrow_type.value = toCppArrowType(*p.arrowType);
    }
    return out;
}

BoardFrameDto mapBoardFrame(const cb::CppBoardFrame &f) {
    BoardFrameDto out;
    out.rev = f.rev;
    out.full = f.full;
    out.upserts.reserve(static_cast<qsizetype>(f.upserts.size()));
    for (const auto &it : f.upserts) {
        BoardDrawItemDto dto;
        dto.id = toQString(it.id);
        dto.epoch = it.epoch;
        dto.x = it.x;
        dto.y = it.y;
        dto.width = it.width;
        dto.height = it.height;
        dto.angle = it.angle;
        dto.bounds = mapBoardRect(it.bounds);
        dto.opacity = it.opacity;
        dto.clip = mapOptionalBoardRect(it.clip);
        dto.lifted = (it.layer == cb::CppBoardLayer::Lifted);
        dto.ops = QByteArray(reinterpret_cast<const char *>(it.ops.data()),
                             static_cast<qsizetype>(it.ops.size()));
        out.upserts.append(std::move(dto));
    }
    out.removes.reserve(static_cast<qsizetype>(f.removes.size()));
    for (const auto &rem : f.removes) {
        out.removes.append(toQString(rem));
    }
    out.hasOrder = f.has_order;
    if (f.has_order) {
        out.order.reserve(static_cast<qsizetype>(f.order.size()));
        for (const auto &id : f.order) {
            out.order.append(toQString(id));
        }
    }
    out.backgroundColor = toQString(f.background_color);
    out.sceneBounds = mapOptionalBoardRect(f.scene_bounds);
    out.frames.reserve(static_cast<qsizetype>(f.frames.size()));
    for (const auto &fr : f.frames) {
        out.frames.append(mapBoardFrameInfo(fr));
    }
    if (f.has_overlay) {
        BoardOverlayDto ov;
        ov.cursors.reserve(static_cast<qsizetype>(f.overlay.cursors.size()));
        for (const auto &c : f.overlay.cursors) {
            BoardCursorDto cd;
            cd.clientId = c.client_id;
            cd.displayName = toQString(c.display_name);
            cd.color = toQString(c.color);
            cd.x = c.x;
            cd.y = c.y;
            cd.buttonDown = (c.button == cb::CppBoardPointerButton::Down);
            cd.isLaser = (c.tool == cb::CppBoardPointerTool::Laser);
            cd.viewportBounds = mapOptionalBoardRect(c.viewport_bounds);
            cd.isFollowed = c.is_followed;
            for (const auto &sel : c.selected_element_ids) {
                cd.selectedElementIds.append(toQString(sel));
            }
            ov.cursors.append(std::move(cd));
        }
        ov.laserTrails.reserve(static_cast<qsizetype>(f.overlay.laser_trails.size()));
        for (const auto &lt : f.overlay.laser_trails) {
            BoardLaserTrailDto ltd;
            ltd.clientId = lt.client_id;
            ltd.color = toQString(lt.color);
            ltd.points.reserve(static_cast<qsizetype>(lt.points.size()));
            for (const auto &pt : lt.points) {
                ltd.points.append(BoardPointDto{pt.x, pt.y});
            }
            ov.laserTrails.append(std::move(ltd));
        }
        if (f.overlay.has_timer) {
            ov.timer = BoardTimerDto{toQString(f.overlay.timer.started_by),
                                     f.overlay.timer.remaining_seconds};
        }
        ov.frameLabels.reserve(static_cast<qsizetype>(f.overlay.frame_labels.size()));
        for (const auto &fl : f.overlay.frame_labels) {
            ov.frameLabels.append(mapBoardFrameInfo(fl));
        }
        if (f.overlay.presenter.has_value) {
            ov.presenter = f.overlay.presenter.value;
        }
        if (f.overlay.has_selection_box) {
            BoardSelectionBoxDto sb;
            sb.bounds = mapBoardRect(f.overlay.selection_box.bounds);
            sb.angle = f.overlay.selection_box.angle;
            for (const auto &h : f.overlay.selection_box.handles) {
                sb.handles.append(BoardHandleDto{mapBoardHandleKind(h.kind),
                                                 BoardPointDto{h.position.x, h.position.y}});
            }
            ov.selectionBox = std::move(sb);
        }
        ov.marquee = mapOptionalBoardRect(f.overlay.marquee);
        for (const auto &sg : f.overlay.snap_guides) {
            ov.snapGuides.append(BoardSnapGuideDto{
                BoardPointDto{sg.start.x, sg.start.y}, BoardPointDto{sg.end.x, sg.end.y}});
        }
        ov.bindingHalo = mapOptionalBoardRect(f.overlay.binding_halo);
        for (const auto &pt : f.overlay.eraser_trail) {
            ov.eraserTrail.append(BoardPointDto{pt.x, pt.y});
        }
        if (f.overlay.grid_spacing.has_value) {
            ov.gridSpacing = f.overlay.grid_spacing.value;
        }
        out.overlay = std::move(ov);
    }
    if (f.camera_request.has_value) {
        out.cameraFitRect = mapBoardRect(f.camera_request.fit_rect);
    }
    out.effects.reserve(static_cast<qsizetype>(f.effects.size()));
    for (const auto &ef : f.effects) {
        BoardEffectDto dto;
        dto.kind = (ef.kind == cb::CppBoardEffectKind::Reaction)
                       ? QStringLiteral("reaction")
                       : QStringLiteral("timerChanged");
        dto.emoji = toQString(ef.emoji);
        dto.x = ef.x;
        dto.y = ef.y;
        dto.senderName = toQString(ef.sender_name);
        dto.color = toQString(ef.color);
        out.effects.append(std::move(dto));
    }
    out.assetRequests.reserve(static_cast<qsizetype>(f.asset_requests.size()));
    for (const auto &ar : f.asset_requests) {
        BoardAssetRequestDto dto;
        dto.fileId = toQString(ar.file_id);
        dto.storageId = toQString(ar.storage_id);
        switch (ar.size) {
        case cb::CppBoardImageSize::Card: dto.size = QStringLiteral("card"); break;
        case cb::CppBoardImageSize::Original: dto.size = QStringLiteral("original"); break;
        default: dto.size = QStringLiteral("screen"); break;
        }
        out.assetRequests.append(std::move(dto));
    }
    if (f.has_ui) {
        BoardUiStateDto ui;
        ui.tool = mapBoardTool(f.ui.tool);
        ui.toolLocked = f.ui.tool_locked;
        ui.selectionCount = f.ui.selection_count;
        ui.locked = f.ui.locked;
        ui.grouped = f.ui.grouped;
        ui.style.values = mapStylePatch(f.ui.style.values);
        for (const auto &mf : f.ui.style.mixed) {
            const QString key = mapStyleField(mf);
            if (!key.isEmpty()) {
                ui.style.mixedFields.append(key);
            }
        }
        ui.canUndo = f.ui.can_undo;
        ui.canRedo = f.ui.can_redo;
        ui.gridEnabled = f.ui.grid_enabled;
        ui.snapEnabled = f.ui.snap_enabled;
        ui.cursorKind = mapBoardCursorKind(f.ui.cursor_kind);
        ui.selectedIds.reserve(static_cast<qsizetype>(f.ui.selected_ids.size()));
        for (const auto &sid : f.ui.selected_ids) {
            ui.selectedIds.append(toQString(sid));
        }
        if (f.ui.selected_image_id.has_value) {
            ui.selectedImageId = toQString(f.ui.selected_image_id.value);
        }
        if (f.ui.selected_image_crop.has_value) {
            const auto &c = f.ui.selected_image_crop.value;
            ui.selectedImageCrop = BoardImageCropDto{
                c.x, c.y, c.width, c.height, c.natural_width, c.natural_height};
        }
        if (f.ui.selected_elbow_id.has_value) {
            ui.selectedElbowId = toQString(f.ui.selected_elbow_id.value);
        }
        ui.selectedElbowInteriorSegments.reserve(
            static_cast<qsizetype>(f.ui.selected_elbow_interior_segments.size()));
        for (const auto seg : f.ui.selected_elbow_interior_segments) {
            ui.selectedElbowInteriorSegments.append(static_cast<quint64>(seg));
        }
        ui.selectedElbowPinnedSegments.reserve(
            static_cast<qsizetype>(f.ui.selected_elbow_pinned_segments.size()));
        for (const auto seg : f.ui.selected_elbow_pinned_segments) {
            ui.selectedElbowPinnedSegments.append(static_cast<quint64>(seg));
        }
        out.ui = std::move(ui);
    }
    if (f.has_text_edit) {
        BoardTextEditRequestDto te;
        te.elementId = toQString(f.text_edit.element_id);
        if (f.text_edit.container_id.has_value) {
            te.containerId = toQString(f.text_edit.container_id.value);
        }
        te.text = toQString(f.text_edit.text);
        te.bounds = mapBoardRect(f.text_edit.bounds);
        te.angle = f.text_edit.angle;
        te.fontFamily = f.text_edit.font_family;
        te.fontSize = f.text_edit.font_size;
        out.textEdit = std::move(te);
    }
    return out;
}

class LiveBoardSessionBridge final : public BoardSessionBridge {
public:
    LiveBoardSessionBridge(std::shared_ptr<void> clientKeepAlive,
                           rust::Box<cb::CppBoardSession> board,
                           QObject *callbackTarget,
                           QThreadPool *workerPool)
        : m_clientKeepAlive(std::move(clientKeepAlive)),
          m_board(std::make_shared<rust::Box<cb::CppBoardSession>>(std::move(board))),
          m_callbackTarget(callbackTarget),
          m_workerPool(workerPool) {}

    QString sessionId() const override { return toQString((*m_board)->session_id()); }
    QString documentId() const override { return toQString((*m_board)->document_id()); }

    BackendResult<CollabStatusDto> status() const override {
        const auto res = (*m_board)->status();
        if (res.error.has_error) {
            return BackendResult<CollabStatusDto>::err(mapError(res.error));
        }
        return BackendResult<CollabStatusDto>::ok(CollabStatusDto{
            .phase = mapCollabPhase(res.value.phase),
            .save = mapCollabSaveState(res.value.save),
            .banner = mapCollabBanner(res.value.banner),
            .editable = res.value.editable,
            .viewOnly = res.value.view_only,
            .hasUnsavedEdits = res.value.has_unsaved_edits,
            .users = static_cast<int>(res.value.users),
        });
    }

    BackendResult<BoardFrameDto> takeFrame(std::optional<quint64> sinceRev) override {
        cb::CppOptionalU64 opt{};
        opt.has_value = sinceRev.has_value();
        opt.value = sinceRev.value_or(0);
        const auto res = (*m_board)->take_frame(opt);
        return res.error.has_error ? BackendResult<BoardFrameDto>::err(mapError(res.error))
                                   : BackendResult<BoardFrameDto>::ok(mapBoardFrame(res.value));
    }

    BackendResult<Unit> pointerBatch(const QVector<BoardPointerSampleDto> &samples,
                                     const BoardCameraDto &camera) override {
        std::vector<cb::CppBoardPointerSample> cppSamples;
        cppSamples.reserve(static_cast<std::size_t>(samples.size()));
        for (const auto &s : samples) {
            cb::CppBoardPointerSample cs{};
            cs.position = cb::CppBoardPoint{s.position.x, s.position.y};
            if (s.phase == QLatin1String("down")) cs.phase = cb::CppBoardPointerPhase::Down;
            else if (s.phase == QLatin1String("move")) cs.phase = cb::CppBoardPointerPhase::Move;
            else if (s.phase == QLatin1String("up")) cs.phase = cb::CppBoardPointerPhase::Up;
            else if (s.phase == QLatin1String("cancel")) cs.phase = cb::CppBoardPointerPhase::Cancel;
            else cs.phase = cb::CppBoardPointerPhase::Hover;
            if (s.device == QLatin1String("pen")) cs.device = cb::CppBoardPointerDevice::Pen;
            else if (s.device == QLatin1String("touch")) cs.device = cb::CppBoardPointerDevice::Touch;
            else cs.device = cb::CppBoardPointerDevice::Mouse;
            cs.modifiers = cb::CppBoardModifiers{s.shift, s.alt, s.control};
            cs.pressure = s.pressure;
            cs.predicted = s.predicted;
            cs.click_count = s.clickCount;
            cppSamples.push_back(cs);
        }
        const cb::CppBoardCamera cam{cb::CppBoardPoint{camera.origin.x, camera.origin.y}, camera.zoom};
        const rust::Slice<const cb::CppBoardPointerSample> slice(cppSamples.data(), cppSamples.size());
        const auto res = (*m_board)->pointer_batch(slice, cam);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> command(const BoardCommandDto &cmd) override {
        cb::CppBoardCommand c{};
        if (cmd.kind == QLatin1String("setTool")) c.kind = cb::CppBoardCommandKind::SetTool;
        else if (cmd.kind == QLatin1String("setToolLocked")) c.kind = cb::CppBoardCommandKind::SetToolLocked;
        else if (cmd.kind == QLatin1String("selectAll")) c.kind = cb::CppBoardCommandKind::SelectAll;
        else if (cmd.kind == QLatin1String("clearSelection")) c.kind = cb::CppBoardCommandKind::ClearSelection;
        else if (cmd.kind == QLatin1String("deleteSelection")) c.kind = cb::CppBoardCommandKind::DeleteSelection;
        else if (cmd.kind == QLatin1String("duplicateSelection")) c.kind = cb::CppBoardCommandKind::DuplicateSelection;
        else if (cmd.kind == QLatin1String("groupSelection")) c.kind = cb::CppBoardCommandKind::GroupSelection;
        else if (cmd.kind == QLatin1String("ungroupSelection")) c.kind = cb::CppBoardCommandKind::UngroupSelection;
        else if (cmd.kind == QLatin1String("bringForward")) c.kind = cb::CppBoardCommandKind::BringForward;
        else if (cmd.kind == QLatin1String("sendBackward")) c.kind = cb::CppBoardCommandKind::SendBackward;
        else if (cmd.kind == QLatin1String("bringToFront")) c.kind = cb::CppBoardCommandKind::BringToFront;
        else if (cmd.kind == QLatin1String("sendToBack")) c.kind = cb::CppBoardCommandKind::SendToBack;
        else if (cmd.kind == QLatin1String("toggleLockSelection")) c.kind = cb::CppBoardCommandKind::ToggleLockSelection;
        else if (cmd.kind == QLatin1String("toggleGrid")) c.kind = cb::CppBoardCommandKind::ToggleGrid;
        else if (cmd.kind == QLatin1String("toggleSnap")) c.kind = cb::CppBoardCommandKind::ToggleSnap;
        else if (cmd.kind == QLatin1String("setStyle")) c.kind = cb::CppBoardCommandKind::SetStyle;
        else if (cmd.kind == QLatin1String("undo")) c.kind = cb::CppBoardCommandKind::Undo;
        else if (cmd.kind == QLatin1String("redo")) c.kind = cb::CppBoardCommandKind::Redo;
        else if (cmd.kind == QLatin1String("commitTextEdit")) c.kind = cb::CppBoardCommandKind::CommitTextEdit;
        else if (cmd.kind == QLatin1String("cancelTextEdit")) c.kind = cb::CppBoardCommandKind::CancelTextEdit;
        else if (cmd.kind == QLatin1String("insertImage")) c.kind = cb::CppBoardCommandKind::InsertImage;
        else if (cmd.kind == QLatin1String("setImageCrop")) c.kind = cb::CppBoardCommandKind::SetImageCrop;
        else if (cmd.kind == QLatin1String("pinElbowSegment")) c.kind = cb::CppBoardCommandKind::PinElbowSegment;
        else {
            return BackendResult<Unit>::err(
                BackendError{ErrorKind::InvalidArgument, QStringLiteral("unknown board command"), 0});
        }
        c.tool = toCppBoardTool(cmd.tool);
        c.locked = cmd.locked;
        c.patch = toCppStylePatch(cmd.patch);
        c.element_id = cmd.elementId.toStdString();
        c.text = cmd.text.toStdString();
        c.image = cb::CppBoardImagePlacement{
            cmd.imageFileId.toStdString(),
            cmd.imageStorageId.toStdString(),
            cmd.imageX,
            cmd.imageY,
            cmd.imageWidth,
            cmd.imageHeight,
        };
        c.has_crop = cmd.hasCrop;
        c.crop = cb::CppBoardImageCrop{
            cmd.crop.x,
            cmd.crop.y,
            cmd.crop.width,
            cmd.crop.height,
            cmd.crop.naturalWidth,
            cmd.crop.naturalHeight,
        };
        c.segment_index = cmd.segmentIndex;
        c.pinned = cmd.pinned;
        const auto res = (*m_board)->command(std::move(c));
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> sendReaction(const QString &emoji, double x, double y) override {
        const auto res = (*m_board)->send_reaction(emoji.toStdString(), x, y);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> startTimer(quint32 durationSecs) override {
        const auto res = (*m_board)->start_timer(durationSecs);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> cancelTimer() override {
        const auto res = (*m_board)->cancel_timer();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    void uploadBoardImage(const BoardImageUploadDto &input,
                          std::function<void(BackendResult<QString>)> cbFn) override {
        if (!m_workerPool || !m_board) {
            cbFn(BackendResult<QString>::err(
                BackendError{ErrorKind::Unavailable, QStringLiteral("image upload unavailable"), 0}));
            return;
        }
        auto board = m_board;
        QPointer<QObject> target = m_callbackTarget;
        m_workerPool->start([board, target, input, cbFn = std::move(cbFn)]() mutable {
            cb::CppBoardImageUpload cppIn{};
            cppIn.filename = input.filename.toStdString();
            cppIn.mime_type = input.mimeType.toStdString();
            cppIn.bytes.reserve(static_cast<std::size_t>(input.bytes.size()));
            for (const char ch : input.bytes) {
                cppIn.bytes.push_back(static_cast<std::uint8_t>(ch));
            }
            cppIn.x = input.x;
            cppIn.y = input.y;
            cppIn.width = input.width;
            cppIn.height = input.height;
            const auto res = (*board)->upload_board_image(std::move(cppIn));
            auto mapped = res.error.has_error
                ? BackendResult<QString>::err(mapError(res.error))
                : BackendResult<QString>::ok(toQString(res.value));
            if (target) {
                QMetaObject::invokeMethod(
                    target, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                        cbFn(std::move(mapped));
                    },
                    Qt::QueuedConnection);
            }
        });
    }

    void exportExcalidrawJson(std::function<void(BackendResult<QString>)> cbFn) override {
        if (!m_workerPool || !m_board) {
            cbFn(BackendResult<QString>::err(
                BackendError{ErrorKind::Unavailable, QStringLiteral("export unavailable"), 0}));
            return;
        }
        auto board = m_board;
        QPointer<QObject> target = m_callbackTarget;
        m_workerPool->start([board, target, cbFn = std::move(cbFn)]() mutable {
            const auto res = (*board)->export_excalidraw_json();
            auto mapped = res.error.has_error
                ? BackendResult<QString>::err(mapError(res.error))
                : BackendResult<QString>::ok(toQString(res.value));
            if (target) {
                QMetaObject::invokeMethod(
                    target, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                        cbFn(std::move(mapped));
                    },
                    Qt::QueuedConnection);
            }
        });
    }

    BackendResult<Unit> setViewport(const BoardRectDto &rect) override {
        const cb::CppBoardRect r{rect.x, rect.y, rect.width, rect.height};
        const auto res = (*m_board)->set_viewport(r);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> setPointer(std::optional<BoardPointDto> point,
                                   bool buttonDown,
                                   bool isLaser) override {
        cb::CppOptionalBoardPoint pt{};
        pt.has_value = point.has_value();
        if (point) {
            pt.value = cb::CppBoardPoint{point->x, point->y};
        }
        const auto btn = buttonDown ? cb::CppBoardPointerButton::Down : cb::CppBoardPointerButton::Up;
        const auto tool = isLaser ? cb::CppBoardPointerTool::Laser : cb::CppBoardPointerTool::Pointer;
        const auto res = (*m_board)->set_pointer(pt, btn, tool);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> follow(std::optional<quint64> clientId) override {
        cb::CppOptionalU64 opt{};
        opt.has_value = clientId.has_value();
        opt.value = clientId.value_or(0);
        const auto res = (*m_board)->follow(opt);
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<BoardMinimapDto> minimap() const override {
        const auto res = (*m_board)->minimap();
        if (res.error.has_error) {
            return BackendResult<BoardMinimapDto>::err(mapError(res.error));
        }
        BoardMinimapDto out;
        if (res.value.scene_bounds.has_value) {
            out.sceneBounds = mapBoardRect(res.value.scene_bounds.value);
        }
        if (res.value.viewport.has_value) {
            out.viewport = mapBoardRect(res.value.viewport.value);
        }
        out.items.reserve(static_cast<qsizetype>(res.value.items.size()));
        for (const auto &it : res.value.items) {
            BoardMinimapItemDto dto;
            dto.id = toQString(it.id);
            dto.bounds = mapBoardRect(it.bounds);
            if (it.fill_color.has_value) {
                dto.fillColor = toQString(it.fill_color.value);
            }
            dto.strokeColor = toQString(it.stroke_color);
            dto.isFrame = it.is_frame;
            dto.isSelected = it.is_selected;
            out.items.append(std::move(dto));
        }
        return BackendResult<BoardMinimapDto>::ok(std::move(out));
    }

    BackendResult<QVector<BoardSearchHitDto>> findText(const QString &query) const override {
        const auto res = (*m_board)->find_text(query.toStdString());
        if (res.error.has_error) {
            return BackendResult<QVector<BoardSearchHitDto>>::err(mapError(res.error));
        }
        QVector<BoardSearchHitDto> hits;
        hits.reserve(static_cast<qsizetype>(res.value.size()));
        for (const auto &h : res.value) {
            hits.append(BoardSearchHitDto{
                toQString(h.element_id),
                toQString(h.snippet),
                mapBoardRect(h.bounds),
                h.is_frame,
            });
        }
        return BackendResult<QVector<BoardSearchHitDto>>::ok(std::move(hits));
    }

    BackendResult<Unit> fitElement(const QString &elementId) override {
        const auto res = (*m_board)->fit_element(elementId.toStdString());
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> fitScene() override {
        const auto res = (*m_board)->fit_scene();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> fitFrame(const QString &frameId) override {
        const auto res = (*m_board)->fit_frame(frameId.toStdString());
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<QString> exportSvg(std::optional<QString> frameId) const override {
        cb::CppOptionalString opt{};
        opt.has_value = frameId.has_value() && !frameId->isEmpty();
        if (opt.has_value) {
            opt.value = frameId->toStdString();
        }
        const auto res = (*m_board)->export_svg(opt);
        return res.error.has_error ? BackendResult<QString>::err(mapError(res.error))
                                   : BackendResult<QString>::ok(toQString(res.value));
    }

    void exportPdf(std::optional<QString> frameId,
                   std::function<void(BackendResult<QByteArray>)> cbFn) override {
        if (!m_workerPool || !m_board) {
            cbFn(BackendResult<QByteArray>::err(
                BackendError{ErrorKind::Unavailable, QStringLiteral("export unavailable"), 0}));
            return;
        }
        auto board = m_board;
        QPointer<QObject> target = m_callbackTarget;
        m_workerPool->start([board, target, frameId, cbFn = std::move(cbFn)]() mutable {
            cb::CppOptionalString opt{};
            opt.has_value = frameId.has_value() && !frameId->isEmpty();
            if (opt.has_value) {
                opt.value = frameId->toStdString();
            }
            const auto res = (*board)->export_pdf(opt);
            BackendResult<QByteArray> mapped = res.error.has_error
                ? BackendResult<QByteArray>::err(mapError(res.error))
                : BackendResult<QByteArray>::ok(QByteArray(
                      reinterpret_cast<const char *>(res.value.data()),
                      static_cast<qsizetype>(res.value.size())));
            if (target) {
                QMetaObject::invokeMethod(
                    target, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                        cbFn(std::move(mapped));
                    },
                    Qt::QueuedConnection);
            }
        });
    }

    void resolveAsset(const QString &storageId,
                      const QString &size,
                      std::function<void(BackendResult<QString>)> cbFn) override {
        if (!m_workerPool || !m_board) {
            cbFn(BackendResult<QString>::err(
                BackendError{ErrorKind::Unavailable, QStringLiteral("asset unavailable"), 0}));
            return;
        }
        auto board = m_board;
        QPointer<QObject> target = m_callbackTarget;
        m_workerPool->start([board, target, storageId, size, cbFn = std::move(cbFn)]() mutable {
            cb::CppBoardImageSize cppSize = cb::CppBoardImageSize::Screen;
            if (size == QLatin1String("card")) {
                cppSize = cb::CppBoardImageSize::Card;
            } else if (size == QLatin1String("original")) {
                cppSize = cb::CppBoardImageSize::Original;
            }
            const auto res = (*board)->resolve_asset(storageId.toStdString(), cppSize);
            auto mapped = res.error.has_error
                ? BackendResult<QString>::err(mapError(res.error))
                : BackendResult<QString>::ok(toQString(res.value));
            if (target) {
                QMetaObject::invokeMethod(
                    target, [cbFn = std::move(cbFn), mapped = std::move(mapped)]() mutable {
                        cbFn(std::move(mapped));
                    },
                    Qt::QueuedConnection);
            }
        });
    }

    void park() override {
        if (m_board) {
            (void)(*m_board)->park();
        }
    }

    BackendResult<Unit> discardLocalEdits() override {
        const auto res = (*m_board)->discard_local_edits();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> reloadSaved() override {
        const auto res = (*m_board)->reload_saved();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> retry() override {
        const auto res = (*m_board)->retry();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> closeWindow() override {
        const auto res = (*m_board)->close();
        return res.error.has_error ? BackendResult<Unit>::err(mapError(res.error))
                                   : BackendResult<Unit>::ok(Unit{});
    }

private:
    std::shared_ptr<void> m_clientKeepAlive;
    std::shared_ptr<rust::Box<cb::CppBoardSession>> m_board;
    QPointer<QObject> m_callbackTarget;
    QThreadPool *m_workerPool = nullptr;
};

} // namespace

void LiveAlkemioBackend::openWhiteboard(
    const QString &id,
    const QString &intent,
    const QString &userName,
    const QString &userColor,
    std::function<void(BackendResult<std::shared_ptr<BoardSessionBridge>>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<std::shared_ptr<BoardSessionBridge>>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    const cb::CppDocumentIntent cppIntent =
        (intent == QLatin1String("edit")) ? cb::CppDocumentIntent::Edit : cb::CppDocumentIntent::View;
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([this, inst, self, id, cppIntent, userName, userColor, cbFn = std::move(cbFn)]() mutable {
        cb::CppCollabIdentity identity{};
        identity.name = userName.toStdString();
        identity.color = userColor.toStdString();
        auto res = inst->client->open_whiteboard_with_identity(
            id.toStdString(), cppIntent, std::move(identity));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<std::shared_ptr<BoardSessionBridge>>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        auto handle = std::make_shared<LiveBoardSessionBridge>(
            inst, std::move(res.board), self.data(), &m_workerPool);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), handle = std::move(handle)]() mutable {
                cbFn(BackendResult<std::shared_ptr<BoardSessionBridge>>::ok(std::move(handle)));
            },
            Qt::QueuedConnection);
    });
}

// ============================================================================
// WP-M7: Spaces Lens, on-demand RoomInterest, comment deep-link & Collabora WOPI
// ============================================================================

void LiveAlkemioBackend::acquireRoomInterest(const QString &roomId,
                                             RoomKind kind,
                                             std::function<void(BackendResult<quint64>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<quint64>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    const cb::CppRoomKind cppKind = toCppRoomKind(kind);
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, cppKind, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->acquire_room_interest(roomId.toStdString(), cppKind);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<quint64>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const quint64 leaseId = static_cast<quint64>(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), leaseId]() { cbFn(BackendResult<quint64>::ok(leaseId)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::releaseRoomInterest(quint64 leaseId,
                                             std::function<void(BackendResult<Unit>)> cbFn) {
    if (leaseId == 0) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, leaseId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->release_room_interest(static_cast<std::uint64_t>(leaseId));
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::fetchRoomMessageContext(
    const QString &roomId,
    const QString &eventId,
    int limit,
    std::function<void(BackendResult<RoomMessageContextPageDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<RoomMessageContextPageDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, eventId, limit, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->fetch_room_message_context(
            roomId.toStdString(), eventId.toStdString(), static_cast<std::uint32_t>(qMax(1, limit)));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self,
                [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<RoomMessageContextPageDto>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        RoomMessageContextPageDto page;
        page.targetEventFound = res.target_event_found;
        page.startToken = toQString(res.start_token);
        page.endToken = toQString(res.end_token);
        page.items.reserve(static_cast<qsizetype>(res.items.size()));
        for (const auto &it : res.items) {
            page.items.append(mapTimelineItem(it));
        }
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), page = std::move(page)]() mutable {
                cbFn(BackendResult<RoomMessageContextPageDto>::ok(std::move(page)));
            },
            Qt::QueuedConnection);
    });
}

QString LiveAlkemioBackend::cachedSpacesJson() const {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        return QStringLiteral("[]");
    }
    const auto res = inst->client->cached_spaces_json();
    if (res.error.has_error || res.value.empty()) {
        return QStringLiteral("[]");
    }
    return toQString(res.value);
}

void LiveAlkemioBackend::listMySpacesJson(std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_my_spaces_json();
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::getSpaceDetailJson(const QString &spaceId,
                                            std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_space_detail_json(spaceId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listSpacePostsJson(const QString &spaceId,
                                            const QString &stageId,
                                            const QStringList &kinds,
                                            const QString &order,
                                            int first,
                                            const QString &after,
                                            std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start(
        [self, inst, spaceId, stageId, kinds, order, first, after, cbFn = std::move(cbFn)]() mutable {
            std::vector<rust::String> rustKinds;
            rustKinds.reserve(static_cast<std::size_t>(kinds.size()));
            for (const auto &k : kinds) {
                rustKinds.emplace_back(k.toStdString());
            }
            const rust::Slice<const rust::String> kindsSlice(rustKinds.data(), rustKinds.size());
            const auto res = inst->client->list_space_posts_json(
                spaceId.toStdString(),
                stageId.toStdString(),
                kindsSlice,
                order.toStdString(),
                static_cast<std::uint32_t>(qMax(1, first)),
                after.toStdString());
            if (res.error.has_error) {
                const auto err = mapError(res.error);
                QMetaObject::invokeMethod(
                    self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                    Qt::QueuedConnection);
                return;
            }
            const QString json = toQString(res.value);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
                Qt::QueuedConnection);
        });
}

void LiveAlkemioBackend::getPostDetailJson(const QString &postId,
                                           std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, postId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_post_detail_json(postId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listPostResponsesJson(const QString &postId,
                                               bool mineOnly,
                                               const QString &order,
                                               int first,
                                               const QString &after,
                                               std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start(
        [self, inst, postId, mineOnly, order, first, after, cbFn = std::move(cbFn)]() mutable {
            const auto res = inst->client->list_post_responses_json(
                postId.toStdString(),
                mineOnly,
                order.toStdString(),
                static_cast<std::uint32_t>(qMax(1, first)),
                after.toStdString());
            if (res.error.has_error) {
                const auto err = mapError(res.error);
                QMetaObject::invokeMethod(
                    self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                    Qt::QueuedConnection);
                return;
            }
            const QString json = toQString(res.value);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
                Qt::QueuedConnection);
        });
}

void LiveAlkemioBackend::votePollJson(const QString &postId,
                                      const QStringList &optionIds,
                                      std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, postId, optionIds, cbFn = std::move(cbFn)]() mutable {
        std::vector<rust::String> rustIds;
        rustIds.reserve(static_cast<std::size_t>(optionIds.size()));
        for (const auto &opt : optionIds) {
            rustIds.emplace_back(opt.toStdString());
        }
        const rust::Slice<const rust::String> slice(rustIds.data(), rustIds.size());
        const auto res = inst->client->vote_poll_json(postId.toStdString(), slice);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listSpaceActivityJson(const QString &spaceId,
                                               bool mineOnly,
                                               int first,
                                               const QString &after,
                                               std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, mineOnly, first, after, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_space_activity_json(
            spaceId.toStdString(),
            mineOnly,
            static_cast<std::uint32_t>(qMax(1, first)),
            after.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listSpaceMembersJson(const QString &spaceId,
                                              const QString &terms,
                                              int first,
                                              const QString &after,
                                              std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, terms, first, after, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_space_members_json(
            spaceId.toStdString(),
            terms.toStdString(),
            static_cast<std::uint32_t>(qMax(1, first)),
            after.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::joinSpace(const QString &spaceId,
                                   std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->join_space(spaceId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::respondToMembershipRequest(
    const QString &requestId,
    const QString &event,
    std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, requestId, event, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->respond_to_membership_request(
            requestId.toStdString(), event.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::pinSpace(const QString &spaceId,
                                  bool pinned,
                                  std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, pinned, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->pin_space(spaceId.toStdString(), pinned);
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::recordRecentWorkItemJson(
    const QString &itemJson,
    std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, itemJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->record_recent_work_item_json(itemJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listContinueWorkingJson(
    int limit,
    std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, limit, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_continue_working_json(static_cast<std::uint32_t>(qMax(1, limit)));
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::getSpaceLensStateJson(
    const QString &spaceId,
    std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_space_lens_state_json(spaceId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setSpaceLensStateJson(
    const QString &stateJson,
    std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, stateJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_space_lens_state_json(stateJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::openWopiDocument(
    const QString &documentId,
    std::function<void(BackendResult<WopiDocumentSessionDto>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<WopiDocumentSessionDto>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, documentId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->open_wopi_document(documentId.toStdString());
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self,
                [cbFn = std::move(cbFn), err]() {
                    cbFn(BackendResult<WopiDocumentSessionDto>::err(err));
                },
                Qt::QueuedConnection);
            return;
        }
        WopiDocumentSessionDto dto;
        dto.documentId = toQString(res.session.document_id);
        dto.docType = toQString(res.session.doc_type);
        dto.title = toQString(res.session.title);
        dto.editorUrl = toQString(res.session.editor_url);
        dto.token = toQString(res.session.token);
        dto.expiresAt = toQString(res.session.expires_at);
        dto.expiresAtMs = res.session.expires_at_ms;
        dto.editDeniedReason = toQString(res.session.edit_denied_reason);
        dto.canEdit = res.session.can_edit;
        QMetaObject::invokeMethod(
            self,
            [cbFn = std::move(cbFn), dto = std::move(dto)]() mutable {
                cbFn(BackendResult<WopiDocumentSessionDto>::ok(std::move(dto)));
            },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setRoomInterestSlot(const QString &slot,
                                             const QString &roomId,
                                             RoomKind kind,
                                             std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    const cb::CppRoomKind cppKind = toCppRoomKind(kind);
    QPointer<LiveAlkemioBackend> self(this);
    m_roomInterestPool.start([self, inst, slot, roomId, cppKind, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_room_interest_slot(
            slot.toStdString(), roomId.toStdString(), cppKind);
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::clearAllRoomInterestSlots(std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_roomInterestPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->clear_all_room_interest_slots();
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::resolveAlkemioLinkJson(const QString &url,
                                                std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, url, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->resolve_alkemio_link_json(url.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::resolveDocumentTargetJson(const QString &documentId,
                                                   std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, documentId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->resolve_document_target_json(documentId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::fetchDocumentPdfJson(const QString &documentId,
                                              std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, documentId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->fetch_document_pdf_json(documentId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::reloadDocumentPdfJson(const QString &documentId,
                                               std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, documentId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->reload_document_pdf_json(documentId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::evictSpaceLocalState(const QString &spaceId,
                                              const QStringList &spaceRoomIds,
                                              std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_roomInterestPool.start([self, inst, spaceId, spaceRoomIds, cbFn = std::move(cbFn)]() mutable {
        std::vector<rust::String> rooms;
        rooms.reserve(static_cast<std::size_t>(spaceRoomIds.size()));
        for (const QString &rid : spaceRoomIds) {
            const QString t = rid.trimmed();
            if (!t.isEmpty()) {
                rooms.emplace_back(t.toStdString());
            }
        }
        const auto res = inst->client->evict_space_local_state(
            spaceId.toStdString(),
            rust::Slice<const rust::String>(rooms.data(), rooms.size()));
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

// ---- WP-M7-2: Spaces Phase 2 — Contribute, React, Watch, Search, Apply, Forum & Live Updates ----

void LiveAlkemioBackend::savePostDraftJson(const QString &draftJson,
                                           std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, draftJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->save_post_draft_json(draftJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listPostDraftsJson(const QString &spaceId,
                                            std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::ok(QStringLiteral("[]")));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_post_drafts_json(spaceId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::deletePostDraft(const QString &draftId,
                                         std::function<void(BackendResult<bool>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<bool>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, draftId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->delete_post_draft(draftId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<bool>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const bool deleted = res.value;
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), deleted]() { cbFn(BackendResult<bool>::ok(deleted)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::publishPostDraftJson(const QString &draftId,
                                              std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, draftId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->publish_post_draft_json(draftId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::createStandaloneDocumentJson(const QString &reqJson,
                                                      std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, reqJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->create_standalone_document_json(reqJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::updatePostJson(const QString &reqJson,
                                        std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, reqJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->update_post_json(reqJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::deletePost(const QString &postId,
                                    std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, postId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->delete_post(postId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString deletedId = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), deletedId]() { cbFn(BackendResult<QString>::ok(deletedId)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setPostStatusJson(const QString &postId,
                                           const QString &event,
                                           int notifyMode,
                                           std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, postId, event, notifyMode, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_post_status_json(
            postId.toStdString(), event.toStdString(), notifyMode);
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::reactToPostJson(const QString &postId,
                                         const QString &emoji,
                                         std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, postId, emoji, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->react_to_post_json(postId.toStdString(), emoji.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::searchAlkemioJson(const QString &queryJson,
                                           std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, queryJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->search_alkemio_json(queryJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::applyToSpaceJson(const QString &spaceId,
                                          const QString &answersJson,
                                          std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, answersJson, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->apply_to_space_json(
            spaceId.toStdString(), answersJson.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::markActivityItemOpened(const QString &notificationId,
                                                bool opened,
                                                std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, notificationId, opened, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->mark_activity_item_opened(notificationId.toStdString(), opened);
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listOpenedActivityItemIdsJson(std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::ok(QStringLiteral("[]")));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_opened_activity_item_ids_json();
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::getPlatformForumJson(std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::ok(QStringLiteral("null")));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->get_platform_forum_json();
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setRoomWatched(const QString &roomId,
                                        const QString &spaceId,
                                        RoomKind kind,
                                        const QString &title,
                                        bool watched,
                                        std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::err(
            BackendError{ErrorKind::Unauthenticated, QStringLiteral("not signed in"), 0}));
        return;
    }
    const cb::CppRoomKind cppKind = toCppRoomKind(kind);
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, spaceId, cppKind, title, watched, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_room_watched(
            roomId.toStdString(), spaceId.toStdString(), cppKind, title.toStdString(), watched);
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::isRoomWatched(const QString &roomId,
                                       std::function<void(BackendResult<bool>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<bool>::ok(false));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, roomId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->is_room_watched(roomId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<bool>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const bool watched = res.value;
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), watched]() { cbFn(BackendResult<bool>::ok(watched)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::listWatchedSpaceRoomsJson(const QString &spaceId,
                                                   std::function<void(BackendResult<QString>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<QString>::ok(QStringLiteral("[]")));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_workerPool.start([self, inst, spaceId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->list_watched_space_rooms_json(spaceId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<QString>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        const QString json = toQString(res.value);
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn), json]() { cbFn(BackendResult<QString>::ok(json)); },
            Qt::QueuedConnection);
    });
}

void LiveAlkemioBackend::setLiveContext(const QString &spaceId,
                                        const QString &postId,
                                        const QString &forumId,
                                        std::function<void(BackendResult<Unit>)> cbFn) {
    std::shared_ptr<ClientInstance> inst;
    {
        QMutexLocker locker(&m_clientMutex);
        inst = m_client;
    }
    if (!inst) {
        cbFn(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    QPointer<LiveAlkemioBackend> self(this);
    m_roomInterestPool.start([self, inst, spaceId, postId, forumId, cbFn = std::move(cbFn)]() mutable {
        const auto res = inst->client->set_live_context(
            spaceId.toStdString(), postId.toStdString(), forumId.toStdString());
        if (!self) {
            return;
        }
        if (res.error.has_error) {
            const auto err = mapError(res.error);
            QMetaObject::invokeMethod(
                self, [cbFn = std::move(cbFn), err]() { cbFn(BackendResult<Unit>::err(err)); },
                Qt::QueuedConnection);
            return;
        }
        QMetaObject::invokeMethod(
            self, [cbFn = std::move(cbFn)]() { cbFn(BackendResult<Unit>::ok(Unit{})); },
            Qt::QueuedConnection);
    });
}

} // namespace alkemio::bridge

#endif // ALKEMIO_HAS_CPP_BRIDGE
