@file:OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
package com.opencapture.monitorui

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

@Immutable
data class MonitorClipValue(val id: String, val title: String, val detail: String,
    val duration: String?, val source: String?, val favorite: Boolean,
    val progress: Float? = null,
    /** iOS `stateTag` tint (green for a file already on the phone); used with [MonitorIosParity]. */
    val sourceTint: Color = MonitorPalette.muted,
    val burstCount: Int? = null, val mediaBadge: String? = null,
    val completionBadge: String? = null, val transferCaption: String? = null,
    val accessibilityDescription: String? = null, val favoriteLabel: String? = null,
    val selectionEntryLabel: String? = null,
    /** The running download's speed ("42 MB/s", "Stalled"); null hides it. */
    val transferRate: String? = null) {
    /** The download readout without the speed: the host's caption, else the percent. */
    val progressPercentCaption: String? get() =
        // Float percent, as the cell always read it: 0.64f widened to a Double would read 63%.
        transferCaption ?: progress?.takeIf { it.isFinite() }?.let { "${(it.coerceIn(0f, 1f) * 100).toInt()}%" }

    /** The download readout every cell shows and announces: "18% · 42 MB/s". The speed shows
     * only beside progress. */
    val progressCaption: String? get() {
        val base = progressPercentCaption ?: return null
        return if (progress != null && transferRate != null) "$base · $transferRate" else base
    }

    /** A list row's detail line while the clip downloads at a known speed ("18% · 42 MB/s"); none
     * otherwise, and the row keeps its own detail. */
    val transferDetail: String? get() = if (progress != null && transferRate != null) progressCaption else null
}

/** Grid and list share one presentation value and one thumbnail-loader slot. */
@Composable
fun MonitorClipCard(clip: MonitorClipValue, list: Boolean, selecting: Boolean, selected: Boolean,
    onOpen: () -> Unit, onSelect: () -> Unit, onFavorite: (() -> Unit)? = null,
    modifier: Modifier = Modifier, clicks: Boolean = true,
    artworkAspect: Double = MonitorMediaMasonry.DEFAULT_ASPECT, thumbnail: @Composable BoxScope.() -> Unit) {
    val shape = RoundedCornerShape(11.dp)
    val surface = modifier.fillMaxWidth().clip(shape)
        .background(if (selected) MonitorPalette.accent.copy(alpha = .12f) else MonitorPalette.surface)
        .border(if (selected) 2.dp else 1.dp,
            if (selected) MonitorPalette.accent else Color.White.copy(alpha = .06f), shape)
        .then(
            if (clicks) Modifier.combinedClickable(
                role = Role.Button,
                onClick = { if (selecting) onSelect() else onOpen() },
                onLongClick = onSelect,
                onLongClickLabel = clip.selectionEntryLabel,
            ).semantics {
                contentDescription = clip.accessibilityDescription ?: clip.title
                clip.progressCaption?.let { stateDescription = it }
            }
            else Modifier.semantics {
                role = Role.Button
                contentDescription = clip.accessibilityDescription ?: clip.title
                clip.progressCaption?.let { stateDescription = it }
                onClick(label = if (selecting) "Toggle selection" else "Open") {
                    if (selecting) onSelect() else onOpen()
                    true
                }
                onLongClick(label = if (selecting) "Toggle selection" else "Select clip") {
                    onSelect()
                    true
                }
            },
        )
    val favoriteAction = onFavorite
    // A list row's thumbnail is too small for the speed: its detail line reads it instead.
    val caption = if (list) clip.progressPercentCaption else clip.progressCaption
    val image: @Composable BoxScope.() -> Unit = {
        thumbnail()
        if (clip.progress != null || clip.transferCaption != null) caption?.let { text ->
            Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = .45f)), contentAlignment = Alignment.Center) {
                Text(text, Modifier.padding(horizontal = 4.dp).semantics { testTag = "monitor.media.cell.transfer" },
                    style = MonitorTypography.readout(11f, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
    if (list) Row(surface.padding(start = 4.dp, end = 5.dp, top = 5.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (selecting) MonitorClipSelection(selected, if (clicks) onSelect else null)
        Box(Modifier.width(64.dp).height(40.dp).clip(RoundedCornerShape(6.dp)).background(MonitorPalette.backgroundDeep), content = image)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            Text(clip.title, style = MonitorTypography.text(10.5f, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            val transfer = clip.transferDetail
            if (transfer != null) Text(transfer, Modifier.semantics { testTag = "monitor.media.cell.transfer.detail" },
                color = MonitorPalette.accent, style = MonitorTypography.readout(9f, FontWeight.SemiBold),
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            else Text(clip.detail, color = MonitorPalette.muted, style = MonitorTypography.text(9f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(clip.duration.orEmpty(), style = MonitorTypography.readout(9.5f))
            clip.source?.let { Text(it, color = MonitorPalette.muted, style = MonitorTypography.text(7.5f, FontWeight.SemiBold)) }
        }
        if (favoriteAction != null) {
            MonitorClipFavorite(clip.favorite, favoriteAction, clip.favoriteLabel ?: if (clip.favorite) stringResource(R.string.monitor_remove_from_favorites) else stringResource(R.string.monitor_add_to_favorites))
        }
    } else Column(surface, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        // The grid card's picture keeps the shape the masonry placed it with; the thumbnail fills
        // it, so a loading thumbnail never changes the card height.
        Box(Modifier.fillMaxWidth().aspectRatio(MonitorMediaMasonry.aspect(artworkAspect).toFloat()).clip(shape)
            .background(MonitorPalette.backgroundDeep)) {
            image()
            if (selecting) {
                Box(Modifier.align(Alignment.TopStart)) {
                    MonitorClipSelection(selected, if (clicks) onSelect else null)
                }
            } else clip.burstCount?.let {
                ClipBadge(stringResource(R.string.monitor_x_frames, it), Modifier.align(Alignment.TopStart).padding(6.dp))
            }
            if (favoriteAction != null) {
                Box(Modifier.align(Alignment.TopEnd)) {
                    MonitorClipFavorite(clip.favorite, favoriteAction, clip.favoriteLabel ?: if (clip.favorite) stringResource(R.string.monitor_remove_from_favorites) else stringResource(R.string.monitor_add_to_favorites))
                }
            }
            clip.source?.let {
                if (MonitorIosParity.enabled) IosClipTag(it, clip.sourceTint, state = true,
                    Modifier.align(Alignment.BottomStart).padding(6.dp))
                else ClipBadge(it, Modifier.align(Alignment.BottomStart).padding(6.dp))
            }
            Column(Modifier.align(Alignment.BottomEnd).padding(6.dp),
                horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(3.dp)) {
                clip.mediaBadge?.let { ClipBadge(it) }
                clip.duration?.let {
                    if (MonitorIosParity.enabled) {
                        if (it.isNotEmpty()) IosClipTag(it, MonitorPalette.text, state = false, Modifier)
                    } else ClipBadge(it)
                }
                clip.completionBadge?.let { ClipBadge(it) }
            }
        }
        Column(Modifier.fillMaxWidth().padding(horizontal = 9.dp, vertical = 7.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(clip.title, style = MonitorTypography.text(10.5f, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(clip.detail, color = MonitorPalette.faint, style = MonitorTypography.text(9f), maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
fun MonitorClipFavorite(favorite: Boolean, onClick: () -> Unit,
    label: String = if (favorite) "Remove from favorites" else "Add to favorites") {
    Box(Modifier.size(44.dp).combinedClickable(role = Role.Button, onClick = onClick), contentAlignment = Alignment.Center) {
        MonitorIcon(MonitorIcon.STAR, label,
            Modifier.size(13.dp), if (favorite) Color(0xFFE9C35A) else MonitorPalette.muted, favorite)
    }
}

@Composable
fun MonitorClipSelection(selected: Boolean, onClick: (() -> Unit)? = null) {
    Box(Modifier.size(44.dp).then(
        if (onClick != null) Modifier.combinedClickable(role = Role.Checkbox, onClick = onClick) else Modifier,
    ).semantics { contentDescription = if (selected) "Deselect clip" else "Select clip" }, contentAlignment = Alignment.Center) {
        // iOS: circle-check / circle glyph over a 40% black disc.
        MonitorIcon(if (selected) MonitorIcon.CIRCLE_CHECK else MonitorIcon.CIRCLE, null,
            Modifier.size(22.dp).background(Color.Black.copy(alpha = .4f), CircleShape),
            if (selected) MonitorPalette.accent else Color.White.copy(alpha = .7f))
    }
}

@Composable
private fun ClipBadge(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier.background(Color.Black.copy(alpha = .55f), RoundedCornerShape(5.dp)).padding(5.dp, 3.dp),
        color = MonitorPalette.text, style = MonitorTypography.text(7.5f, FontWeight.SemiBold), maxLines = 1)
}

/** iOS `stateTag` (8pt bold, 0.4 tracking) and `durationTag` (9.5pt semibold digits). */
@Composable
private fun IosClipTag(text: String, tint: Color, state: Boolean, modifier: Modifier = Modifier) {
    Text(text, modifier.background(Color.Black.copy(alpha = .66f), RoundedCornerShape(4.dp)).padding(5.dp, 3.dp),
        color = tint,
        style = if (state) MonitorTypography.text(8f, FontWeight.Bold).copy(letterSpacing = 0.4.sp)
            else MonitorTypography.readout(9.5f, FontWeight.SemiBold),
        maxLines = 1)
}

/** Mockup: 3+32+2+32+3 and 3+28×3+2×2+3 capsules, 6 dp apart. */
@Composable
fun MonitorCatalogDisplayControls(
    list: Boolean,
    thumbnailSize: MonitorThumbnailSize,
    onList: (Boolean) -> Unit,
    onThumbnailSize: (MonitorThumbnailSize) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(modifier, verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        Row(
            Modifier.clip(RoundedCornerShape(9.dp)).background(Color.Black.copy(alpha = .35f)).padding(3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            CatalogLayoutCell(MonitorIcon.LAYOUT_GRID, stringResource(R.string.monitor_grid_view), "monitor.media.layout.grid",
                selected = !list, onClick = { onList(false) })
            CatalogLayoutCell(MonitorIcon.MENU, stringResource(R.string.monitor_list_view), "monitor.media.layout.list",
                selected = list, onClick = { onList(true) })
        }
        Row(
            Modifier.clip(RoundedCornerShape(9.dp)).background(Color.Black.copy(alpha = .35f)).padding(3.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            MonitorThumbnailSize.entries.forEach { size ->
                val selected = size == thumbnailSize
                Box(Modifier.size(28.dp).clip(RoundedCornerShape(7.dp))
                    .background(if (selected) Color.White.copy(alpha = .14f) else Color.Transparent)
                    .combinedClickable(role = Role.Button, onClick = { onThumbnailSize(size) })
                    .semantics {
                        contentDescription = "${size.name.lowercase().replaceFirstChar { it.uppercase() }} thumbnails"
                        this.selected = selected
                    },
                    contentAlignment = Alignment.Center) {
                    Box(Modifier.size((7 + size.ordinal * 3).dp).clip(RoundedCornerShape(3.dp))
                        .background(if (selected) Color.White else MonitorPalette.faint))
                }
            }
        }
    }
}

@Composable
private fun CatalogLayoutCell(icon: MonitorIcon, label: String, tag: String, selected: Boolean, onClick: () -> Unit) {
    Box(Modifier.size(32.dp, 28.dp).clip(RoundedCornerShape(7.dp))
        .background(if (selected) Color.White.copy(alpha = .14f) else Color.Transparent)
        .combinedClickable(role = Role.Button, onClick = onClick)
        .semantics {
            contentDescription = label
            testTag = tag
            this.selected = selected
        },
        contentAlignment = Alignment.Center) {
        MonitorIcon(icon, null, Modifier.size(13.dp), if (selected) Color.White else MonitorPalette.muted)
    }
}

@Composable
fun MonitorCatalogHeader(title: String, subtitle: String, compact: Boolean, sort: String,
    filterActive: Boolean, onSort: () -> Unit, onFilter: () -> Unit, modifier: Modifier = Modifier,
    filterCount: Int = 0) {
    val identity: @Composable () -> Unit = {
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MonitorTypography.text(10.5f, FontWeight.SemiBold), maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(subtitle, style = MonitorTypography.text(9f), color = MonitorPalette.faint, maxLines = 1)
        }
    }
    val controls: @Composable () -> Unit = {
        val controlsScroll = rememberScrollState()
        Row(Modifier.monitorScrollFade(controlsScroll, vertical = false).horizontalScroll(controlsScroll), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(Modifier.height(34.dp).clip(RoundedCornerShape(8.dp)).background(MonitorPalette.tile)
                .combinedClickable(role = Role.Button, onClick = onSort).padding(horizontal = 9.dp),
                verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                MonitorIcon(MonitorIcon.ARROW_UP_DOWN, stringResource(R.string.monitor_sort_clips), Modifier.size(12.dp), MonitorPalette.muted)
                Text(sort, style = MonitorTypography.text(10.5f, FontWeight.Medium), color = MonitorPalette.muted)
            }
            val filterLibraryLabel = stringResource(R.string.monitor_filter_library)
            Row(
                Modifier.height(34.dp).clip(RoundedCornerShape(8.dp))
                    .background(
                        if (filterActive) MonitorPalette.accent.copy(alpha = .18f)
                        else MonitorPalette.tile,
                    )
                    .combinedClickable(role = Role.Button, onClick = onFilter)
                    .semantics {
                        contentDescription = filterLibraryLabel
                        selected = filterActive
                    }
                    .padding(horizontal = 9.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(5.dp),
            ) {
                MonitorIcon(
                    MonitorIcon.LIST_FILTER, null, Modifier.size(12.dp),
                    if (filterActive) MonitorPalette.text else MonitorPalette.muted,
                )
                Text(
                    stringResource(R.string.monitor_filter),
                    style = MonitorTypography.text(10.5f, FontWeight.Medium),
                    color = if (filterActive) MonitorPalette.text else MonitorPalette.muted,
                )
                if (filterCount > 0) {
                    Text(
                        "$filterCount",
                        style = MonitorTypography.text(10.5f, FontWeight.Medium),
                        color = MonitorPalette.text,
                    )
                }
            }
        }
    }
    if (compact) Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(8.dp)) { identity(); controls() }
    else Row(modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.weight(1f)) { identity() }; controls()
    }
}
