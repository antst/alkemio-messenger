#pragma once

#include "bridge/BackendTypes.h"

#include <QString>
#include <QStringList>
#include <QVector>

namespace alkemio::bridge {

/// Thin C++ wrapper over the shared pure Rust domain helpers exposed by `alkemio::cpp_bridge`
/// (Emoji catalog + `:shortcode:`, Mention parser/ranker, Calls policy, and Media classification).
/// Always delegates directly to Rust when `ALKEMIO_HAS_CPP_BRIDGE` is enabled.
class RustCoreHelpers final {
public:
    // Emoji catalog & `:shortcode:` autocomplete
    static QStringList emojiCategories();
    static QVector<EmojiEntryDto> emojisInCategory(const QString &category);
    static QVector<EmojiEntryDto> searchEmojis(const QString &query, int limit = 40);
    static EmojiShortcodeQueryDto trailingEmojiShortcodeQuery(const QString &text);

    // Mentions
    static MentionQueryDto trailingMentionQuery(const QString &text);
    static QVector<MentionCandidateDto> rankMentionCandidates(const QString &query,
                                                              const QVector<RoomMemberDto> &members,
                                                              const QString &myActorId,
                                                              bool allowRoomMention,
                                                              int limit = 8);
    static QString mentionReplacementText(const QString &insertLabel,
                                          const QString &text,
                                          std::uint32_t startByte);

    // Calls & Screen Share policy
    struct CallLayoutTransitionDto {
        CallLayoutMode layoutMode = CallLayoutMode::Grid;
        bool hasPreShareLayout = false;
        CallLayoutMode preShareLayout = CallLayoutMode::Grid;
    };

    static CallSurfaceMode resolveCallSurface(bool hasActiveCall, bool stageExpanded);
    static CallLayoutTransitionDto reconcileCallLayoutForScreenShare(
        CallLayoutMode currentLayout,
        bool hasPreShareLayout,
        CallLayoutMode preShareLayout,
        bool hadActiveShare,
        bool hasActiveShare,
        bool presenterChanged);
    static QString normalizeCallParticipantName(const QString &rawName, bool isLocal);
    static int computeCallGridColumns(int participantCount, CallLayoutMode layoutMode);
    static bool canStartCallInRoom(RoomKind roomKind, bool peerIsAi);
    static QString formatCallElapsedDuration(std::uint64_t elapsedSecs);
    static int screenShareTargetFps(ScreenShareOptimization optimization);
    static ScreenShareCapabilitiesDto detectPlatformScreenShareCapabilities();

    // Media classification helpers (display/upload only — never bypasses openSharedFile allowlist)
    static QString inferMimeTypeFromFilename(const QString &filename);
    static QString mediaKindForMime(const QString &mime);
    static QString formatFileSizeLabel(std::uint64_t bytes);

    // WP-M7-1c/1d/1e DRY domain helpers (delegated directly to Rust `alkemio-domain` via C++20 bridge)
    static QString classifyActivityBriefingSection(const AlkemioNotificationItemDto &item,
                                                   const QStringList &answeredRequestIds = {},
                                                   const QStringList &votedPollPostIds = {},
                                                   const QStringList &completedQueueItemIds = {});
    static QVector<ActivityBriefingGroupDto> groupActivityBriefingItems(
        const QVector<AlkemioNotificationItemDto> &items,
        const QStringList &answeredRequestIds = {},
        const QStringList &votedPollPostIds = {},
        const QStringList &completedQueueItemIds = {});
    static ActivityBriefingSummaryDto summarizeActivityBriefing(
        const QVector<AlkemioNotificationItemDto> &items,
        const QStringList &answeredRequestIds = {},
        const QStringList &votedPollPostIds = {},
        const QStringList &completedQueueItemIds = {});
    static bool shouldShowPollResults(bool hasVoted,
                                      const QString &resultsVisibility,
                                      bool hasOptionCounts);
    static bool shouldShowPollTotal(bool hasVoted,
                                    const QString &resultsVisibility,
                                    bool hasTotal);
    static QString resolveDockedMemoLayout(int windowWidthLogical);
    static PollSelectionEvaluationDto evaluatePollSelection(std::uint32_t minChoices,
                                                            std::uint32_t maxChoices,
                                                            bool allowsMultiple,
                                                            std::uint32_t selectedCount);
    static int evaluateWopiNavigation(const QString &editorUrl,
                                      const QString &targetUrl,
                                      bool isMainFrame = true,
                                      bool isUserInitiated = true);
    static std::int64_t computeWopiRefreshDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs);
    static std::int64_t computeWopiRetryDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs);
    static QString safeWopiBrowserUrl(const QString &canonicalWebUrl, const QString &editorUrl);
    static bool isPersonalMentionNotification(const QString &kind);
    static bool postNeedsUserAttentionJson(const QString &postJson);
    static ActivityFeedTapAction resolveActivityFeedTap(const ActivityFeedTapInputDto &input);
    static ActivityOpenTargetAction resolveActivityOpenTarget(const ActivityOpenTargetInputDto &input);
};

} // namespace alkemio::bridge
