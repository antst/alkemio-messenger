package io.alkem.messenger.platform

import android.os.Build
import io.alkem.messenger.BuildConfig
import io.alkem.messenger.core.AlkemioClientGateway
import io.alkem.messenger.core.LocalPreferencesStore
import uniffi.alkemio_ffi.FfiPushTransport
import java.net.URI

/**
 * Pure Kotlin push/deep-link router matching Rust `route_alkemio_push_url`:
 * - `io.alkem.messenger://chat/<roomId>` or same-origin `/chat/<roomId>` / `/rooms/<roomId>` -> [OpenChat]
 * - Same-origin `https://` Alkemio URL -> [OpenExternalUrl]
 * - Untrusted scheme or cross-origin URL -> [None]
 */
sealed class PushDeepLinkTarget {
    data class OpenChat(val roomId: String) : PushDeepLinkTarget()
    data class OpenExternalUrl(val url: String) : PushDeepLinkTarget()
    data object None : PushDeepLinkTarget()
}

object PushDeepLinkRouter {
    private val ROOM_ID_REGEX = Regex("^[A-Za-z0-9_-]{3,128}$")

    fun routeUrl(rawUrl: String?, homeserverUrl: String): PushDeepLinkTarget {
        val trimmed = rawUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return PushDeepLinkTarget.None
        val uri = runCatching { URI(trimmed) }.getOrNull() ?: return PushDeepLinkTarget.None
        val scheme = uri.scheme?.lowercase() ?: return PushDeepLinkTarget.None

        // App-scheme chat deep link: io.alkem.messenger://chat/<roomId>
        if (scheme == "io.alkem.messenger") {
            val host = uri.host?.lowercase()
            val segs = uri.path.orEmpty().trim('/').split('/').filter { it.isNotEmpty() }
            if (host == "chat" && segs.size == 1 && ROOM_ID_REGEX.matches(segs[0])) {
                return PushDeepLinkTarget.OpenChat(segs[0])
            }
            return PushDeepLinkTarget.None
        }

        if (scheme != "https") return PushDeepLinkTarget.None

        val expected = runCatching { URI(homeserverUrl.trim()) }.getOrNull() ?: return PushDeepLinkTarget.None
        val expectedHost = expected.host?.lowercase() ?: return PushDeepLinkTarget.None
        val actualHost = uri.host?.lowercase() ?: return PushDeepLinkTarget.None
        val expectedPort = normalizedHttpsPort(expected.port)
        val actualPort = normalizedHttpsPort(uri.port)

        // Strictly enforce same-origin host + port
        if (actualHost != expectedHost || actualPort != expectedPort) {
            return PushDeepLinkTarget.None
        }

        val pathSegs = uri.path.orEmpty().trim('/').split('/').filter { it.isNotEmpty() }
        if (pathSegs.size >= 2 &&
            (pathSegs[0] == "chat" || pathSegs[0] == "chats" || pathSegs[0] == "rooms") &&
            ROOM_ID_REGEX.matches(pathSegs[1])
        ) {
            return PushDeepLinkTarget.OpenChat(pathSegs[1])
        }

        return PushDeepLinkTarget.OpenExternalUrl(trimmed)
    }

    private fun normalizedHttpsPort(port: Int): Int = if (port == -1) 443 else port
}

/**
 * Optional FCM/push token supplier so OSS/debug/CI builds compile cleanly WITHOUT requiring
 * `google-services.json`, while Play-enabled builds plug `FirebaseMessaging.getInstance().token`
 * straight into [PushTokenRegistrar].
 */
interface PushTokenProvider {
    suspend fun fetchCurrentToken(): String?
}

object NoopPushTokenProvider : PushTokenProvider {
    override suspend fun fetchCurrentToken(): String? = null
}

/**
 * Coordinates FCM push token registration and server badge reset through Rust [AlkemioClientGateway].
 */
class PushTokenRegistrar(
    private val localPrefs: LocalPreferencesStore,
    private val tokenProvider: PushTokenProvider = NoopPushTokenProvider,
) {
    suspend fun syncCurrentToken(gateway: AlkemioClientGateway): Boolean {
        val token = runCatching { tokenProvider.fetchCurrentToken() }.getOrNull()
            ?.trim()
            ?.takeIf { it.isNotEmpty() }
            ?: return false
        return registerToken(gateway, token)
    }

    suspend fun registerToken(gateway: AlkemioClientGateway, token: String): Boolean {
        val clean = token.trim()
        if (clean.isEmpty()) return false
        if (localPrefs.loadRegisteredPushToken() == clean) return true
        return runCatching {
            val userAgent = "AlkemioAndroid/${BuildConfig.VERSION_NAME} (Android ${Build.VERSION.RELEASE ?: "14"})"
            gateway.registerPushToken(
                transport = FfiPushTransport.FCM,
                deviceToken = clean,
                userAgent = userAgent,
            )
            localPrefs.saveRegisteredPushToken(clean)
            true
        }.getOrDefault(false)
    }

    suspend fun resetBadge(gateway: AlkemioClientGateway) {
        runCatching { gateway.resetPushBadge() }
    }

    fun clearCachedRegistration() {
        localPrefs.saveRegisteredPushToken(null)
    }
}
