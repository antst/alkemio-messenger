package io.alkem.messenger.platform

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

data class AudioPlaybackState(
    val activeItemId: String? = null,
    val isPlaying: Boolean = false,
    val positionMs: Long = 0L,
    val durationMs: Long = 0L,
    val speed: Float = 1.0f,
)

/**
 * Coordinates single-active-player audio & voice-note playback across timeline rows
 * (matching Clarity `1× / 1.5× / 2×` inline players with clean teardown).
 */
class AudioPlaybackManager(
    private val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate),
    private val context: Context? = null,
) {
    private val _state = MutableStateFlow(AudioPlaybackState())
    val state: StateFlow<AudioPlaybackState> = _state.asStateFlow()

    private var mediaPlayer: MediaPlayer? = null
    private var progressJob: Job? = null
    private var audioFocusRequest: AudioFocusRequest? = null

    fun togglePlay(
        itemId: String,
        localPath: String,
        fallbackDurationMs: Long = 0L,
        allowSyntheticDemoFallback: Boolean = false,
        onError: ((String) -> Unit)? = null,
    ) {
        val current = _state.value
        if (current.activeItemId == itemId && mediaPlayer != null) {
            val mp = mediaPlayer ?: return
            if (current.isPlaying) {
                pause()
            } else {
                requestPlaybackAudioFocus()
                runCatching {
                    applyPlaybackSpeed(mp, current.speed)
                    mp.start()
                }
                _state.update { it.copy(isPlaying = true) }
                startProgressLoop()
            }
            return
        }

        stop()
        val file = if (localPath.isNotBlank()) File(localPath) else null
        if (file == null || !file.exists()) {
            if (allowSyntheticDemoFallback) {
                // Synthetic demo playback timer strictly restricted to Demo Mode
                _state.value = AudioPlaybackState(
                    activeItemId = itemId,
                    isPlaying = true,
                    positionMs = 0L,
                    durationMs = fallbackDurationMs.coerceAtLeast(15_000L),
                    speed = current.speed,
                )
                startSyntheticProgressLoop(itemId)
            } else {
                onError?.invoke("Audio file is still downloading or unavailable.")
            }
            return
        }

        var localMp: MediaPlayer? = null
        try {
            requestPlaybackAudioFocus()
            localMp = MediaPlayer().apply {
                setDataSource(localPath)
                prepare()
                applyPlaybackSpeed(this, current.speed)
                setOnCompletionListener {
                    progressJob?.cancel()
                    abandonPlaybackAudioFocus()
                    _state.update { it.copy(isPlaying = false, positionMs = 0L) }
                }
                start()
            }
            mediaPlayer = localMp
            val dur = localMp.duration.toLong().coerceAtLeast(fallbackDurationMs)
            _state.value = AudioPlaybackState(
                activeItemId = itemId,
                isPlaying = true,
                positionMs = 0L,
                durationMs = dur,
                speed = current.speed,
            )
            startProgressLoop()
        } catch (_: Exception) {
            runCatching { localMp?.release() }
            stop()
            onError?.invoke("Could not play this audio message.")
        }
    }

    fun pause() {
        progressJob?.cancel()
        progressJob = null
        mediaPlayer?.let { mp ->
            runCatching { if (mp.isPlaying) mp.pause() }
            val pos = runCatching { mp.currentPosition.toLong() }.getOrDefault(_state.value.positionMs)
            _state.update { it.copy(isPlaying = false, positionMs = pos) }
        } ?: _state.update { it.copy(isPlaying = false) }
        abandonPlaybackAudioFocus()
    }

    fun seekTo(itemId: String, fraction: Float) {
        val current = _state.value
        if (current.activeItemId != itemId) return
        val clamped = fraction.coerceIn(0f, 1f)
        val targetMs = (current.durationMs * clamped).toLong()
        runCatching { mediaPlayer?.seekTo(targetMs.toInt()) }
        _state.update { it.copy(positionMs = targetMs) }
    }

    fun cycleSpeed() {
        val next = when (_state.value.speed) {
            1.0f -> 1.5f
            1.5f -> 2.0f
            else -> 1.0f
        }
        mediaPlayer?.let { mp ->
            if (_state.value.isPlaying) {
                runCatching { applyPlaybackSpeed(mp, next) }
            }
        }
        _state.update { it.copy(speed = next) }
    }

    fun stop() {
        progressJob?.cancel()
        progressJob = null
        mediaPlayer?.let { mp ->
            runCatching { if (mp.isPlaying) mp.stop() }
            runCatching { mp.release() }
        }
        mediaPlayer = null
        abandonPlaybackAudioFocus()
        _state.update { AudioPlaybackState(speed = it.speed) }
    }

    private fun requestPlaybackAudioFocus() {
        val audioManager = context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        runCatching {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attrs)
                .setOnAudioFocusChangeListener { change ->
                    if (change == AudioManager.AUDIOFOCUS_LOSS ||
                        change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
                    ) {
                        pause()
                    }
                }
                .build()
            audioFocusRequest = req
            audioManager.requestAudioFocus(req)
        }
    }

    private fun abandonPlaybackAudioFocus() {
        val audioManager = context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return
        runCatching {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            audioFocusRequest = null
        }
    }

    private fun applyPlaybackSpeed(mp: MediaPlayer, speed: Float) {
        runCatching {
            mp.playbackParams = mp.playbackParams.setSpeed(speed)
        }
    }

    private fun startProgressLoop() {
        progressJob?.cancel()
        progressJob = scope.launch {
            while (isActive) {
                val mp = mediaPlayer ?: break
                val pos = runCatching { mp.currentPosition.toLong() }.getOrDefault(0L)
                val playing = runCatching { mp.isPlaying }.getOrDefault(false)
                _state.update { it.copy(positionMs = pos, isPlaying = playing) }
                if (!playing) break
                delay(120L)
            }
        }
    }

    private fun startSyntheticProgressLoop(itemId: String) {
        progressJob?.cancel()
        progressJob = scope.launch {
            while (isActive) {
                delay(150L)
                val cur = _state.value
                if (cur.activeItemId != itemId || !cur.isPlaying) break
                val step = (150L * cur.speed).toLong()
                val nextPos = cur.positionMs + step
                if (nextPos >= cur.durationMs) {
                    _state.update { it.copy(isPlaying = false, positionMs = 0L) }
                    break
                } else {
                    _state.update { it.copy(positionMs = nextPos) }
                }
            }
        }
    }
}

data class RecordedVoiceNote(
    val file: File,
    val mimeType: String,
    val durationMs: Long,
)

/**
 * Records AAC/M4A voice notes into app cache using Android [MediaRecorder] with clean
 * start / stop / cancel lifecycle and zero resource leaks.
 */
class VoiceNoteRecorder(
    private val context: Context,
) {
    private var recorder: MediaRecorder? = null
    private var outputFile: File? = null
    private var startedAtMs: Long = 0L

    fun startRecording(): Boolean {
        cancelRecording()
        val dir = File(context.cacheDir, "voice_notes").apply { mkdirs() }
        val file = File(dir, "voice-${UUID.randomUUID()}.m4a")
        var localRec: MediaRecorder? = null
        return try {
            localRec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(context)
            } else {
                @Suppress("DEPRECATION")
                MediaRecorder()
            }
            localRec.apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioEncodingBitRate(64_000)
                setAudioSamplingRate(44_100)
                setOutputFile(file.absolutePath)
                prepare()
                start()
            }
            recorder = localRec
            outputFile = file
            startedAtMs = System.currentTimeMillis()
            true
        } catch (_: Exception) {
            runCatching { localRec?.release() }
            file.delete()
            cancelRecording()
            false
        }
    }

    fun stopRecording(): RecordedVoiceNote? {
        val rec = recorder ?: return null
        val file = outputFile
        val elapsed = (System.currentTimeMillis() - startedAtMs).coerceAtLeast(500L)
        recorder = null
        outputFile = null
        return try {
            rec.stop()
            rec.release()
            if (file != null && file.exists() && file.length() > 0L) {
                RecordedVoiceNote(file = file, mimeType = "audio/mp4", durationMs = elapsed)
            } else {
                file?.delete()
                null
            }
        } catch (_: Exception) {
            runCatching { rec.release() }
            file?.delete()
            null
        }
    }

    fun cancelRecording() {
        val rec = recorder
        val file = outputFile
        recorder = null
        outputFile = null
        if (rec != null) {
            runCatching { rec.stop() }
            runCatching { rec.release() }
        }
        file?.delete()
    }
}
