import Foundation
import OpenCineCameraVocabulary
import OpenCineCore
import Testing

@testable import OpenCineNikon

/// `Fixtures/nikon-exposure-compensation.tsv`: how a Nikon body encodes, lists and greys exposure
/// compensation. Kotlin reads the stops and unavailable rows (`NikonExposureCompensationVectorTest`).
@Suite struct NikonExposureCompensationVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-exposure-compensation.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    private static func value(_ text: String) -> String? { text == "-" ? nil : text }

    @Test func aLabelWritesTheBodysThousandths() {
        let rows = Self.rows.filter { $0.first == "raw" }
        #expect(rows.count >= 8)
        for row in rows {
            #expect(
                NikonExposureCompensation.raw(label: row[1]).map(String.init) == Self.value(row[2]),
                "\(row)")
        }
    }

    @Test func aReadValueShowsOnlyAStep() {
        let rows = Self.rows.filter { $0.first == "label" }
        #expect(rows.count >= 6)
        for row in rows {
            #expect(
                NikonExposureCompensation.label(raw: Int16(row[1])!) == Self.value(row[2]),
                "\(row)")
        }
    }

    @Test func aLabelIsAnExactCommonValue() {
        let rows = Self.rows.filter { $0.first == "stops" }
        #expect(rows.count >= 5)
        for row in rows {
            #expect(
                NikonExposureCompensation.stops(label: row[1]).map(\.description)
                    == Self.value(row[2]), "\(row)")
            if let stops = NikonExposureCompensation.stops(label: row[1]) {
                #expect(NikonExposureCompensation.label(stops: stops) == row[1], "\(row)")
            }
        }
    }

    @Test func aBodyThatListsNothingGetsItsStepLadder() {
        let rows = Self.rows.filter { $0.first == "ladder" }
        #expect(rows.count >= 4)
        for row in rows {
            let input = row[1].components(separatedBy: ",")
            let ladder = NikonExposureCompensation.ladder(
                evStep: Self.value(input[1]).flatMap(UInt8.init), photography: input[0] == "photo")
            let summary = [String(ladder.count), ladder.first ?? "", ladder.last ?? ""]
            #expect(summary.joined(separator: "|") == row[2], "\(row)")
            #expect(ladder.allSatisfy { NikonExposureCompensation.raw(label: $0) != nil }, "\(row)")
        }
    }

    @Test func onlyMWithManualISOGreysIt() {
        let rows = Self.rows.filter { $0.first == "unavailable" }
        #expect(rows.count >= 6)
        for row in rows {
            let input = row[1].components(separatedBy: ",")
            #expect(
                NikonExposureCompensation.unavailability(
                    mode: Self.value(input[0]), userModeProgram: Self.value(input[1]),
                    isoAutoActive: Self.value(input[2]).map { $0 == "true" })
                    == Self.value(row[2]).flatMap(ControlUnavailability.init(rawValue:)), "\(row)")
        }
    }
}

/// The body's own list drives the drum; the side picks the property.
@Suite struct NikonExposureCompensationTests {
    @Test func photoAndVideoWriteTheirOwnProperty() {
        #expect(NikonExposureCompensation.property(photography: true) == .exposureBiasCompensation)
        #expect(
            NikonExposureCompensation.property(photography: false)
                == .movieExposureBiasCompensation)
        #expect(
            PTPCameraPropertyWrite.request(control: .exposureCompensation, label: "−0.7")
                == PTPCameraPropertyWrite(
                    property: .movieExposureBiasCompensation,
                    data: Data(ByteCoding.uint16LE(UInt16(bitPattern: -666)))))
        #expect(
            PTPCameraPropertyWrite.request(control: .stillExposureCompensation, label: "+1.5")
                == PTPCameraPropertyWrite(
                    property: .exposureBiasCompensation,
                    data: Data(ByteCoding.uint16LE(1500))))
        #expect(PTPCameraPropertyWrite.request(control: .exposureCompensation, label: "+9.0") == nil)
    }

    @Test func theDrumListsTheBodysValuesLowToHigh() {
        let advertised: [UInt32] = [3000, 1500, 500, 0, UInt32(UInt16(bitPattern: -500)), 250]
        let labels = PTPCameraPropertyDecoders.optionLabels(
            for: .movieExposureBiasCompensation, rawValues: advertised)
        #expect(labels == ["−0.5", "0.0", "+0.5", "+1.5", "+3.0"])
        #expect(
            NikonExposureCompensation.options(advertised: labels, evStep: 2, photography: false)
                == labels)
        #expect(
            NikonExposureCompensation.options(advertised: [], evStep: 3, photography: false).count
                == 13)
    }

    @Test func theSnapshotReadsTheVideoValueAndTheStep() {
        let snapshot = PTPCameraPropertySnapshot()
            .applying(
                property: .movieExposureBiasCompensation,
                data: Data(ByteCoding.uint16LE(UInt16(bitPattern: -1333))))
            .applying(property: .exposureEVStep, data: Data([3]))
        #expect(snapshot.movieExposureBias == "−1.3")
        #expect(snapshot.exposureEVStep == 3)
        #expect(snapshot.exposureBias == nil)
    }

    @Test func thePhotoStripShowsEVAfterIris() {
        let labels = PTPCameraPropertySnapshot().photographyCaptureValues.map(\.label)
        #expect(Array(labels[0..<5]) == ["MODE", "ISO", "SHUTTER", "IRIS", "EV"])
        let reported = PTPCameraPropertySnapshot().applying(
            property: .exposureBiasCompensation,
            data: Data(ByteCoding.uint16LE(UInt16(bitPattern: -666))))
        #expect(reported.photographyCaptureValues.first { $0.label == "EV" }?.value == "\u{2212}0.7")
    }

    @Test func theVideoPollReadsTheMovieValue() {
        #expect(PTPPropertyCode.liveMonitorPollOrder.contains(.movieExposureBiasCompensation))
        #expect(StillCapturePolicy.photoMonitorPollOrder.contains(.exposureBiasCompensation))
    }
}
