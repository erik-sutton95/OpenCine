package com.opencapture.opencine.nikon

import com.opencapture.opencine.vocabulary.ControlUnavailability

/**
 * What the exposure program (`ExposureProgramMode` 0x500E) decides on a Nikon body, for the Mode
 * tile, the video MODE chip and the movie ISO tile. Swift twin: `NikonExposureProgram`; both read
 * `Fixtures/nikon-exposure-program.tsv`.
 *
 * The program decides who owns iris and shutter, so the Mode tile shows in every codec. R3D NE
 * changes ISO, not the program: the body keeps P, A, S, M, Auto and the U banks there (Nikon MTP
 * spec, ZR).
 */
public object NikonExposureProgram {
    /** The Auto program's label (`ExposureProgramMode` 0x8010, `UserMode` 23). */
    public const val AUTO_LABEL: String = "Auto"

    /**
     * The program the body runs: a U1 to U4 bank runs its `UserMode` (0xD0FC) program, and the spec
     * applies every mode rule to a bank as that program. Null while a bank has not reported it, or
     * before the body reports a mode.
     */
    public fun effective(mode: String?, userModeProgram: String?): String? =
        when {
            mode == null -> null
            isUserBank(mode) -> userModeProgram
            else -> mode
        }

    /**
     * The video strip's MODE chip: shown once the body reports a codec, hidden in R3D NE, where the
     * operator sets ISO by hand in every program.
     */
    public fun showsVideoReadout(codec: String): Boolean {
        val trimmed = codec.trim()
        return trimmed.isNotEmpty() && !IsoPickerPolicy.isR3DNECodec(trimmed)
    }

    /**
     * Why the Mode tile is grey, or null. No body changes its program during a take (ZR, Z9 and Z8
     * answer Access_Denied while recording).
     */
    public fun modeUnavailability(isRecording: Boolean): ControlUnavailability? =
        if (isRecording) ControlUnavailability.LOCKED_WHILE_RECORDING else null

    /**
     * Why the movie ISO tile is grey for this program, or null. In R3D NE the body refuses Auto ISO
     * and the movie exposure index, and in Auto it refuses the R3D sensitivity and its base, so
     * R3D NE in Auto leaves no ISO to set (Nikon MTP spec, ZR).
     */
    public fun isoUnavailability(codec: String, mode: String?, userModeProgram: String?): ControlUnavailability? =
        if (IsoPickerPolicy.isR3DNECodec(codec) && effective(mode, userModeProgram) == AUTO_LABEL) {
            ControlUnavailability.READ_ONLY_IN_MODE
        } else {
            null
        }

    private fun isUserBank(mode: String): Boolean = mode.length == 2 && mode[0] == 'U' && mode[1].isDigit()
}
