package com.opencapture.monitorui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.roundToLong
import kotlinx.coroutines.delay

enum class MonitorReferenceMode {
    BLEND,
    SPLIT,

    /** The reference and the live picture take turns ([MonitorReferenceBlink], issue #466). */
    BLINK,
}

/** Blend and Split keep their own opacity; Blink swaps the whole picture, so it shows at full. */
internal fun MonitorReferenceMode.rasterOpacity(blend: Float, split: Float): Float = when (this) {
    MonitorReferenceMode.BLEND -> blend.coerceIn(0f, 1f)
    MonitorReferenceMode.SPLIT -> split.coerceIn(0f, 1f)
    MonitorReferenceMode.BLINK -> 1f
}

enum class MonitorReferenceSide { LEFT, RIGHT }

internal fun MonitorReferenceSide.clip(visible: Rect, divider: Float): Rect =
    if (this == MonitorReferenceSide.LEFT) Rect(visible.left, visible.top, divider, visible.bottom)
    else Rect(divider, visible.top, visible.right, visible.bottom)

/**
 * Only matching display apertures may share the comparison rectangle, within rounding error
 * (1.5 % of the wider aspect). An unknown aspect never matches. Swift twin:
 * `MonitorReferenceLayout.matches`.
 */
fun monitorReferenceMatches(savedAspect: Float, liveAspect: Float): Boolean =
    savedAspect.isFinite() && liveAspect.isFinite() && savedAspect > 0f && liveAspect > 0f &&
        abs(savedAspect - liveAspect) <= maxOf(savedAspect, liveAspect) * 0.015f

/** The actual image placement before clipping to the feed well. */
fun monitorReferenceRect(well: Size, aspect: Float, fill: Boolean): Rect? {
    if (!aspect.isFinite() || aspect <= 0f || well.width <= 0f || well.height <= 0f) return null
    val width = if ((well.width / well.height > aspect) == fill) well.width else well.height * aspect
    val height = width / aspect
    val left = (well.width - width) / 2f
    val top = (well.height - height) / 2f
    return Rect(left, top, left + width, top + height)
}

/**
 * A passive image plus, in Split, the divider both platforms draw: a 1 dp white line over a 3 dp
 * dark line with a 12 dp white dot at its middle (Swift twin: `MonitorReferenceOverlay`). It takes
 * no touches: the monitor places the divider's drag target separately
 * ([MonitorReferenceSplitHandle]), above the picture gestures or an open inspector's dismiss layer.
 */
@Composable
fun MonitorReferenceOverlay(
    image: ImageBitmap,
    mode: MonitorReferenceMode,
    opacity: Float,
    split: Float,
    imageRect: (Size) -> Rect?,
    mirrorX: Boolean = false,
    mirrorY: Boolean = false,
    modifier: Modifier = Modifier,
    splitSide: MonitorReferenceSide = MonitorReferenceSide.LEFT,
    splitOpacity: Float = 1f,
    blinkInterval: Double = MonitorReferenceBlink.STANDARD,
) {
    // Blink starts on the reference and flips every interval; another mode always shows it.
    var blinkShowsReference by remember { mutableStateOf(true) }
    LaunchedEffect(mode, blinkInterval) {
        blinkShowsReference = true
        if (mode != MonitorReferenceMode.BLINK) return@LaunchedEffect
        val interval = MonitorReferenceBlink.clamped(blinkInterval)
        var elapsed = 0.0
        while (true) {
            delay((interval * 1000).roundToLong())
            elapsed += interval
            blinkShowsReference = MonitorReferenceBlink.showsReference(elapsed + interval / 2, interval)
        }
    }
    val alpha = if (mode == MonitorReferenceMode.BLINK && !blinkShowsReference) 0f
        else mode.rasterOpacity(opacity, splitOpacity)
    BoxWithConstraints(modifier) {
        val well = Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
        val imagePlacement = imageRect(well) ?: return@BoxWithConstraints
        val visible = imagePlacement.intersect(Rect(Offset.Zero, well))
        if (visible.width <= 0f || visible.height <= 0f) return@BoxWithConstraints
        val divider = visible.left + visible.width * split.coerceIn(0f, 1f)
        val referenceBounds = if (mode == MonitorReferenceMode.SPLIT) splitSide.clip(visible, divider) else visible
        Canvas(Modifier.fillMaxSize()) {
            clipRect(referenceBounds.left, referenceBounds.top, referenceBounds.right, referenceBounds.bottom) {
                scale(if (mirrorX) -1f else 1f, if (mirrorY) -1f else 1f, imagePlacement.center) {
                    drawImage(image,
                        dstOffset = IntOffset(imagePlacement.left.roundToInt(), imagePlacement.top.roundToInt()),
                        dstSize = IntSize(imagePlacement.width.roundToInt(), imagePlacement.height.roundToInt()),
                        alpha = alpha)
                }
            }
            if (mode == MonitorReferenceMode.SPLIT) {
                val centre = Offset(divider, visible.center.y)
                drawLine(Color.Black.copy(alpha = 0.75f), Offset(divider, visible.top),
                    Offset(divider, visible.bottom), 3.dp.toPx())
                drawLine(Color.White, Offset(divider, visible.top), Offset(divider, visible.bottom), 1.dp.toPx())
                drawCircle(Color.White, 6.dp.toPx(), centre)
            }
        }
    }
}

/** Positions just the split touch target so the monitor can layer it above the focus gestures. */
@Composable
fun MonitorReferenceSplitHandle(
    split: Float,
    onSplit: (Float) -> Unit,
    imageRect: (Size) -> Rect?,
    modifier: Modifier = Modifier,
) {
    BoxWithConstraints(modifier) {
        val well = Size(constraints.maxWidth.toFloat(), constraints.maxHeight.toFloat())
        val visible = imageRect(well)?.intersect(Rect(Offset.Zero, well)) ?: return@BoxWithConstraints
        if (visible.width > 0f && visible.height > 0f) {
            ReferenceSplitTarget(visible, well.width, split, onSplit)
        }
    }
}

@Composable
private fun ReferenceSplitTarget(visible: Rect, wellWidth: Float, split: Float, onSplit: (Float) -> Unit) {
    val nowSplit by rememberUpdatedState(split)
    val updateSplit by rememberUpdatedState(onSplit)
    val density = LocalDensity.current
    val handleWidth = 44.dp
    val handlePx = with(density) { handleWidth.toPx() }
    val divider = visible.left + visible.width * split.coerceIn(0f, 1f)
    Box(
        Modifier.offset {
            IntOffset((divider - handlePx / 2f).coerceIn(0f, maxOf(wellWidth - handlePx, 0f)).roundToInt(),
                visible.top.roundToInt())
        }.size(handleWidth, with(density) { visible.height.toDp() })
            .testTag("monitor.reference.divider")
            .semantics {
                contentDescription = MonitorReferenceCopy.DIVIDER
                stateDescription = MonitorReferenceCopy.dividerValue(split.toDouble())
                progressBarRangeInfo = ProgressBarRangeInfo(split, 0f..1f)
                setProgress { updateSplit(it.coerceIn(0f, 1f)); true }
            }.pointerInput(visible) {
                var value = 0.5f
                detectHorizontalDragGestures(onDragStart = { value = nowSplit }) { change, amount ->
                    change.consume()
                    value = (value + amount / visible.width).coerceIn(0f, 1f)
                    updateSplit(value)
                }
            }
    )
}
