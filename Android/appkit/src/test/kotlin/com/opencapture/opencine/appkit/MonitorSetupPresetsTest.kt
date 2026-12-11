package com.opencapture.opencine.appkit

import com.opencapture.monitorui.MonitorAssistTool
import com.opencapture.monitorui.MonitorScopeStoredCenter
import com.opencapture.opencine.media.MonitorPeakingColor
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * S11-059 / S11-061: monitor presets save the monitor's setup and put it back in one tap, and survive
 * a relaunch. SIMULATED in-memory preferences; no camera. Swift mirror: MonitorSetupPresetsTests.
 */
class MonitorSetupPresetsTest {
    private class Fixture(val memory: DisplayPreferencesMemory, val assist: MonitorAssistState,
        val session: MonitorOperatorSessionModel, val display: MonitorDisplayPreferences, var stored: String? = null) {
        val store: MonitorSetupPresetStore get() = MonitorSetupPresetStore(memory.storage, "SIMULATED.monitorPresets")
        fun model(extra: List<MonitorSetupPart> = emptyList(), ids: List<String> = emptyList()): MonitorSetupPresetsModel {
            val next = ids.iterator()
            return MonitorSetupPresetsModel(store, session.setupParts + extra,
                makeId = { if (next.hasNext()) next.next() else java.util.UUID.randomUUID().toString() })
        }
    }

    private fun TestScope.fixture(): Fixture {
        val memory = DisplayPreferencesMemory()
        val display = MonitorDisplayPreferences(memory.storage, MonitorDisplayPreferences.Keys("live", "clean"))
        var fixture: Fixture? = null
        val assist = MonitorAssistState(onPersist = { fixture?.stored = it })
        val shell = ShellModel(Values.model(emptyList(), backgroundScope), MonitorControlModel(backgroundScope))
        return Fixture(memory, assist, MonitorOperatorSessionModel(shell, assist, display, backgroundScope), display)
            .also { fixture = it }
    }

    @Test fun applyingAPresetPutsTheWholeMonitorSetupBack() = runTest {
        val fixture = fixture()
        val assist = fixture.assist
        val session = fixture.session
        var look = "SIMULATED look A"
        val lookPart = MonitorSetupPart(MonitorSetupPartKeys.LOOK, capture = { look }, apply = { look = it })
        val model = fixture.model(extra = listOf(lookPart))
        assist.toggle(MonitorAssistTool.PEAK); assist.toggle(MonitorAssistTool.WAVE)
        assist.setPeaking(color = MonitorPeakingColor.BLUE)
        assist.storeCenter(MonitorAssistTool.WAVE, MonitorScopeStoredCenter(0.2, 0.7))
        assist.restorePins(setOf(MonitorAssistTool.GUIDES))
        session.live = session.live.toggling(MonitorDisplaySection.TOOL_BAR)
        session.clean = session.clean.toggling(MonitorDisplaySection.BATTERIES)
        val focus = model.saveNew("Focus")

        assist.toggle(MonitorAssistTool.PEAK); assist.toggle(MonitorAssistTool.WAVE); assist.toggle(MonitorAssistTool.ZEBRA)
        assist.setPeaking(color = MonitorPeakingColor.RED)
        assist.storeCenter(MonitorAssistTool.WAVE, MonitorScopeStoredCenter(0.5, 0.5))
        assist.restorePins(setOf(MonitorAssistTool.LUT))
        session.live = MonitorDisplayChrome.liveDefaults; session.clean = MonitorDisplayChrome.cleanDefaults
        look = "SIMULATED look B"

        model.apply(focus.id)
        assertTrue(assist.peaking && assist.waveform && !assist.zebra)
        assertEquals(MonitorPeakingColor.BLUE, assist.peakingColor)
        assertEquals(MonitorScopeStoredCenter(0.2, 0.7), assist.waveCenter, "Panel places come back with the tools")
        assertEquals(setOf(MonitorAssistTool.GUIDES), assist.pinned)
        assertFalse(session.live.toolBar)
        assertFalse(session.clean.batteries)
        assertEquals("SIMULATED look A", look)
        assertEquals("Applied Focus.", model.message)
        assertEquals(1, model.appliedCount)
        assertEquals("LUT · PEAK · WAVE", model.summary(focus))
        val reopened = MonitorAssistState(fixture.stored)
        assertTrue(reopened.peaking && reopened.waveform, "An applied preset is the stored monitor, not a session overlay")
        assertFalse(fixture.display.live.toolBar)
    }

    @Test fun presetsSaveOverRenameDeleteAndSurviveARelaunch() = runTest {
        val fixture = fixture()
        val assist = fixture.assist
        val model = fixture.model(ids = listOf("a", "b", "c"))
        assertEquals("Preset 1", model.suggestedName)
        val first = model.saveNew("   ")
        assertEquals("Preset 1", first.name, "A blank name takes the suggested one")
        val second = model.saveNew("Director\nview")
        assertEquals("Director view", second.name)
        val third = model.saveNew("director VIEW")
        assertEquals("director VIEW 2", third.name, "A name another preset has gets a number")

        assist.toggle(MonitorAssistTool.ZEBRA)
        model.saveOver(second.id)
        assertEquals(listOf("Preset 1", "Director view", "director VIEW 2"), model.presets.map { it.name })
        model.rename(first.id, "Operator")
        model.rename(third.id, "  ")
        model.delete(first.id)

        val relaunched = fixture.model()
        assertEquals(listOf("Director view", "director VIEW 2"), relaunched.presets.map { it.name })
        assist.toggle(MonitorAssistTool.ZEBRA)
        relaunched.apply("b")
        assertTrue(assist.zebra, "Save to Preset replaced what the preset holds")
        relaunched.apply("c")
        assertFalse(assist.zebra)
    }

    @Test fun aPresetHoldsOnlyMonitorPartsAndUnreadableStorageIsLeftAlone() = runTest {
        val fixture = fixture()
        val preset = fixture.model().saveNew("Look")
        assertEquals(setOf("assist", "cleanPins", "display.live", "display.clean", "display.command"), preset.parts.keys,
            "No camera value or recording format is ever saved")

        fixture.memory.values["SIMULATED.broken"] = "not json"
        val broken = MonitorSetupPresetStore(fixture.memory.storage, "SIMULATED.broken")
        assertTrue(broken.load().isEmpty())
        MonitorSetupPresetsModel(broken, fixture.session.setupParts)
        assertEquals("not json", fixture.memory.values["SIMULATED.broken"], "Reading never rewrites the stored value")
        fixture.assist.toggle(MonitorAssistTool.PEAK)
        fixture.store.save(listOf(MonitorSetupPreset("x", "Broken", mapOf("assist" to "not json"))))
        fixture.model().apply("x")
        assertTrue(fixture.assist.peaking, "Unreadable saved text changes nothing")
    }
}
