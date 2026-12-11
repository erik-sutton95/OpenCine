package com.opencapture.opencine.nikon

/** The way a power zoom lens drives. [parameter] is the shared Swift core's selector. */
public enum class PowerZoomDirection(internal val parameter: Int) {
    WIDE(1),
    TELE(2),
}

/**
 * Power zoom on a Nikon PZ lens: hold W or T to drive, release to stop. The shared Swift core
 * builds the `PowerZoomDrive` request; this holds the speeds and labels a shell shows. The body
 * answers OK whenever a PZ lens is mounted, so the focal length readout is the proof of motion.
 * Swift twin: `NikonPowerZoom`.
 */
public object NikonPowerZoom {
    /** The camera menu's speed steps, slowest first (the drive parameter is the value plus 5). */
    public val SPEEDS: List<Int> = (-5..5).toList()

    /** The menu's centre, the body default. */
    public const val DEFAULT_SPEED: Int = 0

    /** A menu speed kept inside the body's range. */
    public fun clampedSpeed(speed: Int): Int = speed.coerceIn(SPEEDS.first(), SPEEDS.last())

    /** The speed as the body menu shows it: `-5` ... `0` ... `+5`. */
    public fun speedLabel(speed: Int): String = clampedSpeed(speed).let { if (it > 0) "+$it" else "$it" }
}

/**
 * The video menu's Hi-Res Zoom switch. It only allows the crop; with a PZ lens the power zoom
 * drives it. The shared Swift core encodes the write. Swift twin: `NikonHiResZoom`.
 */
public object NikonHiResZoom {
    public const val OFF_LABEL: String = "Off"
    public const val ON_LABEL: String = "On"

    /** Shown when the switch is tried during a take. */
    public const val RECORDING_REASON: String = "Hi-Res Zoom can only be switched in standby."

    /** Shown when the body refuses the switch: the format does not allow the crop. */
    public const val REFUSED_REASON: String =
        "The camera refused Hi-Res Zoom: the current video format or frame size does not allow it."

    /** Whether a readback label means Hi-Res Zoom is on. */
    public fun isOn(label: String?): Boolean = label == ON_LABEL

    /** The label the toggle writes next. */
    public fun toggled(label: String?): String = if (isOn(label)) OFF_LABEL else ON_LABEL

    /** Why the switch is not offered now, null when it is. */
    public fun unavailableReason(isRecording: Boolean): String? = if (isRecording) RECORDING_REASON else null

    /**
     * While Hi-Res Zoom is on, the camera refuses AF-area and electronic VR writes. The
     * explanation for such a refusal, null when Hi-Res Zoom does not explain it.
     */
    public fun lockedReason(control: CameraControl, hiResZoom: String?): String? {
        if (!isOn(hiResZoom)) return null
        return when (control) {
            CameraControl.FOCUS_AREA -> "Hi-Res Zoom is on: the camera keeps the AF-area mode until it is off."
            CameraControl.ELECTRONIC_VR -> "Hi-Res Zoom is on: the camera keeps electronic VR until it is off."
            else -> null
        }
    }
}
