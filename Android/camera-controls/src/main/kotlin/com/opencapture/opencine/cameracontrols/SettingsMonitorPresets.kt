package com.opencapture.opencine.cameracontrols

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.settings.MonitorSettingsActionPill
import com.opencapture.monitorui.settings.MonitorSettingsInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsRowCard
import com.opencapture.opencine.appkit.MonitorSetupPreset
import com.opencapture.opencine.appkit.MonitorSetupPresetCopy as Copy
import com.opencapture.opencine.appkit.MonitorSetupPresetsModel

private sealed interface MonitorPresetPrompt {
    data object SaveNew : MonitorPresetPrompt
    data class Rename(val preset: MonitorSetupPreset) : MonitorPresetPrompt
    data class SaveOver(val preset: MonitorSetupPreset) : MonitorPresetPrompt
    data class Delete(val preset: MonitorSetupPreset) : MonitorPresetPrompt
}

/**
 * The Display tab's monitor presets card: save the monitor's setup as a new preset, tap a preset to
 * apply it, touch and hold one to save over it, rename it or delete it. Nothing here reaches the
 * camera. Swift twin: `MonitorSettingsMonitorPresetsCard`.
 */
@Composable
internal fun SettingsMonitorPresets(model: MonitorSetupPresetsModel?, feedback: () -> Unit) {
    model ?: return
    var prompt by remember { mutableStateOf<MonitorPresetPrompt?>(null) }
    var name by remember { mutableStateOf("") }
    MonitorSettingsRowCard(Copy.TITLE) {
        MonitorSettingsInlineRow(Copy.SAVE_NEW, Copy.HELP, showTopDivider = false) {
            MonitorSettingsActionPill(stringResource(R.string.controls_save), modifier = Modifier.testTag("monitor.settings.monitorPresets.save")
                .semantics { contentDescription = Copy.SAVE_NEW }) {
                feedback(); name = ""; prompt = MonitorPresetPrompt.SaveNew
            }
        }
        val presets = model.presets
        if (presets.isEmpty()) MonitorPresetNote(Copy.EMPTY)
        for (preset in presets) {
            MonitorPresetRow(preset, model.summary(preset),
                apply = { feedback(); model.apply(preset.id) },
                ask = { next ->
                    feedback()
                    if (next is MonitorPresetPrompt.Rename) name = preset.name
                    prompt = next
                })
        }
        model.message?.let { MonitorPresetNote(it, Modifier.testTag("monitor.settings.monitorPresets.message")) }
    }
    when (val current = prompt) {
        null -> Unit
        MonitorPresetPrompt.SaveNew, is MonitorPresetPrompt.Rename -> AlertDialog(onDismissRequest = { prompt = null },
            title = { Text(if (current is MonitorPresetPrompt.Rename) stringResource(R.string.controls_rename_preset) else Copy.SAVE_NEW) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (current == MonitorPresetPrompt.SaveNew) Text(stringResource(R.string.controls_saves_the_monitor_as_it_is))
                    OutlinedTextField(value = name, onValueChange = { name = it }, singleLine = true,
                        placeholder = { Text(model.suggestedName) },
                        modifier = Modifier.fillMaxWidth().testTag("monitor.settings.monitorPresets.name"))
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    prompt = null
                    if (current is MonitorPresetPrompt.Rename) model.rename(current.preset.id, name) else model.saveNew(name)
                }) { Text(stringResource(R.string.controls_save)) }
            },
            dismissButton = { TextButton(onClick = { prompt = null }) { Text(stringResource(R.string.controls_cancel)) } })
        is MonitorPresetPrompt.SaveOver -> AlertDialog(onDismissRequest = { prompt = null },
            title = { Text(stringResource(R.string.controls_save_over_preset)) },
            text = { Text(stringResource(R.string.controls_x_takes_the_monitor_as_it, current.preset.name)) },
            confirmButton = { TextButton(onClick = { prompt = null; model.saveOver(current.preset.id) }) { Text(Copy.SAVE_OVER) } },
            dismissButton = { TextButton(onClick = { prompt = null }) { Text(stringResource(R.string.controls_cancel)) } })
        is MonitorPresetPrompt.Delete -> AlertDialog(onDismissRequest = { prompt = null },
            title = { Text(stringResource(R.string.controls_delete_preset)) },
            text = { Text(Copy.deleteMessage(current.preset.name)) },
            confirmButton = { TextButton(onClick = { prompt = null; model.delete(current.preset.id) }) { Text(Copy.DELETE) } },
            dismissButton = { TextButton(onClick = { prompt = null }) { Text(stringResource(R.string.controls_cancel)) } })
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun MonitorPresetRow(
    preset: MonitorSetupPreset, summary: String, apply: () -> Unit, ask: (MonitorPresetPrompt) -> Unit,
) {
    var menu by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth()) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(MonitorPalette.border))
        Box {
            Row(Modifier.fillMaxWidth().heightIn(min = 50.dp)
                .combinedClickable(onClickLabel = Copy.APPLY, onLongClickLabel = "Preset options",
                    onLongClick = { menu = true }, onClick = apply)
                .semantics {
                    contentDescription = preset.name
                    stateDescription = summary
                    customActions = listOf(
                        CustomAccessibilityAction(Copy.SAVE_OVER) { ask(MonitorPresetPrompt.SaveOver(preset)); true },
                        CustomAccessibilityAction(Copy.RENAME) { ask(MonitorPresetPrompt.Rename(preset)); true },
                        CustomAccessibilityAction(Copy.DELETE) { ask(MonitorPresetPrompt.Delete(preset)); true },
                    )
                }
                .testTag("monitor.settings.monitorPresets.apply")
                .padding(vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(preset.name, style = MonitorTypography.text(13f, FontWeight.SemiBold),
                        color = MonitorPalette.text, maxLines = 1)
                    Text(summary, style = MonitorTypography.text(11f), color = MonitorPalette.muted, maxLines = 2)
                }
                Text(Copy.APPLY.uppercase(), style = MonitorTypography.text(10.5f, FontWeight.Bold),
                    color = MonitorPalette.accent)
            }
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                DropdownMenuItem(text = { Text(Copy.SAVE_OVER) },
                    onClick = { menu = false; ask(MonitorPresetPrompt.SaveOver(preset)) })
                DropdownMenuItem(text = { Text(Copy.RENAME) },
                    onClick = { menu = false; ask(MonitorPresetPrompt.Rename(preset)) })
                DropdownMenuItem(text = { Text(Copy.DELETE) },
                    onClick = { menu = false; ask(MonitorPresetPrompt.Delete(preset)) })
            }
        }
    }
}

@Composable
private fun MonitorPresetNote(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MonitorTypography.text(11f), color = MonitorPalette.muted,
        modifier = modifier.fillMaxWidth().padding(vertical = 8.dp))
}
