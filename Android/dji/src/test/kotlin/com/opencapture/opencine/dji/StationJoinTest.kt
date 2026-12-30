package com.opencapture.opencine.dji

import com.opencapture.opencine.core.StationVerifyFinal
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class StationJoinTest {
    private val identity = byteArrayOf(0, 5, 'O'.code.toByte(), 's'.code.toByte())

    /** Core decisions reduced to the captured replies these tests script. */
    private val decide: (String, String) -> String? = { kind, json ->
        when (kind) {
            "stationDecision" -> when {
                json.contains("\"0001\"") -> "alreadyStation"
                // AP, or an unrecognized `00 xx` role (Pocket 4 Pro `00 08`): switch and verify.
                Regex("\"reply\":\"00[0-9a-f]{2}\"").containsMatchIn(json) -> "setAndVerify"
                else -> "reject"
            }
            "acceptsSetter" -> (json.contains("\"00\"") || json.contains("\"0000\"")).toString()
            "joinDecision" -> if (json.contains("\"00\"")) "connected" else "rejected"
            else -> null
        }
    }

    private fun join(hotspot: Boolean = false, probe: Boolean = false, joinRefusal: String? = null) = StationJoin(
        ssid = "Studio", password = "password", hotspot = hotspot, hasPreview = true,
        missingRoleQueryE0 = false, probeExistingStation = probe, joinRefusal = joinRefusal,
        policy = StationJoin.Policy(maximumAttempts = 3, prepareSettleMs = 0, replyTimeoutMs = 1, retryDelayMs = 0),
        decide = decide,
    )

    private class Camera(
        var role: String = "0000",
        val joinReplies: MutableList<String?> = mutableListOf("00"),
        /** Role readbacks after the switch, before the camera reports its new role. */
        val switching: MutableList<String> = mutableListOf(),
    ) {
        val sent = mutableListOf<Int>()
        private var switched = false

        suspend fun exchange(kind: Int, extra: String?): ByteArray {
            sent += kind
            return when (kind) {
                DjiNative.CMD_MULTICAM_WIFI_WORK_MODE ->
                    bytes(if (switched && switching.isNotEmpty()) switching.removeAt(0) else role)
                DjiNative.CMD_MULTICAM_STATION_MODE -> {
                    switched = true
                    role = if (extra == "1") "0001" else "0000"
                    bytes("0000")
                }
                DjiNative.CMD_MULTICAM_JOIN -> joinReplies.removeAt(0)?.let(::bytes)
                    ?: withTimeout(1) { kotlinx.coroutines.delay(1_000); ByteArray(0) }
                else -> error("unexpected $kind")
            }
        }

        private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
    }

    @Test
    fun movesTheCameraToStationAndJoins() = runBlocking {
        val camera = Camera()
        val statuses = mutableListOf<String>()
        val outcome = join().run(
            identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = { camera.sent += it },
            status = { statuses += it }, hotspotReady = { false }, verifyOnNetwork = { error("not probed") },
            sleep = {},
        )
        assertEquals(StationJoin.Outcome.JOINED, outcome)
        assertEquals(
            listOf(
                DjiNative.CMD_MULTICAM_VIDEO_MODE, DjiNative.CMD_MULTICAM_WIFI_WORK_MODE,
                DjiNative.CMD_MULTICAM_STATION_MODE, DjiNative.CMD_MULTICAM_WIFI_WORK_MODE, DjiNative.CMD_MULTICAM_JOIN,
            ),
            camera.sent,
        )
        assertEquals("Joining Wi-Fi · attempt 1 of 3", statuses.last())
    }

    /** Pocket 4 Pro answered the role getter with `00 08` on 2026-11-21. */
    @Test
    fun unrecognizedRoleIsSwitchedAndWaitsForStation() = runBlocking {
        val camera = Camera(role = "0008", switching = mutableListOf("0008"))
        val lines = mutableListOf<String>()
        val outcome = join().run(
            identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = { camera.sent += it },
            status = {}, hotspotReady = { false }, verifyOnNetwork = { error("not probed") },
            log = { lines += it }, sleep = {},
        )
        assertEquals(StationJoin.Outcome.JOINED, outcome)
        assertEquals(
            listOf(
                DjiNative.CMD_MULTICAM_VIDEO_MODE, DjiNative.CMD_MULTICAM_WIFI_WORK_MODE,
                DjiNative.CMD_MULTICAM_STATION_MODE, DjiNative.CMD_MULTICAM_WIFI_WORK_MODE,
                DjiNative.CMD_MULTICAM_WIFI_WORK_MODE, DjiNative.CMD_MULTICAM_JOIN,
            ),
            camera.sent,
        )
        assertTrue(lines.any { "00 08" in it && "unrecognized" in it })
    }

    @Test
    fun unrecognizedRoleThatNeverReachesStationFails() {
        val stuck = Camera(role = "0008", switching = MutableList(6) { "0008" })
        assertFailsWith<StationJoin.Failure.RoleStarting> {
            runBlocking {
                join().run(identity, exchange = { k, e, _ -> stuck.exchange(k, e) }, send = {}, status = {},
                    hotspotReady = { false }, verifyOnNetwork = { false }, sleep = {})
            }
        }
        assertFalse(DjiNative.CMD_MULTICAM_JOIN in stuck.sent)
        // Any other readback is not a move toward station role.
        val drifted = Camera(role = "0008", switching = mutableListOf("0002"))
        assertFailsWith<StationJoin.Failure.Rejected> {
            runBlocking {
                join().run(identity, exchange = { k, e, _ -> drifted.exchange(k, e) }, send = {}, status = {},
                    hotspotReady = { false }, verifyOnNetwork = { false }, sleep = {})
            }
        }
    }

    @Test
    fun lostJoinReplyIsVerifiedOnTheNetworkInsteadOfFailing() = runBlocking {
        val camera = Camera(joinReplies = mutableListOf(null, null))
        var probes = 0
        val outcome = join().run(
            identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = {},
            status = {}, hotspotReady = { false }, verifyOnNetwork = { ++probes == 2 }, sleep = {},
        )
        assertEquals(StationJoin.Outcome.VERIFIED, outcome)
        assertEquals(2, probes)
    }

    @Test
    fun aFinalVerifyEndsTheJoinWhenItsReplyIsLost() {
        val camera = Camera(joinReplies = mutableListOf(null, null, null))
        var verifies = 0
        assertFailsWith<StationVerifyFinal> {
            runBlocking {
                join().run(
                    identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = { camera.sent += it },
                    status = {}, hotspotReady = { false },
                    verifyOnNetwork = {
                        verifies += 1
                        throw StationVerifyFinal(IllegalStateException("already a member"))
                    },
                    sleep = {},
                )
            }
        }
        assertEquals(1, verifies, "the camera is not joined again")
        assertEquals(1, camera.sent.count { it == DjiNative.CMD_MULTICAM_JOIN })
    }

    @Test
    fun savedSetupProbesACameraAlreadyInStationRoleBeforeRejoining() = runBlocking {
        val camera = Camera(role = "0001")
        val outcome = join(probe = true).run(
            identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = {},
            status = {}, hotspotReady = { false }, verifyOnNetwork = { true }, sleep = {},
        )
        assertEquals(StationJoin.Outcome.VERIFIED, outcome)
        assertFalse(DjiNative.CMD_MULTICAM_JOIN in camera.sent)
    }

    @Test
    fun hotspotThatNeverAppearsFailsAfterTheJoin() {
        val camera = Camera()
        assertFailsWith<StationJoin.Failure.HotspotUnavailable> {
            runBlocking {
                join(hotspot = true).run(
                    identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = {},
                    status = {}, hotspotReady = { false }, verifyOnNetwork = { false }, sleep = {},
                )
            }
        }
    }

    @Test
    fun rejectedJoinAndBadIdentityFail() {
        assertFailsWith<StationJoin.Failure.JoinRejected> {
            runBlocking {
                val camera = Camera(joinReplies = mutableListOf("01"))
                join().run(identity, exchange = { k, e, _ -> camera.exchange(k, e) }, send = {}, status = {},
                    hotspotReady = { false }, verifyOnNetwork = { false }, sleep = {})
            }
        }
        assertFailsWith<StationJoin.Failure.Rejected> {
            runBlocking {
                join().run(byteArrayOf(1, 2, 3), exchange = { _, _, _ -> ByteArray(0) }, send = {}, status = {},
                    hotspotReady = { false }, verifyOnNetwork = { false }, sleep = {})
            }
        }
        // A lost reply surfaces as TimeoutCancellationException in the session's waitFrame.
        assertFailsWith<StationJoin.Failure.JoinSilent> {
            runBlocking {
                val camera = Camera(joinReplies = mutableListOf(null, null, null))
                join().run(identity, exchange = { k, e, _ -> camera.exchange(k, e) }, send = {}, status = {},
                    hotspotReady = { false }, verifyOnNetwork = { false }, sleep = {})
            }
        }
    }

    /** A camera whose Wi-Fi limits are known says what to check; never on the phone's hotspot. */
    @Test
    fun aRefusedNetworkNamesTheCamerasLimits() = runBlocking {
        for (hotspot in listOf(false, true)) {
            val camera = Camera(joinReplies = mutableListOf("01ff"))
            val failure = assertFailsWith<StationJoin.Failure.JoinRejected> {
                join(hotspot = hotspot, joinRefusal = "It needs 2.4 GHz").run(
                    identity, exchange = { kind, extra, _ -> camera.exchange(kind, extra) }, send = {},
                    status = {}, hotspotReady = { true }, verifyOnNetwork = { false }, sleep = {},
                )
            }
            assertEquals(!hotspot, failure.message == "It needs 2.4 GHz")
        }
    }
}
