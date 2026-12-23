package com.opencapture.monitorui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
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
    MonitorSettingsInlineRow(stringResource(R.string.monitor_orientation), help = help, showTopDivider = false, stacked = true) {
        MonitorSettingsChoices(MonitorAudioOrientation.entries, orientation, accentSelection = true,
            title = { it.label }, onSelect = onOrientation)
    }
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_show_db_values), isOn = showDB, stacked = false) { onShowDB(!showDB) }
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
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_horizontal), help = horizontalHelp, isOn = horizontal,
        showTopDivider = false, stacked = false) { onHorizontal(!horizontal) }
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_vertical), help = verticalHelp, isOn = vertical,
        stacked = false) { onVertical(!vertical) }
}

/** [fourByFour] adds the 4x4 row; without it the menu has the three line sets only. */
@Composable
fun MonitorGridMenu(thirds: Boolean, onThirds: (Boolean) -> Unit, phi: Boolean,
    onPhi: (Boolean) -> Unit, diagonal: Boolean, onDiagonal: (Boolean) -> Unit,
    fourByFour: Boolean? = null, onFourByFour: (Boolean) -> Unit = {}) {
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_thirds), isOn = thirds, showTopDivider = false, stacked = false) { onThirds(!thirds) }
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_phi_grid), isOn = phi, stacked = false) { onPhi(!phi) }
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_diagonal), isOn = diagonal, stacked = false) { onDiagonal(!diagonal) }
    if (fourByFour != null) {
        MonitorSettingsSwitchInlineRow(MonitorGridGeometry.FOUR_BY_FOUR_LABEL, isOn = fourByFour, stacked = false,
            testTag = "grid.fourByFour") { onFourByFour(!fourByFour) }
    }
}

/**
 * [safeAreas] adds the action safe and title safe rows; without it the menu has none. [style] adds
 * the Custom ratio, the frame scale, the matte opacity and the guide opacity.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun MonitorGuidesMenu(family: MonitorGuideFamily, selected: Set<MonitorGuideAspect>, mask: Boolean,
    onFamily: (MonitorGuideFamily) -> Unit, onToggle: (MonitorGuideAspect) -> Unit,
    onMask: (Boolean) -> Unit, ratioFeedback: () -> Unit = {},
    choiceBackground: Color = Color(94 / 255f, 98 / 255f, 98 / 255f, .18f),
    safeAreas: MonitorGuideSafeAreas? = null, onSafeAreas: (MonitorGuideSafeAreas) -> Unit = {},
    style: MonitorGuideStyle? = null, onStyle: (MonitorGuideStyle) -> Unit = {}) {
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
        val ratios = MonitorGuideAspect.ratios(family) + listOfNotNull(MonitorGuideAspect.CUSTOM.takeIf { style != null })
        val custom = style?.customRatio ?: MonitorGuideCustomRatio.STANDARD
        ratios.forEach { aspect ->
            val active = aspect in shownSelection
            Text(aspect.label(custom), color = if (active) Color(0xFF08191F) else MonitorPalette.text,
                style = MonitorTypography.text(14f),
                modifier = Modifier.clip(shape).background(if (active) MonitorPalette.accent else choiceBackground)
                    .border(1.dp, if (active) MonitorPalette.accent.copy(alpha = .16f) else MonitorPalette.border, shape)
                    .monitorChromeClickable(onClickFeedback = ratioFeedback) { onToggle(aspect) }
                    .padding(horizontal = 10.dp, vertical = 12.dp))
        }
    }
    Spacer(Modifier.height(10.dp))
    if (style != null) {
        MonitorGuideCustomRatioRow(style, onStyle)
        MonitorGuideStepRow(stringResource(R.string.monitor_frame_scale), MonitorGuideStyle.FRAME_SCALE_HELP, MonitorGuideStyle.FRAME_SCALE_STEPS,
            style.frameScale, "guides.frameScale") { onStyle(style.copy(frameScale = it)) }
    }
    MonitorSettingsSwitchInlineRow(stringResource(R.string.monitor_mask_outside_frame), isOn = mask, showTopDivider = style != null,
        stacked = false) { onMask(!mask) }
    if (style != null && mask) {
        MonitorGuideStepRow(stringResource(R.string.monitor_mask_opacity), MonitorGuideStyle.MASK_OPACITY_HELP, MonitorGuideStyle.MASK_OPACITY_STEPS,
            style.maskOpacity, "guides.maskOpacity") { onStyle(style.copy(maskOpacity = it)) }
    }
    if (safeAreas != null) {
        MonitorGuideSafeAreaKind.entries.forEach { kind -> MonitorGuideSafeAreaRows(kind, safeAreas, onSafeAreas) }
    }
    if (style != null) {
        MonitorGuideStepRow(stringResource(R.string.monitor_guide_opacity), MonitorGuideStyle.OPACITY_HELP, MonitorGuideStyle.OPACITY_STEPS,
            style.opacity, "guides.opacity") { onStyle(style.copy(opacity = it)) }
    }
}

/** One of the guide style's stepped percentages as a row of choices. */
@Composable
private fun MonitorGuideStepRow(title: String, help: String, steps: List<Int>, value: Int, testTag: String,
    onSelect: (Int) -> Unit) {
    MonitorSettingsInlineRow(title, help = help, stacked = true) {
        MonitorSettingsChoices(steps, value, accentSelection = true, testTag = testTag,
            title = { MonitorGuideStyle.label(it) }, onSelect = onSelect)
    }
}

/**
 * The custom ratio, typed as w:h or a decimal. A value off the scale is refused and the field
 * returns to the current ratio.
 */
@Composable
private fun MonitorGuideCustomRatioRow(style: MonitorGuideStyle, onStyle: (MonitorGuideStyle) -> Unit) {
    var draft by remember(style.customRatio) { mutableStateOf(MonitorGuideCustomRatio.label(style.customRatio)) }
    var hadFocus by remember { mutableStateOf(false) }
    val keyboard = LocalSoftwareKeyboardController.current
    fun commit() {
        MonitorGuideCustomRatio.parse(draft)?.takeIf { it != style.customRatio }?.let {
            onStyle(style.copy(customRatio = it))
        }
        draft = MonitorGuideCustomRatio.label(style.customRatio)
        keyboard?.hide()
    }
    MonitorSettingsInlineRow(stringResource(R.string.monitor_custom_ratio), help = MonitorGuideCustomRatio.HELP, showTopDivider = false, stacked = false) {
        val customRatioLabel = stringResource(R.string.monitor_custom_ratio)
        BasicTextField(
            value = draft,
            onValueChange = { draft = it.take(12) },
            textStyle = MonitorTypography.text(13f, FontWeight.SemiBold)
                .copy(color = MonitorPalette.text, textAlign = TextAlign.End),
            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Text, imeAction = ImeAction.Done),
            keyboardActions = KeyboardActions(onDone = { commit() }),
            singleLine = true,
            cursorBrush = SolidColor(MonitorPalette.accent),
            modifier = Modifier.widthIn(min = 64.dp, max = 96.dp).testTag("guides.customRatio")
                .semantics { contentDescription = customRatioLabel }
                .onFocusChanged {
                    if (it.isFocused) hadFocus = true
                    else if (hadFocus) { hadFocus = false; commit() }
                },
        )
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
        MonitorSettingsInlineRow(stringResource(R.string.monitor_x_size, kind.title), help = MonitorGuideSafeAreas.SIZE_HELP, stacked = true) {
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
    MonitorSettingsInlineRow(stringResource(R.string.monitor_ratio), help = help, showTopDivider = false, stacked = true) {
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
        MonitorSettingsInlineRow(stringResource(R.string.monitor_custom_ratio), help = stringResource(R.string.monitor_1_00_2_00_in_0), stacked = true) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                val desqueezeRatioLabel = stringResource(R.string.monitor_desqueeze_ratio)
                Slider(value = factor.toFloat(), onValueChange = { onFactor(it.toDouble()) },
                    valueRange = 1f..2f, steps = 99, modifier = Modifier.weight(1f).semantics {
                        contentDescription = desqueezeRatioLabel
                        stateDescription = MonitorAnamorphicDesqueeze.label(factor)
                    })
                Text(MonitorAnamorphicDesqueeze.label(factor), style = MonitorTypography.text(12f, FontWeight.Medium),
                    color = MonitorPalette.text)
            }
        }
    }
    MonitorSettingsInlineRow(stringResource(R.string.monitor_direction), stacked = true) {
        MonitorSettingsChoices(MonitorDesqueezeDirection.entries, direction, accentSelection = true,
            title = { it.label }, onSelect = onDirection)
    }
}
