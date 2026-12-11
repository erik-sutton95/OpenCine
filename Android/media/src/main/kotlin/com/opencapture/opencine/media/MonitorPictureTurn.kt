package com.opencapture.opencine.media

import kotlin.math.roundToInt

/**
 * A picture's quarter turn, clockwise, as the monitor draws it (#468). Live view turns the whole
 * picture stack by it, so tap focus, punch-in and the guides follow the turn; playback's ROT
 * button turns a clip that carries no rotation flag upright.
 *
 * Swift twin: `MonitorQuarterTurn` in `OpenCineMedia`, same names.
 */
enum class MonitorQuarterTurn(val degrees: Int) {
    UPRIGHT(0),
    CLOCKWISE(90),
    UPSIDE_DOWN(180),
    COUNTER_CLOCKWISE(270),
    ;

    /** Degrees clockwise, 0 to 270 (Compose `rotationZ`, SwiftUI `rotationEffect`). */
    val degreesClockwise: Float get() = degrees.toFloat()

    /** The picture lies on its side, so its frame swaps width and height. */
    val isSideways: Boolean get() = this == CLOCKWISE || this == COUNTER_CLOCKWISE

    /** A further 90 degrees clockwise, back to upright after 270. */
    val next: MonitorQuarterTurn get() = entries[(ordinal + 1) % entries.size]

    /** The drawn width over height for a source of [aspect]. */
    fun displayAspect(aspect: Float): Float =
        if (isSideways && aspect.isFinite() && aspect > 0f) 1f / aspect else aspect

    /** A screen-space offset (y down) in the turned picture's own axes, for a host that pans its picture inside the turn. */
    fun sourceOffset(x: Float, y: Float): Pair<Float, Float> = when (this) {
        UPRIGHT -> x to y
        CLOCKWISE -> y to -x
        UPSIDE_DOWN -> -x to -y
        COUNTER_CLOCKWISE -> -y to x
    }

    /** "0°", "90°", "180°" or "270°". */
    val label: String get() = "$degrees°"

    val spokenValue: String get() = when (this) {
        UPRIGHT -> "Upright"
        CLOCKWISE -> "Turned 90 degrees clockwise"
        UPSIDE_DOWN -> "Upside down"
        COUNTER_CLOCKWISE -> "Turned 90 degrees counterclockwise"
    }

    companion object {
        /** The nearest quarter turn to [degrees] clockwise, of any sign or size (-90 is 270). */
        fun of(degrees: Double): MonitorQuarterTurn {
            if (!degrees.isFinite()) return UPRIGHT
            val quarters = ((degrees / 90.0).roundToInt() % 4 + 4) % 4
            return entries[quarters]
        }
    }
}

/**
 * The live picture's rotation (#468). Auto follows the camera's orientation report; a fixed turn
 * holds the picture there whatever the camera says, which also gives FLIP (180) for an inverted
 * rig. The report gets unreliable with the lens near straight up or down, and a picture that flips
 * mid-take is the surprise to avoid, so Auto stays the default and the operator can hold.
 *
 * Swift twin: `MonitorRotationOverride` in `OpenCineMedia`, same names and stored values.
 */
enum class MonitorRotationOverride(val storedValue: String, val turn: MonitorQuarterTurn?) {
    AUTO("auto", null),
    UPRIGHT("upright", MonitorQuarterTurn.UPRIGHT),
    CLOCKWISE("clockwise", MonitorQuarterTurn.CLOCKWISE),
    UPSIDE_DOWN("upsideDown", MonitorQuarterTurn.UPSIDE_DOWN),
    COUNTER_CLOCKWISE("counterClockwise", MonitorQuarterTurn.COUNTER_CLOCKWISE),
    ;

    /** The turn to draw when the camera's own report asks for [auto]. */
    fun resolved(auto: MonitorQuarterTurn): MonitorQuarterTurn = turn ?: auto

    /** One tap of the tray chip: Auto, then 0, 90, 180 and 270 degrees, then Auto again. */
    val next: MonitorRotationOverride get() = entries[(ordinal + 1) % entries.size]

    /** "AUTO", or the held angle. */
    val label: String get() = turn?.label ?: "AUTO"

    val spokenValue: String get() = when (this) {
        AUTO -> "Auto, follows the camera"
        UPRIGHT -> "Held at 0 degrees"
        CLOCKWISE -> "Held at 90 degrees"
        UPSIDE_DOWN -> "Held at 180 degrees, flipped for an inverted rig"
        COUNTER_CLOCKWISE -> "Held at 270 degrees"
    }

    companion object {
        fun of(turn: MonitorQuarterTurn?): MonitorRotationOverride = entries.first { it.turn == turn }

        /** The stored value back, Auto for anything unknown. */
        fun fromStored(value: String?): MonitorRotationOverride = entries.firstOrNull { it.storedValue == value } ?: AUTO
    }
}
