package com.opencapture.opencine.motion

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin
import kotlin.math.sqrt

/** Head and gimbal angles relative to the pose at Calibrate Head Lock. */
public object HeadTrack {
    public const val calibrateStillRadPerSec: Double = 0.08

    public fun gyroMagnitude(lookRight: Double, lookUp: Double, yaw: Double = 0.0): Double =
        sqrt(lookRight * lookRight + lookUp * lookUp + yaw * yaw)

    public fun bodyLookRightDeg(liveYawDeg: Double, originYawDeg: Double): Double = wrapDeg(liveYawDeg - originYawDeg)
    public fun bodyLookUpDeg(livePitchDeg: Double, originPitchDeg: Double): Double = livePitchDeg - originPitchDeg
    public fun yawDialDeg(lookRightDeg: Double): Double = wrapDeg(lookRightDeg)
    public fun pitchDialDeg(lookUpDeg: Double): Double = wrapDeg(90.0 - lookUpDeg)
    public fun radToDeg(rad: Double): Double = rad * 180.0 / PI

    /** Unlike the native wire's wrap, a half turn here is always positive. */
    public fun wrapDeg(deg: Double): Double {
        val d = deg % 360.0
        return when {
            d > 180.0 -> d - 360.0
            d <= -180.0 -> d + 360.0
            else -> d
        }
    }

    public fun unwrap(wrapped: Double, previous: Double): Double = previous + wrapDeg(wrapped - previous)

    public enum class CenterResult {
        CENTERED, WAITING_FOR_GIMBAL, WAITING_FOR_STILL;

        public val ok: Boolean get() = this == CENTERED
    }

    public data class Look(public val right: Double, public val up: Double)

    public fun look(current: Quat, origin: Quat): Look = Quat.look(current, origin)

    public data class Sample(public val t: Double, public val yaw: Double, public val pitch: Double)

    public data class Reference(
        public val yaw: Double, public val pitch: Double,
        public val yawRate: Double = 0.0, public val pitchRate: Double = 0.0,
        public val yawAccel: Double = 0.0, public val pitchAccel: Double = 0.0,
    )

    /** Fit unwrapped angles near the newest measurement. Rates are at that measurement, in degrees per second. */
    public fun reference(samples: List<Sample>, at: Double, fitWindow: Double): Reference? {
        val newest = samples.lastOrNull() ?: return null
        val h = (at - newest.t).coerceAtLeast(0.0)
        val hold = Reference(newest.yaw, newest.pitch)
        if (h > HeadTrackNative.maxHeadSampleAge) return hold
        val recent = samples.filter { newest.t - it.t <= fitWindow }
        val n = recent.size.toDouble()
        if (n < 2) return hold
        // Eliminate the intercept by centering the two basis functions x and x².
        val x = recent.map { it.t - newest.t }
        val meanX = x.average()
        val meanXX = x.sumOf { it * it } / n
        val a = x.map { it - meanX }
        val b = x.map { it * it - meanXX }
        val aa = a.sumOf { it * it }
        if (n * aa <= 1e-12) return hold
        val ab = a.indices.sumOf { a[it] * b[it] }
        val bb = b.sumOf { it * it }
        val det = aa * bb - ab * ab
        fun fit(angle: (Sample) -> Double): Triple<Double, Double, Double> {
            val ay = a.indices.sumOf { a[it] * angle(recent[it]) }
            val quadratic = if (n >= 4 && n * det > 1e-12) {
                val by = b.indices.sumOf { b[it] * angle(recent[it]) }
                (aa * by - ab * ay) / det
            } else 0.0
            val rate = (ay - ab * quadratic) / aa
            val value = recent.sumOf(angle) / n + rate * (h - meanX) + quadratic * (h * h - meanXX)
            return Triple(value, rate, 2 * quadratic)
        }
        val (yaw, yawRate, yawAccel) = fit(Sample::yaw)
        val (pitch, pitchRate, pitchAccel) = fit(Sample::pitch)
        return Reference(yaw, pitch, yawRate, pitchRate, yawAccel, pitchAccel)
    }

    /** Head frame: +X out the right ear, +Y through the nose, +Z through the top of the head. */
    public data class Quat(public val w: Double, public val x: Double, public val y: Double, public val z: Double) {
        public val conjugate: Quat get() = Quat(w, -x, -y, -z)

        public fun multiply(r: Quat): Quat = Quat(
            w * r.w - x * r.x - y * r.y - z * r.z,
            w * r.x + x * r.w + y * r.z - z * r.y,
            w * r.y - x * r.z + y * r.w + z * r.x,
            w * r.z + x * r.y - y * r.x + z * r.w,
        )

        public fun rotate(x: Double, y: Double, z: Double): Triple<Double, Double, Double> {
            val r = multiply(Quat(0.0, x, y, z)).multiply(conjugate)
            return Triple(r.x, r.y, r.z)
        }

        public companion object {
            public val identity: Quat = Quat(1.0, 0.0, 0.0, 0.0)

            public fun axisAngle(x: Double, y: Double, z: Double, deg: Double): Quat {
                val norm = gyroMagnitude(x, y, z)
                val half = deg * PI / 360.0
                val scale = if (norm > 0) sin(half) / norm else 0.0
                return Quat(cos(half), x * scale, y * scale, z * scale)
            }

            /** Android's Euler vector is a single axis scaled by the rotation in radians. */
            public fun fromEulerVector(rx: Double, ry: Double, rz: Double): Quat {
                val angle = gyroMagnitude(rx, ry, rz)
                if (angle == 0.0) return identity
                val scale = sin(angle / 2) / angle
                return Quat(cos(angle / 2), rx * scale, ry * scale, rz * scale)
            }

            /** Project the relative nose direction so a nod at a turned heading keeps its pan. */
            public fun look(current: Quat, origin: Quat): Look {
                val (x, y, z) = origin.conjugate.multiply(current).rotate(0.0, 1.0, 0.0)
                return Look(radToDeg(atan2(x, y)), radToDeg(atan2(z, hypot(x, y))))
            }
        }
    }
}
