package com.opencapture.opencine.media

import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Camera-clock capture times as `YYYYMMDDThhmmss`, the form a card listing reports (Swift
 * `MonitorMediaCaptureStamp`). Stamps compare as plain strings.
 */
public object MonitorMediaCaptureStamp {
    /**
     * The first fifteen characters of a capture date when they read `YYYYMMDDThhmmss`; tenths
     * and zone suffixes are dropped. Null for anything else.
     */
    public fun normalized(captureDate: String): String? {
        if (captureDate.length < 15) return null
        val head = captureDate.substring(0, 15)
        if (head[8] != 'T') return null
        val digits = head.substring(0, 8) + head.substring(9)
        return head.takeIf { digits.all { it in '0'..'9' } }
    }

    /** The stamp a clock in [zone] shows at [epochMillis]. */
    public fun stamp(epochMillis: Long, zone: ZoneId): String =
        formatter("yyyyMMdd'T'HHmmss", zone).format(Instant.ofEpochMilli(epochMillis))

    /**
     * The camera-clock capture day `YYYYMMDD` of a capture date; null when its first eight
     * characters are not a calendar day. A shoot day is the camera's, so no zone applies.
     */
    public fun day(captureDate: String): String? {
        if (captureDate.length < 8) return null
        val head = captureDate.substring(0, 8)
        if (!head.all { it in '0'..'9' }) return null
        val month = head.substring(4, 6).toInt()
        val date = head.substring(6, 8).toInt()
        return head.takeIf { month in 1..12 && date in 1..31 }
    }

    /**
     * A DATE choice label for a capture day: `11 DEC`, with the year (`11 DEC 2025`) when it is
     * not [currentYear]. The day string itself when it is not a capture day.
     */
    public fun dayLabel(day: String, currentYear: Int): String {
        val value = day(day) ?: return day
        val year = value.substring(0, 4).toInt()
        val label = "${value.substring(6, 8).toInt()} ${MONTHS[value.substring(4, 6).toInt() - 1]}"
        return if (year == currentYear) label else "$label $year"
    }

    private val MONTHS = listOf("JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC")

    internal fun formatter(pattern: String, zone: ZoneId): DateTimeFormatter =
        DateTimeFormatter.ofPattern(pattern, Locale.US).withZone(zone)
}

/**
 * A tethered review session: the captures made since the operator's session began (Swift
 * `MonitorMediaTetherSession`).
 *
 * No store of its own: membership is the capture date on the card, so after a reconnect (the
 * camera clears its event queue when a session closes) the scope rebuilds from the next
 * listing. Requires a camera clock within a few seconds of the phone's, which the camera apps set
 * when they connect.
 */
public data class MonitorMediaTetherSession(
    /** When the session began on the phone. */
    public val startedEpochMillis: Long,
    /** The clock the session start is read on. */
    public val zone: ZoneId = ZoneId.systemDefault(),
) {
    /** The earliest capture stamp in the session; a projection's `capturedSince`. */
    public val capturedSince: String =
        MonitorMediaCaptureStamp.stamp(startedEpochMillis - CLOCK_GRACE_SECONDS * 1_000L, zone)

    /** Day and time the session began, for example `11 DEC 14:32`. */
    public val name: String =
        MonitorMediaCaptureStamp.formatter("d MMM HH:mm", zone).format(Instant.ofEpochMilli(startedEpochMillis))
            .uppercase(Locale.US)

    /** The scope row: this session's captures, or all media. */
    public val scopeChoices: List<Pair<String, String>>
        get() = listOf(SESSION_SCOPE_ID to "SESSION $name", ALL_SCOPE_ID to "ALL MEDIA")

    public companion object {
        /**
         * Captures this much older than the session start still belong to it, covering the drift
         * the camera apps leave between the phone and camera clocks.
         */
        public const val CLOCK_GRACE_SECONDS: Long = 5
        /** Scope choice for this session's captures. */
        public const val SESSION_SCOPE_ID: String = "session"
        /** Scope choice for everything the source lists. */
        public const val ALL_SCOPE_ID: String = "all"
    }
}

/**
 * Follow Latest: opens each new capture as a listing reports it (Swift
 * `MonitorMediaFollowLatest`).
 *
 * Every listing is learned, on or off, so turning it on never reopens a capture the card already
 * held. An arrival the current filters hide is skipped; a burst frame opens through the burst's
 * cover.
 */
public class MonitorMediaFollowLatest(
    /** Whether arrivals open. */
    public var isOn: Boolean = false,
) {
    /** One listed object and its camera-clock capture stamp (null when unknown). */
    public data class Entry(public val id: MediaAssetID, public val captureStamp: String?)

    private var known: Set<MediaAssetID>? = null

    /**
     * Learns [listing] and returns the item to open: the newest arrival since the previous listing
     * that [result] shows. Null when off, on the first listing, or when nothing shown arrived.
     */
    public fun observe(listing: List<Entry>, result: MonitorMediaProjectionResult): MediaAssetID? {
        val previous = known
        known = listing.mapTo(mutableSetOf()) { it.id }
        if (!isOn || previous == null) return null
        val arrivals = listing.withIndex().filter { it.value.id !in previous }.sortedWith { left, right ->
            val l = left.value.captureStamp
            val r = right.value.captureStamp
            when {
                l != null && r != null && l != r -> r.compareTo(l)
                l != null && r == null -> -1
                l == null && r != null -> 1
                else -> left.index.compareTo(right.index)
            }
        }.map { it.value.id }
        val shown = result.gridIDs.toSet()
        for (id in arrivals) {
            if (id in shown) return id
            val cover = result.groups.firstOrNull { id in it.members }?.representative
            if (cover != null && cover in shown) return cover
        }
        return null
    }
}
