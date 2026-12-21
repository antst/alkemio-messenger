package io.alkem.messenger.core

import uniffi.alkemio_ffi.FfiEngineConfig
import java.net.URI

/**
 * Persistent connection configuration used to initialize `AlkemioClient`.
 */
data class AppConnectionConfig(
    val homeserverUrl: String = DEFAULT_HOMESERVER_URL,
    val graphqlUrl: String = "${normalizeServerUrl(homeserverUrl)}/graphql",
    val serverName: String = deriveServerName(homeserverUrl),
    val oauthClientId: String = DEFAULT_OAUTH_CLIENT_ID,
    val oauthRedirectUri: String = DEFAULT_OAUTH_REDIRECT_URI,
) {
    fun toFfiConfig(dataDir: String): FfiEngineConfig = FfiEngineConfig(
        homeserverUrl = normalizeServerUrl(homeserverUrl),
        graphqlUrl = graphqlUrl,
        serverName = serverName,
        dataDir = dataDir,
        oauthClientId = oauthClientId,
        oauthRedirectUri = oauthRedirectUri,
    )

    companion object {
        const val DEFAULT_HOMESERVER_URL = "https://alkem.io"
        const val DEFAULT_OAUTH_CLIENT_ID = "alkemio-messenger"
        const val DEFAULT_OAUTH_REDIRECT_URI = "io.alkem.messenger:/callback"

        fun normalizeServerUrl(rawUrl: String): String {
            val trimmed = rawUrl.trim()
            return if (trimmed.endsWith("/")) trimmed.dropLast(1) else trimmed
        }

        fun deriveServerName(homeserverUrl: String): String {
            return try {
                val uri = URI(normalizeServerUrl(homeserverUrl))
                val host = uri.host ?: return "alkem.io"
                if (uri.port > 0) "$host:${uri.port}" else host
            } catch (_: Exception) {
                "alkem.io"
            }
        }

        fun normalizedHost(rawUrl: String): String {
            return try {
                URI(normalizeServerUrl(rawUrl)).host?.lowercase().orEmpty()
            } catch (_: Exception) {
                ""
            }
        }

        fun isValidHttpsServerUrl(rawUrl: String): Boolean {
            val trimmed = rawUrl.trim()
            return try {
                val uri = URI(trimmed)
                uri.scheme?.lowercase() == "https" && !uri.host.isNullOrBlank()
            } catch (_: Exception) {
                false
            }
        }

        /**
         * Preserves custom [existingConfig] `graphqlUrl` / `serverName` when `selectedServerUrl`
         * normalizes to the same server; derives a fresh config only when switching servers.
         */
        fun resolve(
            selectedServerUrl: String,
            existingConfig: AppConnectionConfig,
        ): AppConnectionConfig {
            val normalizedSelected = normalizeServerUrl(selectedServerUrl)
            val normalizedExisting = normalizeServerUrl(existingConfig.homeserverUrl)
            if (normalizedSelected == normalizedExisting) {
                return existingConfig
            }
            return AppConnectionConfig(
                homeserverUrl = normalizedSelected,
                graphqlUrl = "$normalizedSelected/graphql",
                serverName = deriveServerName(normalizedSelected),
                oauthClientId = existingConfig.oauthClientId,
                oauthRedirectUri = existingConfig.oauthRedirectUri,
            )
        }
    }
}
