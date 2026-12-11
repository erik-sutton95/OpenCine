package com.opencapture.opencine.vocabulary

/**
 * One camera setting picked from a list of the camera's own labels, in camera order: the
 * settings with no typed meaning (focus area, codec, drive, picture control). Typed settings
 * (ISO, shutter, iris, white balance) stay on the core capability model.
 */
data class CaptureLadder(
    /** The camera's current label; null when it has not reported one. */
    val current: String?,
    val values: List<String>,
    /** Values the drum marks (native base ISOs). */
    val marked: Set<String> = emptySet(),
    /** Why this drum cannot change now; null when it can. */
    val lock: CaptureLock? = null,
) {
    /**
     * What a tap on a two-value tile writes: the other of exactly two values, when the current one
     * is known and listed and nothing locks the setting. Null means the tap opens the picker
     * instead. The camera's readback decides what the tile then shows. Twin of Swift `toggledValue`.
     */
    val toggledValue: String?
        get() {
            if (lock != null || values.size != 2 || values[0] == values[1]) return null
            val index = values.indexOf(current ?: return null)
            return if (index < 0) null else values[1 - index]
        }
}

/**
 * Why a setting cannot change now. [RECORDING] and [CAMERA_CONTROL] freeze the whole sheet;
 * [AUTO] and [EXPOSURE_PROGRAM] freeze only the drum, so the operator can still leave Auto.
 */
enum class CaptureLock {
    RECORDING,
    CAMERA_CONTROL,
    EXPOSURE_PROGRAM,
    AUTO,
    ;

    val freezesSheet: Boolean get() = this == RECORDING || this == CAMERA_CONTROL
}

/** A white balance fine-tune position in grid cells; [amberBlue] null is a green/magenta-only tune. */
data class CaptureTint(val greenMagenta: Int, val amberBlue: Int?, val range: IntRange)
