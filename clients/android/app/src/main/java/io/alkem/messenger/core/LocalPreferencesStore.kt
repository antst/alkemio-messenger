package io.alkem.messenger.core

import android.content.Context
import android.content.SharedPreferences

/**
 * Lightweight device-local UI preferences persisted alongside Rust SQLite state:
 * server connection config, last selected chat folder, and High Contrast toggle.
 */
interface LocalPreferencesStore {
    fun loadConnectionConfig(): AppConnectionConfig
    fun saveConnectionConfig(config: AppConnectionConfig)
    fun loadLastSelectedFolderId(): String?
    fun saveLastSelectedFolderId(folderId: String?)
    fun loadHighContrast(): Boolean
    fun saveHighContrast(enabled: Boolean)
    fun loadNotificationsPermissionPrompted(): Boolean
    fun saveNotificationsPermissionPrompted(prompted: Boolean)
    fun loadRegisteredPushToken(): String?
    fun saveRegisteredPushToken(token: String?)
}

class SharedPrefsLocalPreferencesStore(
    private val prefs: SharedPreferences,
) : LocalPreferencesStore {

    constructor(context: Context) : this(
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE),
    )

    override fun loadConnectionConfig(): AppConnectionConfig {
        val homeserver = prefs.getString(KEY_HOMESERVER_URL, null)
            ?.takeIf { it.isNotBlank() }
            ?: return AppConnectionConfig()
        val normalized = AppConnectionConfig.normalizeServerUrl(homeserver)
        val graphql = prefs.getString(KEY_GRAPHQL_URL, null)
            ?.takeIf { it.isNotBlank() }
            ?: "$normalized/graphql"
        val serverName = prefs.getString(KEY_SERVER_NAME, null)
            ?.takeIf { it.isNotBlank() }
            ?: AppConnectionConfig.deriveServerName(normalized)
        return AppConnectionConfig(
            homeserverUrl = normalized,
            graphqlUrl = graphql,
            serverName = serverName,
        )
    }

    override fun saveConnectionConfig(config: AppConnectionConfig) {
        prefs.edit()
            .putString(KEY_HOMESERVER_URL, config.homeserverUrl)
            .putString(KEY_GRAPHQL_URL, config.graphqlUrl)
            .putString(KEY_SERVER_NAME, config.serverName)
            .apply()
    }

    override fun loadLastSelectedFolderId(): String? =
        prefs.getString(KEY_LAST_FOLDER_ID, null)?.takeIf { it.isNotBlank() }

    override fun saveLastSelectedFolderId(folderId: String?) {
        prefs.edit().apply {
            if (folderId.isNullOrBlank()) remove(KEY_LAST_FOLDER_ID)
            else putString(KEY_LAST_FOLDER_ID, folderId)
        }.apply()
    }

    override fun loadHighContrast(): Boolean = prefs.getBoolean(KEY_HIGH_CONTRAST, false)

    override fun saveHighContrast(enabled: Boolean) {
        prefs.edit().putBoolean(KEY_HIGH_CONTRAST, enabled).apply()
    }

    override fun loadNotificationsPermissionPrompted(): Boolean =
        prefs.getBoolean(KEY_NOTIF_PROMPTED, false)

    override fun saveNotificationsPermissionPrompted(prompted: Boolean) {
        prefs.edit().putBoolean(KEY_NOTIF_PROMPTED, prompted).apply()
    }

    override fun loadRegisteredPushToken(): String? =
        prefs.getString(KEY_PUSH_TOKEN, null)?.takeIf { it.isNotBlank() }

    override fun saveRegisteredPushToken(token: String?) {
        prefs.edit().apply {
            if (token.isNullOrBlank()) remove(KEY_PUSH_TOKEN)
            else putString(KEY_PUSH_TOKEN, token)
        }.apply()
    }

    companion object {
        private const val PREFS_NAME = "alkemio_messenger_prefs"
        private const val KEY_HOMESERVER_URL = "homeserver_url"
        private const val KEY_GRAPHQL_URL = "graphql_url"
        private const val KEY_SERVER_NAME = "server_name"
        private const val KEY_LAST_FOLDER_ID = "last_selected_folder_id"
        private const val KEY_HIGH_CONTRAST = "high_contrast_enabled"
        private const val KEY_NOTIF_PROMPTED = "notifications_permission_prompted"
        private const val KEY_PUSH_TOKEN = "registered_push_token"
    }
}

class InMemoryLocalPreferencesStore(
    private var config: AppConnectionConfig = AppConnectionConfig(),
    private var lastFolderId: String? = null,
    private var highContrast: Boolean = false,
    private var notifPrompted: Boolean = false,
    private var registeredPushToken: String? = null,
) : LocalPreferencesStore {
    override fun loadConnectionConfig(): AppConnectionConfig = config
    override fun saveConnectionConfig(config: AppConnectionConfig) { this.config = config }
    override fun loadLastSelectedFolderId(): String? = lastFolderId
    override fun saveLastSelectedFolderId(folderId: String?) { this.lastFolderId = folderId }
    override fun loadHighContrast(): Boolean = highContrast
    override fun saveHighContrast(enabled: Boolean) { this.highContrast = enabled }
    override fun loadNotificationsPermissionPrompted(): Boolean = notifPrompted
    override fun saveNotificationsPermissionPrompted(prompted: Boolean) { this.notifPrompted = prompted }
    override fun loadRegisteredPushToken(): String? = registeredPushToken
    override fun saveRegisteredPushToken(token: String?) { this.registeredPushToken = token }
}
