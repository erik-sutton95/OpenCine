package com.opencapture.monitorui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.roundToInt

/**
 * A bounded script reader. Its owner supplies state and retains the logical scroll offset.
 * [onSpeed] adds the speed steps beside Play and never pauses. [onSettings] opens the host's
 * settings after pausing.
 */
@Composable
public fun TeleprompterReader(
    text: String, fontSize: Float, speed: Float, mirrored: Boolean, backgroundOpacity: Float,
    playing: Boolean, position: Double, onPosition: (Double) -> Unit, onPause: () -> Unit,
    onTogglePlayback: () -> Unit, onReset: () -> Unit,
    modifier: Modifier = Modifier, enabled: Boolean = true, onSettings: (() -> Unit)? = null,
    onSpeed: ((Float) -> Unit)? = null,
) {
    val density = LocalDensity.current.density
    val tiles = remember(text) { readerTiles(text) }
    val scroll = remember(tiles, fontSize, density) { LazyListState() }
    val dragged by scroll.interactionSource.collectIsDraggedAsState()
    val reportPosition by rememberUpdatedState(onPosition)
    val pause by rememberUpdatedState(onPause)

    // Gestures and timed playback both report consumed pixels. Item counts and estimated
    // item heights are insufficient for restoring a script containing unequal paragraphs.
    val offset = remember(scroll) {
        object : NestedScrollConnection {
            var points = position
            fun moved(pixels: Float) {
                points = (points + pixels / density.toDouble()).coerceAtLeast(0.0)
                reportPosition(points)
            }
            override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset {
                moved(-consumed.y)
                return Offset.Zero
            }
        }
    }
    LaunchedEffect(dragged) { if (dragged) pause() }
    LaunchedEffect(scroll) {
        if (offset.points > 0) {
            offset.points = scroll.scrollBy((offset.points * density).toFloat()) / density.toDouble()
            reportPosition(offset.points)
        }
    }
    LaunchedEffect(scroll, position == 0.0) {
        if (position == 0.0 && offset.points != 0.0) {
            scroll.scrollToItem(0)
            offset.points = 0.0
        }
    }
    LaunchedEffect(scroll, playing, speed) {
        if (!playing) return@LaunchedEffect
        val playback = TeleprompterPlayback().apply { seek(offset.points); play() }
        var previous = withFrameNanos { it }
        scroll.scroll {
            while (scroll.canScrollForward) {
                val frame = withFrameNanos { it }
                playback.advance((frame - previous) / 1_000_000_000.0, speed.toDouble(), Double.MAX_VALUE)
                previous = frame
                offset.moved(scrollBy(((playback.position - offset.points) * density).toFloat()))
            }
        }
        pause()
    }

    val plate = RoundedCornerShape(12.dp)
    Column(modifier.clip(plate).background(Color.Black.copy(alpha = backgroundOpacity))
        .then(if (backgroundOpacity > 0f) Modifier.border(1.dp, MonitorPalette.border, plate) else Modifier)
        .testTag("teleprompter.overlay")) {
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(
                state = scroll, userScrollEnabled = enabled,
                contentPadding = PaddingValues(start = 20.dp, end = 20.dp, top = 16.dp, bottom = 16.dp + maxHeight * 0.6f),
                modifier = Modifier.fillMaxSize().monitorScrollFade(scroll).nestedScroll(offset).testTag("teleprompter.script"),
            ) {
                items(tiles) { paragraph ->
                    BasicText(
                        text = paragraph, style = MonitorTypography.text(fontSize, FontWeight.Medium)
                            .copy(lineHeight = (fontSize * 1.35f).sp),
                        modifier = Modifier.fillMaxWidth().graphicsLayer { scaleX = if (mirrored) -1f else 1f },
                    )
                }
            }
        }
        BoxWithConstraints(Modifier.fillMaxWidth().padding(start = 10.dp, end = 10.dp, bottom = 10.dp),
            contentAlignment = Alignment.CenterEnd) {
            TeleprompterControls(speed, onSpeed?.takeIf { maxWidth >= SPEED_CONTROLS_MIN_WIDTH }, playing, enabled,
                onTogglePlayback, onReset, onSettings?.let { open -> { onPause(); open() } })
        }
    }
}

/** Room for both speed steps, their value, Play, Reset and Settings in one bar. */
private val SPEED_CONTROLS_MIN_WIDTH = 290.dp

/** One control: speed, then Play, Reset and Settings under the right thumb. */
@Composable
private fun TeleprompterControls(
    speed: Float, onSpeed: ((Float) -> Unit)?, playing: Boolean, enabled: Boolean,
    onTogglePlayback: () -> Unit, onReset: () -> Unit, onSettings: (() -> Unit)?,
) {
    val shape = RoundedCornerShape(14.dp)
    Row(Modifier.alpha(if (enabled) 1f else 0.4f).monitorMaterial(MonitorMaterial.Compact, shape).padding(horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically) {
        if (onSpeed != null) {
            SpeedStep(speed, -1, "\u2212", MonitorTeleprompterCopy.slower, "teleprompter.slower", enabled, onSpeed)
            Column(Modifier.width(40.dp).clearAndSetSemantics {
                contentDescription = "${MonitorTeleprompterCopy.speed} ${speed.roundToInt()}"
            }, horizontalAlignment = Alignment.CenterHorizontally) {
                BasicText(speed.roundToInt().toString(), maxLines = 1,
                    style = MonitorTypography.readout(13f, FontWeight.SemiBold).copy(color = MonitorPalette.text))
                BasicText(MonitorTeleprompterCopy.speedShort.uppercase(), maxLines = 1,
                    style = MonitorTypography.text(7.5f, FontWeight.SemiBold).copy(color = MonitorPalette.muted, letterSpacing = 0.6.sp))
            }
            SpeedStep(speed, 1, "+", MonitorTeleprompterCopy.faster, "teleprompter.faster", enabled, onSpeed)
            Box(Modifier.padding(horizontal = 4.dp).size(1.dp, 24.dp).background(MonitorPalette.border))
        }
        BarControl(if (playing) MonitorTeleprompterCopy.pause else MonitorTeleprompterCopy.play, "teleprompter.play",
            enabled, onTogglePlayback, width = 56.dp) {
            Box(Modifier.size(56.dp, 36.dp).background(MonitorPalette.accent.copy(alpha = 0.16f), RoundedCornerShape(10.dp)),
                contentAlignment = Alignment.Center) {
                MonitorIcon(if (playing) MonitorIcon.PAUSE else MonitorIcon.PLAY, null, Modifier.size(18.dp), MonitorPalette.accent)
            }
        }
        BarControl(MonitorTeleprompterCopy.reset, "teleprompter.reset", enabled, onReset) {
            MonitorIcon(MonitorIcon.ROTATE_CW, null, Modifier.size(17.dp), MonitorPalette.text.copy(alpha = 0.86f))
        }
        if (onSettings != null) BarControl(MonitorTeleprompterCopy.settings, "teleprompter.settings", enabled, onSettings) {
            MonitorIcon(MonitorIcon.SETTINGS, null, Modifier.size(17.dp), MonitorPalette.text.copy(alpha = 0.86f))
        }
    }
}

@Composable
private fun SpeedStep(speed: Float, direction: Int, sign: String, label: String, tag: String, enabled: Boolean,
    onSpeed: (Float) -> Unit) {
    val next = TeleprompterPlayback.steppedSpeed(speed, direction)
    val steps = next != speed
    BarControl(label, tag, enabled && steps, { onSpeed(next) }) {
        BasicText(sign, Modifier.clearAndSetSemantics {}, style = MonitorTypography.text(20f, FontWeight.Medium)
            .copy(color = MonitorPalette.text.copy(alpha = if (steps) 0.86f else 0.34f)))
    }
}

@Composable
private fun BarControl(label: String, tag: String, enabled: Boolean, onClick: () -> Unit, width: Dp = 44.dp,
    content: @Composable () -> Unit) {
    Box(Modifier.size(width, 44.dp).testTag(tag).monitorChromeClickable(enabled = enabled,
        semantics = { contentDescription = label; role = Role.Button }, onClick = onClick),
        contentAlignment = Alignment.Center) { content() }
}

/** Cap an unbroken paragraph as well, so one pasted line cannot create a document-sized text layout. */
private fun readerTiles(script: String): List<String> = buildList {
    for (paragraph in script.lineSequence()) {
        var start = 0
        while (paragraph.length - start > 1024) {
            var end = start + 1024
            val boundary = (end - 1 downTo start + 512).firstOrNull { paragraph[it].isWhitespace() }
            if (boundary != null) end = boundary + 1
            if (Character.isSurrogatePair(paragraph[end - 1], paragraph[end])) end--
            add(paragraph.substring(start, end))
            start = end
        }
        add(paragraph.substring(start))
    }
}
