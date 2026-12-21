#include "board/WhiteboardCanvasItem.h"
#include "board/AkdlDecoder.h"

#include <QColor>
#include <QCursor>
#include <QDateTime>
#include <QFontMetricsF>
#include <QHoverEvent>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QQuickWindow>
#include <QWheelEvent>
#include <QtMath>
#include <QtQml/qqml.h>
#include <cmath>

namespace alkemio::board {

namespace {
constexpr double kMinZoom = 0.1;
constexpr double kMaxZoom = 8.0;

QColor parseColorOr(const QString &hex, const QColor &fallback) {
    const QColor c(hex);
    return c.isValid() ? c : fallback;
}

QColor contrastTextForFill(const QColor &bg) {
    const double luma = 0.2126 * bg.redF() + 0.7152 * bg.greenF() + 0.0722 * bg.blueF();
    return luma > 0.56 ? QColor(0x11, 0x13, 0x16) : QColor(Qt::white);
}

double srgbChannelLinear(double c) {
    return (c <= 0.03928) ? (c / 12.92) : std::pow((c + 0.055) / 1.055, 2.4);
}

double wcagRelativeLuminance(const QColor &c) {
    return 0.2126 * srgbChannelLinear(c.redF()) +
           0.7152 * srgbChannelLinear(c.greenF()) +
           0.0722 * srgbChannelLinear(c.blueF());
}

double wcagContrastRatio(const QColor &a, const QColor &b) {
    const double la = wcagRelativeLuminance(a);
    const double lb = wcagRelativeLuminance(b);
    const double hi = qMax(la, lb);
    const double lo = qMin(la, lb);
    return (hi + 0.05) / (lo + 0.05);
}

QColor resolveCanvasBackground(const alkemio::bridge::WhiteboardDocumentController *ctrl, bool darkMode) {
    if (ctrl && !ctrl->backgroundColor().isEmpty()) {
        const QColor parsed(ctrl->backgroundColor());
        if (parsed.isValid() && parsed.alpha() > 0) {
            return parsed;
        }
    }
    return darkMode ? QColor(0x18, 0x1A, 0x1F) : QColor(0xF8, 0xFA, 0xFC);
}
} // namespace

void registerBoardQmlTypes() {
    qmlRegisterType<WhiteboardCanvasItem>("Alkemio.Board", 1, 0, "WhiteboardCanvasItem");
    qmlRegisterType<WhiteboardMinimapItem>("Alkemio.Board", 1, 0, "WhiteboardMinimapItem");
}

WhiteboardCanvasItem::WhiteboardCanvasItem(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAntialiasing(true);
    setRenderTarget(QQuickPaintedItem::Image);
    setAcceptedMouseButtons(Qt::LeftButton | Qt::MiddleButton);
    setAcceptHoverEvents(true);
    setClip(true);
    setCursor(Qt::OpenHandCursor);

    // Send a single hover camera sync after local wheel zoom settles so rotate/handle hit-tests match zoom
    m_zoomHoverSyncTimer.setInterval(120);
    m_zoomHoverSyncTimer.setSingleShot(true);
    connect(&m_zoomHoverSyncTimer, &QTimer::timeout, this, [this]() {
        if (!m_controller || !m_controller->editable() || m_editingPointerDown || m_dragging) {
            return;
        }
        const QPointF pos = m_hasHoverPos ? m_lastHoverViewPos : QPointF(width() * 0.5, height() * 0.5);
        dispatchPointerSample(pos, QStringLiteral("hover"), Qt::NoModifier, 0);
    });
}

void WhiteboardCanvasItem::setDocController(QObject *obj) {
    auto *ctrl = qobject_cast<alkemio::bridge::WhiteboardDocumentController *>(obj);
    if (m_controller == ctrl) {
        return;
    }
    cancelActivePointer();
    m_zoomHoverSyncTimer.stop();
    if (m_controller) {
        disconnect(m_controller, nullptr, this, nullptr);
    }
    m_controller = ctrl;
    m_hasAutoFitted = false;
    m_userAdjustedCamera = false;
    if (m_controller) {
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::sceneChanged, this, [this]() {
            ensureInitialAutoFit();
            update();
            emit cameraChanged();
        });
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::overlayChanged, this, [this]() {
            update();
        });
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::findStateChanged, this, [this]() {
            update();
        });
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::statusChanged, this, [this]() {
            if (m_controller && !m_controller->editable()) {
                // Editability dropped mid-stroke: clear local gesture state cleanly without sending
                // a network CANCEL (which could otherwise trigger a spurious Forbidden toast).
                m_editingPointerDown = false;
                m_dragging = false;
                m_spacePan = false;
                m_zoomHoverSyncTimer.stop();
            }
            syncCursorFromUi();
        });
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::uiStateChanged, this, [this]() {
            if (m_controller) {
                m_showGrid = m_controller->gridEnabled();
                emit viewOptionsChanged();
            }
            syncCursorFromUi();
            update();
        });
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::cameraFitRequested, this,
                [this](double x, double y, double w, double h) {
                    fitRect(x, y, w, h, 56.0);
                });
        m_showGrid = m_controller->gridEnabled();
        syncCursorFromUi();
        ensureInitialAutoFit();
    }
    emit docControllerChanged();
    update();
}

void WhiteboardCanvasItem::setDarkMode(bool dark) {
    if (m_darkMode == dark) {
        return;
    }
    m_darkMode = dark;
    emit appearanceChanged();
    update();
}

void WhiteboardCanvasItem::setShowGrid(bool show) {
    if (m_showGrid == show) {
        return;
    }
    m_showGrid = show;
    emit viewOptionsChanged();
    update();
}

void WhiteboardCanvasItem::setZoom(double z) {
    const double clamped = qBound(kMinZoom, z, kMaxZoom);
    if (qFuzzyCompare(clamped, m_zoom)) {
        return;
    }
    zoomAroundPoint(clamped / m_zoom, width() * 0.5, height() * 0.5);
}

bool WhiteboardCanvasItem::contentOffscreen() const {
    if (!m_controller || width() <= 0.0 || height() <= 0.0) {
        return false;
    }
    const auto &bounds = m_controller->sceneBounds();
    if (!bounds.has_value() || !bounds->isValid()) {
        return false;
    }
    const QRectF vis(-m_offsetX / m_zoom, -m_offsetY / m_zoom, width() / m_zoom, height() / m_zoom);
    const QRectF sceneRect(bounds->x, bounds->y, bounds->width, bounds->height);
    return !vis.intersects(sceneRect);
}

void WhiteboardCanvasItem::zoomIn() {
    m_userAdjustedCamera = true;
    if (m_controller) {
        m_controller->stopFollowing();
    }
    zoomAroundPoint(1.2, width() * 0.5, height() * 0.5);
}

void WhiteboardCanvasItem::zoomOut() {
    m_userAdjustedCamera = true;
    if (m_controller) {
        m_controller->stopFollowing();
    }
    zoomAroundPoint(1.0 / 1.2, width() * 0.5, height() * 0.5);
}

void WhiteboardCanvasItem::resetZoom() {
    m_userAdjustedCamera = true;
    if (m_controller) {
        m_controller->stopFollowing();
    }
    if (m_zoom > 0.0) {
        zoomAroundPoint(1.0 / m_zoom, width() * 0.5, height() * 0.5);
    }
}

void WhiteboardCanvasItem::zoomAroundPoint(double factor, double viewX, double viewY) {
    if (!std::isfinite(factor) || factor <= 0.0) {
        return;
    }
    const double nextZoom = qBound(kMinZoom, m_zoom * factor, kMaxZoom);
    if (qFuzzyCompare(nextZoom, m_zoom)) {
        return;
    }
    const double sceneX = (viewX - m_offsetX) / m_zoom;
    const double sceneY = (viewY - m_offsetY) / m_zoom;
    m_zoom = nextZoom;
    m_offsetX = viewX - sceneX * m_zoom;
    m_offsetY = viewY - sceneY * m_zoom;
    emit cameraChanged();
    notifyViewportToController();
    update();
}

void WhiteboardCanvasItem::panBy(double dx, double dy) {
    if (qFuzzyIsNull(dx) && qFuzzyIsNull(dy)) {
        return;
    }
    m_userAdjustedCamera = true;
    m_offsetX += dx;
    m_offsetY += dy;
    emit cameraChanged();
    notifyViewportToController();
    update();
}

void WhiteboardCanvasItem::centerOnScenePoint(double sx, double sy) {
    if (!std::isfinite(sx) || !std::isfinite(sy) || m_zoom <= 0.0 || width() <= 0.0 || height() <= 0.0) {
        return;
    }
    m_userAdjustedCamera = true;
    if (m_controller) {
        m_controller->stopFollowing();
    }
    const double availW = qMax(64.0, width() - m_leftInset);
    const double availH = qMax(64.0, height() - m_topInset - m_bottomInset);
    const double targetViewX = m_leftInset + availW * 0.5;
    const double targetViewY = m_topInset + availH * 0.5;
    m_offsetX = targetViewX - sx * m_zoom;
    m_offsetY = targetViewY - sy * m_zoom;
    emit cameraChanged();
    notifyViewportToController();
    update();
}

void WhiteboardCanvasItem::setLeftInset(double inset) {
    const double clamped = qMax(0.0, inset);
    if (qFuzzyCompare(m_leftInset, clamped)) {
        return;
    }
    m_leftInset = clamped;
    emit insetsChanged();
    if (!m_userAdjustedCamera && m_hasAutoFitted) {
        fitToScene();
    }
}

void WhiteboardCanvasItem::setTopInset(double inset) {
    const double clamped = qMax(0.0, inset);
    if (qFuzzyCompare(m_topInset, clamped)) {
        return;
    }
    m_topInset = clamped;
    emit insetsChanged();
    if (!m_userAdjustedCamera && m_hasAutoFitted) {
        fitToScene();
    }
}

void WhiteboardCanvasItem::setBottomInset(double inset) {
    const double clamped = qMax(0.0, inset);
    if (qFuzzyCompare(m_bottomInset, clamped)) {
        return;
    }
    m_bottomInset = clamped;
    emit insetsChanged();
    if (!m_userAdjustedCamera && m_hasAutoFitted) {
        fitToScene();
    }
}

void WhiteboardCanvasItem::fitRect(double x, double y, double w, double h, double paddingPx) {
    if (w <= 0.0 || h <= 0.0 || width() <= 0.0 || height() <= 0.0) {
        return;
    }
    const double leftPad = m_leftInset + paddingPx;
    const double topPad = m_topInset + paddingPx;
    const double rightPad = paddingPx;
    const double bottomPad = m_bottomInset + paddingPx;
    const double availW = qMax(64.0, width() - leftPad - rightPad);
    const double availH = qMax(64.0, height() - topPad - bottomPad);
    const double nextZoom = qBound(kMinZoom, qMin(availW / w, availH / h), 2.0);
    m_zoom = nextZoom;
    m_offsetX = leftPad + (availW - w * m_zoom) * 0.5 - x * m_zoom;
    m_offsetY = topPad + (availH - h * m_zoom) * 0.5 - y * m_zoom;
    m_hasAutoFitted = true;
    emit cameraChanged();
    notifyViewportToController();
    update();
}

void WhiteboardCanvasItem::fitToScene() {
    if (!m_controller) {
        return;
    }
    const auto &bounds = m_controller->sceneBounds();
    if (bounds.has_value() && bounds->isValid()) {
        fitRect(bounds->x, bounds->y, bounds->width, bounds->height, 56.0);
    }
}

QPointF WhiteboardCanvasItem::sceneToView(double sx, double sy) const {
    return QPointF(sx * m_zoom + m_offsetX, sy * m_zoom + m_offsetY);
}

QPointF WhiteboardCanvasItem::viewCenterInScene() const {
    if (m_zoom <= 0.0) {
        return QPointF(0.0, 0.0);
    }
    return QPointF((width() * 0.5 - m_offsetX) / m_zoom,
                   (height() * 0.5 - m_offsetY) / m_zoom);
}

void WhiteboardCanvasItem::setSpacePanActive(bool active) {
    if (m_spacePan == active) {
        return;
    }
    m_spacePan = active;
    syncCursorFromUi();
}

void WhiteboardCanvasItem::cancelActivePointer() {
    const bool wasEditing = m_editingPointerDown;
    const bool wasDragging = m_dragging;
    m_editingPointerDown = false;
    m_dragging = false;
    if (wasEditing && m_controller) {
        dispatchPointerSample(m_lastEditViewPos, QStringLiteral("cancel"), Qt::NoModifier, 0,
                              QStringLiteral("mouse"), 0.0);
    }
    if (wasEditing || wasDragging) {
        syncCursorFromUi();
    }
}

bool WhiteboardCanvasItem::shouldUseLocalPan(Qt::MouseButton button) const {
    if (button == Qt::MiddleButton || m_spacePan) {
        return true;
    }
    if (!m_controller || !m_controller->editable()) {
        return true;
    }
    return m_controller->activeTool() == QLatin1String("hand");
}

alkemio::bridge::BoardCameraDto WhiteboardCanvasItem::currentCamera() const {
    const double z = qMax(kMinZoom, m_zoom);
    return alkemio::bridge::BoardCameraDto{
        alkemio::bridge::BoardPointDto{-m_offsetX / z, -m_offsetY / z},
        z,
    };
}

void WhiteboardCanvasItem::dispatchPointerSample(const QPointF &viewPos,
                                                 const QString &phase,
                                                 Qt::KeyboardModifiers mods,
                                                 quint8 clickCount,
                                                 const QString &device,
                                                 double pressure) {
    if (!m_controller || m_zoom <= 0.0) {
        return;
    }
    // Rust `Editor::to_world` computes `camera.origin + sample.position / camera.zoom`,
    // so send view-local coordinates verbatim alongside `currentCamera()`.
    alkemio::bridge::BoardPointerSampleDto sample;
    sample.position = alkemio::bridge::BoardPointDto{viewPos.x(), viewPos.y()};
    sample.phase = phase;
    sample.device = device;
    sample.shift = (mods & Qt::ShiftModifier) != 0;
    sample.alt = (mods & Qt::AltModifier) != 0;
    sample.control = (mods & Qt::ControlModifier) != 0;
    sample.pressure = pressure;
    sample.predicted = false;
    sample.clickCount = clickCount;
    m_controller->sendPointerBatch({sample}, currentCamera());
}

void WhiteboardCanvasItem::syncCursorFromUi() {
    if (m_dragging) {
        setCursor(Qt::ClosedHandCursor);
        return;
    }
    if (m_spacePan || !m_controller || !m_controller->editable()) {
        setCursor(Qt::OpenHandCursor);
        return;
    }
    const QString k = m_controller->cursorKind();
    if (k == QLatin1String("grab")) setCursor(Qt::OpenHandCursor);
    else if (k == QLatin1String("grabbing")) setCursor(Qt::ClosedHandCursor);
    else if (k == QLatin1String("crosshair") || k == QLatin1String("eraser")) setCursor(Qt::CrossCursor);
    else if (k == QLatin1String("text")) setCursor(Qt::IBeamCursor);
    else if (k == QLatin1String("resize")) setCursor(Qt::SizeFDiagCursor);
    else if (k == QLatin1String("rotate")) setCursor(Qt::PointingHandCursor);
    else setCursor(Qt::ArrowCursor);
}

void WhiteboardCanvasItem::ensureInitialAutoFit() {
    if (m_hasAutoFitted || m_userAdjustedCamera || !m_controller || width() <= 0.0 || height() <= 0.0) {
        return;
    }
    const auto &bounds = m_controller->sceneBounds();
    if (bounds.has_value() && bounds->isValid()) {
        fitRect(bounds->x, bounds->y, bounds->width, bounds->height, 56.0);
    }
}

void WhiteboardCanvasItem::geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) {
    QQuickPaintedItem::geometryChange(newGeometry, oldGeometry);
    if (newGeometry.size() != oldGeometry.size()) {
        ensureInitialAutoFit();
        notifyViewportToController();
        update();
    }
}

void WhiteboardCanvasItem::itemChange(ItemChange change, const ItemChangeData &value) {
    QQuickPaintedItem::itemChange(change, value);
    if ((change == ItemVisibleHasChanged && !value.boolValue) ||
        (change == ItemEnabledHasChanged && !value.boolValue)) {
        m_spacePan = false;
        cancelActivePointer();
    }
}

void WhiteboardCanvasItem::wheelEvent(QWheelEvent *event) {
    if (!event) {
        return;
    }
    m_userAdjustedCamera = true;
    if (m_controller) {
        m_controller->stopFollowing();
    }
    const QPoint numPixels = event->pixelDelta();
    const QPoint angle = event->angleDelta();
    const bool isPinchOrZoom = (event->modifiers() & Qt::ControlModifier) ||
                               (numPixels.isNull() && angle.y() != 0 && !(event->modifiers() & Qt::ShiftModifier));

    if (isPinchOrZoom && angle.y() != 0) {
        const double steps = static_cast<double>(angle.y()) / 120.0;
        const double factor = std::pow(1.14, steps);
        const QPointF pos = event->position();
        m_lastHoverViewPos = pos;
        m_hasHoverPos = true;
        zoomAroundPoint(factor, pos.x(), pos.y());
        if (m_controller && m_controller->editable()) {
            m_zoomHoverSyncTimer.start();
        }
    } else if (!numPixels.isNull()) {
        panBy(numPixels.x(), numPixels.y());
    } else if (!angle.isNull()) {
        if (event->modifiers() & Qt::ShiftModifier) {
            panBy(angle.y() * 0.45, 0.0);
        } else {
            panBy(angle.x() * 0.45, angle.y() * 0.45);
        }
    }
    event->accept();
}

void WhiteboardCanvasItem::mousePressEvent(QMouseEvent *event) {
    if (!event) {
        return;
    }
    if (m_controller && m_controller->hasTextEdit()) {
        emit beforeCanvasPointerDown();
    }
    if (shouldUseLocalPan(event->button())) {
        if (event->button() == Qt::LeftButton || event->button() == Qt::MiddleButton) {
            m_dragging = true;
            m_lastDragPos = event->position();
            setCursor(Qt::ClosedHandCursor);
            if (m_controller) {
                m_controller->stopFollowing();
            }
            event->accept();
            return;
        }
    } else if (event->button() == Qt::LeftButton) {
        m_editingPointerDown = true;
        m_lastEditViewPos = event->position();
        if (m_controller) {
            m_controller->stopFollowing();
        }
        dispatchPointerSample(event->position(), QStringLiteral("down"), event->modifiers(), 1);
        event->accept();
        return;
    }
    QQuickPaintedItem::mousePressEvent(event);
}

void WhiteboardCanvasItem::mouseDoubleClickEvent(QMouseEvent *event) {
    if (!event) {
        return;
    }
    if (m_controller && m_controller->hasTextEdit()) {
        emit beforeCanvasPointerDown();
    }
    if (!shouldUseLocalPan(event->button()) && event->button() == Qt::LeftButton) {
        if (m_editingPointerDown) {
            cancelActivePointer();
        }
        m_editingPointerDown = true;
        m_lastEditViewPos = event->position();
        dispatchPointerSample(event->position(), QStringLiteral("down"), event->modifiers(), 2);
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseDoubleClickEvent(event);
}

void WhiteboardCanvasItem::mouseMoveEvent(QMouseEvent *event) {
    if (m_dragging && event) {
        const QPointF delta = event->position() - m_lastDragPos;
        m_lastDragPos = event->position();
        panBy(delta.x(), delta.y());
        event->accept();
        return;
    }
    if (m_editingPointerDown && event) {
        m_lastEditViewPos = event->position();
        dispatchPointerSample(event->position(), QStringLiteral("move"), event->modifiers(), 1);
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseMoveEvent(event);
}

void WhiteboardCanvasItem::mouseReleaseEvent(QMouseEvent *event) {
    if (m_dragging && event) {
        m_dragging = false;
        syncCursorFromUi();
        event->accept();
        return;
    }
    if (m_editingPointerDown && event) {
        m_editingPointerDown = false;
        m_lastEditViewPos = event->position();
        dispatchPointerSample(event->position(), QStringLiteral("up"), event->modifiers(), 1);
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseReleaseEvent(event);
}

void WhiteboardCanvasItem::mouseUngrabEvent() {
    cancelActivePointer();
    QQuickPaintedItem::mouseUngrabEvent();
}

void WhiteboardCanvasItem::focusOutEvent(QFocusEvent *event) {
    m_spacePan = false;
    cancelActivePointer();
    QQuickPaintedItem::focusOutEvent(event);
}

void WhiteboardCanvasItem::hoverMoveEvent(QHoverEvent *event) {
    if (m_controller && event && m_zoom > 0.0) {
        const QPointF pos = event->position();
        m_lastHoverViewPos = pos;
        m_hasHoverPos = true;
        const double sx = (pos.x() - m_offsetX) / m_zoom;
        const double sy = (pos.y() - m_offsetY) / m_zoom;
        const bool isLaser = m_controller->editable() &&
                             m_controller->activeTool() == QLatin1String("laser");
        m_controller->reportPointer(true, sx, sy, m_dragging || m_editingPointerDown, isLaser);
    }
}

void WhiteboardCanvasItem::hoverLeaveEvent(QHoverEvent * /*event*/) {
    if (m_controller) {
        m_controller->reportPointer(false, 0.0, 0.0, false, false);
    }
}

void WhiteboardCanvasItem::notifyViewportToController() {
    if (!m_controller || width() <= 0.0 || height() <= 0.0 || m_zoom <= 0.0) {
        return;
    }
    m_controller->reportViewport(-m_offsetX / m_zoom, -m_offsetY / m_zoom,
                                 width() / m_zoom, height() / m_zoom);
}

void WhiteboardCanvasItem::paint(QPainter *painter) {
    if (!painter || width() <= 0.0 || height() <= 0.0) {
        return;
    }
    painter->setRenderHint(QPainter::Antialiasing, true);
    painter->setRenderHint(QPainter::TextAntialiasing, true);
    painter->setRenderHint(QPainter::SmoothPixmapTransform, true);

    const QRectF visScene(-m_offsetX / m_zoom, -m_offsetY / m_zoom,
                          width() / m_zoom, height() / m_zoom);

    paintBackgroundAndGrid(*painter, visScene);

    if (!m_controller) {
        return;
    }

    // Scene coordinate pass: Base layer -> Lifted layer -> Laser trails
    painter->save();
    painter->translate(m_offsetX, m_offsetY);
    painter->scale(m_zoom, m_zoom);
    paintSceneItems(*painter, visScene, /*lifted=*/false);
    paintSceneItems(*painter, visScene, /*lifted=*/true);
    paintLaserTrails(*painter);
    painter->restore();

    // Constant screen-size overlay pass: Frame labels -> Editing chrome -> Find rings -> Cursors -> Reactions
    paintFrameLabels(*painter);
    paintEditingChrome(*painter);
    paintFindHighlights(*painter);
    paintCollaboratorCursors(*painter);
    paintReactions(*painter);
}

void WhiteboardCanvasItem::paintBackgroundAndGrid(QPainter &painter, const QRectF &visScene) const {
    const QColor bg = resolveCanvasBackground(m_controller.data(), m_darkMode);
    const bool canvasIsDark = (0.2126 * bg.redF() + 0.7152 * bg.greenF() + 0.0722 * bg.blueF()) < 0.45;
    painter.fillRect(boundingRect(), bg);

    if (!m_showGrid || m_zoom < 0.25) {
        return;
    }

    // Subtle Clarity dot grid in screen coordinates (uses overlay gridSpacing when supplied)
    double step = (m_controller && m_controller->overlay().gridSpacing.has_value() &&
                   *m_controller->overlay().gridSpacing > 0.0)
                      ? *m_controller->overlay().gridSpacing
                      : 24.0;
    while (step * m_zoom < 14.0) {
        step *= 2.0;
    }
    const double startX = std::floor(visScene.left() / step) * step;
    const double startY = std::floor(visScene.top() / step) * step;
    const QColor dotColor = canvasIsDark ? QColor(255, 255, 255, 22) : QColor(15, 23, 42, 24);
    painter.setPen(Qt::NoPen);
    painter.setBrush(dotColor);
    for (double sy = startY; sy <= visScene.bottom() + step; sy += step) {
        const double vy = sy * m_zoom + m_offsetY;
        for (double sx = startX; sx <= visScene.right() + step; sx += step) {
            const double vx = sx * m_zoom + m_offsetX;
            painter.drawEllipse(QPointF(vx, vy), 1.0, 1.0);
        }
    }
}

void WhiteboardCanvasItem::paintSceneItems(QPainter &painter,
                                           const QRectF &visScene,
                                           bool lifted) const {
    const auto &order = m_controller->retainedOrder();
    const auto &items = m_controller->retainedItems();
    const QRectF cullRect = visScene.adjusted(-32.0, -32.0, 32.0, 32.0);
    const double dpr = window() ? window()->effectiveDevicePixelRatio() : 1.0;

    AkdlPaintContext ctx;
    ctx.images = &m_controller->resolvedImages();
    ctx.darkMode = m_darkMode;
    ctx.pixelScale = qMax(0.5, m_zoom * dpr);

    for (const QString &id : order) {
        const auto it = items.constFind(id);
        if (it == items.constEnd() || !it->decodedOk || it->meta.lifted != lifted) {
            continue;
        }
        const auto &m = it->meta;
        if (m.bounds.isValid()) {
            const QRectF b(m.bounds.x, m.bounds.y, m.bounds.width, m.bounds.height);
            if (!b.intersects(cullRect)) {
                continue;
            }
        }

        painter.save();
        if (m.clip.has_value() && m.clip->isValid()) {
            painter.setClipRect(QRectF(m.clip->x, m.clip->y, m.clip->width, m.clip->height),
                                Qt::IntersectClip);
        }
        painter.setOpacity(painter.opacity() * qBound(0.0, m.opacity, 1.0));
        painter.translate(m.x, m.y);
        if (!qFuzzyIsNull(m.angle)) {
            const double cx = m.width * 0.5;
            const double cy = m.height * 0.5;
            painter.translate(cx, cy);
            painter.rotate(qRadiansToDegrees(m.angle));
            painter.translate(-cx, -cy);
        }
        paintAkdlStream(painter, it->stream, ctx);
        painter.restore();
    }
}

void WhiteboardCanvasItem::paintLaserTrails(QPainter &painter) const {
    const auto &trails = m_controller->overlay().laserTrails;
    if (trails.isEmpty()) {
        return;
    }
    for (const auto &trail : trails) {
        if (trail.points.size() < 2) {
            continue;
        }
        const QColor base = parseColorOr(trail.color, QColor(0xE0, 0x31, 0x31));
        const int n = trail.points.size();
        for (int i = 1; i < n; ++i) {
            const double t = static_cast<double>(i) / static_cast<double>(n - 1);
            QColor glow = base;
            glow.setAlphaF(0.18 + 0.25 * t);
            painter.setPen(QPen(glow, (4.0 + 4.0 * t) / m_zoom, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
            painter.drawLine(QPointF(trail.points[i - 1].x, trail.points[i - 1].y),
                             QPointF(trail.points[i].x, trail.points[i].y));

            QColor core = base;
            core.setAlphaF(0.45 + 0.55 * t);
            painter.setPen(QPen(core, (1.8 + 1.8 * t) / m_zoom, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
            painter.drawLine(QPointF(trail.points[i - 1].x, trail.points[i - 1].y),
                             QPointF(trail.points[i].x, trail.points[i].y));
        }
    }
}

void WhiteboardCanvasItem::paintEditingChrome(QPainter &painter) const {
    const auto &ov = m_controller->overlay();
    const QColor accent(0x0B, 0x72, 0x85);

    // 1. Snap alignment guides (opaque #DC2626 1.5 px dashed -> 4.63:1 contrast on #F8FAFC)
    if (!ov.snapGuides.isEmpty()) {
        painter.save();
        QPen guidePen(QColor(0xDC, 0x26, 0x26), 1.5, Qt::DashLine);
        guidePen.setDashPattern({5.0, 4.0});
        painter.setPen(guidePen);
        for (const auto &sg : ov.snapGuides) {
            painter.drawLine(sceneToView(sg.start.x, sg.start.y),
                             sceneToView(sg.end.x, sg.end.y));
        }
        painter.restore();
    }

    // 2. Arrow binding halo
    if (ov.bindingHalo.has_value() && ov.bindingHalo->isValid()) {
        const auto &r = *ov.bindingHalo;
        const QPointF tl = sceneToView(r.x, r.y);
        const QRectF vr(tl.x() - 4.0, tl.y() - 4.0, r.width * m_zoom + 8.0, r.height * m_zoom + 8.0);
        painter.save();
        painter.setPen(QPen(accent, 2.0));
        painter.setBrush(QColor(accent.red(), accent.green(), accent.blue(), 42));
        painter.drawRoundedRect(vr, 8.0, 8.0);
        painter.restore();
    }

    // 3. Selection box + 8 resize handles + rotation handle
    if (ov.selectionBox.has_value() && ov.selectionBox->bounds.isValid()) {
        const auto &sb = *ov.selectionBox;
        const QPointF tl = sceneToView(sb.bounds.x, sb.bounds.y);
        const double vw = sb.bounds.width * m_zoom;
        const double vh = sb.bounds.height * m_zoom;
        const QRectF vr(tl.x(), tl.y(), vw, vh);

        painter.save();
        if (!qFuzzyIsNull(sb.angle)) {
            painter.translate(vr.center());
            painter.rotate(qRadiansToDegrees(sb.angle));
            painter.translate(-vr.center());
        }
        painter.setPen(QPen(accent, 1.5));
        painter.setBrush(Qt::NoBrush);
        painter.drawRect(vr);
        painter.restore();

        // Draw connector stem to rotate handle in unrotated view coordinates (avoiding double rotation)
        for (const auto &h : sb.handles) {
            if (h.kind == QLatin1String("rotate")) {
                const QPointF center = vr.center();
                const double halfH = vr.height() * 0.5;
                const QPointF topCenter(
                    center.x() + std::sin(sb.angle) * halfH,
                    center.y() - std::cos(sb.angle) * halfH);
                const QPointF rp = sceneToView(h.position.x, h.position.y);
                painter.save();
                painter.setPen(QPen(accent, 1.25));
                painter.drawLine(topCenter, rp);
                painter.restore();
                break;
            }
        }

        // Draw constant screen-size handles at exact world handle positions
        painter.save();
        for (const auto &h : sb.handles) {
            const QPointF hp = sceneToView(h.position.x, h.position.y);
            painter.setPen(QPen(accent, 1.5));
            painter.setBrush(Qt::white);
            if (h.kind == QLatin1String("rotate") ||
                h.kind == QLatin1String("start") ||
                h.kind == QLatin1String("end")) {
                painter.drawEllipse(hp, 5.0, 5.0);
            } else {
                painter.drawRoundedRect(QRectF(hp.x() - 4.0, hp.y() - 4.0, 8.0, 8.0), 2.0, 2.0);
            }
        }
        painter.restore();
    }

    // 4. Marquee drag selection rect
    if (ov.marquee.has_value() && ov.marquee->isValid()) {
        const auto &r = *ov.marquee;
        const QPointF tl = sceneToView(r.x, r.y);
        const QRectF vr(tl.x(), tl.y(), r.width * m_zoom, r.height * m_zoom);
        painter.save();
        painter.setPen(QPen(accent, 1.0));
        painter.setBrush(QColor(accent.red(), accent.green(), accent.blue(), 28));
        painter.drawRect(vr);
        painter.restore();
    }

    // 5. Eraser trail
    if (ov.eraserTrail.size() >= 2) {
        painter.save();
        const int n = ov.eraserTrail.size();
        for (int i = 1; i < n; ++i) {
            const double t = static_cast<double>(i) / static_cast<double>(n - 1);
            QPen pen(QColor(140, 148, 158, static_cast<int>(60 + 130 * t)), 3.0 + 5.0 * t,
                     Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin);
            painter.setPen(pen);
            painter.drawLine(sceneToView(ov.eraserTrail[i - 1].x, ov.eraserTrail[i - 1].y),
                             sceneToView(ov.eraserTrail[i].x, ov.eraserTrail[i].y));
        }
        painter.restore();
    }
}

void WhiteboardCanvasItem::paintFindHighlights(QPainter &painter) const {
    const auto &hits = m_controller->findHits();
    if (hits.isEmpty()) {
        return;
    }
    const int activeIdx = m_controller->findCurrentIndex();
    const QColor amber(0xCE, 0x63, 0x0B); // >= 3.8:1 contrast on #F8FAFC / #FFFFFF

    painter.save();
    for (int i = 0; i < hits.size(); ++i) {
        const auto &b = hits.at(i).bounds;
        if (!b.isValid()) continue;
        const QPointF tl = sceneToView(b.x, b.y);
        const double vw = b.width * m_zoom;
        const double vh = b.height * m_zoom;
        if (i == activeIdx) {
            const QRectF vr(tl.x() - 4.0, tl.y() - 4.0, vw + 8.0, vh + 8.0);
            painter.setBrush(hits.at(i).isFrame
                                 ? Qt::NoBrush
                                 : QBrush(QColor(amber.red(), amber.green(), amber.blue(), 24)));
            painter.setPen(QPen(amber, 2.5));
            painter.drawRoundedRect(vr, 8.0, 8.0);
        } else {
            const QRectF vr(tl.x() - 3.0, tl.y() - 3.0, vw + 6.0, vh + 6.0);
            QPen subtlePen(QColor(amber.red(), amber.green(), amber.blue(), 195), 1.5, Qt::DashLine);
            subtlePen.setDashPattern({5.0, 3.0});
            painter.setBrush(Qt::NoBrush);
            painter.setPen(subtlePen);
            painter.drawRoundedRect(vr, 6.0, 6.0);
        }
    }
    painter.restore();
}

void WhiteboardCanvasItem::paintFrameLabels(QPainter &painter) const {
    const auto &labels = m_controller->overlay().frameLabels.isEmpty()
                             ? m_controller->frameList()
                             : m_controller->overlay().frameLabels;
    if (labels.isEmpty()) {
        return;
    }

    QFont f = excalidrawFontForId(2, 12.0);
    f.setWeight(QFont::DemiBold);
    painter.setFont(f);
    const QColor bg = resolveCanvasBackground(m_controller.data(), m_darkMode);
    const bool canvasIsDark = (0.2126 * bg.redF() + 0.7152 * bg.greenF() + 0.0722 * bg.blueF()) < 0.45;
    const QColor textColor = canvasIsDark ? QColor(0xA3, 0xAC, 0xB5) : QColor(0x47, 0x55, 0x69);

    for (const auto &fr : labels) {
        const QString name = fr.name.trimmed();
        if (name.isEmpty()) {
            continue;
        }
        const double sx = fr.x * m_zoom + m_offsetX;
        const double sy = fr.y * m_zoom + m_offsetY - 8.0;
        if (sx > width() + 120.0 || sy < -30.0 || sy > height() + 30.0) {
            continue;
        }
        painter.setPen(textColor);
        painter.drawText(QPointF(sx + 2.0, sy), name);
    }
}

void WhiteboardCanvasItem::paintCollaboratorCursors(QPainter &painter) const {
    const auto &cursors = m_controller->overlay().cursors;
    if (cursors.isEmpty()) {
        return;
    }

    QFont nameFont = excalidrawFontForId(2, 11.0);
    nameFont.setWeight(QFont::DemiBold);
    const QFontMetricsF fm(nameFont);

    for (const auto &c : cursors) {
        const double vx = c.x * m_zoom + m_offsetX;
        const double vy = c.y * m_zoom + m_offsetY;
        if (vx < -140.0 || vx > width() + 140.0 || vy < -60.0 || vy > height() + 60.0) {
            continue;
        }
        const QColor color = parseColorOr(c.color, QColor(0x0B, 0x72, 0x85));

        painter.save();
        if (c.isLaser) {
            // Glowing laser dot
            QColor halo = color;
            halo.setAlpha(80);
            painter.setPen(Qt::NoPen);
            painter.setBrush(halo);
            painter.drawEllipse(QPointF(vx, vy), 9.0, 9.0);
            painter.setBrush(color);
            painter.setPen(QPen(Qt::white, 1.5));
            painter.drawEllipse(QPointF(vx, vy), 4.5, 4.5);
        } else {
            // Crisp vector cursor arrow
            QPainterPath arrow;
            arrow.moveTo(vx, vy);
            arrow.lineTo(vx, vy + 15.0);
            arrow.lineTo(vx + 4.2, vy + 11.4);
            arrow.lineTo(vx + 10.6, vy + 11.0);
            arrow.closeSubpath();
            painter.setPen(QPen(Qt::white, 1.4, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
            painter.setBrush(color);
            painter.drawPath(arrow);
        }

        // Collaborator name pill
        const QString label = c.displayName.trimmed().isEmpty()
                                  ? QStringLiteral("User")
                                  : c.displayName.trimmed();
        const double pillW = fm.horizontalAdvance(label) + 14.0;
        const double pillH = 20.0;
        const QRectF pillRect(vx + 12.0, vy + 12.0, pillW, pillH);
        painter.setPen(c.isFollowed ? QPen(Qt::white, 1.8) : Qt::NoPen);
        painter.setBrush(color);
        painter.drawRoundedRect(pillRect, 10.0, 10.0);

        painter.setFont(nameFont);
        painter.setPen(contrastTextForFill(color));
        painter.drawText(pillRect, Qt::AlignCenter, label);
        painter.restore();
    }
}

void WhiteboardCanvasItem::paintReactions(QPainter &painter) const {
    const auto &reactions = m_controller->activeReactions();
    if (reactions.isEmpty()) {
        return;
    }
    const qint64 now = QDateTime::currentMSecsSinceEpoch();
    QFont emojiFont;
    emojiFont.setFamily(QStringLiteral("Noto Color Emoji"));
    emojiFont.setPixelSize(22);

    const QColor canvasBg = parseColorOr(m_controller->backgroundColor(), QColor(0xF8, 0xFA, 0xFC));
    const bool darkCanvas = (canvasBg.lightness() < 128);

    for (const auto &r : reactions) {
        const double age = qBound(0.0, static_cast<double>(now - r.startedAtMs) / 2400.0, 1.0);
        const double vx = r.x * m_zoom + m_offsetX;
        const double vy = r.y * m_zoom + m_offsetY - age * 46.0;
        const double alpha = (age > 0.7) ? qMax(0.0, (1.0 - age) / 0.3) : 1.0;

        painter.save();
        painter.setOpacity(alpha);
        const QRectF badge(vx - 18.0, vy - 18.0, 36.0, 36.0);
        painter.setPen(QPen(darkCanvas ? QColor(255, 255, 255, 40) : QColor(0, 0, 0, 28), 1.0));
        painter.setBrush(darkCanvas ? QColor(0x25, 0x28, 0x2D, 235) : QColor(255, 255, 255, 245));
        painter.drawEllipse(badge);
        painter.setFont(emojiFont);
        painter.setPen(darkCanvas ? Qt::white : Qt::black);
        painter.drawText(badge, Qt::AlignCenter, r.emoji);
        painter.restore();
    }
}

// ---- WhiteboardMinimapItem ----

WhiteboardMinimapItem::WhiteboardMinimapItem(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAntialiasing(true);
    setRenderTarget(QQuickPaintedItem::Image);
    setAcceptedMouseButtons(Qt::LeftButton);
    setClip(true);
    setCursor(Qt::PointingHandCursor);
}

void WhiteboardMinimapItem::setDocController(QObject *obj) {
    auto *ctrl = qobject_cast<alkemio::bridge::WhiteboardDocumentController *>(obj);
    if (m_controller == ctrl) {
        return;
    }
    if (m_controller) {
        disconnect(m_controller, nullptr, this, nullptr);
    }
    m_controller = ctrl;
    if (m_controller) {
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::minimapChanged, this,
                [this]() { update(); });
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::sceneChanged, this,
                [this]() { update(); });
        if (isVisible() && m_controller->minimapActive()) {
            m_controller->refreshMinimap();
        }
    }
    emit docControllerChanged();
    update();
}

void WhiteboardMinimapItem::setDarkMode(bool dark) {
    if (m_darkMode == dark) return;
    m_darkMode = dark;
    emit appearanceChanged();
    update();
}

void WhiteboardMinimapItem::setCanvasOffsetX(double v) {
    if (qFuzzyCompare(m_canvasOffsetX + 1.0, v + 1.0)) return;
    m_canvasOffsetX = v;
    emit viewportChanged();
    update();
}

void WhiteboardMinimapItem::setCanvasOffsetY(double v) {
    if (qFuzzyCompare(m_canvasOffsetY + 1.0, v + 1.0)) return;
    m_canvasOffsetY = v;
    emit viewportChanged();
    update();
}

void WhiteboardMinimapItem::setCanvasZoom(double v) {
    if (qFuzzyCompare(m_canvasZoom, v)) return;
    m_canvasZoom = qMax(kMinZoom, v);
    emit viewportChanged();
    update();
}

void WhiteboardMinimapItem::setCanvasWidth(double v) {
    if (qFuzzyCompare(m_canvasWidth + 1.0, v + 1.0)) return;
    m_canvasWidth = v;
    emit viewportChanged();
    update();
}

void WhiteboardMinimapItem::setCanvasHeight(double v) {
    if (qFuzzyCompare(m_canvasHeight + 1.0, v + 1.0)) return;
    m_canvasHeight = v;
    emit viewportChanged();
    update();
}

WhiteboardMinimapItem::Mapping WhiteboardMinimapItem::computeMapping() const {
    Mapping m;
    if (!m_controller || width() <= 4.0 || height() <= 4.0) {
        return m;
    }
    const auto &mm = m_controller->minimapData();
    QRectF bounds;
    if (mm.sceneBounds.has_value() && mm.sceneBounds->isValid()) {
        bounds = QRectF(mm.sceneBounds->x, mm.sceneBounds->y, mm.sceneBounds->width, mm.sceneBounds->height);
    } else if (m_controller->sceneBounds().has_value() && m_controller->sceneBounds()->isValid()) {
        const auto &sb = *m_controller->sceneBounds();
        bounds = QRectF(sb.x, sb.y, sb.width, sb.height);
    } else {
        for (const auto &it : mm.items) {
            if (it.bounds.isValid()) {
                bounds = bounds.united(QRectF(it.bounds.x, it.bounds.y, it.bounds.width, it.bounds.height));
            }
        }
    }
    if (!bounds.isValid() || bounds.width() <= 0.0 || bounds.height() <= 0.0) {
        return m;
    }
    // Include current live viewport in union only slightly padded so scene stays primary and legible
    const double padWorldX = bounds.width() * 0.06;
    const double padWorldY = bounds.height() * 0.06;
    bounds.adjust(-padWorldX, -padWorldY, padWorldX, padWorldY);

    constexpr double kMargin = 8.0;
    const double availW = qMax(16.0, width() - kMargin * 2.0);
    const double availH = qMax(16.0, height() - kMargin * 2.0);
    m.scale = qMin(availW / bounds.width(), availH / bounds.height());
    m.padX = (width() - bounds.width() * m.scale) * 0.5;
    m.padY = (height() - bounds.height() * m.scale) * 0.5;
    m.worldBounds = bounds;
    m.valid = true;
    return m;
}

void WhiteboardMinimapItem::paint(QPainter *painter) {
    if (!painter) return;
    painter->setRenderHint(QPainter::Antialiasing, true);

    // Paint minimap interior with the board's own canvas background in BOTH Light & Dark
    // so shape/frame colors preserve exact contrast against the document surface.
    const QColor bg = resolveCanvasBackground(m_controller.data(), m_darkMode);
    const bool darkCanvas = wcagRelativeLuminance(bg) < 0.35;
    painter->fillRect(boundingRect(), bg);

    const Mapping m = computeMapping();
    if (!m.valid || !m_controller) {
        return;
    }

    auto toMiniSnapped = [&](const alkemio::bridge::BoardRectDto &r) {
        const double x0 = std::floor(m.padX + (r.x - m.worldBounds.x()) * m.scale) + 0.5;
        const double y0 = std::floor(m.padY + (r.y - m.worldBounds.y()) * m.scale) + 0.5;
        const double w = qMax(3.0, std::floor(r.width * m.scale));
        const double h = qMax(3.0, std::floor(r.height * m.scale));
        return QRectF(x0, y0, w, h);
    };

    const auto &mm = m_controller->minimapData();
    const QColor accent = darkCanvas ? QColor(0x28, 0xB8, 0xD1) : QColor(0x0B, 0x72, 0x85);
    const QColor fallbackStroke = darkCanvas ? QColor(0xCB, 0xD5, 0xE1) : QColor(0x47, 0x55, 0x69);
    const QColor frameFill = darkCanvas ? QColor(0x24, 0x28, 0x30) : QColor(0xFF, 0xFF, 0xFF);

    // 1. Frames first — pixel-snapped 1 px full-opacity outline clearing >= 5.9:1 on light canvas
    for (const auto &it : mm.items) {
        if (!it.isFrame || !it.bounds.isValid()) continue;
        const QRectF r = toMiniSnapped(it.bounds);
        painter->setPen(QPen(fallbackStroke, 1.0));
        painter->setBrush(frameFill);
        painter->drawRoundedRect(r, 2.0, 2.0);
    }

    // 2. Non-frame shapes — enforce minimum >= 3.5:1 stroke contrast against board background
    for (const auto &it : mm.items) {
        if (it.isFrame || !it.bounds.isValid()) continue;
        const QRectF r = toMiniSnapped(it.bounds);
        const QColor fill = it.fillColor.has_value() ? parseColorOr(*it.fillColor, Qt::transparent) : Qt::transparent;
        QColor stroke = parseColorOr(it.strokeColor, fallbackStroke);
        if (it.isSelected) {
            stroke = accent;
        } else if (stroke.alpha() < 220 || wcagContrastRatio(stroke, bg) < 3.5 ||
                   wcagContrastRatio(stroke, frameFill) < 3.5) {
            stroke = fallbackStroke;
        }
        painter->setPen(QPen(stroke, it.isSelected ? 1.5 : 1.0));
        painter->setBrush(fill.alpha() > 0 ? QBrush(fill) : Qt::NoBrush);
        painter->drawRoundedRect(r, 1.5, 1.5);
    }

    // 3. Live viewport rectangle from local camera (fallback to minimap.viewport if canvas size not yet laid out)
    alkemio::bridge::BoardRectDto vp;
    if (m_canvasWidth > 0.0 && m_canvasHeight > 0.0 && m_canvasZoom > 0.0) {
        vp = alkemio::bridge::BoardRectDto{
            -m_canvasOffsetX / m_canvasZoom,
            -m_canvasOffsetY / m_canvasZoom,
            m_canvasWidth / m_canvasZoom,
            m_canvasHeight / m_canvasZoom,
        };
    } else if (mm.viewport.has_value() && mm.viewport->isValid()) {
        vp = *mm.viewport;
    }

    if (vp.isValid()) {
        QRectF vr = toMiniSnapped(vp).intersected(boundingRect().adjusted(1.5, 1.5, -1.5, -1.5));
        if (vr.isValid() && vr.width() >= 4.0 && vr.height() >= 4.0) {
            QColor vpFill = accent;
            vpFill.setAlpha(darkCanvas ? 44 : 28);
            painter->setBrush(vpFill);
            painter->setPen(QPen(accent, 1.5));
            painter->drawRoundedRect(vr, 2.5, 2.5);
        }
    }
}

void WhiteboardMinimapItem::navigateForMinimapPos(const QPointF &pos, const Mapping &m) {
    if (!m.valid || m.scale <= 0.0) {
        return;
    }
    const double sx = m.worldBounds.x() + (pos.x() - m.padX) / m.scale;
    const double sy = m.worldBounds.y() + (pos.y() - m.padY) / m.scale;
    emit navigateToScenePoint(sx, sy);
}

void WhiteboardMinimapItem::mousePressEvent(QMouseEvent *event) {
    if (event && event->button() == Qt::LeftButton) {
        // Freeze minimap projection bounds for the entire drag gesture to prevent acceleration drift
        m_dragMapping = computeMapping();
        m_dragging = m_dragMapping.valid;
        if (m_dragging) {
            navigateForMinimapPos(event->position(), m_dragMapping);
        }
        event->accept();
        return;
    }
    QQuickPaintedItem::mousePressEvent(event);
}

void WhiteboardMinimapItem::mouseMoveEvent(QMouseEvent *event) {
    if (m_dragging && event) {
        navigateForMinimapPos(event->position(), m_dragMapping);
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseMoveEvent(event);
}

void WhiteboardMinimapItem::mouseReleaseEvent(QMouseEvent *event) {
    if (m_dragging && event) {
        m_dragging = false;
        m_dragMapping = Mapping{};
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseReleaseEvent(event);
}

void WhiteboardMinimapItem::mouseUngrabEvent() {
    m_dragging = false;
    m_dragMapping = Mapping{};
    QQuickPaintedItem::mouseUngrabEvent();
}

} // namespace alkemio::board
