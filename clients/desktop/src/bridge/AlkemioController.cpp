#include "bridge/AlkemioController.h"
#include "bridge/UserFacingError.h"

#include <QPointer>

namespace alkemio::bridge {

AlkemioController::AlkemioController(std::unique_ptr<AlkemioBackend> backend,
                                     std::unique_ptr<alkemio::platform::PlatformShim> platform,
                                     QObject *parent)
    : QObject(parent),
      m_backend(std::move(backend)),
      m_platform(std::move(platform)) {
    m_toastTimer.setSingleShot(true);
    m_toastTimer.setInterval(5000);
    connect(&m_toastTimer, &QTimer::timeout, this, &AlkemioController::dismissToast);

    connect(&m_rooms, &RoomListModel::badgeSummaryChanged, this, &AlkemioController::updateAppBadge);

    if (m_platform && m_platform->appearance) {
        connect(m_platform->appearance.get(),
                &alkemio::platform::AppearanceShim::appearanceChanged,
                this,
                &AlkemioController::appearanceChanged);
    }

    if (m_backend) {
        connect(m_backend.get(), &AlkemioBackend::roomsUpdated, this,
                [this](const QVector<RoomSummaryDto> &rooms) {
                    m_rooms.setRooms(rooms);
                    refreshFoldersAndBadges();
                    if (m_selectedRoomId.isEmpty() && m_rooms.rowCount() > 0) {
                        selectRoom(m_rooms.roomIdAt(0));
                    } else {
                        emit selectedRoomChanged();
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::chatFoldersChanged, this,
                [this]() { refreshFoldersAndBadges(); });
        connect(m_backend.get(), &AlkemioBackend::timelineUpdated, this,
                [this](const QString &roomId) {
                    if (roomId == m_selectedRoomId) {
                        m_timeline.setItems(m_backend->cachedTimeline(roomId));
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::membersUpdated, this,
                [this](const QString &roomId) {
                    if (roomId == m_selectedRoomId) {
                        m_members.setMembers(m_backend->cachedMembers(roomId));
                        emit selectedRoomChanged();
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::syncStatusChanged, this,
                [this](SyncStatusDto status) {
                    m_syncStatus = status;
                    switch (status.kind) {
                    case SyncStatusKind::Syncing:
                    case SyncStatusKind::Idle:
                        m_syncBannerText.clear();
                        break;
                    case SyncStatusKind::Connecting:
                        m_syncBannerText = QStringLiteral("Connecting…");
                        break;
                    case SyncStatusKind::Backoff:
                        m_syncBannerText = QStringLiteral("Reconnecting…");
                        break;
                    case SyncStatusKind::Disconnected:
                        m_syncBannerText = QStringLiteral("You're offline. We'll keep trying.");
                        break;
                    }
                    emit syncStateChanged();
                });
        connect(m_backend.get(), &AlkemioBackend::sessionChanged, this,
                [this](bool authenticated) {
                    if (authenticated) {
                        m_pendingAuthorizeUrl.clear();
                        m_pendingLoginState.clear();
                        setAuthState(QStringLiteral("ready"));
                        refreshRoomsAndSelection();
                    } else {
                        dismissToast();
                        m_selectedRoomId.clear();
                        m_inspectorMode.clear();
                        m_rooms.setRooms({});
                        m_timeline.setItems({});
                        m_members.setMembers({});
                        setAuthState(QStringLiteral("signed_out"));
                        emit selectedRoomChanged();
                        emit inspectorModeChanged();
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::loginFailed, this,
                [this](BackendError err) {
                    m_pendingAuthorizeUrl.clear();
                    m_pendingLoginState.clear();
                    setAuthState(QStringLiteral("signed_out"));
                    showErrorToast(err);
                });
    }
}

QString AlkemioController::serverHost() const {
    const QUrl url(m_serverUrl);
    return url.host().isEmpty() ? m_serverUrl : url.host();
}

void AlkemioController::setThemePreference(const QString &pref) {
    const QString normalized = pref.trimmed().toLower();
    if (normalized != QLatin1String("system") &&
        normalized != QLatin1String("light") &&
        normalized != QLatin1String("dark")) {
        return;
    }
    if (normalized == m_themePreference) {
        return;
    }
    m_themePreference = normalized;
    emit appearanceChanged();
}

bool AlkemioController::darkMode() const {
    if (m_themePreference == QLatin1String("dark")) {
        return true;
    }
    if (m_themePreference == QLatin1String("light")) {
        return false;
    }
    return m_platform && m_platform->appearance && m_platform->appearance->prefersDark();
}

bool AlkemioController::reducedMotion() const {
    return m_platform && m_platform->appearance && m_platform->appearance->prefersReducedMotion();
}

bool AlkemioController::highContrast() const {
    return m_platform && m_platform->appearance && m_platform->appearance->prefersHighContrast();
}

QString AlkemioController::selectedRoomTitle() const {
    if (const auto room = m_rooms.roomById(m_selectedRoomId)) {
        return room->title;
    }
    return {};
}

QString AlkemioController::selectedRoomSubtitle() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room) {
        return {};
    }
    if (!room->typingActorIds.isEmpty()) {
        return QStringLiteral("typing…");
    }
    if (room->kind == RoomKind::Group) {
        const int memberCount = m_members.rowCount();
        if (memberCount > 0) {
            return QStringLiteral("%1 people").arg(memberCount);
        }
        return room->topic;
    }
    if (room->isAiAssistant) {
        return QStringLiteral("AI assistant");
    }
    if (room->peerPresence == PresenceState::Online) {
        return QStringLiteral("Online");
    }
    if (room->peerPresence == PresenceState::Unavailable) {
        return QStringLiteral("Away");
    }
    return QString();
}

QString AlkemioController::selectedRoomMonogram() const {
    if (const auto room = m_rooms.roomById(m_selectedRoomId)) {
        return room->avatarMonogram;
    }
    return {};
}

int AlkemioController::selectedRoomColorIndex() const {
    if (const auto room = m_rooms.roomById(m_selectedRoomId)) {
        return static_cast<int>(room->avatarColorIndex);
    }
    return 0;
}

bool AlkemioController::selectedRoomIsGroup() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->kind == RoomKind::Group;
}

bool AlkemioController::selectedRoomIsOnline() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->kind == RoomKind::Direct &&
           room->peerPresence == PresenceState::Online;
}

bool AlkemioController::selectedRoomIsAi() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->isAiAssistant;
}

bool AlkemioController::selectedRoomHasActiveCall() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && !room->activeCallId.isEmpty();
}

QString AlkemioController::selectedRoomCallSummary() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || room->activeCallId.isEmpty()) {
        return {};
    }
    if (room->activeCallParticipants.isEmpty()) {
        return QStringLiteral("Call in progress");
    }
    if (room->activeCallParticipants.size() == 1) {
        return QStringLiteral("%1 is in a call").arg(room->activeCallParticipants.first());
    }
    return QStringLiteral("%1 and %2 are in a call")
        .arg(room->activeCallParticipants.at(0), room->activeCallParticipants.at(1));
}

void AlkemioController::setInspectorMode(const QString &mode) {
    if (mode == m_inspectorMode) {
        return;
    }
    m_inspectorMode = mode;
    emit inspectorModeChanged();
}

QString AlkemioController::windowTitle() const {
    return alkemio::platform::AppBadgeShim::formatWindowTitle(m_rooms.totalUnreadMessages());
}

void AlkemioController::bootstrap() {
    if (!m_backend) {
        return;
    }
    setAuthState(QStringLiteral("restoring"));
    QPointer<AlkemioController> self(this);
    m_backend->restoreSession([self](BackendResult<bool> result) {
        if (!self) {
            return;
        }
        if (!result.isOk()) {
            self->setAuthState(QStringLiteral("signed_out"));
            self->showErrorToast(*result.error);
            return;
        }
        if (*result.value) {
            self->setAuthState(QStringLiteral("ready"));
            self->refreshRoomsAndSelection();
        } else {
            self->setAuthState(QStringLiteral("signed_out"));
        }
    });
}

QString AlkemioController::setCustomServerUrl(const QString &rawUrl) {
    QString trimmed = rawUrl.trimmed();
    while (trimmed.endsWith(QLatin1Char('/'))) {
        trimmed.chop(1);
    }
    const QUrl parsed(trimmed);
    const bool isHttps = (parsed.scheme() == QLatin1String("https"));
    const bool isLocalDev = (parsed.scheme() == QLatin1String("http") &&
                             (parsed.host() == QLatin1String("localhost") ||
                              parsed.host() == QLatin1String("127.0.0.1")));
    if (!parsed.isValid() || parsed.host().isEmpty() || (!isHttps && !isLocalDev)) {
        return QStringLiteral("Enter a valid https:// server address.");
    }
    if (trimmed != m_serverUrl) {
        m_serverUrl = trimmed;
        emit serverChanged();
    }
    return {};
}

void AlkemioController::resetServerToDefault() {
    if (m_serverUrl != QLatin1String(kDefaultServerUrl)) {
        m_serverUrl = QString::fromLatin1(kDefaultServerUrl);
        emit serverChanged();
    }
}

void AlkemioController::beginSignIn() {
    if (!m_backend) {
        return;
    }
    dismissToast();
    setAuthState(QStringLiteral("waiting_in_browser"));
    QPointer<AlkemioController> self(this);
    m_backend->beginLogin(m_serverUrl, [self](BackendResult<LoginRequestDto> result) {
        if (!self) {
            return;
        }
        if (!result.isOk()) {
            self->setAuthState(QStringLiteral("signed_out"));
            self->showErrorToast(*result.error);
            return;
        }
        self->m_pendingAuthorizeUrl = QUrl(result.value->authorizeUrl);
        self->m_pendingLoginState = result.value->state;
        if (self->m_platform && self->m_pendingAuthorizeUrl.isValid()) {
            self->m_platform->openExternalUrl(self->m_pendingAuthorizeUrl);
        }
    });
}

void AlkemioController::reopenSignInBrowser() {
    if (m_platform && m_pendingAuthorizeUrl.isValid()) {
        m_platform->openExternalUrl(m_pendingAuthorizeUrl);
    }
}

void AlkemioController::cancelSignIn() {
    if (m_backend) {
        m_backend->cancelLogin();
    }
    m_pendingAuthorizeUrl.clear();
    m_pendingLoginState.clear();
    setAuthState(QStringLiteral("signed_out"));
}

void AlkemioController::completePendingSignIn(const QString &code, const QString &state) {
    if (!m_backend) {
        return;
    }
    QPointer<AlkemioController> self(this);
    m_backend->completeLogin(code, state.isEmpty() ? m_pendingLoginState : state,
                             [self](BackendResult<Unit> result) {
                                 if (!self) {
                                     return;
                                 }
                                 if (!result.isOk()) {
                                     self->setAuthState(QStringLiteral("signed_out"));
                                     self->showErrorToast(*result.error);
                                     return;
                                 }
                                 self->m_pendingAuthorizeUrl.clear();
                                 self->m_pendingLoginState.clear();
                                 self->setAuthState(QStringLiteral("ready"));
                                 self->refreshRoomsAndSelection();
                             });
}

void AlkemioController::signOut() {
    if (!m_backend) {
        return;
    }
    QPointer<AlkemioController> self(this);
    m_backend->logout([self](BackendResult<Unit> result) {
        if (!self) {
            return;
        }
        if (!result.isOk()) {
            self->showErrorToast(*result.error);
        }
    });
}

void AlkemioController::setComposerText(const QString &text) {
    if (text == m_composerText) {
        return;
    }
    m_composerText = text;
    emit composerTextChanged();
}

void AlkemioController::selectRoom(const QString &roomId) {
    if (roomId == m_selectedRoomId || roomId.isEmpty()) {
        return;
    }

    // Persist draft for departing room (never persist an in-progress edit as a new-message draft)
    // and clear any reply/edit target so room B can never reply to or edit a message from room A.
    const QString prevRoomId = m_selectedRoomId;
    if (!prevRoomId.isEmpty() && m_backend && m_editingMessageId.isEmpty()) {
        if (!m_composerText.trimmed().isEmpty()) {
            m_localDrafts.insert(prevRoomId, m_composerText);
            m_backend->saveDraft(prevRoomId, m_composerText, m_replyingToMessageId);
        } else {
            m_localDrafts.remove(prevRoomId);
            m_backend->clearDraft(prevRoomId);
        }
    }
    cancelComposerAction();

    m_selectedRoomId = roomId;
    if (m_backend) {
        m_timeline.setItems(m_backend->cachedTimeline(roomId));
        m_members.setMembers(m_backend->cachedMembers(roomId));
        m_backend->refreshMembers(roomId);
    }
    if (m_platform && m_platform->notifier) {
        m_platform->notifier->clearChatNotifications(roomId);
    }

    if (m_localDrafts.contains(roomId)) {
        setComposerText(m_localDrafts.value(roomId));
    } else {
        const auto nextRoom = m_rooms.roomById(roomId);
        setComposerText(nextRoom ? nextRoom->draftText : QString());
    }

    emit selectedRoomChanged();
}

void AlkemioController::selectNextRoom(int delta) {
    const int count = m_rooms.rowCount();
    if (count == 0) {
        return;
    }
    const int current = m_rooms.indexOfRoom(m_selectedRoomId);
    const int next = (current < 0) ? 0 : qBound(0, current + delta, count - 1);
    selectRoom(m_rooms.roomIdAt(next));
}

void AlkemioController::selectFolder(const QString &folderId) {
    const QString target = folderId.isEmpty() ? QStringLiteral("all") : folderId;
    if (target == m_selectedFolderId) {
        return;
    }
    m_selectedFolderId = target;
    m_rooms.setFilter(target);
    emit selectedFolderChanged();
}

void AlkemioController::selectFolderByIndex(int index) {
    const QString fid = m_folders.folderIdAt(index);
    if (!fid.isEmpty()) {
        selectFolder(fid);
    }
}

void AlkemioController::stepFolder(int delta) {
    const int count = m_folders.rowCount();
    if (count <= 1) return;
    const int cur = m_folders.indexOfFolder(m_selectedFolderId);
    const int next = (cur < 0) ? 0 : ((cur + delta) % count + count) % count;
    selectFolder(m_folders.folderIdAt(next));
}

void AlkemioController::createFolder(const QString &title,
                                     const QString &iconEmoji,
                                     const QStringList &roomIds) {
    if (!m_backend) return;
    QPointer<AlkemioController> self(this);
    m_backend->createChatFolder(title, iconEmoji, roomIds, [self](BackendResult<QString> res) {
        if (!self) return;
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        self->refreshFoldersAndBadges();
        if (!res.value->isEmpty()) {
            self->selectFolder(*res.value);
        }
    });
}

void AlkemioController::updateFolder(const QString &folderId,
                                     const QString &title,
                                     const QString &iconEmoji,
                                     bool showsUnreadCount) {
    if (!m_backend) return;
    QPointer<AlkemioController> self(this);
    m_backend->updateChatFolder(folderId, title, iconEmoji, showsUnreadCount, [self](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        self->refreshFoldersAndBadges();
    });
}

void AlkemioController::deleteFolder(const QString &folderId) {
    if (!m_backend) return;
    QPointer<AlkemioController> self(this);
    m_backend->deleteChatFolder(folderId, [self, folderId](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        if (self->m_selectedFolderId == folderId) {
            self->selectFolder(QStringLiteral("all"));
        }
        self->refreshFoldersAndBadges();
    });
}

void AlkemioController::toggleRoomInFolder(const QString &folderId,
                                           const QString &roomId,
                                           bool isMember) {
    if (!m_backend) return;
    QPointer<AlkemioController> self(this);
    m_backend->setChatFolderMembership(folderId, roomId, isMember, [self](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        self->refreshFoldersAndBadges();
    });
}

void AlkemioController::markFolderRead(const QString &folderId) {
    if (!m_backend) return;
    QPointer<AlkemioController> self(this);
    m_backend->markFolderRead(folderId, [self](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        self->refreshFoldersAndBadges();
    });
}

void AlkemioController::searchQuickSwitcher(const QString &query) {
    if (!m_backend) {
        m_quickSwitcher.setItems({});
        return;
    }
    m_quickSwitcher.setItems(m_backend->quickSwitcherSearch(query, 20));
}

void AlkemioController::activateQuickSwitcherIndex(int index) {
    const auto item = m_quickSwitcher.itemAt(index);
    if (!item) return;
    if (item->kind == QuickSwitcherKind::Folder) {
        selectFolder(item->id);
    } else {
        selectFolder(QStringLiteral("all"));
        selectRoom(item->id);
    }
}

void AlkemioController::startReply(const QString &messageId,
                                   const QString &senderName,
                                   const QString &snippet) {
    m_editingMessageId.clear();
    m_editingInitialText.clear();
    m_replyingToMessageId = messageId;
    m_replyingToSender = senderName;
    m_replyingToSnippet = snippet;
    emit composerActionChanged();
}

void AlkemioController::startEdit(const QString &messageId, const QString &currentBody) {
    m_replyingToMessageId.clear();
    m_replyingToSender.clear();
    m_replyingToSnippet.clear();
    m_editingMessageId = messageId;
    m_editingInitialText = currentBody;
    setComposerText(currentBody);
    emit composerActionChanged();
}

void AlkemioController::cancelComposerAction() {
    if (m_replyingToMessageId.isEmpty() && m_editingMessageId.isEmpty()) return;
    const bool wasEditing = !m_editingMessageId.isEmpty();
    m_replyingToMessageId.clear();
    m_replyingToSender.clear();
    m_replyingToSnippet.clear();
    m_editingMessageId.clear();
    m_editingInitialText.clear();
    if (wasEditing) {
        const auto curRoom = m_rooms.roomById(m_selectedRoomId);
        setComposerText(curRoom ? curRoom->draftText : QString());
    }
    emit composerActionChanged();
}

void AlkemioController::submitComposerText(const QString &text) {
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty() || !m_backend || m_selectedRoomId.isEmpty()) return;
    if (!m_editingMessageId.isEmpty()) {
        const QString targetId = m_editingMessageId;
        const QString targetRoom = m_selectedRoomId;
        m_editingMessageId.clear();
        m_editingInitialText.clear();
        setComposerText(QString());
        emit composerActionChanged();
        QPointer<AlkemioController> self(this);
        m_backend->editMessage(targetRoom, targetId, trimmed, [self](BackendResult<Unit> res) {
            if (self && !res.isOk()) self->showErrorToast(*res.error);
        });
        return;
    }
    const QString replyId = m_replyingToMessageId;
    const QString targetRoom = m_selectedRoomId;
    cancelComposerAction();
    setComposerText(QString());
    m_localDrafts.remove(targetRoom);
    m_backend->clearDraft(targetRoom);
    sendMessage(trimmed, replyId);
}

void AlkemioController::sendMessage(const QString &text, const QString &replyToId) {
    if (!m_backend || m_selectedRoomId.isEmpty() || text.trimmed().isEmpty()) {
        return;
    }
    QPointer<AlkemioController> self(this);
    m_backend->sendTextMessage(m_selectedRoomId, text, replyToId,
                               [self](BackendResult<TimelineItemDto> result) {
                                   if (!self) {
                                       return;
                                   }
                                   if (!result.isOk()) {
                                       self->showErrorToast(*result.error);
                                   }
                               });
}

void AlkemioController::toggleReaction(const QString &messageId, const QString &emojiKey) {
    if (!m_backend || m_selectedRoomId.isEmpty()) {
        return;
    }
    QPointer<AlkemioController> self(this);
    m_backend->toggleReaction(m_selectedRoomId, messageId, emojiKey,
                              [self](BackendResult<Unit> result) {
                                  if (!self) {
                                      return;
                                  }
                                  if (!result.isOk()) {
                                      self->showErrorToast(*result.error);
                                  }
                              });
}

void AlkemioController::loadOlderHistory() {
    if (!m_backend || m_selectedRoomId.isEmpty()) {
        return;
    }
    const QString targetRoom = m_selectedRoomId;
    QPointer<AlkemioController> self(this);
    m_backend->fetchOlderHistory(targetRoom,
                                 [self, targetRoom](BackendResult<QVector<TimelineItemDto>> result) {
                                     if (!self || self->m_selectedRoomId != targetRoom) {
                                         return;
                                     }
                                     if (!result.isOk()) {
                                         self->showErrorToast(*result.error);
                                         return;
                                     }
                                     self->m_timeline.prependItems(*result.value);
                                 });
}

void AlkemioController::toggleInspector(const QString &mode) {
    if (m_inspectorMode == mode) {
        setInspectorMode(QString());
    } else {
        setInspectorMode(mode);
    }
}

void AlkemioController::dismissToast() {
    m_toastTimer.stop();
    if (!m_toastMessage.isEmpty() || !m_toastDetails.isEmpty()) {
        m_toastMessage.clear();
        m_toastDetails.clear();
        emit toastChanged();
    }
}

void AlkemioController::showErrorToast(const BackendError &error) {
    showToastInternal(UserFacingError::message(error), error.rawMessage);
}

void AlkemioController::setAuthState(const QString &state) {
    if (state == m_authState) {
        return;
    }
    m_authState = state;
    emit authStateChanged();
}

void AlkemioController::refreshRoomsAndSelection() {
    if (!m_backend) {
        return;
    }
    m_rooms.setRooms(m_backend->cachedConversations());
    refreshFoldersAndBadges();
    if (m_selectedRoomId.isEmpty() && m_rooms.rowCount() > 0) {
        selectRoom(m_rooms.roomIdAt(0));
    }
}

void AlkemioController::refreshFoldersAndBadges() {
    if (!m_backend) {
        return;
    }
    m_folders.setFolders(m_backend->listChatFolders());
    m_rooms.setAuthoritativeBadgeSummary(m_backend->badgeSummary());
    updateAppBadge();
}

void AlkemioController::updateAppBadge() {
    if (m_platform && m_platform->appBadge) {
        m_platform->appBadge->setUnreadCount(m_rooms.totalUnreadMessages());
    }
    emit windowTitleChanged();
}

void AlkemioController::showToastInternal(const QString &message, const QString &details) {
    m_toastMessage = message;
    m_toastDetails = details;
    emit toastChanged();
    m_toastTimer.start();
}

} // namespace alkemio::bridge
