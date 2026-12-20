#include "bridge/AlkemioController.h"
#include "bridge/UserFacingError.h"

#include <QGuiApplication>
#include <QPointer>

namespace alkemio::bridge {

AlkemioController::AlkemioController(std::unique_ptr<AlkemioBackend> backend,
                                     std::unique_ptr<alkemio::platform::PlatformShim> platform,
                                     QObject *parent)
    : QObject(parent),
      m_backend(std::move(backend)),
      m_platform(std::move(platform)) {
    m_topReactionEmojis = m_backend
        ? m_backend->topReactionEmojis(6)
        : QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"),
                      QStringLiteral("\U0001F602"), QStringLiteral("\U0001F389"),
                      QStringLiteral("\U0001F440"), QStringLiteral("\U0001F525")};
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
    if (m_platform && m_platform->appBadge) {
        connect(m_platform->appBadge.get(),
                &alkemio::platform::AppBadgeShim::trayActivateRequested,
                this,
                &AlkemioController::windowActivateRequested);
        connect(m_platform->appBadge.get(),
                &alkemio::platform::AppBadgeShim::trayQuitRequested,
                this,
                &AlkemioController::appQuitRequested);
    }
    if (m_platform && m_platform->notifier) {
        connect(m_platform->notifier.get(),
                &alkemio::platform::NotificationShim::notificationActivated,
                this,
                [this](const QString &chatId) {
                    if (!chatId.isEmpty()) {
                        setActiveNavSection(QStringLiteral("chats"));
                        selectRoom(chatId);
                    }
                    emit windowActivateRequested();
                });
    }

    if (m_backend) {
        connect(m_backend.get(), &AlkemioBackend::roomsUpdated, this,
                [this](const QVector<RoomSummaryDto> &rooms) {
                    dispatchIncomingRoomAlerts(rooms);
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
        connect(m_backend.get(), &AlkemioBackend::appPreferencesChanged, this,
                [this](const AppPreferencesDto &prefs) {
                    if (!m_prefsWriteInFlight && !m_prefsWritePending) {
                        applyLoadedPreferences(prefs);
                    }
                });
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
                        m_hasSeenLiveSync = true;
                        m_syncBannerText.clear();
                        break;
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
                        ++m_feedRequestGen;
                        m_hasSeenLiveSync = false;
                        m_liveSyncBaselineReady = false;
                        m_lastSeenMessageByRoom.clear();
                        m_lastSeenUnreadByRoom.clear();
                        m_lastSeenHighlightByRoom.clear();
                        m_prefsWritePending = false;
                        dismissToast();
                        cancelComposerAction();
                        m_localDrafts.clear();
                        setComposerText(QString());
                        m_selectedRoomId.clear();
                        m_inspectorMode.clear();
                        m_selectedContactProfile.clear();
                        m_selectedContactProfileActorId.clear();
                        m_selectedContactProfileLoading = false;
                        m_activeNavSection = QStringLiteral("chats");
                        m_rooms.setRooms({});
                        m_rooms.setAuthoritativeBadgeSummary(BadgeSummary{});
                        m_timeline.setItems({});
                        m_members.setMembers({});
                        m_notifications.clear();
                        const QStringList defaultEmojis = {
                            QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"),
                            QStringLiteral("\U0001F602"), QStringLiteral("\U0001F389"),
                            QStringLiteral("\U0001F440"), QStringLiteral("\U0001F525"),
                        };
                        if (m_topReactionEmojis != defaultEmojis) {
                            m_topReactionEmojis = defaultEmojis;
                            emit topReactionEmojisChanged();
                        }
                        setAuthState(QStringLiteral("signed_out"));
                        updateAppBadge();
                        emit activeNavSectionChanged();
                        emit selectedContactProfileChanged();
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

void AlkemioController::setThemePreference(const QString &pref, bool isCliOverride) {
    const QString normalized = pref.trimmed().toLower();
    if (normalized != QLatin1String("system") &&
        normalized != QLatin1String("light") &&
        normalized != QLatin1String("dark")) {
        return;
    }
    if (isCliOverride && normalized != QLatin1String("system")) {
        m_cliThemeOverride = true;
    }
    if (normalized == m_themePreference) {
        return;
    }
    m_themePreference = normalized;
    emit appearanceChanged();
}

void AlkemioController::setActiveNavSection(const QString &section) {
    const QString normalized =
        (section == QLatin1String("notifications")) ? QStringLiteral("notifications") : QStringLiteral("chats");
    if (normalized == m_activeNavSection) {
        return;
    }
    m_activeNavSection = normalized;
    emit activeNavSectionChanged();
    if (m_activeNavSection == QLatin1String("notifications") && m_notifications.rowCount() == 0) {
        refreshNotificationsFeed(false);
    }
}

QString AlkemioController::sendKeyBehavior() const {
    return m_preferences.sendKey == SendKeyBehavior::ModifierEnter
               ? QStringLiteral("modifier_enter")
               : QStringLiteral("enter");
}

bool AlkemioController::trayAvailable() const {
    return m_platform && m_platform->appBadge && m_platform->appBadge->isTrayAvailable();
}

QVariantMap AlkemioController::preferencesMap() const {
    QString appearanceStr = QStringLiteral("system");
    if (m_preferences.appearance == AppearancePreference::Light) appearanceStr = QStringLiteral("light");
    else if (m_preferences.appearance == AppearancePreference::Dark) appearanceStr = QStringLiteral("dark");

    QString scopeStr = QStringLiteral("all");
    if (m_preferences.notificationScope == NotificationScope::MentionsAndPeople) scopeStr = QStringLiteral("mentions");
    else if (m_preferences.notificationScope == NotificationScope::Nothing) scopeStr = QStringLiteral("off");

    QString badgeStr = QStringLiteral("messages");
    if (m_preferences.badgeMode == AppBadgeMode::UnreadChats) badgeStr = QStringLiteral("chats");
    else if (m_preferences.badgeMode == AppBadgeMode::Off) badgeStr = QStringLiteral("off");

    return {
        {QStringLiteral("sendKey"), sendKeyBehavior()},
        {QStringLiteral("showLinkPreviews"), m_preferences.showLinkPreviews},
        {QStringLiteral("showArchivedChats"), m_preferences.showArchivedChats},
        {QStringLiteral("appearance"), appearanceStr},
        {QStringLiteral("closeToTray"), m_preferences.closeToTray},
        {QStringLiteral("launchAtLogin"), m_preferences.launchAtLogin},
        {QStringLiteral("sendReadReceipts"), m_preferences.sendReadReceipts},
        {QStringLiteral("sendTypingIndicators"), m_preferences.sendTypingIndicators},
        {QStringLiteral("notificationsEnabled"), m_preferences.notificationsEnabled},
        {QStringLiteral("notificationScope"), scopeStr},
        {QStringLiteral("showMessagePreview"), m_preferences.showMessagePreview},
        {QStringLiteral("playSound"), m_preferences.playSound},
        {QStringLiteral("sound"), SoundPlayer::soundKey(m_preferences.sound)},
        {QStringLiteral("playSoundInOpenChat"), m_preferences.playSoundInOpenChat},
        {QStringLiteral("muteSoundsInCall"), m_preferences.muteSoundsInCall},
        {QStringLiteral("badgeMode"), badgeStr},
    };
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

QString AlkemioController::selectedRoomTopic() const {
    if (const auto room = m_rooms.roomById(m_selectedRoomId)) {
        return room->topic;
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

QString AlkemioController::selectedRoomPresenceLabel() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || room->kind != RoomKind::Direct) {
        return {};
    }
    if (room->isAiAssistant) {
        return QStringLiteral("AI assistant");
    }
    switch (room->peerPresence) {
    case PresenceState::Online: return QStringLiteral("Online");
    case PresenceState::Unavailable: return QStringLiteral("Away");
    case PresenceState::Offline: return QStringLiteral("Offline");
    }
    return QStringLiteral("Offline");
}

bool AlkemioController::selectedRoomIsAi() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->isAiAssistant;
}

bool AlkemioController::selectedRoomIsMuted() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->isMuted;
}

bool AlkemioController::selectedRoomIsPinned() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->isPinned;
}

bool AlkemioController::selectedRoomIsArchived() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->isArchived;
}

bool AlkemioController::selectedRoomCanEditInfo() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->canEditInfo;
}

bool AlkemioController::selectedRoomCanInvite() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->canInvite;
}

bool AlkemioController::selectedRoomCanResetConversation() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() && room->canResetConversation;
}

QStringList AlkemioController::selectedRoomFolderIds() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    return room.has_value() ? room->folderIds : QStringList{};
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
    if (m_inspectorMode == QLatin1String("info")) {
        refreshSelectedContactProfile();
    }
}

QString AlkemioController::windowTitle() const {
    return alkemio::platform::AppBadgeShim::formatWindowTitle(effectiveBadgeCount());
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

    // Clear stale contact profile on room switch; fetch lazily only when Contact Info is open.
    if (!m_selectedContactProfile.isEmpty() || m_selectedContactProfileLoading) {
        m_selectedContactProfile.clear();
        m_selectedContactProfileActorId.clear();
        m_selectedContactProfileLoading = false;
        emit selectedContactProfileChanged();
    }
    if (m_inspectorMode == QLatin1String("info")) {
        refreshSelectedContactProfile();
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
                                      return;
                                  }
                                  self->refreshTopReactionEmojis();
                              });
}

void AlkemioController::refreshTopReactionEmojis() {
    if (!m_backend) {
        return;
    }
    const QStringList next = m_backend->topReactionEmojis(6);
    if (!next.isEmpty() && next != m_topReactionEmojis) {
        m_topReactionEmojis = next;
        emit topReactionEmojisChanged();
    }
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
        if (mode == QLatin1String("info")) {
            refreshSelectedContactProfile();
        }
    }
}

void AlkemioController::toggleSelectedRoomMuted() {
    if (!m_backend || m_selectedRoomId.isEmpty()) return;
    const bool next = !selectedRoomIsMuted();
    QPointer<AlkemioController> self(this);
    m_backend->setRoomMuted(m_selectedRoomId, next, [self](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) self->showErrorToast(*res.error);
        else {
            self->refreshFoldersAndBadges();
            emit self->selectedRoomChanged();
        }
    });
}

void AlkemioController::toggleSelectedRoomPinned() {
    if (!m_backend || m_selectedRoomId.isEmpty()) return;
    const bool next = !selectedRoomIsPinned();
    QPointer<AlkemioController> self(this);
    m_backend->setRoomPinned(m_selectedRoomId, next, [self](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) self->showErrorToast(*res.error);
        else emit self->selectedRoomChanged();
    });
}

void AlkemioController::toggleSelectedRoomArchived() {
    if (!m_backend || m_selectedRoomId.isEmpty()) return;
    const bool next = !selectedRoomIsArchived();
    QPointer<AlkemioController> self(this);
    m_backend->setRoomArchived(m_selectedRoomId, next, [self](BackendResult<Unit> res) {
        if (!self) return;
        if (!res.isOk()) self->showErrorToast(*res.error);
        else {
            self->refreshFoldersAndBadges();
            emit self->selectedRoomChanged();
        }
    });
}

void AlkemioController::refreshSelectedContactProfile() {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || room->kind != RoomKind::Direct || room->directPeerId.isEmpty() || !m_backend) {
        if (!m_selectedContactProfile.isEmpty() || m_selectedContactProfileLoading) {
            m_selectedContactProfile.clear();
            m_selectedContactProfileActorId.clear();
            m_selectedContactProfileLoading = false;
            emit selectedContactProfileChanged();
        }
        return;
    }

    const QString peerId = room->directPeerId;
    if (peerId == m_selectedContactProfileActorId && !m_selectedContactProfile.isEmpty()) {
        return;
    }
    m_selectedContactProfileActorId = peerId;
    m_selectedContactProfile.clear();
    m_selectedContactProfileLoading = true;
    emit selectedContactProfileChanged();

    QPointer<AlkemioController> self(this);
    m_backend->getActorProfile(peerId, [self, peerId](BackendResult<ActorProfileDto> res) {
        if (!self || self->m_selectedContactProfileActorId != peerId) {
            return;
        }
        self->m_selectedContactProfileLoading = false;
        if (res.isOk()) {
            self->m_selectedContactProfile = profileToVariantMap(*res.value);
        }
        emit self->selectedContactProfileChanged();
    });
}

void AlkemioController::updatePreference(const QString &key, const QVariant &value) {
    AppPreferencesDto next = m_preferences;
    if (key == QLatin1String("sendKey")) {
        next.sendKey = (value.toString() == QLatin1String("modifier_enter"))
                           ? SendKeyBehavior::ModifierEnter
                           : SendKeyBehavior::Enter;
    } else if (key == QLatin1String("showLinkPreviews")) {
        next.showLinkPreviews = value.toBool();
    } else if (key == QLatin1String("showArchivedChats")) {
        next.showArchivedChats = value.toBool();
    } else if (key == QLatin1String("appearance")) {
        const QString s = value.toString().toLower();
        if (s == QLatin1String("light")) next.appearance = AppearancePreference::Light;
        else if (s == QLatin1String("dark")) next.appearance = AppearancePreference::Dark;
        else next.appearance = AppearancePreference::System;
        m_cliThemeOverride = false;
        setThemePreference(s, false);
    } else if (key == QLatin1String("closeToTray")) {
        next.closeToTray = value.toBool();
    } else if (key == QLatin1String("launchAtLogin")) {
        const bool desired = value.toBool();
        if (m_platform && m_platform->autostart && !m_platform->autostart->setEnabled(desired)) {
            showErrorToast(BackendError{ErrorKind::Storage, QStringLiteral("Failed to update launch-at-login"), 0});
            emit preferencesChanged();
            return;
        }
        next.launchAtLogin = desired;
    } else if (key == QLatin1String("sendReadReceipts")) {
        next.sendReadReceipts = value.toBool();
    } else if (key == QLatin1String("sendTypingIndicators")) {
        next.sendTypingIndicators = value.toBool();
    } else if (key == QLatin1String("notificationsEnabled")) {
        next.notificationsEnabled = value.toBool();
    } else if (key == QLatin1String("notificationScope")) {
        const QString s = value.toString().toLower();
        if (s == QLatin1String("mentions")) next.notificationScope = NotificationScope::MentionsAndPeople;
        else if (s == QLatin1String("off")) next.notificationScope = NotificationScope::Nothing;
        else next.notificationScope = NotificationScope::AllMessages;
    } else if (key == QLatin1String("showMessagePreview")) {
        next.showMessagePreview = value.toBool();
    } else if (key == QLatin1String("playSound")) {
        next.playSound = value.toBool();
    } else if (key == QLatin1String("sound")) {
        next.sound = SoundPlayer::soundFromKey(value.toString().toLower());
    } else if (key == QLatin1String("playSoundInOpenChat")) {
        next.playSoundInOpenChat = value.toBool();
    } else if (key == QLatin1String("muteSoundsInCall")) {
        next.muteSoundsInCall = value.toBool();
    } else if (key == QLatin1String("badgeMode")) {
        const QString s = value.toString().toLower();
        if (s == QLatin1String("chats")) next.badgeMode = AppBadgeMode::UnreadChats;
        else if (s == QLatin1String("off")) next.badgeMode = AppBadgeMode::Off;
        else next.badgeMode = AppBadgeMode::UnreadMessages;
    } else {
        return;
    }

    m_preferences = next;
    emit preferencesChanged();
    updateAppBadge();

    flushPendingPreferencesWrite();
}

void AlkemioController::flushPendingPreferencesWrite() {
    if (!m_backend) {
        return;
    }
    if (m_prefsWriteInFlight) {
        m_prefsWritePending = true;
        return;
    }
    m_prefsWriteInFlight = true;
    m_prefsWritePending = false;
    const std::uint64_t seq = ++m_prefsWriteSeq;
    const AppPreferencesDto snapshot = m_preferences;
    QPointer<AlkemioController> self(this);
    m_backend->updateAppPreferences(snapshot, [self, seq](BackendResult<AppPreferencesDto> res) {
        if (!self) return;
        self->m_prefsWriteInFlight = false;
        if (self->m_prefsWritePending) {
            // A newer toggle arrived while this write was in flight; coalesce by flushing latest state.
            self->flushPendingPreferencesWrite();
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        if (seq == self->m_prefsWriteSeq) {
            self->applyLoadedPreferences(*res.value);
        }
    });
}

void AlkemioController::previewNotificationSound(const QString &soundKey) {
    m_soundPlayer.play(SoundPlayer::soundFromKey(soundKey));
}

void AlkemioController::refreshNotificationsFeed(bool loadMore) {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    if (!loadMore) {
        ++m_feedRequestGen;
    }
    const std::uint64_t gen = m_feedRequestGen;
    const QString cursor = loadMore ? m_notifications.endCursor() : QString();
    m_notifications.setLoading(true, false);
    QPointer<AlkemioController> self(this);
    m_backend->listAlkemioNotifications(25, cursor, [self, loadMore, gen](BackendResult<AlkemioNotificationsPageDto> res) {
        if (!self || self->m_feedRequestGen != gen || self->m_authState != QLatin1String("ready")) {
            return;
        }
        if (!res.isOk()) {
            self->m_notifications.setLoading(false, true);
            return;
        }
        self->m_notifications.setPage(*res.value, loadMore);
    });
}

void AlkemioController::openNotificationItem(const QString &notificationId, const QString &browserUrl) {
    if (!notificationId.isEmpty()) {
        m_notifications.markIdsReadLocally({notificationId});
        if (m_backend) {
            m_backend->markAlkemioNotificationsRead({notificationId}, [](BackendResult<int>) {});
        }
    }
    if (!browserUrl.isEmpty()) {
        handlePushUrl(browserUrl);
    }
}

void AlkemioController::markAllNotificationsRead() {
    const QStringList unreadIds = m_notifications.allUnreadIds();
    if (unreadIds.isEmpty()) {
        return;
    }
    m_notifications.markIdsReadLocally(unreadIds);
    if (m_backend) {
        m_backend->markAlkemioNotificationsRead(unreadIds, [](BackendResult<int>) {});
    }
}

void AlkemioController::openExternalUrl(const QString &url) {
    const QUrl parsed(url.trimmed());
    if (!parsed.isValid() || (parsed.scheme() != QLatin1String("https") && parsed.scheme() != QLatin1String("http"))) {
        return;
    }
    if (m_platform) {
        m_platform->openExternalUrl(parsed);
    }
}

void AlkemioController::handlePushUrl(const QString &rawUrl) {
    if (!m_backend) {
        openExternalUrl(rawUrl);
        return;
    }
    const PushRouteTargetDto target = m_backend->routePushUrl(rawUrl, m_serverUrl);
    switch (target.kind) {
    case PushRouteKind::OpenChat:
        if (!target.roomUuid.isEmpty()) {
            setActiveNavSection(QStringLiteral("chats"));
            selectFolder(QStringLiteral("all"));
            selectRoom(target.roomUuid);
            emit windowActivateRequested();
        }
        break;
    case PushRouteKind::OpenExternalUrl:
        openExternalUrl(target.url.isEmpty() ? rawUrl : target.url);
        break;
    case PushRouteKind::None:
        break;
    }
}

NotificationDecisionDto AlkemioController::evaluateAndDispatchIncomingAlert(const QString &roomId,
                                                                            const QString &senderName,
                                                                            const QString &messagePreview,
                                                                            bool mentionsMe,
                                                                            bool isSelf,
                                                                            bool windowFocused) {
    if (!m_backend) {
        return {};
    }
    const auto room = m_rooms.roomById(roomId);
    const RoomKind kind = room ? room->kind : RoomKind::Direct;
    const QString title = room ? room->title : senderName;
    const bool muted = room ? room->isMuted : false;
    const bool archived = room ? room->isArchived : false;
    const bool inCall = room ? !room->activeCallId.isEmpty() : false;
    const bool isOpenFocused = windowFocused && (roomId == m_selectedRoomId) &&
                               (m_activeNavSection == QLatin1String("chats"));

    const NotificationDecisionDto dec = m_backend->evaluateDesktopNotification(
        m_preferences, kind, title, muted, archived, senderName, messagePreview,
        mentionsMe, isSelf, isOpenFocused, inCall);

    if (dec.showBanner && m_platform && m_platform->notifier) {
        m_platform->notifier->showNotification(roomId, dec.bannerTitle, dec.bannerBody, false);
    }
    if (dec.playSound) {
        m_soundPlayer.play(dec.sound);
    }
    return dec;
}

void AlkemioController::applyLoadedPreferences(const AppPreferencesDto &prefs) {
    const bool changed = !(m_preferences == prefs);
    m_preferences = prefs;
    if (!m_cliThemeOverride) {
        switch (prefs.appearance) {
        case AppearancePreference::System: setThemePreference(QStringLiteral("system"), false); break;
        case AppearancePreference::Light: setThemePreference(QStringLiteral("light"), false); break;
        case AppearancePreference::Dark: setThemePreference(QStringLiteral("dark"), false); break;
        }
    }
    if (changed) {
        emit preferencesChanged();
    }
    updateAppBadge();
}

QVariantMap AlkemioController::profileToVariantMap(const ActorProfileDto &p) {
    QVariantList linksList;
    for (const auto &l : p.links) {
        linksList.append(QVariantMap{
            {QStringLiteral("id"), l.id},
            {QStringLiteral("role"), l.role},
            {QStringLiteral("uri"), l.uri},
            {QStringLiteral("title"), l.title.isEmpty() ? l.uri : l.title},
            {QStringLiteral("description"), l.description},
        });
    }
    QString kindStr = QStringLiteral("user");
    if (p.kind == ActorKind::Agent) kindStr = QStringLiteral("agent");
    else if (p.kind == ActorKind::Organization) kindStr = QStringLiteral("organization");
    else if (p.kind == ActorKind::Generic) kindStr = QStringLiteral("generic");

    return {
        {QStringLiteral("id"), p.id},
        {QStringLiteral("isSelf"), p.isSelf},
        {QStringLiteral("kind"), kindStr},
        {QStringLiteral("handle"), p.handle},
        {QStringLiteral("displayName"), p.displayName},
        {QStringLiteral("tagline"), p.tagline},
        {QStringLiteral("description"), p.description},
        {QStringLiteral("avatarMxcUri"), p.avatarMxcUri},
        {QStringLiteral("avatarMonogram"), p.avatarMonogram},
        {QStringLiteral("avatarColorIndex"), static_cast<int>(p.avatarColorIndex)},
        {QStringLiteral("locationDisplay"), p.locationDisplay},
        {QStringLiteral("email"), p.email},
        {QStringLiteral("phone"), p.phone},
        {QStringLiteral("website"), p.website},
        {QStringLiteral("skills"), p.skills},
        {QStringLiteral("keywords"), p.keywords},
        {QStringLiteral("links"), linksList},
    };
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
    applyLoadedPreferences(m_backend->appPreferences());
    const auto rooms = m_backend->cachedConversations();
    m_lastSeenMessageByRoom.clear();
    m_lastSeenUnreadByRoom.clear();
    m_lastSeenHighlightByRoom.clear();
    for (const auto &r : rooms) {
        m_lastSeenMessageByRoom.insert(r.id, r.lastMessageId);
        m_lastSeenUnreadByRoom.insert(r.id, r.unreadCount);
        m_lastSeenHighlightByRoom.insert(r.id, r.highlightCount);
    }
    // Keep login catch-up notifications suppressed until the first live sync snapshot
    // after SyncStatusKind::Syncing completes (never trust cached room restore alone).
    m_liveSyncBaselineReady = false;
    m_rooms.setRooms(rooms);
    refreshFoldersAndBadges();
    refreshTopReactionEmojis();
    refreshNotificationsFeed(false);
    if (m_selectedRoomId.isEmpty() && m_rooms.rowCount() > 0) {
        selectRoom(m_rooms.roomIdAt(0));
    }
}

void AlkemioController::dispatchIncomingRoomAlerts(const QVector<RoomSummaryDto> &rooms) {
    if (m_authState != QLatin1String("ready") || !m_hasSeenLiveSync || !m_liveSyncBaselineReady) {
        for (const auto &r : rooms) {
            m_lastSeenMessageByRoom.insert(r.id, r.lastMessageId);
            m_lastSeenUnreadByRoom.insert(r.id, r.unreadCount);
            m_lastSeenHighlightByRoom.insert(r.id, r.highlightCount);
        }
        if (m_authState == QLatin1String("ready") && m_hasSeenLiveSync && !m_liveSyncBaselineReady) {
            m_liveSyncBaselineReady = true;
            refreshTopReactionEmojis();
        }
        return;
    }
    const bool windowFocused = QGuiApplication::applicationState() == Qt::ApplicationActive;
    for (const auto &r : rooms) {
        const QString prevMsgId = m_lastSeenMessageByRoom.value(r.id);
        const std::uint32_t prevUnread = m_lastSeenUnreadByRoom.value(r.id, 0);
        const std::uint32_t prevHighlight = m_lastSeenHighlightByRoom.value(r.id, 0);
        m_lastSeenMessageByRoom.insert(r.id, r.lastMessageId);
        m_lastSeenUnreadByRoom.insert(r.id, r.unreadCount);
        m_lastSeenHighlightByRoom.insert(r.id, r.highlightCount);

        if (!r.lastMessageId.isEmpty() && r.lastMessageId != prevMsgId && r.unreadCount > prevUnread) {
            const bool mentionsMe = r.highlightCount > prevHighlight;
            // Never split group lastMessagePreview on ':' (it has no sender prefix); pass empty sender
            // for non-direct rooms so "Deadline: Friday" formats cleanly without doubling.
            const QString sender = (r.kind == RoomKind::Direct) ? r.title : QString();
            evaluateAndDispatchIncomingAlert(r.id, sender, r.lastMessagePreview, mentionsMe, false, windowFocused);
        }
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
    // Compute cached effective count in-memory (zero synchronous SQLite queries in windowTitle bindings).
    int count = 0;
    if (m_authState == QLatin1String("ready")) {
        switch (m_preferences.badgeMode) {
        case AppBadgeMode::UnreadMessages:
            count = m_rooms.totalUnreadMessages();
            break;
        case AppBadgeMode::UnreadChats:
            count = m_rooms.totalUnreadChats();
            break;
        case AppBadgeMode::Off:
            count = 0;
            break;
        }
    }
    m_cachedEffectiveBadgeCount = qMax(0, count);
    if (m_platform && m_platform->appBadge) {
        m_platform->appBadge->setUnreadCount(m_cachedEffectiveBadgeCount);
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
