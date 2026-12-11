package com.opencapture.opencine.appkit

import com.opencapture.monitorui.MonitorGuideAspect
import com.opencapture.monitorui.MonitorGuideFamily
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class MultiviewStageStateTest {
    @Test fun presentationPreferencesSurviveRelaunch() {
        var saved: MultiviewStagePreferences? = null
        val state = MultiviewStageState(4)
        state.attachPersistence({ saved }) { saved = it; true }
        state.layout = MultiviewStageLayout.GRID
        state.selected = 2
        state.fill = true
        state.clean = true
        state.toolsExpanded = true
        state.toolUsage = state.toolUsage.recording("FIT", 100.0)
        val data = requireNotNull(saved).encode()
        val restored = MultiviewStageState(4)
        restored.attachPersistence({ MultiviewStagePreferences.decode(data) }) { error("Loading must not write") }
        assertEquals(state.preferences, restored.preferences)
        assertEquals(1, restored.toolUsage.counts["FIT"])
    }

    @Test fun legacyPresentationCannotOverwriteNewerCommonPreferences() {
        val state = MultiviewStageState(4)
        state.attachPersistence({ MultiviewStagePreferences(MultiviewStageLayout.GRID, 2, true) }) { true }
        state.importLegacy(MultiviewStagePreferences())
        assertEquals(MultiviewStageLayout.GRID, state.layout)
        assertEquals(2, state.selected)
        assertTrue(state.fill)
    }

    @Test fun failedSaveKeepsLiveStateAndPreviousStoredPreferences() {
        val stored = MultiviewStagePreferences(MultiviewStageLayout.GRID)
        val state = MultiviewStageState(4)
        state.attachPersistence({ stored }) { false }
        state.fill = true
        assertTrue(state.fill)
        val restored = MultiviewStageState(4)
        restored.attachPersistence({ stored }) { false }
        assertFalse(restored.fill)
        assertEquals(MultiviewStageLayout.GRID, restored.layout)
    }

    @Test fun qualifiedSlotCountBoundsRestoredAndEditedSelection() {
        val state = MultiviewStageState(2)
        state.attachPersistence({ MultiviewStagePreferences(selected = 8) }) { true }
        assertEquals(1, state.selected)
        state.selected = -4
        assertEquals(0, state.selected)
    }

    @Test fun missingCommonFieldsDecodeWithCompatibleDefaults() {
        val value = requireNotNull(MultiviewStagePreferences.decode("""{"layout":"2 × 2 grid","selected":2}"""))
        assertEquals(MultiviewStageLayout.GRID, value.layout)
        assertEquals(2, value.selected)
        assertFalse(value.fill || value.clean || value.toolsExpanded)
        assertTrue(value.toolUsage.counts.isEmpty())
    }

    @Test fun aFourSlotStageOffersSideBySideAndLargerStagesTheBigGrids() {
        assertEquals(listOf(MultiviewStageLayout.CENTER_STAGE, MultiviewStageLayout.SIDE_BY_SIDE, MultiviewStageLayout.GRID), MultiviewStageState(4).layouts)
        assertEquals(listOf(MultiviewStageLayout.CENTER_STAGE, MultiviewStageLayout.SIDE_BY_SIDE, MultiviewStageLayout.GRID, MultiviewStageLayout.GRID_3X2), MultiviewStageState(6).layouts)
        assertEquals(
            listOf(MultiviewStageLayout.CENTER_STAGE, MultiviewStageLayout.SIDE_BY_SIDE, MultiviewStageLayout.GRID, MultiviewStageLayout.GRID_3X2, MultiviewStageLayout.GRID_4X2), MultiviewStageState(8).layouts,
        )
        val state = MultiviewStageState(4)
        assertTrue(state.fits(MultiviewStageLayout.SIDE_BY_SIDE, 2) && !state.fits(MultiviewStageLayout.SIDE_BY_SIDE, 3))
        assertTrue(state.fits(MultiviewStageLayout.GRID, 4) && state.fits(MultiviewStageLayout.CENTER_STAGE, 4))
        assertEquals("Side by side", MultiviewStageLayout.SIDE_BY_SIDE.title)
        assertEquals("2 × 2", MultiviewStageLayout.GRID.title)
        for (layout in MultiviewStageLayout.entries) assertEquals(layout, MultiviewStageLayout.of(layout.arrangement))
    }

    @Test fun aDragTradesPlacesAndTheLettersFollowThePosition() {
        var saved: MultiviewStagePreferences? = null
        val state = MultiviewStageState(4)
        state.attachPersistence({ saved }) { saved = it; true }
        assertEquals(listOf(0, 1, 2, 3), state.order)
        assertEquals("C", state.letter(2))
        // The camera in slot 2 is the B camera: drag it onto the second tile.
        state.move(2, 1)
        assertEquals(listOf(0, 2, 1, 3), state.order)
        assertEquals("B", state.letter(2))
        assertEquals("C", state.letter(1))
        assertEquals(1, state.position(2))
        // Dropping on its own tile or past the stage changes nothing.
        state.move(2, 1)
        state.move(2, 9)
        assertEquals(listOf(0, 2, 1, 3), state.order)

        // The order is remembered.
        val data = requireNotNull(saved).encode()
        val restored = MultiviewStageState(4)
        restored.attachPersistence({ MultiviewStagePreferences.decode(data) }) { true }
        assertEquals(listOf(0, 2, 1, 3), restored.order)
        assertEquals("B", restored.letter(2))

        // Dragging back to slot order saves no order, and a stored order that is not a
        // permutation of this stage's slots is slot order.
        restored.move(2, 2)
        assertTrue(restored.preferences.order.isEmpty())
        val bad = MultiviewStageState(4)
        bad.attachPersistence({ MultiviewStagePreferences(order = listOf(0, 1, 1, 3)) }) { true }
        assertEquals(listOf(0, 1, 2, 3), bad.order)
    }

    @Test fun choosingALayoutKeepsEveryCameraOnATile() {
        val state = MultiviewStageState(4)
        state.attachPersistence({ null }) { true }
        state.layout = MultiviewStageLayout.GRID
        state.selected = 3
        // Cameras in the first and last tiles: Side by side moves the last onto the second tile.
        state.choose(MultiviewStageLayout.SIDE_BY_SIDE, setOf(0, 3))
        assertEquals(MultiviewStageLayout.SIDE_BY_SIDE, state.layout)
        assertEquals(listOf(0, 3), state.shownSlots)
        assertEquals(3, state.selected)
        // Back to 2 x 2: nothing moves.
        state.choose(MultiviewStageLayout.GRID, setOf(0, 3))
        assertEquals(listOf(0, 3, 2, 1), state.order)
        assertEquals(listOf(0, 3, 2, 1), state.shownSlots)
    }

    @Test fun aCameraPastTheLayoutGrowsItOrMovesOntoAShownTile() {
        val state = MultiviewStageState(4)
        state.attachPersistence({ null }) { true }
        state.layout = MultiviewStageLayout.SIDE_BY_SIDE
        state.selected = 0
        // A camera added into the hidden third slot moves onto the empty second tile.
        state.reveal(setOf(0, 2))
        assertEquals(MultiviewStageLayout.SIDE_BY_SIDE, state.layout)
        assertEquals(listOf(0, 2), state.shownSlots)
        // A third camera does not fit two tiles: the stage becomes 2 x 2.
        state.reveal(setOf(0, 1, 2))
        assertEquals(MultiviewStageLayout.GRID, state.layout)
        assertTrue(state.shownSlots.containsAll(listOf(0, 1, 2)))
        // A selection off the shown tiles moves to the first camera shown.
        state.layout = MultiviewStageLayout.SIDE_BY_SIDE
        state.selected = 3
        state.reveal(setOf(1))
        assertTrue(1 in state.shownSlots)
        assertEquals(1, state.selected)
        // A six-slot stage in 2 x 2 grows to 3 x 2 for a fifth camera.
        val six = MultiviewStageState(6)
        six.attachPersistence({ MultiviewStagePreferences(MultiviewStageLayout.GRID) }) { true }
        six.reveal(setOf(0, 1, 2, 3, 4))
        assertEquals(MultiviewStageLayout.GRID_3X2, six.layout)
        // Center stage shows every slot and never changes.
        val center = MultiviewStageState(4)
        center.reveal(setOf(0, 1, 2, 3))
        assertEquals(MultiviewStageLayout.CENTER_STAGE, center.layout)
        assertEquals(listOf(0, 1, 2, 3), center.order)
    }

    @Test fun newLayoutsAndTheOrderDecodeAndOldStoresStillDo() {
        val value = requireNotNull(MultiviewStagePreferences.decode("""{"layout":"Side by side","order":[1,0,2,3]}"""))
        assertEquals(MultiviewStageLayout.SIDE_BY_SIDE, value.layout)
        assertEquals(listOf(1, 0, 2, 3), value.order)
        val old = requireNotNull(MultiviewStagePreferences.decode("""{"layout":"Center stage"}"""))
        assertTrue(old.order.isEmpty())
    }

    @Test fun tileToolsStartWithMetersOnAndOlderStoresKeepThem() {
        val old = requireNotNull(MultiviewStagePreferences.decode("""{"layout":"Center stage"}"""))
        assertTrue(old.audioMeters, "audio meters are on by default")
        assertFalse(old.guides || old.guideMask || old.falseColor)
        assertEquals(setOf(MonitorGuideAspect.CINEMA), old.guideRatios)
        assertEquals(MonitorGuideFamily.FILM, old.guideFamily)
        assertEquals(MultiviewStagePreferences(), old)
    }

    @Test fun guidesFalseColorAndMetersAreStageSwitchesThatPersist() {
        var saved: MultiviewStagePreferences? = null
        val state = MultiviewStageState(4)
        state.attachPersistence(load = { null }, save = { saved = it; true })
        state.toggleGuides()
        assertTrue(state.guides, "GUIDES draws 2.39:1 first")
        assertEquals(setOf(MonitorGuideAspect.CINEMA), state.guideRatios)
        state.toggleGuide(MonitorGuideAspect.VERTICAL)
        assertEquals(setOf(MonitorGuideAspect.CINEMA, MonitorGuideAspect.VERTICAL), state.guideRatios, "several ratios at once")
        state.toggleGuide(MonitorGuideAspect.CINEMA)
        state.toggleGuide(MonitorGuideAspect.VERTICAL)
        assertTrue(state.guideRatios.isEmpty() && !state.guides, "the last ratio off turns guides off")
        state.toggleGuides()
        assertTrue(state.guides, "on again starts from 2.39:1")
        assertEquals(setOf(MonitorGuideAspect.CINEMA), state.guideRatios)
        state.toggleGuide(MonitorGuideAspect.ACADEMY)
        state.guideFamily = MonitorGuideFamily.SOCIAL
        state.guideMask = true
        state.falseColor = true
        state.audioMeters = false
        val stored = requireNotNull(saved)
        assertEquals(setOf(MonitorGuideAspect.CINEMA, MonitorGuideAspect.ACADEMY), stored.guideRatios)
        assertEquals(MonitorGuideFamily.SOCIAL, stored.guideFamily)
        assertTrue(stored.guideMask && stored.falseColor && !stored.audioMeters)
        val decoded = requireNotNull(MultiviewStagePreferences.decode(stored.encode()))
        assertEquals(stored, decoded)
        val restored = MultiviewStageState(4)
        restored.attachPersistence(load = { decoded }, save = { true })
        assertTrue(restored.guides && restored.guideMask && restored.falseColor && !restored.audioMeters)
    }

    @Test fun closeCopyUsesOnlyTheTypedRestoreFact() {
        assertEquals("Close Multiview? Recording continues.", MultiviewNetworkRestore.NONE.closeQuestion)
        assertEquals("Close Multiview and return cameras to their own Wi-Fi? Recording continues.",
            MultiviewNetworkRestore.CAMERA_NETWORKS.closeQuestion)
        assertEquals("Close monitoring", MultiviewNetworkRestore.CLOSE_ACTION)
    }
}
