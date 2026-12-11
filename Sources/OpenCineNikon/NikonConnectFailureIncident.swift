import OpenCineMedia

extension FeedIncidentConnectFailure {
    /// The incident class of a failed Nikon connect attempt, from the error the session threw.
    /// Kotlin twin: `CameraConnectionFailure.incidentFailure` (OpenCine nikon).
    public init(nikonConnectError error: any Error) {
        if error is NikonBodyWake.SilentError {
            self = .cameraSilent
            return
        }
        switch error as? NativeCameraSessionError {
        case .initFailed(.rejectedInitiator): self = .rejectedInitiator
        case .initFailed(.busy): self = .busy
        case .initFailed: self = .refused
        case .connectionClosed: self = .connectionClosed
        case .timeout: self = .timeout
        case .pairingChallengeUnavailable: self = .pairingUnavailable
        case .savedProfileRequired: self = .savedProfileRequired
        case .operationRejected, .pairingRejected: self = .refused
        case .connectionFailed, .invalidPacketLength, .unexpectedPacket, .noHost:
            self = .unreachable
        default: self = .other
        }
    }
}
