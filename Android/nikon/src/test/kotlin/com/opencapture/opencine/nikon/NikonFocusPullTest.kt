package com.opencapture.opencine.nikon

import com.opencapture.opencine.nikon.NikonFocusPullRun.Action
import com.opencapture.opencine.nikon.NikonFocusPullRun.Event
import com.opencapture.opencine.nikon.NikonFocusPullRun.Outcome
import com.opencapture.opencine.nikon.NikonFocusPullRun.Status
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** Twin of Swift `NikonFocusPullTests`: the marks, the route per focus mode and the run. */
class NikonFocusPullTest {
    @Test
    fun `marks keep the newest six and take the new hold`() {
        val plan = NikonFocusPullPlan()
        assertEquals(2.0, plan.newHold)
        plan.setNewHold(5.0)
        repeat(7) { plan.add(it / 10.0, 0.5) }
        assertEquals(NikonFocusPullPlan.MAX_POINTS, plan.points.size)
        assertEquals(0.1, plan.points.first().x)
        assertEquals(0.6, plan.points.last().x)
        assertTrue(plan.points.all { it.hold == 5.0 })
    }

    @Test
    fun `marks clamp to the picture and move and retime by identity`() {
        val plan = NikonFocusPullPlan()
        val first = plan.add(-0.2, 1.4)
        val second = plan.add(0.7, 0.3)
        assertEquals(0.0 to 1.0, first.x to first.y)
        assertNotEquals(first.id, second.id)
        plan.move(second.id, 0.25, 2.0)
        assertEquals(0.25 to 1.0, plan.points[1].x to plan.points[1].y)
        plan.setHold(8.0, first.id)
        assertEquals(8.0, plan.points[0].hold)
        plan.setHold(4.0, first.id)
        plan.setNewHold(0.25)
        assertEquals(8.0, plan.points[0].hold)
        assertEquals(2.0, plan.newHold)
        plan.remove(first.id)
        assertEquals(listOf(second.id), plan.points.map { it.id })
        plan.removeAll()
        assertTrue(plan.points.isEmpty())
    }

    @Test
    fun `hold ladder and labels round trip`() {
        assertEquals(listOf(0.5, 1.0, 2.0, 3.0, 5.0, 8.0), NikonFocusPullPlan.HOLD_OPTIONS)
        assertEquals(
            listOf("0.5 s", "1 s", "2 s", "3 s", "5 s", "8 s"),
            NikonFocusPullPlan.HOLD_OPTIONS.map(NikonFocusPullPlan::holdLabel),
        )
        NikonFocusPullPlan.HOLD_OPTIONS.forEach {
            assertEquals(it, NikonFocusPullPlan.hold(NikonFocusPullPlan.holdLabel(it)))
        }
        assertNull(NikonFocusPullPlan.hold("4 s"))
    }

    @Test
    fun `each focus mode gets the route the body can run`() {
        assertEquals(NikonFocusPullRoute.Continuous(restoresAfs = false), NikonFocusPullRoute.resolve("AF-C", false))
        assertEquals(NikonFocusPullRoute.Continuous(restoresAfs = false), NikonFocusPullRoute.resolve("AF-F", false))
        assertEquals(NikonFocusPullRoute.Continuous(restoresAfs = true), NikonFocusPullRoute.resolve("AF-S", false))
        assertEquals(NikonFocusPullRoute.DrivePerPoint, NikonFocusPullRoute.resolve("AF-S", true))
        assertEquals(NikonFocusPullRoute.DrivePerPoint, NikonFocusPullRoute.resolve("AF-C", true))
        assertFalse(NikonFocusPullRoute.resolve("MF", false).canRun)
        assertFalse(NikonFocusPullRoute.resolve(null, false).canRun)
        assertFalse(NikonFocusPullRoute.resolve("", true).canRun)
    }

    private fun plan(count: Int, hold: Double = 2.0) =
        NikonFocusPullPlan().apply {
            setNewHold(hold)
            repeat(count) { add((it + 1) / 5.0, 0.5) }
        }

    @Test
    fun `nothing runs without marks or an AF mode`() {
        assertNull(NikonFocusPullRun.start(NikonFocusPullPlan(), NikonFocusPullRoute.DrivePerPoint, NikonFocusPullMode.SEQUENCE))
        assertNull(NikonFocusPullRun.start(plan(2), NikonFocusPullRoute.Unavailable("MF"), NikonFocusPullMode.SEQUENCE))
    }

    @Test
    fun `sequence from AF-S switches to AF-F, lands each mark, holds and restores`() {
        val run = assertNotNull(
            NikonFocusPullRun.start(plan(2, hold = 1.0), NikonFocusPullRoute.Continuous(true), NikonFocusPullMode.SEQUENCE),
        )
        assertEquals(Action.SetFocusMode("AF-F"), run.next(0.0, "AF-S"))
        assertEquals(Action.Wait, run.next(0.01, "AF-S"))
        run.handle(Event.CommandSucceeded, 0.05)
        assertEquals(Action.MoveArea(0, 0.2, 0.5, drive = false), run.next(0.05, "AF-F"))
        run.handle(Event.CommandSucceeded, 0.1)
        assertEquals(Status.Landing(0), run.status)
        run.handle(Event.Frame(driving = true), 0.2)
        run.handle(Event.Frame(driving = true), 0.6)
        assertEquals(Status.Landing(0), run.status)
        run.handle(Event.Frame(driving = false), 0.9)
        assertEquals(Status.Holding(0), run.status)
        assertEquals(Action.Wait, run.next(1.5, "AF-F"))
        assertEquals(Action.MoveArea(1, 0.4, 0.5, drive = false), run.next(1.9, "AF-F"))
        run.handle(Event.CommandSucceeded, 2.0)
        run.handle(Event.Frame(driving = true), 2.1)
        run.handle(Event.Frame(driving = false), 2.4)
        assertEquals(Status.Restoring, run.status)
        assertEquals(Action.RestoreFocusMode("AF-S"), run.next(2.4, "AF-F"))
        run.handle(Event.CommandSucceeded, 2.5)
        assertEquals(Status.Finished(Outcome.Completed), run.status)
        assertEquals(Action.Finished(Outcome.Completed), run.next(2.6, "AF-S"))
    }

    @Test
    fun `restore is skipped when the operator changed the mode during the pull`() {
        val run = assertNotNull(NikonFocusPullRun.start(plan(1), NikonFocusPullRoute.Continuous(true), NikonFocusPullMode.SEQUENCE))
        run.next(0.0, "AF-S")
        run.handle(Event.CommandSucceeded, 0.0)
        run.next(0.0, "AF-F")
        run.handle(Event.CommandSucceeded, 0.0)
        run.handle(Event.Frame(driving = true), 0.1)
        run.handle(Event.Frame(driving = false), 0.3)
        assertEquals(Action.Finished(Outcome.Completed), run.next(0.3, "AF-C"))
    }

    @Test
    fun `a mark already in focus lands after a quiet spell and a stalled feed after the timeout`() {
        val quiet = assertNotNull(NikonFocusPullRun.start(plan(2), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.SEQUENCE))
        assertEquals(Action.MoveArea(0, 0.2, 0.5, drive = false), quiet.next(0.0, "AF-C"))
        quiet.handle(Event.CommandSucceeded, 0.0)
        quiet.handle(Event.Frame(driving = false), 0.1)
        assertEquals(Status.Landing(0), quiet.status)
        quiet.handle(Event.Frame(driving = null), NikonFocusPullRun.QUIET_LANDING)
        assertEquals(Status.Holding(0), quiet.status)

        val stalled = assertNotNull(NikonFocusPullRun.start(plan(2), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.SEQUENCE))
        stalled.next(0.0, "AF-C")
        stalled.handle(Event.CommandSucceeded, 0.0)
        stalled.handle(Event.Frame(driving = true), 0.1)
        assertEquals(Action.Wait, stalled.next(NikonFocusPullRun.LANDING_TIMEOUT - 0.1, "AF-C"))
        assertEquals(Status.Landing(0), stalled.status)
        stalled.next(NikonFocusPullRun.LANDING_TIMEOUT, "AF-C")
        assertEquals(Status.Holding(0), stalled.status)
    }

    @Test
    fun `drive per point lands on the AF answer and remembers a miss`() {
        val run = assertNotNull(NikonFocusPullRun.start(plan(3, hold = 0.5), NikonFocusPullRoute.DrivePerPoint, NikonFocusPullMode.SEQUENCE))
        assertEquals(Action.MoveArea(0, 0.2, 0.5, drive = true), run.next(0.0, "AF-S"))
        run.handle(Event.AfResult(landed = false), 0.4)
        assertEquals(Status.Holding(0), run.status)
        assertEquals(listOf(0), run.missed)
        assertEquals(Action.MoveArea(1, 0.4, 0.5, drive = true), run.next(0.9, "AF-S"))
        run.handle(Event.CommandSucceeded, 1.0)
        assertEquals(Status.Holding(1), run.status)
        run.handle(Event.NextMark, 1.1)
        assertEquals(Action.MoveArea(2, 0.6, 0.5, drive = true), run.next(1.1, "AF-S"))
        run.handle(Event.AfResult(landed = true), 1.3)
        assertEquals(Action.Finished(Outcome.Completed), run.next(1.3, "AF-S"))
        assertEquals(listOf(0), run.missed)
    }

    @Test
    fun `pull steps one mark per press`() {
        val run = assertNotNull(NikonFocusPullRun.start(plan(2, hold = 8.0), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.PULL))
        assertEquals(Action.MoveArea(0, 0.2, 0.5, drive = false), run.next(0.0, "AF-F"))
        run.handle(Event.CommandSucceeded, 0.0)
        run.handle(Event.Frame(driving = true), 0.1)
        run.handle(Event.Frame(driving = false), 0.2)
        assertEquals(Status.WaitingForNext(0), run.status)
        assertEquals(Action.Wait, run.next(30.0, "AF-F"))
        run.handle(Event.NextMark, 31.0)
        assertEquals(Action.MoveArea(1, 0.4, 0.5, drive = false), run.next(31.0, "AF-F"))
    }

    @Test
    fun `cancel waits for the command in flight then restores`() {
        val run = assertNotNull(NikonFocusPullRun.start(plan(3), NikonFocusPullRoute.Continuous(true), NikonFocusPullMode.SEQUENCE))
        run.next(0.0, "AF-S")
        run.handle(Event.CommandSucceeded, 0.0)
        run.next(0.0, "AF-F")
        run.handle(Event.Cancel, 0.05)
        assertEquals(Action.Wait, run.next(0.05, "AF-F"))
        run.handle(Event.CommandSucceeded, 0.1)
        assertEquals(Action.RestoreFocusMode("AF-S"), run.next(0.1, "AF-F"))
        run.handle(Event.CommandSucceeded, 0.2)
        assertEquals(Status.Finished(Outcome.Cancelled), run.status)
    }

    @Test
    fun `a refused command ends the pull and still restores`() {
        val run = assertNotNull(NikonFocusPullRun.start(plan(2), NikonFocusPullRoute.Continuous(true), NikonFocusPullMode.SEQUENCE))
        run.next(0.0, "AF-S")
        run.handle(Event.CommandSucceeded, 0.0)
        run.next(0.0, "AF-F")
        run.handle(Event.CommandFailed("Device busy"), 0.1)
        assertEquals(Action.RestoreFocusMode("AF-S"), run.next(0.1, "AF-F"))
        run.handle(Event.CommandFailed("Access denied"), 0.2)
        assertEquals(Status.Finished(Outcome.Failed("Device busy")), run.status)
        val refused = assertNotNull(NikonFocusPullRun.start(plan(2), NikonFocusPullRoute.Continuous(true), NikonFocusPullMode.SEQUENCE))
        refused.next(0.0, "AF-S")
        refused.handle(Event.CommandFailed("Access denied"), 0.1)
        assertEquals(Action.Finished(Outcome.Failed("Access denied")), refused.next(0.1, "AF-S"))
    }

    @Test
    fun `the active mark follows the run`() {
        val run = assertNotNull(NikonFocusPullRun.start(plan(2), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.SEQUENCE))
        assertNull(run.activeIndex)
        run.next(0.0, "AF-C")
        assertEquals(0, run.activeIndex)
        assertTrue(run.isRunning)
        run.handle(Event.Cancel, 0.1)
        run.handle(Event.CommandSucceeded, 0.1)
        run.next(0.1, "AF-C")
        assertFalse(run.isRunning)
    }
}
