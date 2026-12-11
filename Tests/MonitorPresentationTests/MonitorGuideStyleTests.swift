import Foundation
import MonitorPresentation
import Testing

/// Issue #465: guide opacity, matte opacity, frame scale, 3:2, the custom ratio and the GUIDES chip
/// badge. Kotlin mirror: `MonitorGuideStyleTest`.
struct MonitorGuideStyleTests {
    @Test func defaultsKeepTodaysBalanceWithAMidStepMatte() {
        let standard = MonitorGuideStyle.standard
        #expect(standard.opacity == 100 && standard.maskOpacity == 50 && standard.frameScale == 100)
        #expect(standard.customRatio == 1.90)
        #expect(MonitorGuideStyle.opacitySteps == [100, 75, 50, 25])
        #expect(MonitorGuideStyle.maskOpacitySteps == [25, 50, 75, 100])
        #expect(MonitorGuideStyle.frameScaleSteps == [100, 95, 90, 85, 80, 75, 70])
        #expect(standard.alpha(0.22) == 0.22 && standard.maskAlpha == 0.5)
    }

    @Test func valuesSnapToTheirStepsAndScaleTheGuides() {
        var style = MonitorGuideStyle.standard
        style.setOpacity(60)
        style.setMaskOpacity(90)
        style.setFrameScale(83)
        #expect(style.opacity == 50 && style.maskOpacity == 100 && style.frameScale == 85)
        #expect(abs(style.alpha(0.85) - 0.425) < 1e-9)
        style.setFrameScale(10)
        #expect(style.frameScale == 70)
        let frame = style.scaled(MonitorRect(x: 0, y: 140, width: 1000, height: 420))
        #expect(abs(frame.width - 700) < 1e-9 && abs(frame.height - 294) < 1e-9)
        #expect(abs(frame.x - 150) < 1e-9 && abs(frame.y - 203) < 1e-9)
    }

    @Test func savedStyleDecodesSnappedAndMissingFieldsKeepDefaults() throws {
        let saved = Data("{\"opacity\":74,\"frameScale\":91,\"customRatio\":9}".utf8)
        let style = try JSONDecoder().decode(MonitorGuideStyle.self, from: saved)
        #expect(style.opacity == 75 && style.maskOpacity == 50 && style.frameScale == 90)
        #expect(style.customRatio == 4.0)
        let again = try JSONDecoder().decode(MonitorGuideStyle.self, from: JSONEncoder().encode(style))
        #expect(again == style)
    }

    @Test func customRatioParsesWidthOverHeightOrADecimalInRange() {
        #expect(MonitorGuideCustomRatio.parse("1.9") == 1.9)
        #expect(MonitorGuideCustomRatio.parse(" 2.2:1 ") == 2.2)
        #expect(MonitorGuideCustomRatio.parse("37:20") == 1.85)
        #expect(MonitorGuideCustomRatio.parse("1,37") == 1.37)
        #expect(MonitorGuideCustomRatio.parse("0.25") == 0.25 && MonitorGuideCustomRatio.parse("4") == 4)
        for bad in ["", "abc", "0.2", "4.5", "1:0", "1:2:3", ":1", "nan"] {
            #expect(MonitorGuideCustomRatio.parse(bad) == nil, "\(bad)")
        }
        #expect(MonitorGuideCustomRatio.label(1.9) == "1.90:1")
    }

    @Test func threeTwoAndCustomJoinTheFrameLines() {
        #expect(MonitorGuideAspect.ratios(for: .film).map(\.rawValue) == [
            "2.76:1", "2.39:1", "2.35:1", "2.00:1", "1.85:1", "16:9", "1.66:1", "3:2", "1.43:1", "4:3",
        ])
        #expect(MonitorGuideAspect.threeTwo.aspectRatio == 1.5)
        #expect(!MonitorGuideAspect.ratios(for: .film).contains(.custom))
        #expect(MonitorGuideAspect.custom.aspectRatio(custom: 2.2) == 2.2)
        #expect(MonitorGuideAspect.custom.aspectRatio == 1.90)
        #expect(MonitorGuideAspect.custom.label(custom: 2.2) == "2.20:1")
        #expect(MonitorGuideAspect.cinema.label(custom: 2.2) == "2.39:1")
    }

    @Test func chipBadgeShowsThePrimaryRatioAndHowManyMoreDraw() {
        #expect(MonitorGuideAspect.chipLabel(primary: .cinema, selected: [.cinema], custom: 1.9) == "2.39")
        #expect(MonitorGuideAspect.chipLabel(primary: .hd, selected: [.hd], custom: 1.9) == "16:9")
        #expect(MonitorGuideAspect.chipLabel(primary: .custom, selected: [.custom, .cinema, .wide], custom: 2.2)
            == "2.20+2")
    }

    @Test func thePrimaryIsTheLastChosenRatioOrTheWidestStillDrawn() {
        let both: Set<MonitorGuideAspect> = [.hd, .wide]
        #expect(MonitorGuideAspect.primary(last: .hd, selected: both, custom: 1.9) == .hd)
        #expect(MonitorGuideAspect.primary(last: .cinema, selected: both, custom: 1.9) == .wide)
        #expect(MonitorGuideAspect.primary(last: .cinema, selected: [], custom: 1.9) == .cinema)
    }

    @Test func fourByFourIsItsOwnRowAtQuarterLines() {
        #expect(MonitorGridOption.allCases.map(\.rawValue) == ["Thirds", "Phi Grid", "Diagonal"])
        #expect(MonitorGridOption.fourByFourTitle == "4x4")
        #expect(MonitorGridOption.fourByFourFractions == [0.25, 0.5, 0.75])
    }
}
