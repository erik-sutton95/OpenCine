package com.opencapture.opencine.dji

import com.opencapture.opencine.dji.LiveViewEnablePolicy.Action
import com.opencapture.opencine.dji.LiveViewEnablePolicy.FirstPictureStep
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.json.JSONObject

class DatalinkRecoveryTest {
    @Test fun startupCountsOnlyDispatchedEnablesAndRequiresFreshPresentation() {
        val recovery = DatalinkRecovery()
        fun step(now: Long) = recovery.firstPicture(now, 0, null, null, null)
        val dispatch = recovery.captureEnable()
        assertFalse(dispatch(LiveViewDispatch(100) { false }))
        assertEquals(FirstPictureStep.RESEND_ENABLE, step(200))
        assertTrue(dispatch(LiveViewDispatch(200) { true }))
        assertEquals(FirstPictureStep.WAIT, step(1_200))
        assertEquals(FirstPictureStep.RESEND_ENABLE, step(8_200))
        assertTrue(dispatch(LiveViewDispatch(8_200) { true }))
        assertEquals(FirstPictureStep.REBUILD_UDP, step(16_200))
        val oldWrite = recovery.captureEnable()
        recovery.beginEndpoint()
        assertFalse(oldWrite(LiveViewDispatch(16_201) { true }))
        assertEquals(FirstPictureStep.RESEND_ENABLE, step(16_201))
        assertFalse(recovery.presentation(16_201, null))
        assertFalse(recovery.presentation(16_201, 4_000))
        assertTrue(recovery.presentation(16_201, 10))
        assertFalse(recovery.presentation(16_202, 11))
    }

    @Test fun blockedRepairRestoresOnlyTheLatestDecision() {
        val recovery = DatalinkRecovery()
        val stalled = observation(10_000)
        val blocked = recovery.tick(stalled)
        assertEquals(Action.RESEND_ENABLE, blocked.action)
        recovery.unspent(blocked)
        val accepted = recovery.tick(stalled)
        assertEquals(Action.RESEND_ENABLE, accepted.action)
        recovery.unspent(blocked)
        assertEquals(Action.NONE, recovery.tick(observation(10_100)).action)
        assertEquals(Action.REBUILD_UDP, recovery.tick(observation(15_000)).action)
        recovery.resetWatchdog()
        recovery.unspent(accepted)
        assertEquals(Action.RESEND_ENABLE, recovery.tick(observation(15_100)).action)
    }

    @Test fun referenceLossUsesOneObservationForSwiftAndTheDecoderRepair() {
        val recovery = DatalinkRecovery()
        val loss = observation(10_000, referenceLoss = true)
        val wire = JSONObject(loss.wire())
        assertEquals(0.125, wire.getDouble("lastDecodedFrameAge"))
        assertEquals(0.1, wire.getDouble("lastDecoderOutputAge"))
        assertTrue(wire.getBoolean("referenceRecoveryNeeded"))
        assertFalse(wire.has("lastStatusAge"))
        assertFalse(wire.has("secondsSinceLastEnable"))
        val repair = recovery.tick(loss)
        assertEquals(Action.REBUILD_DECODER, repair.action)
        recovery.unspent(repair)
        assertEquals(Action.REBUILD_DECODER, recovery.tick(loss).action)
        assertEquals(Action.NONE, recovery.tick(observation(10_100, referenceLoss = true)).action)
    }

    @Test fun endpointChangesDoNotGiveAStalledSessionAnUnlimitedBudget() {
        val recovery = DatalinkRecovery()
        assertEquals(1, recovery.holdCycles(10_000, 10, null))
        recovery.beginEndpoint()
        assertEquals(2, recovery.holdCycles(20_000, 10, null))
        assertEquals(1, recovery.holdCycles(30_000, 10, 25_000))
        assertEquals(2, recovery.holdCycles(40_000, 10, 25_000))
        assertEquals(0, recovery.holdCycles(50_000, 10, 25_000))
        assertEquals(1, recovery.holdCycles(60_000, 10, null))
        recovery.endSession()
        assertEquals(1, recovery.holdCycles(70_000, 10, null))
    }

    private fun observation(now: Long, referenceLoss: Boolean = false): DatalinkRecovery.Observation {
        val packetAt = if (referenceLoss) now - 20 else null
        return DatalinkRecovery.Observation(
            snapshot = LiveViewEnablePolicy.Snapshot(
                now = now, videoPackets = if (referenceLoss) 42 else 0,
                lastVideoPacketAt = packetAt, lastAccessUnitAt = packetAt,
                lastStatusAt = null, lastBleNotifyAt = null, lastRebuildAt = null,
                lastEnableAt = 0, pathReady = true, hasFormat = referenceLoss, decoderErrors = 0,
                live = true, sawPicture = referenceLoss, hadVideo = referenceLoss,
                lastDecoderOutputAt = if (referenceLoss) now - 100 else null,
                lastPresentedAt = if (referenceLoss) now - 125 else null,
                decoderOutputExpected = referenceLoss, referenceRecoveryNeeded = referenceLoss,
            ),
            needsRebuild = false, decoderFailed = false, tcpPokeReady = true,
        )
    }
}
