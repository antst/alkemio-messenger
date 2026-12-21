package io.alkem.messenger.platform

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsIntent
import io.alkem.messenger.design.ClarityColors
import kotlinx.coroutines.CompletableDeferred
import java.net.URI
import java.net.URLDecoder
import java.nio.charset.StandardCharsets
import java.util.concurrent.atomic.AtomicLong

data class OAuthCallbackPayload(
    val code: String,
    val state: String,
)

sealed class OAuthError(message: String) : Exception(message) {
    class Cancelled : OAuthError("Sign-in was canceled.")
    class AccessDenied(val description: String) : OAuthError("Authorization denied: $description")
    class StateMismatch : OAuthError("OAuth state mismatch.")
    class MalformedCallback(val detail: String) : OAuthError("Invalid OAuth callback: $detail")
}

/**
 * Pure RFC 8252 OAuth 2.0 callback parser shared between production Custom Tabs handling and
 * JVM unit tests.
 *
 * Enforces:
 * 1. Exact redirect endpoint match (scheme, host, port, and path) against `expectedRedirectUri`.
 * 2. Rejection of duplicate query parameter names.
 * 3. `state` validation BEFORE accepting either `code` or `error=access_denied`, so a stray
 *    or forged callback without matching state cannot abort an active sign-in.
 */
object OAuthCallbackParser {

    @Throws(OAuthError::class)
    fun parse(
        callbackUri: String,
        expectedRedirectUri: String,
        expectedState: String,
    ): OAuthCallbackPayload {
        val actual = try {
            URI(callbackUri)
        } catch (_: Exception) {
            throw OAuthError.MalformedCallback("unparseable callback URI")
        }
        val expected = try {
            URI(expectedRedirectUri)
        } catch (_: Exception) {
            throw OAuthError.MalformedCallback("unparseable expected redirect URI")
        }

        val schemeMatch = (actual.scheme ?: "").lowercase() == (expected.scheme ?: "").lowercase()
        val hostMatch = (actual.host ?: "").lowercase() == (expected.host ?: "").lowercase()
        val portMatch = actual.port == expected.port
        val pathMatch = (actual.path ?: "") == (expected.path ?: "")
        if (!schemeMatch || !hostMatch || !portMatch || !pathMatch) {
            throw OAuthError.MalformedCallback("unexpected callback redirect endpoint")
        }

        val params = parseStrictQueryParams(actual.rawQuery)

        // Validate state FIRST for both success and error callbacks.
        val state = params["state"]
        if (state.isNullOrEmpty()) {
            throw OAuthError.MalformedCallback("missing OAuth state")
        }
        if (state != expectedState) {
            throw OAuthError.StateMismatch()
        }

        val error = params["error"]
        if (error != null) {
            val desc = params["error_description"] ?: error
            if (error == "access_denied") {
                throw OAuthError.AccessDenied(desc)
            }
            throw OAuthError.MalformedCallback("$error: $desc")
        }

        val code = params["code"]
        if (code.isNullOrEmpty()) {
            throw OAuthError.MalformedCallback("missing authorization code")
        }
        return OAuthCallbackPayload(code = code, state = state)
    }

    private fun parseStrictQueryParams(rawQuery: String?): Map<String, String> {
        if (rawQuery.isNullOrEmpty()) return emptyMap()
        val params = linkedMapOf<String, String>()
        for (pair in rawQuery.split('&')) {
            if (pair.isEmpty()) continue
            val eqIdx = pair.indexOf('=')
            val rawName = if (eqIdx >= 0) pair.substring(0, eqIdx) else pair
            val rawVal = if (eqIdx >= 0) pair.substring(eqIdx + 1) else ""
            val name = decodeQueryComponent(rawName)
            val value = decodeQueryComponent(rawVal)
            if (params.containsKey(name)) {
                throw OAuthError.MalformedCallback("duplicate query parameter '$name'")
            }
            params[name] = value
        }
        return params
    }

    private fun decodeQueryComponent(raw: String): String {
        return try {
            URLDecoder.decode(raw, StandardCharsets.UTF_8.name())
        } catch (_: IllegalArgumentException) {
            throw OAuthError.MalformedCallback("invalid percent-encoding")
        }
    }
}

/**
 * Abstraction over system-browser OAuth PKCE authorization (Chrome Custom Tabs in production,
 * never embedded WebView).
 */
interface OAuthAuthorizer {
    suspend fun authorize(
        authorizeUrl: String,
        expectedRedirectUri: String,
        expectedState: String,
    ): OAuthCallbackPayload

    fun cancelActiveSession()
}

/**
 * Process-scoped coordination bus between [CustomTabsOAuthAuthorizer] and `MainActivity.onNewIntent`
 * receiving `io.alkem.messenger:/callback`.
 */
object OAuthCallbackBus {
    private val lock = Any()
    private val nextAttemptId = AtomicLong(0)
    private var activeAttemptId: Long = 0
    private var pendingCallback: CompletableDeferred<String>? = null

    fun beginAttempt(): Pair<Long, CompletableDeferred<String>> = synchronized(lock) {
        pendingCallback?.completeExceptionally(OAuthError.Cancelled())
        val id = nextAttemptId.incrementAndGet()
        val deferred = CompletableDeferred<String>()
        activeAttemptId = id
        pendingCallback = deferred
        id to deferred
    }

    fun deliverCallbackUri(uri: String): Boolean = synchronized(lock) {
        val current = pendingCallback ?: return false
        pendingCallback = null
        current.complete(uri)
        true
    }

    fun cancelAttempt(attemptId: Long) = synchronized(lock) {
        if (activeAttemptId == attemptId) {
            pendingCallback?.completeExceptionally(OAuthError.Cancelled())
            pendingCallback = null
        }
    }

    fun cancelActive() = synchronized(lock) {
        activeAttemptId = nextAttemptId.incrementAndGet()
        pendingCallback?.completeExceptionally(OAuthError.Cancelled())
        pendingCallback = null
    }

    fun hasPendingAttempt(): Boolean = synchronized(lock) {
        pendingCallback?.isActive == true
    }
}

/**
 * Production RFC 8252 Chrome Custom Tabs OAuth authorizer (`io.alkem.messenger:/callback`).
 *
 * Uses Android Custom Tabs (or system browser fallback if no Custom Tabs provider is installed)
 * so system cookies, passkeys, and social IdP sessions work securely. Never embeds a WebView.
 */
class CustomTabsOAuthAuthorizer(
    private val contextProvider: () -> Context?,
) : OAuthAuthorizer {

    override suspend fun authorize(
        authorizeUrl: String,
        expectedRedirectUri: String,
        expectedState: String,
    ): OAuthCallbackPayload {
        val context = contextProvider()
            ?: throw OAuthError.MalformedCallback("no active Android context to launch browser")

        val (attemptId, deferred) = OAuthCallbackBus.beginAttempt()

        try {
            launchBrowser(context, authorizeUrl)
        } catch (e: Exception) {
            OAuthCallbackBus.cancelAttempt(attemptId)
            throw OAuthError.MalformedCallback("unable to open system browser: ${e.message ?: "unknown"}")
        }

        val callbackUri = try {
            deferred.await()
        } catch (e: OAuthError) {
            throw e
        } catch (_: Exception) {
            OAuthCallbackBus.cancelAttempt(attemptId)
            throw OAuthError.Cancelled()
        }

        return OAuthCallbackParser.parse(
            callbackUri = callbackUri,
            expectedRedirectUri = expectedRedirectUri,
            expectedState = expectedState,
        )
    }

    override fun cancelActiveSession() {
        OAuthCallbackBus.cancelActive()
    }

    private fun launchBrowser(context: Context, authorizeUrl: String) {
        val uri = Uri.parse(authorizeUrl)
        val toolbarColors = CustomTabColorSchemeParams.Builder()
            .setToolbarColor(ClarityColors.Light.surfaceSidebar.toInt())
            .build()
        val darkToolbarColors = CustomTabColorSchemeParams.Builder()
            .setToolbarColor(ClarityColors.Dark.surfaceSidebar.toInt())
            .build()

        val customTabsIntent = CustomTabsIntent.Builder()
            .setDefaultColorSchemeParams(toolbarColors)
            .setColorSchemeParams(CustomTabsIntent.COLOR_SCHEME_DARK, darkToolbarColors)
            .setShowTitle(true)
            .build()

        if (context !is Activity) {
            customTabsIntent.intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        customTabsIntent.launchUrl(context, uri)
    }
}
