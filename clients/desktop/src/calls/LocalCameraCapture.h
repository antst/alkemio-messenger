#pragma once

#include <QCamera>
#include <QMediaCaptureSession>
#include <QObject>
#include <QString>
#include <QThreadPool>
#include <QVideoFrame>
#include <QVideoSink>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>

namespace alkemio::calls {

/// Qt Multimedia local webcam capture pumping RGBA8888 frames (clamped <= 1920x1080,
/// even dimensions for I420) off the GUI thread to a caller callback (feeding both
/// local `CallVideoHub` preview and Rust `alkemio-calls` WebRTC camera publisher).
class LocalCameraCapture : public QObject {
    Q_OBJECT

public:
    static constexpr int kMaxCameraWidth = 1920;
    static constexpr int kMaxCameraHeight = 1080;

    using FrameCallback = std::function<void(int width,
                                             int height,
                                             int strideBytes,
                                             const std::uint8_t *rgbaPixels,
                                             std::size_t byteLength)>;

    explicit LocalCameraCapture(QObject *parent = nullptr);
    ~LocalCameraCapture() override;

    /// Start capturing from `deviceId` (Base64 device ID from `MediaDeviceManager`,
    /// or empty for OS default camera). Returns false cleanly if no camera exists.
    bool start(const QString &deviceId, FrameCallback onFrame);

    /// Switch active camera device if currently running.
    bool switchDevice(const QString &deviceId);

    /// Stop capture and release hardware camera immediately.
    void stop();
    /// Block briefly until any in-flight conversion worker completes (used on teardown).
    void waitForWorkers(int timeoutMs = 1500) { m_convertPool.waitForDone(timeoutMs); }

    bool isActive() const { return m_active; }

private slots:
    void onVideoFrameChanged(const QVideoFrame &frame);

private:
    bool m_active = false;
    QString m_deviceId;
    FrameCallback m_frameCallback;
    std::unique_ptr<QCamera> m_camera;
    QMediaCaptureSession m_session;
    QVideoSink m_sink;
    QThreadPool m_convertPool;
    std::atomic<bool> m_convertBusy{false};
    std::atomic<quint64> m_gen{0};
};

} // namespace alkemio::calls
