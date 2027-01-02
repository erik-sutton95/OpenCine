#if canImport(CoreImage) && canImport(CoreVideo) && canImport(Metal)
import CoreGraphics
import CoreVideo
import Foundation
import VideoToolbox
import OpenCineMedia
import Testing
import os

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

    @Test func assistsNeverReachTheCleanPicture() throws {
        let tap = MonitorCleanPictureTap { _ in }
        let source = try Self.buffer()
        for base in [MonitorImageEffects(), Self.inverting()] {
            let clean = try #require(tap.render(source, effects: base))
            let assisted = try #require(tap.render(source, effects: Self.withAssists(base)))
            #expect(Self.bytes(assisted) == Self.bytes(clean))
        }
    }

    @Test func theLUTReachesTheCleanPicture() throws {
        let tap = MonitorCleanPictureTap { _ in }
        let source = try Self.buffer()
        let plain = try #require(tap.render(source, effects: MonitorImageEffects()))
        let graded = try #require(tap.render(source, effects: Self.inverting()))
        #expect(CVPixelBufferGetWidth(graded) == Self.width && CVPixelBufferGetHeight(graded) == Self.height)
        let red = Self.pixel(plain, x: 10, y: 45)
        #expect(red.r > 200 && red.g < 40 && red.b < 40)
        let inverted = Self.pixel(graded, x: 10, y: 45)
        #expect(inverted.r < 60 && inverted.g > 200 && inverted.b > 200)
    }

    /// A source that decodes to still images (a JPEG live view, a capture card's frames once drawn)
    /// gets the same clean look as a decoded buffer.
    @Test func aStillImageSourceGetsTheSameLook() throws {
        let tap = MonitorCleanPictureTap { _ in }
        let source = try Self.buffer()
        var cgImage: CGImage?
        VTCreateCGImageFromCVPixelBuffer(source, options: nil, imageOut: &cgImage)
        let still = try #require(cgImage)
        let graded = try #require(tap.render(still, effects: Self.withAssists(Self.inverting())))
        #expect(CVPixelBufferGetWidth(graded) == Self.width && CVPixelBufferGetHeight(graded) == Self.height)
        let inverted = Self.pixel(graded, x: 10, y: 45)
        #expect(inverted.r < 60 && inverted.g > 200 && inverted.b > 200)
    }

    @Test func wideSourcesAreCapped() throws {
        let tap = MonitorCleanPictureTap(maxWidth: 80) { _ in }
        let out = try #require(tap.render(try Self.buffer(), effects: MonitorImageEffects()))
        #expect(CVPixelBufferGetWidth(out) == 80 && CVPixelBufferGetHeight(out) == 44)  // even sizes for the encoder
    }

    /// A 1080p source keeps its full width with a LUT on: the monitor's narrower working width is
    /// for the screen, not for the outgoing picture.
    @Test func aFullHDSourceKeepsItsWidthWithALUT() throws {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 1920, 1080, kCVPixelFormatType_32BGRA, nil, &created)
        let source = try #require(created)
        let tap = MonitorCleanPictureTap { _ in }
        let graded = try #require(tap.render(source, effects: Self.inverting()))
        #expect(CVPixelBufferGetWidth(graded) == 1920 && CVPixelBufferGetHeight(graded) == 1080)
    }

    @Test func stalledDeliveryKeepsOnlyTheNewestWaitingFrame() async {
        let queue = LatestFrameMailbox(queue: DispatchQueue(label: "opencine.test.clean-picture"))
        let frames = AsyncStream<Int>.makeStream()
        let resume = DispatchSemaphore(value: 0)
        let deliver: @Sendable (Int) -> Void = { frame in
            frames.continuation.yield(frame)
            if frame == 1 { resume.wait() }
        }
        var iterator = frames.stream.makeAsyncIterator()
        queue.enqueue(queue.reserve()) { deliver(1) }
        #expect(await iterator.next() == 1)
        for t in 2...5 { queue.enqueue(queue.reserve()) { deliver(t) } }
        resume.signal()
        #expect(await iterator.next() == 5)
    }

    @Test func stalledAssistWorkerRetainsOnlyTheNewestWaitingSource() throws {
        let queue = DispatchQueue(label: "opencine.test.assist-overload")
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: queue)
        let replaced = try Self.buffer()
        let latest = makeBuffer(width: 1920, height: 1080)
        let held = CFGetRetainCount(replaced)
        let delivered = OSAllocatedUnfairLock(initialState: [MonitorTransfer]())
        queue.suspend()
        engine.submit(replaced) { _ in Issue.record("Superseded picture delivered") }
        engine.updatePolicy(effects: .init(), transfer: .log3G10)
        engine.submit(latest) { result in
            #expect(CVPixelBufferGetWidth(result.source) == 1920)
            delivered.withLock { $0.append(result.transfer) }
        }
        #expect(CFGetRetainCount(replaced) == held)
        queue.resume()
        queue.sync {}
        #expect(delivered.withLock { $0 } == [.log3G10])
    }

    @Test func retiredOrReorderedDecodeCannotDisplaceANewerPicture() {
        let queue = DispatchQueue(label: "opencine.test.assist-reorder")
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: queue)
        let delivered = OSAllocatedUnfairLock(initialState: [Int64]())
        let old = engine.reserveFrame()
        queue.suspend()
        engine.submit(makeBuffer(), timeNs: 10) { _ in Issue.record("Reset leaked a waiting frame") }
        engine.reset()
        let early = engine.reserveFrame()
        let later = engine.reserveFrame()
        // The lower timestamp belongs to the new source. Delivery order is
        // determined by admission, never by sorting the source's timestamps.
        for (frame, time) in [(later, 2), (early, 1), (old, 30)] {
            engine.submit(makeBuffer(), admission: frame, effects: nil, transfer: nil, timeNs: Int64(time),
                isCurrent: { true }) { result in
                if let time = result.timeNs { delivered.withLock { $0.append(time) } }
            }
        }
        queue.resume()
        queue.sync {}
        #expect(delivered.withLock { $0 } == [2])
    }

    @Test func resetDuringPresentationRetiresOnlyTheOldScopeBundle() throws {
        let queue = DispatchQueue(label: "opencine.test.assist-reset")
        let engine = MonitorAssistEngine(scopeNow: { 100 }, queue: queue)
        var policy = MonitorAssistPolicy()
        policy.histogram = true
        let deliveries = OSAllocatedUnfairLock(initialState: [String]())
        let buffer = try Self.buffer()
        for time in 1...2 {
            engine.submit(buffer, effects: policy, timeNs: Int64(time)) { result in
                if result.shouldPresent {
                    deliveries.withLock { $0.append("picture \(time)") }
                    if time == 1 { engine.reset() }
                } else if result.bundle != nil {
                    deliveries.withLock { $0.append("scopes \(time)") }
                }
            }
            queue.sync {}
        }
        #expect(deliveries.withLock { $0 } == ["picture 1", "picture 2", "scopes 2"])
    }

    @Test func submittedFramesArriveWithTheirTime() async throws {
        let frames = AsyncStream<MonitorCleanFrame>.makeStream()
        let tap = MonitorCleanPictureTap { frames.continuation.yield($0) }
        tap.submit(try Self.buffer(), effects: Self.withAssists(MonitorImageEffects()), timeNs: 42)
        var iterator = frames.stream.makeAsyncIterator()
        let frame = try #require(await iterator.next())
        #expect(frame.timeNs == 42)
        #expect(CVPixelBufferGetWidth(frame.pixelBuffer) == Self.width)
    }

    @Test func theEngineKeepsFullSizeSourceAndCleanPixelsWhileRenderingSmallerAssists() async throws {
        let engine = MonitorAssistEngine()
        let frames = AsyncStream<MonitorCleanFrame>.makeStream()
        let tap = MonitorCleanPictureTap { frames.continuation.yield($0) }
        let results = AsyncStream<MonitorAssistEngine.Result>.makeStream()
        var policy = MonitorAssistPolicy()
        policy.image.peaking = true
        engine.setCleanPictureTap(tap)
        let original = makeBuffer(width: 1920, height: 1080)
        engine.submit(original, effects: policy, transfer: .rec709, timeNs: 7) { results.continuation.yield($0) }
        var iterator = frames.stream.makeAsyncIterator()
        let clean = try #require(await iterator.next())
        #expect(clean.timeNs == 7)
        #expect(CVPixelBufferGetWidth(clean.pixelBuffer) == 1920)
        var resultIterator = results.stream.makeAsyncIterator()
        let result = try #require(await resultIterator.next())
        #expect(result.source === original)
        #expect(result.output.extent.width == CGFloat(FeedPresentPolicy.maxWorkingWidth))
    }
}
#endif
