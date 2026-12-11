import OpenCineNikon

/// Android camera controls resolved entirely inside the Swift facade.
///
/// Kotlin sends only these semantic selectors and camera-advertised labels. The
/// active session retains every descriptor's exact raw value and builds the
/// corresponding `PTPCameraPropertyWrite`; no Nikon value crosses JNI.
enum AndroidCameraControl: Hashable, Sendable {
    case iso
    case isoAuto
    case shutter
    case iris
    case whiteBalance
    case focusMode
    case focusArea
    case focusSubject
    case exposureMode
    case audioSensitivity
    case audioInput
    case windFilter
    case attenuator
    case audio32BitFloat
    case baseISO
    case shutterMode
    case shutterLock
    case whiteBalanceTint
    case resolutionFrameRate
    case codec
    case vibrationReduction
    case electronicVR
    /// Movie tone (SDR / HLG / N-Log) of the active codec; the session picks its property.
    case movieTone
    /// Movie AF speed, when it applies and tracking sensitivity: fixed ladders on every Z body
    /// (`NikonMovieAutofocus`), encoded by the shared core with the body as the authority.
    case movieAFSpeed
    case movieAFSpeedApply
    case movieAFTrackingSensitivity
    /// The camera magnifier (`NikonFocusPunch`): `Off` or a magnification from the body's own
    /// `LiveViewZoomArea` descriptor.
    case focusPunch
    /// Video menu Hi-Res Zoom (Off / On); offered only when the body lists the property.
    case hiResZoom
    /// Video exposure compensation (0xD1AB), labels such as "+0.7".
    case exposureCompensation
    /// Timecode settings: fixed spec choices on every body that has them
    /// (`NikonTimecodeSettings`), encoded by the shared core with the body as the authority.
    case recordTimecode
    case timecodeCountUp
    case timecodeDropFrame
    case timecodeOrigin
    /// The video card slot (`MovieRecordDestination`), "Slot 1" or "Slot 2".
    case movieRecordSlot
    // Stills / photo-mode controls (photography pickers; the movie controls
    // above stay untouched in photo mode; iOS `CameraPicker.isStillPicker`).
    case stillISO
    case stillISOAuto
    case stillShutter
    case stillIris
    case stillDrive
    case stillFocusMode
    case stillFocusArea
    case stillFocusSubject
    case stillMeter
    case stillImageArea
    case stillImageSize
    case stillQuality
    case stillRawCompression
    case stillUserModeProgram
    case stillPictureControl
    /// Photo exposure compensation (0x5010).
    case stillExposureCompensation

    /// Whether this is one of the photography (stills) controls. Stills writes follow the iOS
    /// pattern: fixed shared-core ladders encoded by label, the body as the final authority;
    /// never gated on a descriptor domain the camera may not advertise in photo mode.
    var isStillControl: Bool {
        switch self {
        case .stillISO, .stillISOAuto, .stillShutter, .stillIris, .stillDrive, .stillFocusMode,
            .stillFocusArea, .stillFocusSubject, .stillMeter, .stillImageArea, .stillImageSize,
            .stillQuality, .stillRawCompression, .stillUserModeProgram, .stillPictureControl,
            .stillExposureCompensation:
            true
        default:
            false
        }
    }

    /// Whether a write must match the active Swift-owned capability snapshot.
    /// Exposure mode remains the one iOS-parity control whose fixed program labels are owned by
    /// the shared decoder rather than a body descriptor; the stills set mirrors iOS's
    /// label-encoded writes with the body as authority. So does exposure compensation: the
    /// encoder accepts only steps a body lists, and the body refuses a value outside its step.
    /// The timecode origin takes any spec-valid `HH:MM:SS:FF` (a reset, a jam value), not only
    /// its listed presets: the shared core validates the label itself.
    var requiresCapabilityValidation: Bool {
        self != .exposureMode && self != .isoAuto && self != .exposureCompensation
            && self != .timecodeOrigin && !isStillControl
    }

    /// When the capability domain is still empty (descriptor bootstrap pending, or
    /// mode-dependent options not yet known), allow an encode attempt for controls
    /// that the shared core can map from a human label. Codec/resolution and other
    /// raw-descriptor-only writes stay fail-closed until the body advertises them;
    /// matching iOS, which never invents packed MovScreenSize / MovFileType values.
    var allowsEncodeWithoutCapabilityDomain: Bool {
        switch self {
        case .iso, .isoAuto, .shutter, .iris, .whiteBalance, .focusMode, .focusArea, .focusSubject,
            .exposureMode, .audioSensitivity, .audioInput, .windFilter, .attenuator,
            .audio32BitFloat, .shutterMode, .shutterLock, .vibrationReduction, .baseISO,
            .movieAFSpeed, .movieAFSpeedApply, .movieAFTrackingSensitivity, .exposureCompensation,
            .recordTimecode, .timecodeCountUp, .timecodeDropFrame, .timecodeOrigin:
            // baseISO: the capture-bar dual-base tabs always send Low/High; encode when the
            // active codec is dual-base even if the MovieBaseISO descriptor has not landed.
            true
        case .whiteBalanceTint, .resolutionFrameRate, .codec, .electronicVR, .movieTone,
            .focusPunch, .hiResZoom:
            false
        default:
            // Stills controls skip capability validation outright (`isStillControl`), so this
            // flag never gates them.
            isStillControl
        }
    }

    /// Existing label-based controls whose byte policy already lives in the
    /// portable shared core.
    var sharedControl: PTPCameraControl? {
        switch self {
        case .iso: .iso
        case .isoAuto: .isoAuto
        case .shutter: .shutter
        case .iris: .iris
        case .whiteBalance: .whiteBalanceKelvin
        case .focusMode: .focusMode
        case .focusArea: .focusArea
        case .focusSubject: .focusSubject
        case .exposureMode: .exposureMode
        case .audioSensitivity: .audioSensitivity
        case .audioInput: .audioInput
        case .windFilter: .windFilter
        case .attenuator: .attenuator
        case .audio32BitFloat: .audio32BitFloat
        case .movieAFSpeed: .movieAFSpeed
        case .movieAFSpeedApply: .movieAFSpeedApply
        case .movieAFTrackingSensitivity: .movieAFTrackingSensitivity
        case .recordTimecode: .recordTimecode
        case .timecodeCountUp: .timecodeCountUp
        case .timecodeDropFrame: .timecodeDropFrame
        case .timecodeOrigin: .timecodeOrigin
        case .movieRecordSlot: .movieRecordSlot
        case .resolutionFrameRate: .resolution
        case .codec: .codec
        case .stillISO: .stillISO
        case .stillShutter: .stillShutter
        case .stillIris: .stillIris
        case .stillDrive: .stillDrive
        case .stillFocusMode: .stillFocus
        case .stillFocusArea: .stillFocusArea
        case .stillFocusSubject: .stillFocusSubject
        case .stillMeter: .stillMeter
        case .stillImageSize: .stillImageSize
        case .stillQuality: .stillQuality
        case .stillRawCompression: .stillRawCompression
        case .stillUserModeProgram: .stillUserModeProgram
        case .stillPictureControl: .stillPictureControl
        case .exposureCompensation: .exposureCompensation
        case .stillExposureCompensation: .stillExposureCompensation
        case .baseISO, .shutterMode, .shutterLock, .whiteBalanceTint,
            .vibrationReduction, .electronicVR, .movieTone, .stillISOAuto, .stillImageArea,
            .focusPunch, .hiResZoom:
            // stillISOAuto / stillImageArea are session-local byte writes (no
            // shared label encoder), mirroring iOS's raw property writes.
            nil
        }
    }

    /// Maps the established shared-core control model into this Android-only
    /// superset for source-compatible facade tests and callers. Nil for the
    /// stills flash control the Android shell has not adopted.
    init?(_ control: PTPCameraControl) {
        switch control {
        case .iso: self = .iso
        case .isoAuto: self = .isoAuto
        case .shutter: self = .shutter
        case .iris: self = .iris
        case .whiteBalanceKelvin: self = .whiteBalance
        case .codec: self = .codec
        case .resolution: self = .resolutionFrameRate
        case .focusMode: self = .focusMode
        case .focusArea: self = .focusArea
        case .focusSubject: self = .focusSubject
        case .exposureMode: self = .exposureMode
        case .audioSensitivity: self = .audioSensitivity
        case .audioInput: self = .audioInput
        case .windFilter: self = .windFilter
        case .attenuator: self = .attenuator
        case .audio32BitFloat: self = .audio32BitFloat
        case .movieAFSpeed: self = .movieAFSpeed
        case .movieAFSpeedApply: self = .movieAFSpeedApply
        case .movieAFTrackingSensitivity: self = .movieAFTrackingSensitivity
        case .recordTimecode: self = .recordTimecode
        case .timecodeCountUp: self = .timecodeCountUp
        case .timecodeDropFrame: self = .timecodeDropFrame
        case .timecodeOrigin: self = .timecodeOrigin
        case .movieRecordSlot: self = .movieRecordSlot
        case .stillISO: self = .stillISO
        case .stillShutter: self = .stillShutter
        case .stillIris: self = .stillIris
        case .stillDrive: self = .stillDrive
        case .stillFocus: self = .stillFocusMode
        case .stillFocusArea: self = .stillFocusArea
        case .stillFocusSubject: self = .stillFocusSubject
        case .stillMeter: self = .stillMeter
        case .stillImageSize: self = .stillImageSize
        case .stillQuality: self = .stillQuality
        case .stillRawCompression: self = .stillRawCompression
        case .stillUserModeProgram: self = .stillUserModeProgram
        case .stillPictureControl: self = .stillPictureControl
        case .exposureCompensation: self = .exposureCompensation
        case .stillExposureCompensation: self = .stillExposureCompensation
        case .stillFlash:
            return nil
        }
    }
}

/// Semantic Android-to-Swift camera-control selectors.
///
/// This deliberately maps only human-readable controls, never Nikon property
/// identifiers or encoded payload values. `PTPCameraPropertyWrite` in the
/// shared core remains the sole source of protocol-write encoding.
enum AndroidCameraControlWire {
    /// Resolves one stable Kotlin selector to the shared core control model.
    static func control(selector: Int) -> AndroidCameraControl? {
        switch selector {
        case 0: return .iso
        case 1: return .shutter
        case 2: return .iris
        case 3: return .whiteBalance
        case 4: return .focusMode
        case 5: return .focusArea
        case 6: return .focusSubject
        case 7: return .exposureMode
        case 8: return .audioSensitivity
        case 9: return .audioInput
        case 10: return .windFilter
        case 11: return .attenuator
        case 12: return .audio32BitFloat
        case 13: return .baseISO
        case 14: return .shutterMode
        case 15: return .shutterLock
        case 16: return .whiteBalanceTint
        case 17: return .resolutionFrameRate
        case 18: return .codec
        case 19: return .vibrationReduction
        case 20: return .electronicVR
        case 21: return .isoAuto
        case 22: return .stillISO
        case 23: return .stillISOAuto
        case 24: return .stillShutter
        case 25: return .stillIris
        case 26: return .stillDrive
        case 27: return .stillFocusMode
        case 28: return .stillFocusArea
        case 29: return .stillFocusSubject
        case 30: return .stillMeter
        case 31: return .stillImageArea
        case 32: return .stillImageSize
        case 33: return .stillQuality
        case 34: return .stillRawCompression
        case 35: return .stillUserModeProgram
        case 36: return .stillPictureControl
        case 37: return .movieTone
        // 60 onward: the movie AF block, numbered apart so parallel additions cannot collide.
        case 60: return .movieAFSpeed
        case 61: return .movieAFSpeedApply
        case 62: return .movieAFTrackingSensitivity
        // 64: Focus Punch, in the focus block that starts at 60 so parallel additions cannot collide.
        case 64: return .focusPunch
        // 60 and up: the focus and zoom block (60 to 62 AF, 64 Punch, 65 Hi-Res Zoom).
        case 65: return .hiResZoom
        case 38: return .exposureCompensation
        case 39: return .stillExposureCompensation
        // 80 onward: the timecode block, numbered apart so parallel additions cannot collide.
        case 80: return .recordTimecode
        case 81: return .timecodeCountUp
        case 82: return .timecodeDropFrame
        case 83: return .timecodeOrigin
        // 70 and up: lane L10 (#451). Lower numbers are taken or reserved by other open lanes.
        case 70: return .movieRecordSlot
        default: return nil
        }
    }
}

extension NikonTouchFocusStyle {
    /// The Kotlin `TouchFocusStyle.nativeValue` a tap carries over JNI: 0 Auto, 1 Instant,
    /// 2 Cinematic. Anything else is Auto, the rule taps followed before the setting existed.
    init(wireValue: Int) {
        switch wireValue {
        case 1: self = .instant
        case 2: self = .cinematic
        default: self = .auto
        }
    }
}
