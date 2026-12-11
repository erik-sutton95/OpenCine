package com.opencapture.opencine.appkit

import com.opencapture.monitorui.MonitorAssistTool
import com.opencapture.monitorui.MonitorScopeStoredCenter
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * S13-015 / S13-023: each readout tile shows or hides on its own, in video and in photo. S13-022: one
 * camera values size, 70 to 160% in 5% steps. S13-009: one reset puts every movable panel back.
 * SIMULATED in-memory preferences; no camera. Swift mirror: MonitorInterfaceLayoutTests.
 */
class MonitorInterfaceLayoutTest {
    private data class Tile(val label: String, val tile: MonitorReadoutTile?)

    @Test fun eachTileHidesOnItsOwnInVideoOrPhotoAndSurvivesARelaunch() {
        val memory = DisplayPreferencesMemory()
        val store = MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.interface")
        val model = MonitorInterfaceLayoutModel(store,
            listOf(MonitorReadoutTile.MODE, MonitorReadoutTile.ISO, MonitorReadoutTile.SHUTTER, MonitorReadoutTile.WHITE_BALANCE),
            listOf(MonitorReadoutTile.MODE, MonitorReadoutTile.ISO, MonitorReadoutTile.RELEASE_MODE, MonitorReadoutTile.PICTURE_CONTROL))
        val strip = listOf(Tile("ISO", MonitorReadoutTile.ISO), Tile("WB", MonitorReadoutTile.WHITE_BALANCE),
            Tile("DRIVE", MonitorReadoutTile.RELEASE_MODE), Tile("LINK", null))

        model.toggle(MonitorReadoutTile.WHITE_BALANCE, photo = false)
        model.toggle(MonitorReadoutTile.RELEASE_MODE, photo = true)

        assertEquals(listOf("ISO", "DRIVE", "LINK"), model.shown(strip, photo = false) { it.tile }.map { it.label })
        assertEquals(listOf("ISO", "WB", "LINK"), model.shown(strip, photo = true) { it.tile }.map { it.label })
        val relaunched = MonitorInterfaceLayoutModel(store, model.videoTiles, model.photoTiles)
        assertFalse(relaunched.isShown(MonitorReadoutTile.WHITE_BALANCE, photo = false))
        assertTrue(relaunched.isShown(MonitorReadoutTile.WHITE_BALANCE, photo = true))
        assertFalse(relaunched.isShown(MonitorReadoutTile.RELEASE_MODE, photo = true))
        relaunched.toggle(MonitorReadoutTile.WHITE_BALANCE, photo = false)
        assertTrue(relaunched.isShown(MonitorReadoutTile.WHITE_BALANCE, photo = false))
    }

    @Test fun interfaceSizeStepsByFivePercentBetween70And160() {
        val memory = DisplayPreferencesMemory()
        val model = MonitorInterfaceLayoutModel(MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.interface"),
            emptyList(), emptyList())
        assertEquals(100, model.sizePercent)
        assertEquals(1f, model.scale)
        model.stepSize(1)
        assertEquals(105, model.sizePercent)
        repeat(40) { model.stepSize(-1) }
        assertEquals(70, model.sizePercent)
        assertFalse(model.canShrink)
        assertTrue(model.canGrow)
        repeat(40) { model.stepSize(1) }
        assertEquals(160, model.sizePercent)
        assertTrue(model.canShrink)
        assertFalse(model.canGrow)
        assertEquals(85, MonitorInterfaceLayout.steppedSize(83))
        assertEquals(70, MonitorInterfaceLayout.steppedSize(12))
        assertEquals(160, MonitorInterfaceLayout.of(sizePercent = 999).sizePercent)
        assertEquals(160, MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.interface").load().sizePercent)
    }

    @Test fun unreadableStorageReadsAsDefaultsAndAnUnknownTileIsDropped() {
        val memory = DisplayPreferencesMemory()
        memory.storage.edit().putString("SIMULATED.broken", "not json").apply()
        assertEquals(MonitorInterfaceLayout.DEFAULT, MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.broken").load())
        assertEquals("not json", memory.storage.getString("SIMULATED.broken", null))
        memory.storage.edit()
            .putString("SIMULATED.newer", """{"hiddenVideo":["iso","SIMULATED-future-tile"],"sizePercent":122}""").apply()
        val layout = MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.newer").load()
        assertEquals(setOf(MonitorReadoutTile.ISO), layout.hiddenVideo)
        assertTrue(layout.hiddenPhoto.isEmpty())
        assertEquals(120, layout.sizePercent)
    }

    @Test fun aMonitorPresetPutsTheTilesAndSizeBack() {
        val memory = DisplayPreferencesMemory()
        val model = MonitorInterfaceLayoutModel(MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.interface"),
            listOf(MonitorReadoutTile.ISO, MonitorReadoutTile.AUDIO), emptyList())
        val presets = MonitorSetupPresetsModel(MonitorSetupPresetStore(memory.storage, "SIMULATED.presets"),
            listOf(model.setupPart))
        model.toggle(MonitorReadoutTile.AUDIO, photo = false)
        model.stepSize(4)
        val saved = presets.saveNew("SIMULATED compact")
        model.toggle(MonitorReadoutTile.AUDIO, photo = false)
        model.stepSize(-8)

        presets.apply(saved.id)

        assertFalse(model.isShown(MonitorReadoutTile.AUDIO, photo = false))
        assertEquals(120, model.sizePercent)
        assertEquals(model.layout, MonitorInterfaceLayoutStore(memory.storage, "SIMULATED.interface").load())
    }

    @Test fun resetPositionsPutsEveryPanelBackAndKeepsItsSize() {
        var stored: String? = null
        val assist = MonitorAssistState(onPersist = { stored = it })
        val center = MonitorScopeStoredCenter(0.2, 0.3)
        val movable = listOf(MonitorAssistTool.WAVE, MonitorAssistTool.PARADE, MonitorAssistTool.HISTO,
            MonitorAssistTool.VECTOR, MonitorAssistTool.LIGHTS, MonitorAssistTool.ND, MonitorAssistTool.FALSE,
            MonitorAssistTool.AUDIO)
        for (tool in movable) {
            assist.storeCenter(tool, center, portrait = false)
            assist.storeCenter(tool, center, portrait = true)
        }
        assist.setScale(MonitorAssistTool.WAVE, 1.3)

        assist.resetPanelPositions()

        for (tool in movable) {
            assertNull(assist.centerFor(tool, portrait = false), "$tool landscape")
            assertNull(assist.centerFor(tool, portrait = true), "$tool portrait")
        }
        assertEquals(1.3, assist.waveScale, 0.001)
        // Saved: a relaunch opens each panel where it starts.
        val relaunched = MonitorAssistState(onPersist = {})
        relaunched.restore(stored!!)
        for (tool in movable) assertNull(relaunched.centerFor(tool, portrait = false), "$tool after relaunch")
    }
}
