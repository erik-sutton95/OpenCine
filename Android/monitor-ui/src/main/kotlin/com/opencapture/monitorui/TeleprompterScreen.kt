package com.opencapture.monitorui

import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.interaction.collectIsDraggedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** A bounded script reader. Its owner supplies state and retains the logical scroll offset. */
@Composable
public fun TeleprompterReader(
    text: String, fontSize: Float, speed: Float, mirrored: Boolean, backgroundOpacity: Float,
    playing: Boolean, position: Double, onPosition: (Double) -> Unit, onPause: () -> Unit,
    onTogglePlayback: () -> Unit, onReset: () -> Unit,
    modifier: Modifier = Modifier, enabled: Boolean = true, onSettings: (() -> Unit)? = null,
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

    Column(modifier.clip(RoundedCornerShape(12.dp)).background(Color.Black.copy(alpha = backgroundOpacity))
        .padding(horizontal = 12.dp).testTag("teleprompter.overlay")) {
        BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(
                state = scroll, userScrollEnabled = enabled,
                contentPadding = PaddingValues(start = 12.dp, end = 12.dp, top = 8.dp, bottom = 8.dp + maxHeight * 0.6f),
                modifier = Modifier.fillMaxSize().nestedScroll(offset).testTag("teleprompter.script"),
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
        Row(Modifier.fillMaxWidth().padding(bottom = 6.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.End)) {
            MonitorPlaybackActionChip(if (playing) MonitorIcon.PAUSE else MonitorIcon.PLAY,
                if (playing) MonitorTeleprompterCopy.pause else MonitorTeleprompterCopy.play,
                onTogglePlayback, Modifier.testTag("teleprompter.play"), enabled = enabled)
            MonitorPlaybackActionChip(MonitorIcon.ROTATE_CW, MonitorTeleprompterCopy.reset,
                onReset, Modifier.testTag("teleprompter.reset"), enabled = enabled)
            if (onSettings != null) {
                MonitorPlaybackActionChip(MonitorIcon.SETTINGS, MonitorTeleprompterCopy.settings,
                    { onPause(); onSettings() }, Modifier.testTag("teleprompter.settings"), enabled = enabled)
            }
        }
    }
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
