#pragma once

#include <QHash>
#include <QMutex>
#include <QQuickImageProvider>
#include <memory>

namespace alkemio::bridge {

struct PdfRenderState;

/// Thread-safe `image://alkemio-pdf/<docId>/<pageIndex>/<zoomPct>/<revision>` provider
/// serving natively rendered PDF page images to `PdfDocumentWindow.qml`.
/// Holds only `std::shared_ptr<PdfRenderState>` (never a raw controller pointer), so worker
/// threads can never dereference a destroyed controller or lock a destroyed mutex.
class PdfPageImageProvider final : public QQuickImageProvider {
public:
    PdfPageImageProvider();

    QImage requestImage(const QString &id, QSize *size, const QSize &requestedSize) override;

    static void registerState(const QString &docId, const std::shared_ptr<PdfRenderState> &state);
    static void unregisterState(const QString &docId, const std::shared_ptr<PdfRenderState> &state);

private:
    static QMutex s_mutex;
    static QHash<QString, std::shared_ptr<PdfRenderState>> s_states;
};

} // namespace alkemio::bridge
