package com.opencapture.opencine.nikon

/**
 * Focus Punch: the camera's own live view magnifier (`LiveViewZoomArea`). The shared Swift core
 * builds the ladder from the body's descriptor, writes it, maps taps on the magnified picture back
 * to the frame and puts the magnifier back before recording; this holds the labels and the rules a
 * shell shows. Swift twin: `NikonFocusPunch`.
 */
public object NikonFocusPunch {
    /** The entire display. */
    public const val OFF_LABEL: String = "Off"

    /** A magnified readback whose value no spec lists. */
    public const val UNKNOWN_LABEL: String = "On"

    /** Why PUNCH is not offered during a take. */
    public const val RECORDING_REASON: String =
        "PUNCH works in standby: during a take the camera does not magnify the picture it sends."

    /** Whether a readback label means the camera is magnified. */
    public fun isPunched(label: String?): Boolean = label != null && label != OFF_LABEL

    /** Why PUNCH is not offered now, null when it is. */
    public fun unavailableReason(isRecording: Boolean): String? = if (isRecording) RECORDING_REASON else null
}
