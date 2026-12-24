#include "bridge/WopiOriginPolicy.h"

#include <QtGlobal>

namespace alkemio::bridge {

namespace {

int effectivePort(const QUrl &url) {
    const int explicitPort = url.port(-1);
    if (explicitPort > 0) {
        return explicitPort;
    }
    const QString scheme = url.scheme().toLower();
    if (scheme == QLatin1String("https")) {
        return 443;
    }
    if (scheme == QLatin1String("http")) {
        return 80;
    }
    return -1;
}

bool isLoopbackHost(const QString &host) {
    const QString lower = host.toLower();
    return lower == QLatin1String("localhost") ||
           lower == QLatin1String("127.0.0.1") ||
           lower == QLatin1String("::1");
}

bool isLoopbackHttpUrl(const QUrl &url) {
    return url.scheme().compare(QLatin1String("http"), Qt::CaseInsensitive) == 0 &&
           isLoopbackHost(url.host());
}

} // namespace

bool WopiOriginPolicy::isValidEditorUrl(const QUrl &url) {
    if (!url.isValid() || url.isRelative() || url.host().isEmpty() || !url.userInfo().isEmpty()) {
        return false;
    }
    const QString scheme = url.scheme().toLower();
    if (scheme == QLatin1String("https")) {
        return true;
    }
    if (scheme == QLatin1String("http") && isLoopbackHost(url.host())) {
        return true;
    }
    return false;
}

WopiNavigationAction WopiOriginPolicy::classifyNavigation(const QUrl &editorUrl,
                                                          const QUrl &targetUrl) {
    if (!isValidEditorUrl(editorUrl) || !targetUrl.isValid() || targetUrl.isRelative()) {
        return WopiNavigationAction::Block;
    }
    if (!targetUrl.userInfo().isEmpty() || targetUrl.host().isEmpty()) {
        return WopiNavigationAction::Block;
    }
    const QString targetScheme = targetUrl.scheme().toLower();
    if (targetScheme != QLatin1String("https") && targetScheme != QLatin1String("http")) {
        return WopiNavigationAction::Block;
    }

    const QString editorScheme = editorUrl.scheme().toLower();
    const bool sameOrigin = (targetScheme == editorScheme) &&
                            (targetUrl.host().compare(editorUrl.host(), Qt::CaseInsensitive) == 0) &&
                            (effectivePort(targetUrl) == effectivePort(editorUrl));
    if (sameOrigin) {
        return WopiNavigationAction::AllowInWebView;
    }
    // External web links must open in the OS browser — never navigate the isolated WOPI WebView away.
    // Loopback http:// external links are permitted ONLY when the editor itself is a loopback http:// dev URL.
    if (targetScheme == QLatin1String("https")) {
        return WopiNavigationAction::OpenExternalBrowser;
    }
    if (isLoopbackHttpUrl(targetUrl) && isLoopbackHttpUrl(editorUrl)) {
        return WopiNavigationAction::OpenExternalBrowser;
    }
    return WopiNavigationAction::Block;
}

QString WopiOriginPolicy::originDisplayHost(const QUrl &editorUrl) {
    if (!isValidEditorUrl(editorUrl)) {
        return {};
    }
    const int p = editorUrl.port(-1);
    const int defPort = (editorUrl.scheme().compare(QLatin1String("https"), Qt::CaseInsensitive) == 0) ? 443 : 80;
    if (p > 0 && p != defPort) {
        return editorUrl.host() + QLatin1Char(':') + QString::number(p);
    }
    return editorUrl.host();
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
    const std::int64_t remaining = expiresAtMs - nowMs;
    // Short-lived WOPI token (< 20 min remaining): skip proactive refresh rather than spinning every 60s.
    if (remaining <= kRefreshLeadMs) {
        return 0;
    }
    const std::int64_t remainingUntilLead = remaining - kRefreshLeadMs;
    if (remainingUntilLead > kMaxTimerChunkMs) {
        return kMaxTimerChunkMs;
    }
    return qMax(kMinRefreshBackoffMs, remainingUntilLead);
}

} // namespace alkemio::bridge
