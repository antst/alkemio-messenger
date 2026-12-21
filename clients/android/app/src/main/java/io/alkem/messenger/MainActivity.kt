package io.alkem.messenger

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.lifecycle.ViewModel
import androidx.lifecycle.ViewModelProvider
import io.alkem.messenger.core.ActiveAlkemioStoreHolder
import io.alkem.messenger.core.AlkemioStore
import io.alkem.messenger.platform.CallForegroundService
import io.alkem.messenger.platform.CustomTabsOAuthAuthorizer
import io.alkem.messenger.platform.NotificationCoordinator
import io.alkem.messenger.platform.OAuthCallbackBus
import io.alkem.messenger.ui.shell.AdaptiveMessengerShell
import uniffi.alkemio_ffi.FfiAppearancePreference

class MainActivity : ComponentActivity() {

    private lateinit var store: AlkemioStore

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        val app = application as AlkemioApplication
        app.activityHolder.set(this)

        val demoScene = if (BuildConfig.DEBUG) intent?.getStringExtra(EXTRA_DEMO_SCENE) else null
        val demoAppearance = if (BuildConfig.DEBUG) {
            when (intent?.getStringExtra(EXTRA_DEMO_APPEARANCE)?.lowercase()) {
                "dark" -> FfiAppearancePreference.DARK
                "light" -> FfiAppearancePreference.LIGHT
                else -> null
            }
        } else {
            null
        }

        // Leak-free factory: never captures `this@MainActivity` across configuration changes
        val factory = object : ViewModelProvider.Factory {
            @Suppress("UNCHECKED_CAST")
            override fun <T : ViewModel> create(modelClass: Class<T>): T {
                return AlkemioStore(
                    dataDir = app.coreDataDir.absolutePath,
                    secureStore = app.secureStore,
                    oauthAuthorizer = CustomTabsOAuthAuthorizer(
                        activityHolder = app.activityHolder,
                        fallbackAppContext = app,
                    ),
                    localPrefs = app.localPrefs,
                    callTransport = app.callTransport,
                    callServiceController = app.callServiceController,
                    pushTokenRegistrar = app.pushTokenRegistrar,
                    appShutdownScope = app.appScope,
                    demoScene = demoScene,
                    demoAppearance = demoAppearance,
                ) as T
            }
        }

        store = ViewModelProvider(this, factory)[AlkemioStore::class.java]
        ActiveAlkemioStoreHolder.current = store
        val activeStore = store
        CallForegroundService.onLeaveCallRequested = { activeStore.leaveActiveCall() }
        handleOAuthIntentIfPresent(intent)
        handleNotificationIntentIfPresent(intent)

        // Idempotent per ViewModel instance: handles cold launch AND process-death recreation
        // (when savedInstanceState != null) without re-bootstrapping on rotation.
        if (demoScene == null) {
            store.bootstrapOnce()
        }

        setContent {
            AdaptiveMessengerShell(store = store)
        }
    }

    override fun onResume() {
        super.onResume()
        if (::store.isInitialized) {
            store.onAppResumed()
        }
    }

    override fun onPause() {
        if (::store.isInitialized) {
            store.onAppPaused()
        }
        super.onPause()
    }

    override fun onStop() {
        super.onStop()
        if (::store.isInitialized) {
            store.flushOpenMemoJournals()
        }
    }

    override fun onDestroy() {
        if (isFinishing) {
            CallForegroundService.onLeaveCallRequested = null
        }
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleOAuthIntentIfPresent(intent)
        handleNotificationIntentIfPresent(intent)
    }

    internal fun handleNotificationIntentIfPresent(intent: Intent?): Boolean {
        if (intent == null) return false
        val roomId = intent.getStringExtra(NotificationCoordinator.EXTRA_NOTIFICATION_ROOM_ID)
        val url = intent.getStringExtra(NotificationCoordinator.EXTRA_NOTIFICATION_URL)
        if (roomId.isNullOrBlank() && url.isNullOrBlank()) return false
        intent.removeExtra(NotificationCoordinator.EXTRA_NOTIFICATION_ROOM_ID)
        intent.removeExtra(NotificationCoordinator.EXTRA_NOTIFICATION_URL)
        store.handleNotificationDeepLink(roomId, url)
        return true
    }

    internal fun handleOAuthIntentIfPresent(intent: Intent?): Boolean {
        val data = intent?.data ?: return false
        if (data.scheme.equals(OAUTH_CALLBACK_SCHEME, ignoreCase = true) &&
            data.path == OAUTH_CALLBACK_PATH
        ) {
            // Clear intent data immediately so Activity recreation cannot replay an old callback URI
            intent.data = null
            return OAuthCallbackBus.deliverCallbackUri(data.toString())
        }
        return false
    }

    companion object {
        const val OAUTH_CALLBACK_SCHEME = "io.alkem.messenger"
        const val OAUTH_CALLBACK_PATH = "/callback"
        const val EXTRA_DEMO_SCENE = "demo_scene"
        const val EXTRA_DEMO_APPEARANCE = "demo_appearance"
    }
}
