package com.opencapture.opencine.relay

import java.util.UUID

/** Captured from the actual native producer, checked around every runtime suspension. */
public class RelayFrameAdmission(public val isCurrent: () -> Boolean)

public object RelayJoinPolicy {
    public data class Refusal(public val reason: String, public val passcodeRequired: Boolean)

    public fun refusal(
        hello: RelayPeerHello,
        profile: RelayWireProfile,
        requiredPasscode: String,
        versionMismatchReason: String,
        passcodeReason: String = "This broadcast asks for a passcode.",
        requiresVersionMatch: Boolean = true,
    ): Refusal? {
        if (requiresVersionMatch && hello.version != profile.version) return Refusal(versionMismatchReason, false)
        val required = normalizedPasscode(requiredPasscode)
        if (required.isNotEmpty() && hello.passcode?.let(::normalizedPasscode) != required) {
            return Refusal(passcodeReason, true)
        }
        return null
    }

    /**
     * Both sides of a join compare passcodes without surrounding whitespace: the same trim as the
     * watcher passcode rule (monitor-ui `MonitorWatcherPasscodeRule.normalized`) and Swift's
     * `whitespacesAndNewlines`.
     */
    public fun normalizedPasscode(code: String): String = code.trim { ch ->
        ch in '\u0009'..'\u000D' || ch == '\u0085' || when (Character.getType(ch).toByte()) {
            Character.SPACE_SEPARATOR, Character.LINE_SEPARATOR, Character.PARAGRAPH_SEPARATOR -> true
            else -> false
        }
    }
}

/** Confined by the runtime owner; one slow peer never consumes another peer's capacity. */
public class RelayPeerDelivery(public var authorized: Boolean = false) {
    public enum class FrameDecision { SEND, UNAVAILABLE, WRONG_CODEC, SATURATED, NEEDS_KEYFRAME }
    public var closing: Boolean = false
    public var acceptsHevc: Boolean = true
    public var needsKeyframe: Boolean = true
    public var inFlightFrames: Int = 0
    public var inFlightStates: Int = 0
        private set

    public fun admitFrame(isHevc: Boolean, isKeyframe: Boolean, depth: Int, jpegOnly: Boolean = false): FrameDecision {
        if (!authorized || closing) return FrameDecision.UNAVAILABLE
        if ((isHevc && !acceptsHevc) || (jpegOnly && acceptsHevc)) return FrameDecision.WRONG_CODEC
        if (inFlightFrames >= depth) {
            needsKeyframe = true
            return FrameDecision.SATURATED
        }
        if (needsKeyframe && !isKeyframe) return FrameDecision.NEEDS_KEYFRAME
        needsKeyframe = false
        inFlightFrames += 1
        return FrameDecision.SEND
    }

    public fun completeFrame(): Unit { inFlightFrames = (inFlightFrames - 1).coerceAtLeast(0) }
    public fun readyForFrame(depth: Int): Boolean = authorized && !closing && inFlightFrames < depth
    public fun admitState(maximumInFlight: Int = 1): Boolean {
        if (!authorized || closing || inFlightStates >= maximumInFlight) return false
        inFlightStates += 1
        return true
    }
    public fun completeState(): Unit { inFlightStates = (inFlightStates - 1).coerceAtLeast(0) }
}

/** A start/stop or actual producer replacement changes identity, including ABA reentry. */
public class RelayConnectionLifetime {
    public var token: UUID = UUID.randomUUID()
        private set
    public var active: Boolean = false
        private set

    public fun begin(): UUID { token = UUID.randomUUID(); active = true; return token }
    public fun retire(): Unit { token = UUID.randomUUID(); active = false }
    public fun admits(candidate: UUID): Boolean = active && token == candidate
}

/** Host control carries source/peer/lease admission instead of guessing from names or addresses. */
public class RelayHostControl(private val windowMillis: Long = RelayParkedControlLease.DEFAULT_WINDOW_MILLIS) {
    public data class Admission(public val source: UUID, public val peer: UUID, public val revision: Long)
    /** Identifies this request occurrence, including a repeat from the same peer. */
    public data class PendingRequest(public val source: UUID, public val peer: UUID, public val requestRevision: Long)
    private data class Peer(val name: String, val watcherID: String?, val authorized: Boolean)
    public var source: UUID = UUID.randomUUID()
        private set
    public var revision: Long = 0
        private set
    public var requestRevision: Long = 0
        private set
    // A pending prompt is independent of the current command lease.
    private sealed interface Authority {
        data object Local : Authority
        class Held(val peer: UUID) : Authority
        class Parked(val name: String, val lease: RelayParkedControlLease) : Authority
    }
    private var authority: Authority = Authority.Local
    private val peers = mutableMapOf<UUID, Peer>()
    public var pendingRequest: PendingRequest? = null
        private set
    public val holder: UUID? get() = (authority as? Authority.Held)?.peer
    public val holderName: String? get() = when (val current = authority) {
        Authority.Local -> null
        is Authority.Held -> peers[current.peer]?.name
        is Authority.Parked -> current.name
    }
    public val pending: UUID? get() = pendingRequest?.peer
    public val pendingName: String? get() = peers[pending]?.name
    public val pendingRequestRevision: Long? get() = pendingRequest?.requestRevision
    public fun admits(request: PendingRequest): Boolean =
        pendingRequest == request && peers[request.peer]?.authorized == true

    private fun transition(next: Authority) {
        authority = next
        revision += 1
    }
    public fun resetSource(): Unit {
        source = UUID.randomUUID()
        peers.clear()
        reclaim()
    }
    public fun register(id: UUID, name: String, authorized: Boolean): Unit {
        if (holder == id) reclaim()
        if (pending == id) pendingRequest = null
        peers[id] = Peer(name, null, authorized)
    }
    public fun introduce(id: UUID, hello: RelayPeerHello, authorized: Boolean, nowMillis: Long): Boolean {
        if (id !in peers) return false
        peers[id] = Peer(hello.hostName, hello.watcherID, authorized)
        if (!authorized) {
            if (pending == id) pendingRequest = null
            if (holder == id) reclaim()
            return false
        }
        val parked = authority as? Authority.Parked ?: return false
        val watcherID = hello.watcherID ?: return false
        if (parked.lease.parkedWatcherID(nowMillis) != watcherID) return false
        transition(Authority.Held(id))
        return true
    }
    public fun request(id: UUID, allowsControl: Boolean): Boolean {
        if (!allowsControl || peers[id]?.authorized != true) return false
        requestRevision += 1
        pendingRequest = PendingRequest(source, id, requestRevision)
        return true
    }
    public fun grantPending(): Boolean = pendingRequest?.let { grantPending(it) } ?: false
    public fun grantPending(request: PendingRequest): Boolean {
        if (!admits(request)) return false
        pendingRequest = null
        transition(Authority.Held(request.peer))
        return true
    }
    public fun declinePending(): Unit { pendingRequest?.let { declinePending(it) } }
    public fun declinePending(request: PendingRequest): Boolean {
        if (!admits(request)) return false
        pendingRequest = null
        return true
    }
    public fun reclaim(): Unit {
        pendingRequest = null
        transition(Authority.Local)
    }
    public fun drop(id: UUID, nowMillis: Long): Long? {
        val departing = peers.remove(id) ?: return null
        if (pending == id) pendingRequest = null
        if (holder != id) return null
        val lease = RelayParkedControlLease(windowMillis)
        if (!departing.authorized || !lease.park(departing.watcherID, nowMillis)) {
            transition(Authority.Local)
            return null
        }
        transition(Authority.Parked(departing.name, lease))
        return revision
    }
    public fun expire(expected: Long, nowMillis: Long): Boolean {
        val parked = authority as? Authority.Parked ?: return false
        if (expected != revision || parked.lease.isParked(nowMillis)) return false
        reclaim()
        return true
    }
    public fun admission(id: UUID): Admission? =
        if (peers[id]?.authorized == true && holder == id) Admission(source, id, revision) else null
    public fun admits(value: Admission): Boolean =
        source == value.source && revision == value.revision && admission(value.peer) == value
}
