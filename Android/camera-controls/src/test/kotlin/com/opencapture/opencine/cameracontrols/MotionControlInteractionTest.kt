package com.opencapture.opencine.cameracontrols

import com.opencapture.monitorui.LiveMonitorLayout
import com.opencapture.monitorui.MonitorRect
import com.opencapture.opencine.vocabulary.CameraLabelProfile
import com.opencapture.opencine.vocabulary.GimbalMode
import com.opencapture.opencine.vocabulary.GimbalStickMapping
import com.opencapture.opencine.vocabulary.MotionRefusal
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MotionControlInteractionTest {
    @Test
    fun rearCameraHeadingTurnsRightAndElevationFollowsLookUp() {
        val right = requireNotNull(rearCameraLook(1.0, 0.0, 0.0, 2.0))
        assertEquals(90.0, right.yaw, 1e-8)
        val raised = requireNotNull(rearCameraLook(0.0, 0.707, 0.707, 3.0))
        assertEquals(0.0, raised.yaw, 1e-8)
        assertEquals(45.0, raised.pitch, 1e-8)
        assertEquals(3.0, raised.at)
        // Straight up has no defined pan heading.
        assertEquals(null, rearCameraLook(0.0, 0.0, 1.0, 4.0))
    }

    @Test
    fun verticalPhoneKeepsLiveTiltAndRebasesPanOnlyAfterLeavingThePole() {
        for (mirrored in listOf(false, true)) {
            val heading = PhoneHeading(poseInvertPan = false, mirrored = mirrored)
            heading.update(0.0, 0.0, 1.0, 1.0)
            assertEquals(null, heading.look)
            heading.update(0.0, 1.0, 0.0, 1.125)
            heading.activate()
            heading.update(0.0, 0.0, 1.0, 1.25)
            val vertical = requireNotNull(heading.look)
            assertEquals(0.0, vertical.yaw, 1e-8)
            assertEquals(90.0, vertical.pitch, 1e-8)
            assertEquals(1.25, vertical.at)
            // An unreliable heading in the hysteresis band must not set the new reference.
            heading.update(0.12, 0.0, 0.993, 1.375)
            assertEquals(0.0, requireNotNull(heading.look).yaw, 1e-8)
            heading.update(0.0, -0.15, 0.989, 1.5)
            assertEquals(0.0, requireNotNull(heading.look).yaw, 1e-8)
            heading.update(-0.2, -0.2, 0.959, 1.625)
            assertEquals(if (mirrored) -45.0 else 45.0, requireNotNull(heading.look).yaw, 1e-8)
            heading.update(0.0, 0.0, 0.0, 1.75)
            assertEquals(null, heading.look)
        }
    }

    @Test
    fun verticalHoldRequiresFreshRealSamplesAndCannotResumeAfterLoss() {
        val heading = PhoneHeading(poseInvertPan = false, mirrored = false)
        heading.update(1.0, 0.0, 0.0, 1.0)
        heading.activate()
        heading.update(0.0, 0.0, -1.0, 1.125)
        assertEquals(90.0, requireNotNull(heading.look).yaw, 1e-8)
        assertEquals(-90.0, requireNotNull(heading.look).pitch, 1e-8)
        heading.update(0.0, 0.0, -1.0, 1.375)
        assertEquals(null, heading.look)
        heading.update(0.0, 1.0, 0.0, 1.5)
        assertEquals(null, heading.look)
    }

    @Test
    fun teachingMatchesStickPanWithoutInvertingTiltOrFollowingEncoderFlip() {
        for (flip in listOf(false, true)) {
            for ((selfie, mirror, yaw) in listOf(
                Triple(false, false, 45.0), Triple(false, true, -45.0),
                Triple(true, false, -45.0), Triple(true, true, 45.0),
            )) {
                val mapping = GimbalStickMapping(commanded180 = selfie, selfieFlip = flip)
                val look = requireNotNull(rearCameraLook(0.5, 0.5, 0.707, 2.0, mapping.invertPan, mirror))
                assertEquals(yaw, look.yaw, 1e-8)
                assertEquals(45.0, look.pitch, 0.01)
            }
        }
    }

    /** Steering starts only after the camera reports Follow, and a camera that keeps its mode is named. */
    @Test
    fun switchingToFollowWaitsForTheCameraAndGivesUpWithAReason() {
        val fpv = MotionRefusal.Mode(GimbalMode.FPV)
        for (reported in listOf(fpv, MotionRefusal.ModeUnconfirmed, MotionRefusal.UnknownMode)) {
            assertEquals(null, followWait(2.95, reported))
            assertEquals(FollowWait.Ended(MotionRefusal.FollowNotConfirmed), followWait(3.0, reported))
        }
        // The mode change itself can move the head.
        assertEquals(null, followWait(0.45, null))
        assertEquals(FollowWait.Ready, followWait(0.5, null))
        // Something else took the gimbal, so the wait ends at once.
        for (taken in listOf(MotionRefusal.LiveView, MotionRefusal.OtherMove, MotionRefusal.SubjectTracking)) {
            assertEquals(FollowWait.Ended(taken), followWait(0.05, taken))
        }
        assertEquals(null, followWait(1.0, MotionRefusal.NoPose))
        assertEquals(FollowWait.Ended(MotionRefusal.NoPose), followWait(3.0, MotionRefusal.NoPose))
    }

    @Test
    fun everyRefusalHasItsOwnSentence() {
        val refusals = listOf(MotionRefusal.LiveView, MotionRefusal.Mode(GimbalMode.FPV), MotionRefusal.UnknownMode,
            MotionRefusal.ModeUnconfirmed, MotionRefusal.FollowNotConfirmed, MotionRefusal.UnknownPose, MotionRefusal.NoPose,
            MotionRefusal.PastReach, MotionRefusal.SubjectTracking, MotionRefusal.OtherMove, MotionRefusal.Turning,
            MotionRefusal.Zooming, MotionRefusal.NotFollowing)
        val copy = refusals.map { it.sentence(CameraLabelProfile.standard) }
        assertEquals(refusals.size, copy.map { it.first }.toSet().size)
        assertEquals(listOf("FPV", "Follow"), copy[1].second)
    }

    @Test
    fun defaultPortraitEditorLeavesTheProductionZoomChipVisible() {
        for (safeTop in listOf(0f, 44f, 59f)) {
            for ((width, height) in listOf(390f to 844f, 360f to 640f, 320f to 568f)) {
                val layout = LiveMonitorLayout.fieldMonitor(width, height, 0f, 0f, safeTop, 24f, showsBottomBars = true)
                val zoom = layout.gimbalCluster(true).zoom
                val top = maxOf(8f, safeTop)
                val bounds = MonitorRect(8f, top, width - 16f, height - top - 24f)
                val editor = motionEditorDefaultFrame(bounds, zoom, portrait = true)
                assertFalse(editor.intersects(zoom), "$width × $height must expose the actual zoom chip")
                assertTrue(editor.maxY <= zoom.minY - 8f)
                assertTrue(editor.minY >= maxOf(top, 44f), "Header must avoid system top-edge gestures")
                assertEquals(minOf(420f, zoom.minY - 8f - maxOf(top, 44f)), editor.height)
            }
        }
    }

    @Test
    fun landscapePhoneControlClearsTheRecordingTimerAndKeepsPlaybackOnScreen() {
        val layout = LiveMonitorLayout.fieldMonitor(914f, 411f, 32f, 0f, 0f, 0f, showsBottomBars = true)
        val bounds = MonitorRect(32f, 8f, 874f, 395f)
        val zoom = layout.gimbalCluster(true).zoom
        val editor = layout.motionEditorFrame(bounds, zoom, recordedMove = true)
        assertTrue(editor.minY >= layout.topDeck.maxY + 8f)
        assertTrue(editor.maxY <= bounds.maxY)
        assertEquals(motionEditorDefaultFrame(bounds, zoom, portrait = false),
            layout.motionEditorFrame(bounds, zoom, recordedMove = false))
    }

    @Test
    fun defaultLandscapeOrMissingZoomPreservesCenteredPlacement() {
        val bounds = MonitorRect(8f, 8f, 828f, 374f)
        val zoom = MonitorRect(650f, 220f, 44f, 36f)
        assertEquals(MonitorRect(252f, 8f, 340f, 374f), motionEditorDefaultFrame(bounds, zoom, portrait = false))
        val portrait = MonitorRect(8f, 44f, 374f, 776f)
        assertEquals(MonitorRect(25f, 222f, 340f, 420f),
            motionEditorDefaultFrame(portrait, MonitorRect(0f, 0f, 0f, 0f), portrait = true))
    }

    @Test
    fun heightLimitedEditorNeverCrashesOnFractionalOrTinyBounds() {
        // Sentry OPENPOCKETCINE-ANDROID-6/7/8: (maxY - minY) rounds so maxY - height lands an ULP
        // below minY, and coerceIn threw on the empty range.
        val rounding = MonitorRect(8f, 81.297005f, 700f, 419.5853f)
        assertEquals(81.297005f, motionEditorDefaultFrame(rounding, MonitorRect(0f, 0f, 0f, 0f), portrait = false).minY)
        // Portrait bounds ending above the 44 dp gesture reserve must not yield a negative height.
        val tiny = motionEditorDefaultFrame(MonitorRect(8f, 8f, 300f, 20f), MonitorRect(0f, 0f, 0f, 0f), portrait = true)
        assertTrue(tiny.height >= 0f)
    }

    /** One pointer sample; a null [expected] feeds the gesture without asserting. */
    private data class DragStep(
        val elapsedMs: Long,
        val distance: Float,
        val expected: MotionControlDragGesture.Ownership?,
        val childConsumed: Boolean = false,
    )

    @Test
    fun dragOwnershipFollowsImmediacyHoldSlopAndChildConsumption() {
        val tracking = MotionControlDragGesture.Ownership.TRACKING
        val dragging = MotionControlDragGesture.Ownership.DRAGGING
        val yielded = MotionControlDragGesture.Ownership.YIELDED
        // why to (immediate, pointer samples); each case starts a fresh gesture with 8 dp slop.
        val cases = listOf(
            "pill drag keeps exclusive ownership through release even after returning to start" to (true to listOf(
                DragStep(10, 2f, tracking),
                DragStep(30, 12f, dragging),
                DragStep(70, 0f, dragging),
                DragStep(90, 0f, dragging), // release
            )),
            "intentional pill tap passes" to (true to listOf(DragStep(140, 2f, tracking))),
            "long pill hold consumes release" to (true to listOf(DragStep(300, 0f, dragging))),
            "editor direct drag starts without hold like scopes" to (false to listOf(
                DragStep(40, 2f, tracking),
                DragStep(50, 12f, dragging),
                DragStep(80, 30f, dragging),
            )),
            "editor hold without move does not claim so waypoint taps fire" to (false to listOf(
                DragStep(300, 0f, tracking),
                DragStep(450, 2f, tracking),
            )),
            "editor yields when child consumes for duration dial or slider" to (false to listOf(
                DragStep(50, 12f, yielded, childConsumed = true),
                DragStep(500, 30f, yielded, childConsumed = true),
            )),
            "yielded ownership stays even if child stops consuming" to (false to listOf(
                DragStep(50, 12f, null, childConsumed = true),
                DragStep(80, 0f, yielded),
            )),
        )
        for ((why, case) in cases) {
            val (immediate, steps) = case
            val drag = MotionControlDragGesture(immediate = immediate, slop = 8f)
            for (step in steps) {
                val ownership = drag.update(step.elapsedMs, step.distance, childConsumed = step.childConsumed)
                if (step.expected != null) assertEquals(step.expected, ownership, "$why at ${step.elapsedMs} ms")
            }
        }
    }

    @Test
    fun rulerUsesHalfSecondStepsAndStopsAtBothBounds() {
        assertEquals(5.5, motionDurationAfterDrag(5.0, -12f, 0.5))
        assertEquals(4.5, motionDurationAfterDrag(5.0, 12f, 0.5))
        assertEquals(0.5, motionDurationAfterDrag(5.0, 1000f, 0.5))
        assertEquals(120.0, motionDurationAfterDrag(5.0, -4000f, 0.5))
    }

    @Test
    fun selfieRotationAndMirrorReflectBothMarkersAndPreviewCoordinates() {
        for (selfieFlip in listOf(false, true)) {
            for (selfie in listOf(false, true)) {
                val mapping = GimbalStickMapping(commanded180 = selfie, selfieFlip = selfieFlip)
                for (mirror in listOf(false, true)) {
                    assertEquals(if (selfie != mirror) 0.8 else 0.2,
                        motionOverlayX(0.2, mapping.invertPan, mirror), 1e-9)
                    assertEquals(0.5, motionOverlayX(0.5, mapping.invertPan, mirror), 1e-9)
                }
            }
        }
    }

    @Test
    fun panInversionAndMirrorReflectBothMarkersAndPreviewCoordinates() {
        for (invertPan in listOf(false, true)) {
            for (mirror in listOf(false, true)) {
                assertEquals(if (invertPan != mirror) 0.8 else 0.2, motionOverlayX(0.2, invertPan, mirror), 1e-9)
                assertEquals(0.5, motionOverlayX(0.5, invertPan, mirror), 1e-9)
            }
        }
    }
}
