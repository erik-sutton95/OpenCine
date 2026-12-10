package com.opencapture.monitorui

/** Sizes of the optional on-picture focus accessory, from [LiveChromeMetrics.FOCUS_ACCESSORY]. */
public data class MonitorFocusAccessoryMetrics(
    /** Clearance from the picture edges, window insets, readouts and the system rail. */
    public val inset: Float,
    /** Clearance below the status row and the picture's top edge. */
    public val topGap: Float,
    public val width: Float,
    /** The transport strip, and every short layout. */
    public val compactHeight: Float,
    public val expandedHeight: Float,
    /** Less room than this keeps the compact transport instead of clipping the setup editor. */
    public val minimumExpandedHeight: Float,
)

/**
 * Bounds and placement for an optional on-picture focus accessory. Like a floating scope, its stored
 * centre is normalized on the full canvas, one per orientation ([MonitorScopeStoredCenter]); fitting it
 * into the current bounds never rewrites storage. Swift mirror: `MonitorFocusAccessoryLayout`.
 */
public data class MonitorFocusAccessoryLayout(
    /** Where the accessory rests: the stored centre clamped into [bounds], or its top trailing corner. */
    public val frame: MonitorRect,
    /** Short layouts retain transport rather than clipping the setup editor. */
    public val compact: Boolean,
    /** Picture space the accessory may move within, clear of status, readouts, system rail and insets. */
    public val bounds: MonitorRect,
    /** The full canvas a stored centre is normalized against. */
    public val canvas: MonitorRect,
) {
    /** Whether the current canvas stores its centre in the portrait slot. */
    public val portrait: Boolean get() = canvas.height > canvas.width

    /** The resting frame's centre: where a drag starts. */
    public val center: MonitorScopePoint get() = MonitorScopePoint(frame.midX, frame.midY)

    /** The frame a drag at [center] shows: same size as [frame], kept inside [bounds]. */
    public fun frame(center: MonitorScopePoint): MonitorRect = frame(center, frame.width, frame.height, bounds)

    /** What a finished drag at [center] saves: the centre it shows, normalized on the full canvas. */
    public fun stored(center: MonitorScopePoint): MonitorScopeStoredCenter {
        val shown = frame(center)
        return MonitorScopeStoredCenter(
            ((shown.midX - canvas.x) / maxOf(canvas.width, 1f)).toDouble(),
            ((shown.midY - canvas.y) / maxOf(canvas.height, 1f)).toDouble(),
        )
    }

    public companion object {
        /** Keeps the accessory clear of window insets, status, readouts and the system rail. */
        public fun resolve(layout: MonitorFieldLayout, safeLeading: Float, safeTrailing: Float,
            safeBottom: Float, expanded: Boolean, stored: MonitorScopeStoredCenter? = null,
            metrics: MonitorFocusAccessoryMetrics = LiveChromeMetrics.FOCUS_ACCESSORY): MonitorFocusAccessoryLayout {
            val left = maxOf(layout.picture.x + metrics.inset, safeLeading + metrics.inset)
            val right = minOf(layout.picture.maxX - metrics.inset,
                if (layout.portrait) layout.viewport.maxX - safeTrailing - metrics.inset
                else layout.settings.x - metrics.inset)
            // Expanded portrait setup uses the letterbox; compact transport stays on the picture.
            val portraitSetup = layout.portrait && expanded
            val statusFloor = layout.status.maxY + metrics.topGap
            val top = if (portraitSetup) statusFloor else maxOf(layout.picture.y + metrics.topGap, statusFloor)
            val pictureFloor = if (portraitSetup) layout.viewport.height else layout.picture.maxY
            val floor = minOf(pictureFloor - metrics.inset, layout.viewport.height - safeBottom - metrics.inset)
            val bottom = if (layout.values.height > 0f) minOf(floor, layout.values.y - metrics.inset) else floor
            val available = maxOf(0f, bottom - top)
            val compact = !expanded || available < metrics.minimumExpandedHeight
            val bounds = MonitorRect(left, top, maxOf(0f, right - left), available)
            val width = minOf(metrics.width, bounds.width)
            val height = minOf(available, if (compact) metrics.compactHeight else metrics.expandedHeight)
            val canvas = layout.viewport
            val resting = stored?.let {
                MonitorScopePoint(canvas.x + it.xFraction.toFloat() * canvas.width,
                    canvas.y + it.yFraction.toFloat() * canvas.height)
            } ?: MonitorScopePoint(bounds.maxX - width / 2f, bounds.y + height / 2f)
            return MonitorFocusAccessoryLayout(frame(resting, width, height, bounds), compact, bounds, canvas)
        }

        private fun frame(center: MonitorScopePoint, width: Float, height: Float, bounds: MonitorRect): MonitorRect {
            val x = minOf(maxOf(center.x - width / 2f, bounds.x), maxOf(bounds.x, bounds.maxX - width))
            val y = minOf(maxOf(center.y - height / 2f, bounds.y), maxOf(bounds.y, bounds.maxY - height))
            return MonitorRect(x, y, width, height)
        }
    }
}
