#pragma once

#include "bridge/AlkemioBackend.h"

#include <QPointer>
#include <QQuickAsyncImageProvider>

namespace alkemio::bridge {

/// Asynchronous QML image provider (`image://alkemio-media/<percent-encoded-mxc>`) backed by
/// the Rust core's authenticated LRU disk media cache.
class MediaImageProvider final : public QQuickAsyncImageProvider {
public:
    explicit MediaImageProvider(AlkemioBackend *backend);

    QQuickImageResponse *requestImageResponse(const QString &id,
                                              const QSize &requestedSize) override;

private:
    QPointer<AlkemioBackend> m_backend;
};

} // namespace alkemio::bridge
