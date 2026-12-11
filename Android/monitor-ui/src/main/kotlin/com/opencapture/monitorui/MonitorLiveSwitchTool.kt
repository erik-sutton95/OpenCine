package com.opencapture.monitorui

/**
 * The live tray's operator switches beside the view assists (#474): Touch AF (`AF`) turns tap-to-focus
 * on the picture on and off, and the rotation lock (`ROT`) holds the screen's turn without locking any
 * control. Neither is a `MonitorAssistTool`: each joins the tray only where its host offers it, lit
 * while on, with no options. Swift twin: `MonitorLiveSwitchTool` in MonitorPresentation.
 */
public enum class MonitorLiveSwitchTool(public val id: String) {
    TOUCH_FOCUS("AF"),
    ROTATION_LOCK("ROT"),
    ;

    public val chipLabel: String get() = id

    public val title: String
        get() = when (this) {
            TOUCH_FOCUS -> "Touch AF"
            ROTATION_LOCK -> "Rotation Lock"
        }

    /** What the switch does now, read after its title. */
    public fun spokenValue(on: Boolean): String = when (this) {
        TOUCH_FOCUS -> if (on) "On, tapping the picture moves focus" else "Off, the picture ignores focus taps"
        ROTATION_LOCK -> if (on) "On, the screen keeps its rotation" else "Off, the screen turns with the device"
    }

    public val accessibilityIdentifier: String
        get() = when (this) {
            TOUCH_FOCUS -> "monitor.tool.touchFocus"
            ROTATION_LOCK -> "monitor.tool.rotationLock"
        }

    public companion object {
        public fun fromId(id: String): MonitorLiveSwitchTool? = entries.firstOrNull { it.id == id }

        /** The tray's switches, in order: AF where the app stores the Touch AF switch, ROT where the screen
         * can hold its turn. */
        public fun offered(touchFocus: Boolean, rotationLock: Boolean): List<MonitorLiveSwitchTool> =
            (if (touchFocus) listOf(TOUCH_FOCUS) else emptyList()) +
                (if (rotationLock) listOf(ROTATION_LOCK) else emptyList())
    }
}
