package com.opencapture.opencine.appkit

import com.opencapture.opencine.media.MediaAssetID
import com.opencapture.opencine.media.MediaByteSink
import com.opencapture.opencine.media.MediaServiceException
import com.opencapture.opencine.media.MediaServiceFailure
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.file.Files
import java.nio.file.LinkOption
import java.util.UUID
import kotlin.coroutines.CoroutineContext

/** Opaque source grouping, independent of catalog identity; unindexed IO never inserts rows. */
public data class MonitorMediaLibraryIOKey(public val rawValue: String)
public enum class MonitorMediaLibraryIOPurpose {
    THUMBNAIL, DOWNLOAD, PLAYBACK, ORIGINAL_IMAGE, DELETION;

    internal val tracksProgress: Boolean get() = this == DOWNLOAD || this == PLAYBACK
}

/** Captured library, content, root and SDK admission on the presentation owner. */
public class MonitorMediaLibraryIOAuthority internal constructor(
    internal val owner: UUID,
    public val key: MonitorMediaLibraryIOKey,
    public val asset: MediaAssetID?,
    public val directory: MonitorMediaCacheDirectory,
    private val admitted: () -> Boolean,
) {
    public val id: UUID = UUID.randomUUID()
    public val generation: Long = directory.generation
    public val isCurrent: Boolean get() {
        if (directory.generation != generation) return false
        val allowed = admitted()
        return allowed && directory.generation == generation
    }
    public fun requireCurrent() {
        if (!isCurrent) throw MediaServiceException(MediaServiceFailure.RETIRED)
    }
}

/** File reads stay on IO; captured sink admission remains on the supplied presentation owner. */
internal object MonitorMediaLibraryFileCopy {
    suspend fun copy(source: File, expected: Long?, sink: MediaByteSink, ownerContext: CoroutineContext): Long =
        withContext(Dispatchers.IO) {
            val size = source.length()
            if (!Files.isRegularFile(source.toPath(), LinkOption.NOFOLLOW_LINKS) ||
                !MonitorMediaOriginalEligibility.ExactSize.accepts(size, expected))
                throw MonitorMediaCacheException(MonitorMediaCacheFailure.INVALID_RECEIPT)
            var count = 0L
            source.inputStream().use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val length = input.read(buffer)
                    if (length < 0) break
                    if (length > 0) {
                        if (length > size - count) throw MonitorMediaCacheException(MonitorMediaCacheFailure.INVALID_RECEIPT)
                        val chunk = buffer.copyOf(length)
                        withContext(ownerContext) { sink.write(chunk) }
                        count += length
                    }
                }
            }
            if (count != size) throw MonitorMediaCacheException(MonitorMediaCacheFailure.INVALID_RECEIPT)
            count
        }
}
