package io.alkem.messenger.platform

import android.Manifest
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import io.alkem.messenger.MainActivity
import io.alkem.messenger.R
import io.alkem.messenger.design.ClarityStrings

/**
 * Android Foreground Service keeping microphone, camera, and MediaProjection screen-share
 * streams alive while the user switches apps or locks the screen during an active Alkemio call.
 */
class CallForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_LEAVE_CALL -> {
                onLeaveCallRequested?.invoke()
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }
        }

        val roomTitle = intent?.getStringExtra(EXTRA_ROOM_TITLE)?.takeIf { it.isNotBlank() } ?: "Alkemio Call"
        val includeCamera = intent?.getBooleanExtra(EXTRA_INCLUDE_CAMERA, false) ?: false
        val includeScreenShare = intent?.getBooleanExtra(EXTRA_INCLUDE_SCREEN_SHARE, false) ?: false

        NotificationCoordinator.ensureChannels(this)

        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val contentPending = PendingIntent.getActivity(
            this,
            REQUEST_OPEN_CALL,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val leaveIntent = Intent(this, CallForegroundService::class.java).apply {
            action = ACTION_LEAVE_CALL
        }
        val leavePending = PendingIntent.getService(
            this,
            REQUEST_LEAVE_CALL,
            leaveIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val fgsType = resolveForegroundServiceType(
            context = this,
            includeCamera = includeCamera,
            includeScreenShare = includeScreenShare,
        )
        // Android 14+ (API 34 / targetSdk 35) forbids starting a typed FGS without at least one
        // granted runtime FGS type; start() already skips launching when fgsType == 0.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && fgsType == 0) {
            stopSelf()
            return START_NOT_STICKY
        }

        val notification = NotificationCompat.Builder(this, NotificationCoordinator.CHANNEL_ONGOING_CALL)
            .setSmallIcon(R.drawable.ic_clarity_phone)
            .setContentTitle(roomTitle)
            .setContentText(
                if (includeScreenShare) "Sharing screen · Call in progress" else "Call in progress",
            )
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(contentPending)
            .addAction(R.drawable.ic_clarity_phone_off, ClarityStrings.callsLeave, leavePending)
            .build()

        return try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, fgsType)
            START_NOT_STICKY
        } catch (_: Exception) {
            stopSelf()
            START_NOT_STICKY
        }
    }

    companion object {
        private const val NOTIFICATION_ID = 4201
        private const val REQUEST_OPEN_CALL = 4202
        private const val REQUEST_LEAVE_CALL = 4203

        const val ACTION_START = "io.alkem.messenger.action.CALL_SERVICE_START"
        const val ACTION_STOP = "io.alkem.messenger.action.CALL_SERVICE_STOP"
        const val ACTION_LEAVE_CALL = "io.alkem.messenger.action.CALL_SERVICE_LEAVE"
        const val EXTRA_ROOM_TITLE = "extra_room_title"
        const val EXTRA_INCLUDE_CAMERA = "extra_include_camera"
        const val EXTRA_INCLUDE_SCREEN_SHARE = "extra_include_screen_share"

        @Volatile
        var onLeaveCallRequested: (() -> Unit)? = null

        fun resolveForegroundServiceType(
            context: Context,
            includeCamera: Boolean,
            includeScreenShare: Boolean,
        ): Int {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
            var type = 0
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                }
                if (includeCamera &&
                    ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
                    PackageManager.PERMISSION_GRANTED
                ) {
                    type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                }
            }
            if (includeScreenShare) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
            }
            return type
        }

        fun start(
            context: Context,
            roomTitle: String,
            includeCamera: Boolean = false,
            includeScreenShare: Boolean = false,
        ) {
            // Never call startForegroundService when no runtime FGS type is permitted on API 30+;
            // calling stopSelf() without startForeground() triggers Android 14's FGS crash timer.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
                resolveForegroundServiceType(context, includeCamera, includeScreenShare) == 0
            ) {
                return
            }
            runCatching {
                val intent = Intent(context, CallForegroundService::class.java).apply {
                    action = ACTION_START
                    putExtra(EXTRA_ROOM_TITLE, roomTitle)
                    putExtra(EXTRA_INCLUDE_CAMERA, includeCamera)
                    putExtra(EXTRA_INCLUDE_SCREEN_SHARE, includeScreenShare)
                }
                ContextCompat.startForegroundService(context, intent)
            }
        }

        fun stop(context: Context) {
            runCatching {
                val intent = Intent(context, CallForegroundService::class.java).apply {
                    action = ACTION_STOP
                }
                context.startService(intent)
            }
        }
    }
}

interface CallServiceController {
    fun startCallService(roomTitle: String, includeCamera: Boolean, includeScreenShare: Boolean)
    fun stopCallService()
}

class AndroidCallServiceController(
    private val appContext: Context,
) : CallServiceController {
    override fun startCallService(roomTitle: String, includeCamera: Boolean, includeScreenShare: Boolean) {
        CallForegroundService.start(appContext, roomTitle, includeCamera, includeScreenShare)
    }

    override fun stopCallService() {
        CallForegroundService.stop(appContext)
    }
}

object NoopCallServiceController : CallServiceController {
    override fun startCallService(roomTitle: String, includeCamera: Boolean, includeScreenShare: Boolean) {}
    override fun stopCallService() {}
}
