package com.opencapture.opencine.dji

/** One UDP bind. RX publishes the command seed and ACK windows together. TX
 * consumes stamps under the same monitor, but never holds it during socket IO. */
internal class DatalinkTransport(
    val epoch: Long,
    val sessionId: Int,
    val baseSeq: Int,
    private val identityOnly: Boolean,
) {
    private enum class Phase { PROBING, AWAITING_IDENTITY, VERIFIED, REGISTERED, STREAMING, RETIRING }
    data class Stamp(val udp: Int, val duml: Int, val counter: Int)

    sealed interface Registration {
        data class Command(val kind: Int, val extra: String? = null) : Registration
        data object Acknowledge : Registration
    }

    private val handshake = DatalinkHandshakeAdmission().apply { reset(epoch) }
    @Volatile private var phase = Phase.PROBING
    private var udpSeq = 0
    private var dumlSeq = 0xA000
    private var counter = 0
    @Volatile var inbound = 0
        private set
    @Volatile var enabled = false
        private set

    val negotiated: Boolean get() = phase != Phase.PROBING && phase != Phase.RETIRING
    val streaming: Boolean get() = phase == Phase.STREAMING
    @Synchronized fun evidence() = handshake.evidence()

    /** Snapshot the video gate with this packet. A concurrent arm must not
     * admit a pre-registration GOP. A retired bind rejects the entire packet. */
    @Synchronized fun receive(bytes: ByteArray): Boolean? {
        if (phase == Phase.RETIRING) return null
        inbound++
        handshake.receive(bytes, epoch)
        if (phase == Phase.PROBING) {
            handshake.initialCommandSequence()?.let {
                udpSeq = it
                phase = if (identityOnly) Phase.AWAITING_IDENTITY else Phase.VERIFIED
            }
        }
        return streaming
    }

    @Synchronized fun windows(): DatalinkHandshakeAdmission.Windows? =
        if (negotiated) handshake.windows() else null

    @Synchronized fun probe(): Int? {
        if (phase != Phase.PROBING) return null
        return takeUdpSequence()
    }

    @Synchronized fun verifyIdentity() {
        if (phase == Phase.AWAITING_IDENTITY) phase = Phase.VERIFIED
    }

    /** The same ordered burst for a normal open and a verified station.
     * Each ACK samples the receive windows at the time it is written. */
    @Synchronized fun registration(subscriptionKeys: List<String>): List<Registration> {
        if (phase != Phase.VERIFIED) return emptyList()
        phase = Phase.REGISTERED
        return buildList {
            add(Registration.Command(DjiNative.CMD_APP_DEVICE_INFO))
            add(Registration.Acknowledge)
            add(Registration.Command(DjiNative.CMD_APP_PRESENCE))
            add(Registration.Acknowledge)
            add(Registration.Command(DjiNative.CMD_GIMBAL_INIT))
            add(Registration.Acknowledge)
            subscriptionKeys.forEachIndexed { index, key ->
                add(Registration.Command(DjiNative.CMD_SUBSCRIBE, "$key\u001f${0x69DFL + index}"))
            }
            add(Registration.Acknowledge)
        }
    }

    @Synchronized fun armVideo(): Boolean {
        if (phase != Phase.REGISTERED) return false
        phase = Phase.STREAMING
        return true
    }

    @Synchronized fun noteEnable(receipt: LiveViewDispatch) {
        if (streaming && receipt.isCurrent) enabled = true
    }

    @Synchronized fun command(kind: Int? = null): Stamp? {
        when (phase) {
            Phase.AWAITING_IDENTITY -> if (kind != DjiNative.CMD_GET_WIFI_SSID) return null
            Phase.REGISTERED, Phase.STREAMING -> Unit
            else -> return null
        }
        counter = (counter + 1) and 0xFF
        val stamp = Stamp(takeUdpSequence(), dumlSeq, counter)
        dumlSeq = (dumlSeq + 1) and 0xFFFF
        return stamp
    }

    @Synchronized fun retire() {
        phase = Phase.RETIRING
        enabled = false
    }

    private fun takeUdpSequence(): Int = udpSeq.also { udpSeq = (it + 8) and 0xFFFF }
}

/** Publish the TCP poke and ephemeral UDP endpoint as one network generation.
 * A replacement Network immediately hides both, even during reassociation grace.
 * The owner still retains the stale resources until TX tears them down. */
internal class DatalinkNetwork<T : AutoCloseable, U : AutoCloseable>(private val current: () -> Long?) {
    private data class Binding<T, U>(val generation: Long, val tcp: T?, val udp: U?)
    @Volatile private var binding: Binding<T, U>? = null

    private val active get() = binding?.takeIf { it.generation == current() }
    val udp: U? get() = active?.udp
    val tcp: T? get() = active?.tcp

    private fun checked(expected: Long): Binding<T, U> {
        val installed = binding
        if (expected != current() || (installed != null && installed.generation != expected)) {
            throw DatalinkHandshakeException("camera network changed")
        }
        return installed ?: Binding(expected, null, null)
    }

    @Synchronized fun bindTcp(expected: Long, socket: T) {
        val previous = checked(expected)
        binding = previous.copy(tcp = socket)
        closePoke(previous.tcp)
    }

    @Synchronized fun bindUdp(expected: Long, endpoint: U) {
        val previous = checked(expected)
        check(previous.udp == null)
        binding = previous.copy(udp = endpoint)
    }

    @Synchronized fun discardUdp(keepPoke: Boolean) {
        val old = binding ?: return
        val keep = keepPoke && old.generation == current() && old.tcp != null
        binding = if (keep) old.copy(udp = null) else null
        old.udp?.close()
        if (!keep) closePoke(old.tcp)
    }

    private fun closePoke(socket: T?) {
        // A failed close on the retired socket cannot revoke its replacement.
        try { socket?.close() } catch (_: java.io.IOException) { }
    }
}
