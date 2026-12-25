package com.rooday.uptime

// Plain Kotlin on purpose (no Android or org.json types), so JUnit can test it. Dart plans
// (lib/timer/widget_plan.dart); this only picks what to show now.

data class WidgetFrame(
    val atMs: Long,
    /** `running`, `over` or `paused`. */
    val state: String,
    /** `sit`, `stand` or `walk`. */
    val icon: String,
    val title: String,
    val shortTitle: String,
    val control: String,
    /** Null when paused. */
    val endsAtMs: Long?,
    /** Only when paused. Negative: the time over. */
    val leftMs: Long?,
    val buttons: List<AlertButton>,
) {
    internal fun shifted(byMs: Long) = copy(atMs = atMs + byMs, endsAtMs = endsAtMs?.plus(byMs))
}

/** Some frames once, then some that go round for ever, `k * periodMs` later each time. */
data class WidgetPlan(
    val once: List<WidgetFrame>,
    val repeating: List<WidgetFrame>,
    val periodMs: Long,
) {
    /**
     * The latest frame that has started, or the first one if the clock moved back. After a small
     * correction of the clock no alarm comes again for what was handled ([AlertSchedule.nextAfter]),
     * so its frame stays.
     */
    fun at(clockMs: Long, handledMs: Long = clockMs): WidgetFrame? {
        val nowMs = maxOf(clockMs, handledBy(clockMs, handledMs) ?: clockMs)
        val started = once.filter { it.atMs <= nowMs }.toMutableList()
        if (periodMs > 0) {
            for (f in repeating) {
                if (f.atMs <= nowMs) started.add(f.shifted((nowMs - f.atMs) / periodMs * periodMs))
            }
        }
        return started.maxByOrNull { it.atMs } ?: once.firstOrNull()
    }
}
