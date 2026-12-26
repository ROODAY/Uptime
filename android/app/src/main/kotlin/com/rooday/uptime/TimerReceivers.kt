package com.rooday.uptime

import android.app.AlarmManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.SystemClock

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
        }
    }

    private companion object {
        /** `NotificationManager.ACTION_APP_BLOCK_STATE_CHANGED`, sent from Android 9. */
        const val NOTIFICATIONS_CHANGED = "android.app.action.APP_BLOCK_STATE_CHANGED"
    }

    /** After an update from a version without its own timer storage. */
    private fun takeOverIfNeeded(context: Context) {
        if (TimerStorage.read(context) != null) return
        val pending = goAsync()
        BackgroundTimer.takeOver(context) { pending.finish() }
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
