package com.opencapture.opencine.nikon

/**
 * Movie AF speed, when it applies and AF tracking sensitivity: the custom settings menu's "Video
 * AF speed" and "Video AF tracking sensitivity". Twin of `NikonMovieAutofocus` in
 * `Sources/OpenCineNikon/NikonMovieAutofocus.swift`; both suites read
 * `Fixtures/nikon-picker-ladders.tsv`.
 *
 * Nikon MTP spec: the same codes, types and ranges on every Z body, so the ladders are fixed. None
 * of the three can be written during video recording, so their pickers lock during a take. The
 * shared Swift core encodes the labels; Kotlin never sees the bytes.
 */
object NikonMovieAutofocus {
    /** AF speed, slow (-5) to fast (+5). */
    val speedOptions: List<String> = (-5..5).map { if (it > 0) "+$it" else "$it" }

    /** When the AF speed applies, in the body's value order. */
    val applyOptions: List<String> = listOf("Always", "REC only")

    /** Tracking sensitivity, high (1) to low (7). */
    val trackingSensitivityOptions: List<String> = (1..7).map { "$it" }

    const val SPEED_BASE: String = "0"
    const val APPLY_BASE: String = "Always"
    const val TRACKING_SENSITIVITY_BASE: String = "4"

    /** Whether the operator may change these settings now: the body refuses them during a take. */
    fun isWritable(isRecording: Boolean): Boolean = !isRecording

    /** What the shells show when the body refuses one of the three: never a control lock. */
    const val REFUSED_MESSAGE: String =
        "The camera refused the AF setting. It refuses AF speed and tracking during a take and in product review mode."

    /** Why the pickers are locked, or null while they are writable. */
    fun lockedReason(isRecording: Boolean): String? =
        if (isWritable(isRecording)) null else "The camera sets AF speed and tracking only between takes."
}

/**
 * What a tap on the picture does besides moving the AF point: an app setting. Twin of
 * `NikonTouchFocusStyle`; [nativeValue] is what a tap carries over JNI.
 */
enum class TouchFocusStyle(val label: String, val nativeValue: Int) {
    /** Follows the focus mode: one AF drive where nothing else would focus, the point alone in continuous AF. */
    AUTO("Auto", 0),

    /** Drives autofocus at once, like a half-press, in every AF mode. */
    INSTANT("Instant", 1),

    /** Moves only the point in continuous AF, so the body racks at its AF speed; AF-S still drives once. */
    CINEMATIC("Cinematic", 2),
    ;

    companion object {
        /** The style a stored label names, or null for an unknown label. */
        fun fromLabel(label: String): TouchFocusStyle? = entries.firstOrNull { it.label == label }
    }
}
