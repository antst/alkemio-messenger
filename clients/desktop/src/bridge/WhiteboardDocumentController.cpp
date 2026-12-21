#include "bridge/WhiteboardDocumentController.h"
#include "bridge/UserFacingError.h"

#include <QClipboard>
#include <QColor>
#include <QDateTime>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImageReader>
#include <QMimeDatabase>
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
        emit statusChanged();
        emit uiStateChanged();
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

    if (frame.full || frame.sceneBounds.has_value() ||
        !frame.upserts.isEmpty() || !frame.removes.isEmpty()) {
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

    bool uiDirty = false;
    if (frame.ui.has_value()) {
        m_uiState = *frame.ui;
        uiDirty = true;
    }

    bool textEditDirty = false;
    bool textEditStarted = false;
    QString startedElementId;
    QString startedInitialText;
    if (!editable()) {
        if (m_activeTextEdit.has_value()) {
            m_activeTextEdit.reset();
            textEditDirty = true;
        }
    } else if (frame.textEdit.has_value()) {
        const auto &next = *frame.textEdit;
        const bool wasActive = m_activeTextEdit.has_value();
        const bool idChanged = !wasActive || m_activeTextEdit->elementId != next.elementId;
        const bool geomChanged =
            !wasActive ||
            m_activeTextEdit->containerId != next.containerId ||
            !qFuzzyCompare(m_activeTextEdit->bounds.x + 1.0, next.bounds.x + 1.0) ||
            !qFuzzyCompare(m_activeTextEdit->bounds.y + 1.0, next.bounds.y + 1.0) ||
            !qFuzzyCompare(m_activeTextEdit->bounds.width + 1.0, next.bounds.width + 1.0) ||
            !qFuzzyCompare(m_activeTextEdit->bounds.height + 1.0, next.bounds.height + 1.0) ||
            !qFuzzyCompare(m_activeTextEdit->angle + 1.0, next.angle + 1.0) ||
            m_activeTextEdit->fontFamily != next.fontFamily ||
            !qFuzzyCompare(m_activeTextEdit->fontSize + 1.0, next.fontSize + 1.0);
        if (idChanged) {
            m_activeTextEdit = next;
            textEditDirty = true;
            textEditStarted = true;
            startedElementId = next.elementId;
            startedInitialText = next.text;
        } else if (geomChanged) {
            // Preserve the initial text seed while updating geometry/rotation reactively
            const QString preservedText = m_activeTextEdit->text;
            m_activeTextEdit = next;
            m_activeTextEdit->text = preservedText;
            textEditDirty = true;
        }
    } else if (m_activeTextEdit.has_value() && (frame.full || frame.ui.has_value())) {
        m_activeTextEdit.reset();
        textEditDirty = true;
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
    if (m_minimapActive && (sceneDirty || uiDirty)) {
        refreshMinimap();
    }
    if (uiDirty) {
        emit uiStateChanged();
    }
    if (textEditDirty) {
        emit textEditChanged();
    }
    if (textEditStarted) {
        emit textEditSessionStarted(startedElementId, startedInitialText);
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

bool WhiteboardDocumentController::closingBlocked() const {
    const QString &b = m_status.banner;
    return b == QLatin1String("editsNotSaved") ||
           b == QLatin1String("sizeLimit") ||
           b == QLatin1String("contentRefused") ||
           b == QLatin1String("accessChangedWithLocalEdits");
}

bool WhiteboardDocumentController::showStyleInspector() const {
    if (!editable()) {
        return false;
    }
    if (m_uiState.selectionCount > 0) {
        return true;
    }
    const QString &t = m_uiState.tool;
    return t == QLatin1String("rectangle") || t == QLatin1String("diamond") ||
           t == QLatin1String("ellipse") || t == QLatin1String("arrow") ||
           t == QLatin1String("line") || t == QLatin1String("draw") ||
           t == QLatin1String("text");
}

QVariantMap WhiteboardDocumentController::styleValuesVariant() const {
    const auto &v = m_uiState.style.values;
    return {
        {QStringLiteral("strokeColor"), v.strokeColor.value_or(QStringLiteral("#1A1D21"))},
        {QStringLiteral("backgroundColor"), v.backgroundColor.value_or(QStringLiteral("transparent"))},
        {QStringLiteral("strokeWidth"), v.strokeWidth.value_or(2.0)},
        {QStringLiteral("strokeStyle"), v.strokeStyle.value_or(QStringLiteral("solid"))},
        {QStringLiteral("fillStyle"), v.fillStyle.value_or(QStringLiteral("solid"))},
        {QStringLiteral("roughness"), v.roughness.value_or(1.0)},
        {QStringLiteral("rounded"), v.rounded.value_or(true)},
        {QStringLiteral("opacity"), v.opacity.value_or(100.0)},
        {QStringLiteral("fontFamily"), static_cast<int>(v.fontFamily.value_or(2))},
        {QStringLiteral("fontSize"), v.fontSize.value_or(16.0)},
        {QStringLiteral("textAlign"), v.textAlign.value_or(QStringLiteral("left"))},
        {QStringLiteral("startArrowhead"), v.startArrowhead.value_or(QStringLiteral("none"))},
        {QStringLiteral("endArrowhead"), v.endArrowhead.value_or(QStringLiteral("arrow"))},
        {QStringLiteral("arrowType"), v.arrowType.value_or(QStringLiteral("straight"))},
    };
}

QVariantMap WhiteboardDocumentController::activeTextEditVariant() const {
    if (!m_activeTextEdit.has_value()) {
        return {};
    }
    const auto &te = *m_activeTextEdit;
    return {
        {QStringLiteral("elementId"), te.elementId},
        {QStringLiteral("containerId"), te.containerId},
        {QStringLiteral("text"), te.text},
        {QStringLiteral("x"), te.bounds.x},
        {QStringLiteral("y"), te.bounds.y},
        {QStringLiteral("width"), te.bounds.width},
        {QStringLiteral("height"), te.bounds.height},
        {QStringLiteral("angle"), te.angle},
        {QStringLiteral("fontFamily"), static_cast<int>(te.fontFamily)},
        {QStringLiteral("fontSize"), te.fontSize},
    };
}

QVariantMap WhiteboardDocumentController::minimapVariant() const {
    QVariantMap out;
    if (m_minimap.sceneBounds.has_value() && m_minimap.sceneBounds->isValid()) {
        out.insert(QStringLiteral("sceneBounds"), QVariantMap{
            {QStringLiteral("x"), m_minimap.sceneBounds->x},
            {QStringLiteral("y"), m_minimap.sceneBounds->y},
            {QStringLiteral("width"), m_minimap.sceneBounds->width},
            {QStringLiteral("height"), m_minimap.sceneBounds->height},
        });
    }
    if (m_minimap.viewport.has_value() && m_minimap.viewport->isValid()) {
        out.insert(QStringLiteral("viewport"), QVariantMap{
            {QStringLiteral("x"), m_minimap.viewport->x},
            {QStringLiteral("y"), m_minimap.viewport->y},
            {QStringLiteral("width"), m_minimap.viewport->width},
            {QStringLiteral("height"), m_minimap.viewport->height},
        });
    }
    QVariantList items;
    items.reserve(m_minimap.items.size());
    for (const auto &it : m_minimap.items) {
        items.append(QVariantMap{
            {QStringLiteral("id"), it.id},
            {QStringLiteral("x"), it.bounds.x},
            {QStringLiteral("y"), it.bounds.y},
            {QStringLiteral("width"), it.bounds.width},
            {QStringLiteral("height"), it.bounds.height},
            {QStringLiteral("fillColor"), it.fillColor.value_or(QString())},
            {QStringLiteral("strokeColor"), it.strokeColor},
            {QStringLiteral("isFrame"), it.isFrame},
            {QStringLiteral("isSelected"), it.isSelected},
        });
    }
    out.insert(QStringLiteral("items"), items);
    return out;
}

QString WhiteboardDocumentController::findCurrentSnippet() const {
    if (m_findCurrentIndex < 0 || m_findCurrentIndex >= m_findHits.size()) {
        return {};
    }
    return m_findHits.at(m_findCurrentIndex).snippet;
}

void WhiteboardDocumentController::setMinimapActive(bool active) {
    if (m_minimapActive == active) {
        return;
    }
    m_minimapActive = active;
    emit minimapActiveChanged();
    if (m_minimapActive) {
        refreshMinimap();
    }
}

QVariantMap WhiteboardDocumentController::selectedImageCropVariant() const {
    if (!m_uiState.selectedImageCrop.has_value()) {
        return {};
    }
    const auto &c = *m_uiState.selectedImageCrop;
    return {
        {QStringLiteral("x"), c.x},
        {QStringLiteral("y"), c.y},
        {QStringLiteral("width"), c.width},
        {QStringLiteral("height"), c.height},
        {QStringLiteral("naturalWidth"), c.naturalWidth},
        {QStringLiteral("naturalHeight"), c.naturalHeight},
    };
}

QVariantList WhiteboardDocumentController::selectedElbowInteriorSegmentsVariant() const {
    QVariantList out;
    out.reserve(m_uiState.selectedElbowInteriorSegments.size());
    for (const auto seg : m_uiState.selectedElbowInteriorSegments) {
        out.append(static_cast<qulonglong>(seg));
    }
    return out;
}

QVariantList WhiteboardDocumentController::selectedElbowPinnedSegmentsVariant() const {
    QVariantList out;
    out.reserve(m_uiState.selectedElbowPinnedSegments.size());
    for (const auto seg : m_uiState.selectedElbowPinnedSegments) {
        out.append(static_cast<qulonglong>(seg));
    }
    return out;
}

void WhiteboardDocumentController::refreshMinimap() {
    if (!m_session) {
        return;
    }
    const auto res = m_session->minimap();
    if (res.isOk()) {
        m_minimap = *res.value;
        emit minimapChanged();
    }
}

void WhiteboardDocumentController::setFindQuery(const QString &query, bool navigateToFirst) {
    m_findQuery = query;
    m_findHits.clear();
    m_findCurrentIndex = -1;
    if (m_session && !query.trimmed().isEmpty()) {
        const auto res = m_session->findText(query);
        if (res.isOk()) {
            m_findHits = *res.value;
            if (!m_findHits.isEmpty()) {
                m_findCurrentIndex = 0;
            }
        }
    }
    emit findStateChanged();
    if (navigateToFirst && m_findCurrentIndex >= 0 && m_findCurrentIndex < m_findHits.size()) {
        fitElement(m_findHits.at(m_findCurrentIndex).elementId);
    }
}

void WhiteboardDocumentController::findNext() {
    if (m_findHits.isEmpty()) {
        return;
    }
    m_findCurrentIndex = (m_findCurrentIndex + 1) % m_findHits.size();
    emit findStateChanged();
    fitElement(m_findHits.at(m_findCurrentIndex).elementId);
}

void WhiteboardDocumentController::findPrev() {
    if (m_findHits.isEmpty()) {
        return;
    }
    m_findCurrentIndex = (m_findCurrentIndex - 1 + m_findHits.size()) % m_findHits.size();
    emit findStateChanged();
    fitElement(m_findHits.at(m_findCurrentIndex).elementId);
}

void WhiteboardDocumentController::clearFind() {
    if (m_findQuery.isEmpty() && m_findHits.isEmpty()) {
        return;
    }
    m_findQuery.clear();
    m_findHits.clear();
    m_findCurrentIndex = -1;
    emit findStateChanged();
}

void WhiteboardDocumentController::fitElement(const QString &elementId) {
    const QString trimmed = elementId.trimmed();
    if (trimmed.isEmpty()) {
        return;
    }
    stopFollowing();
    if (m_session) {
        const auto res = m_session->fitElement(trimmed);
        if (res.isOk()) {
            pullFrame(/*forceFull=*/false);
            return;
        }
    }
    if (m_items.contains(trimmed)) {
        const auto &b = m_items.value(trimmed).meta.bounds;
        if (b.isValid()) {
            emit cameraFitRequested(b.x, b.y, b.width, b.height);
        }
    }
}

void WhiteboardDocumentController::fitSelection() {
    if (!m_overlay.selectionBox.has_value() || !m_overlay.selectionBox->bounds.isValid()) {
        return;
    }
    stopFollowing();
    const auto &b = m_overlay.selectionBox->bounds;
    emit cameraFitRequested(b.x, b.y, b.width, b.height);
}

void WhiteboardDocumentController::setImageCrop(const QString &elementId,
                                                double x,
                                                double y,
                                                double width,
                                                double height,
                                                double naturalWidth,
                                                double naturalHeight) {
    if (!m_session || !editable() || elementId.trimmed().isEmpty() || width <= 0.0 || height <= 0.0) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("setImageCrop");
    cmd.elementId = elementId.trimmed();
    cmd.hasCrop = true;
    cmd.crop = BoardImageCropDto{x, y, width, height, naturalWidth, naturalHeight};
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::resetImageCrop(const QString &elementId) {
    if (!m_session || !editable() || elementId.trimmed().isEmpty()) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("setImageCrop");
    cmd.elementId = elementId.trimmed();
    cmd.hasCrop = false;
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::cropSelectedImage() {
    if (!m_uiState.selectedImageId.has_value() || m_uiState.selectedImageId->isEmpty()) {
        return;
    }
    const QString &id = *m_uiState.selectedImageId;
    double natW = 0.0;
    double natH = 0.0;
    if (m_uiState.selectedImageCrop.has_value() &&
        m_uiState.selectedImageCrop->naturalWidth > 0.0 &&
        m_uiState.selectedImageCrop->naturalHeight > 0.0) {
        natW = m_uiState.selectedImageCrop->naturalWidth;
        natH = m_uiState.selectedImageCrop->naturalHeight;
    } else if (m_items.contains(id)) {
        const auto &decoded = m_items.value(id);
        for (const auto &op : decoded.stream.ops) {
            if (const auto *imgOp = std::get_if<alkemio::board::AkdlImageOp>(&op)) {
                if (m_images.contains(imgOp->fileId)) {
                    const QImage &img = m_images.value(imgOp->fileId);
                    if (!img.isNull() && img.width() > 0 && img.height() > 0) {
                        natW = static_cast<double>(img.width());
                        natH = static_cast<double>(img.height());
                    }
                }
                break;
            }
        }
        if (natW <= 0.0 || natH <= 0.0) {
            natW = qMax(1.0, decoded.meta.bounds.width);
            natH = qMax(1.0, decoded.meta.bounds.height);
        }
    }
    if (natW <= 0.0 || natH <= 0.0) {
        return;
    }
    setImageCrop(id, natW * 0.1, natH * 0.1, natW * 0.8, natH * 0.8, natW, natH);
}

void WhiteboardDocumentController::resetSelectedImageCrop() {
    if (!m_uiState.selectedImageId.has_value() || m_uiState.selectedImageId->isEmpty()) {
        return;
    }
    resetImageCrop(*m_uiState.selectedImageId);
}

void WhiteboardDocumentController::pinElbowSegment(const QString &elementId,
                                                   int segmentIndex,
                                                   bool pinned) {
    // Rust `elbow.rs` only accepts interior segment indices (`segment_index >= 2`).
    if (!m_session || !editable() || elementId.trimmed().isEmpty() || segmentIndex < 2) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("pinElbowSegment");
    cmd.elementId = elementId.trimmed();
    cmd.segmentIndex = static_cast<quint64>(segmentIndex);
    cmd.pinned = pinned;
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::pinMiddleElbowSegment() {
    if (!m_uiState.selectedElbowId.has_value() || m_uiState.selectedElbowId->isEmpty() ||
        m_uiState.selectedElbowInteriorSegments.isEmpty()) {
        return;
    }
    const auto &segs = m_uiState.selectedElbowInteriorSegments;
    const quint64 midSeg = segs.at(segs.size() / 2);
    if (midSeg < 2) {
        return;
    }
    pinElbowSegment(*m_uiState.selectedElbowId, static_cast<int>(midSeg), true);
}

void WhiteboardDocumentController::resetAllElbowPins() {
    if (!m_session || !editable() ||
        !m_uiState.selectedElbowId.has_value() || m_uiState.selectedElbowId->isEmpty() ||
        m_uiState.selectedElbowPinnedSegments.isEmpty()) {
        return;
    }
    const QString id = *m_uiState.selectedElbowId;
    // Each unpin in Rust (`elbow.rs`) reroutes and re-indexes remaining pinned segments,
    // so unpin the current first pinned segment and pull fresh UI state each pass.
    const int maxPasses = m_uiState.selectedElbowPinnedSegments.size();
    for (int pass = 0; pass < maxPasses && !m_uiState.selectedElbowPinnedSegments.isEmpty(); ++pass) {
        const quint64 seg = m_uiState.selectedElbowPinnedSegments.first();
        if (seg < 2) {
            break;
        }
        BoardCommandDto cmd;
        cmd.kind = QStringLiteral("pinElbowSegment");
        cmd.elementId = id;
        cmd.segmentIndex = seg;
        cmd.pinned = false;
        const auto res = m_session->command(cmd);
        if (!res.isOk()) {
            showToast(UserFacingError::message(*res.error));
            break;
        }
        pullFrame(/*forceFull=*/false);
    }
}

void WhiteboardDocumentController::sendPointerBatch(const QVector<BoardPointerSampleDto> &samples,
                                                    const BoardCameraDto &camera) {
    if (!m_session || samples.isEmpty()) {
        return;
    }
    const auto res = m_session->pointerBatch(samples, camera);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::setTool(const QString &tool) {
    if (!m_session || tool.trimmed().isEmpty()) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("setTool");
    cmd.tool = tool.trimmed();
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::toggleToolLocked() {
    if (!m_session) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("setToolLocked");
    cmd.locked = !m_uiState.toolLocked;
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::sendSimpleCommand(const QString &kind) {
    if (!m_session || kind.trimmed().isEmpty()) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = kind.trimmed();
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::applyStylePatch(const QVariantMap &patch) {
    if (!m_session || patch.isEmpty()) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("setStyle");
    auto &p = cmd.patch;
    if (patch.contains(QStringLiteral("strokeColor"))) p.strokeColor = patch.value(QStringLiteral("strokeColor")).toString();
    if (patch.contains(QStringLiteral("backgroundColor"))) p.backgroundColor = patch.value(QStringLiteral("backgroundColor")).toString();
    if (patch.contains(QStringLiteral("strokeWidth"))) p.strokeWidth = patch.value(QStringLiteral("strokeWidth")).toDouble();
    if (patch.contains(QStringLiteral("strokeStyle"))) p.strokeStyle = patch.value(QStringLiteral("strokeStyle")).toString();
    if (patch.contains(QStringLiteral("fillStyle"))) p.fillStyle = patch.value(QStringLiteral("fillStyle")).toString();
    if (patch.contains(QStringLiteral("roughness"))) p.roughness = patch.value(QStringLiteral("roughness")).toDouble();
    if (patch.contains(QStringLiteral("rounded"))) p.rounded = patch.value(QStringLiteral("rounded")).toBool();
    if (patch.contains(QStringLiteral("opacity"))) p.opacity = patch.value(QStringLiteral("opacity")).toDouble();
    if (patch.contains(QStringLiteral("fontFamily"))) p.fontFamily = static_cast<quint16>(patch.value(QStringLiteral("fontFamily")).toInt());
    if (patch.contains(QStringLiteral("fontSize"))) p.fontSize = patch.value(QStringLiteral("fontSize")).toDouble();
    if (patch.contains(QStringLiteral("textAlign"))) p.textAlign = patch.value(QStringLiteral("textAlign")).toString();
    if (patch.contains(QStringLiteral("startArrowhead"))) p.startArrowhead = patch.value(QStringLiteral("startArrowhead")).toString();
    if (patch.contains(QStringLiteral("endArrowhead"))) p.endArrowhead = patch.value(QStringLiteral("endArrowhead")).toString();
    if (patch.contains(QStringLiteral("arrowType"))) p.arrowType = patch.value(QStringLiteral("arrowType")).toString();

    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::commitTextEdit(const QString &elementId, const QString &text) {
    if (!m_session || elementId.trimmed().isEmpty()) {
        return;
    }
    BoardCommandDto cmd;
    cmd.kind = QStringLiteral("commitTextEdit");
    cmd.elementId = elementId.trimmed();
    cmd.text = text;
    const auto res = m_session->command(cmd);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::cancelTextEdit() {
    sendSimpleCommand(QStringLiteral("cancelTextEdit"));
}

void WhiteboardDocumentController::sendReaction(const QString &emoji, double x, double y) {
    if (!m_session || emoji.trimmed().isEmpty()) {
        return;
    }
    const auto res = m_session->sendReaction(emoji.trimmed(), x, y);
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::startTimer(int durationSecs) {
    if (!m_session || durationSecs <= 0) {
        return;
    }
    const auto res = m_session->startTimer(static_cast<quint32>(durationSecs));
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::cancelTimer() {
    if (!m_session) {
        return;
    }
    const auto res = m_session->cancelTimer();
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    pullFrame(/*forceFull=*/false);
}

void WhiteboardDocumentController::uploadBoardImageFromFile(const QString &filePath,
                                                            double sceneX,
                                                            double sceneY) {
    if (!m_session || !editable() || filePath.trimmed().isEmpty()) {
        return;
    }
    const QString path = filePath.startsWith(QLatin1String("file://"))
                             ? QUrl(filePath).toLocalFile()
                             : filePath.trimmed();
    if (path.isEmpty()) {
        return;
    }
    QPointer<WhiteboardDocumentController> self(this);
    m_assetPool.start([self, path, sceneX, sceneY]() {
        QFile f(path);
        if (!f.open(QIODevice::ReadOnly)) {
            QMetaObject::invokeMethod(self, [self]() {
                if (self) self->showToast(QStringLiteral("Couldn't load the image."));
            }, Qt::QueuedConnection);
            return;
        }
        const QByteArray bytes = f.readAll();
        QImageReader reader(path);
        const QSize sz = reader.size();
        if (!reader.canRead() || !sz.isValid() || sz.width() <= 0 || sz.height() <= 0) {
            QMetaObject::invokeMethod(self, [self]() {
                if (self) self->showToast(QStringLiteral("Couldn't load the image."));
            }, Qt::QueuedConnection);
            return;
        }
        const double w = static_cast<double>(qMin(sz.width(), 480));
        const double h = w * static_cast<double>(sz.height()) / static_cast<double>(sz.width());
        const QMimeDatabase mimeDb;
        const QString mime = mimeDb.mimeTypeForFile(path).name();
        const QString filename = QFileInfo(path).fileName();

        QMetaObject::invokeMethod(
            self,
            [self, bytes, mime, filename, sceneX, sceneY, w, h]() {
                if (!self || !self->m_session) return;
                BoardImageUploadDto input{filename, mime, bytes, sceneX - w * 0.5, sceneY - h * 0.5, w, h};
                self->m_session->uploadBoardImage(input, [self](BackendResult<QString> res) {
                    if (!self) return;
                    if (!res.isOk()) {
                        self->showToast(UserFacingError::message(*res.error));
                        return;
                    }
                    self->pullFrame(/*forceFull=*/false);
                    self->showToast(QStringLiteral("Image added"));
                });
            },
            Qt::QueuedConnection);
    });
}

void WhiteboardDocumentController::exportExcalidrawJsonToFile(const QString &filePath) {
    if (!m_session || filePath.trimmed().isEmpty()) {
        return;
    }
    QPointer<WhiteboardDocumentController> self(this);
    m_session->exportExcalidrawJson([self, filePath](BackendResult<QString> res) {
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
        const QByteArray bytes = res.value->toUtf8();
        if (f.write(bytes) != bytes.size() || !f.commit()) {
            self->showToast(QStringLiteral("Exporting failed. Try again."));
            return;
        }
        self->showToast(QStringLiteral("Whiteboard exported"));
    });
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

void WhiteboardDocumentController::discardLocalEdits() {
    if (!m_session) {
        return;
    }
    const auto res = m_session->discardLocalEdits();
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    if (m_activeTextEdit.has_value()) {
        m_activeTextEdit.reset();
        emit textEditChanged();
    }
    pullFrame(/*forceFull=*/true);
}

void WhiteboardDocumentController::reloadSaved() {
    if (!m_session) {
        m_loading = true;
        m_status.phase = QStringLiteral("connecting");
        m_status.banner.clear();
        m_status.hasUnsavedEdits = false;
        emit sessionChanged();
        emit statusChanged();
        emit reopenRequested();
        return;
    }
    const auto res = m_session->reloadSaved();
    if (!res.isOk()) {
        showToast(UserFacingError::message(*res.error));
        return;
    }
    if (m_activeTextEdit.has_value()) {
        m_activeTextEdit.reset();
        emit textEditChanged();
    }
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

} // namespace alkemio::bridge
