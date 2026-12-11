package com.opencapture.monitorui

import kotlin.math.floor
import kotlin.math.roundToInt

/** What a tap on the live REF chip does (issue #466). Swift twin: `MonitorReferenceTapAction`. */
enum class MonitorReferenceTapAction { CAPTURE, TOGGLE, OPTIONS }

/**
 * With nothing saved, the first tap captures the live frame and shows it; later taps show or
 * hide the ghost. A reference whose framing differs, or a tap while no picture can be captured,
 * opens the options instead, so a wrong-shape ghost is never trusted. Long-press always opens
 * the options. Swift twin: `MonitorReferenceTapAction.resolve`.
 */
fun monitorReferenceTapAction(
    hasReference: Boolean,
    compatible: Boolean,
    canCapture: Boolean,
    saving: Boolean,
): MonitorReferenceTapAction = when {
    hasReference -> if (compatible && canCapture) MonitorReferenceTapAction.TOGGLE else MonitorReferenceTapAction.OPTIONS
    canCapture && !saving -> MonitorReferenceTapAction.CAPTURE
    else -> MonitorReferenceTapAction.OPTIONS
}

/**
 * The A/B blink: the reference and the live picture take turns, the reference first, each for
 * one interval of 0.1 to 10 seconds in tenths (default 1 second). A blink makes a small shift in
 * framing or position jump out, which a blend hides. Swift twin: `MonitorReferenceBlink`.
 */
object MonitorReferenceBlink {
    const val MIN: Double = 0.1
    const val MAX: Double = 10.0
    const val STANDARD: Double = 1.0

    /** The interval in range and rounded to a tenth; a non-finite value reads as the default. */
    fun clamped(seconds: Double): Double =
        if (!seconds.isFinite()) STANDARD else (seconds * 10).coerceIn(1.0, 100.0).roundToInt() / 10.0

    /** The slider position, in tenths of a second. */
    fun tenths(seconds: Double): Int = (clamped(seconds) * 10).roundToInt()

    /** The interval a slider position names, in range. */
    fun seconds(tenths: Int): Double = tenths.coerceIn(1, 100) / 10.0

    /** Whether the reference shows [elapsed] seconds after the blink began. */
    fun showsReference(elapsed: Double, interval: Double): Boolean {
        if (!elapsed.isFinite() || elapsed <= 0.0) return true
        return floor(elapsed / clamped(interval)).toLong() % 2L == 0L
    }
}
