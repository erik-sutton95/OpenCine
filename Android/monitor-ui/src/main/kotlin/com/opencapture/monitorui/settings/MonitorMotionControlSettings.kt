package com.opencapture.monitorui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.R

/** Host-owned values and actions, with no transport, preference store or camera dependency. */
data class MonitorMotionIntegerSetting(
    val value: Int, val range: IntRange, val help: String, val suffix: String = "",
    val onChange: (Int) -> Unit,
)

data class MonitorMotionChoiceSetting(
    val options: List<String>, val selected: String, val help: String,
    val onSelect: (String) -> Unit,
)

data class MonitorMotionToggleSetting(
    val value: Boolean, val help: String, val onChange: (Boolean) -> Unit,
)

@Composable
fun MonitorGimbalSettings(
    sensitivity: MonitorMotionIntegerSetting,
    headTracking: MonitorMotionToggleSetting? = null,
    headTrackingStatus: String? = null,
    headTrackingCanRecenter: Boolean = false,
    onHeadTrackingRecenter: (() -> Unit)? = null,
) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_gimbal)) {
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_joystick_sensitivity), help = sensitivity.help,
            showTopDivider = false, stacked = true) {
            MonitorSettingsValueSlider(value = sensitivity.value, range = sensitivity.range,
                label = "${sensitivity.value}${sensitivity.suffix}", labelWidth = 24,
                onChange = sensitivity.onChange)
        }
        if (headTracking != null) {
            MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_head_tracking_experimental),
                help = headTracking.help, isOn = headTracking.value, testTag = "monitor.headTracking") {
                headTracking.onChange(!headTracking.value)
            }
            Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(headTrackingStatus ?: stringResource(if (headTracking.value) R.string.monitor_head_tracking_waiting
                    else R.string.monitor_head_tracking_off), style = MonitorTypography.text(12f),
                    color = MonitorPalette.muted, modifier = Modifier.weight(1f).testTag("monitor.headTracking.status"))
                if (headTracking.value && headTrackingCanRecenter && onHeadTrackingRecenter != null) {
                    MonitorSettingsActionPill(stringResource(R.string.monitor_head_tracking_recenter),
                        modifier = Modifier.testTag("monitor.headTracking.recenter"), onClick = onHeadTrackingRecenter)
                }
            }
        }
    }
}

@Composable
fun MonitorJoystickSettings(
    size: MonitorMotionChoiceSetting,
    invertPan: MonitorMotionToggleSetting,
    invertTilt: MonitorMotionToggleSetting,
    deadZone: MonitorMotionIntegerSetting,
    response: MonitorMotionChoiceSetting,
    identifierPrefix: String = "monitor.joystick",
) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_on_screen_joystick)) {
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_size), help = size.help,
            showTopDivider = false, stacked = true) {
            MonitorSettingsSegmented(options = size.options, selected = size.selected,
                testTag = "$identifierPrefix.size", onSelect = size.onSelect)
        }
        MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_invert_pan), help = invertPan.help,
            isOn = invertPan.value, testTag = "$identifierPrefix.invertPan") {
            invertPan.onChange(!invertPan.value)
        }
        MonitorSettingsSwitchInlineRow(title = stringResource(R.string.monitor_invert_tilt), help = invertTilt.help,
            isOn = invertTilt.value, testTag = "$identifierPrefix.invertTilt") {
            invertTilt.onChange(!invertTilt.value)
        }
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_dead_zone), help = deadZone.help, stacked = true) {
            Box(Modifier.testTag("$identifierPrefix.deadzone")) {
                MonitorSettingsValueSlider(value = deadZone.value, range = deadZone.range,
                    label = "${deadZone.value}${deadZone.suffix}", onChange = deadZone.onChange)
            }
        }
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_response_curve), help = response.help, stacked = true) {
            MonitorSettingsSegmented(options = response.options, selected = response.selected,
                testTag = "$identifierPrefix.response", onSelect = response.onSelect)
        }
    }
}

@Composable
fun MonitorControllerSettings(stick: MonitorMotionChoiceSetting, status: String, statusHelp: String) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_controller)) {
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_gimbal_joystick), help = stick.help,
            showTopDivider = false, stacked = true) {
            MonitorSettingsSegmented(options = stick.options, selected = stick.selected,
                onSelect = stick.onSelect)
        }
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_gamepad), help = statusHelp) {
            MonitorSettingsValueText(status)
        }
    }
}
