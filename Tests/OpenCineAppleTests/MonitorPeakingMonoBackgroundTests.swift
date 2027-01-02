#if canImport(CoreImage) && canImport(Metal)
import CoreImage
import Foundation
import OpenCineMedia
import Testing
#if canImport(UIKit)
import UIKit
#endif

@testable import OpenCineApple

/// Peaking's mono background (issue #438): while peaking is on, the picture under the strokes is
/// drawn as Rec.709 luma, and colour returns as soon as peaking or the option turns off. A flat
/// SIMULATED frame has no edges, so no stroke covers the pixel that is read.
@NativeFrameWorker @Suite struct MonitorPeakingMonoBackgroundTests {
    private static let size = CGRect(x: 0, y: 0, width: 64, height: 36)

    private func frame() -> CIImage {
        CIImage(color: CIColor(red: 0.8, green: 0.3, blue: 0.1)).cropped(to: Self.size)
            .settingProperties(MonitorWorkingSpace.imageOptions)
    }

    private func centre(_ image: CIImage) -> [Int] {
        let context = CIContext(options: MonitorWorkingSpace.contextOptions)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(
            image, toBitmap: &pixel, rowBytes: 4,
            bounds: CGRect(x: Self.size.midX, y: Self.size.midY, width: 1, height: 1),
            format: .RGBA8, colorSpace: nil)
        return pixel.map(Int.init)
    }

    @Test func monoBackgroundGreysThePictureOnlyWhilePeakingIsOn() {
        var effects = MonitorImageEffects()
        effects.peaking = true
        effects.peakingMonoBackground = true
        let mono = centre(MonitorImageCompositor.apply(to: frame(), effects: effects))
        #expect(mono[0] == mono[1] && mono[1] == mono[2])
        // Rec.709 luma of (0.8, 0.3, 0.1) is 0.392, about 100 of 255.
        #expect(abs(mono[0] - 100) <= 2)

        effects.peaking = false
        let peakingOff = centre(MonitorImageCompositor.apply(to: frame(), effects: effects))
        #expect(peakingOff[0] > peakingOff[2] + 100, "Colour returns when peaking turns off")

        effects.peaking = true
        effects.peakingMonoBackground = false
        let colourBackground = centre(MonitorImageCompositor.apply(to: frame(), effects: effects))
        #expect(colourBackground[0] > colourBackground[2] + 100)
    }

    @Test func monoBackgroundMovesThePictureOffTheIdentityLayer() {
        var policy = MonitorAssistPolicy()
        policy.image.peaking = true
        #expect(policy.needsOverlayFeed && !policy.replacesIdentityFeed)
        policy.image.peakingMonoBackground = true
        #expect(!policy.needsOverlayFeed && policy.replacesIdentityFeed)
    }

    #if canImport(UIKit)
    /// The UIImage graph (OpenZCine's live feed) greys the same way.
    @Test func imageGraphGreysThePictureUnderPeaking() throws {
        let context = CIContext(options: MonitorWorkingSpace.contextOptions)
        let cg = try #require(context.createCGImage(frame(), from: Self.size))
        let image = UIImage(cgImage: cg)
        let processor = MonitorUIImageGraphProcessor<Int>()
        var graph = MonitorUIImageGraph()
        graph.peaking = MonitorPeakingOverlay(
            color: MonitorRGB(MonitorPeakingColor.yellow.rgb),
            sensitivity: MonitorPeakingSensitivity(
                ratioThreshold: MonitorPeakingSensitivityScale.ratioThreshold(percent: 85),
                noiseGate: MonitorPeakingSensitivityScale.noiseGate(percent: 85)),
            monoBackground: true)
        let mono = centre(try #require(processor.outputCIImage(for: image, graph: graph)))
        #expect(mono[0] == mono[1] && mono[1] == mono[2])

        graph.peaking?.monoBackground = false
        let colour = centre(try #require(processor.outputCIImage(for: image, graph: graph)))
        #expect(colour[0] > colour[2] + 100)
    }
    #endif
}
#endif
