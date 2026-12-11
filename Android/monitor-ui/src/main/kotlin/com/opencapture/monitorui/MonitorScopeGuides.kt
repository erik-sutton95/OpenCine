package com.opencapture.monitorui

data class MonitorScopeGuides(val clip: Boolean = true, val crush: Boolean = true, val middle: Boolean = true) {
    /**
     * The bands a calibrated histogram shades for the guides that are on (#469): safe crush (0 to 5),
     * safe clip (95 to 100) and middle grey (its level plus or minus 1.5), kept on the 0 to 100 axis.
     * Swift twin: `MonitorScopeGuides.calibrationBands(middleGrayIRE:)`.
     */
    fun calibrationBands(middleGrayIre: Double): List<MonitorScopeCalibrationBand> = buildList {
        if (crush) add(MonitorScopeCalibrationBand(MonitorScopeCalibrationBand.Kind.CRUSH, 0.0, SAFE_BORDER_IRE))
        if (clip) add(MonitorScopeCalibrationBand(MonitorScopeCalibrationBand.Kind.CLIP, 100.0 - SAFE_BORDER_IRE, 100.0))
        if (middle) {
            add(
                MonitorScopeCalibrationBand(
                    MonitorScopeCalibrationBand.Kind.MIDDLE,
                    (middleGrayIre - MIDDLE_BAND_HALF_WIDTH_IRE).coerceIn(0.0, 100.0),
                    (middleGrayIre + MIDDLE_BAND_HALF_WIDTH_IRE).coerceIn(0.0, 100.0),
                ),
            )
        }
    }

    companion object {
        /** Safe crush and safe clip sit this far inside 0 and 100: the waveform's dashed 5 / 95. */
        const val SAFE_BORDER_IRE = 5.0
        /** Half the width of the histogram's middle grey band. */
        const val MIDDLE_BAND_HALF_WIDTH_IRE = 1.5
    }
}

/**
 * One faint calibration band on the histogram's 0 to 100 level axis (#469): the same references the
 * waveform's guide lines mark. Swift twin: `MonitorScopeCalibrationBand` in MonitorPresentation.
 */
data class MonitorScopeCalibrationBand(val kind: Kind, val lowerIre: Double, val upperIre: Double) {
    enum class Kind { CRUSH, CLIP, MIDDLE }
}

/**
 * How strongly a scope panel's glass plate (blur and tint together) covers the picture (#469).
 * One setting for the waveform, parade, vectorscope and histogram; their traces, graticule and title
 * always draw at full strength. Saved as its percentage. Swift twin: `MonitorScopeOpacity`.
 */
enum class MonitorScopeOpacity(val percent: Int) {
    PERCENT_100(100),
    PERCENT_75(75),
    PERCENT_50(50),
    PERCENT_35(35),
    ;

    /** The plate's opacity, 0 to 1. */
    val fraction: Float get() = percent / 100f
    val label: String get() = "$percent%"

    companion object {
        val DEFAULT = PERCENT_100

        /** A saved percentage; missing or unknown is 100%. */
        fun fromPersisted(percent: Int?): MonitorScopeOpacity = entries.firstOrNull { it.percent == percent } ?: DEFAULT
    }
}
