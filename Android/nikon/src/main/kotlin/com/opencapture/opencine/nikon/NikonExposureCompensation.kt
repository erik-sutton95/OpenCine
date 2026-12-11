package com.opencapture.opencine.nikon

import com.opencapture.opencine.core.Rational
import com.opencapture.opencine.media.ExposureCompensation
import com.opencapture.opencine.vocabulary.ControlUnavailability
import kotlin.math.abs

/**
 * Kotlin twin of Sources/OpenCineNikon/NikonExposureCompensation.swift: exposure compensation on a
 * Nikon body, read from the same `Fixtures/nikon-exposure-compensation.tsv` rows. The Swift core
 * owns the encoder (photo 0x5010, video 0xD1AB, INT16 EV x 1000) and the listed values; Kotlin
 * needs only the exact value a label names (Multiview) and when the control is greyed.
 */
public object NikonExposureCompensation {
    /**
     * The exact value a label names: "+1.7" is 5/3, "−0.5" is -1/2. Null unless the label is signed
     * (or 0.0) and its tenth is a third or half step.
     */
    public fun stops(label: String): Rational? {
        val text = label.trim()
        if (text == "0.0") return Rational(0)
        val negative = text.startsWith(ExposureCompensation.MINUS) || text.startsWith("-")
        if (!negative && !text.startsWith("+")) return null
        val parts = text.drop(1).split('.')
        if (parts.size != 2 || parts[1].length != 1) return null
        val whole = parts[0].toIntOrNull()?.takeIf { it in 0..5 } ?: return null
        val magnitude =
            when (parts[1].toIntOrNull()) {
                0 -> Rational(whole)
                3 -> Rational(whole * 3 + 1, 3)
                5 -> Rational(whole * 2 + 1, 2)
                7 -> Rational(whole * 3 + 2, 3)
                else -> return null
            }
        return if (negative) Rational(-magnitude.numerator, magnitude.denominator) else magnitude
    }

    /** The readout label for an exact value: one decimal, signed, U+2212 for minus. */
    public fun label(stops: Rational): String? {
        val remainder = abs(stops.numerator) % stops.denominator
        val step =
            when (stops.denominator) {
                1 -> true
                2 -> remainder == 1
                3 -> remainder == 1 || remainder == 2
                else -> false
            }
        return if (step) ExposureCompensation.label(stops.doubleValue) else null
    }

    /**
     * Why the EV control is greyed: only in M with manual ISO, where it changes nothing. No body
     * refuses the write in M, and with Auto ISO the body applies it there. An unknown ISO auto state
     * keeps it open; a U bank counts as the program saved in it.
     */
    public fun unavailability(mode: String?, userModeProgram: String?, isoAutoActive: Boolean?): ControlUnavailability? =
        if (NikonExposureProgram.effective(mode, userModeProgram) == "M" && isoAutoActive == false) {
            ControlUnavailability.NO_EFFECT_IN_MODE
        } else {
            null
        }
}
