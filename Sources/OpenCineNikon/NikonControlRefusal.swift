import Foundation
import OpenCineCameraVocabulary

extension ControlRefusal {
    /// The refusal a Nikon property-write answer names (Nikon MTP spec, ZR and Z 9, Remote SDK
    /// 2.1), or nil for `OK`.
    ///
    /// Access_Denied is a state refusal, never busy, so it reads as busy only when the camera said
    /// Device_Busy. It reads as the body's Control lock only when `controlLockEngaged` (the lock
    /// setting's readback says it is on), and as a dial value when `dialOwned` (this body refuses
    /// the property in PC camera mode and remote mode is not held, `NikonPCCameraMode`).
    public init?(
        nikonResponse response: PTPResponseCode, controlLockEngaged: Bool = false,
        dialOwned: Bool = false
    ) {
        switch response {
        case .ok, .sessionAlreadyOpen: return nil
        case .deviceBusy, .bulbReleaseBusy, .silentReleaseBusy, .movieFrameReleaseBusy:
            self = .cameraBusy
        case .accessDenied:
            self = controlLockEngaged ? .controlLocked : dialOwned ? .setOnCameraDial : .notAllowedNow
        case .invalidDevicePropValue, .invalidDevicePropFormat:
            self = .valueNotAccepted
        case .devicePropNotSupported:
            self = .notSupported
        case .invalidStatus, .notLiveView, .storeNotAvailable, .cameraModeNotAdjustFnumber:
            self = .notAllowedNow
        default:
            self = .refused
        }
    }

    /// The refusal behind a failed Nikon write, or nil when the error is not a camera answer (a
    /// lost link, a cancelled task or an expired command authority).
    public init?(
        nikonError error: any Error, controlLockEngaged: Bool = false, dialOwned: Bool = false
    ) {
        guard case NativeCameraSessionError.operationRejected(_, let response) = error else {
            return nil
        }
        self.init(
            nikonResponse: response, controlLockEngaged: controlLockEngaged, dialOwned: dialOwned)
    }
}

/// PC camera mode, the state a Nikon body starts a host session in, against remote mode
/// (`ChangeCameraMode` 0x90C2). In PC camera mode the body's dials keep the values below and it
/// answers Access_Denied to a host write; in remote mode the dials are ignored and the host owns
/// them. Leaving remote mode (or closing the session) returns every host-set value to the dial
/// positions, so remote mode, once the operator chooses it, is held for the whole session.
///
/// Per body, from each body's Nikon MTP spec (Remote SDK 2.1). A descriptor's Get/Set flag cannot
/// tell these apart: Zf and Z fc document ISO as plain Get/Set and still refuse it. ZR, Z 9 and
/// Z 8 list no PC-camera-mode refusal. Kotlin twin: `NikonPcCameraMode`, same fixture rows.
public enum NikonPCCameraMode {
    /// Raw property codes the camera named `cameraName` refuses in PC camera mode; empty for a
    /// body that refuses none, or an unknown name.
    public static func dialOwnedProperties(cameraName: String?) -> Set<UInt32> {
        guard let cameraName,
            let token = ZCameraBodyGeneration.matchedToken(fromCameraName: cameraName)?.token
        else { return [] }
        switch token {
        case "ZF": return zf
        case "ZFC": return zf.union([0x500D, 0x500F, 0x5010])
        case "Z6III", "Z5II", "Z50II": return [exposureProgramMode]
        default: return []
        }
    }

    /// True when the camera named `cameraName` keeps `property` on its dial in PC camera mode.
    public static func isDialOwned(_ property: UInt32, cameraName: String?) -> Bool {
        dialOwnedProperties(cameraName: cameraName).contains(property)
    }

    /// Exposure program, shutter, ISO, Auto ISO and movie exposure compensation (Zf).
    private static let zf: Set<UInt32> = [
        exposureProgramMode, 0xD0B4, 0xD16A, 0xD1AA, 0xD100, 0xD1A8, 0xD1AB,
    ]
    private static let exposureProgramMode: UInt32 = 0x500E
}

/// The operator-facing text of the Remote Mode offer, shared by both shells (Kotlin
/// `NikonRemoteModeText`, `Fixtures/nikon-control-refusals.tsv`).
public enum NikonRemoteModeText {
    /// Why the offer appears and what accepting it costs, shown with the refused setting.
    public static let offer =
        "Remote Mode lets the app set it. The camera's dials stop working until you disconnect, "
        + "and leaving Remote Mode returns every setting to the dial positions."
    /// The offer's action.
    public static let action = "Use Remote Mode"
    /// Shown once the camera confirms remote mode.
    public static let held =
        "Remote Mode on. The camera's dials are off until you disconnect."
    /// Shown when the camera refuses to change mode (busy releasing, focusing or recording).
    public static let refused = "The camera could not switch to Remote Mode now. Try again."
}
