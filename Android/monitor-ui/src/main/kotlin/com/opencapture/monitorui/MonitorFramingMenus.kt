package com.opencapture.monitorui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.opencapture.monitorui.settings.MonitorSettingsChoices
import com.opencapture.monitorui.settings.MonitorSettingsInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsSwitchInlineRow
import com.opencapture.opencine.media.MonitorNDFilterNotation
import com.opencapture.opencine.media.MonitorDesqueezePreset
import com.opencapture.opencine.media.MonitorDesqueezeDirection
import com.opencapture.opencine.media.MonitorAnamorphicDesqueeze

@Composable
fun MonitorAssistHelp(text: String) { Text(text, color = MonitorPalette.muted, fontSize = 13.sp) }

@Composable
fun MonitorAudioMenu(orientation: MonitorAudioOrientation, onOrientation: (MonitorAudioOrientation) -> Unit,
    showDB: Boolean, onShowDB: (Boolean) -> Unit, help: String) {
    MonitorSettingsInlineRow("Orientation", help = help, showTopDivider = false, stacked = true) {
        MonitorSettingsChoices(MonitorAudioOrientation.entries, orientation, accentSelection = true,
            title = { it.label }, onSelect = onOrientation)
    }
    MonitorSettingsSwitchInlineRow("Show dB values", isOn = showDB, stacked = false) { onShowDB(!showDB) }
}

@Composable
fun MonitorNDMenu(notation: MonitorNDFilterNotation, onNotation: (MonitorNDFilterNotation) -> Unit,
    title: String, notationHelp: String, help: String) {
    MonitorSettingsInlineRow(title, help = notationHelp, showTopDivider = false, stacked = true) {
        MonitorSettingsChoices(MonitorNDFilterNotation.entries, notation, accentSelection = true,
            title = { it.editorLabel }, onSelect = onNotation)
    }
    MonitorAssistHelp(help)
}

@Composable
fun MonitorMirrorMenu(horizontal: Boolean, onHorizontal: (Boolean) -> Unit,
    vertical: Boolean, onVertical: (Boolean) -> Unit, explanation: String,
    horizontalHelp: String, verticalHelp: String) {
    MonitorAssistHelp(explanation)
    Spacer(Modifier.height(8.dp))
    MonitorSettingsSwitchInlineRow("Horizontal", help = horizontalHelp, isOn = horizontal,
        showTopDivider = false, stacked = false) { onHorizontal(!horizontal) }
    MonitorSettingsSwitchInlineRow("Vertical", help = verticalHelp, isOn = vertical,
        stacked = false) { onVertical(!vertical) }
}

@Composable
fun MonitorGridMenu(thirds: Boolean, onThirds: (Boolean) -> Unit, phi: Boolean,
    onPhi: (Boolean) -> Unit, diagonal: Boolean, onDiagonal: (Boolean) -> Unit) {
    MonitorSettingsSwitchInlineRow("Thirds", isOn = thirds, showTopDivider = false, stacked = false) { onThirds(!thirds) }
    MonitorSettingsSwitchInlineRow("Phi Grid", isOn = phi, stacked = false) { onPhi(!phi) }
    MonitorSettingsSwitchInlineRow("Diagonal", isOn = diagonal, stacked = false) { onDiagonal(!diagonal) }
}

/** [safeAreas] adds the action safe and title safe rows; without it the menu has none. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun MonitorGuidesMenu(family: MonitorGuideFamily, selected: Set<MonitorGuideAspect>, mask: Boolean,
    onFamily: (MonitorGuideFamily) -> Unit, onToggle: (MonitorGuideAspect) -> Unit,
    onMask: (Boolean) -> Unit, ratioFeedback: () -> Unit = {},
    choiceBackground: Color = Color(94 / 255f, 98 / 255f, 98 / 255f, .18f),
    safeAreas: MonitorGuideSafeAreas? = null, onSafeAreas: (MonitorGuideSafeAreas) -> Unit = {}) {
    val shownSelection = selected.toSet()
    Row(Modifier.fillMaxWidth().monitorTabStrip()) {
        MonitorGuideFamily.entries.forEachIndexed { index, option ->
            val active = family == option
            MonitorTab(active, { onFamily(option) }, Modifier.weight(1f), separator = index > 0,
                accessibilityLabel = option.label) {
                Text(option.label, color = if (active) MonitorPalette.accent else MonitorPalette.muted,
                    style = MonitorTypography.text(13f, FontWeight.SemiBold), maxLines = 1)
            }
        }
    }
    Spacer(Modifier.height(10.dp))
    val shape = RoundedCornerShape(12.dp)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        MonitorGuideAspect.ratios(family).forEach { aspect ->
            val active = aspect in shownSelection
            Text(aspect.label, color = if (active) Color(0xFF08191F) else MonitorPalette.text,
                style = MonitorTypography.text(14f),
                modifier = Modifier.clip(shape).background(if (active) MonitorPalette.accent else choiceBackground)
                    .border(1.dp, if (active) MonitorPalette.accent.copy(alpha = .16f) else MonitorPalette.border, shape)
                    .monitorChromeClickable(onClickFeedback = ratioFeedback) { onToggle(aspect) }
                    .padding(horizontal = 10.dp, vertical = 12.dp))
        }
    }
    Spacer(Modifier.height(10.dp))
    MonitorSettingsSwitchInlineRow("Mask outside frame", isOn = mask, showTopDivider = false,
        stacked = false) { onMask(!mask) }
    if (safeAreas != null) {
        MonitorGuideSafeAreaKind.entries.forEach { kind -> MonitorGuideSafeAreaRows(kind, safeAreas, onSafeAreas) }
    }
}

/** One safe area's switch and, while it is on, its size. */
@Composable
private fun MonitorGuideSafeAreaRows(kind: MonitorGuideSafeAreaKind, areas: MonitorGuideSafeAreas,
    onChange: (MonitorGuideSafeAreas) -> Unit) {
    val on = areas.isOn(kind)
    val label = MonitorGuideSafeAreas.label(areas.percent(kind))
    MonitorSettingsSwitchInlineRow(kind.title, isOn = on, help = kind.help, stacked = false,
        testTag = "guides.safeArea.${kind.name.lowercase()}") { onChange(areas.withOn(kind, !on)) }
    if (on) {
        MonitorSettingsInlineRow("${kind.title} size", help = MonitorGuideSafeAreas.SIZE_HELP, stacked = true) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Slider(value = areas.percent(kind).toFloat(),
                    onValueChange = { onChange(areas.withPercent(kind, kotlin.math.round(it).toInt())) },
                    valueRange = MonitorGuideSafeAreas.MIN_PERCENT.toFloat()..MonitorGuideSafeAreas.MAX_PERCENT.toFloat(),
                    steps = MonitorGuideSafeAreas.MAX_PERCENT - MonitorGuideSafeAreas.MIN_PERCENT - 1,
                    modifier = Modifier.weight(1f).semantics {
                        contentDescription = "${kind.title} size"
                        stateDescription = label
                    })
                Text(label, style = MonitorTypography.text(12f, FontWeight.Medium), color = MonitorPalette.text)
            }
        }
    }
}

@Composable
fun MonitorDesqueezeMenu(preset: MonitorDesqueezePreset, custom: Boolean, factor: Double,
    direction: MonitorDesqueezeDirection, help: String, onSelect: (MonitorDesqueezePreset?) -> Unit,
    onFactor: (Double) -> Unit, onDirection: (MonitorDesqueezeDirection) -> Unit) {
    MonitorSettingsInlineRow("Ratio", help = help, showTopDivider = false, stacked = true) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            val selected = if (custom) null else preset
            // Eight presets and Custom: three rows of three.
            (MonitorDesqueezePreset.entries.map { it as MonitorDesqueezePreset? } + null).chunked(3).forEach { row ->
                MonitorSettingsChoices(row, selected, accentSelection = true,
                    title = { it?.label ?: "Custom" }, onSelect = onSelect)
            }
        }
    }
    if (custom) {
        MonitorSettingsInlineRow("Custom ratio", help = "1.00×–2.00× in 0.01 increments.", stacked = true) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Slider(value = factor.toFloat(), onValueChange = { onFactor(it.toDouble()) },
                    valueRange = 1f..2f, steps = 99, modifier = Modifier.weight(1f).semantics {
                        contentDescription = "Anamorphic desqueeze custom ratio"
                        stateDescription = MonitorAnamorphicDesqueeze.label(factor)
                    })
                Text(MonitorAnamorphicDesqueeze.label(factor), style = MonitorTypography.text(12f, FontWeight.Medium),
                    color = MonitorPalette.text)
            }
        }
    }
    MonitorSettingsInlineRow("Direction", stacked = true) {
        MonitorSettingsChoices(MonitorDesqueezeDirection.entries, direction, accentSelection = true,
            title = { it.label }, onSelect = onDirection)
    }
}
