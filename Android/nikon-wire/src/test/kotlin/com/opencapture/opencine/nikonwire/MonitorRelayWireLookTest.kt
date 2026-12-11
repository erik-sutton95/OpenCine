package com.opencapture.opencine.nikonwire

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.json.JSONObject

class MonitorRelayWireLookTest {
    /** The Swift `NikonMonitorRelayLookTests.vector`: both platforms decode these exact bytes. */
    private val vector: ByteArray = run {
        val header = """{"builtIn":"Mono","name":"Mono","size":2}""".toByteArray(Charsets.UTF_8)
        val cube = ByteBuffer.allocate(24 * 4).order(ByteOrder.LITTLE_ENDIAN)
        for (index in 0 until 24) cube.putFloat(index / 23f)
        byteArrayOf(0, 0, 0, header.size.toByte()) + header + cube.array()
    }

    @Test fun revisionOneAddsTheLookKindWithoutChangingTheVersion() {
        assertEquals(2, MonitorRelayWire.VERSION)
        assertEquals(1, MonitorRelayWire.REVISION)
        assertEquals(1, MonitorRelayWire.LOOK_REVISION)
        assertEquals(0x06, MonitorRelayWire.Kind.LOOK)
        assertEquals(setOf(0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x10, 0x11, 0x12), MonitorRelayWire.Kind.all)
    }

    @Test fun helloRevisionIsOptionalBothWays() {
        val old = MonitorRelayWire.Hello.fromJson(JSONObject("""{"version":2,"hostName":"Old","cameraName":"Z 6III"}"""))
        assertNull(old.revision)
        assertFalse(MonitorRelayWire.Hello(2, "Old", null).toJson().has("revision"))
        val declared = MonitorRelayWire.Hello(2, "New", null, revision = 1).toJson()
        assertEquals(1, MonitorRelayWire.Hello.fromJson(declared).revision)
    }

    @Test fun pinnedVectorDecodesToTheBuiltInLookAndItsCube() {
        val look = MonitorRelayWire.Look.decode(vector)
        assertEquals("Mono", look.builtInId)
        assertEquals("Mono", look.name)
        assertFalse(look.isOff)
        assertEquals(2, look.cubeSize)
        assertContentEquals(FloatArray(24) { it / 23f }, look.cube)
        assertEquals(look, MonitorRelayWire.Look.decode(look.encode()))
    }

    @Test fun offAndCustomLooksRoundTrip() {
        val off = MonitorRelayWire.Look.OFF.encode()
        assertEquals("{}", String(off, 4, off.size - 4, Charsets.UTF_8))
        assertTrue(MonitorRelayWire.Look.decode(off).isOff)
        val rgb = FloatArray(3 * 27) { it / 80f }
        val custom = MonitorRelayWire.Look(null, "Show LUT", 3, rgb)
        val decoded = MonitorRelayWire.Look.decode(custom.encode())
        assertEquals(custom, decoded)
        assertNull(decoded.builtInId)
        val nameOnly = MonitorRelayWire.Look("N-Log→709", "N-Log→709", null, null)
        assertEquals(nameOnly, MonitorRelayWire.Look.decode(nameOnly.encode()))
    }

    @Test fun malformedPayloadsAreRefused() {
        fun payload(header: String, cubeBytes: Int): ByteArray {
            val json = header.toByteArray(Charsets.UTF_8)
            return byteArrayOf(0, 0, 0, json.size.toByte()) + json + ByteArray(cubeBytes)
        }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(byteArrayOf(0, 0)) }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(byteArrayOf(0, 0, 0, 9, 1)) }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(payload("nope", 0)) }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(payload("""{"name":"X","size":2}""", 95)) }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(payload("""{"name":"X","size":65}""", 0)) }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(payload("""{"size":2}""", 96)) }
        assertFailsWith<IllegalArgumentException> { MonitorRelayWire.Look.decode(payload("""{"name":"X"}""", 4)) }
    }
}
