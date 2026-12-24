#include "bridge/PdfPageImageProvider.h"
#include "bridge/PdfDocumentController.h"

#include <QMutexLocker>

namespace alkemio::bridge {

QMutex PdfPageImageProvider::s_mutex;
QHash<QString, QPointer<PdfDocumentController>> PdfPageImageProvider::s_controllers;

PdfPageImageProvider::PdfPageImageProvider()
    : QQuickImageProvider(QQuickImageProvider::Image) {}

void PdfPageImageProvider::registerController(const QString &docId, PdfDocumentController *controller) {
    if (docId.isEmpty() || !controller) {
        return;
    }
    QMutexLocker locker(&s_mutex);
    s_controllers.insert(docId, controller);
}

void PdfPageImageProvider::unregisterController(const QString &docId, PdfDocumentController *controller) {
    if (docId.isEmpty()) {
        return;
    }
    QMutexLocker locker(&s_mutex);
    if (s_controllers.value(docId) == controller) {
        s_controllers.remove(docId);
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

    QPointer<PdfDocumentController> ctrl;
    {
        QMutexLocker locker(&s_mutex);
        ctrl = s_controllers.value(docId);
    }
    if (!ctrl) {
        return {};
    }
    const QImage img = ctrl->renderPageImage(pageIndex, zoomPct);
    if (size) {
        *size = img.size();
    }
    return img;
}

} // namespace alkemio::bridge
