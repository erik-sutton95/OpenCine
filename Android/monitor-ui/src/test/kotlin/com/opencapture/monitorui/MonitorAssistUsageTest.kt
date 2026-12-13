package com.opencapture.monitorui

import kotlin.test.Test
import kotlin.test.assertEquals

class MonitorAssistUsageTest {
    @Test
    fun seedOrderBeforeAnyUse() {
        val usage = MonitorToolUsageState()
        val catalog = listOf("LUT", "PEAK", "FALSE", "ZEBRA", "WAVE")
        val seed = mapOf("PEAK" to 6, "FALSE" to 5, "ZEBRA" to 4, "LUT" to 4, "WAVE" to 3)
        assertEquals(listOf("PEAK", "FALSE", "LUT", "ZEBRA", "WAVE"), usage.ranked(catalog, seed, 0.0))
    }

    @Test
    fun promptFollowsTheHostOfferAndRanksLikeOtherLiveTools() {
        val catalog = listOf("LUT", "PROMPT", "REF", "WAVE")
        fun offered(tools: List<String>, available: Boolean) = MonitorAssistTool.offeringTeleprompter(
            tools, available, MonitorAssistTool::fromPersisted,
        ) { "PROMPT" }

        val without = offered(catalog, available = false)
        assertEquals(listOf("LUT", "REF", "WAVE"), without)
        assertEquals(catalog, offered(catalog + "PROMPT", available = true))
        val enabled = offered(without, available = true)
        val usage = MonitorToolUsageState().recording("PROMPT", 1.0)
        assertEquals(listOf("PROMPT", "LUT", "REF", "WAVE"),
            MonitorAssistUsage.ranked(enabled, { it }, usage, emptyMap(), now = 1.0))
    }

    @Test
    fun recencyDecaysStaleFrequency() {
        var usage = MonitorToolUsageState()
        val t0 = 1_000_000.0
        repeat(5) { usage = usage.recording("LUT", t0) }
        usage = usage.recording("WAVE", t0 + MonitorToolUsageState.HALF_LIFE)
        assertEquals("LUT", usage.ranked(listOf("LUT", "WAVE"), now = t0 + MonitorToolUsageState.HALF_LIFE).first())
        usage = usage.recording("WAVE", t0 + 2 * MonitorToolUsageState.HALF_LIFE)
        assertEquals(
            "WAVE",
            usage.ranked(listOf("LUT", "WAVE"), now = t0 + 2 * MonitorToolUsageState.HALF_LIFE).first(),
        )
    }
}
