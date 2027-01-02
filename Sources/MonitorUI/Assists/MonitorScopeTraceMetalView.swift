#if os(iOS)
import MetalKit
import MetalPerformanceShaders
import OpenCineMedia
import MonitorPresentation
import SwiftUI
import UIKit
import os

/// GPU rasterizer for WAVE / PARADE. Push model:
/// `isPaused + enableSetNeedsDisplay`; a new bundle calls `setNeedsDisplay`.
public enum MonitorScopeTraceMetal {
    public enum Mode: Equatable, Sendable {
        case waveform(MonitorWaveformMode)
        case parade(MonitorParadeMode)
    }

    public struct Vertex {
        public var position: SIMD2<Float>
        public var size: Float
        public var color: SIMD4<Float>
        public init(position: SIMD2<Float>, size: Float, color: SIMD4<Float>) {
            self.position = position; self.size = size; self.color = color
        }
    }

    public static let isAvailable: Bool = MonitorScopeTraceRenderer.sharedPipeline != nil
    public static let trailDecay: Double = 0.35

    /// UIKit-y `clip` → Metal scissor (drawable pixels, origin bottom-left).
    public static func scissor(
        clip: CGRect, bounds: CGSize, drawable: CGSize
    ) -> MTLScissorRect? {
        guard bounds.width > 1, bounds.height > 1, drawable.width > 1, drawable.height > 1,
            clip.width > 0, clip.height > 0
        else { return nil }
        let sx = drawable.width / bounds.width
        let sy = drawable.height / bounds.height
        let x = max(0, Int(floor(clip.minX * sx)))
        let maxX = min(Int(drawable.width), Int(ceil(clip.maxX * sx)))
        let metalY = max(0, Int(floor(drawable.height - clip.maxY * sy)))
        let metalMaxY = min(Int(drawable.height), Int(ceil(drawable.height - clip.minY * sy)))
        let width = maxX - x
        let height = metalMaxY - metalY
        guard width > 0, height > 0 else { return nil }
        return MTLScissorRect(x: x, y: metalY, width: width, height: height)
    }

    /// Worst-case vertex count for `points` in `mode` (luma: ghost + core +
    /// hot every 4th sample; rgb / parade RGB: one per channel; YRGB: four).
    public static func maxVertexCount(points: Int, mode: Mode) -> Int {
        switch mode {
        case .waveform(.luma): 2 * points + (points + 3) / 4
        case .waveform(.rgb): 3 * points
        case .parade(let paradeMode): paradeMode.laneCount * points
        }
    }

    /// Rasterize one point set straight into a mapped vertex buffer (DESIGN
    /// §2.4 - no intermediate array). Both modes use the source's IRE table.
    /// Returns the index one past the last vertex written; writes never pass `out.count` (size
    /// it with ``maxVertexCount(points:mode:)``).
    public static func fillVertices(
        _ out: UnsafeMutableBufferPointer<Vertex>, from start: Int,
        points: [ScopePoint], mode: Mode, rect: CGRect, opacity: Double,
        levelTable: [Float]
    ) -> Int {
        guard !points.isEmpty, opacity > 0, levelTable.count >= 256 else { return start }
        var index = start

        func append(_ vertex: Vertex) {
            guard index < out.count else { return }
            out[index] = vertex
            index += 1
        }

        func paradeY(_ byte: UInt8) -> Float {
            MonitorWaveformAxis.vertexPositionY(
                ire: Double(levelTable[Int(byte)]), pointSize: 1, rect: rect)
        }

        func waveY(_ byte: UInt8, size: Float) -> Float {
            MonitorWaveformAxis.vertexPositionY(
                ire: Double(levelTable[Int(byte)]), pointSize: size, rect: rect)
        }

        switch mode {
        case .waveform(let waveformMode):
            switch waveformMode {
            case .luma:
                let ghost = MonitorScopePalette.lumaGhost.premultiplied(opacity: opacity)
                let core = MonitorScopePalette.luma.premultiplied(opacity: opacity)
                let hot = MonitorScopePalette.lumaHot.premultiplied(opacity: opacity)
                for (offset, point) in points.enumerated() {
                    let x = Float(rect.minX + CGFloat(point.xRatio) * rect.width)
                    append(
                        Vertex(
                            position: SIMD2(x, waveY(point.luma, size: 2)), size: 2, color: ghost))
                    append(
                        Vertex(
                            position: SIMD2(x, waveY(point.luma, size: 1)), size: 1, color: core))
                    if offset % 4 == 0 {
                        append(
                            Vertex(
                                position: SIMD2(x, waveY(point.luma, size: 1)), size: 1, color: hot)
                        )
                    }
                }
            case .rgb:
                let channels: [(SIMD4<Float>, (ScopePoint) -> UInt8)] = [
                    (MonitorScopePalette.overlayRed.premultiplied(opacity: opacity), { $0.red }),
                    (MonitorScopePalette.overlayGreen.premultiplied(opacity: opacity), { $0.green }),
                    (MonitorScopePalette.overlayBlue.premultiplied(opacity: opacity), { $0.blue }),
                ]
                for point in points {
                    let x = Float(rect.minX + CGFloat(point.xRatio) * rect.width)
                    for channel in channels {
                        append(
                            Vertex(
                                position: SIMD2(x, waveY(channel.1(point), size: 1)),
                                size: 1, color: channel.0))
                    }
                }
            }
        case .parade(let paradeMode):
            // YRGB prepends luma. Y rides the same WAVE IRE axis (0 / paper gray / 100).
            let lumaLane: [(SIMD4<Float>, (ScopePoint) -> UInt8)] =
                paradeMode == .yrgb
                ? [(MonitorScopePalette.luma.premultiplied(opacity: opacity), { $0.luma })] : []
            let lanes: [(SIMD4<Float>, (ScopePoint) -> UInt8)] =
                lumaLane + [
                    (MonitorScopePalette.paradeRed.premultiplied(opacity: opacity), { $0.red }),
                    (MonitorScopePalette.paradeGreen.premultiplied(opacity: opacity), { $0.green }),
                    (MonitorScopePalette.paradeBlue.premultiplied(opacity: opacity), { $0.blue }),
                ]
            for (offset, lane) in lanes.enumerated() {
                for point in points {
                    let x = Float(
                        MonitorScopeGeometry.laneX(
                            xRatio: point.xRatio, lane: offset, mode: paradeMode, plot: rect))
                    append(
                        Vertex(
                            position: SIMD2(x, paradeY(lane.1(point))),
                            size: 1, color: lane.0))
                }
            }
        }
        return index
    }
}

extension MonitorScopePalette.TraceColor {
    func premultiplied(opacity: Double) -> SIMD4<Float> {
        let scale = Float(alpha * opacity)
        return SIMD4(
            Float(red / 255) * scale, Float(green / 255) * scale,
            Float(blue / 255) * scale, scale)
    }
}

/// Snapshot returned after the app applies its display policy to this native view.
/// Renderers retain their own snapshot; drawing never reads a process-wide switch.
public struct MonitorScopeDisplayOptions: Equatable, Sendable {
    public var hdr: Bool
    public var gain: Float
    public init(hdr: Bool = false, gain: Float = 1) {
        self.hdr = hdr; self.gain = gain
    }
    public static let sdr = Self()
}

/// SwiftUI face of the WAVE / PARADE rasterizer. WAVE passes `layoutSize` so
/// vertices share the Canvas guide coordinate space.
public struct MonitorScopeTraceMetalView: UIViewRepresentable {
    let samples: ScopeSamples
    var trail: ScopeSamples = .empty
    let mode: MonitorScopeTraceMetal.Mode
    /// Code placement: the bundle's transfer on its live-tap ceiling, or a source's own table.
    let axis: ScopeLevelAxis
    var revision: UInt64 = 0
    /// Operator brightness scales the premultiplied trace colour.
    var opacity: Double = 1
    /// WAVE chrome size. Vertices and the shader `bounds` must share this
    /// space - `view.bounds` during `updateUIView` often lags the Canvas size
    /// and floats a crushed floor above the drawn 0 line.
    var layoutSize: CGSize = .zero

    private let configureDisplay: @MainActor (MTKView) -> MonitorScopeDisplayOptions
    public init(samples: ScopeSamples, trail: ScopeSamples = .empty, mode: MonitorScopeTraceMetal.Mode,
        transfer: MonitorTransfer = .rec709, clipByte: Int, revision: UInt64 = 0,
        opacity: Double = 1, layoutSize: CGSize = .zero,
        configureDisplay: @escaping @MainActor (MTKView) -> MonitorScopeDisplayOptions = { _ in .sdr }) {
        self.init(samples: samples, trail: trail, mode: mode,
            axis: ScopeLevelAxis(transfer: transfer, clipByte: clipByte), revision: revision,
            opacity: opacity, layoutSize: layoutSize, configureDisplay: configureDisplay)
    }

    public init(samples: ScopeSamples, trail: ScopeSamples = .empty, mode: MonitorScopeTraceMetal.Mode,
        axis: ScopeLevelAxis, revision: UInt64 = 0, opacity: Double = 1, layoutSize: CGSize = .zero,
        configureDisplay: @escaping @MainActor (MTKView) -> MonitorScopeDisplayOptions = { _ in .sdr }) {
        self.samples = samples; self.trail = trail; self.mode = mode; self.axis = axis
        self.revision = revision; self.opacity = opacity
        self.layoutSize = layoutSize; self.configureDisplay = configureDisplay
    }

    public func makeCoordinator() -> MonitorScopeTraceRenderer { MonitorScopeTraceRenderer() }

    public func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.clipsToBounds = true
        view.layer.masksToBounds = true
        push(into: context.coordinator, view: view)
        return view
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        push(into: context.coordinator, view: uiView)
    }

    private func push(into renderer: MonitorScopeTraceRenderer, view: MTKView) {
        renderer.setDisplay(configureDisplay(view), view: view)
        let explicit = layoutSize.width > 1 && layoutSize.height > 1
        renderer.update(
            samples: samples, trail: trail, mode: mode, axis: axis,
            revision: revision, opacity: opacity,
            bounds: explicit ? layoutSize : view.bounds.size,
            lockLayout: explicit, view: view)
    }
}

@MainActor
public final class MonitorScopeTraceRenderer: NSObject, MTKViewDelegate {
    private var display = MonitorScopeDisplayOptions.sdr
    func setDisplay(_ next: MonitorScopeDisplayOptions, view: MTKView) {
        guard next != display else { return }
        display = next
        view.setNeedsDisplay()
    }
    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?

    private struct BuildInputs: Equatable {
        var revision: UInt64 = 0
        var mode: MonitorScopeTraceMetal.Mode = .waveform(.rgb)
        /// Every vertex depends on the level table.
        var axis = ScopeLevelAxis(transfer: .rec709, clipByte: 255)
        var bounds: CGSize = .zero
        var pointCount = 0
        var opacity: Double = 1

        /// Same vertex placement and colour for the same points.
        func sameProduct(_ other: Self) -> Bool {
            mode == other.mode && axis == other.axis && bounds == other.bounds
                && opacity == other.opacity
        }
    }

    /// Upload is finished before publication. The lease keeps the range immutable.
    private struct DrawRange: @unchecked Sendable {
        let lease: MonitorScopeSlots.Lease
        let buffer: MTLBuffer
        let start: Int
        let count: Int
    }

    private struct LastProduct: Sendable {
        let points: [ScopePoint]
        let inputs: BuildInputs
        let table: [Float]
        let range: DrawRange
    }

    /// Build-queue confined. Only a granted lease permits a write.
    private final class VertexPool: @unchecked Sendable {
        private var buffers: [Int: MTLBuffer] = [:]

        func buffer(for lease: MonitorScopeSlots.Lease, device: MTLDevice, byteCount: Int) -> MTLBuffer? {
            if let buffer = buffers[lease.index], buffer.length >= byteCount { return buffer }
            let buffer = device.makeBuffer(length: max(byteCount, 64 * 1024), options: .storageModeShared)
            buffers[lease.index] = buffer
            return buffer
        }
    }

    private var inputs = BuildInputs()
    private var samples = ScopeSamples.empty
    private var trail = ScopeSamples.empty
    private var layoutLocked = false
    /// Latest-wins: a queued build that a newer request superseded returns
    /// before any CPU vertex work.
    private let buildGeneration = OSAllocatedUnfairLock(initialState: 0)
    private let buildQueue = DispatchQueue(label: "opv.scope-trace-vertices", qos: .userInitiated)
    private let vertices = VertexPool()
    private let slots = MonitorScopeSlots()
    /// Latest finished build. Main-thread; `draw(in:)` binds and draws only.
    private var published: LastProduct?
    private var publishedTrail: DrawRange?
    private var publishedBounds = CGSize.zero

    override init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        pipeline = Self.sharedPipeline
        super.init()
    }

    private func activePipeline(for view: MTKView) -> MTLRenderPipelineState? {
        if display.hdr, view.colorPixelFormat == .rgba16Float {
            return Self.hdrPipeline ?? pipeline
        }
        return pipeline
    }

    func update(
        samples: ScopeSamples, trail: ScopeSamples, mode: MonitorScopeTraceMetal.Mode,
        axis: ScopeLevelAxis, revision: UInt64, opacity: Double = 1,
        bounds: CGSize, lockLayout: Bool = false, view: MTKView
    ) {
        layoutLocked = lockLayout
        let settled = bounds.width > 1 ? bounds : view.bounds.size
        let next = BuildInputs(
            revision: revision, mode: mode, axis: axis, bounds: settled,
            pointCount: samples.points.count + trail.points.count, opacity: opacity)
        // Identical bundles (same revision) never rebuild.
        guard next != inputs else { return }
        inputs = next
        self.samples = samples
        self.trail = trail
        scheduleBuild(view: view)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if layoutLocked {
            view.setNeedsDisplay()
            return
        }
        let bounds = view.bounds.size
        if bounds.width > 1 { inputs.bounds = bounds }
        scheduleBuild(view: view)
    }

    private func scheduleBuild(view: MTKView) {
        if !layoutLocked, view.bounds.width > 1 { inputs.bounds = view.bounds.size }
        guard let device else { return }
        let latest = buildGeneration
        let generation = latest.withLock {
            $0 += 1
            return $0
        }
        let inputs = inputs
        let samples = samples
        let trail = trail
        let last = published
        let vertices = vertices
        let worker = buildQueue
        slots.request(1) { [weak self, weak view] leases in
            worker.async { [weak self, weak view] in
                guard latest.withLock({ $0 }) == generation else { return }
                let built = Self.build(inputs, samples: samples, trail: trail, last: last,
                    pool: vertices, lease: leases[0], device: device)
                DispatchQueue.main.async {
                    guard let self, latest.withLock({ $0 }) == generation else { return }
                    self.published = built?.current
                    self.publishedTrail = built?.trail
                    self.publishedBounds = inputs.bounds
                    view?.setNeedsDisplay()
                }
            }
        }
    }

    nonisolated private static func plotRect(
        mode: MonitorScopeTraceMetal.Mode, bounds: CGSize
    ) -> CGRect {
        switch mode {
        case .waveform, .parade:
            // `bounds` is already the plot size - do not apply title/chrome again.
            CGRect(origin: .zero, size: bounds)
        }
    }

    nonisolated private static func build(
        _ inputs: BuildInputs, samples: ScopeSamples, trail: ScopeSamples, last: LastProduct?,
        pool: VertexPool, lease: MonitorScopeSlots.Lease, device: MTLDevice
    ) -> (current: LastProduct, trail: DrawRange?)? {
        let bounds = inputs.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let table = inputs.axis.table
        // Array == short-circuits on shared storage: the trail is usually the
        // exact array the previous build drew as current.
        let reused = last.flatMap { last in
            !samples.points.isEmpty && last.inputs.sameProduct(inputs) && last.table == table
                && last.points == trail.points ? last.range : nil
        }
        let trailPoints = reused == nil ? trail.points : []
        let capacity = MonitorScopeTraceMetal.maxVertexCount(
            points: samples.points.count + trailPoints.count, mode: inputs.mode)
        guard capacity > 0,
            let buffer = pool.buffer(
                for: lease, device: device,
                byteCount: capacity * MemoryLayout<MonitorScopeTraceMetal.Vertex>.stride)
        else { return nil }
        let rect = plotRect(mode: inputs.mode, bounds: bounds)
        let out = UnsafeMutableBufferPointer(
            start: buffer.contents().bindMemory(
                to: MonitorScopeTraceMetal.Vertex.self, capacity: capacity),
            count: capacity)
        // Trail vertices keep full opacity; `draw(in:)` applies the decay.
        let trailEnd = MonitorScopeTraceMetal.fillVertices(
            out, from: 0, points: trailPoints, mode: inputs.mode, rect: rect,
            opacity: inputs.opacity, levelTable: table)
        let count = MonitorScopeTraceMetal.fillVertices(
            out, from: trailEnd, points: samples.points, mode: inputs.mode, rect: rect,
            opacity: inputs.opacity, levelTable: table)
        let current = DrawRange(lease: lease, buffer: buffer, start: trailEnd, count: count - trailEnd)
        let product = LastProduct(
            points: samples.points, inputs: inputs, table: table, range: current)
        let trailRange =
            reused ?? (trailEnd > 0 ? DrawRange(lease: lease, buffer: buffer, start: 0, count: trailEnd) : nil)
        return (product, trailRange)
    }

    public func draw(in view: MTKView) {
        guard let pipeline = activePipeline(for: view), let queue,
            let descriptor = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable,
            let command = queue.makeCommandBuffer()
        else { return }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        if let published = published?.range {
            encoder.setRenderPipelineState(pipeline)
            let layout = publishedBounds.width > 1 ? publishedBounds : view.bounds.size
            var viewSize = SIMD2<Float>(
                Float(view.drawableSize.width), Float(view.drawableSize.height))
            encoder.setVertexBytes(&viewSize, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            var bounds = SIMD2<Float>(
                Float(max(layout.width, 1)), Float(max(layout.height, 1)))
            encoder.setVertexBytes(&bounds, length: MemoryLayout<SIMD2<Float>>.size, index: 2)
            if let scissor = MonitorScopeTraceMetal.scissor(
                clip: MonitorScopeGeometry.traceClipRect(Self.plotRect(mode: inputs.mode, bounds: layout)),
                bounds: layout,
                drawable: view.drawableSize)
            {
                encoder.setScissorRect(scissor)
            }
            // (present gain, opacity): opacity scales premultiplied rgb and alpha.
            func draw(_ range: DrawRange, opacity: Float) {
                guard range.count > 0 else { return }
                var gain = SIMD2<Float>(display.gain, opacity)
                encoder.setVertexBuffer(range.buffer, offset: 0, index: 0)
                encoder.setFragmentBytes(&gain, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
                encoder.drawPrimitives(
                    type: .point, vertexStart: range.start, vertexCount: range.count)
            }
            if let publishedTrail {
                draw(publishedTrail, opacity: Float(MonitorScopeTraceMetal.trailDecay))
            }
            draw(published, opacity: 1)
            let leases = (published.lease, publishedTrail?.lease)
            command.addCompletedHandler { _ in withExtendedLifetime(leases) {} }
        }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }

    nonisolated static let sharedPipeline: MTLRenderPipelineState? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            struct TraceVertex { float2 position; float size; float4 color; };
            struct VOut { float4 position [[position]]; float size [[point_size]]; float4 color; };
            vertex VOut trace_v(uint vid [[vertex_id]],
                                const device TraceVertex *vertices [[buffer(0)]],
                                constant float2 &viewSize [[buffer(1)]],
                                constant float2 &bounds [[buffer(2)]]) {
                TraceVertex v = vertices[vid];
                float2 center = v.position + v.size * 0.5;
                float2 scale = viewSize / max(bounds, float2(1.0, 1.0));
                VOut o;
                o.position = float4(
                    center.x / bounds.x * 2.0 - 1.0,
                    1.0 - center.y / bounds.y * 2.0, 0.0, 1.0);
                o.size = v.size * min(scale.x, scale.y);
                o.color = v.color;
                return o;
            }
            fragment float4 trace_f(VOut in [[stage_in]], constant float2 &gain [[buffer(0)]]) {
                return float4(in.color.rgb * (gain.x * gain.y), in.color.a * gain.y);
            }
            """
        return makePipeline(device: device, source: source, pixelFormat: .bgra8Unorm)
    }()

    nonisolated static let hdrPipeline: MTLRenderPipelineState? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            struct TraceVertex { float2 position; float size; float4 color; };
            struct VOut { float4 position [[position]]; float size [[point_size]]; float4 color; };
            vertex VOut trace_v(uint vid [[vertex_id]],
                                const device TraceVertex *vertices [[buffer(0)]],
                                constant float2 &viewSize [[buffer(1)]],
                                constant float2 &bounds [[buffer(2)]]) {
                TraceVertex v = vertices[vid];
                float2 center = v.position + v.size * 0.5;
                float2 scale = viewSize / max(bounds, float2(1.0, 1.0));
                VOut o;
                o.position = float4(
                    center.x / bounds.x * 2.0 - 1.0,
                    1.0 - center.y / bounds.y * 2.0, 0.0, 1.0);
                o.size = v.size * min(scale.x, scale.y);
                o.color = v.color;
                return o;
            }
            fragment float4 trace_f(VOut in [[stage_in]], constant float2 &gain [[buffer(0)]]) {
                return float4(in.color.rgb * (gain.x * gain.y), in.color.a * gain.y);
            }
            """
        return makePipeline(device: device, source: source, pixelFormat: .rgba16Float)
    }()

    nonisolated private static func makePipeline(
        device: MTLDevice, source: String, pixelFormat: MTLPixelFormat
    ) -> MTLRenderPipelineState? {
        guard let library = try? device.makeLibrary(source: source, options: nil),
            let vertexFunction = library.makeFunction(name: "trace_v"),
            let fragmentFunction = library.makeFunction(name: "trace_f")
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = pixelFormat
        attachment?.isBlendingEnabled = true
        attachment?.rgbBlendOperation = .add
        attachment?.alphaBlendOperation = .add
        attachment?.sourceRGBBlendFactor = .one
        attachment?.destinationRGBBlendFactor = .one
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationAlphaBlendFactor = .one
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// One texture per leased density slot. Its blur uses the same slot number in a
/// separate pool. CPU uploads and blur commands therefore share a single lifetime.
private final class MonitorScopeTexturePool: @unchecked Sendable {
    private var textures: [Int: MTLTexture] = [:]

    func texture(
        for lease: MonitorScopeSlots.Lease, device: MTLDevice,
        width: Int, height: Int, pixelFormat: MTLPixelFormat
    ) -> MTLTexture? {
        if let texture = textures[lease.index], texture.width == width,
            texture.height == height, texture.pixelFormat == pixelFormat { return texture }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        let texture = device.makeTexture(descriptor: descriptor)
        textures[lease.index] = texture
        return texture
    }
}

public struct MonitorVectorscopeMetalView: UIViewRepresentable {
    let points: [ScopePoint]
    var trailPoints: [ScopePoint] = []
    var zoom: MonitorVectorscopeZoom = .x1
    var brightness: Int = 100
    var revision: UInt64 = 0

    private let configureDisplay: @MainActor (MTKView) -> MonitorScopeDisplayOptions
    public init(points: [ScopePoint], trailPoints: [ScopePoint] = [], zoom: MonitorVectorscopeZoom = .x1,
        brightness: Int = 100, revision: UInt64 = 0,
        configureDisplay: @escaping @MainActor (MTKView) -> MonitorScopeDisplayOptions = { _ in .sdr }) {
        self.points = points; self.trailPoints = trailPoints; self.zoom = zoom
        self.brightness = brightness; self.revision = revision; self.configureDisplay = configureDisplay
    }

    public func makeCoordinator() -> MonitorVectorscopeMetalRenderer { MonitorVectorscopeMetalRenderer() }

    public func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: context.coordinator.device)
        view.delegate = context.coordinator
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.framebufferOnly = false
        push(into: context.coordinator, view: view)
        return view
    }

    public func updateUIView(_ uiView: MTKView, context: Context) {
        push(into: context.coordinator, view: uiView)
    }

    private func push(into renderer: MonitorVectorscopeMetalRenderer, view: MTKView) {
        renderer.setDisplay(configureDisplay(view), view: view)
        renderer.update(
            points: points, trailPoints: trailPoints, zoom: zoom, brightness: brightness,
            revision: revision, view: view)
    }
}

@MainActor
public final class MonitorVectorscopeMetalRenderer: NSObject, MTKViewDelegate {
    private var display = MonitorScopeDisplayOptions.sdr
    func setDisplay(_ next: MonitorScopeDisplayOptions, view: MTKView) {
        guard next != display else { return }
        display = next
        view.setNeedsDisplay()
    }
    let device: MTLDevice?
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?

    private struct BuildInputs: Equatable {
        var revision: UInt64 = 0
        var zoom: MonitorVectorscopeZoom = .x1
        var brightness: Int = 100
        var pointCount = 0
    }

    private var inputs = BuildInputs()
    /// Latest-wins: a superseded queued build returns before CPU binning.
    private let buildGeneration = OSAllocatedUnfairLock(initialState: 0)
    private let buildQueue = DispatchQueue(label: "opv.vectorscope-density", qos: .userInitiated)
    private let slots = MonitorScopeSlots()
    private let densityPool = MonitorScopeTexturePool()
    private let blurPool = MonitorScopeTexturePool()
    // The texture is immutable from upload until its final reader releases the lease.
    private struct Density: @unchecked Sendable {
        let lease: MonitorScopeSlots.Lease
        let texture: MTLTexture
    }
    // Only published densities may become a trail. A superseded build must release
    // both slots even if no subsequent build has been admitted yet.
    private struct LastDensity: Sendable {
        let points: [ScopePoint]
        let zoom: MonitorVectorscopeZoom
        let brightness: Int
        let density: Density
    }
    private var lastDensity: LastDensity?
    private var trailDensity: Density?
    private var blurredMain: MTLTexture?
    private var blurredTrail: MTLTexture?

    override init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
        pipeline = Self.quadPipeline
        super.init()
    }

    private func activePipeline(for view: MTKView) -> MTLRenderPipelineState? {
        if display.hdr, view.colorPixelFormat == .rgba16Float {
            return Self.hdrQuadPipeline ?? pipeline
        }
        return pipeline
    }

    func update(
        points: [ScopePoint], trailPoints: [ScopePoint],
        zoom: MonitorVectorscopeZoom, brightness: Int, revision: UInt64, view: MTKView
    ) {
        let next = BuildInputs(
            revision: revision, zoom: zoom, brightness: brightness,
            pointCount: points.count + trailPoints.count)
        guard next != inputs else { return }
        inputs = next
        let latest = buildGeneration
        let generation = latest.withLock {
            $0 += 1
            return $0
        }
        guard let device else { return }
        let zoom = next.zoom
        let brightness = next.brightness
        let pool = densityPool
        let last = lastDensity
        let worker = buildQueue
        slots.request(trailPoints.isEmpty ? 1 : 2) { [weak self, weak view] leases in
            worker.async { [weak self, weak view] in
                guard latest.withLock({ $0 }) == generation else { return }
                let reused = last.flatMap {
                    $0.zoom == zoom && $0.brightness == brightness && $0.points == trailPoints
                        ? $0.density : nil
                }
                let trail = reused ?? (trailPoints.isEmpty ? nil : Self.densityTexture(
                    device: device, points: trailPoints, zoom: zoom, brightness: brightness,
                    pool: pool, lease: leases[1]))
                let main = Self.densityTexture(
                    device: device, points: points, zoom: zoom, brightness: brightness,
                    pool: pool, lease: leases[0])
                DispatchQueue.main.async {
                    guard let self, latest.withLock({ $0 }) == generation else { return }
                    self.blurredTrail = reused == nil ? nil : self.blurredMain
                    self.lastDensity = main.map {
                        LastDensity(points: points, zoom: zoom, brightness: brightness, density: $0)
                    }
                    self.trailDensity = trail
                    self.blurredMain = nil
                    view?.setNeedsDisplay()
                }
            }
        }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.setNeedsDisplay()
    }

    public func draw(in view: MTKView) {
        guard let device, let queue, let pipeline = activePipeline(for: view),
            let descriptor = view.currentRenderPassDescriptor,
            let drawable = view.currentDrawable,
            let command = queue.makeCommandBuffer()
        else { return }
        let main = lastDensity?.density
        let nextMain = blurredMain ?? main.flatMap {
            Self.blurred($0, device: device, command: command, pool: blurPool)
        }
        let nextTrail = blurredTrail ?? trailDensity.flatMap {
            Self.blurred($0, device: device, command: command, pool: blurPool)
        }
        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        blurredMain = nextMain
        blurredTrail = nextTrail
        encoder.setRenderPipelineState(pipeline)
        let bounds = view.bounds.size
        let rect = MonitorScopeGeometry.vectorscopeSquare(in: bounds)
        var quad = SIMD4<Float>(
            Float(rect.minX / max(bounds.width, 1)), Float(rect.minY / max(bounds.height, 1)),
            Float(rect.width / max(bounds.width, 1)), Float(rect.height / max(bounds.height, 1)))
        encoder.setVertexBytes(&quad, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
        func drawQuad(_ texture: MTLTexture?, opacity: Float) {
            guard let texture else { return }
            var opacity = opacity
            encoder.setFragmentBytes(&opacity, length: MemoryLayout<Float>.size, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        let gain = display.gain
        drawQuad(blurredTrail, opacity: Float(MonitorScopeTraceMetal.trailDecay) * gain)
        drawQuad(blurredMain, opacity: gain)
        drawQuad(main?.texture, opacity: 0.35 * gain)
        let leases = (main?.lease, trailDensity?.lease)
        command.addCompletedHandler { _ in withExtendedLifetime(leases) {} }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }

    /// Upload the shared 128-bin raster into a pooled texture - the same
    /// ``OpenCineMedia.VectorscopeRaster`` pixels the Canvas fallback draws.
    nonisolated private static func densityTexture(
        device: MTLDevice, points: [ScopePoint],
        zoom: MonitorVectorscopeZoom, brightness: Int, pool: MonitorScopeTexturePool,
        lease: MonitorScopeSlots.Lease
    ) -> Density? {
        guard
            let pixels = OpenCineMedia.VectorscopeRaster.pixels(
                from: points, gain: zoom.gain,
                intensity: MonitorScopeGeometry.vectorscopeIntensity(brightness))
        else { return nil }
        let n = OpenCineMedia.VectorscopeRaster.bins
        guard
            let texture = pool.texture(
                for: lease, device: device, width: n, height: n, pixelFormat: .rgba8Unorm)
        else { return nil }
        pixels.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0,
                    withBytes: base, bytesPerRow: n * 4)
            }
        }
        return Density(lease: lease, texture: texture)
    }

    nonisolated private static func blurred(
        _ density: Density, device: MTLDevice, command: MTLCommandBuffer,
        pool: MonitorScopeTexturePool
    ) -> MTLTexture? {
        let texture = density.texture
        guard
            let output = pool.texture(
                for: density.lease, device: device, width: texture.width, height: texture.height,
                pixelFormat: texture.pixelFormat)
        else { return nil }
        let blur = MPSImageGaussianBlur(device: device, sigma: 1.1)
        blur.encode(commandBuffer: command, sourceTexture: texture, destinationTexture: output)
        return output
    }

    nonisolated static let quadPipeline: MTLRenderPipelineState? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            struct VOut { float4 position [[position]]; float2 uv; };
            vertex VOut vector_v(uint vid [[vertex_id]],
                                 constant float4 &quad [[buffer(0)]]) {
                float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
                float2 c = corners[vid];
                float2 pos01 = float2(quad.x + c.x * quad.z, quad.y + c.y * quad.w);
                VOut o;
                o.position = float4(pos01.x * 2.0 - 1.0, 1.0 - pos01.y * 2.0, 0.0, 1.0);
                o.uv = c;
                return o;
            }
            fragment float4 vector_f(VOut in [[stage_in]],
                                     texture2d<float> density [[texture(0)]],
                                     constant float &opacity [[buffer(0)]]) {
                constexpr sampler linearSampler(filter::linear, address::clamp_to_zero);
                return density.sample(linearSampler, in.uv) * opacity;
            }
            """
        return makeQuadPipeline(device: device, source: source, pixelFormat: .bgra8Unorm)
    }()

    nonisolated static let hdrQuadPipeline: MTLRenderPipelineState? = {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        let source = """
            #include <metal_stdlib>
            using namespace metal;
            struct VOut { float4 position [[position]]; float2 uv; };
            vertex VOut vector_v(uint vid [[vertex_id]],
                                 constant float4 &quad [[buffer(0)]]) {
                float2 corners[4] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
                float2 c = corners[vid];
                float2 pos01 = float2(quad.x + c.x * quad.z, quad.y + c.y * quad.w);
                VOut o;
                o.position = float4(pos01.x * 2.0 - 1.0, 1.0 - pos01.y * 2.0, 0.0, 1.0);
                o.uv = c;
                return o;
            }
            fragment float4 vector_f(VOut in [[stage_in]],
                                     texture2d<float> density [[texture(0)]],
                                     constant float &opacity [[buffer(0)]]) {
                constexpr sampler linearSampler(filter::linear, address::clamp_to_zero);
                return density.sample(linearSampler, in.uv) * opacity;
            }
            """
        return makeQuadPipeline(device: device, source: source, pixelFormat: .rgba16Float)
    }()

    nonisolated private static func makeQuadPipeline(
        device: MTLDevice, source: String, pixelFormat: MTLPixelFormat
    ) -> MTLRenderPipelineState? {
        guard let library = try? device.makeLibrary(source: source, options: nil),
            let vertexFunction = library.makeFunction(name: "vector_v"),
            let fragmentFunction = library.makeFunction(name: "vector_f")
        else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = pixelFormat
        attachment?.isBlendingEnabled = true
        attachment?.rgbBlendOperation = .add
        attachment?.alphaBlendOperation = .add
        attachment?.sourceRGBBlendFactor = .one
        attachment?.destinationRGBBlendFactor = .one
        attachment?.sourceAlphaBlendFactor = .one
        attachment?.destinationAlphaBlendFactor = .one
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}

#endif
