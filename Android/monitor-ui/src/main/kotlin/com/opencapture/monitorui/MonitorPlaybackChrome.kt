package com.opencapture.monitorui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.opencapture.opencine.media.MediaTransferRate
import kotlin.math.max
import kotlin.math.min

/**
 * Chrome-only metrics from iOS `MonitorPlaybackLayout`.
 * Transport is three 48 pt skip/play/skip controls; up to five 44 pt option chips
 * trail in landscape. Inspector is a 296 pt trailing plate.
 */
object MonitorPlaybackLayout {
    const val TRANSPORT_SIZE = 48f
    const val TRANSPORT_SPACING = 8f
    const val ACTION_SIZE = 44f
    const val ACTION_SPACING = 8f
    const val PHONE_CONTENT_MAX = 630f
    const val TABLET_CONTENT_MAX = 860f
    const val INSPECTOR_WIDTH = 296f
    const val HEADER_SIDE_EXTRA = 28f
    const val HEADER_TOP_PORTRAIT = 20f
    const val HEADER_BOTTOM = 18f
    const val FOOTER_INNER_HORIZONTAL = 12f
    const val FOOTER_INNER_TOP = 14f
    const val FOOTER_INNER_BOTTOM = 5f
    const val PHOTO_HEADER_HORIZONTAL = 16f
    const val PHOTO_HEADER_TOP_EXTRA = 14f
    const val PHOTO_FAVORITE_BOTTOM = 18f
    const val CLIP_NAV_SIZE = 32f
    const val CLIP_NAV_CENTER = 22f
    const val FOOTER_GAP = 10f
    const val TITLE_SIZE = 13f
    const val SUBTITLE_SIZE = 9.5f
    const val SOURCE_SIZE = 8f
    const val SOURCE_TRACKING = 0.5f
    const val SOURCE_CORNER = 5f
    const val IDENTITY_SPACING = 4f
    const val LANDSCAPE_HEADER_SPACING = 12f
    const val PLAY_ICON_SIZE = 26f
    const val TRANSPORT_ICON_SIZE = 18f

    val transportWidth: Float get() = TRANSPORT_SIZE * 3 + TRANSPORT_SPACING * 2
    val actionsWidth: Float get() = ACTION_SIZE * 5 + ACTION_SPACING * 4
    val minimumFooterWidth: Float get() = transportWidth + actionsWidth + FOOTER_GAP

    fun transportStart(width: Float): Float =
        min((width - transportWidth) / 2f, width - minimumFooterWidth).coerceAtLeast(0f)

    fun headerGutter(sideInset: Float): Float = max(0f, sideInset) + HEADER_SIDE_EXTRA

    fun headerTop(portrait: Boolean, safeTop: Float, lockY: Float): Float =
        if (portrait) max(0f, safeTop) + HEADER_TOP_PORTRAIT else lockY

    fun clipNavEdgePadding(): Float = CLIP_NAV_CENTER - CLIP_NAV_SIZE / 2f

}

/** The full-quality file coming down while the clip already plays from its proxy. */
@Composable
private fun MonitorPlaybackSavingRow(fraction: Double, rate: String?) {
    Row(
        Modifier.background(Color.Black.copy(alpha = .5f), RoundedCornerShape(MonitorPlaybackLayout.SOURCE_CORNER.dp))
            .padding(horizontal = 6.dp, vertical = 4.dp).testTag("monitor.playback.saving"),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        MonitorMediaProgressTrack(fraction.toFloat(), trackWidth = 64.dp)
        Text(
            stringResource(R.string.monitor_saving_full_quality, MediaTransferRate.caption(fraction, rate).orEmpty()),
            style = MonitorTypography.text(MonitorPlaybackLayout.SUBTITLE_SIZE, FontWeight.Medium),
            maxLines = 1, overflow = TextOverflow.Ellipsis,
        )
    }
}

/** File metadata comes from the media adapter; the monitor never infers a source. */
@Composable
fun MonitorPlaybackHeader(title: String, subtitle: String, source: String, portrait: Boolean,
    modifier: Modifier = Modifier, saving: Double? = null, savingRate: String? = null,
    actions: @Composable RowScope.() -> Unit) {
    val identity: @Composable RowScope.() -> Unit = {
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(MonitorPlaybackLayout.IDENTITY_SPACING.dp)) {
            Text(
                title,
                modifier = Modifier.testTag("monitor.playback.title"),
                style = MonitorTypography.text(MonitorPlaybackLayout.TITLE_SIZE, FontWeight.SemiBold),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (subtitle.isNotBlank()) {
                Text(
                    subtitle,
                    style = MonitorTypography.text(MonitorPlaybackLayout.SUBTITLE_SIZE),
                    color = MonitorPalette.muted,
                    maxLines = if (portrait) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (source.isNotBlank()) {
                Text(
                    source,
                    style = MonitorTypography.text(MonitorPlaybackLayout.SOURCE_SIZE, FontWeight.Bold)
                        .copy(letterSpacing = MonitorPlaybackLayout.SOURCE_TRACKING.sp),
                    color = MonitorPalette.secondary,
                    modifier = Modifier
                        .background(Color.Black.copy(alpha = .5f), RoundedCornerShape(MonitorPlaybackLayout.SOURCE_CORNER.dp))
                        .padding(horizontal = 6.dp, vertical = 4.dp),
                )
            }
            if (saving != null) MonitorPlaybackSavingRow(saving, savingRate)
        }
    }
    if (portrait) {
        Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(MonitorPlaybackLayout.IDENTITY_SPACING.dp)) {
            Row(
                verticalAlignment = Alignment.Top,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
                content = identity,
            )
            Row(
                Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(MonitorPlaybackLayout.ACTION_SPACING.dp, Alignment.End),
                content = actions,
            )
        }
    } else {
        Row(
            modifier.fillMaxWidth(),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(MonitorPlaybackLayout.LANDSCAPE_HEADER_SPACING.dp),
        ) {
            identity()
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(MonitorPlaybackLayout.ACTION_SPACING.dp),
                content = actions,
            )
        }
    }
}

internal data class PlaybackFooterPositions(val stacked: Boolean, val transportX: Int, val optionsX: Int)

internal fun playbackFooterPositions(
    width: Int, transport: Int, options: Int, gap: Int, portrait: Boolean,
): PlaybackFooterPositions {
    val centered = (width - transport) / 2
    val space = width - options - gap - transport
    return if (portrait || space < 0) PlaybackFooterPositions(true, centered, (width - options) / 2)
    else PlaybackFooterPositions(false, min(centered, space), width - options)
}

@Composable
fun MonitorPlaybackFooter(position: String, duration: String, portrait: Boolean,
    modifier: Modifier = Modifier, scrubber: @Composable () -> Unit,
    transport: @Composable () -> Unit, options: @Composable () -> Unit) {
    val configuration = LocalConfiguration.current
    val tablet = minOf(configuration.screenWidthDp, configuration.screenHeightDp) >= 600
    val contentCap = if (tablet) MonitorPlaybackLayout.TABLET_CONTENT_MAX else MonitorPlaybackLayout.PHONE_CONTENT_MAX
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.TopCenter) {
        Column(
            Modifier.widthIn(max = contentCap.dp).fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(2.dp),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                Text(position, style = MonitorTypography.readout(11f, FontWeight.Bold))
                Text(duration, color = MonitorPalette.secondary, style = MonitorTypography.readout(11f))
            }
            scrubber()
            // Measure each group against the whole footer. A disabled chip still owns its space.
            Layout(
                content = { Box { transport() }; Box { options() } },
                modifier = Modifier.fillMaxWidth(),
            ) { children, constraints ->
                val loose = constraints.copy(minWidth = 0, minHeight = 0)
                val transportRow = children[0].measure(loose)
                val optionsRow = children[1].measure(loose)
                val width = constraints.maxWidth
                val positions = playbackFooterPositions(
                    width, transportRow.width, optionsRow.width, MonitorPlaybackLayout.FOOTER_GAP.dp.roundToPx(), portrait,
                )
                val height = if (positions.stacked) transportRow.height + 2.dp.roundToPx() + optionsRow.height
                    else max(transportRow.height, optionsRow.height)
                layout(width, height) {
                    transportRow.placeRelative(positions.transportX, if (positions.stacked) 0 else (height - transportRow.height) / 2)
                    optionsRow.placeRelative(positions.optionsX, if (positions.stacked) height - optionsRow.height else (height - optionsRow.height) / 2)
                }
            }
        }
    }
}

@Immutable
data class MonitorMetadataRow(val label: String, val value: String)

@Composable
fun MonitorMetadataDrawer(rows: List<MonitorMetadataRow>, modifier: Modifier = Modifier,
    close: @Composable () -> Unit) {
    Column(
        modifier
            .width(MonitorPlaybackLayout.INSPECTOR_WIDTH.dp)
            .fillMaxHeight()
            .clip(RoundedCornerShape(14.dp))
            .monitorMaterial(MonitorMaterial.Info)
            .padding(top = 12.dp, bottom = 8.dp),
    ) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(
                MonitorPlaybackCopy.CLIP_INFORMATION_TITLE,
                modifier = Modifier.weight(1f).padding(start = 12.dp),
                style = MonitorTypography.text(9f, FontWeight.Bold).copy(letterSpacing = 1.8.sp),
            )
            Box(Modifier.size(44.dp), contentAlignment = Alignment.Center) { close() }
        }
        val infoScroll = rememberScrollState()
        Column(Modifier.weight(1f).monitorScrollFade(infoScroll).verticalScroll(infoScroll)) {
            rows.forEach { row ->
                Row(
                    Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 9.dp),
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                    verticalAlignment = Alignment.Top,
                ) {
                    Text(row.label, color = MonitorPalette.muted, style = MonitorTypography.text(11f, FontWeight.SemiBold))
                    Text(
                        row.value,
                        modifier = Modifier.weight(1f),
                        color = MonitorPalette.secondary,
                        style = MonitorTypography.readout(11f),
                        textAlign = TextAlign.End,
                    )
                }
                Box(Modifier.fillMaxWidth().height(1.dp).background(Color.White.copy(alpha = .04f)))
            }
        }
    }
}
