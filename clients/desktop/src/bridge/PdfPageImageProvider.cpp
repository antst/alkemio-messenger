#include "bridge/PdfPageImageProvider.h"
#include "bridge/PdfDocumentController.h"

#include <QMutexLocker>

namespace alkemio::bridge {

QMutex PdfPageImageProvider::s_mutex;
QHash<QString, std::shared_ptr<PdfRenderState>> PdfPageImageProvider::s_states;

PdfPageImageProvider::PdfPageImageProvider()
    : QQuickImageProvider(QQuickImageProvider::Image) {}

void PdfPageImageProvider::registerState(const QString &docId,
                                         const std::shared_ptr<PdfRenderState> &state) {
    if (docId.isEmpty() || !state) {
        return;
    }
    QMutexLocker locker(&s_mutex);
    s_states.insert(docId, state);
}

void PdfPageImageProvider::unregisterState(const QString &docId,
                                           const std::shared_ptr<PdfRenderState> &state) {
    if (docId.isEmpty()) {
        return;
    }
    QMutexLocker locker(&s_mutex);
    if (s_states.value(docId) == state) {
        s_states.remove(docId);
    }
}

QImage PdfPageImageProvider::requestImage(const QString &id, QSize *size, const QSize &requestedSize) {
    Q_UNUSED(requestedSize);
    // Expected format: "<docId>/<pageIndex>/<zoomPct>/<revision>"
    const QStringList parts = id.split(QLatin1Char('/'));
    if (parts.size() < 3) {
        return {};
    }
    const QString docId = parts.at(0);
    const int pageIndex = parts.at(1).toInt();
    const int zoomPct = parts.at(2).toInt();

    std::shared_ptr<PdfRenderState> state;
    {
        QMutexLocker locker(&s_mutex);
        state = s_states.value(docId);
    }
    if (!state) {
        return {};
    }
    const QImage img = PdfDocumentController::renderPageFromState(state, pageIndex, zoomPct);
    if (size) {
        *size = img.size();
    }
    return img;
}

} // namespace alkemio::bridge
