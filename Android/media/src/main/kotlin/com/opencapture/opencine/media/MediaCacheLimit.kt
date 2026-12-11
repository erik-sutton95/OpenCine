package com.opencapture.opencine.media

/**
 * The operator's cap on the phone's camera-media cache: streamed ranges, downloaded clips and
 * photos, and thumbnails. Without one, a multi-day shoot can fill the phone, and then downloads,
 * gyro logs and diagnostics start failing. Decimal gigabytes, as phone storage is sold.
 * Swift `MediaCacheLimit`.
 */
public class MediaCacheLimit private constructor(public val gigabytes: Int) {
    public val bytes: Long get() = gigabytes * 1_000_000_000L
    public val label: String get() = "$gigabytes GB"

    override fun equals(other: Any?): Boolean = other is MediaCacheLimit && other.gigabytes == gigabytes
    override fun hashCode(): Int = gigabytes
    override fun toString(): String = label

    public companion object {
        /** The offered limits, smallest first. */
        public val choices: List<MediaCacheLimit> = listOf(20, 30, 40, 50).map(::MediaCacheLimit)

        /** The limit before the operator picks one. */
        public val standard: MediaCacheLimit = choices[2]

        /**
         * A stored choice read back. A missing or unknown value is the default, so an old or
         * damaged preference never shrinks the cache below what the operator chose.
         */
        public fun fromStored(gigabytes: Int?): MediaCacheLimit = choices.firstOrNull { it.gigabytes == gigabytes } ?: standard

        /** What Settings says after Clear Cache: the space it freed on this phone. */
        public fun clearedSummary(freedBytes: Long): String =
            if (freedBytes <= 0L) "Nothing to remove." else "Removed ${ByteCountLabel.label(freedBytes)} of offline media."
    }
}

/** One cached file as the eviction policy sees it. Swift `MediaCacheEvictionEntry`. */
public data class MediaCacheEvictionEntry<Key>(
    public val key: Key,
    public val bytes: Long,
    /** When the file was last written or opened, in milliseconds since 1970. Oldest goes first. */
    public val lastUsedMillis: Long,
    /** In use (playing, exporting or still downloading): counted, never evicted. */
    public val isProtected: Boolean = false,
)

/** Oldest-first eviction under a [MediaCacheLimit]. Swift `MediaCacheEviction`. */
public object MediaCacheEviction {
    /**
     * The files to remove, least recently used first, until the cache fits [limitBytes]. Protected
     * files count toward the total but are never chosen, so protected files alone may keep the
     * cache over the limit until they are released. Equal ages leave in the given order.
     */
    public fun <Key> victims(entries: List<MediaCacheEvictionEntry<Key>>, limitBytes: Long): List<Key> {
        var total = entries.fold(0L) { sum, entry ->
            if (entry.bytes > Long.MAX_VALUE - sum) Long.MAX_VALUE else sum + entry.bytes
        }
        if (total <= limitBytes) return emptyList()
        val chosen = mutableListOf<Key>()
        // sortedBy is stable, so equal ages keep the given order.
        for (entry in entries.filterNot { it.isProtected }.sortedBy { it.lastUsedMillis }) {
            if (total <= limitBytes) break
            chosen += entry.key
            total -= minOf(total, entry.bytes)
        }
        return chosen
    }
}
