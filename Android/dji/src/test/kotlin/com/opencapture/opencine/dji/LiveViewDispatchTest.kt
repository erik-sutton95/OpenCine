package com.opencapture.opencine.dji

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.yield

class LiveViewDispatchTest {
    @Test fun onlySuccessfulWritesOnTheCapturedEndpointYieldATimestamp() {
        var current = true
        var armed = false
        fun dispatch(write: () -> Boolean) = writeLiveEnable(
            current = { current },
            arm = { armed = true },
            write = { assertTrue(armed); write() },
            now = { 123L },
        )
        assertNull(dispatch { false })
        val sent = checkNotNull(dispatch { true })
        assertEquals(123L, sent.sentAt)
        assertTrue(sent.isCurrent)
        assertNull(dispatch { current = false; true })
        assertFalse(sent.isCurrent)
        assertNull(dispatch { error("retired endpoint sent an enable") })
    }

    @Test fun sameNetworkUdpRepairRetainsTcpButReassociationInvalidatesBoth() {
        var network: Long? = 1L
        val tcp = DatalinkNetworkBinding { network }
        val udp = DatalinkNetworkBinding { network }
        tcp.bind(1)
        udp.bind(1)
        udp.clear()
        assertTrue(tcp.isCurrent)
        udp.bind(1)
        network = null
        assertFalse(tcp.isCurrent)
        network = 2L
        assertFalse(udp.isCurrent || tcp.isCurrent)
        kotlin.test.assertFailsWith<DatalinkHandshakeException> { tcp.bind(1) }
        udp.bind(2)
        assertFalse(tcp.isCurrent)
        tcp.bind(2)
        assertTrue(udp.isCurrent && tcp.isCurrent)
    }

    @Test fun onlyTheNewestReplacementRepairsAfterAnotherRepairFinishes() = runTest {
        val replacements = PendingReassociation(this)
        val repairs = mutableListOf<Int>()
        var busy = true
        var live = false
        var current = true
        fun replace(generation: Int) = replacements.request({ current }, { busy }, { live }) {
            repairs += generation
        }
        replace(2)
        yield()
        replace(3)
        yield()
        assertTrue(repairs.isEmpty())
        busy = false
        testScheduler.advanceUntilIdle()
        assertEquals(listOf(3), repairs)

        live = true // The previous recovery already enabled this network.
        replace(4)
        testScheduler.advanceUntilIdle()
        live = false
        current = false
        replace(5)
        testScheduler.advanceUntilIdle()
        assertEquals(listOf(3), repairs)
    }
}
