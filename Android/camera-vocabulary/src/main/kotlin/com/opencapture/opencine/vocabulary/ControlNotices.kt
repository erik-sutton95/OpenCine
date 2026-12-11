package com.opencapture.opencine.vocabulary

/**
 * Why the camera refused a control change, or did not keep it, in the words the operator reads.
 * One set of notices for every app and platform: Swift `ControlRefusal` reads the same rows of
 * `Fixtures/control-notices.tsv`. An integration maps its protocol answers onto these cases, so
 * "the camera was busy" never reads as "the setting is locked".
 */
public enum class ControlRefusal(
    /** The sentence after the setting name, also the message of a platform error. */
    public val detail: String,
) {
    /** The camera was busy (autofocus, a capture or a card write). Trying again can work. */
    CAMERA_BUSY("Camera busy. Try again in a moment."),

    /** The camera's current mode or state does not allow the change. */
    NOT_ALLOWED_NOW("Not allowed in the camera's current mode."),

    /** The body's own control lock holds this setting, as its readback says. */
    CONTROL_LOCKED("Locked on the camera (Control lock)."),

    /** The camera does not accept the requested value. */
    VALUE_NOT_ACCEPTED("The camera does not accept that value."),

    /** The camera does not support this setting. */
    NOT_SUPPORTED("Not supported by this camera."),

    /** The camera answered, but its readback kept the old value. */
    NOT_APPLIED("The camera did not apply the change."),

    /** A dial on the body owns this value until the camera hands control to the app. */
    SET_ON_CAMERA_DIAL("Set on the camera dial."),

    /** A refusal the camera gave no reason for. */
    REFUSED("The camera refused the change."),
    ;

    /** The one-line notice for a change to [setting], for example "ISO: Camera busy. Try again in a moment." */
    public fun notice(setting: String): String = "$setting: $detail"

    /**
     * True when the same request can succeed unchanged once the camera is free; every other
     * refusal needs the operator or the camera to change something first.
     */
    public val isTransient: Boolean get() = this == CAMERA_BUSY
}

/**
 * Why a control tile is greyed. The tile shows it as a visible one-line notice when tapped, not
 * only as spoken accessibility text (Swift `ControlUnavailability`, same fixture rows).
 */
public enum class ControlUnavailability(public val detail: String) {
    /** The camera has not reported this setting. */
    NOT_REPORTED("Not reported by the camera."),

    /** The camera sets this value itself in its current mode (an automatic program or Auto ISO). */
    CAMERA_CONTROLLED("Controlled by the camera in this mode."),

    /** The setting can be read but not changed in the camera's current mode. */
    READ_ONLY_IN_MODE("Read-only in the camera's current mode."),

    /** A dial on the body owns this value. */
    SET_ON_CAMERA_DIAL("Set on the camera dial."),

    /** The camera does not allow this change while it records. */
    LOCKED_WHILE_RECORDING("Locked while recording."),

    /**
     * The camera takes the change but it does nothing in the current mode (exposure compensation
     * in M with manual ISO).
     */
    NO_EFFECT_IN_MODE("No effect in the camera's current mode."),
    ;

    /** The one-line notice for [setting], for example "Mode: Set on the camera dial." */
    public fun notice(setting: String): String = "$setting: $detail"
}
