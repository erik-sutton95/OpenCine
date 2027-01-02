#if canImport(CoreImage) && canImport(CoreVideo) && canImport(Metal)
import CoreGraphics
import CoreVideo
import Foundation
import VideoToolbox
import OpenCineMedia
import Testing

@testable import OpenCineApple

/// The clean picture for an outgoing stream: the monitor's LUT look, never its assists.
/// SIMULATED frames.
@Suite struct MonitorCleanPictureTapTests {
    private static let width = 160
    private static let height = 90

    /// A BGRA buffer: red on the left, a fine grey ramp on the right (edges for peaking and zebra).
    private static func buffer() throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &created)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let o = y * rowBytes + x * 4
                let grey = UInt8((x * 37 + y * 11) % 256)
                (base[o], base[o + 1], base[o + 2], base[o + 3]) = x < 40 ? (0, 0, 230, 255) : (grey, grey, grey, 255)
            }
        }
        return buffer
    }

    private static func bytes(_ buffer: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let width = CVPixelBufferGetWidth(buffer)
        return (0..<CVPixelBufferGetHeight(buffer)).flatMap { y in Array(UnsafeBufferPointer(start: base + y * rowBytes, count: width * 4)) }
    }

    private static func pixel(_ buffer: CVPixelBuffer, x: Int, y: Int) -> (b: Int, g: Int, r: Int) {
        let all = bytes(buffer)
        let i = (y * CVPixelBufferGetWidth(buffer) + x) * 4
        return (Int(all[i]), Int(all[i + 1]), Int(all[i + 2]))
    }

    private static func inverting() -> MonitorImageEffects {
        var rgb = [Float]()
        for b in 0..<2 { for g in 0..<2 { for r in 0..<2 { rgb += [1 - Float(r), 1 - Float(g), 1 - Float(b)] } } }
        let cube = CubeLUT(size: 2, rgb: rgb)
        var effects = MonitorImageEffects()
        effects.lutDimension = cube.size
        effects.lutRGBA = cube.rgbaComponents.withUnsafeBytes { Data($0) }
        return effects
    }

    private static func withAssists(_ base: MonitorImageEffects) -> MonitorImageEffects {
        var effects = base
        effects.peaking = true
        effects.zebra = true
        effects.falseColor = true
        effects.splitComparison = true
        return effects
    }

    /// Exercise the same queued render as streaming. Keep the native renders on
    /// one serial worker, with a separate tap, pool and delivery history per test.
    private struct CleanOutput {
        private let frames = FrameRecorder<MonitorCleanFrame>(queue: NativeFrameWorker.shared.queue)
        let tap: MonitorCleanPictureTap

        init(maxWidth: Int = 1920) {
            tap = MonitorCleanPictureTap(maxWidth: maxWidth, queue: frames.queue, deliver: frames.record)
        }

        func frame() async throws -> MonitorCleanFrame {
            let delivered = await frames.take()
            return try #require(delivered.first, "Clean render finished without a picture")
        }

        func render(_ source: CVPixelBuffer, effects: MonitorImageEffects) async throws -> CVPixelBuffer {
            tap.submit(source, effects: effects, timeNs: nil)
            return try await frame().pixelBuffer
        }
    }

    @Test func assistsNeverReachTheCleanPicture() async throws {
        let output = CleanOutput()
        let source = try Self.buffer()
        for base in [MonitorImageEffects(), Self.inverting()] {
            let clean = try await output.render(source, effects: base)
            let assisted = try await output.render(source, effects: Self.withAssists(base))
            #expect(Self.bytes(assisted) == Self.bytes(clean))
        }
    }

    @Test func theLUTReachesTheCleanPicture() async throws {
        let output = CleanOutput()
        let source = try Self.buffer()
        let plain = try await output.render(source, effects: MonitorImageEffects())
        let graded = try await output.render(source, effects: Self.inverting())
        #expect(CVPixelBufferGetWidth(graded) == Self.width && CVPixelBufferGetHeight(graded) == Self.height)
        let red = Self.pixel(plain, x: 10, y: 45)
        #expect(red.r > 200 && red.g < 40 && red.b < 40)
        let inverted = Self.pixel(graded, x: 10, y: 45)
        #expect(inverted.r < 60 && inverted.g > 200 && inverted.b > 200)
    }

    /// A source that decodes to still images (a JPEG live view, a capture card's frames once drawn)
    /// gets the same clean look as a decoded buffer.
    @Test @NativeFrameWorker func aStillImageSourceGetsTheSameLook() async throws {
        let output = CleanOutput()
        let source = try Self.buffer()
        var cgImage: CGImage?
        VTCreateCGImageFromCVPixelBuffer(source, options: nil, imageOut: &cgImage)
        let still = try #require(cgImage)
        output.tap.submit(still, effects: Self.withAssists(Self.inverting()), timeNs: nil)
        let graded = try await output.frame().pixelBuffer
        #expect(CVPixelBufferGetWidth(graded) == Self.width && CVPixelBufferGetHeight(graded) == Self.height)
        let inverted = Self.pixel(graded, x: 10, y: 45)
        #expect(inverted.r < 60 && inverted.g > 200 && inverted.b > 200)
    }

    @Test func wideSourcesAreCapped() async throws {
        let output = CleanOutput(maxWidth: 80)
        let out = try await output.render(try Self.buffer(), effects: MonitorImageEffects())
        #expect(CVPixelBufferGetWidth(out) == 80 && CVPixelBufferGetHeight(out) == 44)  // even sizes for the encoder
    }

    /// A 1080p source keeps its full width with a LUT on: the monitor's narrower working width is
    /// for the screen, not for the outgoing picture.
    @Test func aFullHDSourceKeepsItsWidthWithALUT() async throws {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 1920, 1080, kCVPixelFormatType_32BGRA, nil, &created)
        let source = try #require(created)
        let output = CleanOutput()
        let graded = try await output.render(source, effects: Self.inverting())
        #expect(CVPixelBufferGetWidth(graded) == 1920 && CVPixelBufferGetHeight(graded) == 1080)
    }

    @Test func stalledDeliveryKeepsOnlyTheNewestWaitingFrame() async {
        let frames = FrameRecorder<Int>()
        let mailbox = LatestFrameMailbox(queue: frames.queue)
        mailbox.enqueue(mailbox.reserve()) {
            frames.record(1)
            // Submit the entire burst while the first delivery still owns the worker.
            for time in 2...5 {
                mailbox.enqueue(mailbox.reserve()) { frames.record(time) }
            }
        }
        // First finish the delivery that submits the burst, then its pending work.
        await frames.finishSubmittedWork()
        #expect(await frames.take() == [1, 5])
    }

    @Test func stalledAssistWorkerRetainsOnlyTheNewestWaitingSource() async throws {
        let delivered = FrameRecorder<MonitorTransfer>()
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: delivered.queue)
        let replaced = try Self.buffer()
        let latest = makeBuffer(width: 1920, height: 1080)
        let held = CFGetRetainCount(replaced)
        delivered.queue.suspend()
        engine.submit(replaced) { _ in Issue.record("Superseded picture delivered") }
        engine.updatePolicy(effects: .init(), transfer: .log3G10)
        engine.submit(latest) { result in
            #expect(CVPixelBufferGetWidth(result.source) == 1920)
            delivered.record(result.transfer)
        }
        #expect(CFGetRetainCount(replaced) == held)
        delivered.queue.resume()
        #expect(await delivered.take() == [.log3G10])
    }

    @Test func retiredOrReorderedDecodeCannotDisplaceANewerPicture() async {
        let delivered = FrameRecorder<Int64>()
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: delivered.queue)
        let old = engine.reserveFrame()
        delivered.queue.suspend()
        engine.submit(makeBuffer(), timeNs: 10) { _ in Issue.record("Reset leaked a waiting frame") }
        engine.reset()
        let early = engine.reserveFrame()
        let later = engine.reserveFrame()
        // The lower timestamp belongs to the new source. Delivery order is
        // determined by admission, never by sorting the source's timestamps.
        for (frame, time) in [(later, 2), (early, 1), (old, 30)] {
            engine.submit(makeBuffer(), admission: frame, effects: nil, transfer: nil, timeNs: Int64(time),
                isCurrent: { true }) { result in
                if let time = result.timeNs { delivered.record(time) }
            }
        }
        delivered.queue.resume()
        #expect(await delivered.take() == [2])
    }

    @Test func resetDuringPresentationRetiresOnlyTheOldScopeBundle() async throws {
        let deliveries = FrameRecorder<String>()
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: deliveries.queue)
        var policy = MonitorAssistPolicy()
        policy.histogram = true
        let buffer = try Self.buffer()
        var observed: [String] = []
        for time in 1...2 {
            engine.submit(buffer, effects: policy, timeNs: Int64(time)) { result in
                if result.shouldPresent {
                    deliveries.record("picture \(time)")
                    if time == 1 { engine.reset() }
                } else if result.bundle != nil {
                    deliveries.record("scopes \(time)")
                }
            }
            observed += await deliveries.take()
        }
        #expect(observed == ["picture 1", "picture 2", "scopes 2"])
    }

    @Test func reattachingTheSameTapCannotReviveAQueuedPicture() async {
        let presentations = FrameRecorder<Int64>()
        let clean = FrameRecorder<MonitorCleanFrame>()
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: presentations.queue)
        let tap = MonitorCleanPictureTap(maxWidth: 1920, queue: clean.queue, deliver: clean.record)
        engine.setCleanPictureTap(tap)

        clean.queue.suspend()
        engine.submit(makeBuffer(), timeNs: 7) { result in
            if result.shouldPresent, let time = result.timeNs { presentations.record(time) }
        }
        // The assist worker has forwarded the picture, but its render cannot start yet.
        let presented = await presentations.take()
        engine.setCleanPictureTap(nil)
        engine.setCleanPictureTap(tap)
        clean.queue.resume()
        #expect(presented == [7])
        #expect(await clean.take().isEmpty)
    }

    @Test func submittedFramesArriveWithTheirTime() async throws {
        let output = CleanOutput()
        output.tap.submit(try Self.buffer(), effects: Self.withAssists(MonitorImageEffects()), timeNs: 42)
        let frame = try await output.frame()
        #expect(frame.timeNs == 42)
        #expect(CVPixelBufferGetWidth(frame.pixelBuffer) == Self.width)
    }

    @Test func theEngineKeepsFullSizeSourceAndCleanPixelsWhileRenderingSmallerAssists() async throws {
        let results = FrameRecorder<MonitorAssistEngine.Result>()
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: results.queue)
        let output = CleanOutput()
        var policy = MonitorAssistPolicy()
        policy.image.peaking = true
        engine.setCleanPictureTap(output.tap)
        let original = makeBuffer(width: 1920, height: 1080)
        engine.submit(original, effects: policy, transfer: .rec709, timeNs: 7, completion: results.record)
        let result = try #require(await results.take().first, "Assist work finished without a picture")
        #expect(result.source === original)
        #expect(result.output.extent.width == CGFloat(FeedPresentPolicy.maxWorkingWidth))
        let clean = try await output.frame()
        #expect(clean.timeNs == 7)
        #expect(CVPixelBufferGetWidth(clean.pixelBuffer) == 1920)
    }
}
#endif
