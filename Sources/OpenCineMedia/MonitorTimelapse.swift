import Foundation

/// Which file of each shot a timelapse video is made from.
public enum MonitorTimelapseSource: String, CaseIterable, Codable, Sendable {
    /// The camera's previews: quick, and enough for a check on set.
    case quickStitch
    /// The full JPEG originals (a RAW frame's own JPEG when it has one).
    case originalJPEG
    /// The RAW originals, decoded on the phone.
    case rawOriginals

    public var title: String {
        switch self {
        case .quickStitch: "Quick stitch"
        case .originalJPEG: "Original images"
        case .rawOriginals: "RAW originals"
        }
    }

    /// The files of one shot in the order this source tries them: the preferred file first, then
    /// the others, so a shot that lacks it still has a frame in the video.
    public func candidates(_ frame: MonitorTimelapseFrame) -> [URL] {
        let order: [URL?]
        switch self {
        case .quickStitch: order = [frame.preview, frame.jpeg, frame.raw]
        case .originalJPEG: order = [frame.jpeg, frame.raw, frame.preview]
        case .rawOriginals: order = [frame.raw, frame.jpeg, frame.preview]
        }
        return order.compactMap { $0 }
    }
}

/// The files one shot of a sequence has on the phone.
public struct MonitorTimelapseFrame: Equatable, Sendable {
    public var preview: URL?
    public var jpeg: URL?
    public var raw: URL?
    public init(preview: URL? = nil, jpeg: URL? = nil, raw: URL? = nil) {
        self.preview = preview; self.jpeg = jpeg; self.raw = raw
    }
}

public enum MonitorTimelapseAspect: String, CaseIterable, Codable, Sendable {
    case landscape = "16:9"
    case portrait = "9:16"
    case square = "1:1"
    /// Width over height.
    public var ratio: Double {
        switch self {
        case .landscape: 16.0 / 9.0
        case .portrait: 9.0 / 16.0
        case .square: 1
        }
    }
}

public enum MonitorTimelapseFraming: String, CaseIterable, Codable, Sendable {
    /// The whole image, with black bars where its shape differs.
    case fit
    /// The frame filled, cropping what falls outside.
    case fill
}

public enum MonitorTimelapseCodec: String, CaseIterable, Codable, Sendable {
    case h264 = "H.264"
    case hevc = "HEVC"
}

/// How a finished sequence becomes a video. Out-of-range values are brought into range.
public struct MonitorTimelapseSettings: Equatable, Codable, Sendable {
    public static let frameRateRange = 1...120
    public static let longEdges = [720, 1080, 1920, 3840]
    public static let bitrateRange = 1...200

    /// Make the video on the phone once the sequence finishes.
    public var createAfterCapture: Bool
    public var source: MonitorTimelapseSource
    public var frameRate: Int { didSet { frameRate = Self.clamp(frameRate, Self.frameRateRange) } }
    /// The video's long edge in pixels, one of ``longEdges``.
    public var longEdge: Int { didSet { longEdge = Self.nearestLongEdge(longEdge) } }
    public var aspect: MonitorTimelapseAspect
    public var framing: MonitorTimelapseFraming
    public var codec: MonitorTimelapseCodec
    public var bitrateMbps: Int { didSet { bitrateMbps = Self.clamp(bitrateMbps, Self.bitrateRange) } }

    public init(
        createAfterCapture: Bool = false, source: MonitorTimelapseSource = .quickStitch, frameRate: Int = 24,
        longEdge: Int = 1920, aspect: MonitorTimelapseAspect = .landscape, framing: MonitorTimelapseFraming = .fit,
        codec: MonitorTimelapseCodec = .h264, bitrateMbps: Int = 20
    ) {
        self.createAfterCapture = createAfterCapture
        self.source = source
        self.frameRate = Self.clamp(frameRate, Self.frameRateRange)
        self.longEdge = Self.nearestLongEdge(longEdge)
        self.aspect = aspect
        self.framing = framing
        self.codec = codec
        self.bitrateMbps = Self.clamp(bitrateMbps, Self.bitrateRange)
    }

    /// Reads what a stored copy holds; a missing or newer value keeps its default.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        self.init(
            createAfterCapture: (try? values.decode(Bool.self, forKey: .createAfterCapture))
                ?? defaults.createAfterCapture,
            source: (try? values.decode(MonitorTimelapseSource.self, forKey: .source)) ?? defaults.source,
            frameRate: (try? values.decode(Int.self, forKey: .frameRate)) ?? defaults.frameRate,
            longEdge: (try? values.decode(Int.self, forKey: .longEdge)) ?? defaults.longEdge,
            aspect: (try? values.decode(MonitorTimelapseAspect.self, forKey: .aspect)) ?? defaults.aspect,
            framing: (try? values.decode(MonitorTimelapseFraming.self, forKey: .framing)) ?? defaults.framing,
            codec: (try? values.decode(MonitorTimelapseCodec.self, forKey: .codec)) ?? defaults.codec,
            bitrateMbps: (try? values.decode(Int.self, forKey: .bitrateMbps)) ?? defaults.bitrateMbps)
    }

    /// The video's pixel size.
    public var outputSize: MonitorTimelapseGeometry.Size {
        MonitorTimelapseGeometry.outputSize(longEdge: longEdge, aspect: aspect)
    }

    /// Bits per second for the encoder.
    public var bitsPerSecond: Int { bitrateMbps * 1_000_000 }

    private static func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int {
        min(range.upperBound, max(range.lowerBound, value))
    }

    private static func nearestLongEdge(_ value: Int) -> Int {
        longEdges.min { abs($0 - value) < abs($1 - value) } ?? 1920
    }
}

/// Frame size, placement and timing for a timelapse video.
public enum MonitorTimelapseGeometry {
    public struct Size: Equatable, Sendable {
        public let width: Int
        public let height: Int
        public init(width: Int, height: Int) { self.width = width; self.height = height }
    }

    public struct Rect: Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    /// The video size for a long edge and aspect; both sides even, as encoders need.
    public static func outputSize(longEdge: Int, aspect: MonitorTimelapseAspect) -> Size {
        let long = max(2, longEdge / 2 * 2)
        let short = max(2, Int((Double(long) / max(aspect.ratio, 1 / aspect.ratio) / 2).rounded()) * 2)
        return aspect.ratio >= 1 ? Size(width: long, height: short) : Size(width: short, height: long)
    }

    /// Where an upright image of `source` size is drawn in a frame of `output` size, measured
    /// from the frame's top-left: centred, the whole image inside it (fit) or covering it (fill).
    public static func placement(source: Size, output: Size, framing: MonitorTimelapseFraming) -> Rect {
        guard source.width > 0, source.height > 0 else {
            return Rect(x: 0, y: 0, width: Double(output.width), height: Double(output.height))
        }
        let horizontal = Double(output.width) / Double(source.width)
        let vertical = Double(output.height) / Double(source.height)
        let scale = framing == .fit ? min(horizontal, vertical) : max(horizontal, vertical)
        let width = Double(source.width) * scale, height = Double(source.height) * scale
        return Rect(
            x: (Double(output.width) - width) / 2, y: (Double(output.height) - height) / 2,
            width: width, height: height)
    }

    /// The video's length for `frames` frames at `frameRate`.
    public static func duration(frames: Int, frameRate: Int) -> Double {
        frameRate > 0 ? Double(max(0, frames)) / Double(frameRate) : 0
    }
}
