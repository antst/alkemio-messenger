#include "bridge/WhiteboardDocumentController.h"
#include "bridge/UserFacingError.h"

#include <QClipboard>
#include <QColor>
#include <QDateTime>
#include <QFile>
#include <QGuiApplication>
#include <QImageReader>
#include <QSaveFile>
#include <QUrl>

namespace alkemio::bridge {

namespace {

bool isValidHttpLink(const QString &rawUrl) {
    const QUrl parsed(rawUrl.trimmed());
    return parsed.isValid() &&
           (parsed.scheme() == QLatin1String("https") || parsed.scheme() == QLatin1String("http")) &&
           !parsed.host().isEmpty();
}

QString monogramForName(const QString &name) {
    const QStringList parts = name.trimmed().split(QLatin1Char(' '), Qt::SkipEmptyParts);
    if (parts.size() >= 2) {
        return (parts.first().left(1) + parts.last().left(1)).toUpper();
    }
    if (!parts.isEmpty()) {
        return parts.first().left(2).toUpper();
    }
    return QStringLiteral("AL");
}

QString contrastTextHexForColor(const QString &hexColor) {
    const QColor c(hexColor);
    if (!c.isValid()) {
        return QStringLiteral("#FFFFFF");
    }
    const double luma = 0.2126 * c.redF() + 0.7152 * c.greenF() + 0.0722 * c.blueF();
    return luma > 0.56 ? QStringLiteral("#111316") : QStringLiteral("#FFFFFF");
}

} // namespace

WhiteboardDocumentController::WhiteboardDocumentController(AlkemioBackend *backend,
                                                           QString documentId,
                                                           QString initialTitle,
                                                           QString initialBrowserUrl,
                                                           QObject *parent)
    : QObject(parent),
      m_backend(backend),
      m_documentId(std::move(documentId)),
      m_title(initialTitle.trimmed().isEmpty() ? QStringLiteral("Whiteboard") : initialTitle.trimmed()),
      m_contextLine(QStringLiteral("Whiteboard")),
      m_browserUrl(std::move(initialBrowserUrl)) {
    m_status.phase = QStringLiteral("connecting");
    m_status.viewOnly = true;
    m_status.editable = false;
    m_assetPool.setMaxThreadCount(2);

    m_toastTimer.setSingleShot(true);
    m_toastTimer.setInterval(4000);
    connect(&m_toastTimer, &QTimer::timeout, this, [this]() {
        if (!m_statusToast.isEmpty()) {
            m_statusToast.clear();
            emit statusToastChanged();
        }
    });

    // Throttle viewport awareness reports to <= 100 ms (zero FFI calls per pan/zoom frame).
    m_viewportTimer.setSingleShot(true);
    m_viewportTimer.setInterval(100);
    connect(&m_viewportTimer, &QTimer::timeout, this, &WhiteboardDocumentController::flushPendingViewport);

    // Throttle pointer awareness reports to <= 50 ms.
    m_pointerTimer.setSingleShot(true);
    m_pointerTimer.setInterval(50);
    connect(&m_pointerTimer, &QTimer::timeout, this, &WhiteboardDocumentController::flushPendingPointer);

    // Ephemeral reaction pop animation timer (runs ONLY while reactions are active).
    m_reactionTimer.setInterval(33);
    connect(&m_reactionTimer, &QTimer::timeout, this, &WhiteboardDocumentController::tickReactions);

    if (m_backend) {
        connect(m_backend.data(), &AlkemioBackend::documentChanged, this,
                &WhiteboardDocumentController::handleDocumentEvent);
    }
}

WhiteboardDocumentController::~WhiteboardDocumentController() {
    m_viewportTimer.stop();
    m_pointerTimer.stop();
    m_reactionTimer.stop();
    m_assetPool.clear();
    m_assetPool.waitForDone();
}

void WhiteboardDocumentController::attachSession(std::shared_ptr<BoardSessionBridge> session) {
    m_session = std::move(session);
    m_loading = false;
    m_revision = 0;
    emit sessionChanged();
    pullFrame(/*forceFull=*/true);
}

void WhiteboardDocumentController::applyDocumentInfo(const DocumentInfoDto &info) {
    if (!info.found) {
        return;
    }
    if (!info.title.trimmed().isEmpty()) {
        m_title = info.title.trimmed();
    }
    if (!info.context.trimmed().isEmpty()) {
        m_contextLine = QStringLiteral("Whiteboard \u00B7 %1").arg(info.context.trimmed());
    } else {
        m_contextLine = QStringLiteral("Whiteboard");
    }
    if (!info.url.trimmed().isEmpty()) {
        m_browserUrl = info.url.trimmed();
    }
    emit metadataChanged();
}

void WhiteboardDocumentController::setOpenFailed(const BackendError &error) {
    m_loading = false;
    m_status.phase = QStringLiteral("ended");
    m_status.banner = QStringLiteral("unavailable");
    emit sessionChanged();
    emit statusChanged();
    showToast(UserFacingError::message(error));
}

void WhiteboardDocumentController::handleDocumentEvent(const QString &sessionId, bool refreshAll) {
    if (!m_session) {
        return;
    }
    if (!refreshAll && !sessionId.isEmpty() && sessionId != m_session->sessionId()) {
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::pullFrame(bool forceFull) {
    if (!m_session) {
        return;
    }
    const auto statusRes = m_session->status();
    if (statusRes.isOk()) {
        m_status = *statusRes.value;
        m_status.viewOnly = true;
        m_status.editable = false;
        emit statusChanged();
    }

    const std::optional<quint64> since =
        (!forceFull && m_revision > 0) ? std::optional<quint64>(m_revision) : std::nullopt;
    const auto frameRes = m_session->takeFrame(since);
    // CRITICAL: Always call park() after pulling so alkemio-core's shared DocumentChanged latch re-arms.
    m_session->park();

    if (!frameRes.isOk()) {
        showToast(UserFacingError::message(*frameRes.error));
        return;
    }
    applyFrame(*frameRes.value);
}

void WhiteboardDocumentController::applyFrame(const BoardFrameDto &frame) {
    bool sceneDirty = false;
    if (frame.full) {
        m_items.clear();
        m_order.clear();
        sceneDirty = true;
    }

    for (const QString &remId : frame.removes) {
        if (m_items.remove(remId) > 0) {
            sceneDirty = true;
        }
        m_order.removeAll(remId);
    }

    for (const auto &dto : frame.upserts) {
        DecodedBoardItem decoded;
        decoded.meta = dto;
        auto res = alkemio::board::decodeAkdl(dto.ops);
        decoded.decodedOk = res.ok;
        if (res.ok) {
            decoded.stream = std::move(res.stream);
        }
        m_items.insert(dto.id, std::move(decoded));
        if (!frame.hasOrder && !m_order.contains(dto.id)) {
            m_order.append(dto.id);
        }
        sceneDirty = true;
    }

    if (frame.hasOrder) {
        m_order = frame.order;
        sceneDirty = true;
    }

    if (!frame.backgroundColor.isEmpty() && frame.backgroundColor != m_backgroundColor) {
        m_backgroundColor = frame.backgroundColor;
        sceneDirty = true;
    }

    if (frame.sceneBounds.has_value() || frame.full) {
        m_sceneBounds = frame.sceneBounds;
        sceneDirty = true;
    }

    if (frame.full || !frame.upserts.isEmpty() || !frame.removes.isEmpty() ||
        frame.hasOrder || !frame.frames.isEmpty()) {
        m_frames = frame.frames;
        if (m_activeFrameIndex >= m_frames.size()) {
            m_activeFrameIndex = m_frames.isEmpty() ? -1 : 0;
            emit activeFrameChanged();
        }
        sceneDirty = true;
    }

    if (frame.rev > m_revision || frame.full) {
        m_revision = frame.rev;
        sceneDirty = true;
    }

    bool overlayDirty = false;
    if (frame.overlay.has_value()) {
        const QString prevFollowedName = m_followedUserName;
        const QString prevFollowedId = m_followedClientId;
        m_overlay = *frame.overlay;

        QString newFollowedId;
        QString newFollowedName;
        for (const auto &c : m_overlay.cursors) {
            if (c.isFollowed) {
                newFollowedId = QString::number(c.clientId);
                newFollowedName = c.displayName.trimmed().isEmpty()
                                      ? QStringLiteral("Collaborator")
                                      : c.displayName.trimmed();
                break;
            }
        }
        if (!prevFollowedId.isEmpty() && newFollowedId.isEmpty() && !prevFollowedName.isEmpty()) {
            // Followed user left the board.
            showToast(QStringLiteral("%1 left, so you're no longer following.").arg(prevFollowedName));
        }
        m_followedClientId = newFollowedId;
        m_followedUserName = newFollowedName;
        overlayDirty = true;
    }

    if (!frame.effects.isEmpty()) {
        const qint64 now = QDateTime::currentMSecsSinceEpoch();
        for (const auto &ef : frame.effects) {
            if (ef.kind == QLatin1String("reaction") && !ef.emoji.isEmpty()) {
                m_activeReactions.append(ActiveBoardReaction{
                    ef.emoji, ef.x, ef.y, ef.senderName, ef.color, now});
                overlayDirty = true;
            }
        }
        if (!m_activeReactions.isEmpty() && !m_reactionTimer.isActive()) {
            m_reactionTimer.start();
        }
    }

    if (!frame.assetRequests.isEmpty()) {
        requestAssets(frame.assetRequests);
    }

    if (sceneDirty) {
        emit sceneChanged();
    }
    if (overlayDirty) {
        emit overlayChanged();
    }
    if (frame.cameraFitRect.has_value() && frame.cameraFitRect->isValid()) {
        emit cameraFitRequested(frame.cameraFitRect->x, frame.cameraFitRect->y,
                                frame.cameraFitRect->width, frame.cameraFitRect->height);
    }
}

void WhiteboardDocumentController::requestAssets(const QVector<BoardAssetRequestDto> &requests) {
    if (!m_session) {
        return;
    }
    QPointer<WhiteboardDocumentController> self(this);
    for (const auto &req : requests) {
        if (req.fileId.isEmpty() || req.storageId.isEmpty()) {
            continue;
        }
        if (m_images.contains(req.fileId) || m_inflightAssets.contains(req.fileId)) {
            continue;
        }
        m_inflightAssets.insert(req.fileId);
        const QString fileId = req.fileId;
        m_session->resolveAsset(req.storageId, req.size, [self, fileId](BackendResult<QString> res) {
            if (!self) {
                return;
            }
            if (!res.isOk() || res.value->isEmpty()) {
                self->m_inflightAssets.remove(fileId);
                return;
            }
            const QString localPath = *res.value;
            self->m_assetPool.start([self, fileId, localPath]() {
                QImageReader reader(localPath);
                reader.setAutoTransform(true);
                QImage img = reader.read();
                QMetaObject::invokeMethod(
                    self,
                    [self, fileId, img = std::move(img)]() mutable {
                        if (!self) {
                            return;
                        }
                        self->m_inflightAssets.remove(fileId);
                        if (!img.isNull()) {
                            self->m_images.insert(fileId, std::move(img));
                            emit self->sceneChanged();
                        }
                    },
                    Qt::QueuedConnection);
            });
        });
    }
}

QVariantList WhiteboardDocumentController::framesVariant() const {
    QVariantList out;
    out.reserve(m_frames.size());
    for (int i = 0; i < m_frames.size(); ++i) {
        const auto &fr = m_frames.at(i);
        out.append(QVariantMap{
            {QStringLiteral("frameId"), fr.id},
            {QStringLiteral("name"), fr.name.isEmpty() ? QStringLiteral("Frame %1").arg(i + 1) : fr.name},
            {QStringLiteral("x"), fr.x},
            {QStringLiteral("y"), fr.y},
            {QStringLiteral("width"), fr.width},
            {QStringLiteral("height"), fr.height},
            {QStringLiteral("index"), i},
        });
    }
    return out;
}

QVariantList WhiteboardDocumentController::collaboratorsVariant() const {
    QVariantList out;
    out.reserve(m_overlay.cursors.size());
    for (const auto &c : m_overlay.cursors) {
        const QString name = c.displayName.trimmed().isEmpty()
                                 ? QStringLiteral("Collaborator")
                                 : c.displayName.trimmed();
        const QString fillHex = c.color.isEmpty() ? QStringLiteral("#0B7285") : c.color;
        out.append(QVariantMap{
            {QStringLiteral("clientId"), QString::number(c.clientId)},
            {QStringLiteral("name"), name},
            {QStringLiteral("monogram"), monogramForName(name)},
            {QStringLiteral("color"), fillHex},
            {QStringLiteral("textColor"), contrastTextHexForColor(fillHex)},
            {QStringLiteral("isFollowed"), c.isFollowed},
            {QStringLiteral("hasViewport"), c.viewportBounds.has_value() && c.viewportBounds->isValid()},
        });
    }
    return out;
}

QVariantMap WhiteboardDocumentController::activeTimerVariant() const {
    if (!m_overlay.timer.has_value()) {
        return {{QStringLiteral("active"), false},
                {QStringLiteral("startedBy"), QString()},
                {QStringLiteral("remainingSeconds"), 0},
                {QStringLiteral("formattedText"), QString()}};
    }
    const quint32 secs = m_overlay.timer->remainingSeconds;
    const quint32 mins = secs / 60;
    const quint32 rem = secs % 60;
    const QString fmt = QStringLiteral("%1:%2")
                            .arg(mins, 2, 10, QLatin1Char('0'))
                            .arg(rem, 2, 10, QLatin1Char('0'));
    return {
        {QStringLiteral("active"), true},
        {QStringLiteral("startedBy"), m_overlay.timer->startedBy},
        {QStringLiteral("remainingSeconds"), static_cast<int>(secs)},
        {QStringLiteral("formattedText"), fmt},
    };
}

void WhiteboardDocumentController::followCollaborator(const QString &clientId) {
    if (!m_session) {
        return;
    }
    bool ok = false;
    const quint64 cid = clientId.trimmed().toULongLong(&ok);
    if (!ok) {
        return;
    }
    const auto res = m_session->follow(cid);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    // Pull immediately in case the session generated an instant camera request synchronously.
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::stopFollowing() {
    if (m_followedClientId.isEmpty() || !m_session) {
        return;
    }
    m_followedClientId.clear();
    m_followedUserName.clear();
    (void)m_session->follow(std::nullopt);
    emit overlayChanged();
}

void WhiteboardDocumentController::fitScene() {
    stopFollowing();
    if (m_session) {
        (void)m_session->fitScene();
        pullFrame(/*forceFull=*/false);
    }
    if (m_sceneBounds.has_value() && m_sceneBounds->isValid()) {
        emit cameraFitRequested(m_sceneBounds->x, m_sceneBounds->y,
                                m_sceneBounds->width, m_sceneBounds->height);
    }
}

void WhiteboardDocumentController::fitFrame(const QString &frameId) {
    const QString trimmed = frameId.trimmed();
    if (trimmed.isEmpty()) {
        return;
    }
    stopFollowing();
    for (int i = 0; i < m_frames.size(); ++i) {
        if (m_frames.at(i).id == trimmed) {
            if (m_activeFrameIndex != i) {
                m_activeFrameIndex = i;
                emit activeFrameChanged();
            }
            if (m_session) {
                (void)m_session->fitFrame(trimmed);
                pullFrame(/*forceFull=*/false);
            }
            const auto &fr = m_frames.at(i);
            emit cameraFitRequested(fr.x, fr.y, fr.width, fr.height);
            return;
        }
    }
}

void WhiteboardDocumentController::stepFrame(int delta) {
    if (m_frames.isEmpty()) {
        return;
    }
    int next = 0;
    if (m_activeFrameIndex < 0) {
        next = (delta >= 0) ? 0 : (m_frames.size() - 1);
    } else {
        next = (m_activeFrameIndex + delta) % m_frames.size();
        if (next < 0) {
            next += m_frames.size();
        }
    }
    fitFrame(m_frames.at(next).id);
}

void WhiteboardDocumentController::reportViewport(double x, double y, double width, double height) {
    if (width <= 0.0 || height <= 0.0) {
        return;
    }
    m_pendingViewport = BoardRectDto{x, y, width, height};
    if (!m_viewportTimer.isActive()) {
        m_viewportTimer.start();
    }
}

void WhiteboardDocumentController::flushPendingViewport() {
    if (!m_session || !m_pendingViewport.has_value()) {
        return;
    }
    const BoardRectDto rect = *m_pendingViewport;
    m_pendingViewport.reset();
    (void)m_session->setViewport(rect);
}

void WhiteboardDocumentController::reportPointer(bool active,
                                                 double x,
                                                 double y,
                                                 bool buttonDown,
                                                 bool isLaser) {
    m_hasPendingPointer = true;
    m_pendingPointerPoint = active ? std::optional<BoardPointDto>(BoardPointDto{x, y}) : std::nullopt;
    m_pendingPointerDown = buttonDown;
    m_pendingPointerLaser = isLaser;
    if (!m_pointerTimer.isActive()) {
        m_pointerTimer.start();
    }
}

void WhiteboardDocumentController::flushPendingPointer() {
    if (!m_session || !m_hasPendingPointer) {
        return;
    }
    m_hasPendingPointer = false;
    (void)m_session->setPointer(m_pendingPointerPoint, m_pendingPointerDown, m_pendingPointerLaser);
}

void WhiteboardDocumentController::exportPdfToFile(const QString &filePath, const QString &frameId) {
    if (!m_session || filePath.trimmed().isEmpty()) {
        return;
    }
    const std::optional<QString> optFrame =
        frameId.trimmed().isEmpty() ? std::nullopt : std::optional<QString>(frameId.trimmed());
    QPointer<WhiteboardDocumentController> self(this);
    m_session->exportPdf(optFrame, [self, filePath](BackendResult<QByteArray> res) {
        if (!self) {
            return;
        }
        if (!res.isOk()) {
            self->showToast(UserFacingError::message(*res.error));
            return;
        }
        QSaveFile f(filePath);
        if (!f.open(QIODevice::WriteOnly)) {
            self->showToast(QStringLiteral("Exporting failed. Try again."));
            return;
        }
        if (f.write(*res.value) != res.value->size() || !f.commit()) {
            self->showToast(QStringLiteral("Exporting failed. Try again."));
            return;
        }
        self->showToast(QStringLiteral("PDF exported"));
    });
}

bool WhiteboardDocumentController::exportSvgToFile(const QString &filePath, const QString &frameId) {
    if (!m_session || filePath.trimmed().isEmpty()) {
        return false;
    }
    const std::optional<QString> optFrame =
        frameId.trimmed().isEmpty() ? std::nullopt : std::optional<QString>(frameId.trimmed());
    const auto res = m_session->exportSvg(optFrame);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return false;
    }
    QSaveFile f(filePath);
    if (!f.open(QIODevice::WriteOnly)) {
        showToast(QStringLiteral("Exporting failed. Try again."));
        return false;
    }
    const QByteArray bytes = res.value->toUtf8();
    if (f.write(bytes) != bytes.size() || !f.commit()) {
        showToast(QStringLiteral("Exporting failed. Try again."));
        return false;
    }
    showToast(QStringLiteral("SVG exported"));
    return true;
}

void WhiteboardDocumentController::copyLinkToClipboard() {
    if (!isValidHttpLink(m_browserUrl)) {
        return;
    }
    if (auto *cb = QGuiApplication::clipboard()) {
        cb->setText(m_browserUrl.trimmed());
    }
    showToast(QStringLiteral("Link copied"));
}

void WhiteboardDocumentController::openInBrowser() {
    if (isValidHttpLink(m_browserUrl)) {
        emit openInBrowserRequested(m_browserUrl.trimmed());
    }
}

void WhiteboardDocumentController::retry() {
    if (!m_session) {
        m_loading = true;
        m_status.phase = QStringLiteral("connecting");
        m_status.banner.clear();
        emit sessionChanged();
        emit statusChanged();
        emit reopenRequested();
        return;
    }
    (void)m_session->retry();
    pullFrame(/*forceFull=*/true);
}

void WhiteboardDocumentController::refreshDocumentInfo() {
    if (!m_backend || m_documentId.isEmpty()) {
        return;
    }
    QPointer<WhiteboardDocumentController> self(this);
    m_backend->documentInfo(m_documentId, [self](BackendResult<DocumentInfoDto> res) {
        if (self && res.isOk()) {
            self->applyDocumentInfo(*res.value);
        }
    });
}

void WhiteboardDocumentController::drainAndClose() {
    m_viewportTimer.stop();
    m_pointerTimer.stop();
    m_reactionTimer.stop();
    if (m_session) {
        (void)m_session->closeWindow();
        m_session.reset();
    }
}

int WhiteboardDocumentController::sessionParkCountForTest() const {
    return m_session ? m_session->parkCountForTest() : 0;
}

void WhiteboardDocumentController::tickReactions() {
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    bool removedAny = false;
    for (int i = m_activeReactions.size() - 1; i >= 0; --i) {
        if (now - m_activeReactions.at(i).startedAtMs >= 2400) {
            m_activeReactions.removeAt(i);
            removedAny = true;
        }
    }
    if (m_activeReactions.isEmpty()) {
        m_reactionTimer.stop();
    }
    if (removedAny || !m_activeReactions.isEmpty()) {
        emit overlayChanged();
    }
}

void WhiteboardDocumentController::showToast(const QString &msg) {
    if (msg.trimmed().isEmpty()) {
        return;
    }
    m_statusToast = msg.trimmed();
    emit statusToastChanged();
    m_toastTimer.start();
}

QString contrastTextHexForColor(const QString &hexColor) {
    const QColor c(hexColor);
    if (!c.isValid()) {
        return QStringLiteral("#FFFFFF");
    }
    const double luma = 0.2126 * c.redF() + 0.7152 * c.greenF() + 0.0722 * c.blueF();
    return luma > 0.56 ? QStringLiteral("#111316") : QStringLiteral("#FFFFFF");
}

} // namespace alkemio::bridge
