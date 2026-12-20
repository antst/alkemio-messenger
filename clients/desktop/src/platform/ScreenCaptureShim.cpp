#include "platform/ScreenCaptureShim.h"

#include <QFile>
#include <QGuiApplication>
#include <QImage>
#include <QPixmap>
#include <QScreen>
#include <QUuid>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <mutex>

#if defined(Q_OS_LINUX)
#include <QDBusArgument>
#include <QDBusConnection>
#include <QDBusInterface>
#include <QDBusMessage>
#include <QDBusReply>
#include <QDBusUnixFileDescriptor>
#include <unistd.h>
#endif

#if defined(ALKEMIO_HAS_PIPEWIRE)
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wpedantic"
#pragma GCC diagnostic ignored "-Wunused-parameter"
#endif
#include <pipewire/pipewire.h>
#include <spa/param/video/format-utils.h>
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif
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
constexpr const char *kPropsIface = "org.freedesktop.DBus.Properties";

QString makePortalToken(const QString &prefix) {
    QString token = QUuid::createUuid().toString(QUuid::Id128);
    return prefix + QLatin1Char('_') + token.left(16);
}

quint32 queryAvailableSourceTypes(QDBusConnection &bus) {
    QDBusInterface props(
        QString::fromLatin1(kPortalService),
        QString::fromLatin1(kPortalPath),
        QString::fromLatin1(kPropsIface),
        bus);
    if (!props.isValid()) {
        return 1u | 2u;
    }
    QDBusReply<QDBusVariant> reply = props.call(
        QStringLiteral("Get"),
        QString::fromLatin1(kScreenCastIface),
        QStringLiteral("AvailableSourceTypes"));
    if (!reply.isValid()) {
        return 1u | 2u;
    }
    const quint32 available = reply.value().variant().toUInt();
    if (available == 0) {
        return 1u;
    }
    const quint32 masked = (1u | 2u) & available;
    return masked != 0 ? masked : available;
}
#endif
} // namespace

struct ScreenCaptureShim::PipeWireState {
#if defined(ALKEMIO_HAS_PIPEWIRE)
    pw_thread_loop *loop = nullptr;
    pw_context *context = nullptr;
    pw_core *core = nullptr;
    pw_stream *stream = nullptr;
    spa_hook streamListener{};
    spa_video_info_raw videoInfo{};
    bool hasVideoFormat = false;
    std::atomic<bool> stopping{false};
    ScreenCaptureShim::FrameCallback callback;
#endif
};

bool ScreenCaptureShim::hasPipeWireSupport() {
#if defined(ALKEMIO_HAS_PIPEWIRE)
    return true;
#else
    return false;
#endif
}

ScreenCaptureShim::ScreenCaptureShim(QObject *parent) : QObject(parent) {
    m_convertPool.setMaxThreadCount(1);
    m_captureTimer.setTimerType(Qt::PreciseTimer);
    connect(&m_captureTimer, &QTimer::timeout, this, &ScreenCaptureShim::captureNextDisplayFrame);
}

ScreenCaptureShim::~ScreenCaptureShim() {
    stopCapture();
    m_convertPool.waitForDone(1500);
}

QString ScreenCaptureShim::buildPortalRequestPath(const QString &dbusUniqueName, const QString &handleToken) {
    QString sender = dbusUniqueName.trimmed();
    if (sender.startsWith(QLatin1Char(':'))) {
        sender.remove(0, 1);
    }
    sender.replace(QLatin1Char('.'), QLatin1Char('_'));
    return QStringLiteral("/org/freedesktop/portal/desktop/request/%1/%2").arg(sender, handleToken);
}

QSize ScreenCaptureShim::computeClampedCaptureSize(int width, int height) {
    if (width <= 0 || height <= 0) {
        return {};
    }
    double scale = 1.0;
    if (width > kMaxShareWidth) {
        scale = std::min(scale, static_cast<double>(kMaxShareWidth) / static_cast<double>(width));
    }
    if (height > kMaxShareHeight) {
        scale = std::min(scale, static_cast<double>(kMaxShareHeight) / static_cast<double>(height));
    }
    int outW = std::max(2, static_cast<int>(std::floor(static_cast<double>(width) * scale)));
    int outH = std::max(2, static_cast<int>(std::floor(static_cast<double>(height) * scale)));
    // Keep even dimensions for I420 4:2:0 chroma alignment.
    outW &= ~1;
    outH &= ~1;
    return QSize(std::max(2, outW), std::max(2, outH));
}

ScreenCaptureCapabilities ScreenCaptureShim::detectCapabilitiesFor(const QString &platformName,
                                                                   bool hasWaylandDisplayEnv,
                                                                   bool insideFlatpak,
                                                                   bool isWindows,
                                                                   bool pipeWireSupported) {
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
        caps.usesSystemPickerPortal = pipeWireSupported;
        caps.canEnumerateDisplays = false;
        caps.canEnumerateWindows = false;
        caps.supportsSystemAudio = pipeWireSupported;
        caps.backendLabel = pipeWireSupported
            ? QStringLiteral("PipeWire ScreenCast Portal")
            : QStringLiteral("Wayland (PipeWire unavailable)");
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
    if (!hasPipeWireSupport()) {
        emit captureFailed(QStringLiteral("Screen sharing on Wayland requires PipeWire support."));
        return;
    }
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
    const QString expectedPath = buildPortalRequestPath(bus.baseService(), handleToken);

    // Subscribe BEFORE invoking CreateSession to eliminate any Response signal race.
    m_pendingRequestPath = expectedPath;
    m_capturing = true;
    bus.connect(
        QString::fromLatin1(kPortalService),
        expectedPath,
        QString::fromLatin1(kRequestIface),
        QStringLiteral("Response"),
        this,
        SLOT(onCreateSessionResponse(quint32, QVariantMap)));

    QVariantMap options;
    options.insert(QStringLiteral("handle_token"), handleToken);
    options.insert(QStringLiteral("session_handle_token"), sessionToken);

    QDBusReply<QDBusObjectPath> reply = portal.call(QStringLiteral("CreateSession"), options);
    if (!reply.isValid()) {
        stopCapture();
        emit captureFailed(QStringLiteral("Could not open the system screen picker."));
        return;
    }

    const QString actualPath = reply.value().path();
    if (!actualPath.isEmpty() && actualPath != expectedPath) {
        bus.disconnect(QString::fromLatin1(kPortalService), expectedPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onCreateSessionResponse(quint32, QVariantMap)));
        m_pendingRequestPath = actualPath;
        bus.connect(QString::fromLatin1(kPortalService), actualPath,
                    QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                    this, SLOT(onCreateSessionResponse(quint32, QVariantMap)));
    }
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

    const QString handleToken = makePortalToken(QStringLiteral("alkemio_sel"));
    const QString expectedPath = buildPortalRequestPath(bus.baseService(), handleToken);
    m_pendingRequestPath = expectedPath;
    bus.connect(
        QString::fromLatin1(kPortalService),
        expectedPath,
        QString::fromLatin1(kRequestIface),
        QStringLiteral("Response"),
        this,
        SLOT(onSelectSourcesResponse(quint32, QVariantMap)));

    const quint32 sourceTypes = queryAvailableSourceTypes(bus);
    QVariantMap options;
    options.insert(QStringLiteral("handle_token"), handleToken);
    options.insert(QStringLiteral("types"), sourceTypes);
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

    const QString actualPath = reply.value().path();
    if (!actualPath.isEmpty() && actualPath != expectedPath) {
        bus.disconnect(QString::fromLatin1(kPortalService), expectedPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onSelectSourcesResponse(quint32, QVariantMap)));
        m_pendingRequestPath = actualPath;
        bus.connect(QString::fromLatin1(kPortalService), actualPath,
                    QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                    this, SLOT(onSelectSourcesResponse(quint32, QVariantMap)));
    }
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

    const QString handleToken = makePortalToken(QStringLiteral("alkemio_start"));
    const QString expectedPath = buildPortalRequestPath(bus.baseService(), handleToken);
    m_pendingRequestPath = expectedPath;
    bus.connect(
        QString::fromLatin1(kPortalService),
        expectedPath,
        QString::fromLatin1(kRequestIface),
        QStringLiteral("Response"),
        this,
        SLOT(onStartResponse(quint32, QVariantMap)));

    QVariantMap options;
    options.insert(QStringLiteral("handle_token"), handleToken);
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

    const QString actualPath = reply.value().path();
    if (!actualPath.isEmpty() && actualPath != expectedPath) {
        bus.disconnect(QString::fromLatin1(kPortalService), expectedPath,
                       QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                       this, SLOT(onStartResponse(quint32, QVariantMap)));
        m_pendingRequestPath = actualPath;
        bus.connect(QString::fromLatin1(kPortalService), actualPath,
                    QString::fromLatin1(kRequestIface), QStringLiteral("Response"),
                    this, SLOT(onStartResponse(quint32, QVariantMap)));
    }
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

bool ScreenCaptureShim::startPipeWireCapture(int pipeWireFd,
                                             quint32 nodeId,
                                             int targetFps,
                                             FrameCallback onFrame) {
#if defined(ALKEMIO_HAS_PIPEWIRE)
    stopPipeWireStream();
    if (pipeWireFd < 0 || nodeId == 0 || !onFrame) {
        return false;
    }

    static std::once_flag s_pwInitOnce;
    std::call_once(s_pwInitOnce, []() { pw_init(nullptr, nullptr); });

    const int dupFd = ::dup(pipeWireFd);
    if (dupFd < 0) {
        return false;
    }

    auto state = std::make_unique<PipeWireState>();
    state->callback = std::move(onFrame);
    state->loop = pw_thread_loop_new("alkemio-pw-capture", nullptr);
    if (!state->loop) {
        ::close(dupFd);
        return false;
    }

    pw_thread_loop_lock(state->loop);
    state->context = pw_context_new(pw_thread_loop_get_loop(state->loop), nullptr, 0);
    if (!state->context) {
        pw_thread_loop_unlock(state->loop);
        ::close(dupFd);
        pw_thread_loop_destroy(state->loop);
        return false;
    }

    // `pw_context_connect_fd` takes ownership of `dupFd`.
    state->core = pw_context_connect_fd(state->context, dupFd, nullptr, 0);
    if (!state->core) {
        pw_thread_loop_unlock(state->loop);
        pw_context_destroy(state->context);
        pw_thread_loop_destroy(state->loop);
        return false;
    }

    pw_properties *props = pw_properties_new(
        PW_KEY_MEDIA_TYPE, "Video",
        PW_KEY_MEDIA_CATEGORY, "Capture",
        PW_KEY_MEDIA_ROLE, "Screen",
        nullptr);
    state->stream = pw_stream_new(state->core, "alkemio-screen-share", props);
    if (!state->stream) {
        pw_thread_loop_unlock(state->loop);
        pw_core_disconnect(state->core);
        pw_context_destroy(state->context);
        pw_thread_loop_destroy(state->loop);
        return false;
    }

    static const pw_stream_events kStreamEvents = []() {
        pw_stream_events ev{};
        ev.version = PW_VERSION_STREAM_EVENTS;
        ev.param_changed = [](void *userdata, uint32_t id, const struct spa_pod *param) {
            auto *st = static_cast<PipeWireState *>(userdata);
            if (!st || !param || id != SPA_PARAM_Format) {
                return;
            }
            if (spa_format_video_raw_parse(param, &st->videoInfo) >= 0 &&
                st->videoInfo.size.width > 0 && st->videoInfo.size.height > 0) {
                st->hasVideoFormat = true;
            }
        };
        ev.process = [](void *userdata) {
            auto *st = static_cast<PipeWireState *>(userdata);
            if (!st || st->stopping.load(std::memory_order_acquire) || !st->stream) {
                return;
            }
            // Drain stale buffers and process only the newest frame.
            pw_buffer *latest = nullptr;
            while (pw_buffer *next = pw_stream_dequeue_buffer(st->stream)) {
                if (latest) {
                    pw_stream_queue_buffer(st->stream, latest);
                }
                latest = next;
            }
            if (!latest) {
                return;
            }

            if (st->hasVideoFormat && latest->buffer && latest->buffer->n_datas > 0) {
                const spa_data &d = latest->buffer->datas[0];
                if (d.data && d.chunk && d.chunk->size > 0 && d.chunk->stride >= 0 &&
                    d.chunk->offset <= d.maxsize) {
                    const int w = static_cast<int>(st->videoInfo.size.width);
                    const int h = static_cast<int>(st->videoInfo.size.height);
                    const int stride = d.chunk->stride > 0 ? d.chunk->stride : (w * 4);
                    const std::size_t maxAvail = static_cast<std::size_t>(d.maxsize - d.chunk->offset);
                    const std::size_t avail = std::min(static_cast<std::size_t>(d.chunk->size), maxAvail);
                    if (w >= 2 && h >= 2 && w <= 7680 && h <= 7680 && stride >= w * 4) {
                        const std::size_t needed =
                            static_cast<std::size_t>(h - 1) * static_cast<std::size_t>(stride) +
                            static_cast<std::size_t>(w) * 4u;
                        const std::uint8_t *base =
                            static_cast<const std::uint8_t *>(d.data) + d.chunk->offset;
                        if (needed <= avail) {
                            QImage::Format srcFmt = QImage::Format_Invalid;
                            switch (st->videoInfo.format) {
                            case SPA_VIDEO_FORMAT_BGRA: srcFmt = QImage::Format_ARGB32; break;
                            case SPA_VIDEO_FORMAT_BGRx: srcFmt = QImage::Format_RGB32; break;
                            case SPA_VIDEO_FORMAT_RGBA: srcFmt = QImage::Format_RGBA8888; break;
                            case SPA_VIDEO_FORMAT_RGBx: srcFmt = QImage::Format_RGBX8888; break;
                            default: break;
                            }
                            if (srcFmt != QImage::Format_Invalid) {
                                QImage view(base, w, h, stride, srcFmt);
                                const QSize clamped = ScreenCaptureShim::computeClampedCaptureSize(w, h);
                                if (clamped.isValid()) {
                                    QImage scaled = (view.size() == clamped)
                                        ? view
                                        : view.scaled(clamped, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
                                    QImage rgba = (scaled.format() == QImage::Format_RGBA8888)
                                        ? scaled.copy()
                                        : scaled.convertToFormat(QImage::Format_RGBA8888);
                                    if (!rgba.isNull() && st->callback &&
                                        !st->stopping.load(std::memory_order_acquire)) {
                                        st->callback(rgba.width(),
                                                     rgba.height(),
                                                     static_cast<int>(rgba.bytesPerLine()),
                                                     rgba.constBits(),
                                                     static_cast<std::size_t>(rgba.sizeInBytes()));
                                    }
                                }
                            }
                        }
                    }
                }
            }
            pw_stream_queue_buffer(st->stream, latest);
        };
        return ev;
    }();

    pw_stream_add_listener(state->stream, &state->streamListener, &kStreamEvents, state.get());

    const uint32_t fps = static_cast<uint32_t>(qBound(kMinCaptureFps, targetFps, kMaxCaptureFps));
    uint8_t podBuf[1024];
    spa_pod_builder b = SPA_POD_BUILDER_INIT(podBuf, sizeof(podBuf));
    spa_rectangle defRect{1920, 1080};
    spa_rectangle minRect{160, 120};
    spa_rectangle maxRect{7680, 4320};
    spa_fraction defFps{fps, 1};
    spa_fraction minFps{5, 1};
    spa_fraction maxFps{60, 1};

#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wpedantic"
#endif
    const spa_pod *params[1];
    params[0] = static_cast<const spa_pod *>(spa_pod_builder_add_object(
        &b,
        SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
        SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
        SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
        SPA_FORMAT_VIDEO_format, SPA_POD_CHOICE_ENUM_Id(
            5,
            SPA_VIDEO_FORMAT_BGRA,
            SPA_VIDEO_FORMAT_BGRA,
            SPA_VIDEO_FORMAT_BGRx,
            SPA_VIDEO_FORMAT_RGBA,
            SPA_VIDEO_FORMAT_RGBx),
        SPA_FORMAT_VIDEO_size, SPA_POD_CHOICE_RANGE_Rectangle(&defRect, &minRect, &maxRect),
        SPA_FORMAT_VIDEO_framerate, SPA_POD_CHOICE_RANGE_Fraction(&defFps, &minFps, &maxFps)));
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif

    const int rc = pw_stream_connect(
        state->stream,
        PW_DIRECTION_INPUT,
        nodeId,
        static_cast<pw_stream_flags>(PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS),
        params,
        1);
    if (rc < 0) {
        pw_stream_destroy(state->stream);
        pw_core_disconnect(state->core);
        pw_context_destroy(state->context);
        pw_thread_loop_unlock(state->loop);
        pw_thread_loop_destroy(state->loop);
        return false;
    }

    const int startRc = pw_thread_loop_start(state->loop);
    pw_thread_loop_unlock(state->loop);
    if (startRc < 0) {
        pw_thread_loop_lock(state->loop);
        pw_stream_destroy(state->stream);
        pw_core_disconnect(state->core);
        pw_context_destroy(state->context);
        pw_thread_loop_unlock(state->loop);
        pw_thread_loop_destroy(state->loop);
        return false;
    }

    m_pwState = std::move(state);
    m_capturing = true;
    return true;
#else
    Q_UNUSED(pipeWireFd);
    Q_UNUSED(nodeId);
    Q_UNUSED(targetFps);
    Q_UNUSED(onFrame);
    return false;
#endif
}

void ScreenCaptureShim::stopPipeWireStream() {
#if defined(ALKEMIO_HAS_PIPEWIRE)
    if (!m_pwState) {
        return;
    }
    auto state = std::move(m_pwState);
    state->stopping.store(true, std::memory_order_release);
    if (state->loop) {
        pw_thread_loop_stop(state->loop);
    }
    if (state->stream) {
        pw_stream_destroy(state->stream);
        state->stream = nullptr;
    }
    if (state->core) {
        pw_core_disconnect(state->core);
        state->core = nullptr;
    }
    if (state->context) {
        pw_context_destroy(state->context);
        state->context = nullptr;
    }
    if (state->loop) {
        pw_thread_loop_destroy(state->loop);
        state->loop = nullptr;
    }
#endif
}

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
    ++m_captureGen;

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
    // Drop frame if worker is still converting/pushing previous capture so GUI never backs up.
    bool expected = false;
    if (!m_convertBusy.compare_exchange_strong(expected, true)) {
        return;
    }

    const auto screens = QGuiApplication::screens();
    if (screens.isEmpty()) {
        m_convertBusy.store(false);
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

    // Minimal GUI-thread snapshot; format conversion + 4K downscaling run off the GUI thread.
    const QPixmap pixmap = target->grabWindow(0);
    if (pixmap.isNull()) {
        m_convertBusy.store(false);
        return;
    }
    QImage raw = pixmap.toImage();
    if (raw.isNull() || raw.width() <= 0 || raw.height() <= 0) {
        m_convertBusy.store(false);
        return;
    }

    const quint64 gen = m_captureGen.load();
    FrameCallback cb = m_frameCallback;
    m_convertPool.start([this, raw = std::move(raw), gen, cb = std::move(cb)]() mutable {
        struct BusyReset {
            std::atomic<bool> &flag;
            ~BusyReset() { flag.store(false); }
        } reset{m_convertBusy};

        if (m_captureGen.load() != gen) {
            return;
        }
        const QSize targetSize = computeClampedCaptureSize(raw.width(), raw.height());
        if (!targetSize.isValid()) {
            return;
        }
        QImage scaled = (raw.size() == targetSize)
            ? std::move(raw)
            : raw.scaled(targetSize, Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
        QImage rgba = (scaled.format() == QImage::Format_RGBA8888)
            ? std::move(scaled)
            : scaled.convertToFormat(QImage::Format_RGBA8888);
        if (rgba.isNull() || rgba.width() < 2 || rgba.height() < 2 || m_captureGen.load() != gen) {
            return;
        }
        cb(rgba.width(),
           rgba.height(),
           static_cast<int>(rgba.bytesPerLine()),
           rgba.constBits(),
           static_cast<std::size_t>(rgba.sizeInBytes()));
    });
}

void ScreenCaptureShim::stopCapture() {
    const bool wasCapturing = m_capturing;
    ++m_captureGen;
    m_captureTimer.stop();
    stopPipeWireStream();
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
