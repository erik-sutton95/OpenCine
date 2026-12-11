package com.opencapture.opencine.relayruntime

import com.opencapture.opencine.relay.RelayControlWireCodec
import com.opencapture.opencine.relay.RelayFrameBlob
import com.opencapture.opencine.relay.RelayFramePayload
import com.opencapture.opencine.relay.RelayPeerHello
import com.opencapture.opencine.relay.RelayStreamFraming
import com.opencapture.opencine.relay.RelayVideoDescription
import com.opencapture.opencine.relay.RelayWireProfile
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest

/** SIMULATED sockets: revision-gated extension delivery (twin of Swift RelayRevisionExtensionTests). */
@OptIn(ExperimentalCoroutinesApi::class)
class RelayExtensionDeliveryTest {
    private val codec = Codec()
    private val look = 0x06

    @Test fun hostHelloDeclaresItsRevisionAndExtensionReachesOnlyPeersThatDeclaredIt() = runTest {
        val sockets = Sockets()
        val host = RelaySocketHost(backgroundScope, codec, "producer", "camera", sockets)
        assertTrue(host.publishExtension(look, "first".toByteArray(), minimumRevision = 1))
        assertTrue(host.start())
        val old = join(sockets, revision = null)
        val current = join(sockets, revision = 1)
        assertEquals(1, codec.decodeHello(old.payloads(1).single()).revision)
        assertTrue(old.payloads(look).isEmpty())
        assertEquals(listOf("first"), current.payloads(look).map { String(it) })

        assertTrue(host.publishExtension(look, "first".toByteArray(), minimumRevision = 1))
        assertTrue(host.publishExtension(look, "second".toByteArray(), minimumRevision = 1))
        runCurrent()
        assertEquals(listOf("first", "second"), current.payloads(look).map { String(it) })
        assertTrue(old.payloads(look).isEmpty())
        host.stop()
    }

    @Test fun refusedPeerGetsNothingAndTheValueOutlivesStopAndStart() = runTest {
        val sockets = Sockets()
        val host = RelaySocketHost(backgroundScope, codec, "producer", null, sockets)
        host.watcherPasscode = "code"
        host.publishExtension(look, "look".toByteArray(), minimumRevision = 1)
        assertTrue(host.start())
        val refused = join(sockets, revision = 1, passcode = "wrong")
        assertTrue(5 in refused.kinds())
        assertTrue(refused.payloads(look).isEmpty())
        host.stop()
        sockets.listener = Listener()
        assertTrue(host.start())
        val admitted = join(sockets, revision = 2, passcode = "code")
        assertEquals(listOf("look"), admitted.payloads(look).map { String(it) })
        host.stop()
    }

    @Test fun broadcastOwnerCarriesTheValueToEachHostItStarts() = runTest {
        val sockets = Sockets()
        val owner = RelayBroadcastOwner<Any, Int, Int, Int, Int, Boolean, String>(scope = backgroundScope, codec = codec,
            hostName = "producer", frames = { MutableSharedFlow<Int>() }, stateChanges = { MutableSharedFlow<Unit>() },
            frame = { RelayBroadcastFrame(it, byteArrayOf()) }, readState = { _, _, _ -> 1 },
            dispatch = { _, _, _ -> }, makeAnnouncement = { object : RelayBroadcastAnnouncement {
                override fun start(port: Int, servedCameraHost: String?) {}
                override fun stop() {}
            } }, sockets = sockets, frameDispatcher = StandardTestDispatcher(testScheduler))
        assertFalse(owner.publishExtension(0x02, ByteArray(0), 1))
        assertTrue(owner.publishExtension(look, "before".toByteArray(), minimumRevision = 1))
        assertTrue(owner.start(Any(), "camera", null))
        runCurrent()
        val first = join(sockets, revision = 1)
        assertEquals(listOf("before"), first.payloads(look).map { String(it) })
        assertTrue(owner.publishExtension(look, "live".toByteArray(), minimumRevision = 1))
        runCurrent()
        assertEquals(listOf("before", "live"), first.payloads(look).map { String(it) })
        owner.stop()
        runCurrent()
        sockets.listener = Listener()
        assertTrue(owner.start(Any(), "camera", null))
        runCurrent()
        val next = join(sockets, revision = 1)
        assertEquals(listOf("live"), next.payloads(look).map { String(it) })
        owner.stop()
    }

    @Test fun coreAndUnlistedKindsCannotBePublished() = runTest {
        val host = RelaySocketHost(backgroundScope, codec, "producer", null, Sockets())
        assertFalse(host.publishExtension(0x02, ByteArray(0), 1))
        assertFalse(host.publishExtension(0x07, ByteArray(0), 1))
        assertFalse(host.publishExtension(look, ByteArray(0), 0))
    }

    @Test fun clientDeclaresItsRevisionAndSurfacesExtensions() = runTest {
        val factory = Sockets()
        val socket = Socket()
        factory.connections.send(socket)
        val client = RelaySocketClient(backgroundScope, codec, factory)
        val events = mutableListOf<RelayClientEvent<Int, Int, Boolean, String>>()
        backgroundScope.launch { client.events.collect { events += it } }
        client.connect("host", 5555, RelayPeerHello(2, "watcher", revision = codec.profile.declaredRevision))
        runCurrent()
        assertEquals(1, codec.decodeHello(socket.payloads(1).single()).revision)
        socket.input.send(message(1, codec.encodeHello(RelayPeerHello(2, "producer", revision = 1))) +
            message(look, byteArrayOf(4, 2)))
        runCurrent()
        assertEquals(1, (events[0] as RelayClientEvent.Connected).hello.revision)
        val received = events.filterIsInstance<RelayClientEvent.ExtensionReceived>().single()
        assertEquals(look, received.kind)
        assertContentEquals(byteArrayOf(4, 2), received.payload)
        assertEquals(client.currentSource, received.source)
        client.stop()
    }

    private suspend fun kotlinx.coroutines.test.TestScope.join(sockets: Sockets, revision: Int?, passcode: String? = null): Socket {
        val socket = Socket()
        sockets.listener.incoming.send(socket)
        runCurrent()
        socket.input.send(message(1, codec.encodeHello(RelayPeerHello(2, "viewer", passcode = passcode, revision = revision))))
        runCurrent()
        return socket
    }
    private fun message(kind: Int, payload: ByteArray = ByteArray(0)): ByteArray = RelayStreamFraming.encode(kind, payload)
    private fun decoded(bytes: ByteArray): RelayStreamFraming.Decoded = assertNotNull(RelayStreamFraming.decode(bytes, codec.profile))
    private inner class Socket : RelayDuplex {
        val input = Channel<ByteArray>(Channel.UNLIMITED)
        val writes = mutableListOf<ByteArray>()
        var closed = false
        override suspend fun receive(maximumBytes: Int): ByteArray? = input.receiveCatching().getOrNull()
        override suspend fun write(bytes: ByteArray) { check(!closed); writes += bytes.copyOf() }
        override fun close() { closed = true; input.close() }
        fun kinds(): List<Int> = writes.map { decoded(it).kind }
        fun payloads(kind: Int): List<ByteArray> = writes.map(::decoded).filter { it.kind == kind }.map { it.payload }
    }
    private class Listener : RelaySocketListener {
        override val port: Int = 5555
        val incoming = Channel<RelayDuplex>(Channel.UNLIMITED)
        override suspend fun accept(): RelayDuplex = incoming.receive()
        override fun close() { incoming.close() }
    }
    private class Sockets : RelaySocketFactory {
        var listener = Listener()
        val connections = Channel<RelayDuplex>(Channel.UNLIMITED)
        override fun listen(preferredPort: Int): RelaySocketListener = listener
        override suspend fun connect(host: String, port: Int, timeoutMillis: Int): RelayDuplex = connections.receive()
    }
    /** A wire that stepped to revision 1 and lists one extension kind. */
    private class Codec : RelayControlWireCodec<Int, Int, Int, Boolean, String> {
        override val profile: RelayWireProfile = RelayWireProfile("_revised._tcp", 2, servedCameraTXTKey = "ch",
            watchableTXTKey = "w", messageKinds = RelayWireProfile.CORE_MESSAGE_KINDS + 0x06, revision = 1)
        override fun videoDescription(metadata: Int): RelayVideoDescription = RelayVideoDescription(0, true, null)
        override fun encodeHello(hello: RelayPeerHello): ByteArray =
            "${hello.version}|${hello.hostName}|${hello.passcode.orEmpty()}|${hello.revision ?: ""}".toByteArray()
        override fun decodeHello(payload: ByteArray): RelayPeerHello {
            val fields = payload.toString(Charsets.UTF_8).split('|')
            require(fields.size == 4)
            return RelayPeerHello(fields[0].toInt(), fields[1], passcode = fields[2].ifEmpty { null },
                revision = fields[3].ifEmpty { null }?.toInt())
        }
        override fun encodeState(state: Int): ByteArray = byteArrayOf(state.toByte())
        override fun decodeState(payload: ByteArray): Int = payload.single().toInt()
        override fun encodeCommand(command: Int): ByteArray = byteArrayOf(command.toByte())
        override fun decodeCommand(payload: ByteArray): Int = payload.single().toInt()
        override fun encodeFrame(metadata: Int, image: ByteArray): ByteArray = RelayFrameBlob.encode(byteArrayOf(metadata.toByte()), image)
        override fun decodeFrame(payload: ByteArray): RelayFramePayload<Int> = RelayFrameBlob.decode(payload).let {
            RelayFramePayload(it.metadata.single().toInt(), it.image)
        }
        override fun encodeControl(holderName: String, holderIsRecipient: Boolean): ByteArray = byteArrayOf((if (holderIsRecipient) 1 else 0).toByte())
        override fun decodeControl(payload: ByteArray): Boolean = payload.single() == 1.toByte()
        override fun holderIsRecipient(control: Boolean): Boolean = control
        override fun encodeDenied(reason: String, passcodeRequired: Boolean): ByteArray = reason.toByteArray()
        override fun decodeDenied(payload: ByteArray): String = payload.toString(Charsets.UTF_8)
    }
}
