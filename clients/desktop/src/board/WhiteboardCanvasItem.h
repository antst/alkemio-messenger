#pragma once

#include "bridge/WhiteboardDocumentController.h"

#include <QPointer>
#include <QQuickPaintedItem>

namespace alkemio::board {

/// Native hardware/software-accelerated Qt Quick `QQuickPaintedItem` canvas for read-only
/// Whiteboards (`WP-COLLAB-2b`). Renders AKDL v1 & v2 draw items in z-order with viewport culling,
/// native clipped `QBrush(QPixmap)` pattern tiling, local 60fps pan/zoom (zero FFI per frame),
/// and constant screen-size overlays (cursors, laser trails, frame labels, reactions).
class WhiteboardCanvasItem : public QQuickPaintedItem {
    Q_OBJECT
    Q_PROPERTY(QObject *docController READ docController WRITE setDocController NOTIFY docControllerChanged)
    Q_PROPERTY(bool darkMode READ darkMode WRITE setDarkMode NOTIFY appearanceChanged)
    Q_PROPERTY(bool showGrid READ showGrid WRITE setShowGrid NOTIFY viewOptionsChanged)
    Q_PROPERTY(double zoom READ zoom WRITE setZoom NOTIFY cameraChanged)
    Q_PROPERTY(double offsetX READ offsetX NOTIFY cameraChanged)
    Q_PROPERTY(double offsetY READ offsetY NOTIFY cameraChanged)
    Q_PROPERTY(bool contentOffscreen READ contentOffscreen NOTIFY cameraChanged)

public:
    explicit WhiteboardCanvasItem(QQuickItem *parent = nullptr);

    QObject *docController() const { return m_controller.data(); }
    void setDocController(QObject *obj);

    bool darkMode() const { return m_darkMode; }
    void setDarkMode(bool dark);

    bool showGrid() const { return m_showGrid; }
    void setShowGrid(bool show);

    double zoom() const { return m_zoom; }
    void setZoom(double z);
    double offsetX() const { return m_offsetX; }
    double offsetY() const { return m_offsetY; }
    bool contentOffscreen() const;

    Q_INVOKABLE void zoomIn();
    Q_INVOKABLE void zoomOut();
    Q_INVOKABLE void resetZoom();
    Q_INVOKABLE void zoomAroundPoint(double factor, double viewX, double viewY);
    Q_INVOKABLE void panBy(double dx, double dy);
    Q_INVOKABLE void fitRect(double x, double y, double width, double height, double paddingPx = 48.0);
    Q_INVOKABLE void fitToScene();

    void paint(QPainter *painter) override;

signals:
    void docControllerChanged();
    void appearanceChanged();
    void viewOptionsChanged();
    void cameraChanged();

protected:
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    void wheelEvent(QWheelEvent *event) override;
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void hoverMoveEvent(QHoverEvent *event) override;
    void hoverLeaveEvent(QHoverEvent *event) override;

private:
    void notifyViewportToController();
    void ensureInitialAutoFit();
    void paintBackgroundAndGrid(QPainter &painter, const QRectF &visScene) const;
    void paintSceneItems(QPainter &painter, const QRectF &visScene, bool lifted) const;
    void paintLaserTrails(QPainter &painter) const;
    void paintFrameLabels(QPainter &painter) const;
    void paintCollaboratorCursors(QPainter &painter) const;
    void paintReactions(QPainter &painter) const;

    QPointer<alkemio::bridge::WhiteboardDocumentController> m_controller;
    bool m_darkMode = false;
    bool m_showGrid = true;
    double m_zoom = 1.0;
    double m_offsetX = 0.0;
    double m_offsetY = 0.0;
    bool m_hasAutoFitted = false;
    bool m_userAdjustedCamera = false;
    bool m_dragging = false;
    QPointF m_lastDragPos;
};

/// Registers `WhiteboardCanvasItem` under `Alkemio.Board 1.0` for QML.
void registerBoardQmlTypes();

} // namespace alkemio::board
