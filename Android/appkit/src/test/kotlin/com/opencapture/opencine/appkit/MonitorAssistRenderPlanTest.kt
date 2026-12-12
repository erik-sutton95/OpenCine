package com.opencapture.opencine.appkit

import com.opencapture.monitorui.MonitorAssistTool
import com.opencapture.monitorui.MonitorFalseColorSelection
import com.opencapture.opencine.media.MonitorLUTCube
import com.opencapture.opencine.media.MonitorTransfer
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertSame
import kotlin.test.assertTrue

class MonitorAssistRenderPlanTest {
    @get:Rule val folder = TemporaryFolder()

    @Test fun theLocalScriptAndItsInspectorDoNotChangeImageProcessingDemand() {
        val assist = MonitorAssistState(teleprompter = folder.emptyTeleprompter())
        val before = assist.renderPlan(MonitorTransfer.REC709)
        assist.toggle(MonitorAssistTool.PROMPT)
        assist.configureTool = MonitorAssistTool.PROMPT
        val after = assist.renderPlan(MonitorTransfer.REC709)
        assertEquals(before.playbackLookKey, after.playbackLookKey)
        assertEquals(before.scopeTap, after.scopeTap)
        assertFalse(after.scopeTap.includePoints)
    }

    @Test fun scopeChangesDoNotRebuildTheNativePlaybackLook() {
        val assist = MonitorAssistState()
        val before = assist.renderPlan(MonitorTransfer.REC709)
        assist.toggle(MonitorAssistTool.WAVE)
        val after = assist.renderPlan(MonitorTransfer.REC709)
        assertEquals(before.playbackLookKey, after.playbackLookKey)
        assertTrue(after.scopeTap.waveform)
        assertTrue(after.scopeTap.includePoints)
    }
    @Test fun cleanPinsAndPlaybackVisibilityUseIndependentPlans() {
        val assist = MonitorAssistState(encoded = """{"tools":["WAVE","PEAK"]}""", pinnedNames = setOf("PEAK"),
            playbackNames = setOf("ZEBRA"))
        assist.clean = true
        val live = assist.renderPlan(MonitorTransfer.REC709)
        assertTrue(live.peaking); assertFalse(live.scopeTap.waveform)
        val playback = assist.renderPlan(MonitorTransfer.REC709, playback = true)
        assertFalse(playback.peaking); assertTrue(playback.zebraHighlightOn)
        assertTrue(playback.scopeTap.playback)
    }
    @Test fun inspectorSamplingRetiresWithoutChangingVisibleToolSelections() {
        val assist = MonitorAssistState()
        val owner = Any()
        assist.inspectorScopeDemand = MonitorInspectorScopeDemand(owner, MonitorAssistTool.WAVE, false)
        val inspected = assist.renderPlan(MonitorTransfer.REC709)
        assertTrue(inspected.scopeTap.inspectorOnly); assertTrue(inspected.scopeTap.waveform)
        assertFalse(assist.isOn(MonitorAssistTool.WAVE))
        assist.inspectorScopeDemand = null
        assertFalse(assist.renderPlan(MonitorTransfer.REC709).scopeTap.needsTap)
        assist.inspectorScopeDemand = MonitorInspectorScopeDemand(owner, MonitorAssistTool.FALSE, false)
        assertSame(owner, assist.renderPlan(MonitorTransfer.REC709).scopeTap.previewOwner)
    }
    @Test fun calibratedRasterAndSplitGatePreserveSourceValues() {
        val assist = MonitorAssistState(encoded = """{"tools":["LUT","FALSE","ZEBRA"],"splitComparison":true}""")
        val cube = MonitorLUTCube(2, ByteArray(32))
        val raster = MonitorAssistRasterValues(lut = cube, falseColorPaint = cube, falseColorWeight = cube,
            highlightCode = .83f, midtoneCode = .4f, midtoneHalf = .01f, noiseGateScale = 2f)
        val painted = assist.renderPlan(MonitorTransfer.REC709, 400, raster = raster)
        assertFalse(painted.splitComparison); assertTrue(painted.falseColorOn)
        assertEquals(.83f, painted.zebraHighlightCode); assertEquals(.01f, painted.zebraMidtoneHalf)
        assist.setFalseColor(MonitorFalseColorSelection.LIMITS)
        assertTrue(assist.renderPlan(MonitorTransfer.REC709, 400, raster = raster).splitComparison)
        assertEquals(400, painted.scopeTap.iso)
    }

    /**
     * #474: the split's divider is the operator's, kept inside the picture, saved with the split and carried
     * to the shaders as one value (0 off, else where the line is). A save from before it is centered.
     */
    @Test fun theSplitDividerPersistsAndReachesTheShaders() {
        var saved: String? = null
        val assist = MonitorAssistState(encoded = """{"tools":["LUT"],"splitComparison":true}""", onPersist = { saved = it })
        val cube = MonitorLUTCube(2, ByteArray(32))
        val raster = MonitorAssistRasterValues(lut = cube)
        assertEquals(0.5, assist.splitBoundary)
        assertEquals(0.5f, assist.renderPlan(MonitorTransfer.REC709, 400, raster = raster).splitShaderValue)
        assist.setSplitBoundary(0.3)
        val plan = assist.renderPlan(MonitorTransfer.REC709, 400, raster = raster)
        assertEquals(0.3, plan.splitBoundary); assertEquals(0.3f, plan.splitShaderValue)
        assist.setSplitBoundary(2.0)
        assertEquals(0.95, assist.splitBoundary)
        assist.setSplitBoundary(0.3)
        assertEquals(0.3, MonitorAssistState(encoded = saved).splitBoundary)
        assist.setSplitComparison(false)
        assertEquals(0f, assist.renderPlan(MonitorTransfer.REC709, 400, raster = raster).splitShaderValue)
    }

    /** Scopes measure the camera signal (Swift twin: `togglingTheMonitoringLUTLeavesEveryScopeUnchanged`). */
    @Test fun togglingTheMonitoringLutLeavesTheScopeTapUnchanged() {
        val scopes = listOf(MonitorAssistTool.WAVE, MonitorAssistTool.PARADE, MonitorAssistTool.HISTO,
            MonitorAssistTool.VECTOR, MonitorAssistTool.LIGHTS).joinToString(",") { "\"${it.name}\"" }
        val lut = MonitorLUTCube(2, ByteArray(32) { 9 })
        val display = MonitorLUTCube(2, ByteArray(32) { 3 })
        val off = MonitorAssistState(encoded = """{"tools":[$scopes]}""")
            .renderPlan(MonitorTransfer.DLOG, raster = MonitorAssistRasterValues(vectorLook = display))
        val on = MonitorAssistState(encoded = """{"tools":["LUT",$scopes]}""")
            .renderPlan(MonitorTransfer.DLOG, raster = MonitorAssistRasterValues(lut = lut, vectorLook = display))
        assertSame(lut, on.lutCube)
        assertEquals(off.scopeTap, on.scopeTap)
        assertSame(display, on.scopeTap.vectorLut)
        // A source without a display transform reads its codes as-is, LUT or not.
        val plain = MonitorAssistState(encoded = """{"tools":["LUT",$scopes]}""")
            .renderPlan(MonitorTransfer.REC709, raster = MonitorAssistRasterValues(lut = lut))
        assertEquals(null, plain.scopeTap.vectorLut)
    }

    /** Product ruling 2026-10-16 (Swift twin: `curveToolsWaitForAKnownSourceCurveAndReturnOnTheirOwn`). */
    @Test fun anUnknownSourceCurveDrawsNoFalseColourOrZebraAndKeepsTheChoices() {
        val assist = MonitorAssistState(encoded = """{"tools":["FALSE","ZEBRA","PEAK"]}""")
        val cube = MonitorLUTCube(2, ByteArray(32))
        val raster = MonitorAssistRasterValues(falseColorPaint = cube, falseColorWeight = cube)
        val unknown = assist.renderPlan(null, 400, raster = raster)
        assertEquals(null, unknown.falseColorPaint); assertEquals(null, unknown.falseColorWeight)
        assertFalse(unknown.zebraHighlightOn || unknown.zebraMidtoneOn)
        assertTrue(unknown.peaking)
        assertTrue(assist.isOn(MonitorAssistTool.FALSE) && assist.isOn(MonitorAssistTool.ZEBRA))
        val known = assist.renderPlan(MonitorTransfer.DLOG, 400, raster = raster)
        assertSame(cube, known.falseColorPaint); assertTrue(known.zebraHighlightOn)
    }

    @Test fun onlyFalseColourAndZebraWaitForTheSourceCurve() {
        assertEquals(setOf(MonitorAssistTool.FALSE, MonitorAssistTool.ZEBRA),
            MonitorAssistTool.entries.filter { it.readsSourceCurve }.toSet())
        for (tool in MonitorAssistTool.entries) {
            assertEquals(!tool.readsSourceCurve, tool.offered(sourceTransfer = null), tool.name)
            assertTrue(tool.offered(sourceTransfer = MonitorTransfer.REC709), tool.name)
        }
    }
}
