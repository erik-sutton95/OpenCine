package com.opencapture.monitorui.settings

import androidx.compose.runtime.Composable

/** Common touch safety choices with storage and optional domain copy supplied by the host. */
@Composable
public fun MonitorOperatorSafetySettings(
    recordConfirmation: Boolean, haptics: Boolean, keepScreenAwake: Boolean,
    onRecordConfirmation: (Boolean) -> Unit, onHaptics: (Boolean) -> Unit,
    onKeepScreenAwake: (Boolean) -> Unit,
    hapticsHelp: String = "Short confirmation pulses for switches, settings and controls.",
    keepScreenAwakeHelp: String = "Prevents auto-lock while this app is open. A monitor should stay lit.",
    feedback: () -> Unit = {},
) {
    MonitorSettingsRowCard(title = "Touch & safety") {
        MonitorSettingsSwitchInlineRow(
            title = "Record confirmation", help = "Ask before starting or stopping recording to prevent mistaps.",
            showTopDivider = false, isOn = recordConfirmation,
        ) { feedback(); onRecordConfirmation(!recordConfirmation) }
        MonitorSettingsSwitchInlineRow(title = "Haptics", help = hapticsHelp, isOn = haptics) {
            feedback(); onHaptics(!haptics)
        }
        MonitorSettingsSwitchInlineRow(title = "Keep screen awake", help = keepScreenAwakeHelp, isOn = keepScreenAwake) {
            feedback(); onKeepScreenAwake(!keepScreenAwake)
        }
    }
}

/** A display preference, independently of camera capture settings. */
@Composable
public fun MonitorPanelSettings(hdrDisplay: Boolean, help: String,
    onChange: (Boolean) -> Unit, feedback: () -> Unit = {}) {
    MonitorPanelSettings(hdrDisplay, help, onChange, null, "", {}, feedback)
}

/**
 * The Panel card's optional rows: HDR display, the REC border switch, then the device battery chip's switch
 * (Swift `MonitorPanelSettings`).
 */
@Composable
public fun MonitorPanelSettings(hdrDisplay: Boolean?, help: String, onChange: (Boolean) -> Unit,
    recordingBorder: Boolean?, recordingBorderHelp: String, onRecordingBorder: (Boolean) -> Unit,
    feedback: () -> Unit = {}, deviceBattery: Boolean? = null, deviceBatteryHelp: String = "",
    onDeviceBattery: (Boolean) -> Unit = {}) {
    MonitorSettingsRowCard(title = "Panel") {
        if (hdrDisplay != null) {
            MonitorSettingsSwitchInlineRow(title = "HDR display", help = help, showTopDivider = false, isOn = hdrDisplay) {
                feedback(); onChange(!hdrDisplay)
            }
        }
        if (recordingBorder != null) {
            MonitorSettingsSwitchInlineRow(title = "Recording Border", help = recordingBorderHelp,
                showTopDivider = hdrDisplay != null, isOn = recordingBorder,
                testTag = "monitor.settings.display.recordingBorder") {
                feedback(); onRecordingBorder(!recordingBorder)
            }
        }
        if (deviceBattery != null) {
            MonitorSettingsSwitchInlineRow(title = "Device Battery", help = deviceBatteryHelp,
                showTopDivider = hdrDisplay != null || recordingBorder != null, isOn = deviceBattery,
                testTag = "monitor.settings.display.deviceBattery") {
                feedback(); onDeviceBattery(!deviceBattery)
            }
        }
    }
}
