package com.opencapture.opencine.insta360.luna

import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Firmware v1.2.7 leaves a Wi-Fi or hotspot setup's network about 60 s after each join; the
 * keep-alive asks it to join again over the control link (Swift `LunaStationKeepAliveTests`).
 */
class LunaStationKeepAliveTest {
    private val network = LunaStationNetwork("Studio", "", false)
    private val events = Channel<LunaStationEvent>(16)

    private fun joined() {
        events.trySend(LunaStationEvent.Result(
            LunaStationWire.JoinResult(LunaStationWire.JoinResult.Outcome.Joined, network.ssid, null)))
    }

    @Test fun theRequestIsTheJoinOfTheSameNetwork() {
        assertContentEquals(LunaStationWire.join("Studio", ""), LunaStationWire.keepAlive("Studio", ""))
        kotlin.test.assertFailsWith<IllegalArgumentException> { LunaStationWire.keepAlive("Studio", "synthetic1") }
        assertTrue(LunaStationWire.KEEP_ALIVE_INTERVAL_MS < 60_000L)
    }

    @Test fun theJoinIsSentAtOnceThenEveryInterval() = runTest {
        val codes = mutableListOf<Int>()
        val job = launch {
            LunaStationKeepAlive.run(network, { code, _ -> codes += code; joined() }, {},
                nowMs = { testScheduler.currentTime }, events = events)
        }
        runCurrent()
        assertEquals(1, codes.size)
        advanceTimeBy(LunaStationWire.KEEP_ALIVE_INTERVAL_MS); runCurrent()
        assertEquals(2, codes.size)
        advanceTimeBy(LunaStationWire.KEEP_ALIVE_INTERVAL_MS); runCurrent()
        assertEquals(3, codes.size)
        assertTrue(codes.all { it == LunaStationWire.SET_WIFI_CONNECTION_INFO })
        job.cancel()
    }

    @Test fun aMissedAnswerIsLoggedAndTheNextJoinStillGoes() = runTest {
        var failing = true
        var sent = 0
        val logs = mutableListOf<String>()
        val job = launch {
            LunaStationKeepAlive.run(network, { _, _ -> sent += 1; if (failing) error("no answer"); joined() },
                { logs += it }, nowMs = { testScheduler.currentTime }, events = events)
        }
        runCurrent()
        failing = false
        advanceTimeBy(LunaStationWire.KEEP_ALIVE_INTERVAL_MS); runCurrent()
        assertEquals(2, sent)
        assertEquals(listOf("luna: station keep-alive not answered (1 in a row)", "luna: station keep-alive answered again"), logs)
        assertTrue(logs.none { "synthetic1" in it })
        job.cancel()
    }

    @Test fun channelTimeoutDoesNotCancelRefreshAndOwnerCancellationDoes() = runTest {
        val sent = mutableListOf<Long>()
        val logs = mutableListOf<String>()
        val silent = LunaChannel(send = {})
        val interval = LunaStationWire.KEEP_ALIVE_INTERVAL_MS
        val job = launch {
            LunaStationKeepAlive.run(network, send = { code, body ->
                sent += testScheduler.currentTime
                when (sent.size) {
                    1 -> silent.request(code, body) // Production 10 s request deadline.
                    2 -> joined()
                    else -> awaitCancellation()
                }
            }, log = { logs += it }, nowMs = { testScheduler.currentTime }, events = events)
        }
        // The channel timeout consumes 10 s. Retry after 5 s, then resume the usual cadence.
        advanceTimeBy(15_000 + interval)
        runCurrent()
        assertEquals(listOf(0L, 15_000L, 15_000L + interval), sent)
        job.cancelAndJoin()
        advanceTimeBy(interval)
        assertEquals(3, sent.size)
        assertEquals(listOf("luna: station keep-alive not answered (1 in a row)",
            "luna: station keep-alive answered again"), logs)
    }

    @Test fun overdueSendDoesNotCauseAnImmediateBurst() = runTest {
        val sent = mutableListOf<Long>()
        val job = launch {
            LunaStationKeepAlive.run(network, send = { _, _ ->
                sent += testScheduler.currentTime
                kotlinx.coroutines.delay(150)
                joined()
            }, log = {}, intervalMs = 100, nowMs = { testScheduler.currentTime }, events = events)
        }
        advanceTimeBy(251)
        assertEquals(listOf(0L, 250L), sent)
        job.cancelAndJoin()
    }

    @Test fun onlyMatchingJoinResultsExtendTheLease() = runTest {
        val sent = mutableListOf<Long>()
        var recovering = false
        fun result(ssid: String?, outcome: LunaStationWire.JoinResult.Outcome) =
            LunaStationEvent.Result(LunaStationWire.JoinResult(outcome, ssid, null))
        val job = launch {
            LunaStationKeepAlive.run(network, send = { _, _ ->
                sent += testScheduler.currentTime
                events.trySend(result(null, LunaStationWire.JoinResult.Outcome.Joined))
                events.trySend(result("Other", LunaStationWire.JoinResult.Outcome.Joined))
                when (sent.size) {
                    1 -> events.trySend(result("Studio", LunaStationWire.JoinResult.Outcome.NetworkNotFound))
                    2 -> events.trySend(result("Studio", LunaStationWire.JoinResult.Outcome.Joined))
                }
            }, log = {}, nowMs = { testScheduler.currentTime }, events = events, joinedAtMs = -30_000,
                recover = { recovering = true })
        }
        advanceTimeBy(60_000)
        runCurrent()
        assertTrue(recovering)
        assertEquals(listOf(0L, 5_000L, 35_000L, 50_000L), sent)
        job.join()
    }
}
