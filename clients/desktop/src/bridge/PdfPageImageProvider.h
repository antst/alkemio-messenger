#pragma once

#include <QHash>
#include <QMutex>
#include <QPointer>
#include <QQuickImageProvider>

namespace alkemio::bridge {

class PdfDocumentController;

/// Thread-safe `image://alkemio-pdf/<docId>/<pageIndex>/<zoomPct>/<revision>` provider
/// serving natively rendered PDF page images to `PdfDocumentWindow.qml`.
class PdfPageImageProvider final : public QQuickImageProvider {
public:
    PdfPageImageProvider();

    QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize) override;

    static void registerController(const QString &docId, PdfDocumentController *controller);
    static void unregisterController(const QString &docId, PdfDocumentController *controller);

private:
    static QMutex s_mutex;
    static QHash<QString, QPointer<PdfDocumentController>> s_controllers;
};

} // namespace alkemio::bridge
