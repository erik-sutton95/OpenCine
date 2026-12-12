package com.opencapture.opencine.appkit

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.MonitorMaterial
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.monitorChromeClickable
import com.opencapture.monitorui.monitorMaterial
import com.opencapture.monitorui.monitorScrollFade
import com.opencapture.opencine.multicam.TimecodeJamMode
import kotlinx.coroutines.launch

private val ChipShape = RoundedCornerShape(10.dp)
private val ChipFill = Color.White.copy(alpha = 0.08f)

/**
 * The Timecode Jam panel the stage's TC tool opens (#454): the run mode, the start (a preset or a
 * manual `HH:MM:SS:FF`), each camera with its readiness or last outcome, and the jam. Swift twin:
 * `MultiviewTimecodeJamPanel`.
 */
@Composable
public fun MultiviewTimecodeJamPanel(jam: MultiviewTimecodeJam, onClose: () -> Unit, feedback: () -> Unit = {}) {
    val scope = rememberCoroutineScope()
    LaunchedEffect(jam) { jam.refresh() }
    BoxWithConstraints(
        Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)).pointerInput(Unit) { detectTapGestures { } },
        contentAlignment = Alignment.Center,
    ) {
        Column(
            Modifier.widthIn(max = minOf(460.dp, (maxWidth - 32.dp).coerceAtLeast(0.dp))).fillMaxWidth()
                .heightIn(max = (maxHeight - 24.dp).coerceAtLeast(0.dp))
                .monitorMaterial(MonitorMaterial.Compact, RoundedCornerShape(16.dp))
                .testTag("multiview.timecode.panel"),
        ) {
            Row(
                Modifier.fillMaxWidth().padding(start = 20.dp, end = 12.dp, top = 8.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(stringResource(R.string.appkit_timecode_jam), color = MonitorPalette.text, style = MonitorTypography.text(20f, FontWeight.SemiBold),
                    modifier = Modifier.weight(1f))
                Box(
                    Modifier.heightIn(min = 44.dp).monitorChromeClickable(onClickFeedback = feedback, onClick = onClose)
                        .semantics { role = Role.Button }.testTag("multiview.timecode.done").padding(horizontal = 8.dp),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(stringResource(R.string.appkit_done), color = MonitorPalette.accent, style = MonitorTypography.text(16f))
                }
            }
            val scroll = rememberScrollState()
            Column(
                Modifier.weight(1f, fill = false).monitorScrollFade(scroll).verticalScroll(scroll)
                    .padding(start = 20.dp, end = 20.dp, bottom = 20.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Heading(stringResource(R.string.appkit_mode))
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (mode in TimecodeJamMode.entries) {
                        Chip(mode.label, selected = jam.mode == mode, tag = "multiview.timecode.mode.${mode.label}",
                            modifier = Modifier.weight(1f), feedback = feedback) { jam.select(mode) }
                    }
                }
                Note(stringResource(R.string.appkit_rec_run_counts_only_while_recording))
                Heading(stringResource(R.string.appkit_start))
                for (preset in MultiviewTimecodeJam.PRESETS) {
                    Chip(preset.label, selected = jam.start == preset, tag = "multiview.timecode.preset.${preset.label}",
                        modifier = Modifier.fillMaxWidth(), feedback = feedback) { jam.select(preset) }
                }
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = jam.manualEntry,
                        onValueChange = { jam.manualEntry = it },
                        singleLine = true,
                        placeholder = { Text("HH:MM:SS:FF", color = MonitorPalette.muted) },
                        textStyle = MonitorTypography.text(16f).copy(color = MonitorPalette.text),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { jam.applyManualEntry() }),
                        modifier = Modifier.weight(1f).testTag("multiview.timecode.manual"),
                    )
                    Chip(stringResource(R.string.appkit_set), selected = false, enabled = jam.manualEntryValid, tag = "multiview.timecode.set",
                        feedback = feedback) { jam.applyManualEntry() }
                }
                Heading(stringResource(R.string.appkit_cameras))
                for (camera in jam.cameras) {
                    Row(
                        Modifier.fillMaxWidth().heightIn(min = 44.dp).clip(ChipShape).background(ChipFill)
                            .padding(horizontal = 14.dp, vertical = 8.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        Text(camera.name, color = MonitorPalette.text, style = MonitorTypography.text(15f), modifier = Modifier.weight(1f))
                        Text(jam.status(camera), color = MonitorPalette.secondary, style = MonitorTypography.text(13f))
                    }
                }
                Note(
                    stringResource(R.string.appkit_each_camera_counts_from_the_start),
                )
                Box(
                    Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(ChipShape)
                        .background(if (jam.canJam) MonitorPalette.accent else ChipFill)
                        .alpha(if (jam.canJam) 1f else 0.6f)
                        .monitorChromeClickable(enabled = jam.canJam, onClickFeedback = feedback) { scope.launch { jam.jam() } }
                        .semantics { role = Role.Button }
                        .testTag("multiview.timecode.jam"),
                    contentAlignment = Alignment.Center,
                ) {
                    Text(jam.jamTitle, color = MonitorPalette.text, style = MonitorTypography.text(16f, FontWeight.SemiBold))
                }
                jam.report?.let { report ->
                    Text(report.summary, color = MonitorPalette.secondary, style = MonitorTypography.text(14f),
                        modifier = Modifier.testTag("multiview.timecode.summary"))
                }
            }
        }
    }
}

@Composable
private fun Heading(text: String) {
    Text(text, color = MonitorPalette.muted, style = MonitorTypography.text(13f, FontWeight.SemiBold),
        modifier = Modifier.padding(top = 8.dp))
}

@Composable
private fun Note(text: String) {
    Text(text, color = MonitorPalette.muted, style = MonitorTypography.text(12f))
}

@Composable
private fun Chip(
    title: String,
    selected: Boolean,
    tag: String,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    feedback: () -> Unit,
    onClick: () -> Unit,
) {
    Box(
        modifier.heightIn(min = 44.dp).clip(ChipShape)
            .background(if (selected) MonitorPalette.accent.copy(alpha = 0.3f) else ChipFill)
            .alpha(if (enabled) 1f else 0.5f)
            .monitorChromeClickable(enabled = enabled, onClickFeedback = feedback, onClick = onClick)
            .semantics {
                role = Role.Button
                this.selected = selected
            }
            .testTag(tag)
            .padding(horizontal = 14.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(title, color = MonitorPalette.text, style = MonitorTypography.text(16f))
    }
}
