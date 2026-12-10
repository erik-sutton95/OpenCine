import Foundation
import Testing

@testable import OpenCineNikon

/// #429: a body that is recording refuses OpenSession with Access_Denied (0x200F), Nikon MTP spec
/// (ZR), section 6.2. The reconnect reads that as "camera still rolling", never as a failure.
struct NikonOpenSessionAnswerTests {
    @Test("Access_Denied on OpenSession is the camera still recording")
    func accessDeniedIsRecording() throws {
        #expect(NikonOpenSessionAnswer(try answer(0x200F)) == .recording)
    }

    @Test("OK and Session_Already_Open open the session; any other refusal stays a refusal")
    func otherAnswers() throws {
        #expect(NikonOpenSessionAnswer(try answer(0x2001)) == .opened)
        #expect(NikonOpenSessionAnswer(try answer(0x201E)) == .opened)
        #expect(NikonOpenSessionAnswer(try answer(0x2019)) == .rejected(.deviceBusy))
        // 0x2013 is not the recording refusal, whichever name the response table gives it (#432).
        #expect(NikonOpenSessionAnswer(try answer(0x2013)) != .recording)
        #expect(NikonOpenSessionAnswer(try answer(0x2013)) != .opened)
    }

    @Test("the recording refusal is its own error, not retried in place and not a link failure")
    func recordingErrorIsTyped() {
        let error = NativeCameraSessionError.cameraRecording
        #expect(NativeCameraSessionError.isCameraRecording(error))
        #expect(!NativeCameraSessionError.isCameraRecording(
            NativeCameraSessionError.operationRejected(.openSession, .deviceBusy)))
        #expect(!NativeCameraSessionError.isLinkFailure(error))
        #if canImport(Darwin) && canImport(os)
            #expect(!NativeCameraSession.isRetryableEstablishFailure(error, requestPairing: false))
        #endif
        #expect(error.errorDescription == "The camera is recording. It reconnects when the take ends.")
    }

    private func answer(_ code: UInt16) throws -> PTPOperationResponse {
        try PTPOperationResponse(payloadBytes: ByteCoding.uint16LE(code) + ByteCoding.uint32LE(0))
    }
}
