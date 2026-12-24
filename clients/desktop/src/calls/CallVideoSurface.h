#pragma once

#include <QImage>
#include <QMutex>
#include <QObject>
#include <QPointer>
#include <QSize>
#include <QString>
#include <QVideoFrame>
#include <QVideoSink>

#include <cstddef>
#include <cstdint>
#include <unordered_map>

namespace alkemio::calls {

/// Thread-safe Qt Multimedia video frame hub routing live Rust LiveKit frames
/// (camera tracks and screen-share tracks) into QML `VideoOutput` sinks at 30fps+.
///
/// Key invariants:
/// - `pushRgbaFrame` / `pushI420Frame` are safe to invoke from ANY background
///   Rust/LiveKit/capture thread; frames are delivered onto the sink's owning
///   GUI thread via `Qt::QueuedConnection` with latest-frame coalescing so slow
///   renders never accumulate latency or OOM.
/// - Invalid dimensions, integer overflows, or oversized frames (> 32 MiB) are
///   rejected safely without crashing or mutating sink state.
/// - `clearStream` / `clearAll` immediately flush sinks with an empty frame and
///   emit `activeStreamsChanged()` so `CallStage.qml` falls back cleanly to the
///   Clarity avatar or sharing status card.
class CallVideoHub : public QObject {
    Q_OBJECT

public:
    explicit CallVideoHub(QObject *parent = nullptr);
    ~CallVideoHub() override;

    static constexpr int kMaxFrameDimension = 7680; // 8K width ceiling (matches alkemio-calls)
    static constexpr std::uint64_t kMaxFramePixels = 7680ull * 4320ull; // 8K 16:9 pixel ceiling
    static constexpr std::size_t kMaxFrameBytes = static_cast<std::size_t>(kMaxFramePixels * 4ull);

    static QString makeStreamKey(const QString &participantId, bool isScreenShare);

    /// Attach a QML `VideoOutput.videoSink` to receive frames for `(participantId, isScreenShare)`.
    /// Passing a null sink detaches the stream.
    Q_INVOKABLE void attachSink(const QString &participantId, bool isScreenShare, QVideoSink *sink);

    /// Detach a previously registered sink (only clears if `sink` matches the currently attached sink).
    Q_INVOKABLE void detachSink(const QString &participantId, bool isScreenShare, QVideoSink *sink);

    /// True when at least one valid frame has been pushed for this stream and not yet cleared.
    Q_INVOKABLE bool hasActiveFrame(const QString &participantId, bool isScreenShare) const;

    /// Last frame resolution received for this stream (empty QSize if none).
    Q_INVOKABLE QSize streamResolution(const QString &participantId, bool isScreenShare) const;

    /// Total valid frames accepted for this stream (for diagnostics and automated tests).
    Q_INVOKABLE quint64 streamFrameCount(const QString &participantId, bool isScreenShare) const;

    /// Returns a CPU QImage snapshot of the latest active frame (used by the software-renderer
    /// fallback image provider when QQuickWindow runs without GPU RHI).
    QImage latestFrameImage(const QString &participantId, bool isScreenShare) const;

    /// Push a tightly packed or strided RGBA8888 / BGRA8888 frame from any thread.
    /// Returns true if accepted and queued for presentation.
    bool pushRgbaFrame(const QString &participantId,
                       bool isScreenShare,
                       int width,
                       int height,
                       int strideBytes,
                       const std::uint8_t *pixels,
                       std::size_t byteLength,
                       bool isBgra = false);

    /// Push a planar YUV 4:2:0 (I420) frame from any thread (zero CPU RGB conversion —
    /// Qt 6 RHI decodes `Format_YUV420P` on the GPU). Validates explicit plane byte lengths
    /// so truncated or malformed buffers are rejected safely.
    bool pushI420Frame(const QString &participantId,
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
                       std::size_t vByteLength);

    /// Clear a single participant track (e.g., camera turned off or screen share stopped).
    Q_INVOKABLE void clearStream(const QString &participantId, bool isScreenShare);

    /// Clear every stream (e.g., call ended or user signed out).
    Q_INVOKABLE void clearAll();

signals:
    void activeStreamsChanged();

private:
    struct StreamState {
        QPointer<QVideoSink> sink;
        QVideoFrame latestFrame;
        QSize resolution;
        quint64 frameCount = 0;
        bool active = false;
        bool deliveryPending = false;
    };

    bool enqueueFrame(const QString &key, QVideoFrame frame, QSize resolution);
    void deliverPendingOnGuiThread(const QString &key);

    mutable QMutex m_mutex;
    std::unordered_map<std::string, StreamState> m_streams;
};

} // namespace alkemio::calls
