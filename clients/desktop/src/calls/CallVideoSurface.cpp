#include "calls/CallVideoSurface.h"

#include <QMetaObject>
#include <QVideoFrameFormat>

#include <algorithm>
#include <cstring>
#include <limits>

namespace alkemio::calls {

CallVideoHub::CallVideoHub(QObject *parent) : QObject(parent) {}

CallVideoHub::~CallVideoHub() {
    clearAll();
}

QString CallVideoHub::makeStreamKey(const QString &participantId, bool isScreenShare) {
    return (isScreenShare ? QStringLiteral("screen:") : QStringLiteral("camera:")) + participantId.trimmed();
}

void CallVideoHub::attachSink(const QString &participantId, bool isScreenShare, QVideoSink *sink) {
    if (participantId.trimmed().isEmpty()) {
        return;
    }
    const QString key = makeStreamKey(participantId, isScreenShare);
    const std::string keyUtf8 = key.toStdString();

    QVideoFrame cachedFrame;
    QPointer<QVideoSink> targetSink(sink);
    {
        QMutexLocker locker(&m_mutex);
        auto &state = m_streams[keyUtf8];
        state.sink = targetSink;
        if (state.active && state.latestFrame.isValid()) {
            cachedFrame = state.latestFrame;
        }
    }

    if (targetSink && cachedFrame.isValid()) {
        targetSink->setVideoFrame(cachedFrame);
    }
}

void CallVideoHub::detachSink(const QString &participantId, bool isScreenShare, QVideoSink *sink) {
    if (participantId.trimmed().isEmpty()) {
        return;
    }
    const std::string keyUtf8 = makeStreamKey(participantId, isScreenShare).toStdString();
    QMutexLocker locker(&m_mutex);
    auto it = m_streams.find(keyUtf8);
    if (it == m_streams.end()) {
        return;
    }
    if (!sink || it->second.sink == sink) {
        it->second.sink.clear();
    }
}

bool CallVideoHub::hasActiveFrame(const QString &participantId, bool isScreenShare) const {
    if (participantId.trimmed().isEmpty()) {
        return false;
    }
    const std::string keyUtf8 = makeStreamKey(participantId, isScreenShare).toStdString();
    QMutexLocker locker(&m_mutex);
    const auto it = m_streams.find(keyUtf8);
    return it != m_streams.end() && it->second.active;
}

QSize CallVideoHub::streamResolution(const QString &participantId, bool isScreenShare) const {
    if (participantId.trimmed().isEmpty()) {
        return {};
    }
    const std::string keyUtf8 = makeStreamKey(participantId, isScreenShare).toStdString();
    QMutexLocker locker(&m_mutex);
    const auto it = m_streams.find(keyUtf8);
    return (it != m_streams.end() && it->second.active) ? it->second.resolution : QSize{};
}

quint64 CallVideoHub::streamFrameCount(const QString &participantId, bool isScreenShare) const {
    if (participantId.trimmed().isEmpty()) {
        return 0;
    }
    const std::string keyUtf8 = makeStreamKey(participantId, isScreenShare).toStdString();
    QMutexLocker locker(&m_mutex);
    const auto it = m_streams.find(keyUtf8);
    return it != m_streams.end() ? it->second.frameCount : 0;
}

QImage CallVideoHub::latestFrameImage(const QString &participantId, bool isScreenShare) const {
    if (participantId.trimmed().isEmpty()) {
        return {};
    }
    const std::string keyUtf8 = makeStreamKey(participantId, isScreenShare).toStdString();
    QVideoFrame frame;
    {
        QMutexLocker locker(&m_mutex);
        const auto it = m_streams.find(keyUtf8);
        if (it == m_streams.end() || !it->second.active || !it->second.latestFrame.isValid()) {
            return {};
        }
        frame = it->second.latestFrame;
    }
    return frame.toImage();
}

bool CallVideoHub::pushRgbaFrame(const QString &participantId,
                                 bool isScreenShare,
                                 int width,
                                 int height,
                                 int strideBytes,
                                 const std::uint8_t *pixels,
                                 std::size_t byteLength,
                                 bool isBgra) {
    if (participantId.trimmed().isEmpty() || !pixels || width <= 0 || height <= 0 ||
        width > kMaxFrameDimension || height > kMaxFrameDimension) {
        return false;
    }
    const std::uint64_t pixelCount = static_cast<std::uint64_t>(width) * static_cast<std::uint64_t>(height);
    if (pixelCount > kMaxFramePixels) {
        return false;
    }
    const std::size_t minRowBytes = static_cast<std::size_t>(width) * 4u;
    const std::size_t srcStride = strideBytes > 0 ? static_cast<std::size_t>(strideBytes) : minRowBytes;
    if (srcStride < minRowBytes || srcStride > kMaxFrameBytes) {
        return false;
    }
    // Verify buffer size covers all rows without overflow.
    const std::size_t requiredBytes = (static_cast<std::size_t>(height - 1) * srcStride) + minRowBytes;
    if (byteLength < requiredBytes || requiredBytes > kMaxFrameBytes) {
        return false;
    }

    const auto pixelFormat = isBgra ? QVideoFrameFormat::Format_BGRA8888 : QVideoFrameFormat::Format_RGBA8888;
    const QVideoFrameFormat format(QSize(width, height), pixelFormat);
    QVideoFrame frame(format);
    if (!frame.isValid() || !frame.map(QVideoFrame::WriteOnly)) {
        return false;
    }

    std::uint8_t *dst = frame.bits(0);
    const int dstStride = frame.bytesPerLine(0);
    if (!dst || dstStride < static_cast<int>(minRowBytes)) {
        frame.unmap();
        return false;
    }

    if (static_cast<std::size_t>(dstStride) == srcStride && srcStride == minRowBytes) {
        std::memcpy(dst, pixels, minRowBytes * static_cast<std::size_t>(height));
    } else {
        for (int y = 0; y < height; ++y) {
            std::memcpy(dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride),
                        pixels + static_cast<std::size_t>(y) * srcStride,
                        minRowBytes);
        }
    }
    frame.unmap();

    return enqueueFrame(makeStreamKey(participantId, isScreenShare), std::move(frame), QSize(width, height));
}

bool CallVideoHub::pushI420Frame(const QString &participantId,
                                 bool isScreenShare,
                                 int width,
                                 int height,
                                 const std::uint8_t *yPlane,
                                 int yStride,
                                 std::size_t yByteLength,
                                 const std::uint8_t *uPlane,
                                 int uStride,
                                 std::size_t uByteLength,
                                 const std::uint8_t *vPlane,
                                 int vStride,
                                 std::size_t vByteLength) {
    if (participantId.trimmed().isEmpty() || !yPlane || !uPlane || !vPlane ||
        width <= 0 || height <= 0 || width > kMaxFrameDimension || height > kMaxFrameDimension) {
        return false;
    }
    const std::uint64_t pixelCount = static_cast<std::uint64_t>(width) * static_cast<std::uint64_t>(height);
    if (pixelCount > kMaxFramePixels) {
        return false;
    }
    // YUV420P requires even dimensions or ceiling-halved chroma planes.
    const int chromaW = (width + 1) / 2;
    const int chromaH = (height + 1) / 2;
    if (yStride < width || uStride < chromaW || vStride < chromaW ||
        static_cast<std::size_t>(yStride) > kMaxFrameBytes ||
        static_cast<std::size_t>(uStride) > kMaxFrameBytes ||
        static_cast<std::size_t>(vStride) > kMaxFrameBytes) {
        return false;
    }
    const std::size_t reqY = static_cast<std::size_t>(height - 1) * static_cast<std::size_t>(yStride) + static_cast<std::size_t>(width);
    const std::size_t reqU = static_cast<std::size_t>(chromaH - 1) * static_cast<std::size_t>(uStride) + static_cast<std::size_t>(chromaW);
    const std::size_t reqV = static_cast<std::size_t>(chromaH - 1) * static_cast<std::size_t>(vStride) + static_cast<std::size_t>(chromaW);
    if (yByteLength < reqY || uByteLength < reqU || vByteLength < reqV) {
        return false;
    }
    const std::size_t totalBytes = reqY + reqU + reqV;
    if (totalBytes > kMaxFrameBytes) {
        return false;
    }

    const QVideoFrameFormat format(QSize(width, height), QVideoFrameFormat::Format_YUV420P);
    QVideoFrame frame(format);
    if (!frame.isValid() || !frame.map(QVideoFrame::WriteOnly)) {
        return false;
    }

    auto copyPlane = [](std::uint8_t *dst, int dstStride, const std::uint8_t *src, int srcStride, int rowBytes, int rows) {
        if (!dst || dstStride < rowBytes) {
            return false;
        }
        for (int y = 0; y < rows; ++y) {
            std::memcpy(dst + static_cast<std::size_t>(y) * static_cast<std::size_t>(dstStride),
                        src + static_cast<std::size_t>(y) * static_cast<std::size_t>(srcStride),
                        static_cast<std::size_t>(rowBytes));
        }
        return true;
    };

    const bool ok =
        copyPlane(frame.bits(0), frame.bytesPerLine(0), yPlane, yStride, width, height) &&
        copyPlane(frame.bits(1), frame.bytesPerLine(1), uPlane, uStride, chromaW, chromaH) &&
        copyPlane(frame.bits(2), frame.bytesPerLine(2), vPlane, vStride, chromaW, chromaH);
    frame.unmap();
    if (!ok) {
        return false;
    }

    return enqueueFrame(makeStreamKey(participantId, isScreenShare), std::move(frame), QSize(width, height));
}

bool CallVideoHub::enqueueFrame(const QString &key, QVideoFrame frame, QSize resolution) {
    const std::string keyUtf8 = key.toStdString();
    bool becameActive = false;
    bool shouldSchedule = false;
    {
        QMutexLocker locker(&m_mutex);
        auto &state = m_streams[keyUtf8];
        becameActive = !state.active;
        state.active = true;
        state.resolution = resolution;
        state.frameCount += 1;
        state.latestFrame = std::move(frame);
        if (!state.deliveryPending) {
            state.deliveryPending = true;
            shouldSchedule = true;
        }
    }

    if (shouldSchedule || becameActive) {
        QPointer<CallVideoHub> self(this);
        QMetaObject::invokeMethod(
            this,
            [self, key, becameActive]() {
                if (!self) {
                    return;
                }
                self->deliverPendingOnGuiThread(key);
                if (becameActive) {
                    emit self->activeStreamsChanged();
                }
            },
            Qt::QueuedConnection);
    }
    return true;
}

void CallVideoHub::deliverPendingOnGuiThread(const QString &key) {
    const std::string keyUtf8 = key.toStdString();
    QPointer<QVideoSink> sink;
    QVideoFrame frame;
    {
        QMutexLocker locker(&m_mutex);
        auto it = m_streams.find(keyUtf8);
        if (it == m_streams.end()) {
            return;
        }
        it->second.deliveryPending = false;
        sink = it->second.sink;
        frame = it->second.active ? it->second.latestFrame : QVideoFrame{};
    }
    if (sink) {
        sink->setVideoFrame(frame);
    }
}

void CallVideoHub::clearStream(const QString &participantId, bool isScreenShare) {
    if (participantId.trimmed().isEmpty()) {
        return;
    }
    const QString key = makeStreamKey(participantId, isScreenShare);
    const std::string keyUtf8 = key.toStdString();
    bool wasActive = false;
    QPointer<QVideoSink> sink;
    {
        QMutexLocker locker(&m_mutex);
        auto it = m_streams.find(keyUtf8);
        if (it == m_streams.end()) {
            return;
        }
        wasActive = it->second.active;
        it->second.active = false;
        it->second.latestFrame = QVideoFrame{};
        it->second.resolution = QSize{};
        it->second.deliveryPending = false;
        sink = it->second.sink;
    }

    QPointer<CallVideoHub> self(this);
    QMetaObject::invokeMethod(
        this,
        [self, sink, wasActive]() {
            if (sink) {
                sink->setVideoFrame(QVideoFrame{});
            }
            if (self && wasActive) {
                emit self->activeStreamsChanged();
            }
        },
        Qt::QueuedConnection);
}

void CallVideoHub::clearAll() {
    QVector<QPointer<QVideoSink>> sinks;
    bool hadActive = false;
    {
        QMutexLocker locker(&m_mutex);
        for (auto &[_, state] : m_streams) {
            if (state.active) {
                hadActive = true;
            }
            state.active = false;
            state.latestFrame = QVideoFrame{};
            state.resolution = QSize{};
            state.deliveryPending = false;
            if (state.sink) {
                sinks.append(state.sink);
            }
        }
    }

    QPointer<CallVideoHub> self(this);
    QMetaObject::invokeMethod(
        this,
        [self, sinks = std::move(sinks), hadActive]() {
            for (const auto &sink : sinks) {
                if (sink) {
                    sink->setVideoFrame(QVideoFrame{});
                }
            }
            if (self && hadActive) {
                emit self->activeStreamsChanged();
            }
        },
        Qt::QueuedConnection);
}

} // namespace alkemio::calls
