package io.alkem.messenger.platform

import android.content.Intent
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import uniffi.alkemio_ffi.FfiCallLayoutMode
import uniffi.alkemio_ffi.FfiCallLayoutTransition
import uniffi.alkemio_ffi.FfiCallSurfaceMode
import uniffi.alkemio_ffi.FfiRoomKind

enum class CallAudioRoute(val label: String) {
    Speaker("Speaker"),
    Earpiece("Phone earpiece"),
    Bluetooth("Bluetooth"),
    WiredHeadset("Wired headset"),
}

data class CallParticipantSnapshot(
    val id: String,
    val displayName: String,
    val avatarMxc: String? = null,
    val avatarMonogram: String = "?",
    val avatarColorIndex: UByte = 0u,
    val isLocal: Boolean = false,
    val isSpeaking: Boolean = false,
    val isMuted: Boolean = false,
    val hasCamera: Boolean = false,
    val hasScreenShare: Boolean = false,
)

sealed class CallTransportEvent {
    data object Connected : CallTransportEvent()
    data object Reconnecting : CallTransportEvent()
    data object Reconnected : CallTransportEvent()
    data class Disconnected(val reason: String?) : CallTransportEvent()
    data class ParticipantsChanged(val participants: List<CallParticipantSnapshot>) : CallTransportEvent()
    data class AudioRoutesChanged(
        val available: List<CallAudioRoute>,
        val active: CallAudioRoute,
    ) : CallTransportEvent()
    data class Error(val message: String) : CallTransportEvent()
}

/**
 * Clean, mockable media transport contract separating [io.alkem.messenger.core.AlkemioStore]
 * from LiveKit / WebRTC hardware APIs so unit tests and Robolectric Visual QA run headless.
 */
interface CallTransport {
    val supportsLiveCalls: Boolean
    val events: SharedFlow<CallTransportEvent>

    suspend fun connect(
        livekitUrl: String,
        jwt: String,
        enableMic: Boolean,
        enableCamera: Boolean,
    )

    suspend fun setMicEnabled(enabled: Boolean)
    suspend fun setCameraEnabled(enabled: Boolean)
    suspend fun flipCamera()
    suspend fun startScreenShare(mediaProjectionPermissionResultData: Intent)
    suspend fun stopScreenShare()
    fun selectAudioRoute(route: CallAudioRoute)
    fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any)
    fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any)
    fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any)
    suspend fun disconnect()
}

/**
 * Safe headless transport used for Demo Mode and JVM/Robolectric tests without WebRTC hardware.
 */
class NoopCallTransport(
    override val supportsLiveCalls: Boolean = true,
) : CallTransport {
    private val _events = MutableSharedFlow<CallTransportEvent>(extraBufferCapacity = 32)
    override val events: SharedFlow<CallTransportEvent> = _events.asSharedFlow()

    override suspend fun connect(
        livekitUrl: String,
        jwt: String,
        enableMic: Boolean,
        enableCamera: Boolean,
    ) {
        _events.tryEmit(CallTransportEvent.Connected)
    }

    override suspend fun setMicEnabled(enabled: Boolean) {}
    override suspend fun setCameraEnabled(enabled: Boolean) {}
    override suspend fun flipCamera() {}
    override suspend fun startScreenShare(mediaProjectionPermissionResultData: Intent) {}
    override suspend fun stopScreenShare() {}
    override fun selectAudioRoute(route: CallAudioRoute) {
        _events.tryEmit(
            CallTransportEvent.AudioRoutesChanged(
                available = listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece),
                active = route,
            ),
        )
    }
    override fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
    override fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
    override fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {}
    override suspend fun disconnect() {}
}

/**
 * Pure Kotlin mirrors of the Rust `alkemio-ffi` call layout & eligibility functions so unit
 * tests and Compose previews execute identically without requiring native `.so` loading.
 */
object CallContractHelpers {
    fun canStartCallInRoom(roomKind: FfiRoomKind, peerIsAi: Boolean): Boolean {
        if (peerIsAi) return false
        return roomKind == FfiRoomKind.DIRECT || roomKind == FfiRoomKind.GROUP
    }

    fun resolveCallSurface(hasActiveCall: Boolean, stageExpanded: Boolean): FfiCallSurfaceMode = when {
        !hasActiveCall -> FfiCallSurfaceMode.HIDDEN
        stageExpanded -> FfiCallSurfaceMode.STAGE
        else -> FfiCallSurfaceMode.MINIMIZED_CARD
    }

    fun computeCallGridColumns(participantCount: Int, layoutMode: FfiCallLayoutMode): Int {
        if (layoutMode == FfiCallLayoutMode.SHARE_FOCUS) return 1
        return when {
            participantCount <= 1 -> 1
            participantCount <= 4 -> 2
            participantCount <= 9 -> 3
            else -> 4
        }
    }

    fun shouldMirrorVideoRenderer(
        isLocal: Boolean,
        isScreenShare: Boolean,
        isFrontCamera: Boolean,
    ): Boolean = !isScreenShare && isLocal && isFrontCamera

    @Volatile
    private var nativeReconcileUnavailable: Boolean = false

    /**
     * Reconciles call layout mode when screen-sharing starts, changes presenter, or stops.
     * Delegates to Rust `alkemio-ffi` on device and mirrors the exact contract in pure Kotlin
     * when JVM/Robolectric unit tests run without loading native `libalkemio_ffi.so`.
     */
    fun reconcileCallLayoutForScreenShare(
        currentLayout: FfiCallLayoutMode,
        preShareLayout: FfiCallLayoutMode?,
        hadActiveShare: Boolean,
        hasActiveShare: Boolean,
        presenterChanged: Boolean,
    ): FfiCallLayoutTransition {
        if (!nativeReconcileUnavailable) {
            try {
                return uniffi.alkemio_ffi.reconcileCallLayoutForScreenShare(
                    currentLayout = currentLayout,
                    preShareLayout = preShareLayout,
                    hadActiveShare = hadActiveShare,
                    hasActiveShare = hasActiveShare,
                    presenterChanged = presenterChanged,
                )
            } catch (_: LinkageError) {
                nativeReconcileUnavailable = true
            }
        }
        val normalizedPre = preShareLayout?.takeUnless { it == FfiCallLayoutMode.SHARE_FOCUS }
        return if (hasActiveShare) {
            if (!hadActiveShare || presenterChanged) {
                val saved = if (currentLayout == FfiCallLayoutMode.SHARE_FOCUS) normalizedPre else currentLayout
                FfiCallLayoutTransition(
                    layoutMode = FfiCallLayoutMode.SHARE_FOCUS,
                    preShareLayout = saved,
                )
            } else {
                FfiCallLayoutTransition(
                    layoutMode = currentLayout,
                    preShareLayout = normalizedPre,
                )
            }
        } else {
            val nextLayout = if (currentLayout == FfiCallLayoutMode.SHARE_FOCUS) {
                normalizedPre ?: FfiCallLayoutMode.GRID
            } else {
                currentLayout
            }
            FfiCallLayoutTransition(
                layoutMode = nextLayout,
                preShareLayout = null,
            )
        }
    }

    /**
     * Reconciles the active call audio route on live device hot-plug / disconnect:
     * - If the user explicitly pinned a route that is still available, keeps it pinned.
     * - If unpinned and a Bluetooth or Wired/USB headset is available, routes smoothly to it.
     * - If the active route disconnected, falls back cleanly to WiredHeadset / Speaker / Earpiece.
     */
    fun reconcileAudioRoute(
        previousRoute: CallAudioRoute,
        availableRoutes: List<CallAudioRoute>,
        userPinnedRoute: CallAudioRoute?,
    ): CallAudioRoute {
        val safeAvailable = availableRoutes.ifEmpty { listOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece) }
        if (userPinnedRoute != null && userPinnedRoute in safeAvailable) {
            return userPinnedRoute
        }
        if (userPinnedRoute == null) {
            if (CallAudioRoute.Bluetooth in safeAvailable) return CallAudioRoute.Bluetooth
            if (CallAudioRoute.WiredHeadset in safeAvailable) return CallAudioRoute.WiredHeadset
        }
        if (previousRoute in safeAvailable) {
            return previousRoute
        }
        return when {
            CallAudioRoute.Bluetooth in safeAvailable -> CallAudioRoute.Bluetooth
            CallAudioRoute.WiredHeadset in safeAvailable -> CallAudioRoute.WiredHeadset
            CallAudioRoute.Speaker in safeAvailable -> CallAudioRoute.Speaker
            CallAudioRoute.Earpiece in safeAvailable -> CallAudioRoute.Earpiece
            else -> safeAvailable.first()
        }
    }

    fun formatCallElapsedDuration(elapsedSecs: Long): String {
        val safe = elapsedSecs.coerceAtLeast(0L)
        val hours = safe / 3600L
        val mins = (safe % 3600L) / 60L
        val secs = safe % 60L
        return if (hours > 0L) {
            "%d:%02d:%02d".format(hours, mins, secs)
        } else {
            "%02d:%02d".format(mins, secs)
        }
    }
}
