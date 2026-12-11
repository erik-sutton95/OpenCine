#if canImport(ImageIO) && canImport(CoreGraphics)
    import CoreGraphics
    import Foundation
    import ImageIO
    import OpenCineApple
    import OpenCineMedia
    import Testing

    struct MonitorStillExifReaderTests {
        @Test func readsTheSettingsAJPEGRecords() throws {
            let data = try Self.jpeg(properties: [
                kCGImagePropertyTIFFDictionary: [
                    kCGImagePropertyTIFFMake: "NIKON CORPORATION", kCGImagePropertyTIFFModel: "NIKON Z 6_3",
                ],
                kCGImagePropertyExifDictionary: [
                    kCGImagePropertyExifISOSpeedRatings: [800], kCGImagePropertyExifExposureTime: 0.004,
                    kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureBiasValue: 0.3,
                    kCGImagePropertyExifFocalLength: 35, kCGImagePropertyExifLensModel: "NIKKOR Z 35mm f/1.8 S",
                ],
            ])
            let exif = try #require(MonitorStillExifReader.read(data: data))
            #expect(exif.camera == "NIKON Z 6_3")
            #expect(exif.lens == "NIKKOR Z 35mm f/1.8 S")
            #expect(exif.iso == 800)
            #expect(exif.rows.first { $0.title == "Shutter" }?.value == "1/250 s")
            #expect(exif.rows.first { $0.title == "Aperture" }?.value == "f/2.8")
        }

        @Test func aFileWithNoSettingsReadsNil() throws {
            #expect(MonitorStillExifReader.read(data: try Self.jpeg(properties: [:])) == nil)
            #expect(MonitorStillExifReader.read(data: Data([1, 2, 3])) == nil)
        }

        private static func jpeg(properties: [CFString: Any]) throws -> Data {
            let context = try #require(
                CGContext(
                    data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let image = try #require(context.makeImage())
            let data = NSMutableData()
            let destination = try #require(
                CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
    }
#endif
