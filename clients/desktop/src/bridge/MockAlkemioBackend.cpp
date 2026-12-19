#include "bridge/MockAlkemioBackend.h"

#include <QDateTime>
#include <QUuid>

namespace alkemio::bridge {

MockAlkemioBackend::MockAlkemioBackend(bool startAuthenticated, QObject *parent)
    : AlkemioBackend(parent), m_authenticated(startAuthenticated) {
    seedDemoData();
}

void MockAlkemioBackend::seedDemoData() {
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    const qint64 min = 60'000;
    const qint64 hr = 3'600'000;

    m_rooms = {
        RoomSummaryDto{
            .id = QStringLiteral("room-maya"),
            .kind = RoomKind::Direct,
            .title = QStringLiteral("Maya Lin"),
            .topic = QStringLiteral("Product Design"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("ML"),
            .avatarColorIndex = 1,
            .unreadCount = 2,
            .highlightCount = 0,
            .lastMessageId = QStringLiteral("msg-maya-3"),
            .lastMessagePreview = QStringLiteral("The new Linux & Windows tokens match macOS 1:1."),
            .lastMessageTsMs = now - 2 * min,
            .typingActorIds = {},
            .isPinned = true,
            .isMuted = false,
            .isArchived = false,
            .isMarkedUnread = false,
            .draftText = QString(),
            .directPeerId = QStringLiteral("actor-maya"),
            .peerPresence = PresenceState::Online,
            .isAiAssistant = false,
            .activeCallId = QString(),
            .activeCallParticipants = {},
            .canEditInfo = false,
            .canInvite = false,
            .canKickBan = false,
            .canManageRoles = false,
        },
        RoomSummaryDto{
            .id = QStringLiteral("room-core-team"),
            .kind = RoomKind::Group,
            .title = QStringLiteral("Product Design & Launch"),
            .topic = QStringLiteral("Alkemio Clarity cross-platform design & rollout"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("PD"),
            .avatarColorIndex = 3,
            .unreadCount = 4,
            .highlightCount = 1,
            .lastMessageId = QStringLiteral("msg-core-4"),
            .lastMessagePreview = QStringLiteral("Liam: Uploaded Q4 architecture notes"),
            .lastMessageTsMs = now - 14 * min,
            .typingActorIds = {},
            .isPinned = true,
            .isMuted = false,
            .isArchived = false,
            .isMarkedUnread = false,
            .draftText = QStringLiteral("Looks great, let's ship it"),
            .directPeerId = QString(),
            .peerPresence = PresenceState::Offline,
            .isAiAssistant = false,
            .activeCallId = QStringLiteral("call-core-1"),
            .activeCallParticipants = {QStringLiteral("Maya Lin"), QStringLiteral("Liam Patel")},
            .canEditInfo = true,
            .canInvite = true,
            .canKickBan = true,
            .canManageRoles = true,
        },
        RoomSummaryDto{
            .id = QStringLiteral("room-ai"),
            .kind = RoomKind::Direct,
            .title = QStringLiteral("Alkemio Assistant"),
            .topic = QString(),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("AA"),
            .avatarColorIndex = 5,
            .unreadCount = 0,
            .highlightCount = 0,
            .lastMessageId = QStringLiteral("msg-ai-1"),
            .lastMessagePreview = QStringLiteral("Summary ready for Climate Lab policy draft."),
            .lastMessageTsMs = now - hr,
            .typingActorIds = {},
            .isPinned = false,
            .isMuted = false,
            .isArchived = false,
            .isMarkedUnread = false,
            .draftText = QString(),
            .directPeerId = QStringLiteral("actor-ai"),
            .peerPresence = PresenceState::Online,
            .isAiAssistant = true,
            .activeCallId = QString(),
            .activeCallParticipants = {},
            .canEditInfo = false,
            .canInvite = false,
            .canKickBan = false,
            .canManageRoles = false,
        },
        RoomSummaryDto{
            .id = QStringLiteral("room-muted"),
            .kind = RoomKind::Group,
            .title = QStringLiteral("Release Announcements"),
            .topic = QStringLiteral("Changelog updates"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("RA"),
            .avatarColorIndex = 6,
            .unreadCount = 7,
            .highlightCount = 0,
            .lastMessageId = QStringLiteral("msg-muted-1"),
            .lastMessagePreview = QStringLiteral("v0.9.4 deployed to acceptance."),
            .lastMessageTsMs = now - 3 * hr,
            .typingActorIds = {},
            .isPinned = false,
            .isMuted = true,
            .isArchived = false,
            .isMarkedUnread = false,
            .draftText = QString(),
            .directPeerId = QString(),
            .peerPresence = PresenceState::Offline,
            .isAiAssistant = false,
            .activeCallId = QString(),
            .activeCallParticipants = {},
            .canEditInfo = false,
            .canInvite = false,
            .canKickBan = false,
            .canManageRoles = false,
        },
    };

    m_timelines.insert(
        QStringLiteral("room-maya"),
        {
            TimelineItemDto{
                .id = QStringLiteral("msg-maya-1"),
                .roomId = QStringLiteral("room-maya"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 12 * min,
                .bodyPlain = QStringLiteral("Morning! Did the Qt 6.8 offscreen test render with MultiEffect?"),
                .reactions = {
                    ReactionGroupDto{QStringLiteral("👍"), 2, true, QStringLiteral("rx-1"), {QStringLiteral("You"), QStringLiteral("Maya Lin")}},
                },
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-maya-2"),
                .roomId = QStringLiteral("room-maya"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 8 * min,
                .bodyPlain = QStringLiteral("Yes! Crisp 1px device-pixel hairlines and solid Clarity tokens across Light and Dark."),
                .isEdited = true,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-maya-3"),
                .roomId = QStringLiteral("room-maya"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 2 * min,
                .bodyPlain = QStringLiteral("The new Linux & Windows tokens match macOS 1:1."),
                .reactions = {
                    ReactionGroupDto{QStringLiteral("🎉"), 3, false, QString(), {QStringLiteral("Maya Lin"), QStringLiteral("Liam Patel"), QStringLiteral("Noah Kim")}},
                    ReactionGroupDto{QStringLiteral("🔥"), 1, true, QStringLiteral("rx-2"), {QStringLiteral("You")}},
                },
            },
        });

    m_timelines.insert(
        QStringLiteral("room-core-team"),
        {
            TimelineItemDto{
                .id = QStringLiteral("msg-core-1"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 35 * min,
                .bodyPlain = QStringLiteral("Here is the latest architecture overview and walkthrough clip."),
                .mediaMimeType = QStringLiteral("application/pdf"),
                .mediaFilename = QStringLiteral("Q4-Design-Architecture.pdf"),
                .mediaKind = QStringLiteral("file"),
                .mediaSizeBytes = 1'258'291,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-core-2"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 34 * min,
                .bodyPlain = QString(),
                .mediaMimeType = QStringLiteral("video/mp4"),
                .mediaFilename = QStringLiteral("clarity-qt-walkthrough.mp4"),
                .mediaKind = QStringLiteral("video"),
                .mediaPreviewSource = QStringLiteral("qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"),
                .mediaWidth = 1280,
                .mediaHeight = 720,
                .mediaSizeBytes = 6'420'000,
                .mediaDurationMs = 94'000,
                .threadReplyCount = 3,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-core-3"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 20 * min,
                .bodyPlain = QString(),
                .mediaMimeType = QStringLiteral("audio/ogg; codecs=opus"),
                .mediaFilename = QStringLiteral("voice-note.ogg"),
                .mediaKind = QStringLiteral("audio"),
                .mediaSizeBytes = 184'320,
                .mediaDurationMs = 154'000,
                .isVoiceNote = true,
                .reactions = {
                    ReactionGroupDto{QStringLiteral("👍"), 2, true, QStringLiteral("rx-c1"), {QStringLiteral("You"), QStringLiteral("Liam Patel")}},
                },
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-core-4"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 14 * min,
                .bodyPlain = QStringLiteral("Checked the brand mark rendering at 125% and 150% fractional scaling."),
                .mediaMimeType = QStringLiteral("image/png"),
                .mediaFilename = QStringLiteral("alkemio-mark.png"),
                .mediaKind = QStringLiteral("image"),
                .mediaPreviewSource = QStringLiteral("qrc:/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"),
                .mediaWidth = 512,
                .mediaHeight = 512,
                .mediaSizeBytes = 42'100,
            },
        });

    m_members.insert(
        QStringLiteral("room-core-team"),
        {
            RoomMemberDto{QStringLiteral("actor-self"), QStringLiteral("Alex Mercer"), QString(), QStringLiteral("AM"), 0, MemberRole::Admin, PresenceState::Online},
            RoomMemberDto{QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), QString(), QStringLiteral("ML"), 1, MemberRole::Moderator, PresenceState::Online},
            RoomMemberDto{QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), QString(), QStringLiteral("LP"), 2, MemberRole::Member, PresenceState::Unavailable},
            RoomMemberDto{QStringLiteral("actor-noah"), QStringLiteral("Noah Kim"), QString(), QStringLiteral("NK"), 4, MemberRole::Member, PresenceState::Offline},
        });
}

void MockAlkemioBackend::restoreSession(std::function<void(BackendResult<bool>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<bool>::err(err));
        return;
    }
    cb(BackendResult<bool>::ok(m_authenticated));
    if (m_authenticated) {
        emit syncStatusChanged(SyncStatusDto{SyncStatusKind::Syncing, 0});
        emit roomsUpdated(m_rooms);
    }
}

void MockAlkemioBackend::beginLogin(const QString &serverUrl,
                                    std::function<void(BackendResult<LoginRequestDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<LoginRequestDto>::err(err));
        return;
    }
    m_loginInFlight = true;
    m_pendingState = QUuid::createUuid().toString(QUuid::WithoutBraces);
    LoginRequestDto req{
        .authorizeUrl = QStringLiteral("%1/oauth2/auth?state=%2").arg(serverUrl, m_pendingState),
        .state = m_pendingState,
        .deviceId = QStringLiteral("DESKTOP-MOCK"),
    };
    cb(BackendResult<LoginRequestDto>::ok(std::move(req)));
}

void MockAlkemioBackend::cancelLogin() {
    m_loginInFlight = false;
    m_pendingState.clear();
}

void MockAlkemioBackend::completeLogin(const QString & /*code*/,
                                       const QString &state,
                                       std::function<void(BackendResult<Unit>)> cb) {
    if (!m_loginInFlight || state != m_pendingState) {
        cb(BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("state mismatch"), 0}));
        return;
    }
    m_loginInFlight = false;
    m_pendingState.clear();
    m_authenticated = true;
    emit sessionChanged(true);
    emit syncStatusChanged(SyncStatusDto{SyncStatusKind::Syncing, 0});
    emit roomsUpdated(m_rooms);
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::logout(std::function<void(BackendResult<Unit>)> cb) {
    m_authenticated = false;
    emit sessionChanged(false);
    emit syncStatusChanged(SyncStatusDto{SyncStatusKind::Idle, 0});
    cb(BackendResult<Unit>::ok(Unit{}));
}

QVector<TimelineItemDto> MockAlkemioBackend::cachedTimeline(const QString &roomId) const {
    return m_timelines.value(roomId);
}

QVector<RoomMemberDto> MockAlkemioBackend::cachedMembers(const QString &roomId) const {
    return m_members.value(roomId);
}

void MockAlkemioBackend::sendTextMessage(const QString &roomId,
                                         const QString &plainText,
                                         const QString &replyToId,
                                         std::function<void(BackendResult<TimelineItemDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<TimelineItemDto>::err(err));
        return;
    }
    if (plainText.trimmed().isEmpty()) {
        cb(BackendResult<TimelineItemDto>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("empty message"), 0}));
        return;
    }
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    TimelineItemDto item{
        .id = QStringLiteral("msg-local-%1").arg(++m_nextMsgSeq),
        .roomId = roomId,
        .senderId = QStringLiteral("actor-self"),
        .senderName = QStringLiteral("Alex Mercer"),
        .senderAvatarMonogram = QStringLiteral("AM"),
        .senderAvatarColorIndex = 0,
        .isSelf = true,
        .timestampMs = now,
        .bodyPlain = plainText,
        .replyToId = replyToId,
        .sendState = SendState::Sent,
    };
    m_timelines[roomId].append(item);
    for (auto &room : m_rooms) {
        if (room.id == roomId) {
            room.lastMessageId = item.id;
            room.lastMessagePreview = plainText;
            room.lastMessageTsMs = now;
            break;
        }
    }
    emit timelineUpdated(roomId);
    emit roomsUpdated(m_rooms);
    cb(BackendResult<TimelineItemDto>::ok(item));
}

void MockAlkemioBackend::toggleReaction(const QString &roomId,
                                        const QString &messageId,
                                        const QString &emojiKey,
                                        std::function<void(BackendResult<Unit>)> cb) {
    auto &items = m_timelines[roomId];
    for (auto &item : items) {
        if (item.id != messageId) {
            continue;
        }
        bool found = false;
        for (int i = 0; i < item.reactions.size(); ++i) {
            if (item.reactions[i].key == emojiKey) {
                found = true;
                if (item.reactions[i].reactedByMe) {
                    item.reactions[i].reactedByMe = false;
                    if (item.reactions[i].count <= 1) {
                        item.reactions.removeAt(i);
                    } else {
                        item.reactions[i].count -= 1;
                    }
                } else {
                    item.reactions[i].reactedByMe = true;
                    item.reactions[i].count += 1;
                }
                break;
            }
        }
        if (!found) {
            item.reactions.append(ReactionGroupDto{emojiKey, 1, true, QStringLiteral("rx-local"), {QStringLiteral("You")}});
        }
        emit timelineUpdated(roomId);
        cb(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    cb(BackendResult<Unit>::err(BackendError{ErrorKind::NotFound, QStringLiteral("message not found"), 0}));
}

void MockAlkemioBackend::fetchOlderHistory(const QString &roomId,
                                           std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) {
    auto &items = m_timelines[roomId];
    const qint64 oldestTs = items.isEmpty() ? QDateTime::currentMSecsSinceEpoch() : items.first().timestampMs;
    QVector<TimelineItemDto> older = {
        TimelineItemDto{
            .id = QStringLiteral("msg-older-%1").arg(++m_nextMsgSeq),
            .roomId = roomId,
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .senderAvatarMonogram = QStringLiteral("ML"),
            .senderAvatarColorIndex = 1,
            .isSelf = false,
            .timestampMs = oldestTs - 600'000,
            .bodyPlain = QStringLiteral("Earlier context message loaded without scroll jump."),
        },
    };
    QVector<TimelineItemDto> merged = older;
    merged.append(items);
    items = std::move(merged);
    cb(BackendResult<QVector<TimelineItemDto>>::ok(older));
}

void MockAlkemioBackend::markRoomRead(const QString &roomId,
                                      std::function<void(BackendResult<Unit>)> cb) {
    for (auto &room : m_rooms) {
        if (room.id == roomId) {
            room.unreadCount = 0;
            room.highlightCount = 0;
            room.isMarkedUnread = false;
            emit roomsUpdated(m_rooms);
            break;
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::setRoomMuted(const QString &roomId,
                                      bool muted,
                                      std::function<void(BackendResult<Unit>)> cb) {
    for (auto &room : m_rooms) {
        if (room.id == roomId) {
            room.isMuted = muted;
            emit roomsUpdated(m_rooms);
            break;
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::setRoomPinned(const QString &roomId,
                                       bool pinned,
                                       std::function<void(BackendResult<Unit>)> cb) {
    for (auto &room : m_rooms) {
        if (room.id == roomId) {
            room.isPinned = pinned;
            emit roomsUpdated(m_rooms);
            break;
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::openOrCreateDirect(const QString &peerActorId,
                                            std::function<void(BackendResult<QString>)> cb) {
    for (auto &room : m_rooms) {
        if (room.kind == RoomKind::Direct && room.directPeerId == peerActorId) {
            room.isArchived = false;
            emit roomsUpdated(m_rooms);
            cb(BackendResult<QString>::ok(room.id));
            return;
        }
    }
    const QString newId = QStringLiteral("room-direct-%1").arg(++m_nextMsgSeq);
    m_rooms.append(RoomSummaryDto{
        .id = newId,
        .kind = RoomKind::Direct,
        .title = QStringLiteral("New Contact"),
        .avatarMonogram = QStringLiteral("NC"),
        .avatarColorIndex = 4,
        .directPeerId = peerActorId,
    });
    emit roomsUpdated(m_rooms);
    cb(BackendResult<QString>::ok(newId));
}

void MockAlkemioBackend::fetchMediaPath(const QString &mxcUri,
                                        std::function<void(BackendResult<QString>)> cb) {
    if (m_mediaPaths.contains(mxcUri)) {
        cb(BackendResult<QString>::ok(m_mediaPaths.value(mxcUri)));
        return;
    }
    cb(BackendResult<QString>::err(BackendError{ErrorKind::NotFound, QStringLiteral("media not cached"), 0}));
}

} // namespace alkemio::bridge
