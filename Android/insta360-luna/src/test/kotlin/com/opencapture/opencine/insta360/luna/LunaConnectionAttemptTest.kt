package com.opencapture.opencine.insta360.luna

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withContext
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

class LunaConnectionAttemptTest {
    @Test fun cancellingAQueuedReplacementDoesNotSkipNetworkCleanup() = runTest {
        val supervisor = LunaConnectionSupervisor(backgroundScope)
        val first = supervisor.replace("one", LunaRoute.CameraWiFi())
        val connected = CompletableDeferred<Unit>()
        val released = CompletableDeferred<Unit>()
        val finishCleanup = CompletableDeferred<Unit>()
        supervisor.start(first) {
            connected.complete(Unit)
            try { awaitCancellation() } finally {
                withContext(NonCancellable) {
                    finishCleanup.await()
                    released.complete(Unit)
                }
            }
        }
        connected.await()
        val skipped = supervisor.replace("two", LunaRoute.CameraWiFi())
        supervisor.start(skipped) { error("Superseded while waiting") }
        val station = LunaRoute.Station(LunaStationNetwork("Studio", "", false))
        val last = supervisor.replace("three", station)
        val running = CompletableDeferred<LunaRoute?>()
        supervisor.start(last) {
            assertTrue(released.isCompleted)
            running.complete(route)
            awaitCancellation()
        }
        finishCleanup.complete(Unit)
        assertEquals(station, running.await())
        first.job?.cancel()
        assertTrue(last.active)
        supervisor.disconnect()
    }

    @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
    @Test fun theCommandDeadlineCancelsAnUnacknowledgedWrite() = runTest {
        val writing = CompletableDeferred<Unit>()
        val released = CompletableDeferred<Unit>()
        val channel = LunaChannel(send = {
            writing.complete(Unit)
            try { awaitCancellation() } finally { released.complete(Unit) }
        })
        val request = backgroundScope.async { channel.request(15) }
        writing.await()
        advanceTimeBy(10_001)
        assertTrue(released.isCompleted)
        assertFailsWith<TimeoutCancellationException> { request.await() }
    }

    @Test fun aRecoveryDeadlineReleasesPendingCommandsAndStationWaiters() = runTest {
        val supervisor = LunaConnectionSupervisor(backgroundScope)
        val owner = supervisor.replace("camera", LunaRoute.CameraWiFi())
        val sent = CompletableDeferred<Unit>()
        val link = LunaChannel(send = { sent.complete(Unit) })
        supervisor.start(owner) {
            channel = link
            awaitCancellation()
        }
        val reply = async { link.request(15) }
        val renewal = async(start = CoroutineStart.UNDISPATCHED) { link.stationEvents.receive() }
        sent.await()
        checkNotNull(owner.job).cancelAndJoin()
        assertFailsWith<CancellationException> { reply.await() }
        assertFailsWith<CancellationException> { renewal.await() }
        assertFailsWith<CancellationException> { link.request(15) }
    }

    @Test fun aFrameDuringAStuckRestartCannotStartASecondRepair() = runTest {
        val supervisor = LunaConnectionSupervisor(backgroundScope)
        val owner = supervisor.replace("camera", LunaRoute.CameraWiFi())
        val stopping = CompletableDeferred<Unit>()
        val link = LunaChannel(send = { stopping.complete(Unit) })
        supervisor.start(owner) {
            channel = link
            awaitCancellation()
        }
        assertEquals(LunaFeedStall.Action.RESTART_LIVE, owner.repair(7_000) { false })
        val restart = async { owner.restartLive() }
        stopping.await()
        owner.lastVideoAt.set(8_000)
        assertEquals(LunaFeedStall.Action.NONE, owner.repair(8_000) { false })
        assertEquals(LunaFeedStall.Action.NONE, owner.repair(16_000) { false })
        assertEquals(LunaFeedStall.Action.ESCALATE, owner.repair(39_000) { false })
        supervisor.disconnect()
        restart.await()
    }

    @Test fun silenceOnlyTriggersRepairForTheCurrentActiveMonitor() = runTest {
        val supervisor = LunaConnectionSupervisor(backgroundScope)
        val owner = supervisor.replace("camera", LunaRoute.CameraWiFi())
        supervisor.start(owner) { awaitCancellation() }
        owner.sceneChanged(false, 1_000)
        assertEquals(LunaFeedStall.Action.NONE, owner.repair(61_000) { false })
        owner.sceneChanged(true, 62_000)
        assertEquals(LunaFeedStall.Action.NONE, owner.repair(63_000) { false })
        owner.livePaused = true
        assertEquals(LunaFeedStall.Action.NONE, owner.repair(69_000) { false })
        owner.livePaused = false
        assertEquals(LunaFeedStall.Action.REQUEST_KEYFRAME, owner.repair(70_000) { true })
        assertEquals(LunaFeedStall.Action.RESTART_LIVE, owner.repair(71_000) { false })
        supervisor.disconnect()
        assertEquals(LunaFeedStall.Action.NONE, owner.repair(140_000) { false })
    }
}
