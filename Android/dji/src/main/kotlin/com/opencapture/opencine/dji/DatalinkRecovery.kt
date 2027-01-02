package com.opencapture.opencine.dji

import com.opencapture.opencine.media.FeedIncidentWatchdogGate
import org.json.JSONObject

/**
 * One session's first-picture and established-feed recovery. The transport
 * supplies successful dispatch receipts. Only presentation settles startup.
 * A UDP replacement clears startup progress but keeps the session hold budget.
 */
internal class DatalinkRecovery {
    @Volatile var lastEnableAt = 0L
        private set
    @Volatile var enableSends = 0
        private set
    @Volatile var settled = false
        private set
    private var endpoint = 0L
    private var heldCycles = 0
    private var lastHoldAt: Long? = null
    private var handle = 0L
    private val fallback = LiveViewEnablePolicy.State()
    private var pending: Pending? = null

    @Synchronized fun beginEndpoint() {
        endpoint++
        pending = null
        lastEnableAt = 0L
        enableSends = 0
        settled = false
    }

    /** Capture before hopping to IO. Repair can reset the startup budget
     * before the driver's queued socket teardown invalidates the receipt. */
    @Synchronized fun captureEnable(): (LiveViewDispatch) -> Boolean {
        val owner = endpoint
        return { receipt -> dispatched(owner, receipt) }
    }

    @Synchronized private fun dispatched(owner: Long, receipt: LiveViewDispatch): Boolean {
        if (owner != endpoint || !receipt.isCurrent) return false
        lastEnableAt = receipt.sentAt
        enableSends++
        return true
    }

    /** True once, for the first fresh presentation after the enable grace. */
    @Synchronized fun presentation(now: Long, presentedAge: Long?): Boolean {
        if (settled || !LiveViewEnablePolicy.shouldMarkFirstPictureSettled(
                presentedAge, if (lastEnableAt == 0L) Long.MAX_VALUE else now - lastEnableAt,
            )
        ) return false
        settled = true
        return true
    }

    @Synchronized fun firstPicture(
        now: Long, packets: Int, lastVideoAt: Long?, lastRebuildAt: Long?, presentedAt: Long?,
    ): LiveViewEnablePolicy.FirstPictureStep =
        LiveViewEnablePolicy.firstPictureStep(
            videoPackets = packets,
            enableSends = enableSends,
            sinceEnableMs = if (lastEnableAt == 0L) 0L else now - lastEnableAt,
            videoAgeMs = lastVideoAt?.let { now - it },
            sinceRebuildMs = lastRebuildAt?.let { now - it },
            hasPresentedPicture = presentedAt?.let { now - it in 0 until LiveViewEnablePolicy.STALL_MS } == true,
        )

    /** Release to session recovery after the bounded number of picture deadlines. */
    @Synchronized fun holdCycles(now: Long, videoAge: Long?, presentedAt: Long?): Int {
        val previous = lastHoldAt
        heldCycles = LiveViewEnablePolicy.nextSessionHoldCycles(
            videoAge, heldCycles, previous != null && presentedAt != null && presentedAt > previous)
        lastHoldAt = now
        return heldCycles
    }

    class Decision(
        val action: LiveViewEnablePolicy.Action,
        val registerBeforeEnable: Boolean,
        val gate: FeedIncidentWatchdogGate,
    )

    private class Pending(val decision: Decision, val beforeFallback: LiveViewEnablePolicy.State?)

    /** Both the Swift policy and the JVM compatibility policy drive the same effects. */
    @Synchronized fun tick(observation: Observation): Decision {
        val snap = observation.snapshot
        if (handle == 0L && DjiNative.isAvailable) handle = DjiNative.feedWatchdogCreate()
        val before = if (handle == 0L) fallback.capture() else null
        val native = if (handle != 0L) DjiNative.feedWatchdogTick(handle, observation.wire()) else null
        val action = when {
            before != null -> LiveViewEnablePolicy.tick(fallback, snap)
            native == "requestKeyframe" || native == "resendLiveViewEnable" -> LiveViewEnablePolicy.Action.RESEND_ENABLE
            native == "rebuildVTSession" -> LiveViewEnablePolicy.Action.REBUILD_DECODER
            native == "reopenDatalink" -> LiveViewEnablePolicy.Action.REBUILD_UDP
            native == "fullSessionRejoin" -> LiveViewEnablePolicy.Action.FULL_REJOIN
            else -> LiveViewEnablePolicy.Action.NONE
        }
        val gate = FeedIncidentWatchdogGate(
            pathReady = snap.pathReady,
            repairReady = snap.repairReady,
            outputExpected = snap.decoderOutputExpected,
            hold = if (handle == 0L) null else
                DjiNative.feedWatchdogTick(handle, """{"lastHold":true}""")?.takeIf { it.isNotEmpty() },
        )
        val decision = Decision(action, native != "requestKeyframe", gate)
        pending = when (action) {
            LiveViewEnablePolicy.Action.RESEND_ENABLE, LiveViewEnablePolicy.Action.REBUILD_DECODER ->
                Pending(decision, before)
            else -> null
        }
        return decision
    }

    /** Feedback is valid exactly once, until a newer tick, reset or bind. */
    @Synchronized fun unspent(decision: Decision) {
        val request = pending ?: return
        if (decision !== request.decision) return
        pending = null
        if (request.beforeFallback != null) fallback.restore(request.beforeFallback)
        else DjiNative.feedWatchdogTick(handle, """{"rollbackLastAction":true}""")
    }

    @Synchronized fun resetWatchdog() {
        pending = null
        fallback.reset()
        if (handle != 0L) DjiNative.feedWatchdogReset(handle)
    }

    @Synchronized fun endSession() {
        beginEndpoint()
        heldCycles = 0
        lastHoldAt = null
        fallback.reset()
        if (handle != 0L) DjiNative.feedWatchdogDestroy(handle)
        handle = 0L
    }

    /** Take one observation. JNI receives ages in seconds and absent timestamps stay unknown. */
    class Observation(
        val snapshot: LiveViewEnablePolicy.Snapshot,
        val needsRebuild: Boolean,
        val decoderFailed: Boolean,
        val tcpPokeReady: Boolean,
    ) {
        fun wire(): String = with(snapshot) {
            fun age(at: Long?) = at?.takeIf { it > 0L }?.let { (now - it) / 1000.0 }
            JSONObject()
                .put("now", now / 1000.0)
                .put("flowHealthy", pathReady && !needsRebuild)
                .put("pathReady", pathReady)
                .put("hasFormat", hasFormat)
                .put("decoderFailed", decoderFailed)
                .put("live", live)
                .put("sawPicture", sawPicture)
                .put("tcpPokeReady", tcpPokeReady)
                .put("hadVideo", hadVideo)
                .put("lastDecodedFrameAge", age(lastPresentedAt))
                .put("lastVideoPacketAge", age(lastVideoPacketAt))
                .put("lastAccessUnitAge", age(lastAccessUnitAt))
                .put("lastStatusAge", age(lastStatusAt))
                .put("lastBleNotifyAge", age(lastBleNotifyAt))
                .put("secondsSinceLastRebuild", age(lastRebuildAt))
                .put("secondsSinceLastEnable", age(lastEnableAt))
                .put("secondsSinceFocusTrackSet", age(lastFocusTrackAt))
                .put("secondsSinceZoomSet", age(lastZoomAt))
                .put("zoomPinchActive", zoomPinchActive)
                .put("secondsSinceGimbalThrow", age(lastGimbalThrowAt))
                .put("gimbalStickHeld", gimbalStickHeld)
                .put("secondsSinceCameraSet", age(lastCameraSetAt))
                .put("lastDecoderOutputAge", age(lastDecoderOutputAt))
                .put("decoderOutputExpected", decoderOutputExpected)
                .put("referenceRecoveryNeeded", referenceRecoveryNeeded)
                .put("secondsSinceLastIrap", age(lastIrapAt))
                .put("repairReady", repairReady)
                .toString()
        }
    }
}
