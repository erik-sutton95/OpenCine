package com.opencapture.monitorui

import com.opencapture.opencine.media.MonitorRotationOverride

/**
 * The live tray's operator switches beside the view assists (#474): Touch AF (`AF`) turns tap-to-focus
 * on the picture on and off, and the rotation lock (`ROT`) holds the screen's turn without locking any
 * control. The picture turn (`TURN`, #468) steps the live picture's rotation override: Auto, then 0, 90,
 * 180 and 270 degrees, and reads the held angle while lit. None is a `MonitorAssistTool`: each joins the
 * tray only where its host offers it, with no options. Swift twin: `MonitorLiveSwitchTool` in
 * MonitorPresentation.
 */
public enum class MonitorLiveSwitchTool(public val id: String) {
    TOUCH_FOCUS("AF"),
    ROTATION_LOCK("ROT"),
    PICTURE_TURN("TURN"),
    ;

    public val chipLabel: String get() = id

    public val title: String
        get() = when (this) {
            TOUCH_FOCUS -> "Touch AF"
            ROTATION_LOCK -> "Rotation Lock"
            PICTURE_TURN -> "Picture Rotation"
        }

    /** What the switch does now, read after its title. TURN reads its override's own value. */
    public fun spokenValue(on: Boolean): String = when (this) {
        TOUCH_FOCUS -> if (on) "On, tapping the picture moves focus" else "Off, the picture ignores focus taps"
        ROTATION_LOCK -> if (on) "On, the screen keeps its rotation" else "Off, the screen turns with the device"
        PICTURE_TURN -> if (on) "Held" else MonitorRotationOverride.AUTO.spokenValue
    }

    public val accessibilityIdentifier: String
        get() = when (this) {
            TOUCH_FOCUS -> "monitor.tool.touchFocus"
            ROTATION_LOCK -> "monitor.tool.rotationLock"
            PICTURE_TURN -> "monitor.tool.pictureTurn"
        }

    public companion object {
        public fun fromId(id: String): MonitorLiveSwitchTool? = entries.firstOrNull { it.id == id }

        /** The tray's switches, in order: AF where the app stores the Touch AF switch, ROT where the screen
         * can hold its turn, TURN where the app stores the picture's rotation override. */
        public fun offered(touchFocus: Boolean, rotationLock: Boolean, pictureTurn: Boolean = false): List<MonitorLiveSwitchTool> =
            (if (touchFocus) listOf(TOUCH_FOCUS) else emptyList()) +
                (if (rotationLock) listOf(ROTATION_LOCK) else emptyList()) +
                (if (pictureTurn) listOf(PICTURE_TURN) else emptyList())

        /** The TURN chip's text: TURN while the picture follows the camera, else the held angle. */
        public fun turnLabel(rotation: MonitorRotationOverride): String = rotation.turn?.label ?: PICTURE_TURN.chipLabel
    }
}
