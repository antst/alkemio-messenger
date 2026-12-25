#pragma once

#include "bridge/AlkemioBackend.h"
#include "bridge/DocumentDiscussionController.h"

#include <QImage>
#include <QMutex>
#include <QObject>
#include <QPointer>
#include <QString>
#include <QVector>
#include <atomic>
#include <functional>
#include <memory>

namespace alkemio::bridge {

/// Thread-safe render state shared between `PdfDocumentController` (UI thread) and
/// `PdfPageImageProvider` / background worker threads via `std::shared_ptr`.
/// Contains ONLY plain C++/Qt value types (no cross-thread `QObject` members), is never
/// destroyed while any worker is rendering, and `closed` is checked atomically so
/// `closeSession()` cancels running subprocesses cleanly without blocking the UI thread.
struct PdfRenderState {
    struct CacheEntry {
        QString key;
        QImage image;
        qint64 bytes = 0;
    };

    static constexpr qint64 kMaxCacheBytes = 128LL * 1024LL * 1024LL; // 128 MiB hard cap
    static constexpr int kMaxCacheEntries = 24;

    mutable QMutex mutex;
    QString localPath;
    int pageCount = 0;
    int renderRevision = 0;
    quint64 loadGeneration = 0;
    std::atomic_bool closed{false};
    QVector<CacheEntry> pageCache;
    qint64 cacheTotalBytes = 0;
};

/// Per-window controller for native in-app PDF pop-out rendering (`WP-M7-1c`, zero web-client fallback).
/// Fetches the locally cached PDF via Rust `fetch_document_pdf_json`, loads metadata and renders pages
/// off the UI thread via `Qt6::Pdf` (`QPdfDocument`) when available (or Poppler `pdfinfo`/`pdftoppm`),
/// surfaces an explicit error state when no real PDF renderer is available, and owns an independent
/// attached `DocumentDiscussionController` bound to Rust `RoomInterest` slot `"pdf:<documentId>"`.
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
    Q_PROPERTY(QString lastSavedFilename READ lastSavedFilename NOTIFY statusToastChanged)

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
    QString lastSavedFilename() const { return m_lastSavedFilename; }

    void updateContext(const QString &fallbackTitle,
                       const QString &webUrl,
                       const QString &discussionRoomId);

    Q_INVOKABLE void reloadPdf();
    Q_INVOKABLE void reloadDocument();
    Q_INVOKABLE void setCurrentPage(int page1Based);
    Q_INVOKABLE void setZoomFactor(double factor);
    Q_INVOKABLE void zoomIn();
    Q_INVOKABLE void zoomOut();
    Q_INVOKABLE void zoomReset();
    Q_INVOKABLE bool saveAsFile(const QString &destPathOrUrl);
    Q_INVOKABLE void openInBrowser();
    Q_INVOKABLE void toggleDiscussion();
    Q_INVOKABLE void closeSession();

    /// Renders 0-based `pageIndex` at the requested zoom percentage (100 = 144/150 DPI).
    /// Thread-safe convenience wrapper delegating to `renderPageFromState`.
    QImage renderPageImage(int pageIndex, int zoomPercent);

    /// Thread-safe static renderer used by `PdfPageImageProvider` without dereferencing the controller.
    static QImage renderPageFromState(const std::shared_ptr<PdfRenderState> &state,
                                      int pageIndex,
                                      int zoomPercent);

    /// Returns true if a real PDF renderer backend (`Qt6::Pdf` or Poppler `pdfinfo`+`pdftoppm`) is available.
    static bool hasPdfRendererBackend();

    /// Test hook: disables all PDF renderers (`Qt6::Pdf` and Poppler) to verify real error-state handling.
    static void setRendererDisabledForTests(bool disabled);

signals:
    void documentChanged();
    void loadingChanged();
    void errorChanged();
    void viewChanged();
    void discussionChanged();
    void statusToastChanged();

private:
    void loadPdfInternal(bool forceReload);
    static int probePageCountPoppler(const QString &path,
                                     const std::shared_ptr<PdfRenderState> &state);
    static QImage renderPagePoppler(const QString &path,
                                    int pageIndex,
                                    int dpi,
                                    const std::shared_ptr<PdfRenderState> &state);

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
    QString m_lastSavedFilename;

    DocumentDiscussionController *m_discussion = nullptr;
    std::function<void(const QString &)> m_openExternalUrlFn;
    std::shared_ptr<PdfRenderState> m_renderState;
};

} // namespace alkemio::bridge
