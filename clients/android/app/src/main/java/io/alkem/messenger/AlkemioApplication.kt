package io.alkem.messenger

import android.app.Application
import io.alkem.messenger.core.SharedPrefsLocalPreferencesStore
import io.alkem.messenger.platform.AndroidSecureStore
import java.io.File

class AlkemioApplication : Application() {
    lateinit var coreDataDir: File
        private set
    lateinit var secureStore: AndroidSecureStore
        private set
    lateinit var localPrefs: SharedPrefsLocalPreferencesStore
        private set

    override fun onCreate() {
        super.onCreate()
        coreDataDir = File(filesDir, "alkemio_core").apply { mkdirs() }
        secureStore = AndroidSecureStore(this)
        localPrefs = SharedPrefsLocalPreferencesStore(this)
    }
}
