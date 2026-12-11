import Foundation
import OpenCineMedia
import Testing

struct MonitorStillReviewTests {
    @Test func shootingDataListsOnlyWhatTheFileRecords() {
        let exif = MonitorStillExif(
            camera: MonitorStillExif.cameraName(make: "NIKON CORPORATION", model: "NIKON Z 8"),
            lens: "NIKKOR Z 24-120mm f/4 S", iso: 400, exposureSeconds: 1.0 / 250, aperture: 5.6,
            exposureBias: -0.66, focalLength: 50)
        #expect(exif.rows.map(\.title) == ["Camera", "Lens", "ISO", "Shutter", "Aperture", "Bias", "Focal length"])
        #expect(exif.rows.map(\.value) == ["NIKON Z 8", "NIKKOR Z 24-120mm f/4 S", "400", "1/250 s", "f/5.6", "-0.7 EV", "50 mm"])
        let sparse = MonitorStillExif(camera: "  ", iso: 0, aperture: 2)
        #expect(sparse.rows.map(\.title) == ["Aperture"])
        #expect(MonitorStillExif().isEmpty)
    }

    @Test func labelsReadTheWayACameraShowsThem() {
        #expect(MonitorStillExif.shutterLabel(1.0 / 8000) == "1/8000 s")
        #expect(MonitorStillExif.shutterLabel(0.5) == "0.5 s")
        #expect(MonitorStillExif.shutterLabel(30) == "30 s")
        #expect(MonitorStillExif.apertureLabel(11) == "f/11")
        #expect(MonitorStillExif.biasLabel(0.333) == "+0.3 EV")
        #expect(MonitorStillExif.biasLabel(0.02) == "0 EV")
        #expect(MonitorStillExif.focalLengthLabel(24.5) == "24.5 mm")
        #expect(MonitorStillExif.cameraName(make: "Canon", model: "EOS R5") == "Canon EOS R5")
        #expect(MonitorStillExif.cameraName(make: nil, model: "Z f") == "Z f")
    }

    @Test func aLargerPhoneDecodesALargerStill() {
        let gib: UInt64 = 1 << 30
        #expect(MonitorStillDecodeLimit.longSide(physicalMemory: 8 * gib) == 12_288)
        #expect(MonitorStillDecodeLimit.longSide(physicalMemory: 6 * gib - gib / 8) == 12_288)
        #expect(MonitorStillDecodeLimit.longSide(physicalMemory: 4 * gib) == 6_144)
        #expect(MonitorStillDecodeLimit.longSide(physicalMemory: 3 * gib) == 4_096)
    }

    @Test func codecAndBitRateLabels() {
        #expect(MonitorVideoCodec.label(fourCC: "hvc1", bitsPerComponent: 10) == "H.265 10-bit")
        #expect(MonitorVideoCodec.label(fourCC: "avc1", bitsPerComponent: 8) == "H.264")
        #expect(MonitorVideoCodec.label(fourCC: "apch", bitsPerComponent: 10) == "ProRes 422 HQ")
        #expect(MonitorVideoCodec.label(fourCC: "aprn") == "ProRes RAW")
        #expect(MonitorVideoCodec.label(fourCC: "xxxx") == nil)
        #expect(MonitorVideoCodec.bitRateLabel(bytes: 1_200_000_000, seconds: 64) == "150 Mbps")
        #expect(MonitorVideoCodec.bitRateLabel(bytes: 12_000_000, seconds: 10) == "9.6 Mbps")
        #expect(MonitorVideoCodec.bitRateLabel(bytes: 100_000, seconds: 1) == "800 kbps")
        #expect(MonitorVideoCodec.bitRateLabel(bytes: 100, seconds: 0) == nil)
    }
}
