package com.opencapture.opencine.media

import kotlin.math.roundToInt

/**
 * The LUT split comparison's divider (#474): the log picture on the left or top, the graded one on the right
 * or bottom, split where the operator drags the line. The boundary is a fraction of the picture's width
 * (Left / Right) or height (Top / Bottom) from its top-left corner, kept in [BOUNDARY_MIN]..[BOUNDARY_MAX] so
 * both sides stay visible. Every renderer follows it. Swift twin: `MonitorSplitComparison` in OpenCineMedia.
 */
public object MonitorSplitComparison {
    /** Where a split starts and where Center puts it back. */
    public const val CENTERED: Double = 0.5
    public const val BOUNDARY_MIN: Double = 0.05
    public const val BOUNDARY_MAX: Double = 0.95
    /** One adjustable step (TalkBack, VoiceOver). */
    public const val STEP: Double = 0.05

    public fun clamped(boundary: Double): Double =
        if (!boundary.isFinite()) CENTERED else boundary.coerceIn(BOUNDARY_MIN, BOUNDARY_MAX)

    /** Whether a point on the shown picture (normalized, origin top-left) is on the graded side. */
    public fun isGradedSide(x: Double, y: Double, vertical: Boolean, boundary: Double): Boolean {
        val line = clamped(boundary)
        return if (vertical) x >= line else y >= line
    }

    /** The boundary a touch at [position] along the divider's axis asks for, for a picture at [start], [length] long. */
    public fun boundary(position: Double, start: Double, length: Double): Double =
        if (length <= 0.0 || !position.isFinite() || !start.isFinite()) CENTERED else clamped((position - start) / length)

    /** The renderers' one split value: 0 for no split, else the clamped boundary (never 0). */
    public fun shaderValue(enabled: Boolean, boundary: Double): Float = if (enabled) clamped(boundary).toFloat() else 0f

    /** The divider's position read after its label, in whole percent from the left or top. */
    public fun spokenValue(boundary: Double, vertical: Boolean): String {
        val percent = (clamped(boundary) * 100).roundToInt()
        return if (vertical) "$percent percent from the left" else "$percent percent from the top"
    }
}
