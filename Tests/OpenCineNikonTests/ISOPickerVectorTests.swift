import Foundation
import Testing

@testable import OpenCineNikon

/// `Fixtures/nikon-iso-picker.tsv`: the movie ISO drum is the body's own list for the codec, the
/// ladders stand in only when it lists none, and only a ZR marks native bases. Kotlin reads the
/// same rows (`IsoPickerVectorTest`).
@Suite struct ISOPickerVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-iso-picker.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    private static func list(_ text: String) -> [String]? {
        switch text {
        case "-": nil
        case "unified": ISOPickerPolicy.unifiedOptions
        case "low": ISOPickerPolicy.lowBaseOptions
        case "high": ISOPickerPolicy.highBaseOptions
        default: text.components(separatedBy: ",")
        }
    }

    @Test func theDrumIsTheBodysListForTheCodec() {
        let rows = Self.rows.filter { $0.first == "options" }
        #expect(rows.count >= 10)
        for row in rows {
            #expect(
                ISOPickerPolicy.options(
                    codec: row[1], modeIndex: Int(row[2])!, advertised: Self.list(row[3]))
                    == Self.list(row[4]),
                "\(row)")
        }
    }

    @Test func onlyAZRMarksNativeBases() {
        let rows = Self.rows.filter { $0.first == "marks" }
        #expect(rows.count >= 8)
        for row in rows {
            let name = row[3] == "-" ? nil : row[3]
            #expect(
                ISOPickerPolicy.markedValues(
                    codec: row[1], modeIndex: Int(row[2])!, cameraName: name)
                    == Set(Self.list(row[4]) ?? []),
                "\(row)")
        }
    }
}

@Suite struct ISOBodyListTests {
    @Test func theBodysListReadsLowToHighOnce() {
        #expect(
            ISOPickerPolicy.labels(advertised: [800, 100, 204_800, 100, 0, 64_000])
                == ["100", "800", "64000", "204800"])
        #expect(ISOPickerPolicy.labels(advertised: []).isEmpty)
    }

    @Test func eachISODescriptorBecomesDrumLabels() {
        for property in [
            PTPPropertyCode.movieExposureIndex, .movieISOSensitivity, .exposureIndexEx,
        ] {
            #expect(
                PTPCameraPropertyDecoders.optionLabels(
                    for: property, rawValues: [25_600, 64, 100, 102_400])
                    == ["64", "100", "25600", "102400"],
                "\(property)")
        }
    }

    @Test func autoParksTheWorkingISOInsideTheBodysList() {
        #expect(
            ISOPickerPolicy.options(
                codec: "H.265", modeIndex: 0, includingLiveISO: "4000",
                advertised: ["100", "800", "6400"])
                == ["100", "800", "4000", "6400"])
    }

    @Test func theDescriptorThatDescribesTheCodecsISO() {
        #expect(ISOPickerPolicy.descriptorProperty(codec: "R3D NE") == .movieISOSensitivity)
        #expect(ISOPickerPolicy.descriptorProperty(codec: "H.265") == .movieExposureIndex)
        #expect(ISOPickerPolicy.descriptorProperty(codec: "") == .movieExposureIndex)
    }
}
