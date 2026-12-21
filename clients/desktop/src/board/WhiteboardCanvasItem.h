#pragma once

#include "bridge/WhiteboardDocumentController.h"

#include <QPointer>
#include <QQuickPaintedItem>
#include <QTimer>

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
    Q_PROPERTY(double leftInset READ leftInset WRITE setLeftInset NOTIFY insetsChanged)
    Q_PROPERTY(double topInset READ topInset WRITE setTopInset NOTIFY insetsChanged)
    Q_PROPERTY(double bottomInset READ bottomInset WRITE setBottomInset NOTIFY insetsChanged)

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
    double leftInset() const { return m_leftInset; }
    void setLeftInset(double inset);
    double topInset() const { return m_topInset; }
    void setTopInset(double inset);
    double bottomInset() const { return m_bottomInset; }
    void setBottomInset(double inset);

    Q_INVOKABLE void zoomIn();
    Q_INVOKABLE void zoomOut();
    Q_INVOKABLE void resetZoom();
    Q_INVOKABLE void zoomAroundPoint(double factor, double viewX, double viewY);
    Q_INVOKABLE void panBy(double dx, double dy);
    Q_INVOKABLE void centerOnScenePoint(double sx, double sy);
    Q_INVOKABLE void fitRect(double x, double y, double width, double height, double paddingPx = 48.0);
    Q_INVOKABLE void fitToScene();
    Q_INVOKABLE QPointF sceneToView(double sx, double sy) const;
    Q_INVOKABLE QPointF viewCenterInScene() const;
    Q_INVOKABLE void setSpacePanActive(bool active);
    Q_INVOKABLE void cancelActivePointer();

    void paint(QPainter *painter) override;

signals:
    void docControllerChanged();
    void appearanceChanged();
    void viewOptionsChanged();
    void cameraChanged();
    void insetsChanged();
    void beforeCanvasPointerDown();

protected:
    void geometryChange(const QRectF &newGeometry, const QRectF &oldGeometry) override;
    void itemChange(ItemChange change, const ItemChangeData &value) override;
    void wheelEvent(QWheelEvent *event) override;
    void mousePressEvent(QMouseEvent *event) override;
    void mouseDoubleClickEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void mouseUngrabEvent() override;
    void focusOutEvent(QFocusEvent *event) override;
    void hoverMoveEvent(QHoverEvent *event) override;
    void hoverLeaveEvent(QHoverEvent *event) override;

private:
    bool shouldUseLocalPan(Qt::MouseButton button) const;
    alkemio::bridge::BoardCameraDto currentCamera() const;
    void dispatchPointerSample(const QPointF &viewPos,
                               const QString &phase,
                               Qt::KeyboardModifiers mods,
                               quint8 clickCount = 1,
                               const QString &device = QStringLiteral("mouse"),
                               double pressure = 0.5);
    void syncCursorFromUi();
    void notifyViewportToController();
    void ensureInitialAutoFit();
    void paintBackgroundAndGrid(QPainter &painter, const QRectF &visScene) const;
    void paintSceneItems(QPainter &painter, const QRectF &visScene, bool lifted) const;
    void paintLaserTrails(QPainter &painter) const;
    void paintEditingChrome(QPainter &painter) const;
    void paintFindHighlights(QPainter &painter) const;
    void paintFrameLabels(QPainter &painter) const;
    void paintCollaboratorCursors(QPainter &painter) const;
    void paintReactions(QPainter &painter) const;

    QPointer<alkemio::bridge::WhiteboardDocumentController> m_controller;
    bool m_darkMode = false;
    bool m_showGrid = true;
    double m_zoom = 1.0;
    double m_offsetX = 0.0;
    double m_offsetY = 0.0;
    double m_leftInset = 0.0;
    double m_topInset = 0.0;
    double m_bottomInset = 0.0;
    bool m_hasAutoFitted = false;
    bool m_userAdjustedCamera = false;
    bool m_dragging = false;
    bool m_spacePan = false;
    bool m_editingPointerDown = false;
    QPointF m_lastDragPos;
    QPointF m_lastEditViewPos;
    QPointF m_lastHoverViewPos;
    bool m_hasHoverPos = false;
    QTimer m_zoomHoverSyncTimer;
};

/// Native synchronous `QQuickPaintedItem` minimap overview (`WP-COLLAB-4b`).
/// Click or drag smoothly pans the local camera via `navigateToScenePoint(sx, sy)` with zero FFI spam.
class WhiteboardMinimapItem : public QQuickPaintedItem {
    Q_OBJECT
    Q_PROPERTY(QObject *docController READ docController WRITE setDocController NOTIFY docControllerChanged)
    Q_PROPERTY(bool darkMode READ darkMode WRITE setDarkMode NOTIFY appearanceChanged)
    Q_PROPERTY(double canvasOffsetX READ canvasOffsetX WRITE setCanvasOffsetX NOTIFY viewportChanged)
    Q_PROPERTY(double canvasOffsetY READ canvasOffsetY WRITE setCanvasOffsetY NOTIFY viewportChanged)
    Q_PROPERTY(double canvasZoom READ canvasZoom WRITE setCanvasZoom NOTIFY viewportChanged)
    Q_PROPERTY(double canvasWidth READ canvasWidth WRITE setCanvasWidth NOTIFY viewportChanged)
    Q_PROPERTY(double canvasHeight READ canvasHeight WRITE setCanvasHeight NOTIFY viewportChanged)

public:
    explicit WhiteboardMinimapItem(QQuickItem *parent = nullptr);

    QObject *docController() const { return m_controller.data(); }
    void setDocController(QObject *obj);

    bool darkMode() const { return m_darkMode; }
    void setDarkMode(bool dark);

    double canvasOffsetX() const { return m_canvasOffsetX; }
    void setCanvasOffsetX(double v);
    double canvasOffsetY() const { return m_canvasOffsetY; }
    void setCanvasOffsetY(double v);
    double canvasZoom() const { return m_canvasZoom; }
    void setCanvasZoom(double v);
    double canvasWidth() const { return m_canvasWidth; }
    void setCanvasWidth(double v);
    double canvasHeight() const { return m_canvasHeight; }
    void setCanvasHeight(double v);

    void paint(QPainter *painter) override;

signals:
    void docControllerChanged();
    void appearanceChanged();
    void viewportChanged();
    void navigateToScenePoint(double sx, double sy);

protected:
    void mousePressEvent(QMouseEvent *event) override;
    void mouseMoveEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void mouseUngrabEvent() override;

private:
    struct Mapping {
        QRectF worldBounds;
        double scale = 1.0;
        double padX = 0.0;
        double padY = 0.0;
        bool valid = false;
    };
    Mapping computeMapping() const;
    void navigateForMinimapPos(const QPointF &pos, const Mapping &mapping);

    QPointer<alkemio::bridge::WhiteboardDocumentController> m_controller;
    bool m_darkMode = false;
    double m_canvasOffsetX = 0.0;
    double m_canvasOffsetY = 0.0;
    double m_canvasZoom = 1.0;
    double m_canvasWidth = 0.0;
    double m_canvasHeight = 0.0;
    bool m_dragging = false;
    Mapping m_dragMapping;
};

/// Registers `WhiteboardCanvasItem` & `WhiteboardMinimapItem` under `Alkemio.Board 1.0` for QML.
void registerBoardQmlTypes();

} // namespace alkemio::board
