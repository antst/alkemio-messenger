#include "bridge/PdfDocumentController.h"
#include "bridge/PdfPageImageProvider.h"
#include "bridge/RustCoreHelpers.h"
#include "bridge/UserFacingError.h"
#include "bridge/WopiOriginPolicy.h"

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

namespace alkemio::bridge {

namespace {
std::atomic_bool g_popplerDisabledForTests{false};
} // namespace

void PdfDocumentController::setPopplerDisabledForTests(bool disabled) {
    g_popplerDisabledForTests.store(disabled, std::memory_order_release);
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
    if (m_closed || !m_backend || m_documentId.isEmpty()) {
        return;
    }
    const quint64 gen = ++m_loadGen;
    m_loading = true;
    emit loadingChanged();
    if (!m_errorText.isEmpty()) {
        m_errorText.clear();
        emit errorChanged();
    }

    QPointer<PdfDocumentController> self(this);
    const std::shared_ptr<PdfRenderState> state = m_renderState;
    m_backend->fetchDocumentPdfJson(
        m_documentId, [self, state, gen](BackendResult<QString> res) {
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
            QThreadPool::globalInstance()->start([self, state, gen, localPath]() {
                if (state->closed.load(std::memory_order_acquire)) {
                    return;
                }

                QString errMsg;
                int probedPages = 0;
#ifdef ALKEMIO_HAS_QT_PDF
                std::unique_ptr<QPdfDocument> loadedDoc;
#endif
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
#ifdef ALKEMIO_HAS_QT_PDF
                    auto docPtr = std::make_unique<QPdfDocument>();
                    const auto status = docPtr->load(localPath);
                    if (status == QPdfDocument::Error::None && docPtr->pageCount() > 0) {
                        probedPages = docPtr->pageCount();
                        loadedDoc = std::move(docPtr);
                    }
#endif
                    if (probedPages <= 0) {
                        const bool hasPdftoppm =
                            !g_popplerDisabledForTests.load(std::memory_order_acquire) &&
                            !QStandardPaths::findExecutable(QStringLiteral("pdftoppm")).isEmpty();
                        if (hasPdftoppm) {
                            probedPages = probePageCountPoppler(localPath);
                        }
                        if (probedPages <= 0) {
                            errMsg = hasPdftoppm
                                         ? QStringLiteral("Couldn't open this PDF.")
                                         : QStringLiteral(
                                               "PDF preview isn't available on this system. "
                                               "Save the PDF or open it in your browser.");
                        }
                    }
                }

                if (state->closed.load(std::memory_order_acquire)) {
                    return;
                }

                int nextRevision = 0;
                if (errMsg.isEmpty() && probedPages > 0) {
                    QMutexLocker locker(&state->mutex);
                    if (state->closed.load(std::memory_order_acquire)) {
                        return;
                    }
                    state->pageCache.clear();
                    state->cacheTotalBytes = 0;
                    state->localPath = localPath;
                    state->pageCount = probedPages;
                    state->renderRevision += 1;
                    nextRevision = state->renderRevision;
#ifdef ALKEMIO_HAS_QT_PDF
                    state->pdfDoc = std::move(loadedDoc);
#endif
                } else {
                    QMutexLocker locker(&state->mutex);
                    state->pageCache.clear();
                    state->cacheTotalBytes = 0;
                    state->pageCount = 0;
#ifdef ALKEMIO_HAS_QT_PDF
                    state->pdfDoc.reset();
#endif
                }

                if (!self) {
                    return;
                }
                QMetaObject::invokeMethod(
                    self,
                    [self, state, gen, errMsg, probedPages, nextRevision]() {
                        if (!self || self->m_closed ||
                            state->closed.load(std::memory_order_acquire) ||
                            gen != self->m_loadGen) {
                            return;
                        }
                        self->m_loading = false;
                        emit self->loadingChanged();

                        if (!errMsg.isEmpty() || probedPages <= 0) {
                            self->m_pageCount = 0;
                            self->m_errorText =
                                errMsg.isEmpty() ? QStringLiteral("Couldn't open this PDF.") : errMsg;
                            emit self->errorChanged();
                            emit self->documentChanged();
                            return;
                        }

                        if (!self->m_errorText.isEmpty()) {
                            self->m_errorText.clear();
                            emit self->errorChanged();
                        }
                        self->m_pageCount = probedPages;
                        self->m_currentPage = 1;
                        self->m_renderRevision = nextRevision;
                        emit self->documentChanged();
                        emit self->viewChanged();
                    },
                    Qt::QueuedConnection);
            });
        });
}

int PdfDocumentController::probePageCountPoppler(const QString &path) {
    if (g_popplerDisabledForTests.load(std::memory_order_acquire)) {
        return 0;
    }
    const QFileInfo fi(path);
    if (!fi.isAbsolute() || !fi.exists() || !fi.isFile()) {
        return 0;
    }
    QProcess proc;
    proc.start(QStringLiteral("pdfinfo"), {QStringLiteral("--"), path});
    if (!proc.waitForFinished(3000) || proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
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

QImage PdfDocumentController::renderPagePoppler(const QString &path, int pageIndex, int dpi) {
    if (g_popplerDisabledForTests.load(std::memory_order_acquire)) {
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
    if (!proc.waitForFinished(8000) || proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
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
    if (!state || state->closed.load(std::memory_order_acquire)) {
        return {};
    }
    const int clampedZoom = qBound(50, zoomPercent, 300);

    QString pathSnapshot;
    int revSnapshot = 0;
    QString cacheKey;
    QImage img;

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

#ifdef ALKEMIO_HAS_QT_PDF
        if (state->pdfDoc && state->pdfDoc->status() == QPdfDocument::Status::Ready &&
            pageIndex < state->pdfDoc->pageCount()) {
            const QSizeF ptSize = state->pdfDoc->pagePointSize(pageIndex);
            const double scale = (150.0 / 72.0) * (static_cast<double>(clampedZoom) / 100.0);
            const QSize pxSize(qMax(1, static_cast<int>(ptSize.width() * scale)),
                               qMax(1, static_cast<int>(ptSize.height() * scale)));
            img = state->pdfDoc->render(pageIndex, pxSize);
        }
#endif
    }

    // Run Poppler subprocess WITHOUT holding `state->mutex`, so concurrent UI/close operations never block.
    if (img.isNull() && !state->closed.load(std::memory_order_acquire)) {
        const int dpi = static_cast<int>(144.0 * (static_cast<double>(clampedZoom) / 100.0));
        img = renderPagePoppler(pathSnapshot, pageIndex, dpi);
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
    m_statusToast = QStringLiteral("Saved PDF");
    emit statusToastChanged();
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
