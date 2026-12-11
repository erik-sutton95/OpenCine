import Foundation
import Testing
import MonitorPresentation

/// Kotlin mirror: `MonitorFramingGeometryTest` safe area cases.
struct MonitorGuideSafeAreasTests {
    /// Issue #465: the SMPTE ST 2046-1 HD values, not the old SD 90% and 80%.
    @Test func defaultsAreOffAtTheSMPTEHDNinetyThreeAndNinetyPercent() {
        let standard = MonitorGuideSafeAreas.standard
        #expect(!standard.isOn(.action) && !standard.isOn(.title))
        #expect(standard.percent(.action) == 93 && standard.percent(.title) == 90)
        #expect(standard.drawn.isEmpty)
        #expect(MonitorGuideSafeAreaKind.allCases.map(\.title) == ["Action safe", "Title safe"])
    }

    @Test func eachSafeAreaSwitchesAndAdjustsOnItsOwnWithinTheRange() {
        var areas = MonitorGuideSafeAreas.standard
        areas.set(.action, on: true)
        #expect(areas.drawn.map(\.kind) == [.action])
        areas.set(.title, on: true)
        areas.set(.action, percent: 85)
        #expect(areas.drawn.map(\.kind) == [.action, .title])
        #expect(areas.drawn.map(\.percent) == [85, 90])
        areas.set(.title, percent: 10)
        #expect(areas.percent(.title) == 50)
        areas.set(.action, percent: 140)
        #expect(areas.percent(.action) == 99)
        areas.set(.action, on: false)
        #expect(areas.drawn.map(\.kind) == [.title])
        #expect(areas.percent(.action) == 99)
        #expect(MonitorGuideSafeAreas.label(85) == "85%")
    }

    @Test func aSafeAreaIsTheCentredShareOfTheFrameWidthAndHeight() {
        let frame = MonitorRect(x: 10, y: 20, width: 1000, height: 418)
        let action = MonitorGuideSafeAreas.inset(frame, percent: 90)
        #expect(abs(action.width - 900) < 0.001 && abs(action.height - 376.2) < 0.001)
        #expect(abs(action.midX - frame.midX) < 0.001 && abs(action.midY - frame.midY) < 0.001)
        #expect(abs(action.x - 60) < 0.001)
        let clamped = MonitorGuideSafeAreas.inset(frame, percent: 120)
        #expect(abs(clamped.width - 990) < 0.001)
    }

    @Test func savedValuesDecodeClampedAndMissingFieldsKeepDefaults() throws {
        let saved = Data("{\"actionSafe\":true,\"actionPercent\":85,\"titlePercent\":5}".utf8)
        let decoded = try JSONDecoder().decode(MonitorGuideSafeAreas.self, from: saved)
        #expect(decoded.isOn(.action) && !decoded.isOn(.title))
        #expect(decoded.percent(.action) == 85 && decoded.percent(.title) == 50)
        let encoded = try JSONEncoder().encode(decoded)
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["actionSafe"] as? Bool == true && object["titleSafe"] as? Bool == false)
        #expect(object["actionPercent"] as? Int == 85 && object["titlePercent"] as? Int == 50)
        #expect(object["revision"] as? Int == 2)
    }

    /// A size saved before the HD defaults that still equals its old default moves to the new one;
    /// a moved size stays, and a size saved after the change is never moved again.
    @Test func oldDefaultSizesMoveToTheHDValuesOnce() throws {
        let untouched = Data("{\"actionSafe\":true,\"actionPercent\":90,\"titleSafe\":false,\"titlePercent\":80}".utf8)
        let moved = try JSONDecoder().decode(MonitorGuideSafeAreas.self, from: untouched)
        #expect(moved.isOn(.action) && moved.percent(.action) == 93 && moved.percent(.title) == 90)

        let chosen = Data("{\"actionPercent\":88,\"titlePercent\":80}".utf8)
        let kept = try JSONDecoder().decode(MonitorGuideSafeAreas.self, from: chosen)
        #expect(kept.percent(.action) == 88 && kept.percent(.title) == 90)

        let current = Data("{\"actionPercent\":90,\"titlePercent\":80,\"revision\":2}".utf8)
        let again = try JSONDecoder().decode(MonitorGuideSafeAreas.self, from: current)
        #expect(again.percent(.action) == 90 && again.percent(.title) == 80)
    }
}
