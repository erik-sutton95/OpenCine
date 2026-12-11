import Foundation
import MonitorPresentation
import Testing

@testable import OpenCineAppKit

@MainActor @Suite struct MultiviewStageStateTests {
    @available(macOS 14, *) @Test func presentationPreferencesSurviveRelaunch() throws {
        var saved: MultiviewStagePreferences?
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(
            load: { saved },
            save: {
                saved = $0
                return true
            })
        state.layout = .grid
        state.selected = 2
        state.fill = true
        state.clean = true
        state.toolsExpanded = true
        state.toolUsage.recordUse(of: "FIT", at: 100)
        let data = try JSONEncoder().encode(#require(saved))
        let restored = MultiviewStageState(slotCount: 4)
        restored.attachPersistence(
            load: { try? JSONDecoder().decode(MultiviewStagePreferences.self, from: data) },
            save: { _ in
                Issue.record("Loading must not write")
                return false
            })
        #expect(restored.preferences == state.preferences)
        #expect(restored.toolUsage.counts["FIT"] == 1)
    }

    @available(macOS 14, *) @Test func legacyPresentationCannotOverwriteNewerCommonPreferences() {
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(
            load: { .init(layout: .grid, selected: 2, fill: true) }, save: { _ in true })
        state.importLegacy(.init(layout: .centerStage, selected: 0))
        #expect(state.layout == .grid && state.selected == 2 && state.fill)
    }

    @available(macOS 14, *) @Test func failedSaveKeepsLiveStateAndPreviousStoredPreferences() {
        let stored = MultiviewStagePreferences(layout: .grid)
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(load: { stored }, save: { _ in false })
        state.fill = true
        #expect(state.fill)
        let restored = MultiviewStageState(slotCount: 4)
        restored.attachPersistence(load: { stored }, save: { _ in false })
        #expect(!restored.fill && restored.layout == .grid)
    }

    @available(macOS 14, *) @Test func qualifiedSlotCountBoundsRestoredAndEditedSelection() {
        let state = MultiviewStageState(slotCount: 2)
        state.attachPersistence(load: { .init(selected: 8) }, save: { _ in true })
        #expect(state.selected == 1)
        state.selected = -4
        #expect(state.selected == 0)
    }

    @available(macOS 14, *) @Test func missingCommonFieldsDecodeWithCompatibleDefaults() throws {
        let data = Data(#"{"layout":"2 × 2 grid","selected":2}"#.utf8)
        let value = try JSONDecoder().decode(MultiviewStagePreferences.self, from: data)
        #expect(value.layout == .grid && value.selected == 2)
        #expect(!value.fill && !value.clean && !value.toolsExpanded)
        #expect(value.toolUsage == MonitorToolUsage())
    }

    @available(macOS 14, *) @Test func aFourSlotStageOffersSideBySideAndLargerStagesTheBigGrids() {
        #expect(
            MultiviewStageState(slotCount: 4).layouts == [.centerStage, .sideBySide, .grid])
        #expect(
            MultiviewStageState(slotCount: 6).layouts
                == [.centerStage, .sideBySide, .grid, .grid3x2])
        #expect(
            MultiviewStageState(slotCount: 8).layouts
                == [.centerStage, .sideBySide, .grid, .grid3x2, .grid4x2])
        let state = MultiviewStageState(slotCount: 4)
        #expect(state.fits(.sideBySide, cameras: 2) && !state.fits(.sideBySide, cameras: 3))
        #expect(state.fits(.grid, cameras: 4) && state.fits(.centerStage, cameras: 4))
        #expect(MultiviewStageLayout.sideBySide.title == "Side by side")
        #expect(MultiviewStageLayout.grid.title == "2 × 2")
        for layout in MultiviewStageLayout.allCases {
            #expect(MultiviewStageLayout(arrangement: layout.arrangement) == layout)
        }
    }

    @available(macOS 14, *) @Test func aDragTradesPlacesAndTheLettersFollowThePosition() throws {
        var saved: MultiviewStagePreferences?
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(load: { saved }, save: { saved = $0; return true })
        #expect(state.order == [0, 1, 2, 3] && state.letter(2) == "C")
        // The camera in slot 2 is the B camera: drag it onto the second tile.
        state.move(2, to: 1)
        #expect(state.order == [0, 2, 1, 3])
        #expect(state.letter(2) == "B" && state.letter(1) == "C")
        #expect(state.position(of: 2) == 1)
        // Dropping on its own tile or past the stage changes nothing.
        state.move(2, to: 1)
        state.move(2, to: 9)
        #expect(state.order == [0, 2, 1, 3])

        // The order is remembered.
        let data = try JSONEncoder().encode(#require(saved))
        let restored = MultiviewStageState(slotCount: 4)
        restored.attachPersistence(
            load: { try? JSONDecoder().decode(MultiviewStagePreferences.self, from: data) },
            save: { _ in true })
        #expect(restored.order == [0, 2, 1, 3] && restored.letter(2) == "B")

        // Dragging back to slot order saves no order, and a stored order that is not a
        // permutation of this stage's slots is slot order.
        restored.move(2, to: 2)
        #expect(restored.preferences.order.isEmpty)
        let bad = MultiviewStageState(slotCount: 4)
        bad.attachPersistence(load: { .init(order: [0, 1, 1, 3]) }, save: { _ in true })
        #expect(bad.order == [0, 1, 2, 3])
    }

    @available(macOS 14, *) @Test func choosingALayoutKeepsEveryCameraOnATile() {
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(load: { nil }, save: { _ in true })
        state.layout = .grid
        state.selected = 3
        // Cameras in the first and last tiles: Side by side moves the last onto the second tile.
        state.choose(.sideBySide, occupied: [0, 3])
        #expect(state.layout == .sideBySide)
        #expect(state.shownSlots == [0, 3])
        #expect(state.selected == 3)
        // Back to 2 x 2: nothing moves.
        state.choose(.grid, occupied: [0, 3])
        #expect(state.order == [0, 3, 2, 1] && state.shownSlots == [0, 3, 2, 1])
    }

    @available(macOS 14, *) @Test func aCameraPastTheLayoutGrowsItOrMovesOntoAShownTile() {
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(load: { nil }, save: { _ in true })
        state.layout = .sideBySide
        state.selected = 0
        // A camera added into the hidden third slot moves onto the empty second tile.
        state.reveal(occupied: [0, 2])
        #expect(state.layout == .sideBySide && state.shownSlots == [0, 2])
        // A third camera does not fit two tiles: the stage becomes 2 x 2.
        state.reveal(occupied: [0, 1, 2])
        #expect(state.layout == .grid)
        #expect(Set(state.shownSlots).isSuperset(of: [0, 1, 2]))
        // A selection off the shown tiles moves to the first camera shown.
        state.layout = .sideBySide
        state.selected = 3
        state.reveal(occupied: [1])
        #expect(state.shownSlots.contains(1) && state.selected == 1)
        // A six-slot stage in 2 x 2 grows to 3 x 2 for a fifth camera.
        let six = MultiviewStageState(slotCount: 6)
        six.attachPersistence(load: { .init(layout: .grid) }, save: { _ in true })
        six.reveal(occupied: [0, 1, 2, 3, 4])
        #expect(six.layout == .grid3x2)
        // Center stage shows every slot and never changes.
        let center = MultiviewStageState(slotCount: 4)
        center.reveal(occupied: [0, 1, 2, 3])
        #expect(center.layout == .centerStage && center.order == [0, 1, 2, 3])
    }

    @available(macOS 14, *) @Test func newLayoutsAndTheOrderDecodeAndOldStoresStillDo() throws {
        let data = Data(#"{"layout":"Side by side","order":[1,0,2,3]}"#.utf8)
        let value = try JSONDecoder().decode(MultiviewStagePreferences.self, from: data)
        #expect(value.layout == .sideBySide && value.order == [1, 0, 2, 3])
        let old = try JSONDecoder().decode(
            MultiviewStagePreferences.self, from: Data(#"{"layout":"Center stage"}"#.utf8))
        #expect(old.order.isEmpty)
    }

    @available(macOS 14, *) @Test func tileToolsStartWithMetersOnAndOlderStoresKeepThem() throws {
        let old = try JSONDecoder().decode(
            MultiviewStagePreferences.self, from: Data(#"{"layout":"Center stage"}"#.utf8))
        #expect(old.audioMeters, "audio meters are on by default")
        #expect(!old.guides && !old.guideMask && !old.falseColor)
        #expect(old.guideRatios == [.cinema] && old.guideFamily == .film)
        #expect(old == MultiviewStagePreferences())
    }

    @available(macOS 14, *) @Test func guidesFalseColorAndMetersAreStageSwitchesThatPersist() throws {
        var saved: MultiviewStagePreferences?
        let state = MultiviewStageState(slotCount: 4)
        state.attachPersistence(load: { nil }, save: { saved = $0; return true })
        state.toggleGuides()
        #expect(state.guides && state.guideRatios == [.cinema], "GUIDES draws 2.39:1 first")
        state.toggleGuide(.vertical)
        #expect(state.guideRatios == [.cinema, .vertical], "several ratios at once")
        state.toggleGuide(.cinema)
        state.toggleGuide(.vertical)
        #expect(state.guideRatios.isEmpty && !state.guides, "the last ratio off turns guides off")
        state.toggleGuides()
        #expect(state.guides && state.guideRatios == [.cinema], "on again starts from 2.39:1")
        state.toggleGuide(.academy)
        state.guideFamily = .social
        state.guideMask = true
        state.falseColor = true
        state.audioMeters = false
        let stored = try #require(saved)
        #expect(stored.guideRatios == [.cinema, .academy] && stored.guideFamily == .social)
        #expect(stored.guideMask && stored.falseColor && !stored.audioMeters)
        let decoded = try JSONDecoder().decode(
            MultiviewStagePreferences.self, from: JSONEncoder().encode(stored))
        #expect(decoded == stored)
        let restored = MultiviewStageState(slotCount: 4)
        restored.attachPersistence(load: { decoded }, save: { _ in true })
        #expect(restored.guides && restored.guideMask && restored.falseColor && !restored.audioMeters)
    }

    @available(macOS 14, *) @Test func closeCopyUsesOnlyTheTypedRestoreFact() {
        #expect(
            MultiviewNetworkRestore.none.closeQuestion == "Close Multiview? Recording continues.")
        #expect(
            MultiviewNetworkRestore.cameraNetworks.closeQuestion
                == "Close Multiview and return cameras to their own Wi-Fi? Recording continues.")
        #expect(MultiviewNetworkRestore.closeAction == "Close monitoring")
    }
}
