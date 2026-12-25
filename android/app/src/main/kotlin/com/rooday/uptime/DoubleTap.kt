package com.rooday.uptime

/**
 * Finds the second half of a double tap on the widget. A tap can put another button under the
 * finger, such as Stop where Pause was. Times are `elapsedRealtime`; main thread only.
 */
object DoubleTap {
    private const val GAP_MS = 700L

    private var lastMs: Long? = null

    /** Whether a tap at [nowMs] comes too soon after the last one, or after its redraw. */
    fun isSecond(nowMs: Long): Boolean {
        val second = lastMs?.let { nowMs - it < GAP_MS } ?: false
        lastMs = nowMs
        return second
    }

    /** The widget now shows what a tap did. */
    fun redrawn(nowMs: Long) {
        lastMs = nowMs
    }
}
