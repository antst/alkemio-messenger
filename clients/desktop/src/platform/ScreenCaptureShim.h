#pragma once

#include "bridge/BackendTypes.h"

#include <QImage>
#include <QObject>
#include <QSize>
#include <QString>
#include <QThreadPool>
#include <QTimer>
#include <QVector>

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <functional>
#include <memory>

#if defined(Q_OS_LINUX)
#include <QDBusObjectPath>
#include <QDBusVariant>
#endif

namespace alkemio::platform {

struct ScreenCaptureCapabilities {
    bool usesSystemPickerPortal = false;
    bool canEnumerateDisplays = false;
    bool canEnumerateWindows = false;
    bool supportsSystemAudio = false;
    QString backendLabel;
};

/// Cross-platform screen capture shim:
/// - Linux Wayland / Flatpak: `org.freedesktop.portal.ScreenCast` D-Bus flow
///   (`CreateSession` -> `SelectSources` -> `Start` -> `OpenPipeWireRemote`) with
///   race-free deterministic request path subscription BEFORE every portal call
///   and `AvailableSourceTypes` masking.
/// - Linux X11: display enumeration via `QGuiApplication::screens()` and
///   worker-offloaded RGBA8888 conversion + 4K downscaling at `screen_share_target_fps(...)`.
/// - Windows 11 (`#ifdef Q_OS_WIN`): display + top-level window enumeration
///   (`QGuiApplication::screens()` + Win32 `EnumWindows`) with DXGI/WGC capture hook.
class ScreenCaptureShim : public QObject {
    Q_OBJECT

public:
    /// Soft cap for local screen-share capture frames (4K 16:9, even dimensions for I420).
    static constexpr int kMaxShareWidth = 3840;
    static constexpr int kMaxShareHeight = 2160;

    using FrameCallback = std::function<void(int width,
                                             int height,
                                             int strideBytes,
                                             const std::uint8_t *rgbaPixels,
                                             std::size_t byteLength)>;

    explicit ScreenCaptureShim(QObject *parent = nullptr);
    ~ScreenCaptureShim() override;

    ScreenCaptureCapabilities capabilities() const;
    static ScreenCaptureCapabilities detectCapabilitiesFor(const QString &platformName,
                                                           bool hasWaylandDisplayEnv,
                                                           bool insideFlatpak,
                                                           bool isWindows,
                                                           bool pipeWireSupported = hasPipeWireSupport());

    /// Deterministic XDG Desktop Portal request path builder:
    /// `/org/freedesktop/portal/desktop/request/<sanitized_sender>/<handle_token>`
    /// (strips leading `:`, replaces `.` with `_`).
    static QString buildPortalRequestPath(const QString &dbusUniqueName, const QString &handleToken);

    /// Computes a clamped, aspect-preserving, even-dimension target size <= `kMaxShareWidth x kMaxShareHeight`
    /// so multi-monitor captures never exceed `alkemio-calls` frame limits.
    static QSize computeClampedCaptureSize(int width, int height);

    /// Enumerate live OS displays (and capturable windows on Windows).
    QVector<alkemio::bridge::ScreenShareSourceDto> enumerateSources() const;

    /// Start Linux Wayland/Flatpak XDG Desktop Portal ScreenCast session.
    /// Emits `portalStreamReady(...)` on success, `portalCancelled()` on cancel,
    /// or `captureFailed(...)` on error.
    void startPortalCapture(bool showCursor, bool includeSystemAudio);

    /// True when this build has native PipeWire (`libpipewire-0.3`) video stream support
    /// for consuming Linux Wayland/Flatpak XDG ScreenCast Portal fds.
    static bool hasPipeWireSupport();

    /// Start consuming frames from a PipeWire remote fd + node ID returned by `portalStreamReady`.
    /// Returns false cleanly if `libpipewire-0.3` is not compiled in or connection fails.
    bool startPipeWireCapture(int pipeWireFd, quint32 nodeId, int targetFps, FrameCallback onFrame);

    /// Start direct X11/Windows display frame capture at `targetFps` (clamped 5..60).
    bool startDisplayCapture(const QString &sourceId, int targetFps, FrameCallback onFrame);

    /// Stop any active portal session or direct capture timer and release resources.
    void stopCapture();
    /// Block briefly until any in-flight conversion worker completes (used on teardown).
    void waitForWorkers(int timeoutMs = 1500) { m_convertPool.waitForDone(timeoutMs); }

    bool isCapturing() const { return m_capturing; }
    int pipeWireFd() const { return m_pipeWireFd; }
    quint32 pipeWireNodeId() const { return m_pipeWireNodeId; }

signals:
    void portalStreamReady(int pipeWireFd, quint32 pipeWireNodeId, const QString &sourceLabel);
    void portalCancelled();
    void captureFailed(const QString &userMessage);
    void captureStopped();

private slots:
    void captureNextDisplayFrame();
#if defined(Q_OS_LINUX)
    void onCreateSessionResponse(quint32 response, const QVariantMap &results);
    void onSelectSourcesResponse(quint32 response, const QVariantMap &results);
    void onStartResponse(quint32 response, const QVariantMap &results);
#endif

private:
    void closePortalSession();
    void closePipeWireFd();
    void stopPipeWireStream();

    struct PipeWireState;
    std::unique_ptr<PipeWireState> m_pwState;

    bool m_capturing = false;
    QString m_activeSourceId;
    QTimer m_captureTimer;
    FrameCallback m_frameCallback;
    QThreadPool m_convertPool;
    std::atomic<bool> m_convertBusy{false};
    std::atomic<quint64> m_captureGen{0};

    int m_pipeWireFd = -1;
    quint32 m_pipeWireNodeId = 0;

#if defined(Q_OS_LINUX)
    QString m_portalSessionPath;
    QString m_pendingRequestPath;
    bool m_pendingShowCursor = true;
    bool m_pendingIncludeAudio = false;
    quint64 m_portalGeneration = 0;
#endif
};

} // namespace alkemio::platform
