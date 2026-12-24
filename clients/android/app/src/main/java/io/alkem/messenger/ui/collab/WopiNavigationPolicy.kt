package io.alkem.messenger.ui.collab

import io.alkem.messenger.core.RustSpacesContractHelpers
import uniffi.alkemio_ffi.FfiWopiNavigationDecision

/**
 * Navigation decision for the isolated Collabora Office (`WOPI`) WebView (`ADR-0018`).
 */
sealed class WopiNavDecision {
    /** URL matches exact `scheme + host + port` origin of the session's `editorUrl`. */
    data object AllowInWebView : WopiNavDecision()

    /** External `https:` link initiated by user main-frame gesture — hand off to OS browser. */
    data class OpenInExternalBrowser(val url: String) : WopiNavDecision()

    /** Blocked scheme, non-gesture redirect, cross-origin subframe, or malformed URL. */
    data class Block(val reason: String) : WopiNavDecision()
}

/**
 * Thin delegate over Rust `alkemio-ffi::evaluate_wopi_navigation` (single source of truth).
 */
object WopiNavigationPolicy {
    fun evaluate(
        sessionEditorUrl: String,
        targetUrl: String?,
        isMainFrame: Boolean = true,
        isUserInitiated: Boolean = true,
    ): WopiNavDecision {
        val rawTarget = targetUrl?.trim().orEmpty()
        if (rawTarget.isEmpty()) {
            return WopiNavDecision.Block("Empty URL")
        }
        return when (
            RustSpacesContractHelpers.evaluateWopiNavigation(
                editorUrl = sessionEditorUrl,
                targetUrl = rawTarget,
                isMainFrame = isMainFrame,
                isUserInitiated = isUserInitiated,
            )
        ) {
            FfiWopiNavigationDecision.ALLOW_IN_FRAME -> WopiNavDecision.AllowInWebView
            FfiWopiNavigationDecision.OPEN_EXTERNAL_BROWSER -> WopiNavDecision.OpenInExternalBrowser(rawTarget)
            FfiWopiNavigationDecision.BLOCK -> WopiNavDecision.Block("Blocked by WOPI navigation policy")
        }
    }
}
