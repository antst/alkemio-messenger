#pragma once

#include "bridge/BackendTypes.h"

#include <QObject>
#include <functional>
#include <optional>
#include <variant>

namespace alkemio::bridge {

template <typename T>
struct BackendResult {
    std::optional<T> value;
    std::optional<BackendError> error;

    bool isOk() const { return value.has_value() && !error.has_value(); }

    static BackendResult ok(T val) { return BackendResult{std::move(val), std::nullopt}; }
    static BackendResult err(BackendError e) { return BackendResult{std::nullopt, std::move(e)}; }
};

struct Unit {};

/// Abstract backend interface mirrored directly from `alkemio-ffi`'s `AlkemioClient`.
///
/// Today backed by `MockAlkemioBackend` for headless Qt tests & Clarity UI verification;
/// plugs straight into `crates/alkemio-cpp-bridge` (`cxx`) once WP-UI2 lands on `master`.
class AlkemioBackend : public QObject {
    Q_OBJECT
public:
    explicit AlkemioBackend(QObject *parent = nullptr) : QObject(parent) {}
    ~AlkemioBackend() override = default;

    virtual void restoreSession(std::function<void(BackendResult<bool>)> cb) = 0;
    virtual void beginLogin(const QString &serverUrl,
                            std::function<void(BackendResult<LoginRequestDto>)> cb) = 0;
    virtual void cancelLogin() = 0;
    virtual void completeLogin(const QString &code,
                               const QString &state,
                               std::function<void(BackendResult<Unit>)> cb) = 0;
    virtual void logout(std::function<void(BackendResult<Unit>)> cb) = 0;

    virtual QVector<RoomSummaryDto> cachedConversations() const = 0;
    virtual QVector<RoomSummaryDto> cachedConversationsInFolder(const QString &folderId,
                                                                bool includeArchived = false) const {
        Q_UNUSED(folderId);
        Q_UNUSED(includeArchived);
        return cachedConversations();
    }
    virtual BadgeSummary badgeSummary() const { return {}; }
    virtual QVector<ChatFolderSummaryDto> listChatFolders() const { return {}; }
    virtual QVector<QuickSwitcherItemDto> quickSwitcherSearch(const QString &query,
                                                              int limit = 20) const {
        Q_UNUSED(query);
        Q_UNUSED(limit);
        return {};
    }
    virtual QVector<TimelineItemDto> cachedTimeline(const QString &roomId) const = 0;
    virtual QVector<TimelineItemDto> cachedThreadReplies(const QString & /*roomId*/,
                                                         const QString & /*rootMessageId*/) const {
        return {};
    }
    virtual void fetchThreadReplies(const QString &roomId,
                                    const QString &rootMessageId,
                                    const QString &fromToken,
                                    int limit,
                                    std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) {
        Q_UNUSED(fromToken);
        Q_UNUSED(limit);
        cb(BackendResult<QVector<TimelineItemDto>>::ok(cachedThreadReplies(roomId, rootMessageId)));
    }
    virtual void sendThreadReply(const QString &roomId,
                                 const QString &rootMessageId,
                                 const QString &plainText,
                                 std::function<void(BackendResult<TimelineItemDto>)> cb) {
        sendTextMessage(roomId, plainText, rootMessageId, std::move(cb));
    }
    virtual QVector<RoomMemberDto> cachedMembers(const QString &roomId) const = 0;
    virtual void refreshMembers(const QString & /*roomId*/) {}

    virtual void createChatFolder(const QString & /*title*/,
                                  const QString & /*iconEmoji*/,
                                  const QStringList & /*roomIds*/,
                                  std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(BackendError{ErrorKind::Internal, QStringLiteral("not implemented"), 0}));
    }
    virtual void updateChatFolder(const QString & /*folderId*/,
                                  const QString & /*title*/,
                                  const QString & /*iconEmoji*/,
                                  bool /*showsUnreadCount*/,
                                  std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void deleteChatFolder(const QString & /*folderId*/,
                                  std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void setChatFolderMembership(const QString & /*folderId*/,
                                         const QString & /*roomId*/,
                                         bool /*isMember*/,
                                         std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void markFolderRead(const QString & /*folderId*/,
                                std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void editMessage(const QString & /*roomId*/,
                             const QString & /*messageId*/,
                             const QString & /*newBodyPlain*/,
                             std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void saveDraft(const QString & /*roomId*/,
                           const QString & /*bodyPlain*/,
                           const QString & /*replyToId*/) {}
    virtual void clearDraft(const QString & /*roomId*/) {}

    virtual void sendTextMessage(const QString &roomId,
                                 const QString &plainText,
                                 const QString &replyToId,
                                 std::function<void(BackendResult<TimelineItemDto>)> cb) = 0;
    virtual void toggleReaction(const QString &roomId,
                                const QString &messageId,
                                const QString &emojiKey,
                                std::function<void(BackendResult<Unit>)> cb) = 0;
    virtual void fetchOlderHistory(const QString &roomId,
                                   std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) = 0;
    virtual void markRoomRead(const QString &roomId,
                              std::function<void(BackendResult<Unit>)> cb) = 0;
    virtual void setRoomMuted(const QString &roomId,
                              bool muted,
                              std::function<void(BackendResult<Unit>)> cb) = 0;
    virtual void setRoomPinned(const QString &roomId,
                               bool pinned,
                               std::function<void(BackendResult<Unit>)> cb) = 0;
    virtual void setRoomArchived(const QString & /*roomId*/,
                                 bool /*archived*/,
                                 std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void openOrCreateDirect(const QString &peerActorId,
                                    std::function<void(BackendResult<QString>)> cb) = 0;
    virtual void fetchMediaPath(const QString &mxcUri,
                                std::function<void(BackendResult<QString>)> cb) = 0;

    // Slice 4: App-local preferences, badge mode, Alkemio In-App Notifications Feed, and Actor Profiles
    virtual AppPreferencesDto appPreferences() const { return {}; }
    virtual void updateAppPreferences(const AppPreferencesDto &prefs,
                                      std::function<void(BackendResult<AppPreferencesDto>)> cb) {
        cb(BackendResult<AppPreferencesDto>::ok(prefs));
    }
    virtual int effectiveBadgeCount() const { return badgeSummary().unreadMessages; }
    virtual QStringList topReactionEmojis(int limit = 6) const {
        static const QStringList kDefaults = {
            QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"), QStringLiteral("\U0001F602"),
            QStringLiteral("\U0001F389"), QStringLiteral("\U0001F440"), QStringLiteral("\U0001F525"),
        };
        return limit <= 0 ? QStringList{} : kDefaults.mid(0, qMin(limit, static_cast<int>(kDefaults.size())));
    }

    /// True ONLY when this backend actually supports live call media transport (or demo simulation).
    /// LiveAlkemioBackend returns false until Rust LiveKit transport lands in WP-M6 so real users
    /// never enter a simulated fake "Connected" call.
    virtual bool supportsLiveCalls() const { return false; }
    virtual QVector<ScreenShareSourceDto> screenShareSources() const { return {}; }

    virtual void listAlkemioNotifications(int /*first*/,
                                          const QString & /*after*/,
                                          std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cb) {
        cb(BackendResult<AlkemioNotificationsPageDto>::ok(AlkemioNotificationsPageDto{}));
    }
    virtual void markAlkemioNotificationsRead(const QStringList & /*ids*/,
                                              std::function<void(BackendResult<int>)> cb) {
        cb(BackendResult<int>::ok(0));
    }

    virtual void getActorProfile(const QString & /*actorId*/,
                                 std::function<void(BackendResult<ActorProfileDto>)> cb) {
        cb(BackendResult<ActorProfileDto>::err(BackendError{ErrorKind::NotFound, QStringLiteral("profile unavailable"), 0}));
    }
    virtual void getMyProfile(std::function<void(BackendResult<ActorProfileDto>)> cb) {
        cb(BackendResult<ActorProfileDto>::err(BackendError{ErrorKind::NotFound, QStringLiteral("profile unavailable"), 0}));
    }

    // Slice 5: Own Profile Editing & Avatar Upload/Remove, Account Privacy, and Shared Media/Files/Links
    virtual void updateMyProfile(const UpdateActorProfileInputDto & /*input*/,
                                 std::function<void(BackendResult<ActorProfileDto>)> cb) {
        cb(BackendResult<ActorProfileDto>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("profile update unavailable"), 0}));
    }
    virtual void uploadMyAvatar(const QByteArray & /*bytes*/,
                                const QString & /*mimeType*/,
                                const QString & /*filename*/,
                                double /*aspectRatio*/,
                                std::function<void(BackendResult<ActorProfileDto>)> cb) {
        cb(BackendResult<ActorProfileDto>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("avatar upload unavailable"), 0}));
    }
    virtual void removeMyAvatar(std::function<void(BackendResult<ActorProfileDto>)> cb) {
        cb(BackendResult<ActorProfileDto>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("avatar removal unavailable"), 0}));
    }
    virtual void getAccountPrivacySettings(std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) {
        cb(BackendResult<AccountPrivacySettingsDto>::ok(AccountPrivacySettingsDto{}));
    }
    virtual void updateAccountPrivacySettings(const AccountPrivacySettingsDto &settings,
                                              std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) {
        cb(BackendResult<AccountPrivacySettingsDto>::ok(settings));
    }
    virtual void roomSharedContentCounts(
        const QString & /*roomId*/,
        std::function<void(BackendResult<SharedContentCountsDto>)> cb) {
        cb(BackendResult<SharedContentCountsDto>::ok(SharedContentCountsDto{}));
    }
    virtual void listRoomSharedContent(const QString & /*roomId*/,
                                       SharedContentKind /*kind*/,
                                       std::optional<std::int64_t> /*beforeTsMs*/,
                                       int /*limit*/,
                                       std::function<void(BackendResult<QVector<SharedContentItemDto>>)> cb) {
        cb(BackendResult<QVector<SharedContentItemDto>>::ok({}));
    }

    virtual NotificationDecisionDto evaluateDesktopNotification(const AppPreferencesDto & /*prefs*/,
                                                                RoomKind /*roomKind*/,
                                                                const QString & /*roomTitle*/,
                                                                bool /*roomIsMuted*/,
                                                                bool /*roomIsArchived*/,
                                                                const QString & /*senderName*/,
                                                                const QString & /*messagePreview*/,
                                                                bool /*mentionsMe*/,
                                                                bool /*isSelf*/,
                                                                bool /*isOpenFocusedRoom*/,
                                                                bool /*isInActiveCall*/) const {
        return {};
    }

    virtual PushRouteTargetDto routePushUrl(const QString &rawUrl, const QString & /*homeserverUrl*/) const {
        if (rawUrl.startsWith(QLatin1String("https://")) || rawUrl.startsWith(QLatin1String("http://"))) {
            return {PushRouteKind::OpenExternalUrl, {}, rawUrl};
        }
        return {};
    }

signals:
    void syncStatusChanged(SyncStatusDto status);
    void roomsUpdated(const QVector<RoomSummaryDto> &rooms);
    void chatFoldersChanged();
    void appPreferencesChanged(const alkemio::bridge::AppPreferencesDto &prefs);
    void timelineUpdated(const QString &roomId);
    void membersUpdated(const QString &roomId);
    void sessionChanged(bool authenticated);
    void loginFailed(BackendError error);
};

} // namespace alkemio::bridge
