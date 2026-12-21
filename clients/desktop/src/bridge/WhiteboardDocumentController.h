#pragma once

#include "board/AkdlDecoder.h"
#include "bridge/AlkemioBackend.h"
#include "bridge/BackendTypes.h"

#include <QHash>
#include <QImage>
#include <QObject>
#include <QPointer>
#include <QSet>
#include <QString>
#include <QThreadPool>
#include <QTimer>
#include <QVariantList>
#include <QVariantMap>
#include <QVector>
#include <memory>
#include <optional>

namespace alkemio::bridge {

struct DecodedBoardItem {
    BoardDrawItemDto meta;
    alkemio::board::AkdlStream stream;
    bool decodedOk = false;
};

struct ActiveBoardReaction {
    QString emoji;
    double x = 0.0;
    double y = 0.0;
    QString senderName;
    QString color;
    qint64 startedAtMs = 0;
};

/// Controller for one pop-out read-only Whiteboard viewer window (`WP-COLLAB-2b`).
/// Bridges a Rust `BoardSessionBridge` to QML `WhiteboardWindow.qml` & `WhiteboardCanvasItem`.
class WhiteboardDocumentController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString documentId READ documentId CONSTANT)
    Q_PROPERTY(QString sessionId READ sessionId NOTIFY sessionChanged)
    Q_PROPERTY(QString kind READ kind CONSTANT)
    Q_PROPERTY(QString title READ title NOTIFY metadataChanged)
    Q_PROPERTY(QString contextLine READ contextLine NOTIFY metadataChanged)
    Q_PROPERTY(QString browserUrl READ browserUrl NOTIFY metadataChanged)
    Q_PROPERTY(QString phase READ phase NOTIFY statusChanged)
    Q_PROPERTY(QString saveState READ saveState NOTIFY statusChanged)
    Q_PROPERTY(QString banner READ banner NOTIFY statusChanged)
    Q_PROPERTY(bool editable READ editable NOTIFY statusChanged)
    Q_PROPERTY(bool viewOnly READ viewOnly NOTIFY statusChanged)
    Q_PROPERTY(bool hasUnsavedEdits READ hasUnsavedEdits NOTIFY statusChanged)
    Q_PROPERTY(bool closingBlocked READ closingBlocked NOTIFY statusChanged)
    Q_PROPERTY(int userCount READ userCount NOTIFY statusChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY sessionChanged)
    Q_PROPERTY(qulonglong revision READ revision NOTIFY sceneChanged)
    Q_PROPERTY(QString backgroundColor READ backgroundColor NOTIFY sceneChanged)
    Q_PROPERTY(QVariantList frames READ framesVariant NOTIFY sceneChanged)
    Q_PROPERTY(QVariantList collaborators READ collaboratorsVariant NOTIFY overlayChanged)
    Q_PROPERTY(QString followedClientId READ followedClientId NOTIFY overlayChanged)
    Q_PROPERTY(QString followedUserName READ followedUserName NOTIFY overlayChanged)
    Q_PROPERTY(QVariantMap activeTimer READ activeTimerVariant NOTIFY overlayChanged)
    Q_PROPERTY(int activeFrameIndex READ activeFrameIndex NOTIFY activeFrameChanged)
    Q_PROPERTY(QString statusToast READ statusToast NOTIFY statusToastChanged)

    // WP-COLLAB-3b: Editable Whiteboard UI state & inline text edit
    Q_PROPERTY(QString activeTool READ activeTool NOTIFY uiStateChanged)
    Q_PROPERTY(bool toolLocked READ toolLocked NOTIFY uiStateChanged)
    Q_PROPERTY(int selectionCount READ selectionCount NOTIFY uiStateChanged)
    Q_PROPERTY(bool selectionLocked READ selectionLocked NOTIFY uiStateChanged)
    Q_PROPERTY(bool selectionGrouped READ selectionGrouped NOTIFY uiStateChanged)
    Q_PROPERTY(bool canUndo READ canUndo NOTIFY uiStateChanged)
    Q_PROPERTY(bool canRedo READ canRedo NOTIFY uiStateChanged)
    Q_PROPERTY(bool gridEnabled READ gridEnabled NOTIFY uiStateChanged)
    Q_PROPERTY(bool snapEnabled READ snapEnabled NOTIFY uiStateChanged)
    Q_PROPERTY(QString cursorKind READ cursorKind NOTIFY uiStateChanged)
    Q_PROPERTY(QVariantMap styleValues READ styleValuesVariant NOTIFY uiStateChanged)
    Q_PROPERTY(QStringList styleMixedFields READ styleMixedFields NOTIFY uiStateChanged)
    Q_PROPERTY(bool showStyleInspector READ showStyleInspector NOTIFY uiStateChanged)
    Q_PROPERTY(bool hasTextEdit READ hasTextEdit NOTIFY textEditChanged)
    Q_PROPERTY(QVariantMap activeTextEdit READ activeTextEditVariant NOTIFY textEditChanged)
    Q_PROPERTY(QVariantMap minimap READ minimapVariant NOTIFY minimapChanged)
    Q_PROPERTY(bool minimapActive READ minimapActive WRITE setMinimapActive NOTIFY minimapActiveChanged)
    Q_PROPERTY(QString findQuery READ findQuery NOTIFY findStateChanged)
    Q_PROPERTY(int findMatchCount READ findMatchCount NOTIFY findStateChanged)
    Q_PROPERTY(int findCurrentIndex READ findCurrentIndex NOTIFY findStateChanged)
    Q_PROPERTY(QString findCurrentSnippet READ findCurrentSnippet NOTIFY findStateChanged)
    Q_PROPERTY(QStringList selectedIds READ selectedIds NOTIFY uiStateChanged)
    Q_PROPERTY(QString selectedImageId READ selectedImageId NOTIFY uiStateChanged)
    Q_PROPERTY(bool selectedImageHasCrop READ selectedImageHasCrop NOTIFY uiStateChanged)
    Q_PROPERTY(QVariantMap selectedImageCrop READ selectedImageCropVariant NOTIFY uiStateChanged)
    Q_PROPERTY(QString selectedElbowId READ selectedElbowId NOTIFY uiStateChanged)
    Q_PROPERTY(QVariantList selectedElbowInteriorSegments READ selectedElbowInteriorSegmentsVariant NOTIFY uiStateChanged)
    Q_PROPERTY(QVariantList selectedElbowPinnedSegments READ selectedElbowPinnedSegmentsVariant NOTIFY uiStateChanged)

public:
    WhiteboardDocumentController(AlkemioBackend *backend,
                                 QString documentId,
                                 QString initialTitle,
                                 QString initialBrowserUrl,
                                 QObject *parent = nullptr);
    ~WhiteboardDocumentController() override;

    void attachSession(std::shared_ptr<BoardSessionBridge> session);
    void applyDocumentInfo(const DocumentInfoDto &info);
    void setOpenFailed(const BackendError &error);
    void handleDocumentEvent(const QString &sessionId, bool refreshAll);

    QString documentId() const { return m_documentId; }
    QString sessionId() const { return m_session ? m_session->sessionId() : QString(); }
    QString kind() const { return QStringLiteral("whiteboard"); }
    QString title() const { return m_title; }
    QString contextLine() const { return m_contextLine; }
    QString browserUrl() const { return m_browserUrl; }
    QString phase() const { return m_status.phase; }
    QString saveState() const { return m_status.save; }
    QString banner() const { return m_status.banner; }
    bool editable() const { return m_status.editable && !m_status.viewOnly; }
    bool viewOnly() const { return m_status.viewOnly; }
    bool hasUnsavedEdits() const { return m_status.hasUnsavedEdits; }
    bool closingBlocked() const;
    int userCount() const { return m_status.users; }
    bool loading() const { return m_loading; }
    qulonglong revision() const { return m_revision; }
    QString backgroundColor() const { return m_backgroundColor; }
    QVariantList framesVariant() const;
    QVariantList collaboratorsVariant() const;
    QString followedClientId() const { return m_followedClientId; }
    QString followedUserName() const { return m_followedUserName; }
    QVariantMap activeTimerVariant() const;
    int activeFrameIndex() const { return m_activeFrameIndex; }
    QString statusToast() const { return m_statusToast; }

    QString activeTool() const { return m_uiState.tool; }
    bool toolLocked() const { return m_uiState.toolLocked; }
    int selectionCount() const { return static_cast<int>(m_uiState.selectionCount); }
    bool selectionLocked() const { return m_uiState.locked; }
    bool selectionGrouped() const { return m_uiState.grouped; }
    bool canUndo() const { return m_uiState.canUndo; }
    bool canRedo() const { return m_uiState.canRedo; }
    bool gridEnabled() const { return m_uiState.gridEnabled; }
    bool snapEnabled() const { return m_uiState.snapEnabled; }
    QString cursorKind() const { return m_uiState.cursorKind; }
    QVariantMap styleValuesVariant() const;
    QStringList styleMixedFields() const { return m_uiState.style.mixedFields; }
    bool showStyleInspector() const;
    bool hasTextEdit() const { return m_activeTextEdit.has_value(); }
    QVariantMap activeTextEditVariant() const;
    QVariantMap minimapVariant() const;
    bool minimapActive() const { return m_minimapActive; }
    void setMinimapActive(bool active);
    QString findQuery() const { return m_findQuery; }
    int findMatchCount() const { return m_findHits.size(); }
    int findCurrentIndex() const { return m_findCurrentIndex; }
    QString findCurrentSnippet() const;
    QStringList selectedIds() const { return m_uiState.selectedIds; }
    QString selectedImageId() const { return m_uiState.selectedImageId.value_or(QString()); }
    bool selectedImageHasCrop() const { return m_uiState.selectedImageCrop.has_value(); }
    QVariantMap selectedImageCropVariant() const;
    QString selectedElbowId() const { return m_uiState.selectedElbowId.value_or(QString()); }
    QVariantList selectedElbowInteriorSegmentsVariant() const;
    QVariantList selectedElbowPinnedSegmentsVariant() const;

    // Direct C++ scene accessors for `WhiteboardCanvasItem` & `WhiteboardMinimapItem`
    const QHash<QString, DecodedBoardItem> &retainedItems() const { return m_items; }
    const QStringList &retainedOrder() const { return m_order; }
    const QHash<QString, QImage> &resolvedImages() const { return m_images; }
    const BoardOverlayDto &overlay() const { return m_overlay; }
    const BoardMinimapDto &minimapData() const { return m_minimap; }
    const QVector<BoardSearchHitDto> &findHits() const { return m_findHits; }
    const std::optional<BoardRectDto> &sceneBounds() const { return m_sceneBounds; }
    const QVector<BoardFrameInfoDto> &frameList() const { return m_frames; }
    const QVector<ActiveBoardReaction> &activeReactions() const { return m_activeReactions; }

    // WP-COLLAB-4b & 5b: Minimap, Find on Canvas, Authoritative Image Crop & Elbow Pinning, Recovery
    Q_INVOKABLE void refreshMinimap();
    Q_INVOKABLE void setFindQuery(const QString &query, bool navigateToFirst = true);
    Q_INVOKABLE void findNext();
    Q_INVOKABLE void findPrev();
    Q_INVOKABLE void clearFind();
    Q_INVOKABLE void fitElement(const QString &elementId);
    Q_INVOKABLE void fitSelection();
    Q_INVOKABLE void setImageCrop(const QString &elementId,
                                  double x,
                                  double y,
                                  double width,
                                  double height,
                                  double naturalWidth,
                                  double naturalHeight);
    Q_INVOKABLE void resetImageCrop(const QString &elementId);
    Q_INVOKABLE void cropSelectedImage();
    Q_INVOKABLE void resetSelectedImageCrop();
    Q_INVOKABLE void pinElbowSegment(const QString &elementId, int segmentIndex, bool pinned);
    Q_INVOKABLE void pinMiddleElbowSegment();
    Q_INVOKABLE void resetAllElbowPins();

    // WP-COLLAB-3b: Editing commands, pointer batches, reactions, timer, image upload, .excalidraw export
    void sendPointerBatch(const QVector<BoardPointerSampleDto> &samples, const BoardCameraDto &camera);
    Q_INVOKABLE void setTool(const QString &tool);
    Q_INVOKABLE void toggleToolLocked();
    Q_INVOKABLE void sendSimpleCommand(const QString &kind);
    Q_INVOKABLE void applyStylePatch(const QVariantMap &patch);
    Q_INVOKABLE void commitTextEdit(const QString &elementId, const QString &text);
    Q_INVOKABLE void cancelTextEdit();
    Q_INVOKABLE void sendReaction(const QString &emoji, double x, double y);
    Q_INVOKABLE void startTimer(int durationSecs);
    Q_INVOKABLE void cancelTimer();
    Q_INVOKABLE void uploadBoardImageFromFile(const QString &filePath, double sceneX, double sceneY);
    Q_INVOKABLE void exportExcalidrawJsonToFile(const QString &filePath);

    Q_INVOKABLE void followCollaborator(const QString &clientId);
    Q_INVOKABLE void stopFollowing();
    Q_INVOKABLE void fitScene();
    Q_INVOKABLE void fitFrame(const QString &frameId);
    Q_INVOKABLE void stepFrame(int delta);
    Q_INVOKABLE void reportViewport(double x, double y, double width, double height);
    Q_INVOKABLE void reportPointer(bool active, double x, double y, bool buttonDown, bool isLaser);
    Q_INVOKABLE void exportPdfToFile(const QString &filePath, const QString &frameId = QString());
    Q_INVOKABLE bool exportSvgToFile(const QString &filePath, const QString &frameId = QString());
    Q_INVOKABLE void copyLinkToClipboard();
    Q_INVOKABLE void openInBrowser();
    Q_INVOKABLE void retry();
    Q_INVOKABLE void discardLocalEdits();
    Q_INVOKABLE void reloadSaved();
    Q_INVOKABLE void refreshDocumentInfo();
    Q_INVOKABLE void drainAndClose();
    Q_INVOKABLE int sessionParkCountForTest() const;
    Q_INVOKABLE int retainedItemCountForTest() const { return m_items.size(); }

    BoardSessionBridge *sessionForTest() const { return m_session.get(); }

signals:
    void sessionChanged();
    void metadataChanged();
    void statusChanged();
    void sceneChanged();
    void overlayChanged();
    void uiStateChanged();
    void textEditChanged();
    void textEditSessionStarted(const QString &elementId, const QString &initialText);
    void minimapChanged();
    void minimapActiveChanged();
    void findStateChanged();
    void activeFrameChanged();
    void statusToastChanged();
    void cameraFitRequested(double x, double y, double width, double height);
    void openInBrowserRequested(const QString &url);
    void reopenRequested();

private:
    void pullFrame(bool forceFull);
    void applyFrame(const BoardFrameDto &frame);
    void requestAssets(const QVector<BoardAssetRequestDto> &requests);
    void flushPendingViewport();
    void flushPendingPointer();
    void tickReactions();
    void showToast(const QString &msg);

    QPointer<AlkemioBackend> m_backend;
    std::shared_ptr<BoardSessionBridge> m_session;
    QString m_documentId;
    QString m_title;
    QString m_contextLine;
    QString m_browserUrl;
    CollabStatusDto m_status;
    bool m_loading = true;
    quint64 m_revision = 0;
    QString m_backgroundColor = QStringLiteral("#FFFFFF");
    std::optional<BoardRectDto> m_sceneBounds;
    QVector<BoardFrameInfoDto> m_frames;
    QStringList m_order;
    QHash<QString, DecodedBoardItem> m_items;
    QHash<QString, QImage> m_images;
    QSet<QString> m_inflightAssets;
    BoardOverlayDto m_overlay;
    BoardMinimapDto m_minimap;
    bool m_minimapActive = false;
    BoardUiStateDto m_uiState;
    std::optional<BoardTextEditRequestDto> m_activeTextEdit;
    QString m_findQuery;
    QVector<BoardSearchHitDto> m_findHits;
    int m_findCurrentIndex = -1;
    QString m_followedClientId;
    QString m_followedUserName;
    int m_activeFrameIndex = -1;
    QVector<ActiveBoardReaction> m_activeReactions;

    QString m_statusToast;
    QTimer m_toastTimer;
    QTimer m_viewportTimer;
    std::optional<BoardRectDto> m_pendingViewport;
    QTimer m_pointerTimer;
    bool m_hasPendingPointer = false;
    std::optional<BoardPointDto> m_pendingPointerPoint;
    bool m_pendingPointerDown = false;
    bool m_pendingPointerLaser = false;
    QTimer m_reactionTimer;
    QThreadPool m_assetPool;
};

} // namespace alkemio::bridge
