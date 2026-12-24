#include "bridge/WopiOriginPolicy.h"
#include "bridge/RustCoreHelpers.h"

#include <QtGlobal>

namespace alkemio::bridge {

bool WopiOriginPolicy::isValidEditorUrl(const QUrl &url) {
    if (!url.isValid() || url.host().isEmpty()) {
        return false;
    }
    const QString s = url.toString();
    return RustCoreHelpers::evaluateWopiNavigation(s, s, true, true) ==
           static_cast<int>(WopiNavigationAction::AllowInWebView);
}

WopiNavigationAction WopiOriginPolicy::classifyNavigation(const QUrl &editorUrl,
                                                          const QUrl &targetUrl,
                                                          bool isMainFrame,
                                                          bool isUserInitiated) {
    const int d = RustCoreHelpers::evaluateWopiNavigation(
        editorUrl.toString(), targetUrl.toString(), isMainFrame, isUserInitiated);
    switch (d) {
    case 0: return WopiNavigationAction::AllowInWebView;
    case 1: return WopiNavigationAction::OpenExternalBrowser;
    default: return WopiNavigationAction::Block;
    }
}

QString WopiOriginPolicy::originDisplayHost(const QUrl &editorUrl) {
    if (!isValidEditorUrl(editorUrl)) {
        return {};
    }
    const int p = editorUrl.port(-1);
    const int defPort =
        (editorUrl.scheme().compare(QLatin1String("https"), Qt::CaseInsensitive) == 0) ? 443 : 80;
    if (p > 0 && p != defPort) {
        return editorUrl.host() + QLatin1Char(':') + QString::number(p);
    }
    return editorUrl.host();
}

QString WopiOriginPolicy::safeBrowserUrl(const QString &canonicalWebUrl, const QString &editorUrl) {
    return RustCoreHelpers::safeWopiBrowserUrl(canonicalWebUrl, editorUrl);
}

bool WopiOriginPolicy::shouldReloadNow(std::int64_t expiresAtMs, std::int64_t nowMs) {
    if (expiresAtMs <= 0 || nowMs <= 0) {
        return false;
    }
    constexpr std::int64_t kJitterGraceMs = 5'000;
    return (expiresAtMs - nowMs) <= (kRefreshLeadMs + kJitterGraceMs);
}

std::int64_t WopiOriginPolicy::computeRefreshDelayMs(std::int64_t expiresAtMs,
                                                     std::int64_t nowMs) {
    if (expiresAtMs <= 0 || nowMs <= 0) {
        return 0;
    }
    const std::int64_t delay = RustCoreHelpers::computeWopiRefreshDelayMs(expiresAtMs, nowMs);
    if (delay <= 0) {
        return 0;
    }
    return qMin(delay, kMaxTimerChunkMs);
}

std::int64_t WopiOriginPolicy::computeRetryDelayMs(std::int64_t expiresAtMs,
                                                   std::int64_t nowMs) {
    if (expiresAtMs <= 0 || nowMs <= 0) {
        return 0;
    }
    return qMax<std::int64_t>(0, RustCoreHelpers::computeWopiRetryDelayMs(expiresAtMs, nowMs));
}

} // namespace alkemio::bridge
