package com.opencapture.opencine.relay

/** Immutable deployed wire facts; runtime decisions never branch on an app or manufacturer. */
public class RelayWireProfile(
    public val serviceType: String,
    public val version: Int,
    public val maximumPayloadBytes: Int = 8 * 1024 * 1024,
    public val servedCameraTXTKey: String,
    public val watchableTXTKey: String,
    public val presenceTcpPort: Int? = null,
    public val jpegCodec: Int? = null,
    public val hevcCodec: Int = 1,
    public val acceptsPeerCodecDeclaration: Boolean = false,
    messageKinds: Set<Int> = CORE_MESSAGE_KINDS,
    /**
     * Additive features inside one [version]. Both sides declare it in their hello (absent means
     * 0) and a host sends a revision-gated message only to peers that declared at least that
     * revision, so an older peer, whose framing treats an unknown kind as desync, never receives
     * one. The deployed exact-[version] match stays unchanged.
     */
    public val revision: Int = 0,
) {
    public val messageKinds: Set<Int> = messageKinds.toSet()

    init {
        require(maximumPayloadBytes >= 0 && maximumPayloadBytes < Int.MAX_VALUE - 4)
        require(this.messageKinds.all { it in 0..255 })
        require(presenceTcpPort == null || presenceTcpPort in 1..65535)
        require(revision >= 0)
    }

    /** The hello `revision` this side declares: null at revision 0, keeping original hello bytes. */
    public val declaredRevision: Int? get() = revision.takeIf { it > 0 }

    /** Whether [kind] is a listed extension message rather than one of the core kinds. */
    public fun isExtensionKind(kind: Int): Boolean = kind in messageKinds && kind !in CORE_MESSAGE_KINDS

    public companion object {
        /**
         * The kinds every deployed relay wire shares: hello, state, frame, control token, join
         * refusal, control request/release and command. Any other listed kind is an extension.
         */
        public val CORE_MESSAGE_KINDS: Set<Int> = setOf(0x01, 0x02, 0x03, 0x04, 0x05, 0x10, 0x11, 0x12)

        /** Original shared monitor protocol, unchanged. */
        public val SHARED_MONITOR: RelayWireProfile =
            RelayWireProfile(
                serviceType = "_opc-mon._tcp", version = 1,
                servedCameraTXTKey = "c", watchableTXTKey = "w",
            )
    }
}

public data class RelayNetworkPolicy(
    public val includePeerToPeer: Boolean = false,
    public val prohibitsCellular: Boolean = true,
    public val keepaliveIdle: Int = 10,
    public val keepaliveInterval: Int = 5,
    public val keepaliveCount: Int = 3,
)

/** Shared handshake facts. Absent codec lists retain the exact legacy HEVC admission. */
public data class RelayPeerHello(
    public val version: Int,
    public val hostName: String,
    public val cameraName: String? = null,
    public val passcode: String? = null,
    public val codecs: List<String>? = null,
    public val watcherID: String? = null,
    /**
     * The sender's [RelayWireProfile.revision]. Null, including every hello from before the
     * field, means revision 0: that peer receives no revision-gated message.
     */
    public val revision: Int? = null,
) {
    public val acceptsHevc: Boolean get() = codecs?.contains("hevc") ?: true

    /** The revision this peer declared; 0 when it sent none. */
    public val declaredRevision: Int get() = maxOf(revision ?: 0, 0)
}

/** Only video reference-chain facts cross into common frame delivery policy. */
public data class RelayVideoDescription(
    public val codec: Int,
    public val isKeyframe: Boolean,
    public val parameterSets: List<ByteArray>?,
)

/** Real wire implementations provide typed state/readings/commands and exact SDK JSON codecs. */
public interface RelayWireCodec<State, FrameMetadata, Command> {
    public val profile: RelayWireProfile
    public fun videoDescription(metadata: FrameMetadata): RelayVideoDescription
    public fun encodeHello(hello: RelayPeerHello): ByteArray
    public fun decodeHello(payload: ByteArray): RelayPeerHello
    public fun encodeState(state: State): ByteArray
    public fun decodeState(payload: ByteArray): State
    public fun encodeCommand(command: Command): ByteArray
    public fun decodeCommand(payload: ByteArray): Command
    public fun encodeFrame(metadata: FrameMetadata, image: ByteArray): ByteArray
    public fun decodeFrame(payload: ByteArray): RelayFramePayload<FrameMetadata>
}

public data class RelayFramePayload<Metadata>(public val metadata: Metadata, public val image: ByteArray)
