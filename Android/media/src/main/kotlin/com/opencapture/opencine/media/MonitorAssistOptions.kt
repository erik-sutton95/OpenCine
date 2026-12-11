package com.opencapture.opencine.media

import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * Detector paint values, independent of display-theme swatches.
 *
 * Yellow is one of the colours camera bodies offer for their own peaking and reads where red
 * disappears into skin and warm light. Persisted labels never change.
 */
/**
 * YELLOW is last so the older colours keep their ordinals: OpenZCine's Android shell sends the
 * ordinal over its JNI wire.
 */
enum class MonitorPeakingColor(val label: String) {
    WHITE("White"), BLUE("Blue"), RED("Red"), GREEN("Green"), YELLOW("Yellow");
    val rgb: Triple<Double, Double, Double> get() = when (this) {
        WHITE -> Triple(246.0 / 255, 241.0 / 255, 226.0 / 255)
        BLUE -> Triple(64.0 / 255, 142.0 / 255, 1.0)
        RED -> Triple(1.0, 72.0 / 255, 64.0 / 255)
        YELLOW -> Triple(1.0, 214.0 / 255, 10.0 / 255)
        GREEN -> Triple(74.0 / 255, 220.0 / 255, 132.0 / 255)
    }
    companion object {
        fun fromPersisted(raw: String): MonitorPeakingColor =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: RED
    }
}

/**
 * The three calibrated detector steps. The operator now sets a percentage
 * ([MonitorPeakingSensitivityScale]); these remain its anchors and the persisted identities of
 * settings saved before the percentage existed.
 */
enum class MonitorPeakingSense(val label: String) {
    LOW("Low"), MED("Med"), HIGH("High");
    val ratioThreshold: Double get() = when (this) { LOW -> 2.30; MED -> 2.10; HIGH -> 1.90 }
    val noiseGate: Double get() = when (this) { LOW -> 0.00522; MED -> 0.00174; HIGH -> 0.00058 }
    /** Where this step sits on the operator's 0 to 100% scale. */
    val percent: Int get() = when (this) { LOW -> 50; MED -> 85; HIGH -> 100 }
    companion object {
        fun fromPersisted(raw: String): MonitorPeakingSense =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: MED
        /** The calibrated step nearest to a percentage, for callers that still speak in steps. */
        fun nearest(percent: Int): MonitorPeakingSense {
            val value = MonitorPeakingSensitivityScale.clamp(percent)
            return entries.minByOrNull { abs(it.percent - value) } ?: MED
        }
    }
}

/**
 * Operator peaking sensitivity as a percentage: 0 paints only the sharpest, strongest edges and
 * 100 the finest detail. The default, 85%, is exactly the calibrated Med step. Twin of Swift
 * `MonitorPeakingSensitivityScale`: the scale runs through the three calibrated steps (Low at 50%,
 * Med at 85%, High at 100%), the ratio threshold linearly and the noise gate geometrically between
 * them, and continues the Low-to-Med rate below 50%.
 */
object MonitorPeakingSensitivityScale {
    val range: IntRange = 0..100
    val DEFAULT_PERCENT: Int get() = MonitorPeakingSense.MED.percent

    fun clamp(percent: Int): Int = percent.coerceIn(range)

    private fun anchor(percent: Int): MonitorPeakingSense? =
        MonitorPeakingSense.entries.firstOrNull { it.percent == clamp(percent) }

    private fun steps(percent: Int): Double {
        val value = clamp(percent).toDouble()
        val anchor = MonitorPeakingSense.MED.percent.toDouble()
        val span = if (value >= anchor) {
            MonitorPeakingSense.HIGH.percent - anchor
        } else {
            anchor - MonitorPeakingSense.LOW.percent
        }
        return (value - anchor) / span
    }

    fun ratioThreshold(percent: Int): Double {
        anchor(percent)?.let { return it.ratioThreshold }
        val medium = MonitorPeakingSense.MED
        val perStep = medium.ratioThreshold - MonitorPeakingSense.HIGH.ratioThreshold
        return medium.ratioThreshold - perStep * steps(percent)
    }

    fun noiseGate(percent: Int): Double {
        anchor(percent)?.let { return it.noiseGate }
        val medium = MonitorPeakingSense.MED
        val perStep = medium.noiseGate / MonitorPeakingSense.HIGH.noiseGate
        return medium.noiseGate * Math.pow(perStep, -steps(percent))
    }

    /** Slider copy, for example "85%". */
    fun label(percent: Int): String = "${clamp(percent)}%"
}

/**
 * Peaking options. [monoBackground] draws the picture black and white while peaking is on; the
 * LUT stays selected and colour returns when peaking turns off.
 */
data class MonitorPeakingOptions(
    val color: MonitorPeakingColor,
    val sensitivityPercent: Int = MonitorPeakingSensitivityScale.DEFAULT_PERCENT,
    val monoBackground: Boolean = false,
) {
    constructor(color: MonitorPeakingColor, sensitivity: MonitorPeakingSense) : this(color, sensitivity.percent)
    /** Nearest calibrated step, for callers that still speak in steps. */
    val sensitivity: MonitorPeakingSense get() = MonitorPeakingSense.nearest(sensitivityPercent)
    val overlay get() = MonitorPeakingOverlaySpec(color, sensitivityPercent, monoBackground)
    companion object { val Default = MonitorPeakingOptions(MonitorPeakingColor.RED) }
}
data class MonitorPeakingOverlaySpec(
    val color: MonitorPeakingColor,
    val sensitivityPercent: Int,
    val monoBackground: Boolean = false,
) {
    constructor(color: MonitorPeakingColor, sensitivity: MonitorPeakingSense) : this(color, sensitivity.percent)
    val sensitivity: MonitorPeakingSense get() = MonitorPeakingSense.nearest(sensitivityPercent)
    val rgb get() = color.rgb
    val ratioThreshold get() = MonitorPeakingSensitivityScale.ratioThreshold(sensitivityPercent)
    val noiseGate get() = MonitorPeakingSensitivityScale.noiseGate(sensitivityPercent)
}

enum class MonitorZebraPaint(val label: String) {
    WHITE("White"), AMBER("Amber"), RED("Red"), CYAN("Cyan"), GREEN("Green");
    val rgb: Triple<Double, Double, Double> get() = when (this) {
        WHITE -> Triple(1.0, 1.0, 1.0)
        AMBER -> Triple(1.0, 0.72, 0.2)
        RED -> Triple(1.0, 0.15, 0.15)
        CYAN -> Triple(0.0, 0.85, 0.9)
        GREEN -> Triple(0.2, 0.9, 0.35)
    }
    companion object {
        fun fromPersisted(raw: String): MonitorZebraPaint =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: WHITE
    }
}

/**
 * What the midtone zebra stripes (#470): the operator's level, or the source's 18% grey on the
 * monitor axis zebras and FALSE ride. Swift twin `MonitorZebraMidtoneTarget`.
 */
enum class MonitorZebraMidtoneTarget(val label: String) {
    LEVEL("Level"), MIDDLE_GRAY("Mid grey");

    /** The stripe colour this target starts with: amber for a level, green for grey. */
    val defaultPaint: MonitorZebraPaint
        get() = if (this == LEVEL) MonitorZebraPaint.AMBER else MonitorZebraPaint.GREEN

    /** The midtone to stripe on the monitor axis: the operator's level, or the source's grey. */
    fun monitorIRE(level: Double, middleGrayIRE: Double): Double = if (this == LEVEL) level else middleGrayIRE

    /**
     * The paint after switching to this target: a zone still on the other target's default colour
     * takes this target's default; an operator's own colour stays.
     */
    fun paint(switchingFrom: MonitorZebraPaint): MonitorZebraPaint {
        val other = if (this == LEVEL) MIDDLE_GRAY else LEVEL
        return if (switchingFrom == other.defaultPaint) defaultPaint else switchingFrom
    }

    companion object {
        fun fromPersisted(raw: String?): MonitorZebraMidtoneTarget =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: LEVEL

        /** 18% grey of [transfer] on the monitor axis (WAVE IRE); pinned at its paper level. */
        fun middleGrayIRE(
            transfer: MonitorTransfer,
            iso: Int? = null,
            ceiling: ScopeClipSource = ScopeExposureCeiling.UNOBSERVED,
        ): Double = ScopeDisplayScale.monitorPercent(transfer.middleGrayEncoded, transfer, iso, ceiling)
    }
}

/**
 * What the LIGHTS meter draws (the EXPO choice, #470): the crush and clip lamps, the balance posts
 * between them, or both. Swift twin `MonitorTrafficLightsDisplay`.
 */
enum class MonitorTrafficLightsDisplay(val label: String) {
    BOTH("Both"), LIGHTS("Lights"), POSTS("Posts");

    /** Whether the crush and clip lamps are drawn. */
    val showsLights: Boolean get() = this != POSTS

    /** Whether the balance posts are drawn. */
    val showsPosts: Boolean get() = this != LIGHTS

    companion object {
        fun fromPersisted(raw: String?): MonitorTrafficLightsDisplay =
            entries.firstOrNull { it.label == raw || it.name == raw } ?: BOTH
    }
}

/** Persisted compensation identities shared by histogram and traffic-light meters. */
enum class MonitorCrushClipCompensation(val raw: Int, val label: String, val compactLabel: String) {
    ZERO(0, "0", "0"), QUARTER(2, "0.25", "¼"), HALF(5, "0.5", "½"),
    THREE_QUARTER(7, "0.75", "¾"), ONE(10, "1.0", "1");
    val stops: Double get() = when (this) {
        ZERO -> 0.0; QUARTER -> 0.25; HALF -> 0.5; THREE_QUARTER -> 0.75; ONE -> 1.0
    }
    val pixelFractionThreshold: Double get() = stops / 10.0
    companion object {
        fun fromRaw(value: Int): MonitorCrushClipCompensation =
            entries.firstOrNull { it.raw == value } ?: if (value > 10) ONE else ZERO
    }
}

/** Local presentation correction; sampling and delivered source pixels are unchanged. */
enum class MonitorDesqueezePreset(val label: String, val factor: Double) {
    X110("1.1×", 1.1), X120("1.2×", 1.2), X125("1.25×", 1.25), X133("1.33×", 1.33),
    X150("1.5×", 1.5), X160("1.6×", 1.6), X180("1.8×", 1.8), X200("2.0×", 2.0);
    companion object {
        fun matching(factor: Double): MonitorDesqueezePreset? = entries.firstOrNull { abs(it.factor - factor) < 0.005 }
    }
}
enum class MonitorDesqueezeDirection(val label: String) { HORIZONTAL("Horizontal"), VERTICAL("Vertical") }
object MonitorAnamorphicDesqueeze {
    val factorRange = 1.0..2.0
    const val FACTOR_STEP = 0.01
    fun snap(value: Double): Double =
        ((if (value.isFinite()) value else 1.33).coerceIn(1.0, 2.0) * 100 + 1e-7).roundToInt() / 100.0
    fun label(value: Double): String = String.format(Locale.ROOT, "%.2f×", snap(value))
    fun aspect(sourceAspect: Float?, enabled: Boolean, factor: Double, direction: MonitorDesqueezeDirection): Float? {
        val source = sourceAspect?.takeIf { it.isFinite() && it > 0f } ?: return null
        if (!enabled) return source
        val correction = snap(factor).toFloat()
        return if (direction == MonitorDesqueezeDirection.HORIZONTAL) source * correction else source / correction
    }
}
