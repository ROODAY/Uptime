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
    private const val ALARM_REQUEST = 1
    private const val NEAR_MS = 10_000L

    /**
     * Saves the timer ([TimerStorage.commit]), then sets its alarm, clears the last alert if
     * [clearShown], and shows what has come due since [plannedMs], otherwise [show]. Null if
     * another writer was first; then nothing has changed.
     */
    fun commit(
        context: Context,
        base: Int,
        session: String?,
        scheduleJson: String,
        plannedMs: Long,
        clearShown: Boolean,
        show: Alert?,
    ): Int? = synchronized(TimerStorage) {
        val revision = TimerStorage.commit(context, base, session, scheduleJson, plannedMs)
            ?: return null
        val now = System.currentTimeMillis()
        val state = TimerStorage.read(context)
        arm(context, state, now)
        if (clearShown) AlertNotifier.clear(context)
        deliver(context, state, now, otherwise = show)
        revision
    }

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
     * Sets the alarm again unless the right one is about to go off or just did: Android
     * postpones one set only seconds ahead. Without exact alarms it is always set again, as
     * taking that permission away drops the alarm but not its PendingIntent. With
     * [showMissed], also shows the latest alert that came due unseen.
     */
    fun repair(context: Context, showMissed: Boolean) = synchronized(TimerStorage) {
        val now = System.currentTimeMillis()
        val state = TimerStorage.read(context)
        val next = state?.schedule?.nextAfter(now - NEAR_MS)
        val leaveAlone = next != null && next <= now + NEAR_MS &&
            exactAllowed(context) && alarmExists(context)
        if (!leaveAlone) arm(context, state, now)
        if (showMissed) deliver(context, state, now)
    }

    private fun arm(context: Context, state: TimerState?, now: Long) {
        try {
            val at = state?.schedule?.nextAfter(now)
            val alarms = alarmManager(context)
            if (at == null) {
                pendingIntent(context, PendingIntent.FLAG_NO_CREATE)?.let {
                    alarms.cancel(it)
                    it.cancel()
                }
                return
            }
            val pending = pendingIntent(context, PendingIntent.FLAG_UPDATE_CURRENT) ?: return
            if (exactAllowed(context)) {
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

    private fun deliver(
        context: Context,
        state: TimerState?,
        now: Long,
        otherwise: Alert? = null,
    ) {
        try {
            val schedule = state?.schedule ?: return
            val alert = schedule.due(now, state.handledMs) ?: otherwise ?: return
            if (TimerStorage.markHandled(context, state.revision, now)) {
                AlertNotifier.show(context, alert)
            }
        } catch (e: Exception) {
            Log.e(TAG, "Could not show the alert", e)
        }
    }

    private fun alarmManager(context: Context) =
        context.getSystemService(Context.ALARM_SERVICE) as AlarmManager

    private fun exactAllowed(context: Context) =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            alarmManager(context).canScheduleExactAlarms()

    private fun alarmExists(context: Context) =
        pendingIntent(context, PendingIntent.FLAG_NO_CREATE) != null

    private fun pendingIntent(context: Context, flag: Int): PendingIntent? {
        val intent = Intent(context, ChainReceiver::class.java)
        return PendingIntent.getBroadcast(
            context, ALARM_REQUEST, intent, flag or PendingIntent.FLAG_IMMUTABLE,
        )
    }
}
