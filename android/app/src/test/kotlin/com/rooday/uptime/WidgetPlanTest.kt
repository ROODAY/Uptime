package com.rooday.uptime

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class WidgetPlanTest {
    private fun at(min: Long) = min * 60_000L

    private fun frame(atMin: Long, icon: String, endsMin: Long?, state: String = "running") =
        WidgetFrame(
            atMs = at(atMin),
            state = state,
            icon = icon,
            title = icon,
            shortTitle = icon,
            control = "c",
            endsAtMs = endsMin?.let { at(it) },
            leftMs = if (endsMin == null) at(5) else null,
            buttons = emptyList(),
        )

    private val confirming = WidgetPlan(
        once = listOf(frame(0, "sit", 30), frame(30, "stand", 30, "over")),
        repeating = emptyList(),
        periodMs = 0,
    )

    // Sits 30, stands 20, for ever.
    private val automatic = WidgetPlan(
        once = listOf(frame(0, "sit", 30)),
        repeating = listOf(frame(30, "stand", 50), frame(50, "sit", 80)),
        periodMs = at(50),
    )

    private fun WidgetPlan.shown(ms: Long) = at(ms)!!.let { it.icon to it.endsAtMs }

    @Test fun `running until the phase end, then over for good`() {
        assertEquals("running", confirming.at(at(30) - 1)!!.state)
        assertEquals("over", confirming.at(at(30))!!.state)
        assertEquals("stand" to at(30), confirming.shown(at(9_000)))
    }

    @Test fun `automatic phases go round`() {
        assertEquals("sit" to at(30), automatic.shown(at(29)))
        assertEquals("stand" to at(50), automatic.shown(at(30)))
        assertEquals("sit" to at(80), automatic.shown(at(50)))
        assertEquals("sit" to at(80), automatic.shown(at(80) - 1))
        assertEquals("stand" to at(100), automatic.shown(at(80)))
        assertEquals("stand" to at(5_050), automatic.shown(at(5_030)))
    }

    @Test fun `a clock moved back shows the first`() {
        assertEquals("sit" to at(30), confirming.shown(-at(60)))
    }

    @Test fun `a small correction back keeps what was handled`() {
        assertEquals("over", confirming.at(at(30) - 5_000, handledMs = at(30) + 20)!!.state)
        assertEquals("stand" to at(50), at30(automatic, -5_000))
        // Set back by hand: its alarm comes again.
        assertEquals("running", confirming.at(at(20), handledMs = at(30))!!.state)
    }

    private fun at30(plan: WidgetPlan, byMs: Long) =
        plan.at(at(30) + byMs, handledMs = at(30))!!.let { it.icon to it.endsAtMs }

    @Test fun `paused stays`() {
        val paused = WidgetPlan(listOf(frame(3, "sit", null, "paused")), emptyList(), 0)
        assertEquals("sit" to null, paused.shown(at(9_000)))
        assertEquals(at(5), paused.at(at(9_000))!!.leftMs)
    }

    @Test fun `an empty plan shows nothing`() {
        assertNull(WidgetPlan(emptyList(), emptyList(), 0).at(at(1)))
    }
}
