package com.opencapture.opencine.decoder

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class DecoderRecoveryTest {
    private val first = DecoderComponent("hardware", false)
    private val second = DecoderComponent("another", false)
    private val software = DecoderComponent("software", true)
    private val available = listOf(software, first, second, DecoderComponent("slow", true))

    @Test fun onlySustainedStarvationOnAnOwnedSurfaceAdvancesTheComponent() {
        val recovery = DecoderRecovery()
        fun order() = recovery.order("video/avc", 1280, 720, available, null)
        assertEquals(listOf(first, second, software), order())
        recovery.started(first)
        recovery.submitted(0, false)
        recovery.submitted(1, false)
        assertFalse(recovery.advanceIfStarved(3000, true))
        recovery.submitted(3000, true)
        recovery.submitted(3100, false)
        recovery.output()
        assertFalse(recovery.advanceIfStarved(5100, true))
        recovery.submitted(5100, false)
        recovery.submitted(5200, false)
        assertFalse(recovery.advanceIfStarved(8000, false))
        assertFalse(recovery.advanceIfStarved(8001, true))
        for (component in listOf(first, second, software)) {
            assertEquals(component, order().first())
            recovery.started(component)
            recovery.submitted(9000, true)
            recovery.submitted(9100, false)
            assertFalse(recovery.advanceIfStarved(9200, true))
            assertEquals(component != software, recovery.advanceIfStarved(11000, true))
        }
        assertEquals(listOf(software), order())
        assertEquals(first, recovery.order("video/hevc", 1280, 720, available, null).first())
    }

    @Test fun idleTimeAndSurfacePicturesDoNotCountAsStarvation() {
        val recovery = DecoderRecovery()
        fun order() = recovery.order("video/avc", 640, 480, available, null)
        order()
        recovery.started(second) // First candidate rejected the actual configure call.
        recovery.submitted(1, true)
        recovery.output()
        recovery.submitted(5000, false)
        recovery.submitted(5100, false)
        assertFalse(recovery.advanceIfStarved(5200, true))
        assertFalse(recovery.advanceIfStarved(7100, true, lastPresented = 7000))
        recovery.submitted(7200, false)
        recovery.submitted(7300, false)
        assertTrue(recovery.advanceIfStarved(9300, true, lastPresented = 7000))
        assertEquals(listOf(software), order())
    }

    @Test fun diagnosticPreferenceCannotSelectAnIncompatibleDecoder() {
        val recovery = DecoderRecovery()
        fun prefer(name: String) = recovery.order("video/avc", 1280, 720, available, name).first()
        assertEquals(first, prefer("absent"))
        assertEquals(software, prefer("software"))
    }
}
