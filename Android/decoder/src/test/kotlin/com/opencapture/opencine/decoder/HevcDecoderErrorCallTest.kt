package com.opencapture.opencine.decoder

import com.opencapture.opencine.media.DecoderErrorCall
import com.opencapture.opencine.media.FeedDecoderErrorOrigin
import com.opencapture.opencine.media.LiveVideoCodec
import com.opencapture.opencine.media.LiveViewPresentTiming
import java.nio.ByteBuffer
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.test.assertFalse

/**
 * PA-1V: an IllegalArgumentException from the decoder rode a disconnect incident with nothing
 * saying which MediaCodec call raised it. SIMULATED native input; the real queue path records it.
 */
class HevcDecoderErrorCallTest {
    private class Input(private val failing: DecoderErrorCall? = null, val missing: Boolean = false) : HevcInputCodec {
        var available = true
        var stopped = false
        var onStop: () -> Unit = {}
        var wait = 0L
        var flags: Int? = null
        var submittedUs = 0L
        override fun dequeueInputBuffer(waitUs: Long): Int {
            if (failing == DecoderErrorCall.DEQUEUE_INPUT) throw IllegalStateException("SIMULATED")
            check(!stopped)
            if (!available) return -1
            available = false
            wait = waitUs
            return 0
        }
        override fun getInputBuffer(index: Int): ByteBuffer? {
            if (failing == DecoderErrorCall.GET_INPUT_BUFFER) throw IllegalArgumentException("SIMULATED")
            if (missing) return null
            return ByteBuffer.allocate(if (failing == DecoderErrorCall.FILL_INPUT) 2 else 128)
        }
        override fun queueInputBuffer(index: Int, size: Int, ptsUs: Long, flags: Int) {
            if (failing == DecoderErrorCall.QUEUE_INPUT) throw IllegalArgumentException("SIMULATED")
            submittedUs = ptsUs
            this.flags = flags
            available = true
        }
        override fun stop() {
            stopped = true
            available = true
            onStop()
        }
        override fun failure(error: Exception): HevcInputFailure? = null
    }

    private fun failingCall(failing: DecoderErrorCall): Pair<String?, String?> {
        val decoder = HevcDecoder()
        val input = Input(failing)
        decoder.adoptInputCodecForTest(input)
        decoder.randomAccess.adoptDecodableReferencesForTest()
        val source = decoder.captureInputOwnership()
        decoder.decode(byteArrayOf(0, 0, 0, 1, 2, 1, 1), source.owner, source.epoch)
        assertTrue(input.available)
        assertEquals(failing != DecoderErrorCall.DEQUEUE_INPUT, input.stopped)
        val incident = decoder.incidentDecoder(nowElapsedMs = 1L)
        assertEquals(FeedDecoderErrorOrigin.SYNC, incident.origin)
        return incident.errorCall to decoder.errorLifetime.lastError?.journalLine()
    }

    @Test fun everyInputCallNamesItselfOnTheIncidentAndInTheJournal() {
        for (call in listOf(
            DecoderErrorCall.DEQUEUE_INPUT, DecoderErrorCall.GET_INPUT_BUFFER,
            DecoderErrorCall.FILL_INPUT, DecoderErrorCall.QUEUE_INPUT,
        )) {
            val (incidentCall, journal) = failingCall(call)
            assertEquals(call.wire, incidentCall)
            assertEquals(true, journal?.contains("call=${call.wire}"), journal)
        }
    }

    @Test fun standaloneConfigurationCannotClaimAPictureOrRepairBrokenReferences() {
        val decoder = HevcDecoder()
        val input = Input()
        decoder.adoptInputCodecForTest(input, LiveVideoCodec.AVC)
        decoder.beginIDRHold()
        assertFalse(decoder.decode(byteArrayOf(0, 0, 1, 0x67, 1, 0, 0, 1, 0x68, 1)))
        assertEquals(android.media.MediaCodec.BUFFER_FLAG_CODEC_CONFIG, input.flags)
        assertTrue(decoder.awaitingIdr)
        assertEquals(null, decoder.lastDecoderAcceptedAt)
        assertEquals(null, decoder.lastIrapAt)
    }

    @Test fun aHealthyDecoderNamesNoCall() {
        assertEquals(null, HevcDecoder().incidentDecoder(nowElapsedMs = 1L).errorCall)
    }

    @Test fun delayedDecoderAndRendererReceiptsCannotRefreshTheNextInputOrCodec() {
        val decoder = HevcDecoder()
        val input = Input()
        var now = 10L
        val output = decoder.adoptInputCodecForTest(input) { now }
        val owner = decoder.claimInputOwner()
        val idr = byteArrayOf(0, 0, 1, 0x26, 1, 1)
        assertTrue(decoder.decode(idr, owner, 0))
        val first = input.submittedUs
        assertTrue(output(first))
        assertEquals(null, decoder.currentPresentationAt)
        decoder.notePresented(now)
        assertEquals(1L, decoder.currentPresentationAt)

        now = 20L
        decoder.advanceInputEpoch(owner, 1)
        assertFalse(output(first))
        decoder.notePresented(15L)
        assertEquals(1L, decoder.lastPresentedAt)
        assertTrue(decoder.hasPicture.value)
        assertEquals(null, decoder.currentPresentationAt)
        assertFalse(decoder.decode(idr, owner, 0))
        assertTrue(decoder.decode(idr, owner, 1))
        assertTrue(output(input.submittedUs))
        decoder.notePresented(now)
        assertEquals(1L, decoder.currentPresentationAt)

        now = 30L
        decoder.rebuildPresentation()
        val replacement = Input()
        val successor = decoder.adoptInputCodecForTest(replacement) { now }
        decoder.notePresented(25L)
        assertEquals(null, decoder.currentPresentationAt)
        assertFalse(output(input.submittedUs))
        assertTrue(decoder.decode(idr, owner, 1))
        assertTrue(successor(replacement.submittedUs))
        decoder.notePresented(now)
        assertEquals(1L, decoder.currentPresentationAt)
        assertEquals(3, decoder.framesPresented.get())
        now = 40L
        decoder.reset()
        decoder.notePresented(35L)
        assertFalse(decoder.hasPicture.value)
        assertEquals(null, decoder.currentPresentationAt)
        assertEquals(0, decoder.framesPresented.get())
    }

    @Test fun failedInputAndGuardedRepairDetachBeforeNativeStopOutsideTheMutationLock() {
        val lock = Any()
        val decoder = HevcDecoder(lock = lock)
        var stops = 0
        var heldLock = false
        var remainedConfigured = false
        val stop = {
            heldLock = heldLock || Thread.holdsLock(lock)
            remainedConfigured = remainedConfigured || decoder.isConfigured
            stops += 1
        }
        decoder.adoptInputCodecForTest(Input(missing = true).apply { onStop = stop })
        decoder.randomAccess.adoptDecodableReferencesForTest()
        assertFalse(decoder.decode(byteArrayOf(0, 0, 1, 2, 1, 1)))
        decoder.adoptInputCodecForTest(Input().apply { onStop = stop })
        assertTrue(decoder.rebuildPresentationIfNeeded(false, decoder.captureInputOwnership()))
        decoder.reset()
        assertEquals(2, stops)
        assertFalse(heldLock)
        assertFalse(remainedConfigured)
    }

    @Test fun missingOrUndersizedInputRetiresThePoolAndRequiresNewRandomAccess() {
        for (pool in listOf(Input(missing = true), Input(DecoderErrorCall.FILL_INPUT))) {
            val decoder = HevcDecoder()
            decoder.adoptInputCodecForTest(pool, LiveVideoCodec.AVC)
            decoder.randomAccess.adoptDecodableReferencesForTest()
            val dependent = byteArrayOf(0, 0, 1, 0x41, 1)
            assertFalse(decoder.decode(dependent))
            assertTrue(pool.stopped && pool.available)
            assertFalse(decoder.isConfigured)
            assertTrue(decoder.referenceRecoveryNeeded)
            val fresh = Input()
            decoder.adoptInputCodecForTest(fresh, LiveVideoCodec.AVC)
            assertFalse(decoder.decode(byteArrayOf(0, 0, 1, 0x21, 1)))
            assertTrue(decoder.awaitingIdr)
            assertEquals(null, fresh.flags)
            val previousIrap = decoder.lastIrapAt
            assertTrue(decoder.decode(byteArrayOf(0, 0, 1, 0x65, 1)))
            decoder.beginIDRHoldIfUnanswered(previousIrap)
            assertFalse(decoder.awaitingIdr)
            assertEquals(LiveViewPresentTiming.KEYFRAME_WAIT_US, fresh.wait)
            assertEquals(android.media.MediaCodec.BUFFER_FLAG_KEY_FRAME, fresh.flags)
            assertTrue(decoder.hasDecodableReferences)
            assertTrue(decoder.decode(dependent))
            assertEquals(0, fresh.flags)
            assertEquals(LiveViewPresentTiming.INPUT_WAIT_US, fresh.wait)
        }
    }
}
