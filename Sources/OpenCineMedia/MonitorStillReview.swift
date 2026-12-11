import Foundation

/// The shooting settings a still records, as the photo viewer's INFO panel lists them.
public struct MonitorStillExif: Equatable, Sendable {
    public var camera: String?
    public var lens: String?
    public var iso: Int?
    public var exposureSeconds: Double?
    public var aperture: Double?
    public var exposureBias: Double?
    public var focalLength: Double?

    public init(
        camera: String? = nil, lens: String? = nil, iso: Int? = nil, exposureSeconds: Double? = nil,
        aperture: Double? = nil, exposureBias: Double? = nil, focalLength: Double? = nil
    ) {
        self.camera = camera.flatMap(Self.text)
        self.lens = lens.flatMap(Self.text)
        self.iso = iso.flatMap { $0 > 0 ? $0 : nil }
        self.exposureSeconds = exposureSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.aperture = aperture.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.exposureBias = exposureBias.flatMap { $0.isFinite ? $0 : nil }
        self.focalLength = focalLength.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    }

    /// The camera name from the file's make and model: the model alone when it already names the
    /// maker (`NIKON Z 8`), else both.
    public static func cameraName(make: String?, model: String?) -> String? {
        let make = make.flatMap(text), model = model.flatMap(text)
        guard let model else { return make }
        guard let make, let brand = make.split(separator: " ").first,
            !model.uppercased().hasPrefix(brand.uppercased())
        else { return model }
        return "\(make) \(model)"
    }

    public var isEmpty: Bool { rows.isEmpty }

    /// Camera, Lens, ISO, Shutter, Aperture, Bias and Focal length, each only when recorded.
    public var rows: [MonitorPlaybackMetadataValue] {
        var rows: [MonitorPlaybackMetadataValue] = []
        func add(_ title: String, _ value: String?) {
            if let value { rows.append(.init(title, value)) }
        }
        add("Camera", camera)
        add("Lens", lens)
        add("ISO", iso.map(String.init))
        add("Shutter", exposureSeconds.map(Self.shutterLabel))
        add("Aperture", aperture.map(Self.apertureLabel))
        add("Bias", exposureBias.map(Self.biasLabel))
        add("Focal length", focalLength.map(Self.focalLengthLabel))
        return rows
    }

    /// `1/250 s` below 0.3 s (the nearest whole denominator), else seconds: `0.5 s`, `2 s`.
    public static func shutterLabel(_ seconds: Double) -> String {
        if seconds < 0.3 { return "1/\(Int((1 / seconds).rounded())) s" }
        return "\(number(seconds)) s"
    }

    /// `f/2.8`, `f/11`.
    public static func apertureLabel(_ fNumber: Double) -> String { "f/\(number(fNumber))" }

    /// `+0.7 EV`, `-1.3 EV`, `0 EV`, to a tenth of a stop.
    public static func biasLabel(_ ev: Double) -> String {
        let tenths = (ev * 10).rounded() / 10
        if tenths == 0 { return "0 EV" }
        return "\(tenths > 0 ? "+" : "")\(number(tenths)) EV"
    }

    /// `50 mm`, `24.5 mm`.
    public static func focalLengthLabel(_ millimetres: Double) -> String {
        "\(number((millimetres * 10).rounded() / 10)) mm"
    }

    /// Up to one decimal, no trailing zero.
    static func number(_ value: Double) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded()
            ? String(Int(tenths)) : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), tenths)
    }

    private static func text(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// How large a still viewer decodes a photo, so 8x zoom reaches the camera's own pixels.
public enum MonitorStillDecodeLimit {
    /// The display-sized decode every device affords.
    public static let displayLongSide = 4_096
    /// A long side past any current camera body: the frame decodes whole.
    public static let fullLongSide = 12_288
    /// A 24 MP frame whole (6048 px) and a 45 MP frame at three quarters, about 100 MB.
    public static let reducedLongSide = 6_144

    /// The decode long side for a device with `physicalMemory` bytes: the whole frame from 6 GiB,
    /// 6144 px from 4 GiB, else display size.
    public static func longSide(physicalMemory: UInt64) -> Int {
        let gibibyte: UInt64 = 1 << 30
        if physicalMemory >= 6 * gibibyte - gibibyte / 4 { return fullLongSide }
        if physicalMemory >= 4 * gibibyte - gibibyte / 4 { return reducedLongSide }
        return displayLongSide
    }
}

/// Video codec and bit rate for the clip details panel.
public enum MonitorVideoCodec {
    /// The codec a track's four-character code names, with its bit depth when above 8:
    /// `H.265 10-bit`, `ProRes 422 HQ`. Nil for a code it does not know.
    public static func label(fourCC: String, bitsPerComponent: Int? = nil) -> String? {
        let name: String
        switch fourCC.trimmingCharacters(in: .whitespaces).lowercased() {
        case "hvc1", "hev1": name = "H.265"
        case "avc1", "avc3": name = "H.264"
        case "apco": name = "ProRes 422 Proxy"
        case "apcs": name = "ProRes 422 LT"
        case "apcn": name = "ProRes 422"
        case "apch": name = "ProRes 422 HQ"
        case "ap4h": name = "ProRes 4444"
        case "ap4x": name = "ProRes 4444 XQ"
        case "aprn": name = "ProRes RAW"
        case "aprh": name = "ProRes RAW HQ"
        case "av01": name = "AV1"
        default: return nil
        }
        guard let bits = bitsPerComponent, bits > 8, !name.hasPrefix("ProRes") else { return name }
        return "\(name) \(bits)-bit"
    }

    /// The average bit rate of `bytes` over `seconds`: `150 Mbps`, `9.6 Mbps`, `850 kbps`.
    public static func bitRateLabel(bytes: UInt64, seconds: Double) -> String? {
        guard bytes > 0, seconds.isFinite, seconds > 0 else { return nil }
        let bitsPerSecond = Double(bytes) * 8 / seconds
        if bitsPerSecond >= 1_000_000 {
            let mbps = bitsPerSecond / 1_000_000
            return mbps >= 100
                ? "\(Int(mbps.rounded())) Mbps" : "\(MonitorStillExif.number(mbps)) Mbps"
        }
        return "\(Int((bitsPerSecond / 1_000).rounded())) kbps"
    }
}
