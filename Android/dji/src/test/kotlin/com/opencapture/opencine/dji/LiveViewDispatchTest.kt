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
        val closed = mutableListOf<String>()
        val sockets = DatalinkNetwork<AutoCloseable, AutoCloseable> { network }
        sockets.bindTcp(1) { closed += "poke" }
        sockets.bindUdp(1) { closed += "first" }
        sockets.discardUdp(keepPoke = true)
        assertEquals(listOf("first"), closed)
        assertTrue(sockets.tcp != null && sockets.udp == null)
        sockets.bindUdp(1) { closed += "replacement" }
        network = null
        assertNull(sockets.tcp)
        assertNull(sockets.udp)
        network = 2L
        assertNull(sockets.udp)
        assertNull(sockets.tcp)
        kotlin.test.assertFailsWith<DatalinkHandshakeException> { sockets.bindTcp(1) {} }
        sockets.discardUdp(keepPoke = true)
        assertEquals(listOf("first", "replacement", "poke"), closed)
        sockets.bindUdp(2) {}
        assertNull(sockets.tcp)
        sockets.bindTcp(2) {}
        assertTrue(sockets.udp != null && sockets.tcp != null)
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
