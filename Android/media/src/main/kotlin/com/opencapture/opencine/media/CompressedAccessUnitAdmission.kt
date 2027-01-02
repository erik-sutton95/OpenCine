package com.opencapture.opencine.media

/**
 * Bounded compressed-AU admission matching iOS `SoftAPVideoAssembler` overflow.
 * After any compressed loss, dependent P-frames are discarded until random
 * access. Parameter/key AUs may be retained. This is not a PLI owner.
 */
class CompressedAccessUnitAdmission(
    private val maxPending: Int = MAX_PENDING,
    private val maxBytes: Int = MAX_BYTES,
) {
    data class Delivery(
        val accessUnits: List<ByteArray>,
        val discontinuity: Boolean,
        val dropped: Int,
        val awaitingRandomAccess: Boolean = false,
    )

    private val lock = Any()
    private var currentEpoch = 0L
    private class Pending(val bytes: ByteArray, val randomAccess: Boolean, val configuration: ByteArray?)
    private val pending = ArrayDeque<Pending>()
    private var streamCodec: LiveVideoCodec? = null
    private var pendingBytes = 0
    private var awaitingRandomAccess = false
    private var discontinuity = false
    private var hopScheduled = false
    var drops: Int = 0
        private set
    var peakCount: Int = 0
        private set
    var peakBytes: Int = 0
        private set

    /** Stall forensics: did the camera cut random access at all, and is the gate shut? */
    var irapSeen: Int = 0
        private set
    var parameterSetsSeen: Int = 0
        private set
    /** Non-key AUs refused while awaiting an IRAP; [drops] also counts overflow trims and flushes. */
    var gateDrops: Int = 0
        private set
    val isAwaitingRandomAccess: Boolean get() = synchronized(lock) { awaitingRandomAccess }

    val pendingCount: Int get() = synchronized(lock) { pending.size }
    val queuedBytes: Int get() = synchronized(lock) { pendingBytes }

    fun noteIncompleteLoss(epoch: Long = 0): Boolean =
        synchronized(lock) {
            if (epoch != currentEpoch) return@synchronized false
            if (pending.isNotEmpty()) {
                drops += pending.size
                pending.clear()
                pendingBytes = 0
            }
            awaitingRandomAccess = true
            discontinuity = true
            scheduleHopLocked()
        }

    fun offer(accessUnit: ByteArray, epoch: Long = 0): Boolean =
        synchronized(lock) {
            if (epoch != currentEpoch) return@synchronized false
            val facts = LiveVideo.classify(accessUnit, streamCodec)
            facts.detectedCodec?.let { streamCodec = it }
            if (facts.randomAccess) {
                irapSeen += 1
                awaitingRandomAccess = false
            }
            // Preserve pure configuration exactly. A mixed unit may survive a loss
            // only as its parameter sets, without the dependent slice.
            val sets = facts.parameterSets?.let { if (facts.hasPicture) it else accessUnit }
            if (sets != null) parameterSetsSeen += 1
            if (!awaitingRandomAccess || sets != null) {
                val bytes = if (awaitingRandomAccess) checkNotNull(sets) else accessUnit
                pending.addLast(Pending(bytes, facts.randomAccess, sets))
                pendingBytes += bytes.size
            } else {
                drops += 1
                gateDrops += 1
            }
            if (pending.size > maxPending || pendingBytes > maxBytes) {
                trimOverflowLocked()
                discontinuity = true
            }
            peakCount = maxOf(peakCount, pending.size)
            peakBytes = maxOf(peakBytes, pendingBytes)
            scheduleHopLocked()
        }

    fun takeDelivery(epoch: Long = 0): Delivery =
        synchronized(lock) {
            // Check and consume under one lock: a retired drain cannot take the
            // replacement endpoint's IRAP or release its single scheduled hop.
            if (epoch != currentEpoch) return@synchronized Delivery(emptyList(), false, 0)
            hopScheduled = false
            val dropped = 0
            val aus = pending.map { it.bytes }
            pending.clear()
            pendingBytes = 0
            val disc = discontinuity
            discontinuity = false
            Delivery(aus, disc, dropped, awaitingRandomAccess)
        }

    fun reset(epoch: Long) {
        synchronized(lock) {
            // Close can race the TX teardown that also advances the epoch.
            if (epoch < currentEpoch) return
            currentEpoch = epoch
            streamCodec = null
            pending.clear()
            pendingBytes = 0
            awaitingRandomAccess = false
            discontinuity = false
            hopScheduled = false
            drops = 0
            irapSeen = 0
            parameterSetsSeen = 0
            gateDrops = 0
            peakCount = 0
            peakBytes = 0
        }
    }

    /** Executor rejected the drain; allow a later offer to schedule again. */
    fun releaseScheduledHop(epoch: Long = 0) {
        synchronized(lock) {
            if (epoch == currentEpoch) hopScheduled = false
        }
    }

    /** Decode callbacks run outside the admission lock, on the driver's decode executor. */
    fun drain(
        epoch: Long,
        isCurrent: () -> Boolean,
        onDiscontinuity: () -> Unit,
        onAccessUnit: (ByteArray) -> Unit,
    ) {
        val delivery = takeDelivery(epoch)
        if (delivery.discontinuity && !delivery.awaitingRandomAccess && isCurrent()) onDiscontinuity()
        for (unit in delivery.accessUnits) {
            if (isCurrent()) onAccessUnit(unit)
        }
        // A retained old IRAP may paint the held image, but cannot repair the
        // references lost after it. A fresh decodable suffix clears loss above.
        if (delivery.discontinuity && delivery.awaitingRandomAccess && isCurrent()) onDiscontinuity()
    }

    private fun scheduleHopLocked(): Boolean {
        if (hopScheduled) return false
        if (pending.isEmpty() && !discontinuity) return false
        hopScheduled = true
        return true
    }

    private fun trimOverflowLocked() {
        val lastIrap = pending.indexOfLast { it.randomAccess }
        if (lastIrap >= 0) {
            // When the newest IDR has no inline sets, keep its preceding configuration
            // without any dependent pictures from the discarded part of the GOP.
            val prefix = if (pending[lastIrap].configuration == null) {
                pending.take(lastIrap).lastOrNull { it.configuration != null }?.configuration
            } else null
            val count = pending.size - lastIrap + if (prefix == null) 0 else 1
            val bytes = pending.drop(lastIrap).sumOf { it.bytes.size } + (prefix?.size ?: 0)
            if (count <= maxPending && bytes <= maxBytes) {
                drops += pending.size - count
                repeat(lastIrap) { pending.removeFirst() }
                if (prefix != null) pending.addFirst(Pending(prefix, false, prefix))
                pendingBytes = bytes
                return
            }
        }
        val retained = pending.asReversed().firstNotNullOfOrNull { unit ->
            when {
                unit.randomAccess && unit.bytes.size <= maxBytes -> unit
                unit.configuration != null && unit.configuration.size <= maxBytes ->
                    Pending(unit.configuration, false, unit.configuration)
                else -> null
            }
        }
        drops += pending.size - if (retained == null) 0 else 1
        pending.clear()
        pendingBytes = 0
        if (retained != null) {
            pending.addLast(retained)
            pendingBytes = retained.bytes.size
        }
        awaitingRandomAccess = true
    }

    companion object {
        const val MAX_PENDING = 8
        // Admit a maximum-sized protocol AU, but never an unbounded keyframe.
        const val MAX_BYTES = 4 * 1024 * 1024

        fun hasRandomAccess(accessUnit: ByteArray): Boolean =
            LiveAccessUnit.isIdrPicture("", accessUnit)

        fun carriesKeyframe(accessUnit: ByteArray): Boolean =
            LiveVideo.accessUnitCarriesKeyframe(accessUnit)
    }
}
