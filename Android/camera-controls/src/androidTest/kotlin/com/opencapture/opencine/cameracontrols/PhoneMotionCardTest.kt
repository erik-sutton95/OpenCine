package com.opencapture.opencine.cameracontrols

import android.content.Context
import android.content.pm.ActivityInfo
import android.graphics.Rect
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.opencapture.monitorui.LiveMonitorLayout
import com.opencapture.opencine.core.SupportStatus
import com.opencapture.opencine.motion.GimbalProgram
import com.opencapture.opencine.motion.GimbalWaypoint
import com.opencapture.opencine.motion.GimbalWaypointSlot
import com.opencapture.opencine.motion.MotionAxis
import com.opencapture.opencine.motion.MotionBounds
import com.opencapture.opencine.motion.MotionCapabilities
import com.opencapture.opencine.motion.MotionReferenceFrame
import com.opencapture.opencine.vocabulary.CameraLabelProfile
import com.opencapture.opencine.vocabulary.CameraStatus
import com.opencapture.opencine.vocabulary.GimbalDoubleTap
import com.opencapture.opencine.vocabulary.GimbalMode
import com.opencapture.opencine.vocabulary.GimbalRamp
import com.opencapture.opencine.vocabulary.GimbalSpeed
import com.opencapture.opencine.vocabulary.MotionRefusal
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.flow.MutableStateFlow
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith

/**
 * The real motion card over a SIMULATED gimbal and the device's own rotation sensor. Its buttons stay
 * on the screen, below the status line and at full touch height, in both orientations and at the
 * largest type. While the phone steers, the card is away and one column at the left has the buttons. With the instrumentation argument `motionCardSnapshots=true`, each state is captured to
 * `/data/local/tmp/motion-card/<state>-<orientation>.png` on the device, for review.
 */
@RunWith(AndroidJUnit4::class)
class PhoneMotionCardTest {
    @Test fun thePhoneTabKeepsItsButtonsInReach() = checkStates(fontScale = 1f)

    @Test fun thePhoneTabFitsTheLargestType() = checkStates(fontScale = 2f)

    private fun checkStates(fontScale: Float) = withCard(fontScale) { card, orientation ->
        val name = if (fontScale > 1f) "$orientation-largest" else orientation
        card.awaitButtons("steer")
        card.snapshot("idle-$name")
        assertFalse("Nothing moves until Steer is tapped", card.camera.started)

        card.gate.refusal = MotionRefusal.Mode(GimbalMode.FPV)
        card.tap("motion.teach.steer")
        card.awaitButtons("steer", "follow")
        card.awaitStatus("The camera is in FPV. Phone Control needs Follow.")
        card.snapshot("refusal-$name")

        card.tap("motion.teach.follow")
        card.awaitColumn("center", "start", "stop")
        assertNull("The card is away while the phone steers", card.find("motion.editor"))
        card.snapshot("steering-$name")

        card.tap("motion.teach.start")
        card.awaitColumn("center", "save", "stop")
        SystemClock.sleep(1_500)
        card.snapshot("saving-$name")
        card.tap("motion.teach.save")
        card.awaitButtons("play", "steer")
        card.awaitStatus("Path saved")
        card.snapshot("saved-$name")

        card.tap("motion.tab.waypoints")
        card.await("motion.startStop")
        assertNull(card.find("motion.teach.steer"))
        card.snapshot("waypoints-$name")
    }

    private fun withCard(fontScale: Float, body: (Card, String) -> Unit) {
        for (landscape in listOf(false, true)) ActivityScenario.launch(MediaSelectionTestActivity::class.java).use { scenario ->
            lateinit var card: Card
            scenario.onActivity { activity ->
                card = Card(activity)
                activity.requestedOrientation = if (landscape) ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                    else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                activity.setContent {
                    CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale)) {
                        BoxWithConstraints(Modifier.fillMaxSize().background(Color(0xFF3A4652))) {
                            val layout = LiveMonitorLayout.fieldMonitor(maxWidth.value, maxHeight.value, 0f, 0f, 24f, 24f,
                                showsBottomBars = true)
                            LiveGimbalOverlay(card.host, layout, layout.feed, uiLocked = false,
                                zoomBounds = layout.gimbalCluster(true).zoom)
                        }
                    }
                }
            }
            try {
                card.awaitTurned(landscape)
                body(card, if (landscape) "landscape" else "portrait")
            } finally {
                scenario.onActivity { card.close() }
            }
        }
    }

    /** SIMULATED: a gimbal that rests level and takes every target. */
    private class Camera : TeachRepeatCamera {
        var started = false
        override val key = "SIMULATED"
        override val current = true
        override val capabilities = MotionCapabilities(setOf(MotionAxis.PAN, MotionAxis.TILT, MotionAxis.ZOOM),
            MotionReferenceFrame.HANDLE, MotionBounds(-58.0..230.0, -95.0..95.0), null, 300.milliseconds, .15,
            SupportStatus.SUPPORTED)
        private var pose = GimbalWaypoint(0.0, 0.0, 1.0)
        override suspend fun feedback() = pose
        override suspend fun aim(target: GimbalWaypoint, zoom: Double?): Boolean {
            started = true
            pose = target
            return true
        }
        override fun stop() = Unit
    }

    private class Gate : TeachRepeatGate {
        override var refusal: MotionRefusal? = null
        override fun requestFollow(): Boolean {
            refusal = null
            return true
        }
    }

    private class Card(context: Context) {
        private val storage = context.getSharedPreferences("test.motion.card", Context.MODE_PRIVATE).also {
            it.edit().clear().commit()
        }
        val camera = Camera()
        val gate = Gate()
        private val controller = TeachRepeatController(context, storage, "card.", gate) {
            camera.takeIf { gate.refusal == null }
        }.also { it.phoneTab = true }
        val host: GimbalChromeHost = Host(controller)

        fun close() {
            controller.cancel()
            storage.edit().clear().commit()
        }

        fun awaitStatus(text: String) {
            val _ = until("the status \"$text\"") { statusLine()?.takeIf { it.text?.toString() == text } }
        }

        /** Compose keeps the sentence on the line's own text child. */
        private fun statusLine(): AccessibilityNodeInfo? = find("motion.teach.status")?.let { line ->
            (0 until line.childCount).mapNotNull(line::getChild).firstOrNull { it.refresh() && it.text != null } ?: line
        }

        fun tap(tag: String) {
            assertTrue("$tag takes a tap", await(tag).performAction(AccessibilityNodeInfo.ACTION_CLICK))
        }

        fun awaitButtons(vararg ids: String) {
            val density = InstrumentationRegistry.getInstrumentation().targetContext.resources.displayMetrics.density
            val nodes = ids.map { await("motion.teach.$it") }
            val screen = Rect().also { checkNotNull(automation.rootInActiveWindow).getBoundsInScreen(it) }
            val status = Rect().also(await("motion.teach.status")::getBoundsInScreen)
            assertTrue("The status line leaves the screen: $status", screen.contains(status))
            for ((id, node) in ids.zip(nodes)) {
                val frame = Rect().also(node::getBoundsInScreen)
                assertTrue("$id leaves the screen: $frame", screen.contains(frame))
                assertTrue("$id is a full touch target: $frame", frame.height() >= 44 * density - 1)
                assertTrue("$id covers the status line", frame.top >= status.bottom - 1)
            }
        }

        /** One column at the left of the picture, every button at full touch height. */
        fun awaitColumn(vararg ids: String) {
            val density = InstrumentationRegistry.getInstrumentation().targetContext.resources.displayMetrics.density
            val frames = ids.map { id -> Rect().also(await("motion.teach.$id")::getBoundsInScreen) }
            val screen = Rect().also { checkNotNull(automation.rootInActiveWindow).getBoundsInScreen(it) }
            for ((id, frame) in ids.zip(frames)) {
                assertTrue("$id leaves the screen: $frame", screen.contains(frame))
                assertTrue("$id is a full touch target: $frame", frame.height() >= 44 * density - 1)
                assertTrue("$id stands in the picture: $frame", frame.right < screen.width() * .3f)
            }
            assertTrue("The buttons stack: $frames", frames.zipWithNext().all { (upper, lower) -> upper.bottom <= lower.top })
        }

        fun awaitTurned(landscape: Boolean) = until("the requested orientation") {
            val root = automation.rootInActiveWindow ?: return@until null
            val frame = Rect().also(root::getBoundsInScreen)
            root.takeIf { (frame.width() > frame.height()) == landscape }
        }

        fun await(tag: String): AccessibilityNodeInfo = until(tag) { find(tag) }

        fun find(tag: String): AccessibilityNodeInfo? {
            val pending = ArrayDeque<AccessibilityNodeInfo>()
            automation.rootInActiveWindow?.let(pending::add)
            while (pending.isNotEmpty()) {
                val node = pending.removeFirst()
                // The automation may hold the node as it was before the last change.
                if (node.isVisibleToUser && tag(node) == tag && node.refresh()) return node
                for (i in 0 until node.childCount) node.getChild(i)?.let(pending::add)
            }
            return null
        }

        fun snapshot(name: String) {
            if (InstrumentationRegistry.getArguments().getString("motionCardSnapshots") != "true") return
            SystemClock.sleep(900)
            for (command in listOf("mkdir -p $SNAPSHOTS", "screencap -p $SNAPSHOTS/$name.png")) {
                val _ = ParcelFileDescriptor.AutoCloseInputStream(automation.executeShellCommand(command)).use { it.readBytes() }
            }
        }

        private fun tag(node: AccessibilityNodeInfo): String? {
            val key = "androidx.compose.ui.semantics.testTag"
            if (key in node.availableExtraData) node.refreshWithExtraData(key, Bundle())
            return node.extras.getCharSequence(key)?.toString()
        }

        private fun until(what: String, look: () -> AccessibilityNodeInfo?): AccessibilityNodeInfo {
            val end = SystemClock.uptimeMillis() + 10_000
            while (SystemClock.uptimeMillis() < end) {
                InstrumentationRegistry.getInstrumentation().waitForIdleSync()
                look()?.let { return it }
                SystemClock.sleep(32)
            }
            fail("The card must show $what; the status is ${statusLine()?.text}")
            throw AssertionError()
        }

        private val automation get() = InstrumentationRegistry.getInstrumentation().uiAutomation
    }

    private class Host(override val teachRepeat: TeachRepeatController) : GimbalChromeHost {
        override var liveGimbalPanel by mutableStateOf(LiveGimbalPanel.EDITOR)
        override var gimbalFloatCenter by mutableStateOf<Offset?>(null)
        override val liveChromeInteractive = true
        override val isEditingChrome = false
        override val mirrorsHorizontally = false
        override val labelProfile = CameraLabelProfile.standard
        override val waypointWideHFovDeg = 80.0
        override val gimbalRamp = GimbalRamp.OFF
        override val gimbalDoubleTap = GimbalDoubleTap.RECENTER
        override fun updateGimbalRamp(value: GimbalRamp) = Unit
        override fun updateGimbalDoubleTap(value: GimbalDoubleTap) = Unit
        override val connectedCameraId = "SIMULATED"
        override val phase: Any = "live"
        override val phaseFlow = MutableStateFlow(phase)
        override val gimbalMode = MutableStateFlow(GimbalMode.FOLLOW)
        override val gimbalSpeed = MutableStateFlow(GimbalSpeed.DEFAULT)
        override val gimbalProgram = MutableStateFlow(GimbalProgram())
        override val gimbalMoveRunning = MutableStateFlow(false)
        override val gimbalMovePaused = MutableStateFlow(false)
        override val gimbalMoveCountdown = MutableStateFlow<Int?>(null)
        override val gimbalPoseInvertPan = MutableStateFlow(false)
        override val chromeStatus = MutableStateFlow(CameraStatus())
        override val canRunProgrammedMove = false
        override fun predictedGimbalWaypoint(nowSeconds: Double): GimbalWaypoint? = null
        override fun programmedZoomUnavailableReason(status: CameraStatus): String? = null
        override fun setGimbalMode(mode: GimbalMode) = Unit
        override fun setGimbalSpeed(speed: GimbalSpeed) = Unit
        override fun setGimbalWaypoint(slot: GimbalWaypointSlot) = Unit
        override fun clearGimbalWaypoint(slot: GimbalWaypointSlot) = Unit
        override fun setGimbalLegDuration(ab: Double?, bc: Double?) = Unit
        override fun setGimbalSmoothness(value: Double) = Unit
        override fun setGimbalLoop(enabled: Boolean) = Unit
        override fun clearGimbalProgram() = Unit
        override fun runProgrammedMove() = Unit
        override fun restartProgrammedMove() = Unit
        override fun pauseProgrammedMove() = Unit
        override fun resumeProgrammedMove() = Unit
        override fun cancelProgrammedMove() = Unit
    }

    private companion object {
        const val SNAPSHOTS = "/data/local/tmp/motion-card"
    }
}
