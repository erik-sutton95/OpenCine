package com.opencapture.opencine.cameracontrols

import android.content.ClipboardManager
import android.content.Context
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.findViewTreeLifecycleOwner
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTeleprompterCopy as Copy
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.TeleprompterReader
import com.opencapture.monitorui.TeleprompterScript
import com.opencapture.monitorui.settings.MonitorSettingsActionPill
import com.opencapture.monitorui.settings.MonitorSettingsRowCard
import com.opencapture.monitorui.settings.MonitorSettingsSwitchInlineRow
import com.opencapture.monitorui.settings.MonitorSettingsValueSlider
import com.opencapture.opencine.appkit.MonitorTeleprompterModel
import kotlinx.coroutines.launch
import java.net.URI
import kotlin.math.roundToInt

/** In-app script import, preview and editing. Only Use script replaces the saved offline copy. */
@Composable
public fun MonitorTeleprompterScreen(model: MonitorTeleprompterModel, onClose: () -> Unit,
    onUseScript: (() -> Unit)? = null) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var editing by remember { mutableStateOf(false) }
    var reading by remember { mutableStateOf(false) }
    var showLink by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf("") }
    var link by remember { mutableStateOf("") }
    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) scope.launch { model.load { MonitorTeleprompterImport.document(context.contentResolver, uri) } }
    }
    MonitorTeleprompterLifetime(model)
    DisposableEffect(model) {
        model.pause()
        onDispose { model.pause(); model.cancelImport() }
    }
    BackHandler {
        when {
            reading -> { model.pause(); reading = false }
            editing -> { model.cancelImport(); editing = false }
            model.candidate != null || model.busy -> model.cancelImport()
            else -> onClose()
        }
    }
    val script = model.script
    if (reading && script != null) {
        Box(Modifier.fillMaxSize().background(MonitorPalette.backgroundDeep).testTag("teleprompter.reader").safeDrawingPadding()) {
            TeleprompterReader(script.text, model.fontSize, model.speed, model.mirrored, 1f,
                model.playing, model.position, model::seek, model::pause, model::togglePlayback, model::reset,
                Modifier.fillMaxSize(), onSettings = { model.pause(); reading = false })
        }
        return
    }

    Column(Modifier.fillMaxSize().background(MonitorPalette.background).safeDrawingPadding().imePadding().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(if (editing) Copy.editScript else Copy.title, modifier = Modifier.weight(1f),
                style = MonitorTypography.text(20f, FontWeight.Bold), color = MonitorPalette.text)
            if (editing) {
                MonitorSettingsActionPill(Copy.cancel) { model.cancelImport(); editing = false }
                MonitorSettingsActionPill(Copy.done, enabled = !model.busy) {
                    scope.launch {
                        model.previewText(draft, edited = true)
                        if (model.useCandidate()) editing = false
                    }
                }
            } else {
                if (script != null) MonitorSettingsActionPill(Copy.read, modifier = Modifier.testTag("teleprompter.read")) {
                    model.pause(); reading = true
                }
                MonitorSettingsActionPill(Copy.close, modifier = Modifier.testTag("teleprompter.close"), onClick = onClose)
            }
        }
        if (editing) {
            ScriptField(draft, { draft = it }, Copy.script, false,
                Modifier.weight(1f).fillMaxWidth().testTag("teleprompter.script.editor"))
            model.error?.let { ScriptNote(it, error = true) }
        } else {
            Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState())
                .testTag("teleprompter.manager.controls"), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (script != null && model.candidate == null) MonitorSettingsRowCard(script.sourceLabel) {
                    ScriptNote(Copy.saved)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        MonitorSettingsActionPill(Copy.edit, modifier = Modifier.testTag("teleprompter.edit")) {
                            model.cancelImport(); model.pause(); draft = script.text; editing = true
                        }
                        script.sourceUrl?.let { source ->
                            MonitorSettingsActionPill(Copy.refresh, enabled = !model.busy,
                                modifier = Modifier.testTag("teleprompter.import.refresh")) {
                                scope.launch { model.previewLink(source) }
                            }
                        }
                    }
                }
                MonitorSettingsRowCard(Copy.add) {
                    if (script == null) ScriptNote(Copy.emptyHelp)
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        MonitorSettingsActionPill(Copy.paste, enabled = !model.busy, modifier = Modifier.testTag("teleprompter.import.paste")) {
                            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                            val text = clipboard.primaryClip?.getItemAt(0)?.text?.toString().orEmpty()
                            scope.launch { model.previewText(text) }
                        }
                        MonitorSettingsActionPill(Copy.file, enabled = !model.busy,
                            modifier = Modifier.testTag("teleprompter.import.file")) {
                            importer.launch(arrayOf("text/*", "application/octet-stream"))
                        }
                        MonitorSettingsActionPill(Copy.link, enabled = !model.busy, modifier = Modifier.testTag("teleprompter.import.link")) {
                            showLink = !showLink
                        }
                    }
                    if (showLink) {
                        ScriptNote(Copy.linkHelp)
                        ScriptField(link, { link = it }, Copy.link, true, Modifier.fillMaxWidth().testTag("teleprompter.import.url"))
                        MonitorSettingsActionPill(Copy.preview, enabled = !model.busy, modifier = Modifier.testTag("teleprompter.import.load")) {
                            val submitted = link
                            showLink = false
                            link = ""
                            scope.launch { model.previewLink(submitted) }
                        }
                    }
                    if (model.busy) {
                        ScriptNote(Copy.loading)
                        MonitorSettingsActionPill(Copy.cancel, onClick = model::cancelImport)
                    }
                    model.error?.let { ScriptNote(it, error = true) }
                }
                model.candidate?.let { preview ->
                    MonitorSettingsRowCard(Copy.preview) {
                        ScriptNote(preview.sourceLabel)
                        Text(preview.text.take(4000), style = MonitorTypography.text(15f, FontWeight.Normal),
                            color = MonitorPalette.text, modifier = Modifier.testTag("teleprompter.import.preview"))
                        ScriptNote(if (preview.text.length > 4000) Copy.previewLimit else Copy.replaceHelp)
                        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            MonitorSettingsActionPill(Copy.use, modifier = Modifier.testTag("teleprompter.import.use")) {
                                if (model.useCandidate()) onUseScript?.invoke()
                            }
                            MonitorSettingsActionPill(Copy.cancel, onClick = model::cancelImport)
                        }
                    }
                }
                MonitorSettingsRowCard(Copy.settings) { MonitorTeleprompterOptions(model) }
            }
        }
    }
}

internal val TeleprompterScript.sourceLabel: String
    get() {
        val source = sourceUrl ?: return name
        return runCatching { URI(source).host }.getOrNull() ?: Copy.script
    }

@Composable
private fun ScriptField(value: String, onChange: (String) -> Unit, label: String, singleLine: Boolean, modifier: Modifier) {
    val shape = RoundedCornerShape(12.dp)
    BasicTextField(value, onChange, modifier.clip(shape).background(MonitorPalette.surface)
        .border(1.dp, MonitorPalette.border, shape).heightIn(min = 44.dp).padding(12.dp)
        .semantics { contentDescription = label },
        singleLine = singleLine, textStyle = MonitorTypography.text(15f, FontWeight.Normal).copy(color = MonitorPalette.text),
        cursorBrush = SolidColor(MonitorPalette.accent))
}

@Composable
private fun ScriptNote(text: String, error: Boolean = false) {
    Text(text, style = MonitorTypography.text(13f, FontWeight.Normal),
        color = if (error) MonitorPalette.digitalCrop else MonitorPalette.secondary,
        modifier = if (error) Modifier.testTag("teleprompter.error") else Modifier)
}

/** Keeps playback paused across background transitions without changing any camera state. */
@Composable
internal fun MonitorTeleprompterLifetime(model: MonitorTeleprompterModel) {
    val lifecycle = LocalView.current.findViewTreeLifecycleOwner()?.lifecycle
    DisposableEffect(model, lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_PAUSE) model.pause() }
        lifecycle?.addObserver(observer)
        onDispose { lifecycle?.removeObserver(observer); model.pause() }
    }
}

/** The ordinary assist inspector's options, also available before connecting a camera. */
@Composable
internal fun MonitorTeleprompterOptions(model: MonitorTeleprompterModel, onManage: (() -> Unit)? = null) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        onManage?.let { open ->
            MonitorSettingsActionPill(Copy.manage, modifier = Modifier.testTag("teleprompter.manage")) {
                model.pause(); open()
            }
        }
        ScriptSlider(Copy.textSize, model.fontSize.roundToInt(), 24..72, "teleprompter.fontSize") { model.updateFontSize(it.toFloat()) }
        ScriptSlider(Copy.speed, model.speed.roundToInt(), 10..300, "teleprompter.speed") { model.updateSpeed(it.toFloat()) }
        ScriptSlider(Copy.opacity, (model.backgroundOpacity * 100).roundToInt(), 0..100, "teleprompter.opacity", "%") {
            model.updateBackgroundOpacity(it / 100f)
        }
        MonitorSettingsSwitchInlineRow(Copy.livePreview, model.showsPreview, testTag = "teleprompter.preview") {
            model.updateShowsPreview(!model.showsPreview)
        }
        MonitorSettingsSwitchInlineRow(Copy.mirror, model.mirrored, testTag = "teleprompter.mirror") {
            model.updateMirrored(!model.mirrored)
        }
    }
}

@Composable
private fun ScriptSlider(title: String, value: Int, range: IntRange, tag: String, suffix: String = "", change: (Int) -> Unit) {
    ScriptNote(title)
    MonitorSettingsValueSlider(value, range, value.toString() + suffix, change,
        modifier = Modifier.testTag(tag).semantics { contentDescription = title })
}

/** Shared modal presenter for Settings and the live monitor, with the host's screen-awake policy. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
public fun MonitorTeleprompterDialog(model: MonitorTeleprompterModel, onClose: () -> Unit,
    onUseScript: (() -> Unit)? = null, keepAwake: Boolean = (LocalActivity.current?.window?.attributes?.flags ?: 0) and
        WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON != 0) {
    val contents = @Composable {
        val view = LocalView.current
        DisposableEffect(view, keepAwake) {
            val previous = view.keepScreenOn
            view.keepScreenOn = keepAwake
            onDispose { view.keepScreenOn = previous }
        }
        MonitorTeleprompterScreen(model, onClose, onUseScript)
    }
    if (!model.hasScript) {
        ModalBottomSheet(onDismissRequest = onClose, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            shape = RoundedCornerShape(topStart = 12.dp, topEnd = 12.dp),
            containerColor = MonitorPalette.background, contentColor = MonitorPalette.text) {
            contents()
        }
    } else {
        Dialog(onDismissRequest = onClose,
            properties = DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false)) { contents() }
    }
}

/** Frame-rate reading progress is observed only here, never by the native monitor composition. */
@Composable
internal fun MonitorTeleprompterOverlay(model: MonitorTeleprompterModel, modifier: Modifier, enabled: Boolean, onSettings: () -> Unit) {
    val script = model.script ?: return
    TeleprompterReader(script.text, model.fontSize, model.speed, model.mirrored,
        if (model.showsPreview) model.backgroundOpacity else 1f,
        model.playing, model.position, model::seek, model::pause, model::togglePlayback, model::reset, modifier, enabled, onSettings)
}
