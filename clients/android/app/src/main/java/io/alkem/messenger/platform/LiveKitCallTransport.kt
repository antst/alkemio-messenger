package io.alkem.messenger.platform

import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.alkem.messenger.core.UserFacingError
import io.livekit.android.LiveKit
import io.livekit.android.events.RoomEvent
import io.livekit.android.events.collect
import io.livekit.android.renderer.SurfaceViewRenderer
import io.livekit.android.room.Room
import io.livekit.android.room.participant.Participant
import io.livekit.android.room.track.LocalVideoTrack
import io.livekit.android.room.track.Track
import io.livekit.android.room.track.VideoTrack
import io.livekit.android.room.track.screencapture.ScreenCaptureParams
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicLong

/**
 * Native Android LiveKit call transport wrapping `io.livekit:livekit-android` (`Room`),
 * `AudioManager` communication routing & audio focus, camera flip, and `MediaProjection` screen share.
 */
class LiveKitCallTransport(
    private val appContext: Context,
    audioDispatcher: CoroutineDispatcher = Dispatchers.IO,
) : CallTransport {
    override val supportsLiveCalls: Boolean = true

    private sealed interface AudioRouteOp {
        data class ConfigureInitial(val epoch: Long, val seq: Long, val preferSpeaker: Boolean) : AudioRouteOp
        data class SelectRoute(val epoch: Long, val seq: Long, val route: CallAudioRoute) : AudioRouteOp
        data class ReconcileDevices(val epoch: Long) : AudioRouteOp
        data object ReleaseFocus : AudioRouteOp
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _events = MutableSharedFlow<CallTransportEvent>(extraBufferCapacity = 64)
    override val events: SharedFlow<CallTransportEvent> = _events.asSharedFlow()

    private val audioSessionEpoch = AtomicLong(0L)
    private val routeSelectionSeq = AtomicLong(0L)
    private val audioRouteOps = Channel<AudioRouteOp>(Channel.UNLIMITED)

    private var room: Room? = null
    private var eventCollectorJob: Job? = null
    private var audioFocusRequest: AudioFocusRequest? = null
    private var audioDeviceCallback: AudioDeviceCallback? = null
    // Solely mutated inside the serialized audio worker (`processAudioRouteOp`) to prevent
    // main-thread vs IO-worker races during initial route configuration or rapid taps.
    private var activeAudioRoute: CallAudioRoute = CallAudioRoute.Speaker
    private var userPinnedAudioRoute: CallAudioRoute? = null
    @Volatile
    private var lastKnownAvailableRoutes: List<CallAudioRoute> = listOf(
        CallAudioRoute.Speaker,
        CallAudioRoute.Earpiece,
    )
    private var isFrontCamera: Boolean = true
    private val initializedRenderers = java.util.Collections.newSetFromMap(
        java.util.IdentityHashMap<SurfaceViewRenderer, Boolean>(),
    )
    private val rendererBindings = java.util.IdentityHashMap<SurfaceViewRenderer, Pair<String, Boolean>>()
    private val attachedTracks = java.util.IdentityHashMap<SurfaceViewRenderer, VideoTrack>()

    init {
        scope.launch(audioDispatcher) {
            for (op in audioRouteOps) {
                processAudioRouteOp(op)
            }
        }
    }

    override suspend fun connect(
        livekitUrl: String,
        jwt: String,
        enableMic: Boolean,
        enableCamera: Boolean,
    ) {
        disconnect()
        isFrontCamera = true
        val epoch = audioSessionEpoch.incrementAndGet()
        val seq = routeSelectionSeq.incrementAndGet()
        audioRouteOps.trySend(
            AudioRouteOp.ConfigureInitial(
                epoch = epoch,
                seq = seq,
                preferSpeaker = enableCamera,
            ),
        )
        registerAudioDeviceCallback()

        val lkRoom = withContext(Dispatchers.Main) {
            LiveKit.create(appContext)
        }
        room = lkRoom

        eventCollectorJob = scope.launch {
            lkRoom.events.collect { event ->
                when (event) {
                    is RoomEvent.Connected -> {
                        _events.tryEmit(CallTransportEvent.Connected)
                        rebindAllRenderers(lkRoom)
                        emitParticipantSnapshot(lkRoom)
                    }
                    is RoomEvent.Reconnecting -> {
                        _events.tryEmit(CallTransportEvent.Reconnecting)
                    }
                    is RoomEvent.Reconnected -> {
                        _events.tryEmit(CallTransportEvent.Reconnected)
                        rebindAllRenderers(lkRoom)
                        emitParticipantSnapshot(lkRoom)
                    }
                    is RoomEvent.Disconnected -> {
                        _events.tryEmit(CallTransportEvent.Disconnected(event.reason?.name))
                    }
                    is RoomEvent.ParticipantConnected,
                    is RoomEvent.ParticipantDisconnected,
                    is RoomEvent.TrackSubscribed,
                    is RoomEvent.TrackUnsubscribed,
                    is RoomEvent.TrackPublished,
                    is RoomEvent.TrackUnpublished,
                    is RoomEvent.TrackMuted,
                    is RoomEvent.TrackUnmuted,
                    is RoomEvent.ActiveSpeakersChanged,
                    -> {
                        rebindAllRenderers(lkRoom)
                        emitParticipantSnapshot(lkRoom)
                    }
                    is RoomEvent.FailedToConnect -> {
                        _events.tryEmit(CallTransportEvent.Error(UserFacingError.message(event.error)))
                    }
                    else -> {}
                }
            }
        }

        try {
            lkRoom.connect(url = livekitUrl, token = jwt)
            runCatching { lkRoom.localParticipant.setMicrophoneEnabled(enableMic) }
            if (enableCamera) {
                runCatching { lkRoom.localParticipant.setCameraEnabled(true) }
            }
            _events.tryEmit(CallTransportEvent.Connected)
            rebindAllRenderers(lkRoom)
            emitParticipantSnapshot(lkRoom)
        } catch (e: Exception) {
            disconnect()
            throw e
        }
    }

    override suspend fun setMicEnabled(enabled: Boolean) {
        val lkRoom = room ?: return
        lkRoom.localParticipant.setMicrophoneEnabled(enabled)
        emitParticipantSnapshot(lkRoom)
    }

    override suspend fun setCameraEnabled(enabled: Boolean) {
        val lkRoom = room ?: return
        lkRoom.localParticipant.setCameraEnabled(enabled)
        rebindAllRenderers(lkRoom)
        emitParticipantSnapshot(lkRoom)
    }

    override suspend fun flipCamera() {
        val lkRoom = room ?: return
        val videoTrack = lkRoom.localParticipant
            .getTrackPublication(Track.Source.CAMERA)
            ?.track as? LocalVideoTrack
            ?: return
        videoTrack.switchCamera()
        isFrontCamera = !isFrontCamera
        rebindAllRenderers(lkRoom)
    }

    override suspend fun startScreenShare(mediaProjectionPermissionResultData: Intent) {
        val lkRoom = room ?: return
        lkRoom.localParticipant.setScreenShareEnabled(
            enabled = true,
            screenCaptureParams = ScreenCaptureParams(mediaProjectionPermissionResultData),
        )
        rebindAllRenderers(lkRoom)
        emitParticipantSnapshot(lkRoom)
    }

    override suspend fun stopScreenShare() {
        val lkRoom = room ?: return
        runCatching { lkRoom.localParticipant.setScreenShareEnabled(false) }
        rebindAllRenderers(lkRoom)
        emitParticipantSnapshot(lkRoom)
    }

    override fun selectAudioRoute(route: CallAudioRoute) {
        val epoch = audioSessionEpoch.get()
        val seq = routeSelectionSeq.incrementAndGet()
        // Optimistically update the UI immediately so Bluetooth/BLE routing never stalls the main thread.
        val optimisticAvailable = if (route in lastKnownAvailableRoutes) {
            lastKnownAvailableRoutes
        } else {
            lastKnownAvailableRoutes + route
        }
        _events.tryEmit(
            CallTransportEvent.AudioRoutesChanged(
                available = optimisticAvailable,
                active = route,
            ),
        )
        audioRouteOps.trySend(AudioRouteOp.SelectRoute(epoch = epoch, seq = seq, route = route))
    }

    override fun attachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {
        val surfaceRenderer = renderer as? SurfaceViewRenderer ?: return
        rendererBindings[surfaceRenderer] = participantId to isScreenShare
        val lkRoom = room ?: return
        rebindRenderer(lkRoom, surfaceRenderer, participantId, isScreenShare)
    }

    override fun detachVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {
        val surfaceRenderer = renderer as? SurfaceViewRenderer ?: return
        rendererBindings.remove(surfaceRenderer)
        attachedTracks.remove(surfaceRenderer)?.let { prevTrack ->
            runCatching { prevTrack.removeRenderer(surfaceRenderer) }
        }
        val lkRoom = room ?: return
        val track = resolveVideoTrack(lkRoom, participantId, isScreenShare)
        runCatching { track?.removeRenderer(surfaceRenderer) }
    }

    override fun detachAndReleaseVideoRenderer(participantId: String, isScreenShare: Boolean, renderer: Any) {
        val surfaceRenderer = renderer as? SurfaceViewRenderer ?: return
        detachVideoRenderer(participantId, isScreenShare, surfaceRenderer)
        initializedRenderers.remove(surfaceRenderer)
        runCatching { surfaceRenderer.release() }
    }

    override suspend fun disconnect() {
        eventCollectorJob?.cancel()
        eventCollectorJob = null
        audioSessionEpoch.incrementAndGet()
        routeSelectionSeq.incrementAndGet()
        isFrontCamera = true
        unregisterAudioDeviceCallback()
        val current = room
        room = null
        attachedTracks.forEach { (surfaceRenderer, track) ->
            runCatching { track.removeRenderer(surfaceRenderer) }
        }
        attachedTracks.clear()
        rendererBindings.clear()
        initializedRenderers.clear()
        if (current != null) {
            runCatching { current.disconnect() }
            runCatching { current.release() }
        }
        audioRouteOps.trySend(AudioRouteOp.ReleaseFocus)
    }

    internal fun closeAudioWorkerForTest() {
        audioRouteOps.close()
    }

    private fun rebindAllRenderers(lkRoom: Room) {
        rendererBindings.entries.toList().forEach { (surfaceRenderer, binding) ->
            rebindRenderer(lkRoom, surfaceRenderer, binding.first, binding.second)
        }
    }

    private fun rebindRenderer(
        lkRoom: Room,
        surfaceRenderer: SurfaceViewRenderer,
        participantId: String,
        isScreenShare: Boolean,
    ) {
        if (initializedRenderers.add(surfaceRenderer)) {
            runCatching { lkRoom.initVideoRenderer(surfaceRenderer) }
        }
        val localIdentity = lkRoom.localParticipant.identity?.value
        val isLocal = participantId == localIdentity || participantId == "local"
        runCatching {
            surfaceRenderer.setMirror(
                CallContractHelpers.shouldMirrorVideoRenderer(
                    isLocal = isLocal,
                    isScreenShare = isScreenShare,
                    isFrontCamera = isFrontCamera,
                ),
            )
        }
        val targetTrack = resolveVideoTrack(lkRoom, participantId, isScreenShare)
        val existingTrack = attachedTracks[surfaceRenderer]
        if (existingTrack === targetTrack) return
        if (existingTrack != null) {
            runCatching { existingTrack.removeRenderer(surfaceRenderer) }
            attachedTracks.remove(surfaceRenderer)
        }
        if (targetTrack != null) {
            runCatching {
                targetTrack.addRenderer(surfaceRenderer)
                attachedTracks[surfaceRenderer] = targetTrack
            }
        }
    }

    private fun resolveVideoTrack(
        lkRoom: Room,
        participantId: String,
        isScreenShare: Boolean,
    ): VideoTrack? {
        val source = if (isScreenShare) Track.Source.SCREEN_SHARE else Track.Source.CAMERA
        val localIdentity = lkRoom.localParticipant.identity?.value
        val participant: Participant? = if (participantId == localIdentity || participantId == "local") {
            lkRoom.localParticipant
        } else {
            lkRoom.remoteParticipants.values.firstOrNull {
                it.identity?.value == participantId || it.sid.value == participantId
            }
        }
        return participant?.getTrackPublication(source)?.track as? VideoTrack
    }

    private fun emitParticipantSnapshot(lkRoom: Room) {
        val list = buildList {
            val local = lkRoom.localParticipant
            val localName = local.name?.takeIf { it.isNotBlank() } ?: "You"
            val localId = local.identity?.value ?: "local"
            add(
                CallParticipantSnapshot(
                    id = localId,
                    displayName = localName,
                    avatarMonogram = UserFacingError.participantInitials(localName),
                    avatarColorIndex = 0u,
                    isLocal = true,
                    isSpeaking = local.isSpeaking,
                    isMuted = !local.isMicrophoneEnabled,
                    hasCamera = local.isCameraEnabled,
                    hasScreenShare = local.isScreenShareEnabled,
                ),
            )
            lkRoom.remoteParticipants.values.forEachIndexed { idx, remote ->
                val id = remote.identity?.value ?: remote.sid.value
                val name = remote.name?.trim().orEmpty()
                val camPub = remote.getTrackPublication(Track.Source.CAMERA)
                val screenPub = remote.getTrackPublication(Track.Source.SCREEN_SHARE)
                add(
                    CallParticipantSnapshot(
                        id = id,
                        displayName = name,
                        avatarMonogram = UserFacingError.participantInitials(name.ifBlank { "Participant" }),
                        avatarColorIndex = ((idx + 1) % 8).toUByte(),
                        isLocal = false,
                        isSpeaking = remote.isSpeaking,
                        isMuted = !remote.isMicrophoneEnabled,
                        hasCamera = camPub?.subscribed == true && !camPub.muted,
                        hasScreenShare = screenPub?.subscribed == true && !screenPub.muted,
                    ),
                )
            }
        }
        _events.tryEmit(CallTransportEvent.ParticipantsChanged(list))
    }

    private fun processAudioRouteOp(op: AudioRouteOp) {
        val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        when (op) {
            is AudioRouteOp.ConfigureInitial -> {
                if (audioSessionEpoch.get() != op.epoch) return
                requestCallAudioFocus(audioManager)
                userPinnedAudioRoute = null
                val available = discoverAvailableAudioRoutes(audioManager)
                lastKnownAvailableRoutes = available
                if (audioSessionEpoch.get() != op.epoch) return
                // If user already tapped a route while initial setup was queued, let SelectRoute apply it.
                if (routeSelectionSeq.get() != op.seq) return
                val preferred = when {
                    available.contains(CallAudioRoute.Bluetooth) -> CallAudioRoute.Bluetooth
                    available.contains(CallAudioRoute.WiredHeadset) -> CallAudioRoute.WiredHeadset
                    op.preferSpeaker -> CallAudioRoute.Speaker
                    else -> CallAudioRoute.Earpiece
                }
                activeAudioRoute = preferred
                applyAudioRoute(audioManager, preferred)
                if (audioSessionEpoch.get() == op.epoch && routeSelectionSeq.get() == op.seq) {
                    _events.tryEmit(CallTransportEvent.AudioRoutesChanged(available = available, active = preferred))
                }
            }
            is AudioRouteOp.SelectRoute -> {
                if (audioSessionEpoch.get() != op.epoch || routeSelectionSeq.get() != op.seq) return
                val available = discoverAvailableAudioRoutes(audioManager)
                lastKnownAvailableRoutes = available
                if (audioSessionEpoch.get() != op.epoch || routeSelectionSeq.get() != op.seq) return
                if (op.route !in available) {
                    userPinnedAudioRoute = null
                    reconcileAndEmitAudioRoute(audioManager, op.epoch)
                    return
                }
                userPinnedAudioRoute = op.route
                activeAudioRoute = op.route
                applyAudioRoute(audioManager, op.route)
                if (audioSessionEpoch.get() == op.epoch && routeSelectionSeq.get() == op.seq) {
                    _events.tryEmit(
                        CallTransportEvent.AudioRoutesChanged(
                            available = available,
                            active = op.route,
                        ),
                    )
                }
            }
            is AudioRouteOp.ReconcileDevices -> {
                if (audioSessionEpoch.get() != op.epoch) return
                reconcileAndEmitAudioRoute(audioManager, op.epoch)
            }
            AudioRouteOp.ReleaseFocus -> {
                userPinnedAudioRoute = null
                activeAudioRoute = CallAudioRoute.Speaker
                releaseCallAudioFocus(audioManager)
            }
        }
    }

    private fun requestCallAudioFocus(audioManager: AudioManager) {
        runCatching {
            audioManager.mode = AudioManager.MODE_IN_COMMUNICATION
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attrs)
                .setOnAudioFocusChangeListener { }
                .build()
            audioFocusRequest = req
            audioManager.requestAudioFocus(req)
        }
    }

    private fun releaseCallAudioFocus(audioManager: AudioManager) {
        runCatching {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            audioFocusRequest = null
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audioManager.clearCommunicationDevice()
            } else {
                @Suppress("DEPRECATION")
                audioManager.isSpeakerphoneOn = false
            }
            audioManager.mode = AudioManager.MODE_NORMAL
        }
    }

    private fun registerAudioDeviceCallback() {
        unregisterAudioDeviceCallback()
        val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        val callback = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                audioRouteOps.trySend(AudioRouteOp.ReconcileDevices(epoch = audioSessionEpoch.get()))
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                audioRouteOps.trySend(AudioRouteOp.ReconcileDevices(epoch = audioSessionEpoch.get()))
            }
        }
        audioDeviceCallback = callback
        runCatching {
            audioManager.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper()))
        }
    }

    private fun unregisterAudioDeviceCallback() {
        val cb = audioDeviceCallback ?: return
        audioDeviceCallback = null
        val audioManager = appContext.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        runCatching { audioManager.unregisterAudioDeviceCallback(cb) }
    }

    private fun reconcileAndEmitAudioRoute(audioManager: AudioManager, epoch: Long) {
        val available = discoverAvailableAudioRoutes(audioManager)
        lastKnownAvailableRoutes = available
        if (audioSessionEpoch.get() != epoch) return
        val pinned = userPinnedAudioRoute
        if (pinned != null && pinned !in available) {
            userPinnedAudioRoute = null
        }
        val nextRoute = CallContractHelpers.reconcileAudioRoute(
            previousRoute = activeAudioRoute,
            availableRoutes = available,
            userPinnedRoute = userPinnedAudioRoute,
        )
        if (nextRoute != activeAudioRoute) {
            activeAudioRoute = nextRoute
            applyAudioRoute(audioManager, nextRoute)
        }
        if (audioSessionEpoch.get() == epoch) {
            _events.tryEmit(CallTransportEvent.AudioRoutesChanged(available = available, active = activeAudioRoute))
        }
    }

    private fun discoverAvailableAudioRoutes(audioManager: AudioManager): List<CallAudioRoute> {
        val routes = linkedSetOf(CallAudioRoute.Speaker, CallAudioRoute.Earpiece)
        runCatching {
            val devices = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audioManager.availableCommunicationDevices
            } else {
                audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).toList()
            }
            for (device in devices) {
                when (device.type) {
                    AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                    AudioDeviceInfo.TYPE_BLE_HEADSET,
                    -> routes.add(CallAudioRoute.Bluetooth)
                    AudioDeviceInfo.TYPE_WIRED_HEADSET,
                    AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                    AudioDeviceInfo.TYPE_USB_HEADSET,
                    -> routes.add(CallAudioRoute.WiredHeadset)
                }
            }
        }
        return routes.toList()
    }

    private fun applyAudioRoute(audioManager: AudioManager, route: CallAudioRoute) {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val targetTypes = when (route) {
                    CallAudioRoute.Speaker -> setOf(AudioDeviceInfo.TYPE_BUILTIN_SPEAKER)
                    CallAudioRoute.Earpiece -> setOf(AudioDeviceInfo.TYPE_BUILTIN_EARPIECE)
                    CallAudioRoute.Bluetooth -> setOf(
                        AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                        AudioDeviceInfo.TYPE_BLE_HEADSET,
                    )
                    CallAudioRoute.WiredHeadset -> setOf(
                        AudioDeviceInfo.TYPE_WIRED_HEADSET,
                        AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                        AudioDeviceInfo.TYPE_USB_HEADSET,
                    )
                }
                val match = audioManager.availableCommunicationDevices.firstOrNull { it.type in targetTypes }
                if (match != null) {
                    audioManager.setCommunicationDevice(match)
                }
            } else {
                @Suppress("DEPRECATION")
                when (route) {
                    CallAudioRoute.Speaker -> {
                        audioManager.stopBluetoothSco()
                        audioManager.isBluetoothScoOn = false
                        audioManager.isSpeakerphoneOn = true
                    }
                    CallAudioRoute.Bluetooth -> {
                        audioManager.isSpeakerphoneOn = false
                        audioManager.startBluetoothSco()
                        audioManager.isBluetoothScoOn = true
                    }
                    CallAudioRoute.Earpiece, CallAudioRoute.WiredHeadset -> {
                        audioManager.stopBluetoothSco()
                        audioManager.isBluetoothScoOn = false
                        audioManager.isSpeakerphoneOn = false
                    }
                }
            }
        }
    }
}
