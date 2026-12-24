#pragma once

#include <QString>
#include <QUrl>
#include <cstdint>

namespace alkemio::bridge {

/// Strict Collabora Online (`WOPI`) navigation & refresh timing policy (`ADR-0018`).
/// Shared by `WopiDocumentController`, `WopiDocumentWindow`, and unit tests.
enum class WopiNavigationAction {
    AllowInWebView = 0,
    OpenExternalBrowser = 1,
    Block = 2,
};

class WopiOriginPolicy {
public:
    /// 20-minute lead time before token expiry when the session should actually re-mint.
    static constexpr std::int64_t kRefreshLeadMs = 20LL * 60 * 1000;
    /// Minimum backoff / timer interval (>= 60 seconds).
    static constexpr std::int64_t kMinRefreshBackoffMs = 60LL * 1000;
    /// Maximum single timer sleep chunk (1 hour) so multi-hour tokens re-arm without reloading.
    static constexpr std::int64_t kMaxTimerChunkMs = 60LL * 60 * 1000;

    /// Returns true only when `url` is a valid `https://` URL or a loopback `http://` dev URL
    /// with non-empty host and empty `userInfo()`.
    static bool isValidEditorUrl(const QUrl &url);

    /// Strict origin allowlist delegated directly to Rust `evaluate_wopi_navigation`.
    static WopiNavigationAction classifyNavigation(const QUrl &editorUrl,
                                                   const QUrl &targetUrl,
                                                   bool isMainFrame = true,
                                                   bool isUserInitiated = true);

    /// Returns a safe host display label (e.g. `"office.alkem.io"`), stripping credentials/query/token.
    static QString originDisplayHost(const QUrl &editorUrl);

    /// Validates a canonical Alkemio web URL for `"Open in browser"` via Rust `safe_wopi_browser_url`.
    /// NEVER returns `editorUrl` or any URL containing `access_token=` / `WOPISrc=` / credentials.
    static QString safeBrowserUrl(const QString &canonicalWebUrl, const QString &editorUrl);

    /// Returns true when the WOPI token is within the 20-minute refresh lead window (or already expired)
    /// and should actually re-mint/reload the session now.
    static bool shouldReloadNow(std::int64_t expiresAtMs, std::int64_t nowMs);

    /// Proactive WOPI token refresh delay delegated directly to Rust `compute_wopi_refresh_delay_ms`,
    /// chunked to `<= kMaxTimerChunkMs` (1h) for Qt's `QTimer` wakeup loop.
    static std::int64_t computeRefreshDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs);

    /// Token-lifetime-bounded retry delay on background refresh failure delegated to Rust `compute_wopi_retry_delay_ms`.
    static std::int64_t computeRetryDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs);
};

} // namespace alkemio::bridge
