import Foundation
import Testing
@testable import OpenCineMedia

@Suite struct MonitorAssistOptionsTests {
    /// Kotlin mirror: MonitorAssistOptionsTest `detectorPaintsRetainGoldenRGBAndSensitivity`.
    @Test func detectorPaintsRetainGoldenRGBAndSensitivity() {
        let expected: [MonitorPeakingColor: (Double, Double, Double)] = [
            .white: (246.0 / 255, 241.0 / 255, 226.0 / 255),
            .blue: (64.0 / 255, 142.0 / 255, 1), .red: (1, 72.0 / 255, 64.0 / 255),
            .yellow: (1, 214.0 / 255, 10.0 / 255),
            .green: (74.0 / 255, 220.0 / 255, 132.0 / 255),
        ]
        #expect(MonitorPeakingColor.allCases.map(\.rawValue) == ["White", "Blue", "Red", "Green", "Yellow"])
        for color in MonitorPeakingColor.allCases {
            let rgb = expected[color]!
            #expect(color.rgb.0 == rgb.0 && color.rgb.1 == rgb.1 && color.rgb.2 == rgb.2)
        }
        #expect(MonitorPeakingSense.allCases.map(\.ratioThreshold) == [2.30, 2.10, 1.90])
        #expect(MonitorPeakingSense.allCases.map(\.noiseGate) == [0.00522, 0.00174, 0.00058])
        #expect(MonitorPeakingOptions.default.overlay ==
            MonitorPeakingOverlaySpec(color: .red, sensitivity: .medium))
        #expect(MonitorPeakingOptions.default.sensitivityPercent == 85)
        #expect(!MonitorPeakingOptions.default.monoBackground)
    }

    /// The default is bit-identical to the calibrated Med; the scale passes exactly through the
    /// three calibrated steps and grows strictly more sensitive from 0 to 100.
    /// Kotlin mirror: MonitorAssistOptionsTest `sensitivityPercentRunsThroughTheCalibratedSteps`.
    @Test func sensitivityPercentRunsThroughTheCalibratedSteps() {
        typealias Scale = MonitorPeakingSensitivityScale
        for step in MonitorPeakingSense.allCases {
            #expect(Scale.ratioThreshold(percent: step.percent) == step.ratioThreshold)
            #expect(Scale.noiseGate(percent: step.percent) == step.noiseGate)
            #expect(MonitorPeakingSense.nearest(percent: step.percent) == step)
        }
        #expect([0, 50, 85, 100].map { Scale.label($0) } == ["0%", "50%", "85%", "100%"])
        for percent in 1...100 {
            #expect(Scale.ratioThreshold(percent: percent) < Scale.ratioThreshold(percent: percent - 1))
            #expect(Scale.noiseGate(percent: percent) < Scale.noiseGate(percent: percent - 1))
        }
        // Golden vectors shared with Kotlin.
        let vectors: [(Int, Double, Double)] = [
            (0, 2.585714285714286, 0.025076810347834), (25, 2.442857142857143, 0.011441195305373),
            (70, 2.185714285714286, 0.002786312260870), (92, 2.006666666666667, 0.001042059849180),
        ]
        for (percent, ratio, gate) in vectors {
            #expect(abs(Scale.ratioThreshold(percent: percent) - ratio) < 1e-12)
            #expect(abs(Scale.noiseGate(percent: percent) - gate) < 1e-12)
        }
        // Out-of-range values clamp; the detector never sees a threshold beyond the scale.
        #expect(Scale.ratioThreshold(percent: -20) == Scale.ratioThreshold(percent: 0))
        #expect(Scale.noiseGate(percent: 140) == MonitorPeakingSense.high.noiseGate)
        #expect(MonitorPeakingOptions(color: .red, sensitivityPercent: 140).sensitivityPercent == 100)
        #expect(Scale.ratioThreshold(percent: 0) < Peaking.ratioCeiling - Peaking.antialiasWidth)
    }

    @Test func monoBackgroundRemakesThePictureOnlyWhilePeakingIsOn() {
        var effects = MonitorFrameEffects()
        effects.peakingMonoBackground = true
        #expect(!effects.replacesIdentityFeed)
        effects.peaking = true
        #expect(effects.replacesIdentityFeed && !effects.needsOverlayFeed)
        effects.peakingMonoBackground = false
        #expect(!effects.replacesIdentityFeed && effects.needsOverlayFeed)
        effects.peakingSensitivityPercent = 62
        #expect(effects.peakingOverlay.ratioThreshold == MonitorPeakingSensitivityScale.ratioThreshold(percent: 62))
    }

    /// #470 shared vectors. Kotlin mirror: MonitorAssistOptionsTest `zebraTargetAndLightsDisplayShareTheirIdentities`.
    @Test func zebraTargetAndLightsDisplayShareTheirIdentities() {
        #expect(MonitorZebraMidtoneTarget.allCases.map(\.rawValue) == ["Level", "Mid grey"])
        #expect(MonitorTrafficLightsDisplay.allCases.map(\.rawValue) == ["Both", "Lights", "Posts"])
        #expect(MonitorTrafficLightsDisplay.allCases.map(\.showsLights) == [true, true, false])
        #expect(MonitorTrafficLightsDisplay.allCases.map(\.showsPosts) == [true, false, true])
        #expect(MonitorZebraMidtoneTarget.level.defaultPaint == .amber)
        #expect(MonitorZebraMidtoneTarget.middleGray.defaultPaint == .green)
        #expect(MonitorZebraMidtoneTarget.middleGray.paint(switchingFrom: .amber) == .green)
        #expect(MonitorZebraMidtoneTarget.level.paint(switchingFrom: .green) == .amber)
        #expect(MonitorZebraMidtoneTarget.middleGray.paint(switchingFrom: .cyan) == .cyan)
        #expect(MonitorZebraMidtoneTarget.level.monitorIRE(level: 55, middleGrayIRE: 33) == 55)
        #expect(MonitorZebraMidtoneTarget.middleGray.monitorIRE(level: 55, middleGrayIRE: 33) == 33)
        // Grey sits at its paper level on the WAVE axis, whatever the clip ceiling.
        for (transfer, grey) in [(MonitorTransfer.rec709, 40.9), (.log3G10, 33.3), (.nlog, 36.3)] {
            for clip in [255, 200, 180] {
                let ire = MonitorZebraMidtoneTarget.middleGrayIRE(transfer: transfer, clipByte: clip)
                #expect(abs(ire - grey) < 0.1, "\(transfer) clip \(clip): \(ire)")
            }
        }
    }

    @Test func serializedOptionIdentitiesRemainCompatible() throws {
        let data = Data(#"{"color":"Blue","sensitivity":"High"}"#.utf8)
        let options = try JSONDecoder().decode(MonitorPeakingOptions.self, from: data)
        #expect(options.color == .blue && options.sensitivity == .high)
        #expect(options.sensitivityPercent == 100 && !options.monoBackground)
        #expect(try JSONDecoder().decode(MonitorPeakingOptions.self,
            from: JSONEncoder().encode(options)) == options)
        let current = MonitorPeakingOptions(color: .yellow, sensitivityPercent: 62, monoBackground: true)
        let encoded = try JSONEncoder().encode(current)
        #expect(try JSONDecoder().decode(MonitorPeakingOptions.self, from: encoded) == current)
        // An older reader still finds a step name, the nearest one.
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["sensitivity"] as? String == "Low")
        #expect(MonitorZebraPaint.allCases.map(\.rawValue) == ["White", "Amber", "Red", "Cyan", "Green"])
        let expected: [(Double, Double, Double)] = [(1, 1, 1), (1, 0.72, 0.2),
            (1, 0.15, 0.15), (0, 0.85, 0.9), (0.2, 0.9, 0.35)]
        for (paint, rgb) in zip(MonitorZebraPaint.allCases, expected) {
            #expect(paint.rgb.0 == rgb.0 && paint.rgb.1 == rgb.1 && paint.rgb.2 == rgb.2)
        }
    }

    @Test func histogramAndLightsRetainCompensationStopsAndLenientDecode() throws {
        #expect(MonitorCrushClipCompensation.allCases.map(\.rawValue) == [0, 2, 5, 7, 10])
        #expect(MonitorCrushClipCompensation.allCases.map(\.stops) == [0, 0.25, 0.5, 0.75, 1])
        #expect(MonitorCrushClipCompensation.allCases.map(\.compactLabel) == ["0", "¼", "½", "¾", "1"])
        for (raw, expected) in [(-1, 0), (3, 0), (15, 10), (2, 2), (5, 5)] {
            let value = try JSONDecoder().decode(MonitorCrushClipCompensation.self,
                from: Data(String(raw).utf8))
            #expect(value.rawValue == expected)
        }
        let half = MonitorCrushClipCompensation.half
        #expect(half.pixelFractionThreshold == 0.05)
        #expect(String(data: try JSONEncoder().encode(half), encoding: .utf8) == "5")
    }

    @Test func desqueezePresetsAndHundredthsRetainTheirIdentities() {
        #expect(MonitorDesqueezePreset.allCases.map(\.factor) == [1.1, 1.2, 1.25, 1.33, 1.5, 1.6, 1.8, 2])
        for hundredths in 100...200 {
            let value = Double(hundredths) / 100
            #expect(MonitorAnamorphicDesqueeze.snap(value) == value)
        }
        #expect(MonitorDesqueezePreset.matching(1.32) == nil)
        #expect(MonitorDesqueezePreset.matching(1.34) == nil)
        #expect(MonitorAnamorphicDesqueeze.snap(1.005) == 1.01)
        #expect(MonitorAnamorphicDesqueeze.snap(1.335) == 1.34)
        #expect(MonitorAnamorphicDesqueeze.snap(.nan) == 1.33)
        #expect(MonitorAnamorphicDesqueeze.label(1.337) == "1.34×")
    }

    @Test func desqueezeNeverManufacturesUnknownSourceGeometry() {
        let absent: [Double?] = [nil, 0, -1, .infinity, .nan]
        for value in absent {
            #expect(MonitorAnamorphicDesqueeze.aspect(sourceAspect: value, enabled: true,
                factor: 2, direction: .horizontal) == nil)
        }
        #expect(MonitorAnamorphicDesqueeze.aspect(sourceAspect: 2, enabled: true,
            factor: 2, direction: .horizontal) == 4)
        #expect(MonitorAnamorphicDesqueeze.aspect(sourceAspect: 2, enabled: true,
            factor: 2, direction: .vertical) == 1)
        #expect(MonitorAnamorphicDesqueeze.aspect(sourceAspect: 2, enabled: false,
            factor: 2, direction: .horizontal) == 2)
    }
}
