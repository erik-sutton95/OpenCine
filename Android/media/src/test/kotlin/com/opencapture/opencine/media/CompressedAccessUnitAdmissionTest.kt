package com.opencapture.opencine.media

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class CompressedAccessUnitAdmissionTest {
    private val start = byteArrayOf(0, 0, 0, 1)
    private val avcKey =
        start + byteArrayOf(0x67, 0x11) + start + byteArrayOf(0x68, 0x22) + start + byteArrayOf(0x65, 0x33)
    private val hevcParams = start + byteArrayOf(0x40, 1) + start + byteArrayOf(0x42, 1) + start + byteArrayOf(0x44, 1)
    private fun pSlice(n: Int) = start + byteArrayOf(0x41, n.toByte())
    private fun trail(n: Int) = start + byteArrayOf(0x02, n.toByte())

    @Test
    fun allRandomAccessBacklogIsStrictlyBounded() {
        val q = CompressedAccessUnitAdmission()
        repeat(25) { q.offer(avcKey) }
        val delivery = q.takeDelivery()
        assertTrue(delivery.accessUnits.size <= CompressedAccessUnitAdmission.MAX_PENDING)
        assertTrue(delivery.discontinuity)
    }

    @Test
    fun overflowDoesNotDeliverDependantsOfDroppedReference() {
        val q = CompressedAccessUnitAdmission()
        q.offer(avcKey)
        repeat(14) { q.offer(pSlice(it + 1)) }
        val delivery = q.takeDelivery()
        assertTrue(delivery.discontinuity)
        assertEquals(1, delivery.accessUnits.size)
        assertTrue(delivery.accessUnits.single().contentEquals(avcKey))
        q.offer(pSlice(15))
        assertTrue(q.takeDelivery().accessUnits.isEmpty())
        q.offer(avcKey)
        q.offer(pSlice(17))
        val recovered = q.takeDelivery().accessUnits
        assertTrue(recovered.first().contentEquals(avcKey))
        assertTrue(recovered.size in 1..2)
    }

    @Test
    fun incompleteLossRejectsDependentFramesUntilIrap() {
        val q = CompressedAccessUnitAdmission()
        q.offer(avcKey)
        q.offer(pSlice(1))
        q.noteIncompleteLoss()
        val cleared = q.takeDelivery()
        assertTrue(cleared.discontinuity)
        assertTrue(cleared.accessUnits.isEmpty())
        q.offer(pSlice(2))
        assertTrue(q.takeDelivery().accessUnits.isEmpty())
        q.offer(avcKey)
        q.offer(pSlice(3))
        val next = q.takeDelivery().accessUnits
        assertTrue(next.first().contentEquals(avcKey))
        assertTrue(next.size in 1..2)
    }

    @Test
    fun gateDropsCountOnlyNonKeyUnitsRefusedWhileAwaitingIrap() {
        val q = CompressedAccessUnitAdmission()
        q.offer(avcKey)
        q.offer(pSlice(1))
        q.noteIncompleteLoss()
        assertEquals(2, q.drops)
        assertEquals(0, q.gateDrops)
        q.offer(pSlice(2))
        q.offer(pSlice(3))
        assertEquals(4, q.drops)
        assertEquals(2, q.gateDrops)
        q.offer(avcKey)
        q.offer(pSlice(4))
        assertEquals(2, q.gateDrops)
        assertEquals(2, q.irapSeen)
    }

    @Test
    fun pocketParameterSetsSurviveOverload() {
        val q = CompressedAccessUnitAdmission()
        for (parameters in listOf(hevcParams, hevcParams.copyOfRange(1, hevcParams.size))) {
            q.offer(parameters)
            repeat(11) { q.offer(trail(it + 1)) }
            val pending = q.takeDelivery().accessUnits
            assertTrue(pending.size <= CompressedAccessUnitAdmission.MAX_PENDING)
            assertTrue(pending.any { it.contentEquals(parameters) })
            q.reset(0)
        }
    }

    @Test
    fun memoryCapDropsDependantsEvenWhenCountIsUnderEight() {
        val q = CompressedAccessUnitAdmission(maxPending = 8, maxBytes = 50)
        val hugeKey = start + byteArrayOf(0x67, 0x11) + ByteArray(36) { 1 } +
            start + byteArrayOf(0x65, 0x33)
        q.offer(hugeKey)
        q.offer(pSlice(1))
        q.offer(pSlice(2))
        val delivery = q.takeDelivery()
        assertTrue(delivery.discontinuity)
        assertEquals(1, delivery.accessUnits.size)
        assertTrue(delivery.accessUnits.single().contentEquals(hugeKey))
    }

    @Test
    fun oversizedIrapCannotBypassByteCapAndNextValidIrapRecovers() {
        val q = CompressedAccessUnitAdmission(maxBytes = 50)
        q.offer(start + byteArrayOf(0x65, 0x11) + ByteArray(100))
        val oversized = q.takeDelivery()
        assertTrue(oversized.discontinuity)
        assertTrue(oversized.accessUnits.isEmpty())
        assertTrue(q.queuedBytes <= 50)
        q.offer(avcKey)
        q.offer(pSlice(1))
        assertEquals(2, q.takeDelivery().accessUnits.size)
    }

    @Test
    fun pendingCountNeverExceedsCap() {
        val q = CompressedAccessUnitAdmission()
        q.offer(avcKey)
        repeat(40) { q.offer(pSlice(it)) }
        assertTrue(q.pendingCount <= CompressedAccessUnitAdmission.MAX_PENDING)
        assertTrue(q.queuedBytes <= CompressedAccessUnitAdmission.MAX_BYTES)
    }

    @Test
    fun hopIsSingleFlightUntilDrainOrRelease() {
        val q = CompressedAccessUnitAdmission()
        assertTrue(q.offer(avcKey))
        assertFalse(q.offer(avcKey))
        q.takeDelivery()
        assertTrue(q.offer(avcKey))
        q.releaseScheduledHop()
        assertTrue(q.offer(avcKey))
    }
    @Test
    fun privateNanoMetadataCannotReleaseTheLostReferenceGate() {
        val q = CompressedAccessUnitAdmission()
        q.offer(avcKey)
        q.takeDelivery()
        q.noteIncompleteLoss()
        q.takeDelivery()

        val metadata = ByteArray(25) { 0x22 }
        byteArrayOf(0, 0, 1, 0x65, 0x7F).copyInto(metadata, 4)
        val privateSei = byteArrayOf(0, 0, 1, 6, 0xF0.toByte(), 25) +
            metadata + byteArrayOf(0x80.toByte())
        q.offer(privateSei + pSlice(1))
        val dependent = q.takeDelivery()
        assertTrue(dependent.awaitingRandomAccess)
        assertTrue(dependent.accessUnits.isEmpty())
        assertEquals(1, q.irapSeen)

        q.offer(avcKey)
        val recovered = q.takeDelivery()
        assertFalse(recovered.awaitingRandomAccess)
        assertEquals(1, recovered.accessUnits.size)
        assertTrue(recovered.accessUnits.single().contentEquals(avcKey))
    }

    @Test fun trimmingKeepsConfigurationSeparateFromTheNewestIdr() {
        val q = CompressedAccessUnitAdmission(maxPending = 3)
        val sets = start + byteArrayOf(0x67, 1) + start + byteArrayOf(0x68, 1)
        val idr = start + byteArrayOf(0x65, 1)
        q.offer(sets + pSlice(1))
        q.offer(pSlice(2))
        q.offer(idr)
        q.offer(pSlice(3))
        val kept = q.takeDelivery().accessUnits
        assertTrue(kept[0].contentEquals(sets))
        assertFalse(CompressedAccessUnitAdmission.carriesKeyframe(kept[0]))
        assertTrue(kept[1].contentEquals(idr))
        assertTrue(kept[2].contentEquals(pSlice(3)))
    }

    @Test fun onlyPicturesOfTheLatchedCodecCanReopenAdmission() {
        val q = CompressedAccessUnitAdmission()
        q.offer(avcKey)
        q.noteIncompleteLoss()
        q.offer(start + byteArrayOf(0x21, 1))
        q.offer(pSlice(1))
        q.offer(start + byteArrayOf(0x67, 1) + pSlice(1))
        val gated = q.takeDelivery()
        assertTrue(gated.awaitingRandomAccess)
        assertTrue(gated.accessUnits.single().contentEquals(start + byteArrayOf(0x67, 1)))
        q.offer(start + byteArrayOf(0x65, 1))
        assertFalse(q.takeDelivery().awaitingRandomAccess)

        q.reset(1)
        q.offer(hevcParams, 1)
        q.noteIncompleteLoss(1)
        q.offer(start + byteArrayOf(0x0a, 1), 1) // HEVC type 5 is not an AVC IDR.
        assertTrue(q.takeDelivery(1).awaitingRandomAccess)
        q.offer(start + byteArrayOf(0x20, 1), 1)
        assertFalse(q.takeDelivery(1).awaitingRandomAccess)
    }
}
