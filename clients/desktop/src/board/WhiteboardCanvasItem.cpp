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
}

WhiteboardCanvasItem::WhiteboardCanvasItem(QQuickItem *parent) : QQuickPaintedItem(parent) {
    setAntialiasing(true);
    setRenderTarget(QQuickPaintedItem::Image);
    setAcceptedMouseButtons(Qt::LeftButton | Qt::MiddleButton);
    setAcceptHoverEvents(true);
    setClip(true);
    setCursor(Qt::OpenHandCursor);
}

void WhiteboardCanvasItem::setDocController(QObject *obj) {
    auto *ctrl = qobject_cast<alkemio::bridge::WhiteboardDocumentController *>(obj);
    if (m_controller == ctrl) {
        return;
    }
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
        connect(m_controller, &alkemio::bridge::WhiteboardDocumentController::cameraFitRequested, this,
                [this](double x, double y, double w, double h) {
                    fitRect(x, y, w, h, 56.0);
                });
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

void WhiteboardCanvasItem::fitRect(double x, double y, double w, double h, double paddingPx) {
    if (w <= 0.0 || h <= 0.0 || width() <= 0.0 || height() <= 0.0) {
        return;
    }
    const double availW = qMax(64.0, width() - paddingPx * 2.0);
    const double availH = qMax(64.0, height() - paddingPx * 2.0);
    const double nextZoom = qBound(kMinZoom, qMin(availW / w, availH / h), 2.0);
    m_zoom = nextZoom;
    m_offsetX = (width() - w * m_zoom) * 0.5 - x * m_zoom;
    m_offsetY = (height() - h * m_zoom) * 0.5 - y * m_zoom;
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
        zoomAroundPoint(factor, pos.x(), pos.y());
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
    QQuickPaintedItem::mousePressEvent(event);
}

void WhiteboardCanvasItem::mouseMoveEvent(QMouseEvent *event) {
    if (m_dragging && event) {
        const QPointF delta = event->position() - m_lastDragPos;
        m_lastDragPos = event->position();
        panBy(delta.x(), delta.y());
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseMoveEvent(event);
}

void WhiteboardCanvasItem::mouseReleaseEvent(QMouseEvent *event) {
    if (m_dragging && event) {
        m_dragging = false;
        setCursor(Qt::OpenHandCursor);
        event->accept();
        return;
    }
    QQuickPaintedItem::mouseReleaseEvent(event);
}

void WhiteboardCanvasItem::hoverMoveEvent(QHoverEvent *event) {
    if (m_controller && event && m_zoom > 0.0) {
        const QPointF pos = event->position();
        const double sx = (pos.x() - m_offsetX) / m_zoom;
        const double sy = (pos.y() - m_offsetY) / m_zoom;
        m_controller->reportPointer(true, sx, sy, m_dragging, false);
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

    // Constant screen-size overlay pass: Frame labels -> Collaborator cursors -> Reactions
    paintFrameLabels(*painter);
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

    // Subtle Clarity dot grid in screen coordinates (24 scene-unit spacing)
    double step = 24.0;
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

    for (const auto &r : reactions) {
        const double age = qBound(0.0, static_cast<double>(now - r.startedAtMs) / 2400.0, 1.0);
        const double vx = r.x * m_zoom + m_offsetX;
        const double vy = r.y * m_zoom + m_offsetY - age * 46.0;
        const double alpha = (age > 0.7) ? qMax(0.0, (1.0 - age) / 0.3) : 1.0;

        painter.save();
        painter.setOpacity(alpha);
        const QRectF badge(vx - 18.0, vy - 18.0, 36.0, 36.0);
        painter.setPen(QPen(m_darkMode ? QColor(255, 255, 255, 36) : QColor(0, 0, 0, 24), 1.0));
        painter.setBrush(m_darkMode ? QColor(0x25, 0x28, 0x2D, 235) : QColor(255, 255, 255, 240));
        painter.drawEllipse(badge);
        painter.setFont(emojiFont);
        painter.setPen(m_darkMode ? Qt::white : Qt::black);
        painter.drawText(badge, Qt::AlignCenter, r.emoji);
        painter.restore();
    }
}

} // namespace alkemio::board
