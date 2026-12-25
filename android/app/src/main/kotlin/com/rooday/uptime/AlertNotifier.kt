package com.rooday.uptime

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log

/** Shows the one Uptime alert. Never throws: a missing permission just shows nothing. */
object AlertNotifier {
    private const val TAG = "AlertNotifier"
    const val ALERT_ID = 1
    const val TEST_ID = 999

    private const val WARNING = "phase_warning"
    private const val SWITCH = "phase_switch"
    const val EXTRA_ACTION = "action"
    const val EXTRA_CONTROL = "control"
    const val EXTRA_PHASE_END = "phaseEndMs"

    // Notification.EXTRA_PREFER_SMALL_ICON from Android 17, which otherwise shows the app's icon
    // in place of the small one. Older versions ignore it.
    private const val EXTRA_PREFER_SMALL_ICON = "android.app.preferSmallIcon"
    private const val CONTENT_REQUEST = 2
    private const val BUTTON_REQUEST = 10
    private const val MAX_BUTTONS = 3

    private val warningVibration = longArrayOf(0, 200, 100, 200)
    private val switchVibration = longArrayOf(0, 250, 250, 250)

    private fun manager(context: Context) =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    /** The same ids, names and descriptions as in alpha.8, so people's sound choices stay. */
    fun createChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            val m = manager(context)
            m.createNotificationChannel(
                channel(WARNING, "Phase Warning", "Warn before phase ends", warningVibration)
            )
            m.createNotificationChannel(
                channel(SWITCH, "Phase Switch", "Notify when phase switches", switchVibration)
            )
        } catch (e: Exception) {
            // On Android 8+ a notification whose channel doesn't exist is not shown at all.
            Log.e(TAG, "Could not create the notification channels", e)
        }
    }

    private fun channel(id: String, name: String, description: String, vibration: LongArray) =
        NotificationChannel(id, name, NotificationManager.IMPORTANCE_HIGH).apply {
            this.description = description
            enableVibration(true)
            vibrationPattern = vibration
        }

    fun show(context: Context, alert: Alert) {
        try {
            createChannels(context)
            val now = System.currentTimeMillis()
            val builder = builder(context, alert.channel)
                .setSmallIcon(iconFor(alert.icon))
                .setLargeIcon(pictureFor(alert.icon)?.let { Icon.createWithResource(context, it) })
                .setContentTitle(alert.title)
                .setContentText(alert.bodyAt(now))
                .setContentIntent(contentIntent(context))
                .setAutoCancel(true)
                // Replacing the alert must sound again.
                .setOnlyAlertOnce(false)
                .setWhen(alert.atMs)
                .addExtras(Bundle().apply {
                    putString(EXTRA_CONTROL, alert.control)
                    putLong(EXTRA_PHASE_END, alert.phaseEndMs)
                    putBoolean(EXTRA_PREFER_SMALL_ICON, true)
                })
            alert.clearAfterMs?.let { clearAfter ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    builder.setTimeoutAfter((clearAfter - (now - alert.atMs)).coerceAtLeast(1L))
                }
            }
            alert.buttons.take(MAX_BUTTONS).forEachIndexed { i, b ->
                builder.addAction(
                    Notification.Action.Builder(
                        Icon.createWithResource(context, iconFor(alert.icon)),
                        b.label,
                        buttonIntent(context, i, b, alert),
                    ).build()
                )
            }
            notify(context, ALERT_ID, builder.build())
        } catch (e: Exception) {
            Log.e(TAG, "Could not show the alert", e)
        }
    }

    fun clear(context: Context) {
        try {
            manager(context).cancel(ALERT_ID)
        } catch (e: Exception) {
            Log.e(TAG, "Could not clear the alert", e)
        }
    }

    /**
     * Clears the alert whose button was tapped. One that has replaced it since stays, so the
     * second tap of a double tap doesn't remove the alert the first one led to.
     */
    fun clearTapped(context: Context, control: String?, phaseEndMs: Long) {
        try {
            val shown = manager(context).activeNotifications.find { it.id == ALERT_ID } ?: return
            val extras = shown.notification.extras
            if (extras.getString(EXTRA_CONTROL) == control &&
                extras.getLong(EXTRA_PHASE_END) == phaseEndMs
            ) {
                clear(context)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Could not clear the tapped alert", e)
        }
    }

    /** False if it could not be shown, for example without notification permission. */
    fun showTest(context: Context, title: String, body: String): Boolean = try {
        createChannels(context)
        val n = builder(context, SWITCH)
            .setSmallIcon(R.drawable.ic_stat_notify)
            .setContentTitle(title)
            .setContentText(body)
            .setContentIntent(contentIntent(context))
            .setAutoCancel(true)
            .build()
        notify(context, TEST_ID, n)
    } catch (e: Exception) {
        Log.e(TAG, "Could not show the test notification", e)
        false
    }

    private fun notify(context: Context, id: Int, notification: Notification): Boolean {
        val m = manager(context)
        if (!m.areNotificationsEnabled()) return false
        m.notify(id, notification)
        return true
    }

    @Suppress("DEPRECATION")
    private fun builder(context: Context, channel: String): Notification.Builder {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            return Notification.Builder(context, channel)
        }
        // Before Android 8 there are no channels: priority and vibration are set here.
        return Notification.Builder(context)
            .setPriority(Notification.PRIORITY_HIGH)
            .setDefaults(Notification.DEFAULT_SOUND)
            .setVibrate(if (channel == WARNING) warningVibration else switchVibration)
    }

    private fun iconFor(icon: String) = when (icon) {
        "sit" -> R.drawable.ic_stat_sit
        "stand" -> R.drawable.ic_stat_stand
        "walk" -> R.drawable.ic_stat_walk
        else -> R.drawable.ic_stat_notify
    }

    private fun pictureFor(icon: String) = when (icon) {
        "sit" -> R.drawable.phase_sit
        "stand" -> R.drawable.phase_stand
        "walk" -> R.drawable.phase_walk
        else -> null
    }

    private fun contentIntent(context: Context): PendingIntent {
        val intent = Intent(context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        return PendingIntent.getActivity(
            context, CONTENT_REQUEST, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /**
     * The tap time is left out: the receiver adds it. The data makes the intent this button's
     * and this alert's own; otherwise a newer alert would change what a button still on screen
     * sends. A warning and the phase-over alert after it differ only in their buttons.
     */
    private fun buttonIntent(
        context: Context,
        index: Int,
        button: AlertButton,
        alert: Alert,
    ): PendingIntent {
        val intent = Intent(context, ButtonReceiver::class.java)
            .setData(
                Uri.fromParts("uptime", "${button.id}/${alert.control}/${alert.phaseEndMs}", null)
            )
            .addFlags(Intent.FLAG_RECEIVER_FOREGROUND)
            .putExtra(EXTRA_ACTION, button.id)
            .putExtra(EXTRA_CONTROL, alert.control)
            .putExtra(EXTRA_PHASE_END, alert.phaseEndMs)
        return PendingIntent.getBroadcast(
            context, BUTTON_REQUEST + index, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
