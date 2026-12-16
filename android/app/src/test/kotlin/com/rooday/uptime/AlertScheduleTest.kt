package com.rooday.uptime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class AlertScheduleTest {
    private fun at(min: Long) = min * 60_000L

    private fun alert(
        atMin: Long,
        body: String = "b",
        clearAfterMin: Long? = null,
        phaseEndMin: Long = atMin,
    ) = Alert(
        atMs = at(atMin),
        title = "t",
        body = body,
        icon = "sit",
        channel = "phase_switch",
        clearAfterMs = clearAfterMin?.let { at(it) },
        phaseEndMs = at(phaseEndMin),
        control = "c",
        unitMs = at(1),
        buttons = emptyList(),
    )

    private val warning = alert(25, clearAfterMin = 5, phaseEndMin = 30)

    private val confirming = AlertSchedule(
        once = listOf(warning, alert(30)),
        repeating = listOf(alert(35, body = "You're {over} min over.", phaseEndMin = 30)),
        periodMs = at(5),
        phaseEndMoves = false,
    )

    private val warningOnly = AlertSchedule(listOf(warning), emptyList(), 0L, false)

    private val automatic = AlertSchedule(
        once = listOf(alert(25, clearAfterMin = 5, phaseEndMin = 30), alert(30, clearAfterMin = 30)),
        repeating = listOf(
            alert(55, clearAfterMin = 5, phaseEndMin = 60),
            alert(60, clearAfterMin = 30),
        ),
        periodMs = at(30),
        phaseEndMoves = true,
    )

    @Test fun `nudges go on for ever`() { assertEquals(at(1005), confirming.nextAfter(at(1000))) }
    @Test fun `a gap gives only the latest`() { assertEquals(at(3000), confirming.due(at(3000), at(0))!!.atMs) }
    @Test fun `nothing is due twice`() { assertNull(confirming.due(at(40), at(40))) }
    @Test fun `a clock moved back does not silence alerts`() { assertEquals(at(30), confirming.due(at(30), at(600))!!.atMs) }
    @Test fun `a small correction back doesn't repeat an alert`() {
        // Shown at 35:00, then the clock is corrected from 35:01 to 34:59.
        val shown = at(35)
        assertEquals(at(40), confirming.nextAfter(at(35) - 1_000, shown))
        assertNull(confirming.due(at(35), shown + 10))
        // One still to come is kept.
        assertEquals(at(35), confirming.nextAfter(at(35) - 2_000, at(30)))
        assertEquals(at(35), confirming.due(at(35), at(30))!!.atMs)
    }
    @Test fun `a clock moved back brings the next alert on the new time`() {
        assertEquals(at(35), confirming.nextAfter(at(32), at(600)))
        assertEquals(at(40), confirming.nextAfter(at(35) - 60_000, at(35)))
        assertEquals(at(35), confirming.nextAfter(at(35) - 60_001, at(35)))
    }
    @Test fun `a stale warning is skipped`() { assertNull(warningOnly.due(at(31), at(0))) }
    @Test fun `nudge text counts from the phase end`() { assertEquals("You're 11 min over.", confirming.due(at(41), at(35))!!.bodyAt(at(41))) }
    @Test fun `automatic phase ends move with each round`() { assertEquals(at(120), automatic.due(at(120), at(119))!!.phaseEndMs) }
    @Test fun `nothing is next once a plain list ends`() { assertNull(warningOnly.nextAfter(at(31))) }

    @Test fun `over is at least one`() { assertEquals("You're 1 min over.", confirming.repeating[0].bodyAt(at(30))) }
    @Test fun `a warning is stale exactly when its time is up`() {
        assertEquals(at(25), warningOnly.due(at(29), at(0))!!.atMs)
        assertNull(warningOnly.due(at(30), at(0)))
    }
    @Test fun `a long gap is answered by division`() {
        val far = at(60L * 24 * 365 * 1000)
        assertEquals(far + at(5), confirming.nextAfter(far))
        assertEquals(far, confirming.due(far, at(0))!!.atMs)
    }
}
