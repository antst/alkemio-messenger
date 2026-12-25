#pragma once

#include "bridge/BackendTypes.h"

#include <QJsonDocument>
#include <QJsonObject>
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

/// Abstract session handle bridging one open Memo window to either `alkemio-cpp-bridge`
/// (`LiveAlkemioBackend`) or the in-memory fixture (`MockAlkemioBackend`).
class MemoSessionBridge {
public:
    virtual ~MemoSessionBridge() = default;

    virtual QString sessionId() const = 0;
    virtual QString documentId() const = 0;
    virtual BackendResult<CollabStatusDto> status() const = 0;
    virtual BackendResult<QVariantMap> snapshotVariant() const = 0;
    virtual BackendResult<Unit> replace(quint64 revision,
                                        int segment,
                                        int cell,
                                        int anchorOffset,
                                        int headOffset,
                                        const QString &text) = 0;
    virtual BackendResult<Unit> format(quint64 revision,
                                       int segment,
                                       int cell,
                                       int anchorOffset,
                                       int headOffset,
                                       const QString &markKind,
                                       const QString &href,
                                       bool enabled) = 0;
    virtual BackendResult<Unit> split(quint64 revision, int segment, int cell, int offset) = 0;
    virtual BackendResult<Unit> splice(quint64 revision,
                                       const QVector<quint32> &parent,
                                       quint32 index,
                                       quint32 deleteCount,
                                       const QVariantList &nodes) = 0;
    virtual BackendResult<Unit> undo(quint64 revision) = 0;
    virtual BackendResult<Unit> redo(quint64 revision) = 0;
    virtual BackendResult<Unit> setSelection(quint64 revision,
                                             bool hasSelection,
                                             int segment,
                                             int cell,
                                             int anchorOffset,
                                             int headOffset) = 0;
    virtual BackendResult<Unit> retry() = 0;
    virtual BackendResult<Unit> reloadSaved() = 0;
    virtual BackendResult<Unit> closeWindow() = 0;
    virtual void park() = 0;
    virtual BackendResult<QString> exportMarkdown() const = 0;
    virtual void persist(std::function<void(BackendResult<Unit>)> cb) = 0;
    virtual void exportPdf(std::function<void(BackendResult<QByteArray>)> cb) = 0;
    virtual void setSimulatedBannerForTest(const QString & /*banner*/) {}
    virtual void simulateRemotePrependForTest(const QString & /*prefix*/) {}
    virtual int parkCountForTest() const { return 0; }
};

/// Abstract session handle bridging one open read-only Whiteboard window (`WP-COLLAB-2b`)
/// to either `alkemio-cpp-bridge` (`LiveAlkemioBackend`) or the in-memory fixture (`MockAlkemioBackend`).
class BoardSessionBridge {
public:
    virtual ~BoardSessionBridge() = default;

    virtual QString sessionId() const = 0;
    virtual QString documentId() const = 0;
    virtual BackendResult<CollabStatusDto> status() const = 0;
    virtual BackendResult<BoardFrameDto> takeFrame(std::optional<quint64> sinceRev) = 0;
    virtual BackendResult<Unit> pointerBatch(const QVector<BoardPointerSampleDto> &samples,
                                             const BoardCameraDto &camera) = 0;
    virtual BackendResult<Unit> command(const BoardCommandDto &cmd) = 0;
    virtual BackendResult<Unit> sendReaction(const QString &emoji, double x, double y) = 0;
    virtual BackendResult<Unit> startTimer(quint32 durationSecs) = 0;
    virtual BackendResult<Unit> cancelTimer() = 0;
    virtual void uploadBoardImage(const BoardImageUploadDto &input,
                                  std::function<void(BackendResult<QString>)> cb) = 0;
    virtual void exportExcalidrawJson(std::function<void(BackendResult<QString>)> cb) = 0;
    virtual BackendResult<Unit> setViewport(const BoardRectDto &rect) = 0;
    virtual BackendResult<Unit> setPointer(std::optional<BoardPointDto> point,
                                           bool buttonDown,
                                           bool isLaser) = 0;
    virtual BackendResult<Unit> follow(std::optional<quint64> clientId) = 0;
    virtual BackendResult<BoardMinimapDto> minimap() const = 0;
    virtual BackendResult<QVector<BoardSearchHitDto>> findText(const QString &query) const = 0;
    virtual BackendResult<Unit> fitElement(const QString &elementId) = 0;
    virtual BackendResult<Unit> fitScene() = 0;
    virtual BackendResult<Unit> fitFrame(const QString &frameId) = 0;
    virtual BackendResult<QString> exportSvg(std::optional<QString> frameId) const = 0;
    virtual void exportPdf(std::optional<QString> frameId,
                           std::function<void(BackendResult<QByteArray>)> cb) = 0;
    virtual void resolveAsset(const QString &storageId,
                              const QString &size,
                              std::function<void(BackendResult<QString>)> cb) = 0;
    virtual void park() = 0;
    virtual BackendResult<Unit> discardLocalEdits() = 0;
    virtual BackendResult<Unit> reloadSaved() = 0;
    virtual BackendResult<Unit> retry() = 0;
    virtual BackendResult<Unit> closeWindow() = 0;
    virtual int parkCountForTest() const { return 0; }
    virtual int minimapCallCountForTest() const { return 0; }
    virtual int discardCountForTest() const { return 0; }
    virtual int reloadSavedCountForTest() const { return 0; }
    virtual void pushDeltaForTest(const BoardFrameDto & /*delta*/) {}
    virtual BoardPointDto lastPointerWorldPointForTest() const { return {}; }
    virtual int pointerCancelCountForTest() const { return 0; }
    virtual void setSimulatedStatusForTest(const CollabStatusDto & /*status*/) {}
    virtual void simulateRemoteCursorTickForTest() {}
    virtual void simulateSelectionForTest(const QString & /*imageId*/,
                                          const std::optional<BoardImageCropDto> & /*crop*/,
                                          const QString & /*elbowId*/,
                                          const QVector<quint64> & /*interior*/,
                                          const QVector<quint64> & /*pinned*/) {}
    virtual bool lastCropWasResetForTest() const { return false; }
    virtual std::optional<QPair<quint64, bool>> lastPinnedElbowForTest() const { return std::nullopt; }
};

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
    virtual QVector<MessageReaderDto> listMessageReaders(const QString & /*roomId*/,
                                                         const QString & /*messageId*/) const {
        return {};
    }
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
    virtual QHash<QString, PresenceState> cachedActorPresence() const { return {}; }
    virtual void refreshActorPresence(
        const QString & /*actorId*/,
        std::function<void(BackendResult<std::optional<PresenceState>>)> cb) {
        cb(BackendResult<std::optional<PresenceState>>::ok(std::nullopt));
    }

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
    virtual void reorderChatFolders(const QStringList & /*orderedIds*/,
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
                              std::function<void(BackendResult<bool>)> cb) = 0;
    virtual void markRead(const QString &roomId,
                          const QString &eventId,
                          bool isPrivate,
                          const std::optional<QString> &threadRootId,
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

    virtual void listAlkemioNotifications(int /*first*/,
                                          const QString & /*after*/,
                                          std::function<void(BackendResult<AlkemioNotificationsPageDto>)> cb) {
        cb(BackendResult<AlkemioNotificationsPageDto>::ok(AlkemioNotificationsPageDto{}));
    }
    virtual void markAlkemioNotificationsRead(const QStringList & /*ids*/,
                                              std::function<void(BackendResult<int>)> cb) {
        cb(BackendResult<int>::ok(0));
    }
    virtual void markAlkemioNotificationsUnread(const QStringList & /*ids*/,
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

    /// True when this backend can run real LiveKit calls (or demo mock calls).
    virtual bool supportsLiveCalls() const { return false; }

    /// True ONLY for the in-memory mock/demo backend (skips MatrixRTC + LiveKit transport).
    virtual bool isSimulatedCallsBackend() const { return false; }

    /// Screen share sources offered by this backend (demo sources on mock, empty on live so OS capture enumerates).
    virtual QVector<ScreenShareSourceDto> screenShareSources() const { return {}; }

    // WP-M6: MatrixRTC Call Signaling
    virtual void joinCallSignaling(const QString & /*roomId*/,
                                   const QString & /*callId*/,
                                   std::function<void(BackendResult<LiveKitJoinDto>)> cb) {
        cb(BackendResult<LiveKitJoinDto>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("calls unavailable"), 0}));
    }
    virtual void leaveCallSignaling(const QString & /*roomId*/,
                                    std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void leaveCallAttempt(const QString & /*roomId*/,
                                  const QString & /*joinToken*/,
                                  std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void sendCallNotify(const QString & /*roomId*/,
                                const QString & /*callId*/,
                                const QString & /*joinToken*/,
                                bool /*isVideo*/,
                                std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QString()));
    }
    virtual void declineCallSignaling(const QString & /*roomId*/,
                                      const QString & /*notificationEventId*/,
                                      const QString & /*callId*/,
                                      std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QString()));
    }

    // WP-M6: LiveKit WebRTC Media (`alkemio-calls`)
    virtual void connectCallMedia(const QString & /*livekitUrl*/,
                                  const QString & /*jwt*/,
                                  const QString & /*ownDisplayName*/,
                                  bool /*enableMic*/,
                                  bool /*enableCamera*/,
                                  std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("call media unavailable"), 0}));
    }
    virtual void disconnectCallMedia(std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void setCallMediaMicEnabled(bool /*enabled*/, std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void setCallMediaCameraEnabled(bool /*enabled*/, std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual bool pushCallCameraFrameRgba(int /*width*/,
                                         int /*height*/,
                                         int /*stride*/,
                                         const std::uint8_t * /*rgba*/,
                                         std::size_t /*byteLength*/) {
        return false;
    }
    virtual void startCallMediaScreenShare(int /*width*/,
                                           int /*height*/,
                                           int /*targetFps*/,
                                           std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual bool pushCallScreenFrameRgba(int /*width*/,
                                         int /*height*/,
                                         int /*stride*/,
                                         const std::uint8_t * /*rgba*/,
                                         std::size_t /*byteLength*/) {
        return false;
    }
    virtual void stopCallMediaScreenShare(std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void listCallMediaAudioDevices(std::function<void(BackendResult<CallAudioDevicesDto>)> cb) {
        cb(BackendResult<CallAudioDevicesDto>::ok(CallAudioDevicesDto{}));
    }
    virtual void setCallMediaAudioInput(const QString & /*deviceId*/,
                                        std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void setCallMediaAudioOutput(const QString & /*deviceId*/,
                                         std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual CallMediaSnapshotDto callMediaSnapshot() const { return {}; }
    virtual QVector<CallVideoFrameDto> pollCallVideoFrames() { return {}; }

    virtual PushRouteTargetDto routePushUrl(const QString &rawUrl, const QString & /*homeserverUrl*/) const {
        if (rawUrl.startsWith(QLatin1String("https://")) || rawUrl.startsWith(QLatin1String("http://"))) {
            return {PushRouteKind::OpenExternalUrl, {}, rawUrl};
        }
        return {};
    }

    // WP-COLLAB-1b: Collaborative Memos & Documents
    virtual void documentInfo(const QString & /*id*/,
                              std::function<void(BackendResult<DocumentInfoDto>)> cb) {
        cb(BackendResult<DocumentInfoDto>::ok(DocumentInfoDto{}));
    }
    virtual void resolveDocumentLink(const QString & /*url*/,
                                     std::function<void(BackendResult<DocumentInfoDto>)> cb) {
        cb(BackendResult<DocumentInfoDto>::ok(DocumentInfoDto{}));
    }
    virtual void renameDocument(const QString & /*id*/,
                                const QString & /*title*/,
                                std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("rename unavailable"), 0}));
    }
    virtual void deleteDocument(const QString & /*id*/,
                                std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("delete unavailable"), 0}));
    }
    virtual void openMemo(const QString & /*id*/,
                          const QString & /*intent*/,
                          const QString & /*userName*/,
                          const QString & /*userColor*/,
                          std::function<void(BackendResult<std::shared_ptr<MemoSessionBridge>>)> cb) {
        cb(BackendResult<std::shared_ptr<MemoSessionBridge>>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("collaborative memos unavailable"), 0}));
    }
    virtual void openWhiteboard(const QString & /*id*/,
                                const QString & /*intent*/,
                                const QString & /*userName*/,
                                const QString & /*userColor*/,
                                std::function<void(BackendResult<std::shared_ptr<BoardSessionBridge>>)> cb) {
        cb(BackendResult<std::shared_ptr<BoardSessionBridge>>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("whiteboards unavailable"), 0}));
    }

    // WP-M7: Spaces Lens, on-demand RoomInterest, comment deep-link & Collabora WOPI
    virtual void acquireRoomInterest(const QString & /*roomId*/,
                                     RoomKind /*kind*/,
                                     std::function<void(BackendResult<quint64>)> cb) {
        cb(BackendResult<quint64>::ok(0));
    }
    virtual void releaseRoomInterest(quint64 /*leaseId*/,
                                     std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void setRoomInterestSlot(const QString & /*slot*/,
                                     const QString & /*roomId*/,
                                     RoomKind /*kind*/,
                                     std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void clearAllRoomInterestSlots(std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void resolveAlkemioLinkJson(const QString &url,
                                        std::function<void(BackendResult<QString>)> cb) {
        const QJsonObject obj{
            {QStringLiteral("kind"), QStringLiteral("external_url")},
            {QStringLiteral("url"), url},
        };
        cb(BackendResult<QString>::ok(
            QString::fromUtf8(QJsonDocument(obj).toJson(QJsonDocument::Compact))));
    }
    virtual void resolveDocumentTargetJson(const QString & /*documentId*/,
                                           std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::NotFound, QStringLiteral("document target unavailable"), 0}));
    }
    virtual void fetchDocumentPdfJson(const QString & /*documentId*/,
                                      std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("PDF viewer unavailable"), 0}));
    }
    virtual void reloadDocumentPdfJson(const QString &documentId,
                                       std::function<void(BackendResult<QString>)> cb) {
        fetchDocumentPdfJson(documentId, std::move(cb));
    }
    virtual void evictSpaceLocalState(const QString & /*spaceId*/,
                                      const QStringList & /*spaceRoomIds*/,
                                      std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void seedActivityOfficeAndPdfForDemo() {}
    virtual void seedGroupedActivityRepliesForDemo() {}
    virtual void fetchRoomMessageContext(const QString & /*roomId*/,
                                         const QString & /*eventId*/,
                                         int /*limit*/,
                                         std::function<void(BackendResult<RoomMessageContextPageDto>)> cb) {
        cb(BackendResult<RoomMessageContextPageDto>::ok(RoomMessageContextPageDto{}));
    }
    virtual QString cachedSpacesJson() const { return QStringLiteral("[]"); }
    virtual void listMySpacesJson(std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(cachedSpacesJson()));
    }
    virtual void getSpaceDetailJson(const QString & /*spaceId*/,
                                    std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(BackendError{ErrorKind::NotFound, QStringLiteral("space unavailable"), 0}));
    }
    virtual void listSpacePostsJson(const QString & /*spaceId*/,
                                    const QString & /*stageId*/,
                                    const QStringList & /*kinds*/,
                                    const QString & /*order*/,
                                    int /*first*/,
                                    const QString & /*after*/,
                                    std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("{\"items\":[],\"has_next_page\":false}")));
    }
    virtual void getPostDetailJson(const QString & /*postId*/,
                                   std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(BackendError{ErrorKind::NotFound, QStringLiteral("post unavailable"), 0}));
    }
    virtual void listPostResponsesJson(const QString & /*postId*/,
                                       bool /*mineOnly*/,
                                       const QString & /*order*/,
                                       int /*first*/,
                                       const QString & /*after*/,
                                       std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("{\"items\":[],\"has_next_page\":false}")));
    }
    virtual void votePollJson(const QString & /*postId*/,
                              const QStringList & /*optionIds*/,
                              std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(BackendError{ErrorKind::Unavailable, QStringLiteral("poll voting unavailable"), 0}));
    }
    virtual void listSpaceActivityJson(const QString & /*spaceId*/,
                                       bool /*mineOnly*/,
                                       int /*first*/,
                                       const QString & /*after*/,
                                       std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("{\"items\":[],\"has_next_page\":false}")));
    }
    virtual void listSpaceMembersJson(const QString & /*spaceId*/,
                                      const QString & /*terms*/,
                                      int /*first*/,
                                      const QString & /*after*/,
                                      std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("{\"items\":[],\"has_next_page\":false}")));
    }
    virtual void joinSpace(const QString & /*spaceId*/,
                           std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void respondToMembershipRequest(const QString & /*requestId*/,
                                            const QString & /*event*/,
                                            std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void pinSpace(const QString & /*spaceId*/,
                          bool /*pinned*/,
                          std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void recordRecentWorkItemJson(const QString & /*itemJson*/,
                                          std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void listContinueWorkingJson(int /*limit*/,
                                         std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("[]")));
    }
    virtual void getSpaceLensStateJson(const QString & /*spaceId*/,
                                       std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("null")));
    }
    virtual void setSpaceLensStateJson(const QString & /*stateJson*/,
                                       std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void openWopiDocument(const QString & /*documentId*/,
                                  std::function<void(BackendResult<WopiDocumentSessionDto>)> cb) {
        cb(BackendResult<WopiDocumentSessionDto>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("office documents unavailable"), 0}));
    }
    virtual void seedActivityStillOpenItemForDemo() {}

    // WP-M7-2: Spaces Phase 2 — Contribute, React, Watch, Search, Apply, Forum & Live Updates
    virtual void savePostDraftJson(const QString & /*draftJson*/,
                                   std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("post drafts unavailable"), 0}));
    }
    virtual void listPostDraftsJson(const QString & /*spaceId*/,
                                    std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("[]")));
    }
    virtual void deletePostDraft(const QString & /*draftId*/,
                                 std::function<void(BackendResult<bool>)> cb) {
        cb(BackendResult<bool>::ok(false));
    }
    virtual void publishPostDraftJson(const QString & /*draftId*/,
                                      std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("publishing unavailable"), 0}));
    }
    virtual void createStandaloneDocumentJson(const QString & /*reqJson*/,
                                              std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("document creation unavailable"), 0}));
    }
    virtual void updatePostJson(const QString & /*reqJson*/,
                                std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("post update unavailable"), 0}));
    }
    virtual void deletePost(const QString & /*postId*/,
                            std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("post deletion unavailable"), 0}));
    }
    virtual void setPostStatusJson(const QString & /*postId*/,
                                   const QString & /*event*/,
                                   int /*notifyMode*/,
                                   std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("post status update unavailable"), 0}));
    }
    virtual void reactToPostJson(const QString & /*postId*/,
                                 const QString & /*emoji*/,
                                 std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("post reactions unavailable"), 0}));
    }
    virtual void searchAlkemioJson(const QString & /*queryJson*/,
                                   std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("[]")));
    }
    virtual void applyToSpaceJson(const QString & /*spaceId*/,
                                  const QString & /*answersJson*/,
                                  std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::err(
            BackendError{ErrorKind::Unavailable, QStringLiteral("space applications unavailable"), 0}));
    }
    virtual void markActivityItemOpened(const QString & /*notificationId*/,
                                        bool /*opened*/,
                                        std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void listOpenedActivityItemIdsJson(std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("[]")));
    }
    virtual void getPlatformForumJson(std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("null")));
    }
    virtual void setRoomWatched(const QString & /*roomId*/,
                                const QString & /*spaceId*/,
                                RoomKind /*kind*/,
                                const QString & /*title*/,
                                bool /*watched*/,
                                std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void isRoomWatched(const QString & /*roomId*/,
                               std::function<void(BackendResult<bool>)> cb) {
        cb(BackendResult<bool>::ok(false));
    }
    virtual void listWatchedSpaceRoomsJson(const QString & /*spaceId*/,
                                           std::function<void(BackendResult<QString>)> cb) {
        cb(BackendResult<QString>::ok(QStringLiteral("[]")));
    }
    virtual void setLiveContext(const QString & /*spaceId*/,
                                const QString & /*postId*/,
                                const QString & /*forumId*/,
                                std::function<void(BackendResult<Unit>)> cb) {
        cb(BackendResult<Unit>::ok(Unit{}));
    }
    virtual void startSpaceLiveEvents() {}
    virtual void stopSpaceLiveEvents() {}
    virtual void seedDraftsForDemo() {}

signals:
    void syncStatusChanged(SyncStatusDto status);
    void roomsUpdated(const QVector<RoomSummaryDto> &rooms);
    void chatFoldersChanged();
    void appPreferencesChanged(const alkemio::bridge::AppPreferencesDto &prefs);
    void timelineUpdated(const QString &roomId);
    void membersUpdated(const QString &roomId);
    void presenceUpdated();
    void sessionChanged(bool authenticated);
    void loginFailed(BackendError error);
    void callStateChanged(const QString &roomId, bool callActive);
    void incomingCallReceived(const alkemio::bridge::IncomingCallDto &incoming);
    void callDeclinedReceived(const QString &roomId, const QString &callId, const QString &declinerId);
    void callMediaChanged();
    void documentChanged(const QString &sessionId, bool refreshAll);
    void spaceLiveEventReceived(const QString &eventJson, bool refreshAll);
};

} // namespace alkemio::bridge
