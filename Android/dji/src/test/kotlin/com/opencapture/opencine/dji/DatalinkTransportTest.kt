package com.opencapture.opencine.dji

import com.opencapture.opencine.dji.DatalinkTransport.Registration.Acknowledge
import com.opencapture.opencine.dji.DatalinkTransport.Registration.Command
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class DatalinkTransportTest {
    private val ack = byteArrayOf(15, -128, 1, 0, 0, 0, 0, -114, 1, 0, 0, 0, 0, 0, 0)
    private val window = byteArrayOf(
        0x22, -128, -73, 0x11, -72, -1, 1, 0x42,
        -16, -1, -40, -87, 0, 0, 0, 0,
        -8, -1, -8, -1, 0, 0, 0, 0,
        -96, -35, -96, -35, 0, 0, 0, 0, 0, 0,
    )

    @Test fun duplicateHandshakeCannotRestartRegistrationOrRewindTheStream() {
        for (telemetryFirst in listOf(true, false)) {
            val link = DatalinkTransport(1, 0x1234, 0xb880, identityOnly = false)
            assertEquals(0, link.probe())
            link.receive(if (telemetryFirst) window else ack)
            assertNull(link.windows())
            assertTrue(link.registration(emptyList()).isEmpty())
            link.receive(if (telemetryFirst) ack else window)
            assertNull(link.probe())
            assertEquals(DatalinkHandshakeAdmission.Windows(0xa9d8, 0xfff8, 0xdda0), link.windows())
            assertEquals(
                listOf(
                    Command(DjiNative.CMD_APP_DEVICE_INFO), Acknowledge,
                    Command(DjiNative.CMD_APP_PRESENCE), Acknowledge,
                    Command(DjiNative.CMD_GIMBAL_INIT), Acknowledge,
                    Command(DjiNative.CMD_SUBSCRIBE, "camcap_fov\u001f27103"), Acknowledge,
                ),
                link.registration(listOf("camcap_fov")),
            )
            assertEquals(DatalinkTransport.Stamp(0xfff8, 0xa000, 1), link.command())
            link.receive(ack)
            link.receive(window)
            assertTrue(link.registration(emptyList()).isEmpty())
            assertEquals(DatalinkTransport.Stamp(0, 0xa001, 2), link.command())
            assertTrue(link.armVideo())
            assertFalse(link.armVideo())
            link.receive(byteArrayOf(8, -128, 1, 0, 0, 0, 3, -118))
            link.receive(byteArrayOf(8, -128, 1, 0, 0, 0, 2, -117))
            link.receive(window)
            link.receive(ByteArray(80).also { it[6] = 1; it[18] = 8 })
            assertEquals(DatalinkHandshakeAdmission.Windows(0, 0, 0xdda0), link.windows())
        }
    }

    @Test fun stationSendsOnlyTheIdentityQueryUntilVerified() {
        val link = DatalinkTransport(2, 1, 8, identityOnly = true)
        link.receive(ack)
        link.receive(window)
        assertTrue(link.registration(emptyList()).isEmpty())
        assertNull(link.command())
        assertNull(link.command(DjiNative.CMD_LIVE_VIEW_ENABLE))
        assertFalse(link.armVideo())
        val video = byteArrayOf(8, -128, 1, 0, 0, 0, 2, -117)
        assertEquals(false, link.receive(video))
        assertEquals(0xa000, link.command(DjiNative.CMD_GET_WIFI_SSID)?.duml)
        link.verifyIdentity()
        assertTrue(link.registration(emptyList()).isNotEmpty())
        assertEquals(DatalinkTransport.Stamp(0, 0xa001, 2), link.command())
        assertTrue(link.armVideo())
        assertEquals(true, link.receive(video))
        link.noteEnable(LiveViewDispatch(42) { false })
        assertFalse(link.enabled)
        link.noteEnable(LiveViewDispatch(43) { true })
        assertTrue(link.enabled)
        link.retire()
        assertNull(link.receive(window))
        assertNull(link.windows())
        assertNull(link.command(DjiNative.CMD_GET_WIFI_SSID))
        assertFalse(link.enabled)
    }
}
