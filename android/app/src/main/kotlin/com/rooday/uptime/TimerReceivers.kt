package com.rooday.uptime

import android.app.ActivityManager
import android.app.AlarmManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.os.Build
import android.util.Log

/** Gets the chain's alarm, and whatever may have broken the chain. */
class ChainReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            null -> AlertChain.onAlarm(context)
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED ->
                AlertChain.repair(context, showMissed = false, exactJustAllowed = true)
            // Sent for small automatic corrections too.
            Intent.ACTION_TIME_CHANGED -> AlertChain.repair(context, showMissed = false)
            // Start on the widget opens the app while notifications are off.
            NOTIFICATIONS_CHANGED -> TimerWidget.refresh(context)
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                AlertChain.repair(context, showMissed = true)
                takeOverIfNeeded(context)
            }
            Intent.ACTION_BOOT_COMPLETED,
            "android.intent.action.QUICKBOOT_POWERON",
            "com.htc.intent.action.QUICKBOOT_POWERON",
            -> {
                AlertChain.repair(context, showMissed = !afterForceStop(context))
                takeOverIfNeeded(context)
            }
        }
    }

    private companion object {
        /** `NotificationManager.ACTION_APP_BLOCK_STATE_CHANGED`, sent from Android 9. */
        const val NOTIFICATIONS_CHANGED = "android.app.action.APP_BLOCK_STATE_CHANGED"
    }

    /** After an update; on a restart too, in case it failed then. */
    private fun takeOverIfNeeded(context: Context) {
        if (TimerStorage.read(context) != null) return
        val pending = goAsync()
        BackgroundTimer.takeOver(context) { pending.finish() }
    }

    /**
     * From Android 15 an app also gets BOOT_COMPLETED when it first starts after a force stop.
     * That is no restart: what was missed stays missed, only the alarm is set again.
     */
    private fun afterForceStop(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) return false
        return try {
            val activities =
                context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
            activities.getHistoricalProcessStartReasons(1).firstOrNull()?.wasForceStopped() == true
        } catch (e: Exception) {
            Log.e("ChainReceiver", "Could not read why the app started", e)
            false
        }
    }
}

/** Gets taps on the buttons of an alert or the widget. Dart decides what they do. */
class ButtonReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val fromWidget = intent.getBooleanExtra(AlertNotifier.EXTRA_FROM_WIDGET, false)
        if (fromWidget && DoubleTap.isSecond(SystemClock.elapsedRealtime())) return
        val atMs = System.currentTimeMillis()
        val control = intent.getStringExtra(AlertNotifier.EXTRA_CONTROL)
        val phaseEndMs = intent.getLongExtra(AlertNotifier.EXTRA_PHASE_END, 0L)
        synchronized(TimerStorage) { AlertNotifier.clearTapped(context, control, phaseEndMs) }
        val pending = goAsync()
        BackgroundTimer.tap(
            context, intent.getStringExtra(AlertNotifier.EXTRA_ACTION), control, phaseEndMs, atMs,
        ) {
            // A tap that changed nothing was drawn for an older state.
            TimerWidget.refresh(context)
            if (fromWidget) DoubleTap.redrawn(SystemClock.elapsedRealtime())
            pending.finish()
        }
    }
}
