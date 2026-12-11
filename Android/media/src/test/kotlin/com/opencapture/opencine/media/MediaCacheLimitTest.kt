package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Twin of Swift `MediaCacheLimitTests`: the same cases on both platforms. */
class MediaCacheLimitTest {
    @Test fun offersTwentyToFiftyGigabytesWithFortyAsTheDefault() {
        assertEquals(listOf(20, 30, 40, 50), MediaCacheLimit.choices.map { it.gigabytes })
        assertEquals(40, MediaCacheLimit.standard.gigabytes)
        assertEquals(40_000_000_000L, MediaCacheLimit.standard.bytes)
        assertEquals("40 GB", MediaCacheLimit.standard.label)
    }

    @Test fun aStoredValueReadsBackAsAnOfferedChoiceOrTheDefault() {
        assertEquals(20, MediaCacheLimit.fromStored(20).gigabytes)
        assertEquals(50, MediaCacheLimit.fromStored(50).gigabytes)
        assertEquals(MediaCacheLimit.standard, MediaCacheLimit.fromStored(null))
        assertEquals(MediaCacheLimit.standard, MediaCacheLimit.fromStored(0))
        assertEquals(MediaCacheLimit.standard, MediaCacheLimit.fromStored(35))
    }

    @Test fun underTheLimitNothingIsEvicted() {
        assertTrue(MediaCacheEviction.victims(listOf(entry("a", 400, 1), entry("b", 600, 2)), 1_000).isEmpty())
    }

    @Test fun evictsTheLeastRecentlyUsedFilesUntilTheCacheFits() {
        val entries = listOf(entry("newest", 500, 30), entry("oldest", 300, 10), entry("middle", 400, 20))
        // 1200 bytes over a 600-byte limit: the two oldest go, the newest stays.
        assertEquals(listOf("oldest", "middle"), MediaCacheEviction.victims(entries, 600))
        assertEquals(listOf("oldest"), MediaCacheEviction.victims(entries, 900))
    }

    @Test fun protectedFilesCountButAreNeverEvicted() {
        val entries = listOf(entry("playing", 800, 1, protected = true), entry("old", 300, 2), entry("recent", 300, 3))
        assertEquals(listOf("old"), MediaCacheEviction.victims(entries, 1_100))
        // Protected files alone over the limit: everything else goes, they stay.
        assertEquals(listOf("old", "recent"), MediaCacheEviction.victims(entries, 500))
    }

    @Test fun equalAgesLeaveInTheGivenOrder() {
        val entries = listOf(entry("first", 100, 5), entry("second", 100, 5), entry("third", 100, 5))
        assertEquals(listOf("first", "second"), MediaCacheEviction.victims(entries, 100))
    }

    @Test fun clearedSummaryStatesTheSpaceFreed() {
        assertEquals("Removed 1.23 GB of offline media.", MediaCacheLimit.clearedSummary(1_234_000_000))
        assertEquals("Nothing to remove.", MediaCacheLimit.clearedSummary(0))
    }

    private fun entry(key: String, bytes: Long, millis: Long, protected: Boolean = false) =
        MediaCacheEvictionEntry(key, bytes, millis, protected)
}
