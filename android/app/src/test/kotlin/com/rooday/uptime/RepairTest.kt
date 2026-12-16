package com.rooday.uptime

import org.junit.Assert.assertEquals
import org.junit.Test

class RepairTest {
    private val now = 1_000_000L
    private val soon = now + 5_000
    private val later = now + 300_000

    private fun plan(
        alarm: SetAlarm?,
        nextMs: Long?,
        exactAllowed: Boolean = true,
        exactJustAllowed: Boolean = false,
        showMissed: Boolean = false,
    ) = planRepair(alarm, nextMs, now, exactAllowed, exactJustAllowed, showMissed)

    @Test fun `an alarm about to go off is left alone`() {
        assertEquals(Repair(arm = false, deliver = false), plan(SetAlarm(soon, true), soon))
        assertEquals(
            Repair(arm = false, deliver = false),
            plan(SetAlarm(soon, false), soon, exactAllowed = false),
        )
    }

    @Test fun `any other alarm is set again`() {
        val arm = Repair(arm = true, deliver = false)
        assertEquals(arm, plan(null, soon))
        assertEquals(arm, plan(SetAlarm(later, true), later))
        assertEquals(arm, plan(SetAlarm(later, true), soon))
        assertEquals(arm, plan(null, null))
    }

    @Test fun `an alert whose alarm is late still comes`() {
        val both = Repair(arm = true, deliver = true)
        assertEquals(both, plan(SetAlarm(now - 60_000, false), later, exactAllowed = false))
        assertEquals(both, plan(SetAlarm(now, true), later))
        assertEquals(both, plan(SetAlarm(now - 60_000, false), soon, exactJustAllowed = true))
    }

    @Test fun `an alert whose alarm was lost stays missed`() {
        val arm = Repair(arm = true, deliver = false)
        assertEquals(arm, plan(null, later))
        // Android drops exact alarms when they are no longer allowed.
        val exact = SetAlarm(now - 60_000, true)
        assertEquals(arm, plan(exact, later, exactAllowed = false))
        assertEquals(arm, plan(exact, later, exactJustAllowed = true))
        assertEquals(arm, plan(SetAlarm(soon, true), soon, exactAllowed = false))
        assertEquals(arm, plan(SetAlarm(soon, true), soon, exactJustAllowed = true))
    }

    @Test fun `a restart shows what was missed`() {
        assertEquals(Repair(arm = true, deliver = true), plan(null, later, showMissed = true))
    }
}
