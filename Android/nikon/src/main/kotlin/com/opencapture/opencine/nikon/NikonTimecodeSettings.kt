package com.opencapture.opencine.nikon

/**
 * The body's timecode settings: the video recording menu's "Time codes" (recording timecode,
 * count-up method, drop frame and the timecode origin). Twin of `NikonTimecodeSettings` and
 * `NikonTimecodeOrigin` in `Sources/OpenCineNikon/NikonTimecode.swift`; both suites read
 * `Fixtures/nikon-timecode.tsv`.
 *
 * Nikon MTP spec: the same codes and encodings on every Z body that has them (all but the Z50).
 * None can be set during video recording, and the run mode, drop frame and origin are refused
 * while recording timecode is off, so the shells lock those pickers. The shared Swift core encodes
 * the labels; Kotlin never sees the bytes.
 */
object NikonTimecodeSettings {
    /** Recording timecode, in the body's value order. */
    val recordingOptions: List<String> = listOf("Off", "On", "On + HDMI")

    /** Count-up method, in the body's value order. */
    val countUpOptions: List<String> = listOf("Rec Run", "Free Run")

    /** Drop frame, in the body's value order. */
    val dropFrameOptions: List<String> = listOf("Off", "On")

    /** The label of the reset origin (mode 0), also what a reset origin reads back as. */
    const val ORIGIN_RESET: String = "00:00:00:00"

    /** The label of the camera-clock origin (mode 2). */
    const val ORIGIN_CURRENT_TIME: String = "Current time"

    /** The origin picker's choices: reset, two common manual starts and the camera clock. */
    val originPresets: List<String> = listOf(ORIGIN_RESET, "01:00:00:00", "10:00:00:00", ORIGIN_CURRENT_TIME)

    const val RECORDING_BASE: String = "Off"
    const val COUNT_UP_BASE: String = "Rec Run"
    const val DROP_FRAME_BASE: String = "On"
    const val ORIGIN_BASE: String = ORIGIN_CURRENT_TIME

    /** The timecode control each setting writes, in poll order. */
    val controls: List<CameraControl> =
        listOf(
            CameraControl.RECORD_TIMECODE,
            CameraControl.TIMECODE_COUNT_UP,
            CameraControl.TIMECODE_DROP_FRAME,
            CameraControl.TIMECODE_ORIGIN,
        )

    /** What the shells show when the body refuses a timecode write: never a control lock. */
    const val REFUSED_MESSAGE: String =
        "The camera refused the timecode setting. It refuses timecode changes during a take, while its clock is not set and while an ATOMOS AirGlu BT is connected."

    /**
     * The origin picker's choices with the body's own origin included when it is a manual value
     * that is not a preset, so the drum can centre on it.
     */
    fun originOptions(current: String?): List<String> =
        if (current == null || current in originPresets || originLabel(current) == null) {
            originPresets
        } else {
            originPresets.dropLast(1) + current + originPresets.last()
        }

    /**
     * Why [control]'s picker is locked, or null while it is writable: nothing during a take, and
     * only recording timecode itself while it is off. An unknown [recording] (null) is not off.
     */
    fun lockedReason(control: CameraControl, isRecording: Boolean, recording: String?): String? =
        when {
            isRecording -> "The camera sets timecode only between takes."
            control != CameraControl.RECORD_TIMECODE && recording == "Off" ->
                "Turn on Rec TC to set the run mode, drop frame and origin."
            else -> null
        }

    /** Whether the operator may change [control] now. */
    fun isWritable(control: CameraControl, isRecording: Boolean, recording: String?): Boolean =
        lockedReason(control, isRecording, recording) == null

    /**
     * The canonical origin a label names, or null: `00:00:00:00` and `Reset` are the reset,
     * `Current time` the camera clock, any other `HH:MM:SS:FF` inside the spec ranges (hour 0 to
     * 23, minute and second 0 to 59, frame 0 to 29) a manual value.
     */
    fun originLabel(label: String): String? {
        val trimmed = label.trim()
        if (trimmed == "Reset" || trimmed == ORIGIN_RESET) return ORIGIN_RESET
        if (trimmed == ORIGIN_CURRENT_TIME) return ORIGIN_CURRENT_TIME
        val fields = trimmed.split(":")
        if (fields.size != 4 || fields.any { it.length != 2 || !it.all(Char::isDigit) }) return null
        val (hour, minute, second, frame) = fields.map(String::toInt)
        return manualOriginLabel(hour, minute, second, frame)
    }

    /** `HH:MM:SS:FF` for a manual origin inside the spec ranges, else null. */
    fun manualOriginLabel(hour: Int, minute: Int, second: Int, frame: Int): String? {
        if (hour !in 0..23 || minute !in 0..59 || second !in 0..59 || frame !in 0..29) return null
        return listOf(hour, minute, second, frame).joinToString(":") { it.toString().padStart(2, '0') }
    }

    /**
     * The highest frame number a manual origin may carry at [frameRate]: 23 at 24p (and 23.98p),
     * 24 at 25, 50, 100 and 200p, 29 at 30, 60, 120 and 240p (and their 29.97 family). Null while
     * the rate is unknown or not one of those.
     */
    fun maxFrame(frameRate: Double?): Int? {
        if (frameRate == null || frameRate <= 0) return null
        return when (Math.round(frameRate).toInt()) {
            24 -> 23
            25, 50, 100, 200 -> 24
            30, 60, 120, 240 -> 29
            else -> null
        }
    }
}
