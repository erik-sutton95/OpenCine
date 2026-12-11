package com.opencapture.opencine.nikon

import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * A4-45: the typed connect failure the Swift session layer sends (`AndroidConnectFailure`, pinned
 * to the same table by `AndroidConnectFailureWireTests.swift`).
 */
class CameraConnectionFailureTest {
    @Test
    fun `the wire codes are the Swift AndroidConnectFailure table`() {
        assertEquals(
            listOf(
                "OTHER=0", "REJECTED_INITIATOR=1", "BUSY=2", "CONNECTION_CLOSED=3", "TIMEOUT=4",
                "PAIRING_CHALLENGE_UNAVAILABLE=5", "SAVED_PROFILE_REQUIRED=6", "NON_NUMERIC_HOST=7",
                "UNREACHABLE=8", "CAMERA_SILENT=9", "CAMERA_RECORDING=10",
            ),
            CameraConnectionFailure.entries.map { "$it=${it.wireCode}" },
        )
        for (failure in CameraConnectionFailure.entries) {
            assertEquals(failure, CameraConnectionFailure.fromWire(failure.wireCode))
        }
        assertEquals(CameraConnectionFailure.OTHER, CameraConnectionFailure.fromWire(99))
    }

    /** The opt-in automatic report carries a closed incident class, never the message. */
    @Test
    fun `each failure maps to its incident class`() {
        assertEquals(
            listOf(
                "OTHER=other", "REJECTED_INITIATOR=rejectedInitiator", "BUSY=busy",
                "CONNECTION_CLOSED=connectionClosed", "TIMEOUT=timeout",
                "PAIRING_CHALLENGE_UNAVAILABLE=pairingUnavailable",
                "SAVED_PROFILE_REQUIRED=savedProfileRequired", "NON_NUMERIC_HOST=other",
                "UNREACHABLE=unreachable", "CAMERA_SILENT=cameraSilent", "CAMERA_RECORDING=other",
            ),
            CameraConnectionFailure.entries.map { "$it=${it.incidentFailure.wire}" },
        )
    }

    /** iOS `isSavedProfileUnavailable`: one fresh pairing is the remedy for exactly these. */
    @Test
    fun `a saved profile is unavailable after a refusal, a required pairing or a hang up`() {
        assertEquals(
            setOf(
                CameraConnectionFailure.REJECTED_INITIATOR,
                CameraConnectionFailure.SAVED_PROFILE_REQUIRED,
                CameraConnectionFailure.CONNECTION_CLOSED,
            ),
            CameraConnectionFailure.entries.filter { it.savedProfileUnavailable }.toSet(),
        )
    }
}
