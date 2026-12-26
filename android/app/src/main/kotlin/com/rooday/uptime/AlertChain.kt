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

    /**
     * Saves the timer ([TimerStorage.commit]), then sets its alarm, clears the last alert if
     * [clearShown], and shows what has come due since [plannedMs], otherwise [show]. Null if
     * another writer was first; then nothing has changed. [widgetJson] is what the widget shows.
     */
    fun commit(
        context: Context,
        base: Int,
        session: String?,
        scheduleJson: String,
        plannedMs: Long,
        clearShown: Boolean,
        show: Alert?,
        widgetJson: String?,
    ): Int? {
        val revision = synchronized(TimerStorage) {
            val saved = TimerStorage.commit(
                context, base, session, scheduleJson, plannedMs, widgetJson,
            ) ?: return null
            val now = System.currentTimeMillis()
            val state = TimerStorage.read(context)
            arm(context, state, now)
            if (clearShown) AlertNotifier.clear(context)
            deliver(context, state, now, otherwise = show)
            saved
        }
        TimerWidget.refresh(context)
        return revision
    }

    /** Arms first, then marks handled and shows what is due. */
    fun onAlarm(context: Context) {
        synchronized(TimerStorage) {
            val now = System.currentTimeMillis()
            val state = TimerStorage.read(context)
            arm(context, state, now)
            deliver(context, state, now)
        }
        TimerWidget.refresh(context)
    }

    /**
     * Sets the alarm again in case it was lost ([planRepair]). [exactJustAllowed] when Android
     * reports that exact alarms are allowed now. With [showMissed], also shows the latest alert
     * that came due unseen.
     */
    fun repair(
        context: Context,
        showMissed: Boolean,
        exactJustAllowed: Boolean = false,
    ) {
        synchronized(TimerStorage) { repairLocked(context, showMissed, exactJustAllowed) }
        TimerWidget.refresh(context)
    }

    private fun repairLocked(context: Context, showMissed: Boolean, exactJustAllowed: Boolean) {
        val now = System.currentTimeMillis()
        val state = TimerStorage.read(context)
        val plan = planRepair(
            alarm = if (alarmExists(context)) TimerStorage.alarm(context) else null,
            nextMs = nextAlert(state, now),
            handledMs = state?.handledMs,
            nowMs = now,
            exactAllowed = exactAllowed(context),
            exactJustAllowed = exactJustAllowed,
            showMissed = showMissed,
        )
        if (plan.arm) arm(context, state, now)
        if (plan.deliver) deliver(context, state, now)
        if (plan.forgetHandled && state != null) {
            TimerStorage.markHandled(context, state.revision, now)
        }
    }

    private fun nextAlert(state: TimerState?, now: Long) =
        state?.schedule?.nextAfter(now, state.handledMs)

    /** Sets the one alarm, or cancels it if nothing is next. */
    private fun arm(context: Context, state: TimerState?, now: Long) {
        try {
            TimerStorage.saveAlarm(context, setAlarm(context, nextAlert(state, now)))
        } catch (e: Exception) {
            Log.e(TAG, "Could not set the alarm; the next repair tries again", e)
            TimerStorage.saveAlarm(context, null)
        }
    }

    private fun setAlarm(context: Context, at: Long?): SetAlarm? {
        val alarms = alarmManager(context)
        if (at == null) {
            pendingIntent(context, PendingIntent.FLAG_NO_CREATE)?.let {
                alarms.cancel(it)
                it.cancel()
            }
            return null
        }
        val pending = pendingIntent(context, PendingIntent.FLAG_UPDATE_CURRENT) ?: return null
        if (exactAllowed(context)) {
            try {
                alarms.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
                return SetAlarm(at, exact = true)
            } catch (e: SecurityException) {
                Log.e(TAG, "Exact alarms were refused; using an inexact one", e)
            }
        }
        alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pending)
        return SetAlarm(at, exact = false)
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
                // Without buttons the timer switched by itself; otherwise Dart counts it.
                if (alert.buttons.isEmpty()) SwitchCount.add(context, now)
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
