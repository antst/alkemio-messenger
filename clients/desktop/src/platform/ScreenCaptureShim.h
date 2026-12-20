#pragma once

#include "bridge/BackendTypes.h"

#include <QObject>
#include <QString>
#include <QTimer>
#include <QVector>

#include <cstddef>
#include <cstdint>
#include <functional>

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
///   (`CreateSession` -> `SelectSources` -> `Start` -> `OpenPipeWireRemote`)
///   returning a PipeWire remote file descriptor + stream node ID.
/// - Linux X11: display enumeration via `QGuiApplication::screens()` and
///   throttled RGBA8888 frame capture at `screen_share_target_fps(...)`.
/// - Windows 11 (`#ifdef Q_OS_WIN`): display + top-level window enumeration
///   (`QGuiApplication::screens()` + Win32 `EnumWindows`) with DXGI/WGC capture hook.
class ScreenCaptureShim : public QObject {
    Q_OBJECT

public:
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
                                                           bool isWindows);

    /// Enumerate live OS displays (and capturable windows on Windows).
    QVector<alkemio::bridge::ScreenShareSourceDto> enumerateSources() const;

    /// Start Linux Wayland/Flatpak XDG Desktop Portal ScreenCast session.
    /// Emits `portalStreamReady(...)` on success, `portalCancelled()` on cancel,
    /// or `captureFailed(...)` on error.
    void startPortalCapture(bool showCursor, bool includeSystemAudio);

    /// Start direct X11/Windows display frame capture at `targetFps` (clamped 5..60).
    bool startDisplayCapture(const QString &sourceId, int targetFps, FrameCallback onFrame);

    /// Stop any active portal session or direct capture timer and release resources.
    void stopCapture();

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

    bool m_capturing = false;
    QString m_activeSourceId;
    QTimer m_captureTimer;
    FrameCallback m_frameCallback;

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
