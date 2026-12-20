#include "platform/ScreenCaptureShim.h"

#include <QFile>
#include <QGuiApplication>
#include <QImage>
#include <QPixmap>
#include <QScreen>
#include <QUuid>

#if defined(Q_OS_LINUX)
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusMessage>
#include <QDBusReply>
#include <QDBusUnixFileDescriptor>
#include <unistd.h>
#endif

#if defined(Q_OS_WIN)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#endif

namespace alkemio::platform {

namespace {
constexpr int kMinCaptureFps = 5;
constexpr int kMaxCaptureFps = 60;

#if defined(Q_OS_LINUX)
constexpr const char *kPortalService = "org.freedesktop.portal.Desktop";
constexpr const char *kPortalPath = "/org/freedesktop/portal/desktop";
constexpr const char *kScreenCastIface = "org.freedesktop.portal.ScreenCast";
constexpr const char *kRequestIface = "org.freedesktop.portal.Request";
constexpr const char *kSessionIface = "org.freedesktop.portal.Session";

QString makePortalToken(const QString &prefix) {
    QString token = QUuid::createUuid().toString(QUuid::Id128);
    return prefix + QLatin1Char('_') + token.left(16);
}
#endif
} // namespace

ScreenCaptureShim::ScreenCaptureShim(QObject *parent) : QObject(parent) {
    m_captureTimer.setTimerType(Qt::PreciseTimer);
    connect(&m_captureTimer, &QTimer::timeout, this, &ScreenCaptureShim::captureNextDisplayFrame);
}

ScreenCaptureShim::~ScreenCaptureShim() {
    stopCapture();
}

ScreenCaptureCapabilities ScreenCaptureShim::detectCapabilitiesFor(const QString &platformName,
                                                                   bool hasWaylandDisplayEnv,
                                                                   bool insideFlatpak,
                                                                   bool isWindows) {
    ScreenCaptureCapabilities caps;
    if (isWindows) {
        caps.usesSystemPickerPortal = false;
        caps.canEnumerateDisplays = true;
        caps.canEnumerateWindows = true;
        caps.supportsSystemAudio = true;
        caps.backendLabel = QStringLiteral("Windows Graphics Capture");
        return caps;
    }

    const QString lower = platformName.toLower();
    const bool isWayland = lower.startsWith(QLatin1String("wayland")) || hasWaylandDisplayEnv;
    if (isWayland || insideFlatpak) {
        caps.usesSystemPickerPortal = true;
        caps.canEnumerateDisplays = false;
        caps.canEnumerateWindows = false;
        caps.supportsSystemAudio = true;
        caps.backendLabel = QStringLiteral("PipeWire ScreenCast Portal");
        return caps;
    }

    caps.usesSystemPickerPortal = false;
    caps.canEnumerateDisplays = true;
    caps.canEnumerateWindows = false;
    caps.supportsSystemAudio = false;
    caps.backendLabel = QStringLiteral("X11 Display Capture");
    return caps;
}

ScreenCaptureCapabilities ScreenCaptureShim::capabilities() const {
#if defined(Q_OS_WIN)
    return detectCapabilitiesFor(QGuiApplication::platformName(), false, false, true);
#else
    const bool hasWaylandEnv = !qEnvironmentVariableIsEmpty("WAYLAND_DISPLAY");
    const bool insideFlatpak = QFile::exists(QStringLiteral("/.flatpak-info"));
    return detectCapabilitiesFor(QGuiApplication::platformName(), hasWaylandEnv, insideFlatpak, false);
#endif
}

QVector<alkemio::bridge::ScreenShareSourceDto> ScreenCaptureShim::enumerateSources() const {
    QVector<alkemio::bridge::ScreenShareSourceDto> sources;
    const auto screens = QGuiApplication::screens();
    const QScreen *primary = QGuiApplication::primaryScreen();
    int idx = 0;
    for (QScreen *screen : screens) {
        if (!screen) {
            continue;
        }
        const QSize logical = screen->size();
        const qreal dpr = screen->devicePixelRatio();
        const int physW = qMax(1, static_cast<int>(logical.width() * dpr));
        const int physH = qMax(1, static_cast<int>(logical.height() * dpr));
        const bool isPrimary = (screen == primary) || (idx == 0 && !primary);
        const QString displayName = screen->name().trimmed().isEmpty()
            ? QStringLiteral("Display %1").arg(idx + 1)
            : screen->name().trimmed();

        alkemio::bridge::ScreenShareSourceDto dto;
        dto.id = QStringLiteral("display:%1:%2").arg(idx).arg(displayName);
        dto.kind = QStringLiteral("screen");
        dto.title = isPrimary
            ? QStringLiteral("Primary Display (%1 \u00D7 %2)").arg(physW).arg(physH)
            : QStringLiteral("%1 (%2 \u00D7 %3)").arg(displayName).arg(physW).arg(physH);
        dto.subtitle = isPrimary ? QStringLiteral("Entire primary screen") : QStringLiteral("Entire display");
        dto.width = physW;
        dto.height = physH;
        dto.isPrimary = isPrimary;
        sources.append(std::move(dto));
        ++idx;
    }

#if defined(Q_OS_WIN)
    struct EnumCtx {
        QVector<alkemio::bridge::ScreenShareSourceDto> *out = nullptr;
    } ctx{&sources};
    EnumWindows(
        [](HWND hwnd, LPARAM lparam) -> BOOL {
            auto *enumCtx = reinterpret_cast<EnumCtx *>(lparam);
            if (!IsWindowVisible(hwnd) || IsIconic(hwnd)) {
                return TRUE;
            }
            const LONG exStyle = GetWindowLongW(hwnd, GWL_EXSTYLE);
            if (exStyle & WS_EX_TOOLWINDOW) {
                return TRUE;
            }
            wchar_t titleBuf[256] = {};
            const int len = GetWindowTextW(hwnd, titleBuf, 255);
            if (len <= 0) {
                return TRUE;
            }
            RECT rect{};
            if (!GetWindowRect(hwnd, &rect)) {
                return TRUE;
            }
            const int w = rect.right - rect.left;
            const int h = rect.bottom - rect.top;
            if (w < 120 || h < 80) {
                return TRUE;
            }
            alkemio::bridge::ScreenShareSourceDto winDto;
            winDto.id = QStringLiteral("window:0x%1").arg(reinterpret_cast<quintptr>(hwnd), 0, 16);
            winDto.kind = QStringLiteral("window");
            winDto.title = QString::fromWCharArray(titleBuf, len).trimmed();
            winDto.subtitle = QStringLiteral("Application window (%1 \u00D7 %2)").arg(w).arg(h);
            winDto.width = w;
            winDto.height = h;
            winDto.isPrimary = false;
            enumCtx->out->append(std::move(winDto));
            return TRUE;
        },
        reinterpret_cast<LPARAM>(&ctx));
#endif

    return sources;
}

void ScreenCaptureShim::startPortalCapture(bool showCursor, bool includeSystemAudio) {
#if defined(Q_OS_LINUX)
    stopCapture();
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected()) {
        emit captureFailed(QStringLiteral("Screen sharing requires an active desktop session."));
        return;
    }

    m_pendingShowCursor = showCursor;
    m_pendingIncludeAudio = includeSystemAudio;
    ++m_portalGeneration;

    QDBusInterface portal(
        QString::fromLatin1(kPortalService),
        QString::fromLatin1(kPortalPath),
        QString::fromLatin1(kScreenCastIface),
        bus);
    if (!portal.isValid()) {
        emit captureFailed(QStringLiteral("Desktop screen sharing service is unavailable on this system."));
        return;
    }

    const QString handleToken = makePortalToken(QStringLiteral("alkemio_req"));
    const QString sessionToken = makePortalToken(QStringLiteral("alkemio_sess"));
    QVariantMap options;
    options.insert(QStringLiteral("handle_token"), handleToken);
    options.insert(QStringLiteral("session_handle_token"), sessionToken);

    QDBusReply<QDBusObjectPath> reply = portal.call(QStringLiteral("CreateSession"), options);
    if (!reply.isValid()) {
        emit captureFailed(QStringLiteral("Could not open the system screen picker."));
        return;
    }

    m_pendingRequestPath = reply.value().path();
    m_capturing = true;
    bus.connect(
        QString::fromLatin1(kPortalService),
        m_pendingRequestPath,
        QString::fromLatin1(kRequestIface),
        QStringLiteral("Response"),
        this,
        SLOT(onCreateSessionResponse(quint32, QVariantMap)));
#else
    Q_UNUSED(showCursor);
    Q_UNUSED(includeSystemAudio);
    emit captureFailed(QStringLiteral("System screen picker portal is only used on Linux."));
#endif
}

#if defined(Q_OS_LINUX)
void ScreenCaptureShim::onCreateSessionResponse(quint32 response, const QVariantMap &results) {
    auto bus = QDBusConnection::sessionBus();
    if (!m_pendingRequestPath.isEmpty()) {
        bus.disconnect(QString::fromLatin1(kPortalService), m_pendingRequestPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onCreateSessionResponse(quint32, QVariantMap)));
        m_pendingRequestPath.clear();
    }

    if (response == 1) {
        m_capturing = false;
        emit portalCancelled();
        return;
    }
    if (response != 0) {
        m_capturing = false;
        emit captureFailed(QStringLiteral("Could not initialize screen sharing session."));
        return;
    }

    m_portalSessionPath = results.value(QStringLiteral("session_handle")).toString();
    if (m_portalSessionPath.isEmpty()) {
        m_capturing = false;
        emit captureFailed(QStringLiteral("System screen sharing returned an empty session handle."));
        return;
    }

    QDBusInterface portal(
        QString::fromLatin1(kPortalService),
        QString::fromLatin1(kPortalPath),
        QString::fromLatin1(kScreenCastIface),
        bus);

    QVariantMap options;
    options.insert(QStringLiteral("handle_token"), makePortalToken(QStringLiteral("alkemio_sel")));
    options.insert(QStringLiteral("types"), static_cast<quint32>(1u | 2u)); // Monitor | Window
    options.insert(QStringLiteral("multiple"), false);
    options.insert(QStringLiteral("cursor_mode"), static_cast<quint32>(m_pendingShowCursor ? 2u : 1u));
    options.insert(QStringLiteral("persist_mode"), static_cast<quint32>(0u));

    QDBusReply<QDBusObjectPath> reply = portal.call(
        QStringLiteral("SelectSources"),
        QVariant::fromValue(QDBusObjectPath(m_portalSessionPath)),
        options);
    if (!reply.isValid()) {
        stopCapture();
        emit captureFailed(QStringLiteral("Could not request screen sources from the system picker."));
        return;
    }

    m_pendingRequestPath = reply.value().path();
    bus.connect(
        QString::fromLatin1(kPortalService),
        m_pendingRequestPath,
        QString::fromLatin1(kRequestIface),
        QStringLiteral("Response"),
        this,
        SLOT(onSelectSourcesResponse(quint32, QVariantMap)));
}

void ScreenCaptureShim::onSelectSourcesResponse(quint32 response, const QVariantMap &results) {
    Q_UNUSED(results);
    auto bus = QDBusConnection::sessionBus();
    if (!m_pendingRequestPath.isEmpty()) {
        bus.disconnect(QString::fromLatin1(kPortalService), m_pendingRequestPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onSelectSourcesResponse(quint32, QVariantMap)));
        m_pendingRequestPath.clear();
    }

    if (response == 1) {
        stopCapture();
        emit portalCancelled();
        return;
    }
    if (response != 0) {
        stopCapture();
        emit captureFailed(QStringLiteral("Screen source selection failed."));
        return;
    }

    QDBusInterface portal(
        QString::fromLatin1(kPortalService),
        QString::fromLatin1(kPortalPath),
        QString::fromLatin1(kScreenCastIface),
        bus);

    QVariantMap options;
    options.insert(QStringLiteral("handle_token"), makePortalToken(QStringLiteral("alkemio_start")));
    QDBusReply<QDBusObjectPath> reply = portal.call(
        QStringLiteral("Start"),
        QVariant::fromValue(QDBusObjectPath(m_portalSessionPath)),
        QString(),
        options);
    if (!reply.isValid()) {
        stopCapture();
        emit captureFailed(QStringLiteral("Could not start system screen sharing."));
        return;
    }

    m_pendingRequestPath = reply.value().path();
    bus.connect(
        QString::fromLatin1(kPortalService),
        m_pendingRequestPath,
        QString::fromLatin1(kRequestIface),
        QStringLiteral("Response"),
        this,
        SLOT(onStartResponse(quint32, QVariantMap)));
}

void ScreenCaptureShim::onStartResponse(quint32 response, const QVariantMap &results) {
    auto bus = QDBusConnection::sessionBus();
    if (!m_pendingRequestPath.isEmpty()) {
        bus.disconnect(QString::fromLatin1(kPortalService), m_pendingRequestPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onStartResponse(quint32, QVariantMap)));
        m_pendingRequestPath.clear();
    }

    if (response == 1) {
        stopCapture();
        emit portalCancelled();
        return;
    }
    if (response != 0) {
        stopCapture();
        emit captureFailed(QStringLiteral("Screen sharing permission was denied."));
        return;
    }

    // Parse D-Bus `streams`: a(ua{sv}) -> extract first PipeWire node_id and label.
    quint32 nodeId = 0;
    QString streamLabel = QStringLiteral("Shared screen");
    const QVariant streamsVar = results.value(QStringLiteral("streams"));
    if (streamsVar.canConvert<QDBusArgument>()) {
        const auto arg = streamsVar.value<QDBusArgument>();
        arg.beginArray();
        if (!arg.atEnd()) {
            arg.beginStructure();
            QVariantMap props;
            arg >> nodeId >> props;
            arg.endStructure();
            if (props.contains(QStringLiteral("size"))) {
                streamLabel = QStringLiteral("Shared screen (PipeWire #%1)").arg(nodeId);
            }
        }
        arg.endArray();
    }

    if (nodeId == 0) {
        stopCapture();
        emit captureFailed(QStringLiteral("No screen stream was selected."));
        return;
    }

    QDBusInterface portal(
        QString::fromLatin1(kPortalService),
        QString::fromLatin1(kPortalPath),
        QString::fromLatin1(kScreenCastIface),
        bus);
    QDBusReply<QDBusUnixFileDescriptor> fdReply = portal.call(
        QStringLiteral("OpenPipeWireRemote"),
        QVariant::fromValue(QDBusObjectPath(m_portalSessionPath)),
        QVariantMap{});
    if (!fdReply.isValid() || !fdReply.value().isValid()) {
        stopCapture();
        emit captureFailed(QStringLiteral("Could not open screen video stream."));
        return;
    }

    closePipeWireFd();
    m_pipeWireFd = ::dup(fdReply.value().fileDescriptor());
    if (m_pipeWireFd < 0) {
        stopCapture();
        emit captureFailed(QStringLiteral("Could not retain screen video stream handle."));
        return;
    }
    m_pipeWireNodeId = nodeId;
    m_capturing = true;
    emit portalStreamReady(m_pipeWireFd, m_pipeWireNodeId, streamLabel);
}
#endif

bool ScreenCaptureShim::startDisplayCapture(const QString &sourceId, int targetFps, FrameCallback onFrame) {
    stopCapture();
    if (!onFrame) {
        return false;
    }
    const auto screens = QGuiApplication::screens();
    if (screens.isEmpty()) {
        emit captureFailed(QStringLiteral("No displays are available to share."));
        return false;
    }

    m_activeSourceId = sourceId;
    m_frameCallback = std::move(onFrame);
    m_capturing = true;

    const int fps = qBound(kMinCaptureFps, targetFps, kMaxCaptureFps);
    const int intervalMs = qMax(16, 1000 / fps);
    m_captureTimer.start(intervalMs);
    captureNextDisplayFrame();
    return true;
}

void ScreenCaptureShim::captureNextDisplayFrame() {
    if (!m_capturing || !m_frameCallback) {
        return;
    }
    const auto screens = QGuiApplication::screens();
    if (screens.isEmpty()) {
        return;
    }

    QScreen *target = QGuiApplication::primaryScreen();
    if (m_activeSourceId.startsWith(QLatin1String("display:"))) {
        const QStringList parts = m_activeSourceId.split(QLatin1Char(':'));
        if (parts.size() >= 2) {
            bool ok = false;
            const int idx = parts.at(1).toInt(&ok);
            if (ok && idx >= 0 && idx < screens.size()) {
                target = screens.at(idx);
            }
        }
    }
    if (!target) {
        target = screens.first();
    }

    const QPixmap pixmap = target->grabWindow(0);
    if (pixmap.isNull()) {
        return;
    }
    QImage rgba = pixmap.toImage().convertToFormat(QImage::Format_RGBA8888);
    if (rgba.isNull() || rgba.width() <= 0 || rgba.height() <= 0) {
        return;
    }
    m_frameCallback(rgba.width(),
                    rgba.height(),
                    static_cast<int>(rgba.bytesPerLine()),
                    rgba.constBits(),
                    static_cast<std::size_t>(rgba.sizeInBytes()));
}

void ScreenCaptureShim::stopCapture() {
    const bool wasCapturing = m_capturing;
    m_captureTimer.stop();
    m_frameCallback = nullptr;
    m_activeSourceId.clear();
    closePortalSession();
    closePipeWireFd();
    m_pipeWireNodeId = 0;
    m_capturing = false;
    if (wasCapturing) {
        emit captureStopped();
    }
}

void ScreenCaptureShim::closePortalSession() {
#if defined(Q_OS_LINUX)
    auto bus = QDBusConnection::sessionBus();
    if (!m_pendingRequestPath.isEmpty()) {
        bus.disconnect(QString::fromLatin1(kPortalService), m_pendingRequestPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onCreateSessionResponse(quint32, QVariantMap)));
        bus.disconnect(QString::fromLatin1(kPortalService), m_pendingRequestPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onSelectSourcesResponse(quint32, QVariantMap)));
        bus.disconnect(QString::fromLatin1(kPortalService), m_pendingRequestPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onStartResponse(quint32, QVariantMap)));
        m_pendingRequestPath.clear();
    }
    if (!m_portalSessionPath.isEmpty()) {
        QDBusInterface session(
            QString::fromLatin1(kPortalService),
            m_portalSessionPath,
            QString::fromLatin1(kSessionIface),
            bus);
        if (session.isValid()) {
            session.asyncCall(QStringLiteral("Close"));
        }
        m_portalSessionPath.clear();
    }
#endif
}

void ScreenCaptureShim::closePipeWireFd() {
#if defined(Q_OS_LINUX)
    if (m_pipeWireFd >= 0) {
        ::close(m_pipeWireFd);
        m_pipeWireFd = -1;
    }
#endif
}

} // namespace alkemio::platform
