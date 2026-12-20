#include "bridge/MediaImageProvider.h"

#include <QImageReader>
#include <QMetaObject>
#include <QUrl>

namespace alkemio::bridge {

namespace {

class MediaImageResponse final : public QQuickImageResponse {
public:
    MediaImageResponse(QPointer<AlkemioBackend> backend,
                       const QString &encodedId,
                       const QSize &requestedSize)
        : m_requestedSize(requestedSize) {
        if (!backend) {
            m_error = QStringLiteral("Media service unavailable");
            QMetaObject::invokeMethod(this, &MediaImageResponse::finished, Qt::QueuedConnection);
            return;
        }
        const QString mxcUri = QUrl::fromPercentEncoding(encodedId.toUtf8());
        QPointer<MediaImageResponse> self(this);
        backend->fetchMediaPath(mxcUri, [self](BackendResult<QString> result) {
            if (!self) {
                return;
            }
            if (!result.isOk() || result.value->isEmpty()) {
                self->m_error = QStringLiteral("Couldn't load this image");
                emit self->finished();
                return;
            }
            QImageReader reader(*result.value);
            reader.setAutoTransform(true);
            if (self->m_requestedSize.isValid()) {
                reader.setScaledSize(self->m_requestedSize);
            }
            QImage img = reader.read();
            if (img.isNull()) {
                self->m_error = QStringLiteral("Couldn't load this image");
            } else {
                self->m_image = std::move(img);
            }
            emit self->finished();
        });
    }

    QQuickTextureFactory *textureFactory() const override {
        if (m_image.isNull()) {
            return nullptr;
        }
        return QQuickTextureFactory::textureFactoryForImage(m_image);
    }

    QString errorString() const override { return m_error; }

private:
    QSize m_requestedSize;
    QImage m_image;
    QString m_error;
};

} // namespace

MediaImageProvider::MediaImageProvider(AlkemioBackend *backend) : m_backend(backend) {}

QQuickImageResponse *MediaImageProvider::requestImageResponse(const QString &id,
                                                              const QSize &requestedSize) {
    return new MediaImageResponse(m_backend, id, requestedSize);
}

} // namespace alkemio::bridge
