import OpenCineCameraVocabulary

extension MotionRefusal {
    /// One sentence with the reason and the way out, in the camera's own mode names.
    func message(in profile: CameraLabelProfile) -> String {
        let follow = GimbalMode.follow.label(in: profile)
        switch self {
        case .liveView: return localized("Wait for the live view, then try again.")
        case .mode(let mode):
            return localized("The camera is in \(mode.label(in: profile)). Phone Control needs \(follow).")
        case .unknownMode:
            return localized("The camera reports a gimbal mode this app does not know. Switch to \(follow).")
        case .modeUnconfirmed: return localized("The camera has not confirmed its gimbal mode yet. Try again.")
        case .followNotConfirmed:
            return localized("The camera did not switch to \(follow). Set it on the camera, or try again.")
        case .unknownPose: return localized("This app cannot read the gimbal position from this camera firmware yet.")
        case .noPose: return localized("No gimbal position from the camera. Try again.")
        case .pastReach: return localized("The gimbal is past its range. Recenter it, then try again.")
        case .subjectTracking: return localized("Subject tracking is controlling the gimbal.")
        case .otherMove: return localized("The gimbal is already moving. Stop it, then try again.")
        case .turning: return localized("The gimbal is still turning. Try again.")
        case .zooming: return localized("Zoom is still moving. Try again.")
        case .notFollowing: return localized("The gimbal did not follow. Make sure it can move, then try again.")
        }
    }
}
