#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/TimelineModel.h"
#include "bridge/WopiOriginPolicy.h"

#include <QObject>
#include <QPointer>
#include <QString>
#include <QTimer>
#include <functional>

namespace alkemio::bridge {

/// Per-window controller for an isolated Collabora Office (`WOPI`) pop-out document window
/// + its attached Discussion drawer (`ADR-0018` — "a discussion never floats alone").
class WopiDocumentController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString documentId READ documentId CONSTANT)
    Q_PROPERTY(QString docType READ docType NOTIFY sessionChanged)
    Q_PROPERTY(QString title READ title NOTIFY sessionChanged)
    Q_PROPERTY(QString editorUrl READ editorUrl NOTIFY sessionChanged)
    Q_PROPERTY(QString verifiedHost READ verifiedHost NOTIFY sessionChanged)
    Q_PROPERTY(QString webUrl READ webUrl NOTIFY sessionChanged)
    Q_PROPERTY(bool hasWebUrl READ hasWebUrl NOTIFY sessionChanged)
    Q_PROPERTY(bool canEdit READ canEdit NOTIFY sessionChanged)
    Q_PROPERTY(QString editDeniedReason READ editDeniedReason NOTIFY sessionChanged)
    Q_PROPERTY(qint64 expiresAtMs READ expiresAtMs NOTIFY sessionChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(QString errorText READ errorText NOTIFY errorChanged)
    Q_PROPERTY(bool hasWebEngine READ hasWebEngine CONSTANT)
    Q_PROPERTY(QString discussionRoomId READ discussionRoomId NOTIFY discussionChanged)
    Q_PROPERTY(bool hasDiscussion READ hasDiscussion NOTIFY discussionChanged)
    Q_PROPERTY(bool discussionVisible READ discussionVisible WRITE setDiscussionVisible NOTIFY discussionChanged)
    Q_PROPERTY(alkemio::bridge::TimelineModel *discussionTimeline READ discussionTimeline CONSTANT)
    Q_PROPERTY(int refreshCount READ refreshCount NOTIFY sessionChanged)

public:
    explicit WopiDocumentController(AlkemioBackend *backend,
                                    QString documentId,
                                    QString fallbackTitle,
                                    QString fallbackDocType,
                                    QString webUrl,
                                    QString discussionRoomId,
                                    std::function<void(const QString &)> openExternalUrlFn,
                                    QObject *parent = nullptr);
    ~WopiDocumentController() override;

    QString documentId() const { return m_documentId; }
    QString docType() const { return m_docType; }
    QString title() const { return m_title; }
    QString editorUrl() const { return m_editorUrl; }
    QString verifiedHost() const { return m_verifiedHost; }
    QString webUrl() const { return m_webUrl; }
    bool hasWebUrl() const;
    bool canEdit() const { return m_canEdit; }
    QString editDeniedReason() const { return m_editDeniedReason; }
    qint64 expiresAtMs() const { return m_expiresAtMs; }
    bool loading() const { return m_loading; }
    QString errorText() const { return m_errorText; }
    bool hasWebEngine() const;
    QString discussionRoomId() const { return m_discussionRoomId; }
    bool hasDiscussion() const { return !m_discussionRoomId.isEmpty(); }
    bool discussionVisible() const { return m_discussionVisible; }
    TimelineModel *discussionTimeline() const { return m_discussionTimeline; }
    int refreshCount() const { return m_refreshCount; }

    void setDiscussionVisible(bool visible);
    void updateContext(const QString &fallbackTitle,
                       const QString &fallbackDocType,
                       const QString &webUrl,
                       const QString &discussionRoomId);

    Q_INVOKABLE void reloadSession();
    Q_INVOKABLE int classifyNavigationUrl(const QString &targetUrl) const;
    Q_INVOKABLE void openExternalLink(const QString &targetUrl);
    Q_INVOKABLE void openInBrowser();
    Q_INVOKABLE void toggleDiscussion();
    Q_INVOKABLE void sendDiscussionMessage(const QString &text);
    Q_INVOKABLE void closeSession();

    // Test helpers for deterministic expiry timer checks.
    void armRefreshTimerForTest(int delayMs, bool forceReloadOnTick = true);
    bool isRefreshTimerActive() const { return m_refreshTimer.isActive(); }

signals:
    void sessionChanged();
    void loadingChanged();
    void errorChanged();
    void discussionChanged();
    void discussionSendFinished(bool ok);

private:
    void reloadSessionInternal(bool isBackgroundRefresh);
    void handleRefreshTimerTick();
    void acquireDiscussionInterest();
    void releaseDiscussionInterest();
    void refreshDiscussionTimeline();
    void scheduleRefreshBeforeExpiry();

    QPointer<AlkemioBackend> m_backend;
    QString m_documentId;
    QString m_docType;
    QString m_title;
    QString m_editorUrl;
    QString m_verifiedHost;
    QString m_webUrl;
    bool m_canEdit = false;
    QString m_editDeniedReason;
    qint64 m_expiresAtMs = 0;
    bool m_loading = false;
    QString m_errorText;
    int m_refreshCount = 0;
    bool m_closed = false;
    bool m_forceReloadNextTick = false;
    quint64 m_loadGen = 0;

    QString m_discussionRoomId;
    bool m_discussionVisible = false;
    quint64 m_discussionLeaseId = 0;
    quint64 m_discussionLeaseGen = 0;
    TimelineModel *m_discussionTimeline = nullptr;

    std::function<void(const QString &)> m_openExternalUrlFn;
    QTimer m_refreshTimer;
};

} // namespace alkemio::bridge
