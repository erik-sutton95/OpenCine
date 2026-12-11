#if canImport(ImageIO)
import Foundation
import ImageIO
import OpenCineMedia

/// Reads a still's shooting settings with ImageIO: JPEG, HEIF and the raw formats it decodes.
public enum MonitorStillExifReader {
    /// The settings recorded in the file at `url`, or nil when it carries none.
    public static func read(url: URL) -> MonitorStillExif? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return nil }
        return read(source)
    }

    /// The settings recorded in `data`, or nil when it carries none.
    public static func read(data: Data) -> MonitorStillExif? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        return read(source)
    }

    private static func read(_ source: CGImageSource) -> MonitorStillExif? {
        guard CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let aux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        let iso = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first.flatMap(integer)
        let value = MonitorStillExif(
            camera: MonitorStillExif.cameraName(
                make: tiff[kCGImagePropertyTIFFMake] as? String, model: tiff[kCGImagePropertyTIFFModel] as? String),
            lens: exif[kCGImagePropertyExifLensModel] as? String ?? aux[kCGImagePropertyExifAuxLensModel] as? String,
            iso: iso,
            exposureSeconds: number(exif[kCGImagePropertyExifExposureTime]),
            aperture: number(exif[kCGImagePropertyExifFNumber]),
            exposureBias: number(exif[kCGImagePropertyExifExposureBiasValue]),
            focalLength: number(exif[kCGImagePropertyExifFocalLength]))
        return value.isEmpty ? nil : value
    }

    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue
    }

    private static func integer(_ value: Any) -> Int? {
        (value as? NSNumber)?.intValue
    }
}
#endif
