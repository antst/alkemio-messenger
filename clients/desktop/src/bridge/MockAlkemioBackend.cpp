#include "bridge/MockAlkemioBackend.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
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
            .category = QStringLiteral("Challenge"),
            .kind = QStringLiteral("COMMENT_MENTION"),
            .title = QStringLiteral("Maya Lin mentioned you in Climate Lab Policy Sprint"),
            .body = QStringLiteral("Can we include the 2026 desktop accessibility benchmarks before Friday's stakeholder review?"),
            .actorName = QStringLiteral("Maya Lin"),
            .actorAvatarMonogram = QStringLiteral("ML"),
            .actorAvatarColorIndex = 1,
            .isRead = false,
            .createdAtMs = now - 8 * min,
            .browserUrl = QStringLiteral("https://alkem.io/climate-lab/challenges/policy-sprint"),
        },
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-2"),
            .category = QStringLiteral("Space"),
            .kind = QStringLiteral("OPPORTUNITY_PUBLISHED"),
            .title = QStringLiteral("New contribution opportunity in Circular Cities Hub"),
            .body = QStringLiteral("Open call for urban mobility datasets and regional partner feedback."),
            .actorName = QStringLiteral("Liam Patel"),
            .actorAvatarMonogram = QStringLiteral("LP"),
            .actorAvatarColorIndex = 2,
            .isRead = false,
            .createdAtMs = now - 45 * min,
            .browserUrl = QStringLiteral("https://alkem.io/circular-cities/opportunities/mobility-data"),
        },
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-3"),
            .category = QStringLiteral("Invitation"),
            .kind = QStringLiteral("SPACE_INVITE"),
            .title = QStringLiteral("Sofia Morales invited you to Open Civic Innovation"),
            .body = QStringLiteral("Join the working group coordinating EU municipal climate pilots."),
            .actorName = QStringLiteral("Sofia Morales"),
            .actorAvatarMonogram = QStringLiteral("SM"),
            .actorAvatarColorIndex = 4,
            .isRead = false,
            .createdAtMs = now - 2 * hr,
            .browserUrl = QStringLiteral("https://alkem.io/open-civic-innovation"),
        },
        AlkemioNotificationItemDto{
            .id = QStringLiteral("notif-4"),
            .category = QStringLiteral("Update"),
            .kind = QStringLiteral("MILESTONE_COMPLETED"),
            .title = QStringLiteral("Alkemio Clarity Design System milestone reached"),
            .body = QStringLiteral("Cross-platform design tokens and desktop accessibility checks passed."),
            .actorName = QStringLiteral("Noah Kim"),
            .actorAvatarMonogram = QStringLiteral("NK"),
            .actorAvatarColorIndex = 3,
            .isRead = true,
            .createdAtMs = now - 26 * hr,
            .browserUrl = QStringLiteral("https://alkem.io/alkemio/updates/clarity-milestone"),
        },
    };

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
    int updated = 0;
    for (auto &it : m_alkemioNotifications) {
        if (!it.isRead && ids.contains(it.id)) {
            it.isRead = true;
            ++updated;
        }
    }
    cb(BackendResult<int>::ok(updated));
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

} // namespace alkemio::bridge
