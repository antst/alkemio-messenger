#include "bridge/WopiDocumentController.h"
#include "bridge/UserFacingError.h"

#include <QDateTime>
#include <QUrl>

namespace alkemio::bridge {

WopiDocumentController::WopiDocumentController(
    AlkemioBackend *backend,
    QString documentId,
    QString fallbackTitle,
    QString fallbackDocType,
    QString webUrl,
    QString discussionRoomId,
    std::function<void(const QString &)> openExternalUrlFn,
    QObject *parent)
    : QObject(parent),
      m_backend(backend),
      m_documentId(std::move(documentId)),
      m_docType(fallbackDocType.isEmpty() ? QStringLiteral("office_text") : std::move(fallbackDocType)),
      m_title(fallbackTitle.isEmpty() ? QStringLiteral("Document") : std::move(fallbackTitle)),
      m_webUrl(std::move(webUrl)),
      m_discussionRoomId(std::move(discussionRoomId)),
      m_discussionTimeline(new TimelineModel(this)),
      m_openExternalUrlFn(std::move(openExternalUrlFn)) {
    m_refreshTimer.setSingleShot(true);
    connect(&m_refreshTimer, &QTimer::timeout, this, &WopiDocumentController::handleRefreshTimerTick);

    if (m_backend) {
        connect(m_backend, &AlkemioBackend::timelineUpdated, this, [this](const QString &roomId) {
            if (!m_closed && m_discussionVisible && !m_discussionRoomId.isEmpty() &&
                roomId == m_discussionRoomId) {
                refreshDiscussionTimeline();
            }
        });
    }
}

WopiDocumentController::~WopiDocumentController() {
    closeSession();
}

bool WopiDocumentController::hasWebUrl() const {
    return WopiOriginPolicy::isValidEditorUrl(QUrl(m_webUrl));
}

bool WopiDocumentController::hasWebEngine() const {
#ifdef ALKEMIO_HAS_QT_WEBENGINE
    return true;
#else
    return false;
#endif
}

void WopiDocumentController::updateContext(const QString &fallbackTitle,
                                           const QString &fallbackDocType,
                                           const QString &webUrl,
                                           const QString &discussionRoomId) {
    bool changed = false;
    if (!fallbackTitle.isEmpty() && m_title.isEmpty()) {
        m_title = fallbackTitle;
        changed = true;
    }
    if (!fallbackDocType.isEmpty() && m_docType.isEmpty()) {
        m_docType = fallbackDocType;
        changed = true;
    }
    if (!webUrl.isEmpty() && m_webUrl != webUrl) {
        m_webUrl = webUrl;
        changed = true;
    }
    if (changed) {
        emit sessionChanged();
    }
    if (!discussionRoomId.isEmpty() && discussionRoomId != m_discussionRoomId) {
        const bool wasVisible = m_discussionVisible;
        releaseDiscussionInterest();
        m_discussionRoomId = discussionRoomId;
        emit discussionChanged();
        if (wasVisible) {
            acquireDiscussionInterest();
        }
    }
}

void WopiDocumentController::reloadSession() {
    reloadSessionInternal(/*isBackgroundRefresh=*/false);
}

void WopiDocumentController::reloadSessionInternal(bool isBackgroundRefresh) {
    if (m_closed || !m_backend || m_documentId.isEmpty()) {
        return;
    }
    m_refreshTimer.stop();
    const quint64 gen = ++m_loadGen;
    if (!isBackgroundRefresh) {
        m_loading = true;
        emit loadingChanged();
        if (!m_errorText.isEmpty()) {
            m_errorText.clear();
            emit errorChanged();
        }
    }

    QPointer<WopiDocumentController> self(this);
    m_backend->openWopiDocument(
        m_documentId, [self, gen, isBackgroundRefresh](BackendResult<WopiDocumentSessionDto> res) {
            if (!self || self->m_closed || gen != self->m_loadGen) {
                return;
            }
            if (!isBackgroundRefresh) {
                self->m_loading = false;
                emit self->loadingChanged();
            }

            if (!res.isOk()) {
                self->m_errorText = res.error ? UserFacingError::message(*res.error)
                                              : QStringLiteral("Couldn't open the document.");
                emit self->errorChanged();
                // On background token refresh error, KEEP the live editor intact and retry with >= 60s backoff!
                if (isBackgroundRefresh && !self->m_editorUrl.isEmpty()) {
                    self->m_refreshTimer.start(static_cast<int>(WopiOriginPolicy::kMinRefreshBackoffMs));
                }
                return;
            }
            const auto &s = *res.value;
            const QUrl parsedEditor(s.editorUrl);
            if (!WopiOriginPolicy::isValidEditorUrl(parsedEditor)) {
                self->m_errorText = QStringLiteral("Document editor URL failed origin security validation.");
                emit self->errorChanged();
                return;
            }

            if (!self->m_errorText.isEmpty()) {
                self->m_errorText.clear();
                emit self->errorChanged();
            }
            if (!s.docType.isEmpty()) {
                self->m_docType = s.docType;
            }
            if (!s.title.isEmpty()) {
                self->m_title = s.title;
            }
            self->m_editorUrl = s.editorUrl;
            self->m_verifiedHost = WopiOriginPolicy::originDisplayHost(parsedEditor);
            self->m_canEdit = s.canEdit;
            self->m_editDeniedReason = s.editDeniedReason;
            self->m_expiresAtMs = s.expiresAtMs;
            ++self->m_refreshCount;
            emit self->sessionChanged();
            self->scheduleRefreshBeforeExpiry();
        });
}

void WopiDocumentController::handleRefreshTimerTick() {
    if (m_closed) {
        return;
    }
    const bool forced = m_forceReloadNextTick;
    m_forceReloadNextTick = false;
    const std::int64_t nowMs = QDateTime::currentMSecsSinceEpoch();
    // When expiry is still > 20 minutes away (e.g. multi-hour token woken from 1h chunk),
    // re-arm the timer WITHOUT reloading the live editor!
    if (!forced && !WopiOriginPolicy::shouldReloadNow(m_expiresAtMs, nowMs)) {
        scheduleRefreshBeforeExpiry();
        return;
    }
    reloadSessionInternal(/*isBackgroundRefresh=*/true);
}

int WopiDocumentController::classifyNavigationUrl(const QString &targetUrl) const {
    const auto action = WopiOriginPolicy::classifyNavigation(QUrl(m_editorUrl), QUrl(targetUrl));
    return static_cast<int>(action);
}

void WopiDocumentController::openExternalLink(const QString &targetUrl) {
    const auto action = WopiOriginPolicy::classifyNavigation(QUrl(m_editorUrl), QUrl(targetUrl));
    if (action == WopiNavigationAction::OpenExternalBrowser && m_openExternalUrlFn) {
        m_openExternalUrlFn(targetUrl);
    }
}

void WopiDocumentController::openInBrowser() {
    // SECURITY (`ADR-0018`): NEVER fall back to `m_editorUrl` — it embeds the short-lived WOPI access token!
    if (!m_openExternalUrlFn || !hasWebUrl()) {
        return;
    }
    m_openExternalUrlFn(m_webUrl);
}

void WopiDocumentController::setDiscussionVisible(bool visible) {
    if (m_closed) {
        return;
    }
    if (visible && m_discussionRoomId.isEmpty()) {
        visible = false;
    }
    if (m_discussionVisible == visible) {
        return;
    }
    m_discussionVisible = visible;
    emit discussionChanged();
    if (m_discussionVisible) {
        acquireDiscussionInterest();
    } else {
        releaseDiscussionInterest();
    }
}

void WopiDocumentController::toggleDiscussion() {
    setDiscussionVisible(!m_discussionVisible);
}

void WopiDocumentController::sendDiscussionMessage(const QString &text) {
    if (m_closed || !m_backend || m_discussionRoomId.isEmpty()) {
        emit discussionSendFinished(false);
        return;
    }
    const QString trimmed = text.trimmed();
    if (trimmed.isEmpty()) {
        emit discussionSendFinished(false);
        return;
    }
    const QString targetRoom = m_discussionRoomId;
    QPointer<WopiDocumentController> self(this);
    m_backend->sendTextMessage(
        targetRoom, trimmed, QString(),
        [self, targetRoom](BackendResult<TimelineItemDto> res) {
            if (!self) {
                return;
            }
            if (self->m_closed || !res.isOk()) {
                emit self->discussionSendFinished(false);
                return;
            }
            if (self->m_discussionRoomId == targetRoom) {
                self->refreshDiscussionTimeline();
            }
            emit self->discussionSendFinished(true);
        });
}

void WopiDocumentController::closeSession() {
    if (m_closed) {
        return;
    }
    m_closed = true;
    ++m_loadGen;
    m_refreshTimer.stop();
    if (m_discussionVisible) {
        m_discussionVisible = false;
        emit discussionChanged();
    }
    releaseDiscussionInterest();
}

void WopiDocumentController::armRefreshTimerForTest(int delayMs, bool forceReloadOnTick) {
    if (m_closed || delayMs <= 0) {
        return;
    }
    m_forceReloadNextTick = forceReloadOnTick;
    m_refreshTimer.start(delayMs);
}

void WopiDocumentController::acquireDiscussionInterest() {
    if (m_closed || !m_backend || m_discussionRoomId.isEmpty()) {
        return;
    }
    releaseDiscussionInterest();
    refreshDiscussionTimeline();
    const quint64 leaseGen = ++m_discussionLeaseGen;
    QPointer<WopiDocumentController> self(this);
    QPointer<AlkemioBackend> backendPtr(m_backend);
    m_backend->acquireRoomInterest(
        m_discussionRoomId, RoomKind::Comments,
        [self, backendPtr, leaseGen](BackendResult<quint64> res) {
            if (!res.isOk() || !res.value || *res.value == 0) {
                return;
            }
            const quint64 leaseId = *res.value;
            if (!self || self->m_closed || !self->m_discussionVisible || leaseGen != self->m_discussionLeaseGen) {
                if (backendPtr) {
                    backendPtr->releaseRoomInterest(leaseId, [](BackendResult<Unit>) {});
                }
                return;
            }
            self->m_discussionLeaseId = leaseId;
            self->refreshDiscussionTimeline();
        });
}

void WopiDocumentController::releaseDiscussionInterest() {
    ++m_discussionLeaseGen;
    if (m_discussionLeaseId != 0 && m_backend) {
        const quint64 leaseId = m_discussionLeaseId;
        m_discussionLeaseId = 0;
        m_backend->releaseRoomInterest(leaseId, [](BackendResult<Unit>) {});
    }
}

void WopiDocumentController::refreshDiscussionTimeline() {
    if (!m_backend || m_discussionRoomId.isEmpty() || !m_discussionTimeline) {
        return;
    }
    m_discussionTimeline->setItems(m_backend->cachedTimeline(m_discussionRoomId));
}

void WopiDocumentController::scheduleRefreshBeforeExpiry() {
    if (m_closed) {
        return;
    }
    const std::int64_t nowMs = QDateTime::currentMSecsSinceEpoch();
    const std::int64_t delayMs = WopiOriginPolicy::computeRefreshDelayMs(m_expiresAtMs, nowMs);
    if (delayMs > 0) {
        m_refreshTimer.start(static_cast<int>(delayMs));
    }
}

} // namespace alkemio::bridge
