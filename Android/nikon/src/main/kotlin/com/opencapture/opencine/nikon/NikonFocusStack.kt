package com.opencapture.opencine.nikon

/**
 * App-driven focus stacking (#458): the operator's frames, step and direction, when a stack may
 * start, and the run from the first frame to the end. Twin of Swift `NikonFocusStack.swift`
 * (`NikonFocusStackSettings`, `NikonFocusStackRun`); both read `Fixtures/nikon-focus-stack.tsv`.
 */
public object NikonFocusStack {
    public val FRAME_RANGE: IntRange = 2..100
    public const val DEFAULT_FRAMES: Int = 5
    public val stepOptions: List<Int> = listOf(1, 2, 4, 8, 16, 32)
    public const val DEFAULT_STEP: Int = 4

    /** MfDrive pulses per step unit, so step 4 moves the lens 40 pulses. [verify-on-HW] */
    public const val PULSES_PER_STEP: Int = 10

    /** Tries per step before a refusing lens ends the stack. */
    public const val DRIVE_ATTEMPTS: Int = 3

    /** The pause between a refused drive and its retry. */
    public const val RETRY_PAUSE_MILLIS: Long = 500L

    public enum class Direction(public val label: String) {
        NEAR("Near"),
        INFINITY("Infinity"),
        ;

        /** MfDrive p1: 1 drives toward the nearest distance, 2 toward infinity. */
        public val towardNear: Boolean get() = this == NEAR
    }

    /** The stack's choices; frames clamp to 2..100 and the step snaps down onto its ladder. */
    public data class Settings private constructor(
        val frames: Int,
        val step: Int,
        val direction: Direction,
    ) {
        /** The MfDrive amount between two frames. */
        val pulses: Int get() = step * PULSES_PER_STEP

        public companion object {
            public operator fun invoke(
                frames: Int = DEFAULT_FRAMES,
                step: Int = DEFAULT_STEP,
                direction: Direction = Direction.INFINITY,
            ): Settings =
                Settings(
                    frames.coerceIn(FRAME_RANGE),
                    stepOptions.lastOrNull { it <= step } ?: stepOptions.first(),
                    direction,
                )
        }
    }

    /** The rung [delta] places along the step ladder from [step], held at both ends. */
    public fun stepAfter(step: Int, delta: Int): Int {
        val index = stepOptions.indexOfLast { it <= step }.coerceAtLeast(0)
        return stepOptions[(index + delta).coerceIn(0, stepOptions.lastIndex)]
    }

    /**
     * Why a stack cannot start now, or null when it can. The app steps the lens with MfDrive,
     * which the body only accepts in AF-S and AF-C; frames release without the AF step.
     */
    public fun blockedReason(isPhotography: Boolean, focusMode: String?): String? =
        when {
            !isPhotography -> "Focus stacking takes stills: switch the camera to photo mode."
            focusMode == null -> "Waiting for the camera's focus mode."
            focusMode == "MF" ->
                "Set focus to AF-S or AF-C: in MF the lens ring owns focus and the app cannot step it."
            focusMode == "AF-F" -> "Set focus to AF-S or AF-C: AF-F refocuses between frames."
            else -> null
        }

    /** How one lens step ended, as a stack sees it. */
    public enum class Drive {
        MOVED,
        REACHED_LIMIT,
        STEP_TOO_SMALL,
        REFUSED,
        ;

        public companion object {
            public fun of(outcome: MFDriveOutcome): Drive =
                when (outcome) {
                    MFDriveOutcome.Complete -> MOVED
                    MFDriveOutcome.EndOfTravel -> REACHED_LIMIT
                    MFDriveOutcome.StepTooSmall -> STEP_TOO_SMALL
                    is MFDriveOutcome.Refused -> REFUSED
                }
        }
    }

    /** How a stack ended. */
    public sealed interface Outcome {
        public val frames: Int

        public data class Completed(override val frames: Int) : Outcome
        public data class ReachedFocusLimit(override val frames: Int) : Outcome
        public data class Cancelled(override val frames: Int) : Outcome
        public data class Failed(override val frames: Int, val reason: Failure) : Outcome

        public enum class Failure { RELEASE_FAILED, LENS_DID_NOT_MOVE, STEP_TOO_SMALL }

        /** The notice the shells show when the stack ends. */
        public val message: String
            get() {
                val count = "$frames frame${if (frames == 1) "" else "s"}"
                return when (this) {
                    is Completed -> "Focus stack done: $count."
                    is ReachedFocusLimit -> "Focus stack reached the focus limit after $count."
                    is Cancelled ->
                        if (frames == 0) {
                            "Focus stack cancelled before the first frame."
                        } else {
                            "Focus stack cancelled after $count."
                        }
                    is Failed -> {
                        val why =
                            when (reason) {
                                Failure.RELEASE_FAILED -> "the camera refused the release."
                                Failure.LENS_DID_NOT_MOVE ->
                                    "the lens did not move. Check the focus mode is AF-S or AF-C."
                                Failure.STEP_TOO_SMALL ->
                                    "the step is too small for this lens. Choose a larger step."
                            }
                        "Focus stack stopped after $count: $why"
                    }
                }
            }
    }

    /** What the shell does next for a running stack. */
    public sealed interface Action {
        /** Release one frame (1-based) without the AF step and report [Run.shotEnded]. */
        public data class Shoot(val frame: Int) : Action

        /** Run MfDrive and report [Run.driveEnded]. */
        public data class Drive(val towardNear: Boolean, val pulses: Int) : Action

        /** Wait [RETRY_PAUSE_MILLIS], then report [Run.pauseEnded]. */
        public data object Pause : Action

        /** The run is over. */
        public data class Finished(val outcome: Outcome) : Action
    }

    /**
     * One stack: take a frame, step the lens, repeat, and stop at the frame count, at the focus
     * limit, on cancel or on a failure. A cancel never interrupts the action in flight; at the
     * limit one more frame is taken there. Same rules as Swift `NikonFocusStackRun`.
     */
    public class Run(public val settings: Settings) {
        public var framesTaken: Int = 0
            private set
        public var outcome: Outcome? = null
            private set
        public var isCancelRequested: Boolean = false
            private set
        private var started = false
        private var atFocusLimit = false
        private var driveTries = 0

        /** Started and not yet finished. */
        public val isRunning: Boolean get() = started && outcome == null

        /** "3/5": frames taken of the frames asked for. */
        public val progressLabel: String get() = "$framesTaken/${settings.frames}"

        /** The first action; null when this run already started. */
        public fun start(): Action? {
            if (started) return null
            started = true
            return Action.Shoot(1)
        }

        /** Asks the run to end after the action in flight. */
        public fun cancel() {
            if (isRunning) isCancelRequested = true
        }

        public fun shotEnded(succeeded: Boolean): Action? {
            if (!isRunning) return null
            if (!succeeded) return finish(Outcome.Failed(framesTaken, Outcome.Failure.RELEASE_FAILED))
            framesTaken += 1
            return when {
                framesTaken >= settings.frames -> finish(Outcome.Completed(framesTaken))
                atFocusLimit -> finish(Outcome.ReachedFocusLimit(framesTaken))
                isCancelRequested -> finish(Outcome.Cancelled(framesTaken))
                else -> {
                    driveTries = 1
                    drive()
                }
            }
        }

        public fun driveEnded(result: NikonFocusStack.Drive): Action? {
            if (!isRunning) return null
            if (isCancelRequested) return finish(Outcome.Cancelled(framesTaken))
            return when (result) {
                NikonFocusStack.Drive.MOVED -> Action.Shoot(framesTaken + 1)
                NikonFocusStack.Drive.REACHED_LIMIT -> {
                    atFocusLimit = true
                    Action.Shoot(framesTaken + 1)
                }
                NikonFocusStack.Drive.STEP_TOO_SMALL ->
                    finish(Outcome.Failed(framesTaken, Outcome.Failure.STEP_TOO_SMALL))
                NikonFocusStack.Drive.REFUSED ->
                    if (driveTries < DRIVE_ATTEMPTS) {
                        Action.Pause
                    } else {
                        finish(Outcome.Failed(framesTaken, Outcome.Failure.LENS_DID_NOT_MOVE))
                    }
            }
        }

        public fun pauseEnded(): Action? {
            if (!isRunning) return null
            if (isCancelRequested) return finish(Outcome.Cancelled(framesTaken))
            driveTries += 1
            return drive()
        }

        private fun drive(): Action = Action.Drive(settings.direction.towardNear, settings.pulses)

        private fun finish(result: Outcome): Action {
            outcome = result
            return Action.Finished(result)
        }
    }
}
