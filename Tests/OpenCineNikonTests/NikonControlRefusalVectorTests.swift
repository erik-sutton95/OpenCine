import Foundation
import OpenCineCameraVocabulary
import Testing

@testable import OpenCineNikon

/// The Swift half of `Fixtures/nikon-control-refusals.tsv`: how a Nikon write answer reads, which
/// values each body keeps on its dial in PC camera mode, and the Remote Mode text. Kotlin reads
/// the same dial-control and remote rows (`NikonControlRefusalVectorTest`).
@Suite struct NikonControlRefusalVectorTests {
    static let rows: [[String]] = {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // OpenCineNikonTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // repo root
        let path = root.appendingPathComponent("Fixtures/nikon-control-refusals.tsv").path
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .map { $0.components(separatedBy: "\t") }
    }()

    @Test func aWriteAnswerReadsAsTheSharedRefusal() throws {
        let rows = Self.rows.filter { $0.first == "response" }
        #expect(rows.count > 10)
        for row in rows {
            let raw = try #require(UInt16(row[1], radix: 16))
            let response = PTPResponseCode(rawValue: raw) ?? .unknown
            let refusal = ControlRefusal(
                nikonResponse: response, controlLockEngaged: row[2] == "true",
                dialOwned: row[3] == "true")
            #expect(refusal?.rawValue ?? "-" == row[4], "\(row)")
        }
    }

    @Test func aSessionErrorCarriesTheRefusalAndALostLinkCarriesNone() {
        let busy = NativeCameraSessionError.operationRejected(.setDevicePropValue, .deviceBusy)
        #expect(ControlRefusal(nikonError: busy) == .cameraBusy)
        let denied = NativeCameraSessionError.operationRejected(.setDevicePropValue, .accessDenied)
        #expect(ControlRefusal(nikonError: denied, dialOwned: true) == .setOnCameraDial)
        #expect(ControlRefusal(nikonError: NativeCameraSessionError.connectionClosed) == nil)
        #expect(ControlRefusal(nikonError: NativeCameraSessionError.commandAuthorityExpired) == nil)
    }

    @Test func eachBodyKeepsItsDocumentedValuesOnTheDial() throws {
        let rows = Self.rows.filter { $0.first == "dial" }
        #expect(rows.count > 30)
        for row in rows {
            let name = row[1] == "-" ? nil : row[1]
            let property = try #require(UInt32(row[2], radix: 16))
            #expect(
                NikonPCCameraMode.isDialOwned(property, cameraName: name) == (row[3] == "true"),
                "\(row)")
        }
    }

    @Test func remoteModeTextIsShared() {
        let text = Dictionary(
            uniqueKeysWithValues: Self.rows.filter { $0.first == "remote" }.map { ($0[1], $0[2]) })
        #expect(text["offer"] == NikonRemoteModeText.offer)
        #expect(text["action"] == NikonRemoteModeText.action)
        #expect(text["held"] == NikonRemoteModeText.held)
        #expect(text["refused"] == NikonRemoteModeText.refused)
    }
}
