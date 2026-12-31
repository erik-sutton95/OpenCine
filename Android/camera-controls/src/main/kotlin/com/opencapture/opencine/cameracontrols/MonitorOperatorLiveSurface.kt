package com.opencapture.opencine.cameracontrols

import com.opencapture.monitorui.MonitorZoomClearance
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.zIndex
import com.opencapture.monitorui.LiveMonitorLayout
import com.opencapture.monitorui.MonitorAssistTool
import com.opencapture.monitorui.MonitorDesign
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.monitorui.MonitorLiveSwitchTool
import com.opencapture.monitorui.MonitorMaterial
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.MonitorRect
import com.opencapture.monitorui.MonitorToolUsageState
import com.opencapture.monitorui.PortraitZones
import com.opencapture.monitorui.monitorMaterial
import com.opencapture.monitorui.portraitAspectToggle
import com.opencapture.monitorui.portraitAssistToolbar
import com.opencapture.opencine.appkit.ChromeEditHost
import com.opencapture.opencine.appkit.LocalOperatorHaptics
import com.opencapture.opencine.appkit.MonitorControlModel
import com.opencapture.opencine.appkit.MonitorDisplayChrome
import com.opencapture.opencine.appkit.MonitorDisplayMode
import com.opencapture.opencine.appkit.MonitorDisplaySection
import com.opencapture.opencine.appkit.MonitorInteractionTransition
import com.opencapture.opencine.appkit.MonitorOperatorCaptureInputs
import com.opencapture.opencine.appkit.MonitorOperatorCaptureState
import com.opencapture.opencine.appkit.MonitorOperatorSessionModel
import com.opencapture.opencine.appkit.MonitorVoiceNote
import com.opencapture.opencine.appkit.MonitorVoiceTool
import com.opencapture.opencine.appkit.rememberPhoneBatteryReadout
import com.opencapture.opencine.core.LocalVPNFilter
import com.opencapture.opencine.media.MonitorRotationOverride
import com.opencapture.opencine.media.MonitorTransfer
import com.opencapture.opencine.media.ScopeAssistBundle
import com.opencapture.opencine.motion.LevelReading
import com.opencapture.opencine.vocabulary.ControlHud
import com.opencapture.opencine.vocabulary.NoticeSeverity
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow

/** Geometry is a value; decoder/native surface identity is never owned by this module. */
public class MonitorOperatorLiveLayout(public val layout: LiveMonitorLayout, public val zones: PortraitZones?,
    public val pictureContent: MonitorRect, public val scopePlacement: MonitorRect, public val pictureAspect: Float)

/** Portable scope publications plus one bounded native inspector picture and a typed look picker. */
public class MonitorOperatorAssistSource(public val host: AssistHost,
    public val scopes: Flow<ScopeAssistBundle>?, public val scopeStackMoved: () -> Unit,
    public val lookPicker: AssistLutPicker?, public val preview: (@Composable (MonitorAssistTool) -> Unit)? = null,
    public val panelPlacement: MonitorAssistPanelPlacement? = null,
    public val lookMenu: (@Composable () -> Unit)? = null,
    public val paradeIntensityScale: Double = 1.0)

/** The picture the source delivers: its aspect, whether the first frame is still awaited, whether the
 * camera shows it vertically or mirrored, and whether the link is recovering. A [notice] replaces the
 * waiting plate's words when the source has no picture to wait for (no camera, a reconnect, a network hop). */
public data class MonitorOperatorLivePicture(public val aspect: Float, public val waiting: Boolean,
    public val vertical: Boolean, public val flipped: Boolean, public val recovering: Boolean,
    public val notice: MonitorOperatorPictureNotice? = null,
    /**
     * An automatic reconnect is running (Swift `reconnecting`); follows [recovering] unless the
     * source's recovery can wait for the operator (taken over, paused, out of attempts).
     */
    public val reconnecting: Boolean = recovering) {
    /** The plate covers the picture well: the source's notice, else the waiting plate. */
    public val plate: MonitorOperatorPicturePlate? get() = when {
        notice != null -> MonitorOperatorPicturePlate.Notice(notice)
        waiting -> MonitorOperatorPicturePlate.Waiting
        else -> null
    }
}

/** What covers the picture well: the waiting plate, or the plate's look with the source's notice. */
public sealed interface MonitorOperatorPicturePlate {
    public data object Waiting : MonitorOperatorPicturePlate
    public data class Notice(public val notice: MonitorOperatorPictureNotice) : MonitorOperatorPicturePlate
}

/** The picture well's own words: a title, an optional detail, and whether work is under way (a spinner). */
public data class MonitorOperatorPictureNotice(public val title: String, public val detail: String? = null,
    public val progress: Boolean = false)

/** How this source records. Photo mode releases through the native shutter slot. [confirmingChanged]
 * reports the record confirmation opening and closing, for record paths outside the monitor (a watch, a
 * hardware shutter) that stand down while it is up. [blockedReason] is the camera's reason a start would
 * fail now (a `RecordBlock` notice): it dims the record control without refusing the press. */
public class MonitorOperatorRecordSource(public val photo: Boolean, public val confirm: Boolean,
    public val busy: Boolean, public val openMode: (() -> Unit)?,
    public val confirmingChanged: (Boolean) -> Unit = {}, public val blockedReason: String? = null)

/**
 * Everything a source knows about its live monitor, read at the call site. Unknown values stay absent:
 * a source without an exposure meter or a level passes null.
 */
public class MonitorOperatorLiveSource<K, N>(
    /** Re-read before every release, so a callback never acts for a replaced source. */
    public val identity: () -> MonitorOperatorLiveIdentity,
    /** The sections something can fill now. Chrome the operator switched on still hides when nothing
     * feeds it: an empty readout looks like an attached, silent camera. */
    public val available: Set<MonitorDisplaySection>,
    public val picture: MonitorOperatorLivePicture,
    public val status: MonitorOperatorLiveStatus<K, MonitorDisplaySection>,
    public val cameraBattery: MonitorOperatorPowerReading?,
    public val capture: MonitorOperatorCaptureInputs<K, MonitorDisplaySection, N>,
    public val record: MonitorOperatorRecordSource,
    /** The camera's metered exposure in stops; null when the source has no meter, a null reading while unknown. */
    public val exposure: (() -> Double?)?,
    public val level: LevelReading?,
    public val levelViewFlip: Boolean,
    public val audio: Pair<AudioMeterReading, AudioMeterReading>?,
    /** Control surrendered to another operator: presentation stays, commands are refused. */
    public val readOnly: Boolean,
    /** A multicam member lent to this monitor: Media stays with the stage. */
    public val borrowed: Boolean,
    public val returnToStage: (() -> Unit)?,
    public val coverOpen: Boolean,
    /** The one note sink. Refusals, interruptions and hints appear in one placement. */
    public val note: String?,
    public val clearNote: (String) -> Unit,
    /** The platform's tunnel probe for the waiting picture's hint; it lives below this module. */
    public val vpnActive: () -> Boolean,
    public val settings: () -> Unit,
    public val media: () -> Unit,
    /** The camera's own level meter with its caption, for a source that reports one apart from [audio]. */
    public val audioLevels: MonitorOperatorLiveAudio? = null,
)

/** The assist palette the source offers. [scopes] null renders the palette without scopes or inspectors.
 * Every rendered scope floats over the canvas in landscape, portrait fit and portrait fill alike. */
public class MonitorOperatorLiveAssists(
    public val scopes: MonitorOperatorAssistSource?, public val palette: List<MonitorOperatorPaletteItem>,
    public val rendered: Set<MonitorAssistTool>, public val transfer: MonitorTransfer?,
    public val signalOptions: MonitorOperatorSignalOptions, public val usage: MonitorToolUsageState,
    public val setUsage: (MonitorToolUsageState) -> Unit, public val usageSeed: Map<String, Int>,
    public val voice: MonitorVoiceTool? = null,
)

/**
 * The one live monitor every app composes. The source supplies what it knows, the session supplies the
 * operator's display intent (mode, chrome, editor, lock, arming), and every policy lives here once:
 * record confirmation, connect-tap arming, borrowed media, the note banner, phone and camera power,
 * the waiting picture, the instruments, the portrait fit/fill key and the command mode. A source that offers
 * no fit/fill choice now passes a null [portraitAspect]. Swift twin: `MonitorOperatorLiveSurface`.
 */
@Composable
public fun <K, N> MonitorOperatorLiveSurface(control: MonitorControlModel, session: MonitorOperatorSessionModel,
    geometry: MonitorOperatorLiveLayout, source: MonitorOperatorLiveSource<K, N>, assists: MonitorOperatorLiveAssists,
    views: MonitorOperatorBodyViews, modifier: Modifier = Modifier,
    portraitAspect: PortraitFeedAspect? = null, setPortraitAspect: (PortraitFeedAspect) -> Unit = {},
    transitionChanged: (MonitorInteractionTransition) -> Unit = {},
    picture: @Composable BoxScope.() -> Unit,
    cameraPanel: @Composable (K, MonitorRect, Boolean, MonitorOperatorCaptureState<K, N>) -> Unit,
    photoRelease: (@Composable (Boolean, Modifier) -> Unit)?): Unit {
    val layout = geometry.layout
    val zones = geometry.zones
    val assist = session.assist
    val mode = session.mode
    val command = mode == MonitorDisplayMode.COMMAND
    val common by control.state.collectAsState()
    val identity = source.identity()
    val host = remember(session) { operatorChromeHost(session) }
    val mounted = MonitorDisplaySection.entries.filter { it in source.available && session.mounts(it) }.toSet()
    val phone = rememberPhoneBatteryReadout()
    LaunchedEffect(source.note, common.snapshot?.session, common.snapshot?.epoch) {
        val note = source.note ?: return@LaunchedEffect
        val camera = common.snapshot?.let { it.session to it.epoch }
        delay((ControlHud.TOAST_HOLD_SECONDS * 1000).toLong())
        if (control.state.value.snapshot?.let { it.session to it.epoch } == camera) source.clearNote(note)
    }
    // The dashboard replaces the picture: no popup survives entering it (the composition drops the inspector).
    LaunchedEffect(command) { if (command) source.capture.dismiss() }
    var paletteBounds by remember(layout.viewportWidth, layout.viewportHeight) { mutableStateOf<MonitorRect?>(null) }
    val desqueezed = assist.isVisible(MonitorAssistTool.DESQ)
    val meterFeed = if (desqueezed) geometry.pictureContent else layout.onFeed
    val paletteBoundsForMeter = if (MonitorDisplaySection.TOOL_BAR !in mounted || source.coverOpen ||
        assist.configureTool != null) null else paletteBounds ?: if (zones != null)
        portraitAssistToolbar(zones.assistToolbar.minY, minOf(layout.viewportWidth, layout.viewportHeight) >= 600f) else layout.assist
    val feed = if (desqueezed) geometry.pictureContent else layout.onFeed.fittedContent(source.picture.aspect)
    val framing = if (desqueezed) geometry.pictureContent.fittedContent(assist.presentedAspect(source.picture.aspect)) else null
    val field = checkNotNull(layout.field)
    val aspect = portraitAspect?.takeIf { field.portrait && !source.picture.vertical && session.editingMode == null &&
        !desqueezed && !command }?.let { current ->
        val fills = current == PortraitFeedAspect.FILL
        MonitorOperatorAspectControl(zones?.let { portraitAspectToggle(layout.viewportWidth, it.assistToolbar.minY) }
            ?: field.aspectToggle, fills) { setPortraitAspect(if (fills) PortraitFeedAspect.FIT_16X9 else PortraitFeedAspect.FILL) }
    }
    val boxes = remember { mutableStateMapOf<MonitorDisplaySection, MonitorRect>() }
    val chromeEdit = MonitorOperatorChromeEdit(host, session.editingMode, boxes)
    val bodyViews = MonitorOperatorBodyViews(focusDrive = views.focusDrive, dashboard = views.dashboard,
        resetFocus = views.resetFocus, comparison = views.comparison, reference = views.reference,
        motionCluster = views.motionCluster, focusAccessory = views.focusAccessory,
        teleprompterObstacles = buildList {
            addAll(views.teleprompterObstacles)
            if (assist.offersTeleprompter && session.zoomDialOpen) add(MonitorZoomClearance.forLayout(layout).panelFrame(
                layout.viewportWidth, layout.viewportHeight, layout.safeTop, layout.safeBottom, layout.safeTrailing))
            // Voice keeps a note up while it listens. The whole row, so changing words never move the script.
            if (assists.voice?.armed == true) add(MonitorRect(layout.onFeed.x,
                noteCenterY(layout, MonitorDisplaySection.STATUS_BAR in mounted) - 14f, layout.onFeed.width, 28f))
        },
        focusMarks = views.focusMarks, feedGestures = views.feedGestures, motion = views.motion, focusControls = { enabled ->
            source.exposure?.let { read ->
                if (assist.evMeter && mode == MonitorDisplayMode.LIVE) {
                    val stops = read()
                    MonitorOperatorExposureMeter(stops, stops != null && !source.picture.recovering, meterFeed, mode,
                        Modifier.zIndex(1f), paletteBoundsForMeter)
                }
            }
            if (source.level != null && assist.isVisible(MonitorAssistTool.LEVEL))
                MonitorOperatorLevelOverlay(source.level, source.levelViewFlip, meterFeed,
                    MonitorRect(0f, 0f, layout.viewportWidth, layout.viewportHeight), zones != null, Modifier.zIndex(1f))
            views.focusControls?.invoke(this, enabled)
        }, waitingPicture = {
            when (val plate = source.picture.plate) {
                is MonitorOperatorPicturePlate.Notice -> OperatorPictureNotice(layout.onFeed, plate.notice)
                MonitorOperatorPicturePlate.Waiting -> OperatorWaitingPicture(layout.onFeed, control, source.vpnActive)
                null -> Unit
            }
            views.waitingPicture?.invoke()
        }, feedback = {
            OperatorToast(source.note, assists.voice?.note, layout, MonitorDisplaySection.STATUS_BAR in mounted)
            views.feedback?.invoke(this)
        })
    val index = session.modes.indexOf(mode).takeIf { it >= 0 }
    val viewport = MonitorRect(layout.safeLeading, layout.safeTop,
        maxOf(0f, layout.viewportWidth - layout.safeLeading - layout.safeTrailing),
        maxOf(0f, layout.viewportHeight - layout.safeTop - layout.safeBottom))
    MonitorOperatorLiveComposition(control, identity, { it == source.identity() }, field, viewport,
        MonitorOperatorLiveSections(MonitorDisplaySection.STATUS_BAR, MonitorDisplaySection.BATTERIES,
            MonitorDisplaySection.CAMERA_VALUES, MonitorDisplaySection.TOOL_BAR, MonitorDisplaySection.LOCK_BUTTON,
            MonitorDisplaySection.RAIL_SETTINGS, MonitorDisplaySection.RAIL_MEDIA, MonitorDisplaySection.RAIL_RECORD, null),
        mounted, host, session.editingMode, session.locked, { session.locked = it }, source.coverOpen,
        mode == MonitorDisplayMode.CLEAN, command, source.readOnly, source.picture.recovering, source.status,
        listOfNotNull(MonitorOperatorPowerReading(false, phone.percent, phone.externalPower).takeIf { session.deviceBattery },
            source.cameraBattery),
        source.capture, {}, { voiceShortcut ->
            assists.voice?.pauseForSettings?.invoke()
            if (voiceShortcut) session.requestVoiceSettings()
            source.settings()
        }, source.media,
        { session.cycle() }, index, session.modes.size,
        source.record.photo, source.record.confirm, !source.record.busy, onRecordConfirming = source.record.confirmingChanged,
        assist = assist, assists = assists.scopes,
        palette = assists.palette + operatorSwitchItems(session), usage = assists.usage, setUsage = assists.setUsage, usageSeed = assists.usageSeed,
        voice = assists.voice,
        renderedTools = assists.rendered,
        signalOptions = assists.signalOptions, audioChannels = source.audio, aspect = aspect, focusResetFrame = layout.focusReset(views.motionCluster),
        cameraViews = bodyViews, chromeBoxes = boxes, audio = source.audioLevels,
        modifier = modifier, displayTitle = index?.let { "DISP ${it + 1} ${mode.title.lowercase()}" },
        openMode = source.record.openMode,
        interactionEnabled = session.interactive, borrowed = source.borrowed, returnToStage = source.returnToStage,
        safeLeading = layout.safeLeading, safeTrailing = layout.safeTrailing, safeTop = layout.safeTop,
        safeBottom = layout.safeBottom, scopeFeed = feed, framingFrame = framing,
        scopePlacement = geometry.scopePlacement, scopeTransfer = assists.transfer,
        paletteFrameChanged = { paletteBounds = it }, transitionChanged = transitionChanged,
        statusHidden = session.zoomDialOpen,
        focusAccessoryMounted = session.mounts(MonitorDisplaySection.FOCUS_ACCESSORY),
        recordBlockedReason = source.record.blockedReason,
        recordingBorder = session.recordingBorder,
        holdsRotation = session.holdsRotation,
        picture = {
            CompositionLocalProvider(LocalMonitorOperatorChromeEdit provides chromeEdit) {
                Box(Modifier.matchParentSize().then(if (command) Modifier.alpha(0f) else Modifier)) {
                    picture()
                    if (assist.teleprompter?.let { it.hasScript && !it.showsPreview } == true &&
                        assist.isVisible(MonitorAssistTool.PROMPT) && !source.coverOpen && !command && session.editingMode == null) {
                        Box(Modifier.matchParentSize().background(Color.Black))
                    }
                }
            }
        },
        cameraPanel = cameraPanel, photoRelease = photoRelease)
}

/**
 * Touch AF and the rotation lock in the tray (#474), and the picture turn (#468): operator switches beside the
 * view assists, lit while on, with no options. AF only where the app stores the Touch AF switch; ROT always,
 * since an activity can hold its turn; TURN only where the app stores the rotation override, reading the held
 * angle and stepping it on each tap. Swift twin: the switch items of `MonitorOperatorLiveBody.trayTools`.
 */
internal fun operatorSwitchItems(session: MonitorOperatorSessionModel): List<MonitorOperatorPaletteItem> =
    MonitorLiveSwitchTool.offered(touchFocus = session.offersTouchFocusSwitch, rotationLock = true,
        pictureTurn = session.offersFeedRotationSwitch).map { tool ->
        when (tool) {
            MonitorLiveSwitchTool.TOUCH_FOCUS -> MonitorOperatorPaletteItem(tool.id, tool.title, tool.chipLabel,
                null, isOn = session.touchFocus, toggle = { session.touchFocus = !session.touchFocus },
                hasOptions = false, glyph = { tint, modifier -> MonitorIcon(MonitorIcon.FOCUS, null, modifier, tint) },
                accessibilityIdentifier = tool.accessibilityIdentifier)
            MonitorLiveSwitchTool.ROTATION_LOCK -> MonitorOperatorPaletteItem(tool.id, tool.title, tool.chipLabel,
                null, isOn = session.rotationLocked, toggle = { session.rotationLocked = !session.rotationLocked },
                hasOptions = false, glyph = { tint, modifier -> MonitorIcon(MonitorIcon.SMARTPHONE, null, modifier, tint) },
                accessibilityIdentifier = tool.accessibilityIdentifier)
            MonitorLiveSwitchTool.PICTURE_TURN -> MonitorOperatorPaletteItem(tool.id, tool.title,
                MonitorLiveSwitchTool.turnLabel(session.feedRotation), null,
                isOn = session.feedRotation != MonitorRotationOverride.AUTO,
                toggle = { session.feedRotation = session.feedRotation.next },
                hasOptions = false, glyph = { tint, modifier -> MonitorIcon(MonitorIcon.ROTATE_CW, null, modifier, tint) },
                accessibilityIdentifier = tool.accessibilityIdentifier)
        }
    }

@Composable
private fun OperatorWaitingPicture(frame: MonitorRect, control: MonitorControlModel, vpnActive: () -> Boolean): Unit {
    var hint by remember { mutableStateOf(false) }
    val state by control.state.collectAsState()
    val snapshot = state.snapshot
    LaunchedEffect(snapshot?.session, snapshot?.epoch) {
        hint = false
        delay(LocalVPNFilter.LIVE_HINT_DELAY_MS)
        hint = LocalVPNFilter.shouldHintOnLiveWait(vpnActive(), false, LocalVPNFilter.LIVE_HINT_DELAY_SECONDS)
    }
    Box(Modifier.frame(frame).background(Color.Black), contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            CircularProgressIndicator(color = LiveDesign.text.copy(alpha = .72f))
            Text(stringResource(R.string.controls_waiting_for_live_view), color = LiveDesign.text.copy(alpha = .72f), style = LiveType.mono(15f, FontWeight.SemiBold))
            if (hint) Text(LocalVPNFilter.LIVE_HINT, color = LiveDesign.muted, style = LiveType.ui(12f),
                textAlign = TextAlign.Center, modifier = Modifier.padding(horizontal = 28.dp))
        }
    }
}

/** The waiting plate's look with the source's own words. */
@Composable
private fun OperatorPictureNotice(frame: MonitorRect, notice: MonitorOperatorPictureNotice): Unit {
    Box(Modifier.frame(frame).background(Color.Black).semantics(mergeDescendants = true) {},
        contentAlignment = Alignment.Center) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.padding(horizontal = 28.dp)) {
            if (notice.progress) CircularProgressIndicator(color = LiveDesign.text.copy(alpha = .72f))
            Text(notice.title, color = LiveDesign.text.copy(alpha = .72f), style = LiveType.mono(15f, FontWeight.SemiBold),
                textAlign = TextAlign.Center)
            notice.detail?.let { Text(it, color = LiveDesign.muted, style = LiveType.ui(12f), textAlign = TextAlign.Center) }
        }
    }
}

private fun noteCenterY(layout: LiveMonitorLayout, statusMounted: Boolean): Float =
    ControlHud.toastCenterY(layout.onFeed.minY.toDouble(), if (statusMounted && layout.topDeck.height > 1f)
        layout.topDeck.maxY.toDouble() else null).toFloat()

/** The one note placement, under the status deck at the top capsule. Voice fills it between notes. */
@Composable
private fun BoxScope.OperatorToast(sourceNote: String?, voice: MonitorVoiceNote?, layout: LiveMonitorLayout,
    statusMounted: Boolean): Unit {
    val haptics = LocalOperatorHaptics.current
    LaunchedEffect(voice) { if (voice?.kind == MonitorVoiceNote.Kind.ACCEPTED) haptics.confirm() }
    val note = sourceNote ?: voice?.text
    if (note.isNullOrEmpty()) return
    val voiceKind = voice?.kind.takeIf { sourceNote == null }
    val y = noteCenterY(layout, statusMounted)
    val parked by animateFloatAsState(y, tween(180), label = "toastY")
    var height by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val accepted = voiceKind == MonitorVoiceNote.Kind.ACCEPTED
    val tint = if (accepted) MonitorDesign.good else noteTint(NoticeSeverity.of(note))
    val shape = RoundedCornerShape(50)
    val ink = LiveDesign.text.copy(alpha = .92f)
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.align(Alignment.TopCenter).onSizeChanged { height = it.height }
            .offset { IntOffset(0, with(density) { parked.dp.roundToPx() } - height / 2) }
            .clip(shape).monitorMaterial(MonitorMaterial.Compact, shape)
            .then(if (tint == null) Modifier else Modifier.background(tint.copy(alpha = .32f), shape)
                .border(1.dp, tint.copy(alpha = .9f), shape))
            .padding(horizontal = 12.dp, vertical = 6.dp)) {
        // The microphone marks everything Voice shows while it listens, the check a taken command.
        when (voiceKind) {
            MonitorVoiceNote.Kind.HINT, MonitorVoiceNote.Kind.HEARD -> MonitorIcon.MIC
            MonitorVoiceNote.Kind.ACCEPTED -> MonitorIcon.CHECK
            MonitorVoiceNote.Kind.MESSAGE, null -> null
        }?.let { MonitorIcon(it, null, Modifier.size(13.dp), ink) }
        Text(note, color = ink, style = LiveType.ui(12f, FontWeight.SemiBold))
    }
}

/**
 * A refused setting reads amber and a start that failed or a take that stopped red, so the operator
 * tells them apart without reading (Swift `MonitorOperatorLiveBanners.tint`).
 */
internal fun noteTint(severity: NoticeSeverity): Color? =
    when (severity) {
        NoticeSeverity.NEUTRAL -> null
        NoticeSeverity.WARNING -> MonitorPalette.digitalCrop
        NoticeSeverity.FAILURE -> MonitorPalette.recording
    }

private fun Modifier.frame(rect: MonitorRect): Modifier = offset(rect.x.dp, rect.y.dp).size(rect.width.dp, rect.height.dp)

private val BADGE_ORDER: List<MonitorDisplaySection> =
    listOf(MonitorDisplaySection.LOCK_BUTTON, MonitorDisplaySection.BATTERIES,
        MonitorDisplaySection.CODEC) +
        MonitorDisplaySection.entries.filter {
            it != MonitorDisplaySection.LOCK_BUTTON && it != MonitorDisplaySection.BATTERIES &&
                it != MonitorDisplaySection.CODEC
        }

internal fun operatorChromeHost(session: MonitorOperatorSessionModel): ChromeEditHost<MonitorDisplaySection, MonitorDisplayMode> =
    object : ChromeEditHost<MonitorDisplaySection, MonitorDisplayMode> {
        // The lock and batteries take their corners first: on a phone with no top cutout the battery band sits on
        // the status row, and the status bar's eye would otherwise land on the batteries'. CODEC follows them
        // because its portrait detail box nests inside the status band; a nested box cannot stack outward, so
        // the enclosing status eye would otherwise take the only free corner and drop the codec eye.
        override val chromeEditSections = BADGE_ORDER
        override fun chromeSectionTitle(section: MonitorDisplaySection) = section.title
        override fun chromeSectionID(section: MonitorDisplaySection) = section.key
        override fun chromeModeTitle(mode: MonitorDisplayMode) = mode.title
        override fun isChromeConfigurable(section: MonitorDisplaySection, mode: MonitorDisplayMode) =
            MonitorDisplayChrome.isConfigurable(section, mode)
        override fun isChromeVisible(section: MonitorDisplaySection, mode: MonitorDisplayMode) = session.chrome(mode).isVisible(section)
        override fun toggleChrome(section: MonitorDisplaySection, mode: MonitorDisplayMode) = session.toggle(section, mode)
        override fun endChromeEditing() = session.finishEditing()
    }
