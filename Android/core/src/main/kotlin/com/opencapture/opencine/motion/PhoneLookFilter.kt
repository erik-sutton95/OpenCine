package com.opencapture.opencine.motion

import kotlin.math.PI
import kotlin.math.abs

/**
 * Takes hand tremor out of the phone's direction without trailing a real turn: the faster the phone
 * turns, the less it smooths (a One Euro filter). Swift twin: PhoneLookFilter.swift.
 */
public class PhoneLookFilter {
    private class Axis(var value: Double) {
        var rate = 0.0

        fun step(raw: Double, dt: Double) {
            rate += ((raw - value) / dt - rate) * share(RATE_HZ, dt)
            value += (raw - value) * share(REST_HZ + abs(rate) * HZ_PER_DEG_PER_SEC, dt)
        }

        private fun share(hz: Double, dt: Double): Double = (2 * PI * hz * dt).let { it / (it + 1) }
    }

    private var yaw = Axis(0.0)
    private var pitch = Axis(0.0)
    private var last: Double? = null

    /** The first look, and one after a gap, passes unchanged. */
    public fun smooth(look: PhoneLook): PhoneLook {
        val dt = last?.let { look.at - it }
        last = look.at
        if (dt == null || dt <= 0 || dt > 0.2) {
            yaw = Axis(look.yaw)
            pitch = Axis(look.pitch)
            return look
        }
        yaw.step(yaw.value + GimbalPath.wrapAngle(look.yaw - yaw.value), dt)
        pitch.step(look.pitch, dt)
        return PhoneLook(GimbalPath.wrapAngle(yaw.value), pitch.value, look.at)
    }

    private companion object {
        /** Smoothing of a phone held still. Hand tremor sits near 10 Hz. */
        const val REST_HZ = 3.0
        /** How far each degree per second opens the filter. */
        const val HZ_PER_DEG_PER_SEC = 0.25
        const val RATE_HZ = 5.0
    }
}
