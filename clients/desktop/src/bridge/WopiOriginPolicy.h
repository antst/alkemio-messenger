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

    /// Strict origin allowlist:
    /// - Rejects any URL with non-empty `userInfo()` on either `editorUrl` or `targetUrl`.
    /// - Same `scheme + host + effectivePort` as `editorUrl` -> `AllowInWebView`.
    /// - External `https://` URL -> `OpenExternalBrowser`.
    /// - External loopback `http://` URL -> `OpenExternalBrowser` ONLY if `editorUrl` itself
    ///   is a loopback `http://` dev URL; otherwise `Block`.
    /// - Everything else (`file:`, `javascript:`, `data:`, `blob:`, non-loopback `http:`, invalid) -> `Block`.
    static WopiNavigationAction classifyNavigation(const QUrl &editorUrl, const QUrl &targetUrl);

    /// Returns a safe host display label (e.g. `"office.alkem.io"`), stripping credentials/query/token.
    static QString originDisplayHost(const QUrl &editorUrl);

    /// Returns true when the WOPI token is within the 20-minute refresh lead window (or already expired)
    /// and should actually re-mint/reload the session now.
    static bool shouldReloadNow(std::int64_t expiresAtMs, std::int64_t nowMs);

    /// Computes how many milliseconds from `nowMs` to wait before the next timer wakeup:
    /// - Returns `0` when `expiresAtMs <= 0`, `nowMs <= 0`, or when total remaining lifetime is
    ///   already `<= kRefreshLeadMs` (short-lived token: skip proactive refresh rather than spinning).
    /// - When `expiresAtMs - nowMs - kRefreshLeadMs > kMaxTimerChunkMs`, returns `kMaxTimerChunkMs`
    ///   (caller MUST check `shouldReloadNow` on wakeup and re-arm WITHOUT reloading the live editor!).
    /// - Otherwise returns `max(kMinRefreshBackoffMs, expiresAtMs - nowMs - kRefreshLeadMs)`.
    static std::int64_t computeRefreshDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs);
};

} // namespace alkemio::bridge
