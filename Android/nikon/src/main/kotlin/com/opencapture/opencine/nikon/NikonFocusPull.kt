package com.opencapture.opencine.nikon

/**
 * One focus pull mark: where the AF point goes, normalized 0..1 from the camera frame's top
 * leading corner (the camera's own orientation, never a mirrored monitor's), and how long focus
 * holds there in a sequence. Swift twin: `NikonFocusPullPoint`.
 */
public data class NikonFocusPullPoint(
    /** Stable for the mark's life; the operator sees its position in the list instead. */
    val id: Int,
    val x: Double,
    val y: Double,
    /** Seconds, one of [NikonFocusPullPlan.HOLD_OPTIONS]. */
    val hold: Double,
)

/** The operator's marks for a focus pull between AF points. Swift twin: `NikonFocusPullPlan`. */
public class NikonFocusPullPlan {
    /** The marks, oldest first. */
    public var points: List<NikonFocusPullPoint> = emptyList()
        private set

    /** NEW HOLD: the hold a newly added mark takes. */
    public var newHold: Double = DEFAULT_HOLD
        private set
    private var nextId = 1

    /** Adds a mark at the end, clamped to the picture, with the NEW HOLD; a seventh drops the oldest. */
    public fun add(x: Double, y: Double): NikonFocusPullPoint {
        val point = NikonFocusPullPoint(nextId++, unit(x), unit(y), newHold)
        points = (points + point).takeLast(MAX_POINTS)
        return point
    }

    /** Moves a mark (a drag while the pull is idle), clamped to the picture. */
    public fun move(id: Int, x: Double, y: Double) {
        points = points.map { if (it.id == id) it.copy(x = unit(x), y = unit(y)) else it }
    }

    /** Sets one mark's hold; a value off the ladder is ignored. */
    public fun setHold(seconds: Double, id: Int) {
        if (seconds !in HOLD_OPTIONS) return
        points = points.map { if (it.id == id) it.copy(hold = seconds) else it }
    }

    /** Sets the NEW HOLD; a value off the ladder is ignored. */
    public fun setNewHold(seconds: Double) {
        if (seconds in HOLD_OPTIONS) newHold = seconds
    }

    public fun remove(id: Int) {
        points = points.filterNot { it.id == id }
    }

    public fun removeAll() {
        points = emptyList()
    }

    public companion object {
        /** Six covers any real shot; a seventh mark drops the oldest. */
        public const val MAX_POINTS: Int = 6

        /** The hold ladder, in seconds. */
        public val HOLD_OPTIONS: List<Double> = listOf(0.5, 1.0, 2.0, 3.0, 5.0, 8.0)
        public const val DEFAULT_HOLD: Double = 2.0

        /** "0.5 s", "2 s". */
        public fun holdLabel(seconds: Double): String =
            (if (seconds % 1.0 == 0.0) seconds.toInt().toString() else seconds.toString()) + " s"

        /** The ladder hold a label names, or null. */
        public fun hold(label: String): Double? = HOLD_OPTIONS.firstOrNull { holdLabel(it) == label }

        private fun unit(value: Double): Double = if (value.isFinite()) value.coerceIn(0.0, 1.0) else 0.5
    }
}

/** How the body lands each mark, from the focus mode the pull starts in. Swift twin: `NikonFocusPullRoute`. */
public sealed interface NikonFocusPullRoute {
    /**
     * The body's continuous AF chases the moved point; a hold starts when the live view header says
     * AF stopped driving. From video AF-S the pull runs in AF-F and puts AF-S back after.
     */
    public data class Continuous(val restoresAfs: Boolean) : NikonFocusPullRoute

    /** `AfDrive` after each area move; stills live view runs no continuous AF without a half-press. */
    public data object DrivePerPoint : NikonFocusPullRoute

    /** Nothing to land a mark with; [reason] is operator copy. */
    public data class Unavailable(val reason: String) : NikonFocusPullRoute

    public val canRun: Boolean get() = this !is Unavailable

    public companion object {
        /** The movie focus mode a pull from AF-S runs in. */
        public const val PULL_FOCUS_MODE: String = "AF-F"

        /** The route for the active side's focus mode. */
        public fun resolve(focusMode: String?, photography: Boolean): NikonFocusPullRoute =
            when {
                focusMode.isNullOrEmpty() -> Unavailable("Focus mode not read yet.")
                focusMode == "MF" -> Unavailable("Focus pull needs an AF mode; the body is in MF.")
                photography -> DrivePerPoint
                focusMode == "AF-S" -> Continuous(restoresAfs = true)
                focusMode == "AF-C" || focusMode == "AF-F" -> Continuous(restoresAfs = false)
                else -> DrivePerPoint
            }
    }
}

/** PULL steps one mark per press, timed by the operator; SEQ runs every mark with its hold. */
public enum class NikonFocusPullMode(public val label: String) {
    PULL("PULL"),
    SEQUENCE("SEQ"),
}

/**
 * One focus pull, as a state machine the shell drives from its command loop: ask [next] for the
 * command to send, send it, report the answer and each live view frame through [handle]. It never
 * sends a second command while one is out. Swift twin: `NikonFocusPullRun`.
 */
public class NikonFocusPullRun private constructor(
    public val points: List<NikonFocusPullPoint>,
    public val route: NikonFocusPullRoute,
    public val mode: NikonFocusPullMode,
) {
    public sealed interface Action {
        /** Write the movie focus mode before the first mark. */
        public data class SetFocusMode(val mode: String) : Action

        /** `ChangeAfArea` to the mark; with [drive], `AfDrive` after it. */
        public data class MoveArea(val index: Int, val x: Double, val y: Double, val drive: Boolean) : Action

        /** Put the movie focus mode back. */
        public data class RestoreFocusMode(val mode: String) : Action

        /** Nothing to send now. */
        public data object Wait : Action

        /** The pull is over; the shell drops the run. */
        public data class Finished(val outcome: Outcome) : Action
    }

    public sealed interface Outcome {
        public data object Completed : Outcome

        public data object Cancelled : Outcome

        public data class Failed(val reason: String) : Outcome
    }

    public sealed interface Event {
        /** The camera accepted the command [next] returned. */
        public data object CommandSucceeded : Event

        /** A driven mark's AF answer: landed, or out of focus. */
        public data class AfResult(val landed: Boolean) : Event

        /** The camera refused the command, or the link failed; [reason] is operator copy. */
        public data class CommandFailed(val reason: String) : Event

        /** A live view frame's focus-driving status ([LiveFocusInfo.focusDriving]). */
        public data class Frame(val driving: Boolean?) : Event

        /** The operator asked for the next mark (PULL), or to cut a hold short (SEQ). */
        public data object NextMark : Event

        public data object Cancel : Event
    }

    public sealed interface Status {
        public data object Preparing : Status

        public data class Moving(val index: Int) : Status

        public data class Landing(val index: Int) : Status

        public data class Holding(val index: Int) : Status

        public data class WaitingForNext(val index: Int) : Status

        public data object Restoring : Status

        public data class Finished(val outcome: Outcome) : Status
    }

    private sealed interface Command {
        data object SwitchMode : Command

        data class Move(val index: Int) : Command

        data object Restore : Command
    }

    private sealed interface Phase {
        data object Start : Phase

        data class Move(val index: Int) : Phase

        data class InFlight(val command: Command) : Phase

        data class Landing(val index: Int, val since: Double, val sawDriving: Boolean) : Phase

        data class Holding(val index: Int, val until: Double) : Phase

        data class WaitingForNext(val index: Int) : Phase

        data object Restore : Phase

        data class Done(val outcome: Outcome) : Phase
    }

    /** Marks whose AF answered out of focus, by index. */
    public var missed: List<Int> = emptyList()
        private set
    private var phase: Phase = Phase.Start
    private var switched = false
    private var stop: Outcome? = null

    public val status: Status
        get() =
            when (val p = phase) {
                Phase.Start -> Status.Preparing
                is Phase.Move -> Status.Moving(p.index)
                is Phase.InFlight ->
                    when (val c = p.command) {
                        Command.SwitchMode -> Status.Preparing
                        is Command.Move -> Status.Moving(c.index)
                        Command.Restore -> Status.Restoring
                    }
                Phase.Restore -> Status.Restoring
                is Phase.Landing -> Status.Landing(p.index)
                is Phase.Holding -> Status.Holding(p.index)
                is Phase.WaitingForNext -> Status.WaitingForNext(p.index)
                is Phase.Done -> Status.Finished(p.outcome)
            }

    /** The mark the pull is on or heading to, for the transport and the picture. */
    public val activeIndex: Int?
        get() =
            when (val s = status) {
                is Status.Moving -> s.index
                is Status.Landing -> s.index
                is Status.Holding -> s.index
                is Status.WaitingForNext -> s.index
                else -> null
            }

    public val isRunning: Boolean get() = status !is Status.Finished

    /**
     * The next command to send. [focusMode] is the body's current movie focus mode readback, so
     * the restore can be skipped when the operator changed the mode during the pull.
     */
    public fun next(now: Double, focusMode: String?): Action =
        when (val p = phase) {
            Phase.Start ->
                if (route == NikonFocusPullRoute.Continuous(restoresAfs = true)) {
                    phase = Phase.InFlight(Command.SwitchMode)
                    Action.SetFocusMode(NikonFocusPullRoute.PULL_FOCUS_MODE)
                } else {
                    moveTo(0)
                }
            is Phase.Move -> moveTo(p.index)
            is Phase.Landing ->
                // A stalled feed or a lens that never settles still moves the pull on.
                if (now - p.since < LANDING_TIMEOUT) {
                    Action.Wait
                } else {
                    arrive(p.index, now)
                    next(now, focusMode)
                }
            is Phase.Holding -> if (now < p.until) Action.Wait else moveTo(p.index + 1)
            Phase.Restore ->
                if (switched && focusMode == NikonFocusPullRoute.PULL_FOCUS_MODE) {
                    phase = Phase.InFlight(Command.Restore)
                    Action.RestoreFocusMode("AF-S")
                } else {
                    phase = Phase.Done(stop ?: Outcome.Completed)
                    next(now, focusMode)
                }
            is Phase.InFlight, is Phase.WaitingForNext -> Action.Wait
            is Phase.Done -> Action.Finished(p.outcome)
        }

    public fun handle(event: Event, now: Double) {
        val p = phase
        when {
            p is Phase.Done -> Unit
            event == Event.Cancel -> cancel(p)
            p is Phase.InFlight -> answer(p.command, event, now)
            p is Phase.Landing && event is Event.Frame ->
                if (event.driving == true) {
                    phase = p.copy(sawDriving = true)
                } else if (p.sawDriving || now - p.since >= QUIET_LANDING) {
                    arrive(p.index, now)
                }
            p is Phase.Holding && event == Event.NextMark -> phase = Phase.Move(p.index + 1)
            p is Phase.WaitingForNext && event == Event.NextMark -> phase = Phase.Move(p.index + 1)
        }
    }

    private fun cancel(p: Phase) {
        when (p) {
            Phase.Restore, is Phase.InFlight ->
                // The command already out finishes first; its answer ends the pull.
                if (p is Phase.InFlight && p.command != Command.Restore) stop = stop ?: Outcome.Cancelled
            else -> {
                stop = Outcome.Cancelled
                phase = Phase.Restore
            }
        }
    }

    private fun answer(command: Command, event: Event, now: Double) {
        when (command) {
            Command.Restore ->
                when (event) {
                    Event.CommandSucceeded, is Event.AfResult -> phase = Phase.Done(stop ?: Outcome.Completed)
                    is Event.CommandFailed -> phase = Phase.Done(stop ?: Outcome.Failed(event.reason))
                    else -> Unit
                }
            Command.SwitchMode ->
                when (event) {
                    Event.CommandSucceeded, is Event.AfResult -> {
                        switched = true
                        phase = if (stop == null) Phase.Move(0) else Phase.Restore
                    }
                    is Event.CommandFailed -> fail(event.reason)
                    else -> Unit
                }
            is Command.Move ->
                when (event) {
                    Event.CommandSucceeded ->
                        when {
                            stop != null -> phase = Phase.Restore
                            route == NikonFocusPullRoute.DrivePerPoint -> arrive(command.index, now)
                            else -> phase = Phase.Landing(command.index, since = now, sawDriving = false)
                        }
                    is Event.AfResult -> {
                        if (!event.landed) missed = missed + command.index
                        if (stop != null) phase = Phase.Restore else arrive(command.index, now)
                    }
                    is Event.CommandFailed -> fail(event.reason)
                    else -> Unit
                }
        }
    }

    private fun fail(reason: String) {
        stop = stop ?: Outcome.Failed(reason)
        phase = Phase.Restore
    }

    private fun moveTo(index: Int): Action {
        if (index >= points.size) {
            phase = Phase.Restore
            return Action.Wait
        }
        val point = points[index]
        phase = Phase.InFlight(Command.Move(index))
        return Action.MoveArea(index, point.x, point.y, drive = route == NikonFocusPullRoute.DrivePerPoint)
    }

    private fun arrive(index: Int, now: Double) {
        phase =
            when {
                index >= points.size - 1 -> Phase.Restore
                mode == NikonFocusPullMode.PULL -> Phase.WaitingForNext(index)
                else -> Phase.Holding(index, until = now + points[index].hold)
            }
    }

    public companion object {
        /** Seconds after an area move with no AF drive reported: the mark was already in focus. */
        public const val QUIET_LANDING: Double = 0.4

        /** Seconds after an area move before the hold starts even if AF still reports driving. */
        public const val LANDING_TIMEOUT: Double = 4.0

        /** A run, or null when there is no mark or the route cannot run. */
        public fun start(plan: NikonFocusPullPlan, route: NikonFocusPullRoute, mode: NikonFocusPullMode): NikonFocusPullRun? =
            if (plan.points.isEmpty() || !route.canRun) null else NikonFocusPullRun(plan.points, route, mode)
    }
}
