package com.opencapture.monitorui.settings

import androidx.compose.ui.res.stringResource
import androidx.compose.runtime.Composable
import com.opencapture.monitorui.R

/** Common touch safety choices with storage and optional domain copy supplied by the host. */
@Composable
public fun MonitorOperatorSafetySettings(
    recordConfirmation: Boolean, haptics: Boolean, keepScreenAwake: Boolean,
    onRecordConfirmation: (Boolean) -> Unit, onHaptics: (Boolean) -> Unit,
    onKeepScreenAwake: (Boolean) -> Unit,
    hapticsHelp: String = stringResource(R.string.monitor_short_confirmation_pulses_for_switches_settings),
    keepScreenAwakeHelp: String = stringResource(R.string.monitor_prevents_auto_lock_while_this_app),
    feedback: () -> Unit = {},
) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_touch_safety)) {
        MonitorSettingsSwitchInlineRow(
            title = stringResource(R.string.monitor_record_confirmation), help = stringResource(R.string.monitor_ask_before_starting_or_stopping_recording),
            showTopDivider = false, isOn = recordConfirmation,
        ) { feedback(); onRecordConfirmation(!recordConfirmation) }
        MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_haptics), help = hapticsHelp, isOn = haptics) {
            feedback(); onHaptics(!haptics)
        }
        MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_keep_screen_awake), help = keepScreenAwakeHelp, isOn = keepScreenAwake) {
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
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_panel)) {
        if (hdrDisplay != null) {
            MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_hdr_display), help = help, showTopDivider = false, isOn = hdrDisplay) {
                feedback(); onChange(!hdrDisplay)
            }
        }
        if (recordingBorder != null) {
            MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_recording_border), help = recordingBorderHelp,
                showTopDivider = hdrDisplay != null, isOn = recordingBorder,
                testTag = "monitor.settings.display.recordingBorder") {
                feedback(); onRecordingBorder(!recordingBorder)
            }
        }
        if (deviceBattery != null) {
            MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_device_battery), help = deviceBatteryHelp,
                showTopDivider = hdrDisplay != null || recordingBorder != null, isOn = deviceBattery,
                testTag = "monitor.settings.display.deviceBattery") {
                feedback(); onDeviceBattery(!deviceBattery)
            }
        }
    }
}
