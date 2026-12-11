package com.opencapture.monitorui.settings

import androidx.compose.ui.res.stringResource
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import com.opencapture.monitorui.R

/** Source-interpreted connection facts; no transport or credential storage ownership. */
@Composable
fun MonitorConnectionSettings(
    transport: String, transportHelp: String, phase: String, phaseHelp: String,
    network: String? = null, networkHelp: String = "",
) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_connection)) {
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_current_transport), help = transportHelp, showTopDivider = false) {
            MonitorSettingsValueText(transport)
        }
        MonitorSettingsInlineRow(title = stringResource(R.string.monitor_phase), help = phaseHelp) { MonitorSettingsValueText(phase) }
        if (network != null) {
            MonitorSettingsInlineRow(title = stringResource(R.string.monitor_camera_wi_fi), help = networkHelp) { MonitorSettingsValueText(network) }
        }
    }
}

data class MonitorSavedCameraSummary(val id: String, val name: String, val detail: String, val network: String? = null)

/** Read-only summaries; pairing remains the host's cameras flow. */
@Composable
fun MonitorSavedCameraSettings(cameras: List<MonitorSavedCameraSummary>, emptyHelp: String) {
    MonitorSettingsRowCard(title = stringResource(R.string.monitor_your_cameras)) {
        if (cameras.isEmpty()) {
            MonitorSettingsInlineRow(title = stringResource(R.string.monitor_saved), help = emptyHelp, showTopDivider = false) {
                MonitorSettingsValueText(stringResource(R.string.monitor_none))
            }
        } else {
            cameras.forEachIndexed { index, camera ->
                key(camera.id) {
                    MonitorSettingsInlineRow(title = camera.name, help = camera.detail, showTopDivider = index > 0) {
                        MonitorSettingsValueText(camera.network ?: stringResource(R.string.monitor_saved))
                    }
                }
            }
        }
    }
}
