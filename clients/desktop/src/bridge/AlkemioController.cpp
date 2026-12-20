#include "bridge/AlkemioController.h"
#include "bridge/UserFacingError.h"

#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileDialog>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImageReader>
#include <QMimeDatabase>
#include <QPointer>
#include <QSet>
#include <QStandardPaths>
#include <QUuid>

namespace alkemio::bridge {

AlkemioController::AlkemioController(std::unique_ptr<AlkemioBackend> backend,
                                     std::unique_ptr<alkemio::platform::PlatformShim> platform,
                                     QObject *parent)
    : QObject(parent),
      m_backend(std::move(backend)),
      m_platform(std::move(platform)) {
    m_ioPool.setMaxThreadCount(2);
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
                        if (m_inspectorMode == QLatin1String("info")) {
                            refreshSharedContentCounts();
                        }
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
                        ++m_sessionGen;
                        m_pendingAuthorizeUrl.clear();
                        m_pendingLoginState.clear();
                        setAuthState(QStringLiteral("ready"));
                        refreshRoomsAndSelection();
                    } else {
                        ++m_sessionGen;
                        ++m_avatarUploadGen;
                        ++m_feedRequestGen;
                        ++m_sharedCountsGen;
                        ++m_sharedContentGen;
                        m_hasSeenLiveSync = false;
                        m_liveSyncBaselineReady = false;
                        m_lastSeenMessageByRoom.clear();
                        m_lastSeenUnreadByRoom.clear();
                        m_lastSeenHighlightByRoom.clear();
                        m_prefsWritePending = false;
                        m_accountPrivacyWriteInFlight = false;
                        m_accountPrivacyWritePending = false;
                        m_accountPrivacyLoading = false;
                        m_accountPrivacy = AccountPrivacySettingsDto{};
                        m_myProfile.clear();
                        m_myProfileLoading = false;
                        m_myProfileSaving = false;
                        m_myAvatarUploading = false;
                        m_sharedCounts = SharedContentCountsDto{};
                        m_sharedContentTab.clear();
                        m_sharedContent.clear();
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
                        emit myProfileChanged();
                        emit accountPrivacyChanged();
                        emit sharedContentCountsChanged();
                        emit sharedContentTabChanged();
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

AlkemioController::~AlkemioController() {
    ++m_sessionGen;
    ++m_avatarUploadGen;
    m_ioPool.waitForDone();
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
        refreshSharedContentCounts();
    } else if (m_inspectorMode.isEmpty()) {
        closeSharedContentTab();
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

    // Clear stale contact profile & shared content on room switch.
    ++m_sharedCountsGen;
    ++m_sharedContentGen;
    if (!m_sharedContentTab.isEmpty()) {
        m_sharedContentTab.clear();
        emit sharedContentTabChanged();
    }
    m_sharedContent.clear();
    if (!(m_sharedCounts == SharedContentCountsDto{})) {
        m_sharedCounts = SharedContentCountsDto{};
        emit sharedContentCountsChanged();
    }
    if (m_inspectorMode == QLatin1String("info")) {
        refreshSharedContentCounts();
    }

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
    refreshMyProfile();
    refreshAccountPrivacySettings();
    refreshNotificationsFeed(false);
    if (m_selectedRoomId.isEmpty() && m_rooms.rowCount() > 0) {
        selectRoom(m_rooms.roomIdAt(0));
    } else if (!m_selectedRoomId.isEmpty() && m_inspectorMode == QLatin1String("info")) {
        refreshSharedContentCounts();
    }
}

QVariantMap AlkemioController::accountPrivacyMap() const {
    auto contactStr = [](UserContactPolicy p) {
        return p == UserContactPolicy::Nobody ? QStringLiteral("nobody") : QStringLiteral("any_registered");
    };
    auto visStr = [](ProfileVisibility v) {
        switch (v) {
        case ProfileVisibility::Public: return QStringLiteral("public");
        case ProfileVisibility::Registered: return QStringLiteral("registered");
        case ProfileVisibility::Members: return QStringLiteral("members");
        }
        return QStringLiteral("registered");
    };
    return {
        {QStringLiteral("chatContact"), contactStr(m_accountPrivacy.chatContact)},
        {QStringLiteral("allowEmailContact"), m_accountPrivacy.allowEmailContact},
        {QStringLiteral("profileVisibility"), visStr(m_accountPrivacy.profileVisibility)},
        {QStringLiteral("showContributionRolesPublicly"), m_accountPrivacy.showContributionRolesPublicly},
    };
}

void AlkemioController::refreshMyProfile() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    m_myProfileLoading = true;
    emit myProfileChanged();
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->getMyProfile([self, sessionGen](BackendResult<ActorProfileDto> result) {
        if (!self || sessionGen != self->m_sessionGen) {
            return;
        }
        self->m_myProfileLoading = false;
        if (result.isOk()) {
            self->m_myProfile = profileToVariantMap(*result.value);
        }
        emit self->myProfileChanged();
    });
}

void AlkemioController::updateMyProfile(const QString &displayName,
                                        const QString &tagline,
                                        const QString &description) {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    const QString trimmedName = displayName.trimmed();
    if (trimmedName.isEmpty()) {
        showToastInternal(QStringLiteral("Display name can't be empty."));
        return;
    }
    UpdateActorProfileInputDto input;
    input.displayName = trimmedName;
    input.tagline = tagline.trimmed();
    input.description = description.trimmed();

    m_myProfileSaving = true;
    emit myProfileChanged();
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->updateMyProfile(input, [self, sessionGen](BackendResult<ActorProfileDto> result) {
        if (!self || sessionGen != self->m_sessionGen) {
            return;
        }
        self->m_myProfileSaving = false;
        if (result.isOk()) {
            self->m_myProfile = profileToVariantMap(*result.value);
        } else {
            self->showErrorToast(*result.error);
        }
        emit self->myProfileChanged();
    });
}

void AlkemioController::pickAndUploadMyAvatar() {
    const QString path = QFileDialog::getOpenFileName(
        nullptr,
        QStringLiteral("Choose Photo"),
        QString(),
        QStringLiteral("Images (*.png *.jpg *.jpeg *.webp)"));
    if (!path.isEmpty()) {
        uploadMyAvatarFromFile(path);
    }
}

void AlkemioController::uploadMyAvatarFromFile(const QString &fileUrlOrPath) {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    QString localPath = fileUrlOrPath.trimmed();
    if (localPath.startsWith(QLatin1String("file://"))) {
        localPath = QUrl(localPath).toLocalFile();
    }
    if (localPath.isEmpty()) {
        return;
    }

    m_myAvatarUploading = true;
    emit myProfileChanged();

    const std::uint64_t sessionGen = m_sessionGen;
    const std::uint64_t uploadGen = ++m_avatarUploadGen;
    QPointer<AlkemioController> self(this);

    // Perform bounded file-size check, disk read, MIME sniffing, and aspect-ratio decode
    // off the GUI thread on the controller-owned IO pool (joined cleanly in ~AlkemioController).
    m_ioPool.start([self, localPath, sessionGen, uploadGen]() {
        struct LoadedAvatar {
            QString errorMsg;
            QByteArray bytes;
            QString mimeType;
            QString filename;
            double aspectRatio = 1.0;
        };
        LoadedAvatar loaded;
        const QFileInfo fi(localPath);
        if (!fi.exists() || !fi.isFile()) {
            loaded.errorMsg = QStringLiteral("Couldn't read that photo.");
        } else if (fi.size() <= 0) {
            loaded.errorMsg = QStringLiteral("That photo file is empty.");
        } else if (fi.size() > kMaxAvatarFileBytes) {
            loaded.errorMsg = QStringLiteral("That photo is too large. Choose an image under 20 MB.");
        } else {
            QFile f(localPath);
            if (!f.open(QIODevice::ReadOnly)) {
                loaded.errorMsg = QStringLiteral("Couldn't read that photo.");
            } else {
                loaded.bytes = f.read(kMaxAvatarFileBytes + 1);
                f.close();
                if (loaded.bytes.isEmpty()) {
                    loaded.errorMsg = QStringLiteral("That photo file is empty.");
                } else if (loaded.bytes.size() > kMaxAvatarFileBytes) {
                    loaded.bytes.clear();
                    loaded.errorMsg = QStringLiteral("That photo is too large. Choose an image under 20 MB.");
                } else {
                    const QString ext = fi.suffix().toLower();
                    if (ext == QLatin1String("png")) {
                        loaded.mimeType = QStringLiteral("image/png");
                    } else if (ext == QLatin1String("jpg") || ext == QLatin1String("jpeg")) {
                        loaded.mimeType = QStringLiteral("image/jpeg");
                    } else if (ext == QLatin1String("webp")) {
                        loaded.mimeType = QStringLiteral("image/webp");
                    } else {
                        const QMimeDatabase db;
                        loaded.mimeType = db.mimeTypeForData(loaded.bytes).name();
                    }
                    if (loaded.mimeType != QLatin1String("image/png") &&
                        loaded.mimeType != QLatin1String("image/jpeg") &&
                        loaded.mimeType != QLatin1String("image/webp")) {
                        loaded.bytes.clear();
                        loaded.errorMsg = QStringLiteral("Please choose a PNG, JPEG, or WebP photo.");
                    } else {
                        loaded.filename = fi.fileName();
                        QImageReader reader(localPath);
                        const QSize imgSize = reader.size();
                        if (imgSize.isValid() && imgSize.width() > 0 && imgSize.height() > 0) {
                            loaded.aspectRatio =
                                static_cast<double>(imgSize.width()) / static_cast<double>(imgSize.height());
                        }
                    }
                }
            }
        }

        QMetaObject::invokeMethod(
            self,
            [self, sessionGen, uploadGen, loaded = std::move(loaded)]() mutable {
                if (!self || sessionGen != self->m_sessionGen || uploadGen != self->m_avatarUploadGen) {
                    return;
                }
                if (!loaded.errorMsg.isEmpty() || !self->m_backend) {
                    self->m_myAvatarUploading = false;
                    if (!loaded.errorMsg.isEmpty()) {
                        self->showToastInternal(loaded.errorMsg);
                    }
                    emit self->myProfileChanged();
                    return;
                }
                self->m_backend->uploadMyAvatar(
                    loaded.bytes, loaded.mimeType, loaded.filename, loaded.aspectRatio,
                    [self, sessionGen, uploadGen](BackendResult<ActorProfileDto> result) {
                        if (!self || sessionGen != self->m_sessionGen || uploadGen != self->m_avatarUploadGen) {
                            return;
                        }
                        self->m_myAvatarUploading = false;
                        if (result.isOk()) {
                            self->m_myProfile = profileToVariantMap(*result.value);
                        } else {
                            self->showErrorToast(*result.error);
                        }
                        emit self->myProfileChanged();
                    });
            },
            Qt::QueuedConnection);
    });
}

void AlkemioController::removeMyAvatar() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    m_myAvatarUploading = true;
    emit myProfileChanged();
    const std::uint64_t sessionGen = m_sessionGen;
    const std::uint64_t uploadGen = ++m_avatarUploadGen;
    QPointer<AlkemioController> self(this);
    m_backend->removeMyAvatar([self, sessionGen, uploadGen](BackendResult<ActorProfileDto> result) {
        if (!self || sessionGen != self->m_sessionGen || uploadGen != self->m_avatarUploadGen) {
            return;
        }
        self->m_myAvatarUploading = false;
        if (result.isOk()) {
            self->m_myProfile = profileToVariantMap(*result.value);
        } else {
            self->showErrorToast(*result.error);
        }
        emit self->myProfileChanged();
    });
}

void AlkemioController::refreshAccountPrivacySettings() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    m_accountPrivacyLoading = true;
    emit accountPrivacyChanged();
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->getAccountPrivacySettings([self, sessionGen](BackendResult<AccountPrivacySettingsDto> result) {
        if (!self || sessionGen != self->m_sessionGen) {
            return;
        }
        self->m_accountPrivacyLoading = false;
        if (result.isOk()) {
            // Do not clobber a newer local edit that is currently flushing to server.
            if (!self->m_accountPrivacyWriteInFlight && !self->m_accountPrivacyWritePending) {
                self->m_accountPrivacy = *result.value;
            }
        }
        emit self->accountPrivacyChanged();
    });
}

void AlkemioController::updateAccountPrivacySetting(const QString &key, const QVariant &value) {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    AccountPrivacySettingsDto next = m_accountPrivacy;
    if (key == QLatin1String("chatContact")) {
        next.chatContact = (value.toString() == QLatin1String("nobody"))
            ? UserContactPolicy::Nobody
            : UserContactPolicy::AnyRegistered;
    } else if (key == QLatin1String("allowEmailContact")) {
        next.allowEmailContact = value.toBool();
    } else if (key == QLatin1String("profileVisibility")) {
        const QString s = value.toString();
        if (s == QLatin1String("public")) {
            next.profileVisibility = ProfileVisibility::Public;
        } else if (s == QLatin1String("members")) {
            next.profileVisibility = ProfileVisibility::Members;
        } else {
            next.profileVisibility = ProfileVisibility::Registered;
        }
    } else if (key == QLatin1String("showContributionRolesPublicly")) {
        next.showContributionRolesPublicly = value.toBool();
    } else {
        return;
    }

    if (next == m_accountPrivacy) {
        return;
    }
    m_accountPrivacy = next;
    emit accountPrivacyChanged();
    flushPendingAccountPrivacyWrite();
}

void AlkemioController::flushPendingAccountPrivacyWrite() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    if (m_accountPrivacyWriteInFlight) {
        m_accountPrivacyWritePending = true;
        return;
    }
    m_accountPrivacyWriteInFlight = true;
    m_accountPrivacyWritePending = false;
    emit accountPrivacyChanged();

    const AccountPrivacySettingsDto snapshot = m_accountPrivacy;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->updateAccountPrivacySettings(
        snapshot,
        [self, sessionGen](BackendResult<AccountPrivacySettingsDto> result) {
            if (!self || sessionGen != self->m_sessionGen) {
                return;
            }
            self->m_accountPrivacyWriteInFlight = false;
            if (self->m_accountPrivacyWritePending) {
                self->m_accountPrivacyWritePending = false;
                self->flushPendingAccountPrivacyWrite();
                return;
            }
            if (result.isOk()) {
                self->m_accountPrivacy = *result.value;
                emit self->accountPrivacyChanged();
            } else {
                self->showErrorToast(*result.error);
                // Refresh authoritative settings from server so partial failures never drift.
                self->refreshAccountPrivacySettings();
            }
        });
}

void AlkemioController::setSharedContentTab(const QString &tab) {
    const QString norm = tab.trimmed().toLower();
    if (norm.isEmpty()) {
        closeSharedContentTab();
        return;
    }
    openSharedContentTab(norm);
}

void AlkemioController::refreshSharedContentCounts() {
    if (!m_backend || m_selectedRoomId.isEmpty() || m_inspectorMode != QLatin1String("info")) {
        return;
    }
    const std::uint64_t countsGen = ++m_sharedCountsGen;
    const std::uint64_t sessionGen = m_sessionGen;
    const QString roomId = m_selectedRoomId;
    QPointer<AlkemioController> self(this);
    m_backend->roomSharedContentCounts(
        roomId,
        [self, countsGen, sessionGen, roomId](BackendResult<SharedContentCountsDto> result) {
            if (!self || countsGen != self->m_sharedCountsGen ||
                sessionGen != self->m_sessionGen || roomId != self->m_selectedRoomId) {
                return;
            }
            if (!result.isOk()) {
                return;
            }
            if (!(*result.value == self->m_sharedCounts)) {
                self->m_sharedCounts = *result.value;
                emit self->sharedContentCountsChanged();
            }
        });
}

void AlkemioController::openSharedContentTab(const QString &tab) {
    const QString norm = tab.trimmed().toLower();
    if (norm != QLatin1String("media") &&
        norm != QLatin1String("files") &&
        norm != QLatin1String("links")) {
        return;
    }
    const bool changed = (m_sharedContentTab != norm);
    m_sharedContentTab = norm;
    if (changed) {
        emit sharedContentTabChanged();
    }
    fetchSharedContentPage(/*loadMore=*/false);
}

void AlkemioController::closeSharedContentTab() {
    ++m_sharedContentGen;
    if (!m_sharedContentTab.isEmpty()) {
        m_sharedContentTab.clear();
        emit sharedContentTabChanged();
    }
    m_sharedContent.clear();
}

void AlkemioController::loadMoreSharedContent() {
    if (m_sharedContentTab.isEmpty() || m_sharedContent.loading() || !m_sharedContent.hasMore()) {
        return;
    }
    fetchSharedContentPage(/*loadMore=*/true);
}

void AlkemioController::fetchSharedContentPage(bool loadMore) {
    if (!m_backend || m_selectedRoomId.isEmpty() || m_sharedContentTab.isEmpty()) {
        m_sharedContent.clear();
        return;
    }
    SharedContentKind kind = SharedContentKind::Media;
    if (m_sharedContentTab == QLatin1String("files")) {
        kind = SharedContentKind::Files;
    } else if (m_sharedContentTab == QLatin1String("links")) {
        kind = SharedContentKind::Links;
    }

    static constexpr int kPageLimit = 24;
    const std::optional<std::int64_t> beforeTs = loadMore ? m_sharedContent.oldestTimestampMs() : std::nullopt;
    const std::uint64_t reqGen = ++m_sharedContentGen;
    const std::uint64_t sessionGen = m_sessionGen;
    const QString roomId = m_selectedRoomId;
    m_sharedContent.setLoading(true);
    if (!loadMore) {
        m_sharedContent.setErrorMessage(QString());
    }

    QPointer<AlkemioController> self(this);
    m_backend->listRoomSharedContent(
        roomId, kind, beforeTs, kPageLimit,
        [self, reqGen, sessionGen, roomId, loadMore](BackendResult<QVector<SharedContentItemDto>> result) {
            if (!self || reqGen != self->m_sharedContentGen ||
                sessionGen != self->m_sessionGen || roomId != self->m_selectedRoomId) {
                return;
            }
            self->m_sharedContent.setLoading(false);
            if (!result.isOk()) {
                self->m_sharedContent.setErrorMessage(UserFacingError::message(*result.error));
                self->showErrorToast(*result.error);
                return;
            }
            const bool hasMore = (result.value->size() >= kPageLimit);
            if (loadMore) {
                self->m_sharedContent.appendItems(*result.value, hasMore);
            } else {
                self->m_sharedContent.setItems(*result.value, hasMore);
            }
        });
}

QString AlkemioController::sanitizeSharedFilename(const QString &filename) {
    QString base = filename;
    // Strip any path components from both Unix and Windows separators.
    base.replace(QLatin1Char('\\'), QLatin1Char('/'));
    const qsizetype slashIdx = base.lastIndexOf(QLatin1Char('/'));
    if (slashIdx >= 0) {
        base = base.mid(slashIdx + 1);
    }
    QString cleaned;
    cleaned.reserve(base.size());
    for (const QChar ch : base) {
        const ushort code = ch.unicode();
        if (code < 0x20 || code == 0x7F || ch == QLatin1Char(':') || ch == QLatin1Char('*') ||
            ch == QLatin1Char('?') || ch == QLatin1Char('"') || ch == QLatin1Char('<') ||
            ch == QLatin1Char('>') || ch == QLatin1Char('|')) {
            continue;
        }
        cleaned.append(ch);
    }
    // Strip leading dots & whitespace, AND repeatedly strip trailing dots & whitespace
    // so Windows cannot collapse "evil.exe. ." back into "evil.exe".
    while (!cleaned.isEmpty() && (cleaned.startsWith(QLatin1Char('.')) || cleaned.front().isSpace())) {
        cleaned.remove(0, 1);
    }
    while (!cleaned.isEmpty() && (cleaned.endsWith(QLatin1Char('.')) || cleaned.back().isSpace())) {
        cleaned.chop(1);
    }
    if (cleaned.isEmpty() || cleaned == QLatin1String(".") || cleaned == QLatin1String("..")) {
        return QStringLiteral("shared-file");
    }
    // Neutralize Windows reserved DOS device names (CON, PRN, AUX, NUL, COM1-9, LPT1-9).
    static const QSet<QString> kWinReserved = {
        QStringLiteral("CON"),  QStringLiteral("PRN"),  QStringLiteral("AUX"),  QStringLiteral("NUL"),
        QStringLiteral("COM1"), QStringLiteral("COM2"), QStringLiteral("COM3"), QStringLiteral("COM4"),
        QStringLiteral("COM5"), QStringLiteral("COM6"), QStringLiteral("COM7"), QStringLiteral("COM8"),
        QStringLiteral("COM9"), QStringLiteral("LPT1"), QStringLiteral("LPT2"), QStringLiteral("LPT3"),
        QStringLiteral("LPT4"), QStringLiteral("LPT5"), QStringLiteral("LPT6"), QStringLiteral("LPT7"),
        QStringLiteral("LPT8"), QStringLiteral("LPT9"),
    };
    const QString stem = cleaned.section(QLatin1Char('.'), 0, 0).trimmed().toUpper();
    if (kWinReserved.contains(stem)) {
        cleaned.prepend(QLatin1Char('_'));
    }
    if (cleaned.size() > 180) {
        const QFileInfo fi(cleaned);
        const QString ext = fi.suffix();
        if (!ext.isEmpty() && ext.size() <= 16) {
            cleaned = cleaned.left(180 - ext.size() - 1) + QLatin1Char('.') + ext;
        } else {
            cleaned = cleaned.left(180);
        }
        while (!cleaned.isEmpty() && (cleaned.endsWith(QLatin1Char('.')) || cleaned.back().isSpace())) {
            cleaned.chop(1);
        }
    }
    return cleaned.isEmpty() ? QStringLiteral("shared-file") : cleaned;
}

bool AlkemioController::isSafeToDirectOpenFilename(const QString &filename) {
    // Strict allowlist of passive document, media, and archive types safe for direct OS launch.
    // Explicitly excludes active/script/macro/container/shortcut types (svg, html, docm, xlsm,
    // pptm, msc, chm, iso, img, vhd, msix, appx, exe, bat, cmd, ps1, sh, js, lnk, desktop, etc.).
    static const QSet<QString> kSafeExts = {
        // Passive raster images (no SVG)
        QStringLiteral("png"),  QStringLiteral("jpg"),  QStringLiteral("jpeg"),
        QStringLiteral("gif"),  QStringLiteral("webp"), QStringLiteral("bmp"),
        QStringLiteral("heic"), QStringLiteral("avif"), QStringLiteral("tiff"),
        QStringLiteral("tif"),
        // Audio & video
        QStringLiteral("mp3"),  QStringLiteral("m4a"),  QStringLiteral("ogg"),
        QStringLiteral("opus"), QStringLiteral("wav"),  QStringLiteral("flac"),
        QStringLiteral("aac"),  QStringLiteral("mp4"),  QStringLiteral("mov"),
        QStringLiteral("webm"), QStringLiteral("mkv"),  QStringLiteral("m4v"),
        // Passive documents & plain data (no macro-enabled Office, no HTML/CHM)
        QStringLiteral("pdf"),  QStringLiteral("txt"),  QStringLiteral("md"),
        QStringLiteral("csv"),  QStringLiteral("tsv"),  QStringLiteral("json"),
        QStringLiteral("yaml"), QStringLiteral("yml"),  QStringLiteral("rtf"),
        QStringLiteral("odt"),  QStringLiteral("ods"),  QStringLiteral("odp"),
        QStringLiteral("docx"), QStringLiteral("xlsx"), QStringLiteral("pptx"),
        QStringLiteral("epub"),
        // Passive archives (no ISO/IMG/VHD/DMG/MSIX/APPX)
        QStringLiteral("zip"),  QStringLiteral("tar"),  QStringLiteral("gz"),
        QStringLiteral("bz2"),  QStringLiteral("xz"),   QStringLiteral("7z"),
    };
    const QString sanitized = sanitizeSharedFilename(filename);
    const QString ext = QFileInfo(sanitized).suffix().toLower();
    return !ext.isEmpty() && kSafeExts.contains(ext);
}

QString AlkemioController::stageSharedFileForOpen(const QString &cachedPath,
                                                  const QString &filename,
                                                  bool *outSafeToDirectOpen) {
    const QString sanitized = sanitizeSharedFilename(
        filename.isEmpty() ? QFileInfo(cachedPath).fileName() : filename);
    const QFileInfo srcInfo(cachedPath);
    const bool safeToOpen = isSafeToDirectOpenFilename(sanitized) && !srcInfo.isExecutable();
    if (outSafeToDirectOpen) {
        *outSafeToDirectOpen = safeToOpen;
    }

    // Stage into a per-user private cache directory with a unique per-open UUID subfolder
    // (avoids world-shared /tmp symlink races, same-name collisions, and Windows file-lock conflicts).
    QString cacheBase = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (cacheBase.isEmpty()) {
        cacheBase = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    }
    const QString sharedRoot = QDir(cacheBase).filePath(QStringLiteral("shared-open"));
    QDir().mkpath(sharedRoot);
    QFile::setPermissions(sharedRoot, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);

    const QString uniqueDir = QDir(sharedRoot).filePath(QUuid::createUuid().toString(QUuid::WithoutBraces));
    if (!QDir().mkpath(uniqueDir)) {
        return QString();
    }
    QFile::setPermissions(uniqueDir, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);

    const QString stagedPath = QDir(uniqueDir).filePath(sanitized);
    if (!QFile::copy(cachedPath, stagedPath)) {
        return QString();
    }
    // Never preserve executable bits on staged untrusted files.
    QFile::setPermissions(stagedPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner);

#ifdef Q_OS_WIN
    // Apply Windows Mark-of-the-Web (Internet ZoneId=3) so SmartScreen & Office Protected View apply.
    QFile motw(stagedPath + QStringLiteral(":Zone.Identifier"));
    if (motw.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        motw.write("[ZoneTransfer]\r\nZoneId=3\r\n");
        motw.close();
    }
#endif
    return stagedPath;
}

void AlkemioController::openSharedFile(const QString &mxcUri, const QString &filename) {
    if (!m_backend || mxcUri.isEmpty()) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->fetchMediaPath(mxcUri, [self, sessionGen, filename](BackendResult<QString> result) {
        if (!self || sessionGen != self->m_sessionGen) {
            return;
        }
        if (!result.isOk() || result.value->isEmpty()) {
            self->showErrorToast(result.isOk()
                                     ? BackendError{ErrorKind::NotFound, QStringLiteral("file not found"), 0}
                                     : *result.error);
            return;
        }
        const QString cachedPath = *result.value;
        // Stage copy off the GUI thread on the controller-owned IO pool.
        self->m_ioPool.start([self, sessionGen, cachedPath, filename]() {
            bool safeToOpen = false;
            const QString stagedPath = stageSharedFileForOpen(cachedPath, filename, &safeToOpen);
            QMetaObject::invokeMethod(
                self,
                [self, sessionGen, stagedPath, safeToOpen]() {
                    if (!self || sessionGen != self->m_sessionGen) {
                        return;
                    }
                    if (stagedPath.isEmpty()) {
                        self->showToastInternal(QStringLiteral("Couldn't open that file."));
                        return;
                    }
                    if (!safeToOpen) {
                        self->showToastInternal(
                            QStringLiteral("For your safety, Alkemio opened the folder instead of running this file."));
                        QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(stagedPath).absolutePath()));
                        return;
                    }
                    QDesktopServices::openUrl(QUrl::fromLocalFile(stagedPath));
                },
                Qt::QueuedConnection);
        });
    });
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
