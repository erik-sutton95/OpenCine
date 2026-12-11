package com.opencapture.opencine.nikon

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.async
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.currentTime
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** The Android adapter that runs a [NikonFocusPullRun] against a camera session. */
@OptIn(ExperimentalCoroutinesApi::class)
class NikonFocusPullDriverTest {
    private class Camera {
        val sent = mutableListOf<String>()
        var refuse: String? = null

        suspend fun move(point: CameraFocusPoint, style: TouchFocusStyle): Boolean {
            if (refuse != null) throw CameraFocusException.CommandRejected
            sent += "area ${point.x},${point.y} ${style.name}"
            return true
        }

        suspend fun focusMode(mode: String) {
            sent += "mode $mode"
        }
    }

    private fun TestScope.driver(camera: Camera) =
        NikonFocusPullDriver(
            moveArea = camera::move,
            writeFocusMode = camera::focusMode,
            nowSeconds = { currentTime / 1000.0 },
        )

    private fun plan(vararg xs: Double) = NikonFocusPullPlan().apply {
        setNewHold(1.0)
        xs.forEach { add(it, 0.5) }
    }

    private fun focus(driving: Boolean?) =
        LiveFocusInfo(
            coordinateWidth = 6_000,
            coordinateHeight = 3_400,
            result = LiveFocusResult.UNKNOWN,
            subjectDetectionActive = false,
            trackingAFActive = false,
            selectedBoxIndex = null,
            boxes = emptyList(),
            focusDriving = driving,
        )

    @Test
    fun `a sequence from AF-S rides AF-F, moves without driving and restores`() = runTest {
        val camera = Camera()
        val driver = driver(camera)
        var mode = "AF-S"
        val run = assertNotNull(
            NikonFocusPullRun.start(plan(0.25, 0.75), NikonFocusPullRoute.Continuous(true), NikonFocusPullMode.SEQUENCE),
        )
        val outcome = async { driver.drive(run, focusMode = { mode }, coordinateSpace = { 6_000 to 3_400 }) }
        runCurrent()
        mode = "AF-F"
        // The first mark: the body racks, then stops driving.
        testScheduler.advanceTimeBy(100)
        driver.onFrame(focus(true))
        testScheduler.advanceTimeBy(300)
        driver.onFrame(focus(false))
        // One second of hold, then the second mark lands and the pull ends.
        testScheduler.advanceTimeBy(1_100)
        driver.onFrame(focus(true))
        testScheduler.advanceTimeBy(100)
        driver.onFrame(focus(false))
        testScheduler.advanceTimeBy(200)
        assertEquals(NikonFocusPullRun.Outcome.Completed, outcome.await())
        assertEquals(
            listOf("mode AF-F", "area 1500,1700 CINEMATIC", "area 4500,1700 CINEMATIC", "mode AF-S"),
            camera.sent,
        )
        assertNull(driver.run)
    }

    @Test
    fun `photo marks drive AF on every move`() = runTest {
        val camera = Camera()
        val driver = driver(camera)
        val run = assertNotNull(NikonFocusPullRun.start(plan(0.5), NikonFocusPullRoute.DrivePerPoint, NikonFocusPullMode.SEQUENCE))
        assertEquals(
            NikonFocusPullRun.Outcome.Completed,
            driver.drive(run, focusMode = { "AF-S" }, coordinateSpace = { 6_000 to 3_400 }),
        )
        assertEquals(listOf("area 3000,1700 INSTANT"), camera.sent)
    }

    @Test
    fun `a refusal ends the pull with the camera's reason and no picture space fails it at once`() = runTest {
        val camera = Camera().apply { refuse = "Device busy" }
        val run = assertNotNull(NikonFocusPullRun.start(plan(0.5, 0.6), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.SEQUENCE))
        val refused = driver(camera).drive(run, focusMode = { "AF-C" }, coordinateSpace = { 6_000 to 3_400 })
        assertEquals(NikonFocusPullRun.Outcome.Failed::class, refused::class)

        val blind = assertNotNull(NikonFocusPullRun.start(plan(0.5), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.SEQUENCE))
        val outcome = driver(Camera()).drive(blind, focusMode = { "AF-C" }, coordinateSpace = { null })
        assertEquals(NikonFocusPullRun.Outcome.Failed(NikonFocusPullDriver.NO_PICTURE), outcome)
    }

    @Test
    fun `cancel from the transport ends a hold and the run reports cancelled`() = runTest {
        val camera = Camera()
        val driver = driver(camera)
        val run = assertNotNull(NikonFocusPullRun.start(plan(0.2, 0.8), NikonFocusPullRoute.Continuous(false), NikonFocusPullMode.SEQUENCE))
        val outcome = async { driver.drive(run, focusMode = { "AF-C" }, coordinateSpace = { 6_000 to 3_400 }) }
        runCurrent()
        testScheduler.advanceTimeBy(500)
        driver.onFrame(focus(false))
        assertEquals(NikonFocusPullRun.Status.Holding(0), driver.run?.status)
        driver.cancel()
        testScheduler.advanceTimeBy(100)
        assertEquals(NikonFocusPullRun.Outcome.Cancelled, outcome.await())
        assertEquals(listOf("area 1200,1700 CINEMATIC"), camera.sent)
    }
}
