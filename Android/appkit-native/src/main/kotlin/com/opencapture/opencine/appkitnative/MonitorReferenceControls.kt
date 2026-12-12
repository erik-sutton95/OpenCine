package com.opencapture.opencine.appkitnative

import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import com.opencapture.monitorui.MonitorConfirmPopup
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.monitorui.MonitorOptionGroup
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorPlaybackActionChip
import com.opencapture.monitorui.MonitorPlaybackCopy
import com.opencapture.monitorui.MonitorReferenceBlink
import com.opencapture.monitorui.MonitorReferenceCopy
import com.opencapture.monitorui.MonitorReferenceMode
import com.opencapture.monitorui.MonitorReferenceSide
import com.opencapture.monitorui.MonitorReferenceTapAction
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.monitorReferenceMatches
import com.opencapture.monitorui.monitorReferenceTapAction
import com.opencapture.monitorui.settings.MonitorSettingsActionPill
import com.opencapture.monitorui.settings.MonitorSettingsChoices
import com.opencapture.monitorui.settings.MonitorSettingsInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsPercentSlider
import com.opencapture.monitorui.settings.MonitorSettingsSwitchInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsValueSlider
import com.opencapture.opencine.cameracontrols.MonitorOperatorPaletteItem
import com.opencapture.opencine.cameracontrols.MonitorOperatorReference
import com.opencapture.opencine.runtime.MonitorReferenceFrame
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

/**
 * The live Reference for the operator surface's typed slot: its `REF` tray chip, its inspector
 * contents and, in Split, the divider's drag target ([handle]). All acquisition stays in the
 * current picture owner ([capture]). An unknown [liveAspect] is not compatible.
 * Swift twin: `MonitorReferenceControls`.
 */
@Composable
fun rememberMonitorOperatorReference(
    store: MonitorReferenceStore,
    canCapture: Boolean,
    liveAspect: Float?,
    handle: (@Composable BoxScope.() -> Unit)?,
    capture: suspend () -> MonitorReferenceFrame?,
): MonitorOperatorReference {
    val reference = store.reference
    val compatible = reference != null && liveAspect != null && monitorReferenceMatches(reference.aspect, liveAspect)
    val active = compatible && canCapture && store.shown
    val save = rememberReferenceSaveFlow(store, canCapture, capture, playback = false)
    // A tray tap with nothing saved captures and shows the frame (issue #466). Until the store
    // has loaded, a saved file is unknown, so the tap opens the options rather than overwrite it.
    val captureAndShow = rememberReferenceSaveFlow(store, canCapture, capture, playback = false, showOnSave = true)
    val tap = monitorReferenceTapAction(hasReference = reference != null, compatible = compatible,
        canCapture = canCapture && store.isLoaded, saving = store.isBusy)
    return MonitorOperatorReference(
        item = MonitorOperatorPaletteItem(MonitorReferenceCopy.CHIP_LABEL, MonitorReferenceCopy.TITLE,
            MonitorReferenceCopy.CHIP_LABEL, null, isOn = active,
            toggle = { if (tap == MonitorReferenceTapAction.CAPTURE) captureAndShow() else store.shown = !store.shown },
            hasOptions = true, glyph = { tint, modifier -> MonitorIcon(MonitorIcon.LAYERS, null, modifier, tint) },
            accessibilityIdentifier = "monitor.assist.${MonitorReferenceCopy.CHIP_LABEL}"),
        opensOptionsOnTap = tap == MonitorReferenceTapAction.OPTIONS,
        options = { ReferenceOptions(store, canCapture, compatible, save) },
        handle = handle.takeIf { active && store.mode == MonitorReferenceMode.SPLIT },
    )
}

/**
 * Playback's paused-frame action: an icon chip in the header beside the rating anchor. It saves
 * at once when nothing is saved, otherwise asks once before replacing, and arms the reference for
 * the next visit to Live View. Swift twin: `MonitorReferencePlaybackChip`.
 */
@Composable
fun MonitorReferencePlaybackAction(
    store: MonitorReferenceStore,
    canCapture: Boolean,
    capture: suspend () -> MonitorReferenceFrame?,
    modifier: Modifier = Modifier,
) {
    val save = rememberReferenceSaveFlow(store, canCapture, capture, playback = true)
    MonitorPlaybackActionChip(MonitorIcon.LAYERS, MonitorPlaybackCopy.USE_AS_REFERENCE, save,
        modifier.testTag("monitor.reference.capture"), active = store.isBusy,
        enabled = canCapture && store.isLoaded && !store.isBusy,
        state = MonitorReferenceCopy.state(store.isBusy, store.reference != null))
}

/**
 * One option group, as the other inspectors use (Swift twin: one `MonitorInspectorCard`): the saved
 * image at most [IMAGE_MAX_HEIGHT] tall at its display aspect with [IMAGE_CORNER] corners, the save
 * action, its status and, for a compatible reference, the comparison settings.
 */
@Composable
private fun ReferenceOptions(store: MonitorReferenceStore, canCapture: Boolean, compatible: Boolean, save: () -> Unit) {
    val reference = store.reference
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState())) {
        MonitorOptionGroup {
            Column(Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
                if (reference != null) ReferenceImage(reference) else {
                    Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                        Text(MonitorReferenceCopy.NO_REFERENCE, color = MonitorPalette.text,
                            style = MonitorTypography.text(13f, FontWeight.SemiBold))
                        Text(MonitorReferenceCopy.NO_REFERENCE_HINT, color = MonitorPalette.secondary,
                            style = MonitorTypography.text(12f))
                    }
                }
                MonitorSettingsActionPill(
                    if (reference == null) MonitorReferenceCopy.SAVE_LIVE_FRAME else MonitorReferenceCopy.REPLACE_REFERENCE,
                    modifier = Modifier.padding(top = 8.dp).testTag("monitor.reference.capture"),
                    enabled = canCapture && store.isLoaded && !store.isBusy, onClick = save)
                val status = when {
                    reference == null -> null
                    store.shown && !canCapture -> MonitorReferenceCopy.WAITING_FOR_PICTURE
                    !compatible -> MonitorReferenceCopy.FRAMING_DIFFERS
                    else -> null
                }
                if (status != null) {
                    Text(status, Modifier.padding(top = 8.dp), color = MonitorPalette.secondary,
                        style = MonitorTypography.text(12f))
                }
                if (reference != null && compatible) ReferenceSettings(store)
            }
        }
    }
}

/** The saved image fitted at its display aspect, centred, with rounded corners. */
@Composable
private fun ReferenceImage(reference: MonitorReferenceStore.Image) {
    val bitmap = reference.bitmap
    val aspect = reference.aspect.takeIf { it.isFinite() && it > 0f }
        ?: (bitmap.width.toFloat() / bitmap.height.coerceAtLeast(1)).coerceAtLeast(0.01f)
    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Image(bitmap.asImageBitmap(), MonitorReferenceCopy.SAVED_REFERENCE,
            Modifier.heightIn(max = IMAGE_MAX_HEIGHT).aspectRatio(aspect, matchHeightConstraintsFirst = true)
                .clip(RoundedCornerShape(IMAGE_CORNER)),
            contentScale = ContentScale.FillBounds)
    }
}

@Composable
private fun ReferenceSettings(store: MonitorReferenceStore) {
    MonitorSettingsSwitchInlineRow(MonitorReferenceCopy.SHOW_REFERENCE, store.shown,
        testTag = "monitor.reference.visible") { store.shown = !store.shown }
    MonitorSettingsInlineRow(MonitorReferenceCopy.MODE, stacked = true) {
        // Choosing a mode also shows the comparison, as on iOS.
        MonitorSettingsChoices(MonitorReferenceMode.entries, store.mode, accentSelection = true,
            title = ::modeTitle, onSelect = { store.mode = it; store.shown = true })
    }
    if (store.mode == MonitorReferenceMode.SPLIT) {
        MonitorSettingsInlineRow(MonitorReferenceCopy.SIDE, stacked = true) {
            MonitorSettingsChoices(MonitorReferenceSide.entries, store.splitSide, accentSelection = true,
                title = { if (it == MonitorReferenceSide.LEFT) MonitorReferenceCopy.LEFT else MonitorReferenceCopy.RIGHT },
                onSelect = { store.splitSide = it })
        }
    }
    if (store.mode == MonitorReferenceMode.BLINK) {
        // Blink swaps the whole picture, so it has an interval rather than an opacity.
        MonitorSettingsInlineRow(MonitorReferenceCopy.BLINK_INTERVAL, stacked = true) {
            MonitorSettingsValueSlider(MonitorReferenceBlink.tenths(store.blinkInterval), 1..100,
                MonitorReferenceCopy.intervalValue(store.blinkInterval),
                onChange = { store.blinkInterval = MonitorReferenceBlink.seconds(it) },
                modifier = Modifier.testTag("monitor.reference.blinkInterval"), labelWidth = 48)
        }
    } else {
        MonitorSettingsInlineRow(MonitorReferenceCopy.OPACITY, stacked = true) {
            val isSplit = store.mode == MonitorReferenceMode.SPLIT
            val opacity = if (isSplit) store.splitOpacity else store.opacity
            MonitorSettingsPercentSlider((opacity * 100).roundToInt(), 0..100) { percent ->
                if (isSplit) store.splitOpacity = percent / 100f else store.opacity = percent / 100f
            }
        }
    }
}

private fun modeTitle(mode: MonitorReferenceMode): String = when (mode) {
    MonitorReferenceMode.BLEND -> MonitorReferenceCopy.BLEND
    MonitorReferenceMode.SPLIT -> MonitorReferenceCopy.SPLIT
    MonitorReferenceMode.BLINK -> MonitorReferenceCopy.BLINK
}

/** The saved image's size and corners in the inspector; Swift twin: `MonitorReferenceControls`. */
private val IMAGE_MAX_HEIGHT = 100.dp
private val IMAGE_CORNER = 6.dp

/**
 * One capture flow for the live inspector, the REF chip and the paused clip: save at once when
 * nothing is saved, otherwise ask once ([MonitorConfirmPopup]) before replacing; a failed capture
 * says so. A Playback save, and a first capture from the REF chip ([showOnSave]), also show the
 * reference.
 */
@Composable
private fun rememberReferenceSaveFlow(
    store: MonitorReferenceStore,
    canCapture: Boolean,
    capture: suspend () -> MonitorReferenceFrame?,
    playback: Boolean,
    showOnSave: Boolean = playback,
): () -> Unit {
    val scope = rememberCoroutineScope()
    val captureCurrent by rememberUpdatedState(capture)
    val admitted by rememberUpdatedState(canCapture)
    var confirming by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    fun save() {
        scope.launch {
            if (!admitted || !store.save(showOnSave = showOnSave) { if (admitted) captureCurrent() else null }) {
                failed = true
            }
        }
    }
    if (confirming) {
        Dialog(onDismissRequest = { confirming = false }, properties = DialogProperties(usePlatformDefaultWidth = false)) {
            MonitorConfirmPopup(title = MonitorReferenceCopy.REPLACE_TITLE, confirmTitle = MonitorReferenceCopy.REPLACE_CONFIRM,
                onDismiss = { confirming = false }, onConfirm = { confirming = false; save() }, destructive = false,
                cancelTitle = MonitorReferenceCopy.CANCEL)
        }
    }
    if (failed) AlertDialog(
        onDismissRequest = { failed = false },
        title = { Text(MonitorReferenceCopy.UNAVAILABLE_TITLE) },
        text = { Text(if (playback) MonitorReferenceCopy.UNAVAILABLE_PLAYBACK else MonitorReferenceCopy.UNAVAILABLE_LIVE) },
        confirmButton = { TextButton(onClick = { failed = false }) { Text(MonitorReferenceCopy.OK) } },
    )
    return { if (store.reference == null) save() else confirming = true }
}
