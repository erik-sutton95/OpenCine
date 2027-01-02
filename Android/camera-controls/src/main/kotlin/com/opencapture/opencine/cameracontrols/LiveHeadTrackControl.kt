package com.opencapture.opencine.cameracontrols

import android.view.ViewTreeObserver
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.opencapture.monitorui.LiveMonitorLayout
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.opencine.appkit.HeadphoneMotionBridge
import com.opencapture.opencine.motion.HeadTrack
import kotlin.math.abs
import kotlin.math.roundToInt

/** Keep STOP reachable above the joystick. Leaving this live surface releases the lock. */
@Composable
internal fun LiveHeadTrackControl(bridge: HeadphoneMotionBridge, layout: LiveMonitorLayout) {
    val state by bridge.state.collectAsState()
    if (!state.enabled) return
    val view = LocalView.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(bridge, view, lifecycle) {
        val pause = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) bridge.onFocusLost()
        }
        val focus = ViewTreeObserver.OnWindowFocusChangeListener { focused -> if (!focused) bridge.onFocusLost() }
        lifecycle.addObserver(pause)
        view.viewTreeObserver.addOnWindowFocusChangeListener(focus)
        onDispose {
            lifecycle.removeObserver(pause)
            if (view.viewTreeObserver.isAlive) view.viewTreeObserver.removeOnWindowFocusChangeListener(focus)
            bridge.onFocusLost()
        }
    }

    val cluster = layout.gimbalCluster(true)
    val anchor = cluster.headTrack
    val top = layout.safeTop + 8f
    val beside = anchor.maxY - top < 168f && cluster.bounds.minX - layout.safeLeading >= 222f
    val right = if (beside) cluster.bounds.minX - 8f else anchor.maxX
    val bottom = if (beside) cluster.stick.maxY else anchor.maxY
    val width = minOf(240f, right - layout.safeLeading - 8f).coerceAtLeast(1f)
    Box(Modifier.offset((right - width).dp, top.dp).size(width.dp, (bottom - top).coerceAtLeast(1f).dp),
        contentAlignment = Alignment.BottomEnd) {
        Column(Modifier.fillMaxWidth().monitorGlass(ChromeShape).padding(6.dp),
            verticalArrangement = Arrangement.spacedBy(4.dp)) {
            // The action row keeps its place as telemetry appears or disappears.
            Column(Modifier.weight(1f, fill = false), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                Text(state.statusText, color = LiveDesign.secondary, style = LiveType.ui(11f))
                state.axisPose?.let { pose ->
                    Row(Modifier.fillMaxWidth().testTag("motion.headTrack.dials")) {
                        AxisDial(stringResource(R.string.controls_head_yaw), pose.yawDeg, pose.gimbalYawDeg, HeadTrack::yawDialDeg)
                        AxisDial(stringResource(R.string.controls_head_pitch), pose.pitchDeg, pose.gimbalPitchDeg, HeadTrack::pitchDialDeg)
                        AxisDial(stringResource(R.string.controls_head_roll), pose.rollDeg, null, HeadTrack::yawDialDeg)
                    }
                }
            }
            val stop = state.canStop
            key(stop) {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    Row(Modifier.weight(1f).heightIn(min = 44.dp).testTag("motion.headTrack")
                        .background(if (stop) MonitorPalette.recording else LiveDesign.accentDim, RoundedCornerShape(8.dp))
                        .chromeClickable(enabled = stop || state.axisPose != null) {
                            if (stop) bridge.stop()
                            else if (view.hasWindowFocus() && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) {
                                bridge.calibrateOrStop()
                            }
                        }.semantics { role = Role.Button }.padding(horizontal = 4.dp),
                        horizontalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterHorizontally),
                        verticalAlignment = Alignment.CenterVertically) {
                        if (!stop) MonitorIcon(MonitorIcon.COMPASS, null, Modifier.size(16.dp), LiveDesign.accent)
                        Text(stringResource(if (stop) R.string.controls_stop_caps else R.string.controls_calibrate_head_lock),
                            color = if (stop || state.axisPose != null) LiveDesign.text else LiveDesign.muted,
                            style = LiveType.ui(12f, FontWeight.Bold))
                    }
                    if (state.canRecenter) {
                        Box(Modifier.heightIn(min = 44.dp).testTag("motion.headTrack.recenter")
                            .chromeClickable(onClick = bridge::recenter).semantics { role = Role.Button }
                            .padding(horizontal = 6.dp), contentAlignment = Alignment.Center) {
                            Text(stringResource(R.string.controls_head_recenter), color = LiveDesign.accent,
                                style = LiveType.ui(12f, FontWeight.SemiBold))
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun RowScope.AxisDial(label: String, head: Double, gimbal: Double?, rotation: (Double) -> Double) {
    val headDeg = head.roundToInt()
    val gimbalDeg = gimbal?.roundToInt()
    val headText = pluralStringResource(R.plurals.controls_head_axis, abs(headDeg), label, headDeg)
    val bodyText = gimbalDeg?.let { pluralStringResource(R.plurals.controls_gimbal_axis, abs(it), label, it) }
    val white = LiveDesign.text
    val accent = LiveDesign.accent
    Column(Modifier.weight(1f).clearAndSetSemantics {
        contentDescription = listOfNotNull(headText, bodyText).joinToString(", ")
    }, horizontalAlignment = Alignment.CenterHorizontally) {
        Text(label, color = LiveDesign.secondary, style = LiveType.ui(10f))
        Canvas(Modifier.size(32.dp)) {
            drawCircle(white.copy(alpha = 0.3f), style = Stroke(1.dp.toPx()))
            if (gimbal != null) pointer(rotation(gimbal), accent, 0.47f)
            pointer(rotation(head), white, 0.35f)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text("$headDeg°", color = white, style = LiveType.mono(10f))
            if (gimbalDeg != null) Text("$gimbalDeg°", color = accent, style = LiveType.mono(10f))
        }
    }
}

private fun DrawScope.pointer(angle: Double, color: Color, length: Float) {
    rotate(angle.toFloat()) {
        val tip = center - Offset(0f, size.height * length)
        drawLine(color, center, tip, 2.dp.toPx(), StrokeCap.Round)
        val wing = Offset(3.dp.toPx(), 4.dp.toPx())
        drawLine(color, tip, tip + wing, 2.dp.toPx(), StrokeCap.Round)
        drawLine(color, tip, tip + Offset(-wing.x, wing.y), 2.dp.toPx(), StrokeCap.Round)
    }
}
