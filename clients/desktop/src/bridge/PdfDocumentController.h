#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/DocumentDiscussionController.h"

#include <QHash>
#include <QImage>
#include <QMutex>
#include <QObject>
#include <QPointer>
#include <QString>
#include <functional>

#ifdef ALKEMIO_HAS_QT_PDF
#include <QPdfDocument>
#endif

namespace alkemio::bridge {

/// Per-window controller for native in-app PDF pop-out rendering (`WP-M7-1c`, zero web-client fallback).
/// Fetches the locally cached PDF via Rust `fetch_document_pdf_json`, renders pages natively via
/// `Qt6::Pdf` (`QPdfDocument`) when available (with Poppler `pdftoppm`/`pdfinfo` fallback on Linux),
/// and owns an independent attached `DocumentDiscussionController` bound to Rust `RoomInterest` slot
/// `"pdf:<documentId>"`.
class PdfDocumentController final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString documentId READ documentId CONSTANT)
    Q_PROPERTY(QString title READ title NOTIFY documentChanged)
    Q_PROPERTY(QString filename READ filename NOTIFY documentChanged)
    Q_PROPERTY(qulonglong sizeBytes READ sizeBytes NOTIFY documentChanged)
    Q_PROPERTY(QString sizeLabel READ sizeLabel NOTIFY documentChanged)
    Q_PROPERTY(QString localPath READ localPath NOTIFY documentChanged)
    Q_PROPERTY(QString webUrl READ webUrl NOTIFY documentChanged)
    Q_PROPERTY(bool hasWebUrl READ hasWebUrl NOTIFY documentChanged)
    Q_PROPERTY(bool loading READ loading NOTIFY loadingChanged)
    Q_PROPERTY(QString errorText READ errorText NOTIFY errorChanged)
    Q_PROPERTY(int pageCount READ pageCount NOTIFY documentChanged)
    Q_PROPERTY(int currentPage READ currentPage WRITE setCurrentPage NOTIFY viewChanged)
    Q_PROPERTY(double zoomFactor READ zoomFactor WRITE setZoomFactor NOTIFY viewChanged)
    Q_PROPERTY(int renderRevision READ renderRevision NOTIFY documentChanged)
    Q_PROPERTY(alkemio::bridge::DocumentDiscussionController *discussion READ discussion CONSTANT)
    Q_PROPERTY(bool hasDiscussion READ hasDiscussion NOTIFY discussionChanged)
    Q_PROPERTY(bool discussionVisible READ discussionVisible NOTIFY discussionChanged)
    Q_PROPERTY(QString statusToast READ statusToast NOTIFY statusToastChanged)

public:
    explicit PdfDocumentController(AlkemioBackend *backend,
                                   QString documentId,
                                   QString fallbackTitle,
                                   QString webUrl,
                                   QString discussionRoomId,
                                   std::function<void(const QString &)> openExternalUrlFn,
                                   QObject *parent = nullptr);
    ~PdfDocumentController() override;

    QString documentId() const { return m_documentId; }
    QString title() const { return m_title; }
    QString filename() const { return m_filename; }
    qulonglong sizeBytes() const { return m_sizeBytes; }
    QString sizeLabel() const;
    QString localPath() const { return m_localPath; }
    QString webUrl() const { return m_webUrl; }
    bool hasWebUrl() const;
    bool loading() const { return m_loading; }
    QString errorText() const { return m_errorText; }
    int pageCount() const { return m_pageCount; }
    int currentPage() const { return m_currentPage; }
    double zoomFactor() const { return m_zoomFactor; }
    int renderRevision() const { return m_renderRevision; }
    DocumentDiscussionController *discussion() const { return m_discussion; }
    bool hasDiscussion() const { return m_discussion && m_discussion->hasRoom(); }
    bool discussionVisible() const { return m_discussion && m_discussion->visible(); }
    QString statusToast() const { return m_statusToast; }

    void updateContext(const QString &fallbackTitle,
                       const QString &webUrl,
                       const QString &discussionRoomId);

    Q_INVOKABLE void reloadPdf();
    Q_INVOKABLE void setCurrentPage(int page1Based);
    Q_INVOKABLE void setZoomFactor(double factor);
    Q_INVOKABLE void zoomIn();
    Q_INVOKABLE void zoomOut();
    Q_INVOKABLE void zoomReset();
    Q_INVOKABLE bool saveAsFile(const QString &destPathOrUrl);
    Q_INVOKABLE void openInBrowser();
    Q_INVOKABLE void toggleDiscussion();
    Q_INVOKABLE void closeSession();

    /// Renders 0-based `pageIndex` at the requested zoom percentage (100 = 150 DPI).
    /// Thread-safe: invoked by `PdfPageImageProvider`.
    QImage renderPageImage(int pageIndex, int zoomPercent);

signals:
    void documentChanged();
    void loadingChanged();
    void errorChanged();
    void viewChanged();
    void discussionChanged();
    void statusToastChanged();

private:
    bool loadLocalPdfDocument(const QString &path, QString *errOut);
    int probePageCountPoppler(const QString &path) const;
    QImage renderPagePoppler(const QString &path, int pageIndex, int dpi) const;
    QImage renderFallbackPageImage(int pageIndex, int widthPx, int heightPx) const;

    QPointer<AlkemioBackend> m_backend;
    QString m_documentId;
    QString m_title;
    QString m_filename;
    qulonglong m_sizeBytes = 0;
    QString m_localPath;
    QString m_webUrl;
    bool m_loading = false;
    QString m_errorText;
    int m_pageCount = 0;
    int m_currentPage = 1;
    double m_zoomFactor = 1.0;
    int m_renderRevision = 0;
    bool m_closed = false;
    quint64 m_loadGen = 0;
    QString m_statusToast;

    DocumentDiscussionController *m_discussion = nullptr;
    std::function<void(const QString &)> m_openExternalUrlFn;

    mutable QMutex m_renderMutex;
    QHash<QString, QImage> m_pageCache;
#ifdef ALKEMIO_HAS_QT_PDF
    QPdfDocument *m_pdfDoc = nullptr;
#endif
};

} // namespace alkemio::bridge
