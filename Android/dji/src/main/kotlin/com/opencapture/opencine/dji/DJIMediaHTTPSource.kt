package com.opencapture.opencine.dji

import com.opencapture.opencine.media.*
import com.opencapture.opencine.vocabulary.MediaFile
import com.opencapture.opencine.vocabulary.MediaHTTP
import com.opencapture.opencine.vocabulary.MediaRoute
import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

public sealed class DJIMediaHTTPError : IOException() {
    public data object BadResponse : DJIMediaHTTPError()
    public data class HttpStatus(public val code: Int) : DJIMediaHTTPError()
    public data object Timeout : DJIMediaHTTPError()
}
public data class DJIMediaHTTPResource(public val storage: Int, public val url: String)

/** What the camera said when a connection asked it for one listed file. */
public sealed class DJIMediaRouteAnswer {
    public data object Served : DJIMediaRouteAnswer()
    public data class Refused(public val status: Int) : DJIMediaRouteAnswer()
    /** Nothing answered at the address before the host's short deadline. */
    public data object NoAnswer : DJIMediaRouteAnswer()
}

/**
 * One source's raw storage routing and existing Android retry classification. [route] is where this
 * connection reaches the camera, read for every request: its own access point, or its address on the
 * network a Wi-Fi or hotspot setup moved it onto.
 */
public class DJIMediaHTTPSource(private val route: () -> MediaRoute) {
    /** The camera's own access point. */
    public constructor() : this({ MediaRoute.CAMERA_SOFT_AP })
    private val winners = mutableMapOf<String, Int>()
    private val asking = Mutex()
    private var kept: Pair<MediaRoute, DJIMediaRouteAnswer>? = null
    /** The connection ended: storages and the file answer belong to it. */
    public fun reset() { winners.clear(); kept = null }
    public fun url(storage: Int, path: String): String = route().pathUrlString(storage, path)
    /**
     * Whether the camera serves its files at this connection's address; null until it was asked. Its
     * own access point always does.
     */
    public val answer: DJIMediaRouteAnswer?
        get() {
            val current = route()
            if (current == MediaRoute.CAMERA_SOFT_AP) return DJIMediaRouteAnswer.Served
            return kept?.takeIf { it.first == current }?.second
        }
    /**
     * Asks the camera for one of [files], once per connection. [status] is the host's bounded request
     * (a few seconds, headers only). A server refusal is final. Silence is asked once more after a
     * second, because one lost answer on a busy network would hold every clip; then it is final. A
     * missing file is asked for on the other storage, then the next one is. [listed] says the camera
     * finished listing these files: only then does "missing everywhere" mean it does not serve them (a
     * saved index can still name clips that are gone). Null when the connection ended meanwhile.
     */
    public suspend fun askWhetherServed(files: List<MediaFile>, listed: Boolean, singleSDStorage: Boolean,
        ifCurrent: () -> Boolean, status: suspend (DJIMediaHTTPResource) -> Int): DJIMediaRouteAnswer? {
        answer?.let { return it }
        if (files.isEmpty()) return null
        return asking.withLock {
            answer?.let { return@withLock it }
            val asked = route()
            fun keep(value: DJIMediaRouteAnswer): DJIMediaRouteAnswer { kept = asked to value; return value }
            for (file in files) for (resource in resources(file.path, resolvedStorage(file, singleSDStorage))) {
                var code = try { status(resource) } catch (_: IOException) { null }
                currentCoroutineContext().ensureActive()
                if (!ifCurrent()) return@withLock null
                if (code == null) {
                    // One lost answer on a busy network would hold every clip: ask once more.
                    delay(1_000)
                    if (!ifCurrent()) return@withLock null
                    code = try { status(resource) } catch (_: IOException) { null }
                    currentCoroutineContext().ensureActive()
                    if (!ifCurrent()) return@withLock null
                }
                if (code == null) return@withLock keep(DJIMediaRouteAnswer.NoAnswer)
                // 416: the server refused only the range, not the file.
                if (code in 200..299 || code == 416) {
                    winners[file.path] = resource.storage
                    return@withLock keep(DJIMediaRouteAnswer.Served)
                }
                if (code != 404) return@withLock keep(DJIMediaRouteAnswer.Refused(code))
            }
            if (listed) keep(DJIMediaRouteAnswer.Refused(404)) else DJIMediaRouteAnswer.Served
        }
    }
    public fun resolvedStorage(file: MediaFile, singleSDStorage: Boolean): Int = MediaHTTP.resolvedStorage(
        file.storage, if (file.handle != 0L) file.handle else file.cmdHandle, winners[file.path], singleSDStorage)
    public fun rememberStorage(storage: Int, path: String) { winners[path] = storage }
    public fun resources(path: String, firstStorage: Int): List<DJIMediaHTTPResource> =
        storageOrder(firstStorage).map { DJIMediaHTTPResource(it, url(it, path)) }
    public fun transferPlan(file: MediaFile, path: String, singleSDStorage: Boolean,
        read: suspend (DJIMediaHTTPResource, Long?, MediaByteSink) -> MediaTransferReceipt): MediaTransferPlan {
        val resources = resources(path, resolvedStorage(file, singleSDStorage))
        val expected = file.sizeBytes.takeIf { path == file.path && it > 0 }
        val attempts: List<suspend (MediaByteSink) -> MediaTransferReceipt> = resources.map { resource ->
            attempt(resource, expected, read)
        }
        return MediaTransferPlan(expected, attempts, retry = ::retryDownload,
            accepted = { index, _ -> winners[file.path] = resources[index].storage })
    }
    private fun attempt(resource: DJIMediaHTTPResource, expected: Long?,
        read: suspend (DJIMediaHTTPResource, Long?, MediaByteSink) -> MediaTransferReceipt): suspend (MediaByteSink) -> MediaTransferReceipt =
        { sink -> read(resource, expected, sink) }
    public suspend fun read(path: String, firstStorage: Int, ifCurrent: () -> Boolean,
        read: suspend (DJIMediaHTTPResource) -> ByteArray): Pair<ByteArray, Int> {
        var last: Throwable = DJIMediaHTTPError.BadResponse
        for (resource in resources(path, firstStorage)) {
            currentCoroutineContext().ensureActive()
            if (!ifCurrent()) throw MediaServiceException(MediaServiceFailure.RETIRED)
            try {
                val bytes = read(resource)
                currentCoroutineContext().ensureActive()
                if (!ifCurrent()) throw MediaServiceException(MediaServiceFailure.RETIRED)
                if (bytes.isNotEmpty()) return bytes to resource.storage
                last = DJIMediaHTTPError.BadResponse
            } catch (error: DJIMediaHTTPError) {
                currentCoroutineContext().ensureActive()
                if (!ifCurrent()) throw MediaServiceException(MediaServiceFailure.RETIRED)
                if (!retryDownload(error)) throw error
                last = error
            }
        }
        throw last
    }
    public companion object {
        public fun storageOrder(first: Int): List<Int> = if (first == 0) listOf(0, 1) else listOf(1, 0)
        public fun retryDownload(error: Throwable): Boolean = when (error) {
            is CancellationException -> false
            is DJIMediaHTTPError.HttpStatus -> error.code == 404 || error.code in 400..499
            is DJIMediaHTTPError -> true
            else -> false
        }
    }
}
