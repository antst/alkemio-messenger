package io.alkem.messenger.platform

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.alkem.messenger.MainActivity
import io.alkem.messenger.R
import io.alkem.messenger.design.ClarityStrings
import uniffi.alkemio_ffi.FfiAppPreferences

/**
 * Manages Android notification channels (`Messages`, `Incoming Calls`, `Alkemio Activity`),
 * permission gating (`POST_NOTIFICATIONS` on API 33+), and deep-link PendingIntents.
 */
object NotificationCoordinator {
    const val CHANNEL_MESSAGES = "alkemio_messages"
    const val CHANNEL_INCOMING_CALLS = "alkemio_incoming_calls"
    const val CHANNEL_ONGOING_CALL = "alkemio_ongoing_call"
    const val CHANNEL_ACTIVITY = "alkemio_activity"

    const val EXTRA_NOTIFICATION_ROOM_ID = "alkemio_notif_room_id"
    const val EXTRA_NOTIFICATION_URL = "alkemio_notif_url"

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return

        val messages = NotificationChannel(
            CHANNEL_MESSAGES,
            "Messages",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Direct and group chat messages"
        }

        val calls = NotificationChannel(
            CHANNEL_INCOMING_CALLS,
            "Incoming Calls",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Incoming voice and video calls"
        }

        val ongoingCall = NotificationChannel(
            CHANNEL_ONGOING_CALL,
            "Ongoing Call",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Persistent indicator while a call is active"
            setSound(null, null)
            enableVibration(false)
        }

        val activity = NotificationChannel(
            CHANNEL_ACTIVITY,
            "Alkemio Activity",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            description = "Updates from Alkemio spaces, challenges, and posts"
        }

        manager.createNotificationChannels(listOf(messages, calls, ongoingCall, activity))
    }

    fun hasNotificationPermission(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
    }

    fun showMessageNotification(
        context: Context,
        roomId: String,
        title: String,
        body: String,
        prefs: FfiAppPreferences,
        isInActiveCall: Boolean,
    ) {
        if (!prefs.notificationsEnabled || !hasNotificationPermission(context)) return
        ensureChannels(context)

        val tapIntent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_NOTIFICATION_ROOM_ID, roomId)
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            roomId.hashCode(),
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val displayBody = if (prefs.showMessagePreview) body else "New message"
        val builder = NotificationCompat.Builder(context, CHANNEL_MESSAGES)
            .setSmallIcon(R.drawable.ic_clarity_message_circle)
            .setContentTitle(title)
            .setContentText(displayBody)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .setPriority(NotificationCompat.PRIORITY_HIGH)

        if (!prefs.playSound || (isInActiveCall && prefs.muteSoundsInCall)) {
            builder.setSilent(true)
        }

        runCatching {
            NotificationManagerCompat.from(context).notify(roomId.hashCode(), builder.build())
        }
    }

    fun showIncomingCallNotification(
        context: Context,
        roomId: String,
        callId: String,
        callerName: String,
        isVideo: Boolean,
    ) {
        if (!hasNotificationPermission(context)) return
        ensureChannels(context)

        val tapIntent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_NOTIFICATION_ROOM_ID, roomId)
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            callId.hashCode(),
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val notification = NotificationCompat.Builder(context, CHANNEL_INCOMING_CALLS)
            .setSmallIcon(if (isVideo) R.drawable.ic_clarity_video else R.drawable.ic_clarity_phone)
            .setContentTitle(callerName)
            .setContentText(ClarityStrings.callsIncoming.replace("{name}", callerName))
            .setAutoCancel(true)
            .setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setContentIntent(pendingIntent)
            .build()

        runCatching {
            NotificationManagerCompat.from(context).notify(callNotificationId(callId), notification)
        }
    }

    fun showActivityNotification(
        context: Context,
        notificationId: String,
        title: String,
        body: String,
        url: String?,
        prefs: FfiAppPreferences,
    ) {
        if (!prefs.notificationsEnabled || !hasNotificationPermission(context)) return
        ensureChannels(context)

        val tapIntent = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            if (!url.isNullOrBlank()) {
                putExtra(EXTRA_NOTIFICATION_URL, url)
            }
        }
        val pendingIntent = PendingIntent.getActivity(
            context,
            notificationId.hashCode(),
            tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val notification = NotificationCompat.Builder(context, CHANNEL_ACTIVITY)
            .setSmallIcon(R.drawable.ic_clarity_bell)
            .setContentTitle(title)
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(pendingIntent)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .build()

        runCatching {
            NotificationManagerCompat.from(context).notify(notificationId.hashCode(), notification)
        }
    }

    fun cancelCallNotification(context: Context, callId: String) {
        runCatching {
            NotificationManagerCompat.from(context).cancel(callNotificationId(callId))
        }
    }

    fun cancelRoomNotification(context: Context, roomId: String) {
        runCatching {
            NotificationManagerCompat.from(context).cancel(roomId.hashCode())
        }
    }

    private fun callNotificationId(callId: String): Int = 10_000 + (callId.hashCode() and 0x7FFF)
}
