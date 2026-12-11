package com.opencapture.opencine.cameracontrols

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.opencapture.monitorui.MonitorPalette
import kotlin.math.roundToInt

/**
 * What the Focus Panel's focus pull shows, as brand-free copy an app builds from its own pull.
 * Swift twin: `MonitorFocusPullPanelState` in `OpenCineCameraControls`.
 */
public data class MonitorFocusPullPanelState(
    val modes: List<String>,
    val mode: Int,
    val marks: List<Mark>,
    val holds: List<String>,
    /** NEW HOLD: the hold a new mark takes. */
    val newHold: String,
    /** Taps on the picture add marks instead of moving the AF point. */
    val addingPoints: Boolean,
    val running: Boolean,
    /** One transport line: what the pull is doing, or how to start one. */
    val status: String,
    /** Why no pull can run now (MF, a mode not read yet); null when one can. */
    val unavailable: String?,
    /** The most marks a pull keeps. */
    val capacity: Int,
) {
    public data class Mark(
        val id: Int,
        /** The hold label ("2 s"). */
        val hold: String,
        /** The mark the pull is on or heading to. */
        val active: Boolean = false,
        /** AF answered out of focus at this mark. */
        val missed: Boolean = false,
    )

    /** Run is offered: marks exist, nothing runs and the body has an AF mode to pull with. */
    val canRun: Boolean get() = !running && marks.isNotEmpty() && unavailable == null

    /** Marks are edited only while no pull runs. */
    val editable: Boolean get() = !running
}

/** The operator's commands from the focus pull panel; the app owns the pull itself. */
public class MonitorFocusPullPanelActions(
    public val selectMode: (Int) -> Unit,
    public val setAddingPoints: (Boolean) -> Unit,
    /** A mark's id and the hold label picked for it. */
    public val setHold: (Int, String) -> Unit,
    public val setNewHold: (String) -> Unit,
    public val remove: (Int) -> Unit,
    public val clear: () -> Unit,
    public val run: () -> Unit,
    public val next: () -> Unit,
    public val stop: () -> Unit,
    /** Opens (true) or closes the setup editor. */
    public val expand: (Boolean) -> Unit,
)

/** The transport strip: status, then Run, or Next and Stop while a pull runs, and Edit. */
@Composable
public fun MonitorFocusPullTransport(state: MonitorFocusPullPanelState, actions: MonitorFocusPullPanelActions) {
    Column(
        Modifier.fillMaxSize().monitorGlass().padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(stringResource(R.string.controls_focus_pull), style = LiveType.ui(10f, FontWeight.SemiBold).copy(letterSpacing = .6.sp), color = LiveDesign.muted)
            Text(state.modes.getOrNull(state.mode).orEmpty(), style = LiveType.ui(10f, FontWeight.SemiBold), color = LiveDesign.accent)
            Spacer(Modifier.weight(1f))
            if (!state.running) {
                Text(
                    stringResource(R.string.controls_edit),
                    style = LiveType.ui(11f, FontWeight.SemiBold),
                    modifier = Modifier.testTag("focusPull.edit").chromeClickable { actions.expand(true) }.padding(4.dp),
                )
            }
        }
        Text(
            state.unavailable ?: state.status,
            style = LiveType.ui(11f),
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.fillMaxWidth().testTag("focusPull.status"),
        )
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (state.running) {
                FocusPullButton(stringResource(R.string.controls_next), "focusPull.next", Modifier.weight(1f), onClick = actions.next)
                FocusPullButton(stringResource(R.string.controls_stop), "focusPull.stop", Modifier.weight(1f), tint = MonitorPalette.recording, onClick = actions.stop)
            } else {
                FocusPullButton(stringResource(R.string.controls_run), "focusPull.run", Modifier.weight(1f), tint = LiveDesign.accent, enabled = state.canRun, onClick = actions.run)
            }
        }
    }
}

/** The setup editor: PULL or SEQ, Add points, one row per mark with its hold, NEW HOLD, Clear and Run. */
@Composable
public fun MonitorFocusPullSetup(state: MonitorFocusPullPanelState, actions: MonitorFocusPullPanelActions) {
    Column(
        Modifier.fillMaxSize().monitorGlass().padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(stringResource(R.string.controls_focus_pull), style = LiveType.ui(11f, FontWeight.SemiBold).copy(letterSpacing = .6.sp))
            Spacer(Modifier.weight(1f))
            Text(
                stringResource(R.string.controls_done),
                style = LiveType.ui(11f, FontWeight.SemiBold),
                color = LiveDesign.accent,
                modifier = Modifier.testTag("focusPull.done").chromeClickable { actions.expand(false) }.padding(4.dp),
            )
        }
        ModeBar(tabs = state.modes, selected = state.mode, enabled = state.editable, onSelect = actions.selectMode)
        PrefToggle(
            title = stringResource(R.string.controls_add_points),
            help =
                if (state.addingPoints) {
                    "Tap the picture to place marks, up to ${state.capacity}. Drag a mark to move it."
                } else {
                    "Tap the picture to move the AF point as usual."
                },
            checked = state.addingPoints,
            enabled = state.editable,
            onCheckedChange = actions.setAddingPoints,
        )
        Column(
            Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            state.marks.forEachIndexed { index, mark ->
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    MonitorFocusPullMarkBadge(index + 1, mark.active, mark.missed)
                    HoldRow(null, state.holds, mark.hold, state.editable, stringResource(R.string.controls_focuspull_hold_x, index + 1), Modifier.weight(1f)) {
                        actions.setHold(mark.id, it)
                    }
                    Text(
                        "✕",
                        style = LiveType.ui(12f, FontWeight.SemiBold),
                        color = LiveDesign.muted,
                        modifier =
                            Modifier.size(28.dp).testTag("focusPull.remove.${index + 1}")
                                .semantics { contentDescription = "Remove mark ${index + 1}" }
                                .chromeClickable(enabled = state.editable) { actions.remove(mark.id) }
                                .padding(6.dp),
                    )
                }
            }
            if (state.marks.isEmpty()) {
                Text(stringResource(R.string.controls_no_marks_yet), style = LiveType.ui(10.5f), color = LiveDesign.faint)
            }
        }
        HoldRow(stringResource(R.string.controls_new_hold), state.holds, state.newHold, state.editable, "focusPull.newHold", Modifier.fillMaxWidth()) {
            actions.setNewHold(it)
        }
        state.unavailable?.let { Text(it, style = LiveType.ui(10f), color = LiveDesign.faint) }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FocusPullButton(
                stringResource(R.string.controls_clear), "focusPull.clear", Modifier.weight(1f),
                enabled = state.marks.isNotEmpty() && state.editable, onClick = actions.clear,
            )
            FocusPullButton(stringResource(R.string.controls_run), "focusPull.runSetup", Modifier.weight(1f), tint = LiveDesign.accent, enabled = state.canRun, onClick = actions.run)
        }
    }
}

/** A numbered mark, in the list and on the picture. */
@Composable
public fun MonitorFocusPullMarkBadge(number: Int, active: Boolean, missed: Boolean) {
    Box(
        Modifier.size(24.dp)
            .background(if (active) LiveDesign.accent else Color.Black.copy(alpha = .55f), CircleShape)
            .border(
                1.5.dp,
                when {
                    missed -> MonitorPalette.recording
                    active -> Color.Transparent
                    else -> LiveDesign.accent.copy(alpha = .9f)
                },
                CircleShape,
            )
            .semantics { contentDescription = if (missed) "Mark $number, missed focus" else "Mark $number" },
        contentAlignment = Alignment.Center,
    ) {
        Text("$number", style = LiveType.ui(11f, FontWeight.SemiBold), color = if (active) LiveDesign.background else LiveDesign.text)
    }
}

/** One mark placed on the picture by the app, which knows the picture's mirroring and de-squeeze. */
public data class MonitorFocusPullPlacedMark(
    val id: Int,
    val number: Int,
    /** The mark's centre in the overlay's own coordinates, in dp. */
    val xDp: Float,
    val yDp: Float,
    val active: Boolean,
    val missed: Boolean,
)

/**
 * The marks on the picture. A finished drag reports the mark's id and its dropped centre, in dp
 * in this overlay's coordinates, for the app to map back. Swift twin: `MonitorFocusPullMarks`.
 */
@Composable
public fun MonitorFocusPullMarks(
    marks: List<MonitorFocusPullPlacedMark>,
    draggable: Boolean,
    onMove: (Int, Float, Float) -> Unit,
    modifier: Modifier = Modifier,
) {
    val density = LocalDensity.current
    Box(modifier.fillMaxSize()) {
        marks.forEach { mark ->
            var drag by remember(mark.id, mark.xDp, mark.yDp) { mutableStateOf(Offset.Zero) }
            val touch = 44.dp
            val half = with(density) { (touch / 2).toPx() }
            val x = with(density) { mark.xDp.dp.toPx() } + drag.x - half
            val y = with(density) { mark.yDp.dp.toPx() } + drag.y - half
            Box(
                Modifier.offset { IntOffset(x.roundToInt(), y.roundToInt()) }
                    .size(touch)
                    .testTag("focusPull.mark.${mark.number}")
                    .then(
                        if (draggable) {
                            Modifier.pointerInput(mark.id, mark.xDp, mark.yDp) {
                                detectDragGestures(
                                    onDragEnd = {
                                        val endX = with(density) { (mark.xDp.dp.toPx() + drag.x).toDp().value }
                                        val endY = with(density) { (mark.yDp.dp.toPx() + drag.y).toDp().value }
                                        drag = Offset.Zero
                                        onMove(mark.id, endX, endY)
                                    },
                                    onDragCancel = { drag = Offset.Zero },
                                ) { change, amount ->
                                    change.consume()
                                    drag += amount
                                }
                            }
                        } else {
                            Modifier
                        },
                    ),
                contentAlignment = Alignment.Center,
            ) {
                MonitorFocusPullMarkBadge(mark.number, mark.active, mark.missed)
            }
        }
    }
}

@Composable
private fun HoldRow(
    title: String?,
    holds: List<String>,
    selected: String,
    enabled: Boolean,
    tag: String,
    modifier: Modifier,
    onPick: (String) -> Unit,
) {
    Row(modifier.alpha(if (enabled) 1f else .45f), verticalAlignment = Alignment.CenterVertically) {
        title?.let {
            Text(it, style = LiveType.ui(9.5f, FontWeight.SemiBold).copy(letterSpacing = .4.sp), color = LiveDesign.muted, modifier = Modifier.width(64.dp))
        }
        holds.forEach { hold ->
            val on = hold == selected
            Text(
                hold.removeSuffix(" s"),
                style = LiveType.ui(10.5f, if (on) FontWeight.SemiBold else FontWeight.Normal),
                color = if (on) LiveDesign.accent else LiveDesign.muted,
                modifier =
                    Modifier.weight(1f).heightIn(min = 28.dp).testTag("$tag.$hold")
                        .semantics { contentDescription = "Hold $hold" }
                        .chromeClickable(enabled = enabled) { onPick(hold) }
                        .padding(vertical = 6.dp),
                textAlign = androidx.compose.ui.text.style.TextAlign.Center,
            )
        }
    }
}

@Composable
private fun FocusPullButton(
    title: String,
    tag: String,
    modifier: Modifier,
    tint: Color = LiveDesign.text,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    Box(
        modifier.heightIn(min = 36.dp)
            .background(Color.White.copy(alpha = .06f), RoundedCornerShape(8.dp))
            .alpha(if (enabled) 1f else .4f)
            .testTag(tag)
            .semantics { contentDescription = title }
            .chromeClickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Text(title.uppercase(), style = LiveType.ui(11f, FontWeight.SemiBold).copy(letterSpacing = .44.sp), color = tint)
    }
}
