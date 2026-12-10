package com.opencapture.opencine.cameracontrols

import androidx.compose.foundation.layout.Box
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.LayoutCoordinates
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.platform.LocalDensity
import com.opencapture.monitorui.MonitorFloatingDrag
import com.opencapture.monitorui.MonitorFocusAccessoryLayout
import com.opencapture.monitorui.MonitorScopePoint
import com.opencapture.monitorui.monitorChromeHidden
import com.opencapture.opencine.appkit.LocalOperatorHaptics

/** The gimbal window's hold before a drag claims the expanded editor. */
private const val ACCESSORY_HOLD_MS = 300L

/**
 * The focus accessory on the live surface, moved like the gimbal window: a drag previews locally
 * ([MonitorFloatingDrag]) and stores its centre for the current orientation on release; the lock, a
 * geometry change or leaving the surface cancels it and the panel returns to its stored place. The
 * expanded editor claims a drag after a hold, so its own controls keep theirs; the compact transport
 * follows the finger at once, and a tap still reaches its buttons. Swift twin: `MonitorFocusAccessoryFrame`.
 */
@Composable
internal fun MonitorFocusAccessoryFrame(
    accessory: MonitorOperatorFocusAccessoryViews, placement: MonitorFocusAccessoryLayout,
    movable: Boolean, acceptsTouches: Boolean, hidden: Boolean,
) {
    val density = LocalDensity.current
    val haptics = LocalOperatorHaptics.current
    val drag = remember { MonitorFloatingDrag<MonitorScopePoint>() }
    val currentPlacement by rememberUpdatedState(placement)
    val currentAccessory by rememberUpdatedState(accessory)
    var coords by remember { mutableStateOf<LayoutCoordinates?>(null) }
    val canMove = movable && acceptsTouches && !hidden
    DisposableEffect(canMove, placement.bounds, placement.canvas, placement.compact) {
        onDispose { drag.cancel() }
    }
    val shown = drag.preview?.let(placement::frame) ?: placement.frame
    val move = if (!canMove) Modifier else Modifier.pointerInput(placement.bounds, placement.canvas, placement.compact) {
        detectHoldThenDragAllowClicks(
            holdMs = ACCESSORY_HOLD_MS,
            immediate = currentPlacement.compact,
            onHold = {
                drag.begin(currentPlacement.center)
                haptics.confirm()
            },
            onDrag = drag@{ translation ->
                if (drag.preview == null && translation == Offset.Zero) return@drag
                val origin = drag.origin ?: return@drag
                val frame = currentPlacement.frame(MonitorScopePoint(origin.x + translation.x / density.density,
                    origin.y + translation.y / density.density))
                drag.move(MonitorScopePoint(frame.midX, frame.midY))
            },
            onEnd = {
                val finished = currentPlacement
                drag.end { currentAccessory.storePosition(finished.stored(it), finished.portrait) }
            },
            onCancel = { drag.cancel() },
            toRoot = { local -> coords?.localToRoot(local) ?: local },
        )
    }
    Box(Modifier.descriptorFrame(shown).monitorChromeHidden(hidden).onGloballyPositioned { coords = it }
        .then(move).refusingInput(!acceptsTouches)) {
        if (placement.compact) accessory.compact() else accessory.expanded(shown.height)
    }
}
