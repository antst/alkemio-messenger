#include "bridge/RustCoreHelpers.h"

#ifdef ALKEMIO_HAS_CPP_BRIDGE
#include "alkemio_cpp_bridge.h"
#endif

#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcessEnvironment>
#include <QUuid>

namespace alkemio::bridge {

namespace {

#ifdef ALKEMIO_HAS_CPP_BRIDGE
namespace cb = ::alkemio::cpp_bridge;

QString toQStr(const rust::String &s) {
    return QString::fromUtf8(s.data(), static_cast<qsizetype>(s.size()));
}

EmojiEntryDto mapEmoji(const cb::CppEmojiEntry &e) {
    QStringList kws;
    kws.reserve(static_cast<qsizetype>(e.keywords.size()));
    for (const auto &k : e.keywords) {
        kws.append(toQStr(k));
    }
    return EmojiEntryDto{
        .emoji = toQStr(e.emoji),
        .category = toQStr(e.category),
        .name = toQStr(e.name),
        .shortcode = toQStr(e.shortcode),
        .keywords = std::move(kws),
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
    return cb::CppRoomKind::Group;
}

cb::CppCallLayoutMode toCppLayout(CallLayoutMode m) {
    switch (m) {
    case CallLayoutMode::Grid: return cb::CppCallLayoutMode::Grid;
    case CallLayoutMode::Speaker: return cb::CppCallLayoutMode::Speaker;
    case CallLayoutMode::ShareFocus: return cb::CppCallLayoutMode::ShareFocus;
    }
    return cb::CppCallLayoutMode::Grid;
}

CallLayoutMode fromCppLayout(cb::CppCallLayoutMode m) {
    switch (m) {
    case cb::CppCallLayoutMode::Grid: return CallLayoutMode::Grid;
    case cb::CppCallLayoutMode::Speaker: return CallLayoutMode::Speaker;
    case cb::CppCallLayoutMode::ShareFocus: return CallLayoutMode::ShareFocus;
    }
    return CallLayoutMode::Grid;
}

cb::CppScreenShareOptimization toCppOpt(ScreenShareOptimization opt) {
    switch (opt) {
    case ScreenShareOptimization::SharpText: return cb::CppScreenShareOptimization::SharpText;
    case ScreenShareOptimization::SmoothVideo: return cb::CppScreenShareOptimization::SmoothVideo;
    }
    return cb::CppScreenShareOptimization::SharpText;
}

cb::CppMemberRole toCppRole(MemberRole r) {
    switch (r) {
    case MemberRole::Admin: return cb::CppMemberRole::Admin;
    case MemberRole::Moderator: return cb::CppMemberRole::Moderator;
    case MemberRole::Member: return cb::CppMemberRole::Member;
    case MemberRole::ReadOnly: return cb::CppMemberRole::ReadOnly;
    }
    return cb::CppMemberRole::Member;
}

cb::CppPresenceState toCppPresence(PresenceState p) {
    switch (p) {
    case PresenceState::Online: return cb::CppPresenceState::Online;
    case PresenceState::Unavailable: return cb::CppPresenceState::Unavailable;
    case PresenceState::Offline: return cb::CppPresenceState::Offline;
    }
    return cb::CppPresenceState::Offline;
}
#endif

} // namespace

QStringList RustCoreHelpers::emojiCategories() {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto cats = cb::emoji_categories();
    QStringList out;
    out.reserve(static_cast<qsizetype>(cats.size()));
    for (const auto &c : cats) {
        out.append(toQStr(c));
    }
    return out;
#else
    return {QStringLiteral("Smileys & Emotion"), QStringLiteral("People & Body"),
            QStringLiteral("Objects"), QStringLiteral("Symbols")};
#endif
}

QVector<EmojiEntryDto> RustCoreHelpers::emojisInCategory(const QString &category) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto list = cb::emojis_in_category(category.toStdString());
    QVector<EmojiEntryDto> out;
    out.reserve(static_cast<qsizetype>(list.size()));
    for (const auto &e : list) {
        out.append(mapEmoji(e));
    }
    return out;
#else
    Q_UNUSED(category);
    return {};
#endif
}

QVector<EmojiEntryDto> RustCoreHelpers::searchEmojis(const QString &query, int limit) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto list = cb::search_emojis(query.toStdString(), static_cast<std::uint32_t>(qMax(1, limit)));
    QVector<EmojiEntryDto> out;
    out.reserve(static_cast<qsizetype>(list.size()));
    for (const auto &e : list) {
        out.append(mapEmoji(e));
    }
    return out;
#else
    Q_UNUSED(query);
    Q_UNUSED(limit);
    return {};
#endif
}

EmojiShortcodeQueryDto RustCoreHelpers::trailingEmojiShortcodeQuery(const QString &text) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto q = cb::trailing_emoji_shortcode_query(text.toStdString());
    return EmojiShortcodeQueryDto{
        .hasQuery = q.has_query,
        .query = toQStr(q.query),
        .startByte = q.start_byte,
        .endByte = q.end_byte,
        .startUtf16 = q.start_utf16,
        .endUtf16 = q.end_utf16,
    };
#else
    Q_UNUSED(text);
    return {};
#endif
}

MentionQueryDto RustCoreHelpers::trailingMentionQuery(const QString &text) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto q = cb::trailing_mention_query(text.toStdString());
    return MentionQueryDto{
        .hasQuery = q.has_query,
        .query = toQStr(q.query),
        .startByte = q.start_byte,
        .endByte = q.end_byte,
        .startUtf16 = q.start_utf16,
        .endUtf16 = q.end_utf16,
    };
#else
    Q_UNUSED(text);
    return {};
#endif
}

QVector<MentionCandidateDto> RustCoreHelpers::rankMentionCandidates(const QString &query,
                                                                    const QVector<RoomMemberDto> &members,
                                                                    const QString &myActorId,
                                                                    bool allowRoomMention,
                                                                    int limit) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    std::vector<cb::CppRoomMember> cppMembers;
    cppMembers.reserve(static_cast<std::size_t>(members.size()));
    for (const auto &m : members) {
        cb::CppRoomMember cm{};
        cm.actor_id = m.actorId.toStdString();
        cm.display_name = m.displayName.toStdString();
        cm.avatar_mxc = m.avatarMxc.toStdString();
        cm.avatar_monogram = m.avatarMonogram.toStdString();
        cm.avatar_color_index = m.avatarColorIndex;
        cm.role = toCppRole(m.role);
        cm.presence = toCppPresence(m.presence);
        cppMembers.push_back(std::move(cm));
    }
    const rust::Slice<const cb::CppRoomMember> slice(cppMembers.data(), cppMembers.size());
    const auto ranked = cb::rank_mention_candidates(
        query.toStdString(), slice, myActorId.toStdString(), allowRoomMention,
        static_cast<std::uint32_t>(qMax(1, limit)));
    QVector<MentionCandidateDto> out;
    out.reserve(static_cast<qsizetype>(ranked.size()));
    for (const auto &c : ranked) {
        out.append(MentionCandidateDto{
            .isRoom = c.is_room,
            .actorId = toQStr(c.actor_id),
            .matrixUserId = toQStr(c.matrix_user_id),
            .displayName = toQStr(c.display_name),
            .insertLabel = toQStr(c.insert_label),
            .avatarMxc = toQStr(c.avatar_mxc),
            .avatarMonogram = toQStr(c.avatar_monogram),
            .avatarColorIndex = c.avatar_color_index,
        });
    }
    return out;
#else
    Q_UNUSED(query);
    Q_UNUSED(members);
    Q_UNUSED(myActorId);
    Q_UNUSED(allowRoomMention);
    Q_UNUSED(limit);
    return {};
#endif
}

QString RustCoreHelpers::mentionReplacementText(const QString &insertLabel,
                                                const QString &text,
                                                std::uint32_t startByte) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::mention_replacement_text(
        insertLabel.toStdString(), text.toStdString(), startByte));
#else
    Q_UNUSED(startByte);
    return text + QLatin1Char('@') + insertLabel + QLatin1Char(' ');
#endif
}

CallSurfaceMode RustCoreHelpers::resolveCallSurface(bool hasActiveCall, bool stageExpanded) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    switch (cb::resolve_call_surface(hasActiveCall, stageExpanded)) {
    case cb::CppCallSurfaceMode::Hidden: return CallSurfaceMode::Hidden;
    case cb::CppCallSurfaceMode::Stage: return CallSurfaceMode::Stage;
    case cb::CppCallSurfaceMode::MinimizedCard: return CallSurfaceMode::MinimizedCard;
    }
    return CallSurfaceMode::Hidden;
#else
    if (!hasActiveCall) return CallSurfaceMode::Hidden;
    return stageExpanded ? CallSurfaceMode::Stage : CallSurfaceMode::MinimizedCard;
#endif
}

RustCoreHelpers::CallLayoutTransitionDto RustCoreHelpers::reconcileCallLayoutForScreenShare(
    CallLayoutMode currentLayout,
    bool hasPreShareLayout,
    CallLayoutMode preShareLayout,
    bool hadActiveShare,
    bool hasActiveShare,
    bool presenterChanged) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto t = cb::reconcile_call_layout_for_screen_share(
        toCppLayout(currentLayout),
        hasPreShareLayout,
        toCppLayout(preShareLayout),
        hadActiveShare,
        hasActiveShare,
        presenterChanged);
    return CallLayoutTransitionDto{
        .layoutMode = fromCppLayout(t.layout_mode),
        .hasPreShareLayout = t.has_pre_share_layout,
        .preShareLayout = fromCppLayout(t.pre_share_layout),
    };
#else
    const bool hasNormalizedPre =
        hasPreShareLayout && (preShareLayout != CallLayoutMode::ShareFocus);
    if (hasActiveShare) {
        if (!hadActiveShare || presenterChanged) {
            if (currentLayout == CallLayoutMode::ShareFocus) {
                return CallLayoutTransitionDto{
                    CallLayoutMode::ShareFocus,
                    hasNormalizedPre,
                    hasNormalizedPre ? preShareLayout : CallLayoutMode::Grid,
                };
            }
            return CallLayoutTransitionDto{CallLayoutMode::ShareFocus, true, currentLayout};
        }
        return CallLayoutTransitionDto{
            currentLayout,
            hasNormalizedPre,
            hasNormalizedPre ? preShareLayout : CallLayoutMode::Grid,
        };
    }
    const CallLayoutMode nextLayout =
        (currentLayout == CallLayoutMode::ShareFocus)
            ? (hasNormalizedPre ? preShareLayout : CallLayoutMode::Grid)
            : currentLayout;
    return CallLayoutTransitionDto{nextLayout, false, CallLayoutMode::Grid};
#endif
}

QString RustCoreHelpers::normalizeCallParticipantName(const QString &rawName, bool isLocal) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::normalize_call_participant_name(rawName.toStdString(), isLocal));
#else
    return isLocal ? QStringLiteral("You") : rawName.trimmed();
#endif
}

int RustCoreHelpers::computeCallGridColumns(int participantCount, CallLayoutMode layoutMode) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return static_cast<int>(cb::compute_call_grid_columns(
        static_cast<std::uint32_t>(qMax(0, participantCount)), toCppLayout(layoutMode)));
#else
    Q_UNUSED(layoutMode);
    if (participantCount <= 1) return 1;
    if (participantCount <= 4) return 2;
    return 3;
#endif
}

bool RustCoreHelpers::canStartCallInRoom(RoomKind roomKind, bool peerIsAi) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return cb::can_start_call_in_room(toCppRoomKind(roomKind), peerIsAi);
#else
    return !peerIsAi && (roomKind == RoomKind::Direct || roomKind == RoomKind::Group);
#endif
}

QString RustCoreHelpers::formatCallElapsedDuration(std::uint64_t elapsedSecs) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::format_call_elapsed_duration(elapsedSecs));
#else
    const auto m = elapsedSecs / 60;
    const auto s = elapsedSecs % 60;
    return QStringLiteral("%1:%2").arg(m, 2, 10, QLatin1Char('0')).arg(s, 2, 10, QLatin1Char('0'));
#endif
}

int RustCoreHelpers::screenShareTargetFps(ScreenShareOptimization optimization) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return static_cast<int>(cb::screen_share_target_fps(toCppOpt(optimization)));
#else
    return optimization == ScreenShareOptimization::SmoothVideo ? 30 : 15;
#endif
}

ScreenShareCapabilitiesDto RustCoreHelpers::detectPlatformScreenShareCapabilities() {
    ScreenShareCapabilitiesDto caps;
#if defined(Q_OS_LINUX)
    const QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    const bool isWayland =
        env.value(QStringLiteral("XDG_SESSION_TYPE")).compare(QStringLiteral("wayland"), Qt::CaseInsensitive) == 0 ||
        !env.value(QStringLiteral("WAYLAND_DISPLAY")).isEmpty();
    if (isWayland) {
        caps.canEnumerateDisplays = false;
        caps.canEnumerateWindows = false;
        caps.canCaptureSystemAudio = true;
        caps.canToggleCursor = true;
        caps.usesSystemPickerPortal = true;
    } else {
        caps.canEnumerateDisplays = true;
        caps.canEnumerateWindows = true;
        caps.canCaptureSystemAudio = true;
        caps.canToggleCursor = true;
        caps.usesSystemPickerPortal = false;
    }
#else
    // Windows DXGI/WGC supports display & window enumeration + audio + cursor toggle natively.
    caps.canEnumerateDisplays = true;
    caps.canEnumerateWindows = true;
    caps.canCaptureSystemAudio = true;
    caps.canToggleCursor = true;
    caps.usesSystemPickerPortal = false;
#endif
    return caps;
}

QString RustCoreHelpers::inferMimeTypeFromFilename(const QString &filename) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::infer_mime_type_from_filename(filename.toStdString()));
#else
    Q_UNUSED(filename);
    return QStringLiteral("application/octet-stream");
#endif
}

QString RustCoreHelpers::mediaKindForMime(const QString &mime) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::media_kind_for_mime(mime.toStdString()));
#else
    if (mime.startsWith(QLatin1String("image/"))) return QStringLiteral("image");
    if (mime.startsWith(QLatin1String("video/"))) return QStringLiteral("video");
    if (mime.startsWith(QLatin1String("audio/"))) return QStringLiteral("audio");
    return QStringLiteral("file");
#endif
}

QString RustCoreHelpers::formatFileSizeLabel(std::uint64_t bytes) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::format_file_size_label(bytes));
#else
    return QStringLiteral("%1 B").arg(bytes);
#endif
}

namespace {

std::string normalizeUuidForRust(const QString &raw) {
    const QString trimmed = raw.trimmed();
    if (trimmed.isEmpty()) {
        return {};
    }
    const QUuid parsed = QUuid::fromString(trimmed);
    if (!parsed.isNull()) {
        return parsed.toString(QUuid::WithoutBraces).toStdString();
    }
    // Deterministic v5 UUID for synthetic mock/test IDs so non-UUID fixtures execute
    // through the exact same Rust domain classifier without fallback divergence.
    static const QUuid kMockNs(QStringLiteral("6ba7b810-9dad-11d1-80b4-00c04fd430c8"));
    return QUuid::createUuidV5(kMockNs, trimmed).toString(QUuid::WithoutBraces).toStdString();
}

#ifdef ALKEMIO_HAS_CPP_BRIDGE
QString mapBriefingSection(cb::CppActivityBriefingSection s) {
    switch (s) {
    case cb::CppActivityBriefingSection::NeedsYou: return QStringLiteral("needs_you");
    case cb::CppActivityBriefingSection::Moved: return QStringLiteral("moved");
    case cb::CppActivityBriefingSection::StillOpen: return QStringLiteral("still_open");
    case cb::CppActivityBriefingSection::Earlier: return QStringLiteral("earlier");
    }
    return QStringLiteral("earlier");
}

cb::CppDocumentKind mapDocumentKindToCpp(const QString &kind) {
    const QString k = kind.trimmed().toLower();
    if (k == QLatin1String("memo")) return cb::CppDocumentKind::Memo;
    if (k == QLatin1String("whiteboard")) return cb::CppDocumentKind::Whiteboard;
    if (k == QLatin1String("office_text")) return cb::CppDocumentKind::OfficeText;
    if (k == QLatin1String("office_sheet")) return cb::CppDocumentKind::OfficeSheet;
    if (k == QLatin1String("office_slides")) return cb::CppDocumentKind::OfficeSlides;
    if (k == QLatin1String("office_drawing")) return cb::CppDocumentKind::OfficeDrawing;
    if (k == QLatin1String("pdf")) return cb::CppDocumentKind::Pdf;
    return cb::CppDocumentKind::Other;
}

QString mapReasonKind(cb::CppActivityGroupReasonKind r) {
    switch (r) {
    case cb::CppActivityGroupReasonKind::Mention: return QStringLiteral("mention");
    case cb::CppActivityGroupReasonKind::Reply: return QStringLiteral("reply");
    case cb::CppActivityGroupReasonKind::CommentsOnResponse: return QStringLiteral("comments_on_response");
    case cb::CppActivityGroupReasonKind::LatestUpdate: return QStringLiteral("latest_update");
    }
    return QStringLiteral("latest_update");
}

cb::CppPollResultsVisibility mapPollResultsVisibilityToCpp(const QString &raw) {
    const QString v = raw.trimmed().toLower();
    if (v == QLatin1String("hidden") || v == QLatin1String("none")) {
        return cb::CppPollResultsVisibility::Hidden;
    }
    if (v == QLatin1String("total_only") || v == QLatin1String("total-only") ||
        v == QLatin1String("totalonly")) {
        return cb::CppPollResultsVisibility::TotalOnly;
    }
    return cb::CppPollResultsVisibility::Visible;
}

cb::CppAlkemioNotificationItem toCppNotificationItem(const AlkemioNotificationItemDto &item) {
    cb::CppAlkemioNotificationItem cppItem{};
    cppItem.id = normalizeUuidForRust(item.id);
    cppItem.category = item.category.toStdString();
    cppItem.kind = item.kind.toStdString();
    cppItem.title = item.title.toStdString();
    cppItem.body = item.body.toStdString();
    cppItem.actor_name = item.actorName.toStdString();
    cppItem.actor_avatar_mxc = item.actorAvatarMxc.toStdString();
    cppItem.actor_avatar_monogram = item.actorAvatarMonogram.toStdString();
    cppItem.actor_avatar_color_index = item.actorAvatarColorIndex;
    cppItem.is_read = item.isRead;
    cppItem.created_at_ms = item.createdAtMs;
    cppItem.browser_url = item.browserUrl.toStdString();
    cppItem.has_document_target = item.hasDocumentTarget;
    cppItem.document_id = item.documentId.toStdString();
    cppItem.document_kind = mapDocumentKindToCpp(item.documentKind);
    cppItem.document_title = item.documentTitle.toStdString();
    cppItem.document_url = item.documentUrl.toStdString();
    cppItem.document_discussion_room_id = item.documentDiscussionRoomId.toStdString();
    cppItem.target_room_id = item.targetRoomId.toStdString();
    cppItem.target_message_id = item.targetMessageId.toStdString();
    cppItem.target_space_id = normalizeUuidForRust(item.targetSpaceId);
    cppItem.target_space_name = item.targetSpaceName.toStdString();
    cppItem.target_post_id = normalizeUuidForRust(item.targetPostId);
    cppItem.target_request_id = normalizeUuidForRust(item.targetRequestId);
    cppItem.has_invitation_action = item.hasInvitationAction;
    cppItem.invitation_request_id = normalizeUuidForRust(item.invitationRequestId);
    cppItem.invitation_space_id = normalizeUuidForRust(item.invitationSpaceId);
    cppItem.invitation_accept_event = item.invitationAcceptEvent.toStdString();
    cppItem.invitation_reject_event = item.invitationRejectEvent.toStdString();
    cppItem.briefing_section = cb::CppActivityBriefingSection::Earlier;
    return cppItem;
}

std::vector<rust::String> toRustUuidVec(const QStringList &list) {
    std::vector<rust::String> out;
    out.reserve(static_cast<std::size_t>(list.size()));
    for (const auto &s : list) {
        const std::string norm = normalizeUuidForRust(s);
        if (!norm.empty()) {
            out.emplace_back(norm);
        }
    }
    return out;
}
#endif

} // namespace

QString RustCoreHelpers::classifyActivityBriefingSection(const AlkemioNotificationItemDto &item,
                                                         const QStringList &answeredRequestIds,
                                                         const QStringList &votedPollPostIds,
                                                         const QStringList &completedQueueItemIds) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const cb::CppAlkemioNotificationItem cppItem = toCppNotificationItem(item);
    const auto ans = toRustUuidVec(answeredRequestIds);
    const auto vot = toRustUuidVec(votedPollPostIds);
    const auto cmp = toRustUuidVec(completedQueueItemIds);
    const auto sec = cb::classify_activity_briefing_section(
        cppItem,
        rust::Slice<const rust::String>(ans.data(), ans.size()),
        rust::Slice<const rust::String>(vot.data(), vot.size()),
        rust::Slice<const rust::String>(cmp.data(), cmp.size()));
    return mapBriefingSection(sec);
#else
    Q_UNUSED(answeredRequestIds);
    Q_UNUSED(votedPollPostIds);
    Q_UNUSED(completedQueueItemIds);
    if (!item.briefingSection.isEmpty()) {
        return item.briefingSection;
    }
    return item.isRead ? QStringLiteral("earlier") : QStringLiteral("moved");
#endif
}

QVector<ActivityBriefingGroupDto> RustCoreHelpers::groupActivityBriefingItems(
    const QVector<AlkemioNotificationItemDto> &items,
    const QStringList &answeredRequestIds,
    const QStringList &votedPollPostIds,
    const QStringList &completedQueueItemIds) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    std::vector<cb::CppAlkemioNotificationItem> cppItems;
    cppItems.reserve(static_cast<std::size_t>(items.size()));
    QHash<QString, QString> itemUuidToOrig;
    QHash<QString, QString> postUuidToOrig;
    QHash<QString, QString> spaceUuidToOrig;
    for (const auto &it : items) {
        cb::CppAlkemioNotificationItem cppIt = toCppNotificationItem(it);
        itemUuidToOrig.insert(QString::fromStdString(std::string(cppIt.id)), it.id);
        if (!it.targetPostId.isEmpty()) {
            postUuidToOrig.insert(QString::fromStdString(std::string(cppIt.target_post_id)), it.targetPostId);
        }
        if (!it.targetSpaceId.isEmpty()) {
            spaceUuidToOrig.insert(QString::fromStdString(std::string(cppIt.target_space_id)), it.targetSpaceId);
        }
        cppItems.push_back(std::move(cppIt));
    }
    const auto ans = toRustUuidVec(answeredRequestIds);
    const auto vot = toRustUuidVec(votedPollPostIds);
    const auto cmp = toRustUuidVec(completedQueueItemIds);
    const auto groups = cb::group_activity_briefing_items(
        rust::Slice<const cb::CppAlkemioNotificationItem>(cppItems.data(), cppItems.size()),
        rust::Slice<const rust::String>(ans.data(), ans.size()),
        rust::Slice<const rust::String>(vot.data(), vot.size()),
        rust::Slice<const rust::String>(cmp.data(), cmp.size()));

    QVector<ActivityBriefingGroupDto> out;
    out.reserve(static_cast<int>(groups.size()));
    for (const auto &g : groups) {
        ActivityBriefingGroupDto dto;
        dto.groupId = toQStr(g.group_id);
        dto.section = mapBriefingSection(g.section);
        const QString primUuid = toQStr(g.primary_item_id);
        dto.primaryItemId = itemUuidToOrig.value(primUuid, primUuid);
        for (const auto &rawId : g.item_ids) {
            const QString u = toQStr(rawId);
            dto.itemIds.append(itemUuidToOrig.value(u, u));
        }
        const QString spaceUuid = toQStr(g.target_space_id);
        dto.targetSpaceId = spaceUuid.isEmpty() ? QString() : spaceUuidToOrig.value(spaceUuid, spaceUuid);
        dto.targetSpaceName = toQStr(g.target_space_name);
        const QString postUuid = toQStr(g.target_post_id);
        dto.targetPostId = postUuid.isEmpty() ? QString() : postUuidToOrig.value(postUuid, postUuid);
        dto.targetTitle = toQStr(g.target_title);
        for (const auto &name : g.actor_names) {
            dto.actorNames.append(toQStr(name));
        }
        dto.reasonKind = mapReasonKind(g.reason_kind);
        dto.reasonActor = toQStr(g.reason_actor);
        dto.reasonExcerpt = toQStr(g.reason_excerpt);
        dto.totalCount = static_cast<int>(g.total_count);
        dto.unreadCount = static_cast<int>(g.unread_count);
        dto.latestCreatedAtMs = g.latest_created_at_ms;
        dto.isGrouped = g.is_grouped;
        out.append(std::move(dto));
    }
    return out;
#else
    QVector<ActivityBriefingGroupDto> out;
    out.reserve(items.size());
    for (const auto &it : items) {
        ActivityBriefingGroupDto dto;
        dto.groupId = it.id;
        dto.section = classifyActivityBriefingSection(
            it, answeredRequestIds, votedPollPostIds, completedQueueItemIds);
        dto.primaryItemId = it.id;
        dto.itemIds = {it.id};
        dto.targetSpaceId = it.targetSpaceId;
        dto.targetSpaceName = it.targetSpaceName;
        dto.targetPostId = it.targetPostId;
        dto.targetTitle = it.title;
        if (!it.actorName.trimmed().isEmpty()) {
            dto.actorNames = {it.actorName.trimmed()};
            dto.reasonActor = it.actorName.trimmed();
        }
        dto.reasonKind = QStringLiteral("latest_update");
        dto.reasonExcerpt = it.body.trimmed();
        dto.totalCount = 1;
        dto.unreadCount = it.isRead ? 0 : 1;
        dto.latestCreatedAtMs = it.createdAtMs;
        dto.isGrouped = false;
        out.append(std::move(dto));
    }
    return out;
#endif
}

ActivityBriefingSummaryDto RustCoreHelpers::summarizeActivityBriefing(
    const QVector<AlkemioNotificationItemDto> &items,
    const QStringList &answeredRequestIds,
    const QStringList &votedPollPostIds,
    const QStringList &completedQueueItemIds) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    std::vector<cb::CppAlkemioNotificationItem> cppItems;
    cppItems.reserve(static_cast<std::size_t>(items.size()));
    for (const auto &it : items) {
        cppItems.push_back(toCppNotificationItem(it));
    }
    const auto ans = toRustUuidVec(answeredRequestIds);
    const auto vot = toRustUuidVec(votedPollPostIds);
    const auto cmp = toRustUuidVec(completedQueueItemIds);
    const auto s = cb::summarize_activity_briefing(
        rust::Slice<const cb::CppAlkemioNotificationItem>(cppItems.data(), cppItems.size()),
        rust::Slice<const rust::String>(ans.data(), ans.size()),
        rust::Slice<const rust::String>(vot.data(), vot.size()),
        rust::Slice<const rust::String>(cmp.data(), cmp.size()));
    return ActivityBriefingSummaryDto{
        .needsYouBadgeCount = static_cast<int>(s.needs_you_badge_count),
        .movedCount = static_cast<int>(s.moved_count),
        .stillOpenCount = static_cast<int>(s.still_open_count),
        .earlierCount = static_cast<int>(s.earlier_count),
        .distinctSpaceCount = static_cast<int>(s.distinct_space_count),
        .stillOpenExpandedByDefault = s.still_open_expanded_by_default,
    };
#else
    ActivityBriefingSummaryDto out;
    QSet<QString> activeSpaces;
    for (const auto &it : items) {
        const QString sec = classifyActivityBriefingSection(
            it, answeredRequestIds, votedPollPostIds, completedQueueItemIds);
        if (sec == QLatin1String("needs_you")) {
            ++out.needsYouBadgeCount;
            if (!it.targetSpaceId.trimmed().isEmpty()) activeSpaces.insert(it.targetSpaceId.trimmed());
        } else if (sec == QLatin1String("moved")) {
            ++out.movedCount;
            if (!it.targetSpaceId.trimmed().isEmpty()) activeSpaces.insert(it.targetSpaceId.trimmed());
        } else if (sec == QLatin1String("still_open")) {
            ++out.stillOpenCount;
        } else {
            ++out.earlierCount;
        }
    }
    out.distinctSpaceCount = static_cast<int>(activeSpaces.size());
    out.stillOpenExpandedByDefault =
        out.needsYouBadgeCount == 0 && out.movedCount == 0 && out.stillOpenCount > 0;
    return out;
#endif
}

bool RustCoreHelpers::shouldShowPollResults(bool hasVoted,
                                            const QString &resultsVisibility,
                                            bool hasOptionCounts) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return cb::should_show_poll_results(
        hasVoted, mapPollResultsVisibilityToCpp(resultsVisibility), hasOptionCounts);
#else
    const QString v = resultsVisibility.trimmed().toLower();
    return hasOptionCounts && (hasVoted || (v != QLatin1String("hidden") && v != QLatin1String("total_only") && v != QLatin1String("total-only")));
#endif
}

bool RustCoreHelpers::shouldShowPollTotal(bool hasVoted,
                                          const QString &resultsVisibility,
                                          bool hasTotal) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return cb::should_show_poll_total(
        hasVoted, mapPollResultsVisibilityToCpp(resultsVisibility), hasTotal);
#else
    const QString v = resultsVisibility.trimmed().toLower();
    return hasTotal && (hasVoted || v != QLatin1String("hidden"));
#endif
}

QString RustCoreHelpers::resolveDockedMemoLayout(int windowWidthLogical) {
    const std::uint32_t w = windowWidthLogical > 0 ? static_cast<std::uint32_t>(windowWidthLogical) : 0u;
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    switch (cb::resolve_docked_memo_layout(w)) {
    case cb::CppDockedMemoLayoutMode::FullWorkbench: return QStringLiteral("full_workbench");
    case cb::CppDockedMemoLayoutMode::AutoHideSidebar: return QStringLiteral("auto_hide_sidebar");
    case cb::CppDockedMemoLayoutMode::ReferenceStripSideDiscussion: return QStringLiteral("reference_strip_side_discussion");
    case cb::CppDockedMemoLayoutMode::ReferenceStripOverlayDrawer: return QStringLiteral("reference_strip_overlay_drawer");
    }
    return QStringLiteral("reference_strip_overlay_drawer");
#else
    if (w >= 1640) return QStringLiteral("full_workbench");
    if (w >= 1340) return QStringLiteral("auto_hide_sidebar");
    if (w >= 1000) return QStringLiteral("reference_strip_side_discussion");
    return QStringLiteral("reference_strip_overlay_drawer");
#endif
}

PollSelectionEvaluationDto RustCoreHelpers::evaluatePollSelection(std::uint32_t minChoices,
                                                                  std::uint32_t maxChoices,
                                                                  bool allowsMultiple,
                                                                  std::uint32_t selectedCount) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const auto e = cb::evaluate_poll_selection(minChoices, maxChoices, allowsMultiple, selectedCount);
    QString hintKind = QStringLiteral("exact_one");
    switch (e.hint_kind) {
    case cb::CppPollChoiceHintKind::ExactOne: hintKind = QStringLiteral("exact_one"); break;
    case cb::CppPollChoiceHintKind::ExactCount: hintKind = QStringLiteral("exact_count"); break;
    case cb::CppPollChoiceHintKind::Range: hintKind = QStringLiteral("range"); break;
    case cb::CppPollChoiceHintKind::AtLeast: hintKind = QStringLiteral("at_least"); break;
    }
    return PollSelectionEvaluationDto{
        .canSubmit = e.can_submit,
        .effectiveMin = e.effective_min,
        .effectiveMax = e.effective_max,
        .hintKind = hintKind,
    };
#else
    const std::uint32_t effMin = qMax<std::uint32_t>(1, minChoices);
    const std::uint32_t effMax = allowsMultiple ? maxChoices : 1;
    const bool ok = selectedCount >= effMin && (effMax == 0 || selectedCount <= effMax);
    QString hint = QStringLiteral("exact_one");
    if (!allowsMultiple || effMax == 1) hint = QStringLiteral("exact_one");
    else if (effMax == 0) hint = QStringLiteral("at_least");
    else if (effMax == effMin) hint = QStringLiteral("exact_count");
    else hint = QStringLiteral("range");
    return PollSelectionEvaluationDto{ok, effMin, effMax, hint};
#endif
}

int RustCoreHelpers::evaluateWopiNavigation(const QString &editorUrl,
                                            const QString &targetUrl,
                                            bool isMainFrame,
                                            bool isUserInitiated) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    switch (cb::evaluate_wopi_navigation(
        editorUrl.toStdString(), targetUrl.toStdString(), isMainFrame, isUserInitiated)) {
    case cb::CppWopiNavigationDecision::AllowInFrame: return 0;
    case cb::CppWopiNavigationDecision::OpenExternalBrowser: return 1;
    case cb::CppWopiNavigationDecision::Block: return 2;
    }
    return 2;
#else
    Q_UNUSED(editorUrl);
    Q_UNUSED(targetUrl);
    Q_UNUSED(isMainFrame);
    Q_UNUSED(isUserInitiated);
    return 2;
#endif
}

std::int64_t RustCoreHelpers::computeWopiRefreshDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return cb::compute_wopi_refresh_delay_ms(expiresAtMs, nowMs);
#else
    Q_UNUSED(expiresAtMs);
    Q_UNUSED(nowMs);
    return 0;
#endif
}

std::int64_t RustCoreHelpers::computeWopiRetryDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return cb::compute_wopi_retry_delay_ms(expiresAtMs, nowMs);
#else
    return expiresAtMs > nowMs ? 60'000 : 0;
#endif
}

QString RustCoreHelpers::safeWopiBrowserUrl(const QString &canonicalWebUrl, const QString &editorUrl) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return toQStr(cb::safe_wopi_browser_url(canonicalWebUrl.toStdString(), editorUrl.toStdString()));
#else
    Q_UNUSED(canonicalWebUrl);
    Q_UNUSED(editorUrl);
    return {};
#endif
}

bool RustCoreHelpers::isPersonalMentionNotification(const QString &kind) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    return cb::is_personal_mention_notification(kind.toStdString());
#else
    const QString k = kind.trimmed().toLower();
    return k == QLatin1String("mentioned_in_comment") ||
           k == QLatin1String("mentioned_in_post") ||
           k == QLatin1String("mentioned_in_document") ||
           k == QLatin1String("mentioned") ||
           k == QLatin1String("user_mentioned");
#endif
}

bool RustCoreHelpers::postNeedsUserAttentionJson(const QString &postJson) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    const QJsonDocument doc = QJsonDocument::fromJson(postJson.toUtf8());
    if (!doc.isObject()) {
        return false;
    }
    QJsonObject obj = doc.object();
    auto normUuidField = [](QJsonObject &o, const QString &key, bool required) {
        const QString raw = o.value(key).toString().trimmed();
        if (!raw.isEmpty()) {
            o.insert(key, QString::fromStdString(normalizeUuidForRust(raw)));
        } else if (required) {
            o.insert(key, QStringLiteral("00000000-0000-0000-0000-000000000000"));
        } else {
            o.insert(key, QJsonValue::Null);
        }
    };
    normUuidField(obj, QStringLiteral("id"), true);
    normUuidField(obj, QStringLiteral("space_id"), false);
    normUuidField(obj, QStringLiteral("parent_post_id"), false);
    normUuidField(obj, QStringLiteral("stage_id"), false);
    if (!obj.contains(QStringLiteral("handle"))) obj.insert(QStringLiteral("handle"), QString());
    if (!obj.contains(QStringLiteral("title"))) obj.insert(QStringLiteral("title"), QString());
    if (!obj.contains(QStringLiteral("tags"))) obj.insert(QStringLiteral("tags"), QJsonArray{});
    if (!obj.contains(QStringLiteral("sort_order"))) obj.insert(QStringLiteral("sort_order"), 0);
    if (!obj.contains(QStringLiteral("status"))) obj.insert(QStringLiteral("status"), QStringLiteral("published"));
    if (!obj.contains(QStringLiteral("content_kind"))) obj.insert(QStringLiteral("content_kind"), QStringLiteral("text"));
    if (!obj.contains(QStringLiteral("response_count"))) obj.insert(QStringLiteral("response_count"), 0);
    if (!obj.contains(QStringLiteral("comments_enabled"))) obj.insert(QStringLiteral("comments_enabled"), true);
    if (!obj.contains(QStringLiteral("created_at_ms"))) obj.insert(QStringLiteral("created_at_ms"), 0);
    if (!obj.contains(QStringLiteral("updated_at_ms"))) obj.insert(QStringLiteral("updated_at_ms"), 0);
    if (!obj.contains(QStringLiteral("reaction_total"))) obj.insert(QStringLiteral("reaction_total"), 0);
    if (!obj.contains(QStringLiteral("gallery"))) obj.insert(QStringLiteral("gallery"), QJsonArray{});
    if (!obj.contains(QStringLiteral("curated_contributors"))) obj.insert(QStringLiteral("curated_contributors"), QJsonArray{});
    if (!obj.contains(QStringLiteral("curated_spaces"))) obj.insert(QStringLiteral("curated_spaces"), QJsonArray{});
    // Strip optional sub-objects unrelated to `post_needs_user_attention` so partial/synthetic JSON
    // never trips unrelated field validation while keeping `can` and `poll` 100% authoritative!
    obj.insert(QStringLiteral("author"), QJsonValue::Null);
    obj.insert(QStringLiteral("room"), QJsonValue::Null);
    obj.insert(QStringLiteral("document"), QJsonValue::Null);
    obj.insert(QStringLiteral("event"), QJsonValue::Null);
    obj.insert(QStringLiteral("link"), QJsonValue::Null);
    obj.insert(QStringLiteral("gallery"), QJsonArray{});
    obj.insert(QStringLiteral("curated_contributors"), QJsonArray{});
    obj.insert(QStringLiteral("curated_spaces"), QJsonArray{});

    QJsonObject can = obj.value(QStringLiteral("can")).toObject();
    auto defBool = [](QJsonObject &o, const QString &k, bool v) {
        if (!o.contains(k)) o.insert(k, v);
    };
    defBool(can, QStringLiteral("read"), true);
    defBool(can, QStringLiteral("update"), false);
    defBool(can, QStringLiteral("delete"), false);
    defBool(can, QStringLiteral("respond"), false);
    defBool(can, QStringLiteral("read_all_responses"), false);
    defBool(can, QStringLiteral("comment"), false);
    defBool(can, QStringLiteral("react"), false);
    defBool(can, QStringLiteral("vote"), false);
    defBool(can, QStringLiteral("publish"), false);
    obj.insert(QStringLiteral("can"), can);

    if (obj.value(QStringLiteral("poll")).isObject()) {
        QJsonObject poll = obj.value(QStringLiteral("poll")).toObject();
        if (!poll.contains(QStringLiteral("question"))) poll.insert(QStringLiteral("question"), QString());
        if (!poll.contains(QStringLiteral("status"))) poll.insert(QStringLiteral("status"), QStringLiteral("open"));
        if (!poll.contains(QStringLiteral("allows_multiple"))) poll.insert(QStringLiteral("allows_multiple"), false);
        if (!poll.contains(QStringLiteral("min_choices"))) poll.insert(QStringLiteral("min_choices"), 1);
        if (!poll.contains(QStringLiteral("max_choices"))) poll.insert(QStringLiteral("max_choices"), 1);
        if (!poll.contains(QStringLiteral("results_visibility"))) poll.insert(QStringLiteral("results_visibility"), QStringLiteral("visible"));
        QJsonArray normOpts;
        for (const QJsonValue &ov : poll.value(QStringLiteral("options")).toArray()) {
            QJsonObject om = ov.toObject();
            normUuidField(om, QStringLiteral("id"), true);
            if (!om.contains(QStringLiteral("value"))) om.insert(QStringLiteral("value"), QString());
            if (!om.contains(QStringLiteral("sort_order"))) om.insert(QStringLiteral("sort_order"), 0);
            if (!om.contains(QStringLiteral("mine"))) om.insert(QStringLiteral("mine"), false);
            normOpts.append(om);
        }
        poll.insert(QStringLiteral("options"), normOpts);
        QJsonArray normVotes;
        for (const QJsonValue &vv : poll.value(QStringLiteral("my_votes")).toArray()) {
            const QString raw = vv.toString().trimmed();
            if (!raw.isEmpty()) {
                normVotes.append(QString::fromStdString(normalizeUuidForRust(raw)));
            }
        }
        poll.insert(QStringLiteral("my_votes"), normVotes);
        obj.insert(QStringLiteral("poll"), poll);
    }
    const QByteArray normalized = QJsonDocument(obj).toJson(QJsonDocument::Compact);
    return cb::post_needs_user_attention_json(normalized.toStdString());
#else
    Q_UNUSED(postJson);
    return false;
#endif
}

ActivityFeedTapAction RustCoreHelpers::resolveActivityFeedTap(const ActivityFeedTapInputDto &input) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    cb::CppActivityFeedTapInput cppInput{};
    cppInput.has_native_document_target = input.hasNativeDocumentTarget;
    cppInput.has_matched_chat_room = input.hasMatchedChatRoom;
    cppInput.has_http_url = input.hasHttpUrl;
    cppInput.is_compact_phone = input.isCompactPhone;
    cppInput.force_browser = input.forceBrowser;
    switch (cb::resolve_activity_feed_tap(cppInput)) {
    case cb::CppActivityFeedTapAction::SelectOrPushDetail:
        return ActivityFeedTapAction::SelectOrPushDetail;
    case cb::CppActivityFeedTapAction::OpenDocument:
        return ActivityFeedTapAction::OpenDocument;
    case cb::CppActivityFeedTapAction::OpenChatRoom:
        return ActivityFeedTapAction::OpenChatRoom;
    case cb::CppActivityFeedTapAction::OpenBrowser:
        return ActivityFeedTapAction::OpenBrowser;
    }
    return ActivityFeedTapAction::SelectOrPushDetail;
#else
    if (input.forceBrowser) {
        return input.hasHttpUrl ? ActivityFeedTapAction::OpenBrowser
                                : ActivityFeedTapAction::SelectOrPushDetail;
    }
    if (input.isCompactPhone) {
        if (input.hasNativeDocumentTarget) return ActivityFeedTapAction::OpenDocument;
        if (input.hasMatchedChatRoom) return ActivityFeedTapAction::OpenChatRoom;
    }
    return ActivityFeedTapAction::SelectOrPushDetail;
#endif
}

ActivityOpenTargetAction RustCoreHelpers::resolveActivityOpenTarget(const ActivityOpenTargetInputDto &input) {
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    cb::CppActivityOpenTargetInput cppInput{};
    cppInput.has_native_document_target = input.hasNativeDocumentTarget;
    cppInput.has_matched_chat_room = input.hasMatchedChatRoom;
    cppInput.has_comment_deep_link = input.hasCommentDeepLink;
    cppInput.has_space_target = input.hasSpaceTarget;
    cppInput.has_http_url = input.hasHttpUrl;
    cppInput.experimental_spaces_enabled = input.experimentalSpacesEnabled;
    cppInput.supports_standalone_comment_sheet = input.supportsStandaloneCommentSheet;
    cppInput.force_browser = input.forceBrowser;
    switch (cb::resolve_activity_open_target(cppInput)) {
    case cb::CppActivityOpenTargetAction::OpenDocument:
        return ActivityOpenTargetAction::OpenDocument;
    case cb::CppActivityOpenTargetAction::OpenChatRoom:
        return ActivityOpenTargetAction::OpenChatRoom;
    case cb::CppActivityOpenTargetAction::OpenCommentDeepLink:
        return ActivityOpenTargetAction::OpenCommentDeepLink;
    case cb::CppActivityOpenTargetAction::OpenSpace:
        return ActivityOpenTargetAction::OpenSpace;
    case cb::CppActivityOpenTargetAction::OpenBrowser:
        return ActivityOpenTargetAction::OpenBrowser;
    case cb::CppActivityOpenTargetAction::None:
        return ActivityOpenTargetAction::None;
    }
    return ActivityOpenTargetAction::None;
#else
    if (input.forceBrowser) {
        return input.hasHttpUrl ? ActivityOpenTargetAction::OpenBrowser
                                : ActivityOpenTargetAction::None;
    }
    if (input.hasNativeDocumentTarget) return ActivityOpenTargetAction::OpenDocument;
    if (input.hasMatchedChatRoom) return ActivityOpenTargetAction::OpenChatRoom;
    if (input.hasCommentDeepLink &&
        (input.experimentalSpacesEnabled || input.supportsStandaloneCommentSheet)) {
        return ActivityOpenTargetAction::OpenCommentDeepLink;
    }
    if (input.hasSpaceTarget && input.experimentalSpacesEnabled) {
        return ActivityOpenTargetAction::OpenSpace;
    }
    if (input.hasHttpUrl) return ActivityOpenTargetAction::OpenBrowser;
    return ActivityOpenTargetAction::None;
#endif
}

} // namespace alkemio::bridge
