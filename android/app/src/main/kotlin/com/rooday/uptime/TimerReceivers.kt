package com.rooday.uptime

import android.app.AlarmManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/** Gets the chain's alarm, and whatever may have broken the chain. */
class ChainReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            null -> AlertChain.onAlarm(context)
            AlarmManager.ACTION_SCHEDULE_EXACT_ALARM_PERMISSION_STATE_CHANGED ->
                AlertChain.arm(context)
            Intent.ACTION_MY_PACKAGE_REPLACED -> {
                AlertChain.repair(context, showMissed = true)
                if (TimerStorage.read(context) == null) {
                    val pending = goAsync()
                    BackgroundTimer.takeOver(context) { pending.finish() }
                }
            }
            Intent.ACTION_BOOT_COMPLETED,
            "android.intent.action.QUICKBOOT_POWERON",
            "com.htc.intent.action.QUICKBOOT_POWERON",
            -> AlertChain.repair(context, showMissed = true)
        }
    }
}

/** Gets taps on an alert's buttons. Dart decides what they do. */
class ButtonReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val atMs = System.currentTimeMillis()
        val control = intent.getStringExtra(AlertNotifier.EXTRA_CONTROL)
        val phaseEndMs = intent.getLongExtra(AlertNotifier.EXTRA_PHASE_END, 0L)
        synchronized(TimerStorage) { AlertNotifier.clearTapped(context, control, phaseEndMs) }
        val pending = goAsync()
        BackgroundTimer.tap(
            context, intent.getStringExtra(AlertNotifier.EXTRA_ACTION), control, phaseEndMs, atMs,
        ) { pending.finish() }
    }
}
