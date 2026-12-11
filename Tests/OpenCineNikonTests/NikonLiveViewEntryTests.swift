import Foundation
import Testing

@testable import OpenCineNikon

/// The Nikon MTP spec's live-view entry rules, as both sessions apply them.
@Suite struct NikonLiveViewEntryTests {
    /// Golden bit layout of `LiveViewProhibitionCondition` (Nikon MTP spec, ZR and Z9).
    @Test func prohibitionNamesEachDocumentedFactor() {
        #expect(NikonLiveViewProhibition(rawValue: 0).reasons.isEmpty)
        #expect(NikonLiveViewProhibition(rawValue: 0x0000_0004).reasons == [.sequenceError])
        #expect(NikonLiveViewProhibition(rawValue: 0x0000_0100).reasons == [.batteryExhausted])
        #expect(NikonLiveViewProhibition(rawValue: 0x0000_8000).reasons == [.shootingInProgress])
        #expect(NikonLiveViewProhibition(rawValue: 0x0002_0000).reasons == [.temperature])
        #expect(NikonLiveViewProhibition(rawValue: 0x1000_0000).reasons == [.lensOrMountAdapter])
        #expect(
            NikonLiveViewProhibition(rawValue: 0x1002_0101).reasons
                == [.batteryExhausted, .temperature, .lensOrMountAdapter, .unlisted])
        #expect(
            NikonLiveViewProhibition(propertyData: Data([0x00, 0x01, 0x00, 0x00]))
                == NikonLiveViewProhibition(rawValue: 0x100))
        #expect(NikonLiveViewProhibition(propertyData: Data([0x00, 0x01])) == nil)
    }

    @Test func operatorHearsTheFactorThatNeedsTheirHand() {
        let batteryAndCapture = NikonLiveViewProhibition(rawValue: 0x0000_8100)
        #expect(batteryAndCapture.operatorMessage.contains("battery"))
        #expect(NikonLiveViewProhibition(rawValue: 0x0002_0000).operatorMessage.contains("warm"))
    }

    @Test func onlyAFinishingCaptureIsWorthWaitingFor() {
        let capture = NikonLiveViewProhibition(rawValue: 0x0000_8000)
        #expect(NikonLiveViewEntry.gate(nil, read: 1) == .start)
        #expect(NikonLiveViewEntry.gate(NikonLiveViewProhibition(rawValue: 0), read: 1) == .start)
        #expect(NikonLiveViewEntry.gate(capture, read: 1) == .wait)
        #expect(
            NikonLiveViewEntry.gate(capture, read: NikonLiveViewEntry.prohibitionReadLimit)
                == .refuse(capture))
        let battery = NikonLiveViewProhibition(rawValue: 0x0000_0100)
        #expect(NikonLiveViewEntry.gate(battery, read: 1) == .refuse(battery))
        let captureAndHeat = NikonLiveViewProhibition(rawValue: 0x0002_8000)
        #expect(NikonLiveViewEntry.gate(captureAndHeat, read: 1) == .refuse(captureAndHeat))
    }

    @Test func onlyDeviceBusyKeepsTheReadinessPollGoing() {
        #expect(NikonLiveViewReadiness(response: .ok) == .ready)
        #expect(NikonLiveViewReadiness(response: .deviceBusy) == .keepPolling)
        #expect(NikonLiveViewReadiness(response: .hardwareError) == .refused(.hardwareError))
        #expect(NikonLiveViewReadiness(response: .notLiveView) == .refused(.notLiveView))
    }

    /// The trace line survives the connect trace's own sanitizer token for token.
    @Test func liveViewTraceLineIsClosedTokens() throws {
        let refused = try #require(
            NikonLiveViewEntry.traceLine(
                cameraName: "ZR_6001234",
                liveViewProhibition: NikonLiveViewProhibition(rawValue: 0x100)))
        #expect(refused == "event=connect.liveview body=zr inferred=three lvProhib=0x100 result=fail")
        #expect(ConnectAttemptDiagnostic.sanitizedSummary(refused) == refused)
        let running = try #require(
            NikonLiveViewEntry.traceLine(cameraName: nil, movieRecordProhibition: 0x2000))
        #expect(running == "event=connect.liveview recProhib=0x2000 result=ok")
        #expect(
            NikonLiveViewEntry.traceLine(cameraName: nil, readinessRefusal: .hardwareError)
                == "event=connect.liveview ptp=0xa001 result=fail")
    }
}
