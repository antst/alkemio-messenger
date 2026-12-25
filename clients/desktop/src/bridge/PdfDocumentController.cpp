#include "bridge/PdfDocumentController.h"
#include "bridge/PdfPageImageProvider.h"
#include "bridge/RustCoreHelpers.h"
#include "bridge/UserFacingError.h"
#include "bridge/WopiOriginPolicy.h"

#include <QCoreApplication>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMetaObject>
#include <QMutexLocker>
#include <QProcess>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QThreadPool>
#include <QUrl>

#ifdef ALKEMIO_HAS_QT_PDF
#include <QPdfDocument>
#endif

namespace alkemio::bridge {

namespace {
std::atomic_bool g_rendererDisabledForTests{false};

bool hasPopplerTools() {
    return !QStandardPaths::findExecutable(QStringLiteral("pdfinfo")).isEmpty() &&
           !QStandardPaths::findExecutable(QStringLiteral("pdftoppm")).isEmpty();
}

/// Cancellation-aware subprocess wait: zero arbitrary timeout on startup or large PDFs,
/// polling in 25ms steps so closing a window or signing out cancels immediately.
bool waitForProcessWithCancellation(QProcess &proc,
                                    const std::shared_ptr<PdfRenderState> &state) {
    while (proc.state() == QProcess::Starting) {
        if (state && state->closed.load(std::memory_order_acquire)) {
            proc.kill();
            proc.waitForFinished(500);
            return false;
        }
        if (proc.waitForStarted(25)) {
            break;
        }
        if (proc.error() == QProcess::FailedToStart) {
            return false;
        }
    }
    if (proc.state() == QProcess::NotRunning && proc.error() == QProcess::FailedToStart) {
        return false;
    }
    while (proc.state() != QProcess::NotRunning) {
        if (state && state->closed.load(std::memory_order_acquire)) {
            proc.terminate();
            if (!proc.waitForFinished(500)) {
                proc.kill();
                proc.waitForFinished(500);
            }
            return false;
        }
        proc.waitForFinished(25);
    }
    return proc.exitStatus() == QProcess::NormalExit && proc.exitCode() == 0;
}
} // namespace

void PdfDocumentController::setRendererDisabledForTests(bool disabled) {
    g_rendererDisabledForTests.store(disabled, std::memory_order_release);
}

bool PdfDocumentController::hasPdfRendererBackend() {
    if (g_rendererDisabledForTests.load(std::memory_order_acquire)) {
        return false;
    }
#ifdef ALKEMIO_HAS_QT_PDF
    return true;
#else
    return hasPopplerTools();
#endif
}

PdfDocumentController::PdfDocumentController(AlkemioBackend *backend,
                                             QString documentId,
                                             QString fallbackTitle,
                                             QString webUrl,
                                             QString discussionRoomId,
                                             std::function<void(const QString &)> openExternalUrlFn,
                                             QObject *parent)
    : QObject(parent),
      m_backend(backend),
      m_documentId(std::move(documentId)),
      m_title(fallbackTitle.isEmpty() ? QStringLiteral("PDF") : std::move(fallbackTitle)),
      m_webUrl(std::move(webUrl)),
      m_discussion(new DocumentDiscussionController(
          backend,
          QStringLiteral("pdf:") + m_documentId,
          std::move(discussionRoomId),
          m_title,
          this)),
      m_openExternalUrlFn(std::move(openExternalUrlFn)),
      m_renderState(std::make_shared<PdfRenderState>()) {
    m_savedToastTimer.setSingleShot(true);
    m_savedToastTimer.setInterval(3000);
    connect(&m_savedToastTimer, &QTimer::timeout, this, &PdfDocumentController::clearSavedToast);
    connect(m_discussion, &DocumentDiscussionController::changed, this, &PdfDocumentController::discussionChanged);
    PdfPageImageProvider::registerState(m_documentId, m_renderState);
}

PdfDocumentController::~PdfDocumentController() {
    closeSession();
}

QString PdfDocumentController::sizeLabel() const {
    if (m_sizeBytes == 0) {
        return {};
    }
    return RustCoreHelpers::formatFileSizeLabel(m_sizeBytes);
}

bool PdfDocumentController::hasWebUrl() const {
    return !WopiOriginPolicy::safeBrowserUrl(m_webUrl, {}).isEmpty();
}

void PdfDocumentController::updateContext(const QString &fallbackTitle,
                                          const QString &webUrl,
                                          const QString &discussionRoomId) {
    bool changed = false;
    if (!fallbackTitle.isEmpty() && (m_title.isEmpty() || m_title == QLatin1String("PDF"))) {
        m_title = fallbackTitle;
        changed = true;
    }
    if (!webUrl.isEmpty() && m_webUrl != webUrl) {
        m_webUrl = webUrl;
        changed = true;
    }
    if (changed) {
        emit documentChanged();
    }
    if (m_discussion && (!discussionRoomId.isEmpty() || !fallbackTitle.isEmpty())) {
        m_discussion->updateRoom(discussionRoomId, m_title);
    }
}

void PdfDocumentController::reloadPdf() {
    loadPdfInternal(/*forceReload=*/false);
}

void PdfDocumentController::reloadDocument() {
    loadPdfInternal(/*forceReload=*/true);
}

void PdfDocumentController::clearError() {
    if (m_errorText.isEmpty()) {
        return;
    }
    m_errorText.clear();
    emit errorChanged();
}

void PdfDocumentController::clearSavedToast() {
    m_savedToastTimer.stop();
    if (m_lastSavedFilename.isEmpty()) {
        return;
    }
    m_lastSavedFilename.clear();
    emit savedToastChanged();
}

void PdfDocumentController::loadPdfInternal(bool forceReload) {
    if (m_closed || !m_backend || m_documentId.isEmpty()) {
        return;
    }
    const quint64 gen = ++m_loadGen;
    const bool preserveExistingOnReloadError = forceReload && m_pageCount > 0 && !m_localPath.isEmpty();
    if (m_renderState) {
        QMutexLocker locker(&m_renderState->mutex);
        m_renderState->loadGeneration = gen;
    }
    m_loading = true;
    emit loadingChanged();
    if (!m_errorText.isEmpty()) {
        m_errorText.clear();
        emit errorChanged();
    }

    QPointer<PdfDocumentController> self(this);
    const std::shared_ptr<PdfRenderState> state = m_renderState;
    auto onFetched = [self, state, gen, preserveExistingOnReloadError](BackendResult<QString> res) {
            if (!self || self->m_closed || state->closed.load(std::memory_order_acquire) ||
                gen != self->m_loadGen) {
                return;
            }

            if (!res.isOk() || !res.value) {
                self->m_loading = false;
                emit self->loadingChanged();
                self->m_errorText = res.error ? UserFacingError::message(*res.error)
                                              : QStringLiteral("Couldn't open this PDF.");
                emit self->errorChanged();
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
                self->m_loading = false;
                emit self->loadingChanged();
                self->m_errorText = QStringLiteral("Couldn't open this PDF.");
                emit self->errorChanged();
                return;
            }
            const QJsonObject obj = doc.object();
            const QString title = obj.value(QStringLiteral("title")).toString().trimmed();
            const QString localPath = obj.value(QStringLiteral("local_path")).toString().trimmed();
            const QString filename = obj.value(QStringLiteral("filename")).toString().trimmed();
            const qulonglong sizeBytes = static_cast<qulonglong>(
                qMax<qint64>(0, obj.value(QStringLiteral("size_bytes")).toVariant().toLongLong()));
            const QString url = obj.value(QStringLiteral("url")).toString().trimmed();
            const QString discRoom = obj.value(QStringLiteral("discussion_room_id")).toString().trimmed();

            if (!title.isEmpty()) {
                self->m_title = title;
            }
            if (!filename.isEmpty()) {
                self->m_filename = filename;
            }
            self->m_sizeBytes = sizeBytes;
            if (!url.isEmpty()) {
                self->m_webUrl = url;
            }
            if (self->m_discussion && !discRoom.isEmpty()) {
                self->m_discussion->updateRoom(discRoom, self->m_title);
            }
            // Expose cached localPath immediately when valid so "Save PDF…" works even if rendering fails.
            const QFileInfo fi(localPath);
            if (!localPath.isEmpty() && fi.isAbsolute() && fi.exists() && fi.isFile()) {
                self->m_localPath = localPath;
            } else {
                self->m_localPath.clear();
            }
            emit self->documentChanged();

            // Probe PDF metadata off the UI thread so pdfinfo / QPdfDocument::load never block UI.
            QThreadPool::globalInstance()->start([self, state, gen, localPath, preserveExistingOnReloadError]() {
                if (state->closed.load(std::memory_order_acquire)) {
                    return;
                }

                QString errMsg;
                int probedPages = 0;
                const QFileInfo fileInfo(localPath);
                if (localPath.isEmpty() || !fileInfo.isAbsolute() || !fileInfo.exists() || !fileInfo.isFile()) {
                    errMsg = QStringLiteral("Couldn't open this PDF.");
                } else {
                    QFile f(localPath);
                    if (!f.open(QIODevice::ReadOnly)) {
                        errMsg = QStringLiteral("Couldn't open this PDF.");
                    } else {
                        const QByteArray header = f.read(16);
                        f.close();
                        if (!header.startsWith("%PDF-")) {
                            errMsg = QStringLiteral("Couldn't open this PDF.");
                        }
                    }
                }

                if (errMsg.isEmpty()) {
                    const bool disabled = g_rendererDisabledForTests.load(std::memory_order_acquire);
                    if (disabled) {
                        errMsg = QStringLiteral(
                            "PDF preview isn't available on this system. "
                            "Save the PDF or open it in your browser.");
                    } else {
#ifdef ALKEMIO_HAS_QT_PDF
                        QPdfDocument localDoc;
                        const auto status = localDoc.load(localPath);
                        if (status == QPdfDocument::Error::None && localDoc.pageCount() > 0) {
                            probedPages = localDoc.pageCount();
                        }
#endif
                        if (probedPages <= 0) {
                            const bool popplerReady = hasPopplerTools();
                            if (popplerReady) {
                                probedPages = probePageCountPoppler(localPath, state);
                            }
                            if (probedPages <= 0) {
                                errMsg = popplerReady
                                             ? QStringLiteral("Couldn't open this PDF.")
                                             : QStringLiteral(
                                                   "PDF preview isn't available on this system. "
                                                   "Save the PDF or open it in your browser.");
                            }
                        }
                    }
                }

                if (state->closed.load(std::memory_order_acquire)) {
                    return;
                }

                int nextRevision = 0;
                {
                    QMutexLocker locker(&state->mutex);
                    if (state->closed.load(std::memory_order_acquire) ||
                        state->loadGeneration != gen) {
                        return;
                    }
                    if (errMsg.isEmpty() && probedPages > 0) {
                        state->pageCache.clear();
                        state->cacheTotalBytes = 0;
                        state->localPath = localPath;
                        state->pageCount = probedPages;
                        state->renderRevision += 1;
                        nextRevision = state->renderRevision;
                    } else if (!preserveExistingOnReloadError) {
                        state->pageCache.clear();
                        state->cacheTotalBytes = 0;
                        state->pageCount = 0;
                    }
                }

                // Post strictly to `QCoreApplication::instance()` so `weakSelf` (`QPointer`) is
                // NEVER dereferenced on a worker thread (prevents UAF with concurrent `deleteLater()`).
                if (auto *app = QCoreApplication::instance()) {
                    QMetaObject::invokeMethod(
                        app,
                        [weakSelf = self, state, gen, errMsg, probedPages, nextRevision, preserveExistingOnReloadError]() {
                            if (!weakSelf || weakSelf->m_closed ||
                                state->closed.load(std::memory_order_acquire) ||
                                gen != weakSelf->m_loadGen) {
                                return;
                            }
                            weakSelf->m_loading = false;
                            emit weakSelf->loadingChanged();

                            if (!errMsg.isEmpty() || probedPages <= 0) {
                                if (!preserveExistingOnReloadError) {
                                    weakSelf->m_pageCount = 0;
                                }
                                weakSelf->m_errorText = errMsg.isEmpty()
                                                            ? QStringLiteral("Couldn't open this PDF.")
                                                            : errMsg;
                                emit weakSelf->errorChanged();
                                emit weakSelf->documentChanged();
                                return;
                            }

                            if (!weakSelf->m_errorText.isEmpty()) {
                                weakSelf->m_errorText.clear();
                                emit weakSelf->errorChanged();
                            }
                            weakSelf->m_pageCount = probedPages;
                            weakSelf->m_currentPage = 1;
                            weakSelf->m_renderRevision = nextRevision;
                            emit weakSelf->documentChanged();
                            emit weakSelf->viewChanged();
                        },
                        Qt::QueuedConnection);
                }
            });
        };
    if (forceReload) {
        m_backend->reloadDocumentPdfJson(m_documentId, std::move(onFetched));
    } else {
        m_backend->fetchDocumentPdfJson(m_documentId, std::move(onFetched));
    }
}

int PdfDocumentController::probePageCountPoppler(const QString &path,
                                                 const std::shared_ptr<PdfRenderState> &state) {
    if (g_rendererDisabledForTests.load(std::memory_order_acquire)) {
        return 0;
    }
    const QFileInfo fi(path);
    if (!fi.isAbsolute() || !fi.exists() || !fi.isFile()) {
        return 0;
    }
    QProcess proc;
    proc.start(QStringLiteral("pdfinfo"), {QStringLiteral("--"), path});
    if (!waitForProcessWithCancellation(proc, state)) {
        return 0;
    }
    const QString out = QString::fromUtf8(proc.readAllStandardOutput());
    const QRegularExpression re(QStringLiteral("Pages:\\s+(\\d+)"));
    const auto m = re.match(out);
    if (m.hasMatch()) {
        return m.captured(1).toInt();
    }
    return 0;
}

QImage PdfDocumentController::renderPagePoppler(const QString &path,
                                                int pageIndex,
                                                int dpi,
                                                const std::shared_ptr<PdfRenderState> &state) {
    if (g_rendererDisabledForTests.load(std::memory_order_acquire)) {
        return {};
    }
    const QFileInfo fi(path);
    if (!fi.isAbsolute() || !fi.exists() || !fi.isFile()) {
        return {};
    }
    const int page1 = pageIndex + 1;
    QProcess proc;
    proc.start(QStringLiteral("pdftoppm"),
               {QStringLiteral("-png"),
                QStringLiteral("-r"), QString::number(qBound(72, dpi, 300)),
                QStringLiteral("-f"), QString::number(page1),
                QStringLiteral("-l"), QString::number(page1),
                QStringLiteral("-singlefile"),
                QStringLiteral("--"),
                path});
    if (!waitForProcessWithCancellation(proc, state)) {
        return {};
    }
    QImage img;
    img.loadFromData(proc.readAllStandardOutput(), "PNG");
    return img;
}

QImage PdfDocumentController::renderPageImage(int pageIndex, int zoomPercent) {
    return renderPageFromState(m_renderState, pageIndex, zoomPercent);
}

QImage PdfDocumentController::renderPageFromState(const std::shared_ptr<PdfRenderState> &state,
                                                  int pageIndex,
                                                  int zoomPercent) {
    if (!state || state->closed.load(std::memory_order_acquire) ||
        g_rendererDisabledForTests.load(std::memory_order_acquire)) {
        return {};
    }
    const int clampedZoom = qBound(50, zoomPercent, 300);

    QString pathSnapshot;
    int revSnapshot = 0;
    QString cacheKey;

    {
        QMutexLocker locker(&state->mutex);
        if (state->closed.load(std::memory_order_acquire) ||
            pageIndex < 0 || pageIndex >= state->pageCount || state->localPath.isEmpty()) {
            return {};
        }
        revSnapshot = state->renderRevision;
        pathSnapshot = state->localPath;
        cacheKey = QStringLiteral("%1:%2:%3").arg(revSnapshot).arg(pageIndex).arg(clampedZoom);

        for (int i = 0; i < state->pageCache.size(); ++i) {
            if (state->pageCache.at(i).key == cacheKey) {
                return state->pageCache.at(i).image;
            }
        }
    }

    // Render completely outside `state->mutex` using a worker-local `QPdfDocument` or Poppler
    // subprocess so UI operations and concurrent page renders never contend on the state lock.
    QImage img;
#ifdef ALKEMIO_HAS_QT_PDF
    if (!state->closed.load(std::memory_order_acquire)) {
        QPdfDocument localDoc;
        if (localDoc.load(pathSnapshot) == QPdfDocument::Error::None &&
            pageIndex < localDoc.pageCount()) {
            const QSizeF ptSize = localDoc.pagePointSize(pageIndex);
            const double scale = (150.0 / 72.0) * (static_cast<double>(clampedZoom) / 100.0);
            const QSize pxSize(qMax(1, static_cast<int>(ptSize.width() * scale)),
                               qMax(1, static_cast<int>(ptSize.height() * scale)));
            img = localDoc.render(pageIndex, pxSize);
        }
    }
#endif
    if (img.isNull() && !state->closed.load(std::memory_order_acquire)) {
        const int dpi = static_cast<int>(144.0 * (static_cast<double>(clampedZoom) / 100.0));
        img = renderPagePoppler(pathSnapshot, pageIndex, dpi, state);
    }

    if (img.isNull() || state->closed.load(std::memory_order_acquire)) {
        return {};
    }

    {
        QMutexLocker locker(&state->mutex);
        if (state->closed.load(std::memory_order_acquire) || state->renderRevision != revSnapshot) {
            return img;
        }
        const qint64 imgBytes = static_cast<qint64>(img.sizeInBytes());
        if (imgBytes <= PdfRenderState::kMaxCacheBytes) {
            while (!state->pageCache.isEmpty() &&
                   (state->pageCache.size() >= PdfRenderState::kMaxCacheEntries ||
                    state->cacheTotalBytes + imgBytes > PdfRenderState::kMaxCacheBytes)) {
                state->cacheTotalBytes =
                    qMax<qint64>(0, state->cacheTotalBytes - state->pageCache.first().bytes);
                state->pageCache.removeFirst();
            }
            state->pageCache.push_back(PdfRenderState::CacheEntry{cacheKey, img, imgBytes});
            state->cacheTotalBytes += imgBytes;
        }
    }
    return img;
}

void PdfDocumentController::setCurrentPage(int page1Based) {
    const int clamped = qBound(1, page1Based, qMax(1, m_pageCount));
    if (m_currentPage == clamped) {
        return;
    }
    m_currentPage = clamped;
    emit viewChanged();
}

void PdfDocumentController::setZoomFactor(double factor) {
    const double clamped = qBound(0.5, factor, 3.0);
    if (qFuzzyCompare(m_zoomFactor, clamped)) {
        return;
    }
    m_zoomFactor = clamped;
    emit viewChanged();
}

void PdfDocumentController::zoomIn() {
    setZoomFactor(m_zoomFactor + 0.25);
}

void PdfDocumentController::zoomOut() {
    setZoomFactor(m_zoomFactor - 0.25);
}

void PdfDocumentController::zoomReset() {
    setZoomFactor(1.0);
}

bool PdfDocumentController::saveAsFile(const QString &destPathOrUrl) {
    const QFileInfo srcInfo(m_localPath);
    if (m_localPath.isEmpty() || !srcInfo.isAbsolute() || !srcInfo.exists() || !srcInfo.isFile()) {
        return false;
    }
    QString destPath = destPathOrUrl.trimmed();
    if (destPath.startsWith(QLatin1String("file://"))) {
        destPath = QUrl(destPath).toLocalFile();
    }
    if (destPath.isEmpty()) {
        return false;
    }
    QFile src(m_localPath);
    if (!src.open(QIODevice::ReadOnly)) {
        return false;
    }
    QSaveFile dst(destPath);
    if (!dst.open(QIODevice::WriteOnly)) {
        return false;
    }
    dst.write(src.readAll());
    if (!dst.commit()) {
        return false;
    }
    m_lastSavedFilename = QFileInfo(destPath).fileName();
    emit savedToastChanged();
    m_savedToastTimer.start();
    return true;
}

void PdfDocumentController::openInBrowser() {
    if (!m_openExternalUrlFn) {
        return;
    }
    const QString safeUrl = WopiOriginPolicy::safeBrowserUrl(m_webUrl, {});
    if (safeUrl.isEmpty()) {
        return;
    }
    m_openExternalUrlFn(safeUrl);
}

void PdfDocumentController::toggleDiscussion() {
    if (m_discussion) {
        m_discussion->toggle();
    }
}

void PdfDocumentController::closeSession() {
    if (m_closed) {
        return;
    }
    m_closed = true;
    ++m_loadGen;
    if (m_renderState) {
        // Non-blocking cancellation: mark atomic flag and unregister immediately without
        // blocking the UI thread on any in-flight background worker.
        m_renderState->closed.store(true, std::memory_order_release);
        PdfPageImageProvider::unregisterState(m_documentId, m_renderState);
    }
    if (m_discussion) {
        m_discussion->close();
    }
}

} // namespace alkemio::bridge
