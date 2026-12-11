package com.opencapture.opencine.media

import com.opencapture.opencine.core.MonotonicInstant
import java.io.IOException
import java.io.InterruptedIOException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.LinkOption
import java.nio.file.NoSuchFileException
import java.nio.file.Path
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption
import java.nio.file.attribute.BasicFileAttributes
import java.nio.file.attribute.FileTime
import java.security.MessageDigest
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** Lifecycle of one progressive media-cache entry. */
enum class ProgressiveMediaCacheState {
    /** The temporary file can accept more sequential chunks. */
    ACTIVE,

    /** The expected byte count was received and the final file was published atomically. */
    COMPLETE,

    /** The transfer failed; buffered bytes remain available for a later resume. */
    FAILED,

    /** The transfer was cancelled; buffered bytes remain available for a later resume. */
    CANCELLED,
}

/** Source-owned stable identity. The cache treats contentKey as opaque bytes for path hashing. */
public data class ProgressiveMediaCacheIdentity(
    public val filename: String,
    public val contentKey: String,
)

/** Base class for deterministic media-cache validation errors. */
sealed class ProgressiveMediaCacheException(message: String, cause: Throwable? = null) :
    IOException(message, cause)

/** The camera filename was not a safe single path component. */
class UnsafeProgressiveMediaCacheFilenameException(filename: String) :
    ProgressiveMediaCacheException("Unsafe camera media filename: $filename")

/** A chunk did not begin at the current resumable offset. */
class ProgressiveMediaCacheOffsetException(
    /** Offset at which the next chunk must begin. */
    val expectedOffset: Long,
    /** Offset supplied by the transfer callback. */
    val actualOffset: Long,
) : ProgressiveMediaCacheException("Expected media chunk at $expectedOffset, received $actualOffset.")

/** A temporary or final file did not match its authoritative expected length. */
class ProgressiveMediaCacheLengthException(
    /** Authoritative object length reported by the camera. */
    val expectedLength: Long,
    /** Length found or proposed locally. */
    val actualLength: Long,
) : ProgressiveMediaCacheException("Expected media length $expectedLength, found $actualLength.")

/** A write or resume was attempted from an incompatible terminal state. */
class ProgressiveMediaCacheStateException(
    /** State that rejected the operation. */
    val cacheState: ProgressiveMediaCacheState,
) : ProgressiveMediaCacheException("Media cache entry is not writable in state $cacheState.")

/**
 * Aggregate storage occupied by app-owned progressive media artifacts.
 *
 * Incomplete entries are `.part` files and remain separate from complete
 * `.media` files so Settings can clear safe-to-remove files without
 * interrupting resumable transfers.
 */
public data class ProgressiveMediaCacheUsage(
    /** Number of fully published cache files. */
    public val completeEntryCount: Int,
    /** Bytes occupied by fully published cache files. */
    public val completeBytes: Long,
    /** Number of incomplete or resumable cache files. */
    public val incompleteEntryCount: Int,
    /** Bytes occupied by incomplete or resumable cache files. */
    public val incompleteBytes: Long,
) {
    /** Total bytes occupied by all recognized progressive cache artifacts. */
    public val totalBytes: Long
        get() = completeBytes.saturatingAdd(incompleteBytes)
}

/**
 * Result of removing completed progressive-media cache entries.
 *
 * Incomplete entries are intentionally never deleted by this operation: their
 * transfer owner can resume them safely after Settings is closed.
 */
public data class ProgressiveMediaCacheClearResult(
    /** Number of completed cache entries removed. */
    public val removedCompleteEntryCount: Int,
    /** Bytes reclaimed from completed cache entries. */
    public val removedCompleteBytes: Long,
    /** Number of incomplete entries intentionally retained. */
    public val preservedIncompleteEntryCount: Int,
    /** Bytes intentionally retained for incomplete entries. */
    public val preservedIncompleteBytes: Long,
)

/**
 * Persistent progressive-media cache rooted at an app-owned directory.
 *
 * Camera identities are SHA-256 bucketed so raw serials never become paths.
 * Camera filenames must already be safe basenames; they are rejected rather
 * than rewritten so the cache key stays stable across reconnects. Android
 * integration should pass a directory below `Context.noBackupFilesDir`.
 *
 * @property rootDirectory App-owned directory dedicated to camera media.
 * @param clock the instant each entry's download speed is measured on; tests pass a manual one.
 */
class ProgressiveMediaCache @JvmOverloads constructor(
    rootDirectory: Path,
    private val clock: () -> MonotonicInstant = { MonotonicInstant.now() },
) {
    /** Normalized absolute root containing every cache bucket. */
    val rootDirectory: Path = rootDirectory.toAbsolutePath().normalize()

    private val entries = mutableMapOf<CacheKey, ProgressiveMediaCacheEntry>()

    init {
        Files.createDirectories(this.rootDirectory)
        requireSafeDirectory(this.rootDirectory)
    }

    /**
     * Returns the aggregate size of recognized, app-owned progressive cache
     * files below [rootDirectory]. Share-provider artifacts, camera media, and
     * any unrecognized files are outside this accounting boundary.
     */
    @Synchronized
    public fun cacheUsage(): ProgressiveMediaCacheUsage {
        val artifacts = scanArtifacts()
        return usageFor(artifacts)
    }

    /**
     * Removes only complete `.media` artifacts from the progressive cache.
     *
     * `.part` files are intentionally preserved so active, failed, and
     * cancelled transfers keep their resumable bytes. The scan accepts only
     * hash-named regular files below hash-named direct children of
     * [rootDirectory], never follows symbolic links, and never visits the
     * provider share cache.
     */
    @Synchronized
    public fun clearCompletedEntries(): ProgressiveMediaCacheClearResult {
        val artifacts = scanArtifacts()
        val before = usageFor(artifacts)
        val deletedPaths = mutableSetOf<Path>()
        var removedEntries = 0
        var removedBytes = 0L

        artifacts
            .asSequence()
            .filter { it.kind == CacheArtifactKind.COMPLETE }
            .forEach { artifact ->
                if (Files.deleteIfExists(artifact.path)) {
                    deletedPaths.add(artifact.path)
                    removedEntries += 1
                    removedBytes = removedBytes.saturatingAdd(artifact.bytes)
                }
            }

        if (deletedPaths.isNotEmpty()) {
            entries
                .filterValues { entry -> entry.finalPath in deletedPaths }
                .keys
                .toList()
                .forEach { key -> entries.remove(key)?.retire() }
        }

        return ProgressiveMediaCacheClearResult(
            removedCompleteEntryCount = removedEntries,
            removedCompleteBytes = removedBytes,
            preservedIncompleteEntryCount = before.incompleteEntryCount,
            preservedIncompleteBytes = before.incompleteBytes,
        )
    }

    /**
     * Keeps the cache within the operator's limit ([MediaCacheLimit]): removes complete `.media`
     * artifacts, least recently used first, until every recognized artifact fits [limitBytes].
     *
     * Nothing in use is touched: `.part` files (downloads in flight), files a reader has open
     * (playback), and [protectedAddresses] ([libraryRelativeAddress] values the app is exporting
     * or sharing) count toward the total but are never removed. Opening a reader marks a file as
     * used, so a clip watched today outlives one cached last week.
     */
    @Synchronized
    public fun evictCompletedEntries(
        limitBytes: Long,
        protectedAddresses: Set<String> = emptySet(),
    ): ProgressiveMediaCacheClearResult {
        val artifacts = scanArtifacts()
        val before = usageFor(artifacts)
        val inUse = entries.values.filter { it.isBeingRead }.map { it.finalPath }.toSet()
        val candidates = artifacts.map { artifact ->
            val address = rootDirectory.relativize(artifact.path).joinToString("/")
            MediaCacheEvictionEntry(
                artifact, artifact.bytes, artifact.lastUsedMillis,
                isProtected = artifact.kind != CacheArtifactKind.COMPLETE || artifact.path in inUse ||
                    address in protectedAddresses,
            )
        }
        val deletedPaths = mutableSetOf<Path>()
        var removedBytes = 0L
        MediaCacheEviction.victims(candidates, limitBytes).forEach { artifact ->
            val deleted = try { Files.deleteIfExists(artifact.path) } catch (_: IOException) { false }
            if (deleted) {
                deletedPaths.add(artifact.path)
                removedBytes = removedBytes.saturatingAdd(artifact.bytes)
            }
        }
        if (deletedPaths.isNotEmpty()) {
            entries.filterValues { entry -> entry.finalPath in deletedPaths }.keys.toList()
                .forEach { key -> entries.remove(key)?.retire() }
        }
        return ProgressiveMediaCacheClearResult(
            removedCompleteEntryCount = deletedPaths.size,
            removedCompleteBytes = removedBytes,
            preservedIncompleteEntryCount = before.incompleteEntryCount,
            preservedIncompleteBytes = before.incompleteBytes,
        )
    }

    /** Pure canonical address lookup. Does not create a bucket, writer or partial file. */
    fun libraryRelativeAddress(cameraID: String, identity: ProgressiveMediaCacheIdentity): String {
        require(cameraID.isNotBlank())
        validateFilename(identity.filename)
        return "${sha256Hex(cameraID)}/${sha256Hex(identity.contentKey)}.media"
    }

    /**
     * Opens or creates the stable cache entry for one uniquely identified
     * camera object.
     *
     * An existing `.part` file is resumed at its current length. An existing
     * final file is accepted only when its length exactly matches
     * [expectedLength]. Repeated calls in one process return the same entry so
     * readers and the transfer writer share wake-up state.
     */
    @Synchronized
    fun openEntry(
        cameraID: String,
        identity: ProgressiveMediaCacheIdentity,
        expectedLength: Long,
    ): ProgressiveMediaCacheEntry {
        require(cameraID.isNotBlank()) { "cameraID must not be blank." }
        require(expectedLength >= 0) { "expectedLength must not be negative." }
        validateFilename(identity.filename)

        val bucket = bucketPath(cameraID)
        Files.createDirectories(bucket)
        check(!Files.isSymbolicLink(bucket)) { "Media cache bucket must not be a symbolic link." }

        val artifactName = sha256Hex(identity.contentKey)
        val finalPath = containedPath(bucket, "$artifactName.media")
        val partialPath = containedPath(bucket, "$artifactName.part")
        val key = CacheKey(bucket.fileName.toString(), artifactName)
        entries[key]?.let { existing ->
            if (existing.expectedLength != expectedLength) {
                throw ProgressiveMediaCacheLengthException(expectedLength, existing.expectedLength)
            }
            return existing
        }

        val entry = createEntry(partialPath, finalPath, expectedLength)
        entries[key] = entry
        return entry
    }

    /**
     * Returns an already-published entry for [identity], or `null` when its
     * final artifact is unavailable or no longer validates against
     * [expectedLength].
     *
     * This is deliberately a lookup, not an open: callers such as the local
     * media library and batch share must never create an empty `.part` file
     * merely by inspecting availability. The method consults one
     * identity-derived path only; it never scans an app directory for media.
     */
    @Synchronized
    fun completedEntryOrNull(
        cameraID: String,
        identity: ProgressiveMediaCacheIdentity,
        expectedLength: Long,
    ): ProgressiveMediaCacheEntry? {
        require(cameraID.isNotBlank()) { "cameraID must not be blank." }
        require(expectedLength >= 0) { "expectedLength must not be negative." }
        validateFilename(identity.filename)

        val bucket = bucketPath(cameraID)
        if (
            !Files.isDirectory(bucket, LinkOption.NOFOLLOW_LINKS) ||
                Files.isSymbolicLink(bucket)
        ) {
            return null
        }

        val artifactName = sha256Hex(identity.contentKey)
        val finalPath = containedPath(bucket, "$artifactName.media")
        val partialPath = containedPath(bucket, "$artifactName.part")
        val key = CacheKey(bucket.fileName.toString(), artifactName)
        entries[key]?.let { existing ->
            if (
                existing.expectedLength != expectedLength ||
                    existing.state != ProgressiveMediaCacheState.COMPLETE ||
                    existing.downloadedBytes != expectedLength
            ) {
                return null
            }
            if (hasExactFinalLength(finalPath, expectedLength)) {
                return existing
            }
            // Only evict a stale completed entry. An active entry remains in
            // the map so its transfer owner can continue resuming it.
            entries.remove(key)
            return null
        }

        if (!hasExactFinalLength(finalPath, expectedLength)) return null

        return ProgressiveMediaCacheEntry.completed(partialPath, finalPath, expectedLength).also { entry ->
            entries[key] = entry
        }
    }

    /**
     * Full purge for one deliberately deleted camera object: the final
     * `.media` artifact AND its resumable `.part` go together (iOS
     * `MediaLibrary.purgeClip` semantics — nothing a later scan or resume
     * could resurrect the item from). The in-process entry is dropped so an
     * open reader cannot republish the identity.
     */
    @Synchronized
    fun purgeEntry(cameraID: String, identity: ProgressiveMediaCacheIdentity) {
        require(cameraID.isNotBlank()) { "cameraID must not be blank." }
        validateFilename(identity.filename)

        val bucket = bucketPath(cameraID)
        if (
            !Files.isDirectory(bucket, LinkOption.NOFOLLOW_LINKS) ||
                Files.isSymbolicLink(bucket)
        ) {
            return
        }
        val artifactName = sha256Hex(identity.contentKey)
        entries.remove(CacheKey(bucket.fileName.toString(), artifactName))?.retire()
        try {
            Files.deleteIfExists(containedPath(bucket, "$artifactName.media"))
        } catch (_: IOException) {
        }
        try {
            Files.deleteIfExists(containedPath(bucket, "$artifactName.part"))
        } catch (_: IOException) {
        }
    }

    private fun createEntry(
        partialPath: Path,
        finalPath: Path,
        expectedLength: Long,
    ): ProgressiveMediaCacheEntry {
        if (Files.exists(finalPath, LinkOption.NOFOLLOW_LINKS)) {
            requireRegularFile(finalPath)
            val finalLength = Files.size(finalPath)
            if (finalLength != expectedLength) {
                throw ProgressiveMediaCacheLengthException(expectedLength, finalLength)
            }
            Files.deleteIfExists(partialPath)
            return ProgressiveMediaCacheEntry.completed(partialPath, finalPath, expectedLength)
        }

        if (Files.exists(partialPath, LinkOption.NOFOLLOW_LINKS)) {
            requireRegularFile(partialPath)
        } else {
            Files.createFile(partialPath)
        }
        val partialLength = Files.size(partialPath)
        if (partialLength > expectedLength) {
            throw ProgressiveMediaCacheLengthException(expectedLength, partialLength)
        }
        return ProgressiveMediaCacheEntry.active(partialPath, finalPath, expectedLength, partialLength, clock)
    }

    private fun requireRegularFile(path: Path) {
        if (!Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS)) {
            throw InvalidProgressiveMediaCacheFileException(path.fileName.toString())
        }
    }

    private fun hasExactFinalLength(path: Path, expectedLength: Long): Boolean =
        try {
            Files.isRegularFile(path, LinkOption.NOFOLLOW_LINKS) &&
                Files.size(path) == expectedLength
        } catch (_: IOException) {
            false
        }

    private fun bucketPath(cameraID: String): Path =
        rootDirectory.resolve(sha256Hex(cameraID)).normalize().also { path ->
            check(path.parent == rootDirectory) { "Camera bucket escaped the media cache root." }
        }

    private fun containedPath(bucket: Path, basename: String): Path =
        bucket.resolve(basename).normalize().also { path ->
            if (!path.startsWith(rootDirectory) || path.parent != bucket) {
                throw UnsafeProgressiveMediaCacheFilenameException(basename)
            }
        }

    private fun validateFilename(filename: String) {
        if (
            filename.isBlank() ||
                filename == "." ||
                filename == ".." ||
                filename.indexOf('\u0000') >= 0 ||
                filename.contains('/') ||
                filename.contains('\\')
        ) {
            throw UnsafeProgressiveMediaCacheFilenameException(filename)
        }
    }

    private fun sha256Hex(value: String): String {
        val hex = "0123456789abcdef"
        val digest = MessageDigest.getInstance("SHA-256").digest(value.toByteArray(Charsets.UTF_8))
        return buildString(digest.size * 2) {
            digest.forEach { byte ->
                val unsigned = byte.toInt() and 0xFF
                append(hex[unsigned ushr 4])
                append(hex[unsigned and 0x0F])
            }
        }
    }

    private fun scanArtifacts(): List<CacheArtifact> {
        requireSafeDirectory(rootDirectory)
        val artifacts = mutableListOf<CacheArtifact>()
        Files.newDirectoryStream(rootDirectory).use { buckets ->
            buckets.forEach bucket@ { bucket ->
                if (!isCacheBucket(bucket) || !isSafeDirectory(bucket)) return@bucket
                Files.newDirectoryStream(bucket).use { entries ->
                    entries.forEach entry@ { path ->
                        val kind = artifactKind(path.fileName.toString()) ?: return@entry
                        val attributes = noFollowAttributesOrNull(path) ?: return@entry
                        if (!attributes.isRegularFile) return@entry
                        // Written last, or opened last (a reader touches it): access times are unreliable.
                        artifacts += CacheArtifact(path, kind, attributes.size(), attributes.lastModifiedTime().toMillis())
                    }
                }
            }
        }
        return artifacts
    }

    private fun usageFor(artifacts: List<CacheArtifact>): ProgressiveMediaCacheUsage {
        val complete = artifacts.filter { it.kind == CacheArtifactKind.COMPLETE }
        val incomplete = artifacts.filter { it.kind == CacheArtifactKind.INCOMPLETE }
        return ProgressiveMediaCacheUsage(
            completeEntryCount = complete.size,
            completeBytes = complete.fold(0L) { total, artifact -> total.saturatingAdd(artifact.bytes) },
            incompleteEntryCount = incomplete.size,
            incompleteBytes = incomplete.fold(0L) { total, artifact -> total.saturatingAdd(artifact.bytes) },
        )
    }

    private fun requireSafeDirectory(path: Path) {
        check(isSafeDirectory(path)) { "Media cache directory is not a regular directory." }
    }

    private fun isSafeDirectory(path: Path): Boolean =
        noFollowAttributesOrNull(path)?.isDirectory == true

    private fun noFollowAttributesOrNull(path: Path): BasicFileAttributes? =
        try {
            Files.readAttributes(path, BasicFileAttributes::class.java, LinkOption.NOFOLLOW_LINKS)
        } catch (_: NoSuchFileException) {
            null
        }

    private fun isCacheBucket(path: Path): Boolean =
        path.parent == rootDirectory && CACHE_BUCKET_NAME.matches(path.fileName.toString())

    private fun artifactKind(filename: String): CacheArtifactKind? =
        when {
            COMPLETE_ARTIFACT_NAME.matches(filename) -> CacheArtifactKind.COMPLETE
            INCOMPLETE_ARTIFACT_NAME.matches(filename) -> CacheArtifactKind.INCOMPLETE
            else -> null
        }

    private data class CacheArtifact(
        val path: Path,
        val kind: CacheArtifactKind,
        val bytes: Long,
        val lastUsedMillis: Long,
    )

    private enum class CacheArtifactKind {
        COMPLETE,
        INCOMPLETE,
    }

    private companion object {
        val CACHE_BUCKET_NAME = Regex("[0-9a-f]{64}")
        val COMPLETE_ARTIFACT_NAME = Regex("[0-9a-f]{64}\\.media")
        val INCOMPLETE_ARTIFACT_NAME = Regex("[0-9a-f]{64}\\.part")
    }

    private data class CacheKey(val bucket: String, val filename: String)
}

private fun Long.saturatingAdd(other: Long): Long =
    if (other > Long.MAX_VALUE - this) Long.MAX_VALUE else this + other

/**
 * One resumable progressive file shared by a sequential writer and one or
 * more growing-file readers.
 *
 * Mutations are serialized, offsets are validated before writing, and every
 * state or byte-count change wakes blocked readers.
 */
class ProgressiveMediaCacheEntry private constructor(
    /** Stable temporary path used while bytes are arriving. */
    val partialPath: Path,
    /** Stable final path published only after full-length validation. */
    val finalPath: Path,
    /** Authoritative total object size in bytes. */
    val expectedLength: Long,
    initialLength: Long,
    initialState: ProgressiveMediaCacheState,
    private val clock: () -> MonotonicInstant = { MonotonicInstant.now() },
) {
    private val lock = ReentrantLock()
    /** Measures the transfer that is filling this entry; restarted at each (re)activation. */
    private var rate = MediaTransferRateEstimator(clock(), initialLength)
    private val changed = lock.newCondition()
    private var currentLength = initialLength
    private var currentState = initialState
    private var currentFailure: IOException? = null
    private var retired = false
    private var openReaders = 0

    /** A reader has this entry open (playback): the cache limit never evicts it. */
    internal val isBeingRead: Boolean
        get() = lock.withLock { openReaders > 0 }

    /** Current number of bytes available locally. */
    val downloadedBytes: Long
        get() = lock.withLock { currentLength }

    /** Current transfer lifecycle. */
    val state: ProgressiveMediaCacheState
        get() = lock.withLock { currentState }

    /** Fraction in `0...1`, including `1` for a completed empty object. */
    val progress: Double
        get() =
            lock.withLock {
                if (expectedLength == 0L) {
                    if (currentState == ProgressiveMediaCacheState.COMPLETE) 1.0 else 0.0
                } else {
                    currentLength.toDouble() / expectedLength.toDouble()
                }
            }

    /**
     * The running transfer's download speed (OpenCine's one rate estimator), or null when no
     * transfer is filling this entry. Read it beside [progress]; a quiet transfer reads Stalled.
     */
    fun transferRate(): MediaTransferRate? =
        lock.withLock {
            if (retired || currentState != ProgressiveMediaCacheState.ACTIVE) null else rate.rate(clock())
        }

    /**
     * Appends one transfer chunk at [offset].
     *
     * The offset must equal [downloadedBytes], and the write may not extend
     * beyond [expectedLength].
     */
    fun append(offset: Long, bytes: ByteArray) {
        lock.withLock {
            ensureActive()
            if (offset != currentLength) {
                throw ProgressiveMediaCacheOffsetException(currentLength, offset)
            }
            val diskLength = Files.size(partialPath)
            if (diskLength != currentLength) {
                throw ProgressiveMediaCacheLengthException(currentLength, diskLength)
            }
            val byteCount = bytes.size.toLong()
            if (byteCount > expectedLength - currentLength) {
                val reportedLength =
                    if (byteCount > Long.MAX_VALUE - currentLength) {
                        Long.MAX_VALUE
                    } else {
                        currentLength + byteCount
                    }
                throw ProgressiveMediaCacheLengthException(expectedLength, reportedLength)
            }
            if (bytes.isEmpty()) return
            val proposedLength = currentLength + byteCount

            FileChannel.open(partialPath, StandardOpenOption.WRITE).use { channel ->
                channel.position(offset)
                val buffer = ByteBuffer.wrap(bytes)
                while (buffer.hasRemaining()) {
                    channel.write(buffer)
                }
            }
            currentLength = proposedLength
            rate.record(currentLength, clock())
            changed.signalAll()
        }
    }

    /**
     * Validates the full byte count and atomically publishes the final file.
     *
     * The temporary and final paths share one directory, making
     * [StandardCopyOption.ATOMIC_MOVE] a same-filesystem operation.
     */
    fun complete() {
        lock.withLock {
            ensureActive()
            val diskLength = Files.size(partialPath)
            if (diskLength != currentLength) {
                throw ProgressiveMediaCacheLengthException(currentLength, diskLength)
            }
            if (currentLength != expectedLength) {
                throw ProgressiveMediaCacheLengthException(expectedLength, currentLength)
            }
            Files.move(
                partialPath,
                finalPath,
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
            currentState = ProgressiveMediaCacheState.COMPLETE
            changed.signalAll()
        }
    }

    /** Marks the transfer failed while preserving partial bytes for resume. */
    fun fail(error: IOException) {
        lock.withLock {
            if (currentState != ProgressiveMediaCacheState.ACTIVE) return
            currentFailure = error
            currentState = ProgressiveMediaCacheState.FAILED
            changed.signalAll()
        }
    }

    /** Marks the transfer cancelled while preserving partial bytes for resume. */
    fun cancel() {
        lock.withLock {
            if (currentState != ProgressiveMediaCacheState.ACTIVE) return
            currentState = ProgressiveMediaCacheState.CANCELLED
            changed.signalAll()
        }
    }

    /** Reactivates a failed or cancelled entry at its existing byte offset. */
    fun resume() {
        lock.withLock {
            if (retired) throw ProgressiveMediaCacheStateException(currentState)
            when (currentState) {
                ProgressiveMediaCacheState.ACTIVE -> return
                ProgressiveMediaCacheState.COMPLETE -> throw ProgressiveMediaCacheStateException(currentState)
                ProgressiveMediaCacheState.FAILED,
                ProgressiveMediaCacheState.CANCELLED,
                -> {
                    val diskLength = Files.size(partialPath)
                    if (diskLength != currentLength) {
                        throw ProgressiveMediaCacheLengthException(currentLength, diskLength)
                    }
                    currentFailure = null
                    currentState = ProgressiveMediaCacheState.ACTIVE
                    // The resumed offset is already here: only new bytes count as speed.
                    rate = MediaTransferRateEstimator(clock(), currentLength)
                    changed.signalAll()
                }
            }
        }
    }

    /** Creates an independently closeable reader without taking ownership of the transfer. */
    public fun reader(): ProgressiveMediaCacheReader = ProgressiveMediaCacheReader(this)

    internal fun retire() {
        lock.withLock {
            retired = true
            currentState = ProgressiveMediaCacheState.CANCELLED
            changed.signalAll()
        }
    }

    internal fun openReadableChannel(): FileChannel =
        lock.withLock {
            if (retired) throw ProgressiveMediaCacheStateException(currentState)
            val complete = currentState == ProgressiveMediaCacheState.COMPLETE
            val channel = FileChannel.open(if (complete) finalPath else partialPath, StandardOpenOption.READ)
            openReaders += 1
            // Opening counts as using the file, so the cache limit evicts it last.
            if (complete) {
                try { Files.setLastModifiedTime(finalPath, FileTime.fromMillis(System.currentTimeMillis())) }
                catch (_: IOException) {}
            }
            channel
        }

    internal fun readerClosed() {
        lock.withLock { if (openReaders > 0) openReaders -= 1 }
    }

    internal fun awaitReadable(position: Long, isClosed: () -> Boolean): CacheReadSnapshot {
        lock.withLock {
            try {
                while (
                    currentState == ProgressiveMediaCacheState.ACTIVE &&
                        currentLength <= position &&
                        !isClosed()
                ) {
                    changed.await()
                }
            } catch (error: InterruptedException) {
                Thread.currentThread().interrupt()
                throw InterruptedIOException("Interrupted while waiting for media cache growth.")
                    .apply { initCause(error) }
            }
            return CacheReadSnapshot(currentLength, currentState, currentFailure)
        }
    }

    internal fun signalReaders() {
        lock.withLock { changed.signalAll() }
    }

    private fun ensureActive() {
        if (retired || currentState != ProgressiveMediaCacheState.ACTIVE) {
            throw ProgressiveMediaCacheStateException(currentState)
        }
    }

    internal companion object {
        fun active(
            partialPath: Path,
            finalPath: Path,
            expectedLength: Long,
            initialLength: Long,
            clock: () -> MonotonicInstant = { MonotonicInstant.now() },
        ): ProgressiveMediaCacheEntry =
            ProgressiveMediaCacheEntry(
                partialPath,
                finalPath,
                expectedLength,
                initialLength,
                ProgressiveMediaCacheState.ACTIVE,
                clock,
            )

        fun completed(
            partialPath: Path,
            finalPath: Path,
            expectedLength: Long,
        ): ProgressiveMediaCacheEntry =
            ProgressiveMediaCacheEntry(
                partialPath,
                finalPath,
                expectedLength,
                expectedLength,
                ProgressiveMediaCacheState.COMPLETE,
            )
    }
}

internal data class CacheReadSnapshot(
    val availableLength: Long,
    val state: ProgressiveMediaCacheState,
    val failure: IOException?,
)

private class InvalidProgressiveMediaCacheFileException(filename: String) :
    ProgressiveMediaCacheException("Media cache path is not a regular file: $filename")
