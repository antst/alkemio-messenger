#pragma once

#include "bridge/AlkemioBackend.h"

#include <QHash>
#include <QTemporaryDir>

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

    // WP-M7: Spaces Lens, on-demand RoomInterest, comment deep-link & Collabora WOPI
    void acquireRoomInterest(const QString &roomId,
                             RoomKind kind,
                             std::function<void(BackendResult<quint64>)> cb) override;
    void releaseRoomInterest(quint64 leaseId,
                             std::function<void(BackendResult<Unit>)> cb) override;
    void fetchRoomMessageContext(const QString &roomId,
                                 const QString &eventId,
                                 int limit,
                                 std::function<void(BackendResult<RoomMessageContextPageDto>)> cb) override;
    QString cachedSpacesJson() const override;
    void listMySpacesJson(std::function<void(BackendResult<QString>)> cb) override;
    void getSpaceDetailJson(const QString &spaceId,
                            std::function<void(BackendResult<QString>)> cb) override;
    void listSpacePostsJson(const QString &spaceId,
                            const QString &stageId,
                            const QStringList &kinds,
                            const QString &order,
                            int first,
                            const QString &after,
                            std::function<void(BackendResult<QString>)> cb) override;
    void getPostDetailJson(const QString &postId,
                           std::function<void(BackendResult<QString>)> cb) override;
    void listPostResponsesJson(const QString &postId,
                               bool mineOnly,
                               const QString &order,
                               int first,
                               const QString &after,
                               std::function<void(BackendResult<QString>)> cb) override;
    void votePollJson(const QString &postId,
                      const QStringList &optionIds,
                      std::function<void(BackendResult<QString>)> cb) override;
    void listSpaceActivityJson(const QString &spaceId,
                               bool mineOnly,
                               int first,
                               const QString &after,
                               std::function<void(BackendResult<QString>)> cb) override;
    void listSpaceMembersJson(const QString &spaceId,
                              const QString &terms,
                              int first,
                              const QString &after,
                              std::function<void(BackendResult<QString>)> cb) override;
    void joinSpace(const QString &spaceId,
                   std::function<void(BackendResult<Unit>)> cb) override;
    void respondToMembershipRequest(const QString &requestId,
                                    const QString &event,
                                    std::function<void(BackendResult<Unit>)> cb) override;
    void pinSpace(const QString &spaceId,
                  bool pinned,
                  std::function<void(BackendResult<Unit>)> cb) override;
    void recordRecentWorkItemJson(const QString &itemJson,
                                  std::function<void(BackendResult<Unit>)> cb) override;
    void listContinueWorkingJson(int limit,
                                 std::function<void(BackendResult<QString>)> cb) override;
    void getSpaceLensStateJson(const QString &spaceId,
                               std::function<void(BackendResult<QString>)> cb) override;
    void setSpaceLensStateJson(const QString &stateJson,
                               std::function<void(BackendResult<Unit>)> cb) override;
    void openWopiDocument(const QString &documentId,
                          std::function<void(BackendResult<WopiDocumentSessionDto>)> cb) override;
    void setRoomInterestSlot(const QString &slot,
                             const QString &roomId,
                             RoomKind kind,
                             std::function<void(BackendResult<Unit>)> cb) override;
    void clearAllRoomInterestSlots(std::function<void(BackendResult<Unit>)> cb) override;
    void resolveAlkemioLinkJson(const QString &url,
                                std::function<void(BackendResult<QString>)> cb) override;
    void resolveDocumentTargetJson(const QString &documentId,
                                   std::function<void(BackendResult<QString>)> cb) override;
    void fetchDocumentPdfJson(const QString &documentId,
                              std::function<void(BackendResult<QString>)> cb) override;
    void reloadDocumentPdfJson(const QString &documentId,
                               std::function<void(BackendResult<QString>)> cb) override;
    void evictSpaceLocalState(const QString &spaceId,
                              const QStringList &spaceRoomIds,
                              std::function<void(BackendResult<Unit>)> cb) override;
    void seedActivityOfficeAndPdfForDemo() override;
    void seedGroupedActivityRepliesForDemo() override;
    void seedDraftsForDemo() override;

    // WP-M7-2: Spaces Phase 2 — Contribute, React, Watch, Search, Apply, Forum & Live Updates
    void savePostDraftJson(const QString &draftJson,
                           std::function<void(BackendResult<QString>)> cb) override;
    void listPostDraftsJson(const QString &spaceId,
                            std::function<void(BackendResult<QString>)> cb) override;
    void deletePostDraft(const QString &draftId,
                         std::function<void(BackendResult<bool>)> cb) override;
    void publishPostDraftJson(const QString &draftId,
                              std::function<void(BackendResult<QString>)> cb) override;
    void createStandaloneDocumentJson(const QString &reqJson,
                                      std::function<void(BackendResult<QString>)> cb) override;
    void updatePostJson(const QString &reqJson,
                        std::function<void(BackendResult<QString>)> cb) override;
    void deletePost(const QString &postId,
                    std::function<void(BackendResult<QString>)> cb) override;
    void setPostStatusJson(const QString &postId,
                           const QString &event,
                           int notifyMode,
                           std::function<void(BackendResult<QString>)> cb) override;
    void reactToPostJson(const QString &postId,
                         const QString &emoji,
                         std::function<void(BackendResult<QString>)> cb) override;
    void searchAlkemioJson(const QString &queryJson,
                           std::function<void(BackendResult<QString>)> cb) override;
    void applyToSpaceJson(const QString &spaceId,
                          const QString &answersJson,
                          std::function<void(BackendResult<QString>)> cb) override;
    void markActivityItemOpened(const QString &notificationId,
                                bool opened,
                                std::function<void(BackendResult<Unit>)> cb) override;
    void listOpenedActivityItemIdsJson(std::function<void(BackendResult<QString>)> cb) override;
    void getPlatformForumJson(std::function<void(BackendResult<QString>)> cb) override;
    void setRoomWatched(const QString &roomId,
                        const QString &spaceId,
                        RoomKind kind,
                        const QString &title,
                        bool watched,
                        std::function<void(BackendResult<Unit>)> cb) override;
    void isRoomWatched(const QString &roomId,
                       std::function<void(BackendResult<bool>)> cb) override;
    void listWatchedSpaceRoomsJson(const QString &spaceId,
                                   std::function<void(BackendResult<QString>)> cb) override;
    void setLiveContext(const QString &spaceId,
                        const QString &postId,
                        const QString &forumId,
                        std::function<void(BackendResult<Unit>)> cb) override;
    void startSpaceLiveEvents() override { m_spaceLiveEventsRunning = true; ++m_startSpaceLiveCalls; }
    void stopSpaceLiveEvents() override { m_spaceLiveEventsRunning = false; ++m_stopSpaceLiveCalls; }

    // WP-M7-2 & Experimental Spaces test inspection helpers
    bool spaceLiveEventsRunning() const { return m_spaceLiveEventsRunning; }
    int startSpaceLiveCallCount() const { return m_startSpaceLiveCalls; }
    int stopSpaceLiveCallCount() const { return m_stopSpaceLiveCalls; }
    int listMySpacesCallCount() const { return m_listMySpacesCalls; }
    int platformForumCallCount() const { return m_platformForumCalls; }
    QString lastSubmittedApplicationSpaceId() const { return m_lastApplicationSpaceId; }
    QString lastSubmittedApplicationAnswersJson() const { return m_lastApplicationAnswersJson; }
    QString lastLiveContextSpaceId() const { return m_lastLiveContextSpaceId; }
    QString lastLiveContextPostId() const { return m_lastLiveContextPostId; }
    QString lastLiveContextForumId() const { return m_lastLiveContextForumId; }
    QString lastSearchQueryJson() const { return m_lastSearchQueryJson; }
    QStringList openedActivityItemIdsForTest() const { return m_openedActivityItemIds; }
    void setOpenedActivityItemIdsForTest(const QStringList &ids) { m_openedActivityItemIds = ids; }
    void setFailNextDraftPublishForTest(const QString &errMsg) { m_failNextDraftPublishError = errMsg; }
    void emitMockSpaceLiveEvent(const QString &eventJson, bool refreshAll = false) {
        emit spaceLiveEventReceived(eventJson, refreshAll);
    }

    // WP-M7 test inspection helpers
    int activeRoomInterestLeaseCount() const {
        return static_cast<int>(m_activeRoomLeases.size() + m_activeRoomSlots.size());
    }
    QHash<QString, QString> activeRoomInterestSlots() const { return m_activeRoomSlots; }
    int totalRoomInterestAcquires() const { return m_totalRoomInterestAcquires; }
    int totalRoomInterestReleases() const { return m_totalRoomInterestReleases; }
    QPair<QString, QString> lastMembershipRequestResponse() const { return m_lastMembershipResponse; }
    int markAlkemioNotificationsReadCallCount() const { return m_markAlkemioNotificationsReadCalls; }
    QStringList lastMarkedNotificationReadIds() const { return m_lastMarkedNotificationReadIds; }
    int wopiOpenCallCount() const { return m_wopiOpenCallCount; }
    int pdfFetchCallCount() const { return m_pdfFetchCallCount; }
    int pdfReloadCallCount() const { return m_pdfReloadCallCount; }
    QStringList evictedSpaceIds() const { return m_evictedSpaceIds; }
    QStringList lastEvictedSpaceRoomIds() const { return m_lastEvictedSpaceRoomIds; }
    void setNextWopiExpiryOffsetMsForTest(std::int64_t offsetMs) { m_wopiExpiryOffsetMs = offsetMs; }
    void seedActivityStillOpenItemForDemo() override;
    void seedExtraPostsForPaginationTest(const QString &spaceId, int extraCount);
    void seedExtraResponsesForPaginationTest(const QString &postId, int extraCount);
    void seedExtraMembersForPaginationTest(const QString &spaceId, int extraCount);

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

    // WP-M7 mock state
    quint64 m_nextRoomLeaseId = 1;
    QHash<quint64, QPair<QString, RoomKind>> m_activeRoomLeases;
    QHash<QString, QString> m_activeRoomSlots;
    int m_totalRoomInterestAcquires = 0;
    int m_totalRoomInterestReleases = 0;
    int m_pdfFetchCallCount = 0;
    int m_pdfReloadCallCount = 0;
    QStringList m_evictedSpaceIds;
    QStringList m_lastEvictedSpaceRoomIds;
    QTemporaryDir m_mockPdfTempDir;
    QVariantList m_spaces;
    QHash<QString, QVariantMap> m_spaceDetails;
    QHash<QString, QVariantList> m_spacePosts;
    QHash<QString, QVariantMap> m_postsById;
    QHash<QString, QVariantList> m_postResponses;
    QHash<QString, QVariantList> m_spaceMembers;
    QHash<QString, QVariantList> m_spaceActivity;
    QHash<QString, QVariantMap> m_spaceLensStates;
    QVariantList m_continueWorkingItems;
    QPair<QString, QString> m_lastMembershipResponse;
    int m_markAlkemioNotificationsReadCalls = 0;
    QStringList m_lastMarkedNotificationReadIds;
    int m_wopiOpenCallCount = 0;
    std::int64_t m_wopiExpiryOffsetMs = 3'600'000;

    // WP-M7-2 mock state
    QHash<QString, QVariantMap> m_postDrafts;
    QStringList m_postDraftOrder;
    QHash<QString, QVariantMap> m_watchedRooms;
    QStringList m_openedActivityItemIds;
    QVariantMap m_platformForum;
    int m_nextCreatedPostSeq = 1;
    int m_nextCreatedDocSeq = 1;
    QString m_failNextDraftPublishError;
    QString m_lastApplicationSpaceId;
    QString m_lastApplicationAnswersJson;
    QString m_lastLiveContextSpaceId;
    QString m_lastLiveContextPostId;
    QString m_lastLiveContextForumId;
    QString m_lastSearchQueryJson;
    bool m_spaceLiveEventsRunning = false;
    int m_startSpaceLiveCalls = 0;
    int m_stopSpaceLiveCalls = 0;
    int m_listMySpacesCalls = 0;
    int m_platformForumCalls = 0;
};

} // namespace alkemio::bridge
