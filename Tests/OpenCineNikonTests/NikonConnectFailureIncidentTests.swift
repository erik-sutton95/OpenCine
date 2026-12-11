import OpenCineMedia
import Testing

@testable import OpenCineNikon

/// A failed connect reports a closed class, never the session's own message text.
@Test func nikonConnectErrorsMapToTheirIncidentClass() {
    let cases: [(any Error, FeedIncidentConnectFailure)] = [
        (NikonBodyWake.SilentError(deviceName: "ZR"), .cameraSilent),
        (NativeCameraSessionError.initFailed(.rejectedInitiator), .rejectedInitiator),
        (NativeCameraSessionError.initFailed(.busy), .busy),
        (NativeCameraSessionError.initFailed(.unspecified), .refused),
        (NativeCameraSessionError.connectionClosed, .connectionClosed),
        (NativeCameraSessionError.timeout("handshake"), .timeout),
        (NativeCameraSessionError.pairingChallengeUnavailable, .pairingUnavailable),
        (NativeCameraSessionError.savedProfileRequired, .savedProfileRequired),
        (NativeCameraSessionError.operationRejected(.openSession, .deviceBusy), .refused),
        (NativeCameraSessionError.connectionFailed("192.168.1.1 unreachable"), .unreachable),
        (NativeCameraSessionError.localNetworkPermissionDenied, .other),
        (NativeCameraSessionError.cameraRecording, .other),
    ]
    for (error, expected) in cases {
        #expect(FeedIncidentConnectFailure(nikonConnectError: error) == expected, "\(error)")
    }
}
