#pragma once

#include "bridge/AlkemioBackend.h"
#include "platform/PlatformShim.h"

#include <QHash>
#include <QMutex>
#include <QString>
#include <QThread>
#include <QThreadPool>
#include <atomic>
#include <functional>
#include <memory>

#ifdef ALKEMIO_HAS_CPP_BRIDGE
#include "alkemio_cpp_bridge.h"
#endif

namespace alkemio::bridge {

/// Production `AlkemioBackend` backed by the shared Rust core (`crates/alkemio-cpp-bridge`
/// over `cxx`, zero Matrix/Ruma/GQL leakage).
///
/// Runs all blocking Rust/Tokio operations on a private `QThreadPool` and pumps `CoreEvent`
/// batches on a dedicated `QThread`, posting every result and signal onto the Qt GUI thread.
class LiveAlkemioBackend final : public AlkemioBackend {
    Q_OBJECT
public:
    using SecureStoreFactory = std::function<std::unique_ptr<alkemio::platform::SecureStoreShim>()>;

    explicit LiveAlkemioBackend(QString dataRootDir,
                                SecureStoreFactory secureStoreFactory,
                                QString initialServerUrl = QStringLiteral("https://alkem.io"),
                                QObject *parent = nullptr);
    ~LiveAlkemioBackend() override;

    void restoreSession(std::function<void(BackendResult<bool>)> cb) override;
    void beginLogin(const QString &serverUrl,
                    std::function<void(BackendResult<LoginRequestDto>)> cb) override;
    void cancelLogin() override;
    void completeLogin(const QString &code,
                       const QString &state,
                       std::function<void(BackendResult<Unit>)> cb) override;
    void logout(std::function<void(BackendResult<Unit>)> cb) override;

    QVector<RoomSummaryDto> cachedConversations() const override;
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
    void fetchThreadReplies(const QString &roomId,
                            const QString &rootMessageId,
                            const QString &fromToken,
                            int limit,
                            std::function<void(BackendResult<QVector<TimelineItemDto>>)> cb) override;
    void sendThreadReply(const QString &roomId,
                         const QString &rootMessageId,
                         const QString &plainText,
                         std::function<void(BackendResult<TimelineItemDto>)> cb) override;
    QVector<RoomMemberDto> cachedMembers(const QString &roomId) const override;
    void refreshMembers(const QString &roomId) override;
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

    AppPreferencesDto appPreferences() const override;
    void updateAppPreferences(const AppPreferencesDto &prefs,
                              std::function<void(BackendResult<AppPreferencesDto>)> cb) override;
    int effectiveBadgeCount() const override;
    QStringList topReactionEmojis(int limit = 6) const override;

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

    // WP-M6b: Real MatrixRTC signaling & LiveKit WebRTC media transport via `alkemio-cpp-bridge`
    bool supportsLiveCalls() const override;
    void joinCallSignaling(const QString &roomId,
                           const QString &callId,
                           std::function<void(BackendResult<LiveKitJoinDto>)> cb) override;
    void leaveCallSignaling(const QString &roomId,
                            std::function<void(BackendResult<Unit>)> cb) override;
    void leaveCallAttempt(const QString &roomId,
                          const QString &joinToken,
                          std::function<void(BackendResult<Unit>)> cb) override;
    void sendCallNotify(const QString &roomId,
                        const QString &callId,
                        const QString &joinToken,
                        bool isVideo,
                        std::function<void(BackendResult<QString>)> cb) override;
    void declineCallSignaling(const QString &roomId,
                              const QString &notificationEventId,
                              const QString &callId,
                              std::function<void(BackendResult<QString>)> cb) override;

    void connectCallMedia(const QString &livekitUrl,
                          const QString &jwt,
                          const QString &ownDisplayName,
                          bool enableMic,
                          bool enableCamera,
                          std::function<void(BackendResult<Unit>)> cb) override;
    void disconnectCallMedia(std::function<void(BackendResult<Unit>)> cb) override;
    void setCallMediaMicEnabled(bool enabled, std::function<void(BackendResult<Unit>)> cb) override;
    void setCallMediaCameraEnabled(bool enabled, std::function<void(BackendResult<Unit>)> cb) override;
    bool pushCallCameraFrameRgba(int width,
                                 int height,
                                 int stride,
                                 const std::uint8_t *rgba,
                                 std::size_t byteLength) override;
    void startCallMediaScreenShare(int width,
                                   int height,
                                   int targetFps,
                                   std::function<void(BackendResult<Unit>)> cb) override;
    bool pushCallScreenFrameRgba(int width,
                                 int height,
                                 int stride,
                                 const std::uint8_t *rgba,
                                 std::size_t byteLength) override;
    void stopCallMediaScreenShare(std::function<void(BackendResult<Unit>)> cb) override;
    void listCallMediaAudioDevices(std::function<void(BackendResult<CallAudioDevicesDto>)> cb) override;
    void setCallMediaAudioInput(const QString &deviceId,
                                std::function<void(BackendResult<Unit>)> cb) override;
    void setCallMediaAudioOutput(const QString &deviceId,
                                 std::function<void(BackendResult<Unit>)> cb) override;
    CallMediaSnapshotDto callMediaSnapshot() const override;
    QVector<CallVideoFrameDto> pollCallVideoFrames() override;

    // WP-COLLAB-1b: Collaborative Memos & Documents via `alkemio-cpp-bridge`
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
    void startSpaceLiveEvents() override;
    void stopSpaceLiveEvents() override;

    /// Cleanly drains worker tasks, signals Rust shutdown, and joins the event pump thread.
    void shutdownSync();

private:
#ifdef ALKEMIO_HAS_CPP_BRIDGE
    friend class LiveMemoSessionBridge;
    struct ClientInstance {
        rust::Box<alkemio::cpp_bridge::CppAlkemioClient> client;
    };

    std::shared_ptr<ClientInstance> ensureClientForServer(const QString &serverUrl,
                                                          BackendError *outError = nullptr);
    void stopActiveClientLocked();
    void startEventPumpLocked(std::shared_ptr<ClientInstance> instance);
    void dispatchCoreEvent(const std::shared_ptr<ClientInstance> &source,
                           const alkemio::cpp_bridge::CppCoreEvent &ev);

    QString m_dataRootDir;
    SecureStoreFactory m_secureStoreFactory;
    QString m_activeServerUrl;

    mutable QMutex m_lifecycleMutex;
    mutable QMutex m_clientMutex;
    std::shared_ptr<ClientInstance> m_client;
    std::atomic<bool> m_shuttingDown{false};
    std::atomic<bool> m_stopEventPump{false};
    std::atomic<bool> m_stopSpaceLivePump{true};
    std::unique_ptr<QThread> m_eventThread;
    std::unique_ptr<QThread> m_docEventThread;
    std::unique_ptr<QThread> m_spaceLiveEventThread;
    QThreadPool m_workerPool;
    QThreadPool m_callMediaPool;    // Single-threaded FIFO queue for all LiveKit media commands
    QThreadPool m_roomInterestPool; // Single-threaded FIFO queue for RoomInterest slot transitions

    mutable QMutex m_cacheMutex;
    QHash<QString, QString> m_nextBatchByRoom;
    QHash<QString, QVector<RoomMemberDto>> m_cachedMembersByRoom;
    std::atomic<std::uint64_t> m_loginGeneration{0};
    std::atomic<bool> m_suppressAuthUntilNextAttempt{false};
#endif
};

} // namespace alkemio::bridge
