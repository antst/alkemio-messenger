#include "calls/LocalCameraCapture.h"

#include <QCameraDevice>
#include <QImage>
#include <QMediaDevices>

#include <algorithm>
#include <cmath>

namespace alkemio::calls {

namespace {
QCameraDevice resolveCameraDevice(const QString &base64Id) {
    const auto cameras = QMediaDevices::videoInputs();
    if (!base64Id.isEmpty()) {
        const QByteArray raw = QByteArray::fromBase64(base64Id.toUtf8());
        for (const QCameraDevice &cam : cameras) {
            if (cam.id() == raw) {
                return cam;
            }
        }
    }
    const QCameraDevice def = QMediaDevices::defaultVideoInput();
    if (!def.isNull()) {
        return def;
    }
    return cameras.isEmpty() ? QCameraDevice{} : cameras.first();
}

QSize clampCameraSize(int w, int h) {
    if (w <= 0 || h <= 0) {
        return {};
    }
    double scale = 1.0;
    if (w > LocalCameraCapture::kMaxCameraWidth) {
        scale = std::min(scale, static_cast<double>(LocalCameraCapture::kMaxCameraWidth) / static_cast<double>(w));
    }
    if (h > LocalCameraCapture::kMaxCameraHeight) {
        scale = std::min(scale, static_cast<double>(LocalCameraCapture::kMaxCameraHeight) / static_cast<double>(h));
    }
    int outW = std::max(2, static_cast<int>(std::floor(static_cast<double>(w) * scale)) & ~1);
    int outH = std::max(2, static_cast<int>(std::floor(static_cast<double>(h) * scale)) & ~1);
    return QSize(outW, outH);
}
} // namespace

LocalCameraCapture::LocalCameraCapture(QObject *parent) : QObject(parent) {
    m_convertPool.setMaxThreadCount(1);
    m_session.setVideoSink(&m_sink);
    connect(&m_sink, &QVideoSink::videoFrameChanged, this, &LocalCameraCapture::onVideoFrameChanged);
}

LocalCameraCapture::~LocalCameraCapture() {
    stop();
    m_convertPool.waitForDone(1000);
}

bool LocalCameraCapture::start(const QString &deviceId, FrameCallback onFrame) {
    stop();
    if (!onFrame) {
        return false;
    }
    const QCameraDevice device = resolveCameraDevice(deviceId);
    if (device.isNull()) {
        return false;
    }

    m_deviceId = deviceId;
    m_frameCallback = std::move(onFrame);
    m_camera = std::make_unique<QCamera>(device);
    m_session.setCamera(m_camera.get());
    m_active = true;
    ++m_gen;
    m_camera->start();
    return true;
}

bool LocalCameraCapture::switchDevice(const QString &deviceId) {
    if (!m_active || !m_frameCallback) {
        m_deviceId = deviceId;
        return false;
    }
    auto cb = m_frameCallback;
    return start(deviceId, std::move(cb));
}

void LocalCameraCapture::stop() {
    ++m_gen;
    m_active = false;
    if (m_camera) {
        m_camera->stop();
        m_session.setCamera(nullptr);
        m_camera.reset();
    }
    m_frameCallback = nullptr;
}

void LocalCameraCapture::onVideoFrameChanged(const QVideoFrame &frame) {
    if (!m_active || !m_frameCallback || !frame.isValid()) {
        return;
    }
    bool expected = false;
    if (!m_convertBusy.compare_exchange_strong(expected, true)) {
        return;
    }
    QVideoFrame copy = frame;
    const quint64 gen = m_gen.load();
    FrameCallback cb = m_frameCallback;

    m_convertPool.start([this, copy = std::move(copy), gen, cb = std::move(cb)]() mutable {
        struct BusyReset {
            std::atomic<bool> &flag;
            ~BusyReset() { flag.store(false); }
        } reset{m_convertBusy};

        if (m_gen.load() != gen) {
            return;
        }
        QImage img = copy.toImage();
        if (img.isNull() || img.width() < 2 || img.height() < 2) {
            return;
        }
        const QSize target = clampCameraSize(img.width(), img.height());
        if (!target.isValid()) {
            return;
        }
        QImage scaled = (img.size() == target)
            ? std::move(img)
            : img.scaled(target, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        QImage rgba = (scaled.format() == QImage::Format_RGBA8888)
            ? std::move(scaled)
            : scaled.convertToFormat(QImage::Format_RGBA8888);
        if (rgba.isNull() || m_gen.load() != gen) {
            return;
        }
        cb(rgba.width(),
           rgba.height(),
           static_cast<int>(rgba.bytesPerLine()),
           rgba.constBits(),
           static_cast<std::size_t>(rgba.sizeInBytes()));
    });
}

} // namespace alkemio::calls
