import Foundation
import XCTest

@testable import MonitorPresentation

final class MonitorScopeOptionsDecodingTests: XCTestCase {
    func testOptionsDecodeMissingKeysAsDefaults() throws {
        let empty = Data("{}".utf8)
        let decoder = JSONDecoder()

        let vector = try decoder.decode(MonitorVectorscopeOptions.self, from: empty)
        XCTAssertEqual(vector.zoom, .x1)
        XCTAssertEqual(vector.brightness, 100)
        XCTAssertEqual(vector.scale, 1)
        XCTAssertNil(vector.storedCenter)

        let wave = try decoder.decode(
            MonitorWaveformOptions.self, from: Data(#"{"brightness":150}"#.utf8))
        XCTAssertEqual(wave.mode, .rgb)
        XCTAssertEqual(wave.brightness, 150)
        XCTAssertEqual(wave.scale, 1)
        XCTAssertNil(wave.storedCenter)
        XCTAssertNil(wave.storedCenterPortrait)

        let parade = try decoder.decode(MonitorParadeOptions.self, from: empty)
        XCTAssertEqual(parade.mode, .rgb)
        XCTAssertEqual(parade.brightness, 100)
        XCTAssertEqual(parade.scale, 1)
        XCTAssertTrue(parade.guides.clip)
        XCTAssertNil(parade.storedCenter)

        let histogram = try decoder.decode(MonitorHistogramOptions.self, from: empty)
        var legacyDefaults = MonitorHistogramOptions.default
        legacyDefaults.hasCustomScale = true
        XCTAssertEqual(histogram, legacyDefaults)
        let scaled = try decoder.decode(
            MonitorHistogramOptions.self, from: Data(#"{"scale":0.7,"trafficLights":false}"#.utf8))
        XCTAssertEqual(scaled.scale, 0.7, accuracy: 1e-12)
        XCTAssertFalse(scaled.trafficLights)
        XCTAssertEqual(scaled.crushClipCompensation, .zero)
    }

    /// #469. Kotlin mirror: MonitorAssistStateBehaviorTest `histogramGuidesAndScopeOpacityPersist`.
    func testHistogramGuidesDecodeToDefaultsAndRoundTrip() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(
            MonitorHistogramOptions.self, from: Data(#"{"trafficLights":false,"scale":0.8}"#.utf8))
        XCTAssertEqual(legacy.guides, .default, "Settings saved before histogram guides show all three")
        XCTAssertFalse(legacy.trafficLights)

        let saved = try decoder.decode(
            MonitorHistogramOptions.self,
            from: Data(#"{"guides":{"clip":false,"crush":true,"middle":false}}"#.utf8))
        XCTAssertEqual(saved.guides, MonitorScopeGuides(clip: false, crush: true, middle: false))

        var options = MonitorHistogramOptions.default
        XCTAssertEqual(options.guides, .default)
        options.guides.middle = false
        let encoded = try JSONEncoder().encode(options)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNotNil(object["guides"], "The histogram's guides persist with its other options")
        XCTAssertEqual(try decoder.decode(MonitorHistogramOptions.self, from: encoded), options)
    }

    /// #469. Kotlin mirror: MonitorAssistValueContractTest `scopeOpacityChoicesAndPersistedValues`.
    func testScopeOpacityChoicesAndPersistedValues() throws {
        XCTAssertEqual(MonitorScopeOpacity.allCases.map(\.rawValue), [100, 75, 50, 35])
        XCTAssertEqual(MonitorScopeOpacity.allCases.map(\.fraction), [1, 0.75, 0.5, 0.35])
        XCTAssertEqual(MonitorScopeOpacity.allCases.map(\.label), ["100%", "75%", "50%", "35%"])
        XCTAssertEqual(MonitorScopeOpacity.default, .percent100)
        XCTAssertEqual(MonitorScopeOpacity.fromPersisted(nil), .percent100)
        XCTAssertEqual(MonitorScopeOpacity.fromPersisted(42), .percent100)
        XCTAssertEqual(MonitorScopeOpacity.fromPersisted(35), .percent35)
        let encoded = try JSONEncoder().encode([MonitorScopeOpacity.percent50])
        XCTAssertEqual(String(decoding: encoded, as: UTF8.self), "[50]")
        XCTAssertEqual(try JSONDecoder().decode([MonitorScopeOpacity].self, from: encoded), [.percent50])
    }
}
