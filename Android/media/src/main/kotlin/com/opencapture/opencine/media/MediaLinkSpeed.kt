package com.opencapture.opencine.media

import kotlin.math.roundToLong
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/**
 * The class a measured card read speed puts a camera link in (#464): a USB 2 cable or a weak
 * Wi-Fi link shows by name. Classified from bytes per second, so the floors are the one place to
 * tune. Swift twin: `MediaLinkClass`.
 */
public enum class MediaLinkClass(public val label: String) {
    USB3("USB 3"), USB2("USB 2"), FAST_WIFI("Fast Wi-Fi"), TYPICAL_WIFI("Typical Wi-Fi"),
    CONSTRAINED_WIFI("Constrained Wi-Fi");

    public companion object {
        /** USB reads at or above this are USB 3: USB 2 carries well under it in practice. */
        public const val USB3_FLOOR: Long = 45_000_000L
        /** Wi-Fi reads at or above this are fast (a good 5 GHz link). */
        public const val FAST_WIFI_FLOOR: Long = 8_000_000L
        /** Wi-Fi reads under this are constrained (weak signal, 2.4 GHz airtime or interference). */
        public const val TYPICAL_WIFI_FLOOR: Long = 3_000_000L

        public fun classify(bytesPerSecond: Long, overUsb: Boolean): MediaLinkClass = when {
            overUsb -> if (bytesPerSecond >= USB3_FLOOR) USB3 else USB2
            bytesPerSecond >= FAST_WIFI_FLOOR -> FAST_WIFI
            bytesPerSecond >= TYPICAL_WIFI_FLOOR -> TYPICAL_WIFI
            else -> CONSTRAINED_WIFI
        }
    }
}

/**
 * One session's measured card reads (#464): the latest read, its link class and the session
 * peak. Fed by the link speed test and by finished downloads. Swift twin: `MediaReadSpeedLog`.
 */
public class MediaReadSpeedLog {
    /** Bytes per second of the latest counted read. */
    public var latest: Long? = null
        private set
    /** The fastest counted read since the session (or transport) began. */
    public var peak: Long? = null
        private set
    /** Whether the counted reads came over USB. */
    public var overUsb: Boolean? = null
        private set

    /**
     * Folds one finished read in and returns its bytes per second, or null when the read is too
     * small or short to count. A read over another transport starts the log over.
     */
    @Synchronized
    public fun record(bytes: Long, seconds: Double, overUsb: Boolean): Long? {
        if (bytes < MINIMUM_BYTES || !seconds.isFinite() || seconds < MINIMUM_SECONDS) return null
        val rate = (bytes / seconds).roundToLong()
        if (this.overUsb != overUsb) reset()
        this.overUsb = overUsb
        latest = rate
        peak = maxOf(peak ?: 0L, rate)
        return rate
    }

    /** The session ended: the next link is a different link. */
    @Synchronized
    public fun reset() {
        latest = null; peak = null; overUsb = null
    }

    /** The latest read's link class, null until measured. */
    public val linkClass: MediaLinkClass?
        @Synchronized get() {
            val latest = latest ?: return null
            val overUsb = overUsb ?: return null
            return MediaLinkClass.classify(latest, overUsb)
        }

    /** "40 MB/s · USB 2 · peak 61 MB/s", without the peak while the latest read is the peak. */
    public val readout: String?
        @Synchronized get() {
            val latest = latest ?: return null
            val peak = peak ?: return null
            val linkClass = linkClass ?: return null
            val parts = listOf(MediaTransferRate.label(latest), linkClass.label) +
                (if (peak > latest) listOf("peak ${MediaTransferRate.label(peak)}") else emptyList())
            return parts.joinToString(" · ")
        }

    public companion object {
        /** Reads smaller than this measure request latency, not the link. */
        public const val MINIMUM_BYTES: Long = 4_000_000L
        /** Reads shorter than this measure a buffer, not the link. */
        public const val MINIMUM_SECONDS: Double = 0.25
    }
}

/**
 * Test Link Speed (#464): reads the start of the largest object on the card and times it. The
 * read stops at [readLength] or [TIME_LIMIT], whichever comes first. Swift twin:
 * `MediaLinkSpeedTest`.
 */
public object MediaLinkSpeedTest {
    /** Long enough to settle past request latency, short enough to finish in seconds. */
    public fun sampleBytes(overUsb: Boolean): Long = if (overUsb) 64_000_000L else 16_000_000L
    public val TIME_LIMIT: Duration = 6.seconds

    /** The object to read: the first of the largest ones, when it is big enough to count. */
    public fun sourceIndex(sizes: List<Long>): Int? {
        var best: Int? = null
        sizes.forEachIndexed { index, size -> if (size > (best?.let { sizes[it] } ?: 0L)) best = index }
        return best?.takeIf { sizes[it] >= MediaReadSpeedLog.MINIMUM_BYTES }
    }

    /** What Settings says when a test gives no reading, the same on every app. */
    public const val NEEDS_LISTING: String = "Open Media to list the card, then test."
    public const val NEEDS_LARGER_CLIP: String = "No clip on the card is large enough to test."
    public const val READ_TOO_SHORT: String = "Too little was read to measure. Try again."
    public const val READ_FAILED: String = "The test read failed. Check the link and try again."

    /** How many bytes of an object of [objectBytes] the test reads. */
    public fun readLength(objectBytes: Long, overUsb: Boolean): Long =
        minOf(objectBytes, sampleBytes(overUsb))
}
