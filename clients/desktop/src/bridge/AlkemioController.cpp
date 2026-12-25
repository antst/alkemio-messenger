#include "bridge/AlkemioController.h"
#include "bridge/RustCoreHelpers.h"
#include "bridge/UserFacingError.h"

#include <QClipboard>
#include <QDateTime>
#include <QDebug>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileDialog>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImageReader>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMimeDatabase>
#include <QPointer>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QUuid>
#include <QWindow>

namespace alkemio::bridge {

namespace {
bool isValidHttpUrl(const QString &rawUrl) {
    const QUrl parsed(rawUrl.trimmed());
    return parsed.isValid() &&
           (parsed.scheme() == QLatin1String("https") || parsed.scheme() == QLatin1String("http")) &&
           !parsed.host().isEmpty();
}

bool needsCallParticipantNameResolution(const QString &rawName,
                                        const QString &participantId,
                                        const QString &actorKey) {
    const QString trimmed = rawName.trimmed();
    if (trimmed.isEmpty()) {
        return true;
    }
    if (trimmed.compare(QLatin1String("Unknown person"), Qt::CaseInsensitive) == 0) {
        return true;
    }
    if (!participantId.isEmpty() && trimmed.compare(participantId.trimmed(), Qt::CaseInsensitive) == 0) {
        return true;
    }
    if (!actorKey.isEmpty() && trimmed.compare(actorKey, Qt::CaseInsensitive) == 0) {
        return true;
    }
    if (trimmed.startsWith(QLatin1Char('@'))) {
        return true;
    }
    if (!QUuid::fromString(trimmed).isNull()) {
        return true;
    }
    const QString extracted = AlkemioController::extractActorIdFromCallIdentity(trimmed);
    if (!extracted.isEmpty() && !QUuid::fromString(extracted).isNull()) {
        return true;
    }
    return false;
}
} // namespace

AlkemioController::AlkemioController(std::unique_ptr<AlkemioBackend> backend,
                                     std::unique_ptr<alkemio::platform::PlatformShim> platform,
                                     QObject *parent)
    : QObject(parent),
      m_backend(std::move(backend)),
      m_platform(std::move(platform)) {
    m_ioPool.setMaxThreadCount(2);
    // Defer loading QSettings until caller configures `setPersistLayoutEnabled(...)` so
    // `--demo` / Visual QA runs never read host user settings.
    // Prune ONLY previous-session staged open-file subfolders strictly older than app startup
    // so an immediate post-launch openSharedFile can never race with startup cleanup.
    const std::int64_t startupCutoffMs = QDateTime::currentMSecsSinceEpoch();
    m_ioPool.start([startupCutoffMs]() { pruneSharedOpenStagingDir(startupCutoffMs); });

    const auto detectedCaps = m_screenCapture.capabilities();
    m_callSession.capabilities = ScreenShareCapabilitiesDto{
        .canEnumerateDisplays = detectedCaps.canEnumerateDisplays,
        .canEnumerateWindows = detectedCaps.canEnumerateWindows,
        .canCaptureSystemAudio = detectedCaps.supportsSystemAudio,
        .canToggleCursor = true,
        .usesSystemPickerPortal = detectedCaps.usesSystemPickerPortal,
    };
    m_screenShareSources = m_backend ? m_backend->screenShareSources() : QVector<ScreenShareSourceDto>{};

    connect(&m_screenCapture, &alkemio::platform::ScreenCaptureShim::portalStreamReady, this,
            [this](int pipeWireFd, quint32 nodeId, const QString &sourceLabel) {
                if (!m_callSession.active) {
                    m_screenCapture.stopCapture();
                    return;
                }
                const int fps = RustCoreHelpers::screenShareTargetFps(m_callSession.shareOptions.optimization);
                if (m_backend && !m_backend->isSimulatedCallsBackend()) {
                    AlkemioBackend *backendRaw = m_backend.get();
                    alkemio::calls::CallVideoHub *hubRaw = &m_callVideoHub;
                    const bool started = m_screenCapture.startPipeWireCapture(
                        pipeWireFd, nodeId, fps,
                        [this, backendRaw, hubRaw](int w, int h, int stride, const std::uint8_t *rgba, std::size_t len) {
                            const QString localId = localCallParticipantIdThreadSafe();
                            if (!localId.isEmpty()) {
                                hubRaw->pushRgbaFrame(localId, true, w, h, stride, rgba, len, /*isBgra=*/false);
                            }
                            backendRaw->pushCallScreenFrameRgba(w, h, stride, rgba, len);
                        });
                    if (!started) {
                        m_screenCapture.stopCapture();
                        setScreenShareError(QStringLiteral("Screen sharing on Wayland requires PipeWire support."));
                        showToastInternal(QStringLiteral("Screen sharing on Wayland requires PipeWire support."));
                        return;
                    }
                    m_backend->startCallMediaScreenShare(1920, 1080, fps, [](BackendResult<Unit>) {});
                }
                m_callSession.isScreenSharing = true;
                m_callSession.sharingSourceTitle = sourceLabel.isEmpty() ? QStringLiteral("Shared screen") : sourceLabel;
                m_callSession.errorMessage.clear();
                m_callSession.layoutMode = CallLayoutMode::ShareFocus;
                for (auto &p : m_callSession.participants) {
                    if (p.isLocal) {
                        p.hasScreenShare = true;
                    }
                }
                emit callStateChanged();
            });
    connect(&m_screenCapture, &alkemio::platform::ScreenCaptureShim::captureFailed, this,
            [this](const QString &userMessage) {
                setScreenShareError(userMessage);
                showToastInternal(userMessage);
            });
    connect(&m_screenCapture, &alkemio::platform::ScreenCaptureShim::portalCancelled, this, [this]() {
        m_callSession.errorMessage.clear();
        emit callStateChanged();
    });

    m_videoPollTimer.setInterval(33); // ~30 fps bounded off-GUI frame drain during live calls
    connect(&m_videoPollTimer, &QTimer::timeout, this, &AlkemioController::pumpLiveCallVideoFrames);

    // Only forward WebRTC audio GUIDs (never Qt base64 IDs) and never restart camera on audio changes.
    connect(&m_mediaDevices, &alkemio::platform::MediaDeviceManager::selectedAudioDevicesChanged, this, [this]() {
        if (!m_callSession.active || !m_backend || m_backend->isSimulatedCallsBackend() ||
            !m_callMediaConnected || !m_mediaDevices.usingExternalAudioDevices()) {
            return;
        }
        const QString inId = m_mediaDevices.effectiveAudioInputId();
        if (!inId.isEmpty()) {
            m_backend->setCallMediaAudioInput(inId, [](BackendResult<Unit>) {});
        }
        const QString outId = m_mediaDevices.effectiveAudioOutputId();
        if (!outId.isEmpty()) {
            m_backend->setCallMediaAudioOutput(outId, [](BackendResult<Unit>) {});
        }
    });
    connect(&m_mediaDevices, &alkemio::platform::MediaDeviceManager::osAudioDevicesChanged, this, [this]() {
        if (!m_callSession.active || !m_backend || m_backend->isSimulatedCallsBackend() ||
            !m_callMediaConnected) {
            return;
        }
        const quint64 callGen = m_callGen;
        QPointer<AlkemioController> self(this);
        m_backend->listCallMediaAudioDevices(
            [self, callGen](BackendResult<CallAudioDevicesDto> devRes) {
                if (!self || callGen != self->m_callGen || !devRes.isOk()) {
                    return;
                }
                self->m_mediaDevices.applyExternalAudioDevices(
                    devRes.value->inputs, devRes.value->outputs);
            });
    });
    connect(&m_mediaDevices, &alkemio::platform::MediaDeviceManager::selectedVideoDeviceChanged, this, [this]() {
        if (m_localCamera.isActive()) {
            m_localCamera.switchDevice(m_mediaDevices.effectiveVideoInputId());
        }
    });
    m_callElapsedTimer.setInterval(1000);
    connect(&m_callElapsedTimer, &QTimer::timeout, this, [this]() {
        if (m_callSession.active) {
            ++m_callSession.elapsedSecs;
            emit callElapsedChanged();
        }
    });

    m_topReactionEmojis = m_backend
        ? m_backend->topReactionEmojis(6)
        : QStringList{QStringLiteral("\U0001F44D"), QStringLiteral("\u2764\uFE0F"),
                      QStringLiteral("\U0001F602"), QStringLiteral("\U0001F389"),
                      QStringLiteral("\U0001F440"), QStringLiteral("\U0001F525")};
    m_toastTimer.setSingleShot(true);
    m_toastTimer.setInterval(5000);
    connect(&m_toastTimer, &QTimer::timeout, this, &AlkemioController::dismissToast);

    // ADR-0016: 1-second cancellable dwell timer marks an unread notification read only
    // if the user stays on it inside Activity for the full dwell window.
    m_activityDwellTimer.setSingleShot(true);
    m_activityDwellTimer.setInterval(1000);
    connect(&m_activityDwellTimer, &QTimer::timeout, this, [this]() {
        if (m_activeNavSection != QLatin1String("notifications") ||
            (m_callSession.active && m_callSession.surfaceMode == CallSurfaceMode::Stage) ||
            m_selectedNotificationId.isEmpty() ||
            m_selectedNotificationId != m_dwellNotificationId) {
            m_dwellNotificationId.clear();
            return;
        }
        const QString id = m_dwellNotificationId;
        m_dwellNotificationId.clear();
        const auto item = m_notifications.notificationById(id);
        if (item && !item->isRead) {
            markNotificationRead(id);
        }
    });
    connect(&m_spaceDiscussionTimeline, &TimelineModel::countChanged, this, [this]() {
        if (!m_dockedMemoDiscussionRoomId.isEmpty() &&
            m_spaceDiscussionRoomId == m_dockedMemoDiscussionRoomId) {
            emit dockedMemoChanged();
        }
    });
    connect(&m_notifications, &NotificationFeedModel::briefingChanged, this, [this]() {
        emit selectedNotificationChanged();
        emit activityBadgeChanged();
        if (!m_activeSpaceLensId.isEmpty()) {
            rebuildSpaceNeedsYouAndWorkingList();
            emit spacePostsChanged();
        }
    });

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
                    for (const auto &r : rooms) {
                        if (r.unreadCount == 0 && !r.isMarkedUnread) {
                            m_lastMarkedReadEventByRoom.remove(r.id);
                        }
                    }
                    m_rooms.setRooms(rooms);
                    refreshFoldersAndBadges();
                    if (m_selectedRoomId.isEmpty() && m_rooms.rowCount() > 0) {
                        selectRoom(m_rooms.roomIdAt(0));
                    } else {
                        emit selectedRoomChanged();
                        maybeMarkActiveRoomRead();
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
                        if (!m_activeThreadMessageId.isEmpty()) {
                            m_threadReplies.setItems(
                                m_backend->cachedThreadReplies(roomId, m_activeThreadMessageId));
                            m_activeThreadRoot = m_timeline.messageInfo(m_activeThreadMessageId);
                            emit activeThreadChanged();
                            maybeMarkOpenThreadRead();
                        }
                        if (m_inspectorMode == QLatin1String("info")) {
                            refreshSharedContentCounts();
                        }
                        maybeMarkActiveRoomRead();
                    }
                    if (m_callSession.active && roomId == m_callSession.roomId) {
                        refreshCallTimeline(/*fetchHistoryIfEmpty=*/false);
                    }
                    if (!m_spaceUpdatesRoomId.isEmpty() && roomId == m_spaceUpdatesRoomId &&
                        m_spaceUpdatesSlotActive) {
                        m_spaceUpdatesTimeline.setItems(m_backend->cachedTimeline(roomId));
                    }
                    if (m_spaceDiscussionVisible && !m_spaceDiscussionRoomId.isEmpty() &&
                        roomId == m_spaceDiscussionRoomId && !m_spaceDiscussionShowingContextSlice) {
                        m_spaceDiscussionTimeline.setItems(m_backend->cachedTimeline(roomId));
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::membersUpdated, this,
                [this](const QString &roomId) {
                    if (roomId == m_selectedRoomId) {
                        m_members.setMembers(m_backend->cachedMembers(roomId));
                        emit selectedRoomChanged();
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::presenceUpdated, this,
                [this]() { refreshCachedActorPresence(); });
        connect(m_backend.get(), &AlkemioBackend::documentChanged, this,
                [this](const QString &sessionId, bool refreshAll) {
                    for (auto *docCtrl : std::as_const(m_documentControllers)) {
                        if (docCtrl) {
                            docCtrl->handleDocumentEvent(sessionId, refreshAll);
                        }
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::spaceLiveEventReceived, this,
                [this](const QString &eventJson, bool refreshAll) {
                    handleSpaceLiveEvent(eventJson, refreshAll);
                });
        m_spaceLiveUpdatedTimer.setSingleShot(true);
        m_spaceLiveUpdatedTimer.setInterval(4000);
        connect(&m_spaceLiveUpdatedTimer, &QTimer::timeout, this, [this]() {
            if (m_spaceLiveUpdatedVisible) {
                m_spaceLiveUpdatedVisible = false;
                emit spaceLiveUpdatedChanged();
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
                        ++m_threadOpenGen;
                        m_markReadInFlightByRoom.clear();
                        m_lastMarkedReadEventByRoom.clear();
                        m_lastMarkedThreadReadByKey.clear();
                        m_threadReadInFlightByKey.clear();
                        m_actorPresenceById.clear();
                        m_members.updatePresence({});
                        m_timeline.updateSenderPresence({});
                        m_callTimeline.updateSenderPresence({});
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
                        ++m_threadOpenGen;
                        m_markReadInFlightByRoom.clear();
                        m_lastMarkedReadEventByRoom.clear();
                        m_lastMarkedThreadReadByKey.clear();
                        m_threadReadInFlightByKey.clear();
                        m_actorPresenceById.clear();
                        m_members.updatePresence({});
                        m_timeline.updateSenderPresence({});
                        m_callTimeline.updateSenderPresence({});
                        if (!m_timelineAtBottom) {
                            m_timelineAtBottom = true;
                            emit timelineAtBottomChanged();
                        }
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
                        closeAllDocumentWindows();
                        resetSpacesState();
                        m_sharedContentTab.clear();
                        m_sharedContent.clear();
                        m_activeThreadMessageId.clear();
                        m_activeThreadRoot.clear();
                        m_threadReplies.setItems({});
                        if (m_callSession.active) {
                            leaveCall();
                        } else {
                            m_activeCallUndocked = false;
                            m_callChatVisible = false;
                            m_callChatUnreadCount = 0;
                            m_lastSeenCallChatMessageId.clear();
                            m_callTimeline.setItems({});
                            m_activeScreenSharePresenterId.clear();
                            m_hasPreShareCallLayout = false;
                            m_preShareCallLayout = CallLayoutMode::Grid;
                        }
                        // Clear local incoming call UI on sign-out WITHOUT sending m.call.decline to the caller.
                        m_incomingCallEnded = false;
                        if (m_incomingCall.active) {
                            m_incomingCall = IncomingCallDto{};
                            emit incomingCallChanged();
                        }
                        // Prune staged shared-open files on sign-out so previous-account files never linger.
                        m_ioPool.start([]() { pruneSharedOpenStagingDir(); });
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
                        m_folders.setFolders({});
                        const bool folderChanged = (m_selectedFolderId != QLatin1String("all"));
                        m_selectedFolderId = QStringLiteral("all");
                        m_rooms.setFilter(m_selectedFolderId);
                        if (m_persistLayout) {
                            // Re-arm persisted folder restore for the next sign-in without overwriting QSettings.
                            loadLayoutSettings();
                        } else {
                            m_pendingRestoredFolderId.clear();
                        }
                        m_timeline.setItems({});
                        m_members.setMembers({});
                        m_activityDwellTimer.stop();
                        m_dwellNotificationId.clear();
                        const bool notifSelectionCleared = !m_selectedNotificationId.isEmpty();
                        m_selectedNotificationId.clear();
                        m_activityQueueSnapshotIds.clear();
                        m_notifications.clear();
                        // WP-M7-2: Clear Spaces Phase 2 state & live subscription context on sign-out!
                        m_spaceDrafts.clear();
                        m_postComposerOpen = false;
                        m_postComposerDraft.clear();
                        m_postComposerIsEdit = false;
                        m_postComposerEditPostId.clear();
                        m_postComposerPublishing = false;
                        m_postComposerError.clear();
                        m_postComposerDraftSaved = false;
                        m_watchedRoomIds.clear();
                        m_spaceSearchOpen = false;
                        m_spaceSearchQuery.clear();
                        m_spaceSearchBuckets.clear();
                        m_spaceSearchCursors.clear();
                        m_spaceSearchLoading = false;
                        m_spaceSearchHasMore = false;
                        m_spaceSearchHasSearched = false;
                        m_spaceSearchError.clear();
                        m_spaceSearchSnapTerms.clear();
                        m_spaceSearchSnapScopeId.clear();
                        m_spaceSearchSnapStageId.clear();
                        m_spaceSearchSnapCategory.clear();
                        ++m_spaceSearchGen;
                        m_spaceApplyDialogOpen = false;
                        m_spaceApplySpaceId.clear();
                        m_spaceApplySpaceName.clear();
                        m_spaceApplyForm.clear();
                        m_spaceApplySubmitting = false;
                        m_spaceApplyError.clear();
                        m_forumAvailable = false;
                        m_forumActive = false;
                        m_forumId.clear();
                        m_forumCategories.clear();
                        m_activeForumCategoryId.clear();
                        m_savedSpacePostIdBeforeForum.clear();
                        m_savedSpacePostDetailBeforeForum.clear();
                        m_savedSpaceReviewModeBeforeForum = false;
                        m_savedSpaceResponseIdBeforeForum.clear();
                        m_savedSpaceResponseDetailBeforeForum.clear();
                        m_savedSpacePostResponsesBeforeForum.clear();
                        m_spaceLiveUpdatedTimer.stop();
                        m_spaceLiveUpdatedVisible = false;
                        m_lastLiveSpaceId.clear();
                        m_lastLivePostId.clear();
                        m_lastLiveForumId.clear();
                        if (m_backend) {
                            m_backend->setLiveContext(QString(), QString(), QString(), [](BackendResult<Unit>) {});
                        }
                        emit spaceDraftsChanged();
                        emit postComposerChanged();
                        emit watchedRoomsChanged();
                        emit spaceSearchChanged();
                        emit spaceApplyChanged();
                        emit forumChanged();
                        emit spaceLiveUpdatedChanged();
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
                        if (notifSelectionCleared) {
                            emit selectedNotificationChanged();
                        }
                        if (folderChanged) {
                            emit selectedFolderChanged();
                        }
                        emit selectedContactProfileChanged();
                        emit myProfileChanged();
                        emit accountPrivacyChanged();
                        emit sharedContentCountsChanged();
                        emit sharedContentTabChanged();
                        emit activeThreadChanged();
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
        connect(m_backend.get(), &AlkemioBackend::callStateChanged, this,
                [this](const QString &roomId, bool callActive) {
                    if (m_incomingCall.active && m_incomingCall.roomId == roomId) {
                        m_incomingCallEnded = !callActive;
                    }
                    refreshRoomsAndSelection();
                });
        connect(m_backend.get(), &AlkemioBackend::incomingCallReceived, this,
                [this](const IncomingCallDto &incoming) {
                    if (m_callSession.active && m_callSession.roomId == incoming.roomId) {
                        return;
                    }
                    m_incomingCall = incoming;
                    m_incomingCall.active = true;
                    m_incomingCallEnded = false;
                    emit incomingCallChanged();
                    if (m_platform && m_platform->notifier && m_preferences.notificationsEnabled &&
                        m_preferences.notificationScope != NotificationScope::Nothing) {
                        m_platform->notifier->showNotification(
                            incoming.roomId,
                            incoming.roomTitle,
                            QStringLiteral("%1 is calling\u2026").arg(incoming.callerName),
                            m_preferences.playSound && !m_callSession.active);
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::callDeclinedReceived, this,
                [this](const QString &roomId, const QString &callId, const QString &declinerId) {
                    if (m_incomingCall.active && m_incomingCall.roomId == roomId &&
                        !m_incomingCall.callerId.isEmpty() &&
                        extractActorIdFromCallIdentity(declinerId) ==
                            extractActorIdFromCallIdentity(m_incomingCall.callerId)) {
                        m_incomingCallEnded = true;
                    }
                    if (!m_callSession.active || m_callSession.roomId != roomId) {
                        return;
                    }
                    if (!callId.isEmpty() && !m_callSession.callId.isEmpty() && callId != m_callSession.callId) {
                        return;
                    }
                    const auto room = m_rooms.roomById(roomId);
                    const bool isDirect = room && room->kind == RoomKind::Direct;
                    int remoteCount = 0;
                    for (const auto &p : m_callSession.participants) {
                        if (!p.isLocal) {
                            ++remoteCount;
                        }
                    }
                    if (isDirect && remoteCount == 0) {
                        showToastInternal(QStringLiteral("Call declined"));
                        leaveCall();
                    }
                });
        connect(m_backend.get(), &AlkemioBackend::callMediaChanged, this, [this]() {
            if (!m_callSession.active || !m_backend || m_backend->isSimulatedCallsBackend()) {
                return;
            }
            syncLiveCallSnapshot();
            pumpLiveCallVideoFrames();
        });
    }
}

AlkemioController::~AlkemioController() {
    ++m_sessionGen;
    ++m_avatarUploadGen;
    ++m_callGen;
    m_spaceLiveUpdatedTimer.stop();
    if (m_backend) {
        m_backend->setLiveContext(QString(), QString(), QString(), [](BackendResult<Unit>) {});
    }
    releaseAllRoomInterests();
    closeAllDocumentWindows();
    m_videoPollTimer.stop();
    m_localCamera.stop();
    m_localCamera.waitForWorkers();
    m_screenCapture.stopCapture();
    m_screenCapture.waitForWorkers();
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
    QString normalized = QStringLiteral("chats");
    if (section == QLatin1String("notifications")) {
        normalized = QStringLiteral("notifications");
    } else if (section == QLatin1String("spaces")) {
        if (!m_preferences.experimentalSpacesEnabled) {
            return;
        }
        normalized = QStringLiteral("spaces");
    }
    if (normalized == m_activeNavSection) {
        return;
    }
    const bool leavingActivity = (m_activeNavSection == QLatin1String("notifications"));
    const bool leavingSpaces = (m_activeNavSection == QLatin1String("spaces"));
    m_activeNavSection = normalized;
    if (leavingActivity) {
        // ADR-0016: Cancel pending dwell timer & clear queue snapshot when leaving Activity,
        // while preserving `m_selectedNotificationId` so returning restores the exact Activity selection.
        m_activityDwellTimer.stop();
        m_dwellNotificationId.clear();
        if (!m_activityQueueSnapshotIds.isEmpty()) {
            m_activityQueueSnapshotIds.clear();
            emit selectedNotificationChanged();
        }
    }
    if (leavingSpaces) {
        // ADR-0018 zero-bloat RoomInterest contract & docked Memo cleanup: release Space
        // Updates / Discussion leases and tear down any docked Memo when leaving Spaces!
        closeDockedMemo();
        syncSpaceUpdatesInterest();
        if (m_spaceDiscussionVisible) {
            closeSpaceDiscussion();
        }
    }
    emit activeNavSectionChanged();
    if (m_activeNavSection == QLatin1String("notifications")) {
        if (m_callSession.active && m_callSession.stageExpanded && !m_activeCallUndocked) {
            minimizeCallStage();
        }
        if (m_notifications.rowCount() == 0) {
            refreshNotificationsFeed(false);
        } else if (!m_selectedNotificationId.isEmpty() &&
                   !(m_callSession.active && m_callSession.surfaceMode == CallSurfaceMode::Stage)) {
            const auto item = m_notifications.notificationById(m_selectedNotificationId);
            if (item && !item->isRead) {
                m_dwellNotificationId = m_selectedNotificationId;
                m_activityDwellTimer.start();
            }
        }
        if (m_activityOpenPolls.isEmpty()) {
            refreshActivityOpenPolls();
        }
    } else if (m_activeNavSection == QLatin1String("spaces")) {
        if (m_callSession.active && m_callSession.stageExpanded && !m_activeCallUndocked) {
            minimizeCallStage();
        }
        if (m_mySpaces.isEmpty()) {
            loadCachedSpaces();
            refreshSpaces();
        }
        syncSpaceUpdatesInterest();
    } else if (m_activeNavSection == QLatin1String("chats")) {
        maybeMarkActiveRoomRead();
        maybeMarkOpenThreadRead();
    }
    syncSpaceLiveContext();
}

void AlkemioController::setWindowActive(bool active) {
    if (m_windowActive == active) {
        return;
    }
    m_windowActive = active;
    emit windowActiveChanged();
    if (m_windowActive) {
        maybeMarkActiveRoomRead();
        maybeMarkOpenThreadRead();
    }
}

void AlkemioController::setTimelineAtBottom(bool atBottom) {
    if (m_timelineAtBottom == atBottom) {
        return;
    }
    m_timelineAtBottom = atBottom;
    emit timelineAtBottomChanged();
    if (m_timelineAtBottom) {
        maybeMarkActiveRoomRead();
    }
}

void AlkemioController::maybeMarkActiveRoomRead() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    // FR-018b: Mark active room as read ONLY when ALL visibility invariants hold so an
    // unattended, minimized, or scrolled-up window never suppresses push/digest alerts:
    //   1. Chats section active (and not covered by full-window call stage) with a room selected
    //   2. App window is active/focused and visible
    //   3. Timeline is scrolled to the bottom
    //   4. Room actually needs marking read (unreadCount > 0 || isMarkedUnread)
    if (m_activeNavSection != QLatin1String("chats") || m_selectedRoomId.isEmpty()) {
        return;
    }
    if (m_callSession.active && m_callSession.surfaceMode == CallSurfaceMode::Stage) {
        return;
    }
    if (!m_windowActive || !m_timelineAtBottom) {
        return;
    }
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || (room->unreadCount == 0 && !room->isMarkedUnread)) {
        return;
    }

    QString latestSentId = m_timeline.latestSentMessageId();
    if (latestSentId.isEmpty()) {
        latestSentId = room->lastMessageId;
    }
    const QString dedupKey = latestSentId.isEmpty() ? QStringLiteral("__room__") : latestSentId;
    const QString targetRoomId = m_selectedRoomId;

    // Never fire concurrent markRoomRead calls for the same room, or duplicate a call for
    // the exact same latest sent message before RoomsUpdated clears unread.
    if (m_markReadInFlightByRoom.contains(targetRoomId)) {
        return;
    }
    if (m_lastMarkedReadEventByRoom.value(targetRoomId) == dedupKey) {
        return;
    }

    m_markReadInFlightByRoom.insert(targetRoomId, dedupKey);
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->markRoomRead(targetRoomId, [self, sessionGen, targetRoomId, dedupKey](BackendResult<bool> result) {
        if (!self || sessionGen != self->m_sessionGen) {
            return;
        }
        if (self->m_markReadInFlightByRoom.value(targetRoomId) == dedupKey) {
            self->m_markReadInFlightByRoom.remove(targetRoomId);
        }
        if (!result.isOk() || !*result.value) {
            // Silent skip on error or when Rust returns Ok(false) (e.g. room reset mid-flight /
            // preserved newer manual unread mark): never poison dedup or dismiss notifications.
            return;
        }
        // Only hold the dedup key while the room still appears unread before RoomsUpdated arrives.
        const auto curRoom = self->m_rooms.roomById(targetRoomId);
        if (curRoom && (curRoom->unreadCount > 0 || curRoom->isMarkedUnread)) {
            self->m_lastMarkedReadEventByRoom.insert(targetRoomId, dedupKey);
        } else {
            self->m_lastMarkedReadEventByRoom.remove(targetRoomId);
        }
        if (self->m_platform && self->m_platform->notifier) {
            self->m_platform->notifier->clearChatNotifications(targetRoomId);
        }
        self->refreshFoldersAndBadges();
        // If a newer sent message arrived while this request was in flight, flush it now.
        if (targetRoomId == self->m_selectedRoomId) {
            self->maybeMarkActiveRoomRead();
        }
    });
}

void AlkemioController::maybeMarkOpenThreadRead() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    if (!m_windowActive || m_activeNavSection != QLatin1String("chats")) {
        return;
    }
    if (m_callSession.active && m_callSession.surfaceMode == CallSurfaceMode::Stage) {
        return;
    }
    if (m_selectedRoomId.isEmpty() || m_activeThreadMessageId.isEmpty() ||
        m_inspectorMode != QLatin1String("thread")) {
        return;
    }

    const QString roomId = m_selectedRoomId;
    const QString rootId = m_activeThreadMessageId;
    const QString latestReplyId = m_threadReplies.latestSentMessageId(rootId);
    if (latestReplyId.isEmpty()) {
        return;
    }

    const QString key = roomId + QLatin1Char('|') + rootId;
    if (m_threadReadInFlightByKey.contains(key)) {
        return;
    }
    if (m_lastMarkedThreadReadByKey.value(key) == latestReplyId) {
        return;
    }

    m_threadReadInFlightByKey.insert(key);
    const std::uint64_t sessionGen = m_sessionGen;
    const std::uint64_t threadGen = m_threadOpenGen;
    QPointer<AlkemioController> self(this);
    m_backend->markRead(
        roomId,
        latestReplyId,
        /*isPrivate=*/false,
        std::optional<QString>(rootId),
        [self, sessionGen, threadGen, roomId, rootId, key, latestReplyId](BackendResult<Unit> result) {
            if (!self || sessionGen != self->m_sessionGen || threadGen != self->m_threadOpenGen) {
                return;
            }
            self->m_threadReadInFlightByKey.remove(key);
            if (!result.isOk()) {
                // Silent failure; cleared in-flight so next refresh/activation retries cleanly.
                return;
            }
            if (self->m_selectedRoomId == roomId && self->m_activeThreadMessageId == rootId) {
                self->m_lastMarkedThreadReadByKey.insert(key, latestReplyId);
                // If a newer sent reply arrived while this receipt was in flight, flush it now.
                self->maybeMarkOpenThreadRead();
            }
        });
}

void AlkemioController::setActivityDwellMsForTest(int ms) {
    m_activityDwellTimer.setInterval(qMax(1, ms));
}

QString AlkemioController::notificationTargetType(const QString &notificationId) const {
    const auto item = m_notifications.notificationById(notificationId);
    if (!item) {
        return QStringLiteral("none");
    }
    if (item->hasDocumentTarget && !item->documentId.trimmed().isEmpty()) {
        if (item->documentKind == QLatin1String("memo")) {
            return QStringLiteral("memo");
        }
        if (item->documentKind == QLatin1String("whiteboard")) {
            return QStringLiteral("whiteboard");
        }
        if (isOfficeDocKind(item->documentKind)) {
            return item->documentKind;
        }
        if (item->documentKind == QLatin1String("pdf")) {
            return QStringLiteral("pdf");
        }
    }
    const QString effectiveUrl = !item->documentUrl.trimmed().isEmpty()
                                     ? item->documentUrl.trimmed()
                                     : item->browserUrl.trimmed();
    if (!effectiveUrl.isEmpty() && m_backend) {
        const PushRouteTargetDto route = m_backend->routePushUrl(effectiveUrl, m_serverUrl);
        if (route.kind == PushRouteKind::OpenChat && !route.roomUuid.isEmpty() &&
            m_rooms.roomById(route.roomUuid).has_value()) {
            return QStringLiteral("chat");
        }
    }
    if (!effectiveUrl.isEmpty()) {
        return QStringLiteral("browser");
    }
    return QStringLiteral("none");
}

QVariantMap AlkemioController::selectedNotificationMap() const {
    const auto item = m_notifications.notificationById(m_selectedNotificationId);
    if (!item) {
        return {};
    }
    const QString effectiveUrl = !item->documentUrl.trimmed().isEmpty()
                                     ? item->documentUrl.trimmed()
                                     : item->browserUrl.trimmed();
    QString chatRoomId;
    bool hasChatTarget = false;
    if (!effectiveUrl.isEmpty() && m_backend) {
        const PushRouteTargetDto route = m_backend->routePushUrl(effectiveUrl, m_serverUrl);
        if (route.kind == PushRouteKind::OpenChat && !route.roomUuid.isEmpty() &&
            m_rooms.roomById(route.roomUuid).has_value()) {
            hasChatTarget = true;
            chatRoomId = route.roomUuid;
        }
    }
    const QString targetType = notificationTargetType(item->id);
    const bool isActionableSpaceInvitation = m_notifications.isItemActionableSpaceInvitation(*item);
    const bool isInvitation = item->hasInvitationAction;
    const bool isMention = item->kind.contains(QLatin1String("mention"), Qt::CaseInsensitive) ||
                           item->category.contains(QLatin1String("mention"), Qt::CaseInsensitive);
    const bool isSpaceUpdate = !item->hasDocumentTarget && !hasChatTarget && !isInvitation &&
                               (item->category.contains(QLatin1String("space"), Qt::CaseInsensitive) ||
                                item->kind.contains(QLatin1String("space"), Qt::CaseInsensitive) ||
                                item->kind.contains(QLatin1String("post"), Qt::CaseInsensitive) ||
                                item->kind.contains(QLatin1String("comment"), Qt::CaseInsensitive));
    const bool hasCopyableLink = isValidHttpUrl(effectiveUrl);
    const QString bucket = m_notifications.classifyBucketForItem(*item);
    const ActivityOpenTargetAction openAction = resolveActivityOpenTargetForItem(*item, false);
    auto openActionStr = [](ActivityOpenTargetAction a) -> QString {
        switch (a) {
        case ActivityOpenTargetAction::OpenDocument: return QStringLiteral("open_document");
        case ActivityOpenTargetAction::OpenChatRoom: return QStringLiteral("open_chat_room");
        case ActivityOpenTargetAction::OpenCommentDeepLink: return QStringLiteral("open_comment_deep_link");
        case ActivityOpenTargetAction::OpenSpace: return QStringLiteral("open_space");
        case ActivityOpenTargetAction::OpenBrowser: return QStringLiteral("open_browser");
        case ActivityOpenTargetAction::None: return QStringLiteral("none");
        }
        return QStringLiteral("none");
    };

    return {
        {QStringLiteral("notificationId"), item->id},
        {QStringLiteral("category"), isActionableSpaceInvitation ? QStringLiteral("Invitation") : item->category},
        {QStringLiteral("kind"), item->kind},
        {QStringLiteral("title"), item->title},
        {QStringLiteral("body"), item->body},
        {QStringLiteral("actorName"), item->actorName},
        {QStringLiteral("actorAvatarMxc"), item->actorAvatarMxc},
        {QStringLiteral("actorAvatarMonogram"), item->actorAvatarMonogram},
        {QStringLiteral("actorAvatarColorIndex"), item->actorAvatarColorIndex},
        {QStringLiteral("isRead"), item->isRead},
        {QStringLiteral("timestampText"), NotificationFeedModel::formatRelativeTimestamp(item->createdAtMs)},
        {QStringLiteral("fullTimestampText"), NotificationFeedModel::formatFullTimestamp(item->createdAtMs)},
        {QStringLiteral("browserUrl"), item->browserUrl},
        {QStringLiteral("hasDocumentTarget"), item->hasDocumentTarget},
        {QStringLiteral("documentId"), item->documentId},
        {QStringLiteral("documentKind"), item->documentKind},
        {QStringLiteral("documentTitle"), item->documentTitle},
        {QStringLiteral("documentUrl"), item->documentUrl},
        {QStringLiteral("documentDiscussionRoomId"), item->documentDiscussionRoomId},
        {QStringLiteral("targetRoomId"), item->targetRoomId},
        {QStringLiteral("targetMessageId"), item->targetMessageId},
        {QStringLiteral("targetSpaceId"), item->targetSpaceId},
        {QStringLiteral("targetSpaceName"), m_notifications.resolveSpaceName(*item)},
        {QStringLiteral("targetPostId"), item->targetPostId},
        {QStringLiteral("targetRequestId"), item->targetRequestId},
        {QStringLiteral("hasInvitationAction"), isActionableSpaceInvitation},
        {QStringLiteral("invitationRequestId"), item->invitationRequestId},
        {QStringLiteral("invitationSpaceId"), item->invitationSpaceId},
        {QStringLiteral("invitationAcceptEvent"), item->invitationAcceptEvent},
        {QStringLiteral("invitationRejectEvent"), item->invitationRejectEvent},
        {QStringLiteral("isActionableSpaceInvitation"), isActionableSpaceInvitation},
        {QStringLiteral("briefingSection"), bucket},
        {QStringLiteral("sectionBucket"), bucket},
        {QStringLiteral("effectiveUrl"), effectiveUrl},
        {QStringLiteral("hasCopyableLink"), hasCopyableLink},
        {QStringLiteral("hasChatTarget"), hasChatTarget},
        {QStringLiteral("chatRoomId"), chatRoomId},
        {QStringLiteral("targetType"), targetType},
        {QStringLiteral("isInvitation"), isInvitation},
        {QStringLiteral("isMention"), isMention},
        {QStringLiteral("isSpaceUpdate"), isSpaceUpdate},
        {QStringLiteral("openTargetAction"), openActionStr(openAction)},
    };
}

QVariantMap AlkemioController::selectedActivityPoll() const {
    if (!m_selectedNotificationId.startsWith(QLatin1String("poll:"))) {
        return {};
    }
    const QString postId = m_selectedNotificationId.mid(5).trimmed();
    if (postId.isEmpty()) {
        return {};
    }
    const QVariantMap live = m_notifications.openPollById(postId);
    if (!live.isEmpty()) {
        return live;
    }
    return m_activityPollCacheById.value(postId);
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
        {QStringLiteral("experimentalSpacesEnabled"), m_preferences.experimentalSpacesEnabled},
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
    return room.has_value() && room->kind == RoomKind::Direct && !room->isAiAssistant &&
           room->peerPresence.has_value() && *room->peerPresence == PresenceState::Online;
}

QString AlkemioController::selectedRoomPresence() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || room->kind != RoomKind::Direct || room->isAiAssistant ||
        !room->peerPresence.has_value()) {
        return {};
    }
    return presenceStateToString(*room->peerPresence);
}

QString AlkemioController::selectedRoomPresenceLabel() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || room->kind != RoomKind::Direct) {
        return {};
    }
    if (room->isAiAssistant) {
        return QStringLiteral("AI assistant");
    }
    if (!room->peerPresence.has_value()) {
        return {};
    }
    switch (*room->peerPresence) {
    case PresenceState::Online: return QStringLiteral("Online");
    case PresenceState::Unavailable: return QStringLiteral("Away");
    case PresenceState::Offline: return QStringLiteral("Offline");
    }
    return {};
}

void AlkemioController::refreshCachedActorPresence() {
    if (!m_backend || m_authState != QLatin1String("ready")) {
        return;
    }
    m_actorPresenceById = m_backend->cachedActorPresence();
    m_rooms.updatePresence(m_actorPresenceById);
    m_members.updatePresence(m_actorPresenceById);
    m_timeline.updateSenderPresence(m_actorPresenceById);
    m_callTimeline.updateSenderPresence(m_actorPresenceById);
    emit selectedRoomChanged();
}

void AlkemioController::requestActorPresenceRefresh(const QString &actorId) {
    if (!m_backend || m_authState != QLatin1String("ready") || actorId.isEmpty()) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->refreshActorPresence(
        actorId,
        [self, sessionGen, actorId](BackendResult<std::optional<PresenceState>> result) {
            if (!self || sessionGen != self->m_sessionGen || !result.isOk() || !result.value) {
                return;
            }
            if (!result.value->has_value()) {
                return;
            }
            const PresenceState next = **result.value;
            if (self->m_actorPresenceById.contains(actorId) &&
                self->m_actorPresenceById.value(actorId) == next) {
                return;
            }
            self->m_actorPresenceById.insert(actorId, next);
            self->m_rooms.updatePresence(self->m_actorPresenceById);
            self->m_members.updatePresence(self->m_actorPresenceById);
            self->m_timeline.updateSenderPresence(self->m_actorPresenceById);
            self->m_callTimeline.updateSenderPresence(self->m_actorPresenceById);
            emit self->selectedRoomChanged();
        });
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
    return room.has_value() && !room->activeCallParticipants.isEmpty();
}

QString AlkemioController::selectedRoomCallSummary() const {
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room || room->activeCallParticipants.isEmpty()) {
        return {};
    }
    if (room->activeCallParticipants.size() == 1) {
        return QStringLiteral("%1 is in a call").arg(room->activeCallParticipants.first());
    }
    return QStringLiteral("%1 and %2 are in a call")
        .arg(room->activeCallParticipants.at(0), room->activeCallParticipants.at(1));
}

bool AlkemioController::selectedRoomCanStartCall() const {
    if (!m_backend || !m_backend->supportsLiveCalls()) {
        return false;
    }
    const auto room = m_rooms.roomById(m_selectedRoomId);
    if (!room) {
        return false;
    }
    return RustCoreHelpers::canStartCallInRoom(room->kind, room->isAiAssistant);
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
    } else if (m_inspectorMode == QLatin1String("thread")) {
        maybeMarkOpenThreadRead();
    } else if (m_inspectorMode.isEmpty()) {
        closeSharedContentTab();
        ++m_threadOpenGen;
        m_lastMarkedThreadReadByKey.clear();
        m_threadReadInFlightByKey.clear();
        if (!m_activeThreadMessageId.isEmpty()) {
            m_activeThreadMessageId.clear();
            m_activeThreadRoot.clear();
            m_threadReplies.setItems({});
            emit activeThreadChanged();
        }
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

    // Clear stale contact profile, thread inspector, & shared content on room switch.
    ++m_sharedCountsGen;
    ++m_sharedContentGen;
    if (!m_sharedContentTab.isEmpty()) {
        m_sharedContentTab.clear();
        emit sharedContentTabChanged();
    }
    m_sharedContent.clear();
    ++m_threadOpenGen;
    m_lastMarkedThreadReadByKey.clear();
    m_threadReadInFlightByKey.clear();
    if (!m_activeThreadMessageId.isEmpty()) {
        m_activeThreadMessageId.clear();
        m_activeThreadRoot.clear();
        m_threadReplies.setItems({});
        emit activeThreadChanged();
        if (m_inspectorMode == QLatin1String("thread")) {
            m_inspectorMode.clear();
            emit inspectorModeChanged();
        }
    }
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
    if (!m_timelineAtBottom) {
        m_timelineAtBottom = true;
        emit timelineAtBottomChanged();
    }
    emit selectedRoomChanged();
    maybeMarkActiveRoomRead();
}

void AlkemioController::selectNextRoom(int delta) {
    setActiveNavSection(QStringLiteral("chats"));
    const int count = m_rooms.rowCount();
    if (count == 0) {
        return;
    }
    const int current = m_rooms.indexOfRoom(m_selectedRoomId);
    const int next = (current < 0) ? 0 : qBound(0, current + delta, count - 1);
    selectRoom(m_rooms.roomIdAt(next));
}

void AlkemioController::selectFolder(const QString &folderId) {
    const QString trimmed = folderId.trimmed();
    const QString target = trimmed.isEmpty() ? QStringLiteral("all") : trimmed;
    m_pendingRestoredFolderId.clear();
    if (target == m_selectedFolderId) {
        persistLastSelectedFolderId(target);
        return;
    }
    m_selectedFolderId = target;
    m_rooms.setFilter(target);
    persistLastSelectedFolderId(target);
    emit selectedFolderChanged();
}

void AlkemioController::selectFolderByIndex(int index) {
    const QString fid = m_folders.folderIdAt(index);
    if (!fid.isEmpty()) {
        setActiveNavSection(QStringLiteral("chats"));
        selectFolder(fid);
    }
}

void AlkemioController::stepFolder(int delta) {
    const int count = m_folders.rowCount();
    if (count <= 1) return;
    setActiveNavSection(QStringLiteral("chats"));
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
    setActiveNavSection(QStringLiteral("chats"));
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
    if (!room->isAiAssistant) {
        requestActorPresenceRefresh(peerId);
    }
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
    } else if (key == QLatin1String("experimentalSpacesEnabled")) {
        next.experimentalSpacesEnabled = value.toBool();
    } else {
        return;
    }

    const bool wasSpacesEnabled = m_preferences.experimentalSpacesEnabled;
    m_preferences = next;
    emit preferencesChanged();
    updateAppBadge();

    flushPendingPreferencesWrite();
    if (wasSpacesEnabled != m_preferences.experimentalSpacesEnabled) {
        applyExperimentalSpacesTransition(wasSpacesEnabled, m_preferences.experimentalSpacesEnabled);
    }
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
            if (seq == self->m_prefsWriteSeq && self->m_backend) {
                self->applyLoadedPreferences(self->m_backend->appPreferences());
            }
            return;
        }
        if (seq == self->m_prefsWriteSeq) {
            self->applyLoadedPreferences(*res.value);
            self->syncSpaceLiveContext();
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
        if (!self->m_selectedNotificationId.isEmpty() &&
            !self->m_selectedNotificationId.startsWith(QLatin1String("poll:"))) {
            if (!self->m_notifications.notificationById(self->m_selectedNotificationId).has_value()) {
                self->m_activityDwellTimer.stop();
                self->m_dwellNotificationId.clear();
                self->m_selectedNotificationId.clear();
                self->m_activityQueueSnapshotIds.clear();
            }
            emit self->selectedNotificationChanged();
        }
    });
}

void AlkemioController::selectNotification(const QString &notificationId) {
    const QString trimmed = notificationId.trimmed();
    m_activityDwellTimer.stop();
    m_dwellNotificationId.clear();

    if (trimmed.isEmpty()) {
        clearNotificationSelection();
        return;
    }

    const bool changed = (m_selectedNotificationId != trimmed);
    m_selectedNotificationId = trimmed;

    // Blocker #4: Snapshot the `Needs you` queue when opening a `Needs you` item so the 1 s dwell
    // mark-read timer NEVER collapses the queue reader mid-read; clear snapshot when selecting a
    // non-queue item (`Moved`, `Still open`, `Earlier`).
    const QStringList liveQueue = m_notifications.needsYouIds();
    const bool inExistingSnapshot = m_activityQueueSnapshotIds.contains(trimmed);
    const bool inLiveQueue = liveQueue.contains(trimmed);
    bool snapshotChanged = false;
    if (inLiveQueue && !inExistingSnapshot) {
        m_activityQueueSnapshotIds = liveQueue;
        snapshotChanged = true;
    } else if (!inLiveQueue && !inExistingSnapshot && !m_activityQueueSnapshotIds.isEmpty()) {
        m_activityQueueSnapshotIds.clear();
        snapshotChanged = true;
    }
    if (changed || snapshotChanged) {
        emit selectedNotificationChanged();
    }

    if (m_activeNavSection == QLatin1String("notifications") &&
        !m_selectedNotificationId.startsWith(QLatin1String("poll:")) &&
        !(m_callSession.active && m_callSession.surfaceMode == CallSurfaceMode::Stage)) {
        const auto item = m_notifications.notificationById(m_selectedNotificationId);
        if (item) {
            if (!item->isRead) {
                m_dwellNotificationId = m_selectedNotificationId;
                m_activityDwellTimer.start();
            } else if (!item->hasInvitationAction &&
                       RustCoreHelpers::isPersonalMentionNotification(item->kind)) {
                // Opus Polish: Opening/selecting an already-read personal mention (`Still open`)
                // persists its opened state immediately so it moves cleanly to `Earlier`.
                m_notifications.markQueueItemCompletedLocally(m_selectedNotificationId);
                if (m_backend) {
                    m_backend->markActivityItemOpened(m_selectedNotificationId, true, [](BackendResult<Unit>) {});
                }
            }
        }
    }
}

void AlkemioController::clearNotificationSelection() {
    m_activityDwellTimer.stop();
    m_dwellNotificationId.clear();
    const bool hadSelection = !m_selectedNotificationId.isEmpty();
    const bool hadSnapshot = !m_activityQueueSnapshotIds.isEmpty();
    if (!hadSelection && !hadSnapshot) {
        return;
    }
    m_selectedNotificationId.clear();
    m_activityQueueSnapshotIds.clear();
    emit selectedNotificationChanged();
}

void AlkemioController::stepNotification(int delta) {
    const int total = m_notifications.rowCount();
    if (total <= 0) {
        return;
    }
    const int current = m_notifications.visibleIndexOf(m_selectedNotificationId);
    int targetRow = 0;
    if (current < 0) {
        targetRow = (delta >= 0) ? 0 : (total - 1);
    } else {
        targetRow = qBound(0, current + delta, total - 1);
    }
    const QString nextId = m_notifications.visibleNotificationIdAt(targetRow);
    if (!nextId.isEmpty()) {
        selectNotification(nextId);
    }
}

ActivityOpenTargetAction AlkemioController::resolveActivityOpenTargetForItem(
    const AlkemioNotificationItemDto &item,
    bool forceBrowser,
    QString *outMatchedChatRoomId,
    QString *outEffectiveUrl) const {
    const QString effectiveUrl = !item.documentUrl.trimmed().isEmpty()
                                     ? item.documentUrl.trimmed()
                                     : item.browserUrl.trimmed();
    if (outEffectiveUrl) {
        *outEffectiveUrl = effectiveUrl;
    }
    const QString docKind = item.documentKind.trimmed().toLower();
    const bool hasNativeDocumentTarget =
        item.hasDocumentTarget && !item.documentId.trimmed().isEmpty() &&
        docKind != QLatin1String("other");

    QString matchedChatRoomId;
    if (!effectiveUrl.isEmpty() && m_backend) {
        const PushRouteTargetDto route = m_backend->routePushUrl(effectiveUrl, m_serverUrl);
        if (route.kind == PushRouteKind::OpenChat && !route.roomUuid.isEmpty() &&
            m_rooms.roomById(route.roomUuid).has_value()) {
            matchedChatRoomId = route.roomUuid;
        }
    }
    if (outMatchedChatRoomId) {
        *outMatchedChatRoomId = matchedChatRoomId;
    }

    ActivityOpenTargetInputDto input;
    input.hasNativeDocumentTarget = hasNativeDocumentTarget;
    input.hasMatchedChatRoom = !matchedChatRoomId.isEmpty();
    input.hasCommentDeepLink =
        !item.targetRoomId.trimmed().isEmpty() && !item.targetMessageId.trimmed().isEmpty();
    input.hasSpaceTarget = !item.targetSpaceId.trimmed().isEmpty();
    input.hasHttpUrl = isValidHttpUrl(effectiveUrl);
    input.experimentalSpacesEnabled = m_preferences.experimentalSpacesEnabled;
    input.supportsStandaloneCommentSheet = false; // Qt Comments drawer lives inside SpaceWorkCanvas.
    input.forceBrowser = forceBrowser;
    return RustCoreHelpers::resolveActivityOpenTarget(input);
}

QString AlkemioController::resolveActivityFeedTap(bool hasNativeDocumentTarget,
                                                  bool hasMatchedChatRoom,
                                                  bool hasHttpUrl,
                                                  bool forceBrowser) const {
    ActivityFeedTapInputDto input;
    input.hasNativeDocumentTarget = hasNativeDocumentTarget;
    input.hasMatchedChatRoom = hasMatchedChatRoom;
    input.hasHttpUrl = hasHttpUrl;
    input.isCompactPhone = false; // Desktop split layout
    input.forceBrowser = forceBrowser;
    switch (RustCoreHelpers::resolveActivityFeedTap(input)) {
    case ActivityFeedTapAction::SelectOrPushDetail: return QStringLiteral("select_or_push_detail");
    case ActivityFeedTapAction::OpenDocument: return QStringLiteral("open_document");
    case ActivityFeedTapAction::OpenChatRoom: return QStringLiteral("open_chat_room");
    case ActivityFeedTapAction::OpenBrowser: return QStringLiteral("open_browser");
    }
    return QStringLiteral("select_or_push_detail");
}

QString AlkemioController::resolveActivityOpenTarget(const QString &notificationId,
                                                     bool forceBrowser) const {
    const auto item = m_notifications.notificationById(notificationId.trimmed());
    if (!item) {
        return QStringLiteral("none");
    }
    switch (resolveActivityOpenTargetForItem(*item, forceBrowser)) {
    case ActivityOpenTargetAction::OpenDocument: return QStringLiteral("open_document");
    case ActivityOpenTargetAction::OpenChatRoom: return QStringLiteral("open_chat_room");
    case ActivityOpenTargetAction::OpenCommentDeepLink: return QStringLiteral("open_comment_deep_link");
    case ActivityOpenTargetAction::OpenSpace: return QStringLiteral("open_space");
    case ActivityOpenTargetAction::OpenBrowser: return QStringLiteral("open_browser");
    case ActivityOpenTargetAction::None: return QStringLiteral("none");
    }
    return QStringLiteral("none");
}

void AlkemioController::openSelectedNotification(bool forceBrowser) {
    const auto item = m_notifications.notificationById(m_selectedNotificationId);
    if (!item) {
        return;
    }
    QString matchedChatRoomId;
    QString effectiveUrl;
    const ActivityOpenTargetAction action =
        resolveActivityOpenTargetForItem(*item, forceBrowser, &matchedChatRoomId, &effectiveUrl);

    if (!item->id.isEmpty()) {
        markNotificationRead(item->id);
    }

    switch (action) {
    case ActivityOpenTargetAction::OpenDocument: {
        const QString discRoom = !item->documentDiscussionRoomId.isEmpty()
                                     ? item->documentDiscussionRoomId
                                     : item->targetRoomId;
        openDocument(item->documentId.trimmed(), item->documentKind, item->documentTitle,
                     effectiveUrl, discRoom);
        return;
    }
    case ActivityOpenTargetAction::OpenChatRoom:
        if (!matchedChatRoomId.isEmpty()) {
            setActiveNavSection(QStringLiteral("chats"));
            selectFolder(QStringLiteral("all"));
            selectRoom(matchedChatRoomId);
        }
        return;
    case ActivityOpenTargetAction::OpenCommentDeepLink:
        openCommentDeepLink(item->targetRoomId, item->targetMessageId,
                            item->targetSpaceId, item->targetPostId, item->title);
        return;
    case ActivityOpenTargetAction::OpenSpace:
        openSpaceFromNotification(item->targetSpaceId, item->targetPostId, item->id);
        return;
    case ActivityOpenTargetAction::OpenBrowser:
        if (!effectiveUrl.isEmpty()) {
            openExternalUrl(effectiveUrl);
        }
        return;
    case ActivityOpenTargetAction::None:
        return;
    }
}

void AlkemioController::openActivityGroupDiscussion(const QString &primaryItemId) {
    const QString id = primaryItemId.trimmed();
    if (id.isEmpty()) {
        return;
    }
    const auto item = m_notifications.notificationById(id);
    if (!item) {
        selectNotification(id);
        return;
    }
    QString matchedChatRoomId;
    QString effectiveUrl;
    const ActivityOpenTargetAction action =
        resolveActivityOpenTargetForItem(*item, false, &matchedChatRoomId, &effectiveUrl);

    switch (action) {
    case ActivityOpenTargetAction::OpenDocument: {
        markNotificationRead(item->id);
        const QString discRoom = !item->documentDiscussionRoomId.isEmpty()
                                     ? item->documentDiscussionRoomId
                                     : item->targetRoomId;
        openDocument(item->documentId.trimmed(), item->documentKind, item->documentTitle,
                     effectiveUrl, discRoom);
        return;
    }
    case ActivityOpenTargetAction::OpenChatRoom:
        markNotificationRead(item->id);
        if (!matchedChatRoomId.isEmpty()) {
            setActiveNavSection(QStringLiteral("chats"));
            selectFolder(QStringLiteral("all"));
            selectRoom(matchedChatRoomId);
        }
        return;
    case ActivityOpenTargetAction::OpenCommentDeepLink:
        markNotificationRead(item->id);
        openCommentDeepLink(item->targetRoomId, item->targetMessageId,
                            item->targetSpaceId, item->targetPostId, item->title);
        return;
    case ActivityOpenTargetAction::OpenSpace:
        openSpaceFromNotification(item->targetSpaceId, item->targetPostId, item->id);
        return;
    case ActivityOpenTargetAction::OpenBrowser:
    case ActivityOpenTargetAction::None:
        // When Experimental Spaces is OFF and there is no native Document/Chat target,
        // stay in-app and display the primary item in ActivityDetailPane instead of
        // jumping straight out to the external browser.
        selectNotification(id);
        return;
    }
}

void AlkemioController::openNotificationItem(const QString &notificationId,
                                             const QString &browserUrl,
                                             bool hasDocumentTarget,
                                             const QString &documentId,
                                             const QString &documentKind,
                                             const QString &documentTitle,
                                             const QString &documentUrl,
                                             bool forceBrowser) {
    if (!notificationId.isEmpty()) {
        markNotificationRead(notificationId);
    }
    const QString effectiveUrl = !documentUrl.trimmed().isEmpty() ? documentUrl.trimmed() : browserUrl.trimmed();
    if (!forceBrowser && hasDocumentTarget && !documentId.trimmed().isEmpty()) {
        const auto notif = m_notifications.notificationById(notificationId);
        const QString discRoom = (notif && !notif->documentDiscussionRoomId.isEmpty())
                                     ? notif->documentDiscussionRoomId
                                     : (notif ? notif->targetRoomId : QString());
        openDocument(documentId.trimmed(), documentKind, documentTitle, effectiveUrl, discRoom);
        return;
    }
    if (!effectiveUrl.isEmpty()) {
        if (forceBrowser) {
            openExternalUrl(effectiveUrl);
        } else {
            openLink(effectiveUrl);
        }
    }
}

void AlkemioController::markNotificationRead(const QString &notificationId) {
    const QString id = notificationId.trimmed();
    if (id.isEmpty()) {
        return;
    }
    if (m_dwellNotificationId == id) {
        m_activityDwellTimer.stop();
        m_dwellNotificationId.clear();
    }
    const auto item = m_notifications.notificationById(id);
    // WP-M7-2 + Blocker #7 (`§3.4`): Delegate personal-mention classification directly to Rust!
    // Opening/reading a personal mention clears its attention AND persists via `markActivityItemOpened`
    // (even if it was already marked read by a prior bulk `Mark all as read` while in `Still open`).
    const bool clearPersonalMentionAttention =
        item.has_value() && !item->hasInvitationAction &&
        RustCoreHelpers::isPersonalMentionNotification(item->kind);
    if (item && item->isRead) {
        if (clearPersonalMentionAttention) {
            m_notifications.markQueueItemCompletedLocally(id);
            if (m_backend) {
                m_backend->markActivityItemOpened(id, true, [](BackendResult<Unit>) {});
            }
            if (m_selectedNotificationId == id) {
                emit selectedNotificationChanged();
            }
        }
        return;
    }
    const int previousUnreadCount = m_notifications.unreadCount();
    m_notifications.markIdsReadLocally({id});
    if (clearPersonalMentionAttention) {
        m_notifications.markQueueItemCompletedLocally(id);
    }
    if (m_selectedNotificationId == id) {
        emit selectedNotificationChanged();
    }
    if (m_backend) {
        const std::uint64_t gen = m_sessionGen;
        QPointer<AlkemioController> self(this);
        m_backend->markAlkemioNotificationsRead({id}, [self, gen, id, previousUnreadCount, clearPersonalMentionAttention](BackendResult<int> res) {
            if (!self || self->m_sessionGen != gen || self->m_authState != QLatin1String("ready")) {
                return;
            }
            if (!res.isOk()) {
                self->m_notifications.markIdsUnreadLocally({id});
                if (clearPersonalMentionAttention) {
                    self->m_notifications.clearQueueItemCompletedLocally(id);
                }
                self->m_notifications.setUnreadCount(previousUnreadCount);
                if (self->m_selectedNotificationId == id) {
                    emit self->selectedNotificationChanged();
                }
                self->showErrorToast(*res.error);
                return;
            }
            // Opus Polish: Persist `markActivityItemOpened` only on confirmed read (never un-saving
            // persisted state on transient RPC failures!).
            if (clearPersonalMentionAttention && self->m_backend) {
                self->m_backend->markActivityItemOpened(id, true, [](BackendResult<Unit>) {});
            }
            self->m_notifications.setUnreadCount(*res.value);
        });
    }
}

void AlkemioController::markNotificationUnread(const QString &notificationId) {
    const QString id = notificationId.trimmed();
    if (id.isEmpty()) {
        return;
    }
    if (m_dwellNotificationId == id || m_selectedNotificationId == id) {
        m_activityDwellTimer.stop();
        m_dwellNotificationId.clear();
    }
    const auto item = m_notifications.notificationById(id);
    if (item && !item->isRead) {
        return;
    }
    const int previousUnreadCount = m_notifications.unreadCount();
    m_notifications.markIdsUnreadLocally({id});
    if (item && !item->hasInvitationAction &&
        RustCoreHelpers::isPersonalMentionNotification(item->kind)) {
        m_notifications.clearQueueItemCompletedLocally(id);
        if (m_backend) {
            m_backend->markActivityItemOpened(id, false, [](BackendResult<Unit>) {});
        }
    }
    if (m_selectedNotificationId == id) {
        emit selectedNotificationChanged();
    }
    if (m_backend) {
        const std::uint64_t gen = m_sessionGen;
        QPointer<AlkemioController> self(this);
        m_backend->markAlkemioNotificationsUnread({id}, [self, gen, id, previousUnreadCount](BackendResult<int> res) {
            if (!self || self->m_sessionGen != gen || self->m_authState != QLatin1String("ready")) {
                return;
            }
            if (!res.isOk()) {
                self->m_notifications.markIdsReadLocally({id});
                self->m_notifications.setUnreadCount(previousUnreadCount);
                if (self->m_selectedNotificationId == id) {
                    emit self->selectedNotificationChanged();
                }
                self->showErrorToast(*res.error);
                return;
            }
            self->m_notifications.setUnreadCount(*res.value);
        });
    }
}

void AlkemioController::toggleNotificationRead(const QString &notificationId) {
    const auto item = m_notifications.notificationById(notificationId.trimmed());
    if (!item) {
        return;
    }
    if (item->isRead) {
        markNotificationUnread(item->id);
    } else {
        markNotificationRead(item->id);
    }
}

void AlkemioController::toggleSelectedNotificationRead() {
    if (!m_selectedNotificationId.isEmpty()) {
        toggleNotificationRead(m_selectedNotificationId);
    }
}

void AlkemioController::copyNotificationLink(const QString &url) {
    const QString trimmed = url.trimmed();
    if (!isValidHttpUrl(trimmed)) {
        return;
    }
    if (auto *clipboard = QGuiApplication::clipboard()) {
        clipboard->setText(trimmed);
    }
    showToastInternal(QStringLiteral("Link copied"));
}

void AlkemioController::openDocument(const QString &documentId,
                                     const QString &documentKind,
                                     const QString &title,
                                     const QString &browserUrl,
                                     const QString &discussionRoomId) {
    const QString docId = documentId.trimmed();
    if (docId.isEmpty()) {
        return;
    }
    const QString kind = documentKind.trimmed().toLower();

    auto ensureAttachedDocDiscussion = [this](const QString &dId, const QString &slotPrefix,
                                              const QString &rId, const QString &docTitle) {
        const QString cleanRoom = rId.trimmed();
        if (cleanRoom.isEmpty()) {
            return;
        }
        m_documentDiscussionRoomIds.insert(dId, cleanRoom);
        if (auto *existing = m_documentDiscussionControllers.value(dId, nullptr)) {
            existing->updateRoom(cleanRoom, docTitle);
            return;
        }
        auto *disc = new DocumentDiscussionController(
            m_backend.get(), slotPrefix + dId, cleanRoom, docTitle, this);
        m_documentDiscussionControllers.insert(dId, disc);
    };

    if (kind == QLatin1String("whiteboard")) {
        ensureAttachedDocDiscussion(docId, QStringLiteral("board:"), discussionRoomId, title);
        if (m_whiteboardControllers.contains(docId)) {
            emit documentWindowRequested(docId);
            return;
        }
        auto *ctrl = new WhiteboardDocumentController(m_backend.get(), docId, title, browserUrl, this);
        connect(ctrl, &WhiteboardDocumentController::openInBrowserRequested,
                this, &AlkemioController::openExternalUrl);
        m_whiteboardControllers.insert(docId, ctrl);
        emit openDocumentIdsChanged();
        emit documentWindowRequested(docId);

        auto startOpenSession = [this, docId, ctrlPtr = QPointer<WhiteboardDocumentController>(ctrl)]() {
            if (!m_backend || !ctrlPtr || m_whiteboardControllers.value(docId) != ctrlPtr) {
                return;
            }
            QString userName = m_myProfile.value(QStringLiteral("displayName")).toString().trimmed();
            if (userName.isEmpty()) {
                userName = QStringLiteral("You");
            }
            const QString userColor = QStringLiteral("#0B7285");

            QPointer<AlkemioController> self(this);
            m_backend->documentInfo(docId, [ctrlPtr](BackendResult<DocumentInfoDto> res) {
                if (ctrlPtr && res.isOk()) {
                    ctrlPtr->applyDocumentInfo(*res.value);
                }
            });
            m_backend->openWhiteboard(
                docId, QStringLiteral("edit"), userName, userColor,
                [self, docId, ctrlPtr](BackendResult<std::shared_ptr<BoardSessionBridge>> res) {
                    if (!self || !ctrlPtr || self->m_whiteboardControllers.value(docId) != ctrlPtr) {
                        if (res.isOk() && res.value && *res.value) {
                            (void)(*res.value)->closeWindow();
                        }
                        return;
                    }
                    if (!res.isOk()) {
                        ctrlPtr->setOpenFailed(*res.error);
                        return;
                    }
                    ctrlPtr->attachSession(*res.value);
                });
        };
        connect(ctrl, &WhiteboardDocumentController::reopenRequested, this, startOpenSession);
        startOpenSession();
        return;
    }
    if (isOfficeDocKind(kind)) {
        openWopiDocument(docId, kind, title, browserUrl, discussionRoomId);
        return;
    }
    if (kind == QLatin1String("pdf")) {
        openPdfDocument(docId, title, browserUrl, discussionRoomId);
        return;
    }
    if (kind.isEmpty() || kind == QLatin1String("other")) {
        if (m_backend) {
            const std::uint64_t sessionGen = m_sessionGen;
            QPointer<AlkemioController> self(this);
            m_backend->resolveDocumentTargetJson(
                docId, [self, sessionGen, docId, title, browserUrl, discussionRoomId](BackendResult<QString> res) {
                    if (!self || self->m_sessionGen != sessionGen) {
                        return;
                    }
                    if (!res.isOk() || !res.value) {
                        if (!browserUrl.trimmed().isEmpty()) {
                            self->openExternalUrl(browserUrl);
                        }
                        return;
                    }
                    const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
                    if (!doc.isObject()) {
                        if (!browserUrl.trimmed().isEmpty()) {
                            self->openExternalUrl(browserUrl);
                        }
                        return;
                    }
                    const QJsonObject obj = doc.object();
                    const QString resolvedKind = obj.value(QStringLiteral("kind")).toString().trimmed().toLower();
                    const QString resolvedTitle = obj.value(QStringLiteral("title")).toString().trimmed();
                    const QString resolvedUrl = obj.value(QStringLiteral("url")).toString().trimmed();
                    const QString resolvedDisc = obj.value(QStringLiteral("discussion_room_id")).toString().trimmed();
                    const QString effTitle = !resolvedTitle.isEmpty() ? resolvedTitle : title;
                    const QString effUrl = !resolvedUrl.isEmpty() ? resolvedUrl : browserUrl;
                    const QString effDisc = !resolvedDisc.isEmpty() ? resolvedDisc : discussionRoomId;
                    if (resolvedKind == QLatin1String("memo") || resolvedKind == QLatin1String("whiteboard") ||
                        resolvedKind == QLatin1String("pdf") || isOfficeDocKind(resolvedKind)) {
                        self->openDocument(docId, resolvedKind, effTitle, effUrl, effDisc);
                    } else if (!effUrl.isEmpty()) {
                        self->openExternalUrl(effUrl);
                    }
                });
            return;
        }
        if (!browserUrl.trimmed().isEmpty()) {
            openExternalUrl(browserUrl);
        }
        return;
    }
    if (kind != QLatin1String("memo")) {
        if (!browserUrl.trimmed().isEmpty()) {
            openExternalUrl(browserUrl);
        }
        return;
    }
    // If this Memo is currently docked inside Spaces, close the docked pane cleanly first
    // so there are never two simultaneous live Yjs editors for the same document.
    if (m_dockedMemoId == docId) {
        closeDockedMemo();
    }
    ensureAttachedDocDiscussion(docId, QStringLiteral("memo:"), discussionRoomId, title);
    if (m_documentControllers.contains(docId)) {
        emit documentWindowRequested(docId);
        return;
    }
    auto *ctrl = new MemoDocumentController(m_backend.get(), docId, title, browserUrl, this);
    connect(ctrl, &MemoDocumentController::openInBrowserRequested, this, &AlkemioController::openExternalUrl);
    connect(ctrl, &MemoDocumentController::documentDeletedCloseRequested, this, [this, docId]() {
        closeDocumentWindow(docId);
    });
    m_documentControllers.insert(docId, ctrl);
    emit openDocumentIdsChanged();
    emit documentWindowRequested(docId);

    if (!m_backend) {
        return;
    }

    QString userName = m_myProfile.value(QStringLiteral("displayName")).toString().trimmed();
    if (userName.isEmpty()) {
        userName = QStringLiteral("You");
    }
    const QString userColor = QStringLiteral("#0B7285");

    QPointer<AlkemioController> self(this);
    QPointer<MemoDocumentController> ctrlPtr(ctrl);
    m_backend->documentInfo(docId, [ctrlPtr](BackendResult<DocumentInfoDto> res) {
        if (ctrlPtr && res.isOk()) {
            ctrlPtr->applyDocumentInfo(*res.value);
        }
    });
    m_backend->openMemo(
        docId, QStringLiteral("edit"), userName, userColor,
        [self, ctrlPtr](BackendResult<std::shared_ptr<MemoSessionBridge>> res) {
            if (!self || !ctrlPtr) {
                return;
            }
            if (!res.isOk()) {
                ctrlPtr->setOpenFailed(*res.error);
                return;
            }
            ctrlPtr->attachSession(*res.value);
        });
}

void AlkemioController::openLink(const QString &url) {
    const QString trimmed = url.trimmed();
    const QUrl parsed(trimmed);
    if (!parsed.isValid() ||
        (parsed.scheme().compare(QLatin1String("https"), Qt::CaseInsensitive) != 0 &&
         parsed.scheme().compare(QLatin1String("http"), Qt::CaseInsensitive) != 0)) {
        return;
    }
    if (!m_backend) {
        openExternalUrl(trimmed);
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->resolveAlkemioLinkJson(
        trimmed, [self, sessionGen, trimmed](BackendResult<QString> res) {
            if (!self || self->m_sessionGen != sessionGen) {
                return;
            }
            if (!res.isOk() || !res.value) {
                self->openExternalUrl(trimmed);
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
                self->openExternalUrl(trimmed);
                return;
            }
            const QJsonObject obj = doc.object();
            const QString kind = obj.value(QStringLiteral("kind")).toString().trimmed().toLower();
            if (kind == QLatin1String("chat")) {
                const QString roomId = obj.value(QStringLiteral("room_id")).toString().trimmed();
                if (!roomId.isEmpty()) {
                    self->setActiveNavSection(QStringLiteral("chats"));
                    self->selectFolder(QStringLiteral("all"));
                    self->selectRoom(roomId);
                    emit self->windowActivateRequested();
                }
                return;
            }
            if (kind == QLatin1String("document")) {
                const QJsonObject target = obj.value(QStringLiteral("target")).toObject();
                const QString docId = target.value(QStringLiteral("id")).toString().trimmed();
                const QString docKind = target.value(QStringLiteral("kind")).toString().trimmed().toLower();
                const QString docTitle = target.value(QStringLiteral("title")).toString().trimmed();
                const QString docUrl = target.value(QStringLiteral("url")).toString().trimmed();
                const QString discRoom = target.value(QStringLiteral("discussion_room_id")).toString().trimmed();
                if (!docId.isEmpty()) {
                    self->openDocument(docId, docKind, docTitle, docUrl.isEmpty() ? trimmed : docUrl, discRoom);
                } else {
                    self->openExternalUrl(docUrl.isEmpty() ? trimmed : docUrl);
                }
                return;
            }
            if (kind == QLatin1String("post")) {
                if (!self->m_preferences.experimentalSpacesEnabled) {
                    const QString extUrl = obj.value(QStringLiteral("url")).toString().trimmed();
                    self->openExternalUrl(extUrl.isEmpty() ? trimmed : extUrl);
                    return;
                }
                const QString spaceId = obj.value(QStringLiteral("space_id")).toString().trimmed();
                const QString postId = obj.value(QStringLiteral("post_id")).toString().trimmed();
                // Arm Return strip back to current section when jumping into a Space post
                if (self->m_activeNavSection == QLatin1String("notifications")) {
                    self->m_returnTarget = {
                        {QStringLiteral("title"), QStringLiteral("Activity")},
                        {QStringLiteral("navSection"), QStringLiteral("notifications")},
                        {QStringLiteral("notificationId"), self->m_selectedNotificationId},
                    };
                    emit self->returnTargetChanged();
                } else if (self->m_activeNavSection == QLatin1String("chats") && !self->m_selectedRoomId.isEmpty()) {
                    self->m_returnTarget = {
                        {QStringLiteral("title"), self->selectedRoomTitle()},
                        {QStringLiteral("navSection"), QStringLiteral("chats")},
                        {QStringLiteral("roomId"), self->m_selectedRoomId},
                    };
                    emit self->returnTargetChanged();
                }
                if (!spaceId.isEmpty()) {
                    self->activateSpaceLens(spaceId);
                } else if (self->m_activeNavSection != QLatin1String("spaces")) {
                    self->setActiveNavSection(QStringLiteral("spaces"));
                }
                if (!postId.isEmpty()) {
                    self->selectSpacePost(postId);
                }
                emit self->windowActivateRequested();
                return;
            }
            if (kind == QLatin1String("space")) {
                if (!self->m_preferences.experimentalSpacesEnabled) {
                    const QString extUrl = obj.value(QStringLiteral("url")).toString().trimmed();
                    self->openExternalUrl(extUrl.isEmpty() ? trimmed : extUrl);
                    return;
                }
                const QString spaceId = obj.value(QStringLiteral("space_id")).toString().trimmed();
                if (!spaceId.isEmpty()) {
                    self->activateSpaceLens(spaceId);
                    emit self->windowActivateRequested();
                    return;
                }
            }
            const QString extUrl = obj.value(QStringLiteral("url")).toString().trimmed();
            self->openExternalUrl(extUrl.isEmpty() ? trimmed : extUrl);
        });
}

QVariantMap AlkemioController::evaluatePollSelection(int minChoices,
                                                     int maxChoices,
                                                     bool allowsMultiple,
                                                     int selectedCount) const {
    const auto eval = RustCoreHelpers::evaluatePollSelection(
        static_cast<std::uint32_t>(qMax(0, minChoices)),
        static_cast<std::uint32_t>(qMax(0, maxChoices)),
        allowsMultiple,
        static_cast<std::uint32_t>(qMax(0, selectedCount)));
    return {
        {QStringLiteral("canSubmit"), eval.canSubmit},
        {QStringLiteral("effectiveMin"), static_cast<int>(eval.effectiveMin)},
        {QStringLiteral("effectiveMax"), static_cast<int>(eval.effectiveMax)},
        {QStringLiteral("hintKind"), eval.hintKind},
    };
}

bool AlkemioController::shouldShowPollResults(bool hasVoted,
                                              const QString &resultsVisibility,
                                              bool hasOptionCounts) const {
    return RustCoreHelpers::shouldShowPollResults(hasVoted, resultsVisibility, hasOptionCounts);
}

bool AlkemioController::shouldShowPollTotal(bool hasVoted,
                                            const QString &resultsVisibility,
                                            bool hasTotal) const {
    return RustCoreHelpers::shouldShowPollTotal(hasVoted, resultsVisibility, hasTotal);
}

QString AlkemioController::resolveDockedMemoLayout(int windowWidthLogical) const {
    return RustCoreHelpers::resolveDockedMemoLayout(windowWidthLogical);
}

QObject *AlkemioController::documentController(const QString &documentId) const {
    if (auto *memo = m_documentControllers.value(documentId, nullptr)) {
        return memo;
    }
    if (auto *board = m_whiteboardControllers.value(documentId, nullptr)) {
        return board;
    }
    if (auto *wopi = m_wopiControllers.value(documentId, nullptr)) {
        return wopi;
    }
    return m_pdfControllers.value(documentId, nullptr);
}

QString AlkemioController::documentKind(const QString &documentId) const {
    if (m_pdfControllers.contains(documentId)) {
        return QStringLiteral("pdf");
    }
    if (m_wopiControllers.contains(documentId)) {
        return QStringLiteral("wopi");
    }
    if (m_whiteboardControllers.contains(documentId)) {
        return QStringLiteral("whiteboard");
    }
    if (m_documentControllers.contains(documentId)) {
        return QStringLiteral("memo");
    }
    return {};
}

QString AlkemioController::documentDiscussionRoomId(const QString &documentId) const {
    if (auto *pdf = m_pdfControllers.value(documentId, nullptr)) {
        return pdf->discussion() ? pdf->discussion()->roomId() : QString();
    }
    if (auto *wopi = m_wopiControllers.value(documentId, nullptr)) {
        return wopi->discussionRoomId();
    }
    return m_documentDiscussionRoomIds.value(documentId);
}

QObject *AlkemioController::documentDiscussionController(const QString &documentId) const {
    if (auto *pdf = m_pdfControllers.value(documentId, nullptr)) {
        return pdf->discussion();
    }
    return m_documentDiscussionControllers.value(documentId, nullptr);
}

QStringList AlkemioController::openDocumentIds() const {
    QStringList ids = m_documentControllers.keys();
    ids.append(m_whiteboardControllers.keys());
    ids.append(m_wopiControllers.keys());
    ids.append(m_pdfControllers.keys());
    return ids;
}

bool AlkemioController::hasUnsavedOpenDocuments() const {
    for (auto *ctrl : std::as_const(m_documentControllers)) {
        if (ctrl && ctrl->hasUnsavedEdits()) {
            return true;
        }
    }
    for (auto *board : std::as_const(m_whiteboardControllers)) {
        if (board && (board->hasUnsavedEdits() || board->closingBlocked())) {
            return true;
        }
    }
    if (m_dockedMemoController &&
        (m_dockedMemoController->hasUnsavedEdits() || m_dockedMemoController->closingBlocked())) {
        return true;
    }
    return false;
}

void AlkemioController::closeDocumentWindow(const QString &documentId) {
    m_documentDiscussionRoomIds.remove(documentId);
    if (auto *disc = m_documentDiscussionControllers.take(documentId)) {
        disc->close();
        disc->deleteLater();
    }
    if (auto *ctrl = m_documentControllers.take(documentId)) {
        ctrl->drainAndClose();
        emit documentWindowClosed(documentId);
        emit openDocumentIdsChanged();
        ctrl->deleteLater();
        return;
    }
    if (auto *board = m_whiteboardControllers.take(documentId)) {
        board->drainAndClose();
        emit documentWindowClosed(documentId);
        emit openDocumentIdsChanged();
        board->deleteLater();
        return;
    }
    if (auto *wopi = m_wopiControllers.take(documentId)) {
        wopi->closeSession();
        emit documentWindowClosed(documentId);
        emit openDocumentIdsChanged();
        wopi->deleteLater();
        return;
    }
    if (auto *pdf = m_pdfControllers.take(documentId)) {
        pdf->closeSession();
        emit documentWindowClosed(documentId);
        emit openDocumentIdsChanged();
        pdf->deleteLater();
    }
}

void AlkemioController::closeAllDocumentWindows() {
    closeDockedMemo();
    const QStringList ids = openDocumentIds();
    for (const QString &id : ids) {
        closeDocumentWindow(id);
    }
}

QString AlkemioController::promptSaveDocumentFile(const QString &defaultFilename,
                                                  const QString &filter) {
    const QString docsDir = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    const QString suggested = QDir(docsDir.isEmpty() ? QDir::homePath() : docsDir).filePath(defaultFilename);
    return QFileDialog::getSaveFileName(nullptr, QStringLiteral("Export Document"), suggested, filter);
}

QString AlkemioController::promptOpenImageFile() {
    const QString picsDir = QStandardPaths::writableLocation(QStandardPaths::PicturesLocation);
    const QString startDir = picsDir.isEmpty() ? QDir::homePath() : picsDir;
    return QFileDialog::getOpenFileName(
        nullptr,
        QStringLiteral("Insert Image"),
        startDir,
        QStringLiteral("Images (*.png *.jpg *.jpeg *.webp *.gif *.svg)"));
}

void AlkemioController::markAllNotificationsRead() {
    m_activityDwellTimer.stop();
    m_dwellNotificationId.clear();
    const QStringList unreadIds = m_notifications.allUnreadIds();
    if (unreadIds.isEmpty()) {
        return;
    }
    markNotificationIdsRead(unreadIds);
}

void AlkemioController::markNotificationIdsRead(const QStringList &notificationIds) {
    QStringList ids;
    ids.reserve(notificationIds.size());
    for (const QString &raw : notificationIds) {
        const QString t = raw.trimmed();
        if (!t.isEmpty() && !ids.contains(t)) {
            ids.append(t);
        }
    }
    if (ids.isEmpty()) {
        return;
    }
    const QStringList flippedIds = m_notifications.markIdsReadLocally(ids);
    if (flippedIds.isEmpty()) {
        return;
    }
    if (flippedIds.contains(m_dwellNotificationId)) {
        m_activityDwellTimer.stop();
        m_dwellNotificationId.clear();
    }
    if (!m_selectedNotificationId.isEmpty()) {
        emit selectedNotificationChanged();
    }
    if (m_backend) {
        const std::uint64_t gen = m_sessionGen;
        QPointer<AlkemioController> self(this);
        m_backend->markAlkemioNotificationsRead(flippedIds, [self, gen, flippedIds](BackendResult<int> res) {
            if (!self || self->m_sessionGen != gen || self->m_authState != QLatin1String("ready")) {
                return;
            }
            if (!res.isOk()) {
                // Roll back ONLY the IDs that were actually flipped from unread -> read,
                // restoring the exact delta without clobbering concurrent push/read updates!
                self->m_notifications.markIdsUnreadLocally(flippedIds);
                if (!self->m_selectedNotificationId.isEmpty()) {
                    emit self->selectedNotificationChanged();
                }
                self->showErrorToast(*res.error);
                return;
            }
            self->m_notifications.setUnreadCount(*res.value);
        });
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
        openLink(target.url.isEmpty() ? rawUrl : target.url);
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
    const bool inCall = room ? !room->activeCallParticipants.isEmpty() : false;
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

void AlkemioController::applyLoadedPreferences(const AppPreferencesDto &prefs, bool runTransitions) {
    const bool wasSpacesEnabled = m_preferences.experimentalSpacesEnabled;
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
    if (runTransitions && wasSpacesEnabled != m_preferences.experimentalSpacesEnabled) {
        applyExperimentalSpacesTransition(wasSpacesEnabled, m_preferences.experimentalSpacesEnabled);
    }
}

void AlkemioController::applyExperimentalSpacesTransition(bool wasEnabled, bool nowEnabled) {
    if (wasEnabled == nowEnabled) {
        return;
    }
    if (nowEnabled) {
        if (m_authState == QLatin1String("ready")) {
            loadCachedSpaces();
            refreshSpaces();
            refreshPlatformForum();
            refreshSpaceDrafts();
            refreshActivityOpenPolls();
            syncSpaceLiveContext();
        }
        return;
    }

    // Toggled true -> false: immediately tear down Space Lens docked Memo, Space Workbench
    // Discussion, dialogs, Forum & Space live context (pop-out PDF/WOPI/Memo document windows
    // and their own Discussions remain untouched; live Activity bell WS keeps running!).
    closeDockedMemo();
    closeSpaceDiscussion();
    closePostComposer();
    closeSpaceSearch();
    closeSpaceApplyDialog();
    clearSpaceLens();
    closePlatformForum();
    if (m_activeNavSection == QLatin1String("spaces")) {
        setActiveNavSection(QStringLiteral("chats"));
    }
    syncSpaceLiveContext();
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

void AlkemioController::syncNativeWindowTheme(QObject *windowObj) {
    if (!m_platform) {
        return;
    }
    if (auto *win = qobject_cast<QWindow *>(windowObj)) {
        m_platform->applyWindowTheme(win, darkMode());
    }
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
    applyLoadedPreferences(m_backend->appPreferences(), /*runTransitions=*/false);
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
    m_actorPresenceById = m_backend->cachedActorPresence();
    if (!m_actorPresenceById.isEmpty()) {
        m_rooms.updatePresence(m_actorPresenceById);
    }
    m_members.updatePresence(m_actorPresenceById);
    m_timeline.updateSenderPresence(m_actorPresenceById);
    m_callTimeline.updateSenderPresence(m_actorPresenceById);
    refreshFoldersAndBadges();
    refreshTopReactionEmojis();
    refreshMyProfile();
    refreshAccountPrivacySettings();
    hydrateOpenedActivityItemIds();
    refreshNotificationsFeed(false);
    if (m_preferences.experimentalSpacesEnabled) {
        loadCachedSpaces();
        refreshSpaces();
        refreshActivityOpenPolls();
        refreshPlatformForum();
        refreshSpaceDrafts();
        syncSpaceLiveContext();
    } else {
        if (m_activeNavSection == QLatin1String("spaces")) {
            setActiveNavSection(QStringLiteral("chats"));
        }
        syncSpaceLiveContext();
    }
    if (m_selectedRoomId.isEmpty() && m_rooms.rowCount() > 0) {
        selectRoom(m_rooms.roomIdAt(0));
    } else {
        if (!m_selectedRoomId.isEmpty() && m_inspectorMode == QLatin1String("info")) {
            refreshSharedContentCounts();
        }
        maybeMarkActiveRoomRead();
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
            loaded.errorMsg = QStringLiteral("Please choose an image smaller than 20 MB.");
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
                    loaded.errorMsg = QStringLiteral("Please choose an image smaller than 20 MB.");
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

QString AlkemioController::sharedOpenStagingRoot() {
    QString cacheBase = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (cacheBase.isEmpty()) {
        cacheBase = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    }
    return QDir(cacheBase).filePath(QStringLiteral("shared-open"));
}

void AlkemioController::pruneSharedOpenStagingDir(std::optional<std::int64_t> olderThanMs) {
    const QString root = sharedOpenStagingRoot();
    QDir dir(root);
    if (!dir.exists()) {
        return;
    }
    if (!olderThanMs.has_value()) {
        dir.removeRecursively();
        return;
    }
    const QFileInfoList entries = dir.entryInfoList(QDir::NoDotAndDotDot | QDir::AllEntries);
    for (const QFileInfo &entry : entries) {
        if (entry.lastModified().toMSecsSinceEpoch() < *olderThanMs) {
            if (entry.isDir()) {
                QDir(entry.absoluteFilePath()).removeRecursively();
            } else {
                QFile::remove(entry.absoluteFilePath());
            }
        }
    }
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
    const QString sharedRoot = sharedOpenStagingRoot();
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
                        self->showToastInternal(QStringLiteral("Something went wrong. Try again."));
                        return;
                    }
                    if (!safeToOpen) {
                        self->showToastInternal(
                            QStringLiteral("For safety, Alkemio opened this file's folder instead of running it."));
                        QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(stagedPath).absolutePath()));
                        return;
                    }
                    QDesktopServices::openUrl(QUrl::fromLocalFile(stagedPath));
                },
                Qt::QueuedConnection);
        });
    });
}

// =========================================================================
// SLICE 6: RICH THREAD INSPECTOR
// =========================================================================

void AlkemioController::openThread(const QString &rootMessageId) {
    if (!m_backend || m_selectedRoomId.isEmpty() || rootMessageId.isEmpty()) {
        return;
    }
    const QString roomId = m_selectedRoomId;
    const std::uint64_t sessionGen = m_sessionGen;
    if (m_activeThreadMessageId != rootMessageId) {
        ++m_threadOpenGen;
        m_threadReadInFlightByKey.clear();
    }
    m_activeThreadMessageId = rootMessageId;
    m_activeThreadRoot = m_timeline.messageInfo(rootMessageId);
    m_threadReplies.setItems(m_backend->cachedThreadReplies(roomId, rootMessageId));
    emit activeThreadChanged();
    setInspectorMode(QStringLiteral("thread"));

    QPointer<AlkemioController> self(this);
    m_backend->fetchThreadReplies(
        roomId, rootMessageId, QString(), 50,
        [self, sessionGen, roomId, rootMessageId](BackendResult<QVector<TimelineItemDto>> result) {
            if (!self || sessionGen != self->m_sessionGen) {
                return;
            }
            if (!result.isOk()) {
                return;
            }
            if (self->m_selectedRoomId == roomId && self->m_activeThreadMessageId == rootMessageId) {
                auto merged = self->m_backend->cachedThreadReplies(roomId, rootMessageId);
                if (merged.isEmpty() && result.value && !result.value->isEmpty()) {
                    merged = *result.value;
                }
                self->m_threadReplies.setItems(std::move(merged));
                self->m_activeThreadRoot = self->m_timeline.messageInfo(rootMessageId);
                emit self->activeThreadChanged();
                self->maybeMarkOpenThreadRead();
            }
        });
}

void AlkemioController::closeThread() {
    ++m_threadOpenGen;
    m_lastMarkedThreadReadByKey.clear();
    m_threadReadInFlightByKey.clear();
    if (!m_activeThreadMessageId.isEmpty()) {
        m_activeThreadMessageId.clear();
        m_activeThreadRoot.clear();
        m_threadReplies.setItems({});
        emit activeThreadChanged();
    }
    if (m_inspectorMode == QLatin1String("thread")) {
        setInspectorMode(QString());
    }
}

void AlkemioController::sendThreadReply(const QString &text) {
    if (!m_backend || m_selectedRoomId.isEmpty() || m_activeThreadMessageId.isEmpty()) {
        return;
    }
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty()) {
        return;
    }
    const QString roomId = m_selectedRoomId;
    const QString rootId = m_activeThreadMessageId;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->sendThreadReply(
        roomId, rootId, trimmed,
        [self, sessionGen, roomId, rootId](BackendResult<TimelineItemDto> result) {
            if (!self || sessionGen != self->m_sessionGen) {
                return;
            }
            if (!result.isOk()) {
                self->showErrorToast(*result.error);
                return;
            }
            if (self->m_selectedRoomId == roomId && self->m_activeThreadMessageId == rootId) {
                self->m_threadReplies.setItems(self->m_backend->cachedThreadReplies(roomId, rootId));
                self->m_activeThreadRoot = self->m_timeline.messageInfo(rootId);
                emit self->activeThreadChanged();
            }
        });
}

// =========================================================================
// SLICE 6: SINGLE CALL SURFACE & CLARITY CALLS STATE MACHINE
// =========================================================================

QString AlkemioController::callSurfaceMode() const {
    switch (RustCoreHelpers::resolveCallSurface(
        m_callSession.active, m_callSession.stageExpanded && !m_activeCallUndocked)) {
    case CallSurfaceMode::Hidden: return QStringLiteral("hidden");
    case CallSurfaceMode::Stage: return QStringLiteral("stage");
    case CallSurfaceMode::MinimizedCard: return QStringLiteral("minimized");
    }
    return QStringLiteral("hidden");
}

QString AlkemioController::callLayoutMode() const {
    switch (m_callSession.layoutMode) {
    case CallLayoutMode::Grid: return QStringLiteral("grid");
    case CallLayoutMode::Speaker: return QStringLiteral("speaker");
    case CallLayoutMode::ShareFocus: return QStringLiteral("share_focus");
    }
    return QStringLiteral("grid");
}

int AlkemioController::callGridColumns() const {
    return RustCoreHelpers::computeCallGridColumns(
        static_cast<int>(m_callSession.participants.size()), m_callSession.layoutMode);
}

QString AlkemioController::callElapsedText() const {
    return RustCoreHelpers::formatCallElapsedDuration(m_callSession.elapsedSecs);
}

QVariantList AlkemioController::callParticipantsVariant() const {
    QVariantList out;
    out.reserve(m_callSession.participants.size());
    for (const auto &p : m_callSession.participants) {
        out.append(QVariantMap{
            {QStringLiteral("id"), p.id},
            {QStringLiteral("displayName"), RustCoreHelpers::normalizeCallParticipantName(p.displayName, p.isLocal)},
            {QStringLiteral("avatarMxc"), p.avatarMxc},
            {QStringLiteral("avatarMonogram"), p.avatarMonogram},
            {QStringLiteral("avatarColorIndex"), static_cast<int>(p.avatarColorIndex)},
            {QStringLiteral("isLocal"), p.isLocal},
            {QStringLiteral("isSpeaking"), p.isSpeaking},
            {QStringLiteral("isMuted"), p.isMuted},
            {QStringLiteral("hasCamera"), p.hasCamera},
            {QStringLiteral("hasScreenShare"), p.hasScreenShare},
        });
    }
    return out;
}

QVariantMap AlkemioController::screenShareCapabilitiesMap() const {
    const auto &c = m_callSession.capabilities;
    return {
        {QStringLiteral("canEnumerateDisplays"), c.canEnumerateDisplays},
        {QStringLiteral("canEnumerateWindows"), c.canEnumerateWindows},
        {QStringLiteral("canCaptureSystemAudio"), c.canCaptureSystemAudio},
        {QStringLiteral("canToggleCursor"), c.canToggleCursor},
        {QStringLiteral("usesSystemPickerPortal"), c.usesSystemPickerPortal},
        {QStringLiteral("sharpTextFps"), RustCoreHelpers::screenShareTargetFps(ScreenShareOptimization::SharpText)},
        {QStringLiteral("smoothVideoFps"), RustCoreHelpers::screenShareTargetFps(ScreenShareOptimization::SmoothVideo)},
    };
}

QVariantList AlkemioController::screenShareSourcesVariant() const {
    QVariantList out;
    out.reserve(m_screenShareSources.size());
    for (const auto &s : m_screenShareSources) {
        out.append(QVariantMap{
            {QStringLiteral("id"), s.id},
            {QStringLiteral("title"), s.title},
            {QStringLiteral("kind"), s.kind},
            {QStringLiteral("subtitle"), s.subtitle},
            {QStringLiteral("accentIndex"), s.accentIndex},
        });
    }
    return out;
}

QVariantMap AlkemioController::incomingCallMap() const {
    return {
        {QStringLiteral("active"), m_incomingCall.active},
        {QStringLiteral("roomId"), m_incomingCall.roomId},
        {QStringLiteral("roomTitle"), m_incomingCall.roomTitle},
        {QStringLiteral("callId"), m_incomingCall.callId},
        {QStringLiteral("callerName"), m_incomingCall.callerName},
        {QStringLiteral("callerAvatarMxc"), m_incomingCall.callerAvatarMxc},
        {QStringLiteral("callerMonogram"), m_incomingCall.callerMonogram},
        {QStringLiteral("callerColorIndex"), static_cast<int>(m_incomingCall.callerColorIndex)},
        {QStringLiteral("isVideo"), m_incomingCall.isVideo},
    };
}

void AlkemioController::startVoiceCall() {
    if (!selectedRoomCanStartCall()) {
        return;
    }
    joinRoomCall(m_selectedRoomId, /*withVideo=*/false);
}

void AlkemioController::startVideoCall() {
    if (!selectedRoomCanStartCall()) {
        return;
    }
    joinRoomCall(m_selectedRoomId, /*withVideo=*/true);
}

void AlkemioController::joinRoomCall(const QString &roomId, bool withVideo) {
    const bool fromIncoming = m_joiningFromIncomingCall || (m_incomingCall.active && m_incomingCall.roomId == roomId);
    const QString incomingCallId = !m_pendingIncomingCallId.isEmpty()
        ? m_pendingIncomingCallId
        : ((m_incomingCall.active && m_incomingCall.roomId == roomId) ? m_incomingCall.callId : QString());
    m_joiningFromIncomingCall = false;
    m_pendingIncomingCallId.clear();

    if (!m_backend || !m_backend->supportsLiveCalls()) {
        if (fromIncoming) {
            showToastInternal(QStringLiteral("Calls are not available right now."));
        }
        return;
    }
    const auto room = m_rooms.roomById(roomId);
    if (!room || !RustCoreHelpers::canStartCallInRoom(room->kind, room->isAiAssistant)) {
        if (fromIncoming) {
            showToastInternal(QStringLiteral("Couldn't join call: this chat is no longer available."));
        }
        return;
    }

    // If already in a call, leave Call 1 cleanly BEFORE starting Call 2 (or expand if already connected in this room).
    if (m_callSession.active) {
        if (m_callSession.roomId == room->id && (m_callMediaConnected || m_backend->isSimulatedCallsBackend())) {
            expandCallStage();
            return;
        }
        leaveCall();
    }

    const bool hadExistingActiveCall = !room->activeCallParticipants.isEmpty();

    if (m_incomingCall.active && m_incomingCall.roomId == roomId) {
        m_incomingCall = IncomingCallDto{};
        m_incomingCallEnded = false;
        emit incomingCallChanged();
    }

    const bool isSimulated = m_backend->isSimulatedCallsBackend();
    const std::uint64_t callGen = ++m_callGen;
    const std::uint64_t sessionGen = m_sessionGen;
    m_activeCallJoinToken.clear();
    m_callMediaConnected = false;
    m_pendingMicCommands = 0;
    m_pendingCameraCommands = 0;
    m_activeCallUndocked = false;
    m_callChatVisible = false;
    m_callChatUnreadCount = 0;
    m_lastSeenCallChatMessageId.clear();
    m_activeScreenSharePresenterId.clear();
    m_hasPreShareCallLayout = false;
    m_preShareCallLayout = CallLayoutMode::Grid;

    setActiveNavSection(QStringLiteral("chats"));

    m_callSession.active = true;
    m_callSession.roomId = room->id;
    m_callSession.roomTitle = room->title;
    // Standard MatrixRTC / Element Call / server-go room calls default to empty `call_id: ""`.
    // Preserve explicit incoming `call_id` or `room->activeCallId` when joining an active call.
    const QString explicitCallId = !incomingCallId.isEmpty()
        ? incomingCallId
        : (hadExistingActiveCall ? room->activeCallId : QString());
    m_callSession.callId = explicitCallId;
    m_callSession.connectionState = isSimulated ? CallConnectionState::Connected : CallConnectionState::Connecting;
    m_callSession.errorMessage.clear();
    m_callSession.stageExpanded = true;
    m_callSession.surfaceMode = RustCoreHelpers::resolveCallSurface(true, true);
    m_activityDwellTimer.stop();
    m_dwellNotificationId.clear();
    m_callSession.layoutMode = CallLayoutMode::Grid;
    m_callSession.startedAtMs = QDateTime::currentMSecsSinceEpoch();
    m_callSession.elapsedSecs = 0;
    m_callSession.isMicEnabled = true;
    m_callSession.isCameraEnabled = withVideo;
    m_callSession.isScreenSharing = false;
    m_callSession.sharingSourceTitle.clear();

    // Populate initial local participant (ALWAYS normalized to "You" via Rust).
    QVector<CallParticipantDto> participants;
    const QString ownActorId = m_myProfile.value(QStringLiteral("id")).toString();
    const QString ownDisplayName = m_myProfile.value(QStringLiteral("displayName")).toString();
    const QString selfAvatar = m_myProfile.value(QStringLiteral("avatarMxcUri")).toString();
    const QString selfMono = m_myProfile.value(QStringLiteral("avatarMonogram")).toString();
    const auto selfColor = static_cast<std::uint8_t>(m_myProfile.value(QStringLiteral("avatarColorIndex"), 0).toInt());
    const QString initialLocalId = ownActorId.isEmpty() ? QStringLiteral("local") : ownActorId;
    setLocalCallParticipantId(initialLocalId);
    participants.append(CallParticipantDto{
        .id = initialLocalId,
        .displayName = RustCoreHelpers::normalizeCallParticipantName(ownDisplayName, true),
        .avatarMxc = selfAvatar,
        .avatarMonogram = selfMono.isEmpty() ? QStringLiteral("Y") : selfMono,
        .avatarColorIndex = selfColor,
        .isLocal = true,
        .isSpeaking = false,
        .isMuted = false,
        .hasCamera = withVideo,
        .hasScreenShare = false,
    });

    if (isSimulated) {
        const auto roomMembers = m_backend->cachedMembers(room->id);
        for (const auto &m : roomMembers) {
            if (!ownActorId.isEmpty() && m.actorId == ownActorId) {
                continue;
            }
            participants.append(CallParticipantDto{
                .id = m.actorId,
                .displayName = RustCoreHelpers::normalizeCallParticipantName(m.displayName, false),
                .avatarMxc = m.avatarMxc,
                .avatarMonogram = m.avatarMonogram,
                .avatarColorIndex = m.avatarColorIndex,
                .isLocal = false,
                .isSpeaking = (participants.size() == 1),
                .isMuted = false,
                .hasCamera = false,
                .hasScreenShare = false,
            });
            if (participants.size() >= 4) {
                break;
            }
        }
        if (participants.size() == 1) {
            participants.append(CallParticipantDto{
                .id = room->directPeerId.isEmpty() ? QStringLiteral("peer-1") : room->directPeerId,
                .displayName = RustCoreHelpers::normalizeCallParticipantName(room->title, false),
                .avatarMxc = room->avatarMxc,
                .avatarMonogram = room->avatarMonogram,
                .avatarColorIndex = room->avatarColorIndex,
                .isLocal = false,
                .isSpeaking = true,
                .isMuted = false,
                .hasCamera = false,
                .hasScreenShare = false,
            });
        }
        m_callSession.participants = std::move(participants);
        m_callElapsedTimer.start();
        refreshCallTimeline(/*fetchHistoryIfEmpty=*/true);
        emit callStateChanged();
        emit callChatChanged();
        emit callElapsedChanged();
        return;
    }

    // Real WP-M6b MatrixRTC signaling -> LiveKit WebRTC media pipeline
    m_callSession.participants = std::move(participants);
    refreshCallTimeline(/*fetchHistoryIfEmpty=*/true);
    emit callStateChanged();
    emit callChatChanged();
    emit callElapsedChanged();

    const QString targetRoomId = room->id;
    // Fetch room members on call join when cache is empty so remote LiveKit participant
    // identities (`@<uuid>:server:<device>`) resolve cleanly to display names & avatars.
    if (m_backend->cachedMembers(targetRoomId).isEmpty()) {
        m_backend->refreshMembers(targetRoomId);
    }
    const QString requestedCallId = explicitCallId;
    QPointer<AlkemioController> self(this);
    m_backend->joinCallSignaling(
        targetRoomId, requestedCallId,
        [self, callGen, sessionGen, targetRoomId, ownDisplayName, withVideo, fromIncoming, hadExistingActiveCall](
            BackendResult<LiveKitJoinDto> joinRes) {
            if (!self || sessionGen != self->m_sessionGen) {
                return;
            }
            if (!joinRes.isOk()) {
                if (callGen == self->m_callGen) {
                    self->showCallErrorToast(QStringLiteral("join_call"), *joinRes.error);
                    self->leaveCall();
                }
                return;
            }
            const LiveKitJoinDto join = *joinRes.value;
            if (callGen != self->m_callGen || !self->m_callSession.active) {
                // Superseded before media connect: release ONLY Room A's signaling attempt (never touch Call B media).
                self->m_backend->leaveCallAttempt(targetRoomId, join.joinToken, [](BackendResult<Unit>) {});
                return;
            }

            self->m_callSession.callId = join.callId;
            self->m_activeCallJoinToken = join.joinToken;

            // Only ring remote peers when initiating a brand-new call (not joining an already-running call).
            if (!fromIncoming && !hadExistingActiveCall) {
                self->m_backend->sendCallNotify(
                    targetRoomId, join.callId, join.joinToken, withVideo, [](BackendResult<QString>) {});
            }

            self->m_backend->connectCallMedia(
                join.livekitUrl, join.jwt, ownDisplayName, self->m_callSession.isMicEnabled, withVideo,
                [self, callGen, sessionGen, targetRoomId, joinToken = join.joinToken, withVideo](
                    BackendResult<Unit> mediaRes) {
                    if (!self || sessionGen != self->m_sessionGen) {
                        return;
                    }
                    if (callGen != self->m_callGen || !self->m_callSession.active) {
                        // NEVER call disconnectCallMedia() from a stale callback — it would kill Call B!
                        // Rust CallMediaEngine::connect already tears down superseded sessions.
                        self->m_backend->leaveCallAttempt(targetRoomId, joinToken, [](BackendResult<Unit>) {});
                        return;
                    }
                    if (!mediaRes.isOk()) {
                        self->m_backend->leaveCallAttempt(targetRoomId, joinToken, [](BackendResult<Unit>) {});
                        self->showCallErrorToast(QStringLiteral("livekit_connect"), *mediaRes.error);
                        self->leaveCall();
                        return;
                    }

                    self->m_callMediaConnected = true;
                    self->m_callSession.connectionState = CallConnectionState::Connected;
                    self->m_callSession.startedAtMs = QDateTime::currentMSecsSinceEpoch();
                    self->m_callSession.elapsedSecs = 0;
                    self->m_callElapsedTimer.start();
                    self->m_videoPollTimer.start();

                    // Reconcile any mic/camera toggles the user made while Room::connect was in flight
                    // BEFORE applying the initial LiveKit snapshot so user clicks are never reverted.
                    const CallMediaSnapshotDto initialSnap = self->m_backend->callMediaSnapshot();
                    const bool desiredMic = self->m_callSession.isMicEnabled;
                    const bool desiredCam = self->m_callSession.isCameraEnabled;
                    const bool audioLikelyUnavailable =
                        initialSnap.errorMessage.contains(QStringLiteral("audio"), Qt::CaseInsensitive);
                    if (desiredMic != initialSnap.isMicEnabled && !audioLikelyUnavailable) {
                        ++self->m_pendingMicCommands;
                        self->m_backend->setCallMediaMicEnabled(
                            desiredMic,
                            [self, callGen](BackendResult<Unit> res) {
                                if (!self || callGen != self->m_callGen) {
                                    return;
                                }
                                self->m_pendingMicCommands = qMax(0, self->m_pendingMicCommands - 1);
                                if (!res.isOk() && res.error->kind != ErrorKind::Unavailable &&
                                    !res.error->rawMessage.contains(QStringLiteral("platform audio not active"),
                                                                    Qt::CaseInsensitive)) {
                                    self->showErrorToast(*res.error);
                                }
                                if (self->m_pendingMicCommands == 0) {
                                    self->syncLiveCallSnapshot();
                                }
                            });
                    }
                    if (desiredCam != initialSnap.isCameraEnabled) {
                        ++self->m_pendingCameraCommands;
                        self->m_backend->setCallMediaCameraEnabled(
                            desiredCam,
                            [self, callGen](BackendResult<Unit> res) {
                                if (!self || callGen != self->m_callGen) {
                                    return;
                                }
                                self->m_pendingCameraCommands = qMax(0, self->m_pendingCameraCommands - 1);
                                if (!res.isOk()) {
                                    self->showErrorToast(*res.error);
                                }
                                if (self->m_pendingCameraCommands == 0) {
                                    self->syncLiveCallSnapshot();
                                }
                            });
                    }

                    self->m_backend->listCallMediaAudioDevices(
                        [self, callGen](BackendResult<CallAudioDevicesDto> devRes) {
                            if (!self || callGen != self->m_callGen || !devRes.isOk()) {
                                return;
                            }
                            self->m_mediaDevices.applyExternalAudioDevices(
                                devRes.value->inputs, devRes.value->outputs);
                        });

                    self->syncLiveCallSnapshot();
                    if (desiredCam) {
                        self->startLocalCameraForCall();
                    } else {
                        self->stopLocalCameraForCall();
                    }
                    self->pumpLiveCallVideoFrames();
                    emit self->callStateChanged();
                    emit self->callElapsedChanged();
                });
        });
}

void AlkemioController::leaveCall() {
    const QString prevRoomId = m_callSession.roomId;
    const QString prevJoinToken = m_activeCallJoinToken;
    const bool wasConnected = m_callMediaConnected;
    const bool wasActive = m_callSession.active;

    ++m_callGen;
    m_callElapsedTimer.stop();
    m_videoPollTimer.stop();
    stopLocalCameraForCall();
    m_screenCapture.stopCapture();
    m_callVideoHub.clearAll();
    m_mediaDevices.clearExternalAudioDevices();
    m_activeCallJoinToken.clear();
    m_callMediaConnected = false;
    m_pendingMicCommands = 0;
    m_pendingCameraCommands = 0;
    m_activeCallUndocked = false;
    m_callChatVisible = false;
    m_callChatUnreadCount = 0;
    m_lastSeenCallChatMessageId.clear();
    m_callTimeline.setItems({});
    m_activeScreenSharePresenterId.clear();
    m_hasPreShareCallLayout = false;
    m_preShareCallLayout = CallLayoutMode::Grid;
    setLocalCallParticipantId(QString());

    const auto caps = m_callSession.capabilities;
    m_callSession = CallSessionDto{};
    m_callSession.capabilities = caps;
    m_callSession.surfaceMode = RustCoreHelpers::resolveCallSurface(false, false);

    if (wasActive && m_backend && !m_backend->isSimulatedCallsBackend()) {
        m_backend->disconnectCallMedia([](BackendResult<Unit>) {});
        if (!prevRoomId.isEmpty()) {
            if (!wasConnected && !prevJoinToken.isEmpty()) {
                m_backend->leaveCallAttempt(prevRoomId, prevJoinToken, [](BackendResult<Unit>) {});
            } else {
                m_backend->leaveCallSignaling(prevRoomId, [](BackendResult<Unit>) {});
            }
        }
    }

    emit callStateChanged();
    emit callChatChanged();
    emit callElapsedChanged();
    if (m_authState == QLatin1String("ready")) {
        maybeMarkActiveRoomRead();
        maybeMarkOpenThreadRead();
    }
}

void AlkemioController::minimizeCallStage() {
    if (!m_callSession.active) {
        return;
    }
    m_callSession.stageExpanded = false;
    m_callSession.surfaceMode = RustCoreHelpers::resolveCallSurface(true, false);
    emit callStateChanged();
    if (m_authState == QLatin1String("ready")) {
        maybeMarkActiveRoomRead();
        maybeMarkOpenThreadRead();
    }
}

void AlkemioController::expandCallStage() {
    if (!m_callSession.active) {
        return;
    }
    if (m_activeCallUndocked) {
        emit focusCallWindowRequested();
        return;
    }
    setActiveNavSection(QStringLiteral("chats"));
    m_callSession.stageExpanded = true;
    m_callSession.surfaceMode = RustCoreHelpers::resolveCallSurface(true, true);
    m_activityDwellTimer.stop();
    m_dwellNotificationId.clear();
    emit callStateChanged();
}

void AlkemioController::undockCallWindow() {
    if (!m_callSession.active) {
        return;
    }
    if (m_activeCallUndocked) {
        emit focusCallWindowRequested();
        return;
    }
    m_activeCallUndocked = true;
    m_callSession.stageExpanded = true;
    // Main window shows compact MinimizedCallCard ("In separate window") while the pop-out
    // CallWindow hosts the live stage, keeping the main window 100% free for Chats/Activity/Docs.
    m_callSession.surfaceMode = RustCoreHelpers::resolveCallSurface(true, false);
    emit callStateChanged();
    emit focusCallWindowRequested();
    if (m_authState == QLatin1String("ready")) {
        maybeMarkActiveRoomRead();
        maybeMarkOpenThreadRead();
    }
}

void AlkemioController::dockCallWindow() {
    if (!m_callSession.active) {
        return;
    }
    m_activeCallUndocked = false;
    setActiveNavSection(QStringLiteral("chats"));
    m_callSession.stageExpanded = true;
    m_callSession.surfaceMode = RustCoreHelpers::resolveCallSurface(true, true);
    m_activityDwellTimer.stop();
    m_dwellNotificationId.clear();
    emit callStateChanged();
    emit windowActivateRequested();
}

void AlkemioController::focusCallWindow() {
    if (!m_callSession.active || !m_activeCallUndocked) {
        return;
    }
    emit focusCallWindowRequested();
}

void AlkemioController::toggleCallChat() {
    setCallChatVisible(!m_callChatVisible);
}

void AlkemioController::setCallChatVisible(bool visible) {
    if (!m_callSession.active) {
        visible = false;
    }
    const bool changed = (m_callChatVisible != visible) || (visible && m_callChatUnreadCount > 0);
    m_callChatVisible = visible;
    if (m_callChatVisible) {
        m_callChatUnreadCount = 0;
        refreshCallTimeline(/*fetchHistoryIfEmpty=*/true);
    }
    if (changed) {
        emit callChatChanged();
    }
}

void AlkemioController::sendCallChatMessage(const QString &text) {
    if (!m_backend || !m_callSession.active || m_callSession.roomId.isEmpty()) {
        emit callChatSendFinished(false);
        return;
    }
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty()) {
        emit callChatSendFinished(false);
        return;
    }
    const QString targetRoomId = m_callSession.roomId;
    const std::uint64_t sessionGen = m_sessionGen;
    const std::uint64_t callGen = m_callGen;
    QPointer<AlkemioController> self(this);
    m_backend->sendTextMessage(
        targetRoomId, trimmed, QString(),
        [self, sessionGen, callGen, targetRoomId](BackendResult<TimelineItemDto> res) {
            if (!self) {
                return;
            }
            if (sessionGen != self->m_sessionGen) {
                emit self->callChatSendFinished(false);
                return;
            }
            if (!res.isOk()) {
                self->showErrorToast(*res.error);
                emit self->callChatSendFinished(false);
                return;
            }
            if (self->m_callSession.active && callGen == self->m_callGen &&
                self->m_callSession.roomId == targetRoomId) {
                self->refreshCallTimeline(/*fetchHistoryIfEmpty=*/false);
            }
            emit self->callChatSendFinished(true);
        });
}

void AlkemioController::setRemoteScreenShareForDemo(const QString &participantId, bool sharing) {
    if (!m_backend || !m_backend->isSimulatedCallsBackend() || !m_callSession.active) {
        return;
    }
    QString targetId = participantId.trimmed();
    for (auto &p : m_callSession.participants) {
        if (p.isLocal) {
            continue;
        }
        if (targetId.isEmpty() || p.id == targetId) {
            p.hasScreenShare = sharing;
            targetId = p.id;
            break;
        }
    }
    if (!targetId.isEmpty()) {
        if (sharing) {
            // Feed a crisp 16:9 (1280x720) synthetic slide/dashboard frame into CallVideoHub
            // so Visual QA verifies true 16:9 aspect ratio, letterboxing, and real VideoOutput path.
            constexpr int w = 1280;
            constexpr int h = 720;
            QByteArray rgba(w * h * 4, Qt::Uninitialized);
            auto *dst = reinterpret_cast<std::uint8_t *>(rgba.data());
            auto fillRect = [dst, w, h](int x0, int y0, int rw, int rh,
                                  std::uint8_t r, std::uint8_t g, std::uint8_t b) {
                const int x1 = qMin(w, x0 + rw);
                const int y1 = qMin(h, y0 + rh);
                for (int y = qMax(0, y0); y < y1; ++y) {
                    std::uint8_t *row = dst + (y * w + qMax(0, x0)) * 4;
                    for (int x = qMax(0, x0); x < x1; ++x) {
                        row[0] = r;
                        row[1] = g;
                        row[2] = b;
                        row[3] = 255;
                        row += 4;
                    }
                }
            };
            // Calm dark-slate slide canvas + top chrome + left nav + KPI cards + bar chart
            fillRect(0, 0, w, h, 20, 24, 31);
            fillRect(0, 0, w, 56, 28, 34, 44);
            fillRect(24, 20, 14, 14, 217, 72, 65);
            fillRect(48, 20, 14, 14, 232, 168, 56);
            fillRect(72, 20, 14, 14, 61, 214, 140);
            fillRect(112, 18, 240, 20, 52, 62, 76);
            // Left sidebar rail in shared app
            fillRect(0, 56, 220, h - 56, 24, 29, 37);
            fillRect(24, 84, 152, 16, 46, 196, 218);
            fillRect(24, 120, 130, 12, 74, 86, 102);
            fillRect(24, 148, 164, 12, 74, 86, 102);
            fillRect(24, 176, 118, 12, 74, 86, 102);
            // Main hero metric cards
            fillRect(256, 84, 300, 140, 31, 38, 49);
            fillRect(280, 108, 120, 14, 110, 124, 142);
            fillRect(280, 144, 180, 34, 46, 196, 218);
            fillRect(580, 84, 300, 140, 31, 38, 49);
            fillRect(604, 108, 130, 14, 110, 124, 142);
            fillRect(604, 144, 160, 34, 61, 214, 140);
            fillRect(904, 84, 340, 140, 31, 38, 49);
            fillRect(928, 108, 150, 14, 110, 124, 142);
            fillRect(928, 144, 210, 34, 177, 151, 252);
            // Lower roadmap / chart panel
            fillRect(256, 252, 988, 420, 27, 33, 43);
            fillRect(288, 284, 260, 18, 226, 232, 240);
            fillRect(288, 316, 420, 10, 110, 124, 142);
            // Bar chart columns
            const int barHeights[8] = {120, 175, 145, 220, 255, 195, 270, 240};
            for (int i = 0; i < 8; ++i) {
                const int bx = 310 + i * 110;
                const int bh = barHeights[i];
                const int by = 636 - bh;
                const bool highlight = (i == 4 || i == 6);
                fillRect(bx, by, 64, bh,
                         highlight ? 46 : 42,
                         highlight ? 196 : 118,
                         highlight ? 218 : 138);
            }
            m_callVideoHub.pushRgbaFrame(
                targetId, /*isScreenShare=*/true, w, h, w * 4,
                dst, static_cast<std::size_t>(rgba.size()), /*isBgra=*/false);
            // Re-push once after initial QQuickWindow exposure so offscreen QVideoSink uploads the frame.
            const std::uint64_t callGen = m_callGen;
            QPointer<AlkemioController> self(this);
            QTimer::singleShot(120, this, [self, callGen, targetId, rgba]() {
                if (!self || callGen != self->m_callGen || !self->m_callSession.active) {
                    return;
                }
                const auto *bytes = reinterpret_cast<const std::uint8_t *>(rgba.constData());
                self->m_callVideoHub.pushRgbaFrame(
                    targetId, /*isScreenShare=*/true, w, h, w * 4,
                    bytes, static_cast<std::size_t>(rgba.size()), /*isBgra=*/false);
            });
        } else {
            m_callVideoHub.clearStream(targetId, /*isScreenShare=*/true);
        }
    }
    reconcileScreenShareLayout(m_callSession.participants, m_callSession.isScreenSharing);
    emit callStateChanged();
}

void AlkemioController::setCallChatUnreadCountForDemo(int count) {
    if (!m_backend || !m_backend->isSimulatedCallsBackend() || !m_callSession.active || m_callChatVisible) {
        return;
    }
    const int clamped = qMax(0, count);
    if (m_callChatUnreadCount != clamped) {
        m_callChatUnreadCount = clamped;
        emit callChatChanged();
    }
}

void AlkemioController::toggleCallMic() {
    if (!m_callSession.active) {
        return;
    }
    m_callSession.isMicEnabled = !m_callSession.isMicEnabled;
    for (auto &p : m_callSession.participants) {
        if (p.isLocal) {
            p.isMuted = !m_callSession.isMicEnabled;
        }
    }
    if (m_backend && !m_backend->isSimulatedCallsBackend() && m_callMediaConnected) {
        const std::uint64_t callGen = m_callGen;
        ++m_pendingMicCommands;
        QPointer<AlkemioController> self(this);
        m_backend->setCallMediaMicEnabled(
            m_callSession.isMicEnabled,
            [self, callGen](BackendResult<Unit> res) {
                if (!self || callGen != self->m_callGen) {
                    return;
                }
                self->m_pendingMicCommands = qMax(0, self->m_pendingMicCommands - 1);
                if (!res.isOk()) {
                    self->showErrorToast(*res.error);
                }
                if (self->m_pendingMicCommands == 0) {
                    self->syncLiveCallSnapshot();
                }
            });
    }
    emit callStateChanged();
}

void AlkemioController::toggleCallCamera() {
    if (!m_callSession.active) {
        return;
    }
    m_callSession.isCameraEnabled = !m_callSession.isCameraEnabled;
    for (auto &p : m_callSession.participants) {
        if (p.isLocal) {
            p.hasCamera = m_callSession.isCameraEnabled;
        }
    }
    if (m_backend && !m_backend->isSimulatedCallsBackend() && m_callMediaConnected) {
        const std::uint64_t callGen = m_callGen;
        ++m_pendingCameraCommands;
        QPointer<AlkemioController> self(this);
        m_backend->setCallMediaCameraEnabled(
            m_callSession.isCameraEnabled,
            [self, callGen](BackendResult<Unit> res) {
                if (!self || callGen != self->m_callGen) {
                    return;
                }
                self->m_pendingCameraCommands = qMax(0, self->m_pendingCameraCommands - 1);
                if (!res.isOk()) {
                    self->showErrorToast(*res.error);
                }
                if (self->m_pendingCameraCommands == 0) {
                    self->syncLiveCallSnapshot();
                }
            });
        if (m_callSession.isCameraEnabled) {
            startLocalCameraForCall();
        } else {
            stopLocalCameraForCall();
        }
    }
    emit callStateChanged();
}

void AlkemioController::setCallLayoutMode(const QString &mode) {
    if (!m_callSession.active) {
        return;
    }
    if (mode == QLatin1String("speaker")) {
        m_callSession.layoutMode = CallLayoutMode::Speaker;
    } else if (mode == QLatin1String("share_focus")) {
        m_callSession.layoutMode = CallLayoutMode::ShareFocus;
    } else {
        m_callSession.layoutMode = CallLayoutMode::Grid;
    }
    emit callStateChanged();
}

void AlkemioController::startScreenShare(const QString &sourceId,
                                         const QString &title,
                                         bool includeSystemAudio,
                                         bool showCursor,
                                         const QString &optimization) {
    if (!m_backend || !m_backend->supportsLiveCalls() || !m_callSession.active) {
        return;
    }
    m_callSession.isScreenSharing = true;
    m_callSession.sharingSourceTitle = title.trimmed().isEmpty() ? QStringLiteral("Screen") : title.trimmed();
    m_callSession.errorMessage.clear();
    m_callSession.shareOptions.includeSystemAudio = includeSystemAudio;
    m_callSession.shareOptions.showCursor = showCursor;
    m_callSession.shareOptions.optimization = (optimization == QLatin1String("motion"))
        ? ScreenShareOptimization::SmoothVideo
        : ScreenShareOptimization::SharpText;
    for (auto &p : m_callSession.participants) {
        if (p.isLocal) {
            p.hasScreenShare = true;
        }
    }
    reconcileScreenShareLayout(m_callSession.participants, /*localIsScreenSharing=*/true);
    if (!m_backend->isSimulatedCallsBackend() && m_callMediaConnected) {
        const int targetFps = RustCoreHelpers::screenShareTargetFps(m_callSession.shareOptions.optimization);
        startLiveScreenCapture(sourceId, targetFps);
    }
    emit callStateChanged();
}

QString AlkemioController::callSharingParticipantId() const {
    // Prefer any remote participant sharing their screen, then local presenter.
    for (const auto &p : m_callSession.participants) {
        if (!p.isLocal && p.hasScreenShare && !p.id.isEmpty()) {
            return p.id;
        }
    }
    for (const auto &p : m_callSession.participants) {
        if (p.isLocal && p.hasScreenShare) {
            return p.id.isEmpty() ? QStringLiteral("local") : p.id;
        }
    }
    if (m_callSession.isScreenSharing) {
        const QString localId = localCallParticipantId();
        return localId.isEmpty() ? QStringLiteral("local") : localId;
    }
    return {};
}

QString AlkemioController::callSharingPresenterName() const {
    const QString presenterId = callSharingParticipantId();
    if (presenterId.isEmpty()) {
        return {};
    }
    for (const auto &p : m_callSession.participants) {
        if (p.id == presenterId) {
            return p.displayName;
        }
    }
    return m_callSession.isScreenSharing ? QStringLiteral("You") : QStringLiteral("Participant");
}

void AlkemioController::reconcileScreenShareLayout(const QVector<CallParticipantDto> &participants,
                                                   bool localIsScreenSharing) {
    QString nextPresenterId;
    for (const auto &p : participants) {
        if (!p.isLocal && p.hasScreenShare && !p.id.isEmpty()) {
            nextPresenterId = p.id;
            break;
        }
    }
    if (nextPresenterId.isEmpty()) {
        for (const auto &p : participants) {
            if (p.isLocal && p.hasScreenShare) {
                nextPresenterId = p.id.isEmpty() ? QStringLiteral("local") : p.id;
                break;
            }
        }
    }
    if (nextPresenterId.isEmpty() && localIsScreenSharing) {
        const QString localId = localCallParticipantId();
        nextPresenterId = localId.isEmpty() ? QStringLiteral("local") : localId;
    }

    const bool hadActiveShare = !m_activeScreenSharePresenterId.isEmpty();
    const bool hasActiveShare = !nextPresenterId.isEmpty();
    const bool presenterChanged =
        hadActiveShare && hasActiveShare && (nextPresenterId != m_activeScreenSharePresenterId);

    const auto transition = RustCoreHelpers::reconcileCallLayoutForScreenShare(
        m_callSession.layoutMode,
        m_hasPreShareCallLayout,
        m_preShareCallLayout,
        hadActiveShare,
        hasActiveShare,
        presenterChanged);
    m_callSession.layoutMode = transition.layoutMode;
    m_hasPreShareCallLayout = transition.hasPreShareLayout;
    m_preShareCallLayout = transition.preShareLayout;
    m_activeScreenSharePresenterId = nextPresenterId;
}

void AlkemioController::refreshCallTimeline(bool fetchHistoryIfEmpty) {
    if (!m_backend || !m_callSession.active || m_callSession.roomId.isEmpty()) {
        m_callTimeline.setItems({});
        return;
    }
    const QString callRoomId = m_callSession.roomId;
    const auto items = m_backend->cachedTimeline(callRoomId);
    m_callTimeline.setItems(items);
    if (!m_actorPresenceById.isEmpty()) {
        m_callTimeline.updateSenderPresence(m_actorPresenceById);
    }

    const QString latestId = items.isEmpty() ? QString() : items.last().id;
    if (m_lastSeenCallChatMessageId.isEmpty() || m_callChatVisible) {
        m_lastSeenCallChatMessageId = latestId;
        if (m_callChatVisible && m_callChatUnreadCount != 0) {
            m_callChatUnreadCount = 0;
            emit callChatChanged();
        }
    } else if (!latestId.isEmpty() && latestId != m_lastSeenCallChatMessageId) {
        int delta = 0;
        bool foundPrev = false;
        for (const auto &it : items) {
            if (foundPrev) {
                if (!it.isSelf) {
                    ++delta;
                }
            } else if (it.id == m_lastSeenCallChatMessageId) {
                foundPrev = true;
            }
        }
        if (!foundPrev && !items.last().isSelf) {
            delta = 1;
        }
        m_lastSeenCallChatMessageId = latestId;
        if (delta > 0) {
            m_callChatUnreadCount += delta;
            emit callChatChanged();
        }
    }

    if (fetchHistoryIfEmpty && items.isEmpty()) {
        const std::uint64_t sessionGen = m_sessionGen;
        const std::uint64_t callGen = m_callGen;
        QPointer<AlkemioController> self(this);
        m_backend->fetchOlderHistory(
            callRoomId,
            [self, sessionGen, callGen, callRoomId](BackendResult<QVector<TimelineItemDto>> res) {
                if (!self || sessionGen != self->m_sessionGen || callGen != self->m_callGen ||
                    !self->m_callSession.active || self->m_callSession.roomId != callRoomId) {
                    return;
                }
                if (!res.isOk()) {
                    return;
                }
                const auto hydrated = self->m_backend->cachedTimeline(callRoomId);
                self->m_callTimeline.setItems(hydrated.isEmpty() ? *res.value : hydrated);
                if (!self->m_actorPresenceById.isEmpty()) {
                    self->m_callTimeline.updateSenderPresence(self->m_actorPresenceById);
                }
                if (self->m_lastSeenCallChatMessageId.isEmpty() && self->m_callTimeline.rowCount() > 0) {
                    const QModelIndex lastIdx = self->m_callTimeline.index(self->m_callTimeline.rowCount() - 1, 0);
                    self->m_lastSeenCallChatMessageId =
                        self->m_callTimeline.data(lastIdx, TimelineModel::MessageIdRole).toString();
                }
            });
    }
}

void AlkemioController::requestSystemPortalScreenShare(bool includeSystemAudio,
                                                       bool showCursor,
                                                       const QString &optimization) {
    if (!m_backend || !m_backend->supportsLiveCalls() || !m_callSession.active) {
        return;
    }
    m_callSession.errorMessage.clear();
    m_callSession.shareOptions.includeSystemAudio = includeSystemAudio;
    m_callSession.shareOptions.showCursor = showCursor;
    m_callSession.shareOptions.optimization = (optimization == QLatin1String("motion"))
        ? ScreenShareOptimization::SmoothVideo
        : ScreenShareOptimization::SharpText;
    m_screenCapture.startPortalCapture(showCursor, includeSystemAudio);
}

void AlkemioController::refreshScreenShareSources() {
    if (!m_backend || !m_backend->supportsLiveCalls()) {
        m_screenShareSources.clear();
        emit callStateChanged();
        return;
    }
    const auto backendSources = m_backend->screenShareSources();
    if (!backendSources.isEmpty()) {
        m_screenShareSources = backendSources;
    } else {
        m_screenShareSources = m_screenCapture.enumerateSources();
    }
    emit callStateChanged();
}

void AlkemioController::stopScreenShare() {
    if (!m_callSession.active) {
        return;
    }
    m_screenCapture.stopCapture();
    for (auto &p : m_callSession.participants) {
        if (p.isLocal) {
            m_callVideoHub.clearStream(p.id, true);
            p.hasScreenShare = false;
        }
    }
    if (m_backend && !m_backend->isSimulatedCallsBackend() && m_callMediaConnected) {
        m_backend->stopCallMediaScreenShare([](BackendResult<Unit>) {});
    }
    m_callSession.isScreenSharing = false;
    m_callSession.sharingSourceTitle.clear();
    reconcileScreenShareLayout(m_callSession.participants, /*localIsScreenSharing=*/false);
    emit callStateChanged();
}

void AlkemioController::setScreenShareError(const QString &errorMsg) {
    m_callSession.errorMessage = errorMsg;
    emit callStateChanged();
}

void AlkemioController::triggerIncomingCall(const QString &roomId,
                                            const QString &roomTitle,
                                            const QString &callerName,
                                            const QString &callerMonogram,
                                            int callerColorIndex,
                                            bool isVideo) {
    if (!m_backend || !m_backend->supportsLiveCalls()) {
        return;
    }
    m_incomingCall = IncomingCallDto{
        .active = true,
        .roomId = roomId,
        .roomTitle = roomTitle,
        .callId = QStringLiteral("incoming-%1").arg(QUuid::createUuid().toString(QUuid::WithoutBraces).left(8)),
        .callerName = callerName,
        .callerAvatarMxc = QString(),
        .callerMonogram = callerMonogram,
        .callerColorIndex = static_cast<std::uint8_t>(qBound(0, callerColorIndex, 7)),
        .isVideo = isVideo,
    };
    m_incomingCallEnded = false;
    emit incomingCallChanged();

    // Dispatch OS desktop notification alongside floating IncomingCallCard when notifications enabled
    if (m_platform && m_platform->notifier && m_preferences.notificationsEnabled &&
        m_preferences.notificationScope != NotificationScope::Nothing) {
        m_platform->notifier->showNotification(
            roomId,
            roomTitle,
            QStringLiteral("%1 is calling…").arg(callerName),
            m_preferences.playSound && !m_callSession.active);
    }
}

void AlkemioController::acceptIncomingCall(bool withVideo) {
    if (!m_incomingCall.active) {
        return;
    }
    const IncomingCallDto incoming = m_incomingCall;
    const bool endedSignal = m_incomingCallEnded;
    m_incomingCall = IncomingCallDto{};
    m_incomingCallEnded = false;
    emit incomingCallChanged();

    if (incoming.roomId.isEmpty()) {
        showToastInternal(QStringLiteral("This call has ended."));
        return;
    }
    if (!m_backend || !m_backend->supportsLiveCalls()) {
        showToastInternal(QStringLiteral("Calls are not available right now."));
        return;
    }

    const auto room = m_rooms.roomById(incoming.roomId);
    const bool hasLiveParticipants = room && !room->activeCallParticipants.isEmpty();
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    const bool expiredWithoutParticipants =
        (incoming.expiresAtMs > 0 && nowMs > incoming.expiresAtMs && !hasLiveParticipants);

    // Only refuse if the call has definitively ended (ended signal or expired with zero active
    // participants). If the caller's `call.member` rotated during the ring or hasn't synced yet,
    // proceed with join instead of silently dropping the user's Accept click.
    if ((endedSignal && !hasLiveParticipants) || expiredWithoutParticipants) {
        showToastInternal(QStringLiteral("This call has ended."));
        return;
    }

    if (!room || !RustCoreHelpers::canStartCallInRoom(room->kind, room->isAiAssistant)) {
        showToastInternal(QStringLiteral("Couldn't join call: this chat is no longer available."));
        return;
    }

    // Prefer exact call_id when matching; if caller's active membership rotated to room-scoped
    // empty `call_id: ""` (or incoming call_id was empty while room has an active call_id),
    // align with the live membership so `prepare_call_join` reuses the peer's LiveKit focus.
    QString resolvedCallId = incoming.callId;
    if (hasLiveParticipants) {
        if (resolvedCallId.isEmpty()) {
            resolvedCallId = room->activeCallId;
        } else if (room->activeCallId.isEmpty()) {
            resolvedCallId.clear();
        }
    }

    m_joiningFromIncomingCall = true;
    m_pendingIncomingCallId = resolvedCallId;
    selectRoom(incoming.roomId);
    joinRoomCall(incoming.roomId, withVideo);
}

void AlkemioController::declineIncomingCall() {
    if (!m_incomingCall.active) {
        return;
    }
    const IncomingCallDto declined = m_incomingCall;
    m_incomingCall = IncomingCallDto{};
    m_incomingCallEnded = false;
    emit incomingCallChanged();
    if (m_backend && !m_backend->isSimulatedCallsBackend() &&
        !declined.roomId.isEmpty() && !declined.notificationEventId.isEmpty()) {
        m_backend->declineCallSignaling(
            declined.roomId, declined.notificationEventId, declined.callId, [](BackendResult<QString>) {});
    }
}

QString AlkemioController::extractActorIdFromCallIdentity(const QString &identity) {
    QString s = identity.trimmed();
    if (s.isEmpty()) {
        return {};
    }
    // Strip leading '@' for Matrix user IDs like "@<uuid>:<server>"
    if (s.startsWith(QLatin1Char('@'))) {
        s.remove(0, 1);
    }
    // Strip trailing ":<server>" or ":<device_id>"
    const qsizetype colonIdx = s.indexOf(QLatin1Char(':'));
    if (colonIdx > 0) {
        s = s.left(colonIdx);
    }
    return s;
}

QString AlkemioController::localCallParticipantIdThreadSafe() const {
    QMutexLocker locker(&m_localParticipantIdMutex);
    return m_localParticipantId;
}

QString AlkemioController::localCallParticipantId() const {
    {
        QMutexLocker locker(&m_localParticipantIdMutex);
        if (!m_localParticipantId.isEmpty()) {
            return m_localParticipantId;
        }
    }
    for (const auto &p : m_callSession.participants) {
        if (p.isLocal && !p.id.isEmpty()) {
            return p.id;
        }
    }
    const QString ownId = m_myProfile.value(QStringLiteral("id")).toString();
    return ownId.isEmpty() ? QStringLiteral("local") : ownId;
}

void AlkemioController::setLocalCallParticipantId(const QString &participantId) {
    QString previous;
    {
        QMutexLocker locker(&m_localParticipantIdMutex);
        if (m_localParticipantId == participantId) {
            return;
        }
        previous = m_localParticipantId;
        m_localParticipantId = participantId;
    }
    if (!previous.isEmpty() && previous != participantId) {
        m_callVideoHub.clearStream(previous, false);
        m_callVideoHub.clearStream(previous, true);
    }
}

void AlkemioController::syncLiveCallSnapshot() {
    if (!m_backend || m_backend->isSimulatedCallsBackend() || !m_callSession.active) {
        return;
    }
    const CallMediaSnapshotDto snap = m_backend->callMediaSnapshot();

    // Server-side disconnect/failure cleanup: don't leave MatrixRTC membership lingering!
    if (m_callMediaConnected &&
        (snap.connectionState == CallConnectionState::Disconnected ||
         snap.connectionState == CallConnectionState::Failed)) {
        if (snap.connectionState == CallConnectionState::Failed && !snap.errorMessage.isEmpty()) {
            showToastInternal(snap.errorMessage);
        }
        leaveCall();
        return;
    }

    const CallConnectionState nextConn = snap.connectionState;
    const QString nextErr = !snap.errorMessage.isEmpty() ? snap.errorMessage : m_callSession.errorMessage;
    // Preserve optimistic local toggles while in-flight mic/camera commands haven't settled yet.
    const bool nextMic = (m_pendingMicCommands > 0) ? m_callSession.isMicEnabled : snap.isMicEnabled;
    const bool nextCam = (m_pendingCameraCommands > 0) ? m_callSession.isCameraEnabled : snap.isCameraEnabled;
    const bool nextShare = snap.isScreenSharing;

    QVector<CallParticipantDto> nextParticipants = m_callSession.participants;
    if (!snap.participants.isEmpty()) {
        const QString ownAvatar = m_myProfile.value(QStringLiteral("avatarMxcUri")).toString();
        const auto members = m_backend->cachedMembers(m_callSession.roomId);
        const auto room = m_rooms.roomById(m_callSession.roomId);
        QHash<QString, const RoomMemberDto *> memberByKey;
        memberByKey.reserve(members.size() * 2);
        for (const auto &m : members) {
            if (!m.actorId.isEmpty()) {
                memberByKey.insert(m.actorId.toLower(), &m);
                const QString normKey = extractActorIdFromCallIdentity(m.actorId).toLower();
                if (!normKey.isEmpty()) {
                    memberByKey.insert(normKey, &m);
                }
            }
        }
        QVector<CallParticipantDto> enriched = snap.participants;
        for (auto &p : enriched) {
            if (p.isLocal) {
                p.avatarMxc = ownAvatar;
                if (m_pendingMicCommands > 0) {
                    p.isMuted = !nextMic;
                }
                if (m_pendingCameraCommands > 0) {
                    p.hasCamera = nextCam;
                }
                if (!p.id.isEmpty()) {
                    setLocalCallParticipantId(p.id);
                }
            } else {
                const QString actorKey = extractActorIdFromCallIdentity(p.id);
                const RoomMemberDto *member = memberByKey.value(p.id.trimmed().toLower(), nullptr);
                if (!member && !actorKey.isEmpty()) {
                    member = memberByKey.value(actorKey.toLower(), nullptr);
                }

                if (member && !member->avatarMxc.isEmpty()) {
                    p.avatarMxc = member->avatarMxc;
                } else if (p.avatarMxc.isEmpty() && room && room->kind == RoomKind::Direct &&
                           !room->avatarMxc.isEmpty()) {
                    p.avatarMxc = room->avatarMxc;
                }

                const bool unresolvedName = needsCallParticipantNameResolution(p.displayName, p.id, actorKey);
                if (unresolvedName) {
                    if (member && !needsCallParticipantNameResolution(member->displayName, p.id, actorKey)) {
                        p.displayName = member->displayName.trimmed();
                    } else if (room && room->kind == RoomKind::Direct &&
                               !room->title.trimmed().isEmpty()) {
                        p.displayName = room->title.trimmed();
                    }
                }

                if (member) {
                    if (!member->avatarMonogram.isEmpty()) {
                        p.avatarMonogram = member->avatarMonogram;
                    }
                    p.avatarColorIndex = member->avatarColorIndex;
                } else if (room && room->kind == RoomKind::Direct) {
                    if (!room->avatarMonogram.isEmpty()) {
                        p.avatarMonogram = room->avatarMonogram;
                    }
                    p.avatarColorIndex = room->avatarColorIndex;
                }
                if (p.avatarMonogram.trimmed().isEmpty() || p.avatarMonogram == QLatin1String("?")) {
                    p.avatarMonogram = UserFacingError::participantInitials(p.displayName);
                }
            }
        }
        nextParticipants = std::move(enriched);
    }

    auto participantsEqual = [](const QVector<CallParticipantDto> &a, const QVector<CallParticipantDto> &b) {
        if (a.size() != b.size()) {
            return false;
        }
        for (qsizetype i = 0; i < a.size(); ++i) {
            const auto &x = a[i];
            const auto &y = b[i];
            if (x.id != y.id || x.displayName != y.displayName || x.avatarMxc != y.avatarMxc ||
                x.avatarMonogram != y.avatarMonogram || x.avatarColorIndex != y.avatarColorIndex ||
                x.isLocal != y.isLocal || x.isSpeaking != y.isSpeaking || x.isMuted != y.isMuted ||
                x.hasCamera != y.hasCamera || x.hasScreenShare != y.hasScreenShare) {
                return false;
            }
        }
        return true;
    };

    const CallLayoutMode prevLayout = m_callSession.layoutMode;
    const QString prevPresenter = m_activeScreenSharePresenterId;

    const bool baseChanged =
        nextConn != m_callSession.connectionState ||
        nextErr != m_callSession.errorMessage ||
        nextMic != m_callSession.isMicEnabled ||
        nextCam != m_callSession.isCameraEnabled ||
        nextShare != m_callSession.isScreenSharing ||
        !participantsEqual(nextParticipants, m_callSession.participants);

    m_callSession.connectionState = nextConn;
    m_callSession.errorMessage = nextErr;
    m_callSession.isMicEnabled = nextMic;
    m_callSession.isCameraEnabled = nextCam;
    m_callSession.isScreenSharing = nextShare;
    m_callSession.participants = std::move(nextParticipants);
    reconcileScreenShareLayout(m_callSession.participants, m_callSession.isScreenSharing);

    if (!baseChanged && m_callSession.layoutMode == prevLayout &&
        m_activeScreenSharePresenterId == prevPresenter) {
        return;
    }

    emit callStateChanged();
}

void AlkemioController::pumpLiveCallVideoFrames() {
    if (!m_backend || m_backend->isSimulatedCallsBackend() || !m_callSession.active) {
        return;
    }
    bool expected = false;
    if (!m_videoPollInFlight.compare_exchange_strong(expected, true)) {
        return;
    }
    AlkemioBackend *backendRaw = m_backend.get();
    alkemio::calls::CallVideoHub *hubRaw = &m_callVideoHub;
    m_ioPool.start([this, backendRaw, hubRaw]() {
        struct PollReset {
            std::atomic<bool> &flag;
            ~PollReset() { flag.store(false, std::memory_order_release); }
        } reset{m_videoPollInFlight};

        const auto frames = backendRaw->pollCallVideoFrames();
        for (const auto &f : frames) {
            if (f.rgba.isEmpty() || f.width < 2 || f.height < 2) {
                continue;
            }
            hubRaw->pushRgbaFrame(
                f.participantId,
                f.isScreenShare,
                f.width,
                f.height,
                f.stride,
                reinterpret_cast<const std::uint8_t *>(f.rgba.constData()),
                static_cast<std::size_t>(f.rgba.size()),
                /*isBgra=*/false);
        }
    });
}

void AlkemioController::startLocalCameraForCall() {
    if (!m_backend || m_backend->isSimulatedCallsBackend()) {
        return;
    }
    AlkemioBackend *backendRaw = m_backend.get();
    alkemio::calls::CallVideoHub *hubRaw = &m_callVideoHub;
    m_localCamera.start(
        m_mediaDevices.effectiveVideoInputId(),
        [this, backendRaw, hubRaw](int w, int h, int stride, const std::uint8_t *rgba, std::size_t len) {
            const QString localId = localCallParticipantIdThreadSafe();
            if (!localId.isEmpty()) {
                hubRaw->pushRgbaFrame(localId, false, w, h, stride, rgba, len, /*isBgra=*/false);
            }
            backendRaw->pushCallCameraFrameRgba(w, h, stride, rgba, len);
        });
}

void AlkemioController::stopLocalCameraForCall() {
    m_localCamera.stop();
    m_callVideoHub.clearStream(localCallParticipantId(), false);
}

void AlkemioController::startLiveScreenCapture(const QString &sourceId, int targetFps) {
    if (!m_backend || m_backend->isSimulatedCallsBackend()) {
        return;
    }
    int shareW = 1920;
    int shareH = 1080;
    for (const auto &s : m_screenShareSources) {
        if (s.id == sourceId && s.width > 0 && s.height > 0) {
            const QSize clamped = alkemio::platform::ScreenCaptureShim::computeClampedCaptureSize(s.width, s.height);
            shareW = clamped.width();
            shareH = clamped.height();
            break;
        }
    }
    m_backend->startCallMediaScreenShare(shareW, shareH, targetFps, [](BackendResult<Unit>) {});
    AlkemioBackend *backendRaw = m_backend.get();
    alkemio::calls::CallVideoHub *hubRaw = &m_callVideoHub;
    m_screenCapture.startDisplayCapture(
        sourceId, targetFps,
        [this, backendRaw, hubRaw](int w, int h, int stride, const std::uint8_t *rgba, std::size_t len) {
            const QString localId = localCallParticipantIdThreadSafe();
            if (!localId.isEmpty()) {
                hubRaw->pushRgbaFrame(localId, true, w, h, stride, rgba, len, /*isBgra=*/false);
            }
            backendRaw->pushCallScreenFrameRgba(w, h, stride, rgba, len);
        });
}

void AlkemioController::setCallElapsedSecondsForDemo(quint64 elapsedSecs) {
    m_callSession.elapsedSecs = elapsedSecs;
    emit callElapsedChanged();
}

void AlkemioController::setPersistLayoutEnabled(bool enabled) {
    m_persistLayout = enabled;
    m_mediaDevices.setPersistenceEnabled(enabled);
    if (!enabled) {
        m_pendingRestoredFolderId.clear();
        if (m_sidebarWidth != kSidebarDefaultWidth) {
            m_sidebarWidth = kSidebarDefaultWidth;
            emit sidebarWidthChanged();
        }
    }
}

void AlkemioController::loadLayoutSettings(const QString &overrideIniPath) {
    if (!overrideIniPath.isEmpty()) {
        m_layoutSettingsIniPath = overrideIniPath;
    }
    m_mediaDevices.loadPersistedSelection(m_layoutSettingsIniPath);
    int savedWidth = kSidebarDefaultWidth;
    QString savedFolderId = QStringLiteral("all");
    if (!m_layoutSettingsIniPath.isEmpty()) {
        QSettings settings(m_layoutSettingsIniPath, QSettings::IniFormat);
        savedWidth = settings.value(QStringLiteral("layout/sidebarWidth"), kSidebarDefaultWidth).toInt();
        savedFolderId = settings.value(QStringLiteral("layout/lastSelectedFolderId"), QStringLiteral("all"))
                            .toString()
                            .trimmed();
    } else {
        QSettings settings(QStringLiteral("Alkemio"), QStringLiteral("Messenger"));
        savedWidth = settings.value(QStringLiteral("layout/sidebarWidth"), kSidebarDefaultWidth).toInt();
        savedFolderId = settings.value(QStringLiteral("layout/lastSelectedFolderId"), QStringLiteral("all"))
                            .toString()
                            .trimmed();
    }
    const int clamped = qBound(kSidebarMinWidth, savedWidth, kSidebarMaxWidth);
    if (m_sidebarWidth != clamped) {
        m_sidebarWidth = clamped;
        emit sidebarWidthChanged();
    }
    if (m_persistLayout) {
        m_pendingRestoredFolderId = savedFolderId.isEmpty() ? QStringLiteral("all") : savedFolderId;
        if (m_folders.rowCount() > 0) {
            applyRestoredFolderOrFallback();
        }
    }
}

void AlkemioController::persistLastSelectedFolderId(const QString &folderId) {
    if (!m_persistLayout) {
        return;
    }
    const QString trimmed = folderId.trimmed();
    const QString normalized = trimmed.isEmpty() ? QStringLiteral("all") : trimmed;
    if (!m_layoutSettingsIniPath.isEmpty()) {
        QSettings settings(m_layoutSettingsIniPath, QSettings::IniFormat);
        settings.setValue(QStringLiteral("layout/lastSelectedFolderId"), normalized);
        settings.sync();
    } else {
        QSettings settings(QStringLiteral("Alkemio"), QStringLiteral("Messenger"));
        settings.setValue(QStringLiteral("layout/lastSelectedFolderId"), normalized);
    }
}

void AlkemioController::applyRestoredFolderOrFallback() {
    if (m_folders.rowCount() <= 0) {
        return;
    }
    if (!m_pendingRestoredFolderId.isEmpty()) {
        const QString desired = m_pendingRestoredFolderId;
        if (m_folders.indexOfFolder(desired) >= 0) {
            m_pendingRestoredFolderId.clear();
            if (desired != m_selectedFolderId) {
                m_selectedFolderId = desired;
                m_rooms.setFilter(desired);
                emit selectedFolderChanged();
            }
            return;
        }
        // Persisted folder does not exist yet or is hidden: fall back cleanly to "all" for the
        // current view WITHOUT overwriting QSettings so a custom folder still restores once
        // account data finishes syncing.
        if (m_selectedFolderId != QLatin1String("all")) {
            m_selectedFolderId = QStringLiteral("all");
            m_rooms.setFilter(m_selectedFolderId);
            emit selectedFolderChanged();
        }
        return;
    }

    if (m_selectedFolderId != QLatin1String("all") &&
        m_folders.indexOfFolder(m_selectedFolderId) < 0) {
        m_selectedFolderId = QStringLiteral("all");
        m_rooms.setFilter(m_selectedFolderId);
        emit selectedFolderChanged();
    }
}

void AlkemioController::setSidebarWidth(int width) {
    const int clamped = qBound(kSidebarMinWidth, width, kSidebarMaxWidth);
    if (m_sidebarWidth == clamped) {
        return;
    }
    m_sidebarWidth = clamped;
    if (m_persistLayout) {
        if (!m_layoutSettingsIniPath.isEmpty()) {
            QSettings settings(m_layoutSettingsIniPath, QSettings::IniFormat);
            settings.setValue(QStringLiteral("layout/sidebarWidth"), clamped);
            settings.sync();
        } else {
            QSettings settings(QStringLiteral("Alkemio"), QStringLiteral("Messenger"));
            settings.setValue(QStringLiteral("layout/sidebarWidth"), clamped);
        }
    }
    emit sidebarWidthChanged();
}

QVariantList AlkemioController::listMessageReaders(const QString &roomId, const QString &messageId) const {
    if (!m_backend || roomId.isEmpty() || messageId.isEmpty()) {
        return {};
    }
    auto readers = m_backend->listMessageReaders(roomId, messageId);
    // Sort newest-first (readers without timestamps trail after timestamped readers).
    std::stable_sort(readers.begin(), readers.end(), [](const MessageReaderDto &a, const MessageReaderDto &b) {
        if (a.readAtMs.has_value() != b.readAtMs.has_value()) {
            return a.readAtMs.has_value();
        }
        if (a.readAtMs.has_value() && b.readAtMs.has_value()) {
            return *a.readAtMs > *b.readAtMs;
        }
        return false;
    });

    QVariantList out;
    out.reserve(readers.size());
    for (const auto &r : readers) {
        QString timeText;
        if (r.readAtMs.has_value() && *r.readAtMs > 0) {
            timeText = QDateTime::fromMSecsSinceEpoch(*r.readAtMs).toLocalTime().toString(QStringLiteral("HH:mm"));
        }
        QVariantMap m;
        m.insert(QStringLiteral("actorId"), r.actorId);
        m.insert(QStringLiteral("displayName"), r.displayName.isEmpty() ? QStringLiteral("Unknown person") : r.displayName);
        m.insert(QStringLiteral("avatarMxc"), r.avatarMxc);
        m.insert(QStringLiteral("avatarMonogram"), r.avatarMonogram.isEmpty() ? QStringLiteral("?") : r.avatarMonogram);
        m.insert(QStringLiteral("avatarColorIndex"), static_cast<int>(r.avatarColorIndex));
        m.insert(QStringLiteral("readAtMs"), r.readAtMs.has_value() ? static_cast<qint64>(*r.readAtMs) : 0LL);
        m.insert(QStringLiteral("timeText"), timeText);
        out.append(m);
    }
    return out;
}

void AlkemioController::reorderChatFolders(const QStringList &orderedIds) {
    if (!m_backend || orderedIds.isEmpty()) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->reorderChatFolders(
        orderedIds,
        [self, sessionGen](BackendResult<Unit> res) {
            if (!self || sessionGen != self->m_sessionGen) {
                return;
            }
            if (!res.isOk()) {
                self->showErrorToast(*res.error);
                return;
            }
            self->refreshFoldersAndBadges();
        });
}

void AlkemioController::seedDemoCallDevices() {
    if (!m_backend || !m_backend->isSimulatedCallsBackend()) {
        return;
    }
    m_mediaDevices.applyExternalAudioDevices(
        {
            CallAudioDeviceDto{QStringLiteral("demo-mic-1"), QStringLiteral("Shure MV7 USB Microphone"), true},
            CallAudioDeviceDto{QStringLiteral("demo-mic-2"), QStringLiteral("Built-in Array Microphone"), false},
        },
        {
            CallAudioDeviceDto{QStringLiteral("demo-spk-1"), QStringLiteral("Sony WH-1000XM5 Headphones"), true},
            CallAudioDeviceDto{QStringLiteral("demo-spk-2"), QStringLiteral("DisplayPort Monitor Speakers"), false},
        });
    m_mediaDevices.applyDemoVideoDevices({
        QVariantMap{
            {QStringLiteral("id"), QStringLiteral("demo-cam-1")},
            {QStringLiteral("description"), QStringLiteral("Logitech Brio 4K Webcam")},
            {QStringLiteral("isDefault"), true},
        },
        QVariantMap{
            {QStringLiteral("id"), QStringLiteral("demo-cam-2")},
            {QStringLiteral("description"), QStringLiteral("Integrated HD Camera")},
            {QStringLiteral("isDefault"), false},
        },
    });
}

// =========================================================================
// SLICE 6: SHARED RUST EMOJI CATALOG (`:shortcode:`) & `@mention` RANKER
// =========================================================================

QStringList AlkemioController::emojiCategories() const {
    return RustCoreHelpers::emojiCategories();
}

QVariantList AlkemioController::emojisInCategory(const QString &category) const {
    const auto entries = RustCoreHelpers::emojisInCategory(category);
    QVariantList out;
    out.reserve(entries.size());
    for (const auto &e : entries) {
        out.append(QVariantMap{
            {QStringLiteral("emoji"), e.emoji},
            {QStringLiteral("category"), e.category},
            {QStringLiteral("name"), e.name},
            {QStringLiteral("shortcode"), e.shortcode},
        });
    }
    return out;
}

QVariantList AlkemioController::searchEmojis(const QString &query, int limit) const {
    const auto entries = RustCoreHelpers::searchEmojis(query, limit);
    QVariantList out;
    out.reserve(entries.size());
    for (const auto &e : entries) {
        out.append(QVariantMap{
            {QStringLiteral("emoji"), e.emoji},
            {QStringLiteral("category"), e.category},
            {QStringLiteral("name"), e.name},
            {QStringLiteral("shortcode"), e.shortcode},
        });
    }
    return out;
}

QVariantMap AlkemioController::trailingEmojiShortcode(const QString &textBeforeCaret) const {
    const auto q = RustCoreHelpers::trailingEmojiShortcodeQuery(textBeforeCaret);
    QVariantList matches;
    if (q.hasQuery && !q.query.isEmpty()) {
        matches = searchEmojis(q.query, 8);
    }
    return {
        {QStringLiteral("hasQuery"), q.hasQuery && !matches.isEmpty()},
        {QStringLiteral("query"), q.query},
        {QStringLiteral("startByte"), static_cast<int>(q.startByte)},
        {QStringLiteral("startUtf16"), static_cast<int>(q.startUtf16)},
        {QStringLiteral("endUtf16"), static_cast<int>(q.endUtf16)},
        {QStringLiteral("matches"), matches},
    };
}

QString AlkemioController::applyEmojiShortcode(const QString &fullText,
                                               int cursorPos,
                                               const QString &emoji) const {
    const int safePos = qBound(0, cursorPos, static_cast<int>(fullText.size()));
    const QString before = fullText.left(safePos);
    const QString after = fullText.mid(safePos);
    const auto q = RustCoreHelpers::trailingEmojiShortcodeQuery(before);
    if (!q.hasQuery) {
        return before + emoji + after;
    }
    const int start = qBound(0, static_cast<int>(q.startUtf16), safePos);
    return before.left(start) + emoji + QLatin1Char(' ') + after;
}

QVariantMap AlkemioController::trailingMentionSuggestions(const QString &textBeforeCaret, int limit) const {
    const auto q = RustCoreHelpers::trailingMentionQuery(textBeforeCaret);
    if (!q.hasQuery) {
        return {
            {QStringLiteral("hasQuery"), false},
            {QStringLiteral("query"), QString()},
            {QStringLiteral("startByte"), 0},
            {QStringLiteral("candidates"), QVariantList{}},
        };
    }
    const QVector<RoomMemberDto> roomMembers = m_backend ? m_backend->cachedMembers(m_selectedRoomId) : QVector<RoomMemberDto>{};
    const QString myId = m_myProfile.value(QStringLiteral("id")).toString();
    const bool allowRoom = selectedRoomIsGroup();
    const auto ranked = RustCoreHelpers::rankMentionCandidates(q.query, roomMembers, myId, allowRoom, limit);
    QVariantList candidates;
    candidates.reserve(ranked.size());
    for (const auto &c : ranked) {
        candidates.append(QVariantMap{
            {QStringLiteral("isRoom"), c.isRoom},
            {QStringLiteral("actorId"), c.actorId},
            {QStringLiteral("displayName"), c.displayName},
            {QStringLiteral("insertLabel"), c.insertLabel},
            {QStringLiteral("avatarMxc"), c.avatarMxc},
            {QStringLiteral("avatarMonogram"), c.avatarMonogram},
            {QStringLiteral("avatarColorIndex"), static_cast<int>(c.avatarColorIndex)},
        });
    }
    return {
        {QStringLiteral("hasQuery"), !candidates.isEmpty()},
        {QStringLiteral("query"), q.query},
        {QStringLiteral("startByte"), static_cast<int>(q.startByte)},
        {QStringLiteral("startUtf16"), static_cast<int>(q.startUtf16)},
        {QStringLiteral("endUtf16"), static_cast<int>(q.endUtf16)},
        {QStringLiteral("candidates"), candidates},
    };
}

QString AlkemioController::applyMentionSuggestion(const QString &fullText,
                                                  int cursorPos,
                                                  const QString &insertLabel,
                                                  int startByte) const {
    const int safePos = qBound(0, cursorPos, static_cast<int>(fullText.size()));
    const QString before = fullText.left(safePos);
    const QString after = fullText.mid(safePos);
    const auto q = RustCoreHelpers::trailingMentionQuery(before);
    const std::uint32_t effectiveStartByte = q.hasQuery ? q.startByte : static_cast<std::uint32_t>(qMax(0, startByte));
    const QString token = RustCoreHelpers::mentionReplacementText(insertLabel, before, effectiveStartByte);
    if (!q.hasQuery) {
        return before + token + after;
    }
    const int startUtf16 = qBound(0, static_cast<int>(q.startUtf16), safePos);
    return before.left(startUtf16) + token + after;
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
    applyRestoredFolderOrFallback();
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

void AlkemioController::showCallErrorToast(const QString &phase, const BackendError &error) {
    const QString detail = error.rawMessage.trimmed();
    const QString effective = detail.isEmpty() ? UserFacingError::message(error) : detail;
    qWarning().noquote() << QStringLiteral("[Alkemio Calls] %1 failed (kind=%2): %3")
                                .arg(phase)
                                .arg(static_cast<int>(error.kind))
                                .arg(effective);
    showToastInternal(QStringLiteral("Couldn't connect call: %1").arg(effective), detail);
}

// ============================================================================
// WP-M7: Native Spaces Lens UX, Actionable Activity Queue, RoomInterest & WOPI
// ============================================================================

bool AlkemioController::isOfficeDocKind(const QString &docKind) {
    const QString k = docKind.trimmed().toLower();
    return k == QLatin1String("office_text") ||
           k == QLatin1String("office_sheet") ||
           k == QLatin1String("office_slides") ||
           k == QLatin1String("office_drawing") ||
           k == QLatin1String("office_doc");
}

void AlkemioController::loadCachedSpaces() {
    if (!m_backend) {
        return;
    }
    const QString json = m_backend->cachedSpacesJson();
    const QJsonDocument doc = QJsonDocument::fromJson(json.toUtf8());
    if (doc.isArray()) {
        m_mySpaces = doc.array().toVariantList();
        rebuildPinnedSpaces();
        emit spacesChanged();
    }
}

void AlkemioController::rebuildPinnedSpaces() {
    QVariantList pinned;
    QVariantList other;
    for (const auto &sv : std::as_const(m_mySpaces)) {
        const QVariantMap sm = sv.toMap();
        if (sm.value(QStringLiteral("is_pinned_local")).toBool()) {
            pinned.append(sm);
        } else {
            other.append(sm);
        }
    }
    m_pinnedSpaces = std::move(pinned);
    m_otherSpaces = std::move(other);
    syncSpaceNameLookupToNotifications();
}

void AlkemioController::syncSpaceNameLookupToNotifications() {
    QHash<QString, QString> names;
    for (const auto &sv : std::as_const(m_mySpaces)) {
        const QVariantMap sm = sv.toMap();
        const QString sid = sm.value(QStringLiteral("id")).toString().trimmed();
        const QString title = sm.value(QStringLiteral("display_name")).toString().trimmed();
        if (!sid.isEmpty() && !title.isEmpty()) {
            names.insert(sid, title);
        }
    }
    if (!m_activeSpaceDetail.isEmpty()) {
        const QVariantMap summary = m_activeSpaceDetail.value(QStringLiteral("summary")).toMap();
        const QString sid = summary.value(QStringLiteral("id")).toString().trimmed();
        const QString title = summary.value(QStringLiteral("display_name")).toString().trimmed();
        if (!sid.isEmpty() && !title.isEmpty()) {
            names.insert(sid, title);
        }
        const QVariantList subs = m_activeSpaceDetail.value(QStringLiteral("subspaces")).toList();
        for (const auto &subV : subs) {
            const QVariantMap sub = subV.toMap();
            const QString subId = sub.value(QStringLiteral("id")).toString().trimmed();
            const QString subName = sub.value(QStringLiteral("display_name")).toString().trimmed();
            if (!subId.isEmpty() && !subName.isEmpty()) {
                names.insert(subId, subName);
            }
        }
    }
    m_notifications.setSpaceNameLookup(names);
}

void AlkemioController::rebuildSpaceNeedsYouAndWorkingList() {
    QVariantList needsYou;
    QVariantList working;
    QSet<QString> needsYouPostIds;

    if (m_activeSpaceLensId.isEmpty() || m_spaceScope == QLatin1String("updates")) {
        m_spaceNeedsYouItems.clear();
        m_spaceWorkingListPosts = m_spacePosts;
        return;
    }

    QHash<QString, int> unreadCountByPostId;
    QHash<QString, QString> latestBodyByPostId;
    for (const auto &it : m_notifications.allItems()) {
        const QString sid = !it.invitationSpaceId.isEmpty() ? it.invitationSpaceId : it.targetSpaceId;
        if (sid != m_activeSpaceLensId) {
            continue;
        }
        const QString sec = m_notifications.classifyBucketForItem(it);
        if (sec != QLatin1String("needs_you")) {
            continue;
        }
        if (!it.targetPostId.isEmpty()) {
            unreadCountByPostId[it.targetPostId] += 1;
            if (!latestBodyByPostId.contains(it.targetPostId)) {
                latestBodyByPostId.insert(it.targetPostId, it.body);
            }
        }
    }

    for (const auto &pv : std::as_const(m_spacePosts)) {
        const QVariantMap pm = pv.toMap();
        const QString pid = pm.value(QStringLiteral("id")).toString().trimmed();
        if (pid.isEmpty()) {
            continue;
        }
        // Opus Polish: Delegate strictly to Rust `post_needs_user_attention_json` (no duplicate C++ heuristic!)
        const bool openUnvotedPoll = postNeedsUserAttention(pm);
        const int notifCount = unreadCountByPostId.value(pid, 0);
        if (openUnvotedPoll || notifCount > 0) {
            if (!needsYouPostIds.contains(pid)) {
                needsYouPostIds.insert(pid);
                QVariantMap row = pm;
                row.insert(QStringLiteral("needs_you_new_count"), notifCount);
                row.insert(QStringLiteral("needs_you_is_open_poll"), openUnvotedPoll);
                if (latestBodyByPostId.contains(pid)) {
                    row.insert(QStringLiteral("needs_you_excerpt"), latestBodyByPostId.value(pid));
                }
                needsYou.append(row);
            }
        }
    }

    for (const auto &pv : std::as_const(m_spacePosts)) {
        const QVariantMap pm = pv.toMap();
        const QString pid = pm.value(QStringLiteral("id")).toString().trimmed();
        if (pid.isEmpty() || needsYouPostIds.contains(pid)) {
            continue;
        }
        working.append(pm);
    }

    m_spaceNeedsYouItems = std::move(needsYou);
    m_spaceWorkingListPosts = std::move(working);
}

void AlkemioController::setSpacesSwitcherOpen(bool open) {
    const bool effective = m_activeSpaceLensId.isEmpty() ? true : open;
    if (m_spacesSwitcherOpen == effective) {
        return;
    }
    m_spacesSwitcherOpen = effective;
    emit spacesSwitcherChanged();
}

void AlkemioController::onSpacesRailClicked() {
    if (!m_preferences.experimentalSpacesEnabled) {
        return;
    }
    if (m_activeNavSection != QLatin1String("spaces")) {
        setActiveNavSection(QStringLiteral("spaces"));
        setSpacesSwitcherOpen(m_activeSpaceLensId.isEmpty());
        return;
    }
    if (m_activeSpaceLensId.isEmpty()) {
        setSpacesSwitcherOpen(true);
        return;
    }
    setSpacesSwitcherOpen(!m_spacesSwitcherOpen);
}

void AlkemioController::openSpacesSidebarSwitcher() {
    if (!m_preferences.experimentalSpacesEnabled) {
        return;
    }
    if (m_activeNavSection != QLatin1String("spaces")) {
        setActiveNavSection(QStringLiteral("spaces"));
    }
    setSpacesSwitcherOpen(true);
}

void AlkemioController::closeSpacesSidebarSwitcher() {
    if (!m_activeSpaceLensId.isEmpty()) {
        setSpacesSwitcherOpen(false);
    }
}

bool AlkemioController::isReviewParentExpanded(const QString &calloutId) const {
    const QString cid = calloutId.trimmed();
    return !cid.isEmpty() && m_expandedReviewCalloutIds.contains(cid);
}

void AlkemioController::setReviewParentExpanded(const QString &calloutId, bool expanded) {
    const QString cid = calloutId.trimmed();
    if (cid.isEmpty()) {
        return;
    }
    if (expanded) {
        m_expandedReviewCalloutIds.insert(cid);
    } else {
        m_expandedReviewCalloutIds.remove(cid);
    }
}

void AlkemioController::refreshSpaces() {
    if (!m_backend || !m_preferences.experimentalSpacesEnabled) {
        return;
    }
    loadCachedSpaces();
    m_spacesLoading = true;
    emit spacesChanged();
    const std::uint64_t gen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listMySpacesJson([self, gen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != gen) {
            return;
        }
        self->m_spacesLoading = false;
        if (res.isOk()) {
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (doc.isArray()) {
                const QVariantList nextSpaces = doc.array().toVariantList();
                QSet<QString> nextIds;
                for (const QVariant &sv : nextSpaces) {
                    const QString sid = sv.toMap().value(QStringLiteral("id")).toString().trimmed();
                    if (!sid.isEmpty()) {
                        nextIds.insert(sid);
                    }
                }
                if (!self->m_knownSpaceIds.isEmpty()) {
                    const QSet<QString> prevIds = self->m_knownSpaceIds;
                    for (const QString &oldId : prevIds) {
                        if (!nextIds.contains(oldId)) {
                            self->evictSpaceLocalState(oldId);
                        }
                    }
                }
                self->m_knownSpaceIds = std::move(nextIds);
                self->m_mySpaces = nextSpaces;
                self->rebuildPinnedSpaces();
            }
        }
        emit self->spacesChanged();
    });
    refreshContinueWorking();
}

void AlkemioController::refreshContinueWorking() {
    if (!m_backend) {
        return;
    }
    const std::uint64_t gen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listContinueWorkingJson(12, [self, gen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != gen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isArray()) {
            self->m_continueWorkingItems = doc.array().toVariantList();
            emit self->continueWorkingChanged();
        }
    });
}

void AlkemioController::activateSpaceLens(const QString &spaceId) {
    if (!m_preferences.experimentalSpacesEnabled) {
        return;
    }
    const QString sid = spaceId.trimmed();
    if (sid.isEmpty()) {
        clearSpaceLens();
        return;
    }
    if (m_activeNavSection != QLatin1String("spaces")) {
        setActiveNavSection(QStringLiteral("spaces"));
    }
    const bool wasForumActive = m_forumActive;
    const bool switchingSpace = (m_activeSpaceLensId != sid);
    if (wasForumActive) {
        closeSpaceDiscussion();
        m_forumActive = false;
        if (!switchingSpace) {
            // Returning from Forum directly to the SAME Space: restore saved Space post + Review state!
            m_activePostId = m_savedSpacePostIdBeforeForum;
            m_activePostDetail = m_savedSpacePostDetailBeforeForum;
            m_spaceReviewMode = m_savedSpaceReviewModeBeforeForum;
            m_activeResponseId = m_savedSpaceResponseIdBeforeForum;
            m_activeResponseDetail = m_savedSpaceResponseDetailBeforeForum;
            m_activePostResponses = m_savedSpacePostResponsesBeforeForum;
            emit activePostChanged();
            emit spaceReviewChanged();
        }
        m_savedSpacePostIdBeforeForum.clear();
        m_savedSpacePostDetailBeforeForum.clear();
        m_savedSpaceReviewModeBeforeForum = false;
        m_savedSpaceResponseIdBeforeForum.clear();
        m_savedSpaceResponseDetailBeforeForum.clear();
        m_savedSpacePostResponsesBeforeForum.clear();
        emit forumChanged();
    }
    if (m_spacesSwitcherOpen) {
        m_spacesSwitcherOpen = false;
        emit spacesSwitcherChanged();
    }
    if (switchingSpace) {
        // Release any active Discussion / Updates leases & docked Memo from the previous Space cleanly!
        closeDockedMemo();
        closeSpaceDiscussion();
        setNamedRoomInterestSlot(QStringLiteral("main-updates"), QString(), RoomKind::Updates);
        m_spaceUpdatesRoomId.clear();
        m_spaceUpdatesTimeline.setItems({});
        emit spaceUpdatesChanged();

        m_activeSpaceLensId = sid;
        m_activeSpaceDetail.clear();
        m_activeSpaceLensState.clear();
        m_lensStateLoaded = false;
        m_lensStateLoadFailed = false;
        ++m_lensStateGen;
        m_spaceVisibleStages.clear();
        m_activeSpaceStageId.clear();
        m_spaceScope = QStringLiteral("all");
        m_spacePosts.clear();
        m_spaceNeedsYouItems.clear();
        m_spaceWorkingListPosts.clear();
        m_spacePostsEndCursor.clear();
        m_spacePostsHasNextPage = false;
        m_spaceMembers.clear();
        ++m_spaceMembersGen;
        m_spaceMembersTerms.clear();
        m_spaceMembersEndCursor.clear();
        m_spaceMembersHasNextPage = false;
        m_spaceActivity.clear();
        m_activePostId.clear();
        m_activePostDetail.clear();
        m_spaceOutlineVisible = false;
        m_spaceWelcomeVisible = false;
        m_spaceReviewMode = false;
        m_activePostResponses.clear();
        m_postResponsesEndCursor.clear();
        m_postResponsesHasNextPage = false;
        m_activeResponseId.clear();
        m_activeResponseDetail.clear();

        emit activeSpaceChanged();
        emit spaceScopeChanged();
        emit spacePostsChanged();
        emit spaceMembersChanged();
        emit spaceActivityChanged();
        emit activePostChanged();
        emit spaceOutlineChanged();
        emit spaceWelcomeChanged();
        emit spaceReviewChanged();
    }

    fetchActiveSpaceDetail(sid);
    loadSpaceLensState(sid);
    fetchActiveSpacePosts(false);
    fetchActiveSpaceMembers(QString(), false);
    fetchActiveSpaceActivity();
    refreshSpaceDrafts(sid);
    refreshWatchedSpaceRooms(sid);
    syncSpaceLiveContext();
}

void AlkemioController::clearSpaceLens() {
    closeDockedMemo();
    closeSpaceDiscussion();
    setNamedRoomInterestSlot(QStringLiteral("main-updates"), QString(), RoomKind::Updates);
    m_spaceUpdatesRoomId.clear();
    m_spaceUpdatesTimeline.setItems({});
    emit spaceUpdatesChanged();

    m_activeSpaceLensId.clear();
    m_spacesSwitcherOpen = true;
    m_activeSpaceDetail.clear();
    m_activeSpaceLensState.clear();
    m_lensStateLoaded = false;
    m_lensStateLoadFailed = false;
    ++m_lensStateGen;
    m_spaceVisibleStages.clear();
    m_activeSpaceStageId.clear();
    m_spaceScope = QStringLiteral("all");
    m_spacePosts.clear();
    m_spaceNeedsYouItems.clear();
    m_spaceWorkingListPosts.clear();
    m_spacePostsEndCursor.clear();
    m_spacePostsHasNextPage = false;
    m_spaceMembers.clear();
    ++m_spaceMembersGen;
    m_spaceMembersTerms.clear();
    m_spaceMembersEndCursor.clear();
    m_spaceMembersHasNextPage = false;
    m_spaceActivity.clear();
    m_activePostId.clear();
    m_activePostDetail.clear();
    m_spaceOutlineVisible = false;
    m_spaceWelcomeVisible = false;
    m_spaceReviewMode = false;
    m_activePostResponses.clear();
    m_postResponsesEndCursor.clear();
    m_postResponsesHasNextPage = false;
    m_activeResponseId.clear();
    m_activeResponseDetail.clear();

    emit activeSpaceChanged();
    emit spacesSwitcherChanged();
    emit spaceScopeChanged();
    emit spacePostsChanged();
    emit spaceMembersChanged();
    emit spaceActivityChanged();
    emit activePostChanged();
    emit spaceOutlineChanged();
    emit spaceWelcomeChanged();
    emit spaceReviewChanged();
    syncSpaceLiveContext();
}

void AlkemioController::setSpaceScope(const QString &scope) {
    QString normalized = QStringLiteral("all");
    if (scope == QLatin1String("needs_you") ||
        scope == QLatin1String("posts") ||
        scope == QLatin1String("docs") ||
        scope == QLatin1String("updates")) {
        normalized = scope;
    }
    if (normalized == m_spaceScope) {
        return;
    }
    m_spaceScope = normalized;
    if (m_spaceScope == QLatin1String("updates")) {
        closeDockedMemo();
    }
    emit spaceScopeChanged();
    syncSpaceUpdatesInterest();
    if (m_spaceScope != QLatin1String("updates")) {
        fetchActiveSpacePosts();
    }
}

void AlkemioController::setSpaceStageId(const QString &stageId) {
    const QString normalized = stageId.trimmed();
    if (normalized == m_activeSpaceStageId) {
        return;
    }
    m_activeSpaceStageId = normalized;
    emit spaceScopeChanged();
    persistSpaceLensState();
    fetchActiveSpacePosts();
}

void AlkemioController::pinSpace(const QString &spaceId, bool pinned) {
    const QString sid = spaceId.trimmed();
    if (sid.isEmpty() || !m_backend) {
        return;
    }
    // Local pin ONLY — NEVER subscribes to any Matrix room!
    for (int i = 0; i < m_mySpaces.size(); ++i) {
        QVariantMap sm = m_mySpaces.at(i).toMap();
        if (sm.value(QStringLiteral("id")).toString() == sid) {
            sm.insert(QStringLiteral("is_pinned_local"), pinned);
            m_mySpaces[i] = sm;
            break;
        }
    }
    rebuildPinnedSpaces();
    if (m_activeSpaceLensId == sid && !m_activeSpaceDetail.isEmpty()) {
        QVariantMap summary = m_activeSpaceDetail.value(QStringLiteral("summary")).toMap();
        summary.insert(QStringLiteral("is_pinned_local"), pinned);
        m_activeSpaceDetail.insert(QStringLiteral("summary"), summary);
        emit activeSpaceChanged();
    }
    emit spacesChanged();

    const std::uint64_t gen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->pinSpace(sid, pinned, [self, gen](BackendResult<Unit> res) {
        if (!self || self->m_sessionGen != gen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            self->refreshSpaces();
        }
    });
}

void AlkemioController::setSpaceOutlineVisible(bool visible) {
    if (m_spaceOutlineVisible == visible) {
        return;
    }
    m_spaceOutlineVisible = visible;
    emit spaceOutlineChanged();
    if (m_spaceOutlineVisible && !m_activeSpaceLensId.isEmpty() && m_spaceMembers.isEmpty()) {
        fetchActiveSpaceMembers();
    }
}

void AlkemioController::openSpaceOutline() {
    setSpaceOutlineVisible(true);
}

void AlkemioController::closeSpaceOutline() {
    setSpaceOutlineVisible(false);
}

void AlkemioController::dismissSpaceWelcome() {
    if (m_spaceWelcomeVisible) {
        m_spaceWelcomeVisible = false;
        emit spaceWelcomeChanged();
    }
    const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
    persistSpaceLensState(nowMs);
}

void AlkemioController::selectSpacePost(const QString &postId, bool userInitiated) {
    const QString pid = postId.trimmed();
    if (pid.isEmpty()) {
        closeSpacePost();
        return;
    }
    // User-initiated post clicks ALWAYS close any open Discussion drawer;
    // system auto-select (`userInitiated == false`) NEVER disturbs an open Discussion drawer!
    if (userInitiated && m_spaceDiscussionVisible) {
        closeSpaceDiscussion();
    }
    if (m_spaceReviewMode) {
        exitReviewMode();
    }
    m_activePostId = pid;
    // Instant local preview from cached posts list while fetching full detail
    for (const auto &pv : std::as_const(m_spacePosts)) {
        const QVariantMap pm = pv.toMap();
        if (pm.value(QStringLiteral("id")).toString() == pid) {
            m_activePostDetail = pm;
            break;
        }
    }
    emit activePostChanged();
    persistSpaceLensState();
    syncSpaceLiveContext();

    if (!m_backend) {
        return;
    }
    const std::uint64_t gen = ++m_spacePostDetailGen;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->getPostDetailJson(pid, [self, gen, sessionGen, pid](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || gen != self->m_spacePostDetailGen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isObject()) {
            self->m_activePostDetail = doc.object().toVariantMap();
            emit self->activePostChanged();
            const QString title = self->m_activePostDetail.value(QStringLiteral("title")).toString();
            const QString spaceId = self->m_activePostDetail.value(QStringLiteral("space_id")).toString();
            const QString spaceTitle = self->m_activePostDetail.value(QStringLiteral("space_title")).toString();
            self->recordRecentWork(pid, QStringLiteral("post"), title, spaceId, spaceTitle);
        }
    });
}

void AlkemioController::closeSpacePost() {
    closeSpaceDiscussion();
    if (m_spaceReviewMode) {
        exitReviewMode();
    }
    if (!m_activePostId.isEmpty() || !m_activePostDetail.isEmpty()) {
        m_activePostId.clear();
        m_activePostDetail.clear();
        emit activePostChanged();
        syncSpaceLiveContext();
    }
}

void AlkemioController::enterReviewMode(const QString &postId) {
    const QString pid = postId.trimmed().isEmpty() ? m_activePostId : postId.trimmed();
    if (pid.isEmpty() || !m_backend) {
        return;
    }
    if (m_activePostId != pid) {
        selectSpacePost(pid);
    }
    m_spaceReviewMode = true;
    m_activePostResponses.clear();
    m_postResponsesEndCursor.clear();
    m_postResponsesHasNextPage = false;
    m_activeResponseId.clear();
    m_activeResponseDetail.clear();
    emit spaceReviewChanged();
    fetchPostResponses(pid, false);
}

void AlkemioController::fetchPostResponses(const QString &postId, bool loadMore) {
    if (postId.isEmpty() || !m_backend) {
        return;
    }
    if (loadMore && (!m_postResponsesHasNextPage || m_postResponsesEndCursor.isEmpty())) {
        return;
    }
    const QString cursor = loadMore ? m_postResponsesEndCursor : QString();
    const std::uint64_t gen = ++m_spaceResponsesGen;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listPostResponsesJson(
        postId, false, QStringLiteral("newest"), 50, cursor,
        [self, gen, sessionGen, loadMore](BackendResult<QString> res) {
            if (!self || self->m_sessionGen != sessionGen || gen != self->m_spaceResponsesGen) {
                return;
            }
            if (!res.isOk()) {
                self->showErrorToast(*res.error);
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
                return;
            }
            const QJsonObject obj = doc.object();
            const QVariantList pageItems = obj.value(QStringLiteral("items")).toArray().toVariantList();
            self->m_postResponsesHasNextPage = obj.value(QStringLiteral("has_next_page")).toBool();
            self->m_postResponsesEndCursor = obj.value(QStringLiteral("end_cursor")).toString();
            if (!loadMore) {
                self->m_activePostResponses = pageItems;
                if (!self->m_activePostResponses.isEmpty()) {
                    const QVariantMap first = self->m_activePostResponses.first().toMap();
                    self->m_activeResponseId = first.value(QStringLiteral("id")).toString();
                    self->m_activeResponseDetail = first;
                }
            } else {
                QSet<QString> seen;
                for (const auto &ex : std::as_const(self->m_activePostResponses)) {
                    seen.insert(ex.toMap().value(QStringLiteral("id")).toString());
                }
                for (const auto &it : pageItems) {
                    const QString id = it.toMap().value(QStringLiteral("id")).toString();
                    if (!seen.contains(id)) {
                        seen.insert(id);
                        self->m_activePostResponses.append(it);
                    }
                }
            }
            emit self->spaceReviewChanged();
            // ui-qa R3 blocker: entering Review Mode while Discussion is open MUST rebind to Response 1!
            if (!loadMore && self->m_spaceReviewMode && self->m_spaceDiscussionVisible) {
                self->rebindDiscussionForActiveResponse();
            }
        });
}

void AlkemioController::exitReviewMode() {
    if (!m_spaceReviewMode && m_activePostResponses.isEmpty()) {
        return;
    }
    const bool wasDiscussionOpen = m_spaceDiscussionVisible;
    m_spaceReviewMode = false;
    m_activePostResponses.clear();
    m_postResponsesEndCursor.clear();
    m_postResponsesHasNextPage = false;
    m_activeResponseId.clear();
    m_activeResponseDetail.clear();
    emit spaceReviewChanged();

    // ui-qa R3 blocker: exiting Review Mode while Discussion is open MUST rebind back to parent post
    // (or close cleanly if parent post has no discussion room), balancing RoomInterest leases!
    if (wasDiscussionOpen) {
        const QString parentRoomId = m_activePostDetail.value(QStringLiteral("room")).toMap()
                                         .value(QStringLiteral("id")).toString().trimmed();
        if (parentRoomId.isEmpty()) {
            closeSpaceDiscussion();
        } else {
            const QString parentTitle = m_activePostDetail.value(QStringLiteral("title")).toString();
            if (parentRoomId != m_spaceDiscussionRoomId || parentTitle != m_spaceDiscussionTitle) {
                openSpaceDiscussion(parentRoomId,
                                    parentTitle.isEmpty() ? QStringLiteral("Comments") : parentTitle,
                                    QStringLiteral("comments"));
            }
        }
    }
}

void AlkemioController::selectSpaceResponse(const QString &responseId) {
    const QString rid = responseId.trimmed();
    if (rid.isEmpty()) {
        return;
    }
    for (const auto &rv : std::as_const(m_activePostResponses)) {
        const QVariantMap rm = rv.toMap();
        if (rm.value(QStringLiteral("id")).toString() == rid) {
            m_activeResponseId = rid;
            m_activeResponseDetail = rm;
            emit spaceReviewChanged();
            persistSpaceLensState();
            rebindDiscussionForActiveResponse();
            return;
        }
    }
}

void AlkemioController::stepSpaceResponse(int delta) {
    if (m_activePostResponses.isEmpty()) {
        return;
    }
    const int cur = activeResponseIndex();
    const int nextIdx = qBound(0, (cur < 0 ? 0 : cur) + delta, static_cast<int>(m_activePostResponses.size()) - 1);
    const QVariantMap rm = m_activePostResponses.at(nextIdx).toMap();
    m_activeResponseId = rm.value(QStringLiteral("id")).toString();
    m_activeResponseDetail = rm;
    emit spaceReviewChanged();
    persistSpaceLensState();
    rebindDiscussionForActiveResponse();
}

void AlkemioController::rebindDiscussionForActiveResponse() {
    if (!m_spaceDiscussionVisible) {
        return;
    }
    const QString nextRoomId = m_activeResponseDetail.value(QStringLiteral("room")).toMap()
                                   .value(QStringLiteral("id")).toString().trimmed();
    if (nextRoomId.isEmpty()) {
        closeSpaceDiscussion();
        return;
    }
    const QString nextTitle = m_activeResponseDetail.value(QStringLiteral("title")).toString();
    if (nextRoomId != m_spaceDiscussionRoomId || nextTitle != m_spaceDiscussionTitle) {
        openSpaceDiscussion(nextRoomId, nextTitle.isEmpty() ? QStringLiteral("Comments") : nextTitle,
                            QStringLiteral("comments"));
    }
}

int AlkemioController::activeResponseIndex() const {
    if (m_activeResponseId.isEmpty()) {
        return -1;
    }
    for (int i = 0; i < m_activePostResponses.size(); ++i) {
        if (m_activePostResponses.at(i).toMap().value(QStringLiteral("id")).toString() == m_activeResponseId) {
            return i;
        }
    }
    return -1;
}

void AlkemioController::submitPollVote(const QString &postId, const QStringList &optionIds) {
    const QString pid = postId.trimmed();
    if (pid.isEmpty() || optionIds.isEmpty() || !m_backend) {
        emit pollVoteFinished(pid, false);
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->votePollJson(pid, optionIds, [self, sessionGen, pid](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            emit self->pollVoteFinished(pid, false);
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isObject()) {
            const QVariantMap updated = doc.object().toVariantMap();
            if (self->m_activePostId == pid) {
                self->m_activePostDetail = updated;
                emit self->activePostChanged();
            }
            for (int i = 0; i < self->m_spacePosts.size(); ++i) {
                if (self->m_spacePosts.at(i).toMap().value(QStringLiteral("id")).toString() == pid) {
                    self->m_spacePosts[i] = updated;
                    self->rebuildSpaceNeedsYouAndWorkingList();
                    emit self->spacePostsChanged();
                    break;
                }
            }
            self->m_activityPollCacheById.insert(pid, updated);
            for (int i = 0; i < self->m_activityOpenPolls.size(); ++i) {
                if (self->m_activityOpenPolls.at(i).toMap().value(QStringLiteral("id")).toString() == pid) {
                    self->m_activityOpenPolls[i] = updated;
                    self->m_notifications.setOpenPolls(self->m_activityOpenPolls);
                    emit self->activityOpenPollsChanged();
                    emit self->selectedNotificationChanged();
                    break;
                }
            }
            self->m_notifications.markPollVotedLocally(pid);
            const QString pollQueueId = QStringLiteral("poll:") + pid;
            if (self->m_activityQueueSnapshotIds.removeAll(pollQueueId) > 0) {
                emit self->selectedNotificationChanged();
            }
        }
        emit self->pollVoteFinished(pid, true);
    });
}

void AlkemioController::joinActiveSpace() {
    if (m_activeSpaceLensId.isEmpty() || !m_backend) {
        return;
    }
    const QString sid = m_activeSpaceLensId;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->joinSpace(sid, [self, sessionGen, sid](BackendResult<Unit> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        self->fetchActiveSpaceDetail(sid);
        self->refreshSpaces();
    });
}

void AlkemioController::respondToSpaceInvitation(const QString &requestId,
                                                 const QString &event,
                                                 const QString &notificationId) {
    const QString rid = requestId.trimmed();
    const QString ev = event.trimmed();
    if (rid.isEmpty() || ev.isEmpty() || !m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->respondToMembershipRequest(
        rid, ev, [self, sessionGen, rid, notificationId](BackendResult<Unit> res) {
            if (!self || self->m_sessionGen != sessionGen) {
                return;
            }
            if (!res.isOk()) {
                self->showErrorToast(*res.error);
                return;
            }
            // Opus R3 #2: MUST invoke server `markAlkemioNotificationsRead` BEFORE marking locally!
            const QString targetNotifId = !notificationId.isEmpty()
                                              ? notificationId
                                              : self->m_notifications.notificationIdForRequest(rid);
            if (!targetNotifId.isEmpty()) {
                self->markNotificationRead(targetNotifId);
            }
            self->m_notifications.markRequestRespondedLocally(rid);
            const bool removedFromSnapshot =
                !targetNotifId.isEmpty() && self->m_activityQueueSnapshotIds.removeAll(targetNotifId) > 0;
            if (removedFromSnapshot || (!targetNotifId.isEmpty() && self->m_selectedNotificationId == targetNotifId)) {
                emit self->selectedNotificationChanged();
            }
            self->refreshNotificationsFeed(false);
            self->refreshSpaces();
            if (!self->m_activeSpaceLensId.isEmpty()) {
                self->fetchActiveSpaceDetail(self->m_activeSpaceLensId);
            }
        });
}

void AlkemioController::openContinueWorkingItem(const QVariantMap &item) {
    const QString kind = item.value(QStringLiteral("kind")).toString();
    const QString oid = item.value(QStringLiteral("object_id")).toString();
    const QString title = item.value(QStringLiteral("title")).toString();
    const QString spaceId = item.value(QStringLiteral("space_id")).toString();
    if (oid.isEmpty()) {
        return;
    }
    if (item.value(QStringLiteral("is_local_draft")).toBool()) {
        openDraftInComposer(oid);
        return;
    }
    if (kind == QLatin1String("space")) {
        activateSpaceLens(oid);
        return;
    }
    if (kind == QLatin1String("memo")) {
        openDocument(oid, QStringLiteral("memo"), title);
        return;
    }
    if (kind == QLatin1String("whiteboard")) {
        openDocument(oid, QStringLiteral("whiteboard"), title);
        return;
    }
    if (kind == QLatin1String("office_doc") || isOfficeDocKind(kind)) {
        openDocument(oid, isOfficeDocKind(kind) ? kind : QStringLiteral("office_sheet"), title);
        return;
    }
    if (kind == QLatin1String("pdf")) {
        openDocument(oid, QStringLiteral("pdf"), title);
        return;
    }
    if (!spaceId.isEmpty()) {
        activateSpaceLens(spaceId);
    }
    if (kind == QLatin1String("post") || kind == QLatin1String("response")) {
        selectSpacePost(oid);
    }
}

void AlkemioController::openSpaceDocument(const QString &documentId,
                                          const QString &docType,
                                          const QString &title,
                                          const QString &webUrl,
                                          const QString &discussionRoomId) {
    const QString docId = documentId.trimmed();
    const QString type = docType.trimmed().toLower();
    if (docId.isEmpty()) {
        if (!webUrl.trimmed().isEmpty()) {
            openLink(webUrl);
        }
        return;
    }
    const QString spaceTitle = m_activeSpaceDetail.value(QStringLiteral("summary")).toMap()
                                   .value(QStringLiteral("display_name")).toString();
    if (type == QLatin1String("whiteboard")) {
        recordRecentWork(docId, QStringLiteral("whiteboard"), title, m_activeSpaceLensId, spaceTitle);
    } else if (type == QLatin1String("memo")) {
        recordRecentWork(docId, QStringLiteral("memo"), title, m_activeSpaceLensId, spaceTitle);
    } else if (isOfficeDocKind(type)) {
        recordRecentWork(docId, QStringLiteral("office_doc"), title, m_activeSpaceLensId, spaceTitle);
    } else if (type == QLatin1String("pdf")) {
        recordRecentWork(docId, QStringLiteral("pdf"), title, m_activeSpaceLensId, spaceTitle);
    }
    // Single DRY entrypoint for Memo, Whiteboard, Collabora Office, and Native PDF!
    openDocument(docId, type, title, webUrl, discussionRoomId);
}

void AlkemioController::openWopiDocument(const QString &documentId,
                                         const QString &docType,
                                         const QString &title,
                                         const QString &webUrl,
                                         const QString &discussionRoomId) {
    const QString docId = documentId.trimmed();
    if (docId.isEmpty()) {
        return;
    }
    if (auto *existing = m_wopiControllers.value(docId, nullptr)) {
        existing->updateContext(title, docType, webUrl, discussionRoomId);
        emit documentWindowRequested(docId);
        return;
    }
    QPointer<AlkemioController> self(this);
    auto *wopi = new WopiDocumentController(
        m_backend.get(),
        docId,
        title,
        docType,
        webUrl,
        discussionRoomId,
        [self](const QString &url) {
            if (self) {
                self->openExternalUrl(url);
            }
        },
        this);
    m_wopiControllers.insert(docId, wopi);
    emit openDocumentIdsChanged();
    emit documentWindowRequested(docId);
    wopi->reloadSession();
}

void AlkemioController::openPdfDocument(const QString &documentId,
                                        const QString &title,
                                        const QString &webUrl,
                                        const QString &discussionRoomId) {
    const QString docId = documentId.trimmed();
    if (docId.isEmpty()) {
        return;
    }
    if (auto *existing = m_pdfControllers.value(docId, nullptr)) {
        existing->updateContext(title, webUrl, discussionRoomId);
        emit documentWindowRequested(docId);
        return;
    }
    QPointer<AlkemioController> self(this);
    auto *pdf = new PdfDocumentController(
        m_backend.get(),
        docId,
        title,
        webUrl,
        discussionRoomId,
        [self](const QString &url) {
            if (self) {
                self->openExternalUrl(url);
            }
        },
        this);
    m_pdfControllers.insert(docId, pdf);
    emit openDocumentIdsChanged();
    emit documentWindowRequested(docId);
    pdf->reloadPdf();
}

void AlkemioController::openSpaceDiscussion(const QString &roomId,
                                            const QString &title,
                                            const QString &roomKind) {
    const QString rid = roomId.trimmed();
    if (rid.isEmpty()) {
        return;
    }
    const RoomKind kind = (roomKind == QLatin1String("updates"))
                              ? RoomKind::Updates
                              : (roomKind == QLatin1String("discussion") ? RoomKind::Discussion : RoomKind::Comments);
    m_spaceDiscussionShowingContextSlice = false;
    m_spaceDiscussionHighlightedMessageId.clear();
    m_spaceDiscussionContextStartToken.clear();
    m_spaceDiscussionContextEndToken.clear();
    m_spaceDiscussionRoomId = rid;
    m_spaceDiscussionTitle = title.isEmpty() ? QStringLiteral("Discussion") : title;
    m_spaceDiscussionVisible = true;
    if (m_backend) {
        m_spaceDiscussionTimeline.setItems(m_backend->cachedTimeline(rid));
    }
    setNamedRoomInterestSlot(QStringLiteral("main"), rid, kind);
    hydrateRoomWatchedState(rid);
    emit spaceDiscussionChanged();
    emit watchedRoomsChanged();
}

void AlkemioController::closeSpaceDiscussion() {
    ++m_spaceContextGen;
    setNamedRoomInterestSlot(QStringLiteral("main"), QString(), RoomKind::Comments);
    const bool hadState = m_spaceDiscussionVisible || !m_spaceDiscussionRoomId.isEmpty() ||
                          !m_spaceDiscussionHighlightedMessageId.isEmpty();
    m_spaceDiscussionVisible = false;
    m_spaceDiscussionShowingContextSlice = false;
    m_spaceDiscussionRoomId.clear();
    m_spaceDiscussionTitle.clear();
    m_spaceDiscussionHighlightedMessageId.clear();
    m_spaceDiscussionContextStartToken.clear();
    m_spaceDiscussionContextEndToken.clear();
    m_spaceDiscussionDraftPrefill.clear();
    m_spaceDiscussionTimeline.setItems({});
    if (hadState) {
        emit spaceDiscussionChanged();
    }
}

void AlkemioController::quoteInSpaceDiscussion(const QString &quoteText,
                                               const QString &roomId,
                                               const QString &title) {
    const QString cleaned = quoteText.trimmed();
    if (cleaned.isEmpty()) {
        return;
    }
    if (!m_spaceDiscussionVisible || m_spaceDiscussionRoomId != roomId.trimmed()) {
        openSpaceDiscussion(roomId, title, QStringLiteral("comments"));
    }
    const QString prefill = QStringLiteral("> %1\n\n").arg(cleaned);
    m_spaceDiscussionDraftPrefill = prefill;
    emit spaceDiscussionChanged();
    emit spaceDiscussionQuoteRequested(prefill);
}

void AlkemioController::sendSpaceDiscussionMessage(const QString &text) {
    if (!m_backend || !m_spaceDiscussionVisible || m_spaceDiscussionRoomId.isEmpty()) {
        emit spaceDiscussionSendFinished(false);
        return;
    }
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty()) {
        emit spaceDiscussionSendFinished(false);
        return;
    }
    const QString targetRoom = m_spaceDiscussionRoomId;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->sendTextMessage(
        targetRoom, trimmed, QString(),
        [self, sessionGen, targetRoom](BackendResult<TimelineItemDto> res) {
            if (!self) {
                return;
            }
            if (sessionGen != self->m_sessionGen || !res.isOk()) {
                if (res.error) {
                    self->showErrorToast(*res.error);
                }
                emit self->spaceDiscussionSendFinished(false);
                return;
            }
            self->m_spaceDiscussionShowingContextSlice = false;
            if (self->m_spaceDiscussionVisible && self->m_spaceDiscussionRoomId == targetRoom && self->m_backend) {
                self->m_spaceDiscussionTimeline.setItems(self->m_backend->cachedTimeline(targetRoom));
            }
            emit self->spaceDiscussionSendFinished(true);
        });
}

void AlkemioController::sendSpaceUpdatesMessage(const QString &text) {
    if (!m_backend || m_spaceUpdatesRoomId.isEmpty()) {
        emit spaceUpdatesSendFinished(false);
        return;
    }
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty()) {
        emit spaceUpdatesSendFinished(false);
        return;
    }
    const QString targetRoom = m_spaceUpdatesRoomId;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->sendTextMessage(
        targetRoom, trimmed, QString(),
        [self, sessionGen, targetRoom](BackendResult<TimelineItemDto> res) {
            if (!self) {
                return;
            }
            if (sessionGen != self->m_sessionGen || !res.isOk()) {
                if (res.error) {
                    self->showErrorToast(*res.error);
                }
                emit self->spaceUpdatesSendFinished(false);
                return;
            }
            if (self->m_spaceUpdatesRoomId == targetRoom && self->m_backend) {
                self->m_spaceUpdatesTimeline.setItems(self->m_backend->cachedTimeline(targetRoom));
            }
            emit self->spaceUpdatesSendFinished(true);
        });
}

void AlkemioController::openCommentDeepLink(const QString &roomId,
                                            const QString &eventId,
                                            const QString &spaceId,
                                            const QString &postId,
                                            const QString &title) {
    if (!m_preferences.experimentalSpacesEnabled) {
        if (!m_selectedNotificationId.isEmpty()) {
            const auto notif = m_notifications.notificationById(m_selectedNotificationId);
            if (notif && !notif->browserUrl.trimmed().isEmpty()) {
                openExternalUrl(notif->browserUrl.trimmed());
                return;
            }
        }
        const QString sid = spaceId.trimmed();
        if (!sid.isEmpty()) {
            QString base = m_serverUrl.trimmed();
            while (base.endsWith(QLatin1Char('/'))) {
                base.chop(1);
            }
            if (!base.isEmpty()) {
                const QString pid = postId.trimmed();
                openExternalUrl(pid.isEmpty()
                                    ? QStringLiteral("%1/spaces/%2").arg(base, sid)
                                    : QStringLiteral("%1/spaces/%2/posts/%3").arg(base, sid, pid));
            }
        }
        return;
    }
    const QString rid = roomId.trimmed();
    const QString eid = eventId.trimmed();
    if (rid.isEmpty() || !m_backend) {
        return;
    }
    // Capture a Return strip target when jumping from Activity or Chats into a Space comment thread
    if (m_activeNavSection == QLatin1String("notifications")) {
        m_returnTarget = {
            {QStringLiteral("title"), QStringLiteral("Activity")},
            {QStringLiteral("navSection"), QStringLiteral("notifications")},
            {QStringLiteral("notificationId"), m_selectedNotificationId},
        };
        emit returnTargetChanged();
    } else if (m_activeNavSection == QLatin1String("chats") && !m_selectedRoomId.isEmpty()) {
        m_returnTarget = {
            {QStringLiteral("title"), selectedRoomTitle()},
            {QStringLiteral("navSection"), QStringLiteral("chats")},
            {QStringLiteral("roomId"), m_selectedRoomId},
        };
        emit returnTargetChanged();
    }

    if (!spaceId.trimmed().isEmpty()) {
        activateSpaceLens(spaceId.trimmed());
    } else if (m_activeNavSection != QLatin1String("spaces")) {
        setActiveNavSection(QStringLiteral("spaces"));
    }
    if (!postId.trimmed().isEmpty()) {
        selectSpacePost(postId.trimmed(), /*userInitiated=*/false);
    }

    m_spaceDiscussionRoomId = rid;
    m_spaceDiscussionTitle = title.isEmpty() ? QStringLiteral("Comments") : title;
    m_spaceDiscussionVisible = true;
    m_spaceDiscussionHighlightedMessageId = eid;
    m_spaceDiscussionShowingContextSlice = !eid.isEmpty();
    setNamedRoomInterestSlot(QStringLiteral("main"), rid, RoomKind::Comments);
    emit spaceDiscussionChanged();

    if (eid.isEmpty()) {
        m_spaceDiscussionTimeline.setItems(m_backend->cachedTimeline(rid));
        return;
    }

    const std::uint64_t ctxGen = ++m_spaceContextGen;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->fetchRoomMessageContext(
        rid, eid, 20, [self, ctxGen, sessionGen, rid, eid](BackendResult<RoomMessageContextPageDto> res) {
            if (!self || self->m_sessionGen != sessionGen || ctxGen != self->m_spaceContextGen) {
                return;
            }
            if (!res.isOk()) {
                self->showErrorToast(*res.error);
                if (self->m_backend) {
                    self->m_spaceDiscussionTimeline.setItems(self->m_backend->cachedTimeline(rid));
                }
                return;
            }
            self->m_spaceDiscussionContextStartToken = res.value->startToken;
            self->m_spaceDiscussionContextEndToken = res.value->endToken;
            self->m_spaceDiscussionHighlightedMessageId = eid;
            self->m_spaceDiscussionTimeline.setItems(res.value->items);
            emit self->spaceDiscussionChanged();
        });
}

void AlkemioController::openSpaceFromNotification(const QString &spaceId,
                                                  const QString &postId,
                                                  const QString &notificationId) {
    const QString sid = spaceId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    const QString trimmedNotif = notificationId.trimmed();
    if (!trimmedNotif.isEmpty() && !trimmedNotif.startsWith(QLatin1String("poll:"))) {
        markNotificationRead(trimmedNotif);
    }
    if (!m_preferences.experimentalSpacesEnabled) {
        const QString lookupId = trimmedNotif.isEmpty() ? m_selectedNotificationId : trimmedNotif;
        if (!lookupId.isEmpty()) {
            const auto notif = m_notifications.notificationById(lookupId);
            if (notif && !notif->browserUrl.trimmed().isEmpty()) {
                openExternalUrl(notif->browserUrl.trimmed());
                return;
            }
        }
        QString base = m_serverUrl.trimmed();
        while (base.endsWith(QLatin1Char('/'))) {
            base.chop(1);
        }
        if (!base.isEmpty()) {
            const QString pid = postId.trimmed();
            openExternalUrl(pid.isEmpty()
                                ? QStringLiteral("%1/spaces/%2").arg(base, sid)
                                : QStringLiteral("%1/spaces/%2/posts/%3").arg(base, sid, pid));
        }
        return;
    }
    if (m_activeNavSection == QLatin1String("notifications")) {
        m_returnTarget = {
            {QStringLiteral("title"), QStringLiteral("Activity")},
            {QStringLiteral("navSection"), QStringLiteral("notifications")},
            {QStringLiteral("notificationId"), notificationId.trimmed().isEmpty() ? m_selectedNotificationId : notificationId.trimmed()},
        };
        emit returnTargetChanged();
    }
    activateSpaceLens(sid);
    if (!postId.trimmed().isEmpty()) {
        selectSpacePost(postId.trimmed());
    }
}

bool AlkemioController::activityQueueActive() const {
    return !m_selectedNotificationId.isEmpty() &&
           !m_activityQueueSnapshotIds.isEmpty() &&
           m_activityQueueSnapshotIds.contains(m_selectedNotificationId);
}

int AlkemioController::activityQueueIndex() const {
    if (m_selectedNotificationId.isEmpty()) {
        return -1;
    }
    if (!m_activityQueueSnapshotIds.isEmpty()) {
        return m_activityQueueSnapshotIds.indexOf(m_selectedNotificationId);
    }
    const QStringList queue = m_notifications.needsYouIds();
    return queue.isEmpty() ? -1 : queue.indexOf(m_selectedNotificationId);
}

int AlkemioController::activityQueueTotal() const {
    if (activityQueueActive()) {
        return static_cast<int>(m_activityQueueSnapshotIds.size());
    }
    return m_notifications.needsYouCount();
}

void AlkemioController::activityQueueNext() {
    if (m_activityQueueSnapshotIds.isEmpty() || !m_activityQueueSnapshotIds.contains(m_selectedNotificationId)) {
        const QStringList live = m_notifications.needsYouIds();
        if (live.isEmpty()) {
            clearNotificationSelection();
            return;
        }
        m_activityQueueSnapshotIds = live;
        selectNotification(m_activityQueueSnapshotIds.first());
        return;
    }
    const int idx = m_activityQueueSnapshotIds.indexOf(m_selectedNotificationId);
    if (idx >= 0 && idx + 1 < m_activityQueueSnapshotIds.size()) {
        selectNotification(m_activityQueueSnapshotIds.at(idx + 1));
    } else {
        // Reached end of queue — close cleanly without discarding unvoted polls/invitations.
        activityQueueDone();
    }
}

void AlkemioController::activityQueueDone() {
    // Blocker #2: `Done` ONLY closes the queue reader — NEVER marks unacted polls or invitations
    // completed/erased! Unvoted polls & unanswered invitations stay visible until genuinely acted on.
    clearNotificationSelection();
}

void AlkemioController::returnToPreviousContext() {
    if (m_returnTarget.isEmpty()) {
        return;
    }
    const QVariantMap target = m_returnTarget;
    clearReturnTarget();
    const QString nav = target.value(QStringLiteral("navSection")).toString();
    if (nav == QLatin1String("notifications")) {
        setActiveNavSection(QStringLiteral("notifications"));
        const QString nid = target.value(QStringLiteral("notificationId")).toString();
        if (!nid.isEmpty()) {
            selectNotification(nid);
        }
    } else if (nav == QLatin1String("chats")) {
        setActiveNavSection(QStringLiteral("chats"));
        const QString rid = target.value(QStringLiteral("roomId")).toString();
        if (!rid.isEmpty()) {
            selectRoom(rid);
        }
    }
}

void AlkemioController::clearReturnTarget() {
    if (!m_returnTarget.isEmpty()) {
        m_returnTarget.clear();
        emit returnTargetChanged();
    }
}

void AlkemioController::searchSpaceMembers(const QString &terms) {
    fetchActiveSpaceMembers(terms, false);
}

void AlkemioController::loadMoreSpacePosts() {
    fetchActiveSpacePosts(true);
}

void AlkemioController::loadMorePostResponses() {
    if (!m_activePostId.isEmpty()) {
        fetchPostResponses(m_activePostId, true);
    }
}

void AlkemioController::loadMoreSpaceMembers() {
    fetchActiveSpaceMembers(m_spaceMembersTerms, true);
}

void AlkemioController::seedActivityStillOpenForDemo() {
    if (!m_backend || !m_backend->isSimulatedCallsBackend()) {
        return;
    }
    m_backend->seedActivityStillOpenItemForDemo();
    refreshNotificationsFeed(false);
    refreshActivityOpenPolls();
}

void AlkemioController::seedActivityOfficeAndPdfForDemo() {
    if (!m_backend || !m_backend->isSimulatedCallsBackend()) {
        return;
    }
    m_backend->seedActivityOfficeAndPdfForDemo();
    refreshNotificationsFeed(false);
    refreshActivityOpenPolls();
}

void AlkemioController::refreshActivityOpenPolls() {
    if (!m_backend || !m_preferences.experimentalSpacesEnabled) {
        return;
    }
    if (m_mySpaces.isEmpty()) {
        loadCachedSpaces();
    }
    QString targetSpaceId;
    for (const auto &sv : std::as_const(m_pinnedSpaces)) {
        const QString id = sv.toMap().value(QStringLiteral("id")).toString();
        if (!id.isEmpty()) {
            targetSpaceId = id;
            break;
        }
    }
    if (targetSpaceId.isEmpty() && !m_mySpaces.isEmpty()) {
        targetSpaceId = m_mySpaces.first().toMap().value(QStringLiteral("id")).toString();
    }
    if (targetSpaceId.isEmpty()) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listSpacePostsJson(
        targetSpaceId, QString(), {QStringLiteral("poll")}, QStringLiteral("newest"), 10, QString(),
        [self, sessionGen](BackendResult<QString> res) {
            if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
                return;
            }
            QVariantList openPolls;
            const QVariantList items = doc.object().value(QStringLiteral("items")).toArray().toVariantList();
            for (const auto &pv : items) {
                const QVariantMap pm = pv.toMap();
                const QVariantMap poll = pm.value(QStringLiteral("poll")).toMap();
                if (poll.value(QStringLiteral("status")).toString() == QLatin1String("open")) {
                    const QString pid = pm.value(QStringLiteral("id")).toString().trimmed();
                    if (!pid.isEmpty()) {
                        self->m_activityPollCacheById.insert(pid, pm);
                    }
                    openPolls.append(pm);
                }
            }
            self->m_activityOpenPolls = std::move(openPolls);
            self->m_notifications.setOpenPolls(self->m_activityOpenPolls);
            emit self->activityOpenPollsChanged();
        });
}

void AlkemioController::fetchActiveSpaceDetail(const QString &spaceId) {
    if (!m_backend || spaceId.isEmpty()) {
        return;
    }
    const std::uint64_t gen = ++m_spaceDetailGen;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->getSpaceDetailJson(spaceId, [self, gen, sessionGen, spaceId](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || gen != self->m_spaceDetailGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isObject()) {
            return;
        }
        self->m_activeSpaceDetail = doc.object().toVariantMap();
        // Filter out `is_hidden` stages (ADR-0018: skip hidden stages in native selector & outline)
        QVariantList visibleStages;
        const QVariantList rawStages = self->m_activeSpaceDetail.value(QStringLiteral("stages")).toList();
        for (const auto &sv : rawStages) {
            const QVariantMap sm = sv.toMap();
            if (!sm.value(QStringLiteral("is_hidden")).toBool()) {
                visibleStages.append(sm);
            }
        }
        self->m_spaceVisibleStages = std::move(visibleStages);
        self->m_spaceUpdatesRoomId = self->m_activeSpaceDetail.value(QStringLiteral("updates_room_id")).toString();
        self->syncSpaceNameLookupToNotifications();
        emit self->activeSpaceChanged();
        emit self->spaceUpdatesChanged();
        self->syncSpaceUpdatesInterest();

        const QString title = self->m_activeSpaceDetail.value(QStringLiteral("summary")).toMap()
                                  .value(QStringLiteral("display_name")).toString();
        self->recordRecentWork(spaceId, QStringLiteral("space"), title, spaceId, title);
    });
}

void AlkemioController::fetchActiveSpacePosts(bool loadMore) {
    if (!m_backend || m_activeSpaceLensId.isEmpty()) {
        return;
    }
    if (loadMore && (!m_spacePostsHasNextPage || m_spacePostsEndCursor.isEmpty())) {
        return;
    }
    QStringList kinds;
    if (m_spaceScope == QLatin1String("docs")) {
        kinds = {QStringLiteral("document")};
    } else if (m_spaceScope == QLatin1String("posts")) {
        kinds = {QStringLiteral("text"), QStringLiteral("poll"), QStringLiteral("event"),
                 QStringLiteral("cta"), QStringLiteral("gallery"), QStringLiteral("contributors"),
                 QStringLiteral("spaces")};
    } else if (m_spaceScope == QLatin1String("needs_you")) {
        kinds = {QStringLiteral("poll"), QStringLiteral("text")};
    }
    const QString cursor = loadMore ? m_spacePostsEndCursor : QString();
    const std::uint64_t gen = ++m_spacePostsGen;
    const std::uint64_t sessionGen = m_sessionGen;
    const QString scope = m_spaceScope;
    QPointer<AlkemioController> self(this);
    m_backend->listSpacePostsJson(
        m_activeSpaceLensId, m_activeSpaceStageId, kinds, QStringLiteral("manual"), 50, cursor,
        [self, gen, sessionGen, scope, loadMore](BackendResult<QString> res) {
            if (!self || self->m_sessionGen != sessionGen || gen != self->m_spacePostsGen || !res.isOk()) {
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
                return;
            }
            const QJsonObject obj = doc.object();
            self->m_spacePostsHasNextPage = obj.value(QStringLiteral("has_next_page")).toBool();
            self->m_spacePostsEndCursor = obj.value(QStringLiteral("end_cursor")).toString();
            QVariantList items = obj.value(QStringLiteral("items")).toArray().toVariantList();
            if (scope == QLatin1String("needs_you")) {
                QVariantList actionable;
                for (const auto &pv : items) {
                    const QVariantMap pm = pv.toMap();
                    if (self->postNeedsUserAttention(pm)) {
                        actionable.append(pm);
                    }
                }
                items = std::move(actionable);
            }
            if (!loadMore) {
                self->m_spacePosts = std::move(items);
            } else {
                QSet<QString> seen;
                for (const auto &ex : std::as_const(self->m_spacePosts)) {
                    seen.insert(ex.toMap().value(QStringLiteral("id")).toString());
                }
                for (const auto &it : items) {
                    const QString id = it.toMap().value(QStringLiteral("id")).toString();
                    if (!seen.contains(id)) {
                        seen.insert(id);
                        self->m_spacePosts.append(it);
                    }
                }
            }
            self->rebuildSpaceNeedsYouAndWorkingList();
            emit self->spacePostsChanged();
            // System auto-select (`userInitiated = false`) NEVER closes an open Discussion drawer!
            if (!loadMore && self->m_activePostId.isEmpty() &&
                !self->m_spacePosts.isEmpty() && self->m_spaceScope != QLatin1String("updates")) {
                const QString firstId = self->m_spacePosts.first().toMap().value(QStringLiteral("id")).toString();
                if (!firstId.isEmpty()) {
                    self->selectSpacePost(firstId, /*userInitiated=*/false);
                }
            }
        });
}

void AlkemioController::fetchActiveSpaceMembers(const QString &terms, bool loadMore) {
    if (!m_backend || m_activeSpaceLensId.isEmpty()) {
        return;
    }
    if (loadMore && (!m_spaceMembersHasNextPage || m_spaceMembersEndCursor.isEmpty())) {
        return;
    }
    if (!loadMore) {
        m_spaceMembersTerms = terms;
    }
    const QString cursor = loadMore ? m_spaceMembersEndCursor : QString();
    const std::uint64_t gen = ++m_spaceMembersGen;
    const std::uint64_t sessionGen = m_sessionGen;
    const QString sid = m_activeSpaceLensId;
    QPointer<AlkemioController> self(this);
    m_backend->listSpaceMembersJson(
        sid, m_spaceMembersTerms, 50, cursor, [self, gen, sessionGen, sid, loadMore](BackendResult<QString> res) {
            if (!self || self->m_sessionGen != sessionGen || gen != self->m_spaceMembersGen ||
                self->m_activeSpaceLensId != sid || !res.isOk()) {
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
                return;
            }
            const QJsonObject obj = doc.object();
            self->m_spaceMembersHasNextPage = obj.value(QStringLiteral("has_next_page")).toBool();
            self->m_spaceMembersEndCursor = obj.value(QStringLiteral("end_cursor")).toString();
            const QVariantList pageItems = obj.value(QStringLiteral("items")).toArray().toVariantList();
            if (!loadMore) {
                self->m_spaceMembers = pageItems;
            } else {
                QSet<QString> seen;
                for (const auto &ex : std::as_const(self->m_spaceMembers)) {
                    seen.insert(ex.toMap().value(QStringLiteral("id")).toString());
                }
                for (const auto &it : pageItems) {
                    const QString id = it.toMap().value(QStringLiteral("id")).toString();
                    if (!seen.contains(id)) {
                        seen.insert(id);
                        self->m_spaceMembers.append(it);
                    }
                }
            }
            emit self->spaceMembersChanged();
        });
}

void AlkemioController::fetchActiveSpaceActivity() {
    if (!m_backend || m_activeSpaceLensId.isEmpty()) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    const QString sid = m_activeSpaceLensId;
    QPointer<AlkemioController> self(this);
    m_backend->listSpaceActivityJson(
        sid, false, 20, QString(), [self, sessionGen, sid](BackendResult<QString> res) {
            if (!self || self->m_sessionGen != sessionGen || self->m_activeSpaceLensId != sid || !res.isOk()) {
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (doc.isObject()) {
                self->m_spaceActivity = doc.object().value(QStringLiteral("items")).toArray().toVariantList();
                emit self->spaceActivityChanged();
            }
        });
}

void AlkemioController::loadSpaceLensState(const QString &spaceId) {
    if (!m_backend || spaceId.isEmpty()) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    const std::uint64_t lensGen = m_lensStateGen;
    QPointer<AlkemioController> self(this);
    m_backend->getSpaceLensStateJson(spaceId, [self, sessionGen, lensGen, spaceId](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || self->m_lensStateGen != lensGen ||
            self->m_activeSpaceLensId != spaceId) {
            return;
        }
        if (!res.isOk()) {
            self->m_lensStateLoadFailed = true;
            return;
        }
        self->m_lensStateLoadFailed = false;
        self->m_lensStateLoaded = true;
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isObject()) {
            self->m_activeSpaceLensState = doc.object().toVariantMap();
            const bool hasWelcome = !self->m_activeSpaceLensState.value(QStringLiteral("welcomed_at_ms")).isNull() &&
                                    self->m_activeSpaceLensState.value(QStringLiteral("welcomed_at_ms")).toLongLong() > 0;
            self->m_spaceWelcomeVisible = !hasWelcome;
            emit self->spaceWelcomeChanged();
            const QString savedStage = self->m_activeSpaceLensState.value(QStringLiteral("active_stage_id")).toString();
            if (!savedStage.isEmpty() && self->m_activeSpaceStageId.isEmpty()) {
                self->m_activeSpaceStageId = savedStage;
                emit self->spaceScopeChanged();
                self->fetchActiveSpacePosts(false);
            }
            // Merge any post selection made before lens state finished loading (Opus R2 #4)
            if (!self->m_activePostId.isEmpty()) {
                self->persistSpaceLensState();
            }
        } else {
            // Absent SpaceLensState -> show one-time Welcome dialog!
            self->m_activeSpaceLensState = QVariantMap{{QStringLiteral("space_id"), spaceId}};
            self->m_spaceWelcomeVisible = true;
            emit self->spaceWelcomeChanged();
        }
    });
}

void AlkemioController::persistSpaceLensState(std::optional<qint64> welcomedAtMs) {
    if (!m_backend || m_activeSpaceLensId.isEmpty()) {
        return;
    }
    // Opus R2 #4: NEVER overwrite stored `welcomed_at_ms` / `active_stage_id` before initial
    // `getSpaceLensStateJson` completes (unless explicitly persisting Welcome dismissal)!
    if (!m_lensStateLoaded && !welcomedAtMs.has_value()) {
        if (m_lensStateLoadFailed) {
            m_lensStateLoadFailed = false;
            loadSpaceLensState(m_activeSpaceLensId);
        }
        return;
    }
    if (welcomedAtMs.has_value()) {
        m_lensStateLoaded = true;
    }
    QVariantMap state = m_activeSpaceLensState;
    state.insert(QStringLiteral("space_id"), m_activeSpaceLensId);
    state.insert(QStringLiteral("active_stage_id"),
                 m_activeSpaceStageId.isEmpty() ? QVariant() : QVariant(m_activeSpaceStageId));
    state.insert(QStringLiteral("active_post_id"),
                 m_activePostId.isEmpty() ? QVariant() : QVariant(m_activePostId));
    state.insert(QStringLiteral("active_response_id"),
                 m_activeResponseId.isEmpty() ? QVariant() : QVariant(m_activeResponseId));
    if (welcomedAtMs.has_value()) {
        state.insert(QStringLiteral("welcomed_at_ms"), *welcomedAtMs);
    }
    state.insert(QStringLiteral("updated_at_ms"), QDateTime::currentMSecsSinceEpoch());
    m_activeSpaceLensState = state;

    const QString json = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(state)).toJson(QJsonDocument::Compact));
    m_backend->setSpaceLensStateJson(json, [](BackendResult<Unit>) {});
}

void AlkemioController::recordRecentWork(const QString &objectId,
                                         const QString &kind,
                                         const QString &title,
                                         const QString &spaceId,
                                         const QString &spaceTitle) {
    if (!m_backend || objectId.isEmpty() || title.trimmed().isEmpty()) {
        return;
    }
    const QVariantMap item{
        {QStringLiteral("object_id"), objectId},
        {QStringLiteral("kind"), kind},
        {QStringLiteral("title"), title},
        {QStringLiteral("space_id"), spaceId.isEmpty() ? QVariant() : QVariant(spaceId)},
        {QStringLiteral("space_title"), spaceTitle.isEmpty() ? QVariant() : QVariant(spaceTitle)},
        {QStringLiteral("is_local_draft"), false},
        {QStringLiteral("touched_at_ms"), QDateTime::currentMSecsSinceEpoch()},
    };
    const QString json = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(item)).toJson(QJsonDocument::Compact));
    QPointer<AlkemioController> self(this);
    m_backend->recordRecentWorkItemJson(json, [self](BackendResult<Unit> res) {
        if (self && res.isOk()) {
            self->refreshContinueWorking();
        }
    });
}

void AlkemioController::setNamedRoomInterestSlot(const QString &slot,
                                                 const QString &roomId,
                                                 RoomKind kind) {
    if (!m_backend) {
        return;
    }
    const bool isUpdatesSlot = (slot == QLatin1String("main-updates"));
    if (isUpdatesSlot) {
        m_spaceUpdatesSlotActive = !roomId.isEmpty();
    } else if (slot == QLatin1String("main")) {
        m_spaceDiscussionSlotActive = !roomId.isEmpty();
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->setRoomInterestSlot(
        slot, roomId, kind,
        [self, isUpdatesSlot, slot, sessionGen, roomId](BackendResult<Unit> res) {
            if (!self || self->m_sessionGen != sessionGen) {
                return;
            }
            if (!res.isOk()) {
                if (!roomId.isEmpty()) {
                    if (isUpdatesSlot && self->m_spaceUpdatesRoomId == roomId) {
                        self->m_spaceUpdatesSlotActive = false;
                        emit self->spaceUpdatesChanged();
                    } else if (slot == QLatin1String("main") &&
                               self->m_spaceDiscussionRoomId == roomId) {
                        self->m_spaceDiscussionSlotActive = false;
                    }
                }
                return;
            }
            if (roomId.isEmpty()) {
                return;
            }
            if (isUpdatesSlot) {
                if (self->m_backend && self->m_spaceUpdatesSlotActive &&
                    self->m_spaceUpdatesRoomId == roomId) {
                    self->m_spaceUpdatesTimeline.setItems(self->m_backend->cachedTimeline(roomId));
                }
                emit self->spaceUpdatesChanged();
            } else if (!self->m_spaceDiscussionShowingContextSlice && self->m_backend &&
                       self->m_spaceDiscussionVisible && self->m_spaceDiscussionRoomId == roomId) {
                self->m_spaceDiscussionTimeline.setItems(self->m_backend->cachedTimeline(roomId));
            }
        });
}

void AlkemioController::syncSpaceUpdatesInterest() {
    const bool wantUpdates = (m_activeNavSection == QLatin1String("spaces")) &&
                             !m_activeSpaceLensId.isEmpty() &&
                             (m_spaceScope == QLatin1String("updates")) &&
                             !m_spaceUpdatesRoomId.isEmpty();
    if (wantUpdates) {
        if (m_backend) {
            m_spaceUpdatesTimeline.setItems(m_backend->cachedTimeline(m_spaceUpdatesRoomId));
        }
        setNamedRoomInterestSlot(QStringLiteral("main-updates"), m_spaceUpdatesRoomId, RoomKind::Updates);
        hydrateRoomWatchedState(m_spaceUpdatesRoomId);
        emit watchedRoomsChanged();
    } else {
        const bool wasConnected = m_spaceUpdatesSlotActive;
        setNamedRoomInterestSlot(QStringLiteral("main-updates"), QString(), RoomKind::Updates);
        if (wasConnected) {
            emit spaceUpdatesChanged();
        }
    }
}

void AlkemioController::releaseAllRoomInterests() {
    m_spaceUpdatesSlotActive = false;
    m_spaceDiscussionSlotActive = false;
    if (m_backend) {
        m_backend->clearAllRoomInterestSlots([](BackendResult<Unit>) {});
    }
}

void AlkemioController::resetSpacesState() {
    ++m_spaceDetailGen;
    ++m_spacePostsGen;
    ++m_spacePostDetailGen;
    ++m_spaceResponsesGen;
    ++m_spaceContextGen;
    closeDockedMemo();
    releaseAllRoomInterests();
    m_knownSpaceIds.clear();
    m_mySpaces.clear();
    m_pinnedSpaces.clear();
    m_otherSpaces.clear();
    m_continueWorkingItems.clear();
    m_spacesSwitcherOpen = true;
    m_activeSpaceLensId.clear();
    m_activeSpaceDetail.clear();
    m_activeSpaceLensState.clear();
    m_lensStateLoaded = false;
    m_lensStateLoadFailed = false;
    ++m_lensStateGen;
    m_spaceScope = QStringLiteral("all");
    m_activeSpaceStageId.clear();
    m_spaceVisibleStages.clear();
    m_spacePosts.clear();
    m_spaceNeedsYouItems.clear();
    m_spaceWorkingListPosts.clear();
    m_expandedReviewCalloutIds.clear();
    m_activityPollCacheById.clear();
    m_spacePostsEndCursor.clear();
    m_spacePostsHasNextPage = false;
    m_spaceMembers.clear();
    ++m_spaceMembersGen;
    m_spaceMembersTerms.clear();
    m_spaceMembersEndCursor.clear();
    m_spaceMembersHasNextPage = false;
    m_spaceActivity.clear();
    m_activePostId.clear();
    m_activePostDetail.clear();
    m_spaceOutlineVisible = false;
    m_spaceWelcomeVisible = false;
    m_spaceReviewMode = false;
    m_activePostResponses.clear();
    m_postResponsesEndCursor.clear();
    m_postResponsesHasNextPage = false;
    m_activityOpenPolls.clear();
    m_activeResponseId.clear();
    m_activeResponseDetail.clear();
    m_spacesLoading = false;
    m_spaceUpdatesRoomId.clear();
    m_spaceUpdatesTimeline.setItems({});
    m_spaceDiscussionRoomId.clear();
    m_spaceDiscussionTitle.clear();
    m_spaceDiscussionVisible = false;
    m_spaceDiscussionHighlightedMessageId.clear();
    m_spaceDiscussionContextStartToken.clear();
    m_spaceDiscussionContextEndToken.clear();
    m_spaceDiscussionDraftPrefill.clear();
    m_spaceDiscussionShowingContextSlice = false;
    m_spaceDiscussionTimeline.setItems({});
    m_returnTarget.clear();

    emit spacesChanged();
    emit spacesSwitcherChanged();
    emit continueWorkingChanged();
    emit activeSpaceChanged();
    emit spacesSwitcherChanged();
    emit spaceScopeChanged();
    emit spacePostsChanged();
    emit spaceMembersChanged();
    emit spaceActivityChanged();
    emit activePostChanged();
    emit spaceOutlineChanged();
    emit spaceWelcomeChanged();
    emit spaceReviewChanged();
    emit spaceUpdatesChanged();
    emit spaceDiscussionChanged();
    emit returnTargetChanged();
    emit activityOpenPollsChanged();
    emit dockedMemoChanged();
}

QObject *AlkemioController::dockedMemoController() const {
    return m_dockedMemoController;
}

void AlkemioController::evictSpaceLocalState(const QString &spaceId) {
    const QString sid = spaceId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    QStringList spaceRoomIds;
    auto addRoom = [&spaceRoomIds](const QString &rid) {
        const QString t = rid.trimmed();
        if (!t.isEmpty() && !spaceRoomIds.contains(t)) {
            spaceRoomIds.append(t);
        }
    };
    if (m_activeSpaceLensId == sid) {
        addRoom(m_spaceUpdatesRoomId);
        addRoom(m_spaceDiscussionRoomId);
        const QString updatesRoom =
            m_activeSpaceDetail.value(QStringLiteral("updates_room_id")).toString();
        addRoom(updatesRoom);
        for (const QVariant &pv : m_spacePosts) {
            const QVariantMap pm = pv.toMap();
            addRoom(pm.value(QStringLiteral("room")).toMap().value(QStringLiteral("id")).toString());
        }
        clearSpaceLens();
    }
    m_knownSpaceIds.remove(sid);
    if (m_backend) {
        m_backend->evictSpaceLocalState(sid, spaceRoomIds, [](BackendResult<Unit>) {});
    }
}

void AlkemioController::toggleSpaceOutline() {
    if (m_activeSpaceLensId.isEmpty()) {
        return;
    }
    setSpaceOutlineVisible(!m_spaceOutlineVisible);
}

void AlkemioController::toggleSpaceDiscussionForActivePost() {
    if (m_activeSpaceLensId.isEmpty()) {
        return;
    }
    if (m_spaceDiscussionVisible) {
        closeSpaceDiscussion();
        return;
    }
    // Blocker #6: In Review Mode, target the active response (not always the parent callout!).
    const QVariantMap &target =
        (m_spaceReviewMode && !m_activeResponseDetail.isEmpty())
            ? m_activeResponseDetail
            : m_activePostDetail;
    const QString roomId = target.value(QStringLiteral("room"))
                               .toMap()
                               .value(QStringLiteral("id"))
                               .toString()
                               .trimmed();
    if (roomId.isEmpty()) {
        return;
    }
    const QString title = target.value(QStringLiteral("title")).toString().trimmed();
    openSpaceDiscussion(roomId, title.isEmpty() ? QStringLiteral("Comments") : title,
                        QStringLiteral("comments"));
}

void AlkemioController::toggleSpaceReviewModeForActivePost() {
    if (m_activeSpaceLensId.isEmpty()) {
        return;
    }
    if (m_spaceReviewMode) {
        exitReviewMode();
        return;
    }
    if (m_activePostId.isEmpty()) {
        return;
    }
    const QString ck = m_activePostDetail.value(QStringLiteral("content_kind")).toString();
    const int respCount = m_activePostDetail.value(QStringLiteral("response_count")).toInt();
    if (ck == QLatin1String("callout") || respCount > 0) {
        enterReviewMode(m_activePostId);
    }
}

void AlkemioController::navigateSpaceJourneyBack() {
    if (m_spaceReviewMode) {
        exitReviewMode();
        return;
    }
    if (hasDockedMemo()) {
        closeDockedMemo();
        return;
    }
    if (hasReturnTarget()) {
        returnToPreviousContext();
        return;
    }
    if (!m_activeSpaceLensId.isEmpty()) {
        clearSpaceLens();
    }
}

void AlkemioController::stepSpaceStage(int delta) {
    if (m_activeSpaceLensId.isEmpty() || delta == 0 || m_spaceVisibleStages.isEmpty()) {
        return;
    }
    QStringList stageIds;
    stageIds.reserve(m_spaceVisibleStages.size());
    for (const QVariant &sv : m_spaceVisibleStages) {
        const QString id = sv.toMap().value(QStringLiteral("id")).toString().trimmed();
        if (!id.isEmpty()) {
            stageIds.append(id);
        }
    }
    if (stageIds.isEmpty()) {
        return;
    }
    int idx = stageIds.indexOf(m_activeSpaceStageId);
    if (idx < 0) {
        idx = (delta > 0) ? 0 : (static_cast<int>(stageIds.size()) - 1);
    } else {
        const int n = static_cast<int>(stageIds.size());
        idx = (idx + (delta > 0 ? 1 : -1) + n) % n;
    }
    setSpaceStageId(stageIds.at(idx));
}

void AlkemioController::dockMemoInSpace(const QString &documentId,
                                        const QString &fallbackTitle,
                                        const QString &webUrl,
                                        const QString &discussionRoomId) {
    const QString docId = documentId.trimmed();
    if (docId.isEmpty()) {
        return;
    }
    if (m_dockedMemoId == docId && m_dockedMemoController != nullptr) {
        return;
    }
    // Avoid two simultaneous live Yjs editors for the same Memo with competing undo stacks.
    if (m_documentControllers.contains(docId)) {
        closeDocumentWindow(docId);
    }
    if (m_dockedMemoController != nullptr) {
        closeDockedMemo();
    }

    const QString effTitle =
        fallbackTitle.trimmed().isEmpty() ? QStringLiteral("Memo") : fallbackTitle.trimmed();
    auto *ctrl = new MemoDocumentController(m_backend.get(), docId, effTitle, webUrl, this);
    connect(ctrl, &MemoDocumentController::openInBrowserRequested,
            this, &AlkemioController::openExternalUrl);
    connect(ctrl, &MemoDocumentController::documentDeletedCloseRequested, this, [this, docId]() {
        if (m_dockedMemoId == docId) {
            closeDockedMemo();
        }
    });

    const QVariantMap &ownerObj =
        (m_spaceReviewMode && !m_activeResponseDetail.isEmpty())
            ? m_activeResponseDetail
            : m_activePostDetail;
    const QVariantMap ownerRoom = ownerObj.value(QStringLiteral("room")).toMap();
    const QString ownerRoomId = ownerRoom.value(QStringLiteral("id")).toString().trimmed();
    const QString effRoomId = !discussionRoomId.trimmed().isEmpty() ? discussionRoomId.trimmed() : ownerRoomId;
    const QString ownerTitle = ownerObj.value(QStringLiteral("title")).toString().trimmed();
    const int ownerMsgCount = (ownerRoomId == effRoomId) ? ownerRoom.value(QStringLiteral("message_count")).toInt() : 0;

    m_dockedMemoId = docId;
    m_dockedMemoTitle = effTitle;
    m_dockedMemoWebUrl = webUrl.trimmed();
    m_dockedMemoDiscussionRoomId = effRoomId;
    m_dockedMemoOwnerTitle = !ownerTitle.isEmpty() ? ownerTitle : effTitle;
    m_dockedMemoDiscussionCount = qMax(0, ownerMsgCount);
    m_dockedMemoController = ctrl;
    emit dockedMemoChanged();

    if (!m_backend) {
        return;
    }
    QString userName = m_myProfile.value(QStringLiteral("displayName")).toString().trimmed();
    if (userName.isEmpty()) {
        userName = QStringLiteral("You");
    }
    const QString userColor = QStringLiteral("#0B7285");

    QPointer<AlkemioController> self(this);
    QPointer<MemoDocumentController> ctrlPtr(ctrl);
    m_backend->documentInfo(docId, [self, ctrlPtr, docId](BackendResult<DocumentInfoDto> res) {
        if (!self || !ctrlPtr || self->m_dockedMemoController != ctrlPtr) {
            return;
        }
        if (res.isOk()) {
            ctrlPtr->applyDocumentInfo(*res.value);
            if (!res.value->title.trimmed().isEmpty() && self->m_dockedMemoId == docId) {
                self->m_dockedMemoTitle = res.value->title.trimmed();
                emit self->dockedMemoChanged();
            }
        }
    });
    m_backend->openMemo(
        docId, QStringLiteral("edit"), userName, userColor,
        [self, ctrlPtr](BackendResult<std::shared_ptr<MemoSessionBridge>> res) {
            if (!self || !ctrlPtr || self->m_dockedMemoController != ctrlPtr) {
                if (res.isOk() && res.value && *res.value) {
                    (void)(*res.value)->closeWindow();
                }
                return;
            }
            if (!res.isOk()) {
                ctrlPtr->setOpenFailed(*res.error);
                return;
            }
            ctrlPtr->attachSession(*res.value);
        });
}

void AlkemioController::closeDockedMemo() {
    if (m_dockedMemoId.isEmpty() && m_dockedMemoController == nullptr) {
        return;
    }
    MemoDocumentController *ctrl = m_dockedMemoController;
    m_dockedMemoController = nullptr;
    m_dockedMemoId.clear();
    m_dockedMemoTitle.clear();
    m_dockedMemoWebUrl.clear();
    m_dockedMemoDiscussionRoomId.clear();
    m_dockedMemoOwnerTitle.clear();
    m_dockedMemoDiscussionCount = 0;
    emit dockedMemoChanged();
    if (ctrl) {
        ctrl->drainAndClose();
        ctrl->deleteLater();
    }
}

int AlkemioController::dockedMemoDiscussionCount() const {
    if (!m_dockedMemoDiscussionRoomId.isEmpty() &&
        m_spaceDiscussionRoomId == m_dockedMemoDiscussionRoomId) {
        const int liveCount = m_spaceDiscussionTimeline.rowCount();
        if (liveCount > 0) {
            return qMax(m_dockedMemoDiscussionCount, liveCount);
        }
    }
    return m_dockedMemoDiscussionCount;
}

void AlkemioController::toggleDockedMemoDiscussion() {
    if (m_dockedMemoDiscussionRoomId.isEmpty()) {
        return;
    }
    if (m_spaceDiscussionVisible && m_spaceDiscussionRoomId == m_dockedMemoDiscussionRoomId) {
        closeSpaceDiscussion();
        return;
    }
    openSpaceDiscussion(
        m_dockedMemoDiscussionRoomId,
        !m_dockedMemoOwnerTitle.isEmpty() ? m_dockedMemoOwnerTitle : m_dockedMemoTitle,
        QStringLiteral("comments"));
}

void AlkemioController::popOutDockedMemo() {
    if (m_dockedMemoId.isEmpty()) {
        return;
    }
    const QString docId = m_dockedMemoId;
    const QString title = m_dockedMemoTitle;
    const QString webUrl = m_dockedMemoWebUrl;
    const QString discRoom = m_dockedMemoDiscussionRoomId;
    closeDockedMemo();
    openDocument(docId, QStringLiteral("memo"), title, webUrl, discRoom);
}

void AlkemioController::toggleDockedMemoForActivePost() {
    if (hasDockedMemo()) {
        closeDockedMemo();
        return;
    }
    // Blocker #6: In Review Mode, target the active response (not always the parent callout!).
    const QVariantMap &target =
        (m_spaceReviewMode && !m_activeResponseDetail.isEmpty())
            ? m_activeResponseDetail
            : m_activePostDetail;
    if (m_activeSpaceLensId.isEmpty() || target.isEmpty()) {
        return;
    }
    const QVariantMap doc = target.value(QStringLiteral("document")).toMap();
    if (doc.isEmpty()) {
        return;
    }
    const QString docType = doc.value(QStringLiteral("doc_type")).toString().trimmed().toLower();
    if (!docType.isEmpty() && docType != QLatin1String("memo")) {
        return;
    }
    const QString docId = doc.value(QStringLiteral("id")).toString().trimmed();
    if (docId.isEmpty()) {
        return;
    }
    const QString title = doc.value(QStringLiteral("title")).toString().trimmed();
    const QString url = doc.value(QStringLiteral("url")).toString().trimmed();
    const QString roomId = target.value(QStringLiteral("room"))
                               .toMap()
                               .value(QStringLiteral("id"))
                               .toString()
                               .trimmed();
    dockMemoInSpace(docId, title, url, roomId);
}

void AlkemioController::seedGroupedActivityRepliesForDemo() {
    if (!m_backend) {
        return;
    }
    m_backend->seedGroupedActivityRepliesForDemo();
    refreshNotificationsFeed(false);
}

// ============================================================================
// WP-M7-2: Spaces Phase 2 — Contribute, React, Watch, Search, Apply, Forum & Live Updates
// ============================================================================

void AlkemioController::seedDraftsForDemo() {
    if (!m_backend) {
        return;
    }
    m_backend->seedDraftsForDemo();
    refreshSpaceDrafts();
    refreshContinueWorking();
}

bool AlkemioController::spaceUpdatesRoomWatched() const {
    return !m_spaceUpdatesRoomId.isEmpty() && m_watchedRoomIds.contains(m_spaceUpdatesRoomId);
}

bool AlkemioController::spaceDiscussionRoomWatched() const {
    return !m_spaceDiscussionRoomId.isEmpty() && m_watchedRoomIds.contains(m_spaceDiscussionRoomId);
}

QVariantMap AlkemioController::activeForumCategory() const {
    for (const QVariant &cv : m_forumCategories) {
        const QVariantMap cm = cv.toMap();
        if (cm.value(QStringLiteral("id")).toString() == m_activeForumCategoryId) {
            return cm;
        }
    }
    return m_forumCategories.isEmpty() ? QVariantMap{} : m_forumCategories.first().toMap();
}

QVariantList AlkemioController::activeForumPosts() const {
    return activeForumCategory().value(QStringLiteral("posts")).toList();
}

void AlkemioController::hydrateOpenedActivityItemIds() {
    if (!m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listOpenedActivityItemIdsJson([self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isArray()) {
            return;
        }
        QStringList ids;
        for (const QJsonValue &v : doc.array()) {
            const QString id = v.toString().trimmed();
            if (!id.isEmpty()) {
                ids.append(id);
            }
        }
        if (!ids.isEmpty()) {
            self->m_notifications.mergeCompletedQueueItemIds(ids);
            emit self->activityBadgeChanged();
        }
    });
}

bool AlkemioController::postNeedsUserAttention(const QVariantMap &post) const {
    if (post.isEmpty()) {
        return false;
    }
    const QString json = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(post)).toJson(QJsonDocument::Compact));
    return RustCoreHelpers::postNeedsUserAttentionJson(json);
}

void AlkemioController::refreshSpaceDrafts(const QString &spaceId) {
    if (!m_backend || !m_preferences.experimentalSpacesEnabled) {
        return;
    }
    const QString filterSid = spaceId.trimmed().isEmpty() ? m_activeSpaceLensId : spaceId.trimmed();
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listPostDraftsJson(filterSid, [self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isArray()) {
            self->m_spaceDrafts = doc.array().toVariantList();
            emit self->spaceDraftsChanged();
        }
    });
}

void AlkemioController::openNewPostComposer(const QString &kind,
                                            const QString &spaceId,
                                            const QString &stageId) {
    const QString sid = spaceId.trimmed().isEmpty() ? m_activeSpaceLensId : spaceId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    const QString stg = stageId.trimmed().isEmpty() ? m_activeSpaceStageId : stageId.trimmed();
    m_postComposerIsEdit = false;
    m_postComposerEditPostId.clear();
    m_postComposerPublishing = false;
    m_postComposerError.clear();
    m_postComposerDraftSaved = false;
    m_postComposerDraft = QVariantMap{
        {QStringLiteral("id"), QUuid::createUuid().toString(QUuid::WithoutBraces)},
        {QStringLiteral("space_id"), sid},
        {QStringLiteral("parent_id"), sid},
        {QStringLiteral("parent_is_post"), false},
        {QStringLiteral("stage_id"), stg.isEmpty() ? QVariant() : QVariant(stg)},
        {QStringLiteral("kind"), kind.trimmed().isEmpty() ? QStringLiteral("text") : kind.trimmed()},
        {QStringLiteral("title"), QString()},
        {QStringLiteral("tagline"), QString()},
        {QStringLiteral("description"), QString()},
        {QStringLiteral("link_url"), QString()},
        {QStringLiteral("initial_markdown"), QString()},
        {QStringLiteral("tags"), QStringList{}},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("publish_immediately"), true},
        {QStringLiteral("notify_members"), true},
        {QStringLiteral("publish_state"), QStringLiteral("draft")},
    };
    m_postComposerOpen = true;
    emit postComposerChanged();
}

void AlkemioController::openNewResponseComposer(const QString &parentPostId, const QString &kind) {
    const QString pid = parentPostId.trimmed().isEmpty() ? m_activePostId : parentPostId.trimmed();
    if (pid.isEmpty()) {
        return;
    }
    const QString sid = m_activeSpaceLensId.isEmpty()
                            ? m_activePostDetail.value(QStringLiteral("space_id")).toString()
                            : m_activeSpaceLensId;
    m_postComposerIsEdit = false;
    m_postComposerEditPostId.clear();
    m_postComposerPublishing = false;
    m_postComposerError.clear();
    m_postComposerDraftSaved = false;
    m_postComposerDraft = QVariantMap{
        {QStringLiteral("id"), QUuid::createUuid().toString(QUuid::WithoutBraces)},
        {QStringLiteral("space_id"), sid},
        {QStringLiteral("parent_id"), pid},
        {QStringLiteral("parent_is_post"), true},
        {QStringLiteral("stage_id"), QVariant()},
        {QStringLiteral("kind"), kind.trimmed().isEmpty() ? QStringLiteral("text") : kind.trimmed()},
        {QStringLiteral("title"), QString()},
        {QStringLiteral("tagline"), QString()},
        {QStringLiteral("description"), QString()},
        {QStringLiteral("link_url"), QString()},
        {QStringLiteral("initial_markdown"), QString()},
        {QStringLiteral("tags"), QStringList{}},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("publish_immediately"), true},
        {QStringLiteral("notify_members"), true},
        {QStringLiteral("publish_state"), QStringLiteral("draft")},
    };
    m_postComposerOpen = true;
    emit postComposerChanged();
}

void AlkemioController::openNewForumDiscussionComposer(const QString &categoryId) {
    const QString cid = categoryId.trimmed().isEmpty() ? m_activeForumCategoryId : categoryId.trimmed();
    if (cid.isEmpty() || m_forumId.isEmpty()) {
        return;
    }
    m_postComposerIsEdit = false;
    m_postComposerEditPostId.clear();
    m_postComposerPublishing = false;
    m_postComposerError.clear();
    m_postComposerDraftSaved = false;
    m_postComposerDraft = QVariantMap{
        {QStringLiteral("id"), QUuid::createUuid().toString(QUuid::WithoutBraces)},
        {QStringLiteral("space_id"), m_forumId},
        {QStringLiteral("parent_id"), cid},
        {QStringLiteral("parent_is_post"), false},
        {QStringLiteral("stage_id"), QVariant()},
        {QStringLiteral("kind"), QStringLiteral("text")},
        {QStringLiteral("title"), QString()},
        {QStringLiteral("tagline"), QString()},
        {QStringLiteral("description"), QString()},
        {QStringLiteral("link_url"), QString()},
        {QStringLiteral("initial_markdown"), QString()},
        {QStringLiteral("tags"), QStringList{}},
        {QStringLiteral("comments_enabled"), true},
        {QStringLiteral("publish_immediately"), true},
        {QStringLiteral("notify_members"), false},
        {QStringLiteral("publish_state"), QStringLiteral("draft")},
    };
    m_postComposerOpen = true;
    emit postComposerChanged();
}

void AlkemioController::openDraftInComposer(const QString &draftId) {
    const QString did = draftId.trimmed();
    if (did.isEmpty()) {
        return;
    }
    auto openFound = [this](const QVariantMap &d) {
        m_postComposerIsEdit = false;
        m_postComposerEditPostId.clear();
        m_postComposerDraft = d;
        const QString ps = d.value(QStringLiteral("publish_state")).toString();
        m_postComposerPublishing = (ps == QLatin1String("publishing"));
        m_postComposerError = d.value(QStringLiteral("last_error")).toString();
        m_postComposerDraftSaved = true;
        m_postComposerOpen = true;
        emit postComposerChanged();
    };
    for (const QVariant &dv : m_spaceDrafts) {
        const QVariantMap dm = dv.toMap();
        if (dm.value(QStringLiteral("id")).toString() == did) {
            openFound(dm);
            return;
        }
    }
    if (!m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listPostDraftsJson(QString(), [self, sessionGen, did, openFound](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isArray()) {
            return;
        }
        for (const QJsonValue &v : doc.array()) {
            const QVariantMap dm = v.toObject().toVariantMap();
            if (dm.value(QStringLiteral("id")).toString() == did) {
                openFound(dm);
                return;
            }
        }
    });
}

void AlkemioController::openEditPostComposer(const QString &postId) {
    const QString pid = postId.trimmed().isEmpty() ? m_activePostId : postId.trimmed();
    if (pid.isEmpty()) {
        return;
    }
    QVariantMap target;
    if (m_activeResponseDetail.value(QStringLiteral("id")).toString() == pid) {
        target = m_activeResponseDetail;
    } else if (m_activePostDetail.value(QStringLiteral("id")).toString() == pid) {
        target = m_activePostDetail;
    } else {
        for (const QVariant &pv : m_spacePosts) {
            const QVariantMap pm = pv.toMap();
            if (pm.value(QStringLiteral("id")).toString() == pid) {
                target = pm;
                break;
            }
        }
    }
    if (target.isEmpty()) {
        return;
    }
    m_postComposerIsEdit = true;
    m_postComposerEditPostId = pid;
    m_postComposerPublishing = false;
    m_postComposerError.clear();
    m_postComposerDraftSaved = false;
    m_postComposerDraft = QVariantMap{
        {QStringLiteral("id"), pid},
        {QStringLiteral("space_id"), target.value(QStringLiteral("space_id"))},
        {QStringLiteral("parent_id"), target.value(QStringLiteral("parent_post_id"))},
        {QStringLiteral("parent_is_post"), !target.value(QStringLiteral("parent_post_id")).toString().isEmpty()},
        {QStringLiteral("kind"), target.value(QStringLiteral("content_kind"), QStringLiteral("text"))},
        {QStringLiteral("title"), target.value(QStringLiteral("title")).toString()},
        {QStringLiteral("tagline"), target.value(QStringLiteral("tagline")).toString()},
        {QStringLiteral("description"), target.value(QStringLiteral("description")).toString()},
        {QStringLiteral("tags"), target.value(QStringLiteral("tags")).toStringList()},
        {QStringLiteral("comments_enabled"), target.value(QStringLiteral("comments_enabled"), true).toBool()},
        {QStringLiteral("publish_state"), QStringLiteral("draft")},
    };
    m_postComposerOpen = true;
    emit postComposerChanged();
}

void AlkemioController::closePostComposer() {
    if (!m_postComposerOpen) {
        return;
    }
    m_postComposerOpen = false;
    m_postComposerPublishing = false;
    m_postComposerError.clear();
    emit postComposerChanged();
}

void AlkemioController::savePostComposerDraft(const QVariantMap &fields) {
    if (!m_backend || m_postComposerIsEdit || m_postComposerPublishing) {
        return;
    }
    QVariantMap merged = m_postComposerDraft;
    for (auto it = fields.constBegin(); it != fields.constEnd(); ++it) {
        // Never allow UI fields to overwrite Rust-owned publish_state/last_error
        if (it.key() == QLatin1String("publish_state") || it.key() == QLatin1String("last_error")) {
            continue;
        }
        merged.insert(it.key(), it.value());
    }
    if (merged.value(QStringLiteral("id")).toString().trimmed().isEmpty()) {
        merged.insert(QStringLiteral("id"), QUuid::createUuid().toString(QUuid::WithoutBraces));
    }
    m_postComposerDraft = merged;
    const QString draftJson = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(merged)).toJson(QJsonDocument::Compact));
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->savePostDraftJson(draftJson, [self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->m_postComposerError = !res.error->rawMessage.isEmpty()
                                            ? res.error->rawMessage
                                            : UserFacingError::message(*res.error);
            emit self->postComposerChanged();
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isObject()) {
            self->m_postComposerDraft = doc.object().toVariantMap();
            self->m_postComposerDraftSaved = true;
            emit self->postComposerChanged();
        }
        self->refreshSpaceDrafts();
        self->refreshContinueWorking();
    });
}

void AlkemioController::publishPostComposerDraft(const QVariantMap &fields) {
    if (!m_backend || m_postComposerIsEdit || m_postComposerPublishing) {
        return;
    }
    QVariantMap merged = m_postComposerDraft;
    for (auto it = fields.constBegin(); it != fields.constEnd(); ++it) {
        if (it.key() == QLatin1String("publish_state") || it.key() == QLatin1String("last_error")) {
            continue;
        }
        merged.insert(it.key(), it.value());
    }
    if (merged.value(QStringLiteral("title")).toString().trimmed().isEmpty()) {
        return;
    }
    if (merged.value(QStringLiteral("id")).toString().trimmed().isEmpty()) {
        merged.insert(QStringLiteral("id"), QUuid::createUuid().toString(QUuid::WithoutBraces));
    }
    m_postComposerDraft = merged;
    m_postComposerPublishing = true;
    m_postComposerError.clear();
    emit postComposerChanged();

    const QString draftJson = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(merged)).toJson(QJsonDocument::Compact));
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->savePostDraftJson(draftJson, [self, sessionGen](BackendResult<QString> saveRes) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!saveRes.isOk()) {
            self->m_postComposerPublishing = false;
            self->m_postComposerError = !saveRes.error->rawMessage.isEmpty()
                                            ? saveRes.error->rawMessage
                                            : UserFacingError::message(*saveRes.error);
            emit self->postComposerChanged();
            return;
        }
        const QJsonDocument sdoc = QJsonDocument::fromJson(saveRes.value->toUtf8());
        const QString savedId = sdoc.object().value(QStringLiteral("id")).toString();
        if (savedId.isEmpty()) {
            self->m_postComposerPublishing = false;
            emit self->postComposerChanged();
            return;
        }
        self->publishSavedDraft(savedId);
    });
}

void AlkemioController::publishSavedDraft(const QString &draftId) {
    const QString did = draftId.trimmed();
    if (did.isEmpty() || !m_backend) {
        return;
    }
    if (m_postComposerOpen && m_postComposerDraft.value(QStringLiteral("id")).toString() == did) {
        m_postComposerPublishing = true;
        m_postComposerError.clear();
        emit postComposerChanged();
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->publishPostDraftJson(did, [self, sessionGen, did](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            const QString fallbackErr = !res.error->rawMessage.isEmpty()
                                            ? res.error->rawMessage
                                            : UserFacingError::message(*res.error);
            // Blocker #1: Reload the authoritative draft from Rust core (`list_post_drafts_json`) so we
            // preserve Rust's exact `publish_state` and `last_error` (e.g. "check the Space before retrying")
            // and NEVER falsely flip a `draft` row to `failed` on validation / "already being published" errors!
            const QString filterSid = self->m_activeSpaceLensId;
            if (self->m_backend) {
                self->m_backend->listPostDraftsJson(
                    QString(),
                    [self, sessionGen, did, fallbackErr, errObj = *res.error, filterSid](BackendResult<QString> listRes) {
                        if (!self || self->m_sessionGen != sessionGen) {
                            return;
                        }
                        QVariantMap reloadedDraft;
                        QVariantList filteredDrafts;
                        if (listRes.isOk()) {
                            const QJsonDocument ldoc = QJsonDocument::fromJson(listRes.value->toUtf8());
                            if (ldoc.isArray()) {
                                for (const QJsonValue &v : ldoc.array()) {
                                    const QVariantMap dm = v.toObject().toVariantMap();
                                    if (dm.value(QStringLiteral("id")).toString() == did) {
                                        reloadedDraft = dm;
                                    }
                                    if (filterSid.isEmpty() ||
                                        dm.value(QStringLiteral("space_id")).toString() == filterSid) {
                                        filteredDrafts.append(dm);
                                    }
                                }
                            }
                            self->m_spaceDrafts = filteredDrafts;
                            emit self->spaceDraftsChanged();
                        }
                        const QString authoritativeErr =
                            !reloadedDraft.value(QStringLiteral("last_error")).toString().trimmed().isEmpty()
                                ? reloadedDraft.value(QStringLiteral("last_error")).toString()
                                : fallbackErr;
                        if (self->m_postComposerOpen &&
                            self->m_postComposerDraft.value(QStringLiteral("id")).toString() == did) {
                            self->m_postComposerPublishing =
                                (reloadedDraft.value(QStringLiteral("publish_state")).toString() ==
                                 QLatin1String("publishing"));
                            if (!reloadedDraft.isEmpty()) {
                                self->m_postComposerDraft = reloadedDraft;
                            }
                            self->m_postComposerError = authoritativeErr;
                            emit self->postComposerChanged();
                        } else {
                            self->showErrorToast(errObj);
                        }
                        self->refreshContinueWorking();
                    });
            } else {
                if (self->m_postComposerOpen &&
                    self->m_postComposerDraft.value(QStringLiteral("id")).toString() == did) {
                    self->m_postComposerPublishing = false;
                    self->m_postComposerError = fallbackErr;
                    emit self->postComposerChanged();
                } else {
                    self->showErrorToast(*res.error);
                }
            }
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        const QVariantMap result = doc.object().toVariantMap();
        const QVariantMap createdPost = result.value(QStringLiteral("post")).toMap();
        const QString createdDocId = result.value(QStringLiteral("created_document_id")).toString().trimmed();

        // Opus Polish: Only close the composer if it belongs to the draft that just published!
        if (self->m_postComposerOpen &&
            self->m_postComposerDraft.value(QStringLiteral("id")).toString() == did) {
            self->m_postComposerPublishing = false;
            self->m_postComposerOpen = false;
            self->m_postComposerError.clear();
            emit self->postComposerChanged();
        }

        self->refreshSpaceDrafts();
        self->refreshContinueWorking();
        const QString createdSpaceId = createdPost.value(QStringLiteral("space_id")).toString();
        const QString parentPostId = createdPost.value(QStringLiteral("parent_post_id")).toString();
        if (self->m_forumActive && createdSpaceId == self->m_forumId) {
            self->refreshPlatformForum();
        } else if (!parentPostId.isEmpty() && parentPostId == self->m_activePostId) {
            self->fetchPostResponses(parentPostId, false);
            self->selectSpacePost(parentPostId, false);
        } else if (!self->m_activeSpaceLensId.isEmpty()) {
            self->fetchActiveSpacePosts(false);
        }

        if (!createdDocId.isEmpty()) {
            const QVariantMap docMeta = createdPost.value(QStringLiteral("document")).toMap();
            const QString docType = docMeta.value(QStringLiteral("doc_type"), QStringLiteral("memo")).toString();
            const QString docTitle = docMeta.value(QStringLiteral("title")).toString().isEmpty()
                                         ? createdPost.value(QStringLiteral("title")).toString()
                                         : docMeta.value(QStringLiteral("title")).toString();
            const QString docUrl = docMeta.value(QStringLiteral("url")).toString();
            const QString roomId = createdPost.value(QStringLiteral("room")).toMap().value(QStringLiteral("id")).toString();
            self->openDocument(createdDocId, docType, docTitle, docUrl, roomId);
        } else {
            const QString newPostId = createdPost.value(QStringLiteral("id")).toString();
            if (!newPostId.isEmpty() && parentPostId.isEmpty()) {
                self->selectSpacePost(newPostId, false);
            }
        }
    });
}

void AlkemioController::discardPostDraft(const QString &draftId) {
    const QString did = draftId.trimmed();
    if (did.isEmpty() || !m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->deletePostDraft(did, [self, sessionGen, did](BackendResult<bool> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        if (self->m_postComposerOpen &&
            self->m_postComposerDraft.value(QStringLiteral("id")).toString() == did) {
            self->m_postComposerOpen = false;
            self->m_postComposerPublishing = false;
            self->m_postComposerError.clear();
            emit self->postComposerChanged();
        }
        self->refreshSpaceDrafts();
        self->refreshContinueWorking();
    });
}

void AlkemioController::createStandaloneDocument(const QString &docType,
                                                 const QString &title,
                                                 const QString &parentId) {
    if (!m_backend) {
        return;
    }
    const QString pid = parentId.trimmed().isEmpty() ? m_activeSpaceLensId : parentId.trimmed();
    if (pid.isEmpty()) {
        return;
    }
    const QString cleanTitle = title.trimmed().isEmpty() ? QStringLiteral("Untitled") : title.trimmed();
    const QVariantMap req{
        {QStringLiteral("parent_id"), pid},
        {QStringLiteral("display_name"), cleanTitle},
        {QStringLiteral("doc_type"), docType.trimmed().isEmpty() ? QStringLiteral("memo") : docType.trimmed()},
    };
    const QString reqJson = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(req)).toJson(QJsonDocument::Compact));
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->createStandaloneDocumentJson(reqJson, [self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        const QVariantMap d = doc.object().toVariantMap();
        const QString docId = d.value(QStringLiteral("id")).toString().trimmed();
        if (!docId.isEmpty()) {
            self->openDocument(
                docId,
                d.value(QStringLiteral("doc_type"), QStringLiteral("memo")).toString(),
                d.value(QStringLiteral("title")).toString(),
                d.value(QStringLiteral("url")).toString());
        }
    });
}

void AlkemioController::submitEditPost(const QVariantMap &fields) {
    if (!m_backend || !m_postComposerIsEdit || m_postComposerEditPostId.isEmpty() || m_postComposerPublishing) {
        return;
    }
    QVariantMap req{
        {QStringLiteral("post_id"), m_postComposerEditPostId},
    };
    // Blocker #3: Merge user's submitted edits into `m_postComposerDraft` so a failed edit save
    // NEVER reverts or wipes the user's edited title/tagline/description!
    if (fields.contains(QStringLiteral("title"))) {
        const QString v = fields.value(QStringLiteral("title")).toString();
        req.insert(QStringLiteral("display_name"), v);
        m_postComposerDraft.insert(QStringLiteral("title"), v);
    }
    if (fields.contains(QStringLiteral("tagline"))) {
        const QString v = fields.value(QStringLiteral("tagline")).toString();
        req.insert(QStringLiteral("tagline"), v);
        m_postComposerDraft.insert(QStringLiteral("tagline"), v);
    }
    if (fields.contains(QStringLiteral("description"))) {
        const QString v = fields.value(QStringLiteral("description")).toString();
        req.insert(QStringLiteral("description"), v);
        m_postComposerDraft.insert(QStringLiteral("description"), v);
    }
    if (fields.contains(QStringLiteral("comments_enabled"))) {
        const bool v = fields.value(QStringLiteral("comments_enabled")).toBool();
        req.insert(QStringLiteral("comments_enabled"), v);
        m_postComposerDraft.insert(QStringLiteral("comments_enabled"), v);
    }
    m_postComposerPublishing = true;
    m_postComposerError.clear();
    emit postComposerChanged();

    const QString reqJson = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(req)).toJson(QJsonDocument::Compact));
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->updatePostJson(reqJson, [self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        self->m_postComposerPublishing = false;
        if (!res.isOk()) {
            self->m_postComposerError = !res.error->rawMessage.isEmpty()
                                            ? res.error->rawMessage
                                            : UserFacingError::message(*res.error);
            emit self->postComposerChanged();
            return;
        }
        self->m_postComposerOpen = false;
        emit self->postComposerChanged();
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isObject()) {
            self->applyUpdatedPostLocally(doc.object().toVariantMap());
        }
    });
}

void AlkemioController::setPostStatus(const QString &postId, const QString &event, int notifyMode) {
    const QString pid = postId.trimmed().isEmpty() ? m_activePostId : postId.trimmed();
    if (pid.isEmpty() || event.trimmed().isEmpty() || !m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->setPostStatusJson(pid, event.trimmed(), notifyMode, [self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (doc.isObject()) {
            self->applyUpdatedPostLocally(doc.object().toVariantMap());
        }
    });
}

void AlkemioController::deletePost(const QString &postId) {
    const QString pid = postId.trimmed().isEmpty() ? m_activePostId : postId.trimmed();
    if (pid.isEmpty() || !m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->deletePost(pid, [self, sessionGen, pid](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        // Opus Polish: Close docked Memo if it belonged to the deleted post/response, and clean up Review mode!
        auto maybeCloseDockedMemoForPost = [&](const QVariantMap &pm) {
            const QString docId = pm.value(QStringLiteral("document")).toMap().value(QStringLiteral("id")).toString();
            if (!docId.isEmpty() && self->m_dockedMemoId == docId) {
                self->closeDockedMemo();
            }
        };
        if (self->m_activePostId == pid) {
            maybeCloseDockedMemoForPost(self->m_activePostDetail);
            self->closeSpacePost();
        } else if (self->m_spaceReviewMode) {
            for (int i = 0; i < self->m_activePostResponses.size(); ++i) {
                const QVariantMap rm = self->m_activePostResponses.at(i).toMap();
                if (rm.value(QStringLiteral("id")).toString() == pid) {
                    maybeCloseDockedMemoForPost(rm);
                    self->m_activePostResponses.removeAt(i);
                    const int curCnt = qMax(0, self->m_activePostDetail.value(QStringLiteral("response_count")).toInt() - 1);
                    self->m_activePostDetail.insert(QStringLiteral("response_count"), curCnt);
                    if (self->m_activeResponseId == pid) {
                        if (self->m_activePostResponses.isEmpty()) {
                            self->exitReviewMode();
                        } else {
                            const int nextIdx = qMin(i, static_cast<int>(self->m_activePostResponses.size()) - 1);
                            const QVariantMap nextResp = self->m_activePostResponses.at(nextIdx).toMap();
                            self->m_activeResponseId = nextResp.value(QStringLiteral("id")).toString();
                            self->m_activeResponseDetail = nextResp;
                        }
                    }
                    emit self->spaceReviewChanged();
                    emit self->activePostChanged();
                    break;
                }
            }
        }
        if (self->m_forumActive) {
            self->refreshPlatformForum();
        } else if (!self->m_activeSpaceLensId.isEmpty()) {
            self->fetchActiveSpacePosts(false);
        }
    });
}

void AlkemioController::reactToPost(const QString &postId, const QString &emoji) {
    const QString pid = postId.trimmed().isEmpty() ? m_activePostId : postId.trimmed();
    if (pid.isEmpty() || !m_backend) {
        return;
    }
    QString currentMine;
    if (m_activeResponseDetail.value(QStringLiteral("id")).toString() == pid) {
        currentMine = m_activeResponseDetail.value(QStringLiteral("my_reaction_emoji")).toString();
    } else if (m_activePostDetail.value(QStringLiteral("id")).toString() == pid) {
        currentMine = m_activePostDetail.value(QStringLiteral("my_reaction_emoji")).toString();
    }
    // Clicking the already-selected reaction toggles it off (`emoji = ""`)
    const QString trimmed = emoji.trimmed();
    const QString effectiveEmoji = (!trimmed.isEmpty() && trimmed == currentMine) ? QString() : trimmed;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->reactToPostJson(pid, effectiveEmoji, [self, sessionGen, pid](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        if (!res.isOk()) {
            self->showErrorToast(*res.error);
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isObject()) {
            return;
        }
        const QVariantMap sum = doc.object().toVariantMap();
        auto patch = [&](QVariantMap &m) {
            m.insert(QStringLiteral("reaction_total"), sum.value(QStringLiteral("total")).toInt());
            m.insert(QStringLiteral("reaction_emojis"), sum.value(QStringLiteral("emojis")).toStringList());
            m.insert(QStringLiteral("my_reaction_emoji"), sum.value(QStringLiteral("my_reaction_emoji")));
            if (!sum.value(QStringLiteral("allowed")).toStringList().isEmpty()) {
                m.insert(QStringLiteral("allowed_reaction_emojis"), sum.value(QStringLiteral("allowed")).toStringList());
            }
        };
        if (self->m_activePostDetail.value(QStringLiteral("id")).toString() == pid) {
            patch(self->m_activePostDetail);
            emit self->activePostChanged();
        }
        if (self->m_activeResponseDetail.value(QStringLiteral("id")).toString() == pid) {
            patch(self->m_activeResponseDetail);
            emit self->spaceReviewChanged();
        }
        for (int i = 0; i < self->m_spacePosts.size(); ++i) {
            QVariantMap pm = self->m_spacePosts.at(i).toMap();
            if (pm.value(QStringLiteral("id")).toString() == pid) {
                patch(pm);
                self->m_spacePosts[i] = pm;
                self->rebuildSpaceNeedsYouAndWorkingList();
                emit self->spacePostsChanged();
                break;
            }
        }
        for (int c = 0; c < self->m_forumCategories.size(); ++c) {
            QVariantMap cat = self->m_forumCategories.at(c).toMap();
            QVariantList posts = cat.value(QStringLiteral("posts")).toList();
            bool patched = false;
            for (int p = 0; p < posts.size(); ++p) {
                QVariantMap pm = posts.at(p).toMap();
                if (pm.value(QStringLiteral("id")).toString() == pid) {
                    patch(pm);
                    posts[p] = pm;
                    patched = true;
                    break;
                }
            }
            if (patched) {
                cat.insert(QStringLiteral("posts"), posts);
                self->m_forumCategories[c] = cat;
                emit self->forumChanged();
                break;
            }
        }
    });
}

bool AlkemioController::isRoomWatched(const QString &roomId) const {
    return !roomId.trimmed().isEmpty() && m_watchedRoomIds.contains(roomId.trimmed());
}

void AlkemioController::hydrateRoomWatchedState(const QString &roomId) {
    const QString rid = roomId.trimmed();
    if (rid.isEmpty() || !m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->isRoomWatched(rid, [self, sessionGen, rid](BackendResult<bool> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const bool was = self->m_watchedRoomIds.contains(rid);
        if (*res.value) {
            self->m_watchedRoomIds.insert(rid);
        } else {
            self->m_watchedRoomIds.remove(rid);
        }
        if (was != *res.value) {
            emit self->watchedRoomsChanged();
        }
    });
}

void AlkemioController::refreshWatchedSpaceRooms(const QString &spaceId) {
    if (!m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->listWatchedSpaceRoomsJson(spaceId.trimmed(), [self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isArray()) {
            return;
        }
        bool changed = false;
        for (const QJsonValue &v : doc.array()) {
            const QString rid = v.toObject().value(QStringLiteral("room_id")).toString().trimmed();
            if (!rid.isEmpty() && !self->m_watchedRoomIds.contains(rid)) {
                self->m_watchedRoomIds.insert(rid);
                changed = true;
            }
        }
        if (changed) {
            emit self->watchedRoomsChanged();
        }
    });
}

void AlkemioController::toggleRoomWatched(const QString &roomId,
                                          const QString &spaceId,
                                          const QString &roomKind,
                                          const QString &title) {
    const QString rid = roomId.trimmed();
    if (rid.isEmpty() || !m_backend) {
        return;
    }
    const bool nextWatched = !m_watchedRoomIds.contains(rid);
    const QString sid = spaceId.trimmed().isEmpty() ? m_activeSpaceLensId : spaceId.trimmed();
    RoomKind kind = RoomKind::Comments;
    if (roomKind == QLatin1String("updates")) kind = RoomKind::Updates;
    else if (roomKind == QLatin1String("discussion")) kind = RoomKind::Discussion;

    if (nextWatched) {
        m_watchedRoomIds.insert(rid);
    } else {
        m_watchedRoomIds.remove(rid);
    }
    emit watchedRoomsChanged();

    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->setRoomWatched(rid, sid, kind, title, nextWatched,
                              [self, sessionGen, rid, nextWatched](BackendResult<Unit> res) {
                                  if (!self || self->m_sessionGen != sessionGen) {
                                      return;
                                  }
                                  if (!res.isOk()) {
                                      // Roll back optimistic state on error
                                      if (nextWatched) {
                                          self->m_watchedRoomIds.remove(rid);
                                      } else {
                                          self->m_watchedRoomIds.insert(rid);
                                      }
                                      emit self->watchedRoomsChanged();
                                      self->showErrorToast(*res.error);
                                  }
                              });
}

void AlkemioController::openSpaceSearch(const QString &initialScope) {
    const QString sc = initialScope.trimmed().isEmpty()
                           ? (m_activeSpaceLensId.isEmpty() ? QStringLiteral("all") : QStringLiteral("space"))
                           : initialScope.trimmed();
    m_spaceSearchScope = sc;
    m_spaceSearchOpen = true;
    emit spaceSearchChanged();
}

void AlkemioController::closeSpaceSearch() {
    if (!m_spaceSearchOpen) {
        return;
    }
    ++m_spaceSearchGen;
    m_spaceSearchOpen = false;
    m_spaceSearchLoading = false;
    emit spaceSearchChanged();
}

void AlkemioController::runSpaceSearch(const QString &terms,
                                       const QString &scope,
                                       const QString &category,
                                       bool loadMore) {
    if (!m_backend) {
        return;
    }
    if (loadMore && m_spaceSearchCursors.isEmpty()) {
        return;
    }
    QStringList termList;
    QString scopeIdToSend;
    QString stageIdToSend;
    QString catToSend;
    if (!loadMore) {
        const QString cleanTerms = terms.trimmed();
        const QString nextScope = scope.trimmed().isEmpty() ? m_spaceSearchScope : scope.trimmed();
        const QString nextCat = category.trimmed();
        m_spaceSearchQuery = cleanTerms;
        m_spaceSearchScope = nextScope;
        m_spaceSearchCategory = nextCat;
        m_spaceSearchCursors.clear();
        m_spaceSearchBuckets.clear();
        m_spaceSearchHasMore = false;
        m_spaceSearchError.clear();
        if (!cleanTerms.isEmpty()) {
            for (const QString &tok : cleanTerms.split(QLatin1Char(' '), Qt::SkipEmptyParts)) {
                termList.append(tok);
            }
        }
        if ((nextScope == QLatin1String("space") || nextScope == QLatin1String("stage")) &&
            !m_activeSpaceLensId.isEmpty()) {
            scopeIdToSend = m_activeSpaceLensId;
        }
        if (nextScope == QLatin1String("stage") && !m_activeSpaceStageId.isEmpty()) {
            stageIdToSend = m_activeSpaceStageId;
        }
        catToSend = nextCat;
        // Opus Polish: Snapshot query/scope/stage/category for subsequent "Load more" pagination!
        m_spaceSearchSnapTerms = termList;
        m_spaceSearchSnapScopeId = scopeIdToSend;
        m_spaceSearchSnapStageId = stageIdToSend;
        m_spaceSearchSnapCategory = catToSend;
    } else {
        termList = m_spaceSearchSnapTerms;
        scopeIdToSend = m_spaceSearchSnapScopeId;
        stageIdToSend = m_spaceSearchSnapStageId;
        catToSend = m_spaceSearchSnapCategory;
        m_spaceSearchError.clear();
    }
    m_spaceSearchLoading = true;
    m_spaceSearchHasSearched = true;
    emit spaceSearchChanged();

    QVariantMap queryObj{
        {QStringLiteral("terms"), termList},
        {QStringLiteral("types"), QStringList{}},
        // Server canonical default within `size * categories <= 40` budget!
        {QStringLiteral("size"), 0},
    };
    if (!scopeIdToSend.isEmpty()) {
        queryObj.insert(QStringLiteral("scope_id"), scopeIdToSend);
    }
    if (!stageIdToSend.isEmpty()) {
        queryObj.insert(QStringLiteral("stage_id"), stageIdToSend);
    }
    if (!catToSend.isEmpty()) {
        queryObj.insert(QStringLiteral("categories"), QStringList{catToSend});
    } else {
        queryObj.insert(QStringLiteral("categories"), QStringList{});
    }
    if (loadMore && !m_spaceSearchCursors.isEmpty()) {
        queryObj.insert(
            QStringLiteral("cursors_json"),
            QString::fromUtf8(QJsonDocument(QJsonObject::fromVariantMap(m_spaceSearchCursors))
                                  .toJson(QJsonDocument::Compact)));
    }
    const QString queryJson = QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(queryObj)).toJson(QJsonDocument::Compact));

    const std::uint64_t gen = ++m_spaceSearchGen;
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->searchAlkemioJson(queryJson, [self, gen, sessionGen, loadMore](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || gen != self->m_spaceSearchGen) {
            return;
        }
        self->m_spaceSearchLoading = false;
        if (!res.isOk()) {
            self->m_spaceSearchError = UserFacingError::message(*res.error);
            emit self->spaceSearchChanged();
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isArray()) {
            emit self->spaceSearchChanged();
            return;
        }
        const QVariantList incoming = doc.array().toVariantList();
        if (!loadMore) {
            self->m_spaceSearchBuckets = incoming;
        } else {
            // Merge paginated hits by category
            for (const QVariant &bv : incoming) {
                const QVariantMap bm = bv.toMap();
                const QString cat = bm.value(QStringLiteral("category")).toString();
                bool merged = false;
                for (int i = 0; i < self->m_spaceSearchBuckets.size(); ++i) {
                    QVariantMap existing = self->m_spaceSearchBuckets.at(i).toMap();
                    if (existing.value(QStringLiteral("category")).toString() == cat) {
                        QVariantList hits = existing.value(QStringLiteral("hits")).toList();
                        for (const QVariant &hv : bm.value(QStringLiteral("hits")).toList()) {
                            hits.append(hv);
                        }
                        existing.insert(QStringLiteral("hits"), hits);
                        existing.insert(QStringLiteral("cursor"), bm.value(QStringLiteral("cursor")));
                        self->m_spaceSearchBuckets[i] = existing;
                        merged = true;
                        break;
                    }
                }
                if (!merged) {
                    self->m_spaceSearchBuckets.append(bm);
                }
            }
        }
        self->m_spaceSearchCursors.clear();
        bool hasMore = false;
        for (const QVariant &bv : self->m_spaceSearchBuckets) {
            const QVariantMap bm = bv.toMap();
            const QString cat = bm.value(QStringLiteral("category")).toString();
            const QString cur = bm.value(QStringLiteral("cursor")).toString().trimmed();
            if (!cat.isEmpty() && !cur.isEmpty()) {
                self->m_spaceSearchCursors.insert(cat, cur);
                hasMore = true;
            }
        }
        self->m_spaceSearchHasMore = hasMore;
        emit self->spaceSearchChanged();
    });
}

void AlkemioController::openSpaceSearchHit(const QVariantMap &hit) {
    const QString id = hit.value(QStringLiteral("id")).toString().trimmed();
    const QString entityType = hit.value(QStringLiteral("entity_type")).toString().trimmed().toLower();
    const QString title = hit.value(QStringLiteral("title")).toString();
    const QString spaceId = hit.value(QStringLiteral("space_id")).toString().trimmed();
    const QString docKind = hit.value(QStringLiteral("document_kind")).toString().trimmed();
    const QString roomId = hit.value(QStringLiteral("room_id")).toString().trimmed();
    const QString url = hit.value(QStringLiteral("url")).toString().trimmed();

    closeSpaceSearch();
    if (entityType == QLatin1String("memo") || entityType == QLatin1String("whiteboard") ||
        entityType == QLatin1String("collabora_document") || !docKind.isEmpty()) {
        openDocument(id, docKind.isEmpty() ? entityType : docKind, title, url, roomId);
        return;
    }
    if (entityType == QLatin1String("space") || entityType == QLatin1String("subspace")) {
        activateSpaceLens(id.isEmpty() ? spaceId : id);
        return;
    }
    if (entityType == QLatin1String("post") || entityType == QLatin1String("callout")) {
        if (!spaceId.isEmpty()) {
            activateSpaceLens(spaceId);
        }
        if (!id.isEmpty()) {
            selectSpacePost(id);
        }
        return;
    }
    if (!roomId.isEmpty()) {
        setActiveNavSection(QStringLiteral("chats"));
        selectRoom(roomId);
        return;
    }
    if (!url.isEmpty()) {
        openLink(url);
    }
}

void AlkemioController::openSpaceApplyDialog(const QString &spaceId) {
    const QString sid = spaceId.trimmed().isEmpty() ? m_activeSpaceLensId : spaceId.trimmed();
    if (sid.isEmpty()) {
        return;
    }
    m_spaceApplySpaceId = sid;
    m_spaceApplySubmitting = false;
    m_spaceApplyError.clear();
    if (m_activeSpaceLensId == sid && !m_activeSpaceDetail.isEmpty()) {
        m_spaceApplySpaceName = m_activeSpaceDetail.value(QStringLiteral("summary")).toMap()
                                    .value(QStringLiteral("display_name")).toString();
        m_spaceApplyForm = m_activeSpaceDetail.value(QStringLiteral("application_form")).toMap();
        m_spaceApplyDialogOpen = true;
        emit spaceApplyChanged();
        return;
    }
    if (!m_backend) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->getSpaceDetailJson(sid, [self, sessionGen, sid](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
        if (!doc.isObject()) {
            return;
        }
        const QVariantMap detail = doc.object().toVariantMap();
        self->m_spaceApplySpaceId = sid;
        self->m_spaceApplySpaceName = detail.value(QStringLiteral("summary")).toMap()
                                          .value(QStringLiteral("display_name")).toString();
        self->m_spaceApplyForm = detail.value(QStringLiteral("application_form")).toMap();
        self->m_spaceApplyDialogOpen = true;
        emit self->spaceApplyChanged();
    });
}

void AlkemioController::closeSpaceApplyDialog() {
    if (!m_spaceApplyDialogOpen) {
        return;
    }
    m_spaceApplyDialogOpen = false;
    m_spaceApplySubmitting = false;
    m_spaceApplyError.clear();
    emit spaceApplyChanged();
}

void AlkemioController::submitSpaceApplication(const QString &spaceId, const QVariantList &answers) {
    const QString sid = spaceId.trimmed().isEmpty() ? m_spaceApplySpaceId : spaceId.trimmed();
    if (sid.isEmpty() || !m_backend || m_spaceApplySubmitting) {
        return;
    }
    // CRITICAL (`server-go` `membership_apply.go:172`): Preserve `question` VERBATIM (NEVER trim!)
    // and exact `sort_order` double matching `SpaceDetail.application_form`!
    QJsonArray serializedAnswers;
    for (const QVariant &av : answers) {
        const QVariantMap am = av.toMap();
        QJsonObject entry;
        entry.insert(QStringLiteral("question"), am.value(QStringLiteral("question")).toString());
        entry.insert(QStringLiteral("value"), am.value(QStringLiteral("value")).toString());
        entry.insert(QStringLiteral("sort_order"), am.value(QStringLiteral("sort_order")).toDouble());
        serializedAnswers.append(entry);
    }
    const QString answersJson = QString::fromUtf8(
        QJsonDocument(serializedAnswers).toJson(QJsonDocument::Compact));

    m_spaceApplySubmitting = true;
    m_spaceApplyError.clear();
    emit spaceApplyChanged();

    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->applyToSpaceJson(sid, answersJson, [self, sessionGen, sid](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen) {
            return;
        }
        self->m_spaceApplySubmitting = false;
        if (!res.isOk()) {
            const QString rawLc = res.error->rawMessage.toLower();
            const bool alreadyAppliedConflict =
                rawLc.contains(QLatin1String("conflict")) ||
                rawLc.contains(QLatin1String("already applied")) ||
                rawLc.contains(QLatin1String("already a member")) ||
                rawLc.contains(QLatin1String("pending"));
            if (alreadyAppliedConflict) {
                self->m_spaceApplyDialogOpen = false;
                self->m_spaceApplyError.clear();
                emit self->spaceApplyChanged();
                if (self->m_activeSpaceLensId == sid) {
                    self->fetchActiveSpaceDetail(sid);
                }
                self->refreshSpaces();
                self->showToastInternal(QStringLiteral("Application pending"));
                return;
            }
            self->m_spaceApplyError = !res.error->rawMessage.isEmpty()
                                          ? res.error->rawMessage
                                          : UserFacingError::message(*res.error);
            emit self->spaceApplyChanged();
            return;
        }
        self->m_spaceApplyDialogOpen = false;
        emit self->spaceApplyChanged();
        if (self->m_activeSpaceLensId == sid) {
            self->fetchActiveSpaceDetail(sid);
        }
        self->refreshSpaces();
    });
}

void AlkemioController::refreshPlatformForum() {
    if (!m_backend || !m_preferences.experimentalSpacesEnabled) {
        return;
    }
    const std::uint64_t sessionGen = m_sessionGen;
    QPointer<AlkemioController> self(this);
    m_backend->getPlatformForumJson([self, sessionGen](BackendResult<QString> res) {
        if (!self || self->m_sessionGen != sessionGen || !res.isOk()) {
            return;
        }
        const QString raw = res.value->trimmed();
        if (raw.isEmpty() || raw == QLatin1String("null")) {
            if (self->m_forumAvailable) {
                self->m_forumAvailable = false;
                self->m_forumActive = false;
                self->m_forumId.clear();
                self->m_forumCategories.clear();
                self->m_activeForumCategoryId.clear();
                emit self->forumChanged();
            }
            return;
        }
        const QJsonDocument doc = QJsonDocument::fromJson(raw.toUtf8());
        if (!doc.isObject()) {
            return;
        }
        const QVariantMap forum = doc.object().toVariantMap();
        const bool readable = forum.value(QStringLiteral("can_read")).toBool();
        self->m_forumAvailable = readable;
        self->m_forumId = readable ? forum.value(QStringLiteral("id")).toString() : QString();
        self->m_forumCategories = readable ? forum.value(QStringLiteral("categories")).toList() : QVariantList{};
        if (readable && self->m_activeForumCategoryId.isEmpty() && !self->m_forumCategories.isEmpty()) {
            self->m_activeForumCategoryId = self->m_forumCategories.first().toMap().value(QStringLiteral("id")).toString();
        }
        emit self->forumChanged();
    });
}

void AlkemioController::openPlatformForum(const QString &categoryId) {
    if (!m_preferences.experimentalSpacesEnabled) {
        return;
    }
    if (!m_forumAvailable) {
        refreshPlatformForum();
        return;
    }
    if (m_activeNavSection != QLatin1String("spaces")) {
        setActiveNavSection(QStringLiteral("spaces"));
    }
    // Blocker #2: Save active Space post & Review mode state BEFORE entering Forum, and exit Review mode cleanly!
    if (!m_forumActive) {
        m_savedSpacePostIdBeforeForum = m_activePostId;
        m_savedSpacePostDetailBeforeForum = m_activePostDetail;
        m_savedSpaceReviewModeBeforeForum = m_spaceReviewMode;
        m_savedSpaceResponseIdBeforeForum = m_activeResponseId;
        m_savedSpaceResponseDetailBeforeForum = m_activeResponseDetail;
        m_savedSpacePostResponsesBeforeForum = m_activePostResponses;
        if (m_spaceReviewMode) {
            m_spaceReviewMode = false;
            m_activeResponseId.clear();
            m_activeResponseDetail.clear();
            m_activePostResponses.clear();
            emit spaceReviewChanged();
        }
    }
    closeDockedMemo();
    closeSpaceDiscussion();
    m_spacesSwitcherOpen = false;
    m_forumActive = true;
    if (!categoryId.trimmed().isEmpty()) {
        m_activeForumCategoryId = categoryId.trimmed();
    } else if (m_activeForumCategoryId.isEmpty() && !m_forumCategories.isEmpty()) {
        m_activeForumCategoryId = m_forumCategories.first().toMap().value(QStringLiteral("id")).toString();
    }
    const QVariantList posts = activeForumPosts();
    if (!posts.isEmpty()) {
        const QVariantMap firstPost = posts.first().toMap();
        m_activePostId = firstPost.value(QStringLiteral("id")).toString();
        m_activePostDetail = firstPost;
    } else {
        m_activePostId.clear();
        m_activePostDetail.clear();
    }
    emit spacesSwitcherChanged();
    emit forumChanged();
    emit activePostChanged();
    syncSpaceLiveContext();
}

void AlkemioController::selectForumCategory(const QString &categoryId) {
    const QString cid = categoryId.trimmed();
    if (cid.isEmpty() || cid == m_activeForumCategoryId) {
        return;
    }
    m_activeForumCategoryId = cid;
    closeSpaceDiscussion();
    const QVariantList posts = activeForumPosts();
    if (!posts.isEmpty()) {
        const QVariantMap firstPost = posts.first().toMap();
        m_activePostId = firstPost.value(QStringLiteral("id")).toString();
        m_activePostDetail = firstPost;
    } else {
        m_activePostId.clear();
        m_activePostDetail.clear();
    }
    emit forumChanged();
    emit activePostChanged();
    syncSpaceLiveContext();
}

void AlkemioController::closePlatformForum() {
    if (!m_forumActive) {
        return;
    }
    // Blocker #2: Close any open Forum Discussion drawer & restore (or cleanly clear) Space post + Review state!
    closeSpaceDiscussion();
    m_forumActive = false;
    m_spacesSwitcherOpen = true;
    if (!m_activeSpaceLensId.isEmpty() && !m_savedSpacePostIdBeforeForum.isEmpty()) {
        m_activePostId = m_savedSpacePostIdBeforeForum;
        m_activePostDetail = m_savedSpacePostDetailBeforeForum;
        m_spaceReviewMode = m_savedSpaceReviewModeBeforeForum;
        m_activeResponseId = m_savedSpaceResponseIdBeforeForum;
        m_activeResponseDetail = m_savedSpaceResponseDetailBeforeForum;
        m_activePostResponses = m_savedSpacePostResponsesBeforeForum;
    } else {
        m_activePostId.clear();
        m_activePostDetail.clear();
        m_spaceReviewMode = false;
        m_activeResponseId.clear();
        m_activeResponseDetail.clear();
        m_activePostResponses.clear();
    }
    m_savedSpacePostIdBeforeForum.clear();
    m_savedSpacePostDetailBeforeForum.clear();
    m_savedSpaceReviewModeBeforeForum = false;
    m_savedSpaceResponseIdBeforeForum.clear();
    m_savedSpaceResponseDetailBeforeForum.clear();
    m_savedSpacePostResponsesBeforeForum.clear();
    emit forumChanged();
    emit spacesSwitcherChanged();
    emit activePostChanged();
    emit spaceReviewChanged();
    syncSpaceLiveContext();
}

void AlkemioController::syncSpaceLiveContext() {
    if (!m_backend) {
        return;
    }
    const bool inSpaces = m_preferences.experimentalSpacesEnabled &&
                          (m_activeNavSection == QLatin1String("spaces")) &&
                          (m_authState == QLatin1String("ready"));
    const QString nextSpace = (inSpaces && !m_forumActive) ? m_activeSpaceLensId : QString();
    const QString nextPost = inSpaces ? m_activePostId : QString();
    const QString nextForum = (inSpaces && m_forumActive) ? m_forumId : QString();
    if (nextSpace == m_lastLiveSpaceId && nextPost == m_lastLivePostId && nextForum == m_lastLiveForumId) {
        return;
    }
    m_lastLiveSpaceId = nextSpace;
    m_lastLivePostId = nextPost;
    m_lastLiveForumId = nextForum;
    m_backend->setLiveContext(nextSpace, nextPost, nextForum, [](BackendResult<Unit>) {});
}

void AlkemioController::applyUpdatedPostLocally(const QVariantMap &updatedPost) {
    const QString pid = updatedPost.value(QStringLiteral("id")).toString().trimmed();
    if (pid.isEmpty()) {
        return;
    }
    if (m_activePostId == pid) {
        m_activePostDetail = updatedPost;
        emit activePostChanged();
    }
    if (m_activeResponseId == pid) {
        m_activeResponseDetail = updatedPost;
        emit spaceReviewChanged();
    }
    for (int i = 0; i < m_spacePosts.size(); ++i) {
        if (m_spacePosts.at(i).toMap().value(QStringLiteral("id")).toString() == pid) {
            m_spacePosts[i] = updatedPost;
            rebuildSpaceNeedsYouAndWorkingList();
            emit spacePostsChanged();
            break;
        }
    }
    for (int c = 0; c < m_forumCategories.size(); ++c) {
        QVariantMap cat = m_forumCategories.at(c).toMap();
        QVariantList posts = cat.value(QStringLiteral("posts")).toList();
        bool patched = false;
        for (int p = 0; p < posts.size(); ++p) {
            if (posts.at(p).toMap().value(QStringLiteral("id")).toString() == pid) {
                posts[p] = updatedPost;
                patched = true;
                break;
            }
        }
        if (patched) {
            cat.insert(QStringLiteral("posts"), posts);
            m_forumCategories[c] = cat;
            emit forumChanged();
            break;
        }
    }
}

void AlkemioController::flashSpaceLiveUpdatedBanner() {
    m_spaceLiveUpdatedVisible = true;
    emit spaceLiveUpdatedChanged();
    m_spaceLiveUpdatedTimer.start();
}

void AlkemioController::handleSpaceLiveEvent(const QString &eventJson, bool refreshAll) {
    if (m_authState != QLatin1String("ready")) {
        return;
    }
    if (refreshAll) {
        refreshNotificationsFeed(false);
        if (m_preferences.experimentalSpacesEnabled) {
            if (m_forumActive) {
                refreshPlatformForum();
            } else if (!m_activeSpaceLensId.isEmpty()) {
                fetchActiveSpacePosts(false);
                fetchActiveSpaceActivity();
            }
        }
        return;
    }
    const QJsonDocument doc = QJsonDocument::fromJson(eventJson.toUtf8());
    if (!doc.isObject()) {
        return;
    }
    const QVariantMap ev = doc.object().toVariantMap();
    const QString kind = ev.value(QStringLiteral("kind")).toString();
    // Always process live Activity unread count changes even when Experimental Spaces is OFF!
    if (kind == QLatin1String("notifications_unread_count_changed")) {
        m_notifications.setUnreadCount(ev.value(QStringLiteral("count")).toInt());
        refreshNotificationsFeed(false);
        emit activityBadgeChanged();
        return;
    }
    if (!m_preferences.experimentalSpacesEnabled) {
        return;
    }
    if (kind == QLatin1String("space_activity_created")) {
        const QString sid = ev.value(QStringLiteral("space_id")).toString();
        if (!sid.isEmpty() && sid == m_activeSpaceLensId) {
            const QVariantMap act = ev.value(QStringLiteral("activity")).toMap();
            if (!act.isEmpty()) {
                m_spaceActivity.prepend(act);
                emit spaceActivityChanged();
            }
            fetchActiveSpacePosts(false);
            flashSpaceLiveUpdatedBanner();
        }
    } else if (kind == QLatin1String("post_changed")) {
        const QVariantMap post = ev.value(QStringLiteral("post")).toMap();
        if (!post.isEmpty()) {
            applyUpdatedPostLocally(post);
            const QString pid = post.value(QStringLiteral("id")).toString();
            if (pid == m_activePostId || pid == m_activeResponseId) {
                flashSpaceLiveUpdatedBanner();
            }
        }
    } else if (kind == QLatin1String("response_created")) {
        const QString parentId = ev.value(QStringLiteral("parent_post_id")).toString();
        const QVariantMap resp = ev.value(QStringLiteral("response")).toMap();
        if (!parentId.isEmpty() && parentId == m_activePostId && !resp.isEmpty()) {
            const QString rid = resp.value(QStringLiteral("id")).toString();
            bool exists = false;
            for (const QVariant &rv : m_activePostResponses) {
                if (rv.toMap().value(QStringLiteral("id")).toString() == rid) {
                    exists = true;
                    break;
                }
            }
            if (!exists) {
                m_activePostResponses.prepend(resp);
                const int prevCount = m_activePostDetail.value(QStringLiteral("response_count")).toInt();
                m_activePostDetail.insert(
                    QStringLiteral("response_count"),
                    qMax(prevCount + 1, static_cast<int>(m_activePostResponses.size())));
                emit spaceReviewChanged();
                emit activePostChanged();
                flashSpaceLiveUpdatedBanner();
            }
        }
    } else if (kind == QLatin1String("forum_discussion_created")) {
        const QString fid = ev.value(QStringLiteral("forum_id")).toString();
        if (!fid.isEmpty() && fid == m_forumId) {
            refreshPlatformForum();
            if (m_forumActive) {
                flashSpaceLiveUpdatedBanner();
            }
        }
    }
}

} // namespace alkemio::bridge
