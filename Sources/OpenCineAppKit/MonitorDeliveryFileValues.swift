import Foundation
import OpenCineMedia

/// File naming uses actual typed export settings; native container/curve tags arrive as values.
public enum MonitorDeliveryFileNaming {
    public static func filename<Curve: Sendable, Format: Sendable>(original: String,
        configuration: MonitorDeliveryExportConfiguration<Curve, Format>,
        formatExtension: String, transformToken: String? = nil) -> String {
        let stem = (original as NSString).deletingPathExtension
        if let quality = configuration.encodedQuality {
            return leveled(
                original: original, stem: stem, quality: quality, look: configuration.look,
                formatExtension: formatExtension, transformToken: transformToken)
        }
        if configuration.convertLog, let transformToken { return "\(stem).\(transformToken).\(formatExtension)" }
        guard configuration.bakeLUT || configuration.convertLog else { return original }
        return "\(stem).\(formatExtension)"
    }
    /// The extension names the container the file really has, and an encoded file never carries the
    /// camera file's own name.
    private static func leveled(original: String, stem: String, quality: MediaExportQuality,
        look: MonitorDeliveryLook, formatExtension: String, transformToken: String?) -> String {
        if quality == .original {
            let kept = (original as NSString).pathExtension.lowercased() == formatExtension.lowercased()
            return kept ? original : "\(stem).\(formatExtension)"
        }
        var parts = [stem]
        if look == .log, let transformToken { parts.append(transformToken) }
        if quality == .medium || quality == .low { parts.append(quality.rawValue) }
        let name = (parts + [formatExtension]).joined(separator: ".")
        guard name.lowercased() == original.lowercased() else { return name }
        return "\(stem).\(look == .asShot ? quality.rawValue : look.rawValue).\(formatExtension)"
    }
}
public struct MonitorDeliveryMetadataFacts: Sendable {
    public let filename: String
    public let captureDate: String?
    public let sizeBytes: UInt64?
    public init(filename: String, captureDate: String?, sizeBytes: UInt64?) {
        self.filename = filename; self.captureDate = captureDate; self.sizeBytes = sizeBytes
    }
}
public enum MonitorDeliveryMetadataSummary {
    public static func text(files: [MonitorDeliveryMetadataFacts], formatBytes: (UInt64) -> String) -> String {
        files.map { file in
            let size = file.sizeBytes.map(formatBytes) ?? localized("unknown size")
            return "\(file.filename) · \(file.captureDate ?? "unknown date") · \(size)"
        }.joined(separator: "\n")
    }
}
/// Shared inclusion decisions. The source retains its exact native metadata schema and values.
public struct MonitorDeliveryMetadataSelection: Equatable, Sendable {
    public let included: Bool
    public let bakedLook: Bool
    public let bakedExposure: Bool
    public let convertedCurve: Bool
    public init<Curve: Sendable, Format: Sendable>(_ configuration: MonitorDeliveryExportConfiguration<Curve, Format>) {
        included = configuration.includeMetadata
        bakedLook = included && !configuration.convertLog && configuration.bakeLUT
        bakedExposure = bakedLook && configuration.bakeLUTExposure
        convertedCurve = included && configuration.convertLog
    }
}
