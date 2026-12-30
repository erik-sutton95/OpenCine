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
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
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
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.findViewTreeLifecycleOwner
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorTeleprompterCopy as Copy
import com.opencapture.monitorui.MonitorTypography
import com.opencapture.monitorui.TeleprompterReader
import com.opencapture.monitorui.TeleprompterScript
import com.opencapture.monitorui.monitorScrollFade
import com.opencapture.monitorui.settings.MonitorSettingsActionPill
import com.opencapture.monitorui.settings.MonitorSettingsInlineRow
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
                Modifier.fillMaxSize(), onSettings = { model.pause(); reading = false }, onSpeed = model::updateSpeed)
        }
        return
    }

    val candidate = model.candidate
    Column(Modifier.fillMaxSize().background(MonitorPalette.background).safeDrawingPadding().imePadding()
        .padding(horizontal = 14.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        // The Settings page's own shape: back at the leading edge, title and subtitle, then actions.
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            MonitorChromeButton(MonitorIcon.CHEVRON_LEFT, if (editing) Copy.cancel else Copy.close,
                Modifier.testTag(if (editing) "teleprompter.edit.cancel" else "teleprompter.close")) {
                model.cancelImport()
                if (editing) editing = false else { model.pause(); onClose() }
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(if (editing) Copy.editScript else Copy.title, maxLines = 1,
                    style = MonitorTypography.text(17f, FontWeight.SemiBold), color = MonitorPalette.text)
                if (!editing) Text(Copy.subtitle, maxLines = 2,
                    style = MonitorTypography.text(10.5f, FontWeight.Normal), color = MonitorPalette.muted)
            }
            if (editing) PrimaryPill(Copy.done, enabled = !model.busy) {
                scope.launch {
                    model.previewText(draft, edited = true)
                    if (model.useCandidate()) editing = false
                }
            } else if (script != null && candidate == null) {
                PrimaryPill(Copy.read, Modifier.testTag("teleprompter.read"), MonitorIcon.PLAY) { model.pause(); reading = true }
            }
        }
        if (editing) {
            ScriptField(draft, { draft = it }, Copy.script, false,
                Modifier.weight(1f).fillMaxWidth().testTag("teleprompter.script.editor"), fontSize = 20f)
            model.error?.let { ScriptError(it) }
        } else if (candidate != null) {
            ImportPreview(candidate, replaces = script != null, error = model.error, modifier = Modifier.weight(1f),
                onCancel = model::cancelImport) { if (model.useCandidate()) onUseScript?.invoke() }
        } else {
            val scripts = @Composable {
                if (script != null) SavedScriptCard(script, model.busy,
                    onRefresh = { source -> scope.launch { model.previewLink(source) } },
                    onEdit = { model.cancelImport(); model.pause(); draft = script.text; editing = true })
                MonitorSettingsRowCard(if (script == null) Copy.add else Copy.replace) {
                    Column {
                        MonitorSettingsInlineRow(Copy.clipboardRow, showTopDivider = false) {
                            MonitorSettingsActionPill(Copy.paste, enabled = !model.busy,
                                modifier = Modifier.testTag("teleprompter.import.paste")) {
                                val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                                val text = clipboard.primaryClip?.getItemAt(0)?.text?.toString().orEmpty()
                                scope.launch { model.previewText(text) }
                            }
                        }
                        MonitorSettingsInlineRow(Copy.fileRow, help = Copy.fileHelp) {
                            MonitorSettingsActionPill(Copy.choose, enabled = !model.busy,
                                modifier = Modifier.testTag("teleprompter.import.file").semantics { contentDescription = Copy.file }) {
                                importer.launch(arrayOf("text/*", "application/octet-stream"))
                            }
                        }
                        MonitorSettingsInlineRow(Copy.linkRow, help = Copy.linkHelp) {
                            MonitorSettingsActionPill(if (showLink) Copy.cancel else Copy.enterLink, enabled = !model.busy,
                                modifier = Modifier.testTag("teleprompter.import.link").semantics {
                                    contentDescription = if (showLink) Copy.cancel else Copy.link
                                }) { showLink = !showLink }
                        }
                        if (showLink) Row(Modifier.fillMaxWidth().padding(bottom = 8.dp),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            ScriptField(link, { link = it }, Copy.link, true, Modifier.weight(1f).testTag("teleprompter.import.url"),
                                placeholder = Copy.placeholder)
                            PrimaryPill(Copy.preview, Modifier.testTag("teleprompter.import.load"), enabled = !model.busy) {
                                val submitted = link
                                showLink = false
                                link = ""
                                scope.launch { model.previewLink(submitted) }
                            }
                        }
                        if (model.busy) MonitorSettingsInlineRow(Copy.loading) {
                            QuietPill(Copy.cancel, onClick = model::cancelImport)
                        }
                        model.error?.let { ScriptError(it, Modifier.padding(vertical = 10.dp)) }
                    }
                }
            }
            BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
                val scroll = rememberScrollState()
                val body = Modifier.fillMaxSize().monitorScrollFade(scroll).verticalScroll(scroll)
                    .testTag("teleprompter.manager.controls").padding(bottom = 12.dp)
                if (maxWidth >= 640.dp) Row(body, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(10.dp)) { scripts() }
                    Box(Modifier.weight(1f)) { MonitorTeleprompterOptions(model) }
                } else Column(body, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    scripts()
                    MonitorTeleprompterOptions(model)
                }
            }
        }
    }
}

@Composable
private fun SavedScriptCard(script: TeleprompterScript, busy: Boolean, onRefresh: (String) -> Unit, onEdit: () -> Unit) {
    MonitorSettingsRowCard(script.sourceLabel) {
        val excerpt = remember(script.text) { script.text.take(400).lineSequence().filter(String::isNotBlank).joinToString("\n") }
        Text(excerpt, style = MonitorTypography.text(13f, FontWeight.Normal).copy(lineHeight = 19.sp),
            color = MonitorPalette.secondary, maxLines = 4, overflow = TextOverflow.Ellipsis, modifier = Modifier.fillMaxWidth())
        Row(Modifier.fillMaxWidth().heightIn(min = 50.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(Copy.saved, style = MonitorTypography.text(10.5f, FontWeight.Normal), color = MonitorPalette.muted,
                modifier = Modifier.weight(1f))
            script.sourceUrl?.let { source ->
                MonitorSettingsActionPill(Copy.refresh, enabled = !busy,
                    modifier = Modifier.testTag("teleprompter.import.refresh")) { onRefresh(source) }
            }
            MonitorSettingsActionPill(Copy.edit, MonitorIcon.PENCIL, modifier = Modifier.testTag("teleprompter.edit"), onClick = onEdit)
        }
    }
}

@Composable
private fun ImportPreview(candidate: TeleprompterScript, replaces: Boolean, error: String?, modifier: Modifier,
    onCancel: () -> Unit, onUse: () -> Unit) {
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.weight(1f)) {
            MonitorSettingsRowCard(candidate.sourceLabel) {
                val scroll = rememberScrollState()
                Text(candidate.text.take(4000), style = MonitorTypography.text(16f, FontWeight.Normal).copy(lineHeight = 23.sp),
                    color = MonitorPalette.secondary, modifier = Modifier.fillMaxSize().monitorScrollFade(scroll)
                        .verticalScroll(scroll).testTag("teleprompter.import.preview").padding(bottom = 12.dp))
            }
        }
        error?.let { ScriptError(it) }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Text(if (candidate.text.length > 4000) Copy.previewLimit else if (replaces) Copy.replaceHelp else "",
                style = MonitorTypography.text(11f, FontWeight.Normal), color = MonitorPalette.muted, modifier = Modifier.weight(1f))
            QuietPill(Copy.cancel, onClick = onCancel)
            PrimaryPill(Copy.use, Modifier.testTag("teleprompter.import.use"), onClick = onUse)
        }
    }
}

@Composable
private fun PrimaryPill(title: String, modifier: Modifier = Modifier, icon: MonitorIcon? = null, enabled: Boolean = true,
    onClick: () -> Unit) {
    // Dark ink on a light brand accent, white on a dark one, like the filled buttons on iOS.
    val ink = if (MonitorPalette.accent.luminance() > 0.5f) MonitorPalette.background else MonitorPalette.text
    MonitorSettingsActionPill(title, icon, ink, MonitorPalette.accent, modifier, enabled, onClick = onClick)
}

@Composable
private fun QuietPill(title: String, onClick: () -> Unit) {
    MonitorSettingsActionPill(title, tint = MonitorPalette.secondary, background = MonitorPalette.surface, onClick = onClick)
}

internal val TeleprompterScript.sourceLabel: String
    get() {
        val source = sourceUrl ?: return name
        return runCatching { URI(source).host }.getOrNull() ?: Copy.script
    }

@Composable
private fun ScriptField(value: String, onChange: (String) -> Unit, label: String, singleLine: Boolean, modifier: Modifier,
    fontSize: Float = 15f, placeholder: String? = null) {
    val shape = RoundedCornerShape(12.dp)
    BasicTextField(value, onChange, modifier.clip(shape).background(MonitorPalette.surface)
        .border(1.dp, MonitorPalette.border, shape).heightIn(min = 44.dp).padding(12.dp)
        .semantics { contentDescription = label },
        singleLine = singleLine, textStyle = MonitorTypography.text(fontSize, FontWeight.Normal)
            .copy(color = MonitorPalette.text, lineHeight = (fontSize * 1.35f).sp),
        cursorBrush = SolidColor(MonitorPalette.accent)) { field ->
        Box {
            if (value.isEmpty() && placeholder != null) Text(placeholder, maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = MonitorTypography.text(fontSize, FontWeight.Normal), color = MonitorPalette.faint)
            field()
        }
    }
}

@Composable
private fun ScriptError(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MonitorTypography.text(12.5f, FontWeight.Normal), color = MonitorPalette.recording,
        modifier = modifier.fillMaxWidth().testTag("teleprompter.error"))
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

/** The assist inspector's own cards: the saved script, the reader options and the clean view switch. */
@Composable
internal fun MonitorTeleprompterInspector(model: MonitorTeleprompterModel, keepsInClean: Boolean, onKeepInClean: () -> Unit,
    onManage: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        val script = model.script
        MonitorSettingsRowCard {
            MonitorSettingsInlineRow(script?.sourceLabel ?: Copy.noScript, showTopDivider = false) {
                MonitorSettingsActionPill(if (script == null) Copy.addShort else Copy.edit,
                    if (script == null) MonitorIcon.PLUS else MonitorIcon.PENCIL,
                    modifier = Modifier.testTag("teleprompter.manage").semantics { contentDescription = Copy.manage }) {
                    model.pause(); onManage()
                }
            }
        }
        MonitorTeleprompterOptions(model)
        MonitorSettingsRowCard {
            MonitorSettingsSwitchInlineRow(Copy.keepInClean, keepsInClean, showTopDivider = false,
                testTag = "teleprompter.clean", onToggle = onKeepInClean)
        }
    }
}

/** The inspector and the script page expose the same reader controls and labels. */
@Composable
internal fun MonitorTeleprompterOptions(model: MonitorTeleprompterModel) {
    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        MonitorSettingsRowCard(Copy.textSection) {
            Column {
                ScriptSlider(Copy.textSize, Copy.textSize, model.fontSize.roundToInt(), 24..72, "teleprompter.fontSize", divider = false) {
                    model.updateFontSize(it.toFloat())
                }
                ScriptSlider(Copy.speedShort, Copy.speed, model.speed.roundToInt(), 10..300, "teleprompter.speed") {
                    model.updateSpeed(it.toFloat())
                }
                MonitorSettingsSwitchInlineRow(Copy.mirror, model.mirrored, testTag = "teleprompter.mirror") {
                    model.updateMirrored(!model.mirrored)
                }
            }
        }
        MonitorSettingsRowCard(Copy.backgroundSection) {
            Column {
                MonitorSettingsSwitchInlineRow(Copy.livePreview, model.showsPreview, showTopDivider = false,
                    testTag = "teleprompter.preview") { model.updateShowsPreview(!model.showsPreview) }
                ScriptSlider(Copy.opacityShort, Copy.opacity, (model.backgroundOpacity * 100).roundToInt(), 0..100,
                    "teleprompter.opacity", "%") { model.updateBackgroundOpacity(it / 100f) }
            }
        }
    }
}

@Composable
private fun ScriptSlider(title: String, label: String, value: Int, range: IntRange, tag: String, suffix: String = "",
    divider: Boolean = true, change: (Int) -> Unit) {
    MonitorSettingsInlineRow(title, showTopDivider = divider) {
        MonitorSettingsValueSlider(value, range, value.toString() + suffix, change,
            modifier = Modifier.testTag(tag).semantics { contentDescription = label })
    }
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
        model.playing, model.position, model::seek, model::pause, model::togglePlayback, model::reset, modifier, enabled, onSettings,
        model::updateSpeed)
}
