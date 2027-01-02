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
        var wait = 0L
        var flags: Int? = null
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
            this.flags = flags
            available = true
        }
        override fun stop() {
            stopped = true
            available = true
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
