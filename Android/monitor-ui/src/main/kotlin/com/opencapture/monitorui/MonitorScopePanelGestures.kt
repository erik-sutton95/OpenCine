package com.opencapture.monitorui

import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.drag
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.pointer.AwaitPointerEventScope
import androidx.compose.ui.input.pointer.PointerEvent
import androidx.compose.ui.input.pointer.PointerId
import androidx.compose.ui.input.pointer.PointerInputScope

/** How a press resolved before the hold time ran out; a hold is `null`. */
private enum class MonitorPanelPress { TAP, ABORT, MOVE, PINCH }

/**
 * Start on movement, retaining stationary holds for options. Root coordinates avoid drag feedback.
 * A scope that resizes also passes [onDoubleTap] and [onPinch] (#469): a second tap within the
 * double-tap time calls [onDoubleTap], and a second finger before the hold (or during a drag, which
 * it cancels) pinches with the fingers' span ratio since the pinch began. Without them the press
 * handling is exactly as before.
 */
internal suspend fun PointerInputScope.detectMonitorPanelDrag(
    holdMs: Long,
    enabled: Boolean,
    onDown: () -> Unit = {},
    onStart: () -> Unit,
    onLongPress: (() -> Unit)? = null,
    onDrag: (translation: Offset) -> Unit,
    onEnd: (translation: Offset) -> Unit,
    onCancel: () -> Unit = {},
    toRoot: (Offset) -> Offset = { it },
    onDoubleTap: (() -> Unit)? = null,
    onPinchStart: () -> Unit = {},
    onPinch: ((spanRatio: Float) -> Unit)? = null,
    onPinchEnd: () -> Unit = {},
) {
    if (!enabled) return
    val doubleTapMs = viewConfiguration.doubleTapTimeoutMillis
    awaitEachGesture {
        var down = awaitFirstDown(requireUnconsumed = true)
        var tapped = false
        while (true) {
            down.consume()
            onDown()
            val pointerId = down.id
            val downRoot = toRoot(down.position)
            var total = Offset.Zero
            var pinchEvent: PointerEvent? = null
            val press = withTimeoutOrNull(holdMs) {
                var result = MonitorPanelPress.ABORT
                while (true) {
                    val event = awaitPointerEvent()
                    val change = event.changes.firstOrNull { it.id == pointerId } ?: break
                    if (change.isConsumed) break
                    if (!change.pressed) {
                        result = MonitorPanelPress.TAP
                        break
                    }
                    if (onPinch != null && event.changes.count { it.pressed } >= 2) {
                        pinchEvent = event
                        result = MonitorPanelPress.PINCH
                        break
                    }
                    total = toRoot(change.position) - downRoot
                    change.consume()
                    if (total.getDistance() >= 4 * density) {
                        result = MonitorPanelPress.MOVE
                        break
                    }
                }
                result
            }
            when {
                press == MonitorPanelPress.TAP && onDoubleTap != null -> {
                    if (tapped) {
                        onDoubleTap()
                        return@awaitEachGesture
                    }
                    down = withTimeoutOrNull(doubleTapMs) { awaitFirstDown(requireUnconsumed = true) }
                        ?: return@awaitEachGesture
                    tapped = true
                    continue
                }
                press == MonitorPanelPress.TAP || press == MonitorPanelPress.ABORT -> return@awaitEachGesture
                press == MonitorPanelPress.PINCH && onPinch != null -> {
                    pinchEvent?.let { trackPinch(pointerId, it, toRoot, onPinchStart, onPinch, onPinchEnd) }
                    return@awaitEachGesture
                }
                press == null && onLongPress != null -> {
                    onLongPress()
                    waitForUpOrCancellation()
                    return@awaitEachGesture
                }
            }
            onStart()
            if (onPinch == null) {
                var released = false
                try {
                    onDrag(total)
                    released = drag(pointerId) { change ->
                        total = toRoot(change.position) - downRoot
                        change.consume()
                        onDrag(total)
                    }
                } finally {
                    if (released) onEnd(total) else onCancel()
                }
                return@awaitEachGesture
            }
            // A resizable scope: a second finger during the drag cancels it and pinches instead,
            // so the body never moves while pinching.
            var released = false
            var secondFinger: PointerEvent? = null
            try {
                onDrag(total)
                while (true) {
                    val event = awaitPointerEvent()
                    val change = event.changes.firstOrNull { it.id == pointerId } ?: break
                    if (change.isConsumed) break
                    if (!change.pressed) {
                        change.consume()
                        released = true
                        break
                    }
                    if (event.changes.count { it.pressed } >= 2) {
                        secondFinger = event
                        break
                    }
                    total = toRoot(change.position) - downRoot
                    change.consume()
                    onDrag(total)
                }
            } finally {
                if (released) onEnd(total) else onCancel()
            }
            secondFinger?.let { trackPinch(pointerId, it, toRoot, onPinchStart, onPinch, onPinchEnd) }
            return@awaitEachGesture
        }
    }
}

/**
 * Follows the span between the first finger and the second from [start] until either lifts, then
 * swallows the rest of the gesture so the remaining finger does not drag the panel.
 */
private suspend fun AwaitPointerEventScope.trackPinch(
    first: PointerId,
    start: PointerEvent,
    toRoot: (Offset) -> Offset,
    onPinchStart: () -> Unit,
    onPinch: (Float) -> Unit,
    onPinchEnd: () -> Unit,
) {
    val anchor = start.changes.firstOrNull { it.id == first } ?: return
    val other = start.changes.firstOrNull { it.id != first && it.pressed } ?: return
    val second = other.id
    val startSpan = (toRoot(anchor.position) - toRoot(other.position)).getDistance()
    start.changes.forEach { it.consume() }
    var last = start
    onPinchStart()
    try {
        while (true) {
            last = awaitPointerEvent()
            val a = last.changes.firstOrNull { it.id == first }
            val b = last.changes.firstOrNull { it.id == second }
            if (a == null || b == null || !a.pressed || !b.pressed) break
            last.changes.forEach { it.consume() }
            if (startSpan > 0f) onPinch((toRoot(a.position) - toRoot(b.position)).getDistance() / startSpan)
        }
    } finally {
        onPinchEnd()
    }
    last.changes.forEach { it.consume() }
    while (last.changes.any { it.pressed }) {
        last = awaitPointerEvent()
        last.changes.forEach { it.consume() }
    }
}
