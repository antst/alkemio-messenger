#include "bridge/PdfDocumentController.h"
#include "bridge/PdfPageImageProvider.h"
#include "bridge/RustCoreHelpers.h"
#include "bridge/UserFacingError.h"
#include "bridge/WopiOriginPolicy.h"

#include <QColor>
#include <QFile>
#include <QFileInfo>
#include <QFont>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMutexLocker>
#include <QPainter>
#include <QProcess>
#include <QRegularExpression>
#include <QSaveFile>
#include <QUrl>

namespace alkemio::bridge {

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
      m_openExternalUrlFn(std::move(openExternalUrlFn)) {
#ifdef ALKEMIO_HAS_QT_PDF
    m_pdfDoc = new QPdfDocument(this);
#endif
    connect(m_discussion, &DocumentDiscussionController::changed, this, &PdfDocumentController::discussionChanged);
    PdfPageImageProvider::registerController(m_documentId, this);
}

PdfDocumentController::~PdfDocumentController() {
    closeSession();
    PdfPageImageProvider::unregisterController(m_documentId, this);
}

QString PdfDocumentController::sizeLabel() const {
    if (m_sizeBytes == 0) {
        return {};
    }
    return RustCoreHelpers::formatFileSizeLabel(m_sizeBytes);
}

bool PdfDocumentController::hasWebUrl() const {
    return WopiOriginPolicy::isValidEditorUrl(QUrl(m_webUrl));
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
    m_backend->fetchDocumentPdfJson(
        m_documentId, [self, gen](BackendResult<QString> res) {
            if (!self || self->m_closed || gen != self->m_loadGen) {
                return;
            }
            self->m_loading = false;
            emit self->loadingChanged();

            if (!res.isOk() || !res.value) {
                self->m_errorText = res.error ? UserFacingError::message(*res.error)
                                              : QStringLiteral("Couldn't open this PDF.");
                emit self->errorChanged();
                return;
            }
            const QJsonDocument doc = QJsonDocument::fromJson(res.value->toUtf8());
            if (!doc.isObject()) {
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

            QString loadErr;
            if (!self->loadLocalPdfDocument(localPath, &loadErr)) {
                self->m_errorText = loadErr.isEmpty()
                                        ? QStringLiteral("Couldn't open this PDF.")
                                        : loadErr;
                emit self->errorChanged();
                emit self->documentChanged();
                return;
            }

            if (!self->m_errorText.isEmpty()) {
                self->m_errorText.clear();
                emit self->errorChanged();
            }
            self->m_localPath = localPath;
            self->m_currentPage = 1;
            ++self->m_renderRevision;
            emit self->documentChanged();
            emit self->viewChanged();
        });
}

bool PdfDocumentController::loadLocalPdfDocument(const QString &path, QString *errOut) {
    if (path.isEmpty() || !QFileInfo::exists(path)) {
        if (errOut) {
            *errOut = QStringLiteral("Couldn't open this PDF.");
        }
        return false;
    }
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        if (errOut) {
            *errOut = QStringLiteral("Couldn't open this PDF.");
        }
        return false;
    }
    const QByteArray header = f.read(16);
    if (!header.startsWith("%PDF-")) {
        if (errOut) {
            *errOut = QStringLiteral("Couldn't open this PDF.");
        }
        return false;
    }
    f.close();

    QMutexLocker locker(&m_renderMutex);
    m_pageCache.clear();
#ifdef ALKEMIO_HAS_QT_PDF
    if (m_pdfDoc) {
        const auto status = m_pdfDoc->load(path);
        if (status != QPdfDocument::Error::None || m_pdfDoc->pageCount() <= 0) {
            if (errOut) {
                *errOut = QStringLiteral("Couldn't open this PDF.");
            }
            return false;
        }
        m_pageCount = m_pdfDoc->pageCount();
        return true;
    }
#endif
    const int pages = probePageCountPoppler(path);
    if (pages > 0) {
        m_pageCount = pages;
        return true;
    }
    // Lightweight fallback page count parse (`/Type /Page` entries) if pdfinfo is absent
    if (f.open(QIODevice::ReadOnly)) {
        const QByteArray all = f.readAll();
        const QRegularExpression re(QStringLiteral("/Type\\s*/Page\\b"));
        int count = 0;
        auto it = re.globalMatch(QString::fromLatin1(all));
        while (it.hasNext()) {
            it.next();
            ++count;
        }
        m_pageCount = qMax(1, count);
        return true;
    }
    m_pageCount = 1;
    return true;
}

int PdfDocumentController::probePageCountPoppler(const QString &path) const {
    QProcess proc;
    proc.start(QStringLiteral("pdfinfo"), {path});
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

QImage PdfDocumentController::renderPagePoppler(const QString &path, int pageIndex, int dpi) const {
    const int page1 = pageIndex + 1;
    QProcess proc;
    proc.start(QStringLiteral("pdftoppm"),
               {QStringLiteral("-png"),
                QStringLiteral("-r"), QString::number(qBound(72, dpi, 300)),
                QStringLiteral("-f"), QString::number(page1),
                QStringLiteral("-l"), QString::number(page1),
                QStringLiteral("-singlefile"),
                path});
    if (!proc.waitForFinished(8000) || proc.exitStatus() != QProcess::NormalExit || proc.exitCode() != 0) {
        return {};
    }
    QImage img;
    img.loadFromData(proc.readAllStandardOutput(), "PNG");
    return img;
}

QImage PdfDocumentController::renderFallbackPageImage(int pageIndex, int widthPx, int heightPx) const {
    QImage img(widthPx, heightPx, QImage::Format_ARGB32_Premultiplied);
    img.fill(Qt::white);
    QPainter p(&img);
    p.setRenderHint(QPainter::Antialiasing, true);
    p.fillRect(QRect(48, 48, widthPx - 96, 6), QColor(QStringLiteral("#0B7285")));
    QFont titleFont(QStringLiteral("Sans"), 18, QFont::DemiBold);
    p.setFont(titleFont);
    p.setPen(QColor(QStringLiteral("#1A1D21")));
    p.drawText(QRect(48, 76, widthPx - 96, 48), Qt::AlignLeft | Qt::TextWordWrap, m_title);
    QFont bodyFont(QStringLiteral("Sans"), 12);
    p.setFont(bodyFont);
    p.setPen(QColor(QStringLiteral("#5C6670")));
    p.drawText(QRect(48, 136, widthPx - 96, 40),
               Qt::AlignLeft,
               QStringLiteral("Page %1 of %2").arg(pageIndex + 1).arg(qMax(1, m_pageCount)));
    p.end();
    return img;
}

QImage PdfDocumentController::renderPageImage(int pageIndex, int zoomPercent) {
    QMutexLocker locker(&m_renderMutex);
    if (m_closed || pageIndex < 0 || pageIndex >= m_pageCount || m_localPath.isEmpty()) {
        return {};
    }
    const int clampedZoom = qBound(50, zoomPercent, 300);
    const QString cacheKey = QStringLiteral("%1:%2:%3").arg(m_renderRevision).arg(pageIndex).arg(clampedZoom);
    if (m_pageCache.contains(cacheKey)) {
        return m_pageCache.value(cacheKey);
    }

    QImage img;
#ifdef ALKEMIO_HAS_QT_PDF
    if (m_pdfDoc && m_pdfDoc->status() == QPdfDocument::Status::Ready &&
        pageIndex < m_pdfDoc->pageCount()) {
        const QSizeF ptSize = m_pdfDoc->pagePointSize(pageIndex);
        const double scale = (150.0 / 72.0) * (static_cast<double>(clampedZoom) / 100.0);
        const QSize pxSize(qMax(1, static_cast<int>(ptSize.width() * scale)),
                           qMax(1, static_cast<int>(ptSize.height() * scale)));
        img = m_pdfDoc->render(pageIndex, pxSize);
    }
#endif
    if (img.isNull()) {
        const int dpi = static_cast<int>(144.0 * (static_cast<double>(clampedZoom) / 100.0));
        img = renderPagePoppler(m_localPath, pageIndex, dpi);
    }
    if (img.isNull()) {
        const int w = static_cast<int>(760.0 * (static_cast<double>(clampedZoom) / 100.0));
        const int h = static_cast<int>(w * 1.414);
        img = renderFallbackPageImage(pageIndex, w, h);
    }
    if (!img.isNull()) {
        if (m_pageCache.size() > 24) {
            m_pageCache.clear();
        }
        m_pageCache.insert(cacheKey, img);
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
    if (m_localPath.isEmpty() || !QFileInfo::exists(m_localPath)) {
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
    if (!m_openExternalUrlFn || !hasWebUrl()) {
        return;
    }
    m_openExternalUrlFn(m_webUrl);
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
    if (m_discussion) {
        m_discussion->close();
    }
    QMutexLocker locker(&m_renderMutex);
    m_pageCache.clear();
#ifdef ALKEMIO_HAS_QT_PDF
    if (m_pdfDoc) {
        m_pdfDoc->close();
    }
#endif
}

} // namespace alkemio::bridge
