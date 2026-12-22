#pragma once

#include "bridge/AlkemioBackend.h"

#include <QHash>

namespace alkemio::bridge {

/// Deterministic in-memory backend for unit tests, QML tests, and offscreen Clarity captures.
class MockAlkemioBackend : public AlkemioBackend {
    Q_OBJECT
public:
    explicit MockAlkemioBackend(bool startAuthenticated = false, QObject *parent = nullptr);

    void restoreSession(std::function<void(BackendResult<bool>)> cb) override;
    void beginLogin(const QString &serverUrl,
                    std::function<void(BackendResult<LoginRequestDto>)> cb) override;
    void cancelLogin() override;
    void completeLogin(const QString &code,
                       const QString &state,
                       std::function<void(BackendResult<Unit>)> cb) override;
    void logout(std::function<void(BackendResult<Unit>)> cb) override;

    QVector<RoomSummaryDto> cachedConversations() const override { return m_rooms; }
    QVector<RoomSummaryDto> cachedConversationsInFolder(const QString &folderId,
                                                        bool includeArchived = false) const override;
    BadgeSummary badgeSummary() const override;
    QVector<ChatFolderSummaryDto> listChatFolders() const override;
    QVector<QuickSwitcherItemDto> quickSwitcherSearch(const QString &query,
                                                      int limit = 20) const override;
    QVector<TimelineItemDto> cachedTimeline(const QString &roomId) const override;
    QVector<MessageReaderDto> listMessageReaders(const QString &roomId,
                                                 const QString &messageId) const override;
    QVector<TimelineItemDto> cachedThreadReplies(const QString &roomId,
                                                 const QString &rootMessageId) const override;
    void sendThreadReply(const QString &roomId,
                         const QString &rootMessageId,
                         const QString &plainText,
                         std::function<void(BackendResult<TimelineItemDto>)> cb) override;
    QVector<RoomMemberDto> cachedMembers(const QString &roomId) const override;
    QHash<QString, PresenceState> cachedActorPresence() const override;
    void refreshActorPresence(
        const QString &actorId,
        std::function<void(BackendResult<std::optional<PresenceState>>)> cb) override;

    void createChatFolder(const QString &title,
                          const QString &iconEmoji,
                          const QStringList &roomIds,
                          std::function<void(BackendResult<QString>)> cb) override;
    void updateChatFolder(const QString &folderId,
                          const QString &title,
                          const QString &iconEmoji,
                          bool showsUnreadCount,
                          std::function<void(BackendResult<Unit>)> cb) override;
    void deleteChatFolder(const QString &folderId,
                          std::function<void(BackendResult<Unit>)> cb) override;
    void setChatFolderMembership(const QString &folderId,
                                 const QString &roomId,
                                 bool isMember,
                                 std::function<void(BackendResult<Unit>)> cb) override;
    void markFolderRead(const QString &folderId,
                        std::function<void(BackendResult<Unit>)> cb) override;
    void reorderChatFolders(const QStringList &orderedIds,
                            std::function<void(BackendResult<Unit>)> cb) override;
    void editMessage(const QString &roomId,
                     const QString &messageId,
                     const QString &newBodyPlain,
                     std::function<void(BackendResult<Unit>)> cb) override;
    void saveDraft(const QString &roomId,
                   const QString &bodyPlain,
                   const QString &replyToId) override;
    void clearDraft(const QString &roomId) override;

    void sendTextMessage(const QString &roomId,
                         const QString &plainText,
                         const QString &replyToId,
                         std::function<void(BackendResult<TimelineItemDto>)> cb) override;
    void toggleReaction(const QString &roomId,
                        const QString &messageId,
                        const QString &emojiKey,
                        std::function<void(BackendResult<Unit>)> cb) override;
    void fetchOlderHistory(const QString &roomId,
                           std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) override;
    void markRoomRead(const QString &roomId,
                      std::function<void(BackendResult<bool>)> cb) override;
    void markRead(const QString &roomId,
                  const QString &eventId,
                  bool isPrivate,
                  const std::optional<QString> &threadRootId,
                  std::function<void(BackendResult<Unit>)> cb) override;
    void setRoomMuted(const QString &roomId,
                      bool muted,
                      std::function<void(BackendResult<Unit>)> cb) override;
    void setRoomPinned(const QString &roomId,
                       bool pinned,
                       std::function<void(BackendResult<Unit>)> cb) override;
    void setRoomArchived(const QString &roomId,
                         bool archived,
                         std::function<void(BackendResult<Unit>)> cb) override;
    void openOrCreateDirect(const QString &peerActorId,
                            std::function<void(BackendResult<QString>)> cb) override;
    void fetchMediaPath(const QString &mxcUri,
                        std::function<void(BackendResult<QString>)> cb) override;

    AppPreferencesDto appPreferences() const override { return m_preferences; }
    void updateAppPreferences(const AppPreferencesDto &prefs,
                              std::function<void(BackendResult<AppPreferencesDto>)> cb) override;
    int effectiveBadgeCount() const override;
    QStringList topReactionEmojis(int limit = 6) const override;
    bool supportsLiveCalls() const override { return true; }
    bool isSimulatedCallsBackend() const override { return true; }
    QVector<ScreenShareSourceDto> screenShareSources() const override;

    void listAlkemioNotifications(int first,
                                  const QString &after,
                                  std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cb) override;
    void markAlkemioNotificationsRead(const QStringList &ids,
                                      std::function<void(BackendResult<int>)> cb) override;
    void markAlkemioNotificationsUnread(const QStringList &ids,
                                        std::function<void(BackendResult<int>)> cb) override;

    void getActorProfile(const QString &actorId,
                         std::function<void(BackendResult<ActorProfileDto>)> cb) override;
    void getMyProfile(std::function<void(BackendResult<ActorProfileDto>)> cb) override;
    void updateMyProfile(const UpdateActorProfileInputDto &input,
                         std::function<void(BackendResult<ActorProfileDto>)> cb) override;
    void uploadMyAvatar(const QByteArray &bytes,
                        const QString &mimeType,
                        const QString &filename,
                        double aspectRatio,
                        std::function<void(BackendResult<ActorProfileDto>)> cb) override;
    void removeMyAvatar(std::function<void(BackendResult<ActorProfileDto>)> cb) override;
    void getAccountPrivacySettings(std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) override;
    void updateAccountPrivacySettings(const AccountPrivacySettingsDto &settings,
                                      std::function<void(BackendResult<AccountPrivacySettingsDto>)> cb) override;
    void roomSharedContentCounts(
        const QString &roomId,
        std::function<void(BackendResult<SharedContentCountsDto>)> cb) override;
    void listRoomSharedContent(const QString &roomId,
                               SharedContentKind kind,
                               std::optional<std::int64_t> beforeTsMs,
                               int limit,
                               std::function<void(BackendResult<QVector<SharedContentItemDto>>)> cb) override;

    NotificationDecisionDto evaluateDesktopNotification(const AppPreferencesDto &prefs,
                                                        RoomKind roomKind,
                                                        const QString &roomTitle,
                                                        bool roomIsMuted,
                                                        bool roomIsArchived,
                                                        const QString &senderName,
                                                        const QString &messagePreview,
                                                        bool mentionsMe,
                                                        bool isSelf,
                                                        bool isOpenFocusedRoom,
                                                        bool isInActiveCall) const override;
    PushRouteTargetDto routePushUrl(const QString &rawUrl, const QString &homeserverUrl) const override;

    // WP-COLLAB-1b: Demo & test collaborative Memo sessions
    void documentInfo(const QString &id,
                      std::function<void(BackendResult<DocumentInfoDto>)> cb) override;
    void resolveDocumentLink(const QString &url,
                             std::function<void(BackendResult<DocumentInfoDto>)> cb) override;
    void renameDocument(const QString &id,
                        const QString &title,
                        std::function<void(BackendResult<Unit>)> cb) override;
    void deleteDocument(const QString &id,
                        std::function<void(BackendResult<Unit>)> cb) override;
    void openMemo(const QString &id,
                  const QString &intent,
                  const QString &userName,
                  const QString &userColor,
                  std::function<void(BackendResult<std::shared_ptr<MemoSessionBridge>>)> cb) override;
    void openWhiteboard(const QString &id,
                        const QString &intent,
                        const QString &userName,
                        const QString &userColor,
                        std::function<void(BackendResult<std::shared_ptr<BoardSessionBridge>>)> cb) override;

    struct RecordedMarkReadCall {
        QString roomId;
        QString eventId;
        bool isPrivate = false;
        std::optional<QString> threadRootId;
    };
    const QVector<RecordedMarkReadCall> &recordedMarkReadCalls() const {
        return m_recordedMarkReadCalls;
    }
    void clearRecordedMarkReadCalls() { m_recordedMarkReadCalls.clear(); }
    const QStringList &refreshedPresenceActorIds() const { return m_refreshedPresenceActorIds; }
    void clearRefreshedPresenceActorIds() { m_refreshedPresenceActorIds.clear(); }
    void setActorPresenceForTest(const QString &actorId,
                                 PresenceState state,
                                 bool emitSignal = true);

    void setNextError(std::optional<BackendError> error) { m_nextError = std::move(error); }
    void registerMediaFixture(const QString &mxcUri, const QString &localPath) {
        m_mediaPaths.insert(mxcUri, localPath);
    }

private:
    void seedDemoData();

    bool m_authenticated = false;
    bool m_loginInFlight = false;
    QString m_pendingState;
    int m_nextMsgSeq = 100;
    std::optional<BackendError> m_nextError;
    QVector<RoomSummaryDto> m_rooms;
    QVector<ChatFolderSummaryDto> m_customFolders;
    QStringList m_folderOrder;
    QHash<QString, QVector<TimelineItemDto>> m_timelines;
    QHash<QString, QVector<MessageReaderDto>> m_messageReaders;
    QHash<QString, QVector<TimelineItemDto>> m_threadReplies;
    QHash<QString, QVector<RoomMemberDto>> m_members;
    QHash<QString, PresenceState> m_actorPresence;
    QStringList m_refreshedPresenceActorIds;
    QHash<QString, QString> m_mediaPaths;
    AppPreferencesDto m_preferences;
    AccountPrivacySettingsDto m_accountPrivacy;
    QVector<AlkemioNotificationItemDto> m_alkemioNotifications;
    QHash<QString, ActorProfileDto> m_actorProfiles;
    QHash<QString, QVector<SharedContentItemDto>> m_sharedContent;
    QHash<QString, int> m_reactionUsageCounts;
    QHash<QString, DocumentInfoDto> m_documents;
    QHash<QString, std::shared_ptr<MemoSessionBridge>> m_mockMemos;
    QHash<QString, std::shared_ptr<BoardSessionBridge>> m_mockBoards;
    QVector<RecordedMarkReadCall> m_recordedMarkReadCalls;
    int m_avatarUploadSeq = 0;
};

} // namespace alkemio::bridge
