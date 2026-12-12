package com.opencapture.opencine.cameracontrols

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.settings.MonitorSettingsActionPill
import com.opencapture.monitorui.settings.MonitorSettingsInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsRowCard
import com.opencapture.monitorui.settings.MonitorSettingsSwitchInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsValueText
import com.opencapture.opencine.appkit.MonitorInterfaceLayoutModel
import com.opencapture.opencine.appkit.MonitorReadoutTile
import com.opencapture.opencine.appkit.MonitorInterfaceLayoutCopy as Copy

/**
 * The Display tab's readouts and layout card: the camera values size (the record button
 * keeps its size), a switch for each readout tile the app's sources report in video and in photo, and
 * Reset On-Screen Tool Positions. Swift twin: `MonitorSettingsInterfaceLayoutCard`.
 */
@Composable
internal fun SettingsInterfaceLayout(model: MonitorInterfaceLayoutModel?, resetPositions: (() -> Unit)?,
    feedback: () -> Unit) {
    if (model == null && resetPositions == null) return
    var positionsReset by remember { mutableStateOf(false) }
    MonitorSettingsRowCard(Copy.TITLE) {
        if (model != null) {
            MonitorSettingsInlineRow(Copy.SIZE, Copy.SIZE_HELP, showTopDivider = false) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.testTag("monitor.settings.interface.size").semantics {
                        stateDescription = Copy.sizeLabel(model.sizePercent)
                    }) {
                    MonitorSettingsActionPill("-", enabled = model.canShrink,
                        modifier = Modifier.semantics { contentDescription = Copy.SMALLER }) {
                        feedback(); model.stepSize(-1)
                    }
                    Row(Modifier.widthIn(min = 48.dp), horizontalArrangement = Arrangement.Center) {
                        MonitorSettingsValueText(Copy.sizeLabel(model.sizePercent))
                    }
                    MonitorSettingsActionPill("+", enabled = model.canGrow,
                        modifier = Modifier.semantics { contentDescription = Copy.LARGER }) {
                        feedback(); model.stepSize(1)
                    }
                }
            }
            InterfaceTiles(model, Copy.VIDEO_TILES, model.videoTiles, photo = false, feedback)
            InterfaceTiles(model, Copy.PHOTO_TILES, model.photoTiles, photo = true, feedback)
        }
        if (resetPositions != null) {
            MonitorSettingsInlineRow(Copy.RESET_POSITIONS, Copy.RESET_POSITIONS_HELP, showTopDivider = model != null,
                stacked = true) {
                MonitorSettingsActionPill(stringResource(R.string.controls_reset), modifier = Modifier.testTag("monitor.settings.interface.resetPositions")
                    .semantics { contentDescription = Copy.RESET_POSITIONS }) {
                    feedback(); resetPositions(); positionsReset = true
                }
            }
            if (positionsReset) {
                Text(Copy.POSITIONS_RESET, style = MonitorTypography.text(11f), color = MonitorPalette.muted,
                    modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp).testTag("monitor.settings.interface.positionsReset"))
            }
        }
    }
}

@Composable
private fun InterfaceTiles(model: MonitorInterfaceLayoutModel, title: String, tiles: List<MonitorReadoutTile>,
    photo: Boolean, feedback: () -> Unit) {
    if (tiles.isEmpty()) return
    Text(title.uppercase(), style = MonitorTypography.text(10.5f, FontWeight.Bold), color = MonitorPalette.muted,
        textAlign = TextAlign.Start,
        modifier = Modifier.fillMaxWidth().padding(top = 14.dp, bottom = 4.dp).semantics { heading() })
    tiles.forEachIndexed { index, tile ->
        MonitorSettingsSwitchInlineRow(tile.title, model.isShown(tile, photo),
            help = tile.help ?: if (index == 0) Copy.TILES_HELP else null,
            testTag = "monitor.settings.interface.${if (photo) "photo" else "video"}.${tile.raw}") {
            feedback(); model.toggle(tile, photo)
        }
    }
}
