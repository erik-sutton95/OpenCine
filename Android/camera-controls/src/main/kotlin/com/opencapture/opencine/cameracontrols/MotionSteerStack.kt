package com.opencapture.opencine.cameracontrols

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.monitorui.MonitorMaterial
import com.opencapture.monitorui.MonitorPalette
import com.opencapture.monitorui.monitorMaterial
import com.opencapture.opencine.motion.TeachRepeat.Phase
import com.opencapture.opencine.vocabulary.CameraLabelProfile
import kotlin.math.min
import kotlinx.coroutines.delay

internal const val STEER_STACK_WIDTH = 68f
internal const val STEER_STACK_HEIGHT = 174f

/**
 * The buttons while the phone steers or a saved path plays: one slim column at the left of the picture
 * that can be dragged anywhere. The card is away, so the picture stays in view. Stop is always the last
 * button. Swift twin: MotionSteerStack.
 */
@Composable
internal fun MotionSteerStack(controller: TeachRepeatController, profile: CameraLabelProfile, statusTrailing: Boolean) {
    val density = LocalDensity.current
    Box {
        // The names stay one size under their icons. The sentence beside them grows.
        CompositionLocalProvider(LocalDensity provides Density(density.density, 1f)) {
            Column(
                Modifier.testTag("motion.steer")
                    .monitorMaterial(MonitorMaterial.Expanded, RoundedCornerShape(16.dp))
                    .padding(5.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                val steering = controller.phase == Phase.STEERING
                val teaching = controller.phase == Phase.TEACHING
                if (steering || (teaching && !controller.awaitingSave)) {
                    StackButton(stringResource(R.string.teach_center), "center", icon = MonitorIcon.LOCATE_FIXED,
                        onClick = controller::center)
                }
                if (steering) {
                    StackButton(stringResource(R.string.motion_save_path), "start", LiveDesign.accent, LiveDesign.background,
                        MonitorIcon.ROUTE, onClick = controller::recordSteering)
                } else if (teaching) {
                    StackButton(stringResource(R.string.controls_save), "save", LiveDesign.accent, LiveDesign.background,
                        MonitorIcon.CHECK, onClick = controller::save,
                        label = stringResource(if (controller.awaitingSave) R.string.controls_save else R.string.teach_stop_save))
                }
                if (teaching || controller.phase == Phase.ARMED || controller.phase == Phase.COUNTDOWN) {
                    StackButton(stringResource(R.string.controls_cancel), "stop", icon = MonitorIcon.X, onClick = controller::cancel)
                } else {
                    StackButton(stringResource(R.string.controls_stop), "stop", MonitorPalette.recording, onClick = controller::cancel)
                }
            }
        }
        CompositionLocalProvider(LocalDensity provides Density(density.density, min(density.fontScale, 1.35f))) {
            StackStatus(controller, profile, Modifier
                .align(if (statusTrailing) Alignment.TopEnd else Alignment.TopStart)
                .layout { measurable, _ ->
                    // Beside the column and outside its size, so news never moves the buttons.
                    val chip = measurable.measure(Constraints(maxWidth = 240.dp.roundToPx()))
                    val gap = 8.dp.roundToPx()
                    layout(0, 0) { chip.place(if (statusTrailing) gap else -chip.width - gap, 0) }
                })
        }
    }
}

@Composable
private fun StackStatus(controller: TeachRepeatController, profile: CameraLabelProfile, modifier: Modifier) {
    val steady = controller.phase == Phase.STEERING && controller.limitedAxis == null
    var hint by remember { mutableStateOf(true) }
    // What to do is worth a moment. After that only news is.
    LaunchedEffect(controller.phase == Phase.STEERING) {
        hint = true
        if (controller.phase == Phase.STEERING) {
            delay(4_000)
            hint = false
        }
    }
    AnimatedVisibility(hint || !steady, modifier, enter = EnterTransition.None, exit = fadeOut()) {
        Text(
            controller.statusText(profile),
            color = LiveDesign.text,
            style = LiveType.mono(12f, FontWeight.SemiBold),
            modifier = Modifier.testTag("motion.teach.status")
                .semantics { liveRegion = LiveRegionMode.Polite }
                .monitorMaterial(MonitorMaterial.Expanded, RoundedCornerShape(10.dp))
                .padding(horizontal = 10.dp, vertical = 7.dp),
        )
    }
}

/** An icon over its name. Without an [icon] it is the stop square. */
@Composable
private fun StackButton(
    title: String, id: String, fill: Color = LiveDesign.glassBright, tint: Color = LiveDesign.text,
    icon: MonitorIcon? = null, label: String = title, onClick: () -> Unit,
) {
    Column(
        Modifier.size(58.dp, 52.dp)
            .background(fill, RoundedCornerShape(12.dp))
            .chromeClickable(onClick = onClick)
            .testTag("motion.teach.$id")
            .then(if (label == title) Modifier else Modifier.semantics { contentDescription = label })
            .padding(horizontal = 3.dp),
        verticalArrangement = Arrangement.spacedBy(4.dp, Alignment.CenterVertically),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.size(20.dp), contentAlignment = Alignment.Center) {
            if (icon == null) Box(Modifier.size(14.dp).background(tint, RoundedCornerShape(2.dp)))
            else MonitorIcon(icon, null, Modifier.size(20.dp), tint)
        }
        Text(title, color = tint, style = LiveType.ui(10f, FontWeight.SemiBold), maxLines = 1, softWrap = false,
            autoSize = TextAutoSize.StepBased(6.sp, 10.sp, .5.sp))
    }
}
