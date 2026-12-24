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
    /// Returns true only when `url` is a valid `https://` URL or a loopback `http://` dev URL.
    static bool isValidEditorUrl(const QUrl &url);

    /// Strict origin allowlist:
    /// - Same `scheme + host + effectivePort` as `editorUrl` -> `AllowInWebView`
    /// - Any other `http://` or `https://` URL -> `OpenExternalBrowser`
    /// - Everything else (`file:`, `javascript:`, `data:`, `blob:`, invalid) -> `Block`
    static WopiNavigationAction classifyNavigation(const QUrl &editorUrl, const QUrl &targetUrl);

    /// Returns a safe host display label (e.g. `"office.alkem.io"`), stripping credentials/query/token.
    static QString originDisplayHost(const QUrl &editorUrl);

    /// Computes how many milliseconds from `nowMs` to wait before refreshing a WOPI session
    /// ahead of `expiresAtMs` (60s lead time, clamped to `[5_000, 3_600_000]`). Returns `0` when
    /// `expiresAtMs <= 0` (no automatic timer).
    static std::int64_t computeRefreshDelayMs(std::int64_t expiresAtMs, std::int64_t nowMs);
};

} // namespace alkemio::bridge
