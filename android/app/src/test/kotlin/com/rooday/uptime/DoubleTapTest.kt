package com.rooday.uptime

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DoubleTapTest {
    @Test fun `only taps soon after a tap or its redraw are second ones`() {
        DoubleTap.redrawn(0)
        assertFalse(DoubleTap.isSecond(1_000))
        assertTrue(DoubleTap.isSecond(1_300))
        assertTrue(DoubleTap.isSecond(1_900)) // A third.
        assertFalse(DoubleTap.isSecond(2_600))
        // Slow to redraw: tapped again just as the new button appeared.
        DoubleTap.redrawn(4_000)
        assertTrue(DoubleTap.isSecond(4_200))
        assertFalse(DoubleTap.isSecond(5_000))
    }
}
