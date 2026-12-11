import Foundation
import MonitorPresentation
import OpenCineAppKit
import OpenCineCore
import OpenCineCoreTestSupport
import Testing

/// S11-059 / S11-061: monitor presets save the monitor's setup and put it back in one tap, and
/// survive a relaunch. SIMULATED stores in a private defaults suite; no camera.
/// Kotlin mirror: MonitorSetupPresetsTest, same scenarios.
@MainActor @Suite struct MonitorSetupPresetsTests {
    @available(macOS 14, *) @MainActor
    private struct Fixture {
        let defaults: UserDefaults
        let assist: MonitorAssistState<StateTestLooks>
        let session: MonitorOperatorSessionModel<StateTestLooks>
        let display: MonitorDisplayPreferences
        var store: MonitorSetupPresetStore { .init(storage: defaults, key: "SIMULATED.monitorPresets") }

        func model(extra: [MonitorSetupPart] = [], ids: [String] = []) -> MonitorSetupPresetsModel {
            var next = ids.makeIterator()
            return MonitorSetupPresetsModel(store: store, parts: session.setupParts + extra,
                makeID: { next.next() ?? UUID().uuidString })
        }
    }

    @available(macOS 14, *)
    private func withFixture(_ body: (Fixture) throws -> Void) throws {
        let domain = "SIMULATED.monitor-presets." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let display = MonitorDisplayPreferences(storage: defaults, keys: .init(live: "live", clean: "clean"))
        let assist = MonitorAssistState(looks: StateTestLooks(), storage: defaults,
            keys: .init(assist: "assist", cleanPins: "pins", playback: "playback"),
            cleanPinCases: [.lut, .peaking, .guides])
        let shell = ShellModel(cameras: CamerasModel(integrations: [],
            store: SavedCamerasStore(document: Defaults([:]).at("document"))), control: MonitorControlModel())
        let session = MonitorOperatorSessionModel(shell: shell, assist: assist, display: display)
        try body(Fixture(defaults: defaults, assist: assist, session: session, display: display))
    }

    @Test func applyingAPresetPutsTheWholeMonitorSetupBack() throws {
        guard #available(macOS 14, *) else { return }
        try withFixture { fixture in
            let assist = fixture.assist, session = fixture.session
            var look = "SIMULATED look A"
            let lookPart = MonitorSetupPart(key: MonitorSetupPartKeys.look, capture: { look }, apply: { look = $0 })
            let model = fixture.model(extra: [lookPart])
            assist.toggle(.peaking); assist.toggle(.waveform)
            assist.peakingColor = .blue; assist.selectedGuides = [.wide]; assist.lutExposureStops = 1
            assist.restoreCleanViewPins([.guides])
            session.live.toggle(.toolBar); session.clean.toggle(.batteries)
            let focus = model.saveNew(name: "Focus")

            assist.toggle(.peaking); assist.toggle(.waveform); assist.toggle(.zebra)
            assist.peakingColor = .red; assist.selectedGuides = [.cinema]; assist.lutExposureStops = 0
            assist.restoreCleanViewPins([.lut])
            session.live = .liveDefaults; session.clean = .cleanDefaults
            look = "SIMULATED look B"

            model.apply(focus.id)
            #expect(assist.peaking && assist.waveform && !assist.zebra)
            #expect(assist.peakingColor == .blue && assist.selectedGuides == [.wide] && assist.lutExposureStops == 1)
            #expect(assist.cleanViewPinnedTools == [.guides])
            #expect(!session.live.toolBar && !session.clean.batteries)
            #expect(look == "SIMULATED look A")
            #expect(model.message == "Applied Focus." && model.appliedCount == 1)
            #expect(model.summary(focus) == "LUT · PEAK · WAVE")

            let reopened = MonitorAssistState(looks: StateTestLooks(), storage: fixture.defaults,
                keys: .init(assist: "assist", cleanPins: "pins", playback: "playback"),
                cleanPinCases: [.lut, .peaking, .guides])
            #expect(reopened.peaking && reopened.waveform && reopened.cleanViewPinnedTools == [.guides],
                "An applied preset is the stored monitor, not a session overlay")
            #expect(!fixture.display.live.toolBar)
        }
    }

    @Test func presetsSaveOverRenameDeleteAndSurviveARelaunch() throws {
        guard #available(macOS 14, *) else { return }
        try withFixture { fixture in
            let assist = fixture.assist
            let model = fixture.model(ids: ["a", "b", "c"])
            #expect(model.suggestedName == "Preset 1")
            let first = model.saveNew(name: "   ")
            #expect(first.name == "Preset 1", "A blank name takes the suggested one")
            let second = model.saveNew(name: "Director\nview")
            #expect(second.name == "Director view")
            let third = model.saveNew(name: "director VIEW")
            #expect(third.name == "director VIEW 2", "A name another preset has gets a number")

            assist.toggle(.zebra)
            model.saveOver(second.id)
            #expect(model.presets.map(\.name) == ["Preset 1", "Director view", "director VIEW 2"])
            model.rename(first.id, to: "Operator")
            model.rename(third.id, to: "  ")
            model.delete(first.id)

            let relaunched = fixture.model()
            #expect(relaunched.presets.map(\.name) == ["Director view", "director VIEW 2"])
            assist.toggle(.zebra)
            relaunched.apply("b")
            #expect(assist.zebra, "Save to Preset replaced what the preset holds")
            relaunched.apply("c")
            #expect(!assist.zebra)
        }
    }

    @Test func aPresetHoldsOnlyMonitorPartsAndUnreadableStorageIsLeftAlone() throws {
        guard #available(macOS 14, *) else { return }
        try withFixture { fixture in
            let model = fixture.model()
            let preset = model.saveNew(name: "Look")
            #expect(Set(preset.parts.keys) == ["assist", "cleanPins", "display.live", "display.clean",
                "display.command"], "No camera value or recording format is ever saved")

            fixture.defaults.set("not json", forKey: "SIMULATED.broken")
            let broken = MonitorSetupPresetStore(storage: fixture.defaults, key: "SIMULATED.broken")
            #expect(broken.load().isEmpty)
            _ = MonitorSetupPresetsModel(store: broken, parts: fixture.session.setupParts)
            #expect(fixture.defaults.string(forKey: "SIMULATED.broken") == "not json",
                "Reading never rewrites the stored value")
        }
    }
}
