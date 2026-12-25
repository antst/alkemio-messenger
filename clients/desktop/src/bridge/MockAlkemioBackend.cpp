#include "bridge/MockAlkemioBackend.h"
#include "board/AkdlDecoder.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QTimeZone>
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
            .folderIds = {QStringLiteral("folder-launch")},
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
            .folderIds = {QStringLiteral("folder-launch"), QStringLiteral("folder-clients")},
            .canEditInfo = true,
            .canInvite = true,
            .canKickBan = true,
            .canManageRoles = true,
        },
        RoomSummaryDto{
            .id = QStringLiteral("room-sofia"),
            .kind = RoomKind::Direct,
            .title = QStringLiteral("Sofia Morales"),
            .topic = QStringLiteral("Community Operations"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("SM"),
            .avatarColorIndex = 4,
            .unreadCount = 0,
            .highlightCount = 0,
            .lastMessageId = QStringLiteral("msg-sofia-1"),
            .lastMessagePreview = QStringLiteral("Sharing the Berlin workshop schedule now."),
            .lastMessageTsMs = now - 22 * min,
            .typingActorIds = {QStringLiteral("actor-sofia")},
            .typingNames = {QStringLiteral("Sofia")},
            .isPinned = true,
            .isMuted = false,
            .isArchived = false,
            .isMarkedUnread = false,
            .draftText = QString(),
            .directPeerId = QStringLiteral("actor-sofia"),
            .peerPresence = PresenceState::Online,
            .isAiAssistant = false,
            .activeCallId = QString(),
            .activeCallParticipants = {},
            .folderIds = {QStringLiteral("folder-clients")},
            .canEditInfo = false,
            .canInvite = false,
            .canKickBan = false,
            .canManageRoles = false,
        },
        RoomSummaryDto{
            .id = QStringLiteral("room-climate"),
            .kind = RoomKind::Group,
            .title = QStringLiteral("Climate Lab Rollout"),
            .topic = QStringLiteral("Launch readiness & partner onboarding"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("CL"),
            .avatarColorIndex = 2,
            .unreadCount = 0,
            .highlightCount = 0,
            .lastMessageId = QStringLiteral("msg-climate-1"),
            .lastMessagePreview = QStringLiteral("Noah: Ready for final partner sign-off."),
            .lastMessageTsMs = now - 42 * min,
            .typingActorIds = {},
            .typingNames = {},
            .isPinned = false,
            .isMuted = false,
            .isArchived = false,
            .isMarkedUnread = true,
            .draftText = QStringLiteral("Let's finalize the rollout checklist"),
            .directPeerId = QString(),
            .peerPresence = PresenceState::Offline,
            .isAiAssistant = false,
            .activeCallId = QString(),
            .activeCallParticipants = {},
            .folderIds = {QStringLiteral("folder-launch")},
            .canEditInfo = true,
            .canInvite = true,
            .canKickBan = false,
            .canManageRoles = false,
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
            .folderIds = {QStringLiteral("folder-launch")},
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
            .folderIds = {QStringLiteral("folder-launch")},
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
                .bodyPlain = QStringLiteral("Yes! Crisp 1px device-pixel hairlines, fluid full-width rows on 1800px wide displays, and unified Clarity tokens across Light and Dark on Linux, Windows, and macOS."),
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
                .timestampMs = now - 9 * min,
                .bodyPlain = QStringLiteral("Checked the Clarity layout card rendering at 125% and 150% fractional scaling."),
                .mediaMimeType = QStringLiteral("image/svg+xml"),
                .mediaFilename = QStringLiteral("clarity-preview-card.svg"),
                .mediaKind = QStringLiteral("image"),
                .mediaPreviewSource = QStringLiteral("qrc:/qt/qml/Alkemio/Clarity/resources/branding/clarity-preview-card.svg"),
                .mediaWidth = 640,
                .mediaHeight = 360,
                .mediaSizeBytes = 42'100,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-core-4b"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 7 * min,
                .bodyPlain = QStringLiteral("Verified opaque turn panel tokens across all four themes:\n```qml\ncolor: isSelf ? ClarityTokens.surfaceOwn : ClarityTokens.surfaceCanvas\n```"),
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-core-5"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 6 * min,
                .bodyPlain = QStringLiteral("> <Maya Lin> Let's finalize the Clarity layout card rendering across Linux Wayland, Windows 11, and macOS.\n\nAgreed — unified quote cards, group Read by, and folder drag-and-drop are ready across every desktop port!\n\nTurn spacing and soft own-turn panels now match macOS and iOS 1:1."),
                .displayBodyPlain = QStringLiteral("Agreed — unified quote cards, group Read by, and folder drag-and-drop are ready across every desktop port!\n\nTurn spacing and soft own-turn panels now match macOS and iOS 1:1."),
                .replyToId = QStringLiteral("msg-core-2"),
                .replyPreviewSender = QStringLiteral("Maya Lin"),
                .replyPreviewSnippet = QStringLiteral("Let's finalize the Clarity layout card rendering across Linux Wayland, Windows 11, and macOS."),
                .replyQuoteExcerpt = QStringLiteral("Let's finalize the Clarity layout card rendering across Linux Wayland, Windows 11, and macOS."),
            },
        });

    const QVector<MessageReaderDto> coreReaders = {
        MessageReaderDto{
            .actorId = QStringLiteral("actor-maya"),
            .displayName = QStringLiteral("Maya Lin"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("ML"),
            .avatarColorIndex = 1,
            .readAtMs = now - 2 * min,
        },
        MessageReaderDto{
            .actorId = QStringLiteral("actor-liam"),
            .displayName = QStringLiteral("Liam Patel"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("LP"),
            .avatarColorIndex = 2,
            .readAtMs = now - 4 * min,
        },
        MessageReaderDto{
            .actorId = QStringLiteral("actor-noah"),
            .displayName = QStringLiteral("Noah Kim"),
            .avatarMxc = QString(),
            .avatarMonogram = QStringLiteral("NK"),
            .avatarColorIndex = 4,
            .readAtMs = now - 5 * min,
        },
    };
    m_messageReaders.insert(QStringLiteral("msg-core-4"), coreReaders);
    m_messageReaders.insert(QStringLiteral("msg-core-5"), coreReaders);

    m_members.insert(
        QStringLiteral("room-core-team"),
        {
            RoomMemberDto{QStringLiteral("actor-self"), QStringLiteral("Alex Mercer"), QString(), QStringLiteral("AM"), 0, MemberRole::Admin, PresenceState::Online},
            RoomMemberDto{QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"), QString(), QStringLiteral("ML"), 1, MemberRole::Moderator, PresenceState::Online},
            RoomMemberDto{QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"), QString(), QStringLiteral("LP"), 2, MemberRole::Member, PresenceState::Unavailable},
            RoomMemberDto{QStringLiteral("actor-noah"), QStringLiteral("Noah Kim"), QString(), QStringLiteral("NK"), 4, MemberRole::Member, PresenceState::Offline},
        });

    m_customFolders = {
        ChatFolderSummaryDto{
            .id = QStringLiteral("folder-launch"),
            .kind = ChatFolderKind::Custom,
            .title = QStringLiteral("Launch"),
            .iconEmoji = QStringLiteral("🚀"),
            .position = 4,
            .isHidden = false,
            .showsUnreadCount = true,
        },
        ChatFolderSummaryDto{
            .id = QStringLiteral("folder-clients"),
            .kind = ChatFolderKind::Custom,
            .title = QStringLiteral("Clients"),
            .iconEmoji = QStringLiteral("🌍"),
            .position = 5,
            .isHidden = false,
            .showsUnreadCount = true,
        },
    };

    m_alkemioNotifications = {
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-1"),
            .category = QStringLiteral("Memo"),
            .kind = QStringLiteral("mention"),
            .title = QStringLiteral("Maya Lin · Climate Lab Policy Sprint"),
            .body = QStringLiteral("Can we include the 2026 desktop accessibility benchmarks before Friday's stakeholder review?"),
            .actorName = QStringLiteral("Maya Lin"),
            .actorAvatarMonogram = QStringLiteral("ML"),
            .actorAvatarColorIndex = 1,
            .isRead = false,
            .createdAtMs = now - 8 * min,
            .browserUrl = QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint"),
            .hasDocumentTarget = true,
            .documentId = QStringLiteral("doc-memo-policy"),
            .documentKind = QStringLiteral("memo"),
            .documentTitle = QStringLiteral("Climate Lab Policy Sprint"),
            .documentUrl = QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint"),
            .targetRoomId = QStringLiteral("room-post-callout-comments"),
            .targetMessageId = QStringLiteral("msg-callout-2"),
            .targetSpaceId = QStringLiteral("space-coastal"),
            .targetSpaceName = QStringLiteral("Coastal Resilience"),
            .targetPostId = QStringLiteral("post-coastal-callout"),
        },
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-2"),
            .category = QStringLiteral("Whiteboard"),
            .kind = QStringLiteral("post_published"),
            .title = QStringLiteral("Liam Patel · Circular Mobility System Map"),
            .body = QStringLiteral("Published a new whiteboard mapping urban mobility datasets and regional partner feedback."),
            .actorName = QStringLiteral("Liam Patel"),
            .actorAvatarMonogram = QStringLiteral("LP"),
            .actorAvatarColorIndex = 2,
            .isRead = false,
            .createdAtMs = now - 45 * min,
            .browserUrl = QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            .hasDocumentTarget = true,
            .documentId = QStringLiteral("doc-board-mobility"),
            .documentKind = QStringLiteral("whiteboard"),
            .documentTitle = QStringLiteral("Circular Mobility System Map"),
            .documentUrl = QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            .targetSpaceId = QStringLiteral("space-mobility"),
            .targetSpaceName = QStringLiteral("Circular Mobility"),
        },
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-3"),
            .category = QStringLiteral("space_member"),
            .kind = QStringLiteral("invitation_received"),
            .title = QStringLiteral("Sofia Morales invited you to Community Energy Grid"),
            .body = QStringLiteral("Join the working group coordinating municipal clean-energy microgrid pilots."),
            .actorName = QStringLiteral("Sofia Morales"),
            .actorAvatarMonogram = QStringLiteral("SM"),
            .actorAvatarColorIndex = 4,
            .isRead = false,
            .createdAtMs = now - 2 * hr,
            .browserUrl = QStringLiteral("https://alkem.io/community-energy-grid"),
            .targetSpaceId = QStringLiteral("space-energy"),
            .targetSpaceName = QStringLiteral("Community Energy Grid"),
            .targetRequestId = QStringLiteral("req-energy-invite"),
            .hasInvitationAction = true,
            .invitationRequestId = QStringLiteral("req-energy-invite"),
            .invitationSpaceId = QStringLiteral("space-energy"),
            .invitationAcceptEvent = QStringLiteral("ACCEPT"),
            .invitationRejectEvent = QStringLiteral("REJECT"),
            .briefingSection = QStringLiteral("needs_you"),
        },
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-4"),
            .category = QStringLiteral("Space"),
            .kind = QStringLiteral("SPACE_POST"),
            .title = QStringLiteral("Alkemio Clarity Design System milestone reached"),
            .body = QStringLiteral("Cross-platform design tokens, Activity master-detail guidelines, and desktop accessibility checks passed. Review the discussion notes in the Space hub."),
            .actorName = QStringLiteral("Noah Kim"),
            .actorAvatarMonogram = QStringLiteral("NK"),
            .actorAvatarColorIndex = 3,
            .isRead = true,
            .createdAtMs = now - 26 * hr,
            .browserUrl = QStringLiteral("https://alkem.io/alkemio/updates/clarity-milestone"),
            .targetSpaceId = QStringLiteral("space-coastal"),
            .targetSpaceName = QStringLiteral("Coastal Resilience"),
            .targetPostId = QStringLiteral("post-coastal-callout"),
        },
    };

    m_documents.insert(
        QStringLiteral("doc-memo-policy"),
        DocumentInfoDto{
            .found = true,
            .id = QStringLiteral("doc-memo-policy"),
            .kind = QStringLiteral("memo"),
            .title = QStringLiteral("Climate Lab Policy Sprint"),
            .url = QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint"),
            .previewUrl = QString(),
            .context = QStringLiteral("Climate Lab"),
            .can = DocumentCanDto{.read = true, .edit = true, .rename = true, .canDelete = true, .share = true, .sign = false},
            .updatedAt = QStringLiteral("2026-12-21T03:00:00Z"),
            .draftExpiresAt = QString(),
        });
    m_documents.insert(
        QStringLiteral("doc-board-mobility"),
        DocumentInfoDto{
            .found = true,
            .id = QStringLiteral("doc-board-mobility"),
            .kind = QStringLiteral("whiteboard"),
            .title = QStringLiteral("Circular Mobility System Map"),
            .url = QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map"),
            .previewUrl = QString(),
            .context = QStringLiteral("Circular Cities Hub"),
            .can = DocumentCanDto{.read = true, .edit = true, .rename = true, .canDelete = false, .share = true, .sign = false},
            .updatedAt = QStringLiteral("2026-12-21T02:15:00Z"),
            .draftExpiresAt = QString(),
        });

    m_actorProfiles.insert(
        QStringLiteral("actor-maya"),
        ActorProfileDto{
            .id = QStringLiteral("actor-maya"),
            .isSelf = false,
            .actorType = QStringLiteral("User"),
            .kind = ActorKind::User,
            .handle = QStringLiteral("mayalin"),
            .displayName = QStringLiteral("Maya Lin"),
            .tagline = QStringLiteral("Principal Product Designer · Alkemio Clarity"),
            .description = QStringLiteral("Leading cross-platform design systems, accessibility standards, and collaborative civic tooling across macOS, Linux, and Windows."),
            .avatarMxcUri = QString(),
            .avatarMonogram = QStringLiteral("ML"),
            .avatarColorIndex = 1,
            .locationDisplay = QStringLiteral("Amsterdam, Netherlands"),
            .email = QStringLiteral("maya@alkem.io"),
            .phone = QString(),
            .website = QStringLiteral("https://alkem.io/users/mayalin"),
            .skills = {QStringLiteral("Design Systems"), QStringLiteral("Accessibility"), QStringLiteral("Prototyping"), QStringLiteral("Civic Tech")},
            .keywords = {QStringLiteral("Clarity"), QStringLiteral("Desktop UX")},
            .links = {
                ActorLinkDto{QStringLiteral("l1"), QStringLiteral("website"), QStringLiteral("https://alkem.io/users/mayalin"), QStringLiteral("Alkemio Profile"), QString(), 0},
                ActorLinkDto{QStringLiteral("l2"), QStringLiteral("github"), QStringLiteral("https://github.com/alkem-io"), QStringLiteral("GitHub · alkem-io"), QString(), 1},
            },
        });

    m_actorProfiles.insert(
        QStringLiteral("actor-ai"),
        ActorProfileDto{
            .id = QStringLiteral("actor-ai"),
            .isSelf = false,
            .actorType = QStringLiteral("Agent"),
            .kind = ActorKind::Agent,
            .handle = QStringLiteral("alkemio-assistant"),
            .displayName = QStringLiteral("Alkemio Assistant"),
            .tagline = QStringLiteral("Virtual Contributor · Synthesis & Policy Research"),
            .description = QStringLiteral("Summarizes workspace discussions, drafts community briefs, and surfaces relevant challenges across your Alkemio spaces."),
            .avatarMxcUri = QString(),
            .avatarMonogram = QStringLiteral("AA"),
            .avatarColorIndex = 5,
            .locationDisplay = QString(),
            .email = QString(),
            .phone = QString(),
            .website = QStringLiteral("https://alkem.io/agents/alkemio-assistant"),
            .skills = {QStringLiteral("Summaries"), QStringLiteral("Policy Synthesis"), QStringLiteral("Knowledge Graph")},
            .keywords = {},
            .links = {
                ActorLinkDto{QStringLiteral("la1"), QStringLiteral("docs"), QStringLiteral("https://alkem.io/docs/virtual-contributors"), QStringLiteral("About Virtual Contributors"), QString(), 0},
            },
        });

    m_actorProfiles.insert(
        QStringLiteral("actor-sofia"),
        ActorProfileDto{
            .id = QStringLiteral("actor-sofia"),
            .isSelf = false,
            .actorType = QStringLiteral("User"),
            .kind = ActorKind::User,
            .handle = QStringLiteral("sofiamorales"),
            .displayName = QStringLiteral("Sofia Morales"),
            .tagline = QStringLiteral("Community Operations Lead"),
            .description = QStringLiteral("Coordinating partner workshops, regional hubs, and onboarding programs."),
            .avatarMxcUri = QString(),
            .avatarMonogram = QStringLiteral("SM"),
            .avatarColorIndex = 4,
            .locationDisplay = QStringLiteral("Berlin, Germany"),
            .website = QStringLiteral("https://alkem.io/users/sofiamorales"),
            .skills = {QStringLiteral("Community Ops"), QStringLiteral("Facilitation")},
        });

    m_actorProfiles.insert(
        QStringLiteral("actor-self"),
        ActorProfileDto{
            .id = QStringLiteral("actor-self"),
            .isSelf = true,
            .actorType = QStringLiteral("User"),
            .kind = ActorKind::User,
            .handle = QStringLiteral("alexmercer"),
            .displayName = QStringLiteral("Alex Mercer"),
            .tagline = QStringLiteral("Desktop Platform Engineer"),
            .description = QStringLiteral("Building native Linux & Windows Clarity clients for Alkemio."),
            .avatarMxcUri = QString(),
            .avatarMonogram = QStringLiteral("AM"),
            .avatarColorIndex = 0,
            .locationDisplay = QStringLiteral("Utrecht, Netherlands"),
            .website = QStringLiteral("https://alkem.io/users/alexmercer"),
            .skills = {QStringLiteral("Rust"), QStringLiteral("Qt 6"), QStringLiteral("C++20")},
        });

    // Seed demo media paths (served via image://alkemio-media/...) for Shared Media thumbnails
    m_mediaPaths.insert(QStringLiteral("mxc://alkem.io/demo-media-1"),
                        QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"));
    m_mediaPaths.insert(QStringLiteral("mxc://alkem.io/demo-media-2"),
                        QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/clarity-preview-card.svg"));
    m_mediaPaths.insert(QStringLiteral("mxc://alkem.io/demo-media-3"),
                        QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"));
    m_mediaPaths.insert(QStringLiteral("mxc://alkem.io/demo-media-4"),
                        QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/clarity-preview-card.svg"));
    m_mediaPaths.insert(QStringLiteral("mxc://alkem.io/demo-video-1"),
                        QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"));

    // Seed paged Shared Content (Media | Files | Links) for room-core-team and room-maya
    const QVector<SharedContentItemDto> coreShared = {
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-media-1"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 10 * min,
            .kind = SharedContentKind::Media,
            .mediaKind = QStringLiteral("image"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-media-1"),
            .mimeType = QStringLiteral("image/png"),
            .filename = QStringLiteral("clarity-brand-mark.png"),
            .width = 512,
            .height = 512,
            .sizeBytes = 48'200,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-media-2"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-liam"),
            .senderName = QStringLiteral("Liam Patel"),
            .timestampMs = now - 25 * min,
            .kind = SharedContentKind::Media,
            .mediaKind = QStringLiteral("video"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-video-1"),
            .mimeType = QStringLiteral("video/mp4"),
            .filename = QStringLiteral("clarity-qt-walkthrough.mp4"),
            .width = 1280,
            .height = 720,
            .sizeBytes = 6'420'000,
            .durationMs = 94'000,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-media-3"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 45 * min,
            .kind = SharedContentKind::Media,
            .mediaKind = QStringLiteral("image"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-media-2"),
            .mimeType = QStringLiteral("image/svg+xml"),
            .filename = QStringLiteral("clarity-preview-card.svg"),
            .width = 1200,
            .height = 800,
            .sizeBytes = 19'400,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-media-4"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-self"),
            .senderName = QStringLiteral("Alex Mercer"),
            .timestampMs = now - 2 * hr,
            .kind = SharedContentKind::Media,
            .mediaKind = QStringLiteral("image"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-media-3"),
            .mimeType = QStringLiteral("image/png"),
            .filename = QStringLiteral("desktop-grid-spec.png"),
            .width = 512,
            .height = 512,
            .sizeBytes = 42'100,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-file-1"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-liam"),
            .senderName = QStringLiteral("Liam Patel"),
            .timestampMs = now - 35 * min,
            .kind = SharedContentKind::Files,
            .mediaKind = QStringLiteral("file"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-file-1"),
            .mimeType = QStringLiteral("application/pdf"),
            .filename = QStringLiteral("Q4-Design-Architecture.pdf"),
            .sizeBytes = 1'258'291,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-file-2"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 90 * min,
            .kind = SharedContentKind::Files,
            .mediaKind = QStringLiteral("audio"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-voice-1"),
            .mimeType = QStringLiteral("audio/ogg"),
            .filename = QStringLiteral("launch-review-note.ogg"),
            .sizeBytes = 184'320,
            .durationMs = 46'000,
            .isVoiceNote = true,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-link-1"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 18 * min,
            .kind = SharedContentKind::Links,
            .url = QStringLiteral("https://alkem.io/challenges/clarity-desktop-rollout"),
            .urlDomain = QStringLiteral("alkem.io"),
            .textSnippet = QStringLiteral("Review the Clarity Desktop Rollout challenge milestones before Friday."),
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-link-2"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-liam"),
            .senderName = QStringLiteral("Liam Patel"),
            .timestampMs = now - 65 * min,
            .kind = SharedContentKind::Links,
            .url = QStringLiteral("https://github.com/alkem-io/server-go"),
            .urlDomain = QStringLiteral("github.com"),
            .textSnippet = QStringLiteral("Backend GraphQL contactability & avatar upload contract specs."),
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-core-link-3"),
            .roomId = QStringLiteral("room-core-team"),
            .senderId = QStringLiteral("actor-self"),
            .senderName = QStringLiteral("Alex Mercer"),
            .timestampMs = now - 3 * hr,
            .kind = SharedContentKind::Links,
            .url = QStringLiteral("https://alkem.io/spaces/climate-lab"),
            .urlDomain = QStringLiteral("alkem.io"),
            .textSnippet = QStringLiteral("Climate Lab Space hub & upcoming Berlin workshop agenda."),
        },
    };
    m_sharedContent.insert(QStringLiteral("room-core-team"), coreShared);

    const QVector<SharedContentItemDto> mayaShared = {
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-maya-media-1"),
            .roomId = QStringLiteral("room-maya"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 15 * min,
            .kind = SharedContentKind::Media,
            .mediaKind = QStringLiteral("image"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-media-1"),
            .mimeType = QStringLiteral("image/png"),
            .filename = QStringLiteral("clarity-palette-light-dark.png"),
            .width = 512,
            .height = 512,
            .sizeBytes = 48'200,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-maya-media-2"),
            .roomId = QStringLiteral("room-maya"),
            .senderId = QStringLiteral("actor-self"),
            .senderName = QStringLiteral("Alex Mercer"),
            .timestampMs = now - 55 * min,
            .kind = SharedContentKind::Media,
            .mediaKind = QStringLiteral("image"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-media-2"),
            .mimeType = QStringLiteral("image/svg+xml"),
            .filename = QStringLiteral("clarity-preview-card.svg"),
            .width = 1200,
            .height = 800,
            .sizeBytes = 19'400,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-maya-file-1"),
            .roomId = QStringLiteral("room-maya"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 80 * min,
            .kind = SharedContentKind::Files,
            .mediaKind = QStringLiteral("file"),
            .mxcUri = QStringLiteral("mxc://alkem.io/demo-file-maya"),
            .mimeType = QStringLiteral("application/pdf"),
            .filename = QStringLiteral("Clarity-Tokens-v2.pdf"),
            .sizeBytes = 642'110,
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-maya-link-1"),
            .roomId = QStringLiteral("room-maya"),
            .senderId = QStringLiteral("actor-maya"),
            .senderName = QStringLiteral("Maya Lin"),
            .timestampMs = now - 20 * min,
            .kind = SharedContentKind::Links,
            .url = QStringLiteral("https://alkem.io/users/mayalin"),
            .urlDomain = QStringLiteral("alkem.io"),
            .textSnippet = QStringLiteral("Updated my Alkemio profile & design systems links."),
        },
        SharedContentItemDto{
            .messageId = QStringLiteral("msg-maya-link-2"),
            .roomId = QStringLiteral("room-maya"),
            .senderId = QStringLiteral("actor-self"),
            .senderName = QStringLiteral("Alex Mercer"),
            .timestampMs = now - 110 * min,
            .kind = SharedContentKind::Links,
            .url = QStringLiteral("https://doc.qt.io/qt-6/qtquick-index.html"),
            .urlDomain = QStringLiteral("doc.qt.io"),
            .textSnippet = QStringLiteral("Qt 6.8 LTS Qt Quick reference for fractional HiDPI rendering."),
        },
    };
    m_sharedContent.insert(QStringLiteral("room-maya"), mayaShared);

    // Seed rich thread replies on `msg-core-2` (avatars, rich text, inline media/file cards, reactions)
    m_threadReplies.insert(
        QStringLiteral("msg-core-2"),
        {
            TimelineItemDto{
                .id = QStringLiteral("msg-thread-1"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 28 * min,
                .bodyPlain = QStringLiteral("Love the 125% fractional HiDPI crispness — here is the updated Light/Dark tile comparison:"),
                .mediaMxcUri = QStringLiteral("mxc://alkem.io/demo-media-2"),
                .mediaMimeType = QStringLiteral("image/svg+xml"),
                .mediaFilename = QStringLiteral("clarity-preview-card.svg"),
                .mediaKind = QStringLiteral("image"),
                .mediaPreviewSource = QStringLiteral("qrc:/qt/qml/Alkemio/Clarity/resources/branding/clarity-preview-card.svg"),
                .mediaWidth = 1280,
                .mediaHeight = 720,
                .mediaSizeBytes = 19'400,
                .threadRootId = QStringLiteral("msg-core-2"),
                .reactions = {
                    ReactionGroupDto{QStringLiteral("🎉"), 2, true, QStringLiteral("rx-t1"), {QStringLiteral("You"), QStringLiteral("Maya Lin")}},
                    ReactionGroupDto{QStringLiteral("🔥"), 1, false, QString(), {QStringLiteral("Liam Patel")}},
                },
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-thread-2"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 19 * min,
                .bodyPlain = QStringLiteral("Attached the call stage & screen-share checklist PDF for Linux Wayland + Windows."),
                .mediaMxcUri = QStringLiteral("mxc://alkem.io/demo-file-1"),
                .mediaMimeType = QStringLiteral("application/pdf"),
                .mediaFilename = QStringLiteral("Calls-Stage-Checklist.pdf"),
                .mediaKind = QStringLiteral("file"),
                .mediaSizeBytes = 412'880,
                .threadRootId = QStringLiteral("msg-core-2"),
                .reactions = {
                    ReactionGroupDto{QStringLiteral("👍"), 3, true, QStringLiteral("rx-t2"), {QStringLiteral("You"), QStringLiteral("Maya Lin"), QStringLiteral("Liam Patel")}},
                },
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-thread-3"),
                .roomId = QStringLiteral("room-core-team"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 9 * min,
                .bodyPlain = QStringLiteral("Verified on both Wayland XDG portal and X11/Windows direct window enumeration. Ready to ship!"),
                .threadRootId = QStringLiteral("msg-core-2"),
            },
        });

    m_actorPresence.clear();
    for (const auto &room : m_rooms) {
        if (room.kind == RoomKind::Direct && !room.isAiAssistant && !room.directPeerId.isEmpty() &&
            room.peerPresence.has_value()) {
            m_actorPresence.insert(room.directPeerId, *room.peerPresence);
        }
    }
    for (auto it = m_members.cbegin(); it != m_members.cend(); ++it) {
        for (const auto &member : it.value()) {
            if (!member.isVirtualContributor && !member.actorId.isEmpty() &&
                !m_actorPresence.contains(member.actorId)) {
                m_actorPresence.insert(member.actorId, member.presence);
            }
        }
    }

    // ---- WP-M7: Synthetic Spaces Lens, Posts, Polls, Responses, Updates & WOPI fixtures ----
    auto makeActor = [](const QString &id,
                        const QString &name,
                        const QString &handle,
                        const QString &mono,
                        int colorIdx) -> QVariantMap {
        return {
            {QStringLiteral("id"), id},
            {QStringLiteral("display_name"), name},
            {QStringLiteral("handle"), handle},
            {QStringLiteral("actor_type"), QStringLiteral("user")},
            {QStringLiteral("avatar_mxc"), QVariant()},
            {QStringLiteral("avatar_monogram"), mono},
            {QStringLiteral("avatar_color_index"), colorIdx},
        };
    };

    const QVariantMap actorMaya = makeActor(QStringLiteral("actor-maya"), QStringLiteral("Maya Lin"),
                                            QStringLiteral("mayalin"), QStringLiteral("ML"), 1);
    const QVariantMap actorLiam = makeActor(QStringLiteral("actor-liam"), QStringLiteral("Liam Patel"),
                                            QStringLiteral("liampatel"), QStringLiteral("LP"), 2);
    const QVariantMap actorSofia = makeActor(QStringLiteral("actor-sofia"), QStringLiteral("Sofia Morales"),
                                             QStringLiteral("sofiamorales"), QStringLiteral("SM"), 4);
    const QVariantMap actorNoah = makeActor(QStringLiteral("actor-noah"), QStringLiteral("Noah Kim"),
                                            QStringLiteral("noahkim"), QStringLiteral("NK"), 3);

    const QVariantMap spaceCoastal{
        {QStringLiteral("id"), QStringLiteral("space-coastal")},
        {QStringLiteral("parent_id"), QVariant()},
        {QStringLiteral("parent_title"), QVariant()},
        {QStringLiteral("handle"), QStringLiteral("coastal")},
        {QStringLiteral("display_name"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("tagline"), QStringLiteral("Community-led flood adaptation & harbor pilot sites.")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal")},
        {QStringLiteral("kind"), QStringLiteral("space")},
        {QStringLiteral("status"), QStringLiteral("active")},
        {QStringLiteral("depth"), 0},
        {QStringLiteral("audience"), QStringLiteral("registered")},
        {QStringLiteral("member_count"), 24},
        {QStringLiteral("current_stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("avatar_monogram"), QStringLiteral("CR")},
        {QStringLiteral("avatar_color_index"), 1},
        {QStringLiteral("is_pinned_local"), true},
        {QStringLiteral("last_participated_at_ms"), now - 12 * min},
    };
    const QVariantMap spaceHarbor{
        {QStringLiteral("id"), QStringLiteral("space-coastal-harbor")},
        {QStringLiteral("parent_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("parent_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("handle"), QStringLiteral("harbor-pilot")},
        {QStringLiteral("display_name"), QStringLiteral("Harbor Pilot")},
        {QStringLiteral("tagline"), QStringLiteral("Field instrumentation & tidal surge sensors.")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/harbor-pilot")},
        {QStringLiteral("kind"), QStringLiteral("space")},
        {QStringLiteral("status"), QStringLiteral("active")},
        {QStringLiteral("depth"), 1},
        {QStringLiteral("audience"), QStringLiteral("registered")},
        {QStringLiteral("member_count"), 9},
        {QStringLiteral("current_stage_name"), QStringLiteral("Field testing")},
        {QStringLiteral("avatar_monogram"), QStringLiteral("HP")},
        {QStringLiteral("avatar_color_index"), 2},
        {QStringLiteral("is_pinned_local"), false},
        {QStringLiteral("membership_status"), QStringLiteral("none")},
        {QStringLiteral("last_participated_at_ms"), now - 3 * hr},
    };
    const QVariantMap spaceMobility{
        {QStringLiteral("id"), QStringLiteral("space-mobility")},
        {QStringLiteral("parent_id"), QVariant()},
        {QStringLiteral("parent_title"), QVariant()},
        {QStringLiteral("handle"), QStringLiteral("mobility")},
        {QStringLiteral("display_name"), QStringLiteral("Clean Mobility Lab")},
        {QStringLiteral("tagline"), QStringLiteral("Shared cargo-bike & micro-transit corridors.")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/mobility")},
        {QStringLiteral("kind"), QStringLiteral("space")},
        {QStringLiteral("status"), QStringLiteral("active")},
        {QStringLiteral("depth"), 0},
        {QStringLiteral("audience"), QStringLiteral("public")},
        {QStringLiteral("member_count"), 18},
        {QStringLiteral("current_stage_name"), QStringLiteral("Prototype sprint")},
        {QStringLiteral("avatar_monogram"), QStringLiteral("CM")},
        {QStringLiteral("avatar_color_index"), 3},
        {QStringLiteral("is_pinned_local"), true},
        {QStringLiteral("last_participated_at_ms"), now - 45 * min},
    };
    const QVariantMap spaceEnergy{
        {QStringLiteral("id"), QStringLiteral("space-energy")},
        {QStringLiteral("parent_id"), QVariant()},
        {QStringLiteral("parent_title"), QVariant()},
        {QStringLiteral("handle"), QStringLiteral("energy")},
        {QStringLiteral("display_name"), QStringLiteral("Community Energy Grid")},
        {QStringLiteral("tagline"), QStringLiteral("Neighborhood solar microgrid cooperatives.")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/energy")},
        {QStringLiteral("kind"), QStringLiteral("space")},
        {QStringLiteral("status"), QStringLiteral("active")},
        {QStringLiteral("depth"), 0},
        {QStringLiteral("audience"), QStringLiteral("registered")},
        {QStringLiteral("member_count"), 31},
        {QStringLiteral("current_stage_name"), QStringLiteral("Discovery")},
        {QStringLiteral("avatar_monogram"), QStringLiteral("CE")},
        {QStringLiteral("avatar_color_index"), 4},
        {QStringLiteral("is_pinned_local"), false},
        {QStringLiteral("membership_status"), QStringLiteral("invited")},
        {QStringLiteral("last_participated_at_ms"), now - 24 * hr},
    };
    const QVariantMap spaceWatershed{
        {QStringLiteral("id"), QStringLiteral("space-watershed")},
        {QStringLiteral("parent_id"), QVariant()},
        {QStringLiteral("parent_title"), QVariant()},
        {QStringLiteral("handle"), QStringLiteral("watershed-fellowship")},
        {QStringLiteral("display_name"), QStringLiteral("Watershed Fellowship")},
        {QStringLiteral("tagline"), QStringLiteral("Cross-basin hydrology standards and peer review.")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/watershed-fellowship")},
        {QStringLiteral("kind"), QStringLiteral("space")},
        {QStringLiteral("status"), QStringLiteral("active")},
        {QStringLiteral("depth"), 0},
        {QStringLiteral("audience"), QStringLiteral("registered")},
        {QStringLiteral("member_count"), 24},
        {QStringLiteral("current_stage_name"), QStringLiteral("Cohort onboarding")},
        {QStringLiteral("avatar_monogram"), QStringLiteral("WF")},
        {QStringLiteral("avatar_color_index"), 5},
        {QStringLiteral("is_pinned_local"), false},
        {QStringLiteral("membership_status"), QStringLiteral("none")},
        {QStringLiteral("last_participated_at_ms"), now - 36 * hr},
    };

    m_spaces = {spaceCoastal, spaceMobility, spaceHarbor, spaceEnergy, spaceWatershed};

    m_spaceDetails.insert(
        QStringLiteral("space-coastal"),
        QVariantMap{
            {QStringLiteral("summary"), spaceCoastal},
            {QStringLiteral("description"),
             QStringLiteral("Coordinating municipal coastal pilots, shared engineering criteria, and transparent funding votes across harbor districts.")},
            {QStringLiteral("tags"), QStringList{QStringLiteral("Climate"), QStringLiteral("Adaptation"), QStringLiteral("Pilots")}},
            {QStringLiteral("stages"),
             QVariantList{
                 QVariantMap{
                     {QStringLiteral("id"), QStringLiteral("stage-coastal-1")},
                     {QStringLiteral("name"), QStringLiteral("Collect proposals")},
                     {QStringLiteral("description"), QStringLiteral("Gather municipal site candidates and baseline risk maps.")},
                     {QStringLiteral("sort_order"), 0},
                     {QStringLiteral("is_current"), false},
                     {QStringLiteral("is_hidden"), false},
                 },
                 QVariantMap{
                     {QStringLiteral("id"), QStringLiteral("stage-coastal-2")},
                     {QStringLiteral("name"), QStringLiteral("Evaluate submissions")},
                     {QStringLiteral("description"), QStringLiteral("Review submitted pilot locations, budgets, and select the Q3 site.")},
                     {QStringLiteral("sort_order"), 1},
                     {QStringLiteral("is_current"), true},
                     {QStringLiteral("is_hidden"), false},
                 },
                 QVariantMap{
                     {QStringLiteral("id"), QStringLiteral("stage-coastal-hidden")},
                     {QStringLiteral("name"), QStringLiteral("Internal draft stage")},
                     {QStringLiteral("description"), QStringLiteral("Hidden stage should never appear in native selector.")},
                     {QStringLiteral("sort_order"), 2},
                     {QStringLiteral("is_current"), false},
                     {QStringLiteral("is_hidden"), true},
                 },
             }},
            {QStringLiteral("current_stage_id"), QStringLiteral("stage-coastal-2")},
            {QStringLiteral("subspaces"), QVariantList{spaceHarbor}},
            {QStringLiteral("leads"), QVariantList{actorMaya, actorLiam}},
            {QStringLiteral("host"), actorMaya},
            {QStringLiteral("video_call_url"), QStringLiteral("https://meet.alkem.io/coastal-resilience-sync")},
            {QStringLiteral("updates_room_id"), QStringLiteral("room-space-coastal-updates")},
            {QStringLiteral("membership"),
             QVariantMap{
                 {QStringLiteral("status"), QStringLiteral("member")},
                 {QStringLiteral("roles"), QStringList{QStringLiteral("member")}},
                 {QStringLiteral("request_id"), QVariant()},
                 {QStringLiteral("request_available_events"), QStringList{}},
                 {QStringLiteral("would_join"), QVariantList{}},
             }},
            {QStringLiteral("can"),
             QVariantMap{
                 {QStringLiteral("read"), true},
                 {QStringLiteral("update"), false},
                 {QStringLiteral("create_post"), true},
                 {QStringLiteral("create_event"), true},
                 {QStringLiteral("create_document"), true},
                 {QStringLiteral("invite"), false},
                 {QStringLiteral("read_activity"), true},
                 {QStringLiteral("join"), false},
                 {QStringLiteral("apply"), false},
             }},
        });

    m_spaceDetails.insert(
        QStringLiteral("space-coastal-harbor"),
        QVariantMap{
            {QStringLiteral("summary"), spaceHarbor},
            {QStringLiteral("description"),
             QStringLiteral("Deploying low-power tidal level sensors and publishing open telemetry feeds.")},
            {QStringLiteral("tags"), QStringList{QStringLiteral("Sensors"), QStringLiteral("Hydrology")}},
            {QStringLiteral("stages"),
             QVariantList{
                 QVariantMap{
                     {QStringLiteral("id"), QStringLiteral("stage-harbor-1")},
                     {QStringLiteral("name"), QStringLiteral("Field testing")},
                     {QStringLiteral("description"), QStringLiteral("Calibrate tide gauges along pier pilings.")},
                     {QStringLiteral("sort_order"), 0},
                     {QStringLiteral("is_current"), true},
                     {QStringLiteral("is_hidden"), false},
                 },
             }},
            {QStringLiteral("current_stage_id"), QStringLiteral("stage-harbor-1")},
            {QStringLiteral("subspaces"), QVariantList{}},
            {QStringLiteral("leads"), QVariantList{actorLiam}},
            {QStringLiteral("host"), actorLiam},
            {QStringLiteral("video_call_url"), QVariant()},
            {QStringLiteral("updates_room_id"), QVariant()},
            {QStringLiteral("membership"),
             QVariantMap{
                 {QStringLiteral("status"), QStringLiteral("none")},
                 {QStringLiteral("roles"), QStringList{}},
                 {QStringLiteral("request_id"), QVariant()},
                 {QStringLiteral("request_available_events"), QStringList{}},
                 {QStringLiteral("would_join"),
                  QVariantList{
                      QVariantMap{
                          {QStringLiteral("display_name"), QStringLiteral("Coastal Resilience")},
                          {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal")},
                      },
                  }},
             }},
            {QStringLiteral("can"),
             QVariantMap{
                 {QStringLiteral("read"), true},
                 {QStringLiteral("join"), true},
                 {QStringLiteral("apply"), false},
             }},
        });

    m_spaceDetails.insert(
        QStringLiteral("space-mobility"),
        QVariantMap{
            {QStringLiteral("summary"), spaceMobility},
            {QStringLiteral("description"),
             QStringLiteral("Designing zero-emission neighborhood logistics hubs and shared bicycle infrastructure.")},
            {QStringLiteral("tags"), QStringList{QStringLiteral("Mobility"), QStringLiteral("Transit")}},
            {QStringLiteral("stages"),
             QVariantList{
                 QVariantMap{
                     {QStringLiteral("id"), QStringLiteral("stage-mob-1")},
                     {QStringLiteral("name"), QStringLiteral("Prototype sprint")},
                     {QStringLiteral("description"), QStringLiteral("Draft street corridor specs and gather resident input.")},
                     {QStringLiteral("sort_order"), 0},
                     {QStringLiteral("is_current"), true},
                     {QStringLiteral("is_hidden"), false},
                 },
             }},
            {QStringLiteral("current_stage_id"), QStringLiteral("stage-mob-1")},
            {QStringLiteral("subspaces"), QVariantList{}},
            {QStringLiteral("leads"), QVariantList{actorSofia}},
            {QStringLiteral("host"), actorSofia},
            {QStringLiteral("video_call_url"), QStringLiteral("https://meet.alkem.io/mobility-lab")},
            {QStringLiteral("updates_room_id"), QVariant()},
            {QStringLiteral("membership"),
             QVariantMap{
                 {QStringLiteral("status"), QStringLiteral("member")},
                 {QStringLiteral("roles"), QStringList{QStringLiteral("member")}},
                 {QStringLiteral("request_id"), QVariant()},
                 {QStringLiteral("request_available_events"), QStringList{}},
                 {QStringLiteral("would_join"), QVariantList{}},
             }},
            {QStringLiteral("can"),
             QVariantMap{
                 {QStringLiteral("read"), true},
                 {QStringLiteral("create_post"), true},
                 {QStringLiteral("join"), false},
             }},
        });

    m_spaceDetails.insert(
        QStringLiteral("space-energy"),
        QVariantMap{
            {QStringLiteral("summary"), spaceEnergy},
            {QStringLiteral("description"),
             QStringLiteral("Shared rooftop solar cooperatives and local balancing governance.")},
            {QStringLiteral("tags"), QStringList{QStringLiteral("Energy"), QStringLiteral("Cooperatives")}},
            {QStringLiteral("stages"), QVariantList{}},
            {QStringLiteral("current_stage_id"), QVariant()},
            {QStringLiteral("subspaces"), QVariantList{}},
            {QStringLiteral("leads"), QVariantList{actorSofia}},
            {QStringLiteral("host"), actorSofia},
            {QStringLiteral("video_call_url"), QVariant()},
            {QStringLiteral("updates_room_id"), QVariant()},
            {QStringLiteral("membership"),
             QVariantMap{
                 {QStringLiteral("status"), QStringLiteral("invited")},
                 {QStringLiteral("roles"), QStringList{}},
                 {QStringLiteral("request_id"), QStringLiteral("req-energy-invite")},
                 {QStringLiteral("request_available_events"), QStringList{QStringLiteral("ACCEPT"), QStringLiteral("REJECT")}},
                 {QStringLiteral("would_join"), QVariantList{}},
             }},
            {QStringLiteral("can"),
             QVariantMap{
                 {QStringLiteral("read"), true},
                 {QStringLiteral("join"), false},
                 {QStringLiteral("apply"), false},
             }},
        });

    m_spaceDetails.insert(
        QStringLiteral("space-watershed"),
        QVariantMap{
            {QStringLiteral("summary"), spaceWatershed},
            {QStringLiteral("description"),
             QStringLiteral("Collaborative cohort establishing shared tidal baselines, sensor calibration protocols, and municipal review criteria.")},
            {QStringLiteral("tags"), QStringList{QStringLiteral("Hydrology"), QStringLiteral("Standards")}},
            {QStringLiteral("stages"),
             QVariantList{
                 QVariantMap{
                     {QStringLiteral("id"), QStringLiteral("stage-ws-1")},
                     {QStringLiteral("name"), QStringLiteral("Cohort onboarding")},
                     {QStringLiteral("description"), QStringLiteral("Introduce your watershed project and baseline datasets.")},
                     {QStringLiteral("sort_order"), 0},
                     {QStringLiteral("is_current"), true},
                     {QStringLiteral("is_hidden"), false},
                 },
             }},
            {QStringLiteral("current_stage_id"), QStringLiteral("stage-ws-1")},
            {QStringLiteral("subspaces"), QVariantList{}},
            {QStringLiteral("leads"), QVariantList{actorMaya}},
            {QStringLiteral("host"), actorMaya},
            {QStringLiteral("video_call_url"), QVariant()},
            {QStringLiteral("updates_room_id"), QVariant()},
            {QStringLiteral("membership"),
             QVariantMap{
                 {QStringLiteral("status"), QStringLiteral("none")},
                 {QStringLiteral("roles"), QStringList{}},
                 {QStringLiteral("request_id"), QVariant()},
                 {QStringLiteral("request_available_events"), QStringList{}},
                 {QStringLiteral("would_join"), QVariantList{}},
             }},
            {QStringLiteral("can"),
             QVariantMap{
                 {QStringLiteral("read"), true},
                 {QStringLiteral("join"), false},
                 {QStringLiteral("apply"), true},
             }},
            {QStringLiteral("application_form"),
             QVariantMap{
                 {QStringLiteral("description"),
                  QStringLiteral("Tell the fellowship leads about your watershed focus so we can connect you with the right working group.")},
                 {QStringLiteral("message_max_length"), 500},
                 {QStringLiteral("questions"),
                  QVariantList{
                      QVariantMap{
                          // Deliberately preserves trailing space to verify verbatim question key submission (`server-go` exact match)!
                          {QStringLiteral("question"), QStringLiteral("Which watershed or coastal basin are you working on? ")},
                          {QStringLiteral("explanation"), QStringLiteral("Include municipality or monitoring network if applicable.")},
                          {QStringLiteral("required"), true},
                          {QStringLiteral("max_length"), 240},
                          {QStringLiteral("sort_order"), 1.0},
                      },
                      QVariantMap{
                          {QStringLiteral("question"), QStringLiteral("What data or review perspective would you like to contribute?")},
                          {QStringLiteral("explanation"), QStringLiteral("Optional — helps leads match reviewers with proposals.")},
                          {QStringLiteral("required"), false},
                          {QStringLiteral("max_length"), 400},
                          {QStringLiteral("sort_order"), 2.0},
                      },
                  }},
             }},
        });

    // Mark space-coastal as already welcomed; leave space-mobility unwelcomed so one-time Welcome dialog fires!
    m_spaceLensStates.insert(
        QStringLiteral("space-coastal"),
        QVariantMap{
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("active_stage_id"), QStringLiteral("stage-coastal-2")},
            {QStringLiteral("active_post_id"), QVariant()},
            {QStringLiteral("active_response_id"), QVariant()},
            {QStringLiteral("welcomed_at_ms"), now - 24 * hr},
            {QStringLiteral("updated_at_ms"), now - 24 * hr},
        });

    // Typed Posts for `space-coastal`
    const QVariantMap postPoll{
        {QStringLiteral("id"), QStringLiteral("post-coastal-poll")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("parent_post_id"), QVariant()},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
        {QStringLiteral("stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("handle"), QStringLiteral("choose-pilot-location")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/posts/choose-pilot-location")},
        {QStringLiteral("title"), QStringLiteral("Choose a pilot location")},
        {QStringLiteral("tagline"), QStringLiteral("Pick 1 or 2 candidate districts for Q3 tidal barrier funding.")},
        {QStringLiteral("description"),
         QStringLiteral("Select up to two harbor districts below and click Submit to record your vote before Friday 16:00 UTC.")},
        {QStringLiteral("tags"), QStringList{QStringLiteral("Vote"), QStringLiteral("Q3")}},
        {QStringLiteral("sort_order"), 0},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("poll")},
        {QStringLiteral("response_kind"), QVariant()},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorMaya},
        {QStringLiteral("created_at_ms"), now - 5 * hr},
        {QStringLiteral("updated_at_ms"), now - 20 * min},
        {QStringLiteral("reaction_total"), 5},
        {QStringLiteral("my_reaction_emoji"), QVariant()},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-post-callout-comments")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 3},
             {QStringLiteral("last_message_at_ms"), now - 10 * min},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"),
         QVariantMap{
             {QStringLiteral("read"), true},
             {QStringLiteral("comment"), true},
             {QStringLiteral("react"), true},
             {QStringLiteral("vote"), true},
             {QStringLiteral("respond"), false},
         }},
        {QStringLiteral("poll"),
         QVariantMap{
             {QStringLiteral("question"), QStringLiteral("Which pilot districts should advance to Q3 funding?")},
             {QStringLiteral("status"), QStringLiteral("open")},
             {QStringLiteral("deadline_ms"), now + 24 * hr},
             {QStringLiteral("total_votes"), 14},
             {QStringLiteral("my_votes"), QStringList{}},
             {QStringLiteral("allows_multiple"), true},
             {QStringLiteral("min_choices"), 1},
             {QStringLiteral("max_choices"), 2},
             {QStringLiteral("options"),
              QVariantList{
                  QVariantMap{{QStringLiteral("id"), QStringLiteral("opt-rotterdam")}, {QStringLiteral("value"), QStringLiteral("Rotterdam South")}, {QStringLiteral("sort_order"), 0}, {QStringLiteral("votes"), 7}, {QStringLiteral("percentage"), 50}, {QStringLiteral("mine"), false}},
                  QVariantMap{{QStringLiteral("id"), QStringLiteral("opt-zeeland")}, {QStringLiteral("value"), QStringLiteral("Zeeland Delta")}, {QStringLiteral("sort_order"), 1}, {QStringLiteral("votes"), 4}, {QStringLiteral("percentage"), 29}, {QStringLiteral("mine"), false}},
                  QVariantMap{{QStringLiteral("id"), QStringLiteral("opt-northpier")}, {QStringLiteral("value"), QStringLiteral("North Pier")}, {QStringLiteral("sort_order"), 2}, {QStringLiteral("votes"), 3}, {QStringLiteral("percentage"), 21}, {QStringLiteral("mine"), false}},
              }},
         }},
    };

    const QVariantMap postCallout{
        {QStringLiteral("id"), QStringLiteral("post-coastal-callout")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("parent_post_id"), QVariant()},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
        {QStringLiteral("stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("handle"), QStringLiteral("pilot-location-proposals")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/posts/pilot-location-proposals")},
        {QStringLiteral("title"), QStringLiteral("Pilot location proposals")},
        {QStringLiteral("tagline"), QStringLiteral("Structured municipal site submissions for Review Mode.")},
        {QStringLiteral("description"),
         QStringLiteral("Each submission includes flood-surge baseline metrics, estimated sensor maintenance costs, and community stewardship commitments.")},
        {QStringLiteral("tags"), QStringList{QStringLiteral("Callout"), QStringLiteral("Proposals")}},
        {QStringLiteral("sort_order"), 1},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("text")},
        {QStringLiteral("response_kind"), QStringLiteral("text")},
        {QStringLiteral("response_count"), 3},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorLiam},
        {QStringLiteral("created_at_ms"), now - 8 * hr},
        {QStringLiteral("updated_at_ms"), now - 15 * min},
        {QStringLiteral("reaction_total"), 8},
        {QStringLiteral("my_reaction_emoji"), QStringLiteral("\U0001F44D")},
        {QStringLiteral("reaction_emojis"), QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\U0001F389"), QStringLiteral("\U0001F4A1")}},
        {QStringLiteral("allowed_reaction_emojis"),
         QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F389"),
                     QStringLiteral("\U0001F4A1"), QStringLiteral("\U0001F440")}},
        {QStringLiteral("available_events"), QStringList{QStringLiteral("ARCHIVE")}},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-post-callout-comments")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 3},
             {QStringLiteral("last_message_at_ms"), now - 10 * min},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"),
         QVariantMap{
             {QStringLiteral("read"), true},
             {QStringLiteral("update"), true},
             {QStringLiteral("delete"), true},
             {QStringLiteral("publish"), true},
             {QStringLiteral("comment"), true},
             {QStringLiteral("react"), true},
             {QStringLiteral("respond"), true},
             {QStringLiteral("read_all_responses"), true},
         }},
    };

    const QVariantMap postBudgetOffice{
        {QStringLiteral("id"), QStringLiteral("post-coastal-budget")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
        {QStringLiteral("stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("handle"), QStringLiteral("q3-pilot-budget")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/posts/q3-pilot-budget")},
        {QStringLiteral("title"), QStringLiteral("Q3 Pilot Budget.ods")},
        {QStringLiteral("tagline"), QStringLiteral("Shared spreadsheet comparing site costs & municipal matching grants.")},
        {QStringLiteral("description"),
         QStringLiteral("Opens in a dedicated spreadsheet window with its attached Discussion drawer.")},
        {QStringLiteral("tags"), QStringList{QStringLiteral("Budget"), QStringLiteral("Spreadsheet")}},
        {QStringLiteral("sort_order"), 2},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("document")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorMaya},
        {QStringLiteral("created_at_ms"), now - 10 * hr},
        {QStringLiteral("updated_at_ms"), now - 30 * min},
        {QStringLiteral("reaction_total"), 4},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-doc-office-budget")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 2},
             {QStringLiteral("last_message_at_ms"), now - 25 * min},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("document"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("doc-office-budget")},
             {QStringLiteral("doc_type"), QStringLiteral("office_sheet")},
             {QStringLiteral("engine"), QStringLiteral("wopi")},
             {QStringLiteral("title"), QStringLiteral("Q3 Pilot Budget")},
             {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/documents/q3-pilot-budget")},
             {QStringLiteral("can_read"), true},
             {QStringLiteral("can_edit"), true},
             {QStringLiteral("updated_at_ms"), now - 30 * min},
         }},
        {QStringLiteral("can"), QVariantMap{{QStringLiteral("read"), true}, {QStringLiteral("comment"), true}}},
    };

    const QVariantMap postMemoDoc{
        {QStringLiteral("id"), QStringLiteral("post-coastal-criteria")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
        {QStringLiteral("stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("handle"), QStringLiteral("evaluation-criteria")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/posts/evaluation-criteria")},
        {QStringLiteral("title"), QStringLiteral("Evaluation criteria")},
        {QStringLiteral("tagline"), QStringLiteral("Native collaborative Memo defining scoring rubrics.")},
        {QStringLiteral("description"), QStringLiteral("Collaborative rubric shared across municipal engineering teams.")},
        {QStringLiteral("sort_order"), 3},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("document")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorMaya},
        {QStringLiteral("created_at_ms"), now - 16 * hr},
        {QStringLiteral("updated_at_ms"), now - 2 * hr},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-post-callout-comments")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 3},
             {QStringLiteral("last_message_at_ms"), now - 15 * min},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("document"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("doc-memo-policy")},
             {QStringLiteral("doc_type"), QStringLiteral("memo")},
             {QStringLiteral("engine"), QStringLiteral("collab")},
             {QStringLiteral("title"), QStringLiteral("Climate Lab Policy Sprint")},
             {QStringLiteral("url"), QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint")},
             {QStringLiteral("can_read"), true},
             {QStringLiteral("can_edit"), true},
             {QStringLiteral("updated_at_ms"), now - 2 * hr},
         }},
        {QStringLiteral("can"), QVariantMap{{QStringLiteral("read"), true}, {QStringLiteral("comment"), true}}},
    };

    const QVariantMap postBoardDoc{
        {QStringLiteral("id"), QStringLiteral("post-coastal-board")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-1")},
        {QStringLiteral("stage_name"), QStringLiteral("Collect proposals")},
        {QStringLiteral("handle"), QStringLiteral("stakeholder-map")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/posts/stakeholder-map")},
        {QStringLiteral("title"), QStringLiteral("Coastal stakeholder map")},
        {QStringLiteral("tagline"), QStringLiteral("Native Whiteboard mapping harbor agencies & community leads.")},
        {QStringLiteral("sort_order"), 4},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("document")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorLiam},
        {QStringLiteral("created_at_ms"), now - 20 * hr},
        {QStringLiteral("updated_at_ms"), now - 4 * hr},
        {QStringLiteral("document"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("doc-board-mobility")},
             {QStringLiteral("doc_type"), QStringLiteral("whiteboard")},
             {QStringLiteral("engine"), QStringLiteral("collab")},
             {QStringLiteral("title"), QStringLiteral("Circular Mobility System Map")},
             {QStringLiteral("url"), QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map")},
             {QStringLiteral("can_read"), true},
             {QStringLiteral("can_edit"), true},
             {QStringLiteral("updated_at_ms"), now - 4 * hr},
         }},
        {QStringLiteral("can"), QVariantMap{{QStringLiteral("read"), true}, {QStringLiteral("comment"), true}}},
    };

    const QVariantMap postEvent{
        {QStringLiteral("id"), QStringLiteral("post-coastal-event")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
        {QStringLiteral("stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("handle"), QStringLiteral("community-workshop")},
        {QStringLiteral("title"), QStringLiteral("Community evaluation workshop")},
        {QStringLiteral("tagline"), QStringLiteral("Walk through shortlisted harbor sites with hydrology engineers.")},
        {QStringLiteral("sort_order"), 5},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("event")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorSofia},
        {QStringLiteral("created_at_ms"), now - 14 * hr},
        {QStringLiteral("updated_at_ms"), now - 1 * hr},
        {QStringLiteral("event"),
         QVariantMap{
             {QStringLiteral("starts_at"), QStringLiteral("2026-12-27T14:00:00Z")},
             {QStringLiteral("ends_at"), QStringLiteral("2026-12-27T15:30:00Z")},
             {QStringLiteral("all_day"), false},
             {QStringLiteral("timezone"), QStringLiteral("Europe/Amsterdam")},
             {QStringLiteral("location"), QStringLiteral("Harbor Civic Hall · Room B")},
             {QStringLiteral("event_type"), QStringLiteral("hybrid")},
         }},
        {QStringLiteral("can"), QVariantMap{{QStringLiteral("read"), true}, {QStringLiteral("comment"), true}}},
    };

    const QVariantMap postLink{
        {QStringLiteral("id"), QStringLiteral("post-coastal-link")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-1")},
        {QStringLiteral("stage_name"), QStringLiteral("Collect proposals")},
        {QStringLiteral("handle"), QStringLiteral("hydrology-open-dataset")},
        {QStringLiteral("title"), QStringLiteral("North Sea tidal telemetry dataset")},
        {QStringLiteral("tagline"), QStringLiteral("Public hourly water-level measurements (2018–2026).")},
        {QStringLiteral("sort_order"), 6},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("cta")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), false},
        {QStringLiteral("author"), actorNoah},
        {QStringLiteral("created_at_ms"), now - 22 * hr},
        {QStringLiteral("updated_at_ms"), now - 6 * hr},
        {QStringLiteral("link"),
         QVariantMap{
             {QStringLiteral("url"), QStringLiteral("https://data.alkem.io/north-sea-telemetry")},
             {QStringLiteral("title"), QStringLiteral("North Sea Open Telemetry Portal")},
             {QStringLiteral("description"), QStringLiteral("CSV and GeoJSON archives published under EUPL-1.2.")},
         }},
        {QStringLiteral("curated_contributors"), QVariantList{actorMaya, actorLiam}},
        {QStringLiteral("curated_spaces"), QVariantList{spaceHarbor}},
        {QStringLiteral("can"), QVariantMap{{QStringLiteral("read"), true}}},
    };

    const QVariantMap postPdfDoc{
        {QStringLiteral("id"), QStringLiteral("post-coastal-pdf")},
        {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
        {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
        {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
        {QStringLiteral("stage_name"), QStringLiteral("Evaluate submissions")},
        {QStringLiteral("handle"), QStringLiteral("coastal-adaptation-grant-brief")},
        {QStringLiteral("title"), QStringLiteral("Coastal Adaptation Grant Brief.pdf")},
        {QStringLiteral("tagline"), QStringLiteral("Municipal co-funding terms, eligibility checklist, and Q3 schedule.")},
        {QStringLiteral("description"),
         QStringLiteral("Read the full PDF brief natively in-app and post grant questions in Discussion. Reference portal: https://alkem.io/coastal/documents/doc-pdf-brief")},
        {QStringLiteral("sort_order"), 5},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("document")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorSofia},
        {QStringLiteral("created_at_ms"), now - 16 * hr},
        {QStringLiteral("updated_at_ms"), now - 2 * hr},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-post-callout-comments")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 3},
             {QStringLiteral("last_message_at_ms"), now - 15 * min},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("document"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("doc-pdf-brief")},
             {QStringLiteral("doc_type"), QStringLiteral("pdf")},
             {QStringLiteral("title"), QStringLiteral("Coastal Adaptation Grant Brief.pdf")},
             {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief")},
         }},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-doc-pdf-brief")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 2},
             {QStringLiteral("last_message_at_ms"), now - 18 * min},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"), QVariantMap{{QStringLiteral("read"), true}, {QStringLiteral("comment"), true}}},
    };

    m_spacePosts.insert(QStringLiteral("space-coastal"),
                        QVariantList{postPoll, postCallout, postBudgetOffice, postMemoDoc, postBoardDoc, postPdfDoc, postEvent, postLink});
    m_spacePosts.insert(QStringLiteral("space-mobility"), QVariantList{postBoardDoc});
    m_spacePosts.insert(QStringLiteral("space-coastal-harbor"), QVariantList{postLink});
    m_spacePosts.insert(QStringLiteral("space-energy"), QVariantList{});
    m_spacePosts.insert(QStringLiteral("space-watershed"), QVariantList{});

    // Platform Forum fixture (`WP-M7-2`)
    const QVariantMap forumPostRelease{
        {QStringLiteral("id"), QStringLiteral("post-forum-release-1")},
        {QStringLiteral("space_id"), QStringLiteral("forum-platform")},
        {QStringLiteral("space_title"), QStringLiteral("Forum")},
        {QStringLiteral("stage_id"), QStringLiteral("cat-forum-announcements")},
        {QStringLiteral("stage_name"), QStringLiteral("Announcements")},
        {QStringLiteral("handle"), QStringLiteral("q3-shared-baselines")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/forum/announcements/q3-shared-baselines")},
        {QStringLiteral("title"), QStringLiteral("Q3 Shared Baselines & Export Standards")},
        {QStringLiteral("tagline"), QStringLiteral("Harmonized reporting templates now available across all municipal spaces.")},
        {QStringLiteral("description"),
         QStringLiteral("Space leads can now attach shared calculation templates directly to evaluation stages without duplicating local spreadsheets.")},
        {QStringLiteral("tags"), QStringList{QStringLiteral("Standards"), QStringLiteral("Release")}},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("text")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorMaya},
        {QStringLiteral("created_at_ms"), now - 26 * hr},
        {QStringLiteral("updated_at_ms"), now - 20 * hr},
        {QStringLiteral("reaction_total"), 6},
        {QStringLiteral("reaction_emojis"), QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\U0001F389")}},
        {QStringLiteral("allowed_reaction_emojis"),
         QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F389"), QStringLiteral("\U0001F4A1")}},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-forum-release-1")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 1},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"),
         QVariantMap{
             {QStringLiteral("read"), true},
             {QStringLiteral("comment"), true},
             {QStringLiteral("react"), true},
         }},
    };
    const QVariantMap forumPostSensors{
        {QStringLiteral("id"), QStringLiteral("post-forum-disc-1")},
        {QStringLiteral("space_id"), QStringLiteral("forum-platform")},
        {QStringLiteral("space_title"), QStringLiteral("Forum")},
        {QStringLiteral("stage_id"), QStringLiteral("cat-forum-discussions")},
        {QStringLiteral("stage_name"), QStringLiteral("Open Discussions")},
        {QStringLiteral("handle"), QStringLiteral("cross-harbor-sensor-calibration")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/forum/discussions/cross-harbor-sensor-calibration")},
        {QStringLiteral("title"), QStringLiteral("Cross-harbor sensor calibration standards")},
        {QStringLiteral("tagline"), QStringLiteral("Comparing tide-gauge drift intervals across northern and southern ports.")},
        {QStringLiteral("description"),
         QStringLiteral("Has anyone standardized quarterly calibration checklists for low-power acoustic tide gauges? Looking to align our pilot metrics before Q3 funding.")},
        {QStringLiteral("tags"), QStringList{QStringLiteral("Sensors"), QStringLiteral("Methodology")}},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("text")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorLiam},
        {QStringLiteral("created_at_ms"), now - 6 * hr},
        {QStringLiteral("updated_at_ms"), now - 40 * min},
        {QStringLiteral("reaction_total"), 5},
        {QStringLiteral("my_reaction_emoji"), QStringLiteral("\U0001F4A1")},
        {QStringLiteral("reaction_emojis"), QStringList{QStringLiteral("\U0001F4A1"), QStringLiteral("\U0001F44D")}},
        {QStringLiteral("allowed_reaction_emojis"),
         QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F389"), QStringLiteral("\U0001F4A1")}},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-forum-disc-1")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 2},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"),
         QVariantMap{
             {QStringLiteral("read"), true},
             {QStringLiteral("update"), true},
             {QStringLiteral("delete"), true},
             {QStringLiteral("comment"), true},
             {QStringLiteral("react"), true},
         }},
    };
    const QVariantMap forumPostBaselines{
        {QStringLiteral("id"), QStringLiteral("post-forum-disc-2")},
        {QStringLiteral("space_id"), QStringLiteral("forum-platform")},
        {QStringLiteral("space_title"), QStringLiteral("Forum")},
        {QStringLiteral("stage_id"), QStringLiteral("cat-forum-discussions")},
        {QStringLiteral("stage_name"), QStringLiteral("Open Discussions")},
        {QStringLiteral("handle"), QStringLiteral("shared-flood-baseline-formats")},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/forum/discussions/shared-flood-baseline-formats")},
        {QStringLiteral("title"), QStringLiteral("Shared data formats for municipal flood baselines")},
        {QStringLiteral("tagline"), QStringLiteral("Open CSV and GeoJSON conventions for exchanging surge models.")},
        {QStringLiteral("description"),
         QStringLiteral("Proposing a minimal GeoJSON schema for sharing 100-year surge polygons between neighboring municipalities.")},
        {QStringLiteral("tags"), QStringList{QStringLiteral("OpenData"), QStringLiteral("GeoJSON")}},
        {QStringLiteral("status"), QStringLiteral("published")},
        {QStringLiteral("content_kind"), QStringLiteral("text")},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("author"), actorSofia},
        {QStringLiteral("created_at_ms"), now - 12 * hr},
        {QStringLiteral("updated_at_ms"), now - 2 * hr},
        {QStringLiteral("reaction_total"), 3},
        {QStringLiteral("reaction_emojis"), QStringList{QStringLiteral("\U0001F44D")}},
        {QStringLiteral("allowed_reaction_emojis"),
         QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F389"), QStringLiteral("\U0001F4A1")}},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("room-forum-disc-2")},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 1},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"),
         QVariantMap{
             {QStringLiteral("read"), true},
             {QStringLiteral("comment"), true},
             {QStringLiteral("react"), true},
         }},
    };
    m_postsById.insert(QStringLiteral("post-forum-release-1"), forumPostRelease);
    m_postsById.insert(QStringLiteral("post-forum-disc-1"), forumPostSensors);
    m_postsById.insert(QStringLiteral("post-forum-disc-2"), forumPostBaselines);
    m_platformForum = QVariantMap{
        {QStringLiteral("id"), QStringLiteral("forum-platform")},
        {QStringLiteral("can_read"), true},
        {QStringLiteral("categories"),
         QVariantList{
             QVariantMap{
                 {QStringLiteral("id"), QStringLiteral("cat-forum-discussions")},
                 {QStringLiteral("handle"), QStringLiteral("open-discussions")},
                 {QStringLiteral("title"), QStringLiteral("Open Discussions")},
                 {QStringLiteral("archived"), false},
                 {QStringLiteral("can_create_post"), true},
                 {QStringLiteral("posts"), QVariantList{forumPostSensors, forumPostBaselines}},
             },
             QVariantMap{
                 {QStringLiteral("id"), QStringLiteral("cat-forum-announcements")},
                 {QStringLiteral("handle"), QStringLiteral("announcements")},
                 {QStringLiteral("title"), QStringLiteral("Announcements")},
                 {QStringLiteral("archived"), false},
                 {QStringLiteral("can_create_post"), false},
                 {QStringLiteral("posts"), QVariantList{forumPostRelease}},
             },
         }},
    };
    m_timelines.insert(
        QStringLiteral("room-forum-disc-1"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-forum-1"),
                .roomId = QStringLiteral("room-forum-disc-1"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 55 * min,
                .bodyPlain = QStringLiteral("We use a two-point zero-tide check every March and September — happy to share the template."),
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-forum-2"),
                .roomId = QStringLiteral("room-forum-disc-1"),
                .senderId = QStringLiteral("actor-elena"),
                .senderName = QStringLiteral("Elena Novak"),
                .senderAvatarMonogram = QStringLiteral("EN"),
                .senderAvatarColorIndex = 3,
                .isSelf = false,
                .timestampMs = now - 20 * min,
                .bodyPlain = QStringLiteral("Seconding that — adding salinity compensation cut our winter drift by half."),
            },
        });

    for (const auto &list : m_spacePosts) {
        for (const auto &v : list) {
            const QVariantMap pm = v.toMap();
            m_postsById.insert(pm.value(QStringLiteral("id")).toString(), pm);
        }
    }

    // Structured Responses for Review Mode on `post-coastal-callout`
    const QVariantList calloutResponses{
        QVariantMap{
            {QStringLiteral("id"), QStringLiteral("resp-coastal-1")},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
            {QStringLiteral("parent_post_id"), QStringLiteral("post-coastal-callout")},
            {QStringLiteral("title"), QStringLiteral("Rotterdam South — Floating Breakwater")},
            {QStringLiteral("tagline"), QStringLiteral("Modular recycled-concrete attenuation blocks with €40k pilot cap.")},
            {QStringLiteral("description"),
             QStringLiteral("Protects 1.2 km of residential quay wall while doubling as a community pontoon walkway. Local harbor guild confirmed volunteer maintenance for 36 months.")},
            {QStringLiteral("content_kind"), QStringLiteral("text")},
            {QStringLiteral("author"), actorMaya},
            {QStringLiteral("created_at_ms"), now - 6 * hr},
            {QStringLiteral("updated_at_ms"), now - 1 * hr},
            {QStringLiteral("comments_enabled"), true},
            {QStringLiteral("room"),
             QVariantMap{
                 {QStringLiteral("id"), QStringLiteral("room-resp-coastal-1-comments")},
                 {QStringLiteral("kind"), QStringLiteral("comments")},
                 {QStringLiteral("message_count"), 2},
                 {QStringLiteral("last_message_at_ms"), now - 15 * min},
                 {QStringLiteral("can_create_message"), true},
                 {QStringLiteral("can_react"), true},
             }},
        },
        QVariantMap{
            {QStringLiteral("id"), QStringLiteral("resp-coastal-2")},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
            {QStringLiteral("parent_post_id"), QStringLiteral("post-coastal-callout")},
            {QStringLiteral("title"), QStringLiteral("Zeeland Delta — Saltmarsh Buffer")},
            {QStringLiteral("tagline"), QStringLiteral("Nature-based tidal wetland restoration along the western dike.")},
            {QStringLiteral("description"),
             QStringLiteral("Restores 14 hectares of intertidal marshland reducing storm wave energy by 45%. Co-funded with regional ecology university monitoring.")},
            {QStringLiteral("content_kind"), QStringLiteral("text")},
            {QStringLiteral("author"), actorLiam},
            {QStringLiteral("created_at_ms"), now - 4 * hr},
            {QStringLiteral("updated_at_ms"), now - 50 * min},
            {QStringLiteral("comments_enabled"), true},
            {QStringLiteral("room"),
             QVariantMap{
                 {QStringLiteral("id"), QStringLiteral("room-resp-coastal-2-comments")},
                 {QStringLiteral("kind"), QStringLiteral("comments")},
                 {QStringLiteral("message_count"), 2},
                 {QStringLiteral("last_message_at_ms"), now - 12 * min},
                 {QStringLiteral("can_create_message"), true},
                 {QStringLiteral("can_react"), true},
             }},
        },
        QVariantMap{
            {QStringLiteral("id"), QStringLiteral("resp-coastal-3")},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
            {QStringLiteral("parent_post_id"), QStringLiteral("post-coastal-callout")},
            {QStringLiteral("title"), QStringLiteral("North Pier — Early-Warning Telemetry")},
            {QStringLiteral("tagline"), QStringLiteral("Solar LoRaWAN surge beacons connected to neighborhood alerts.")},
            {QStringLiteral("description"),
             QStringLiteral("Rapid 6-week deployment covering 8 vulnerable sluice gates with open MQTT feeds for municipal responders.")},
            {QStringLiteral("content_kind"), QStringLiteral("text")},
            {QStringLiteral("author"), actorSofia},
            {QStringLiteral("created_at_ms"), now - 2 * hr},
            {QStringLiteral("updated_at_ms"), now - 30 * min},
            {QStringLiteral("comments_enabled"), true},
            {QStringLiteral("room"),
             QVariantMap{
                 {QStringLiteral("id"), QStringLiteral("room-resp-coastal-3-comments")},
                 {QStringLiteral("kind"), QStringLiteral("comments")},
                 {QStringLiteral("message_count"), 1},
                 {QStringLiteral("last_message_at_ms"), now - 20 * min},
                 {QStringLiteral("can_create_message"), true},
                 {QStringLiteral("can_react"), true},
             }},
        },
    };
    m_postResponses.insert(QStringLiteral("post-coastal-callout"), calloutResponses);
    for (const auto &rv : calloutResponses) {
        const QVariantMap rm = rv.toMap();
        m_postsById.insert(rm.value(QStringLiteral("id")).toString(), rm);
    }

    m_spaceMembers.insert(
        QStringLiteral("space-coastal"),
        QVariantList{
            QVariantMap{{QStringLiteral("id"), QStringLiteral("mem-1")}, {QStringLiteral("actor"), actorMaya}, {QStringLiteral("roles"), QStringList{QStringLiteral("lead")}}, {QStringLiteral("joined_at_ms"), now - 30 * 24 * hr}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("mem-2")}, {QStringLiteral("actor"), actorLiam}, {QStringLiteral("roles"), QStringList{QStringLiteral("lead")}}, {QStringLiteral("joined_at_ms"), now - 28 * 24 * hr}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("mem-3")}, {QStringLiteral("actor"), actorSofia}, {QStringLiteral("roles"), QStringList{QStringLiteral("member")}}, {QStringLiteral("joined_at_ms"), now - 14 * 24 * hr}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("mem-4")}, {QStringLiteral("actor"), actorNoah}, {QStringLiteral("roles"), QStringList{QStringLiteral("member")}}, {QStringLiteral("joined_at_ms"), now - 7 * 24 * hr}},
        });

    m_spaceActivity.insert(
        QStringLiteral("space-coastal"),
        QVariantList{
            QVariantMap{{QStringLiteral("id"), QStringLiteral("act-1")}, {QStringLiteral("kind"), QStringLiteral("poll_opened")}, {QStringLiteral("actor"), actorMaya}, {QStringLiteral("space_id"), QStringLiteral("space-coastal")}, {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")}, {QStringLiteral("subject_id"), QStringLiteral("post-coastal-poll")}, {QStringLiteral("subject_type"), QStringLiteral("post")}, {QStringLiteral("subject_title"), QStringLiteral("Choose a pilot location")}, {QStringLiteral("created_at_ms"), now - 20 * min}},
            QVariantMap{{QStringLiteral("id"), QStringLiteral("act-2")}, {QStringLiteral("kind"), QStringLiteral("response_added")}, {QStringLiteral("actor"), actorSofia}, {QStringLiteral("space_id"), QStringLiteral("space-coastal")}, {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")}, {QStringLiteral("subject_id"), QStringLiteral("resp-coastal-3")}, {QStringLiteral("subject_type"), QStringLiteral("post")}, {QStringLiteral("subject_title"), QStringLiteral("North Pier — Early-Warning Telemetry")}, {QStringLiteral("created_at_ms"), now - 30 * min}},
        });

    m_continueWorkingItems = {
        QVariantMap{
            {QStringLiteral("object_id"), QStringLiteral("post-coastal-callout")},
            {QStringLiteral("kind"), QStringLiteral("post")},
            {QStringLiteral("title"), QStringLiteral("Pilot location proposals")},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
            {QStringLiteral("is_local_draft"), false},
            {QStringLiteral("touched_at_ms"), now - 15 * min},
        },
        QVariantMap{
            {QStringLiteral("object_id"), QStringLiteral("doc-office-budget")},
            {QStringLiteral("kind"), QStringLiteral("office_doc")},
            {QStringLiteral("title"), QStringLiteral("Q3 Pilot Budget.ods")},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
            {QStringLiteral("is_local_draft"), false},
            {QStringLiteral("touched_at_ms"), now - 30 * min},
        },
        QVariantMap{
            {QStringLiteral("object_id"), QStringLiteral("doc-memo-policy")},
            {QStringLiteral("kind"), QStringLiteral("memo")},
            {QStringLiteral("title"), QStringLiteral("Evaluation criteria")},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("space_title"), QStringLiteral("Coastal Resilience")},
            {QStringLiteral("is_local_draft"), false},
            {QStringLiteral("touched_at_ms"), now - 2 * hr},
        },
    };

    // On-demand Space Updates & Post Comments rooms (strictly NEVER added to `m_rooms`!)
    m_timelines.insert(
        QStringLiteral("room-space-coastal-updates"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-upd-1"),
                .roomId = QStringLiteral("room-space-coastal-updates"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 3 * hr,
                .bodyPlain = QStringLiteral("Evaluation stage is now open! Please review the three pilot location proposals and cast your poll vote before Friday 16:00."),
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-upd-2"),
                .roomId = QStringLiteral("room-space-coastal-updates"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 40 * min,
                .bodyPlain = QStringLiteral("Updated Q3 Pilot Budget.ods with municipal matching grants for Rotterdam South and Zeeland Delta."),
                .sendState = SendState::Sent,
            },
        });

    m_timelines.insert(
        QStringLiteral("room-post-callout-comments"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-callout-1"),
                .roomId = QStringLiteral("room-post-callout-comments"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 2 * hr,
                .bodyPlain = QStringLiteral("All three submissions passed initial engineering feasibility checks."),
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-callout-2"),
                .roomId = QStringLiteral("room-post-callout-comments"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 15 * min,
                .bodyPlain = QStringLiteral("> \"€40k pilot cap\"\n\nCan we confirm whether volunteer pontoon maintenance covers winter storm inspections?"),
                .mentionsMe = true,
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-callout-3"),
                .roomId = QStringLiteral("room-post-callout-comments"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 6 * min,
                .bodyPlain = QStringLiteral("Yes — the harbor guild included quarterly winter inspections in Annex B."),
                .sendState = SendState::Sent,
                .isReadByPeer = true,
            },
        });

    m_timelines.insert(
        QStringLiteral("room-resp-coastal-1-comments"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-resp1-1"),
                .roomId = QStringLiteral("room-resp-coastal-1-comments"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 40 * min,
                .bodyPlain = QStringLiteral("> \"€40k pilot cap\"\n\nModular concrete blocks fit within the municipal €40k cap."),
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-resp1-2"),
                .roomId = QStringLiteral("room-resp-coastal-1-comments"),
                .senderId = QStringLiteral("actor-self"),
                .senderName = QStringLiteral("Alex Mercer"),
                .senderAvatarMonogram = QStringLiteral("AM"),
                .senderAvatarColorIndex = 0,
                .isSelf = true,
                .timestampMs = now - 15 * min,
                .bodyPlain = QStringLiteral("Confirmed — volunteer harbor guild maintenance agreement attached."),
                .sendState = SendState::Sent,
                .isReadByPeer = true,
            },
        });

    m_timelines.insert(
        QStringLiteral("room-doc-pdf-brief"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-pdf-1"),
                .roomId = QStringLiteral("room-doc-pdf-brief"),
                .senderId = QStringLiteral("actor-sofia"),
                .senderName = QStringLiteral("Sofia Morales"),
                .senderAvatarMonogram = QStringLiteral("SM"),
                .senderAvatarColorIndex = 4,
                .isSelf = false,
                .timestampMs = now - 50 * min,
                .bodyPlain = QStringLiteral("Section 2 on Page 2 covers the 40% municipal matching ceiling. Compare with https://alkem.io/coastal/documents/doc-office-budget before Friday."),
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-pdf-2"),
                .roomId = QStringLiteral("room-doc-pdf-brief"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 18 * min,
                .bodyPlain = QStringLiteral("Confirmed — Rotterdam South and Zeeland Delta both meet the eligibility threshold on Page 1."),
                .sendState = SendState::Sent,
            },
        });

    m_timelines.insert(
        QStringLiteral("room-resp-coastal-2-comments"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-resp2-1"),
                .roomId = QStringLiteral("room-resp-coastal-2-comments"),
                .senderId = QStringLiteral("actor-sofia"),
                .senderName = QStringLiteral("Sofia Morales"),
                .senderAvatarMonogram = QStringLiteral("SM"),
                .senderAvatarColorIndex = 4,
                .isSelf = false,
                .timestampMs = now - 35 * min,
                .bodyPlain = QStringLiteral("> \"14 hectares of intertidal marshland\"\n\nThe regional ecology team confirmed sediment baseline surveys can start next month."),
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-resp2-2"),
                .roomId = QStringLiteral("room-resp-coastal-2-comments"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 12 * min,
                .bodyPlain = QStringLiteral("Added the co-funding letter from the dike authority to the attachment list."),
                .sendState = SendState::Sent,
            },
        });

    m_timelines.insert(
        QStringLiteral("room-resp-coastal-3-comments"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-resp3-1"),
                .roomId = QStringLiteral("room-resp-coastal-3-comments"),
                .senderId = QStringLiteral("actor-noah"),
                .senderName = QStringLiteral("Noah Kim"),
                .senderAvatarMonogram = QStringLiteral("NK"),
                .senderAvatarColorIndex = 3,
                .isSelf = false,
                .timestampMs = now - 20 * min,
                .bodyPlain = QStringLiteral("LoRaWAN gateway coverage covers all 8 sluice gates with 18 dB margin."),
                .sendState = SendState::Sent,
            },
        });

    m_timelines.insert(
        QStringLiteral("room-doc-office-budget"),
        QVector<TimelineItemDto>{
            TimelineItemDto{
                .id = QStringLiteral("msg-budget-1"),
                .roomId = QStringLiteral("room-doc-office-budget"),
                .senderId = QStringLiteral("actor-maya"),
                .senderName = QStringLiteral("Maya Lin"),
                .senderAvatarMonogram = QStringLiteral("ML"),
                .senderAvatarColorIndex = 1,
                .isSelf = false,
                .timestampMs = now - 55 * min,
                .bodyPlain = QStringLiteral("Cell D14 now reflects the 40% municipal matching grant for Rotterdam South."),
                .sendState = SendState::Sent,
            },
            TimelineItemDto{
                .id = QStringLiteral("msg-budget-2"),
                .roomId = QStringLiteral("room-doc-office-budget"),
                .senderId = QStringLiteral("actor-liam"),
                .senderName = QStringLiteral("Liam Patel"),
                .senderAvatarMonogram = QStringLiteral("LP"),
                .senderAvatarColorIndex = 2,
                .isSelf = false,
                .timestampMs = now - 18 * min,
                .bodyPlain = QStringLiteral("Confirmed — contingency reserve stays above 12% across all three sites."),
                .sendState = SendState::Sent,
            },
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
    m_reactionUsageCounts.clear();
    emit sessionChanged(false);
    emit syncStatusChanged(SyncStatusDto{SyncStatusKind::Idle, 0});
    cb(BackendResult<Unit>::ok(Unit{}));
}

QVector<RoomSummaryDto> MockAlkemioBackend::cachedConversationsInFolder(const QString &folderId,
                                                                        bool includeArchived) const {
    QVector<RoomSummaryDto> out;
    for (const auto &r : m_rooms) {
        if (!includeArchived && r.isArchived) continue;
        if (folderId.isEmpty() || folderId == QLatin1String("all")) {
            out.append(r);
        } else if (folderId == QLatin1String("unread")) {
            if (r.unreadCount > 0 || r.isMarkedUnread) out.append(r);
        } else if (folderId == QLatin1String("people")) {
            if (r.kind == RoomKind::Direct) out.append(r);
        } else if (folderId == QLatin1String("groups")) {
            if (r.kind == RoomKind::Group) out.append(r);
        } else if (r.folderIds.contains(folderId)) {
            out.append(r);
        }
    }
    return out;
}

BadgeSummary MockAlkemioBackend::badgeSummary() const {
    BadgeSummary b;
    for (const auto &r : m_rooms) {
        if (r.isArchived || r.isMuted) continue;
        if (r.unreadCount > 0 || r.isMarkedUnread) {
            b.unreadChats += 1;
            b.unreadMessages += static_cast<int>(r.unreadCount > 0 ? r.unreadCount : 1);
        }
        b.mentions += static_cast<int>(r.highlightCount);
    }
    return b;
}

QVector<ChatFolderSummaryDto> MockAlkemioBackend::listChatFolders() const {
    auto summarize = [this](ChatFolderSummaryDto f) {
        const auto members = cachedConversationsInFolder(f.id, false);
        f.chatCount = static_cast<int>(members.size());
        f.unreadChatCount = 0;
        f.mutedUnreadChatCount = 0;
        f.mentionCount = 0;
        for (const auto &r : members) {
            const bool unread = (r.unreadCount > 0 || r.isMarkedUnread);
            if (unread) {
                if (r.isMuted) {
                    f.mutedUnreadChatCount += 1;
                } else {
                    f.unreadChatCount += 1;
                }
            }
            if (!r.isMuted) {
                f.mentionCount += static_cast<int>(r.highlightCount);
            }
        }
        return f;
    };

    QVector<ChatFolderSummaryDto> out;
    out.append(summarize(ChatFolderSummaryDto{QStringLiteral("all"), ChatFolderKind::All, QStringLiteral("All"), {}, 0, false, false}));
    out.append(summarize(ChatFolderSummaryDto{QStringLiteral("unread"), ChatFolderKind::Unread, QStringLiteral("Unread"), {}, 1, false, true}));
    out.append(summarize(ChatFolderSummaryDto{QStringLiteral("people"), ChatFolderKind::People, QStringLiteral("People"), {}, 2, false, true}));
    out.append(summarize(ChatFolderSummaryDto{QStringLiteral("groups"), ChatFolderKind::Groups, QStringLiteral("Groups"), {}, 3, false, true}));
    for (const auto &custom : m_customFolders) {
        out.append(summarize(custom));
    }
    if (!m_folderOrder.isEmpty()) {
        QHash<QString, int> rank;
        for (int i = 0; i < m_folderOrder.size(); ++i) {
            rank.insert(m_folderOrder.at(i), i);
        }
        std::stable_sort(out.begin(), out.end(), [&rank](const ChatFolderSummaryDto &a, const ChatFolderSummaryDto &b) {
            const int ra = rank.value(a.id, 10000);
            const int rb = rank.value(b.id, 10000);
            return ra < rb;
        });
        for (int i = 0; i < out.size(); ++i) {
            out[i].position = i;
        }
    }
    return out;
}

QVector<MessageReaderDto> MockAlkemioBackend::listMessageReaders(const QString & /*roomId*/,
                                                                 const QString &messageId) const {
    return m_messageReaders.value(messageId);
}

void MockAlkemioBackend::reorderChatFolders(const QStringList &orderedIds,
                                            std::function<void(BackendResult<Unit>)> cb) {
    m_folderOrder = orderedIds;
    emit chatFoldersChanged();
    cb(BackendResult<Unit>::ok(Unit{}));
}

QVector<QuickSwitcherItemDto> MockAlkemioBackend::quickSwitcherSearch(const QString &query,
                                                                      int limit) const {
    const QString q = query.trimmed();
    QVector<QuickSwitcherItemDto> out;

    // Matching custom & built-in folders
    for (const auto &f : listChatFolders()) {
        if (f.kind == ChatFolderKind::All && q.isEmpty()) continue;
        if (!q.isEmpty() && !f.title.contains(q, Qt::CaseInsensitive)) continue;
        if (q.isEmpty() && f.kind != ChatFolderKind::Custom) continue;
        out.append(QuickSwitcherItemDto{
            .kind = QuickSwitcherKind::Folder,
            .id = f.id,
            .title = f.title,
            .subtitle = f.chatCount == 1
                            ? QStringLiteral("1 chat")
                            : QStringLiteral("%1 chats").arg(f.chatCount),
            .iconEmoji = f.iconEmoji,
            .unreadCount = f.unreadChatCount,
            .isMuted = false,
            .matchScore = 90,
        });
    }

    // Matching chats
    for (const auto &r : m_rooms) {
        if (r.isArchived) continue;
        if (!q.isEmpty() && !r.title.contains(q, Qt::CaseInsensitive) &&
            !r.lastMessagePreview.contains(q, Qt::CaseInsensitive)) {
            continue;
        }
        out.append(QuickSwitcherItemDto{
            .kind = QuickSwitcherKind::Chat,
            .id = r.id,
            .title = r.title,
            .subtitle = r.lastMessagePreview,
            .avatarMxc = r.avatarMxc,
            .avatarMonogram = r.avatarMonogram,
            .avatarColorIndex = r.avatarColorIndex,
            .unreadCount = static_cast<int>(r.unreadCount),
            .isMuted = r.isMuted,
            .matchScore = 100,
        });
    }

    if (out.size() > limit) {
        out.resize(limit);
    }
    return out;
}

void MockAlkemioBackend::createChatFolder(const QString &title,
                                          const QString &iconEmoji,
                                          const QStringList &roomIds,
                                          std::function<void(BackendResult<QString>)> cb) {
    const QString trimmed = title.trimmed();
    if (trimmed.isEmpty()) {
        cb(BackendResult<QString>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("empty folder title"), 0}));
        return;
    }
    for (const auto &f : m_customFolders) {
        if (f.title.compare(trimmed, Qt::CaseInsensitive) == 0) {
            cb(BackendResult<QString>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("duplicate folder name"), 0}));
            return;
        }
    }
    const QString id = QStringLiteral("folder-custom-%1").arg(++m_nextMsgSeq);
    m_customFolders.append(ChatFolderSummaryDto{
        .id = id,
        .kind = ChatFolderKind::Custom,
        .title = trimmed,
        .iconEmoji = iconEmoji.trimmed(),
        .position = static_cast<std::uint32_t>(4 + m_customFolders.size()),
        .isHidden = false,
        .showsUnreadCount = true,
    });
    for (auto &r : m_rooms) {
        if (roomIds.contains(r.id) && !r.folderIds.contains(id)) {
            r.folderIds.append(id);
        }
    }
    emit chatFoldersChanged();
    emit roomsUpdated(m_rooms);
    cb(BackendResult<QString>::ok(id));
}

void MockAlkemioBackend::updateChatFolder(const QString &folderId,
                                          const QString &title,
                                          const QString &iconEmoji,
                                          bool showsUnreadCount,
                                          std::function<void(BackendResult<Unit>)> cb) {
    for (auto &f : m_customFolders) {
        if (f.id == folderId) {
            if (!title.trimmed().isEmpty()) f.title = title.trimmed();
            f.iconEmoji = iconEmoji.trimmed();
            f.showsUnreadCount = showsUnreadCount;
            emit chatFoldersChanged();
            cb(BackendResult<Unit>::ok(Unit{}));
            return;
        }
    }
    cb(BackendResult<Unit>::err(BackendError{ErrorKind::NotFound, QStringLiteral("folder not found"), 0}));
}

void MockAlkemioBackend::deleteChatFolder(const QString &folderId,
                                          std::function<void(BackendResult<Unit>)> cb) {
    for (int i = 0; i < m_customFolders.size(); ++i) {
        if (m_customFolders.at(i).id == folderId) {
            m_customFolders.removeAt(i);
            for (auto &r : m_rooms) {
                r.folderIds.removeAll(folderId);
            }
            emit chatFoldersChanged();
            emit roomsUpdated(m_rooms);
            cb(BackendResult<Unit>::ok(Unit{}));
            return;
        }
    }
    cb(BackendResult<Unit>::err(BackendError{ErrorKind::NotFound, QStringLiteral("folder not found"), 0}));
}

void MockAlkemioBackend::setChatFolderMembership(const QString &folderId,
                                                 const QString &roomId,
                                                 bool isMember,
                                                 std::function<void(BackendResult<Unit>)> cb) {
    for (auto &r : m_rooms) {
        if (r.id == roomId) {
            if (isMember) {
                if (!r.folderIds.contains(folderId)) r.folderIds.append(folderId);
            } else {
                r.folderIds.removeAll(folderId);
            }
            emit chatFoldersChanged();
            emit roomsUpdated(m_rooms);
            cb(BackendResult<Unit>::ok(Unit{}));
            return;
        }
    }
    cb(BackendResult<Unit>::err(BackendError{ErrorKind::NotFound, QStringLiteral("room not found"), 0}));
}

void MockAlkemioBackend::markFolderRead(const QString &folderId,
                                        std::function<void(BackendResult<Unit>)> cb) {
    const auto members = cachedConversationsInFolder(folderId, false);
    QSet<QString> ids;
    for (const auto &m : members) ids.insert(m.id);
    for (auto &r : m_rooms) {
        if (ids.contains(r.id)) {
            r.unreadCount = 0;
            r.highlightCount = 0;
            r.isMarkedUnread = false;
        }
    }
    emit chatFoldersChanged();
    emit roomsUpdated(m_rooms);
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::editMessage(const QString &roomId,
                                     const QString &messageId,
                                     const QString &newBodyPlain,
                                     std::function<void(BackendResult<Unit>)> cb) {
    auto &items = m_timelines[roomId];
    for (auto &it : items) {
        if (it.id == messageId) {
            it.bodyPlain = newBodyPlain;
            it.isEdited = true;
            emit timelineUpdated(roomId);
            cb(BackendResult<Unit>::ok(Unit{}));
            return;
        }
    }
    cb(BackendResult<Unit>::err(BackendError{ErrorKind::NotFound, QStringLiteral("message not found"), 0}));
}

void MockAlkemioBackend::saveDraft(const QString &roomId,
                                   const QString &bodyPlain,
                                   const QString & /*replyToId*/) {
    for (auto &r : m_rooms) {
        if (r.id == roomId) {
            r.draftText = bodyPlain;
            emit roomsUpdated(m_rooms);
            return;
        }
    }
}

void MockAlkemioBackend::clearDraft(const QString &roomId) {
    for (auto &r : m_rooms) {
        if (r.id == roomId) {
            if (!r.draftText.isEmpty()) {
                r.draftText.clear();
                emit roomsUpdated(m_rooms);
            }
            return;
        }
    }
}

QVector<TimelineItemDto> MockAlkemioBackend::cachedTimeline(const QString &roomId) const {
    auto items = m_timelines.value(roomId);
    for (auto &it : items) {
        if (it.isSelf && it.sendState == SendState::Sent && !m_messageReaders.value(it.id).isEmpty()) {
            it.isReadByPeer = true;
        }
    }
    return items;
}

QVector<TimelineItemDto> MockAlkemioBackend::cachedThreadReplies(const QString & /*roomId*/,
                                                                 const QString &rootMessageId) const {
    return m_threadReplies.value(rootMessageId);
}

void MockAlkemioBackend::sendThreadReply(const QString &roomId,
                                         const QString &rootMessageId,
                                         const QString &plainText,
                                         std::function<void(BackendResult<TimelineItemDto>)> cb) {
    if (plainText.trimmed().isEmpty()) {
        cb(BackendResult<TimelineItemDto>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("empty reply"), 0}));
        return;
    }
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    TimelineItemDto item{
        .id = QStringLiteral("msg-thread-local-%1").arg(++m_nextMsgSeq),
        .roomId = roomId,
        .senderId = QStringLiteral("actor-self"),
        .senderName = QStringLiteral("Alex Mercer"),
        .senderAvatarMonogram = QStringLiteral("AM"),
        .senderAvatarColorIndex = 0,
        .isSelf = true,
        .timestampMs = now,
        .bodyPlain = plainText,
        .threadRootId = rootMessageId,
        .sendState = SendState::Sent,
    };
    m_threadReplies[rootMessageId].append(item);
    for (auto &msg : m_timelines[roomId]) {
        if (msg.id == rootMessageId) {
            msg.threadReplyCount = static_cast<int>(m_threadReplies[rootMessageId].size());
            break;
        }
    }
    emit timelineUpdated(roomId);
    cb(BackendResult<TimelineItemDto>::ok(item));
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
    QString replySender;
    QString replySnippet;
    if (!replyToId.isEmpty()) {
        const auto &roomMsgs = m_timelines.value(roomId);
        for (const auto &parent : roomMsgs) {
            if (parent.id == replyToId) {
                replySender = parent.senderName;
                replySnippet = parent.bodyPlain.isEmpty() ? parent.mediaFilename : parent.bodyPlain;
                break;
            }
        }
    }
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
        .replyPreviewSender = replySender,
        .replyPreviewSnippet = replySnippet,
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
                    m_reactionUsageCounts[emojiKey] += 1;
                }
                break;
            }
        }
        if (!found) {
            item.reactions.append(ReactionGroupDto{emojiKey, 1, true, QStringLiteral("rx-local"), {QStringLiteral("You")}});
            m_reactionUsageCounts[emojiKey] += 1;
        }
        emit timelineUpdated(roomId);
        cb(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    // Also support reacting directly to thread replies in mock mode
    for (auto it = m_threadReplies.begin(); it != m_threadReplies.end(); ++it) {
        for (auto &item : it.value()) {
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
                        m_reactionUsageCounts[emojiKey] += 1;
                    }
                    break;
                }
            }
            if (!found) {
                item.reactions.append(ReactionGroupDto{emojiKey, 1, true, QStringLiteral("rx-thread-local"), {QStringLiteral("You")}});
                m_reactionUsageCounts[emojiKey] += 1;
            }
            emit timelineUpdated(roomId);
            cb(BackendResult<Unit>::ok(Unit{}));
            return;
        }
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
                                      std::function<void(BackendResult<bool>)> cb) {
    bool found = false;
    for (auto &room : m_rooms) {
        if (room.id == roomId) {
            room.unreadCount = 0;
            room.highlightCount = 0;
            room.isMarkedUnread = false;
            found = true;
            emit roomsUpdated(m_rooms);
            break;
        }
    }
    cb(BackendResult<bool>::ok(found));
}

void MockAlkemioBackend::markRead(const QString &roomId,
                                  const QString &eventId,
                                  bool isPrivate,
                                  const std::optional<QString> &threadRootId,
                                  std::function<void(BackendResult<Unit>)> cb) {
    if (m_nextError) {
        const auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<Unit>::err(err));
        return;
    }
    m_recordedMarkReadCalls.append(
        RecordedMarkReadCall{roomId, eventId, isPrivate, threadRootId});
    cb(BackendResult<Unit>::ok(Unit{}));
}

QHash<QString, PresenceState> MockAlkemioBackend::cachedActorPresence() const {
    return m_actorPresence;
}

void MockAlkemioBackend::refreshActorPresence(
    const QString &actorId,
    std::function<void(BackendResult<std::optional<PresenceState>>)> cb) {
    m_refreshedPresenceActorIds.append(actorId);
    if (m_nextError) {
        const auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<std::optional<PresenceState>>::err(err));
        return;
    }
    if (m_actorPresence.contains(actorId)) {
        cb(BackendResult<std::optional<PresenceState>>::ok(m_actorPresence.value(actorId)));
    } else {
        cb(BackendResult<std::optional<PresenceState>>::ok(std::nullopt));
    }
}

void MockAlkemioBackend::setActorPresenceForTest(const QString &actorId,
                                                 PresenceState state,
                                                 bool emitSignal) {
    m_actorPresence.insert(actorId, state);
    for (auto &room : m_rooms) {
        if (room.kind == RoomKind::Direct && !room.isAiAssistant && room.directPeerId == actorId) {
            room.peerPresence = state;
        }
    }
    if (emitSignal) {
        emit presenceUpdated();
    }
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

void MockAlkemioBackend::setRoomArchived(const QString &roomId,
                                         bool archived,
                                         std::function<void(BackendResult<Unit>)> cb) {
    for (auto &room : m_rooms) {
        if (room.id == roomId) {
            room.isArchived = archived;
            emit roomsUpdated(m_rooms);
            break;
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::updateAppPreferences(const AppPreferencesDto &prefs,
                                              std::function<void(BackendResult<AppPreferencesDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<AppPreferencesDto>::err(err));
        return;
    }
    m_preferences = prefs;
    emit appPreferencesChanged(m_preferences);
    cb(BackendResult<AppPreferencesDto>::ok(m_preferences));
}

int MockAlkemioBackend::effectiveBadgeCount() const {
    const BadgeSummary b = badgeSummary();
    switch (m_preferences.badgeMode) {
    case AppBadgeMode::UnreadMessages: return b.unreadMessages;
    case AppBadgeMode::UnreadChats: return b.unreadChats;
    case AppBadgeMode::Off: return 0;
    }
    return b.unreadMessages;
}

QStringList MockAlkemioBackend::topReactionEmojis(int limit) const {
    if (limit <= 0) {
        return {};
    }
    QVector<QPair<QString, int>> ranked;
    ranked.reserve(m_reactionUsageCounts.size());
    for (auto it = m_reactionUsageCounts.cbegin(); it != m_reactionUsageCounts.cend(); ++it) {
        if (it.value() > 0 && !it.key().trimmed().isEmpty()) {
            ranked.append({it.key(), it.value()});
        }
    }
    std::sort(ranked.begin(), ranked.end(), [](const auto &a, const auto &b) {
        if (a.second != b.second) {
            return a.second > b.second;
        }
        return a.first < b.first;
    });
    QStringList out;
    out.reserve(limit);
    for (const auto &entry : ranked) {
        if (out.size() >= limit) {
            break;
        }
        out.append(entry.first);
    }
    const QStringList defaults = AlkemioBackend::topReactionEmojis(6);
    for (const auto &fallback : defaults) {
        if (out.size() >= limit) {
            break;
        }
        if (!out.contains(fallback)) {
            out.append(fallback);
        }
    }
    return out;
}

QVector<ScreenShareSourceDto> MockAlkemioBackend::screenShareSources() const {
    return {
        ScreenShareSourceDto{QStringLiteral("screen-1"), QStringLiteral("Primary Display (2560 × 1440)"),
                             QStringLiteral("screen"), QStringLiteral("Built-in / Main monitor"), 0},
        ScreenShareSourceDto{QStringLiteral("screen-2"), QStringLiteral("External Display (3840 × 2160)"),
                             QStringLiteral("screen"), QStringLiteral("Studio 4K"), 1},
        ScreenShareSourceDto{QStringLiteral("win-1"), QStringLiteral("Alkemio Design Specs — Firefox"),
                             QStringLiteral("window"), QStringLiteral("Browser window"), 2},
        ScreenShareSourceDto{QStringLiteral("win-2"), QStringLiteral("alkemio-core — Terminal"),
                             QStringLiteral("window"), QStringLiteral("Developer terminal"), 3},
    };
}

void MockAlkemioBackend::listAlkemioNotifications(int first,
                                                  const QString & /*after*/,
                                                  std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cb) {
    AlkemioNotificationsPageDto page;
    int unread = 0;
    for (const auto &it : m_alkemioNotifications) {
        if (!it.isRead) {
            ++unread;
        }
        if (page.items.size() < qMax(1, first)) {
            page.items.append(it);
        }
    }
    page.unreadCount = unread;
    page.hasNextPage = false;
    cb(BackendResult<AlkemioNotificationsPageDto>::ok(std::move(page)));
}

void MockAlkemioBackend::markAlkemioNotificationsRead(const QStringList &ids,
                                                      std::function<void(BackendResult<int>)> cb) {
    ++m_markAlkemioNotificationsReadCalls;
    m_lastMarkedNotificationReadIds = ids;
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<int>::err(err));
        return;
    }
    for (auto &it : m_alkemioNotifications) {
        if (!it.isRead && ids.contains(it.id)) {
            it.isRead = true;
        }
    }
    int unreadRemaining = 0;
    for (const auto &it : m_alkemioNotifications) {
        if (!it.isRead) {
            ++unreadRemaining;
        }
    }
    cb(BackendResult<int>::ok(unreadRemaining));
}

void MockAlkemioBackend::markAlkemioNotificationsUnread(const QStringList &ids,
                                                        std::function<void(BackendResult<int>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<int>::err(err));
        return;
    }
    for (auto &it : m_alkemioNotifications) {
        if (it.isRead && ids.contains(it.id)) {
            it.isRead = false;
        }
    }
    int unreadRemaining = 0;
    for (const auto &it : m_alkemioNotifications) {
        if (!it.isRead) {
            ++unreadRemaining;
        }
    }
    cb(BackendResult<int>::ok(unreadRemaining));
}

void MockAlkemioBackend::getActorProfile(const QString &actorId,
                                         std::function<void(BackendResult<ActorProfileDto>)> cb) {
    if (m_actorProfiles.contains(actorId)) {
        cb(BackendResult<ActorProfileDto>::ok(m_actorProfiles.value(actorId)));
        return;
    }
    cb(BackendResult<ActorProfileDto>::err(BackendError{ErrorKind::NotFound, QStringLiteral("profile not found"), 0}));
}

void MockAlkemioBackend::getMyProfile(std::function<void(BackendResult<ActorProfileDto>)> cb) {
    getActorProfile(QStringLiteral("actor-self"), std::move(cb));
}

void MockAlkemioBackend::updateMyProfile(const UpdateActorProfileInputDto &input,
                                         std::function<void(BackendResult<ActorProfileDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<ActorProfileDto>::err(err));
        return;
    }
    auto profile = m_actorProfiles.value(QStringLiteral("actor-self"));
    if (input.displayName) {
        profile.displayName = input.displayName->trimmed();
        const QStringList parts = profile.displayName.split(QLatin1Char(' '), Qt::SkipEmptyParts);
        if (parts.size() >= 2) {
            profile.avatarMonogram = (parts.first().left(1) + parts.last().left(1)).toUpper();
        } else if (!parts.isEmpty()) {
            profile.avatarMonogram = parts.first().left(2).toUpper();
        }
    }
    if (input.tagline) profile.tagline = input.tagline->trimmed();
    if (input.description) profile.description = input.description->trimmed();
    if (input.handle) profile.handle = input.handle->trimmed();
    if (input.phone) profile.phone = input.phone->trimmed();
    m_actorProfiles.insert(QStringLiteral("actor-self"), profile);
    cb(BackendResult<ActorProfileDto>::ok(profile));
}

void MockAlkemioBackend::uploadMyAvatar(const QByteArray &bytes,
                                        const QString & /*mimeType*/,
                                        const QString & /*filename*/,
                                        double /*aspectRatio*/,
                                        std::function<void(BackendResult<ActorProfileDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<ActorProfileDto>::err(err));
        return;
    }
    if (bytes.isEmpty()) {
        cb(BackendResult<ActorProfileDto>::err(
            BackendError{ErrorKind::InvalidArgument, QStringLiteral("empty avatar"), 0}));
        return;
    }
    auto profile = m_actorProfiles.value(QStringLiteral("actor-self"));
    const QString mxc = QStringLiteral("mxc://alkem.io/avatar-self-%1").arg(++m_avatarUploadSeq);
    const QString tmpPath = QDir::temp().filePath(
        QStringLiteral("alkemio-mock-avatar-%1-%2.img")
            .arg(QCoreApplication::applicationPid())
            .arg(m_avatarUploadSeq));
    QFile f(tmpPath);
    if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        f.write(bytes);
        f.close();
        m_mediaPaths.insert(mxc, tmpPath);
    } else {
        m_mediaPaths.insert(mxc, QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png"));
    }
    profile.avatarMxcUri = mxc;
    m_actorProfiles.insert(QStringLiteral("actor-self"), profile);
    cb(BackendResult<ActorProfileDto>::ok(profile));
}

void MockAlkemioBackend::removeMyAvatar(std::function<void(BackendResult<ActorProfileDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<ActorProfileDto>::err(err));
        return;
    }
    auto profile = m_actorProfiles.value(QStringLiteral("actor-self"));
    profile.avatarMxcUri.clear();
    m_actorProfiles.insert(QStringLiteral("actor-self"), profile);
    cb(BackendResult<ActorProfileDto>::ok(profile));
}

void MockAlkemioBackend::getAccountPrivacySettings(
    std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<AccountPrivacySettingsDto>::err(err));
        return;
    }
    cb(BackendResult<AccountPrivacySettingsDto>::ok(m_accountPrivacy));
}

void MockAlkemioBackend::updateAccountPrivacySettings(
    const AccountPrivacySettingsDto &settings,
    std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<AccountPrivacySettingsDto>::err(err));
        return;
    }
    m_accountPrivacy = settings;
    cb(BackendResult<AccountPrivacySettingsDto>::ok(m_accountPrivacy));
}

void MockAlkemioBackend::roomSharedContentCounts(
    const QString &roomId,
    std::function<void(BackendResult<SharedContentCountsDto>)> cb) {
    SharedContentCountsDto counts;
    const auto items = m_sharedContent.value(roomId);
    for (const auto &it : items) {
        switch (it.kind) {
        case SharedContentKind::Media: ++counts.mediaCount; break;
        case SharedContentKind::Files: ++counts.filesCount; break;
        case SharedContentKind::Links: ++counts.linksCount; break;
        }
    }
    cb(BackendResult<SharedContentCountsDto>::ok(counts));
}

void MockAlkemioBackend::listRoomSharedContent(
    const QString &roomId,
    SharedContentKind kind,
    std::optional<std::int64_t> beforeTsMs,
    int limit,
    std::function<void(BackendResult<QVector<SharedContentItemDto>>)> cb) {
    QVector<SharedContentItemDto> filtered;
    const auto all = m_sharedContent.value(roomId);
    for (const auto &it : all) {
        if (it.kind != kind) {
            continue;
        }
        if (beforeTsMs && it.timestampMs >= *beforeTsMs) {
            continue;
        }
        filtered.append(it);
    }
    std::sort(filtered.begin(), filtered.end(), [](const auto &a, const auto &b) {
        return a.timestampMs > b.timestampMs;
    });
    if (limit > 0 && filtered.size() > limit) {
        filtered.resize(limit);
    }
    cb(BackendResult<QVector<SharedContentItemDto>>::ok(std::move(filtered)));
}

NotificationDecisionDto MockAlkemioBackend::evaluateDesktopNotification(const AppPreferencesDto &prefs,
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
    NotificationDecisionDto d;
    if (isSelf || roomIsMuted || roomIsArchived) {
        return d;
    }
    if (!prefs.notificationsEnabled || prefs.notificationScope == NotificationScope::Nothing) {
        return d;
    }
    if (prefs.notificationScope == NotificationScope::MentionsAndPeople &&
        roomKind != RoomKind::Direct && !mentionsMe) {
        return d;
    }
    d.showBanner = !isOpenFocusedRoom;
    const bool allowSoundHere = !isOpenFocusedRoom || prefs.playSoundInOpenChat;
    const bool mutedByCall = isInActiveCall && prefs.muteSoundsInCall;
    d.playSound = prefs.playSound && prefs.sound != NotificationSound::None && allowSoundHere && !mutedByCall;
    d.sound = d.playSound ? prefs.sound : NotificationSound::None;
    d.bannerTitle = (roomKind == RoomKind::Direct) ? senderName : roomTitle;
    if (!prefs.showMessagePreview) {
        d.bannerBody = QStringLiteral("New message");
    } else if (roomKind == RoomKind::Direct || senderName.trimmed().isEmpty()) {
        d.bannerBody = messagePreview;
    } else {
        d.bannerBody = QStringLiteral("%1: %2").arg(senderName, messagePreview);
    }
    return d;
}

PushRouteTargetDto MockAlkemioBackend::routePushUrl(const QString &rawUrl,
                                                    const QString & /*homeserverUrl*/) const {
    const QString trimmed = rawUrl.trimmed();
    if (trimmed.isEmpty()) {
        return {};
    }
    if (trimmed.contains(QLatin1String("/chats/"))) {
        const QString tail = trimmed.section(QLatin1String("/chats/"), -1).section(QLatin1Char('?'), 0, 0);
        if (!tail.isEmpty()) {
            return {PushRouteKind::OpenChat, tail, trimmed};
        }
    }
    if (trimmed.startsWith(QLatin1String("https://")) || trimmed.startsWith(QLatin1String("http://"))) {
        return {PushRouteKind::OpenExternalUrl, {}, trimmed};
    }
    return {};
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

namespace {

QVariantMap makeMockRun(const QString &text, const QVariantList &marks = {}) {
    QVariantMap run;
    run.insert(QStringLiteral("text"), text);
    run.insert(QStringLiteral("marks"), marks);
    run.insert(QStringLiteral("attributes"), QVariantMap{});
    return run;
}

QVariantMap makeMockMark(const QString &kind, const QString &href = {}) {
    QVariantMap m;
    m.insert(QStringLiteral("kind"), kind);
    if (!href.isEmpty()) {
        m.insert(QStringLiteral("href"), href);
    }
    return m;
}

QVariantMap makeMockParagraph(int idx,
                              const QString &kind,
                              const QVariantList &runs,
                              int start,
                              int end,
                              const QVariantMap &attrs = {},
                              const QVariantList &list = {},
                              int quoteDepth = 0) {
    QVariantMap p;
    p.insert(QStringLiteral("path"), QVariantList{idx});
    p.insert(QStringLiteral("kind"), kind);
    p.insert(QStringLiteral("attributes"), attrs);
    p.insert(QStringLiteral("start"), start);
    p.insert(QStringLiteral("end"), end);
    p.insert(QStringLiteral("list"), list);
    p.insert(QStringLiteral("showMarker"), !list.isEmpty());
    p.insert(QStringLiteral("quoteDepth"), quoteDepth);
    p.insert(QStringLiteral("runs"), runs);
    return p;
}

class MockMemoSessionBridge final : public MemoSessionBridge {
public:
    MockMemoSessionBridge(QString docId, QString title, bool viewOnly, MockAlkemioBackend *owner)
        : m_sessionId(QStringLiteral("mock-session-%1").arg(docId)),
          m_docId(std::move(docId)),
          m_title(std::move(title)),
          m_owner(owner) {
        m_status.phase = QStringLiteral("live");
        m_status.save = QStringLiteral("saved");
        m_status.editable = !viewOnly;
        m_status.viewOnly = viewOnly;
        m_status.users = 2;
        if (m_docId == QLatin1String("doc-memo-empty")) {
            m_empty = true;
            m_hasTable = false;
        } else {
            seedInitialBlocks();
        }
    }

    QString sessionId() const override { return m_sessionId; }
    QString documentId() const override { return m_docId; }
    BackendResult<CollabStatusDto> status() const override { return BackendResult<CollabStatusDto>::ok(m_status); }

    BackendResult<QVariantMap> snapshotVariant() const override {
        QVariantMap snap;
        snap.insert(QStringLiteral("revision"), static_cast<qulonglong>(m_revision));
        snap.insert(QStringLiteral("segments"), buildSegments());
        snap.insert(QStringLiteral("collaborators"), buildCollaborators());
        snap.insert(QStringLiteral("canUndo"), !m_undoStack.isEmpty());
        snap.insert(QStringLiteral("canRedo"), !m_redoStack.isEmpty());
        return BackendResult<QVariantMap>::ok(snap);
    }

    BackendResult<Unit> replace(quint64 revision,
                                int segment,
                                int cell,
                                int anchorOffset,
                                int headOffset,
                                const QString &text) override {
        if (!m_status.editable) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Forbidden, QStringLiteral("read-only"), 0});
        }
        if (revision != m_revision) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("stale memo revision"), 0});
        }
        if (text.contains(QChar(0xFFFC))) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("memo attachments require a structural edit"), 0});
        }
        QString normalized = text;
        normalized.replace(QLatin1String("\r\n"), QLatin1String("\n"));
        normalized.replace(QLatin1Char('\r'), QLatin1Char('\n'));
        const int lo = qMin(anchorOffset, headOffset);
        const int hi = qMax(anchorOffset, headOffset);

        // Mirrors Rust `alkemio-collab` (`d730287`) atomic `MemoCommand::Replace`:
        // supports empty Memo, single-paragraph edits, cross-paragraph joins, `\u2028` hardBreak,
        // and multi-line `\n` paste in a single transaction!
        if (m_empty) {
            if (segment != 0 || cell >= 0 || lo != 0 || hi != 0) {
                return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("memo edit range out of bounds"), 0});
            }
            pushUndo();
            m_empty = false;
            m_flowText = normalized;
            rebuildParagraphsFromText();
            bumpRevision();
            return BackendResult<Unit>::ok(Unit{});
        }

        if (segment == 0 && cell < 0) {
            if (lo < 0 || hi > m_flowText.size()) {
                return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("memo edit range out of bounds"), 0});
            }
            pushUndo();
            m_flowText.replace(lo, hi - lo, normalized);
            rebuildParagraphsFromText();
            bumpRevision();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (segment == 1 && cell >= 0 && cell < m_tableCells.size()) {
            QString &cellText = m_tableCells[cell];
            if (lo < 0 || hi > cellText.size()) {
                return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("memo cell range out of bounds"), 0});
            }
            pushUndo();
            cellText.replace(lo, hi - lo, normalized);
            bumpRevision();
            return BackendResult<Unit>::ok(Unit{});
        }
        return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("invalid memo target"), 0});
    }

    BackendResult<Unit> format(quint64 revision,
                               int /*segment*/,
                               int /*cell*/,
                               int /*anchorOffset*/,
                               int /*headOffset*/,
                               const QString & /*markKind*/,
                               const QString & /*href*/,
                               bool /*enabled*/) override {
        if (!m_status.editable) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Forbidden, QStringLiteral("read-only"), 0});
        }
        if (revision != m_revision) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("stale memo revision"), 0});
        }
        pushUndo();
        bumpRevision();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> split(quint64 revision, int segment, int cell, int offset) override {
        if (!m_status.editable) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Forbidden, QStringLiteral("read-only"), 0});
        }
        if (revision != m_revision) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("stale memo revision"), 0});
        }
        if (m_empty) {
            pushUndo();
            m_empty = false;
            m_flowText = QStringLiteral("\n");
            rebuildParagraphsFromText();
            bumpRevision();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (segment == 0 && cell < 0) {
            if (offset < 0 || offset > m_flowText.size()) {
                return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("split offset out of range"), 0});
            }
            pushUndo();
            m_flowText.insert(offset, QLatin1Char('\n'));
            rebuildParagraphsFromText();
            bumpRevision();
            return BackendResult<Unit>::ok(Unit{});
        }
        return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("invalid split target"), 0});
    }

    BackendResult<Unit> splice(quint64 revision,
                               const QVector<quint32> & /*parent*/,
                               quint32 index,
                               quint32 deleteCount,
                               const QVariantList &nodes) override {
        if (!m_status.editable) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Forbidden, QStringLiteral("read-only"), 0});
        }
        if (revision != m_revision) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("stale memo revision"), 0});
        }
        // Enforce schema.rs:330 — ONLY `text` nodes may carry non-empty `runs`.
        for (const auto &v : nodes) {
            const QVariantMap nm = v.toMap();
            const QString kind = nm.value(QStringLiteral("kind")).toString();
            const QVariantList runs = nm.value(QStringLiteral("runs")).toList();
            if (kind != QLatin1String("text") && !runs.isEmpty()) {
                return BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("only text nodes carry text runs"), 0});
            }
        }

        pushUndo();
        m_empty = false;
        QStringList lines = m_flowText.split(QLatin1Char('\n'), Qt::KeepEmptyParts);
        const int startIdx = qBound(0, static_cast<int>(index), lines.size());
        const int delCnt = qBound(0, static_cast<int>(deleteCount), lines.size() - startIdx);

        QStringList insertedLines;
        bool sawTable = false;
        bool sawDivider = false;
        QString currentPara;
        bool inPara = false;
        auto flushPara = [&]() {
            if (inPara) {
                insertedLines.append(currentPara);
                currentPara.clear();
                inPara = false;
            }
        };
        for (const auto &v : nodes) {
            const QVariantMap nm = v.toMap();
            const QString kind = nm.value(QStringLiteral("kind")).toString();
            if (kind == QLatin1String("table")) {
                sawTable = true;
            } else if (kind == QLatin1String("divider")) {
                sawDivider = true;
            } else if (kind == QLatin1String("paragraph") || kind == QLatin1String("heading") || kind == QLatin1String("codeBlock")) {
                flushPara();
                inPara = true;
            } else if (kind == QLatin1String("hardBreak")) {
                if (inPara) currentPara.append(QChar(0x2028));
            } else if (kind == QLatin1String("text")) {
                for (const auto &rv : nm.value(QStringLiteral("runs")).toList()) {
                    currentPara.append(rv.toMap().value(QStringLiteral("text")).toString());
                }
            }
        }
        flushPara();

        if (sawTable) {
            m_hasTable = true;
        } else if (sawDivider) {
            lines.insert(startIdx, QString(QChar(0xFFFC)));
            m_flowText = lines.join(QLatin1Char('\n'));
            rebuildParagraphsFromText();
        } else if (delCnt > 0 || !insertedLines.isEmpty()) {
            for (int i = 0; i < delCnt; ++i) {
                lines.removeAt(startIdx);
            }
            for (int i = 0; i < insertedLines.size(); ++i) {
                lines.insert(startIdx + i, insertedLines.at(i));
            }
            m_flowText = lines.join(QLatin1Char('\n'));
            rebuildParagraphsFromText();
        }
        bumpRevision();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> undo(quint64 revision) override {
        if (revision != m_revision) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("stale memo revision"), 0});
        }
        if (m_undoStack.isEmpty()) {
            return BackendResult<Unit>::ok(Unit{});
        }
        m_redoStack.append(m_flowText);
        m_flowText = m_undoStack.takeLast();
        rebuildParagraphsFromText();
        bumpRevision();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> redo(quint64 revision) override {
        if (revision != m_revision) {
            return BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("stale memo revision"), 0});
        }
        if (m_redoStack.isEmpty()) {
            return BackendResult<Unit>::ok(Unit{});
        }
        m_undoStack.append(m_flowText);
        m_flowText = m_redoStack.takeLast();
        rebuildParagraphsFromText();
        bumpRevision();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> setSelection(quint64 /*revision*/,
                                     bool /*hasSelection*/,
                                     int /*segment*/,
                                     int /*cell*/,
                                     int /*anchorOffset*/,
                                     int /*headOffset*/) override {
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> retry() override {
        m_status.phase = QStringLiteral("live");
        m_status.save = QStringLiteral("saved");
        m_status.banner.clear();
        m_status.editable = !m_status.viewOnly;
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> reloadSaved() override {
        seedInitialBlocks();
        m_status.phase = QStringLiteral("live");
        m_status.save = QStringLiteral("saved");
        m_status.banner.clear();
        m_status.hasUnsavedEdits = false;
        m_status.editable = !m_status.viewOnly;
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> closeWindow() override {
        m_status.phase = QStringLiteral("closed");
        m_status.hasUnsavedEdits = false;
        return BackendResult<Unit>::ok(Unit{});
    }

    void park() override { ++m_parkCount; }
    int parkCountForTest() const override { return m_parkCount; }
    void simulateRemotePrependForTest(const QString &prefix) override {
        if (m_empty) {
            m_empty = false;
            m_flowText = prefix;
        } else {
            m_flowText.prepend(prefix);
        }
        rebuildParagraphsFromText();
        ++m_revision;
    }

    BackendResult<QString> exportMarkdown() const override {
        QString out = QStringLiteral("# %1\n\n%2\n").arg(m_title, m_flowText);
        if (m_hasTable) {
            out.append(QStringLiteral("\n| Milestone | Owner | Status |\n| --- | --- | --- |\n"
                                      "| Accessibility audit | Maya Lin | Ready |\n"
                                      "| Native Memo editor | Elena Novak | In review |\n"));
        }
        return BackendResult<QString>::ok(out);
    }

    void persist(std::function<void(BackendResult<Unit>)> cb) override {
        m_status.save = QStringLiteral("saved");
        m_status.hasUnsavedEdits = false;
        emitChanged();
        cb(BackendResult<Unit>::ok(Unit{}));
    }

    void exportPdf(std::function<void(BackendResult<QByteArray>)> cb) override {
        cb(BackendResult<QByteArray>::ok(QByteArray("%PDF-1.4\n% Alkemio Memo Demo Export\n%%EOF\n")));
    }

    void setSimulatedBannerForTest(const QString &banner) override {
        m_status.banner = banner;
        const bool blocksEditing =
            banner == QLatin1String("documentDeleted") ||
            banner == QLatin1String("unavailable") ||
            banner == QLatin1String("editsNotSaved") ||
            banner == QLatin1String("sizeLimit") ||
            banner == QLatin1String("contentRefused") ||
            banner == QLatin1String("accessChangedWithLocalEdits") ||
            banner == QLatin1String("singleEditor") ||
            banner == QLatin1String("noEditPermission") ||
            banner == QLatin1String("roomFull");
        m_status.editable = !m_status.viewOnly && !blocksEditing;
        if (banner == QLatin1String("editsNotSaved") ||
            banner == QLatin1String("sizeLimit") ||
            banner == QLatin1String("accessChangedWithLocalEdits")) {
            m_status.hasUnsavedEdits = true;
            m_status.save = QStringLiteral("delayed");
        }
        emitChanged();
    }

private:
    void seedInitialBlocks() {
        const QString p0 = QStringLiteral("Climate Lab Policy Sprint — 2026 Brief");
        const QString p1 = QStringLiteral("Align municipal climate benchmarks and native Clarity accessibility checks before Friday's stakeholder review.");
        const QString p2 = QStringLiteral("Key deliverables");
        const QString p3 = QStringLiteral("Verify contrast ratios across Light, Dark, and High Contrast tokens");
        const QString p4 = QStringLiteral("Confirm live Memo collaboration with zero WebView overhead");
        const QString p5 = QStringLiteral("Rollout sequence");
        const QString p6 = QStringLiteral("Validate desktop pop-out windows and keyboard scopes");
        const QString p7 = QStringLiteral("Verify mobile and tablet adaptive reading columns");
        const QString p8 = QStringLiteral("Capture post-commit Visual QA baselines in Light and Dark");
        const QString p9 = QStringLiteral("Notes & verification");
        const QString p10 = QStringLiteral("Shared decisions stay grounded in real community workflows.");
        const QString p11 = QStringLiteral("All three shortlisted basins now share a common tidal baseline and quarterly dike-inspection schedule.");
        m_flowText = QStringList{p0, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11}.join(QLatin1Char('\n'));

        int pos = 0;
        m_paragraphs.clear();
        auto addP = [&](int idx, const QString &kind, const QString &line, const QVariantList &runs,
                        const QVariantMap &attrs = {}, const QVariantList &list = {}, int quoteDepth = 0) {
            const int end = pos + line.size();
            m_paragraphs.append(makeMockParagraph(idx, kind, runs, pos, end, attrs, list, quoteDepth));
            pos = end + 1;
        };
        addP(0, QStringLiteral("heading"), p0, {makeMockRun(p0)}, {{QStringLiteral("level"), 1}});
        addP(1, QStringLiteral("paragraph"), p1, {
            makeMockRun(QStringLiteral("Align municipal climate benchmarks and ")),
            makeMockRun(QStringLiteral("native Clarity accessibility checks"), {makeMockMark(QStringLiteral("bold"))}),
            makeMockRun(QStringLiteral(" before Friday's ")),
            makeMockRun(QStringLiteral("stakeholder review"), {makeMockMark(QStringLiteral("highlight"))}),
            makeMockRun(QStringLiteral(".")),
        });
        addP(2, QStringLiteral("heading"), p2, {makeMockRun(p2)}, {{QStringLiteral("level"), 2}});
        addP(3, QStringLiteral("paragraph"), p3, {makeMockRun(p3)}, {},
             {QVariantMap{{QStringLiteral("kind"), QStringLiteral("bulletList")}, {QStringLiteral("index"), 0}, {QStringLiteral("start"), 1}}});
        addP(4, QStringLiteral("paragraph"), p4, {makeMockRun(p4)}, {},
             {QVariantMap{{QStringLiteral("kind"), QStringLiteral("bulletList")}, {QStringLiteral("index"), 1}, {QStringLiteral("start"), 1}}});
        addP(5, QStringLiteral("heading"), p5, {makeMockRun(p5)}, {{QStringLiteral("level"), 3}});
        addP(6, QStringLiteral("paragraph"), p6, {makeMockRun(p6)}, {},
             {QVariantMap{{QStringLiteral("kind"), QStringLiteral("orderedList")}, {QStringLiteral("index"), 0}, {QStringLiteral("start"), 1}}});
        addP(7, QStringLiteral("paragraph"), p7, {makeMockRun(p7)}, {},
             {QVariantMap{{QStringLiteral("kind"), QStringLiteral("orderedList")}, {QStringLiteral("index"), 1}, {QStringLiteral("start"), 1}}});
        addP(8, QStringLiteral("paragraph"), p8, {makeMockRun(p8)}, {},
             {QVariantMap{{QStringLiteral("kind"), QStringLiteral("orderedList")}, {QStringLiteral("index"), 2}, {QStringLiteral("start"), 1}}});
        addP(9, QStringLiteral("heading"), p9, {makeMockRun(p9)}, {{QStringLiteral("level"), 4}});
        addP(10, QStringLiteral("paragraph"), p10, {makeMockRun(p10, {makeMockMark(QStringLiteral("italic"))})}, {}, {}, 1);
        addP(11, QStringLiteral("paragraph"), p11, {makeMockRun(p11)});

        m_hasTable = true;
        m_tableCells = {
            QStringLiteral("Milestone"), QStringLiteral("Owner"), QStringLiteral("Status"),
            QStringLiteral("Accessibility audit"), QStringLiteral("Maya Lin"), QStringLiteral("Ready"),
            QStringLiteral("Native Memo editor"), QStringLiteral("Elena Novak"), QStringLiteral("In review"),
        };
    }

    void rebuildParagraphsFromText() {
        const QStringList lines = m_flowText.split(QLatin1Char('\n'));
        m_paragraphs.clear();
        int pos = 0;
        for (int i = 0; i < lines.size(); ++i) {
            const QString &line = lines.at(i);
            const int end = pos + line.size();
            const QString kind = (i == 0) ? QStringLiteral("heading") : QStringLiteral("paragraph");
            const QVariantMap attrs = (i == 0) ? QVariantMap{{QStringLiteral("level"), 1}} : QVariantMap{};
            m_paragraphs.append(makeMockParagraph(i, kind, {makeMockRun(line)}, pos, end, attrs));
            pos = end + 1;
        }
    }

    QVariantList buildSegments() const {
        if (m_empty) {
            return {};
        }
        // Emit trailing `\n` matching Rust `alkemio-collab::memo::flow::append` (`flow.rs:243`).
        QVariantMap flow;
        flow.insert(QStringLiteral("text"), m_flowText + QLatin1Char('\n'));
        flow.insert(QStringLiteral("paragraphs"), m_paragraphs);
        QVariantMap seg0;
        seg0.insert(QStringLiteral("kind"), QStringLiteral("flow"));
        seg0.insert(QStringLiteral("flow"), flow);
        QVariantList segs{seg0};

        if (m_hasTable) {
            QVariantList cells;
            for (int r = 0; r < 3; ++r) {
                for (int c = 0; c < 3; ++c) {
                    const int idx = r * 3 + c;
                    const QString txt = (idx < m_tableCells.size()) ? m_tableCells.at(idx) : QString();
                    QVariantMap cellFlow;
                    cellFlow.insert(QStringLiteral("text"), txt + QLatin1Char('\n'));
                    cellFlow.insert(QStringLiteral("paragraphs"), QVariantList{
                        makeMockParagraph(0, QStringLiteral("paragraph"), {makeMockRun(txt)}, 0, txt.size())
                    });
                    QVariantMap cm;
                    cm.insert(QStringLiteral("path"), QVariantList{12, r, c});
                    cm.insert(QStringLiteral("row"), r);
                    cm.insert(QStringLiteral("column"), c);
                    cm.insert(QStringLiteral("header"), r == 0);
                    cm.insert(QStringLiteral("attributes"), QVariantMap{{QStringLiteral("colspan"), 1}, {QStringLiteral("rowspan"), 1}});
                    cm.insert(QStringLiteral("flow"), cellFlow);
                    cells.append(cm);
                }
            }
            QVariantMap seg1;
            seg1.insert(QStringLiteral("kind"), QStringLiteral("table"));
            seg1.insert(QStringLiteral("path"), QVariantList{12});
            seg1.insert(QStringLiteral("cells"), cells);
            segs.append(seg1);
        }
        return segs;
    }

    QVariantList buildCollaborators() const {
        const int caretOffset = m_flowText.indexOf(QStringLiteral("native"));
        QVariantMap anchor;
        anchor.insert(QStringLiteral("segment"), 0);
        anchor.insert(QStringLiteral("cell"), -1);
        anchor.insert(QStringLiteral("offset"), caretOffset >= 0 ? caretOffset : qMin(48, m_flowText.size()));
        QVariantMap col;
        col.insert(QStringLiteral("clientId"), QStringLiteral("4201"));
        col.insert(QStringLiteral("name"), QStringLiteral("Maya Lin"));
        col.insert(QStringLiteral("color"), QStringLiteral("#1D70B8"));
        col.insert(QStringLiteral("hasSelection"), !m_empty);
        col.insert(QStringLiteral("anchor"), anchor);
        col.insert(QStringLiteral("head"), anchor);
        return {col};
    }

    void pushUndo() {
        m_undoStack.append(m_flowText);
        m_redoStack.clear();
    }

    void bumpRevision() {
        ++m_revision;
        m_status.save = QStringLiteral("saved");
        m_status.hasUnsavedEdits = false;
        emitChanged();
    }

    void emitChanged() {
        if (m_owner) {
            emit m_owner->documentChanged(m_sessionId, false);
        }
    }

    QString m_sessionId;
    QString m_docId;
    QString m_title;
    QPointer<MockAlkemioBackend> m_owner;
    CollabStatusDto m_status;
    quint64 m_revision = 1;
    QString m_flowText;
    QVariantList m_paragraphs;
    bool m_empty = false;
    bool m_hasTable = true;
    QStringList m_tableCells;
    QStringList m_undoStack;
    QStringList m_redoStack;
    int m_parkCount = 0;
};

} // namespace

void MockAlkemioBackend::documentInfo(const QString &id,
                                      std::function<void(BackendResult<DocumentInfoDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<DocumentInfoDto>::err(err));
        return;
    }
    if (m_documents.contains(id)) {
        cb(BackendResult<DocumentInfoDto>::ok(m_documents.value(id)));
        return;
    }
    cb(BackendResult<DocumentInfoDto>::ok(DocumentInfoDto{}));
}

void MockAlkemioBackend::resolveDocumentLink(const QString &url,
                                             std::function<void(BackendResult<DocumentInfoDto>)> cb) {
    for (const auto &doc : m_documents) {
        if (!doc.url.isEmpty() && doc.url == url) {
            cb(BackendResult<DocumentInfoDto>::ok(doc));
            return;
        }
    }
    cb(BackendResult<DocumentInfoDto>::ok(DocumentInfoDto{}));
}

void MockAlkemioBackend::renameDocument(const QString &id,
                                        const QString &title,
                                        std::function<void(BackendResult<Unit>)> cb) {
    if (m_documents.contains(id)) {
        m_documents[id].title = title.trimmed();
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::deleteDocument(const QString &id,
                                        std::function<void(BackendResult<Unit>)> cb) {
    m_documents.remove(id);
    if (auto memo = m_mockMemos.value(id)) {
        memo->setSimulatedBannerForTest(QStringLiteral("documentDeleted"));
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::openMemo(
    const QString &id,
    const QString &intent,
    const QString & /*userName*/,
    const QString & /*userColor*/,
    std::function<void(BackendResult<std::shared_ptr<MemoSessionBridge>>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<std::shared_ptr<MemoSessionBridge>>::err(err));
        return;
    }
    auto existing = m_mockMemos.value(id);
    if (!existing) {
        const QString title = m_documents.contains(id) ? m_documents.value(id).title : QStringLiteral("Untitled Memo");
        existing = std::make_shared<MockMemoSessionBridge>(id, title, intent == QLatin1String("view"), this);
        m_mockMemos.insert(id, existing);
    }
    cb(BackendResult<std::shared_ptr<MemoSessionBridge>>::ok(existing));
}

namespace {

using namespace alkemio::board;

QByteArray makeRoundedRectPathOps(double w, double h, double r, const QVector<AkdlOp> &paintOps) {
    QVector<AkdlOp> ops;
    ops.append(AkdlPathBeginOp{0});
    ops.append(AkdlMoveOp{r, 0.0});
    ops.append(AkdlLineOp{w - r, 0.0});
    ops.append(AkdlQuadOp{w, 0.0, w, r});
    ops.append(AkdlLineOp{w, h - r});
    ops.append(AkdlQuadOp{w, h, w - r, h});
    ops.append(AkdlLineOp{r, h});
    ops.append(AkdlQuadOp{0.0, h, 0.0, h - r});
    ops.append(AkdlLineOp{0.0, r});
    ops.append(AkdlQuadOp{0.0, 0.0, r, 0.0});
    ops.append(AkdlCloseOp{});
    for (const auto &p : paintOps) {
        ops.append(p);
    }
    return encodeAkdl(ops);
}

class MockBoardSessionBridge final : public BoardSessionBridge {
public:
    MockBoardSessionBridge(QString docId, QString title, bool viewOnly, MockAlkemioBackend *owner)
        : m_sessionId(QStringLiteral("mock-board-sess-%1").arg(docId)),
          m_docId(std::move(docId)),
          m_title(std::move(title)),
          m_owner(owner) {
        m_status.phase = QStringLiteral("live");
        m_status.save = QStringLiteral("saved");
        m_status.editable = !viewOnly;
        m_status.viewOnly = viewOnly;
        m_status.users = 3;
        seedDemoBoard();
    }

    QString sessionId() const override { return m_sessionId; }
    QString documentId() const override { return m_docId; }

    BackendResult<CollabStatusDto> status() const override {
        return BackendResult<CollabStatusDto>::ok(m_status);
    }

    BackendResult<BoardFrameDto> takeFrame(std::optional<quint64> sinceRev) override {
        if (!sinceRev.has_value() || *sinceRev == 0 || *sinceRev != m_rev) {
            BoardFrameDto full = buildFullFrame();
            m_pendingCameraFit.reset();
            m_pendingEffects.clear();
            return BackendResult<BoardFrameDto>::ok(std::move(full));
        }

        if (m_pendingDelta) {
            BoardFrameDto delta = *m_pendingDelta;
            m_pendingDelta.reset();
            if (m_pendingCameraFit && !delta.cameraFitRect) {
                delta.cameraFitRect = m_pendingCameraFit;
                m_pendingCameraFit.reset();
            }
            return BackendResult<BoardFrameDto>::ok(std::move(delta));
        }

        BoardFrameDto delta;
        delta.rev = m_rev;
        delta.full = false;
        delta.backgroundColor = m_backgroundColor;
        delta.sceneBounds = m_sceneBounds;
        delta.frames = m_frames;
        delta.overlay = m_overlay;
        delta.cameraFitRect = m_pendingCameraFit;
        m_pendingCameraFit.reset();
        delta.effects = m_pendingEffects;
        m_pendingEffects.clear();
        delta.ui = m_ui;
        delta.textEdit = m_activeTextEdit;
        return BackendResult<BoardFrameDto>::ok(std::move(delta));
    }

    BackendResult<Unit> pointerBatch(const QVector<BoardPointerSampleDto> &samples,
                                     const BoardCameraDto &camera) override {
        m_pointerBatchCount += samples.size();
        const double z = (std::isfinite(camera.zoom) && camera.zoom > 0.0) ? camera.zoom : 1.0;
        for (const auto &s : samples) {
            const BoardPointDto world{
                camera.origin.x + s.position.x / z,
                camera.origin.y + s.position.y / z,
            };
            m_lastPointerWorldPoint = world;
            if (s.phase == QLatin1String("cancel")) {
                ++m_pointerCancelCount;
                continue;
            }
            if (s.phase == QLatin1String("down") && m_status.editable) {
                if (m_ui.tool == QLatin1String("text")) {
                    m_activeTextEdit = BoardTextEditRequestDto{
                        .elementId = QStringLiteral("el-text-inline-1"),
                        .containerId = QString(),
                        .text = QStringLiteral("New label"),
                        .bounds = BoardRectDto{world.x, world.y, 180.0, 44.0},
                        .angle = 0.0,
                        .fontFamily = 2,
                        .fontSize = 16.0,
                    };
                    emitChanged();
                } else if (m_ui.tool == QLatin1String("select")) {
                    selectSingleDemoElement();
                    emitChanged();
                } else if (m_ui.tool == QLatin1String("rectangle") ||
                           m_ui.tool == QLatin1String("diamond") ||
                           m_ui.tool == QLatin1String("ellipse")) {
                    const QString newId = QStringLiteral("el-drawn-%1").arg(++m_drawnSeq);
                    BoardDrawItemDto shape;
                    shape.id = newId;
                    shape.epoch = m_rev + 1;
                    shape.x = world.x;
                    shape.y = world.y;
                    shape.width = 140.0;
                    shape.height = 80.0;
                    shape.bounds = BoardRectDto{shape.x, shape.y, shape.width, shape.height};
                    shape.ops = makeRoundedRectPathOps(
                        shape.width, shape.height, 10.0,
                        {AkdlFillOp{AkdlColor{230, 247, 250, 255}},
                         AkdlStrokeOp{AkdlColor{11, 114, 133, 255}, 2.0, 1, 1, {}, 0.0}});
                    m_items.insert(newId, std::move(shape));
                    m_order.append(newId);
                    m_ui.canUndo = true;
                    m_ui.canRedo = false;
                    ++m_rev;
                    selectSingleDemoElement();
                    emitChanged();
                }
            }
        }
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> command(const BoardCommandDto &cmd) override {
        if (cmd.kind == QLatin1String("setTool")) {
            m_ui.tool = cmd.tool.isEmpty() ? QStringLiteral("select") : cmd.tool;
            if (m_ui.tool == QLatin1String("hand")) m_ui.cursorKind = QStringLiteral("grab");
            else if (m_ui.tool == QLatin1String("text")) m_ui.cursorKind = QStringLiteral("text");
            else if (m_ui.tool == QLatin1String("eraser")) m_ui.cursorKind = QStringLiteral("eraser");
            else if (m_ui.tool == QLatin1String("select")) m_ui.cursorKind = QStringLiteral("default");
            else m_ui.cursorKind = QStringLiteral("crosshair");
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("setToolLocked")) {
            m_ui.toolLocked = cmd.locked;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("selectAll")) {
            m_ui.selectionCount = 2;
            m_ui.locked = false;
            m_ui.grouped = false;
            // Uniform Teal stroke (#0B7285) while Fill & Fill-style are Mixed —
            // exercises BOTH the color-independent selected swatch ring AND "Mixed" badges!
            m_ui.style.values.strokeColor = QStringLiteral("#0B7285");
            m_ui.style.mixedFields = {QStringLiteral("backgroundColor"),
                                      QStringLiteral("fillStyle")};
            const BoardRectDto r{74.0, 84.0, 430.0, 288.0};
            m_overlay.selectionBox = makeSelectionBox(r);
            m_overlay.snapGuides = {
                BoardSnapGuideDto{BoardPointDto{74.0, 44.0}, BoardPointDto{74.0, 556.0}},
                BoardSnapGuideDto{BoardPointDto{40.0, 84.0}, BoardPointDto{540.0, 84.0}},
            };
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("clearSelection")) {
            m_ui.selectionCount = 0;
            m_ui.locked = false;
            m_ui.grouped = false;
            m_ui.style.mixedFields.clear();
            m_overlay.selectionBox.reset();
            m_overlay.snapGuides.clear();
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("groupSelection")) {
            m_ui.grouped = true;
            m_ui.canUndo = true;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("ungroupSelection")) {
            m_ui.grouped = false;
            m_ui.canUndo = true;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("toggleLockSelection")) {
            m_ui.locked = !m_ui.locked;
            m_ui.canUndo = true;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("toggleGrid")) {
            m_ui.gridEnabled = !m_ui.gridEnabled;
            m_overlay.gridSpacing = m_ui.gridEnabled ? std::optional<double>(24.0) : std::nullopt;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("toggleSnap")) {
            m_ui.snapEnabled = !m_ui.snapEnabled;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("setStyle")) {
            auto apply = [&](auto &dst, const auto &src, const QString &field) {
                if (src.has_value()) {
                    dst = src;
                    m_ui.style.mixedFields.removeAll(field);
                }
            };
            apply(m_ui.style.values.strokeColor, cmd.patch.strokeColor, QStringLiteral("strokeColor"));
            apply(m_ui.style.values.backgroundColor, cmd.patch.backgroundColor, QStringLiteral("backgroundColor"));
            apply(m_ui.style.values.strokeWidth, cmd.patch.strokeWidth, QStringLiteral("strokeWidth"));
            apply(m_ui.style.values.strokeStyle, cmd.patch.strokeStyle, QStringLiteral("strokeStyle"));
            apply(m_ui.style.values.fillStyle, cmd.patch.fillStyle, QStringLiteral("fillStyle"));
            apply(m_ui.style.values.roughness, cmd.patch.roughness, QStringLiteral("roughness"));
            apply(m_ui.style.values.rounded, cmd.patch.rounded, QStringLiteral("rounded"));
            apply(m_ui.style.values.opacity, cmd.patch.opacity, QStringLiteral("opacity"));
            apply(m_ui.style.values.fontFamily, cmd.patch.fontFamily, QStringLiteral("fontFamily"));
            apply(m_ui.style.values.fontSize, cmd.patch.fontSize, QStringLiteral("fontSize"));
            apply(m_ui.style.values.textAlign, cmd.patch.textAlign, QStringLiteral("textAlign"));
            apply(m_ui.style.values.startArrowhead, cmd.patch.startArrowhead, QStringLiteral("startArrowhead"));
            apply(m_ui.style.values.endArrowhead, cmd.patch.endArrowhead, QStringLiteral("endArrowhead"));
            apply(m_ui.style.values.arrowType, cmd.patch.arrowType, QStringLiteral("arrowType"));
            m_ui.canUndo = true;
            m_ui.canRedo = false;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("undo")) {
            if (m_ui.canUndo) {
                m_ui.canUndo = false;
                m_ui.canRedo = true;
                emitChanged();
            }
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("redo")) {
            if (m_ui.canRedo) {
                m_ui.canRedo = false;
                m_ui.canUndo = true;
                emitChanged();
            }
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("commitTextEdit")) {
            m_activeTextEdit.reset();
            m_ui.canUndo = true;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("cancelTextEdit")) {
            m_activeTextEdit.reset();
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("setImageCrop")) {
            m_lastCropElementId = cmd.elementId;
            m_lastCropWasReset = !cmd.hasCrop;
            if (cmd.hasCrop) {
                m_ui.selectedImageCrop = cmd.crop;
            } else {
                m_ui.selectedImageCrop.reset();
            }
            m_ui.canUndo = true;
            m_ui.canRedo = false;
            ++m_rev;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("pinElbowSegment")) {
            m_lastPinnedElbow = qMakePair(cmd.segmentIndex, cmd.pinned);
            if (cmd.pinned) {
                if (!m_ui.selectedElbowPinnedSegments.contains(cmd.segmentIndex)) {
                    m_ui.selectedElbowPinnedSegments.append(cmd.segmentIndex);
                }
            } else {
                // Mirror Rust `elbow.rs` reroute re-indexing: removing a pinned segment shifts
                // higher pinned segment indices down by 1 (clamped >= 2).
                QVector<quint64> reindexed;
                for (const quint64 seg : m_ui.selectedElbowPinnedSegments) {
                    if (seg == cmd.segmentIndex) continue;
                    reindexed.append(seg > cmd.segmentIndex ? qMax<quint64>(2, seg - 1) : seg);
                }
                m_ui.selectedElbowPinnedSegments = std::move(reindexed);
            }
            m_ui.canUndo = true;
            m_ui.canRedo = false;
            ++m_rev;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        if (cmd.kind == QLatin1String("deleteSelection") ||
            cmd.kind == QLatin1String("duplicateSelection") ||
            cmd.kind == QLatin1String("bringForward") ||
            cmd.kind == QLatin1String("sendBackward") ||
            cmd.kind == QLatin1String("bringToFront") ||
            cmd.kind == QLatin1String("sendToBack") ||
            cmd.kind == QLatin1String("insertImage")) {
            m_ui.canUndo = true;
            m_ui.canRedo = false;
            if (cmd.kind == QLatin1String("deleteSelection")) {
                m_ui.selectionCount = 0;
                m_overlay.selectionBox.reset();
                m_overlay.snapGuides.clear();
            }
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> sendReaction(const QString &emoji, double x, double y) override {
        m_pendingEffects.append(BoardEffectDto{
            QStringLiteral("reaction"), emoji, x, y, QStringLiteral("You"), QStringLiteral("#0B7285")});
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> startTimer(quint32 durationSecs) override {
        m_overlay.timer = BoardTimerDto{QStringLiteral("You"), durationSecs};
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> cancelTimer() override {
        m_overlay.timer.reset();
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    void uploadBoardImage(const BoardImageUploadDto &input,
                          std::function<void(BackendResult<QString>)> cb) override {
        if (input.bytes.isEmpty()) {
            cb(BackendResult<QString>::err(
                BackendError{ErrorKind::InvalidArgument, QStringLiteral("empty image"), 0}));
            return;
        }
        const QString newId = QStringLiteral("el-uploaded-img-%1").arg(++m_drawnSeq);
        const double w = input.width > 0.0 ? input.width : 160.0;
        const double h = input.height > 0.0 ? input.height : 120.0;
        BoardDrawItemDto imgItem;
        imgItem.id = newId;
        imgItem.epoch = m_rev + 1;
        imgItem.x = input.x;
        imgItem.y = input.y;
        imgItem.width = w;
        imgItem.height = h;
        imgItem.bounds = BoardRectDto{input.x, input.y, w, h};
        imgItem.ops = makeRoundedRectPathOps(
            w, h, 8.0,
            {AkdlFillOp{AkdlColor{241, 245, 249, 255}},
             AkdlStrokeOp{AkdlColor{11, 114, 133, 255}, 1.5, 1, 1, {}, 0.0}});
        m_items.insert(newId, std::move(imgItem));
        m_order.append(newId);
        ++m_rev;
        m_ui.canUndo = true;
        emitChanged();
        cb(BackendResult<QString>::ok(newId));
    }

    void exportExcalidrawJson(std::function<void(BackendResult<QString>)> cb) override {
        const QString json = QStringLiteral(
            "{\"type\":\"excalidraw\",\"version\":2,\"source\":\"alkemio\",\"elements\":[{\"id\":\"el-rect-hub\",\"type\":\"rectangle\"}]}");
        cb(BackendResult<QString>::ok(json));
    }

    BackendResult<Unit> setViewport(const BoardRectDto &rect) override {
        m_lastViewport = rect;
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> setPointer(std::optional<BoardPointDto> /*point*/,
                                   bool /*buttonDown*/,
                                   bool /*isLaser*/) override {
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> follow(std::optional<quint64> clientId) override {
        m_followedClient = clientId;
        for (auto &c : m_overlay.cursors) {
            c.isFollowed = (clientId.has_value() && c.clientId == *clientId);
            if (c.isFollowed && c.viewportBounds) {
                m_pendingCameraFit = c.viewportBounds;
            }
        }
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<BoardMinimapDto> minimap() const override {
        ++m_minimapCallCount;
        BoardMinimapDto out;
        out.sceneBounds = m_sceneBounds;
        if (m_lastViewport.isValid()) {
            out.viewport = m_lastViewport;
        }
        const bool anySelected = m_ui.selectionCount > 0;
        const bool multiSelected = m_ui.selectionCount >= 2;
        for (const QString &id : m_order) {
            if (!m_items.contains(id)) continue;
            const auto &item = m_items.value(id);
            BoardMinimapItemDto mi;
            mi.id = id;
            mi.bounds = item.bounds;
            mi.isFrame = id.startsWith(QLatin1String("el-frame-"));
            mi.isSelected = (anySelected && id == QLatin1String("el-rect-hub")) ||
                            (multiSelected && id == QLatin1String("el-diamond-gate"));
            if (mi.isFrame) {
                mi.fillColor = QStringLiteral("#FFFFFF");
                mi.strokeColor = QStringLiteral("#C6D0DA");
            } else if (id == QLatin1String("el-rect-hub")) {
                mi.fillColor = QStringLiteral("#E6F7FA");
                mi.strokeColor = QStringLiteral("#0B7285");
            } else if (id == QLatin1String("el-diamond-gate")) {
                mi.fillColor = QStringLiteral("#FFF8E8");
                mi.strokeColor = QStringLiteral("#C77700");
            } else if (id == QLatin1String("el-ellipse-grid")) {
                mi.fillColor = QStringLiteral("#E8F7EE");
                mi.strokeColor = QStringLiteral("#1F9D55");
            } else if (id == QLatin1String("el-text-metrics") || id == QLatin1String("el-embed-dash")) {
                mi.fillColor = QStringLiteral("#F1F3F6");
                mi.strokeColor = QStringLiteral("#9AA3AD");
            } else if (id == QLatin1String("el-image-brand")) {
                mi.fillColor = QStringLiteral("#FFFFFF");
                mi.strokeColor = QStringLiteral("#0B7285");
            } else {
                mi.strokeColor = QStringLiteral("#475569");
            }
            out.items.append(std::move(mi));
        }
        return BackendResult<BoardMinimapDto>::ok(std::move(out));
    }

    BackendResult<QVector<BoardSearchHitDto>> findText(const QString &query) const override {
        const QString needle = query.trimmed().toLower();
        QVector<BoardSearchHitDto> hits;
        if (needle.isEmpty()) {
            return BackendResult<QVector<BoardSearchHitDto>>::ok(std::move(hits));
        }
        for (const auto &fr : m_frames) {
            if (fr.name.toLower().contains(needle)) {
                hits.append(BoardSearchHitDto{
                    fr.id, fr.name, BoardRectDto{fr.x, fr.y, fr.width, fr.height}, true});
            }
        }
        const QVector<QPair<QString, QString>> searchable = {
            {QStringLiteral("el-rect-hub"), QStringLiteral("Transit Hubs · 14 multimodal nodes")},
            {QStringLiteral("el-diamond-gate"), QStringLiteral("Policy Gate")},
            {QStringLiteral("el-ellipse-grid"), QStringLiteral("EV Micro-Grid")},
            {QStringLiteral("el-text-metrics"), QStringLiteral("Regional Pilot Benchmarks (Q4)")},
            {QStringLiteral("el-embed-dash"), QStringLiteral("Embedded content · Circular Cities Telemetry")},
        };
        for (const auto &entry : searchable) {
            if (entry.second.toLower().contains(needle) && m_items.contains(entry.first)) {
                hits.append(BoardSearchHitDto{
                    entry.first, entry.second, m_items.value(entry.first).bounds, false});
            }
        }
        return BackendResult<QVector<BoardSearchHitDto>>::ok(std::move(hits));
    }

    BackendResult<Unit> fitElement(const QString &elementId) override {
        for (const auto &fr : m_frames) {
            if (fr.id == elementId) {
                m_pendingCameraFit = BoardRectDto{fr.x, fr.y, fr.width, fr.height};
                emitChanged();
                return BackendResult<Unit>::ok(Unit{});
            }
        }
        if (m_items.contains(elementId)) {
            m_pendingCameraFit = m_items.value(elementId).bounds;
            emitChanged();
            return BackendResult<Unit>::ok(Unit{});
        }
        return BackendResult<Unit>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("element not found"), 0});
    }

    BackendResult<Unit> fitScene() override {
        m_pendingCameraFit = m_sceneBounds;
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> fitFrame(const QString &frameId) override {
        for (const auto &fr : m_frames) {
            if (fr.id == frameId) {
                m_pendingCameraFit = BoardRectDto{fr.x, fr.y, fr.width, fr.height};
                emitChanged();
                return BackendResult<Unit>::ok(Unit{});
            }
        }
        return BackendResult<Unit>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("frame not found"), 0});
    }

    BackendResult<QString> exportSvg(std::optional<QString> frameId) const override {
        const QString tag = (frameId && !frameId->isEmpty()) ? *frameId : QStringLiteral("full");
        return BackendResult<QString>::ok(
            QStringLiteral("<svg xmlns=\"http://www.w3.org/2000/svg\" data-scope=\"%1\" viewBox=\"0 0 1120 600\">"
                           "<rect width=\"1120\" height=\"600\" fill=\"#ffffff\"/></svg>\n")
                .arg(tag));
    }

    void exportPdf(std::optional<QString> frameId,
                   std::function<void(BackendResult<QByteArray>)> cb) override {
        const QByteArray scope = (frameId && !frameId->isEmpty())
                                     ? (QByteArray("Frame:") + frameId->toUtf8())
                                     : QByteArray("FullBoard");
        const QByteArray pdf = QByteArray("%PDF-1.4\n% Alkemio Whiteboard ") + scope +
                               QByteArray("\n1 0 obj<<>>endobj\ntrailer<<>>\n%%EOF\n");
        cb(BackendResult<QByteArray>::ok(pdf));
    }

    void resolveAsset(const QString &storageId,
                      const QString & /*size*/,
                      std::function<void(BackendResult<QString>)> cb) override {
        if (storageId == QLatin1String("storage-brand-mark")) {
            const QString qrcPath =
                QStringLiteral(":/qt/qml/Alkemio/Clarity/resources/branding/alkemio-icon-512.png");
            if (QFile::exists(qrcPath)) {
                cb(BackendResult<QString>::ok(qrcPath));
                return;
            }
            const QString tempPng = QDir::temp().filePath(QStringLiteral("alkemio-mock-board-asset.png"));
            if (!QFile::exists(tempPng)) {
                QImage img(64, 64, QImage::Format_ARGB32);
                img.fill(QColor(0x0B, 0x72, 0x85));
                (void)img.save(tempPng, "PNG");
            }
            cb(BackendResult<QString>::ok(tempPng));
            return;
        }
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("asset not found"), 0}));
    }

    void park() override { ++m_parkCount; }

    BackendResult<Unit> discardLocalEdits() override {
        ++m_discardCount;
        m_status.hasUnsavedEdits = false;
        m_status.banner.clear();
        m_status.phase = QStringLiteral("ended");
        m_items.clear();
        m_order.clear();
        m_activeTextEdit.reset();
        ++m_rev;
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> reloadSaved() override {
        ++m_reloadSavedCount;
        m_status.hasUnsavedEdits = false;
        m_status.banner.clear();
        m_status.phase = QStringLiteral("live");
        m_activeTextEdit.reset();
        ++m_rev;
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> retry() override {
        m_status.phase = QStringLiteral("live");
        m_status.banner.clear();
        emitChanged();
        return BackendResult<Unit>::ok(Unit{});
    }

    BackendResult<Unit> closeWindow() override {
        m_status.phase = QStringLiteral("closed");
        return BackendResult<Unit>::ok(Unit{});
    }

    BoardPointDto lastPointerWorldPointForTest() const override { return m_lastPointerWorldPoint; }
    int pointerCancelCountForTest() const override { return m_pointerCancelCount; }
    void setSimulatedStatusForTest(const CollabStatusDto &status) override {
        m_status = status;
        emitChanged();
    }
    void simulateRemoteCursorTickForTest() override {
        if (!m_overlay.cursors.isEmpty()) {
            m_overlay.cursors[0].x += 4.0;
        }
        emitChanged();
    }
    bool lastCropWasResetForTest() const override { return m_lastCropWasReset; }
    std::optional<QPair<quint64, bool>> lastPinnedElbowForTest() const override { return m_lastPinnedElbow; }

    int parkCountForTest() const override { return m_parkCount; }
    int minimapCallCountForTest() const override { return m_minimapCallCount; }
    int discardCountForTest() const override { return m_discardCount; }
    int reloadSavedCountForTest() const override { return m_reloadSavedCount; }
    void simulateSelectionForTest(const QString &imageId,
                                  const std::optional<BoardImageCropDto> &crop,
                                  const QString &elbowId,
                                  const QVector<quint64> &interior,
                                  const QVector<quint64> &pinned) override {
        m_ui.selectedIds.clear();
        if (!imageId.isEmpty()) {
            m_ui.selectedIds.append(imageId);
            m_ui.selectedImageId = imageId;
        } else {
            m_ui.selectedImageId.reset();
        }
        m_ui.selectedImageCrop = crop;
        if (!elbowId.isEmpty()) {
            m_ui.selectedIds.append(elbowId);
            m_ui.selectedElbowId = elbowId;
        } else {
            m_ui.selectedElbowId.reset();
        }
        m_ui.selectedElbowInteriorSegments = interior;
        m_ui.selectedElbowPinnedSegments = pinned;
        m_ui.selectionCount = static_cast<quint64>(m_ui.selectedIds.size());
        emitChanged();
    }

    void pushDeltaForTest(const BoardFrameDto &delta) override {
        BoardFrameDto copy = delta;
        if (copy.rev <= m_rev) {
            copy.rev = m_rev + 1;
        }
        // Apply delta into retained mock state so subsequent full pulls stay consistent too.
        for (const auto &rem : copy.removes) {
            m_items.remove(rem);
            m_order.removeAll(rem);
        }
        for (const auto &up : copy.upserts) {
            m_items.insert(up.id, up);
            if (!m_order.contains(up.id)) {
                m_order.append(up.id);
            }
        }
        if (copy.hasOrder) {
            m_order = copy.order;
        }
        m_pendingDelta = copy;
        m_rev = copy.rev;
        emitChanged();
    }

private:
    void seedDemoBoard() {
        m_backgroundColor = QStringLiteral("#F8FAFC");
        m_sceneBounds = BoardRectDto{20.0, 12.0, 1080.0, 568.0};

        // 2 Frames
        m_frames = {
            BoardFrameInfoDto{QStringLiteral("frame-core"), QStringLiteral("1 · Urban Mobility Core"),
                              40.0, 44.0, 500.0, 512.0},
            BoardFrameInfoDto{QStringLiteral("frame-pilots"), QStringLiteral("2 · Regional Pilots & Data"),
                              584.0, 44.0, 496.0, 512.0},
        };

        auto addItem = [&](BoardDrawItemDto it) {
            m_order.append(it.id);
            m_items.insert(it.id, std::move(it));
        };

        // Frame 1 backdrop outline
        {
            BoardDrawItemDto f1;
            f1.id = QStringLiteral("el-frame-core");
            f1.epoch = 1;
            f1.x = 40.0; f1.y = 44.0; f1.width = 500.0; f1.height = 512.0;
            f1.bounds = BoardRectDto{40.0, 44.0, 500.0, 512.0};
            f1.ops = makeRoundedRectPathOps(
                500.0, 512.0, 12.0,
                {AkdlFillOp{AkdlColor{255, 255, 255, 245}},
                 AkdlStrokeOp{AkdlColor{198, 208, 218, 255}, 1.5, 1, 1, {}, 0.0}});
            addItem(std::move(f1));
        }

        // Frame 2 backdrop outline
        {
            BoardDrawItemDto f2;
            f2.id = QStringLiteral("el-frame-pilots");
            f2.epoch = 1;
            f2.x = 584.0; f2.y = 44.0; f2.width = 496.0; f2.height = 512.0;
            f2.bounds = BoardRectDto{584.0, 44.0, 496.0, 512.0};
            f2.ops = makeRoundedRectPathOps(
                496.0, 512.0, 12.0,
                {AkdlFillOp{AkdlColor{255, 255, 255, 245}},
                 AkdlStrokeOp{AkdlColor{198, 208, 218, 255}, 1.5, 1, 1, {}, 0.0}});
            addItem(std::move(f2));
        }

        // 1. AKDL v2 TILE_FILL hatched Rectangle ("Transit Hubs")
        {
            BoardDrawItemDto rect;
            rect.id = QStringLiteral("el-rect-hub");
            rect.epoch = 1;
            rect.x = 74.0; rect.y = 84.0; rect.width = 210.0; rect.height = 112.0;
            rect.bounds = BoardRectDto{74.0, 84.0, 210.0, 112.0};
            rect.ops = makeRoundedRectPathOps(
                210.0, 112.0, 14.0,
                {AkdlFillOp{AkdlColor{230, 247, 250, 255}},
                 AkdlTileFillOp{AkdlColor{11, 114, 133, 85}, 14.0, 0.785398, 1.4, 7.0, 5.0, false},
                 AkdlStrokeOp{AkdlColor{11, 114, 133, 255}, 2.2, 1, 1, {}, 0.0},
                 AkdlTextLineOp{2, 16.0, AkdlColor{18, 42, 48, 255}, 105.0, 50.0, 180.0, 1,
                                QStringLiteral("Transit Hubs")},
                 AkdlTextLineOp{2, 12.0, AkdlColor{66, 92, 99, 255}, 105.0, 72.0, 180.0, 1,
                                QStringLiteral("14 multimodal nodes")}});
            addItem(std::move(rect));
        }

        // 2. AKDL v2 TILE_FILL zigzag Diamond ("Policy Gate")
        {
            BoardDrawItemDto dia;
            dia.id = QStringLiteral("el-diamond-gate");
            dia.epoch = 1;
            dia.x = 294.0; dia.y = 224.0; dia.width = 210.0; dia.height = 148.0;
            dia.bounds = BoardRectDto{294.0, 224.0, 210.0, 148.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{105.0, 0.0});
            ops.append(AkdlLineOp{210.0, 74.0});
            ops.append(AkdlLineOp{105.0, 148.0});
            ops.append(AkdlLineOp{0.0, 74.0});
            ops.append(AkdlCloseOp{});
            ops.append(AkdlFillOp{AkdlColor{255, 248, 232, 255}});
            ops.append(AkdlTileFillOp{AkdlColor{199, 119, 0, 95}, 14.0, -0.523599, 1.3, 7.0, 3.5, true});
            ops.append(AkdlStrokeOp{AkdlColor{199, 119, 0, 255}, 2.2, 1, 1, {}, 0.0});
            ops.append(AkdlTextLineOp{2, 15.0, AkdlColor{84, 52, 8, 255}, 105.0, 78.0, 150.0, 1,
                                      QStringLiteral("Policy Gate")});
            dia.ops = encodeAkdl(ops);
            addItem(std::move(dia));
        }

        // 3. Soft filled Ellipse ("EV Micro-Grid")
        {
            BoardDrawItemDto ell;
            ell.id = QStringLiteral("el-ellipse-grid");
            ell.epoch = 1;
            ell.x = 80.0; ell.y = 398.0; ell.width = 210.0; ell.height = 112.0;
            ell.bounds = BoardRectDto{80.0, 398.0, 210.0, 112.0};
            const double rx = 105.0, ry = 56.0, k = 0.55228475;
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{rx, 0.0});
            ops.append(AkdlCubicOp{rx + rx * k, 0.0, 2 * rx, ry - ry * k, 2 * rx, ry});
            ops.append(AkdlCubicOp{2 * rx, ry + ry * k, rx + rx * k, 2 * ry, rx, 2 * ry});
            ops.append(AkdlCubicOp{rx - rx * k, 2 * ry, 0.0, ry + ry * k, 0.0, ry});
            ops.append(AkdlCubicOp{0.0, ry - ry * k, rx - rx * k, 0.0, rx, 0.0});
            ops.append(AkdlCloseOp{});
            ops.append(AkdlFillOp{AkdlColor{232, 247, 238, 255}});
            // Cross-hatch AKDL v2 pattern fill (two orthogonal tiled passes)
            ops.append(AkdlTileFillOp{AkdlColor{31, 157, 85, 72}, 15.0, 0.785398, 1.2, 7.5, 6.2, false});
            ops.append(AkdlTileFillOp{AkdlColor{31, 157, 85, 72}, 15.0, -0.785398, 1.2, 7.5, 8.8, false});
            ops.append(AkdlStrokeOp{AkdlColor{31, 157, 85, 255}, 2.2, 1, 1, {}, 0.0});
            ops.append(AkdlTextLineOp{2, 15.0, AkdlColor{18, 72, 42, 255}, rx, 61.0, 170.0, 1,
                                      QStringLiteral("EV Micro-Grid")});
            ell.ops = encodeAkdl(ops);
            addItem(std::move(ell));
        }

        // 4. Curved Quadratic Arrow (Transit Hubs -> Policy Gate)
        {
            BoardDrawItemDto arr;
            arr.id = QStringLiteral("el-arrow-1");
            arr.epoch = 1;
            arr.x = 284.0; arr.y = 140.0; arr.width = 120.0; arr.height = 90.0;
            arr.bounds = BoardRectDto{280.0, 136.0, 130.0, 98.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{0.0, 0.0});
            ops.append(AkdlQuadOp{96.0, 4.0, 114.0, 82.0});
            ops.append(AkdlStrokeOp{AkdlColor{43, 108, 176, 255}, 2.4, 1, 1, {}, 0.0});
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{104.0, 72.0});
            ops.append(AkdlLineOp{114.0, 82.0});
            ops.append(AkdlLineOp{121.0, 69.0});
            ops.append(AkdlStrokeOp{AkdlColor{43, 108, 176, 255}, 2.4, 1, 1, {}, 0.0});
            arr.ops = encodeAkdl(ops);
            addItem(std::move(arr));
        }

        // 5. Arrow (Policy Gate -> EV Micro-Grid)
        {
            BoardDrawItemDto arr;
            arr.id = QStringLiteral("el-arrow-2");
            arr.epoch = 1;
            arr.x = 290.0; arr.y = 372.0; arr.width = 115.0; arr.height = 88.0;
            arr.bounds = BoardRectDto{284.0, 368.0, 126.0, 96.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{108.0, 0.0});
            ops.append(AkdlQuadOp{96.0, 72.0, 6.0, 80.0});
            ops.append(AkdlStrokeOp{AkdlColor{31, 157, 85, 255}, 2.4, 1, 1, {}, 0.0});
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{18.0, 72.0});
            ops.append(AkdlLineOp{6.0, 80.0});
            ops.append(AkdlLineOp{18.0, 88.0});
            ops.append(AkdlStrokeOp{AkdlColor{31, 157, 85, 255}, 2.4, 1, 1, {}, 0.0});
            arr.ops = encodeAkdl(ops);
            addItem(std::move(arr));
        }

        // 6. Freehand organic highlight curve
        {
            BoardDrawItemDto fh;
            fh.id = QStringLiteral("el-freehand-1");
            fh.epoch = 1;
            fh.x = 76.0; fh.y = 252.0; fh.width = 186.0; fh.height = 92.0;
            fh.bounds = BoardRectDto{72.0, 248.0, 194.0, 100.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{8.0, 70.0});
            ops.append(AkdlCubicOp{42.0, 12.0, 98.0, 92.0, 134.0, 34.0});
            ops.append(AkdlCubicOp{152.0, 10.0, 168.0, 22.0, 180.0, 16.0});
            ops.append(AkdlStrokeOp{AkdlColor{217, 45, 32, 195}, 3.6, 1, 1, {}, 0.0});
            fh.ops = encodeAkdl(ops);
            addItem(std::move(fh));
        }

        // 7. Dashed connector line bridging Frame 1 -> Frame 2
        {
            BoardDrawItemDto ln;
            ln.id = QStringLiteral("el-dash-bridge");
            ln.epoch = 1;
            ln.x = 504.0; ln.y = 298.0; ln.width = 114.0; ln.height = 8.0;
            ln.bounds = BoardRectDto{500.0, 290.0, 122.0, 24.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{0.0, 0.0});
            ops.append(AkdlLineOp{114.0, 0.0});
            ops.append(AkdlStrokeOp{AkdlColor{107, 70, 193, 255}, 2.2, 1, 1, {8.0, 5.0}, 0.0});
            ln.ops = encodeAkdl(ops);
            addItem(std::move(ln));
        }

        // 8. Frame 2 Text Callout Card (sans + monospace metrics)
        {
            BoardDrawItemDto card;
            card.id = QStringLiteral("el-text-metrics");
            card.epoch = 1;
            card.x = 618.0; card.y = 84.0; card.width = 428.0; card.height = 148.0;
            card.bounds = BoardRectDto{618.0, 84.0, 428.0, 148.0};
            card.ops = makeRoundedRectPathOps(
                428.0, 148.0, 10.0,
                {AkdlFillOp{AkdlColor{245, 247, 250, 255}},
                 AkdlStrokeOp{AkdlColor{208, 215, 222, 255}, 1.5, 1, 1, {}, 0.0},
                 AkdlTextLineOp{2, 16.0, AkdlColor{26, 29, 33, 255}, 18.0, 34.0, 390.0, 0,
                                QStringLiteral("Regional Pilot Benchmarks (Q4)")},
                 AkdlTextLineOp{2, 13.0, AkdlColor{92, 102, 112, 255}, 18.0, 62.0, 390.0, 0,
                                QStringLiteral("• Utrecht corridor: −34% peak commuter emissions")},
                 AkdlTextLineOp{2, 13.0, AkdlColor{92, 102, 112, 255}, 18.0, 86.0, 390.0, 0,
                                QStringLiteral("• Rotterdam docks: +22% shared e-cargo uptake")},
                 AkdlTextLineOp{3, 12.0, AkdlColor{11, 114, 133, 255}, 18.0, 118.0, 390.0, 0,
                                QStringLiteral("pipeline: akdl-v2 · tiles=native · pdf=vector")}});
            addItem(std::move(card));
        }

        // 9. Frame 2 Embedded Image (resolved via resolveAsset)
        {
            BoardDrawItemDto img;
            img.id = QStringLiteral("el-image-brand");
            img.epoch = 1;
            img.x = 618.0; img.y = 262.0; img.width = 136.0; img.height = 136.0;
            img.bounds = BoardRectDto{618.0, 262.0, 136.0, 136.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPathBeginOp{0});
            ops.append(AkdlMoveOp{10.0, 0.0});
            ops.append(AkdlLineOp{126.0, 0.0});
            ops.append(AkdlQuadOp{136.0, 0.0, 136.0, 10.0});
            ops.append(AkdlLineOp{136.0, 126.0});
            ops.append(AkdlQuadOp{136.0, 136.0, 126.0, 136.0});
            ops.append(AkdlLineOp{10.0, 136.0});
            ops.append(AkdlQuadOp{0.0, 136.0, 0.0, 126.0});
            ops.append(AkdlLineOp{0.0, 10.0});
            ops.append(AkdlQuadOp{0.0, 0.0, 10.0, 0.0});
            ops.append(AkdlCloseOp{});
            ops.append(AkdlFillOp{AkdlColor{255, 255, 255, 255}});
            ops.append(AkdlStrokeOp{AkdlColor{208, 215, 222, 255}, 1.5, 1, 1, {}, 0.0});
            ops.append(AkdlImageOp{QStringLiteral("file-brand-mark"),
                                   BoardRectDto{18.0, 18.0, 100.0, 100.0},
                                   BoardRectDto{0.0, 0.0, 1.0, 1.0}, 0});
            img.ops = encodeAkdl(ops);
            addItem(std::move(img));
        }

        // 10. Frame 2 Embed Placeholder (AKDL Tag 11)
        {
            BoardDrawItemDto emb;
            emb.id = QStringLiteral("el-embed-dash");
            emb.epoch = 1;
            emb.x = 776.0; emb.y = 262.0; emb.width = 270.0; emb.height = 136.0;
            emb.bounds = BoardRectDto{776.0, 262.0, 270.0, 136.0};
            QVector<AkdlOp> ops;
            ops.append(AkdlPlaceholderOp{2, BoardRectDto{0.0, 0.0, 270.0, 136.0},
                                         QStringLiteral("Embedded content · Circular Cities Telemetry")});
            emb.ops = encodeAkdl(ops);
            addItem(std::move(emb));
        }

        // Asset request for el-image-brand
        m_assetRequests = {
            BoardAssetRequestDto{QStringLiteral("file-brand-mark"),
                                 QStringLiteral("storage-brand-mark"),
                                 QStringLiteral("screen")},
        };

        // Overlay: 2 live remote cursors + laser trail + active countdown timer + frame labels
        m_overlay.frameLabels = m_frames;
        m_overlay.cursors = {
            BoardCursorDto{
                .clientId = 5101,
                .displayName = QStringLiteral("Maya Lin"),
                .color = QStringLiteral("#2B6CB0"),
                .x = 446.0,
                .y = 212.0,
                .buttonDown = false,
                .isLaser = false,
                .viewportBounds = BoardRectDto{40.0, 44.0, 500.0, 512.0},
                .isFollowed = false,
            },
            BoardCursorDto{
                .clientId = 5102,
                .displayName = QStringLiteral("Liam Patel"),
                .color = QStringLiteral("#2F855A"),
                .x = 918.0,
                .y = 456.0,
                .buttonDown = true,
                .isLaser = true,
                .viewportBounds = BoardRectDto{584.0, 44.0, 496.0, 512.0},
                .isFollowed = false,
            },
        };
        m_overlay.laserTrails = {
            BoardLaserTrailDto{
                .clientId = 5102,
                .color = QStringLiteral("#E03131"),
                .points = {
                    BoardPointDto{642.0, 446.0},
                    BoardPointDto{708.0, 474.0},
                    BoardPointDto{796.0, 434.0},
                    BoardPointDto{874.0, 468.0},
                    BoardPointDto{918.0, 456.0},
                },
            },
        };
        m_overlay.timer = BoardTimerDto{QStringLiteral("Maya Lin"), 272};
        m_overlay.gridSpacing = 24.0;
        m_pendingEffects = {
            BoardEffectDto{QStringLiteral("reaction"), QStringLiteral("\U0001F389"),
                           310.0, 132.0, QStringLiteral("Maya Lin"), QStringLiteral("#2B6CB0")},
        };

        m_ui.tool = QStringLiteral("select");
        m_ui.gridEnabled = true;
        m_ui.snapEnabled = true;
        m_ui.cursorKind = QStringLiteral("default");
        m_ui.style.values.strokeColor = QStringLiteral("#0B7285");
        m_ui.style.values.backgroundColor = QStringLiteral("#E6F7FA");
        m_ui.style.values.strokeWidth = 2.0;
        m_ui.style.values.strokeStyle = QStringLiteral("solid");
        m_ui.style.values.fillStyle = QStringLiteral("hachure");
        m_ui.style.values.roughness = 1.0;
        m_ui.style.values.rounded = true;
        m_ui.style.values.opacity = 100.0;
        m_ui.style.values.fontFamily = 2;
        m_ui.style.values.fontSize = 16.0;
        m_ui.style.values.textAlign = QStringLiteral("center");
        m_ui.style.values.startArrowhead = QStringLiteral("none");
        m_ui.style.values.endArrowhead = QStringLiteral("arrow");
        m_ui.style.values.arrowType = QStringLiteral("curved");
    }

    static BoardSelectionBoxDto makeSelectionBox(const BoardRectDto &r) {
        BoardSelectionBoxDto box;
        box.bounds = r;
        box.angle = 0.0;
        const double mx = r.x + r.width * 0.5;
        const double my = r.y + r.height * 0.5;
        const double rx = r.x + r.width;
        const double by = r.y + r.height;
        box.handles = {
            BoardHandleDto{QStringLiteral("nw"), BoardPointDto{r.x, r.y}},
            BoardHandleDto{QStringLiteral("n"), BoardPointDto{mx, r.y}},
            BoardHandleDto{QStringLiteral("ne"), BoardPointDto{rx, r.y}},
            BoardHandleDto{QStringLiteral("e"), BoardPointDto{rx, my}},
            BoardHandleDto{QStringLiteral("se"), BoardPointDto{rx, by}},
            BoardHandleDto{QStringLiteral("s"), BoardPointDto{mx, by}},
            BoardHandleDto{QStringLiteral("sw"), BoardPointDto{r.x, by}},
            BoardHandleDto{QStringLiteral("w"), BoardPointDto{r.x, my}},
            BoardHandleDto{QStringLiteral("rotate"), BoardPointDto{mx, r.y - 24.0}},
        };
        return box;
    }

    void selectSingleDemoElement() {
        m_ui.selectionCount = 1;
        m_ui.locked = false;
        m_ui.grouped = false;
        m_ui.style.mixedFields.clear();
        const BoardRectDto r{74.0, 84.0, 210.0, 112.0};
        m_overlay.selectionBox = makeSelectionBox(r);
        m_overlay.snapGuides = {
            BoardSnapGuideDto{BoardPointDto{74.0, 44.0}, BoardPointDto{74.0, 556.0}},
            BoardSnapGuideDto{BoardPointDto{40.0, 140.0}, BoardPointDto{540.0, 140.0}},
        };
    }

    BoardFrameDto buildFullFrame() const {
        BoardFrameDto frame;
        frame.rev = m_rev;
        frame.full = true;
        frame.hasOrder = true;
        frame.order = m_order;
        frame.upserts.reserve(m_order.size());
        for (const auto &id : m_order) {
            if (m_items.contains(id)) {
                frame.upserts.append(m_items.value(id));
            }
        }
        frame.backgroundColor = m_backgroundColor;
        frame.sceneBounds = m_sceneBounds;
        frame.frames = m_frames;
        frame.overlay = m_overlay;
        frame.cameraFitRect = m_pendingCameraFit;
        frame.effects = m_pendingEffects;
        frame.assetRequests = m_assetRequests;
        frame.ui = m_ui;
        frame.textEdit = m_activeTextEdit;
        return frame;
    }

    void emitChanged() {
        if (m_owner) {
            emit m_owner->documentChanged(m_sessionId, false);
        }
    }

    QString m_sessionId;
    QString m_docId;
    QString m_title;
    QPointer<MockAlkemioBackend> m_owner;
    CollabStatusDto m_status;
    quint64 m_rev = 1;
    QString m_backgroundColor;
    std::optional<BoardRectDto> m_sceneBounds;
    QVector<BoardFrameInfoDto> m_frames;
    QStringList m_order;
    QHash<QString, BoardDrawItemDto> m_items;
    QVector<BoardAssetRequestDto> m_assetRequests;
    BoardOverlayDto m_overlay;
    BoardUiStateDto m_ui;
    std::optional<BoardTextEditRequestDto> m_activeTextEdit;
    std::optional<quint64> m_followedClient;
    std::optional<BoardRectDto> m_pendingCameraFit;
    QVector<BoardEffectDto> m_pendingEffects;
    std::optional<BoardFrameDto> m_pendingDelta;
    BoardRectDto m_lastViewport;
    int m_parkCount = 0;
    mutable int m_minimapCallCount = 0;
    int m_discardCount = 0;
    int m_reloadSavedCount = 0;
    int m_pointerBatchCount = 0;
    int m_drawnSeq = 0;
    BoardPointDto m_lastPointerWorldPoint;
    int m_pointerCancelCount = 0;
    QString m_lastCropElementId;
    bool m_lastCropWasReset = false;
    std::optional<QPair<quint64, bool>> m_lastPinnedElbow;
};

} // namespace

void MockAlkemioBackend::openWhiteboard(
    const QString &id,
    const QString &intent,
    const QString & /*userName*/,
    const QString & /*userColor*/,
    std::function<void(BackendResult<std::shared_ptr<BoardSessionBridge>>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<std::shared_ptr<BoardSessionBridge>>::err(err));
        return;
    }
    auto existing = m_mockBoards.value(id);
    if (!existing || (existing->status().isOk() && existing->status().value->phase == QLatin1String("closed"))) {
        const QString title = m_documents.contains(id) ? m_documents.value(id).title : QStringLiteral("Untitled Whiteboard");
        existing = std::make_shared<MockBoardSessionBridge>(id, title, intent == QLatin1String("view"), this);
        m_mockBoards.insert(id, existing);
    }
    cb(BackendResult<std::shared_ptr<BoardSessionBridge>>::ok(existing));
}

// ============================================================================
// WP-M7: Mock Spaces Lens, RoomInterest lease tracker, /context & Collabora WOPI
// ============================================================================

void MockAlkemioBackend::acquireRoomInterest(const QString &roomId,
                                             RoomKind kind,
                                             std::function<void(BackendResult<quint64>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<quint64>::err(err));
        return;
    }
    const quint64 leaseId = m_nextRoomLeaseId++;
    m_activeRoomLeases.insert(leaseId, {roomId, kind});
    ++m_totalRoomInterestAcquires;
    cb(BackendResult<quint64>::ok(leaseId));
}

void MockAlkemioBackend::releaseRoomInterest(quint64 leaseId,
                                             std::function<void(BackendResult<Unit>)> cb) {
    if (leaseId != 0 && m_activeRoomLeases.remove(leaseId) > 0) {
        ++m_totalRoomInterestReleases;
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::fetchRoomMessageContext(
    const QString &roomId,
    const QString &eventId,
    int limit,
    std::function<void(BackendResult<RoomMessageContextPageDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<RoomMessageContextPageDto>::err(err));
        return;
    }
    const auto allItems = m_timelines.value(roomId);
    RoomMessageContextPageDto page;
    page.startToken = QStringLiteral("ctx-start-%1").arg(eventId);
    page.endToken = QStringLiteral("ctx-end-%1").arg(eventId);
    const int capped = qMax(1, limit);
    for (const auto &it : allItems) {
        if (it.id == eventId) {
            page.targetEventFound = true;
        }
        if (page.items.size() < capped) {
            page.items.append(it);
        }
    }
    cb(BackendResult<RoomMessageContextPageDto>::ok(std::move(page)));
}

QString MockAlkemioBackend::cachedSpacesJson() const {
    return QString::fromUtf8(
        QJsonDocument(QJsonArray::fromVariantList(m_spaces)).toJson(QJsonDocument::Compact));
}

void MockAlkemioBackend::listMySpacesJson(std::function<void(BackendResult<QString>)> cb) {
    ++m_listMySpacesCalls;
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    cb(BackendResult<QString>::ok(cachedSpacesJson()));
}

void MockAlkemioBackend::getSpaceDetailJson(const QString &spaceId,
                                            std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    if (!m_spaceDetails.contains(spaceId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("Space not found"), 0}));
        return;
    }
    QVariantMap detail = m_spaceDetails.value(spaceId);
    // Keep pinned status in sync with m_spaces
    for (const auto &sv : m_spaces) {
        const QVariantMap sm = sv.toMap();
        if (sm.value(QStringLiteral("id")).toString() == spaceId) {
            detail.insert(QStringLiteral("summary"), sm);
            break;
        }
    }
    const QString json = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(detail)).toJson(QJsonDocument::Compact));
    cb(BackendResult<QString>::ok(json));
}

void MockAlkemioBackend::listSpacePostsJson(const QString &spaceId,
                                            const QString &stageId,
                                            const QStringList &kinds,
                                            const QString & /*order*/,
                                            int first,
                                            const QString &after,
                                            std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    QVariantList matched;
    const auto posts = m_spacePosts.value(spaceId);
    for (const auto &pv : posts) {
        const QVariantMap pm = pv.toMap();
        if (!stageId.isEmpty() && pm.value(QStringLiteral("stage_id")).toString() != stageId) {
            continue;
        }
        if (!kinds.isEmpty() && !kinds.contains(pm.value(QStringLiteral("content_kind")).toString())) {
            continue;
        }
        matched.append(pm);
    }
    const int offset = after.isEmpty() ? 0 : qMax(0, after.toInt());
    const int pageSize = first > 0 ? first : static_cast<int>(matched.size());
    const QVariantList slice = matched.mid(offset, pageSize);
    const int nextOffset = offset + static_cast<int>(slice.size());
    const bool hasNext = nextOffset < matched.size();
    const QVariantMap page{
        {QStringLiteral("items"), slice},
        {QStringLiteral("end_cursor"), hasNext ? QVariant(QString::number(nextOffset)) : QVariant()},
        {QStringLiteral("has_next_page"), hasNext},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(page)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::getPostDetailJson(const QString &postId,
                                           std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    if (!m_postsById.contains(postId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("Post not found"), 0}));
        return;
    }
    const QString json = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(m_postsById.value(postId))).toJson(QJsonDocument::Compact));
    cb(BackendResult<QString>::ok(json));
}

void MockAlkemioBackend::listPostResponsesJson(const QString &postId,
                                               bool /*mineOnly*/,
                                               const QString & /*order*/,
                                               int first,
                                               const QString &after,
                                               std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    const QVariantList allItems = m_postResponses.value(postId);
    const int offset = after.isEmpty() ? 0 : qMax(0, after.toInt());
    const int pageSize = first > 0 ? first : static_cast<int>(allItems.size());
    const QVariantList slice = allItems.mid(offset, pageSize);
    const int nextOffset = offset + static_cast<int>(slice.size());
    const bool hasNext = nextOffset < allItems.size();
    const QVariantMap page{
        {QStringLiteral("items"), slice},
        {QStringLiteral("end_cursor"), hasNext ? QVariant(QString::number(nextOffset)) : QVariant()},
        {QStringLiteral("has_next_page"), hasNext},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(page)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::votePollJson(const QString &postId,
                                      const QStringList &optionIds,
                                      std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    if (!m_postsById.contains(postId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("Poll post not found"), 0}));
        return;
    }
    QVariantMap post = m_postsById.value(postId);
    QVariantMap poll = post.value(QStringLiteral("poll")).toMap();
    const int minChoices = poll.value(QStringLiteral("min_choices"), 1).toInt();
    const int maxChoices = poll.value(QStringLiteral("max_choices"), 1).toInt();
    const bool allowsMultiple = poll.value(QStringLiteral("allows_multiple"), false).toBool();
    if (optionIds.size() < minChoices) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::InvalidArgument, QStringLiteral("Select at least %1 option(s)").arg(minChoices), 0}));
        return;
    }
    const int effectiveMax = allowsMultiple ? (maxChoices > 0 ? maxChoices : 999) : 1;
    if (optionIds.size() > effectiveMax) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::InvalidArgument, QStringLiteral("Select at most %1 option(s)").arg(effectiveMax), 0}));
        return;
    }

    const QStringList prevVotes = poll.value(QStringLiteral("my_votes")).toStringList();
    QVariantList options = poll.value(QStringLiteral("options")).toList();
    int totalVotes = 0;
    for (int i = 0; i < options.size(); ++i) {
        QVariantMap opt = options.at(i).toMap();
        const QString oid = opt.value(QStringLiteral("id")).toString();
        int votes = opt.value(QStringLiteral("votes")).toInt();
        if (prevVotes.contains(oid)) {
            votes = qMax(0, votes - 1);
        }
        const bool selected = optionIds.contains(oid);
        if (selected) {
            votes += 1;
        }
        opt.insert(QStringLiteral("votes"), votes);
        opt.insert(QStringLiteral("mine"), selected);
        totalVotes += votes;
        options[i] = opt;
    }
    for (int i = 0; i < options.size(); ++i) {
        QVariantMap opt = options.at(i).toMap();
        const int votes = opt.value(QStringLiteral("votes")).toInt();
        const int pct = (totalVotes > 0) ? static_cast<int>((votes * 100 + totalVotes / 2) / totalVotes) : 0;
        opt.insert(QStringLiteral("percentage"), pct);
        options[i] = opt;
    }
    poll.insert(QStringLiteral("options"), options);
    poll.insert(QStringLiteral("total_votes"), totalVotes);
    poll.insert(QStringLiteral("my_votes"), optionIds);
    post.insert(QStringLiteral("poll"), poll);
    m_postsById.insert(postId, post);

    const QString spaceId = post.value(QStringLiteral("space_id")).toString();
    if (m_spacePosts.contains(spaceId)) {
        QVariantList list = m_spacePosts.value(spaceId);
        for (int i = 0; i < list.size(); ++i) {
            if (list.at(i).toMap().value(QStringLiteral("id")).toString() == postId) {
                list[i] = post;
                break;
            }
        }
        m_spacePosts.insert(spaceId, list);
    }

    const QString json = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(post)).toJson(QJsonDocument::Compact));
    cb(BackendResult<QString>::ok(json));
}

void MockAlkemioBackend::listSpaceActivityJson(const QString &spaceId,
                                               bool /*mineOnly*/,
                                               int first,
                                               const QString & /*after*/,
                                               std::function<void(BackendResult<QString>)> cb) {
    QVariantList items = m_spaceActivity.value(spaceId);
    if (first > 0 && items.size() > first) {
        items = items.mid(0, first);
    }
    const QVariantMap page{
        {QStringLiteral("items"), items},
        {QStringLiteral("end_cursor"), QVariant()},
        {QStringLiteral("has_next_page"), false},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(page)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::listSpaceMembersJson(const QString &spaceId,
                                              const QString &terms,
                                              int first,
                                              const QString &after,
                                              std::function<void(BackendResult<QString>)> cb) {
    const QVariantList all = m_spaceMembers.value(spaceId);
    QVariantList matched;
    const QString needle = terms.trimmed().toLower();
    for (const auto &mv : all) {
        const QVariantMap mm = mv.toMap();
        const QString name = mm.value(QStringLiteral("actor")).toMap().value(QStringLiteral("display_name")).toString().toLower();
        if (needle.isEmpty() || name.contains(needle)) {
            matched.append(mm);
        }
    }
    const int offset = after.isEmpty() ? 0 : qMax(0, after.toInt());
    const int pageSize = first > 0 ? first : static_cast<int>(matched.size());
    const QVariantList slice = matched.mid(offset, pageSize);
    const int nextOffset = offset + static_cast<int>(slice.size());
    const bool hasNext = nextOffset < matched.size();
    const QVariantMap page{
        {QStringLiteral("items"), slice},
        {QStringLiteral("end_cursor"), hasNext ? QVariant(QString::number(nextOffset)) : QVariant()},
        {QStringLiteral("has_next_page"), hasNext},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(page)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::joinSpace(const QString &spaceId,
                                   std::function<void(BackendResult<Unit>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<Unit>::err(err));
        return;
    }
    if (m_spaceDetails.contains(spaceId)) {
        QVariantMap detail = m_spaceDetails.value(spaceId);
        QVariantMap mem = detail.value(QStringLiteral("membership")).toMap();
        mem.insert(QStringLiteral("status"), QStringLiteral("member"));
        mem.insert(QStringLiteral("roles"), QStringList{QStringLiteral("member")});
        mem.insert(QStringLiteral("would_join"), QVariantList{});
        detail.insert(QStringLiteral("membership"), mem);
        QVariantMap can = detail.value(QStringLiteral("can")).toMap();
        can.insert(QStringLiteral("join"), false);
        detail.insert(QStringLiteral("can"), can);
        m_spaceDetails.insert(spaceId, detail);
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::respondToMembershipRequest(
    const QString &requestId,
    const QString &event,
    std::function<void(BackendResult<Unit>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<Unit>::err(err));
        return;
    }
    m_lastMembershipResponse = {requestId, event};
    const bool accepted = event.contains(QLatin1String("accept"), Qt::CaseInsensitive);
    for (auto it = m_spaceDetails.begin(); it != m_spaceDetails.end(); ++it) {
        QVariantMap detail = it.value();
        QVariantMap mem = detail.value(QStringLiteral("membership")).toMap();
        if (mem.value(QStringLiteral("request_id")).toString() == requestId) {
            mem.insert(QStringLiteral("status"), accepted ? QStringLiteral("member") : QStringLiteral("none"));
            mem.insert(QStringLiteral("request_id"), QVariant());
            mem.insert(QStringLiteral("request_available_events"), QStringList{});
            detail.insert(QStringLiteral("membership"), mem);
            it.value() = detail;
            for (int i = 0; i < m_spaces.size(); ++i) {
                QVariantMap sm = m_spaces.at(i).toMap();
                if (sm.value(QStringLiteral("id")).toString() == it.key()) {
                    sm.insert(QStringLiteral("membership_status"),
                              accepted ? QStringLiteral("member") : QStringLiteral("none"));
                    m_spaces[i] = sm;
                }
            }
        }
    }
    // Mirror Rust `viewer.pendingInvitations`: once answered on the server, `hasInvitationAction` clears
    // while `targetRequestId` remains on the historical notification record.
    for (auto &n : m_alkemioNotifications) {
        if (n.invitationRequestId == requestId || n.targetRequestId == requestId) {
            n.hasInvitationAction = false;
            n.invitationRequestId.clear();
            n.invitationSpaceId.clear();
            n.invitationAcceptEvent.clear();
            n.invitationRejectEvent.clear();
            n.briefingSection = n.isRead ? QStringLiteral("earlier") : QStringLiteral("moved");
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::pinSpace(const QString &spaceId,
                                  bool pinned,
                                  std::function<void(BackendResult<Unit>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<Unit>::err(err));
        return;
    }
    for (int i = 0; i < m_spaces.size(); ++i) {
        QVariantMap sm = m_spaces.at(i).toMap();
        if (sm.value(QStringLiteral("id")).toString() == spaceId) {
            sm.insert(QStringLiteral("is_pinned_local"), pinned);
            m_spaces[i] = sm;
            if (m_spaceDetails.contains(spaceId)) {
                QVariantMap detail = m_spaceDetails.value(spaceId);
                detail.insert(QStringLiteral("summary"), sm);
                m_spaceDetails.insert(spaceId, detail);
            }
            break;
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::recordRecentWorkItemJson(
    const QString &itemJson,
    std::function<void(BackendResult<Unit>)> cb) {
    const QJsonDocument doc = QJsonDocument::fromJson(itemJson.toUtf8());
    if (doc.isObject()) {
        const QVariantMap item = doc.object().toVariantMap();
        const QString oid = item.value(QStringLiteral("object_id")).toString();
        const QString kind = item.value(QStringLiteral("kind")).toString();
        QVariantList next;
        next.append(item);
        for (const auto &existing : m_continueWorkingItems) {
            const QVariantMap em = existing.toMap();
            if (em.value(QStringLiteral("object_id")).toString() == oid &&
                em.value(QStringLiteral("kind")).toString() == kind) {
                continue;
            }
            next.append(em);
        }
        m_continueWorkingItems = std::move(next);
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::listContinueWorkingJson(
    int limit,
    std::function<void(BackendResult<QString>)> cb) {
    QVariantList items;
    // Surface unfinished local drafts first (matching Rust `merge_continue_working_items`)
    for (const QString &did : m_postDraftOrder) {
        const auto it = m_postDrafts.constFind(did);
        if (it == m_postDrafts.constEnd()) {
            continue;
        }
        const QVariantMap &d = it.value();
        const QString sid = d.value(QStringLiteral("space_id")).toString();
        const QString spaceTitle = m_spaceDetails.value(sid).value(QStringLiteral("summary")).toMap()
                                       .value(QStringLiteral("display_name")).toString();
        const QString kind = d.value(QStringLiteral("kind")).toString();
        QString wk = QStringLiteral("post");
        if (kind == QLatin1String("memo")) wk = QStringLiteral("memo");
        else if (kind == QLatin1String("whiteboard")) wk = QStringLiteral("whiteboard");
        else if (kind.startsWith(QLatin1String("office_"))) wk = QStringLiteral("office_doc");
        else if (d.value(QStringLiteral("parent_is_post")).toBool()) wk = QStringLiteral("response");
        items.append(QVariantMap{
            {QStringLiteral("object_id"), did},
            {QStringLiteral("kind"), wk},
            {QStringLiteral("title"), d.value(QStringLiteral("title")).toString()},
            {QStringLiteral("space_id"), sid},
            {QStringLiteral("space_title"), spaceTitle},
            {QStringLiteral("is_local_draft"), true},
            {QStringLiteral("publish_state"), d.value(QStringLiteral("publish_state"), QStringLiteral("draft"))},
            {QStringLiteral("last_error"), d.value(QStringLiteral("last_error"))},
            {QStringLiteral("touched_at_ms"), d.value(QStringLiteral("updated_at_ms")).toLongLong()},
        });
    }
    for (const QVariant &v : m_continueWorkingItems) {
        items.append(v);
    }
    if (limit > 0 && items.size() > limit) {
        items = items.mid(0, limit);
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonArray::fromVariantList(items)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::getSpaceLensStateJson(
    const QString &spaceId,
    std::function<void(BackendResult<QString>)> cb) {
    if (!m_spaceLensStates.contains(spaceId)) {
        cb(BackendResult<QString>::ok(QStringLiteral("null")));
        return;
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(m_spaceLensStates.value(spaceId)))
            .toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::setSpaceLensStateJson(
    const QString &stateJson,
    std::function<void(BackendResult<Unit>)> cb) {
    const QJsonDocument doc = QJsonDocument::fromJson(stateJson.toUtf8());
    if (doc.isObject()) {
        const QVariantMap state = doc.object().toVariantMap();
        const QString sid = state.value(QStringLiteral("space_id")).toString();
        if (!sid.isEmpty()) {
            m_spaceLensStates.insert(sid, state);
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::openWopiDocument(
    const QString &documentId,
    std::function<void(BackendResult<WopiDocumentSessionDto>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<WopiDocumentSessionDto>::err(err));
        return;
    }
    ++m_wopiOpenCallCount;
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    const qint64 expiresAtMs = nowMs + m_wopiExpiryOffsetMs;
    const bool readOnly = (documentId == QLatin1String("doc-office-readonly"));
    WopiDocumentSessionDto session;
    session.documentId = documentId;
    session.docType = (documentId == QLatin1String("doc-office-slides"))
                          ? QStringLiteral("office_slides")
                          : (documentId == QLatin1String("doc-office-text")
                                 ? QStringLiteral("office_text")
                                 : QStringLiteral("office_sheet"));
    session.title = readOnly ? QStringLiteral("Municipal Grant Cap")
                             : QStringLiteral("Q3 Pilot Budget");
    session.editorUrl = QStringLiteral("https://office.alkem.io/browser/dist/cool.html?WOPISrc=https%3A%2F%2Falkem.io%2Fwopi%2Ffiles%2F%1&access_token=mock-token-%2")
                            .arg(documentId)
                            .arg(m_wopiOpenCallCount);
    session.token = QStringLiteral("mock-token-%1").arg(m_wopiOpenCallCount);
    session.expiresAt = QDateTime::fromMSecsSinceEpoch(expiresAtMs, QTimeZone::utc()).toString(Qt::ISODate);
    session.expiresAtMs = expiresAtMs;
    session.canEdit = !readOnly;
    session.editDeniedReason = readOnly
                                   ? QStringLiteral("You have view-only access to this document.")
                                   : QString();
    cb(BackendResult<WopiDocumentSessionDto>::ok(std::move(session)));
}

void MockAlkemioBackend::seedActivityStillOpenItemForDemo() {
    for (const auto &n : m_alkemioNotifications) {
        if (n.id == QLatin1String("notif-still-open")) {
            return;
        }
    }
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    if (m_spaceDetails.contains(QStringLiteral("space-coastal-harbor"))) {
        QVariantMap detail = m_spaceDetails.value(QStringLiteral("space-coastal-harbor"));
        QVariantMap mem = detail.value(QStringLiteral("membership")).toMap();
        mem.insert(QStringLiteral("status"), QStringLiteral("invited"));
        mem.insert(QStringLiteral("request_id"), QStringLiteral("req-harbor-still-open"));
        mem.insert(QStringLiteral("request_available_events"),
                   QStringList{QStringLiteral("ACCEPT"), QStringLiteral("REJECT")});
        detail.insert(QStringLiteral("membership"), mem);
        m_spaceDetails.insert(QStringLiteral("space-coastal-harbor"), detail);
    }
    m_alkemioNotifications.append(AlkemioNotificationItemDto{
        .id = QStringLiteral("notif-still-open"),
        .category = QStringLiteral("space_member"),
        .kind = QStringLiteral("invitation_received"),
        .title = QStringLiteral("Harbor Pilot · Reviewer invitation still open"),
        .body = QStringLiteral("You viewed this invitation earlier; accept or decline when ready."),
        .actorName = QStringLiteral("Maya Lin"),
        .actorAvatarMonogram = QStringLiteral("ML"),
        .actorAvatarColorIndex = 1,
        .isRead = true,
        .createdAtMs = now - 14LL * 3'600'000,
        .browserUrl = QStringLiteral("https://alkem.io/coastal/harbor-pilot/invitations"),
        .targetSpaceId = QStringLiteral("space-coastal-harbor"),
        .targetSpaceName = QStringLiteral("Harbor Pilot"),
        .targetRequestId = QStringLiteral("req-harbor-still-open"),
        .hasInvitationAction = true,
        .invitationRequestId = QStringLiteral("req-harbor-still-open"),
        .invitationSpaceId = QStringLiteral("space-coastal-harbor"),
        .invitationAcceptEvent = QStringLiteral("ACCEPT"),
        .invitationRejectEvent = QStringLiteral("REJECT"),
        .briefingSection = QStringLiteral("still_open"),
    });
}

void MockAlkemioBackend::seedActivityOfficeAndPdfForDemo() {
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    auto hasId = [this](const QString &id) {
        for (const auto &n : m_alkemioNotifications) {
            if (n.id == id) return true;
        }
        return false;
    };
    if (!hasId(QStringLiteral("notif-office-budget"))) {
        m_alkemioNotifications.append(AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-office-budget"),
            .category = QStringLiteral("Document"),
            .kind = QStringLiteral("mention"),
            .title = QStringLiteral("Liam Patel · Q3 Pilot Budget.ods"),
            .body = QStringLiteral("Updated municipal matching formulas in row 14 — please review before Friday."),
            .actorName = QStringLiteral("Liam Patel"),
            .actorAvatarMonogram = QStringLiteral("LP"),
            .actorAvatarColorIndex = 2,
            .isRead = false,
            .createdAtMs = now - 12LL * 60'000,
            .browserUrl = QStringLiteral("https://alkem.io/coastal/documents/q3-pilot-budget"),
            .hasDocumentTarget = true,
            .documentId = QStringLiteral("doc-office-budget"),
            .documentKind = QStringLiteral("office_sheet"),
            .documentTitle = QStringLiteral("Q3 Pilot Budget.ods"),
            .documentUrl = QStringLiteral("https://alkem.io/coastal/documents/q3-pilot-budget"),
            .documentDiscussionRoomId = QStringLiteral("room-doc-office-budget"),
            .targetSpaceId = QStringLiteral("space-coastal"),
            .targetSpaceName = QStringLiteral("Coastal Resilience"),
            .briefingSection = QStringLiteral("needs_you"),
        });
    }
    if (!hasId(QStringLiteral("notif-pdf-brief"))) {
        m_alkemioNotifications.append(AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-pdf-brief"),
            .category = QStringLiteral("Document"),
            .kind = QStringLiteral("post_published"),
            .title = QStringLiteral("Sofia Morales · Coastal Adaptation Grant Brief.pdf"),
            .body = QStringLiteral("Uploaded the final Q3 municipal matching terms PDF for pilot districts."),
            .actorName = QStringLiteral("Sofia Morales"),
            .actorAvatarMonogram = QStringLiteral("SM"),
            .actorAvatarColorIndex = 4,
            .isRead = false,
            .createdAtMs = now - 28LL * 60'000,
            .browserUrl = QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief"),
            .hasDocumentTarget = true,
            .documentId = QStringLiteral("doc-pdf-brief"),
            .documentKind = QStringLiteral("pdf"),
            .documentTitle = QStringLiteral("Coastal Adaptation Grant Brief.pdf"),
            .documentUrl = QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief"),
            .documentDiscussionRoomId = QStringLiteral("room-doc-pdf-brief"),
            .targetSpaceId = QStringLiteral("space-coastal"),
            .targetSpaceName = QStringLiteral("Coastal Resilience"),
            .briefingSection = QStringLiteral("moved"),
        });
    }
}

void MockAlkemioBackend::setRoomInterestSlot(const QString &slot,
                                             const QString &roomId,
                                             RoomKind /*kind*/,
                                             std::function<void(BackendResult<Unit>)> cb) {
    const QString key = slot.trimmed();
    if (key.isEmpty()) {
        cb(BackendResult<Unit>::err(BackendError{ErrorKind::InvalidArgument, QStringLiteral("empty slot"), 0}));
        return;
    }
    const QString nextRoom = roomId.trimmed();
    const QString prevRoom = m_activeRoomSlots.value(key);
    if (prevRoom == nextRoom) {
        cb(BackendResult<Unit>::ok(Unit{}));
        return;
    }
    if (!prevRoom.isEmpty()) {
        m_activeRoomSlots.remove(key);
        ++m_totalRoomInterestReleases;
    }
    if (!nextRoom.isEmpty()) {
        m_activeRoomSlots.insert(key, nextRoom);
        ++m_totalRoomInterestAcquires;
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::clearAllRoomInterestSlots(std::function<void(BackendResult<Unit>)> cb) {
    m_totalRoomInterestReleases += static_cast<int>(m_activeRoomSlots.size());
    m_activeRoomSlots.clear();
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::resolveAlkemioLinkJson(const QString &url,
                                                std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    const QString trimmed = url.trimmed();
    QVariantMap out;
    if (trimmed.contains(QLatin1String("/chat/room-"))) {
        const QString roomId = trimmed.mid(trimmed.indexOf(QLatin1String("/chat/")) + 6).section(QLatin1Char('?'), 0, 0);
        out = QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("chat")},
            {QStringLiteral("room_id"), roomId},
        };
    } else if (trimmed.contains(QLatin1String("doc-pdf-brief")) || trimmed.endsWith(QLatin1String(".pdf"))) {
        out = QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("document")},
            {QStringLiteral("target"), QVariantMap{
                {QStringLiteral("id"), QStringLiteral("doc-pdf-brief")},
                {QStringLiteral("kind"), QStringLiteral("pdf")},
                {QStringLiteral("title"), QStringLiteral("Coastal Adaptation Grant Brief.pdf")},
                {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief")},
                {QStringLiteral("discussion_room_id"), QStringLiteral("room-doc-pdf-brief")},
                {QStringLiteral("can_read"), true},
                {QStringLiteral("can_edit"), false},
                {QStringLiteral("content_file_mime"), QStringLiteral("application/pdf")},
                {QStringLiteral("content_file_size"), 2840},
            }},
        };
    } else if (trimmed.contains(QLatin1String("doc-office-budget")) || trimmed.contains(QLatin1String("q3-pilot-budget"))) {
        out = QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("document")},
            {QStringLiteral("target"), QVariantMap{
                {QStringLiteral("id"), QStringLiteral("doc-office-budget")},
                {QStringLiteral("kind"), QStringLiteral("office_sheet")},
                {QStringLiteral("title"), QStringLiteral("Q3 Pilot Budget.ods")},
                {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/documents/q3-pilot-budget")},
                {QStringLiteral("discussion_room_id"), QStringLiteral("room-doc-office-budget")},
                {QStringLiteral("can_read"), true},
                {QStringLiteral("can_edit"), true},
            }},
        };
    } else if (trimmed.contains(QLatin1String("/collaboration/policy-sprint")) ||
               trimmed.contains(QLatin1String("doc-memo-policy"))) {
        out = QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("document")},
            {QStringLiteral("target"), QVariantMap{
                {QStringLiteral("id"), QStringLiteral("doc-memo-policy")},
                {QStringLiteral("kind"), QStringLiteral("memo")},
                {QStringLiteral("title"), QStringLiteral("Climate Lab Policy Sprint")},
                {QStringLiteral("url"), QStringLiteral("https://alkem.io/climate-lab/collaboration/policy-sprint")},
                {QStringLiteral("discussion_room_id"), QStringLiteral("room-doc-office-budget")},
                {QStringLiteral("can_read"), true},
                {QStringLiteral("can_edit"), true},
            }},
        };
    } else if (trimmed.contains(QLatin1String("mobility-map")) || trimmed.contains(QLatin1String("doc-board-mobility"))) {
        out = QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("document")},
            {QStringLiteral("target"), QVariantMap{
                {QStringLiteral("id"), QStringLiteral("doc-board-mobility")},
                {QStringLiteral("kind"), QStringLiteral("whiteboard")},
                {QStringLiteral("title"), QStringLiteral("Circular Mobility System Map")},
                {QStringLiteral("url"), QStringLiteral("https://alkem.io/circular-cities/collaboration/mobility-map")},
                {QStringLiteral("can_read"), true},
                {QStringLiteral("can_edit"), true},
            }},
        };
    } else if (trimmed.contains(QLatin1String("/posts/"))) {
        if (!m_preferences.experimentalSpacesEnabled) {
            out = QVariantMap{
                {QStringLiteral("kind"), QStringLiteral("external_url")},
                {QStringLiteral("url"), trimmed},
            };
        } else {
            out = QVariantMap{
                {QStringLiteral("kind"), QStringLiteral("post")},
                {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
                {QStringLiteral("post_id"), QStringLiteral("post-coastal-callout")},
                {QStringLiteral("title"), QStringLiteral("Pilot location proposals")},
                {QStringLiteral("url"), trimmed},
            };
        }
    } else if (trimmed == QLatin1String("https://alkem.io/coastal") ||
               trimmed.startsWith(QLatin1String("https://alkem.io/coastal/"))) {
        if (!m_preferences.experimentalSpacesEnabled) {
            out = QVariantMap{
                {QStringLiteral("kind"), QStringLiteral("external_url")},
                {QStringLiteral("url"), trimmed},
            };
        } else {
            out = QVariantMap{
                {QStringLiteral("kind"), QStringLiteral("space")},
                {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
                {QStringLiteral("title"), QStringLiteral("Coastal Resilience")},
                {QStringLiteral("url"), trimmed},
            };
        }
    } else {
        out = QVariantMap{
            {QStringLiteral("kind"), QStringLiteral("external_url")},
            {QStringLiteral("url"), trimmed},
        };
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(out)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::resolveDocumentTargetJson(const QString &documentId,
                                                   std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    QVariantMap t;
    if (documentId == QLatin1String("doc-pdf-brief")) {
        t = QVariantMap{
            {QStringLiteral("id"), documentId},
            {QStringLiteral("kind"), QStringLiteral("pdf")},
            {QStringLiteral("title"), QStringLiteral("Coastal Adaptation Grant Brief.pdf")},
            {QStringLiteral("url"), QStringLiteral("https://alkem.io/coastal/documents/doc-pdf-brief")},
            {QStringLiteral("discussion_room_id"), QStringLiteral("room-doc-pdf-brief")},
            {QStringLiteral("can_read"), true},
            {QStringLiteral("can_edit"), false},
            {QStringLiteral("content_file_mime"), QStringLiteral("application/pdf")},
        };
    } else if (documentId == QLatin1String("doc-office-budget") || documentId == QLatin1String("doc-office-readonly")) {
        t = QVariantMap{
            {QStringLiteral("id"), documentId},
            {QStringLiteral("kind"), QStringLiteral("office_sheet")},
            {QStringLiteral("title"), documentId == QLatin1String("doc-office-readonly")
                                          ? QStringLiteral("Municipal Grant Cap")
                                          : QStringLiteral("Q3 Pilot Budget.ods")},
            {QStringLiteral("url"), documentId == QLatin1String("doc-office-readonly")
                                        ? QVariant()
                                        : QVariant(QStringLiteral("https://alkem.io/coastal/documents/q3-pilot-budget"))},
            {QStringLiteral("discussion_room_id"), QStringLiteral("room-doc-office-budget")},
            {QStringLiteral("can_read"), true},
            {QStringLiteral("can_edit"), documentId != QLatin1String("doc-office-readonly")},
        };
    } else if (m_documents.contains(documentId)) {
        const auto &d = m_documents.value(documentId);
        t = QVariantMap{
            {QStringLiteral("id"), d.id},
            {QStringLiteral("kind"), d.kind},
            {QStringLiteral("title"), d.title},
            {QStringLiteral("url"), d.url},
            {QStringLiteral("can_read"), d.can.read},
            {QStringLiteral("can_edit"), d.can.edit},
        };
    } else {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("Document not found"), 0}));
        return;
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(t)).toJson(QJsonDocument::Compact))));
}

namespace {

QByteArray buildSampleTwoPagePdfBytes(const QString &title) {
    auto escapePdfStr = [](const QString &s) {
        QByteArray raw = s.toLatin1();
        raw.replace("\\", "\\\\");
        raw.replace("(", "\\(");
        raw.replace(")", "\\)");
        return raw;
    };
    const QByteArray t = escapePdfStr(title);
    const QByteArray stream1 =
        "0.043 0.447 0.522 rg\n"
        "54 756 487 4 re f\n"
        "0.10 0.12 0.14 rg\n"
        "BT /F1 20 Tf 54 720 Td (" + t + ") Tj ET\n"
        "0.35 0.39 0.44 rg\n"
        "BT /F1 11 Tf 54 696 Td (Coastal Resilience Hub  -  Q3 Municipal Adaptation Grant Brief  (Page 1 of 2)) Tj ET\n"
        "0.12 0.14 0.16 rg\n"
        "BT /F1 13 Tf 54 656 Td (1. Executive Summary) Tj ET\n"
        "BT /F1 11 Tf 54 636 Td (Three harbor districts passed initial engineering feasibility for Q3 pilot funding:) Tj ET\n"
        "BT /F1 11 Tf 70 616 Td (- Rotterdam South: Modular floating breakwater, EUR 40,000 cap, 1.2 km quay protection.) Tj ET\n"
        "BT /F1 11 Tf 70 598 Td (- Zeeland Delta: 14 hectares intertidal saltmarsh buffer, 45% storm-wave attenuation.) Tj ET\n"
        "BT /F1 11 Tf 70 580 Td (- North Pier: Low-power LoRaWAN surge-sensor telemetry network across 18 buoys.) Tj ET\n"
        "0.94 0.97 0.98 rg\n"
        "54 470 487 86 re f\n"
        "0.043 0.447 0.522 rg\n"
        "54 470 4 86 re f\n"
        "0.12 0.14 0.16 rg\n"
        "BT /F1 11 Tf 70 534 Td (Eligibility Gate: Municipal matching contribution >= 40% confirmed in writing.) Tj ET\n"
        "BT /F1 11 Tf 70 514 Td (Contingency Reserve: Minimum 12% retained across all funded pilot sites.) Tj ET\n"
        "BT /F1 11 Tf 70 494 Td (Submission Window: Closes Friday 16:00 UTC in Coastal Resilience Space.) Tj ET\n";

    const QByteArray stream2 =
        "0.043 0.447 0.522 rg\n"
        "54 756 487 4 re f\n"
        "0.10 0.12 0.14 rg\n"
        "BT /F1 18 Tf 54 720 Td (2. Municipal Matching Schedule  (Page 2 of 2)) Tj ET\n"
        "0.35 0.39 0.44 rg\n"
        "BT /F1 11 Tf 54 694 Td (Approved budget milestones and verification checkpoints for Q3 disbursement.) Tj ET\n"
        "0.12 0.14 0.16 rg\n"
        "BT /F1 11 Tf 54 654 Td (Milestone M1 (Week 2): Site baseline survey & environmental permit verification.) Tj ET\n"
        "BT /F1 11 Tf 54 634 Td (Milestone M2 (Week 6): Pilot hardware installation & harbor guild maintenance sign-off.) Tj ET\n"
        "BT /F1 11 Tf 54 614 Td (Milestone M3 (Week 12): Open telemetry data published under EUPL-1.2 license.) Tj ET\n";

    QByteArray pdf = "%PDF-1.4\n";
    QVector<int> offsets;
    auto addObj = [&](int num, const QByteArray &body) {
        offsets.append(pdf.size());
        pdf.append(QByteArray::number(num) + " 0 obj\n" + body + "\nendobj\n");
    };
    addObj(1, "<< /Type /Catalog /Pages 2 0 R >>");
    addObj(2, "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>");
    addObj(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>");
    addObj(4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>");
    addObj(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>");
    addObj(6, "<< /Length " + QByteArray::number(stream1.size()) + " >>\nstream\n" + stream1 + "endstream");
    addObj(7, "<< /Length " + QByteArray::number(stream2.size()) + " >>\nstream\n" + stream2 + "endstream");

    const int xrefPos = pdf.size();
    pdf.append("xref\n0 " + QByteArray::number(offsets.size() + 1) + "\n");
    pdf.append("0000000000 65535 f \n");
    for (int off : offsets) {
        pdf.append(QByteArray::number(off).rightJustified(10, '0') + " 00000 n \n");
    }
    pdf.append("trailer\n<< /Size " + QByteArray::number(offsets.size() + 1) + " /Root 1 0 R >>\nstartxref\n");
    pdf.append(QByteArray::number(xrefPos) + "\n%%EOF\n");
    return pdf;
}

} // namespace

void MockAlkemioBackend::fetchDocumentPdfJson(const QString &documentId,
                                              std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    ++m_pdfFetchCallCount;
    const QString title = (documentId == QLatin1String("doc-pdf-nourl"))
                              ? QStringLiteral("Private Grant Annex.pdf")
                              : QStringLiteral("Coastal Adaptation Grant Brief.pdf");
    const QString filename = (documentId == QLatin1String("doc-pdf-nourl"))
                                 ? QStringLiteral("private-grant-annex.pdf")
                                 : QStringLiteral("coastal-adaptation-grant-brief.pdf");
    const QByteArray bytes = buildSampleTwoPagePdfBytes(title);
    const QString path = m_mockPdfTempDir.isValid()
                             ? m_mockPdfTempDir.filePath(filename)
                             : QString();
    if (!path.isEmpty()) {
        QFile f(path);
        if (f.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            f.write(bytes);
        }
    }
    const QVariantMap dto{
        {QStringLiteral("document_id"), documentId},
        {QStringLiteral("title"), title},
        {QStringLiteral("local_path"), path},
        {QStringLiteral("filename"), filename},
        {QStringLiteral("size_bytes"), static_cast<qulonglong>(bytes.size())},
        {QStringLiteral("url"), documentId == QLatin1String("doc-pdf-nourl")
                                    ? QVariant()
                                    : QVariant(QStringLiteral("https://alkem.io/coastal/documents/%1").arg(documentId))},
        {QStringLiteral("discussion_room_id"), QStringLiteral("room-doc-pdf-brief")},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(dto)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::reloadDocumentPdfJson(const QString &documentId,
                                               std::function<void(BackendResult<QString>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<QString>::err(err));
        return;
    }
    ++m_pdfReloadCallCount;
    fetchDocumentPdfJson(documentId, std::move(cb));
}

void MockAlkemioBackend::evictSpaceLocalState(const QString &spaceId,
                                              const QStringList &spaceRoomIds,
                                              std::function<void(BackendResult<Unit>)> cb) {
    if (m_nextError) {
        auto err = *m_nextError;
        m_nextError.reset();
        cb(BackendResult<Unit>::err(err));
        return;
    }
    if (!spaceId.isEmpty()) {
        m_evictedSpaceIds.append(spaceId);
    }
    m_lastEvictedSpaceRoomIds = spaceRoomIds;
    m_spaceLensStates.remove(spaceId);
    for (const QString &rid : spaceRoomIds) {
        for (auto it = m_activeRoomSlots.begin(); it != m_activeRoomSlots.end();) {
            if (it.value() == rid) {
                it = m_activeRoomSlots.erase(it);
                ++m_totalRoomInterestReleases;
            } else {
                ++it;
            }
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::seedGroupedActivityRepliesForDemo() {
    const std::int64_t now = QDateTime::currentMSecsSinceEpoch();
    auto appendIfMissing = [this](const AlkemioNotificationItemDto &dto) {
        for (const auto &it : m_alkemioNotifications) {
            if (it.id == dto.id) {
                return;
            }
        }
        m_alkemioNotifications.prepend(dto);
    };

    appendIfMissing(AlkemioNotificationItemDto{
        .id = QStringLiteral("notif-reply-group-3"),
        .category = QStringLiteral("Comment"),
        .kind = QStringLiteral("comment_reply"),
        .title = QStringLiteral("Evaluation criteria"),
        .body = QStringLiteral("Confirmed winter inspection schedule for Zeeland Delta."),
        .actorName = QStringLiteral("Liam Patel"),
        .actorAvatarMonogram = QStringLiteral("LP"),
        .actorAvatarColorIndex = 2,
        .isRead = false,
        .createdAtMs = now - 180'000,
        .browserUrl = QStringLiteral("https://alkem.io/coastal/posts/evaluation-criteria"),
        .targetRoomId = QStringLiteral("room-post-callout-comments"),
        .targetMessageId = QStringLiteral("msg-callout-1"),
        .targetSpaceId = QStringLiteral("space-coastal"),
        .targetSpaceName = QStringLiteral("Coastal Resilience"),
        .targetPostId = QStringLiteral("post-coastal-criteria"),
        .briefingSection = QStringLiteral("moved"),
    });
    appendIfMissing(AlkemioNotificationItemDto{
        .id = QStringLiteral("notif-reply-group-2"),
        .category = QStringLiteral("Comment"),
        .kind = QStringLiteral("mention"),
        .title = QStringLiteral("Evaluation criteria"),
        .body = QStringLiteral("Added municipal matching breakdown to Annex B — could you double-check Table 2?"),
        .actorName = QStringLiteral("Maya Lin"),
        .actorAvatarMonogram = QStringLiteral("ML"),
        .actorAvatarColorIndex = 1,
        .isRead = false,
        .createdAtMs = now - 120'000,
        .browserUrl = QStringLiteral("https://alkem.io/coastal/posts/evaluation-criteria"),
        .targetRoomId = QStringLiteral("room-post-callout-comments"),
        .targetMessageId = QStringLiteral("msg-callout-2"),
        .targetSpaceId = QStringLiteral("space-coastal"),
        .targetSpaceName = QStringLiteral("Coastal Resilience"),
        .targetPostId = QStringLiteral("post-coastal-criteria"),
        .briefingSection = QStringLiteral("needs_you"),
    });
    appendIfMissing(AlkemioNotificationItemDto{
        .id = QStringLiteral("notif-reply-group-1"),
        .category = QStringLiteral("Comment"),
        .kind = QStringLiteral("comment_reply"),
        .title = QStringLiteral("Evaluation criteria"),
        .body = QStringLiteral("Ready for final sign-off before Friday 16:00 UTC."),
        .actorName = QStringLiteral("Sofia Morales"),
        .actorAvatarMonogram = QStringLiteral("SM"),
        .actorAvatarColorIndex = 4,
        .isRead = false,
        .createdAtMs = now - 60'000,
        .browserUrl = QStringLiteral("https://alkem.io/coastal/posts/evaluation-criteria"),
        .targetRoomId = QStringLiteral("room-post-callout-comments"),
        .targetMessageId = QStringLiteral("msg-callout-2"),
        .targetSpaceId = QStringLiteral("space-coastal"),
        .targetSpaceName = QStringLiteral("Coastal Resilience"),
        .targetPostId = QStringLiteral("post-coastal-criteria"),
        .briefingSection = QStringLiteral("moved"),
    });
}

void MockAlkemioBackend::seedExtraPostsForPaginationTest(const QString &spaceId, int extraCount) {
    QVariantList list = m_spacePosts.value(spaceId);
    for (int i = 0; i < extraCount; ++i) {
        const QString id = QStringLiteral("post-page-%1").arg(i + 1);
        const QVariantMap pm{
            {QStringLiteral("id"), id},
            {QStringLiteral("space_id"), spaceId},
            {QStringLiteral("title"), QStringLiteral("Paginated Post %1").arg(i + 1)},
            {QStringLiteral("content_kind"), QStringLiteral("text")},
            {QStringLiteral("status"), QStringLiteral("published")},
        };
        list.append(pm);
        m_postsById.insert(id, pm);
    }
    m_spacePosts.insert(spaceId, list);
}

void MockAlkemioBackend::seedExtraResponsesForPaginationTest(const QString &postId, int extraCount) {
    QVariantList list = m_postResponses.value(postId);
    for (int i = 0; i < extraCount; ++i) {
        const QString id = QStringLiteral("resp-page-%1").arg(i + 1);
        const QVariantMap rm{
            {QStringLiteral("id"), id},
            {QStringLiteral("parent_post_id"), postId},
            {QStringLiteral("title"), QStringLiteral("Paginated Response %1").arg(i + 1)},
            {QStringLiteral("content_kind"), QStringLiteral("text")},
        };
        list.append(rm);
        m_postsById.insert(id, rm);
    }
    m_postResponses.insert(postId, list);
}

void MockAlkemioBackend::seedExtraMembersForPaginationTest(const QString &spaceId, int extraCount) {
    QVariantList list = m_spaceMembers.value(spaceId);
    for (int i = 0; i < extraCount; ++i) {
        const QVariantMap actor{
            {QStringLiteral("id"), QStringLiteral("actor-page-%1").arg(i + 1)},
            {QStringLiteral("display_name"), QStringLiteral("Member %1").arg(i + 1)},
            {QStringLiteral("avatar_monogram"), QStringLiteral("M%1").arg((i + 1) % 10)},
            {QStringLiteral("avatar_color_index"), (i + 1) % 5},
        };
        list.append(QVariantMap{
            {QStringLiteral("id"), QStringLiteral("mem-page-%1").arg(i + 1)},
            {QStringLiteral("actor"), actor},
            {QStringLiteral("roles"), QStringList{QStringLiteral("member")}},
        });
    }
    m_spaceMembers.insert(spaceId, list);
}

// ---- WP-M7-2: Spaces Phase 2 Mock Implementation ----

void MockAlkemioBackend::seedDraftsForDemo() {
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    const QString draft1Id = QStringLiteral("draft-coastal-notes");
    const QString draft2Id = QStringLiteral("draft-coastal-failed");
    if (!m_postDrafts.contains(draft1Id)) {
        m_postDrafts.insert(draft1Id, QVariantMap{
            {QStringLiteral("id"), draft1Id},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("parent_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("parent_is_post"), false},
            {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
            {QStringLiteral("kind"), QStringLiteral("text")},
            {QStringLiteral("title"), QStringLiteral("Storm surge sensor maintenance checklist")},
            {QStringLiteral("tagline"), QStringLiteral("Draft quarterly schedule for harbor pier teams.")},
            {QStringLiteral("description"), QStringLiteral("Outline inspection intervals and battery swap logistics ahead of winter tides.")},
            {QStringLiteral("comments_enabled"), true},
            {QStringLiteral("publish_immediately"), true},
            {QStringLiteral("notify_members"), true},
            {QStringLiteral("publish_state"), QStringLiteral("draft")},
            {QStringLiteral("created_at_ms"), now - 20 * 60'000},
            {QStringLiteral("updated_at_ms"), now - 5 * 60'000},
        });
        m_postDraftOrder.prepend(draft1Id);
    }
    if (!m_postDrafts.contains(draft2Id)) {
        m_postDrafts.insert(draft2Id, QVariantMap{
            {QStringLiteral("id"), draft2Id},
            {QStringLiteral("space_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("parent_id"), QStringLiteral("space-coastal")},
            {QStringLiteral("parent_is_post"), false},
            {QStringLiteral("stage_id"), QStringLiteral("stage-coastal-2")},
            {QStringLiteral("kind"), QStringLiteral("memo")},
            {QStringLiteral("title"), QStringLiteral("Q3 hydrology benchmark summary")},
            {QStringLiteral("tagline"), QStringLiteral("Comparative notes across the three shortlisted basins.")},
            {QStringLiteral("description"), QStringLiteral("Includes updated baseline tide levels and municipal grant caps.")},
            {QStringLiteral("comments_enabled"), true},
            {QStringLiteral("publish_immediately"), true},
            {QStringLiteral("notify_members"), false},
            {QStringLiteral("publish_state"), QStringLiteral("failed")},
            {QStringLiteral("last_error"), QStringLiteral("Network connection interrupted while publishing. Your draft is safely saved.")},
            {QStringLiteral("created_at_ms"), now - 45 * 60'000},
            {QStringLiteral("updated_at_ms"), now - 12 * 60'000},
        });
        m_postDraftOrder.append(draft2Id);
    }
}

void MockAlkemioBackend::savePostDraftJson(const QString &draftJson,
                                           std::function<void(BackendResult<QString>)> cb) {
    const QJsonDocument doc = QJsonDocument::fromJson(draftJson.toUtf8());
    if (!doc.isObject()) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::InvalidArgument, QStringLiteral("invalid draft JSON"), 0}));
        return;
    }
    QVariantMap draft = doc.object().toVariantMap();
    QString id = draft.value(QStringLiteral("id")).toString().trimmed();
    if (id.isEmpty() || id == QLatin1String("00000000-0000-0000-0000-000000000000")) {
        id = QUuid::createUuid().toString(QUuid::WithoutBraces);
        draft.insert(QStringLiteral("id"), id);
    }
    if (m_postDrafts.contains(id)) {
        const QString existingState = m_postDrafts.value(id).value(QStringLiteral("publish_state")).toString();
        if (existingState == QLatin1String("publishing")) {
            cb(BackendResult<QString>::err(
                BackendError{ErrorKind::InvalidArgument, QStringLiteral("cannot modify draft while publishing"), 0}));
            return;
        }
        // Preserve server/core-owned publish_state & last_error
        draft.insert(QStringLiteral("publish_state"), existingState.isEmpty() ? QStringLiteral("draft") : existingState);
        if (m_postDrafts.value(id).contains(QStringLiteral("last_error"))) {
            draft.insert(QStringLiteral("last_error"), m_postDrafts.value(id).value(QStringLiteral("last_error")));
        }
        draft.insert(QStringLiteral("created_at_ms"), m_postDrafts.value(id).value(QStringLiteral("created_at_ms")));
    } else {
        draft.insert(QStringLiteral("publish_state"), QStringLiteral("draft"));
        draft.remove(QStringLiteral("last_error"));
        draft.insert(QStringLiteral("created_at_ms"), QDateTime::currentMSecsSinceEpoch());
    }
    draft.insert(QStringLiteral("updated_at_ms"), QDateTime::currentMSecsSinceEpoch());
    m_postDrafts.insert(id, draft);
    m_postDraftOrder.removeAll(id);
    m_postDraftOrder.prepend(id);
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(draft)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::listPostDraftsJson(const QString &spaceId,
                                            std::function<void(BackendResult<QString>)> cb) {
    QVariantList out;
    const QString filterSid = spaceId.trimmed();
    for (const QString &did : m_postDraftOrder) {
        const auto it = m_postDrafts.constFind(did);
        if (it == m_postDrafts.constEnd()) {
            continue;
        }
        if (!filterSid.isEmpty() && it->value(QStringLiteral("space_id")).toString() != filterSid) {
            continue;
        }
        out.append(*it);
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonArray::fromVariantList(out)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::deletePostDraft(const QString &draftId,
                                         std::function<void(BackendResult<bool>)> cb) {
    const bool removed = m_postDrafts.remove(draftId) > 0;
    m_postDraftOrder.removeAll(draftId);
    cb(BackendResult<bool>::ok(removed));
}

void MockAlkemioBackend::publishPostDraftJson(const QString &draftId,
                                              std::function<void(BackendResult<QString>)> cb) {
    if (!m_postDrafts.contains(draftId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("draft not found"), 0}));
        return;
    }
    QVariantMap draft = m_postDrafts.value(draftId);
    if (!m_failNextDraftPublishError.isEmpty()) {
        const QString errMsg = m_failNextDraftPublishError;
        m_failNextDraftPublishError.clear();
        // Mirror Rust core: persist authoritative `last_error` on the draft (e.g. "check the Space before retrying")
        // while returning a shorter transport error to verify the UI reloads and preserves the core draft's `last_error`.
        draft.insert(QStringLiteral("publish_state"), QStringLiteral("failed"));
        draft.insert(QStringLiteral("last_error"), errMsg);
        draft.insert(QStringLiteral("updated_at_ms"), QDateTime::currentMSecsSinceEpoch());
        m_postDrafts.insert(draftId, draft);
        cb(BackendResult<QString>::err(BackendError{ErrorKind::Network, QStringLiteral("network request failed"), 0}));
        return;
    }
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    const QString newPostId = QStringLiteral("post-created-%1").arg(m_nextCreatedPostSeq++);
    const QString spaceId = draft.value(QStringLiteral("space_id")).toString();
    const QString parentId = draft.value(QStringLiteral("parent_id")).toString();
    const bool isResponse = draft.value(QStringLiteral("parent_is_post")).toBool();
    const QString kind = draft.value(QStringLiteral("kind"), QStringLiteral("text")).toString();
    const QString title = draft.value(QStringLiteral("title")).toString().trimmed();
    QString contentKind = QStringLiteral("text");
    QString createdDocId;
    QVariantMap docSummary;
    if (kind == QLatin1String("link")) {
        contentKind = QStringLiteral("link");
    } else if (kind == QLatin1String("memo") || kind == QLatin1String("whiteboard") ||
               kind.startsWith(QLatin1String("office_"))) {
        contentKind = QStringLiteral("document");
        createdDocId = QStringLiteral("doc-created-%1").arg(m_nextCreatedDocSeq++);
        docSummary = QVariantMap{
            {QStringLiteral("id"), createdDocId},
            {QStringLiteral("title"), title},
            {QStringLiteral("doc_type"), kind},
            {QStringLiteral("url"), QStringLiteral("https://alkem.io/documents/") + createdDocId},
            {QStringLiteral("can_edit"), true},
            {QStringLiteral("can_delete"), true},
        };
        m_documents.insert(createdDocId, DocumentInfoDto{
            .found = true,
            .id = createdDocId,
            .kind = kind,
            .title = title,
            .url = QStringLiteral("https://alkem.io/documents/") + createdDocId,
            .can = DocumentCanDto{.read = true, .edit = true, .rename = true, .canDelete = true},
        });
    }
    const QString spaceTitle = m_spaceDetails.value(spaceId).value(QStringLiteral("summary")).toMap()
                                   .value(QStringLiteral("display_name")).toString();
    const QString stageId = draft.value(QStringLiteral("stage_id")).toString();
    QString stageName;
    for (const QVariant &sv : m_spaceDetails.value(spaceId).value(QStringLiteral("stages")).toList()) {
        const QVariantMap sm = sv.toMap();
        if (sm.value(QStringLiteral("id")).toString() == stageId) {
            stageName = sm.value(QStringLiteral("name")).toString();
            break;
        }
    }
    const QString roomId = QStringLiteral("room-") + newPostId;
    QVariantMap createdPost{
        {QStringLiteral("id"), newPostId},
        {QStringLiteral("space_id"), spaceId},
        {QStringLiteral("space_title"), spaceTitle.isEmpty() ? QStringLiteral("Forum") : spaceTitle},
        {QStringLiteral("parent_post_id"), isResponse ? QVariant(parentId) : QVariant()},
        {QStringLiteral("stage_id"), stageId.isEmpty() ? QVariant() : QVariant(stageId)},
        {QStringLiteral("stage_name"), stageName.isEmpty() ? QVariant() : QVariant(stageName)},
        {QStringLiteral("handle"), newPostId},
        {QStringLiteral("url"), QStringLiteral("https://alkem.io/posts/") + newPostId},
        {QStringLiteral("title"), title},
        {QStringLiteral("tagline"), draft.value(QStringLiteral("tagline"))},
        {QStringLiteral("description"), draft.value(QStringLiteral("description"))},
        {QStringLiteral("tags"), draft.value(QStringLiteral("tags")).toStringList()},
        {QStringLiteral("status"), draft.value(QStringLiteral("publish_immediately"), true).toBool()
                                       ? QStringLiteral("published")
                                       : QStringLiteral("draft")},
        {QStringLiteral("content_kind"), contentKind},
        {QStringLiteral("response_count"), 0},
        {QStringLiteral("comments_enabled"), draft.value(QStringLiteral("comments_enabled"), true).toBool()},
        {QStringLiteral("author"),
         QVariantMap{
             {QStringLiteral("id"), QStringLiteral("actor-self")},
             {QStringLiteral("display_name"), QStringLiteral("Alex Mercer")},
             {QStringLiteral("avatar_monogram"), QStringLiteral("AM")},
             {QStringLiteral("avatar_color_index"), 0},
         }},
        {QStringLiteral("created_at_ms"), now},
        {QStringLiteral("updated_at_ms"), now},
        {QStringLiteral("reaction_total"), 0},
        {QStringLiteral("allowed_reaction_emojis"),
         QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F389"), QStringLiteral("\U0001F4A1")}},
        {QStringLiteral("available_events"),
         draft.value(QStringLiteral("publish_immediately"), true).toBool()
             ? QStringList{QStringLiteral("ARCHIVE")}
             : QStringList{QStringLiteral("PUBLISH"), QStringLiteral("ARCHIVE")}},
        {QStringLiteral("room"),
         QVariantMap{
             {QStringLiteral("id"), roomId},
             {QStringLiteral("kind"), QStringLiteral("comments")},
             {QStringLiteral("message_count"), 0},
             {QStringLiteral("can_create_message"), true},
             {QStringLiteral("can_react"), true},
         }},
        {QStringLiteral("can"),
         QVariantMap{
             {QStringLiteral("read"), true},
             {QStringLiteral("update"), true},
             {QStringLiteral("delete"), true},
             {QStringLiteral("publish"), true},
             {QStringLiteral("comment"), true},
             {QStringLiteral("react"), true},
         }},
    };
    if (!docSummary.isEmpty()) {
        createdPost.insert(QStringLiteral("document"), docSummary);
    }
    if (contentKind == QLatin1String("link")) {
        createdPost.insert(QStringLiteral("link"), QVariantMap{
            {QStringLiteral("url"), draft.value(QStringLiteral("link_url")).toString()},
        });
    }
    m_postsById.insert(newPostId, createdPost);
    if (isResponse) {
        QVariantList resps = m_postResponses.value(parentId);
        resps.prepend(createdPost);
        m_postResponses.insert(parentId, resps);
        if (m_postsById.contains(parentId)) {
            QVariantMap parent = m_postsById.value(parentId);
            parent.insert(QStringLiteral("response_count"), resps.size());
            m_postsById.insert(parentId, parent);
        }
    } else if (spaceId == QLatin1String("forum-platform")) {
        QVariantList cats = m_platformForum.value(QStringLiteral("categories")).toList();
        for (int i = 0; i < cats.size(); ++i) {
            QVariantMap cat = cats.at(i).toMap();
            if (cat.value(QStringLiteral("id")).toString() == parentId) {
                QVariantList cposts = cat.value(QStringLiteral("posts")).toList();
                cposts.prepend(createdPost);
                cat.insert(QStringLiteral("posts"), cposts);
                cats[i] = cat;
                break;
            }
        }
        m_platformForum.insert(QStringLiteral("categories"), cats);
    } else {
        QVariantList sp = m_spacePosts.value(spaceId);
        sp.prepend(createdPost);
        m_spacePosts.insert(spaceId, sp);
    }
    m_postDrafts.remove(draftId);
    m_postDraftOrder.removeAll(draftId);

    QVariantMap result{
        {QStringLiteral("post"), createdPost},
        {QStringLiteral("created_document_id"), createdDocId.isEmpty() ? QVariant() : QVariant(createdDocId)},
        {QStringLiteral("omissions"), QStringList{}},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(result)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::createStandaloneDocumentJson(const QString &reqJson,
                                                      std::function<void(BackendResult<QString>)> cb) {
    const QJsonDocument doc = QJsonDocument::fromJson(reqJson.toUtf8());
    if (!doc.isObject()) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::InvalidArgument, QStringLiteral("invalid document request"), 0}));
        return;
    }
    const QVariantMap req = doc.object().toVariantMap();
    const QString docId = QStringLiteral("doc-standalone-%1").arg(m_nextCreatedDocSeq++);
    const QString docType = req.value(QStringLiteral("doc_type"), QStringLiteral("memo")).toString();
    const QString title = req.value(QStringLiteral("display_name"), QStringLiteral("Untitled")).toString();
    const QString url = QStringLiteral("https://alkem.io/documents/") + docId;
    m_documents.insert(docId, DocumentInfoDto{
        .found = true,
        .id = docId,
        .kind = docType,
        .title = title,
        .url = url,
        .can = DocumentCanDto{.read = true, .edit = true, .rename = true, .canDelete = true},
    });
    const QVariantMap out{
        {QStringLiteral("id"), docId},
        {QStringLiteral("title"), title},
        {QStringLiteral("doc_type"), docType},
        {QStringLiteral("url"), url},
        {QStringLiteral("can_edit"), true},
        {QStringLiteral("can_delete"), true},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(out)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::updatePostJson(const QString &reqJson,
                                        std::function<void(BackendResult<QString>)> cb) {
    const QJsonDocument doc = QJsonDocument::fromJson(reqJson.toUtf8());
    if (!doc.isObject()) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::InvalidArgument, QStringLiteral("invalid updatePost JSON"), 0}));
        return;
    }
    const QVariantMap req = doc.object().toVariantMap();
    const QString pid = req.value(QStringLiteral("post_id")).toString();
    if (!m_postsById.contains(pid)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("post not found"), 0}));
        return;
    }
    QVariantMap post = m_postsById.value(pid);
    if (req.contains(QStringLiteral("display_name")) && !req.value(QStringLiteral("display_name")).isNull()) {
        post.insert(QStringLiteral("title"), req.value(QStringLiteral("display_name")).toString());
    }
    if (req.contains(QStringLiteral("tagline")) && !req.value(QStringLiteral("tagline")).isNull()) {
        post.insert(QStringLiteral("tagline"), req.value(QStringLiteral("tagline")).toString());
    }
    if (req.contains(QStringLiteral("description")) && !req.value(QStringLiteral("description")).isNull()) {
        post.insert(QStringLiteral("description"), req.value(QStringLiteral("description")).toString());
    }
    if (req.contains(QStringLiteral("comments_enabled")) && !req.value(QStringLiteral("comments_enabled")).isNull()) {
        post.insert(QStringLiteral("comments_enabled"), req.value(QStringLiteral("comments_enabled")).toBool());
    }
    post.insert(QStringLiteral("updated_at_ms"), QDateTime::currentMSecsSinceEpoch());
    m_postsById.insert(pid, post);
    const QString sid = post.value(QStringLiteral("space_id")).toString();
    if (m_spacePosts.contains(sid)) {
        QVariantList sp = m_spacePosts.value(sid);
        for (int i = 0; i < sp.size(); ++i) {
            if (sp.at(i).toMap().value(QStringLiteral("id")).toString() == pid) {
                sp[i] = post;
                break;
            }
        }
        m_spacePosts.insert(sid, sp);
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(post)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::deletePost(const QString &postId,
                                    std::function<void(BackendResult<QString>)> cb) {
    if (!m_postsById.contains(postId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("post not found"), 0}));
        return;
    }
    const QVariantMap removed = m_postsById.take(postId);
    const QString sid = removed.value(QStringLiteral("space_id")).toString();
    if (m_spacePosts.contains(sid)) {
        QVariantList sp = m_spacePosts.value(sid);
        QVariantList kept;
        for (const QVariant &v : sp) {
            if (v.toMap().value(QStringLiteral("id")).toString() != postId) {
                kept.append(v);
            }
        }
        m_spacePosts.insert(sid, kept);
    }
    cb(BackendResult<QString>::ok(postId));
}

void MockAlkemioBackend::setPostStatusJson(const QString &postId,
                                           const QString &event,
                                           int /*notifyMode*/,
                                           std::function<void(BackendResult<QString>)> cb) {
    if (!m_postsById.contains(postId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("post not found"), 0}));
        return;
    }
    QVariantMap post = m_postsById.value(postId);
    const QString evUpper = event.trimmed().toUpper();
    if (evUpper == QLatin1String("ARCHIVE")) {
        post.insert(QStringLiteral("status"), QStringLiteral("archived"));
        post.insert(QStringLiteral("available_events"), QStringList{QStringLiteral("PUBLISH")});
    } else if (evUpper == QLatin1String("PUBLISH")) {
        post.insert(QStringLiteral("status"), QStringLiteral("published"));
        post.insert(QStringLiteral("available_events"), QStringList{QStringLiteral("ARCHIVE")});
    }
    m_postsById.insert(postId, post);
    const QString sid = post.value(QStringLiteral("space_id")).toString();
    if (m_spacePosts.contains(sid)) {
        QVariantList sp = m_spacePosts.value(sid);
        for (int i = 0; i < sp.size(); ++i) {
            if (sp.at(i).toMap().value(QStringLiteral("id")).toString() == postId) {
                sp[i] = post;
                break;
            }
        }
        m_spacePosts.insert(sid, sp);
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(post)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::reactToPostJson(const QString &postId,
                                         const QString &emoji,
                                         std::function<void(BackendResult<QString>)> cb) {
    if (!m_postsById.contains(postId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("post not found"), 0}));
        return;
    }
    QVariantMap post = m_postsById.value(postId);
    const QString prev = post.value(QStringLiteral("my_reaction_emoji")).toString();
    const QString next = emoji.trimmed();
    int total = post.value(QStringLiteral("reaction_total")).toInt();
    QStringList emojis = post.value(QStringLiteral("reaction_emojis")).toStringList();
    QStringList allowed = post.value(QStringLiteral("allowed_reaction_emojis")).toStringList();
    if (allowed.isEmpty()) {
        allowed = {QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"),
                   QStringLiteral("\U0001F389"), QStringLiteral("\U0001F4A1"),
                   QStringLiteral("\U0001F440")};
    }
    if (next.isEmpty()) {
        if (!prev.isEmpty()) {
            total = qMax(0, total - 1);
        }
        post.remove(QStringLiteral("my_reaction_emoji"));
    } else {
        if (prev.isEmpty()) {
            ++total;
        }
        if (!emojis.contains(next)) {
            emojis.append(next);
        }
        post.insert(QStringLiteral("my_reaction_emoji"), next);
    }
    post.insert(QStringLiteral("reaction_total"), total);
    post.insert(QStringLiteral("reaction_emojis"), emojis);
    post.insert(QStringLiteral("allowed_reaction_emojis"), allowed);
    m_postsById.insert(postId, post);
    const QString sid = post.value(QStringLiteral("space_id")).toString();
    if (m_spacePosts.contains(sid)) {
        QVariantList sp = m_spacePosts.value(sid);
        for (int i = 0; i < sp.size(); ++i) {
            if (sp.at(i).toMap().value(QStringLiteral("id")).toString() == postId) {
                sp[i] = post;
                break;
            }
        }
        m_spacePosts.insert(sid, sp);
    }
    const QVariantMap summary{
        {QStringLiteral("post_id"), postId},
        {QStringLiteral("total"), total},
        {QStringLiteral("emojis"), emojis},
        {QStringLiteral("my_reaction_emoji"), next.isEmpty() ? QVariant() : QVariant(next)},
        {QStringLiteral("allowed"), allowed},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(summary)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::searchAlkemioJson(const QString &queryJson,
                                           std::function<void(BackendResult<QString>)> cb) {
    m_lastSearchQueryJson = queryJson;
    const QJsonDocument doc = QJsonDocument::fromJson(queryJson.toUtf8());
    const QVariantMap q = doc.object().toVariantMap();
    const QStringList terms = q.value(QStringLiteral("terms")).toStringList();
    const QString needle = terms.join(QLatin1Char(' ')).trimmed().toLower();
    const QString scopeId = q.value(QStringLiteral("scope_id")).toString().trimmed();
    const QString stageId = q.value(QStringLiteral("stage_id")).toString().trimmed();
    const QStringList cats = q.value(QStringLiteral("categories")).toStringList();
    const auto allowsCategory = [&](const QString &cat) {
        return cats.isEmpty() || cats.contains(cat);
    };

    QVariantList spaceHits;
    QVariantList docHits;
    QVariantList postHits;
    if (allowsCategory(QStringLiteral("SPACES"))) {
        for (const QVariant &sv : m_spaces) {
            const QVariantMap sm = sv.toMap();
            const QString id = sm.value(QStringLiteral("id")).toString();
            const QString title = sm.value(QStringLiteral("display_name")).toString();
            const QString tagline = sm.value(QStringLiteral("tagline")).toString();
            if (!scopeId.isEmpty() && id != scopeId && sm.value(QStringLiteral("parent_id")).toString() != scopeId) {
                continue;
            }
            if (!needle.isEmpty() &&
                !title.toLower().contains(needle) &&
                !tagline.toLower().contains(needle)) {
                continue;
            }
            spaceHits.append(QVariantMap{
                {QStringLiteral("id"), id},
                {QStringLiteral("entity_type"), sm.value(QStringLiteral("parent_id")).toString().isEmpty()
                                                    ? QStringLiteral("space")
                                                    : QStringLiteral("subspace")},
                {QStringLiteral("title"), title},
                {QStringLiteral("snippet"), tagline},
                {QStringLiteral("url"), sm.value(QStringLiteral("url"))},
                {QStringLiteral("score_millis"), 960},
                {QStringLiteral("matched_fields"), QStringList{QStringLiteral("displayName")}},
                {QStringLiteral("space_id"), id},
                {QStringLiteral("space_title"), title},
            });
        }
    }
    for (auto it = m_postsById.constBegin(); it != m_postsById.constEnd(); ++it) {
        const QVariantMap &p = it.value();
        const QString sid = p.value(QStringLiteral("space_id")).toString();
        if (!scopeId.isEmpty() && sid != scopeId) {
            continue;
        }
        if (!stageId.isEmpty() && p.value(QStringLiteral("stage_id")).toString() != stageId) {
            continue;
        }
        const QString title = p.value(QStringLiteral("title")).toString();
        const QString desc = p.value(QStringLiteral("description")).toString();
        const QString tagline = p.value(QStringLiteral("tagline")).toString();
        if (!needle.isEmpty() &&
            !title.toLower().contains(needle) &&
            !desc.toLower().contains(needle) &&
            !tagline.toLower().contains(needle)) {
            continue;
        }
        const QString resolvedSpaceTitle =
            !p.value(QStringLiteral("space_title")).toString().isEmpty()
                ? p.value(QStringLiteral("space_title")).toString()
                : m_spaceDetails.value(sid).value(QStringLiteral("summary")).toMap()
                      .value(QStringLiteral("display_name")).toString();
        const bool isDoc = p.value(QStringLiteral("content_kind")).toString() == QLatin1String("document") &&
                           !p.value(QStringLiteral("document")).toMap().isEmpty();
        if (isDoc && allowsCategory(QStringLiteral("COLLABORATION_TOOLS"))) {
            const QVariantMap dm = p.value(QStringLiteral("document")).toMap();
            const QString dtype = dm.value(QStringLiteral("doc_type")).toString();
            docHits.append(QVariantMap{
                {QStringLiteral("id"), dm.value(QStringLiteral("id")).toString()},
                {QStringLiteral("entity_type"), dtype == QLatin1String("memo")
                                                    ? QStringLiteral("memo")
                                                    : (dtype == QLatin1String("whiteboard")
                                                           ? QStringLiteral("whiteboard")
                                                           : QStringLiteral("collabora_document"))},
                {QStringLiteral("title"), title},
                {QStringLiteral("snippet"), tagline.isEmpty() ? desc : tagline},
                {QStringLiteral("url"), dm.value(QStringLiteral("url"))},
                {QStringLiteral("score_millis"), 910},
                {QStringLiteral("matched_fields"), QStringList{QStringLiteral("title")}},
                {QStringLiteral("space_id"), sid},
                {QStringLiteral("space_title"), resolvedSpaceTitle},
                {QStringLiteral("parent_post_id"), p.value(QStringLiteral("id"))},
                {QStringLiteral("document_kind"), dtype},
                {QStringLiteral("room_id"), p.value(QStringLiteral("room")).toMap().value(QStringLiteral("id"))},
            });
        } else if (!isDoc && allowsCategory(QStringLiteral("CONTRIBUTIONS"))) {
            postHits.append(QVariantMap{
                {QStringLiteral("id"), p.value(QStringLiteral("id")).toString()},
                {QStringLiteral("entity_type"), p.value(QStringLiteral("response_count")).toInt() > 0
                                                    ? QStringLiteral("callout")
                                                    : QStringLiteral("post")},
                {QStringLiteral("title"), title},
                {QStringLiteral("snippet"), tagline.isEmpty() ? desc : tagline},
                {QStringLiteral("url"), p.value(QStringLiteral("url"))},
                {QStringLiteral("score_millis"), 880},
                {QStringLiteral("matched_fields"), QStringList{QStringLiteral("title")}},
                {QStringLiteral("space_id"), sid},
                {QStringLiteral("space_title"), resolvedSpaceTitle},
                {QStringLiteral("room_id"), p.value(QStringLiteral("room")).toMap().value(QStringLiteral("id"))},
            });
        }
    }

    QVariantList buckets;
    if (!postHits.isEmpty()) {
        buckets.append(QVariantMap{
            {QStringLiteral("category"), QStringLiteral("CONTRIBUTIONS")},
            {QStringLiteral("total"), postHits.size()},
            {QStringLiteral("cursor"), QVariant()},
            {QStringLiteral("hits"), postHits},
        });
    }
    if (!docHits.isEmpty()) {
        buckets.append(QVariantMap{
            {QStringLiteral("category"), QStringLiteral("COLLABORATION_TOOLS")},
            {QStringLiteral("total"), docHits.size()},
            {QStringLiteral("cursor"), QVariant()},
            {QStringLiteral("hits"), docHits},
        });
    }
    if (!spaceHits.isEmpty()) {
        buckets.append(QVariantMap{
            {QStringLiteral("category"), QStringLiteral("SPACES")},
            {QStringLiteral("total"), spaceHits.size()},
            {QStringLiteral("cursor"), QVariant()},
            {QStringLiteral("hits"), spaceHits},
        });
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonArray::fromVariantList(buckets)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::applyToSpaceJson(const QString &spaceId,
                                          const QString &answersJson,
                                          std::function<void(BackendResult<QString>)> cb) {
    m_lastApplicationSpaceId = spaceId;
    m_lastApplicationAnswersJson = answersJson;
    if (!m_spaceDetails.contains(spaceId)) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("space not found"), 0}));
        return;
    }
    QVariantMap detail = m_spaceDetails.value(spaceId);
    QVariantMap mem = detail.value(QStringLiteral("membership")).toMap();
    mem.insert(QStringLiteral("status"), QStringLiteral("applied"));
    mem.insert(QStringLiteral("request_id"), QStringLiteral("req-applied-") + spaceId);
    detail.insert(QStringLiteral("membership"), mem);
    QVariantMap can = detail.value(QStringLiteral("can")).toMap();
    can.insert(QStringLiteral("apply"), false);
    detail.insert(QStringLiteral("can"), can);
    m_spaceDetails.insert(spaceId, detail);

    const QVariantMap res{
        {QStringLiteral("space_id"), spaceId},
        {QStringLiteral("status"), QStringLiteral("applied")},
        {QStringLiteral("request_id"), QStringLiteral("req-applied-") + spaceId},
    };
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(res)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::markActivityItemOpened(const QString &notificationId,
                                                bool opened,
                                                std::function<void(BackendResult<Unit>)> cb) {
    const QString id = notificationId.trimmed();
    if (!id.isEmpty()) {
        m_openedActivityItemIds.removeAll(id);
        if (opened) {
            m_openedActivityItemIds.append(id);
        }
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::listOpenedActivityItemIdsJson(std::function<void(BackendResult<QString>)> cb) {
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonArray::fromStringList(m_openedActivityItemIds)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::getPlatformForumJson(std::function<void(BackendResult<QString>)> cb) {
    ++m_platformForumCalls;
    if (m_platformForum.isEmpty()) {
        cb(BackendResult<QString>::ok(QStringLiteral("null")));
        return;
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(m_platformForum)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::setRoomWatched(const QString &roomId,
                                        const QString &spaceId,
                                        RoomKind kind,
                                        const QString &title,
                                        bool watched,
                                        std::function<void(BackendResult<Unit>)> cb) {
    const QString rid = roomId.trimmed();
    if (watched) {
        QString kindStr = QStringLiteral("comments");
        if (kind == RoomKind::Updates) kindStr = QStringLiteral("updates");
        else if (kind == RoomKind::Discussion) kindStr = QStringLiteral("discussion");
        m_watchedRooms.insert(rid, QVariantMap{
            {QStringLiteral("room_id"), rid},
            {QStringLiteral("space_id"), spaceId},
            {QStringLiteral("kind"), kindStr},
            {QStringLiteral("title"), title},
            {QStringLiteral("watched_at_ms"), QDateTime::currentMSecsSinceEpoch()},
        });
    } else {
        m_watchedRooms.remove(rid);
    }
    cb(BackendResult<Unit>::ok(Unit{}));
}

void MockAlkemioBackend::isRoomWatched(const QString &roomId,
                                       std::function<void(BackendResult<bool>)> cb) {
    cb(BackendResult<bool>::ok(m_watchedRooms.contains(roomId.trimmed())));
}

void MockAlkemioBackend::listWatchedSpaceRoomsJson(const QString &spaceId,
                                                   std::function<void(BackendResult<QString>)> cb) {
    QVariantList out;
    const QString sid = spaceId.trimmed();
    for (auto it = m_watchedRooms.constBegin(); it != m_watchedRooms.constEnd(); ++it) {
        if (sid.isEmpty() || it->value(QStringLiteral("space_id")).toString() == sid) {
            out.append(*it);
        }
    }
    cb(BackendResult<QString>::ok(QString::fromUtf8(
        QJsonDocument(QJsonArray::fromVariantList(out)).toJson(QJsonDocument::Compact))));
}

void MockAlkemioBackend::setLiveContext(const QString &spaceId,
                                        const QString &postId,
                                        const QString &forumId,
                                        std::function<void(BackendResult<Unit>)> cb) {
    m_lastLiveContextSpaceId = spaceId.trimmed();
    m_lastLiveContextPostId = postId.trimmed();
    m_lastLiveContextForumId = forumId.trimmed();
    cb(BackendResult<Unit>::ok(Unit{}));
}

} // namespace alkemio::bridge
