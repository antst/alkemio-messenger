#include "bridge/RustCoreHelpers.h"

#ifdef ALKEMIO_HAS_CPP_BRIDGE
#include "alkemio_cpp_bridge.h"
#endif

#include <QFileInfo>
#include <QProcessEnvironment>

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

} // namespace alkemio::bridge
