package com.opencapture.opencine.media

import java.nio.channels.ClosedChannelException
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.FileTime
import java.util.concurrent.Executors
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import com.opencapture.opencine.core.MonotonicInstant
import kotlin.test.*
import kotlin.time.Duration.Companion.milliseconds

class ProgressiveMediaCacheTest {
    private val identity = ProgressiveMediaCacheIdentity("C0001.MOV", "volume\u0000object\u0000capture\u0000C0001.MOV")

    @Test fun purgeRetiresWriterBeforeSamePathIsReused() = withCache { _, cache ->
        val old = cache.openEntry("camera", identity, 4)
        old.append(0, byteArrayOf(1, 2))
        cache.purgeEntry("camera", identity)
        val current = cache.openEntry("camera", identity, 4)
        current.append(0, byteArrayOf(3, 4))
        assertEquals(old.partialPath, current.partialPath)
        assertFailsWith<ProgressiveMediaCacheStateException> { old.append(2, byteArrayOf(9, 9)) }
        assertFailsWith<ProgressiveMediaCacheStateException> { old.resume() }
        assertFailsWith<ProgressiveMediaCacheStateException> { old.complete() }
        current.append(2, byteArrayOf(5, 6))
        current.complete()
        assertContentEquals(byteArrayOf(3, 4, 5, 6), Files.readAllBytes(current.finalPath))
        assertSame(current, cache.completedEntryOrNull("camera", identity, 4))
    }

    @Test fun completedClearFencesOldEntryAndPreservesResumableTransfer() = withCache { root, cache ->
        val completed = cache.openEntry("camera", identity, 1)
        completed.append(0, byteArrayOf(1)); completed.complete()
        val partial = cache.openEntry("camera", ProgressiveMediaCacheIdentity("C0002.MOV", "second"), 2)
        partial.append(0, byteArrayOf(2))
        val foreign = root.resolve("operator-note"); Files.write(foreign, byteArrayOf(8))
        val result = cache.clearCompletedEntries()
        assertEquals(1, result.removedCompleteEntryCount)
        assertEquals(1, result.preservedIncompleteEntryCount)
        assertFailsWith<ProgressiveMediaCacheStateException> { completed.resume() }
        assertFailsWith<ProgressiveMediaCacheStateException> { completed.reader().openAt(0) }
        partial.append(1, byteArrayOf(3)); partial.complete()
        assertContentEquals(byteArrayOf(2, 3), Files.readAllBytes(partial.finalPath))
        assertContentEquals(byteArrayOf(8), Files.readAllBytes(foreign))
    }

    @Test fun limitEvictsLeastRecentlyUsedCompletedFilesAndKeepsWhatIsInUse() = withCache { _, cache ->
        val oldest = completed(cache, "A.MOV", 300, usedAt = 1_000)
        val playing = completed(cache, "B.MOV", 300, usedAt = 2_000)
        val exporting = completed(cache, "C.MOV", 300, usedAt = 3_000)
        val newest = completed(cache, "D.MOV", 300, usedAt = 4_000)
        val downloading = cache.openEntry("camera", ProgressiveMediaCacheIdentity("E.MOV", "E.MOV"), 400)
        downloading.append(0, ByteArray(200))
        val exportAddress = cache.libraryRelativeAddress("camera", ProgressiveMediaCacheIdentity("C.MOV", "C.MOV"))
        playing.reader().use { reader ->
            reader.openAt(0)
            // 1400 bytes over a 900-byte limit: the playing, exporting and downloading files stay.
            val result = cache.evictCompletedEntries(900, setOf(exportAddress))
            assertEquals(2, result.removedCompleteEntryCount)
            assertEquals(600L, result.removedCompleteBytes)
            assertEquals(1, result.preservedIncompleteEntryCount)
        }
        assertFalse(Files.exists(oldest.finalPath))
        assertFalse(Files.exists(newest.finalPath))
        assertTrue(Files.exists(playing.finalPath))
        assertTrue(Files.exists(exporting.finalPath))
        assertTrue(Files.exists(downloading.partialPath))
        assertNull(cache.completedEntryOrNull("camera", ProgressiveMediaCacheIdentity("A.MOV", "A.MOV"), 300))
        assertEquals(0, cache.evictCompletedEntries(900).removedCompleteEntryCount)
    }

    @Test fun openingACachedFileCountsAsUsingIt() = withCache { _, cache ->
        val watched = completed(cache, "A.MOV", 300, usedAt = 1_000)
        val untouched = completed(cache, "B.MOV", 300, usedAt = 2_000)
        watched.reader().use { it.openAt(0) }
        cache.evictCompletedEntries(300)
        assertTrue(Files.exists(watched.finalPath))
        assertFalse(Files.exists(untouched.finalPath))
    }

    @Test fun readerCloseWakesWaitAndLeavesTransferWritable() = withCache { _, cache ->
        val entry = cache.openEntry("camera", identity, 3)
        val reader = entry.reader(); assertEquals(3L, reader.openAt(0))
        val executor = Executors.newSingleThreadExecutor()
        try {
            val pending = executor.submit<Int> { reader.read(ByteArray(3), 0, 3) }
            reader.close()
            val failure = assertFailsWith<ExecutionException> { pending.get(2, TimeUnit.SECONDS) }
            assertIs<ClosedChannelException>(failure.cause)
            assertEquals(ProgressiveMediaCacheState.ACTIVE, entry.state)
            entry.append(0, byteArrayOf(1, 2, 3)); entry.complete()
            entry.reader().use { current ->
                assertEquals(2L, current.openAt(1, 2))
                val bytes = ByteArray(3)
                assertEquals(2, current.read(bytes, 0, 3))
                assertContentEquals(byteArrayOf(2, 3, 0), bytes)
                assertEquals(-1, current.read(bytes, 0, 3))
            }
        } finally {
            reader.close()
            executor.shutdownNow()
            assertTrue(executor.awaitTermination(2, TimeUnit.SECONDS))
        }
    }

    @Test fun aFillingEntryReadsItsDownloadSpeedAndOnlyWhileItFills() {
        val root = Files.createTempDirectory("opencine-progressive-")
        var now = 0
        try {
            val cache = ProgressiveMediaCache(root) { MonotonicInstant(now.milliseconds) }
            val entry = cache.openEntry("camera", identity, 2_000_000)
            assertEquals(MediaTransferRate.Measuring, entry.transferRate())
            // 1 MB over one second, 100 KB every 100 ms.
            repeat(10) { entry.append(it * 100_000L, ByteArray(100_000)); now += 100 }
            assertEquals("1.0 MB/s", entry.transferRate()?.label)
            now += 3000
            assertEquals("Stalled", entry.transferRate()?.label)
            entry.cancel()
            assertNull(entry.transferRate())
            // A resumed transfer counts only the bytes it brings, not the offset it resumed at.
            entry.resume()
            repeat(10) { entry.append(1_000_000L + it * 50_000L, ByteArray(50_000)); now += 100 }
            assertEquals("500 KB/s", entry.transferRate()?.label)
        } finally { Files.walk(root).use { it.sorted(Comparator.reverseOrder()).forEach(Files::deleteIfExists) } }
    }

    private fun completed(cache: ProgressiveMediaCache, name: String, size: Int, usedAt: Long): ProgressiveMediaCacheEntry {
        val entry = cache.openEntry("camera", ProgressiveMediaCacheIdentity(name, name), size.toLong())
        entry.append(0, ByteArray(size)); entry.complete()
        Files.setLastModifiedTime(entry.finalPath, FileTime.fromMillis(usedAt))
        return entry
    }

    private fun withCache(block: (Path, ProgressiveMediaCache) -> Unit) {
        val root = Files.createTempDirectory("opencine-progressive-")
        try { block(root, ProgressiveMediaCache(root)) }
        finally { Files.walk(root).use { it.sorted(Comparator.reverseOrder()).forEach(Files::deleteIfExists) } }
    }
}
