package com.opencapture.opencine.dji

import com.opencapture.opencine.media.*
import com.opencapture.opencine.vocabulary.MediaFile
import com.opencapture.opencine.vocabulary.MediaHTTP
import com.opencapture.opencine.vocabulary.MediaRoute
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.test.runTest
import kotlin.test.*

class DJIMediaHTTPSourceTest {
    private val file = MediaFile(path = "DCIM/DJI_001/a.MP4", thumbPath = "a.scr", storage = 0, sizeBytes = 17)
    @Test fun actualRoutingKeepsStorageAndURLIdentities() {
        val source = DJIMediaHTTPSource()
        assertEquals(listOf(0, 1), source.resources(file.path, 0).map { it.storage })
        assertEquals(listOf(1, 0), source.resources(file.path, 1).map { it.storage })
        assertEquals(listOf(MediaHTTP.pathUrlString(0, file.path), MediaHTTP.pathUrlString(1, file.path)),
            source.resources(file.path, 0).map { it.url })
        source.rememberStorage(1, file.path)
        assertEquals(0, source.resolvedStorage(file, true))
    }
    @Test fun proxyLengthNeverInheritsOriginalSize() {
        val source = DJIMediaHTTPSource()
        val read: suspend (DJIMediaHTTPResource, Long?, MediaByteSink) -> MediaTransferReceipt = { _, _, _ -> MediaTransferReceipt(1) }
        val original = source.transferPlan(file, file.path, false, read)
        val proxy = source.transferPlan(file, "a.LRF", false, read)
        assertEquals(17L, original.expectedByteCount); assertEquals(2, original.attempts.size)
        assertNull(proxy.expectedByteCount); assertEquals(2, proxy.attempts.size)
    }
    @Test fun acceptedStorageWinnerAppliesOnlyToSuccessfulPlan() {
        val source = DJIMediaHTTPSource()
        val plan = source.transferPlan(file, file.path, false) { _, _, _ -> MediaTransferReceipt(1) }
        assertEquals(0, source.resolvedStorage(file, false))
        plan.accepted?.invoke(1, MediaTransferReceipt(1))
        assertEquals(1, source.resolvedStorage(file, false))
        source.reset(); assertEquals(0, source.resolvedStorage(file, false))
    }
    @Test fun cancellationAndRetirementNeverRetry() {
        val source = DJIMediaHTTPSource()
        val original = source.transferPlan(file, file.path, false) { _, _, _ -> MediaTransferReceipt(1) }
        val proxy = source.transferPlan(file, "a.LRF", false) { _, _, _ -> MediaTransferReceipt(1) }
        assertTrue(original.retry(DJIMediaHTTPError.HttpStatus(404)))
        assertTrue(original.retry(DJIMediaHTTPError.HttpStatus(403)))
        assertFalse(original.retry(DJIMediaHTTPError.HttpStatus(500)))
        // Preserve Android's original server refusal, even for a proxy; Swift retries it.
        assertFalse(proxy.retry(DJIMediaHTTPError.HttpStatus(500)))
        assertFalse(proxy.retry(CancellationException()))
        assertFalse(proxy.retry(MediaServiceException(MediaServiceFailure.RETIRED)))
    }
    @Test fun readReentrySuppressesOutgoingSuccess() = runTest {
        val source = DJIMediaHTTPSource(); var current = true; var requests = 0
        val result = runCatching { source.read(file.path, 0, { current }) {
            requests += 1; current = false; byteArrayOf(9)
        } }
        assertIs<MediaServiceException>(result.exceptionOrNull())
        assertEquals(1, requests); assertEquals(0, source.resolvedStorage(file, false))
    }

    // Where this connection's camera serves its files (Swift twin: DJIMediaHTTPSourceTests).
    private val station = MediaRoute("192.0.2.50") // TEST-NET

    @Test fun everyRequestGoesToTheConnectedCamerasAddress() {
        var route = MediaRoute.CAMERA_SOFT_AP
        val source = DJIMediaHTTPSource { route }
        assertEquals("http://192.168.2.1/v2?storage=1&path=a.scr", source.url(1, "a.scr"))
        route = station
        assertEquals(listOf("http://192.0.2.50/v2?storage=0&path=a.scr", "http://192.0.2.50/v2?storage=1&path=a.scr"),
            source.resources("a.scr", 0).map { it.url })
        assertEquals("http://192.0.2.50/v2?storage=1&path=a.scr", source.url(1, "a.scr"))
    }
    @Test fun theCamerasOwnWiFiIsNeverAsked() = runTest {
        val source = DJIMediaHTTPSource(); var requests = 0
        assertEquals(DJIMediaRouteAnswer.Served, source.askWhetherServed(listOf(file), true, false, { true }) { requests += 1; 503 })
        assertEquals(0, requests); assertEquals(DJIMediaRouteAnswer.Served, source.answer)
    }
    @Test fun aStationThatServesAListedFileIsAskedOnce() = runTest {
        val source = DJIMediaHTTPSource { station }; val asked = mutableListOf<Int>()
        repeat(2) {
            assertEquals(DJIMediaRouteAnswer.Served, source.askWhetherServed(listOf(file), true, false, { true }) { resource ->
                asked += resource.storage; if (resource.storage == 1) 206 else 404
            })
        }
        assertEquals(listOf(0, 1), asked)
        assertEquals(1, source.resolvedStorage(file, false))
    }
    @Test fun aRefusalOrSilenceHoldsFilesUntilTheNextConnection() = runTest {
        val source = DJIMediaHTTPSource { station }; var asked = 0; val files = listOf(file, file)
        assertEquals(DJIMediaRouteAnswer.Refused(503), source.askWhetherServed(files, true, false, { true }) { asked += 1; 503 })
        assertEquals(1, asked); assertEquals(DJIMediaRouteAnswer.Refused(503), source.answer)
        source.reset(); assertNull(source.answer)
        assertEquals(DJIMediaRouteAnswer.NoAnswer, source.askWhetherServed(files, true, false, { true }) {
            asked += 1; throw java.net.SocketTimeoutException()
        })
        assertEquals(3, asked)
    }
    @Test fun oneLostAnswerDoesNotHoldTheFiles() = runTest {
        val source = DJIMediaHTTPSource { station }; var asked = 0
        assertEquals(DJIMediaRouteAnswer.Served, source.askWhetherServed(listOf(file), true, false, { true }) {
            asked += 1; if (asked == 1) throw java.net.SocketTimeoutException() else 206
        })
        assertEquals(2, asked); assertEquals(DJIMediaRouteAnswer.Served, source.answer)
    }
    @Test fun missingEverywhereIsARefusalOnlyForAFinishedListing() = runTest {
        val source = DJIMediaHTTPSource { station }
        assertEquals(DJIMediaRouteAnswer.Served, source.askWhetherServed(listOf(file), false, false, { true }) { 404 })
        assertNull(source.answer)
        assertEquals(DJIMediaRouteAnswer.Refused(404), source.askWhetherServed(listOf(file), true, false, { true }) { 404 })
        assertEquals(DJIMediaRouteAnswer.Refused(404), source.answer)
    }
    @Test fun anAnswerFromARetiredConnectionIsNotKept() = runTest {
        val source = DJIMediaHTTPSource { station }; var current = true
        assertNull(source.askWhetherServed(listOf(file), true, false, { current }) { current = false; 503 })
        assertNull(source.answer)
    }
}
