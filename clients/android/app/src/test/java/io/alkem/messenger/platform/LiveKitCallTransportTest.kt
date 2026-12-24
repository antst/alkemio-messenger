package io.alkem.messenger.platform

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@OptIn(ExperimentalCoroutinesApi::class)
@RunWith(RobolectricTestRunner::class)
class LiveKitCallTransportTest {

    @Test
    fun audioRouteWorkerSerializesRapidSelectionsAndSkipsSupersededRoutes() {
        val testDispatcher = StandardTestDispatcher()
        runTest(testDispatcher) {
            val context = ApplicationProvider.getApplicationContext<Context>()
            val transport = LiveKitCallTransport(
                appContext = context,
                audioDispatcher = testDispatcher,
            )
            val emitted = mutableListOf<CallAudioRoute>()
            val collectJob = launch(testDispatcher) {
                transport.events.collect { ev ->
                    if (ev is CallTransportEvent.AudioRoutesChanged) {
                        emitted.add(ev.active)
                    }
                }
            }
            runCurrent()

            // Rapidly switch Bluetooth -> Earpiece -> Speaker before the serialized IO worker drains
            transport.selectAudioRoute(CallAudioRoute.Bluetooth)
            transport.selectAudioRoute(CallAudioRoute.Earpiece)
            transport.selectAudioRoute(CallAudioRoute.Speaker)
            runCurrent()

            // Optimistic emissions happen immediately; serialized worker skips superseded selections
            // and settles strictly on Speaker with zero stale Bluetooth/Earpiece regressions.
            assertTrue("Expected at least one route emission", emitted.isNotEmpty())
            assertEquals(CallAudioRoute.Speaker, emitted.last())
            val firstSpeakerIdx = emitted.indexOfFirst { it == CallAudioRoute.Speaker }
            assertTrue(firstSpeakerIdx >= 0)
            assertTrue(
                "No superseded route should emit after Speaker, got $emitted",
                emitted.drop(firstSpeakerIdx).all { it == CallAudioRoute.Speaker },
            )

            collectJob.cancel()
            transport.disconnect()
            transport.closeAudioWorkerForTest()
            advanceUntilIdle()
        }
    }
}
