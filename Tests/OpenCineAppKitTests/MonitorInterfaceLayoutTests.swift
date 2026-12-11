import Foundation
import MonitorPresentation
import OpenCineAppKit
import Testing

/// S13-015 / S13-023: each readout tile shows or hides on its own, in video and in photo.
/// S13-022: one camera values size, 70 to 160% in 5% steps. S13-009: one reset puts every movable
/// panel back. SIMULATED stores in a private defaults suite; no camera.
/// Kotlin mirror: MonitorInterfaceLayoutTest, same scenarios.
@MainActor @Suite struct MonitorInterfaceLayoutTests {
    private struct Tile: Equatable { let label: String; let tile: MonitorReadoutTile? }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let domain = "SIMULATED.interface-layout." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        try body(defaults)
    }

    @Test func eachTileHidesOnItsOwnInVideoOrPhotoAndSurvivesARelaunch() throws {
        guard #available(macOS 14, *) else { return }
        try withDefaults { defaults in
            let store = MonitorInterfaceLayoutStore(storage: defaults, key: "SIMULATED.interface")
            let model = MonitorInterfaceLayoutModel(store: store, videoTiles: [.mode, .iso, .shutter, .whiteBalance],
                photoTiles: [.mode, .iso, .releaseMode, .pictureControl])
            let strip = [Tile(label: "ISO", tile: .iso), Tile(label: "WB", tile: .whiteBalance),
                Tile(label: "DRIVE", tile: .releaseMode), Tile(label: "LINK", tile: nil)]

            model.toggle(.whiteBalance, photo: false)
            model.toggle(.releaseMode, photo: true)

            #expect(model.shown(strip, photo: false, tile: \.tile).map(\.label) == ["ISO", "DRIVE", "LINK"])
            #expect(model.shown(strip, photo: true, tile: \.tile).map(\.label) == ["ISO", "WB", "LINK"])
            let relaunched = MonitorInterfaceLayoutModel(store: store, videoTiles: model.videoTiles,
                photoTiles: model.photoTiles)
            #expect(!relaunched.isShown(.whiteBalance, photo: false))
            #expect(relaunched.isShown(.whiteBalance, photo: true))
            #expect(!relaunched.isShown(.releaseMode, photo: true))
            relaunched.toggle(.whiteBalance, photo: false)
            #expect(relaunched.isShown(.whiteBalance, photo: false))
        }
    }

    @Test func interfaceSizeStepsByFivePercentBetween70And160() throws {
        guard #available(macOS 14, *) else { return }
        try withDefaults { defaults in
            let model = MonitorInterfaceLayoutModel(
                store: .init(storage: defaults, key: "SIMULATED.interface"), videoTiles: [], photoTiles: [])
            #expect(model.sizePercent == 100 && model.scale == 1)
            model.stepSize(by: 1)
            #expect(model.sizePercent == 105)
            for _ in 0..<40 { model.stepSize(by: -1) }
            #expect(model.sizePercent == 70 && !model.canShrink && model.canGrow)
            for _ in 0..<40 { model.stepSize(by: 1) }
            #expect(model.sizePercent == 160 && model.canShrink && !model.canGrow)
            #expect(MonitorInterfaceLayout.steppedSize(83) == 85)
            #expect(MonitorInterfaceLayout.steppedSize(12) == 70)
            #expect(MonitorInterfaceLayout(sizePercent: 999).sizePercent == 160)
            #expect(MonitorInterfaceLayoutStore(storage: defaults, key: "SIMULATED.interface").load().sizePercent == 160)
        }
    }

    @Test func unreadableStorageReadsAsDefaultsAndAnUnknownTileIsDropped() throws {
        guard #available(macOS 14, *) else { return }
        try withDefaults { defaults in
            defaults.set(Data("not json".utf8), forKey: "SIMULATED.broken")
            #expect(MonitorInterfaceLayoutStore(storage: defaults, key: "SIMULATED.broken").load() == MonitorInterfaceLayout())
            #expect(defaults.data(forKey: "SIMULATED.broken") == Data("not json".utf8))
            let newer = #"{"hiddenVideo":["iso","SIMULATED-future-tile"],"sizePercent":122}"#
            defaults.set(Data(newer.utf8), forKey: "SIMULATED.newer")
            let layout = MonitorInterfaceLayoutStore(storage: defaults, key: "SIMULATED.newer").load()
            #expect(layout.hiddenVideo == [.iso] && layout.hiddenPhoto.isEmpty && layout.sizePercent == 120)
        }
    }

    @Test func aMonitorPresetPutsTheTilesAndSizeBack() throws {
        guard #available(macOS 14, *) else { return }
        try withDefaults { defaults in
            let model = MonitorInterfaceLayoutModel(
                store: .init(storage: defaults, key: "SIMULATED.interface"), videoTiles: [.iso, .audio], photoTiles: [])
            let presets = MonitorSetupPresetsModel(
                store: .init(storage: defaults, key: "SIMULATED.presets"), parts: [model.setupPart])
            model.toggle(.audio, photo: false); model.stepSize(by: 4)
            let saved = presets.saveNew(name: "SIMULATED compact")
            model.toggle(.audio, photo: false); model.stepSize(by: -8)

            presets.apply(saved.id)

            #expect(!model.isShown(.audio, photo: false))
            #expect(model.sizePercent == 120)
            #expect(MonitorInterfaceLayoutStore(storage: defaults, key: "SIMULATED.interface").load() == model.layout)
        }
    }

    @Test func resetPositionsPutsEveryPanelBackAndKeepsItsSize() throws {
        guard #available(macOS 14, *) else { return }
        try withDefaults { defaults in
            let landscape = MonitorRect(x: 0, y: 0, width: 800, height: 400)
            let portrait = MonitorRect(x: 0, y: 0, width: 400, height: 800)
            let waveform = MonitorScopePanelStore<MonitorWaveformOptions>(storage: defaults, key: "SIMULATED.wave")
            let histogram = MonitorScopePanelStore<MonitorHistogramOptions>(storage: defaults, key: "SIMULATED.histo")
            let audio = MonitorAudioPreferenceStore(storage: defaults, key: "SIMULATED.audio")
            let reference = MonitorFalseColorReferencePositionStore(storage: defaults, key: "SIMULATED.reference")
            let nd = MonitorNDPreferenceStore(storage: defaults, key: "SIMULATED.nd")
            let lights = MonitorTrafficLightsPreferenceStore(storage: defaults, key: "SIMULATED.lights",
                histogram: histogram)
            waveform.setScale(1.3)
            waveform.drag(to: .init(x: 100, y: 100), slot: .landscape); waveform.endDrag(canvas: landscape)
            waveform.drag(to: .init(x: 100, y: 100), slot: .portrait); waveform.endDrag(canvas: portrait)
            waveform.drag(to: .init(x: 50, y: 50), slot: .landscape)
            audio.setCenter(.init(x: 10, y: 10), canvas: landscape); audio.setCenter(.init(x: 10, y: 10), canvas: portrait)
            reference.setCenter(.init(x: 20, y: 20), canvas: landscape)
            nd.scale = 1.2; nd.position = .init(xFraction: 0.2, yFraction: 0.3); nd.persist()
            lights.position = .init(xFraction: 0.4, yFraction: 0.5); lights.positionPortrait = lights.position
            lights.persist()

            for store in [waveform.resetPositions, audio.resetPositions, reference.resetPositions,
                nd.resetPositions, lights.resetPositions] { store() }

            #expect(waveform.storedCenter(in: .landscape) == nil && waveform.storedCenter(in: .portrait) == nil)
            #expect(waveform.sessionPosition(in: .landscape) == nil)
            #expect(waveform.options.scale == MonitorWaveformOptions.clampedScale(1.3))
            #expect(audio.storedCenter(in: .landscape) == nil && audio.storedCenter(in: .portrait) == nil)
            #expect(reference.positions == MonitorFalseColorReferencePositions())
            #expect(nd.position == nil && nd.scale == 1.2)
            #expect(lights.position == nil && lights.positionPortrait == nil)
            // Saved: a relaunch opens each panel where it starts.
            #expect(MonitorScopePanelStore<MonitorWaveformOptions>.load(storage: defaults, key: "SIMULATED.wave")
                .storedCenter == nil)
            #expect(MonitorAudioPreferenceStore(storage: defaults, key: "SIMULATED.audio").options.landscapeCenter == nil)
            #expect(MonitorFalseColorReferencePositionStore(storage: defaults, key: "SIMULATED.reference").positions.landscape == nil)
            #expect(MonitorNDPreferenceStore(storage: defaults, key: "SIMULATED.nd").position == nil)
            #expect(MonitorTrafficLightsPreferenceStore(storage: defaults, key: "SIMULATED.lights",
                histogram: histogram).position == nil)
        }
    }
}
