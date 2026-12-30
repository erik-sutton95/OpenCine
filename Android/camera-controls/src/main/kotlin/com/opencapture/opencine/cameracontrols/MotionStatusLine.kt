package com.opencapture.opencine.cameracontrols

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.opencapture.monitorui.MonitorIcon
import com.opencapture.opencine.appkit.LocalOperatorHaptics

/** The motion panel's one status line. Every notice lights up once, with a light tap, so the same
 * message after another tap still reads as an answer. */
@Composable
internal fun MotionStatusLine(text: String, warning: Boolean, busy: Boolean, notice: Int, quiet: Boolean = false,
    modifier: Modifier = Modifier) {
    val haptics = LocalOperatorHaptics.current
    val light = remember { Animatable(0f) }
    var shown by remember { mutableIntStateOf(notice) }
    LaunchedEffect(notice) {
        if (shown == notice) return@LaunchedEffect
        shown = notice
        if (busy) return@LaunchedEffect
        haptics.selection()
        light.animateTo(0.35f, tween(80))
        light.animateTo(0f, tween(600))
    }
    Row(
        modifier.testTag("motion.teach.status")
            .background(LiveDesign.aeLock.copy(alpha = light.value), RoundedCornerShape(8.dp))
            .heightIn(min = 32.dp)
            .padding(horizontal = 8.dp, vertical = 4.dp)
            .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        if (warning) MonitorIcon(MonitorIcon.TRIANGLE_ALERT, null, Modifier.size(14.dp), LiveDesign.aeLock)
        Text(text, color = if (busy) LiveDesign.accent else if (quiet) LiveDesign.secondary else LiveDesign.text,
            style = LiveType.ui(12f, FontWeight.SemiBold))
    }
}
