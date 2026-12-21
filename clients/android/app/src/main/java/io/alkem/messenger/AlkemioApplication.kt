package io.alkem.messenger

import android.app.Activity
import android.app.Application
import android.os.Bundle
import io.alkem.messenger.core.SharedPrefsLocalPreferencesStore
import io.alkem.messenger.platform.AndroidCallServiceController
import io.alkem.messenger.platform.AndroidSecureStore
import io.alkem.messenger.platform.CallServiceController
import io.alkem.messenger.platform.CallTransport
import io.alkem.messenger.platform.CurrentActivityHolder
import io.alkem.messenger.platform.LiveKitCallTransport
import io.alkem.messenger.platform.NotificationCoordinator
import io.alkem.messenger.platform.PushTokenRegistrar
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import java.io.File

class AlkemioApplication : Application() {
    lateinit var coreDataDir: File
        private set
    lateinit var secureStore: AndroidSecureStore
        private set
    lateinit var localPrefs: SharedPrefsLocalPreferencesStore
        private set
    lateinit var callTransport: CallTransport
        private set
    lateinit var callServiceController: CallServiceController
        private set
    lateinit var pushTokenRegistrar: PushTokenRegistrar
        private set
    val activityHolder: CurrentActivityHolder = CurrentActivityHolder()
    val appScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onCreate() {
        super.onCreate()
        coreDataDir = File(filesDir, "alkemio_core").apply { mkdirs() }
        secureStore = AndroidSecureStore(this)
        localPrefs = SharedPrefsLocalPreferencesStore(this)
        callTransport = LiveKitCallTransport(this)
        callServiceController = AndroidCallServiceController(this)
        pushTokenRegistrar = PushTokenRegistrar(localPrefs)
        NotificationCoordinator.ensureChannels(this)

        registerActivityLifecycleCallbacks(
            object : ActivityLifecycleCallbacks {
                override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                    activityHolder.set(activity)
                }

                override fun onActivityStarted(activity: Activity) {
                    activityHolder.set(activity)
                }

                override fun onActivityResumed(activity: Activity) {
                    activityHolder.set(activity)
                }

                override fun onActivityPaused(activity: Activity) {}
                override fun onActivityStopped(activity: Activity) {}
                override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}

                override fun onActivityDestroyed(activity: Activity) {
                    activityHolder.clearIfMatches(activity)
                }
            },
        )
    }
}
