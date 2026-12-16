package com.rooday.uptime

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log

/**
 * Keeps one alarm set, for the next alert of the saved schedule. When it goes off the next
 * one is set before anything is shown, so a failure while showing can't break the chain.
 */
object AlertChain {
    private const val TAG = "AlertChain"
    private const val CHAIN_RECEIVER = "com.rooday.uptime.ChainReceiver"
    private const val ALARM_REQUEST = 1
    private const val NEAR_MS = 10_000L

    /** Sets the one alarm, or cancels it if nothing is next. */
    fun arm(context: Context) = synchronized(TimerStorage) {
        arm(context, TimerStorage.read(context), System.currentTimeMillis())
    }

    /** Arms first, then marks handled and shows what is due. */
    fun onAlarm(context: Context) = synchronized(TimerStorage) {
        val now = System.currentTimeMillis()
        val state = TimerStorage.read(context)
        arm(context, state, now)
        deliver(context, state, now)
    }

    /**
     * Sets the alarm again unless the right one is about to go off or just did. With
     * [showMissed], also shows the latest alert that came due unseen.
     */
    fun repair(context: Context, showMissed: Boolean) = synchronized(TimerStorage) {
        val now = System.currentTimeMillis()
        val state = TimerStorage.read(context)
        val next = state?.schedule?.nextAfter(now - NEAR_MS)
        val leaveAlone = next != null && next <= now + NEAR_MS && alarmExists(context)
        if (!leaveAlone) arm(context, state, now)
        if (showMissed) deliver(context, state, now)
    }

    private fun arm(context: Context, state: TimerState?, now: Long) {
        try {
            val at = state?.schedule?.nextAfter(now)
            val alarms = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            if (at == null) {
                pendingIntent(context, PendingIntent.FLAG_NO_CREATE)?.let {
                    alarms.cancel(it)
                    it.cancel()
                }
                return
            }
            val pending = pendingIntent(context, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            val exact = Build.VERSION.SDK_INT < Build.VERSION_CODES.S || alarms.canScheduleExactAlarms()
            if (exact) {
                try {
                    alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
                    return
                } catch (e: SecurityException) {
                    Log.e(TAG, "Exact alarms were refused; using an inexact one", e)
                }
            }
            alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
        } catch (e: Exception) {
            Log.e(TAG, "Could not set the alarm; the next repair tries again", e)
        }
    }

    private fun deliver(context: Context, state: TimerState?, now: Long) {
        try {
            val schedule = state?.schedule ?: return
            val alert = schedule.due(now, state.handledMs) ?: return
            if (TimerStorage.markHandled(context, state.revision, now)) {
                AlertNotifier.show(context, alert)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Could not show the alert", e)
        }
    }

    private fun alarmExists(context: Context) =
        pendingIntent(context, PendingIntent.FLAG_NO_CREATE) != null

    private fun pendingIntent(context: Context, flag: Int): PendingIntent? {
        val intent = Intent().setClassName(context, CHAIN_RECEIVER)
        return PendingIntent.getBroadcast(
            context, ALARM_REQUEST, intent, flag or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
