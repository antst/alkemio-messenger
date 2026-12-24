package io.alkem.messenger.ui.collab

import java.net.URI

/**
 * Navigation decision for the isolated Collabora Office (`WOPI`) WebView (`ADR-0018`).
 */
sealed class WopiNavDecision {
    /** URL matches exact `scheme + host + port` origin of the session's `editorUrl`. */
    data object AllowInWebView : WopiNavDecision()

    /** External `https:` link — hand off to OS browser (`Intent.ACTION_VIEW`). */
    data class OpenInExternalBrowser(val url: String) : WopiNavDecision()

    /** Blocked scheme (`file:`, `javascript:`, `content:`, `data:`, `http:`, malformed, etc.). */
    data class Block(val reason: String) : WopiNavDecision()
}

/**
 * Pure JVM-testable URL & origin allowlist policy for Collabora Office (`WOPI`) sessions.
 *
 * Security invariants (`ADR-0018`):
 * - ONLY the exact `scheme + host + port` origin of `session.editorUrl` may load inside the WebView.
 * - `file:`, `javascript:`, `content:`, `data:`, `blob:` (top-level), `intent:`, and cleartext `http:`
 *   (unless `editorUrl` itself is explicitly `http:` for local dev) are strictly blocked.
 * - Any other `https:` URL is routed out to the OS browser via `Intent.ACTION_VIEW`.
 */
object WopiNavigationPolicy {
    private val BLOCKED_SCHEMES = setOf(
        "file",
        "javascript",
        "content",
        "data",
        "intent",
        "android-app",
        "about",
        "vbscript",
    )

    fun evaluate(
        sessionEditorUrl: String,
        targetUrl: String?,
    ): WopiNavDecision {
        val rawTarget = targetUrl?.trim().orEmpty()
        if (rawTarget.isEmpty()) {
            return WopiNavDecision.Block("Empty URL")
        }

        val sessionOrigin = parseOrigin(sessionEditorUrl)
            ?: return WopiNavDecision.Block("Invalid session editor origin")

        val targetUri = runCatching { URI(rawTarget) }.getOrNull()
            ?: return WopiNavDecision.Block("Malformed target URL")

        val targetScheme = targetUri.scheme?.lowercase()
            ?: return WopiNavDecision.Block("Missing URL scheme")

        if (targetScheme in BLOCKED_SCHEMES) {
            return WopiNavDecision.Block("Blocked scheme: $targetScheme")
        }

        val targetOrigin = parseOrigin(rawTarget)
            ?: return WopiNavDecision.Block("Malformed target origin")

        if (targetOrigin == sessionOrigin) {
            return WopiNavDecision.AllowInWebView
        }

        if (targetScheme == "https") {
            return WopiNavDecision.OpenInExternalBrowser(rawTarget)
        }

        return WopiNavDecision.Block("Disallowed non-HTTPS cross-origin URL: $targetScheme")
    }

    internal data class Origin(
        val scheme: String,
        val host: String,
        val port: Int,
    )

    internal fun parseOrigin(rawUrl: String): Origin? {
        val uri = runCatching { URI(rawUrl.trim()) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase()?.takeIf { it == "https" || it == "http" } ?: return null
        val host = uri.host?.lowercase()?.takeIf { it.isNotBlank() } ?: return null
        if (uri.userInfo != null) return null
        val effectivePort = when {
            uri.port > 0 -> uri.port
            scheme == "https" -> 443
            else -> 80
        }
        return Origin(scheme = scheme, host = host, port = effectivePort)
    }
}
