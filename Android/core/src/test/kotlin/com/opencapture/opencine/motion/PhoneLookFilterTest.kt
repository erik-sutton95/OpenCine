package com.opencapture.opencine.motion

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class PhoneLookFilterTest {
    private val step = 1.0 / 60

    @Test fun aHeldPhoneIsSteadierThanTheHand() {
        val filter = PhoneLookFilter()
        var widest = 0.0
        for (i in 0 until 180) {
            val time = i * step
            // SIMULATED tremor: 0.3 degrees at 10 Hz.
            val shake = 0.3 * sin(2 * PI * 10 * time)
            val look = filter.smooth(PhoneLook(20 + shake, 5 - shake, time))
            if (i > 60) widest = maxOf(widest, abs(look.yaw - 20), abs(look.pitch - 5))
        }
        assertTrue(widest < 0.15, "$widest")
    }

    @Test fun aTurnIsNotHeldBack() {
        val filter = PhoneLookFilter()
        var look = PhoneLook(0.0, 0.0, 0.0)
        // 120 degrees per second for half a second, then still.
        for (i in 0..30) {
            val turn = 120 * i * step
            look = filter.smooth(PhoneLook(turn, 0.0, i * step))
            if (i > 6) assertTrue(turn - look.yaw < 2, "${turn - look.yaw}")
        }
        for (i in 31..37) look = filter.smooth(PhoneLook(60.0, 0.0, i * step))
        assertTrue(abs(look.yaw - 60) < 0.2, "${look.yaw}")
    }

    @Test fun theHalfTurnIsCrossedTheShortWayAndAGapStartsOver() {
        val filter = PhoneLookFilter()
        filter.smooth(PhoneLook(179.0, 0.0, 0.0))
        assertTrue(abs(filter.smooth(PhoneLook(-179.0, 0.0, step)).yaw) >= 179)
        val later = PhoneLook(30.0, -20.0, 1.0)
        assertEquals(later, filter.smooth(later))
    }
}
