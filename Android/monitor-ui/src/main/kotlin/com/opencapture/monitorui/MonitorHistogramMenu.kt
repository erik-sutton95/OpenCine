package com.opencapture.monitorui

import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource
import com.opencapture.opencine.media.MonitorCrushClipCompensation
import com.opencapture.opencine.media.MonitorTrafficLightsDisplay
import com.opencapture.monitorui.settings.MonitorSettingsChoices
import com.opencapture.monitorui.settings.MonitorSettingsCrushClipSegmented
import com.opencapture.monitorui.settings.MonitorSettingsInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsSwitchInlineRow

/**
 * [guides] switches the calibration bands, the waveform's guide rows (#469), and [opacity] is the
 * plate opacity shared by every scope; null hides either.
 */
@Composable
fun MonitorHistogramMenu(trafficLights: Boolean, onTrafficLights: () -> Unit,
    compensation: MonitorCrushClipCompensation, onCompensation: (MonitorCrushClipCompensation) -> Unit,
    trafficHelp: String, compensationHelp: String,
    guides: MonitorScopeGuides? = null, onGuides: (MonitorScopeGuides) -> Unit = {},
    opacity: MonitorScopeOpacity? = null, onOpacity: (MonitorScopeOpacity) -> Unit = {}) {
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_traffic_lights), isOn = trafficLights, help = trafficHelp,
        showTopDivider = false, onToggle = onTrafficLights)
    MonitorCrushClipMenu(compensation, onCompensation, compensationHelp)
    if (guides != null) MonitorScopeGuideRows(guides, onGuides)
    if (opacity != null) MonitorScopeOpacityRow(opacity, onOpacity)
}

/** Swift `MonitorCrushClipMenu.displayHelp`. */
const val MONITOR_TRAFFIC_LIGHTS_DISPLAY_HELP: String =
    "Lights shows the crush and clip lamps, Posts the balance bars between them, Both shows all."

/** [display] is LIGHTS only: lamps, posts or both (#470); null hides the row. */
@Composable
fun MonitorCrushClipMenu(compensation: MonitorCrushClipCompensation,
    onCompensation: (MonitorCrushClipCompensation) -> Unit, help: String, showTopDivider: Boolean = true,
    display: MonitorTrafficLightsDisplay? = null, onDisplay: (MonitorTrafficLightsDisplay) -> Unit = {}) {
    if (display != null) {
        MonitorSettingsInlineRow(stringResource(R.string.monitor_show), MONITOR_TRAFFIC_LIGHTS_DISPLAY_HELP, showTopDivider = showTopDivider, stacked = true) {
            MonitorSettingsChoices(MonitorTrafficLightsDisplay.entries, display, accentSelection = true,
                title = { it.label }, onSelect = onDisplay)
        }
    }
    MonitorSettingsInlineRow(stringResource(R.string.monitor_crush_clip_compensation), help, showTopDivider = showTopDivider || display != null, stacked = true) {
        MonitorSettingsCrushClipSegmented(
            options = MonitorCrushClipCompensation.entries.map { it.label to it.compactLabel },
            selectedLabel = compensation.label, accentSelection = true,
        ) { label ->
            MonitorCrushClipCompensation.entries.firstOrNull { it.label == label }?.let(onCompensation)
        }
    }
}
