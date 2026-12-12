package com.opencapture.opencine.media

import kotlin.math.abs

/** Upright frame shape for the SHAPE filter (Swift `MonitorMediaShape`). */
public enum class MonitorMediaShape(public val id: String) {
    WIDE("WIDE"),
    TALL("TALL"),
    SQUARE("SQUARE"),
    /** The source reported no frame size. */
    UNKNOWN("UNKNOWN"),
    ;

    public companion object {
        /** Widths within this fraction of the height count as square. */
        public const val SQUARE_TOLERANCE: Double = 0.02

        /**
         * The upright shape of a [width] by [height] frame. EXIF orientations 5 to 8 turn the
         * frame a quarter, as the gallery's cell sizing does. Unknown when either side is missing.
         */
        public fun classify(width: Int?, height: Int?, exifOrientation: Int? = null): MonitorMediaShape {
            if (width == null || height == null || width <= 0 || height <= 0) return UNKNOWN
            val aspect = if ((exifOrientation ?: 1) in 5..8) height.toDouble() / width else width.toDouble() / height
            if (abs(aspect - 1) <= SQUARE_TOLERANCE) return SQUARE
            return if (aspect > 1) WIDE else TALL
        }
    }
}

/** Star rating thresholds for the RATING filter: `1+` keeps one star and above. */
public object MonitorMediaRatingThreshold {
    /** The thresholds a gallery can offer, lowest first. */
    public val all: List<Int> = (1..5).toList()

    /** The choice label for a threshold, for example `3+`. */
    public fun label(minimum: Int): String = "$minimum+"
}

/** SHAPE choices that split [rows]; rows with no shape fact count only toward the total. */
internal fun offeredShapes(rows: List<MonitorMediaProjectionFacts>): List<String> =
    MonitorMediaShape.entries.map { it.id }.filter { shape ->
        rows.count { it.shape == shape } in 1 until rows.size
    }

/** RATING thresholds that split [rows]; an unknown rating counts as no stars. */
internal fun offeredRatings(rows: List<MonitorMediaProjectionFacts>): List<Int> =
    MonitorMediaRatingThreshold.all.filter { minimum ->
        rows.count { (it.rating ?: 0) >= minimum } in 1 until rows.size
    }
