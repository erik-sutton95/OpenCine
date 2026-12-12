package com.opencapture.opencine.appkit

import com.opencapture.monitorui.MonitorAssistTool
import com.opencapture.monitorui.MonitorFalseColorSelection
import com.opencapture.monitorui.MonitorGuideAspect
import com.opencapture.monitorui.MonitorGuideSafeArea
import com.opencapture.monitorui.MonitorGuideSafeAreaKind
import com.opencapture.monitorui.MonitorGuideSafeAreas
import com.opencapture.monitorui.MonitorGuideStyle
import com.opencapture.monitorui.MonitorParadeMode
import com.opencapture.monitorui.MonitorScopeGuides
import com.opencapture.monitorui.MonitorScopeOpacity
import com.opencapture.monitorui.MonitorScopeStoredCenter
import com.opencapture.monitorui.MonitorVectorscopeZoom
import com.opencapture.monitorui.MonitorWaveformMode
import com.opencapture.monitorui.MonitorZebraUnit
import com.opencapture.opencine.media.MonitorCrushClipCompensation
import com.opencapture.opencine.media.MonitorPeakingColor
import com.opencapture.opencine.media.FeedEffectsRenderPlan
import com.opencapture.opencine.media.MonitorPeakingSense
import com.opencapture.opencine.media.MonitorTransfer
import com.opencapture.opencine.media.MonitorZebraPaint
import com.opencapture.opencine.media.MonitorZebraMidtoneTarget
import com.opencapture.opencine.media.MonitorTrafficLightsDisplay
import com.opencapture.opencine.media.ScopeDisplayScale
import org.junit.Rule
import org.junit.rules.TemporaryFolder
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MonitorAssistStateBehaviorTest {
    @get:Rule val folder = TemporaryFolder()

    /** #470. Swift mirror: MonitorAssistStateTests `falseColourAndZebraNeverStackWhilePeakingStaysIndependent`. */
    @Test
    fun falseColourAndZebraNeverStack() {
        var saved: String? = null
        var playbackSaved: Set<String> = emptySet()
        val state = MonitorAssistState(onPersist = { saved = it }, onPersistPlayback = { playbackSaved = it })
        state.toggle(MonitorAssistTool.PEAK)
        state.toggle(MonitorAssistTool.ZEBRA)
        assertTrue(state.zebra && state.peaking)
        state.toggle(MonitorAssistTool.FALSE)
        assertTrue(state.falseColor && !state.zebra && state.peaking)
        state.toggle(MonitorAssistTool.ZEBRA)
        assertTrue(state.zebra && !state.falseColor && state.peaking)
        // Turning one off leaves the other off: nothing comes back on its own.
        state.toggle(MonitorAssistTool.ZEBRA)
        assertFalse(state.zebra || state.falseColor)
        // A false colour Reset turns it on, so it clears zebra too.
        state.toggle(MonitorAssistTool.ZEBRA)
        state.setFalseColor(reference = true)
        assertTrue(state.falseColor && !state.zebra)
        // Playback keeps its own set under the same rule.
        state.togglePlayback(MonitorAssistTool.FALSE)
        state.togglePlayback(MonitorAssistTool.ZEBRA)
        assertTrue(state.isPlaybackVisible(MonitorAssistTool.ZEBRA))
        assertFalse(state.isPlaybackVisible(MonitorAssistTool.FALSE))
        assertTrue("ZEBRA" in playbackSaved && "FALSE" !in playbackSaved)
        val reloaded = MonitorAssistState(encoded = saved)
        assertTrue(reloaded.falseColor && !reloaded.zebra && reloaded.peaking)
        assertEquals(null, MonitorAssistState.exclusiveRival(MonitorAssistTool.PEAK))
    }

    /** #470. Swift mirror: MonitorAssistStateTests `midGreyZebraFollowsTheCalibratedGreyAndPersists`. */
    @Test
    fun midGreyZebraFollowsTheCalibratedGrey() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(MonitorZebraMidtoneTarget.LEVEL, state.zebraMidtoneTarget)
        assertEquals(MonitorZebraPaint.AMBER, state.zebraMidtoneColor)
        assertEquals(55.0, state.zebraMidtoneMonitorIRE(MonitorTransfer.LOG3G10))
        state.updateZebraMidtoneTarget(MonitorZebraMidtoneTarget.MIDDLE_GRAY)
        assertEquals(MonitorZebraPaint.GREEN, state.zebraMidtoneColor)
        val grey = MonitorZebraMidtoneTarget.middleGrayIRE(MonitorTransfer.LOG3G10)
        assertEquals(grey, state.zebraMidtoneMonitorIRE(MonitorTransfer.LOG3G10), 1e-9)
        assertEquals(grey, state.zebraMidtoneMonitorIRE(MonitorTransfer.LOG3G10, iso = 6400), 1e-9)
        val rec709Grey = state.zebraMidtoneMonitorIRE(MonitorTransfer.REC709)
        assertTrue(kotlin.math.abs(rec709Grey - 40.9) < 0.1 && kotlin.math.abs(grey - rec709Grey) > 5)
        // The render plan stripes the same grey when no packed code is supplied.
        val plan = state.apply { toggle(MonitorAssistTool.ZEBRA) }.renderPlan(MonitorTransfer.REC709)
        assertEquals((rec709Grey / 100.0).toFloat(), plan.zebraMidtoneCode, 1e-6f)
        // The manual level is kept for the switch back, with an operator colour kept too.
        assertEquals(55.0, state.zebraMidtoneIRE)
        state.setZebraMidtone(color = MonitorZebraPaint.CYAN)
        val reloaded = MonitorAssistState(encoded = saved)
        assertEquals(MonitorZebraMidtoneTarget.MIDDLE_GRAY, reloaded.zebraMidtoneTarget)
        assertEquals(MonitorZebraPaint.CYAN, reloaded.zebraMidtoneColor)
        reloaded.updateZebraMidtoneTarget(MonitorZebraMidtoneTarget.LEVEL)
        assertEquals(MonitorZebraPaint.CYAN, reloaded.zebraMidtoneColor)
        assertEquals(55.0, reloaded.zebraMidtoneMonitorIRE(MonitorTransfer.REC709))
        // Settings saved before the choice decode as the level; Reset returns there.
        val legacy = org.json.JSONObject(saved!!).apply { remove("zebraMidtoneTarget") }.toString()
        assertEquals(MonitorZebraMidtoneTarget.LEVEL, MonitorAssistState(encoded = legacy).zebraMidtoneTarget)
        state.resetSettings(MonitorAssistTool.ZEBRA)
        assertEquals(MonitorZebraMidtoneTarget.LEVEL, state.zebraMidtoneTarget)
    }

    /** #470: LIGHTS draws lamps, posts or both; older settings draw both. */
    @Test
    fun trafficLightsDisplayPersistsAndResetsToBoth() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(MonitorTrafficLightsDisplay.BOTH, state.trafficLightsDisplay)
        state.updateTrafficLightsDisplay(MonitorTrafficLightsDisplay.POSTS)
        assertEquals(MonitorTrafficLightsDisplay.POSTS, MonitorAssistState(encoded = saved).trafficLightsDisplay)
        val legacy = org.json.JSONObject(saved!!).apply { remove("trafficLightsDisplay") }.toString()
        assertEquals(MonitorTrafficLightsDisplay.BOTH, MonitorAssistState(encoded = legacy).trafficLightsDisplay)
        state.resetSettings(MonitorAssistTool.LIGHTS)
        assertEquals(MonitorTrafficLightsDisplay.BOTH, state.trafficLightsDisplay)
    }

    @Test
    fun lutExposureSliderUsesAbsoluteSnappedValuesWithoutAccumulating() {
        val state = MonitorAssistState()
        state.updateLutExposure(1.1)
        state.updateLutExposure(1.2)
        assertEquals(1.0, state.lutExposureStops)
        state.updateLutExposure(9.0)
        assertEquals(3.0, state.lutExposureStops)
        state.updateLutExposure(-9.0)
        assertEquals(-3.0, state.lutExposureStops)
    }

    @Test
    fun toolbarOrderMatchesPocketCinemaSet() {
        assertEquals(
            listOf(
                MonitorAssistTool.LUT,
                MonitorAssistTool.PEAK,
                MonitorAssistTool.FALSE,
                MonitorAssistTool.ZEBRA,
                MonitorAssistTool.WAVE,
                MonitorAssistTool.PARADE,
                MonitorAssistTool.HISTO,
                MonitorAssistTool.VECTOR,
                MonitorAssistTool.LIGHTS,
                MonitorAssistTool.ND,
                MonitorAssistTool.EV,
                MonitorAssistTool.GUIDES,
                MonitorAssistTool.GRID,
                MonitorAssistTool.CROSS,
                MonitorAssistTool.LEVEL,
                MonitorAssistTool.DESQ,
                MonitorAssistTool.MIRROR,
            ),
            MonitorAssistTool.toolbarCases,
        )
        assertEquals(MonitorAssistTool.AUDIO, MonitorAssistTool.settingsCases.last())
        assertFalse(MonitorAssistTool.toolbarCases.contains(MonitorAssistTool.AUDIO))
    }

    @Test
    fun audioAndMirrorHaveOptionsWhileEvAndLevelStayTapOnly() {
        assertTrue(MonitorAssistTool.AUDIO.hasConfiguration)
        assertFalse(MonitorAssistTool.EV.hasConfiguration)
        assertFalse(MonitorAssistTool.LEVEL.hasConfiguration)
        assertTrue(MonitorAssistTool.MIRROR.hasConfiguration)
        for (tool in MonitorAssistTool.settingsCases) {
            if (tool == MonitorAssistTool.AUDIO || tool == MonitorAssistTool.EV || tool == MonitorAssistTool.LEVEL) continue
            assertTrue(tool.hasConfiguration, "${tool.name} should open options")
        }
    }

    @Test
    fun lutDefaultsOnLikeIos() {
        val state = MonitorAssistState()
        assertTrue(state.lutOn)
        assertTrue(state.isOn(MonitorAssistTool.LUT))
        assertFalse(state.isOn(MonitorAssistTool.PEAK))
        assertFalse(state.mirror)
        assertFalse(state.clean)
        assertEquals(MonitorAssistState.defaultPinned, state.pinned)
    }

    @Test
    fun toggleAndCleanPinsFilterVisibility() {
        val owner = folder.emptyTeleprompter()
        for (tool in listOf(MonitorAssistTool.WAVE, MonitorAssistTool.PROMPT)) {
            var saved: String? = null
            var pins = setOf("LUT", "PEAK", "MIRROR", "DESQ")
            val state = MonitorAssistState(onPersist = { saved = it }, onPersistPins = { pins = it }, teleprompter = owner)
            state.toggle(tool)
            assertTrue(state.isOn(tool))
            assertTrue(state.isVisible(tool))
            state.clean = true
            assertTrue(state.isOn(tool))
            assertFalse(state.isVisible(tool))
            assertTrue(state.isVisible(MonitorAssistTool.LUT))
            state.togglePin(tool)
            assertTrue(state.isVisible(tool))
            val restored = MonitorAssistState(encoded = saved, pinnedNames = pins, teleprompter = owner)
            restored.clean = true
            assertTrue(restored.isVisible(tool))
            state.togglePin(tool)
            assertFalse(state.isVisible(tool))
        }
    }

    @Test
    fun bringToFrontPutsTheScopeLastAndRoundTrips() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(MonitorAssistState.defaultScopeStack, state.scopeStack)
        state.toggle(MonitorAssistTool.WAVE)
        state.toggle(MonitorAssistTool.PARADE)
        assertEquals(MonitorAssistTool.PARADE, state.scopeStack.last())
        state.bringToFront(MonitorAssistTool.WAVE)
        assertEquals(MonitorAssistTool.WAVE, state.scopeStack.last())
        assertTrue(state.scopeStack.toSet() == MonitorAssistState.stackableScopeTools.toSet())
        val restored = MonitorAssistState(encoded = saved)
        assertEquals(MonitorAssistTool.WAVE, restored.scopeStack.last())
        assertEquals(state.scopeStack, restored.scopeStack)
    }

    @Test
    fun encodedRoundTripsOnToolsAndLut() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        state.toggle(MonitorAssistTool.GRID)
        state.toggle(MonitorAssistTool.MIRROR)
        state.updateLutExposure(-1.5)
        assertTrue(saved!!.contains("GRID"))
        val restored = MonitorAssistState(encoded = saved)
        assertTrue(restored.isOn(MonitorAssistTool.LUT))
        assertTrue(restored.isOn(MonitorAssistTool.GRID))
        assertTrue(restored.isOn(MonitorAssistTool.MIRROR))
        assertTrue(restored.lutOn)
        assertEquals(-1.5, restored.lutExposureStops)
    }

    @Test
    fun mirrorAxesPersistAndOnlyApplyWhileToolIsOn() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertTrue(state.mirrorHorizontal)
        assertFalse(state.mirrorVertical)
        state.setMirrorAxes(horizontal = false, vertical = true)
        assertFalse(state.flipsVertically)
        state.toggle(MonitorAssistTool.MIRROR)
        assertFalse(state.mirrorsHorizontally)
        assertTrue(state.flipsVertically)
        val restored = MonitorAssistState(encoded = saved)
        assertTrue(restored.isOn(MonitorAssistTool.MIRROR))
        assertFalse(restored.mirrorHorizontal)
        assertTrue(restored.mirrorVertical)
        // Pre-axis saves keep the old horizontal-only behavior.
        val legacy = MonitorAssistState(encoded = """{"tools":["MIRROR"]}""")
        assertTrue(legacy.mirrorsHorizontally)
        assertFalse(legacy.flipsVertically)
    }

    @Test
    fun lutArmedSurvivesEvenIfToolsOmitLut() {
        val json = """{"tools":["GRID"],"lutArmed":true}"""
        val state = MonitorAssistState(encoded = json)
        assertTrue(state.lutOn)
        assertTrue(state.isOn(MonitorAssistTool.GRID))
        val off = MonitorAssistState(encoded = """{"tools":["GRID"],"lutArmed":false}""")
        assertFalse(off.lutOn)
        assertTrue(off.isOn(MonitorAssistTool.GRID))
    }

    @Test
    fun guidesToggleKeepsCinemaDefault() {
        val state = MonitorAssistState()
        state.toggle(MonitorAssistTool.GUIDES)
        assertEquals(setOf(MonitorGuideAspect.CINEMA), state.selectedGuides)
        state.toggleGuide(MonitorGuideAspect.WIDE)
        assertEquals(setOf(MonitorGuideAspect.CINEMA, MonitorGuideAspect.WIDE), state.selectedGuides)
        state.toggleGuide(MonitorGuideAspect.CINEMA)
        assertEquals(setOf(MonitorGuideAspect.WIDE), state.selectedGuides)
        assertTrue(state.guides)
        state.toggleGuide(MonitorGuideAspect.WIDE)
        assertTrue(state.selectedGuides.isEmpty())
        assertFalse(state.guides)
    }

    /** Swift mirror: MonitorAssistStateTests `guideSafeAreasPersistAndOlderSettingsStartOff`. */
    @Test
    fun guideSafeAreasPersistAndOlderSettingsStartOff() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(MonitorGuideSafeAreas.STANDARD, state.guideSafeAreas)
        state.updateGuideSafeAreas(
            state.guideSafeAreas.withOn(MonitorGuideSafeAreaKind.ACTION, true)
                .withPercent(MonitorGuideSafeAreaKind.ACTION, 85),
        )
        val restored = MonitorAssistState(encoded = saved)
        assertEquals(listOf(MonitorGuideSafeArea(MonitorGuideSafeAreaKind.ACTION, 85)), restored.guideSafeAreas.drawn)

        val older = org.json.JSONObject(saved!!).apply { remove("guideSafeAreas") }.toString()
        assertEquals(MonitorGuideSafeAreas.STANDARD, MonitorAssistState(encoded = older).guideSafeAreas)
        val outOfRange = """{"guideSafeAreas":{"titleSafe":true,"titlePercent":5}}"""
        assertEquals(50, MonitorAssistState(encoded = outOfRange).guideSafeAreas.titlePercent)
    }

    /** Swift mirror: MonitorAssistStateTests `peakingPercentAndMonoPersistAndOlderStepsMigrate`. */
    @Test
    fun peakingPercentAndMonoPersistAndOlderStepsMigrate() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(85, state.peakingSensitivityPercent)
        assertFalse(state.peakingMonoBackground)
        state.updatePeakingSensitivity(62)
        state.updatePeakingMonoBackground(true)
        state.setPeaking(color = MonitorPeakingColor.YELLOW)
        val restored = MonitorAssistState(encoded = saved)
        assertEquals(62, restored.peakingSensitivityPercent)
        assertTrue(restored.peakingMonoBackground)
        assertEquals(MonitorPeakingColor.YELLOW, restored.peakingColor)
        restored.toggle(MonitorAssistTool.PEAK)
        val plan = restored.renderPlan(MonitorTransfer.REC709)
        assertEquals(FeedEffectsRenderPlan.PEAKING_ON_MONO, plan.peakingShaderFlag)
        assertEquals(
            com.opencapture.opencine.media.MonitorPeakingSensitivityScale.ratioThreshold(62).toFloat(),
            plan.peakingRatioThreshold,
        )
        restored.updatePeakingSensitivity(400)
        assertEquals(100, restored.peakingSensitivityPercent)

        // Settings saved before the percentage carry only the step name.
        for ((step, percent) in listOf("Low" to 50, "Med" to 85, "High" to 100, "bogus" to 85)) {
            val older = org.json.JSONObject(saved!!).apply {
                remove("peakingSensitivityPercent")
                remove("peakingMonoBackground")
                put("peakingSensitivity", step)
            }.toString()
            val migrated = MonitorAssistState(encoded = older)
            assertEquals(percent, migrated.peakingSensitivityPercent)
            assertFalse(migrated.peakingMonoBackground)
        }
    }

    /** Issue #465. Swift mirror: MonitorAssistStateTests `guideStyleAndFourByFourPersistAndOldSizesMove`. */
    @Test
    fun guideStyleAndFourByFourPersistAndOldSizesMove() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(MonitorGuideStyle.STANDARD, state.guideStyle)
        assertFalse(state.gridFourByFour)
        state.updateGuideStyle(MonitorGuideStyle(opacity = 50, maskOpacity = 75, frameScale = 90, customRatio = 2.2))
        state.updateGridFourByFour(true)
        state.toggleGuide(MonitorGuideAspect.CINEMA)
        state.toggleGuide(MonitorGuideAspect.CUSTOM)
        assertEquals(MonitorGuideAspect.CUSTOM, state.primaryGuide)
        assertEquals("2.20", state.guideChipLabel)
        state.toggleGuide(MonitorGuideAspect.HD)
        assertEquals("16:9+1", state.guideChipLabel)

        val restored = MonitorAssistState(encoded = saved)
        assertEquals(MonitorGuideStyle(opacity = 50, maskOpacity = 75, frameScale = 90, customRatio = 2.2), restored.guideStyle)
        assertTrue(restored.gridFourByFour)
        assertEquals(MonitorGuideAspect.HD, restored.primaryGuide)

        val older = org.json.JSONObject(saved!!).apply {
            remove("guideStyle")
            remove("gridFourByFour")
            put("guideSafeAreas", org.json.JSONObject("{\"actionPercent\":90,\"titlePercent\":80}"))
        }.toString()
        val old = MonitorAssistState(encoded = older)
        assertEquals(MonitorGuideStyle.STANDARD, old.guideStyle)
        assertFalse(old.gridFourByFour)
        assertEquals(MonitorGuideSafeAreas.STANDARD, old.guideSafeAreas)
    }

    @Test
    fun syncVisibleAppliesToolSetWithoutClearingPins() {
        val state = MonitorAssistState(teleprompter = folder.emptyTeleprompter())
        state.syncVisible(setOf(MonitorAssistTool.GRID, MonitorAssistTool.WAVE, MonitorAssistTool.PROMPT), guideRatio = 1.85f)
        assertTrue(state.isOn(MonitorAssistTool.GRID))
        assertTrue(state.isOn(MonitorAssistTool.WAVE))
        assertFalse(state.lutOn)
        assertEquals(MonitorGuideAspect.WIDE, state.guideAspect)
        assertEquals(MonitorAssistState.defaultPinned, state.pinned)
        assertEquals("GRID", MonitorAssistTool.GRID.label)
        assertTrue(state.isOn(MonitorAssistTool.PROMPT))
        state.syncVisible(setOf(MonitorAssistTool.GRID, MonitorAssistTool.WAVE))
        assertFalse(state.isOn(MonitorAssistTool.PROMPT))
        assertEquals(MonitorAssistState.defaultPinned, state.pinned)
    }

    @Test
    fun playbackToolbarIncludesAudioAndCinemaSet() {
        assertTrue(MonitorAssistTool.playbackToolbarCases.contains(MonitorAssistTool.AUDIO))
        assertTrue(MonitorAssistTool.playbackToolbarCases.contains(MonitorAssistTool.FALSE))
        assertTrue(MonitorAssistTool.playbackToolbarCases.contains(MonitorAssistTool.ZEBRA))
        assertEquals(MonitorAssistTool.AUDIO, MonitorAssistTool.playbackToolbarCases.last())
        assertFalse(MonitorAssistTool.playbackToolbarCases.contains(MonitorAssistTool.EV))
        assertFalse(MonitorAssistTool.playbackToolbarCases.contains(MonitorAssistTool.LEVEL))
        assertEquals(MonitorAssistTool.toolbarCases.filter { it != MonitorAssistTool.EV && it != MonitorAssistTool.LEVEL },
            MonitorAssistTool.playbackToolbarCases.dropLast(1))
    }

    @Test
    fun playbackToolsAreIndependentOfLiveAndPersistSeparately() {
        var liveSaved = 0
        var playbackSaved: Set<String>? = null
        val state =
            MonitorAssistState(
                onPersist = { liveSaved += 1 },
                onPersistPlayback = { playbackSaved = it },
                playbackNames = setOf("FALSE"),
            )
        assertTrue(state.isPlaybackVisible(MonitorAssistTool.FALSE))
        assertFalse(state.isOn(MonitorAssistTool.FALSE))
        assertTrue(state.playbackVisibleTools.isNotEmpty())
        val afterLive = liveSaved
        state.togglePlayback(MonitorAssistTool.PEAK)
        assertTrue(state.isPlaybackVisible(MonitorAssistTool.PEAK))
        assertFalse(state.isOn(MonitorAssistTool.PEAK))
        assertEquals(afterLive, liveSaved)
        assertEquals(setOf("FALSE", "PEAK"), playbackSaved)
        state.togglePlayback(MonitorAssistTool.FALSE)
        assertFalse(state.isPlaybackVisible(MonitorAssistTool.FALSE))
        assertEquals(setOf("PEAK"), playbackSaved)
    }
    @Test
    fun newWindowPreferencesRoundTripWithoutSeedingExistingCenters() {
        val fresh = MonitorAssistState()
        assertEquals(null, fresh.waveCenter)
        assertEquals(null, fresh.audioCenter)
        assertEquals(com.opencapture.monitorui.MonitorAudioOrientation.VERTICAL, fresh.audioOrientation)
        assertFalse(fresh.audioShowDB)
        val wave = MonitorScopeStoredCenter(.72, .36)
        val audio = MonitorScopeStoredCenter(.14, .5)
        val reference = MonitorScopeStoredCenter(.4, .6)
        fresh.storeCenter(MonitorAssistTool.WAVE, wave)
        fresh.storeAudioCenter(audio, portrait = true)
        fresh.storeCenter(MonitorAssistTool.FALSE, reference)
        fresh.updateAudioOrientation(com.opencapture.monitorui.MonitorAudioOrientation.HORIZONTAL)
        fresh.updateAudioShowDB(true)
        fresh.toggle(MonitorAssistTool.WAVE)
        fresh.toggle(MonitorAssistTool.WAVE)
        val restored = MonitorAssistState(fresh.encoded())
        assertEquals(wave, restored.waveCenter)
        assertEquals(audio, restored.audioCenter)
        assertEquals(reference, restored.falseColorReferenceCenter)
        assertEquals(com.opencapture.monitorui.MonitorAudioOrientation.HORIZONTAL, restored.audioOrientation)
        assertTrue(restored.audioShowDB)
        assertEquals(null, restored.paradeCenter)
        assertEquals(null, restored.waveCenterPortrait)
    }

    @Test
    fun scopeCentersPersistIndependentlyByOrientationAndLegacyStaysLandscape() {
        val landscape = MonitorScopeStoredCenter(.72, .36)
        val portrait = MonitorScopeStoredCenter(.2, .8)
        val state = MonitorAssistState()
        state.storeCenter(MonitorAssistTool.HISTO, landscape, portrait = false)
        assertEquals(landscape, state.centerFor(MonitorAssistTool.HISTO, false))
        assertEquals(null, state.centerFor(MonitorAssistTool.HISTO, true))
        state.storeCenter(MonitorAssistTool.HISTO, portrait, portrait = true)
        assertEquals(landscape, state.centerFor(MonitorAssistTool.HISTO, false))
        assertEquals(portrait, state.centerFor(MonitorAssistTool.HISTO, true))
        val restored = MonitorAssistState(state.encoded())
        assertEquals(landscape, restored.histoCenter)
        assertEquals(portrait, restored.histoCenterPortrait)
        assertEquals(landscape, restored.centerFor(MonitorAssistTool.HISTO, false))
        assertEquals(portrait, restored.centerFor(MonitorAssistTool.HISTO, true))

        val legacy = org.json.JSONObject()
            .put("histoCenter", org.json.JSONObject().put("xFraction", 0.25).put("yFraction", 0.4))
            .toString()
        val migrated = MonitorAssistState(legacy)
        assertEquals(MonitorScopeStoredCenter(0.25, 0.4), migrated.histoCenter)
        assertEquals(null, migrated.histoCenterPortrait)
        assertEquals(MonitorScopeStoredCenter(0.25, 0.4), migrated.centerFor(MonitorAssistTool.HISTO, false))
        assertEquals(null, migrated.centerFor(MonitorAssistTool.HISTO, true))
    }

    @Test
    fun audioCentersPersistIndependentlyAndKeepALegacyPlacement() {
        val portrait = MonitorScopeStoredCenter(.14, .5)
        val landscape = MonitorScopeStoredCenter(.82, .28)
        val state = MonitorAssistState()
        state.storeAudioCenter(landscape, portrait = false)
        assertEquals(null, state.audioCenterFor(true))
        assertEquals(landscape, state.audioCenterFor(false))
        val restored = MonitorAssistState(state.encoded())
        assertEquals(null, restored.audioCenterFor(true))
        assertEquals(landscape, restored.audioCenterFor(false))
        restored.storeAudioCenter(portrait, portrait = true)
        assertEquals(portrait, restored.audioCenterFor(true))
        assertEquals(landscape, restored.audioCenterFor(false))
        val both = MonitorAssistState(restored.encoded())
        assertEquals(portrait, both.audioCenterFor(true))
        assertEquals(landscape, both.audioCenterFor(false))

        val legacy = MonitorScopeStoredCenter(.2, .4)
        val legacyJson = org.json.JSONObject()
            .put("audioCenter", org.json.JSONObject().put("xFraction", legacy.xFraction).put("yFraction", legacy.yFraction))
            .toString()
        val migrated = MonitorAssistState(legacyJson)
        assertEquals(legacy, migrated.audioCenter)
        assertEquals(legacy, migrated.audioCenterFor(true))
        assertEquals(legacy, migrated.audioCenterFor(false))
        val moved = MonitorScopeStoredCenter(.31, .62)
        migrated.storeAudioCenter(moved, portrait = true)
        assertEquals(moved, migrated.audioCenterFor(true))
        assertEquals(legacy, migrated.audioCenterFor(false))
        val again = MonitorAssistState(migrated.encoded())
        assertEquals(moved, again.audioCenterFor(true))
        assertEquals(legacy, again.audioCenterFor(false))
        assertEquals(null, MonitorAssistState().audioCenterFor(true))
        assertEquals(null, MonitorAssistState().audioCenterFor(false))
    }


    @Test
    fun levelTogglesPersistsAndStaysLiveOnly() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals("Level", MonitorAssistTool.LEVEL.title)
        assertFalse(state.isVisible(MonitorAssistTool.LEVEL))
        state.toggle(MonitorAssistTool.LEVEL)
        assertTrue(state.level)
        assertTrue(state.isVisible(MonitorAssistTool.LEVEL))
        val restored = MonitorAssistState(encoded = saved)
        assertTrue(restored.level)
        restored.togglePlayback(MonitorAssistTool.LEVEL)
        assertFalse(restored.isPlaybackVisible(MonitorAssistTool.LEVEL))
    }

    @Test
    fun cardResetsRestoreTheDefaultsAndKeepPanelSizes() {
        val state = MonitorAssistState()
        state.setFalseColor(MonitorFalseColorSelection.LIMITS, reference = false)
        state.setPeaking(MonitorPeakingColor.BLUE, MonitorPeakingSense.HIGH)
        state.updatePeakingSensitivity(30)
        state.updatePeakingMonoBackground(true)
        state.updateZebraUnit(MonitorZebraUnit.NATIVE)
        state.setZebraHighlight(false, 42.0, MonitorZebraPaint.CYAN)
        state.setZebraMidtone(false, 12.0, MonitorZebraPaint.GREEN)
        state.setWaveform(MonitorWaveformMode.LUMA, 180, MonitorScopeGuides(false, false, false), 1.4)
        state.setParade(MonitorParadeMode.YRGB, 170, MonitorScopeGuides(false, false, false), 1.3)
        state.setVectorscope(MonitorVectorscopeZoom.X4, 160, 1.2)
        state.setHistogram(false, MonitorCrushClipCompensation.ONE, 0.8, MonitorScopeGuides(false, false, false))
        state.updateScopeOpacity(MonitorScopeOpacity.PERCENT_50)

        MonitorAssistTool.entries.forEach(state::resetSettings)

        // Resetting False Color's reference key also turns the tool on, as each card's Reset always has.
        // Scope opacity is one setting shared by every scope; no card's Reset changes it (#469).
        val expected = MonitorAssistState().apply {
            setWaveform(scale = 1.4)
            setParade(scale = 1.3)
            setVectorscope(scale = 1.2)
            setHistogram(scale = 0.8)
            setFalseColor(reference = true)
            updateScopeOpacity(MonitorScopeOpacity.PERCENT_50)
        }
        assertEquals(expected.encoded(), state.encoded())
    }

    /**
     * OpenZCine #393: a highlight zebra set above the source's assumed white (N-Log code 245
     * over a 234 ceiling) is kept above 100, up to code 255 in the headroom. Midtone is not.
     */
    @Test
    fun highlightZebraReachesTheHeadroomAboveTheCeiling() {
        val state = MonitorAssistState()
        state.setZebraHighlight(ire = 103.0)
        assertEquals(103.0, state.zebraHighlightIRE)
        state.setZebraHighlight(ire = 500.0)
        assertEquals(ScopeDisplayScale.ZEBRA_HIGHLIGHT_CEILING_PERCENT, state.zebraHighlightIRE)
        state.setZebraHighlight(ire = -4.0)
        assertEquals(0.0, state.zebraHighlightIRE)
        state.setZebraMidtone(ire = 103.0)
        assertEquals(100.0, state.zebraMidtoneIRE)
        assertEquals(100.0 + 100.0 * 0.05 / 0.9, ScopeDisplayScale.ZEBRA_HIGHLIGHT_CEILING_PERCENT, 1e-9)
    }

    @Test
    fun standardDefaultsKeepTheSharedZebraAndCompensation() {
        val state = MonitorAssistState()
        assertEquals(MonitorAssistDefaults.STANDARD, state.defaults)
        assertEquals(99.0, state.zebraHighlightIRE)
        assertEquals(MonitorCrushClipCompensation.ZERO, state.crushClipCompensation)
    }

    /**
     * #469: the histogram's guides persist like the waveform's (all on by default), and one plate
     * opacity covers every scope (100% by default, and for a value it does not know). Swift mirrors:
     * MonitorScopeOptionsDecodingTests `testHistogramGuidesDecodeToDefaultsAndRoundTrip`,
     * MonitorAssistStateTests `scopeOpacityIsOneSavedSettingThatDefaultsToFull`.
     */
    @Test
    fun histogramGuidesAndScopeOpacityPersist() {
        var saved: String? = null
        val state = MonitorAssistState(onPersist = { saved = it })
        assertEquals(MonitorScopeGuides(), state.histoGuides)
        assertEquals(MonitorScopeOpacity.PERCENT_100, state.scopeOpacity)
        state.setHistogram(guides = MonitorScopeGuides(clip = false, crush = true, middle = false))
        state.updateScopeOpacity(MonitorScopeOpacity.PERCENT_35)
        val reloaded = MonitorAssistState(encoded = saved)
        assertEquals(MonitorScopeGuides(clip = false, crush = true, middle = false), reloaded.histoGuides)
        assertEquals(MonitorScopeOpacity.PERCENT_35, reloaded.scopeOpacity)
        assertEquals(35, org.json.JSONObject(saved!!).getInt("scopeOpacity"))

        val older = org.json.JSONObject(saved!!).apply {
            remove("histoGuides")
            remove("scopeOpacity")
        }.toString()
        val restored = MonitorAssistState(encoded = older)
        assertEquals(MonitorScopeGuides(), restored.histoGuides)
        assertEquals(MonitorScopeOpacity.PERCENT_100, restored.scopeOpacity)
        val unknown = org.json.JSONObject(saved!!).put("scopeOpacity", 42).toString()
        assertEquals(MonitorScopeOpacity.PERCENT_100, MonitorAssistState(encoded = unknown).scopeOpacity)
    }

    /** An app's declared defaults seed a fresh state and are where each Reset lands (ZAA-227, ZAA-228). */
    @Test
    fun declaredDefaultsSeedAFreshStateAndEachReset() {
        val defaults = MonitorAssistDefaults(100.0, MonitorCrushClipCompensation.QUARTER)
        val state = MonitorAssistState(defaults = defaults)
        assertEquals(100.0, state.zebraHighlightIRE)
        assertEquals(MonitorCrushClipCompensation.QUARTER, state.crushClipCompensation)

        state.setZebraHighlight(ire = 80.0)
        state.setCompensation(MonitorCrushClipCompensation.ONE)
        state.resetSettings(MonitorAssistTool.ZEBRA)
        assertEquals(100.0, state.zebraHighlightIRE)
        state.resetSettings(MonitorAssistTool.HISTO)
        assertEquals(MonitorCrushClipCompensation.QUARTER, state.crushClipCompensation)
        state.setCompensation(MonitorCrushClipCompensation.ONE)
        state.resetSettings(MonitorAssistTool.LIGHTS)
        assertEquals(MonitorCrushClipCompensation.QUARTER, state.crushClipCompensation)
    }

    /** A saved value always wins; only a value the snapshot lacks falls back to the declared default. */
    @Test
    fun savedValuesWinOverDeclaredDefaults() {
        val defaults = MonitorAssistDefaults(100.0, MonitorCrushClipCompensation.QUARTER)
        val saved = MonitorAssistState().apply {
            setZebraHighlight(ire = 99.0)
            setCompensation(MonitorCrushClipCompensation.ZERO)
        }.encoded()
        val restored = MonitorAssistState(encoded = saved, defaults = defaults)
        assertEquals(99.0, restored.zebraHighlightIRE)
        assertEquals(MonitorCrushClipCompensation.ZERO, restored.crushClipCompensation)

        val partial = org.json.JSONObject(saved).apply {
            remove("zebraHighlightIRE")
            remove("crushClipCompensation")
        }.toString()
        val filled = MonitorAssistState(encoded = partial, defaults = defaults)
        assertEquals(100.0, filled.zebraHighlightIRE)
        assertEquals(MonitorCrushClipCompensation.QUARTER, filled.crushClipCompensation)
    }
}
