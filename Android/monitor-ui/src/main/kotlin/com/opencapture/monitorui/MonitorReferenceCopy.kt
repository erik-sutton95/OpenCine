package com.opencapture.monitorui

import kotlin.math.roundToInt

/**
 * What the live Reference tool says to the operator and to assistive technologies: its tray chip,
 * its inspector, the replacement confirmation, the failure notice and the split divider.
 *
 * The Compose twin of `MonitorReferenceCopy` (`Sources/MonitorPresentation/MonitorReferenceCopy.swift`).
 * `Fixtures/reference-copy.tsv` lists every string and both platforms' tests read it
 * (`MonitorReferenceCopyVectorTests`, `MonitorReferenceCopyVectorTest`). The paused-clip action in
 * Playback speaks through [MonitorPlaybackCopy].
 */
object MonitorReferenceCopy {
    // Tray chip and inspector.
    const val TITLE = "Reference"
    const val CHIP_LABEL = "REF"
    const val SAVED_REFERENCE = "Saved reference"
    const val NO_REFERENCE = "No reference saved"
    const val NO_REFERENCE_HINT = "Save a live frame or use a paused clip frame from Playback."
    const val SAVE_LIVE_FRAME = "Save live frame"
    const val REPLACE_REFERENCE = "Replace reference"
    const val SHOW_REFERENCE = "Show reference"
    const val MODE = "Mode"
    const val BLEND = "Blend"
    const val SPLIT = "Split"
    /** The A/B mode: the reference and the live picture take turns (issue #466). */
    const val BLINK = "Blink"
    const val BLINK_INTERVAL = "Blink interval"
    const val SIDE = "Reference side"
    const val LEFT = "Left"
    const val RIGHT = "Right"
    const val OPACITY = "Opacity"
    const val FRAMING_DIFFERS =
        "Reference framing differs. Match the source aspect and desqueeze, or replace the reference."
    const val WAITING_FOR_PICTURE = "Waiting for live picture"

    // Replacement confirmation and the failure notice, shared with the Playback action.
    const val REPLACE_TITLE = "Replace reference?"
    const val REPLACE_CONFIRM = "Replace"
    const val CANCEL = "Cancel"
    const val UNAVAILABLE_TITLE = "Reference unavailable"
    const val UNAVAILABLE_LIVE = "Wait for a fresh live picture and try again."
    const val UNAVAILABLE_PLAYBACK = "Wait for the paused frame and try again."
    const val OK = "OK"

    // The capture action's state, read after its label.
    const val SAVING = "Saving reference"
    const val SAVED = "Reference saved"
    const val EMPTY = "No saved reference"

    // Split divider.
    const val DIVIDER = "Reference divider"

    /** The divider's value: the reference side's share of the picture, in whole percent. */
    fun dividerValue(fraction: Double): String {
        val clamped = if (fraction.isFinite()) fraction.coerceIn(0.0, 1.0) else 0.5
        return "${(clamped * 100).roundToInt()} percent"
    }

    /** The blink interval's value, in seconds to a tenth ("1.0 s"). */
    fun intervalValue(seconds: Double): String =
        String.format(java.util.Locale.ROOT, "%.1f s", MonitorReferenceBlink.clamped(seconds))

    /** The capture action's state value. */
    fun state(saving: Boolean, hasReference: Boolean): String =
        if (saving) SAVING else if (hasReference) SAVED else EMPTY
}
