import Foundation
import OpenCineCore
import Testing

@testable import OpenCineNikon

/// The Swift half of `Fixtures/nikon-movie-aperture.tsv`; Kotlin reads the same rows
/// (`NikonMovieApertureVectorTest`), so a rule edited on one side only fails.
@Suite struct NikonMovieApertureVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let path = root.appendingPathComponent("Fixtures/nikon-movie-aperture.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    @Test func cameraOwnsTheMovieApertureOutsideAAndM() {
        #expect(Self.rows.count > 8)
        for row in Self.rows {
            let mode = row[0] == "-" ? nil : row[0]
            let bank = row[1] == "-" ? nil : row[1]
            #expect(
                NikonMovieAperture.isCameraOwned(exposureMode: mode, userModeProgram: bank)
                    == (row[2] == "true"), "\(row)")
        }
    }

    /// The common seam greys the movie aperture where the body refuses it, and keeps it open while
    /// the program is unread.
    @Test func movieApertureDescriptorIsUnavailableWhereTheCameraOwnsIt() {
        func availability(_ mode: String?) -> Availability? {
            let snapshot = PTPCameraPropertySnapshot(exposureMode: mode, fNumber: "f/4", captureSelector: .video)
            return NikonExposureSettings.descriptors(snapshot, shutterLabels: [], apertureLabels: ["f/2.8", "f/4"])
                .first { $0.key == .aperture }?.availability
        }
        #expect(availability("P") == .unavailable(.mode))
        #expect(availability("M") == .available)
        #expect(availability(nil) == .available)
    }
}
