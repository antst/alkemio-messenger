package io.alkem.messenger

import android.app.Activity
import android.app.Application
import android.os.Bundle
import io.alkem.messenger.core.SharedPrefsLocalPreferencesStore
import io.alkem.messenger.platform.AndroidSecureStore
import io.alkem.messenger.platform.CurrentActivityHolder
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
    val activityHolder: CurrentActivityHolder = CurrentActivityHolder()
    val appScope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onCreate() {
        super.onCreate()
        coreDataDir = File(filesDir, "alkemio_core").apply { mkdirs() }
        secureStore = AndroidSecureStore(this)
        localPrefs = SharedPrefsLocalPreferencesStore(this)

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
