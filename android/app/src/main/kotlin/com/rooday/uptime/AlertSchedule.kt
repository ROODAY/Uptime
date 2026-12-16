package com.rooday.uptime

// Plain Kotlin on purpose (no Android or org.json types), so JUnit can test it. The rules
// mirror lib/timer/alert_schedule.dart: Dart plans the schedule, this only walks it.

data class AlertButton(val id: String, val label: String)

data class Alert(
    val atMs: Long,
    val title: String,
    /** May contain `{over}`. */
    val body: String,
    /** `sit`, `stand` or `walk`. */
    val icon: String,
    val channel: String,
    /** Null: stays until answered or replaced. */
    val clearAfterMs: Long?,
    val phaseEndMs: Long,
    val control: String,
    /** One minute, or one second in seconds mode. */
    val unitMs: Long,
    val buttons: List<AlertButton>,
) {
    /** [body] with `{over}` as the whole units since [phaseEndMs], at least 1. */
    fun bodyAt(nowMs: Long): String {
        val over = (nowMs - phaseEndMs) / unitMs.coerceAtLeast(1L)
        return body.replace("{over}", over.coerceAtLeast(1L).toString())
    }

    internal fun shifted(byMs: Long, movePhaseEnd: Boolean) = copy(
        atMs = atMs + byMs,
        phaseEndMs = if (movePhaseEnd) phaseEndMs + byMs else phaseEndMs,
    )

    internal fun staleAt(nowMs: Long) = clearAfterMs != null && atMs + clearAfterMs <= nowMs
}

/** The alarm last set. It may have gone off or been lost since. */
data class SetAlarm(val atMs: Long, val exact: Boolean)

data class Repair(val arm: Boolean, val deliver: Boolean)

/**
 * What to do to get the chain going again: set the alarm, and show the latest alert that is due
 * and hasn't been shown. [alarm] is null if none was set or it is known to be gone. [nextMs] is
 * the next alert's time.
 *
 * Android drops exact alarms when they are no longer allowed, so with [exactJustAllowed] too an
 * exact one is gone. An alert whose alarm is still to come, only late, must not be skipped. One
 * whose alarm was lost stays missed, unless [showMissed].
 */
fun planRepair(
    alarm: SetAlarm?,
    nextMs: Long?,
    nowMs: Long,
    exactAllowed: Boolean,
    exactJustAllowed: Boolean,
    showMissed: Boolean,
): Repair {
    val pending = alarm?.takeUnless { it.exact && (exactJustAllowed || !exactAllowed) }
    // Android postpones an alarm set only seconds ahead, so leave that one alone.
    val aboutToGoOff = pending != null && pending.atMs == nextMs &&
        nextMs <= nowMs + NEAR_MS && pending.exact == exactAllowed
    val late = pending != null && pending.atMs <= nowMs
    return Repair(arm = !aboutToGoOff, deliver = showMissed || late)
}

private const val NEAR_MS = 10_000L

/**
 * The alerts to come: some once, then some that go round for ever. Repetition `k >= 0` of a
 * [repeating] alert is at `atMs + k * periodMs`, with the phase end moved the same way if
 * [phaseEndMoves].
 */
data class AlertSchedule(
    val once: List<Alert>,
    val repeating: List<Alert>,
    val periodMs: Long,
    val phaseEndMoves: Boolean,
) {
    /**
     * Latest alert due after [handledMs] and by [nowMs] that has not gone stale. A
     * [handledMs] after [nowMs] (the clock moved back) is ignored.
     */
    fun due(nowMs: Long, handledMs: Long): Alert? {
        val from = if (handledMs > nowMs) null else handledMs
        val found = mutableListOf<Alert>()
        for (a in once) {
            if (a.atMs <= nowMs && (from == null || a.atMs > from)) found.add(a)
        }
        if (periodMs > 0) {
            for (a in repeating) {
                if (a.atMs > nowMs) continue
                val k = (nowMs - a.atMs) / periodMs
                val latest = a.shifted(periodMs * k, phaseEndMoves)
                if (from == null || latest.atMs > from) found.add(latest)
            }
        }
        return found.sortedByDescending { it.atMs }.firstOrNull { !it.staleAt(nowMs) }
    }

    /** The first alert time after [nowMs], or null if there is none. */
    fun nextAfter(nowMs: Long): Long? {
        var best: Long? = null
        for (a in once) {
            if (a.atMs > nowMs && (best == null || a.atMs < best)) best = a.atMs
        }
        if (periodMs > 0) {
            for (a in repeating) {
                val k = if (a.atMs > nowMs) 0L else (nowMs - a.atMs) / periodMs + 1
                val t = a.atMs + periodMs * k
                if (best == null || t < best) best = t
            }
        }
        return best
    }
}
