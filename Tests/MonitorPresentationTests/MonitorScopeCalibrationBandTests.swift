import MonitorPresentation
import Testing

/// #469: the histogram shades the waveform's switchable guides as faint bands.
/// Kotlin mirror: MonitorAssistValueContractTest `histogramCalibrationBandsFollowTheWaveformGuides`.
struct MonitorScopeCalibrationBandTests {
    @Test func bandsSitOnTheWaveformGuideLevels() {
        #expect(MonitorScopeGuides.safeBorderIRE == 5)
        let bands = MonitorScopeGuides.default.calibrationBands(middleGrayIRE: 40.9)
        #expect(bands.map(\.kind) == [.crush, .clip, .middle])
        #expect(bands[0].lowerIRE == 0 && bands[0].upperIRE == 5)
        #expect(bands[1].lowerIRE == 95 && bands[1].upperIRE == 100)
        #expect(abs(bands[2].lowerIRE - 39.4) < 1e-9 && abs(bands[2].upperIRE - 42.4) < 1e-9)
    }

    @Test func aGuideSwitchedOffDropsItsBand() {
        let noClip = MonitorScopeGuides(clip: false, crush: true, middle: true)
        #expect(noClip.calibrationBands(middleGrayIRE: 30.5).map(\.kind) == [.crush, .middle])
        let onlyMiddle = MonitorScopeGuides(clip: false, crush: false, middle: true)
        #expect(onlyMiddle.calibrationBands(middleGrayIRE: 30.5).map(\.kind) == [.middle])
        let none = MonitorScopeGuides(clip: false, crush: false, middle: false)
        #expect(none.calibrationBands(middleGrayIRE: 30.5).isEmpty)
    }

    @Test func middleBandStaysOnTheZeroToHundredAxis() {
        let low = MonitorScopeGuides.default.calibrationBands(middleGrayIRE: 0.5)
        #expect(low.last?.lowerIRE == 0 && low.last?.upperIRE == 2)
        let high = MonitorScopeGuides.default.calibrationBands(middleGrayIRE: 99.5)
        #expect(high.last?.lowerIRE == 98 && high.last?.upperIRE == 100)
    }
}
