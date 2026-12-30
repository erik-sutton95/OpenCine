package com.opencapture.opencine.dji

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.runTest
import org.junit.Assert.*
import org.junit.Test

class MultiviewExitTest {
    private fun reply(payload: ByteArray, opcode: Int = 0x45) =
        DumlFrame(7, 2, 1202, 0x80, 7, opcode, payload)

    @Test fun firstExitRetriesCapturedReplyAfterClosingTheAttempt() = runBlocking {
        var attempts = 0
        var closes = 0
        var waits = 0
        var apCommands = 0
        val restored = restoreCameraWiFiWithRetry(waitBetween = {
            waits++
            assertEquals(attempts, closes)
        }) {
            attempts++
            try {
                val payload = if (attempts == 1) byteArrayOf(0, 6) else byteArrayOf(0, 1)
                check(MultiviewPairing.acceptsReply(reply(payload), 1202))
                apCommands++
                true
            } finally {
                closes++
            }
        }
        assertTrue(restored)
        assertEquals(2, attempts)
        assertEquals(1, waits)
        assertEquals(1, apCommands)
        assertEquals(2, closes)
    }

    @Test fun repeatedDeferralStopsAtThreeAttempts() = runBlocking {
        var attempts = 0
        assertFalse(restoreCameraWiFiWithRetry(waitBetween = {}) {
            attempts++
            MultiviewPairing.acceptsReply(reply(byteArrayOf(0, 6)), 1202)
        })
        assertEquals(3, attempts)
    }

    @Test fun otherRejectionsAndFailedAPCommandsDoNotRetry() = runBlocking {
        for (pairingRejected in listOf(true, false)) {
            var attempts = 0
            assertFalse(restoreCameraWiFiWithRetry(waitBetween = { fail("Unexpected retry") }) {
                attempts++
                if (pairingRejected) MultiviewPairing.acceptsReply(reply(byteArrayOf(0, 3)), 1202)
                false
            })
            assertEquals(1, attempts)
        }
    }

    @Test fun approvalRequiresMatchingOpcodeSequenceAndExactReply() {
        assertTrue(MultiviewPairing.acceptsReply(reply(byteArrayOf(0, 1)), 1202))
        assertFalse(MultiviewPairing.acceptsReply(reply(byteArrayOf(0, 1)), 1203))
        assertFalse(MultiviewPairing.acceptsReply(reply(byteArrayOf(0, 1), 0x39), 1202))
        assertFalse(MultiviewPairing.acceptsReply(reply(byteArrayOf(0, 2)), 1202))
    }

    @Test fun cancellationDoesNotBecomeAReportedSuccess() = runBlocking {
        try {
            restoreCameraWiFiWithRetry(waitBetween = {}) { throw CancellationException() }
            fail("Cancellation must propagate")
        } catch (_: CancellationException) { }
    }

    @Test fun setupTriesADeferredPairingAndADroppedLinkAgain() = runBlocking {
        val failures = ArrayDeque(listOf(MultiviewFailure.PairingDeferred(), MultiviewFailure.LinkDropped()))
        val waits = mutableListOf<String>()
        val client = CameraLinkRetry.run(
            retries = { it is MultiviewFailure.PairingDeferred || it is MultiviewFailure.LinkDropped },
            wait = { retry, error -> waits += CameraLinkRetry.progress(retry, error is MultiviewFailure.PairingDeferred) },
        ) { failures.removeFirstOrNull()?.let { throw it } ?: "paired" }
        assertEquals("paired", client)
        assertEquals(
            listOf(
                "Camera is not ready to pair · trying again (2 of 3)",
                "Camera dropped Bluetooth · trying again (3 of 3)",
            ),
            waits,
        )
    }

    @Test fun aRefusedPairingIsFinal() = runBlocking {
        var attempts = 0
        try {
            CameraLinkRetry.run<Unit>({ it is MultiviewFailure.PairingDeferred }, { _, _ -> fail("Unexpected retry") }) {
                attempts++
                throw MultiviewFailure.Rejected()
            }
            fail("The refusal must reach the caller")
        } catch (_: MultiviewFailure.Rejected) { }
        assertEquals(1, attempts)
    }

    @Test fun aMissingIdentityReplyWakesCameraWiFiOnceAndAsksAgain() = runTest {
        for (wakeAnswers in listOf(true, false)) {
            val sent = mutableListOf<Int>()
            val identity = StationIdentity.read({ kind, _ ->
                sent += kind
                when {
                    kind == DjiNative.CMD_SESSION_5310 -> if (wakeAnswers) byteArrayOf(0) else throw MultiviewFailure.Timeout()
                    sent.count { it == DjiNative.CMD_GET_WIFI_SSID } == 1 -> throw MultiviewFailure.Timeout()
                    else -> byteArrayOf(0, 65, 66)
                }
            }, {})
            assertArrayEquals(byteArrayOf(0, 65, 66), identity)
            assertEquals(
                listOf(DjiNative.CMD_GET_WIFI_SSID, DjiNative.CMD_SESSION_5310, DjiNative.CMD_GET_WIFI_SSID), sent)
        }
    }

    @Test fun anIdentityRefusalIsNotAskedAgain() = runTest {
        var asked = 0
        try {
            StationIdentity.read({ _, _ -> asked++; byteArrayOf(1, 65, 66) }, {})
            fail("A refused identity stops setup")
        } catch (_: MultiviewFailure.Rejected) { }
        assertEquals(1, asked)
    }
}
