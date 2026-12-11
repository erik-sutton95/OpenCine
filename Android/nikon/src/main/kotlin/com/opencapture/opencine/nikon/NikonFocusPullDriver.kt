package com.opencapture.opencine.nikon

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlin.math.roundToInt

/**
 * Runs one [NikonFocusPullRun] against a camera: it sends what the run asks for, one command at
 * a time, and feeds the run the camera's answers. The live feed reports each frame's
 * focus-driving status through [onFrame]; the transport's Next and Stop go through [nextMark] and
 * [cancel]. Those may arrive on another thread than [drive]. The iOS shell runs the same loop
 * from its control safe point.
 */
public class NikonFocusPullDriver(
    /** `ChangeAfArea` with the style that decides whether AF also drives. */
    private val moveArea: suspend (CameraFocusPoint, TouchFocusStyle) -> Boolean,
    /** Writes the movie focus mode (`CameraControl.FOCUS_MODE`). */
    private val writeFocusMode: suspend (String) -> Unit,
    /** A monotonic clock in seconds. */
    private val nowSeconds: () -> Double,
) {
    private val lock = Any()

    @Volatile
    private var active: NikonFocusPullRun? = null

    /** The running pull, for the transport and the marks on the picture; null when idle. */
    public val run: NikonFocusPullRun? get() = active

    /** Drives [run] to its end and returns how it ended. */
    public suspend fun drive(
        run: NikonFocusPullRun,
        /** The body's current movie focus mode readback. */
        focusMode: () -> String?,
        /** The live view header's whole-size coordinate space, or null before the first frame. */
        coordinateSpace: () -> Pair<Int, Int>?,
        /** Called after every step, so a host can redraw the transport. */
        onUpdate: () -> Unit = {},
    ): NikonFocusPullRun.Outcome {
        active = run
        try {
            while (true) {
                val action = synchronized(lock) { run.next(nowSeconds(), focusMode()) }
                onUpdate()
                when (action) {
                    is NikonFocusPullRun.Action.Finished -> return action.outcome
                    NikonFocusPullRun.Action.Wait -> delay(TICK_MILLIS)
                    is NikonFocusPullRun.Action.SetFocusMode -> perform(run) { writeFocusMode(action.mode) }
                    is NikonFocusPullRun.Action.RestoreFocusMode -> perform(run) { writeFocusMode(action.mode) }
                    is NikonFocusPullRun.Action.MoveArea ->
                        perform(run) {
                            val (width, height) = coordinateSpace() ?: throw PullFailure(NO_PICTURE)
                            val point = CameraFocusPoint(
                                (action.x * width).roundToInt().coerceIn(0, width),
                                (action.y * height).roundToInt().coerceIn(0, height),
                            )
                            // Instant drives AF in every AF mode; Cinematic never drives in video
                            // AF-C or AF-F, so the body racks at its own movie AF speed.
                            moveArea(point, if (action.drive) TouchFocusStyle.INSTANT else TouchFocusStyle.CINEMATIC)
                        }
                }
            }
        } finally {
            active = null
            onUpdate()
        }
    }

    /** One live frame's focus metadata; a frame without it still counts as not driving. */
    public fun onFrame(focus: LiveFocusInfo?) {
        val run = active ?: return
        synchronized(lock) { run.handle(NikonFocusPullRun.Event.Frame(focus?.focusDriving), nowSeconds()) }
    }

    /** PULL: go to the next mark. SEQ: cut the current hold short. */
    public fun nextMark() {
        val run = active ?: return
        synchronized(lock) { run.handle(NikonFocusPullRun.Event.NextMark, nowSeconds()) }
    }

    /** Stops the pull; a command already out finishes first, then the focus mode comes back. */
    public fun cancel() {
        val run = active ?: return
        synchronized(lock) { run.handle(NikonFocusPullRun.Event.Cancel, nowSeconds()) }
    }

    private suspend fun perform(run: NikonFocusPullRun, command: suspend () -> Unit) {
        val event =
            try {
                command()
                NikonFocusPullRun.Event.CommandSucceeded
            } catch (error: CancellationException) {
                throw error
            } catch (error: PullFailure) {
                NikonFocusPullRun.Event.CommandFailed(error.reason)
            } catch (error: Exception) {
                NikonFocusPullRun.Event.CommandFailed(error.message ?: REFUSED)
            }
        synchronized(lock) { run.handle(event, nowSeconds()) }
    }

    private class PullFailure(val reason: String) : Exception(reason)

    public companion object {
        /** The loop's wait between steps while a mark lands or holds. */
        public const val TICK_MILLIS: Long = 50

        /** Why a pull cannot place a mark before the first live view frame. */
        public const val NO_PICTURE: String = "Focus pull needs the live picture's focus coordinates."

        /** A refusal with no message of its own. */
        public const val REFUSED: String = "The camera refused the focus pull."

        /** The driver for a connected session. */
        public fun forSession(session: CameraSession, nowSeconds: () -> Double): NikonFocusPullDriver =
            NikonFocusPullDriver(
                moveArea = { point, style -> session.changeAfArea(point, style) },
                writeFocusMode = { mode -> session.applyControl(CameraControl.FOCUS_MODE, mode) },
                nowSeconds = nowSeconds,
            )
    }
}
