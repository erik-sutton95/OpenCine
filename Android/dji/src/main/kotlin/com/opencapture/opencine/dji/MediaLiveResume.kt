package com.opencapture.opencine.dji

import kotlinx.coroutines.delay

/**
 * Leave camera playback and bring live view back; Mimo's "Back to live view".
 *
 * `0x02/0x0c` `01 01 00 00` exits playback. Enable (`0x09/0xa8`) while still in
 * playback ACKs `E0`/`D6` and produces no video. Keep exiting until the
 * `0x02/0x80` playback bit clears, then enable.
 */
object MediaLiveResume {
    const val MAX_EXIT_ATTEMPTS = 8
    const val LEAVING_PLAYBACK_TEXT = "Leaving playback on the camera"
    const val STILL_IN_PLAYBACK_TEXT =
        "The camera is still in playback. Leave playback on the camera, then tap Reconnect."

    /**
     * Whether an ending session asks the camera to leave playback before its link closes. A
     * camera left there refuses every later live view enable, on any phone. Nothing is sent
     * while the camera reports a take.
     */
    fun exitsBeforeDisconnect(browsing: Boolean, inPlayback: Boolean, recording: Boolean): Boolean =
        (browsing || inPlayback) && !recording

    enum class Action {
        EXIT_PLAYBACK,
        ENABLE_LIVE_VIEW,
        WAIT_FOR_PICTURE,
        DONE,
        EXHAUSTED,
    }

    /**
     * One tick of the post-media resume loop. [keyframeResendDue] is set once a sent
     * enable has gone [LiveViewEnablePolicy.KEYFRAME_RESEND_MS] without a picture: Pocket
     * has no periodic GOP, so an IRAP the decoder could not use (a codec that died during
     * a long gallery visit) is never repeated unless the loop asks again.
     */
    fun action(
        attempt: Int,
        inPlayback: Boolean,
        exitAcknowledged: Boolean,
        pictureFresh: Boolean,
        enableSent: Boolean = false,
        deadlineExpired: Boolean = false,
        keyframeResendDue: Boolean = false,
    ): Action {
        if (pictureFresh && !inPlayback) return Action.DONE
        if (deadlineExpired) return Action.EXHAUSTED
        if (inPlayback || !exitAcknowledged) {
            return if (attempt > MAX_EXIT_ATTEMPTS) Action.EXHAUSTED else Action.EXIT_PLAYBACK
        }
        if (enableSent && !keyframeResendDue) return Action.WAIT_FOR_PICTURE
        return Action.ENABLE_LIVE_VIEW
    }

    fun strayPlaybackAction(browsing: Boolean, inPlayback: Boolean): Action? {
        if (browsing || !inPlayback) return null
        return Action.EXIT_PLAYBACK
    }

    fun isCurrentPictureOwner(generation: Long, currentGeneration: Long, browsing: Boolean): Boolean =
        generation == currentGeneration && !browsing
}

/**
 * The way out for a link that only shows live view (a Multiview tile) when its camera reports
 * playback: a bounded number of exits, then one enable once the playback bit clears. Step it
 * once a second. Every step but [Step.CLEAR] holds the link's own enables and repairs, because an
 * enable in playback is refused and a repair cannot bring a picture back. Swift twin:
 * `StrayPlaybackExit`.
 */
class StrayPlaybackExit {
    enum class Step {
        /** Not in playback (or no fresh report): the link's own repair ladder runs. */
        CLEAR,
        EXIT_PLAYBACK,
        ENABLE_LIVE_VIEW,

        /** The camera kept playback through every exit: the operator has to leave it there. */
        EXHAUSTED,
    }

    private var attempts = 0

    /** [inPlayback] is the camera's latest report, null when that is not fresh. */
    fun step(inPlayback: Boolean?): Step {
        if (inPlayback == null) return Step.CLEAR
        if (MediaLiveResume.strayPlaybackAction(browsing = false, inPlayback = inPlayback) != null) {
            if (attempts >= MediaLiveResume.MAX_EXIT_ATTEMPTS) return Step.EXHAUSTED
            attempts += 1
            return Step.EXIT_PLAYBACK
        }
        if (attempts == 0) return Step.CLEAR
        attempts = 0
        return Step.ENABLE_LIVE_VIEW
    }
}

/** The production media-return loop; the session claims its one repair slot before calling. */
object MediaLiveResumeRunner {
    private val defaultSleep: suspend (Long) -> Unit = { delay(it) }

    enum class Result { RESTORED, EXHAUSTED, SUPERSEDED }

    /** Link absence during an existing negotiation is not loss of the media-return owner. */
    suspend fun awaitRepairSlot(
        isCurrent: () -> Boolean,
        repairBusy: () -> Boolean,
        sleep: suspend (Long) -> Unit = defaultSleep,
    ): Boolean {
        while (isCurrent() && repairBusy()) sleep(100)
        return isCurrent()
    }

    suspend fun run(
        timeoutMs: Long,
        nowMs: () -> Long,
        isCurrent: () -> Boolean,
        inPlayback: () -> Boolean,
        pictureFresh: () -> Boolean,
        exitPlayback: suspend () -> Boolean,
        enableLiveView: () -> Boolean,
        sleep: suspend (Long) -> Unit = defaultSleep,
    ): Result = runAwaitingDispatch(timeoutMs, nowMs, isCurrent, inPlayback, pictureFresh,
        exitPlayback, { enableLiveView() }, sleep)

    internal suspend fun runAwaitingDispatch(
        timeoutMs: Long,
        nowMs: () -> Long,
        isCurrent: () -> Boolean,
        inPlayback: () -> Boolean,
        pictureFresh: () -> Boolean,
        exitPlayback: suspend () -> Boolean,
        enableLiveView: suspend () -> Boolean,
        sleep: suspend (Long) -> Unit = defaultSleep,
    ): Result {
        // The picture budget starts with the first live-view request. Exiting playback is
        // bounded by MAX_EXIT_ATTEMPTS; a slow gallery exit must not spend the picture's time.
        var deadlineMs: Long? = null
        var lastEnableMs: Long? = null
        var attempt = 1
        var exitAcked = false
        var enableSent = false
        while (isCurrent()) {
            val now = nowMs()
            val resendDue = lastEnableMs?.let { now - it >= LiveViewEnablePolicy.KEYFRAME_RESEND_MS } ?: false
            when (MediaLiveResume.action(attempt, inPlayback(), exitAcked, pictureFresh(),
                    enableSent, deadlineMs?.let { now >= it } ?: false, resendDue)) {
                MediaLiveResume.Action.DONE -> return Result.RESTORED
                MediaLiveResume.Action.EXHAUSTED -> return Result.EXHAUSTED
                MediaLiveResume.Action.EXIT_PLAYBACK -> {
                    exitAcked = exitPlayback() || exitAcked
                    attempt += 1
                    sleep(180)
                }
                MediaLiveResume.Action.ENABLE_LIVE_VIEW -> {
                    if (deadlineMs == null) deadlineMs = now + timeoutMs
                    val accepted = enableLiveView()
                    enableSent = accepted || enableSent
                    // A refused resend must not delay the next one by another keyframe interval.
                    if (accepted) lastEnableMs = nowMs()
                    sleep(100)
                }
                MediaLiveResume.Action.WAIT_FOR_PICTURE -> sleep(100)
            }
        }
        return Result.SUPERSEDED
    }
}

/** What to do after `0x02/0x0c` enter-playback. Newest list page needs no playback. */
data class MediaBrowsePolicy(
    val listNewestPage: Boolean,
    val listOlderPages: Boolean,
    val keepBrowsing: Boolean,
) {
    companion object {
        /**
         * Newest `0x00/0x26` page needs no playback. Keep the browse flag so a
         * failed `0x02/0x0c` (Pocket 3 E0 after a take) cannot arm stray exit.
         */
        fun afterEnterPlayback(entered: Boolean): MediaBrowsePolicy =
            MediaBrowsePolicy(
                listNewestPage = true,
                listOlderPages = entered,
                keepBrowsing = true,
            )
    }
}
