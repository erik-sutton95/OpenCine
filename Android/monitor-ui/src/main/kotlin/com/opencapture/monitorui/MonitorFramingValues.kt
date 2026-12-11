package com.opencapture.monitorui

enum class MonitorGuideFamily(val label: String) {
    FILM("Film"),
    SOCIAL("Social"),
    ;

    companion object {
        fun fromPersisted(raw: String): MonitorGuideFamily =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: FILM
    }
}

enum class MonitorGuideAspect(val label: String) {
    CINEMA_276("2.76:1"),
    CINEMA("2.39:1"),
    CINEMA_235("2.35:1"),
    TWO_K("2.00:1"),
    WIDE("1.85:1"),
    HD("16:9"),
    EURO("1.66:1"),
    /** The full-frame stills shape, for a shoot that also protects stills or print crops. */
    THREE_TWO("3:2"),
    IMAX("1.43:1"),
    ACADEMY("4:3"),
    VERTICAL("9:16"),
    SOCIAL("4:5"),
    SQUARE("1:1"),
    PORTRAIT("2:3"),
    FEED("1.91:1"),
    /**
     * The operator's own ratio ([MonitorGuideStyle.customRatio]). The menus offer it only when the
     * host supplies that ratio, so it is not in [ratios].
     */
    CUSTOM("Custom"),
    ;

    /** The width over height. [CUSTOM] reads the standard custom ratio; draw it with [ratio] (custom). */
    val ratio: Float
        get() = ratio(MonitorGuideCustomRatio.STANDARD)

    fun ratio(custom: Double): Float {
        if (this == CUSTOM) return MonitorGuideCustomRatio.clamped(custom).toFloat()
        val parts = label.split(':')
        val a = parts.getOrNull(0)?.toFloatOrNull() ?: return 1f
        val b = parts.getOrNull(1)?.toFloatOrNull() ?: return 1f
        return if (b > 0f) a / b else 1f
    }

    /** The tag drawn on the frame line: the ratio itself, and [CUSTOM] as its value ("1.90:1"). */
    fun label(custom: Double): String = if (this == CUSTOM) MonitorGuideCustomRatio.label(custom) else label

    /** The short form on the GUIDES chip: "2.39", "16:9", "1.90". */
    fun shortLabel(custom: Double): String = label(custom).removeSuffix(":1")

    companion object {
        val film: List<MonitorGuideAspect> =
            listOf(CINEMA_276, CINEMA, CINEMA_235, TWO_K, WIDE, HD, EURO, THREE_TWO, IMAX, ACADEMY)
        val social: List<MonitorGuideAspect> = listOf(VERTICAL, SOCIAL, SQUARE, PORTRAIT, HD, FEED)

        fun ratios(family: MonitorGuideFamily): List<MonitorGuideAspect> =
            when (family) {
                MonitorGuideFamily.FILM -> film
                MonitorGuideFamily.SOCIAL -> social
            }

        fun fromPersisted(raw: String): MonitorGuideAspect =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: CINEMA

        /**
         * The taking frame: the last chosen ratio while it draws (or before any draws), otherwise
         * the widest ratio still selected.
         */
        fun primary(last: MonitorGuideAspect, selected: Set<MonitorGuideAspect>, custom: Double): MonitorGuideAspect =
            if (selected.isEmpty() || last in selected) last
            else selected.maxWithOrNull(compareBy<MonitorGuideAspect>({ it.ratio(custom) }, { it.label })) ?: last

        /** The GUIDES chip badge: the primary (last chosen) ratio, and how many more draw with it. */
        fun chipLabel(primary: MonitorGuideAspect, selected: Set<MonitorGuideAspect>, custom: Double): String {
            val others = (selected - primary).size
            val lead = primary.shortLabel(custom)
            return if (others == 0) lead else "$lead+$others"
        }
    }
}

/**
 * A custom frame ratio typed as w:h ("2.2:1", "37:20") or a decimal ("1.9"), from 0.25 to 4.0.
 * Mirrors Swift `MonitorGuideCustomRatio`.
 */
object MonitorGuideCustomRatio {
    const val MIN: Double = 0.25
    const val MAX: Double = 4.0
    const val STANDARD: Double = 1.90
    const val HELP: String = "Type w:h or a decimal, from 0.25 to 4.0."

    /** The ratio [text] names, or null when it is not a number, not a ratio, or out of range. */
    fun parse(text: String): Double? {
        val parts = text.trim().replace(',', '.').split(':').map { it.trim() }
        val value = when (parts.size) {
            1 -> parts[0].toDoubleOrNull()
            2 -> {
                val width = parts[0].toDoubleOrNull() ?: return null
                val height = parts[1].toDoubleOrNull()?.takeIf { it > 0 } ?: return null
                width / height
            }
            else -> null
        } ?: return null
        if (!value.isFinite() || value < MIN || value > MAX) return null
        return Math.round(value * 100) / 100.0
    }

    fun clamped(ratio: Double): Double = if (ratio.isFinite()) ratio.coerceIn(MIN, MAX) else STANDARD

    fun label(ratio: Double): String = String.format(java.util.Locale.ROOT, "%.2f:1", clamped(ratio))
}

/**
 * How the guides draw: one opacity for the grid, crosshair, frame lines and safe areas, the
 * matte's opacity, a scale for every frame line, and the custom ratio. Mirrors Swift
 * `MonitorGuideStyle`; values snap to their steps.
 */
class MonitorGuideStyle(
    opacity: Int = STANDARD_OPACITY,
    maskOpacity: Int = STANDARD_MASK_OPACITY,
    frameScale: Int = STANDARD_FRAME_SCALE,
    customRatio: Double = MonitorGuideCustomRatio.STANDARD,
) {
    val opacity: Int = nearest(opacity, OPACITY_STEPS)
    val maskOpacity: Int = nearest(maskOpacity, MASK_OPACITY_STEPS)
    val frameScale: Int = nearest(frameScale, FRAME_SCALE_STEPS)
    val customRatio: Double = MonitorGuideCustomRatio.clamped(customRatio)

    fun copy(
        opacity: Int = this.opacity, maskOpacity: Int = this.maskOpacity, frameScale: Int = this.frameScale,
        customRatio: Double = this.customRatio,
    ): MonitorGuideStyle = MonitorGuideStyle(opacity, maskOpacity, frameScale, customRatio)

    /** A guide's own opacity (the grid's 0.22, the frame lines' 0.85) at this setting. */
    fun alpha(base: Float): Float = base * opacity / 100f

    val maskAlpha: Float get() = maskOpacity / 100f

    /** [frame] shrunk about its centre to the frame scale. */
    fun scaled(frame: MonitorScopeRect): MonitorScopeRect {
        val share = frameScale / 100f
        val width = frame.width * share
        val height = frame.height * share
        return MonitorScopeRect(
            frame.minX + (frame.width - width) / 2f,
            frame.minY + (frame.height - height) / 2f,
            width,
            height,
        )
    }

    override fun equals(other: Any?): Boolean =
        other is MonitorGuideStyle && opacity == other.opacity && maskOpacity == other.maskOpacity &&
            frameScale == other.frameScale && customRatio == other.customRatio

    override fun hashCode(): Int = listOf(opacity, maskOpacity, frameScale, customRatio).hashCode()

    override fun toString(): String =
        "MonitorGuideStyle(opacity=$opacity, maskOpacity=$maskOpacity, frameScale=$frameScale, customRatio=$customRatio)"

    companion object {
        val OPACITY_STEPS: List<Int> = listOf(100, 75, 50, 25)
        val MASK_OPACITY_STEPS: List<Int> = listOf(25, 50, 75, 100)
        val FRAME_SCALE_STEPS: List<Int> = listOf(100, 95, 90, 85, 80, 75, 70)
        const val STANDARD_OPACITY: Int = 100
        /** A mid step: a solid matte hides what is about to enter frame, a faint one reads as none. */
        const val STANDARD_MASK_OPACITY: Int = 50
        const val STANDARD_FRAME_SCALE: Int = 100
        val STANDARD: MonitorGuideStyle = MonitorGuideStyle()
        const val OPACITY_HELP: String = "Fades the grid, crosshair, frame lines and safe areas together."
        const val MASK_OPACITY_HELP: String = "How dark the picture outside the frame lines turns."
        const val FRAME_SCALE_HELP: String =
            "Shrinks every frame line about the centre, for stabilization or extraction margins."

        fun label(percent: Int): String = "$percent%"

        private fun nearest(value: Int, steps: List<Int>): Int = steps.minByOrNull { kotlin.math.abs(it - value) } ?: steps[0]
    }
}

/** Which selected frame area stays clear when the optional guide mask is enabled. */
enum class MonitorGuideMaskPolicy {
    /** Keep the union of the actual selected frame rectangles clear. */
    UNION,
    /** Keep their bounding rectangle clear, including space between crossing frames. */
    ENVELOPE,
}

data class MonitorGridSegment(val from: MonitorScopePoint, val to: MonitorScopePoint)

object MonitorGridGeometry {
    val thirdsFractions = listOf(1f / 3f, 2f / 3f)
    val phiFractions = listOf(0.382f, 0.618f)
    val fourByFourFractions = listOf(0.25f, 0.5f, 0.75f)
    const val STROKE_OPACITY = 0.22f
    const val STROKE_WIDTH_DP = 1f
    val optionLabels = listOf("Thirds", "Phi Grid", "Diagonal")
    /** The 4x4 row. A separate switch, not an [optionLabels] entry, as on iOS. */
    const val FOUR_BY_FOUR_LABEL = "4x4"

    fun segments(
        feed: MonitorScopeRect,
        thirds: Boolean,
        phi: Boolean,
        diagonal: Boolean,
        fourByFour: Boolean = false,
    ): List<MonitorGridSegment> {
        val lines = ArrayList<MonitorGridSegment>(18)
        if (thirds) appendFractions(feed, thirdsFractions, lines)
        if (phi) appendFractions(feed, phiFractions, lines)
        if (fourByFour) appendFractions(feed, fourByFourFractions, lines)
        if (diagonal) {
            lines +=
                MonitorGridSegment(
                    MonitorScopePoint(feed.minX, feed.minY),
                    MonitorScopePoint(feed.maxX, feed.maxY),
                )
            lines +=
                MonitorGridSegment(
                    MonitorScopePoint(feed.maxX, feed.minY),
                    MonitorScopePoint(feed.minX, feed.maxY),
                )
        }
        return lines
    }

    private fun appendFractions(feed: MonitorScopeRect, fractions: List<Float>, lines: MutableList<MonitorGridSegment>) {
        for (fraction in fractions) {
            val x = feed.minX + feed.width * fraction
            val y = feed.minY + feed.height * fraction
            lines += MonitorGridSegment(MonitorScopePoint(x, feed.minY), MonitorScopePoint(x, feed.maxY))
            lines += MonitorGridSegment(MonitorScopePoint(feed.minX, y), MonitorScopePoint(feed.maxX, y))
        }
    }
}

object MonitorGuideGeometry {
    /** Letterbox when the guide is wider than the feed, pillarbox when narrower. */
    fun rectForRatio(feed: MonitorScopeRect, ratio: Float): MonitorScopeRect {
        val width: Float
        val height: Float
        if (feed.height <= 0f || ratio <= 0f) return feed
        if (feed.width / feed.height > ratio) {
            height = feed.height
            width = feed.height * ratio
        } else {
            width = feed.width
            height = feed.width / ratio
        }
        return MonitorScopeRect(
            feed.minX + (feed.width - width) / 2f,
            feed.minY + (feed.height - height) / 2f,
            width,
            height,
        )
    }

    /** The frame line for [aspect] in [feed] at the style's scale and custom ratio. */
    fun frameRect(feed: MonitorScopeRect, aspect: MonitorGuideAspect, style: MonitorGuideStyle): MonitorScopeRect =
        style.scaled(rectForRatio(feed, aspect.ratio(style.customRatio)))
}

object MonitorCrosshairGeometry {
    const val ARM_LENGTH_DP = 40f
    const val STROKE_WIDTH_DP = 1.4f
    const val OPACITY = 0.65f
    const val HELP = "Tap the toolbar button to show or hide the centre crosshair."
}

/** One safe area drawn inside every frame line. */
enum class MonitorGuideSafeAreaKind(val title: String, val help: String) {
    ACTION(
        "Action safe",
        "A dashed line inside each frame line. Keep the action inside it to leave room to stabilize or reframe.",
    ),
    TITLE("Title safe", "A dotted line inside each frame line for text and graphics."),
}

/** A safe area that is switched on, with its share of the frame line. */
data class MonitorGuideSafeArea(val kind: MonitorGuideSafeAreaKind, val percent: Int)

/**
 * Action safe and title safe lines inside each drawn frame line. Each is a centred share of the
 * frame line's width and height, so 90% leaves 5% of the frame clear on every side. Both start
 * off at the SMPTE ST 2046-1 HD values, 93% and 90%. Mirrors Swift `MonitorGuideSafeAreas`.
 */
data class MonitorGuideSafeAreas(
    val actionSafe: Boolean = false,
    val actionPercent: Int = STANDARD_ACTION_PERCENT,
    val titleSafe: Boolean = false,
    val titlePercent: Int = STANDARD_TITLE_PERCENT,
) {
    fun isOn(kind: MonitorGuideSafeAreaKind): Boolean =
        if (kind == MonitorGuideSafeAreaKind.ACTION) actionSafe else titleSafe

    /** The share of the frame line, clamped to [MIN_PERCENT]..[MAX_PERCENT]. */
    fun percent(kind: MonitorGuideSafeAreaKind): Int =
        clamped(if (kind == MonitorGuideSafeAreaKind.ACTION) actionPercent else titlePercent)

    fun withOn(kind: MonitorGuideSafeAreaKind, on: Boolean): MonitorGuideSafeAreas =
        if (kind == MonitorGuideSafeAreaKind.ACTION) copy(actionSafe = on) else copy(titleSafe = on)

    fun withPercent(kind: MonitorGuideSafeAreaKind, percent: Int): MonitorGuideSafeAreas =
        if (kind == MonitorGuideSafeAreaKind.ACTION) copy(actionPercent = clamped(percent))
        else copy(titlePercent = clamped(percent))

    /** The safe areas to draw, action safe first. */
    val drawn: List<MonitorGuideSafeArea>
        get() = MonitorGuideSafeAreaKind.entries.filter(::isOn).map { MonitorGuideSafeArea(it, percent(it)) }

    companion object {
        const val MIN_PERCENT: Int = 50
        const val MAX_PERCENT: Int = 99
        const val STANDARD_ACTION_PERCENT: Int = 93
        const val STANDARD_TITLE_PERCENT: Int = 90
        /**
         * The SD defaults saved before the HD values. A saved size still equal to its old default
         * moves to the new one ([migrated]); a size the operator moved stays.
         */
        const val LEGACY_ACTION_PERCENT: Int = 90
        const val LEGACY_TITLE_PERCENT: Int = 80
        /** Written with every save, so a migrated size is never migrated twice. */
        const val REVISION: Int = 2

        /** Sizes saved before [REVISION] 2 that still equal their old defaults, moved to the HD ones. */
        fun migrated(areas: MonitorGuideSafeAreas, revision: Int): MonitorGuideSafeAreas =
            if (revision >= REVISION) areas else areas.copy(
                actionPercent = if (areas.actionPercent == LEGACY_ACTION_PERCENT) STANDARD_ACTION_PERCENT
                    else areas.actionPercent,
                titlePercent = if (areas.titlePercent == LEGACY_TITLE_PERCENT) STANDARD_TITLE_PERCENT
                    else areas.titlePercent,
            )
        val STANDARD: MonitorGuideSafeAreas = MonitorGuideSafeAreas()
        const val SIZE_HELP: String = "Share of the frame line's width and height, from 50% to 99%."

        fun label(percent: Int): String = "$percent%"

        fun clamped(percent: Int): Int = percent.coerceIn(MIN_PERCENT, MAX_PERCENT)

        /** The centred [percent] share of [frame]'s width and height. */
        fun inset(frame: MonitorScopeRect, percent: Int): MonitorScopeRect {
            val share = clamped(percent) / 100f
            val width = frame.width * share
            val height = frame.height * share
            return MonitorScopeRect(
                frame.minX + (frame.width - width) / 2f,
                frame.minY + (frame.height - height) / 2f,
                width,
                height,
            )
        }
    }
}
