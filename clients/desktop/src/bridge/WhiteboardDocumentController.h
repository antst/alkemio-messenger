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
    Q_PROPERTY(QString banner READ banner NOTIFY statusChanged)
    Q_PROPERTY(bool viewOnly READ viewOnly CONSTANT)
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
    QString banner() const { return m_status.banner; }
    bool viewOnly() const { return true; }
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

    // Direct C++ scene accessors for `WhiteboardCanvasItem` (zero QVariant marshalling per paint frame!)
    const QHash<QString, DecodedBoardItem> &retainedItems() const { return m_items; }
    const QStringList &retainedOrder() const { return m_order; }
    const QHash<QString, QImage> &resolvedImages() const { return m_images; }
    const BoardOverlayDto &overlay() const { return m_overlay; }
    const std::optional<BoardRectDto> &sceneBounds() const { return m_sceneBounds; }
    const QVector<BoardFrameInfoDto> &frameList() const { return m_frames; }
    const QVector<ActiveBoardReaction> &activeReactions() const { return m_activeReactions; }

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
